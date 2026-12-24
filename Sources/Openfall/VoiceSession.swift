import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class VoiceSession {
  var isActive: Bool = false
  var isRecording: Bool = false
  var message: String = ""
  var useParakeet: Bool = false

  @ObservationIgnored private var recorder: AVAudioRecorder?
  @ObservationIgnored private var autoFinishTask: Task<Void, Never>?
  @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
  @ObservationIgnored private var operationID: UUID?
  @ObservationIgnored private var utteranceID = UUID()
  @ObservationIgnored private var finalHandler: (@MainActor (String, UUID) -> Void)?
  @ObservationIgnored private var ownedDirectory: URL?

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

  func start(onFinal: @escaping @MainActor (String, UUID) -> Void) {
    guard !isActive else { return }
    let id = UUID()
    operationID = id
    utteranceID = UUID()
    finalHandler = onFinal
    isActive = true
    isRecording = false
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
            "Microphone access was denied. Allow it in System Settings > Privacy & Security > Microphone."
          )
        }
      case .denied, .restricted:
        self.fail(
          id,
          "Microphone access was denied. Allow it in System Settings > Privacy & Security > Microphone."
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
    isRecording = false
    isActive = false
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
    isActive = true
    isRecording = false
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
    let parakeet = useParakeet
    message = "Transcribing…"
    transcriptionTask?.cancel()
    transcriptionTask = Task { @MainActor [weak self] in
      let outcome: Result<String, Error>
      do {
        let text = try await HexTranscriber.transcribe(fileURL, useParakeet: parakeet)
        outcome = .success(text)
      } catch {
        outcome = .failure(error)
      }
      guard let self, self.isCurrent(id), !Task.isCancelled else { return }
      self.completeTranscription(id: id, outcome: outcome)
    }
  }

  private func completeTranscription(id: UUID, outcome: Result<String, Error>) {
    guard isCurrent(id) else { return }
    let handler = finalHandler
    let receivedID = utteranceID
    transcriptionTask = nil
    finalHandler = nil
    discardTemporaryRecording()
    operationID = nil
    isRecording = false
    isActive = false
    switch outcome {
    case .success(let text):
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else {
        message = "No speech detected. Try again."
        return
      }
      message = ""
      handler?(trimmed, receivedID)
    case .failure(let error):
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
    isRecording = false
    isActive = false
    discardTemporaryRecording()
    message = text
  }

  private func makeTemporaryRecording() throws -> (directory: URL, file: URL) {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("OpenfallVoice-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    let file = directory.appendingPathComponent(Self.recordingFileName, isDirectory: false)
    guard
      FileManager.default.createFile(
        atPath: file.path, contents: nil,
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
    try? FileManager.default.removeItem(at: directory)
  }

  private static func message(for error: Error) -> String {
    if error is CancellationError {
      return "Transcription was canceled."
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
