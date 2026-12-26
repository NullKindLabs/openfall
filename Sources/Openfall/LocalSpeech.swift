#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Dispatch
import Foundation
#if os(macOS)
  import IOKit.ps
#endif
import Observation

// MARK: - Errors

enum SpeechError: LocalizedError, Equatable, Sendable {
  case helperUnavailable
  case workerUnavailable
  case sandboxUnavailable
  case unreadableRecording
  case unsupportedRecordingFormat(String)
  case recordingTooLong
  case busy
  case noSpeech
  case modelUnavailable(String)
  case invalidModel(String)
  case downloadFailed(String)
  case downloadNotAllowed
  case timedOut
  case launchFailed
  case failed(String)
  case invalidResponse
  case outputLimitExceeded
  case cancelled

  var errorDescription: String? {
    switch self {
    case .helperUnavailable:
      "The bundled Windwake speech helper is missing or invalid. Reinstall Windwake or continue by typing."
    case .workerUnavailable:
      "The bundled whisper-cli speech worker is missing or invalid. Reinstall Windwake or continue by typing."
    case .sandboxUnavailable:
      "Local speech network isolation is unavailable on this system, so transcription was not started."
    case .unreadableRecording:
      "The recording couldn’t be read. Try again with a supported 16 kHz mono WAV file."
    case .unsupportedRecordingFormat(let detail):
      "Unsupported audio format: \(detail)"
    case .recordingTooLong:
      "The recording is too long or large to transcribe locally. Try a shorter recording."
    case .busy:
      "Local transcription is already running. Wait a moment or cancel it, then try again."
    case .noSpeech:
      "No speech was detected in the recording. Try again and speak clearly."
    case .modelUnavailable(let id):
      if id.isEmpty {
        "No local speech model is installed. Download Whisper Small in Voice settings, or keep typing."
      } else {
        "Speech model “\(id)” isn’t installed or failed verification. Install or re-verify it in Voice settings."
      }
    case .invalidModel(let detail):
      "The model file couldn’t be imported: \(detail)"
    case .downloadFailed(let detail):
      detail.isEmpty ? "Model download failed. Try again." : "Model download failed: \(detail)"
    case .downloadNotAllowed:
      "Only curated speech models from the signed Afterquill catalog can be downloaded."
    case .timedOut:
      "Local transcription timed out. Try a shorter recording or cancel and try again."
    case .launchFailed:
      "Windwake couldn’t start local transcription. Try again."
    case .failed(let detail):
      detail.isEmpty ? "Local transcription failed. Try again." : detail
    case .invalidResponse:
      "The local speech helper returned an unexpected response."
    case .outputLimitExceeded:
      "The local speech helper produced too much output and was stopped."
    case .cancelled:
      "Transcription was canceled."
    }
  }
}

// MARK: - Models & Readiness

enum SpeechModelSource: String, Codable, Equatable, Sendable {
  case curated
  case imported

  var label: String {
    switch self {
    case .curated: "Curated catalog"
    case .imported: "Imported file"
    }
  }
}

struct SpeechModelDescriptor: Identifiable, Codable, Equatable, Sendable {
  let id: String
  let displayName: String
  let modelVersion: String
  let source: SpeechModelSource
  let languages: [String]
  let downloadSizeBytes: UInt64
  let requiredStorageBytes: UInt64
  let licenseName: String
  let licenseURL: String?
  let sourceURL: String?
  let statusNote: String?
  let isDefault: Bool
  let isInstalled: Bool
  let installedAtUnix: UInt64?
  let verifiedAtUnix: UInt64?
  let totalSizeBytes: UInt64?
  let fileSHA256: String?
  let isCompatible: Bool
  let isVerified: Bool

  var downloadSizeLabel: String {
    Self.formatBytes(downloadSizeBytes)
  }

  var requiredStorageLabel: String {
    Self.formatBytes(requiredStorageBytes)
  }

  private static func formatBytes(_ bytes: UInt64) -> String {
    guard bytes > 0 else { return "—" }
    if bytes >= 1_000_000_000 {
      return String(format: "%.2f GB", Double(bytes) / 1_000_000_000.0)
    }
    if bytes >= 1_000_000 {
      return String(format: "%.0f MB", Double(bytes) / 1_000_000.0)
    }
    return String(format: "%.0f KB", max(1.0, Double(bytes) / 1_000.0))
  }
}

struct SpeechTranscript: Equatable, Sendable {
  let text: String
  let modelID: String
  let requestedLanguage: String
  let detectedLanguage: String?
  let workerElapsedMs: UInt64?
  let totalElapsedMs: UInt64?
  let isUncertain: Bool
  let uncertaintyReasons: [String]
}

enum SpeechReadiness: Equatable, Sendable {
  case ready(installedCount: Int, activeModelID: String)
  case missingHelper(String)
  case missingWorker(String)
  case sandboxUnavailable(String)
  case noModelInstalled
  case selectedModelMissing(String)

  var isReady: Bool {
    if case .ready = self { return true }
    return false
  }

  var statusLabel: String {
    switch self {
    case .ready: "Ready"
    case .missingHelper: "Helper missing"
    case .missingWorker: "Worker missing"
    case .sandboxUnavailable: "Isolation unavailable"
    case .noModelInstalled: "No model"
    case .selectedModelMissing: "Model missing"
    }
  }

  var detail: String {
    switch self {
    case .ready(let count, let modelID):
      count == 1
        ? "Local speech is ready using \(modelID)."
        : "Local speech is ready (\(count) models installed; active: \(modelID))."
    case .missingHelper(let reason):
      reason
    case .missingWorker(let reason):
      reason
    case .sandboxUnavailable(let reason):
      reason
    case .noModelInstalled:
      "Install a local speech model in Voice settings to turn speech into text. Typing works without one."
    case .selectedModelMissing(let id):
      "Previously selected model “\(id)” isn’t installed. Choose another installed model or install it again."
    }
  }
}

struct SpeechCatalogSnapshot: Equatable, Sendable {
  let catalogModels: [SpeechModelDescriptor]
  let installedModels: [SpeechModelDescriptor]
  let dataRoot: String
}

// MARK: - Bundle & Runtime Discovery

struct SpeechRuntimePaths: Equatable, Sendable {
  let rootURL: URL
  let helperURL: URL
  let workerURL: URL
  let warmHelperURL: URL?
  let manifestURL: URL?

  static let helperBinaryName = "hewn"
  static let workerBinaryName = "whisper-cli"
  static let warmHelperBinaryName = "hewn-whisper-helper"
  static let manifestFileName = "manifest.json"

  /// Strict bundle-only lookup at `<bundle>/Contents/Resources/speech/`.
  /// Never consults PATH, Homebrew, developer checkouts, `/Applications/Hex.app`, or
  /// `/Applications/Afterquill.app`.
  static func bundleDefault(bundle: Bundle = .main) -> SpeechRuntimePaths {
    let base: URL
    if let resourceURL = bundle.resourceURL {
      base = resourceURL.appendingPathComponent("speech", isDirectory: true)
    } else {
      base = bundle.bundleURL
        .appendingPathComponent("Contents/Resources/speech", isDirectory: true)
    }
    return resolve(in: base)
  }

  static func resolve(in directory: URL) -> SpeechRuntimePaths {
    let helper = directory.appendingPathComponent(helperBinaryName, isDirectory: false)
    let worker = directory.appendingPathComponent(workerBinaryName, isDirectory: false)
    let warm = directory.appendingPathComponent(warmHelperBinaryName, isDirectory: false)
    let manifest = directory.appendingPathComponent(manifestFileName, isDirectory: false)
    let warmURL = FileManager.default.fileExists(atPath: warm.path) ? warm : nil
    let manifestURL = FileManager.default.fileExists(atPath: manifest.path) ? manifest : nil
    return SpeechRuntimePaths(
      rootURL: directory,
      helperURL: helper,
      workerURL: worker,
      warmHelperURL: warmURL,
      manifestURL: manifestURL
    )
  }

  /// Windwake-owned local speech data directory (models, blobs, records, private temp dir).
  /// Never shares state with Hex or a standalone Afterquill desktop app.
  static func defaultDataDirectory(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> URL {
    let effectiveID: String
    if let id = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
      effectiveID = id
    } else {
      effectiveID = "app.openfall.desktop"
    }
    #if os(macOS)
      let base =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support", isDirectory: true)
    #else
      let envXDG = ProcessInfo.processInfo.environment["XDG_DATA_HOME"]
      let base: URL
      if let envXDG, !envXDG.isEmpty {
        base = URL(fileURLWithPath: envXDG, isDirectory: true)
      } else {
        base = FileManager.default.homeDirectoryForCurrentUser
          .appendingPathComponent(".local/share", isDirectory: true)
      }
    #endif
    return base
      .appendingPathComponent(effectiveID, isDirectory: true)
      .appendingPathComponent("speech", isDirectory: true)
  }

  /// Validates that both helper and worker are non-empty, regular, non-symlink, executable,
  /// non-group/world-writable files residing inside `rootURL`, and checks OS sandbox wrapper
  /// availability when `requireSandbox` is true.
  func validate(requireSandbox: Bool = true) -> SpeechReadiness? {
    let rootPath = rootURL.path(percentEncoded: false)
    let canonicalRoot = rootURL.resolvingSymlinksInPath().path(percentEncoded: false)
    var rootStat = stat()
    guard lstat(rootPath, &rootStat) == 0,
      (rootStat.st_mode & S_IFMT) == S_IFDIR || (rootStat.st_mode & S_IFMT) == S_IFLNK
    else {
      return .missingHelper("Bundled speech runtime directory is missing. Reinstall Windwake or continue by typing.")
    }
    var canonicalRootStat = stat()
    guard lstat(canonicalRoot, &canonicalRootStat) == 0,
      (canonicalRootStat.st_mode & S_IFMT) == S_IFDIR
    else {
      return .missingHelper("Bundled speech runtime directory isn’t accessible.")
    }

    if let problem = Self.validateExecutable(
      helperURL, withinCanonicalRoot: canonicalRoot, label: "Windwake speech helper")
    {
      return .missingHelper(problem)
    }
    if let problem = Self.validateExecutable(
      workerURL, withinCanonicalRoot: canonicalRoot, label: "whisper-cli worker")
    {
      return .missingWorker(problem)
    }
    if requireSandbox, let sandboxProblem = Self.validateSandboxWrapper() {
      return .sandboxUnavailable(sandboxProblem)
    }
    return nil
  }

  private static func validateExecutable(
    _ url: URL, withinCanonicalRoot canonicalRoot: String, label: String
  ) -> String? {
    let path = url.path(percentEncoded: false)
    var info = stat()
    guard lstat(path, &info) == 0 else {
      return "\(label) isn’t bundled at the expected location. Reinstall Windwake or continue by typing."
    }
    let fileType = info.st_mode & S_IFMT
    guard fileType != S_IFLNK else {
      return "\(label) cannot be a symbolic link."
    }
    guard fileType == S_IFREG else {
      return "\(label) isn’t a regular file."
    }
    guard info.st_size > 0 else {
      return "\(label) is empty."
    }
    guard (info.st_mode & 0o111) != 0 else {
      return "\(label) isn’t executable."
    }
    guard (info.st_mode & 0o022) == 0 else {
      return "\(label) must not be group- or world-writable."
    }
    let canonical = url.resolvingSymlinksInPath().path(percentEncoded: false)
    let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
    guard canonical.hasPrefix(prefix) else {
      return "\(label) resolves outside Windwake’s bundled speech directory."
    }
    return nil
  }

  private static func validateSandboxWrapper() -> String? {
    #if os(macOS)
      let wrapper = "/usr/bin/sandbox-exec"
      var info = stat()
      guard lstat(wrapper, &info) == 0,
        (info.st_mode & S_IFMT) == S_IFREG,
        (info.st_mode & 0o111) != 0
      else {
        return "macOS sandbox-exec is unavailable; refusing to start an unisolated speech worker."
      }
      return nil
    #elseif os(Linux)
      let candidates = ["/usr/bin/bwrap", "/bin/bwrap"]
      for candidate in candidates {
        var info = stat()
        if lstat(candidate, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          (info.st_mode & 0o111) != 0,
          info.st_uid == 0,
          (info.st_mode & 0o022) == 0
        {
          return nil
        }
      }
      return "bubblewrap (bwrap) isn’t installed; install bubblewrap for network-isolated local speech."
    #else
      return "OS network isolation for local speech workers isn’t available on this platform."
    #endif
  }
}

// MARK: - Legacy Hex Preference Migration

enum SpeechPreferencesMigration {
  static let legacyParakeetKey = "usesParakeet"
  static let selectedModelKey = "windwake.speech.modelID"
  static let migrationDoneKey = "windwake.speech.migratedFromHex"
  static let migrationNoticeDismissedKey = "windwake.speech.hexMigrationDismissed"

  static let noticeText =
    "Windwake replaced Hex with a bundled local speech runtime. Legacy Whisper Turbo and Parakeet preferences were retired. Install Whisper Small (190 MB) in Voice settings or import a local model; typing works without it."

  /// Retires the legacy Hex-specific `usesParakeet` key without mapping it to a nonexistent model.
  /// Returns the user-facing migration notice until the user explicitly dismisses it.
  @discardableResult
  static func run(defaults: UserDefaults = .standard) -> String? {
    if defaults.object(forKey: legacyParakeetKey) != nil {
      defaults.removeObject(forKey: legacyParakeetKey)
      defaults.set(true, forKey: migrationDoneKey)
      defaults.set(false, forKey: migrationNoticeDismissedKey)
    }
    guard defaults.bool(forKey: migrationDoneKey),
      !defaults.bool(forKey: migrationNoticeDismissedKey)
    else {
      return nil
    }
    return noticeText
  }

  static func dismiss(defaults: UserDefaults = .standard) {
    defaults.set(true, forKey: migrationNoticeDismissedKey)
  }
}

// MARK: - WAV Format Validator

enum SpeechWAVValidator {
  static let requiredSampleRate: UInt32 = 16_000
  static let requiredChannels: UInt16 = 1
  static let requiredBitsPerSample: UInt16 = 16
  static let requiredBlockAlign: UInt16 = 2
  static let requiredByteRate: UInt32 = 32_000
  static let maxDurationSeconds: Double = 65.0
  static let maxFileBytes: UInt64 = 4 * 1024 * 1024  // 4 MiB ceiling (> 65 s of 16 kHz mono PCM)

  struct Info: Equatable, Sendable {
    let dataBytes: UInt32
    let durationSeconds: Double
    let fileBytes: UInt64
    let hadExtraChunks: Bool
  }

  /// Validates both Windwake WAV shapes:
  /// 1. Minimal 44-byte RIFF/WAVE PCM 16 kHz mono 16-bit (`SpeechSegmenter.wav`).
  /// 2. Chunked RIFF/WAVE PCM 16 kHz mono 16-bit with extra chunks like `FLLR`, `JUNK`, `LIST`,
  ///    `fact`, `INFO`, or `PEAK` (`AVAudioRecorder`, `say --file-format=WAVE --data-format=LEI16@16000`).
  @discardableResult
  static func validateFile(at url: URL) throws -> Info {
    guard url.isFileURL else { throw SpeechError.unreadableRecording }
    let path = url.path(percentEncoded: false)
    guard !path.isEmpty else { throw SpeechError.unreadableRecording }

    var info = stat()
    guard lstat(path, &info) == 0 else {
      throw SpeechError.unreadableRecording
    }
    let kind = info.st_mode & S_IFMT
    guard kind == S_IFREG else {
      throw SpeechError.unreadableRecording
    }
    let fileBytes = UInt64(max(0, info.st_size))
    guard fileBytes >= 44 else {
      throw SpeechError.unsupportedRecordingFormat("File is too small to be a valid WAV recording.")
    }
    guard fileBytes <= maxFileBytes else {
      throw SpeechError.recordingTooLong
    }

    let handle: FileHandle
    do {
      handle = try FileHandle(forReadingFrom: url)
    } catch {
      throw SpeechError.unreadableRecording
    }
    defer { try? handle.close() }

    guard let header = try? handle.read(upToCount: 12), header.count == 12 else {
      throw SpeechError.unreadableRecording
    }
    let bytes = [UInt8](header)
    guard ascii(bytes, 0..<4) == "RIFF", ascii(bytes, 8..<12) == "WAVE" else {
      throw SpeechError.unsupportedRecordingFormat("Expected a RIFF/WAVE file.")
    }
    let riffSize = UInt64(readUInt32LE(bytes, 4))
    guard riffSize >= 36, riffSize + 8 <= fileBytes else {
      throw SpeechError.unsupportedRecordingFormat("WAV header length is invalid or truncated.")
    }
    let waveEnd = riffSize + 8
    var offset: UInt64 = 12
    var sawFmt = false
    var sawData = false
    var dataBytes: UInt32 = 0
    var hadExtraChunks = false

    while offset + 8 <= waveEnd {
      do {
        try handle.seek(toOffset: offset)
      } catch {
        throw SpeechError.unreadableRecording
      }
      guard let chunkHeaderData = try? handle.read(upToCount: 8), chunkHeaderData.count == 8 else {
        throw SpeechError.unsupportedRecordingFormat("Truncated WAV chunk header.")
      }
      let chunkHeader = [UInt8](chunkHeaderData)
      let chunkID = ascii(chunkHeader, 0..<4)
      let chunkSize = UInt64(readUInt32LE(chunkHeader, 4))
      let payloadStart = offset + 8
      guard payloadStart <= waveEnd, chunkSize <= waveEnd - payloadStart else {
        throw SpeechError.unsupportedRecordingFormat("WAV chunk extends past the end of the file.")
      }

      if chunkID == "fmt " {
        guard !sawFmt else {
          throw SpeechError.unsupportedRecordingFormat("Duplicate WAV format chunk.")
        }
        guard chunkSize >= 16, chunkSize <= 4096 else {
          throw SpeechError.unsupportedRecordingFormat("Invalid WAV format chunk size.")
        }
        guard let fmtData = try? handle.read(upToCount: 16), fmtData.count == 16 else {
          throw SpeechError.unsupportedRecordingFormat("Truncated WAV format chunk.")
        }
        let fmt = [UInt8](fmtData)
        let audioFormat = readUInt16LE(fmt, 0)
        let channels = readUInt16LE(fmt, 2)
        let sampleRate = readUInt32LE(fmt, 4)
        let byteRate = readUInt32LE(fmt, 8)
        let blockAlign = readUInt16LE(fmt, 12)
        let bitsPerSample = readUInt16LE(fmt, 14)
        guard audioFormat == 1 else {
          throw SpeechError.unsupportedRecordingFormat("Expected uncompressed PCM audio.")
        }
        guard channels == requiredChannels else {
          throw SpeechError.unsupportedRecordingFormat("Expected mono (1-channel) audio.")
        }
        guard sampleRate == requiredSampleRate else {
          throw SpeechError.unsupportedRecordingFormat("Expected a 16 kHz sample rate.")
        }
        guard bitsPerSample == requiredBitsPerSample else {
          throw SpeechError.unsupportedRecordingFormat("Expected 16-bit PCM samples.")
        }
        guard blockAlign == requiredBlockAlign, byteRate == requiredByteRate else {
          throw SpeechError.unsupportedRecordingFormat("WAV sample layout doesn’t match 16 kHz mono 16-bit PCM.")
        }
        sawFmt = true
      } else if chunkID == "data" {
        guard !sawData else {
          throw SpeechError.unsupportedRecordingFormat("Duplicate WAV audio data chunk.")
        }
        guard chunkSize > 0, chunkSize % UInt64(requiredBlockAlign) == 0 else {
          throw SpeechError.unsupportedRecordingFormat("WAV audio data is empty or incomplete.")
        }
        dataBytes = UInt32(chunkSize)
        sawData = true
      } else {
        hadExtraChunks = true
      }

      // Chunks are padded to an even byte boundary per RIFF spec.
      let padded = chunkSize + (chunkSize & 1)
      guard padded <= waveEnd - payloadStart || payloadStart + chunkSize == waveEnd else {
        throw SpeechError.unsupportedRecordingFormat("WAV chunk padding exceeds the file length.")
      }
      offset = payloadStart + padded
    }

    guard sawFmt, sawData else {
      throw SpeechError.unsupportedRecordingFormat("WAV file is missing required format or audio data chunks.")
    }
    let duration = Double(dataBytes) / Double(requiredByteRate)
    guard duration <= maxDurationSeconds else {
      throw SpeechError.recordingTooLong
    }
    return Info(
      dataBytes: dataBytes,
      durationSeconds: duration,
      fileBytes: fileBytes,
      hadExtraChunks: hadExtraChunks
    )
  }

  private static func ascii(_ bytes: [UInt8], _ range: Range<Int>) -> String {
    String(bytes: bytes[range], encoding: .ascii) ?? ""
  }

  private static func readUInt16LE(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
  }

  private static func readUInt32LE(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }
}

// MARK: - Private Temp Files

enum SpeechTempFiles {
  static func createPrivateDirectory(prefix: String = "WindwakeSpeech") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(
      at: dir,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    return dir
  }

  static func writePrivateWAV(_ data: Data, in directory: URL, name: String = "phrase.wav") throws -> URL {
    let file = directory.appendingPathComponent(name, isDirectory: false)
    let created = FileManager.default.createFile(
      atPath: file.path(percentEncoded: false),
      contents: nil,
      attributes: [.posixPermissions: 0o600]
    )
    guard created else {
      throw SpeechError.unreadableRecording
    }
    let handle = try FileHandle(forWritingTo: file)
    defer { try? handle.close() }
    try handle.write(contentsOf: data)
    return file
  }

  static func removeIfPresent(_ url: URL?) {
    guard let url else { return }
    try? FileManager.default.removeItem(at: url)
  }
}

// MARK: - Concurrency Gate & Bounded Process-Group Runner

final class SpeechBusyGate: @unchecked Sendable {
  static let shared = SpeechBusyGate()
  private let lock = NSLock()
  private var isLocked = false

  func tryAcquire() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !isLocked else { return false }
    isLocked = true
    return true
  }

  func release() {
    lock.lock()
    isLocked = false
    lock.unlock()
  }
}

struct SpeechProcessResult: Sendable {
  let exitStatus: Int32
  let stdout: Data
  let stderr: Data
  let outputLimitExceeded: Bool
}

enum SpeechProcessRunner {
  static let maxStdoutBytes = 1_048_576  // 1 MiB
  static let maxStderrBytes = 262_144    // 256 KiB
  static let defaultGracePeriod: TimeInterval = 2.0

  static func minimalEnvironment(
    workerPath: String,
    dataDirectory: URL,
    tempDirectory: URL
  ) -> [String: String] {
    [
      "PATH": "/usr/bin:/bin",
      "LC_ALL": "C",
      "HOME": dataDirectory.path(percentEncoded: false),
      "TMPDIR": tempDirectory.path(percentEncoded: false),
      "HEWN_DATA_DIR": dataDirectory.path(percentEncoded: false),
      "HEWN_WHISPER_CLI": workerPath,
    ]
  }

  static func run(
    executableURL: URL,
    arguments: [String],
    environment: [String: String],
    timeout: Duration,
    gracePeriod: TimeInterval = defaultGracePeriod,
    maxStdoutBytes: Int = maxStdoutBytes,
    maxStderrBytes: Int = maxStderrBytes,
    onStderrLine: (@Sendable (String) -> Void)? = nil
  ) async throws -> SpeechProcessResult {
    let controller = ProcessGroupController(
      executablePath: executableURL.path(percentEncoded: false),
      arguments: arguments,
      environment: environment,
      gracePeriod: gracePeriod,
      maxStdoutBytes: maxStdoutBytes,
      maxStderrBytes: maxStderrBytes,
      onStderrLine: onStderrLine
    )

    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      do {
        try controller.spawn()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw SpeechError.launchFailed
      }

      let outcome = await waitForExit(controller: controller, timeout: timeout)
      if Task.isCancelled {
        throw CancellationError()
      }
      if outcome.outputLimitExceeded {
        throw SpeechError.outputLimitExceeded
      }
      if outcome.timedOut {
        throw SpeechError.timedOut
      }
      guard let status = outcome.exitStatus else {
        throw SpeechError.failed("The local speech helper exited unexpectedly.")
      }
      return SpeechProcessResult(
        exitStatus: status,
        stdout: outcome.stdout,
        stderr: outcome.stderr,
        outputLimitExceeded: false
      )
    } onCancel: {
      controller.terminate()
    }
  }

  private enum WaitEvent: Sendable {
    case exited(Int32)
    case timedOut
    case timerStopped
  }

  private struct WaitOutcome: Sendable {
    let exitStatus: Int32?
    let timedOut: Bool
    let outputLimitExceeded: Bool
    let stdout: Data
    let stderr: Data
  }

  private static func waitForExit(
    controller: ProcessGroupController,
    timeout: Duration
  ) async -> WaitOutcome {
    var status: Int32?
    var timedOut = false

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

    let snapshot = await controller.waitForOutputDrain(timeoutSeconds: 1.0)
    return WaitOutcome(
      exitStatus: status,
      timedOut: timedOut,
      outputLimitExceeded: snapshot.outputLimitExceeded,
      stdout: snapshot.stdout,
      stderr: snapshot.stderr
    )
  }

  private final class ProcessGroupController: @unchecked Sendable {
    private let executablePath: String
    private let arguments: [String]
    private let environment: [String: String]
    private let gracePeriod: TimeInterval
    private let maxStdoutBytes: Int
    private let maxStderrBytes: Int
    private let onStderrLine: (@Sendable (String) -> Void)?

    private let lock = NSLock()
    private var pid: pid_t = 0
    private var spawned = false
    private var reaped = false
    private var stopRequested = false
    private var terminationSent = false
    private var exitStatus: Int32?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []

    private var stdoutData = Data()
    private var stderrData = Data()
    private var stdoutDone = false
    private var stderrDone = false
    private var outputLimitExceeded = false
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    init(
      executablePath: String,
      arguments: [String],
      environment: [String: String],
      gracePeriod: TimeInterval,
      maxStdoutBytes: Int,
      maxStderrBytes: Int,
      onStderrLine: (@Sendable (String) -> Void)?
    ) {
      self.executablePath = executablePath
      self.arguments = arguments
      self.environment = environment
      self.gracePeriod = gracePeriod
      self.maxStdoutBytes = maxStdoutBytes
      self.maxStderrBytes = maxStderrBytes
      self.onStderrLine = onStderrLine
    }

    func spawn() throws {
      lock.lock()
      if stopRequested || Task.isCancelled {
        lock.unlock()
        throw CancellationError()
      }

      var stdoutFDs: [Int32] = [0, 0]
      var stderrFDs: [Int32] = [0, 0]
      guard pipe(&stdoutFDs) == 0 else {
        lock.unlock()
        throw SpeechError.launchFailed
      }
      guard pipe(&stderrFDs) == 0 else {
        close(stdoutFDs[0])
        close(stdoutFDs[1])
        lock.unlock()
        throw SpeechError.launchFailed
      }

      _ = fcntl(stdoutFDs[0], F_SETFD, FD_CLOEXEC)
      _ = fcntl(stderrFDs[0], F_SETFD, FD_CLOEXEC)

      var fileActions: posix_spawn_file_actions_t? = nil
      posix_spawn_file_actions_init(&fileActions)
      defer { posix_spawn_file_actions_destroy(&fileActions) }

      posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
      posix_spawn_file_actions_adddup2(&fileActions, stdoutFDs[1], STDOUT_FILENO)
      posix_spawn_file_actions_adddup2(&fileActions, stderrFDs[1], STDERR_FILENO)
      if stdoutFDs[0] != STDOUT_FILENO && stdoutFDs[0] != STDERR_FILENO {
        posix_spawn_file_actions_addclose(&fileActions, stdoutFDs[0])
      }
      if stdoutFDs[1] != STDOUT_FILENO && stdoutFDs[1] != STDERR_FILENO {
        posix_spawn_file_actions_addclose(&fileActions, stdoutFDs[1])
      }
      if stderrFDs[0] != STDOUT_FILENO && stderrFDs[0] != STDERR_FILENO {
        posix_spawn_file_actions_addclose(&fileActions, stderrFDs[0])
      }
      if stderrFDs[1] != STDOUT_FILENO && stderrFDs[1] != STDERR_FILENO {
        posix_spawn_file_actions_addclose(&fileActions, stderrFDs[1])
      }

      var attrs: posix_spawnattr_t? = nil
      posix_spawnattr_init(&attrs)
      defer { posix_spawnattr_destroy(&attrs) }
      // Start the child as the leader of its own process group so cancel/timeout signals reach
      // sandbox-exec/bwrap, whisper-cli, and any grandchild workers together.
      posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP))
      posix_spawnattr_setpgroup(&attrs, 0)

      let argvStrings = [executablePath] + arguments
      var argv: [UnsafeMutablePointer<CChar>?] = argvStrings.map { strdup($0) }
      argv.append(nil)
      var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") }
      envp.append(nil)
      defer {
        for ptr in argv { if let ptr { free(ptr) } }
        for ptr in envp { if let ptr { free(ptr) } }
      }

      var childPID: pid_t = 0
      let rc = posix_spawn(&childPID, executablePath, &fileActions, &attrs, argv, envp)
      close(stdoutFDs[1])
      close(stderrFDs[1])

      guard rc == 0, childPID > 0 else {
        close(stdoutFDs[0])
        close(stderrFDs[0])
        lock.unlock()
        throw SpeechError.launchFailed
      }

      pid = childPID
      spawned = true
      lock.unlock()

      startStdoutReader(fd: stdoutFDs[0])
      startStderrReader(fd: stderrFDs[0])
      startWaiter(childPID: childPID)
    }

    func waitForExit() async -> Int32 {
      await withCheckedContinuation { continuation in
        let status: Int32? = lock.withLock { () -> Int32? in
          if let exitStatus { return exitStatus }
          exitWaiters.append(continuation)
          return nil
        }
        if let status {
          continuation.resume(returning: status)
        }
      }
    }

    func waitForOutputDrain(timeoutSeconds: TimeInterval) async -> (
      stdout: Data, stderr: Data, outputLimitExceeded: Bool
    ) {
      let alreadyDone = lock.withLock { stdoutDone && stderrDone }
      if !alreadyDone {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          let shouldResume: Bool = lock.withLock {
            if stdoutDone && stderrDone { return true }
            drainWaiters.append(continuation)
            return false
          }
          if shouldResume {
            continuation.resume()
          } else {
            DispatchQueue.global(qos: .utility).asyncAfter(
              deadline: .now() + timeoutSeconds
            ) { [weak self] in
              self?.releaseDrainWaiters()
            }
          }
        }
      }
      return lock.withLock { () -> (stdout: Data, stderr: Data, outputLimitExceeded: Bool) in
        (stdout: stdoutData, stderr: stderrData, outputLimitExceeded: outputLimitExceeded)
      }
    }

    func terminate(immediateKill: Bool = false) {
      lock.lock()
      stopRequested = true
      guard spawned, !reaped, pid > 0 else {
        lock.unlock()
        return
      }
      let targetPGID = -pid
      if immediateKill {
        terminationSent = true
        lock.unlock()
        _ = kill(targetPGID, SIGKILL)
        return
      }
      guard !terminationSent else {
        lock.unlock()
        return
      }
      terminationSent = true
      lock.unlock()

      _ = kill(targetPGID, SIGTERM)
      let deadline = DispatchTime.now() + gracePeriod
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) { [weak self] in
        self?.forceKillIfNeeded()
      }
    }

    private func forceKillIfNeeded() {
      lock.lock()
      guard spawned, !reaped, pid > 0 else {
        lock.unlock()
        return
      }
      let targetPGID = -pid
      lock.unlock()
      _ = kill(targetPGID, SIGKILL)
    }

    private func startWaiter(childPID: pid_t) {
      DispatchQueue.global(qos: .utility).async { [weak self] in
        var rawStatus: Int32 = 0
        while waitpid(childPID, &rawStatus, 0) == -1 {
          if errno != EINTR {
            rawStatus = -1
            break
          }
        }
        let decoded = Self.decodeWaitStatus(rawStatus)
        self?.didReap(childPID: childPID, status: decoded)
      }
    }

    private func didReap(childPID: pid_t, status: Int32) {
      lock.lock()
      guard !reaped else {
        lock.unlock()
        return
      }
      let shouldKillStragglers = stopRequested || terminationSent
      reaped = true
      exitStatus = status
      let waiters = exitWaiters
      exitWaiters.removeAll()
      lock.unlock()

      if shouldKillStragglers && childPID > 0 {
        // Ensure no grandchild worker remains in the group after cancellation/timeout.
        _ = kill(-childPID, SIGKILL)
      }
      for waiter in waiters {
        waiter.resume(returning: status)
      }
    }

    private func startStdoutReader(fd: Int32) {
      DispatchQueue.global(qos: .utility).async { [weak self] in
        defer {
          close(fd)
          self?.markReaderDone(isStdout: true)
        }
        guard let self else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
          let count = read(fd, &buffer, buffer.count)
          if count > 0 {
            self.lock.lock()
            if self.stdoutData.count + count > self.maxStdoutBytes {
              self.outputLimitExceeded = true
              self.lock.unlock()
              self.terminate(immediateKill: true)
              return
            }
            self.stdoutData.append(contentsOf: buffer[0..<count])
            self.lock.unlock()
          } else if count == 0 {
            return
          } else if errno != EINTR {
            return
          }
        }
      }
    }

    private func startStderrReader(fd: Int32) {
      DispatchQueue.global(qos: .utility).async { [weak self] in
        defer {
          close(fd)
          self?.markReaderDone(isStdout: false)
        }
        guard let self else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var lineBuffer = Data()
        while true {
          let count = read(fd, &buffer, buffer.count)
          if count > 0 {
            let chunk = Data(buffer[0..<count])
            self.lock.lock()
            let remaining = max(0, self.maxStderrBytes - self.stderrData.count)
            if remaining > 0 {
              self.stderrData.append(chunk.prefix(remaining))
            }
            self.lock.unlock()

            if let onStderrLine = self.onStderrLine {
              lineBuffer.append(chunk)
              if lineBuffer.count > 16_384 {
                lineBuffer.removeAll(keepingCapacity: true)
              }
              while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
                let slice = lineBuffer.prefix(upTo: newlineIndex)
                let line = String(decoding: slice, as: UTF8.self)
                  .trimmingCharacters(in: .whitespacesAndNewlines)
                lineBuffer.removeSubrange(...newlineIndex)
                if !line.isEmpty {
                  onStderrLine(String(line.prefix(240)))
                }
              }
            }
          } else if count == 0 {
            if let onStderrLine = self.onStderrLine, !lineBuffer.isEmpty {
              let line = String(decoding: lineBuffer, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
              if !line.isEmpty {
                onStderrLine(String(line.prefix(240)))
              }
            }
            return
          } else if errno != EINTR {
            return
          }
        }
      }
    }

    private func markReaderDone(isStdout: Bool) {
      lock.lock()
      if isStdout {
        stdoutDone = true
      } else {
        stderrDone = true
      }
      let ready = stdoutDone && stderrDone
      let waiters = ready ? drainWaiters : []
      if ready { drainWaiters.removeAll() }
      lock.unlock()
      for waiter in waiters {
        waiter.resume()
      }
    }

    private func releaseDrainWaiters() {
      lock.lock()
      let waiters = drainWaiters
      drainWaiters.removeAll()
      lock.unlock()
      for waiter in waiters {
        waiter.resume()
      }
    }

    private static func decodeWaitStatus(_ raw: Int32) -> Int32 {
      guard raw >= 0 else { return -1 }
      let signal = raw & 0x7f
      if signal == 0 {
        return (raw >> 8) & 0xff
      }
      if signal != 0x7f {
        return 128 + signal
      }
      return -1
    }
  }
}

// MARK: - Transcriber Protocol & Afterquill Implementation

protocol SpeechTranscribing: Sendable {
  func transcribe(
    wavURL: URL,
    modelID: String,
    language: String,
    timeout: Duration
  ) async throws -> SpeechTranscript
}

final class AfterquillTranscriber: SpeechTranscribing, @unchecked Sendable {
  let runtimePaths: SpeechRuntimePaths
  let dataDirectory: URL
  let requireSandbox: Bool
  let busyGate: SpeechBusyGate

  private static let nonSpeechTokens: Set<String> = [
    "blank_audio", "blank audio", "music", "silence", "inaudible", "no speech", "sound",
  ]

  init(
    runtimePaths: SpeechRuntimePaths = .bundleDefault(),
    dataDirectory: URL = SpeechRuntimePaths.defaultDataDirectory(),
    requireSandbox: Bool = true,
    busyGate: SpeechBusyGate = .shared
  ) {
    self.runtimePaths = runtimePaths
    self.dataDirectory = dataDirectory
    self.requireSandbox = requireSandbox
    self.busyGate = busyGate
  }

  func transcribe(
    wavURL: URL,
    modelID: String,
    language: String = "auto",
    timeout: Duration = .seconds(180)
  ) async throws -> SpeechTranscript {
    guard Self.isSafeModelID(modelID) else {
      throw SpeechError.modelUnavailable(modelID)
    }
    let normalizedLanguage = Self.sanitizeLanguage(language)
    try SpeechWAVValidator.validateFile(at: wavURL)
    if let readinessProblem = runtimePaths.validate(requireSandbox: requireSandbox) {
      throw Self.error(for: readinessProblem)
    }
    guard busyGate.tryAcquire() else {
      throw SpeechError.busy
    }
    defer { busyGate.release() }

    try FileManager.default.createDirectory(
      at: dataDirectory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    let privateTempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeSpeechRun")
    defer { SpeechTempFiles.removeIfPresent(privateTempDir) }

    let timeoutMs = max(1_000, Int(timeout / .milliseconds(1)))
    let environment = SpeechProcessRunner.minimalEnvironment(
      workerPath: runtimePaths.workerURL.path(percentEncoded: false),
      dataDirectory: dataDirectory,
      tempDirectory: privateTempDir
    )
    let arguments = [
      "transcribe",
      "--data-dir", dataDirectory.path(percentEncoded: false),
      "--wav", wavURL.path(percentEncoded: false),
      "--model", modelID,
      "--lang", normalizedLanguage,
      "--timeout-ms", String(timeoutMs),
      "--json",
    ]
    let result = try await SpeechProcessRunner.run(
      executableURL: runtimePaths.helperURL,
      arguments: arguments,
      environment: environment,
      timeout: timeout
    )
    return try Self.parseTranscribeResult(
      status: result.exitStatus,
      stdout: result.stdout,
      stderr: result.stderr,
      requestedModelID: modelID,
      requestedLanguage: normalizedLanguage
    )
  }

  static func parseTranscribeResult(
    status: Int32,
    stdout: Data,
    stderr: Data,
    requestedModelID: String,
    requestedLanguage: String
  ) throws -> SpeechTranscript {
    guard status == 0 else {
      let errText = String(decoding: stderr, as: UTF8.self)
      throw mapCLIError(stderr: errText, modelID: requestedModelID)
    }
    guard !stdout.isEmpty else {
      throw SpeechError.invalidResponse
    }
    guard let json = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any],
      let rawText = json["text"] as? String
    else {
      throw SpeechError.invalidResponse
    }
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || isNonSpeechPlaceholder(trimmed) {
      throw SpeechError.noSpeech
    }
    let modelID = (json["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? requestedModelID
    let detected = (json["detectedLanguage"] as? String).flatMap(sanitizeDetectedLanguage)
    let workerMs = Self.uint64Field(json["workerElapsedMs"])
    let totalMs = Self.uint64Field(json["totalElapsedMs"])
    let uncertainty = assessUncertainty(text: trimmed, detectedLanguage: detected, requestedLanguage: requestedLanguage)
    return SpeechTranscript(
      text: trimmed,
      modelID: modelID,
      requestedLanguage: requestedLanguage,
      detectedLanguage: detected,
      workerElapsedMs: workerMs,
      totalElapsedMs: totalMs,
      isUncertain: !uncertainty.isEmpty,
      uncertaintyReasons: uncertainty
    )
  }

  static func mapCLIError(stderr: String, modelID: String) -> SpeechError {
    let lowered = stderr.lowercased()
    if lowered.contains("no speech") || lowered.contains("no_speech") || lowered.contains("silence")
      || lowered.contains("blank_audio")
    {
      return .noSpeech
    }
    if lowered.contains("whisper-cli worker was not found")
      || lowered.contains("worker is not available")
    {
      return .workerUnavailable
    }
    if lowered.contains("sandbox") || lowered.contains("bubblewrap") || lowered.contains("isolation") {
      return .sandboxUnavailable
    }
    if lowered.contains("is not installed") || lowered.contains("no speech model")
      || lowered.contains("model files are not usable")
      || lowered.contains("model is not installed")
      || lowered.contains("missing blob")
    {
      return .modelUnavailable(modelID)
    }
    if lowered.contains("cancelled") || lowered.contains("canceled") {
      return .cancelled
    }
    if lowered.contains("timed out") || lowered.contains("timeout") {
      return .timedOut
    }
    if lowered.contains("invalid wav") || lowered.contains("audio_invalid")
      || lowered.contains("unsupported")
    {
      return .unsupportedRecordingFormat("The recording couldn’t be decoded by the local speech worker.")
    }
    if lowered.contains("busy") {
      return .busy
    }
    // Never leak raw stderr (which might mention paths or diagnostics) or transcript text.
    return .failed("Local transcription failed. Check Voice settings and try again.")
  }

  static func assessUncertainty(
    text: String,
    detectedLanguage: String?,
    requestedLanguage: String
  ) -> [String] {
    var reasons: [String] = []
    if text.contains("\u{FFFD}") {
      reasons.append("The transcript may have been cut off or corrupted.")
    }
    if requestedLanguage == "auto", detectedLanguage == nil {
      reasons.append("The spoken language could not be confirmed.")
    }
    return reasons
  }

  static func isNonSpeechPlaceholder(_ text: String) -> Bool {
    let normalized = text
      .trimmingCharacters(in: CharacterSet(charactersIn: "[]() "))
      .lowercased()
    return nonSpeechTokens.contains(normalized)
  }

  static func isSafeModelID(_ id: String) -> Bool {
    guard !id.isEmpty, id.count <= 96, !id.hasPrefix(".") else { return false }
    return id.utf8.allSatisfy { byte in
      (byte >= 48 && byte <= 57)     // 0-9
        || (byte >= 65 && byte <= 90)  // A-Z
        || (byte >= 97 && byte <= 122) // a-z
        || byte == 45 || byte == 95 || byte == 46  // - _ .
    }
  }

  static func sanitizeLanguage(_ code: String) -> String {
    let mapped = SpeechLanguageOption.whisperCode(for: code)
    let lower = mapped.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lower.isEmpty, lower.count <= 16,
      lower.utf8.allSatisfy({
        ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
      })
    else {
      return "auto"
    }
    return lower
  }

  private static func uint64Field(_ value: Any?) -> UInt64? {
    guard let number = value as? NSNumber, !(value is Bool) else { return nil }
    let intValue = number.int64Value
    guard intValue >= 0 else { return nil }
    return UInt64(intValue)
  }

  private static func sanitizeDetectedLanguage(_ raw: String) -> String? {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !lower.isEmpty, lower.count <= 16,
      lower.utf8.allSatisfy({
        ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 95
      })
    else {
      return nil
    }
    return lower
  }

  private static func error(for readiness: SpeechReadiness) -> SpeechError {
    switch readiness {
    case .missingHelper: .helperUnavailable
    case .missingWorker: .workerUnavailable
    case .sandboxUnavailable: .sandboxUnavailable
    case .noModelInstalled: .modelUnavailable("")
    case .selectedModelMissing(let id): .modelUnavailable(id)
    case .ready: .failed("Local speech isn’t ready.")
    }
  }
}

// MARK: - Model Catalog & Management

protocol SpeechModelManaging: Sendable {
  func listModels() async throws -> SpeechCatalogSnapshot
  func installModel(id: String, onProgress: @escaping @Sendable (String) -> Void) async throws
  func importModel(from fileURL: URL, displayName: String?) async throws
  func verifyModel(id: String) async throws -> String
  func removeModel(id: String) async throws
}

final class AfterquillModelManager: SpeechModelManaging, @unchecked Sendable {
  let runtimePaths: SpeechRuntimePaths
  let dataDirectory: URL

  init(
    runtimePaths: SpeechRuntimePaths = .bundleDefault(),
    dataDirectory: URL = SpeechRuntimePaths.defaultDataDirectory()
  ) {
    self.runtimePaths = runtimePaths
    self.dataDirectory = dataDirectory
  }

  func listModels() async throws -> SpeechCatalogSnapshot {
    if let readinessProblem = runtimePaths.validate(requireSandbox: false) {
      throw mapReadinessError(readinessProblem)
    }
    try ensureDataDirectory()
    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeSpeechList")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }
    let env = SpeechProcessRunner.minimalEnvironment(
      workerPath: runtimePaths.workerURL.path(percentEncoded: false),
      dataDirectory: dataDirectory,
      tempDirectory: tempDir
    )
    let result = try await SpeechProcessRunner.run(
      executableURL: runtimePaths.helperURL,
      arguments: [
        "models", "list",
        "--data-dir", dataDirectory.path(percentEncoded: false),
        "--json",
      ],
      environment: env,
      timeout: .seconds(30)
    )
    guard result.exitStatus == 0 else {
      throw SpeechError.failed("Couldn’t read the local speech model catalog.")
    }
    return try Self.parseModelsList(stdout: result.stdout)
  }

  func installModel(
    id: String,
    onProgress: @escaping @Sendable (String) -> Void
  ) async throws {
    guard AfterquillTranscriber.isSafeModelID(id) else {
      throw SpeechError.downloadNotAllowed
    }
    if let readinessProblem = runtimePaths.validate(requireSandbox: false) {
      throw mapReadinessError(readinessProblem)
    }
    // Verify the requested ID is a curated speech model before invoking the downloader.
    let snapshot = try await listModels()
    guard let entry = snapshot.catalogModels.first(where: { $0.id == id }),
      entry.source == .curated, entry.isCompatible
    else {
      throw SpeechError.downloadNotAllowed
    }
    try ensureDataDirectory()
    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeSpeechInstall")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }
    let env = SpeechProcessRunner.minimalEnvironment(
      workerPath: runtimePaths.workerURL.path(percentEncoded: false),
      dataDirectory: dataDirectory,
      tempDirectory: tempDir
    )
    let result = try await SpeechProcessRunner.run(
      executableURL: runtimePaths.helperURL,
      arguments: [
        "models", "install", id,
        "--data-dir", dataDirectory.path(percentEncoded: false),
      ],
      environment: env,
      timeout: .seconds(1800),
      onStderrLine: { line in
        // Afterquill reports progress lines (state, MB downloaded, filename) on stderr.
        onProgress(line)
      }
    )
    guard result.exitStatus == 0 else {
      let detail = String(decoding: result.stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      throw SpeechError.downloadFailed(String(detail.prefix(240)))
    }
  }

  func importModel(from fileURL: URL, displayName: String? = nil) async throws {
    if let readinessProblem = runtimePaths.validate(requireSandbox: false) {
      throw mapReadinessError(readinessProblem)
    }
    guard fileURL.isFileURL else {
      throw SpeechError.invalidModel("Choose a local model file.")
    }
    let path = fileURL.path(percentEncoded: false)
    var info = stat()
    guard lstat(path, &info) == 0,
      (info.st_mode & S_IFMT) == S_IFREG,
      info.st_size > 0
    else {
      throw SpeechError.invalidModel("Choose a regular, non-empty Whisper model file.")
    }
    try ensureDataDirectory()
    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeSpeechImport")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }
    let env = SpeechProcessRunner.minimalEnvironment(
      workerPath: runtimePaths.workerURL.path(percentEncoded: false),
      dataDirectory: dataDirectory,
      tempDirectory: tempDir
    )
    var args = [
      "models", "import", path,
      "--kind", "speech",
      "--data-dir", dataDirectory.path(percentEncoded: false),
    ]
    if let displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
      !displayName.isEmpty
    {
      args += ["--name", String(displayName.prefix(80))]
    }
    let result = try await SpeechProcessRunner.run(
      executableURL: runtimePaths.helperURL,
      arguments: args,
      environment: env,
      timeout: .seconds(600)
    )
    guard result.exitStatus == 0 else {
      let detail = String(decoding: result.stderr, as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      throw SpeechError.invalidModel(
        detail.isEmpty ? "The file isn’t a supported Whisper model." : String(detail.prefix(240)))
    }
  }

  func verifyModel(id: String) async throws -> String {
    guard AfterquillTranscriber.isSafeModelID(id) else {
      throw SpeechError.modelUnavailable(id)
    }
    if let readinessProblem = runtimePaths.validate(requireSandbox: false) {
      throw mapReadinessError(readinessProblem)
    }
    try ensureDataDirectory()
    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeSpeechVerify")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }
    let env = SpeechProcessRunner.minimalEnvironment(
      workerPath: runtimePaths.workerURL.path(percentEncoded: false),
      dataDirectory: dataDirectory,
      tempDirectory: tempDir
    )
    let result = try await SpeechProcessRunner.run(
      executableURL: runtimePaths.helperURL,
      arguments: [
        "models", "verify", id,
        "--data-dir", dataDirectory.path(percentEncoded: false),
      ],
      environment: env,
      timeout: .seconds(120)
    )
    guard result.exitStatus == 0 else {
      throw SpeechError.modelUnavailable(id)
    }
    return "Verified \(id)"
  }

  func removeModel(id: String) async throws {
    guard AfterquillTranscriber.isSafeModelID(id) else {
      throw SpeechError.modelUnavailable(id)
    }
    if let readinessProblem = runtimePaths.validate(requireSandbox: false) {
      throw mapReadinessError(readinessProblem)
    }
    try ensureDataDirectory()
    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeSpeechRemove")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }
    let env = SpeechProcessRunner.minimalEnvironment(
      workerPath: runtimePaths.workerURL.path(percentEncoded: false),
      dataDirectory: dataDirectory,
      tempDirectory: tempDir
    )
    let result = try await SpeechProcessRunner.run(
      executableURL: runtimePaths.helperURL,
      arguments: [
        "models", "remove", id,
        "--data-dir", dataDirectory.path(percentEncoded: false),
      ],
      environment: env,
      timeout: .seconds(60)
    )
    guard result.exitStatus == 0 else {
      throw SpeechError.failed("Couldn’t remove speech model “\(id)”.")
    }
  }

  /// Parses `hewn models list --json`, strictly filtering to `kind == "speech"` models so
  /// rewrite/translation models are never surfaced in Windwake's speech UI.
  static func parseModelsList(stdout: Data) throws -> SpeechCatalogSnapshot {
    guard let root = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any] else {
      throw SpeechError.invalidResponse
    }
    let dataRoot = (root["dataRoot"] as? String) ?? ""
    let installedRaw = (root["installed"] as? [[String: Any]]) ?? []
    let catalogPayload = ((root["catalog"] as? [String: Any])?["catalog"] as? [String: Any])
      ?? (root["catalog"] as? [String: Any])
    let catalogEntries = (catalogPayload?["models"] as? [[String: Any]]) ?? []

    var installedByID: [String: [String: Any]] = [:]
    var installedModels: [SpeechModelDescriptor] = []
    for item in installedRaw {
      guard (item["kind"] as? String) == "speech",
        let id = item["id"] as? String,
        AfterquillTranscriber.isSafeModelID(id)
      else { continue }
      installedByID[id] = item
      let files = (item["files"] as? [[String: Any]]) ?? []
      let totalSize = files.reduce(UInt64(0)) { sum, file in
        sum + ((file["sizeBytes"] as? NSNumber)?.uint64Value ?? 0)
      }
      let firstSHA = files.first?["blobSha256"] as? String
      let runtime = (item["runtime"] as? String) ?? "whisper-cli"
      let source = (item["source"] as? String) == "imported" ? SpeechModelSource.imported : .curated
      let compatible = runtime == "whisper-cli"
      let verifiedAt = (item["verifiedAtUnix"] as? NSNumber)?.uint64Value
      installedModels.append(
        SpeechModelDescriptor(
          id: id,
          displayName: (item["displayName"] as? String) ?? id,
          modelVersion: (item["modelVersion"] as? String) ?? id,
          source: source,
          languages: [],
          downloadSizeBytes: (item["downloadSizeBytes"] as? NSNumber)?.uint64Value ?? totalSize,
          requiredStorageBytes: totalSize,
          licenseName: (item["licenseName"] as? String) ?? (source == .imported ? "User-supplied" : "Unknown"),
          licenseURL: nil,
          sourceURL: item["sourceUrl"] as? String,
          statusNote: source == .imported ? "Imported by you; rights and accuracy aren’t verified by Windwake." : nil,
          isDefault: id == LocalSpeechService.defaultModelID,
          isInstalled: true,
          installedAtUnix: (item["installedAtUnix"] as? NSNumber)?.uint64Value,
          verifiedAtUnix: verifiedAt,
          totalSizeBytes: totalSize,
          fileSHA256: firstSHA,
          isCompatible: compatible,
          isVerified: verifiedAt != nil || source == .curated
        )
      )
    }

    var catalogModels: [SpeechModelDescriptor] = []
    for entry in catalogEntries {
      guard (entry["kind"] as? String) == "speech",
        let id = entry["id"] as? String,
        AfterquillTranscriber.isSafeModelID(id)
      else { continue }
      let runtime = (entry["runtime"] as? String) ?? "whisper-cli"
      let compatible = runtime == "whisper-cli" && Self.isHostCompatible(entry: entry)
      let license = entry["license"] as? [String: Any]
      let provenance = entry["provenance"] as? [String: Any]
      let files = (entry["files"] as? [[String: Any]]) ?? []
      let installed = installedByID[id]
      let installedFiles = (installed?["files"] as? [[String: Any]]) ?? []
      let totalSize = installedFiles.reduce(UInt64(0)) { sum, file in
        sum + ((file["sizeBytes"] as? NSNumber)?.uint64Value ?? 0)
      }
      catalogModels.append(
        SpeechModelDescriptor(
          id: id,
          displayName: (entry["displayName"] as? String) ?? id,
          modelVersion: (entry["modelVersion"] as? String) ?? id,
          source: .curated,
          languages: (entry["languages"] as? [String]) ?? [],
          downloadSizeBytes: (entry["downloadSizeBytes"] as? NSNumber)?.uint64Value ?? 0,
          requiredStorageBytes: (entry["requiredStorageBytes"] as? NSNumber)?.uint64Value ?? 0,
          licenseName: (license?["name"] as? String) ?? "Unknown",
          licenseURL: license?["url"] as? String,
          sourceURL: provenance?["sourceUrl"] as? String,
          statusNote: entry["statusNote"] as? String,
          isDefault: (entry["isDefault"] as? Bool) ?? (id == LocalSpeechService.defaultModelID),
          isInstalled: installed != nil,
          installedAtUnix: (installed?["installedAtUnix"] as? NSNumber)?.uint64Value,
          verifiedAtUnix: (installed?["verifiedAtUnix"] as? NSNumber)?.uint64Value,
          totalSizeBytes: installed != nil ? totalSize : nil,
          fileSHA256: (files.first?["sha256"] as? String) ?? (installedFiles.first?["blobSha256"] as? String),
          isCompatible: compatible,
          isVerified: installed != nil
        )
      )
    }

    // Backfill language/license/status metadata on installed curated models from catalog entries.
    let catalogByID = Dictionary(uniqueKeysWithValues: catalogModels.map { ($0.id, $0) })
    installedModels = installedModels.map { model in
      guard let entry = catalogByID[model.id] else { return model }
      return SpeechModelDescriptor(
        id: model.id,
        displayName: entry.displayName,
        modelVersion: model.modelVersion,
        source: model.source,
        languages: entry.languages,
        downloadSizeBytes: entry.downloadSizeBytes,
        requiredStorageBytes: entry.requiredStorageBytes,
        licenseName: entry.licenseName,
        licenseURL: entry.licenseURL,
        sourceURL: entry.sourceURL ?? model.sourceURL,
        statusNote: entry.statusNote,
        isDefault: entry.isDefault,
        isInstalled: true,
        installedAtUnix: model.installedAtUnix,
        verifiedAtUnix: model.verifiedAtUnix,
        totalSizeBytes: model.totalSizeBytes,
        fileSHA256: model.fileSHA256 ?? entry.fileSHA256,
        isCompatible: model.isCompatible && entry.isCompatible,
        isVerified: model.isVerified
      )
    }

    return SpeechCatalogSnapshot(
      catalogModels: catalogModels,
      installedModels: installedModels,
      dataRoot: dataRoot
    )
  }

  private static func isHostCompatible(entry: [String: Any]) -> Bool {
    let platforms = (entry["platforms"] as? [String]) ?? []
    let archs = (entry["architectures"] as? [String]) ?? []
    #if os(macOS)
      let currentPlatform = "macos"
    #elseif os(Linux)
      let currentPlatform = "linux"
    #else
      let currentPlatform = "other"
    #endif
    #if arch(arm64)
      let currentArch = "arm64"
    #elseif arch(x86_64)
      let currentArch = "x86_64"
    #else
      let currentArch = "other"
    #endif
    let platformOK = platforms.isEmpty || platforms.contains(currentPlatform)
    let archOK = archs.isEmpty || archs.contains(currentArch)
    return platformOK && archOK
  }

  private func ensureDataDirectory() throws {
    try FileManager.default.createDirectory(
      at: dataDirectory,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
  }

  private func mapReadinessError(_ readiness: SpeechReadiness) -> SpeechError {
    switch readiness {
    case .missingHelper: .helperUnavailable
    case .missingWorker: .workerUnavailable
    case .sandboxUnavailable: .sandboxUnavailable
    case .noModelInstalled: .modelUnavailable("")
    case .selectedModelMissing(let id): .modelUnavailable(id)
    case .ready: .failed("Local speech isn’t ready.")
    }
  }
}

// MARK: - Power Source Monitoring

enum SpeechPowerMonitor {
  /// True when the Mac is running from a battery. Falls back to false when IOKit has no
  /// power-source description (desktop Macs, unavailable sandbox).
  static func isOnBatteryPower() -> Bool {
    #if os(macOS)
      guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
        let sources = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
      else { return false }
      for source in sources {
        guard
          let description = IOPSGetPowerSourceDescription(snapshot, source)?
            .takeUnretainedValue() as? [String: Any]
        else { continue }
        if let state = description[kIOPSPowerSourceStateKey as String] as? String,
          state == (kIOPSBatteryPowerValue as String)
        {
          return true
        }
      }
      return false
    #else
      return false
    #endif
  }

  static func thermalPressure() -> ThermalPressure {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: .nominal
    case .fair: .fair
    case .serious: .serious
    case .critical: .critical
    @unknown default: .nominal
    }
  }
}

// MARK: - Observable Service Coordinator

@MainActor @Observable final class LocalSpeechService {
  static let shared = LocalSpeechService()
  nonisolated static let defaultModelID = "whisper-small-q5_1"
  static let languageKey = "windwake.speech.language"
  static let performanceKey = "windwake.speech.performance"
  static let dictionaryFileName = "personal-dictionary.json"

  private(set) var readiness: SpeechReadiness
  private(set) var catalogModels: [SpeechModelDescriptor] = []
  private(set) var installedModels: [SpeechModelDescriptor] = []
  private(set) var selectedModelID: String?
  private(set) var language: String
  private(set) var migrationNotice: String?
  private(set) var isRefreshing = false
  private(set) var isTranscribing = false
  private(set) var installingModelID: String?
  private(set) var installProgressText = ""
  private(set) var lastError: String?
  private(set) var performance = SpeechPerformanceSettings()
  private(set) var latencySummary = SpeechLatencySummary.empty
  private(set) var latencySamples: [SpeechLatencySample] = []
  private(set) var isWarmHelperRunning = false
  private(set) var isWarming = false
  private(set) var warmHelperAvailable = false
  private(set) var lastWarmupSummary: String?
  private(set) var isOnBattery = false
  private(set) var isLowPowerMode = false
  private(set) var thermalPressure: ThermalPressure = .nominal
  private(set) var personalDictionary = PersonalDictionary.empty
  private(set) var dictionaryNotice: String?

  var isReady: Bool { readiness.isReady }
  var compatibleInstalledModels: [SpeechModelDescriptor] {
    installedModels.filter { $0.isCompatible && $0.isInstalled }
  }
  var selectedModel: SpeechModelDescriptor? {
    guard let selectedModelID else { return nil }
    return compatibleInstalledModels.first { $0.id == selectedModelID }
  }
  var languageOption: SpeechLanguageOption {
    SpeechLanguageOption.resolve(language)
  }
  var performanceDecision: SpeechPerformanceDecision {
    SpeechPowerPolicy.decide(
      settings: performance,
      power: SpeechPowerInput(
        isLowPowerMode: isLowPowerMode, isOnBattery: isOnBattery, thermal: thermalPressure))
  }
  var allowsPartialTranscription: Bool { performanceDecision.allowsPartialTranscription }
  var allowsWarmHelper: Bool { performanceDecision.allowsWarmHelper }
  var performanceSummary: String {
    var parts: [String] = []
    parts.append(performanceDecision.allowsWarmHelper ? "Warm helper on" : "Warm helper off")
    parts.append(
      performanceDecision.allowsPartialTranscription ? "Partial text on" : "Partial text off")
    if let reason = performanceDecision.reason { parts.append(reason) }
    return parts.joined(separator: " · ")
  }

  @ObservationIgnored let runtimePaths: SpeechRuntimePaths
  @ObservationIgnored let dataDirectory: URL
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let transcriber: any SpeechTranscribing
  @ObservationIgnored private let modelManager: any SpeechModelManaging
  @ObservationIgnored private let requireSandbox: Bool
  @ObservationIgnored private var hasRefreshed = false
  @ObservationIgnored private var usesCustomModelManager: Bool
  @ObservationIgnored private var refreshGeneration = 0
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var installTask: Task<Void, Never>?
  @ObservationIgnored private var activeTranscriptionTask: Task<SpeechTranscript, Error>?
  @ObservationIgnored private var latencyTracker = SpeechLatencyTracker()
  @ObservationIgnored private var warmIdleTask: Task<Void, Never>?
  @ObservationIgnored private var warmTask: Task<Bool, Never>?

  init(
    runtimePaths: SpeechRuntimePaths = .bundleDefault(),
    dataDirectory: URL = SpeechRuntimePaths.defaultDataDirectory(),
    userDefaults: UserDefaults = .standard,
    transcriber: (any SpeechTranscribing)? = nil,
    modelManager: (any SpeechModelManaging)? = nil,
    requireSandbox: Bool = true
  ) {
    self.runtimePaths = runtimePaths
    self.dataDirectory = dataDirectory
    self.defaults = userDefaults
    self.requireSandbox = requireSandbox
    self.usesCustomModelManager = modelManager != nil
    self.transcriber =
      transcriber
      ?? AfterquillTranscriber(
        runtimePaths: runtimePaths,
        dataDirectory: dataDirectory,
        requireSandbox: requireSandbox
      )
    self.modelManager =
      modelManager
      ?? AfterquillModelManager(
        runtimePaths: runtimePaths,
        dataDirectory: dataDirectory
      )
    self.migrationNotice = SpeechPreferencesMigration.run(defaults: userDefaults)
    self.selectedModelID = userDefaults.string(forKey: SpeechPreferencesMigration.selectedModelKey)
    self.language = SpeechLanguageOption.normalizedSetting(
      userDefaults.string(forKey: Self.languageKey) ?? "auto"
    )
    if let data = userDefaults.data(forKey: Self.performanceKey),
      let saved = try? JSONDecoder().decode(SpeechPerformanceSettings.self, from: data)
    {
      self.performance = saved
    }
    if let savedDictionary = Self.loadDictionary(at: dataDirectory) {
      self.personalDictionary = savedDictionary
    }
    self.warmHelperAvailable = runtimePaths.warmHelperURL != nil
    self.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    self.isOnBattery = SpeechPowerMonitor.isOnBatteryPower()
    self.thermalPressure = SpeechPowerMonitor.thermalPressure()
    self.readiness =
      runtimePaths.validate(requireSandbox: requireSandbox) ?? .noModelInstalled
  }

  /// Fast synchronous pre-check suitable for initial UI setup before `refresh()` completes.
  static func isLocalSpeechReady(
    bundle: Bundle = .main,
    dataDirectory: URL = SpeechRuntimePaths.defaultDataDirectory()
  ) -> Bool {
    let paths = SpeechRuntimePaths.bundleDefault(bundle: bundle)
    guard paths.validate(requireSandbox: true) == nil else { return false }
    let installedDir = dataDirectory.appendingPathComponent("models/installed", isDirectory: true)
    guard let items = try? FileManager.default.contentsOfDirectory(
      atPath: installedDir.path(percentEncoded: false))
    else {
      return false
    }
    return items.contains { $0.hasSuffix(".json") }
  }

  func refresh() async {
    refreshTask?.cancel()
    refreshGeneration += 1
    let gen = refreshGeneration
    isRefreshing = true
    lastError = nil

    if let runtimeProblem = runtimePaths.validate(requireSandbox: requireSandbox) {
      readiness = runtimeProblem
      catalogModels = []
      installedModels = []
      isRefreshing = false
      return
    }

    let manager = modelManager
    let task = Task { @MainActor [weak self] in
      do {
        let snapshot = try await manager.listModels()
        guard let self, self.refreshGeneration == gen, !Task.isCancelled else { return }
        self.hasRefreshed = true
        self.catalogModels = snapshot.catalogModels
        self.installedModels = snapshot.installedModels
        self.reconcileSelectionAndReadiness()
        self.isRefreshing = false
      } catch is CancellationError {
        guard let self, self.refreshGeneration == gen else { return }
        self.isRefreshing = false
      } catch {
        guard let self, self.refreshGeneration == gen else { return }
        self.lastError = error.localizedDescription
        self.readiness = .missingHelper(error.localizedDescription)
        self.isRefreshing = false
      }
    }
    refreshTask = task
    await task.value
  }

  @discardableResult
  func selectModel(_ id: String) -> Bool {
    guard compatibleInstalledModels.contains(where: { $0.id == id }) else {
      return false
    }
    selectedModelID = id
    defaults.set(id, forKey: SpeechPreferencesMigration.selectedModelKey)
    lastError = nil
    reconcileSelectionAndReadiness()
    return true
  }

  func setLanguage(_ code: String) {
    let normalized = SpeechLanguageOption.normalizedSetting(code)
    language = normalized
    defaults.set(normalized, forKey: Self.languageKey)
  }

  // MARK: Performance, power, warm helper & latency

  func updatePerformance(_ change: (inout SpeechPerformanceSettings) -> Void) {
    var next = performance
    change(&next)
    performance = next
    persistPerformance()
    refreshPowerState()
    if performanceDecision.allowsWarmHelper {
      warmIdleTask?.cancel()
      warmIdleTask = nil
    } else {
      releaseWarmState()
    }
  }

  func setWarmHelperEnabled(_ enabled: Bool) {
    updatePerformance { $0.warmHelperEnabled = enabled }
    if enabled {
      Task { @MainActor [weak self] in
        _ = await self?.warmUpIfAppropriate()
      }
    }
  }

  func setPartialTranscriptionEnabled(_ enabled: Bool) {
    updatePerformance { $0.partialTranscriptionEnabled = enabled }
  }

  func setBatterySaverEnabled(_ enabled: Bool) {
    updatePerformance { $0.batterySaverEnabled = enabled }
  }

  func setAllowWarmHelperOnBattery(_ enabled: Bool) {
    updatePerformance { $0.allowWarmHelperOnBattery = enabled }
  }

  func setBoostsQuietSpeech(_ enabled: Bool) {
    updatePerformance { $0.boostsQuietSpeech = enabled }
  }

  func setSensitivity(_ sensitivity: SpeechSensitivity) {
    updatePerformance { $0.sensitivity = sensitivity }
  }

  func refreshPowerState() {
    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let battery = SpeechPowerMonitor.isOnBatteryPower()
    let thermal = SpeechPowerMonitor.thermalPressure()
    if lowPower != isLowPowerMode { isLowPowerMode = lowPower }
    if battery != isOnBattery { isOnBattery = battery }
    if thermal != thermalPressure { thermalPressure = thermal }
    if !performanceDecision.allowsWarmHelper, isWarmHelperRunning || isWarming {
      releaseWarmState()
    }
  }

  private func persistPerformance() {
    guard let data = try? JSONEncoder().encode(performance) else { return }
    defaults.set(data, forKey: Self.performanceKey)
  }

  func releaseWarmState() {
    warmIdleTask?.cancel()
    warmIdleTask = nil
    warmTask?.cancel()
    warmTask = nil
    isWarmHelperRunning = false
    isWarming = false
  }

  /// Warms the bundled local speech runtime with a tiny private silent WAV through the verified
  /// Afterquill transcriber, so the first real phrase does not pay model/pipeline setup.
  /// The bundled `hewn-whisper-helper` presence is checked and gated; when idle or when power
  /// policy says no (Low Power Mode, battery saver, thermal pressure) the warm state is released.
  @discardableResult
  func warmUpIfAppropriate() async -> Bool {
    if let warmTask { return await warmTask.value }
    refreshPowerState()
    guard performanceDecision.allowsWarmHelper, warmHelperAvailable, !isWarming,
      !isTranscribing, !isWarmHelperRunning
    else { return false }
    guard isReady, runtimePaths.validate(requireSandbox: requireSandbox) == nil,
      let modelID = resolvedActiveModelID()
    else { return false }
    isWarming = true
    warmIdleTask?.cancel()
    warmIdleTask = nil
    let probe = Task { @MainActor [weak self] in
      guard let self else { return false }
      return await self.runWarmupProbe(modelID: modelID)
    }
    warmTask = probe
    let result = await probe.value
    if warmTask == nil || !isWarming { warmTask = nil }
    return result
  }

  private func runWarmupProbe(modelID: String) async -> Bool {
    let directory: URL
    do {
      directory = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeWarmup")
    } catch {
      isWarming = false
      warmTask = nil
      return false
    }
    defer {
      SpeechTempFiles.removeIfPresent(directory)
      isWarming = false
      warmTask = nil
    }
    guard
      let file = try? SpeechTempFiles.writePrivateWAV(
        Self.warmupWAV(), in: directory, name: "warmup.wav")
    else { return false }
    let started = Date()
    var warmed = false
    do {
      _ = try await transcriber.transcribe(
        wavURL: file, modelID: modelID, language: "auto", timeout: .seconds(20))
      warmed = true
    } catch SpeechError.noSpeech {
      // Silence is expected for the warm-up probe; the model and pipeline still loaded.
      warmed = true
    } catch SpeechError.busy {
      warmed = false
    } catch is CancellationError {
      warmed = false
    } catch {
      lastWarmupSummary = "Warm-up failed: \(error.localizedDescription)"
      warmed = false
    }
    guard warmed, !Task.isCancelled else { return false }
    isWarmHelperRunning = true
    let elapsedMs = max(0, Date().timeIntervalSince(started) * 1000)
    lastWarmupSummary = String(format: "Warm in %.0f ms", elapsedMs)
    scheduleWarmIdleRelease()
    return true
  }

  private func scheduleWarmIdleRelease() {
    warmIdleTask?.cancel()
    let seconds = min(max(performance.idleReleaseSeconds, 10), 600)
    let milliseconds = Int(seconds * 1000)
    warmIdleTask = Task { @MainActor [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(milliseconds))
      } catch {
        return
      }
      guard let self else { return }
      self.isWarmHelperRunning = false
      self.warmIdleTask = nil
    }
  }

  private static func warmupWAV() -> Data {
    let sampleCount = 1_920  // 120 ms at 16 kHz mono 16-bit PCM
    let dataSize = UInt32(sampleCount * 2)
    var data = Data(capacity: 44 + sampleCount * 2)
    func add<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(contentsOf: "RIFF".utf8)
    add(UInt32(36) + dataSize)
    data.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(UInt32(16_000))
    add(UInt32(32_000))
    add(UInt16(2))
    add(UInt16(16))
    data.append(contentsOf: "data".utf8)
    add(dataSize)
    data.append(Data(count: sampleCount * 2))
    return data
  }

  func recordLatency(_ sample: SpeechLatencySample) {
    latencyTracker.record(sample)
    latencySamples = latencyTracker.samples
    latencySummary = latencyTracker.summary
  }

  func resetLatencyStats() {
    latencyTracker.reset()
    latencySamples = []
    latencySummary = .empty
  }

  // MARK: Personal dictionary (local only)

  func applyPersonalDictionary(to text: String) -> DictionaryApplication {
    personalDictionary.apply(to: text)
  }

  @discardableResult
  func addDictionaryEntry(spoken: String, replacement: String, isSnippet: Bool) -> Bool {
    var next = personalDictionary
    guard next.upsert(spoken: spoken, replacement: replacement, isSnippet: isSnippet) != nil else {
      dictionaryNotice =
        "Enter a spoken phrase (up to 60 characters) and a replacement (up to 2,000 characters)."
      return false
    }
    personalDictionary = next
    persistDictionary()
    dictionaryNotice = nil
    return true
  }

  func removeDictionaryEntry(id: UUID) {
    var next = personalDictionary
    next.remove(id: id)
    personalDictionary = next
    persistDictionary()
  }

  func setDictionaryEntryEnabled(id: UUID, isEnabled: Bool) {
    var next = personalDictionary
    next.setEnabled(id: id, isEnabled: isEnabled)
    personalDictionary = next
    persistDictionary()
  }

  func importDictionary(from data: Data) -> Bool {
    do {
      personalDictionary = try PersonalDictionary.decode(from: data)
      persistDictionary()
      dictionaryNotice = nil
      return true
    } catch {
      dictionaryNotice = "That file isn’t a valid Windwake personal dictionary."
      return false
    }
  }

  func exportDictionaryData() -> Data? {
    try? personalDictionary.encodedJSON()
  }

  func clearDictionaryNotice() {
    dictionaryNotice = nil
  }

  private func persistDictionary() {
    let url = dataDirectory.appendingPathComponent(Self.dictionaryFileName, isDirectory: false)
    do {
      try FileManager.default.createDirectory(
        at: dataDirectory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let data = try personalDictionary.encodedJSON()
      try data.write(to: url, options: [.atomic])
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: url.path(percentEncoded: false))
    } catch {
      dictionaryNotice = "Could not save the personal dictionary."
    }
  }

  private static func loadDictionary(at directory: URL) -> PersonalDictionary? {
    let url = directory.appendingPathComponent(dictionaryFileName, isDirectory: false)
    guard let data = try? Data(contentsOf: url), data.count <= 2_000_000 else { return nil }
    return try? PersonalDictionary.decode(from: data)
  }

  func installModel(_ id: String) async {
    guard installingModelID == nil else { return }
    installingModelID = id
    installProgressText = "Starting download…"
    lastError = nil
    let manager = modelManager
    let task = Task<Void, Never> { @MainActor [weak self] in
      do {
        try await manager.installModel(id: id) { [weak self] line in
          guard let self else { return }
          Task { @MainActor in
            guard self.installingModelID == id else { return }
            self.installProgressText = line
          }
        }
        guard let self, !Task.isCancelled else { return }
        self.installingModelID = nil
        self.installProgressText = ""
        await self.refresh()
        // Auto-select only when nothing is currently selected.
        if self.selectedModelID == nil {
          self.selectModel(id)
        }
      } catch is CancellationError {
        guard let self else { return }
        self.installingModelID = nil
        self.installProgressText = ""
      } catch {
        guard let self else { return }
        self.installingModelID = nil
        self.installProgressText = ""
        self.lastError = error.localizedDescription
      }
    }
    installTask = task
    await task.value
  }

  func cancelInstall() {
    installTask?.cancel()
    installTask = nil
    installingModelID = nil
    installProgressText = ""
  }

  func importModel(from url: URL, displayName: String? = nil) async {
    lastError = nil
    do {
      try await modelManager.importModel(from: url, displayName: displayName)
      await refresh()
    } catch is CancellationError {
      return
    } catch {
      lastError = error.localizedDescription
    }
  }

  @discardableResult
  func verifyModel(_ id: String) async -> String? {
    lastError = nil
    do {
      let summary = try await modelManager.verifyModel(id: id)
      await refresh()
      return summary
    } catch {
      lastError = error.localizedDescription
      return nil
    }
  }

  func removeModel(_ id: String) async {
    lastError = nil
    do {
      try await modelManager.removeModel(id: id)
      await refresh()
    } catch {
      lastError = error.localizedDescription
    }
  }

  func transcribe(
    _ wavURL: URL,
    language overrideLanguage: String? = nil,
    modelID overrideModelID: String? = nil,
    timeout: Duration = .seconds(180),
    isProvisional: Bool = false
  ) async throws -> SpeechTranscript {
    if let runtimeProblem = runtimePaths.validate(requireSandbox: requireSandbox) {
      readiness = runtimeProblem
      throw error(for: runtimeProblem)
    }
    if overrideModelID == nil, !hasRefreshed, !usesCustomModelManager {
      await refresh()
      if let runtimeProblem = runtimePaths.validate(requireSandbox: requireSandbox) {
        readiness = runtimeProblem
        throw error(for: runtimeProblem)
      }
    }
    let chosenID = overrideModelID ?? resolvedActiveModelID()
    guard let modelID = chosenID else {
      reconcileSelectionAndReadiness()
      throw error(for: readiness)
    }
    if overrideModelID == nil, !compatibleInstalledModels.contains(where: { $0.id == modelID }) {
      readiness = .selectedModelMissing(modelID)
      throw SpeechError.modelUnavailable(modelID)
    }
    if let warm = warmTask {
      // A real phrase always wins over a warm-up probe.
      warm.cancel()
      _ = await warm.value
      warmTask = nil
    }
    guard !isTranscribing else {
      throw SpeechError.busy
    }

    let lang = AfterquillTranscriber.sanitizeLanguage(overrideLanguage ?? language)
    let startedAt = Date()
    let audioInfo = try? SpeechWAVValidator.validateFile(at: wavURL)
    let warmAtStart = isWarmHelperRunning
    let runner = transcriber
    isTranscribing = true
    let task = Task.detached(priority: .userInitiated) {
      try await runner.transcribe(wavURL: wavURL, modelID: modelID, language: lang, timeout: timeout)
    }
    activeTranscriptionTask = task
    defer {
      if activeTranscriptionTask == task {
        activeTranscriptionTask = nil
      }
      isTranscribing = false
    }
    let transcript = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    let elapsedMs = max(0, Date().timeIntervalSince(startedAt) * 1000)
    let workerMs = (transcript.workerElapsedMs ?? transcript.totalElapsedMs).map { Double($0) }
    recordLatency(
      SpeechLatencySample(
        modelID: transcript.modelID,
        audioDurationMs: (audioInfo?.durationSeconds ?? 0) * 1000,
        workerElapsedMs: workerMs,
        totalElapsedMs: elapsedMs,
        wasProvisional: isProvisional,
        wasWarm: warmAtStart,
        usedDictionary: false,
        at: Date()
      ))
    return transcript
  }

  func cancelTranscription() {
    activeTranscriptionTask?.cancel()
    activeTranscriptionTask = nil
    isTranscribing = false
  }

  func dismissMigrationNotice() {
    SpeechPreferencesMigration.dismiss(defaults: defaults)
    migrationNotice = nil
  }

  func clearError() {
    lastError = nil
  }

  private func resolvedActiveModelID() -> String? {
    let compatible = compatibleInstalledModels
    if let selectedModelID {
      return compatible.contains(where: { $0.id == selectedModelID }) ? selectedModelID : nil
    }
    if compatible.contains(where: { $0.id == Self.defaultModelID }) {
      return Self.defaultModelID
    }
    return compatible.first?.id
  }

  private func reconcileSelectionAndReadiness() {
    if let runtimeProblem = runtimePaths.validate(requireSandbox: requireSandbox) {
      readiness = runtimeProblem
      return
    }
    let compatible = compatibleInstalledModels
    guard !compatible.isEmpty else {
      readiness = .noModelInstalled
      return
    }
    if let selectedModelID, !compatible.contains(where: { $0.id == selectedModelID }) {
      // Never silently switch away from a previously selected model that disappeared.
      readiness = .selectedModelMissing(selectedModelID)
      return
    }
    if selectedModelID == nil {
      let picked =
        compatible.first(where: { $0.id == Self.defaultModelID })?.id ?? compatible[0].id
      selectedModelID = picked
      defaults.set(picked, forKey: SpeechPreferencesMigration.selectedModelKey)
    }
    readiness = .ready(installedCount: compatible.count, activeModelID: selectedModelID ?? compatible[0].id)
  }

  private func error(for readiness: SpeechReadiness) -> SpeechError {
    switch readiness {
    case .missingHelper: .helperUnavailable
    case .missingWorker: .workerUnavailable
    case .sandboxUnavailable: .sandboxUnavailable
    case .noModelInstalled: .modelUnavailable("")
    case .selectedModelMissing(let id): .modelUnavailable(id)
    case .ready: .failed("Local speech isn’t ready.")
    }
  }
}
