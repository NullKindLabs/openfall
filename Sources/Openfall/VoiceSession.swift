import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class VoiceSession {
  var isActive = false
  var isRecording = false
  var message = ""
  /// Push-to-talk records until release/Finish; hands-free ends automatically on silence.
  var inputMode: VoiceInputMode = .pushToTalk
  /// Command mode routes requests; dictation inserts locally into a focused non-sensitive field.
  var interactionMode: VoiceInteractionMode = .command
  /// Applies spoken punctuation ("comma", "new line", ...) to dictation only.
  var automaticPunctuation = true
  /// Display only while someone is speaking. Provisional text is never executed or inserted.
  var partialText = ""
  private(set) var isSpeakingResponse = false
  private(set) var lastTiming: VoiceTurnTiming?

  @ObservationIgnored var selectedModelID: String?
  @ObservationIgnored var language = "auto"
  private(set) var lastTranscript: SpeechTranscript?
  /// Called instead of `onFinal` when the transcript carries uncertainty flags, so callers never
  /// execute sensitive actions from unreviewed uncertain text.
  @ObservationIgnored var onUncertain: (@MainActor (SpeechTranscript, UUID) -> Void)?

  // MARK: Natural follow-ups & read-aloud wiring

  /// Supplies selected text for "read selection" requests. Never return secure-field contents.
  @ObservationIgnored var selectionProvider: (@MainActor () -> String?)?
  @ObservationIgnored var lastSelection: String?
  @ObservationIgnored var lastRequest: String?
  @ObservationIgnored var lastAnswer: String?
  @ObservationIgnored var lastOptions: [String] = []
  /// Optional integration hook for choosing one of `lastOptions`.
  @ObservationIgnored var onSelectOption: (@MainActor (Int, String?) -> Void)?
  @ObservationIgnored var normalizesHinglishCommands = true

  // MARK: Contextual dictation wiring

  /// Supplies the focused field's role/label/secure metadata. Missing context denies dictation.
  @ObservationIgnored var dictationContextProvider: (@MainActor () -> DictationFieldContext?)?
  /// Inserts the final formatted text into the focused field. Return false if insertion failed.
  /// Never called with provisional or uncertain text, and never for sensitive fields.
  @ObservationIgnored var onDictation: (@MainActor (String, DictationFieldContext) -> Bool)?

  /// Local system speech synthesizer; speaker is interruptible and never records audio.
  @ObservationIgnored let speaker: SpokenResponse

  @ObservationIgnored private let speech: LocalSpeechService
  @ObservationIgnored private let injectedTranscriber: (any SpeechTranscribing)?
  @ObservationIgnored private var recorder: AVAudioRecorder?
  @ObservationIgnored private var autoFinishTask: Task<Void, Never>?
  @ObservationIgnored private var handsFreeTask: Task<Void, Never>?
  @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
  @ObservationIgnored private var operationID: UUID?
  @ObservationIgnored private var utteranceID = UUID()
  @ObservationIgnored private var finalHandler: (@MainActor (String, UUID) -> Void)?
  @ObservationIgnored private var ownedDirectory: URL?
  @ObservationIgnored private var recordingStartedAt: Date?
  @ObservationIgnored private var pendingRecordingMs: Double = 0
  @ObservationIgnored private var transcriptionStartedAt: Date?
  @ObservationIgnored private var activeInputMode: VoiceInputMode = .pushToTalk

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
    transcriber: (any SpeechTranscribing)? = nil,
    speaker: SpokenResponse? = nil
  ) {
    self.speech = speech ?? .shared
    self.injectedTranscriber = transcriber
    self.speaker = speaker ?? SpokenResponse.shared
    self.speaker.onSpeakingChanged = { [weak self] speaking in
      guard let self else { return }
      self.isSpeakingResponse = speaking
      if speaking, self.isActive {
        self.cancel()
      }
    }
  }

  /// Explicit user activation for push-to-talk or hands-free recording. Never called automatically.
  func start(onFinal: @escaping @MainActor (String, UUID) -> Void) {
    guard !isActive else { return }
    let id = UUID()
    operationID = id
    utteranceID = UUID()
    finalHandler = onFinal
    lastTranscript = nil
    partialText = ""
    lastTiming = nil
    isActive = true
    isRecording = false
    activeInputMode = inputMode
    speech.refreshPowerState()
    message = "Requesting microphone access…"
    // Barge-in: pressing the microphone interrupts any spoken response before recording.
    speaker.stop()

    Task { @MainActor [weak self] in
      guard let self, self.isCurrent(id) else { return }
      guard AVCaptureDevice.default(for: .audio) != nil else {
        self.fail(id, "No microphone is available.")
        return
      }
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .authorized:
        self.beginRecordingWhenClear(id: id)
      case .notDetermined:
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard self.isCurrent(id) else { return }
        if granted {
          self.beginRecordingWhenClear(id: id)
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

  /// Hold-to-talk entry point for a key or button press.
  func pushToTalkDown(onFinal: @escaping @MainActor (String, UUID) -> Void) {
    guard inputMode == .pushToTalk, !isActive else { return }
    start(onFinal: onFinal)
  }

  /// Release-to-finish for push-to-talk. In hands-free mode this stops the current capture too.
  func pushToTalkUp() {
    guard isActive, isRecording else { return }
    finish()
  }

  func finish() {
    guard isActive, isRecording, let id = operationID else { return }
    finishInternal(id: id)
  }

  func cancel() {
    operationID = nil
    autoFinishTask?.cancel()
    autoFinishTask = nil
    handsFreeTask?.cancel()
    handsFreeTask = nil
    transcriptionTask?.cancel()
    transcriptionTask = nil
    recorder?.stop()
    recorder = nil
    finalHandler = nil
    lastTranscript = nil
    partialText = ""
    isRecording = false
    isActive = false
    recordingStartedAt = nil
    transcriptionStartedAt = nil
    pendingRecordingMs = 0
    discardTemporaryRecording()
    message = ""
  }

  // MARK: Spoken responses (local, interruptible)

  /// Speaks a response through the local system synthesizer, interrupting any previous one.
  /// Returns false when there is nothing speakable.
  @discardableResult
  func speak(_ text: String) -> Bool {
    guard let request = ReadAloudPolicy.prepare(text) else { return false }
    if isActive { cancel() }
    let voiceLanguage = SpeechLanguageOption.resolve(language).speechVoiceLanguage
    return speaker.speak(request.text, language: voiceLanguage)
  }

  /// Reads the explicit selection (or the provided selection closure) aloud, bounded and normalized.
  @discardableResult
  func readSelection(_ selectedText: String? = nil) -> Bool {
    let candidate = selectedText ?? selectionProvider?() ?? lastSelection
    guard let candidate, let request = ReadAloudPolicy.prepare(candidate) else {
      message = "Select some text to read aloud."
      return false
    }
    let spoken = speak(request.text)
    message = spoken ? "" : "Nothing to read aloud."
    return spoken
  }

  func stopSpeaking() {
    speaker.stop()
  }

  func interruptSpeech() {
    speaker.stop()
  }

  // MARK: Context hooks

  func recordAnswer(_ text: String?) {
    lastAnswer = text
  }

  func recordOptions(_ options: [String]) {
    lastOptions = options
  }

  func recordSelection(_ text: String?) {
    lastSelection = text
  }

  func resetConversationContext() {
    lastRequest = nil
    lastAnswer = nil
    lastOptions = []
    lastSelection = nil
  }

  /// Updates the provisional display text only. It is never delivered to `onFinal` or `onDictation`.
  func showPartial(_ text: String) {
    partialText = text
  }

  /// Exposes follow-up resolution for integrators that keep their own conversation state.
  func resolveFollowUp(_ text: String) -> FollowUpResolution {
    FollowUpResolver.resolve(
      text,
      context: FollowUpContext(
        lastRequest: lastRequest,
        lastAnswer: lastAnswer,
        lastOptions: lastOptions,
        lastSelection: lastSelection
      ))
  }

  #if DEBUG
    func testFile(_ url: URL, onFinal: @escaping @MainActor (String, UUID) -> Void) {
      guard !isActive else { return }
      let id = UUID()
      operationID = id
      utteranceID = UUID()
      finalHandler = onFinal
      lastTranscript = nil
      isActive = true
      isRecording = false
      // Caller owns `url`; `ownedDirectory` stays nil so supplied fixtures are never deleted.
      beginTranscription(id: id, fileURL: url)
    }
  #endif

  private func isCurrent(_ id: UUID) -> Bool {
    isActive && operationID == id
  }

  /// Waits out the short echo tail after an interrupted spoken response before opening the mic.
  private func beginRecordingWhenClear(id: UUID) {
    Task { @MainActor [weak self] in
      var waited = 0
      while VoiceFeedbackGuard.shared.suppressMicrophone(), waited < 800 {
        do {
          try await Task.sleep(for: .milliseconds(50))
        } catch {
          return
        }
        waited += 50
        guard let self, self.isCurrent(id) else { return }
      }
      guard let self, self.isCurrent(id) else { return }
      self.beginRecording(id: id)
    }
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
      recorder.isMeteringEnabled = true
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
    recordingStartedAt = Date()
    pendingRecordingMs = 0
    message =
      activeInputMode == .handsFree
      ? "Listening… Hands-free. Pause when done."
      : "Listening… Up to 30 seconds."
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
    if activeInputMode == .handsFree {
      startHandsFreeMonitor(id: id)
    }
    // Warm the local runtime when idle; transcription cancels any in-flight warm probe.
    Task { @MainActor [weak self] in
      _ = await self?.speech.warmUpIfAppropriate()
    }
  }

  private func startHandsFreeMonitor(id: UUID) {
    handsFreeTask?.cancel()
    func threshold(for sensitivity: SpeechSensitivity) -> Float {
      switch sensitivity {
      case .quiet: -48
      case .balanced: -40
      case .noisy: -34
      }
    }
    let levelThreshold = threshold(for: speech.performance.sensitivity)
    handsFreeTask = Task { @MainActor [weak self] in
      var tracker = HandsFreeSilenceTracker(
        speechThreshold: levelThreshold,
        silenceDuration: 0.9,
        initialTimeout: 5.0,
        maxDuration: Double(Self.maxRecordingSeconds)
      )
      while !Task.isCancelled {
        do {
          try await Task.sleep(for: .milliseconds(100))
        } catch {
          return
        }
        guard let self, self.isCurrent(id), self.isRecording, let recorder = self.recorder else {
          return
        }
        recorder.updateMeters()
        let decision = tracker.update(level: recorder.averagePower(forChannel: 0), dt: 0.1)
        switch decision {
        case .keepListening:
          continue
        case .finish:
          self.finishInternal(id: id)
          return
        case .noSpeech:
          self.fail(id, "No speech detected. Try again.")
          return
        }
      }
    }
  }

  private func finishInternal(id: UUID) {
    guard isCurrent(id), isRecording, let recorder else { return }
    autoFinishTask?.cancel()
    autoFinishTask = nil
    handsFreeTask?.cancel()
    handsFreeTask = nil
    recorder.stop()
    self.recorder = nil
    isRecording = false
    if let started = recordingStartedAt {
      pendingRecordingMs = max(0, Date().timeIntervalSince(started) * 1000)
      recordingStartedAt = nil
    }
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
    let chosenLanguage = SpeechLanguageOption.whisperCode(for: language)
    let localSpeech = speech
    let overrideTranscriber = injectedTranscriber
    let inputModeForTurn = activeInputMode
    message = "Transcribing locally…"
    transcriptionStartedAt = Date()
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
      self.completeTranscription(
        id: id, outcome: outcome, wasHandsFree: inputModeForTurn == .handsFree)
    }
  }

  private func completeTranscription(
    id: UUID,
    outcome: Result<SpeechTranscript, Error>,
    wasHandsFree: Bool
  ) {
    guard isCurrent(id) else { return }
    let handler = finalHandler
    let uncertainHandler = onUncertain
    let receivedID = utteranceID
    let transcriptionMs = transcriptionStartedAt.map {
      max(0, Date().timeIntervalSince($0) * 1000)
    } ?? 0
    transcriptionTask = nil
    finalHandler = nil
    discardTemporaryRecording()
    operationID = nil
    isRecording = false
    isActive = false
    recordingStartedAt = nil
    transcriptionStartedAt = nil
    switch outcome {
    case .success(let transcript):
      let trimmed = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        lastTranscript = nil
        message = "No speech detected. Try again."
        return
      }
      let dictionaryResult = speech.applyPersonalDictionary(to: trimmed)
      let corrected = dictionaryResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !corrected.isEmpty else {
        lastTranscript = nil
        message = "No speech detected. Try again."
        return
      }
      let updated = Self.transcript(transcript, text: corrected)
      lastTranscript = updated
      lastTiming = VoiceTurnTiming(
        recordingMs: pendingRecordingMs,
        transcriptionMs: transcriptionMs,
        totalMs: pendingRecordingMs + transcriptionMs,
        wasHandsFree: wasHandsFree
      )
      pendingRecordingMs = 0
      if transcript.isUncertain {
        if let uncertainHandler {
          message =
            interactionMode == .dictation
            ? "Check what I heard before inserting."
            : "Check what I heard before running."
          uncertainHandler(updated, receivedID)
          return
        }
        if interactionMode == .dictation {
          message = "Check the transcript before inserting."
          return
        }
        message = "Review the transcript before running."
        handler?(corrected, receivedID)
        return
      }
      if interactionMode == .dictation {
        completeDictation(corrected)
        return
      }
      let command =
        normalizesHinglishCommands ? Hinglish.normalizeCommand(corrected) : corrected
      let context = FollowUpContext(
        lastRequest: lastRequest,
        lastAnswer: lastAnswer,
        lastOptions: lastOptions,
        lastSelection: lastSelection
      )
      switch FollowUpResolver.resolve(command, context: context) {
      case .request(let rewritten):
        deliverCommand(rewritten, handler: handler, id: receivedID)
      case .repeatLast(let previous):
        deliverCommand(previous, handler: handler, id: receivedID)
      case .read(let target):
        performRead(target)
      case .selectOption(let index, let optionText):
        if let onSelectOption {
          message = ""
          onSelectOption(index, optionText)
        } else if let optionText {
          deliverCommand(optionText, handler: handler, id: receivedID)
        } else {
          message = "There’s no option \(index)."
        }
      case .none:
        deliverCommand(command, handler: handler, id: receivedID)
      }
    case .failure(let error):
      lastTranscript = nil
      pendingRecordingMs = 0
      message = Self.message(for: error)
    }
  }

  private func deliverCommand(
    _ text: String,
    handler: (@MainActor (String, UUID) -> Void)?,
    id: UUID
  ) {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else {
      message = "No speech detected. Try again."
      return
    }
    lastRequest = clean
    message = ""
    handler?(clean, id)
  }

  private func performRead(_ target: ReadTarget) {
    let source: String?
    var failure = "Nothing to read aloud."
    switch target {
    case .selection:
      source = selectionProvider?() ?? lastSelection
      failure = "Select some text to read aloud."
    case .lastAnswer:
      source = lastAnswer
      failure = "There’s nothing to read yet."
    case .option(let index):
      source = (index >= 1 && index <= lastOptions.count) ? lastOptions[index - 1] : nil
      failure = "There’s no option \(index) to read."
    case .literal(let text):
      source = text
    }
    guard let source, let request = ReadAloudPolicy.prepare(source) else {
      message = failure
      return
    }
    let spoken = speaker.speak(
      request.text, language: SpeechLanguageOption.resolve(language).speechVoiceLanguage)
    message = spoken ? "" : failure
  }

  private func completeDictation(_ text: String) {
    let context = dictationContextProvider?()
    let decision = SensitiveFieldGuard.evaluate(context)
    guard case .allow = decision, let context else {
      if case .deny(let reason) = decision {
        message = reason
      } else {
        message = "Focus a text field before dictating."
      }
      return
    }
    let formatted = automaticPunctuation ? DictationFormatter.format(text) : DictationFormatter.trimmed(text)
    guard !formatted.isEmpty else {
      message = "No speech to insert."
      return
    }
    let insertion = DictationFormatter.prepareInsertion(formatted, into: context.existingText)
    guard let onDictation else {
      message = "Dictation isn’t connected to a text field."
      return
    }
    if onDictation(insertion, context) {
      message = ""
    } else {
      message = "Couldn’t insert the dictated text."
    }
  }

  private static func transcript(_ transcript: SpeechTranscript, text: String) -> SpeechTranscript {
    SpeechTranscript(
      text: text,
      modelID: transcript.modelID,
      requestedLanguage: transcript.requestedLanguage,
      detectedLanguage: transcript.detectedLanguage,
      workerElapsedMs: transcript.workerElapsedMs,
      totalElapsedMs: transcript.totalElapsedMs,
      isUncertain: transcript.isUncertain,
      uncertaintyReasons: transcript.uncertaintyReasons
    )
  }

  private func fail(_ id: UUID, _ text: String) {
    guard isCurrent(id) else { return }
    operationID = nil
    autoFinishTask?.cancel()
    autoFinishTask = nil
    handsFreeTask?.cancel()
    handsFreeTask = nil
    transcriptionTask?.cancel()
    transcriptionTask = nil
    recorder?.stop()
    recorder = nil
    finalHandler = nil
    lastTranscript = nil
    partialText = ""
    isRecording = false
    isActive = false
    recordingStartedAt = nil
    transcriptionStartedAt = nil
    pendingRecordingMs = 0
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
    return description
  }
}
