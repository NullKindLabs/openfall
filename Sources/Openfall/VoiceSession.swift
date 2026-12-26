import AVFoundation
import Foundation
import Observation
#if canImport(OpenfallCore)
  import OpenfallCore
#endif

extension MicrophonePermissionState {
  static func from(_ status: AVAuthorizationStatus) -> MicrophonePermissionState {
    switch status {
    case .authorized: .authorized
    case .notDetermined: .notDetermined
    case .denied: .denied
    case .restricted: .restricted
    @unknown default: .denied
    }
  }
}

extension SpeechReadinessSnapshot {
  static func from(_ readiness: SpeechReadiness, selectedModelName: String?) -> SpeechReadinessSnapshot {
    switch readiness {
    case .ready(let count, let modelID):
      .ready(installedCount: count, activeModelID: modelID, modelDisplayName: selectedModelName)
    case .missingHelper(let reason):
      .missingHelper(reason)
    case .missingWorker(let reason):
      .missingWorker(reason)
    case .sandboxUnavailable(let reason):
      .sandboxUnavailable(reason)
    case .noModelInstalled:
      .noModelInstalled
    case .selectedModelMissing(let id):
      .selectedModelMissing(id)
    }
  }
}

@MainActor
@Observable
final class VoiceSession {
  enum Phase: Equatable, Sendable {
    case idle
    case checkingPermission
    case recording
    case transcribing
  }

  var isActive = false
  var isRecording = false
  private(set) var phase: Phase = .idle
  var message = ""

  var canRecord: Bool { injectedTranscriber != nil || speechStatusSummary.isReady }
  var speechStatusSummary: SpeechStatusSummary {
    SpeechStatusSummary.from(
      readiness: .from(speech.readiness, selectedModelName: speech.selectedModel?.displayName),
      isRefreshing: speech.isRefreshing,
      micStatus: MicrophonePermissionState.from(AVCaptureDevice.authorizationStatus(for: .audio))
    )
  }

  @ObservationIgnored var selectedModelID: String?
  @ObservationIgnored var language = "auto"
  private(set) var lastTranscript: SpeechTranscript?
  /// Final bounded utterance summary with safety, correction, and dedup metadata.
  private(set) var lastFinalOutcome: SpeechFinalOutcome?
  /// Called instead of `onFinal` when the transcript carries uncertainty flags, so callers never
  /// execute sensitive actions from unreviewed uncertain text.
  @ObservationIgnored var onUncertain: (@MainActor (SpeechTranscript, UUID) -> Void)?
  /// Final outcome hook (safety classification, partial/final dedup metadata, display text).
  @ObservationIgnored var onFinalOutcome: ((SpeechFinalOutcome) -> Void)?
  /// Stable finalized clauses produced for the transcript. Check `isSafeToAct` and `safety`.
  @ObservationIgnored var onStableClause: ((SpeechStableClause) -> Void)?
  /// Optional explicit review hook for risky/incomplete/uncertain transcripts. When nil, uncertain
  /// transcripts use `onUncertain` and risky/incomplete transcripts fall back to review-first text.
  @ObservationIgnored var onReviewRequired: ((SpeechTranscript, SpeechFinalUpdate, UUID) -> Void)?
  /// Tracker bounds and dedup policy for finalized transcripts.
  @ObservationIgnored var incrementalConfig = SpeechIncrementalConfig()

  @ObservationIgnored private let speech: LocalSpeechService
  @ObservationIgnored private let injectedTranscriber: (any SpeechTranscribing)?
  @ObservationIgnored private var recorder: AVAudioRecorder?
  @ObservationIgnored private var autoFinishTask: Task<Void, Never>?
  @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
  @ObservationIgnored private var operationID: UUID?
  @ObservationIgnored private var utteranceID = UUID()
  @ObservationIgnored private var finalHandler: (@MainActor (String, UUID) -> Void)?
  @ObservationIgnored private var ownedDirectory: URL?
  @ObservationIgnored private var tracker = SpeechIncrementalTracker()

  private static let maxRecordingSeconds = 30
  private static let recordingFileName = "recording.wav"
  private static let recordingSettings: [String: Any] = [
    AVFormatIDKey: Int(kAudioFormatLinearPCM),
    AVSampleRateKey: 16_000.0,
    AVNumberOfChannelsKey: 1,
    AVLinearPCMBitDepthKey: 16,
    AVLinearPCMIsFloatKey: false,
    AVLinearPCMIsBigEndianKey: false,
  ]

  init(
    speech: LocalSpeechService? = nil,
    transcriber: (any SpeechTranscribing)? = nil
  ) {
    self.speech = speech ?? .shared
    self.injectedTranscriber = transcriber
  }

  func start(onFinal: @escaping @MainActor (String, UUID) -> Void) {
    guard !isActive else { return }
    if injectedTranscriber == nil, !speechStatusSummary.isReady {
      let summary = speechStatusSummary
      message = summary.unavailableMessage
      phase = .idle
      return
    }
    let id = UUID()
    operationID = id
    utteranceID = UUID()
    finalHandler = onFinal
    lastTranscript = nil
    lastFinalOutcome = nil
    isActive = true
    isRecording = false
    phase = .checkingPermission
    message = "Requesting microphone access…"

    Task { @MainActor [weak self] in
      guard let self, self.isCurrent(id) else { return }
      guard AVCaptureDevice.default(for: .audio) != nil else {
        self.fail(id, "No microphone is available.")
        return
      }
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .authorized:
        self.beginRecording(id: id)
      case .notDetermined:
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard self.isCurrent(id) else { return }
        if granted {
          self.beginRecording(id: id)
        } else {
          self.fail(
            id,
            "Microphone access was denied. Allow Windwake in System Settings > Privacy & Security > Microphone."
          )
        }
      case .denied, .restricted:
        self.fail(
          id,
          "Microphone access was denied. Allow Windwake in System Settings > Privacy & Security > Microphone."
        )
      @unknown default:
        self.fail(id, "Microphone access is unavailable.")
      }
    }
  }

  func finish() {
    guard isActive, isRecording, let id = operationID else { return }
    finishInternal(id: id)
  }

  func cancel() {
    operationID = nil
    autoFinishTask?.cancel()
    autoFinishTask = nil
    transcriptionTask?.cancel()
    transcriptionTask = nil
    recorder?.stop()
    recorder = nil
    finalHandler = nil
    lastTranscript = nil
    lastFinalOutcome = nil
    isRecording = false
    isActive = false
    phase = .idle
    discardTemporaryRecording()
    message = ""
  }

  #if DEBUG
    func testFile(_ url: URL, onFinal: @escaping @MainActor (String, UUID) -> Void) {
      guard !isActive else { return }
      let id = UUID()
      operationID = id
      utteranceID = UUID()
      finalHandler = onFinal
      lastTranscript = nil
      lastFinalOutcome = nil
      isActive = true
      isRecording = false
      // Caller owns `url`; `ownedDirectory` stays nil so supplied fixtures are never deleted.
      beginTranscription(id: id, fileURL: url)
    }
  #endif

  private func isCurrent(_ id: UUID) -> Bool {
    isActive && operationID == id
  }

  private func beginRecording(id: UUID) {
    guard isCurrent(id) else { return }
    let directory: URL
    let file: URL
    do {
      let temporary = try makeTemporaryRecording()
      directory = temporary.directory
      file = temporary.file
    } catch {
      fail(id, "Could not prepare a temporary recording.")
      return
    }
    ownedDirectory = directory
    do {
      let recorder = try AVAudioRecorder(url: file, settings: Self.recordingSettings)
      guard recorder.prepareToRecord(),
        recorder.record(forDuration: TimeInterval(Self.maxRecordingSeconds))
      else {
        fail(id, "Could not start recording. Check that a microphone is available.")
        return
      }
      self.recorder = recorder
    } catch {
      fail(id, "Could not start recording. Check that a microphone is available.")
      return
    }
    isRecording = true
    phase = .recording
    message = "Listening… Up to 30 seconds."
    autoFinishTask?.cancel()
    autoFinishTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .seconds(Self.maxRecordingSeconds))
      } catch {
        return
      }
      guard let self, self.isCurrent(id), self.isRecording else { return }
      self.finishInternal(id: id)
    }
  }

  private func finishInternal(id: UUID) {
    guard isCurrent(id), isRecording, let recorder else { return }
    autoFinishTask?.cancel()
    autoFinishTask = nil
    recorder.stop()
    self.recorder = nil
    isRecording = false
    guard let directory = ownedDirectory else {
      fail(id, "The recording could not be completed.")
      return
    }
    beginTranscription(
      id: id, fileURL: directory.appendingPathComponent(Self.recordingFileName))
  }

  private func beginTranscription(id: UUID, fileURL: URL) {
    guard isCurrent(id) else { return }
    let chosenModelID = selectedModelID
    let chosenLanguage = language
    let localSpeech = speech
    let overrideTranscriber = injectedTranscriber
    phase = .transcribing
    message = "Transcribing locally…"
    transcriptionTask?.cancel()
    transcriptionTask = Task { @MainActor [weak self] in
      let outcome: Result<SpeechTranscript, Error>
      do {
        try SpeechWAVValidator.validateFile(at: fileURL)
        let transcript: SpeechTranscript
        if let overrideTranscriber {
          let modelID = chosenModelID ?? localSpeech.selectedModelID ?? LocalSpeechService.defaultModelID
          transcript = try await overrideTranscriber.transcribe(
            wavURL: fileURL,
            modelID: modelID,
            language: chosenLanguage,
            timeout: .seconds(180)
          )
        } else {
          transcript = try await localSpeech.transcribe(
            fileURL,
            language: chosenLanguage,
            modelID: chosenModelID
          )
        }
        outcome = .success(transcript)
      } catch {
        outcome = .failure(error)
      }
      guard let self, self.isCurrent(id), !Task.isCancelled else { return }
      self.completeTranscription(id: id, outcome: outcome)
    }
  }

  private func completeTranscription(id: UUID, outcome: Result<SpeechTranscript, Error>) {
    guard isCurrent(id) else { return }
    let handler = finalHandler
    let uncertainHandler = onUncertain
    let receivedID = utteranceID
    transcriptionTask = nil
    finalHandler = nil
    discardTemporaryRecording()
    operationID = nil
    isRecording = false
    isActive = false
    phase = .idle
    switch outcome {
    case .success(let transcript):
      let trimmed = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        lastTranscript = nil
        lastFinalOutcome = nil
        message = "No speech detected. Try again."
        return
      }
      lastTranscript = transcript
      tracker.config = incrementalConfig
      let outcome = tracker.ingestFinal(
        trimmed,
        utteranceID: receivedID,
        isUncertain: transcript.isUncertain,
        modelID: transcript.modelID,
        usedFallback: transcript.usedFallback,
        elapsedMs: transcript.totalElapsedMs ?? transcript.workerElapsedMs ?? 0
      )
      lastFinalOutcome = outcome
      onFinalOutcome?(outcome)
      for clause in outcome.stableClauses {
        onStableClause?(clause)
      }

      let safety = outcome.final?.safety ?? .safe
      let needsReview: Bool
      switch safety {
      case .safe:
        needsReview = transcript.isUncertain
      case .uncertain, .risky, .incomplete, .nothing:
        needsReview = true
      }
      if needsReview {
        let reviewHandler = onReviewRequired
        if let update = outcome.final, let reviewHandler, !transcript.isUncertain {
          message = "Check what I heard before running."
          reviewHandler(transcript, update, receivedID)
          return
        }
        if transcript.isUncertain || uncertainHandler != nil {
          if let uncertainHandler {
            message = "Check what I heard before running."
            uncertainHandler(transcript, receivedID)
            return
          }
          if transcript.isUncertain {
            message = "Review the transcript before running."
            handler?(trimmed, receivedID)
            return
          }
        }
        // Risky or incomplete final text never auto-runs without a review hook; keep the existing
        // review-first fallback for callers that do not wire `onUncertain`/`onReviewRequired`.
        message = "Review the transcript before running."
        handler?(trimmed, receivedID)
        return
      }
      message = ""
      handler?(trimmed, receivedID)
    case .failure(let error):
      lastTranscript = nil
      lastFinalOutcome = nil
      message = Self.message(for: error)
    }
  }

  private func fail(_ id: UUID, _ text: String) {
    guard isCurrent(id) else { return }
    operationID = nil
    autoFinishTask?.cancel()
    autoFinishTask = nil
    transcriptionTask?.cancel()
    transcriptionTask = nil
    recorder?.stop()
    recorder = nil
    finalHandler = nil
    lastTranscript = nil
    lastFinalOutcome = nil
    isRecording = false
    isActive = false
    phase = .idle
    discardTemporaryRecording()
    message = text
  }

  private func makeTemporaryRecording() throws -> (directory: URL, file: URL) {
    let directory = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeVoice")
    let file = directory.appendingPathComponent(Self.recordingFileName, isDirectory: false)
    guard
      FileManager.default.createFile(
        atPath: file.path(percentEncoded: false), contents: nil,
        attributes: [.posixPermissions: 0o600])
    else {
      try? FileManager.default.removeItem(at: directory)
      throw CocoaError(.fileWriteUnknown)
    }
    return (directory, file)
  }

  private func discardTemporaryRecording() {
    guard let directory = ownedDirectory else { return }
    ownedDirectory = nil
    SpeechTempFiles.removeIfPresent(directory)
  }

  private static func message(for error: Error) -> String {
    if error is CancellationError || (error as? SpeechError) == .cancelled {
      return "Transcription was canceled."
    }
    if let speechError = error as? SpeechError, let detail = speechError.errorDescription {
      return detail
    }
    let description = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowered = description.lowercased()
    if lowered.contains("no speech") || lowered.contains("silence")
      || lowered.contains("empty transcript")
    {
      return "No speech detected. Try again."
    }
    if description.isEmpty || lowered.contains("couldn’t be completed")
      || lowered.contains("couldn't be completed")
    {
      return "Could not transcribe the recording. Try again."
    }
    return FailureDiagnostics.sanitize(description)
  }
}
