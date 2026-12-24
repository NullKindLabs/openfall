import Darwin
import Dispatch
import Foundation

enum HexTranscriberError: LocalizedError, Equatable, Sendable {
  case hexUnavailable
  case unreadableRecording
  case busy
  case noSpeech
  case modelUnavailable
  case recordingTooLong
  case timedOut
  case launchFailed
  case failed
  case invalidResponse

  var errorDescription: String? {
    switch self {
    case .hexUnavailable:
      String(localized: "Hex isn’t installed. Install Hex in Applications, then try again.")
    case .unreadableRecording:
      String(
        localized:
          "The recording couldn’t be read. Choose a supported audio file, then try again.")
    case .busy:
      String(
        localized:
          "Hex is busy with another transcription. Wait until Hex is idle, then try again.")
    case .noSpeech:
      String(localized: "No speech was detected in the recording. Try again and speak clearly.")
    case .modelUnavailable:
      String(
        localized:
          "The transcription model isn’t installed in Hex. Install it in Hex, then try again.")
    case .recordingTooLong:
      String(
        localized:
          "The recording is too long or large for Hex to transcribe. Try a shorter recording.")
    case .timedOut:
      String(
        localized:
          "Transcription timed out. Wait until Hex is idle or try a shorter recording, then try again."
      )
    case .launchFailed:
      String(localized: "Hex couldn’t start transcription. Try again.")
    case .failed:
      String(localized: "Hex couldn’t transcribe the recording. Try again.")
    case .invalidResponse:
      String(localized: "Hex returned an unexpected response. Update Hex, then try again.")
    }
  }
}

enum HexTranscriber {
  private static let executableURL = URL(
    fileURLWithPath: "/Applications/Hex.app/Contents/MacOS/hex", isDirectory: false)
  private static let whisperModel = "whisper_large_v3_turbo"
  private static let parakeetModel = "parakeet_unified_en"
  private static let replyVersion = 6
  private static let timeout: Duration = .seconds(180)
  private static let terminationGracePeriod: TimeInterval = 2

  static func transcribe(_ url: URL, useParakeet: Bool = false) async throws -> String {
    let path = try recordingPath(url)
    guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
      throw HexTranscriberError.hexUnavailable
    }
    let model = useParakeet ? parakeetModel : whisperModel
    let result = try await runTranscription(of: path, model: model)
    return try transcript(from: result)
  }

  private static func recordingPath(_ url: URL) throws -> String {
    guard url.isFileURL else { throw HexTranscriberError.unreadableRecording }
    let path = url.path(percentEncoded: false)
    guard !path.isEmpty else { throw HexTranscriberError.unreadableRecording }
    var isDirectory: ObjCBool = false
    guard
      FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
      !isDirectory.boolValue,
      FileManager.default.isReadableFile(atPath: path)
    else {
      throw HexTranscriberError.unreadableRecording
    }
    return path
  }

  private struct ProcessResult {
    let status: Int32
    let output: Data
  }

  private static func runTranscription(of path: String, model: String) async throws
    -> ProcessResult
  {
    let outputPipe = Pipe()
    let errorPipe = Pipe()
    let controller = ProcessController(
      executableURL: executableURL,
      arguments: [
        "transcribe", path, "--model", model, "--language", "en", "--json",
      ],
      outputPipe: outputPipe,
      errorPipe: errorPipe,
      terminationGracePeriod: terminationGracePeriod)

    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      do {
        try controller.launch()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw HexTranscriberError.launchFailed
      }

      let outputHandle = outputPipe.fileHandleForReading
      let errorHandle = errorPipe.fileHandleForReading
      let outputTask = Task { try await readAll(outputHandle) }
      let errorTask = Task { await drain(errorHandle) }

      let wait = await waitForExit(of: controller)
      let output = (try? await outputTask.value) ?? Data()
      await errorTask.value

      if Task.isCancelled { throw CancellationError() }
      if wait.timedOut { throw HexTranscriberError.timedOut }
      guard let status = wait.status else { throw HexTranscriberError.failed }
      return ProcessResult(status: status, output: output)
    } onCancel: {
      controller.terminate()
    }
  }

  private struct WaitOutcome {
    let status: Int32?
    let timedOut: Bool
  }

  private enum WaitEvent: Sendable {
    case exited(Int32)
    case timedOut
    case timerStopped
  }

  private static func waitForExit(of controller: ProcessController) async -> WaitOutcome {
    var status: Int32?
    var timedOut = false
    let timeout = timeout

    await withTaskGroup(of: WaitEvent.self) { group in
      group.addTask {
        .exited(await controller.waitForExit())
      }
      group.addTask {
        do {
          try await Task.sleep(for: timeout)
          return .timedOut
        } catch {
          return .timerStopped
        }
      }

      while let event = await group.next() {
        switch event {
        case .exited(let exitStatus):
          if status == nil { status = exitStatus }
          group.cancelAll()
        case .timedOut:
          if status == nil, !timedOut {
            timedOut = true
            controller.terminate()
          }
          group.cancelAll()
        case .timerStopped:
          break
        }
      }
    }

    return WaitOutcome(status: status, timedOut: timedOut)
  }

  private static func readAll(_ handle: FileHandle) async throws -> Data {
    var data = Data()
    for try await byte in handle.bytes {
      data.append(byte)
    }
    return data
  }

  private static func drain(_ handle: FileHandle) async {
    do {
      for try await _ in handle.bytes {}
    } catch {}
  }

  private struct Reply: Decodable {
    let version: Int
    let status: String
    let text: String?
    let code: String?
  }

  private static func transcript(from result: ProcessResult) throws -> String {
    guard let reply = try? JSONDecoder().decode(Reply.self, from: result.output) else {
      throw result.status == 0 ? HexTranscriberError.invalidResponse : HexTranscriberError.failed
    }
    guard reply.version == replyVersion else {
      throw HexTranscriberError.invalidResponse
    }
    if reply.status == "error" {
      throw error(forCode: reply.code)
    }
    guard reply.status == "transcript" else {
      throw HexTranscriberError.invalidResponse
    }
    guard result.status == 0, let text = reply.text else {
      throw HexTranscriberError.failed
    }
    let transcript = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !transcript.isEmpty else {
      throw HexTranscriberError.noSpeech
    }
    return transcript
  }

  private static func error(forCode code: String?) -> HexTranscriberError {
    switch code {
    case "busy":
      .busy
    case "no-speech":
      .noSpeech
    case "unsupported":
      .unreadableRecording
    case "model-unavailable", "unknown-model":
      .modelUnavailable
    case "resource-exhausted":
      .recordingTooLong
    default:
      .failed
    }
  }

  private final class ProcessController: @unchecked Sendable {
    let process = Process()
    private let lock = NSLock()
    private let terminationGracePeriod: TimeInterval
    private var launched = false
    private var exited = false
    private var stopRequested = false
    private var terminationSent = false
    private var exitStatus: Int32?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []

    init(
      executableURL: URL, arguments: [String], outputPipe: Pipe, errorPipe: Pipe,
      terminationGracePeriod: TimeInterval
    ) {
      self.terminationGracePeriod = terminationGracePeriod
      process.executableURL = executableURL
      process.arguments = arguments
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = outputPipe
      process.standardError = errorPipe
      process.terminationHandler = { [weak self] process in
        self?.didExit(process.terminationStatus)
      }
    }

    func launch() throws {
      lock.lock()
      defer { lock.unlock() }
      guard !stopRequested, !Task.isCancelled else { throw CancellationError() }
      try process.run()
      launched = true
    }

    func waitForExit() async -> Int32 {
      await withCheckedContinuation { (continuation: CheckedContinuation<Int32, Never>) in
        lock.lock()
        if let exitStatus {
          lock.unlock()
          continuation.resume(returning: exitStatus)
        } else {
          exitWaiters.append(continuation)
          lock.unlock()
        }
      }
    }

    func terminate() {
      lock.lock()
      stopRequested = true
      guard launched, !exited, !terminationSent else {
        lock.unlock()
        return
      }
      terminationSent = true
      lock.unlock()

      process.terminate()
      let deadline = DispatchTime.now() + terminationGracePeriod
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) { [weak self] in
        self?.forceKillIfNeeded()
      }
    }

    private func forceKillIfNeeded() {
      lock.lock()
      guard launched, !exited, terminationSent, process.isRunning else {
        lock.unlock()
        return
      }
      let pid = process.processIdentifier
      lock.unlock()
      _ = kill(pid, SIGKILL)
    }

    private func didExit(_ status: Int32) {
      lock.lock()
      guard !exited else {
        lock.unlock()
        return
      }
      exited = true
      exitStatus = status
      let waiters = exitWaiters
      exitWaiters.removeAll()
      lock.unlock()
      for waiter in waiters {
        waiter.resume(returning: status)
      }
    }
  }
}
