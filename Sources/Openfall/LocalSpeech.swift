#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Dispatch
import Foundation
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
  case runtimeUnavailable(String)
  case modelAlreadyAvailable(String)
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
        "No local speech model is installed or detected. Download Whisper Small or add a local model folder in Voice settings; typing works without one."
      } else {
        "Speech model “\(id)” isn’t installed or failed verification. Select another model or re-verify it in Voice settings."
      }
    case .runtimeUnavailable(let detail):
      detail.isEmpty ? "The required standalone speech runtime isn’t bundled in this Windwake build." : detail
    case .modelAlreadyAvailable(let detail):
      detail
    case .invalidModel(let detail):
      "The model file couldn’t be imported: \(detail)"
    case .downloadFailed(let detail):
      detail.isEmpty ? "Model download failed. Try again." : "Model download failed: \(detail)"
    case .downloadNotAllowed:
      "Only curated speech models from the bundled Windwake catalog can be downloaded."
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
  case discovered

  var label: String {
    switch self {
    case .curated: "Curated catalog"
    case .imported: "Imported file"
    case .discovered: "Detected locally"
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
  let engine: SpeechEngineKind
  let formatLabel: String
  let runtimeName: String
  let runtimeAvailable: Bool
  let localPath: String?
  let cacheLabel: String?
  let reusesExistingModel: Bool
  let unavailableReason: String?
  let matchedCuratedID: String?

  init(
    id: String,
    displayName: String,
    modelVersion: String,
    source: SpeechModelSource,
    languages: [String],
    downloadSizeBytes: UInt64,
    requiredStorageBytes: UInt64,
    licenseName: String,
    licenseURL: String?,
    sourceURL: String?,
    statusNote: String?,
    isDefault: Bool,
    isInstalled: Bool,
    installedAtUnix: UInt64?,
    verifiedAtUnix: UInt64?,
    totalSizeBytes: UInt64?,
    fileSHA256: String?,
    isCompatible: Bool,
    isVerified: Bool,
    engine: SpeechEngineKind = .whisper,
    formatLabel: String = SpeechModelFormat.whisperGGMLBin.label,
    runtimeName: String = SpeechRuntimeKind.whisperCLI.binaryName,
    runtimeAvailable: Bool = true,
    localPath: String? = nil,
    cacheLabel: String? = nil,
    reusesExistingModel: Bool = false,
    unavailableReason: String? = nil,
    matchedCuratedID: String? = nil
  ) {
    self.id = id
    self.displayName = displayName
    self.modelVersion = modelVersion
    self.source = source
    self.languages = languages
    self.downloadSizeBytes = downloadSizeBytes
    self.requiredStorageBytes = requiredStorageBytes
    self.licenseName = licenseName
    self.licenseURL = licenseURL
    self.sourceURL = sourceURL
    self.statusNote = statusNote
    self.isDefault = isDefault
    self.isInstalled = isInstalled
    self.installedAtUnix = installedAtUnix
    self.verifiedAtUnix = verifiedAtUnix
    self.totalSizeBytes = totalSizeBytes
    self.fileSHA256 = fileSHA256
    self.isCompatible = isCompatible
    self.isVerified = isVerified
    self.engine = engine
    self.formatLabel = formatLabel
    self.runtimeName = runtimeName
    self.runtimeAvailable = runtimeAvailable
    self.localPath = localPath
    self.cacheLabel = cacheLabel
    self.reusesExistingModel = reusesExistingModel
    self.unavailableReason = unavailableReason
    self.matchedCuratedID = matchedCuratedID
  }

  var isRunnable: Bool {
    isInstalled && isCompatible && runtimeAvailable
  }

  var downloadSizeLabel: String {
    Self.formatBytes(downloadSizeBytes)
  }

  var requiredStorageLabel: String {
    Self.formatBytes(requiredStorageBytes)
  }

  var sizeLabel: String {
    Self.formatBytes(totalSizeBytes ?? downloadSizeBytes)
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
  /// True when the preferred model failed and another installed engine/product transcribed instead.
  let usedFallback: Bool
  /// The preferred model ID that failed before fallback succeeded, when `usedFallback` is true.
  let fallbackFromModelID: String?

  init(
    text: String,
    modelID: String,
    requestedLanguage: String,
    detectedLanguage: String?,
    workerElapsedMs: UInt64?,
    totalElapsedMs: UInt64?,
    isUncertain: Bool,
    uncertaintyReasons: [String],
    usedFallback: Bool = false,
    fallbackFromModelID: String? = nil
  ) {
    self.text = text
    self.modelID = modelID
    self.requestedLanguage = requestedLanguage
    self.detectedLanguage = detectedLanguage
    self.workerElapsedMs = workerElapsedMs
    self.totalElapsedMs = totalElapsedMs
    self.isUncertain = isUncertain
    self.uncertaintyReasons = uncertaintyReasons
    self.usedFallback = usedFallback
    self.fallbackFromModelID = fallbackFromModelID
  }

  func markingFallback(from preferredModelID: String) -> SpeechTranscript {
    SpeechTranscript(
      text: text,
      modelID: modelID,
      requestedLanguage: requestedLanguage,
      detectedLanguage: detectedLanguage,
      workerElapsedMs: workerElapsedMs,
      totalElapsedMs: totalElapsedMs,
      isUncertain: isUncertain,
      uncertaintyReasons: uncertaintyReasons,
      usedFallback: true,
      fallbackFromModelID: preferredModelID
    )
  }
}

/// Decides which local transcription errors justify trying an alternate installed engine/model.
/// Concurrency, cancellation, sandbox isolation, and genuine no-speech results never fan out.
enum SpeechFallbackPolicy {
  static func shouldFallback(after error: Error) -> Bool {
    if error is CancellationError { return false }
    guard let speechError = error as? SpeechError else { return false }
    switch speechError {
    case .runtimeUnavailable, .modelUnavailable, .workerUnavailable, .helperUnavailable,
      .failed, .invalidResponse, .timedOut, .launchFailed, .outputLimitExceeded:
      return true
    case .sandboxUnavailable, .busy, .noSpeech, .cancelled, .recordingTooLong,
      .unreadableRecording, .unsupportedRecordingFormat, .downloadFailed,
      .downloadNotAllowed, .modelAlreadyAvailable, .invalidModel:
      return false
    }
  }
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

struct SpeechRuntimeCapabilities: Equatable, Sendable {
  let hewnHelperAvailable: Bool
  let whisperCLIAvailable: Bool
  let parakeetCoreMLAvailable: Bool
  let parakeetONNXAvailable: Bool
  let parakeetGGUFAvailable: Bool
  let sandboxAvailable: Bool
  let sandboxProblem: String?

  var hasAnyTranscriptionRuntime: Bool {
    whisperCLIAvailable || parakeetCoreMLAvailable || parakeetONNXAvailable || parakeetGGUFAvailable
  }

  var hasAnyParakeetRuntime: Bool {
    parakeetCoreMLAvailable || parakeetONNXAvailable || parakeetGGUFAvailable
  }

  func isAvailable(for runtime: SpeechRuntimeKind) -> Bool {
    switch runtime {
    case .whisperCLI: whisperCLIAvailable
    case .parakeetCoreML: parakeetCoreMLAvailable
    case .parakeetONNX: parakeetONNXAvailable
    case .parakeetGGUF: parakeetGGUFAvailable
    }
  }

  static let empty = SpeechRuntimeCapabilities(
    hewnHelperAvailable: false,
    whisperCLIAvailable: false,
    parakeetCoreMLAvailable: false,
    parakeetONNXAvailable: false,
    parakeetGGUFAvailable: false,
    sandboxAvailable: false,
    sandboxProblem: "Speech runtime directory is unavailable."
  )
}

struct SpeechRuntimePaths: Equatable, Sendable {
  let rootURL: URL
  let helperURL: URL
  let workerURL: URL
  let warmHelperURL: URL?
  let manifestURL: URL?
  let parakeetCoreMLURL: URL?
  let parakeetONNXURL: URL?
  let parakeetGGUFURL: URL?

  static let helperBinaryName = "hewn"
  static let workerBinaryName = "whisper-cli"
  static let warmHelperBinaryName = "hewn-whisper-helper"
  static let parakeetCoreMLBinaryName = "parakeet-coreml-cli"
  static let parakeetONNXBinaryName = "sherpa-onnx-offline"
  static let parakeetGGUFBinaryName = "parakeet-cli"
  static let manifestFileName = "manifest.json"

  init(
    rootURL: URL,
    helperURL: URL,
    workerURL: URL,
    warmHelperURL: URL? = nil,
    manifestURL: URL? = nil,
    parakeetCoreMLURL: URL? = nil,
    parakeetONNXURL: URL? = nil,
    parakeetGGUFURL: URL? = nil
  ) {
    self.rootURL = rootURL
    self.helperURL = helperURL
    self.workerURL = workerURL
    self.warmHelperURL = warmHelperURL
    self.manifestURL = manifestURL
    self.parakeetCoreMLURL = parakeetCoreMLURL
    self.parakeetONNXURL = parakeetONNXURL
    self.parakeetGGUFURL = parakeetGGUFURL
  }

  /// Strict bundle-only lookup at `<bundle>/Contents/Resources/speech/`.
  /// Never consults PATH, Homebrew, developer checkouts, or external app bundles.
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
    let pkCoreML = directory.appendingPathComponent(parakeetCoreMLBinaryName, isDirectory: false)
    let pkONNX = directory.appendingPathComponent(parakeetONNXBinaryName, isDirectory: false)
    let pkGGUF = directory.appendingPathComponent(parakeetGGUFBinaryName, isDirectory: false)
    return SpeechRuntimePaths(
      rootURL: directory,
      helperURL: helper,
      workerURL: worker,
      warmHelperURL: entryExists(warm) ? warm : nil,
      manifestURL: entryExists(manifest) ? manifest : nil,
      parakeetCoreMLURL: entryExists(pkCoreML) ? pkCoreML : nil,
      parakeetONNXURL: entryExists(pkONNX) ? pkONNX : nil,
      parakeetGGUFURL: entryExists(pkGGUF) ? pkGGUF : nil
    )
  }

  /// Detects symlink entries too so tampering is rejected rather than silently ignored.
  private static func entryExists(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path(percentEncoded: false), &st) == 0
  }

  func parakeetExecutableURL(for runtime: SpeechRuntimeKind) -> URL? {
    switch runtime {
    case .whisperCLI: workerURL
    case .parakeetCoreML: parakeetCoreMLURL
    case .parakeetONNX: parakeetONNXURL
    case .parakeetGGUF: parakeetGGUFURL
    }
  }

  /// Windwake-owned local speech data directory (models, blobs, records, private temp dir).
  /// Never shares writable state with Hex or a standalone Afterquill desktop app.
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

  /// Validates bundled runtimes inside `rootURL` and checks OS sandbox wrapper availability.
  /// Works cleanly for full bundles (`hewn` + `whisper-cli`), standalone `whisper-cli` bundles,
  /// or bundles that include optional standalone Parakeet runtimes.
  /// If ANY expected runtime filename exists (including as a symlink or writable file), it MUST
  /// pass validation rather than being silently ignored.
  func validate(requireSandbox: Bool = true) -> SpeechReadiness? {
    guard let canonicalRoot = validateCanonicalRoot() else {
      return .missingHelper("Bundled speech runtime directory is missing or inaccessible. Reinstall Windwake or continue by typing.")
    }

    let hewnPresent = Self.entryExists(helperURL)
    let whisperPresent = Self.entryExists(workerURL)
    let coreMLPresent = parakeetCoreMLURL.map(Self.entryExists) ?? false
    let onnxPresent = parakeetONNXURL.map(Self.entryExists) ?? false
    let ggufPresent = parakeetGGUFURL.map(Self.entryExists) ?? false

    if hewnPresent,
      let problem = Self.validateExecutable(
        helperURL, withinCanonicalRoot: canonicalRoot, label: "Windwake speech helper")
    {
      return .missingHelper(problem)
    }
    if whisperPresent,
      let problem = Self.validateExecutable(
        workerURL, withinCanonicalRoot: canonicalRoot, label: "whisper-cli worker")
    {
      return .missingWorker(problem)
    }
    if let warmHelperURL, Self.entryExists(warmHelperURL),
      let problem = Self.validateExecutable(
        warmHelperURL, withinCanonicalRoot: canonicalRoot, label: "warm speech helper")
    {
      return .missingHelper(problem)
    }
    if let url = parakeetCoreMLURL, coreMLPresent,
      let problem = Self.validateExecutable(
        url, withinCanonicalRoot: canonicalRoot, label: "Parakeet CoreML runtime")
    {
      return .missingWorker(problem)
    }
    if let url = parakeetONNXURL, onnxPresent,
      let problem = Self.validateExecutable(
        url, withinCanonicalRoot: canonicalRoot, label: "Parakeet ONNX runtime")
    {
      return .missingWorker(problem)
    }
    if let url = parakeetGGUFURL, ggufPresent,
      let problem = Self.validateExecutable(
        url, withinCanonicalRoot: canonicalRoot, label: "Parakeet GGUF runtime")
    {
      return .missingWorker(problem)
    }

    guard whisperPresent || coreMLPresent || onnxPresent || ggufPresent else {
      if hewnPresent {
        return .missingWorker("whisper-cli worker isn’t bundled at the expected location. Reinstall Windwake or continue by typing.")
      }
      return .missingHelper("Bundled speech runtime is missing. Reinstall Windwake or continue by typing.")
    }

    if requireSandbox, let sandboxProblem = Self.validateSandboxWrapper() {
      return .sandboxUnavailable(sandboxProblem)
    }
    return nil
  }

  /// Strict check for managed `hewn` + `whisper-cli` operations (catalog install, import, managed transcribe).
  func validateAfterquill(requireSandbox: Bool = true) -> SpeechReadiness? {
    guard let canonicalRoot = validateCanonicalRoot() else {
      return .missingHelper("Bundled speech runtime directory is missing. Reinstall Windwake or continue by typing.")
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

  /// Check for direct standalone `whisper-cli` execution (no `hewn` required).
  func validateWhisperWorker(requireSandbox: Bool = true) -> SpeechReadiness? {
    guard let canonicalRoot = validateCanonicalRoot() else {
      return .missingWorker("Bundled speech runtime directory is missing. Reinstall Windwake or continue by typing.")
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

  /// Check for standalone bundled Parakeet runtime execution.
  func validateParakeetRuntime(_ runtime: SpeechRuntimeKind, requireSandbox: Bool = true) -> SpeechReadiness? {
    guard runtime != .whisperCLI else {
      return validateWhisperWorker(requireSandbox: requireSandbox)
    }
    guard let canonicalRoot = validateCanonicalRoot() else {
      return .missingWorker(runtime.missingRuntimeExplanation)
    }
    guard let executable = parakeetExecutableURL(for: runtime), Self.entryExists(executable) else {
      return .missingWorker(runtime.missingRuntimeExplanation)
    }
    if let problem = Self.validateExecutable(
      executable, withinCanonicalRoot: canonicalRoot, label: runtime.displayName)
    {
      return .missingWorker(problem)
    }
    if requireSandbox, let sandboxProblem = Self.validateSandboxWrapper() {
      return .sandboxUnavailable(sandboxProblem)
    }
    return nil
  }

  func capabilities(requireSandbox: Bool = true) -> SpeechRuntimeCapabilities {
    guard let canonicalRoot = validateCanonicalRoot() else {
      let sandboxProblem = requireSandbox ? Self.validateSandboxWrapper() : nil
      return SpeechRuntimeCapabilities(
        hewnHelperAvailable: false,
        whisperCLIAvailable: false,
        parakeetCoreMLAvailable: false,
        parakeetONNXAvailable: false,
        parakeetGGUFAvailable: false,
        sandboxAvailable: sandboxProblem == nil,
        sandboxProblem: sandboxProblem
      )
    }
    func ok(_ url: URL?, _ label: String) -> Bool {
      guard let url, Self.entryExists(url) else { return false }
      return Self.validateExecutable(url, withinCanonicalRoot: canonicalRoot, label: label) == nil
    }
    let sandboxProblem = requireSandbox ? Self.validateSandboxWrapper() : nil
    return SpeechRuntimeCapabilities(
      hewnHelperAvailable: ok(helperURL, "Windwake speech helper"),
      whisperCLIAvailable: ok(workerURL, "whisper-cli worker"),
      parakeetCoreMLAvailable: ok(parakeetCoreMLURL, SpeechRuntimeKind.parakeetCoreML.displayName),
      parakeetONNXAvailable: ok(parakeetONNXURL, SpeechRuntimeKind.parakeetONNX.displayName),
      parakeetGGUFAvailable: ok(parakeetGGUFURL, SpeechRuntimeKind.parakeetGGUF.displayName),
      sandboxAvailable: sandboxProblem == nil,
      sandboxProblem: sandboxProblem
    )
  }

  private func validateCanonicalRoot() -> String? {
    let rootPath = rootURL.path(percentEncoded: false)
    let canonicalRoot = rootURL.resolvingSymlinksInPath().path(percentEncoded: false)
    var rootStat = stat()
    guard lstat(rootPath, &rootStat) == 0,
      (rootStat.st_mode & S_IFMT) == S_IFDIR || (rootStat.st_mode & S_IFMT) == S_IFLNK
    else {
      return nil
    }
    var canonicalRootStat = stat()
    guard lstat(canonicalRoot, &canonicalRootStat) == 0,
      (canonicalRootStat.st_mode & S_IFMT) == S_IFDIR
    else {
      return nil
    }
    return canonicalRoot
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

  static func sandboxWrapperPath() -> String? {
    #if os(macOS)
      let wrapper = "/usr/bin/sandbox-exec"
      var info = stat()
      guard lstat(wrapper, &info) == 0,
        (info.st_mode & S_IFMT) == S_IFREG,
        (info.st_mode & 0o111) != 0
      else {
        return nil
      }
      return wrapper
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
          return candidate
        }
      }
      return nil
    #else
      return nil
    #endif
  }

  private static func validateSandboxWrapper() -> String? {
    if sandboxWrapperPath() != nil { return nil }
    #if os(macOS)
      return "macOS sandbox-exec is unavailable; refusing to start an unisolated speech worker."
    #elseif os(Linux)
      return "bubblewrap (bwrap) isn’t installed; install bubblewrap for network-isolated local speech."
    #else
      return "OS network isolation for local speech workers isn’t available on this platform."
    #endif
  }
}

// MARK: - OS Network Isolation Wrapper for Direct Workers

enum SpeechSandbox {
  static let macOSSandboxProfile = "(version 1)(allow default)(deny network*)"

  static func wrap(
    executableURL: URL,
    arguments: [String],
    readOnlyPaths: [URL],
    writableTempDir: URL,
    requireSandbox: Bool
  ) throws -> (executableURL: URL, arguments: [String]) {
    guard requireSandbox else {
      return (executableURL, arguments)
    }
    guard let wrapper = SpeechRuntimePaths.sandboxWrapperPath() else {
      throw SpeechError.sandboxUnavailable
    }
    #if os(macOS)
      let wrappedArgs = ["-p", macOSSandboxProfile, executableURL.path(percentEncoded: false)] + arguments
      return (URL(fileURLWithPath: wrapper), wrappedArgs)
    #elseif os(Linux)
      var args = [
        "--unshare-net",
        "--die-with-parent",
        "--ro-bind", "/usr", "/usr",
      ]
      for sysPath in ["/lib", "/lib64", "/bin"] {
        var st = stat()
        if lstat(sysPath, &st) == 0 {
          if (st.st_mode & S_IFMT) == S_IFLNK,
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: sysPath)
          {
            args += ["--symlink", target, sysPath]
          } else {
            args += ["--ro-bind", sysPath, sysPath]
          }
        }
      }
      args += ["--proc", "/proc", "--dev", "/dev"]
      var bound = Set<String>()
      for url in readOnlyPaths {
        let p = url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        if bound.insert(p).inserted {
          args += ["--ro-bind", p, p]
        }
      }
      let tmp = writableTempDir.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
      args += ["--bind", tmp, tmp]
      args += ["--", executableURL.path(percentEncoded: false)] + arguments
      return (URL(fileURLWithPath: wrapper), args)
    #else
      throw SpeechError.sandboxUnavailable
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
    "Windwake replaced Hex with bundled local speech runtimes. Legacy preferences were retired. Existing Whisper and Parakeet models in known caches or approved folders can be detected in Voice settings (Parakeet needs its matching standalone runtime); typing works without a model."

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

      #if canImport(Darwin)
        var fileActions: posix_spawn_file_actions_t? = nil
      #else
        var fileActions = posix_spawn_file_actions_t()
      #endif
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

      #if canImport(Darwin)
        var attrs: posix_spawnattr_t? = nil
      #else
        var attrs = posix_spawnattr_t()
      #endif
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
    if let readinessProblem = runtimePaths.validateAfterquill(requireSandbox: requireSandbox) {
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
    let lower = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

// MARK: - Standalone Direct Whisper & Parakeet Transcribers

final class WhisperDirectTranscriber: SpeechTranscribing, @unchecked Sendable {
  let runtimePaths: SpeechRuntimePaths
  let modelURL: URL
  let displayModelID: String
  let requireSandbox: Bool
  let busyGate: SpeechBusyGate
  let minModelBytes: UInt64

  init(
    runtimePaths: SpeechRuntimePaths = .bundleDefault(),
    modelURL: URL,
    modelID: String,
    requireSandbox: Bool = true,
    busyGate: SpeechBusyGate = .shared,
    minModelBytes: UInt64 = SpeechModelFormatValidator.defaultMinModelBytes
  ) {
    self.runtimePaths = runtimePaths
    self.modelURL = modelURL
    self.displayModelID = modelID
    self.requireSandbox = requireSandbox
    self.busyGate = busyGate
    self.minModelBytes = minModelBytes
  }

  func transcribe(
    wavURL: URL,
    modelID: String,
    language: String = "auto",
    timeout: Duration = .seconds(180)
  ) async throws -> SpeechTranscript {
    let normalizedLanguage = AfterquillTranscriber.sanitizeLanguage(language)
    try SpeechWAVValidator.validateFile(at: wavURL)
    if let problem = runtimePaths.validateWhisperWorker(requireSandbox: requireSandbox) {
      throw Self.mapReadiness(problem)
    }
    guard case .success(let modelInfo) = SpeechModelFormatValidator.validateWhisperGGMLBin(
      at: modelURL, minSizeBytes: minModelBytes
    ) else {
      throw SpeechError.modelUnavailable(displayModelID)
    }
    guard busyGate.tryAcquire() else {
      throw SpeechError.busy
    }
    defer { busyGate.release() }

    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeWhisperRun")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }

    let threads = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))
    let rawArgs = [
      "-m", modelInfo.resolvedURL.path(percentEncoded: false),
      "-f", wavURL.path(percentEncoded: false),
      "-l", normalizedLanguage,
      "-t", String(threads),
      "-nt",
    ]
    let wrapped = try SpeechSandbox.wrap(
      executableURL: runtimePaths.workerURL,
      arguments: rawArgs,
      readOnlyPaths: [
        runtimePaths.rootURL,
        modelInfo.resolvedURL.deletingLastPathComponent(),
        wavURL.deletingLastPathComponent(),
      ],
      writableTempDir: tempDir,
      requireSandbox: requireSandbox
    )
    let env: [String: String] = [
      "PATH": "/usr/bin:/bin",
      "LC_ALL": "C",
      "HOME": tempDir.path(percentEncoded: false),
      "TMPDIR": tempDir.path(percentEncoded: false),
    ]
    let start = ContinuousClock.now
    let result = try await SpeechProcessRunner.run(
      executableURL: wrapped.executableURL,
      arguments: wrapped.arguments,
      environment: env,
      timeout: timeout
    )
    let elapsedMs = UInt64(max(0, (ContinuousClock.now - start) / .milliseconds(1)))
    return try Self.parseWhisperCLIOutput(
      status: result.exitStatus,
      stdout: result.stdout,
      stderr: result.stderr,
      requestedModelID: modelID.isEmpty ? displayModelID : modelID,
      requestedLanguage: normalizedLanguage,
      totalElapsedMs: elapsedMs
    )
  }

  static func parseWhisperCLIOutput(
    status: Int32,
    stdout: Data,
    stderr: Data,
    requestedModelID: String,
    requestedLanguage: String,
    totalElapsedMs: UInt64? = nil
  ) throws -> SpeechTranscript {
    let errText = String(decoding: stderr, as: UTF8.self)
    guard status == 0 else {
      throw AfterquillTranscriber.mapCLIError(stderr: errText, modelID: requestedModelID)
    }
    let outText = String(decoding: stdout, as: UTF8.self)
    let lines = outText
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty && !AfterquillTranscriber.isNonSpeechPlaceholder($0) }
    let cleaned = lines.joined(separator: " ")
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    guard !cleaned.isEmpty else {
      throw SpeechError.noSpeech
    }
    let detected = parseAutoDetectedLanguage(from: errText)
    let workerMs = parseTimingTotalMs(from: errText)
    let reasons = AfterquillTranscriber.assessUncertainty(
      text: cleaned, detectedLanguage: detected, requestedLanguage: requestedLanguage
    )
    return SpeechTranscript(
      text: cleaned,
      modelID: requestedModelID,
      requestedLanguage: requestedLanguage,
      detectedLanguage: detected,
      workerElapsedMs: workerMs,
      totalElapsedMs: totalElapsedMs,
      isUncertain: !reasons.isEmpty,
      uncertaintyReasons: reasons
    )
  }

  static func parseAutoDetectedLanguage(from stderr: String) -> String? {
    let marker = "auto-detected language:"
    for line in stderr.split(whereSeparator: \.isNewline) {
      let s = String(line)
      let lower = s.lowercased()
      guard let range = lower.range(of: marker) else { continue }
      let rest = s[range.upperBound...].trimmingCharacters(in: .whitespaces)
      let token = rest
        .prefix(while: { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        .lowercased()
      if !token.isEmpty, token.count <= 16 { return token }
    }
    return nil
  }

  private static func parseTimingTotalMs(from stderr: String) -> UInt64? {
    for line in stderr.split(whereSeparator: \.isNewline) {
      let lower = line.lowercased()
      guard lower.contains("whisper_print_timings"), lower.contains("total time"),
        let eq = line.lastIndex(of: "=")
      else { continue }
      let rhs = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
      guard let token = rhs.split(whereSeparator: \.isWhitespace).first,
        let value = Double(token), value.isFinite, value >= 0
      else { continue }
      return UInt64(value.rounded())
    }
    return nil
  }

  private static func mapReadiness(_ readiness: SpeechReadiness) -> SpeechError {
    switch readiness {
    case .sandboxUnavailable: .sandboxUnavailable
    case .missingWorker: .workerUnavailable
    case .missingHelper: .helperUnavailable
    case .noModelInstalled: .modelUnavailable("")
    case .selectedModelMissing(let id): .modelUnavailable(id)
    case .ready: .failed("Local speech isn’t ready.")
    }
  }
}

final class ParakeetTranscriber: SpeechTranscribing, @unchecked Sendable {
  let runtimePaths: SpeechRuntimePaths
  let model: DiscoveredSpeechModel
  let requireSandbox: Bool
  let busyGate: SpeechBusyGate
  let minModelBytes: UInt64

  init(
    runtimePaths: SpeechRuntimePaths = .bundleDefault(),
    model: DiscoveredSpeechModel,
    requireSandbox: Bool = true,
    busyGate: SpeechBusyGate = .shared,
    minModelBytes: UInt64 = SpeechModelFormatValidator.defaultMinModelBytes
  ) {
    self.runtimePaths = runtimePaths
    self.model = model
    self.requireSandbox = requireSandbox
    self.busyGate = busyGate
    self.minModelBytes = minModelBytes
  }

  func transcribe(
    wavURL: URL,
    modelID: String,
    language: String = "auto",
    timeout: Duration = .seconds(180)
  ) async throws -> SpeechTranscript {
    let normalizedLanguage = AfterquillTranscriber.sanitizeLanguage(language)
    try SpeechWAVValidator.validateFile(at: wavURL)
    let runtime = model.runtime
    if let problem = runtimePaths.validateParakeetRuntime(runtime, requireSandbox: requireSandbox) {
      if case .sandboxUnavailable = problem { throw SpeechError.sandboxUnavailable }
      throw SpeechError.runtimeUnavailable(runtime.missingRuntimeExplanation)
    }
    guard let executableURL = runtimePaths.parakeetExecutableURL(for: runtime) else {
      throw SpeechError.runtimeUnavailable(runtime.missingRuntimeExplanation)
    }
    guard busyGate.tryAcquire() else {
      throw SpeechError.busy
    }
    defer { busyGate.release() }

    let tempDir = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeParakeetRun")
    defer { SpeechTempFiles.removeIfPresent(tempDir) }

    let threads = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 1))
    let rawArgs: [String]
    let readOnlyDir: URL

    switch model.format {
    case .parakeetONNX:
      let files: ParakeetONNXFiles
      if let provided = model.onnxFiles {
        files = provided
      } else {
        guard case .success(let validated) = SpeechModelFormatValidator.validateParakeetONNXDirectory(
          at: model.locationURL
        ) else {
          throw SpeechError.modelUnavailable(model.id)
        }
        files = validated.files
      }
      rawArgs = [
        "--model-type=nemo_transducer",
        "--encoder=\(files.encoderURL.path(percentEncoded: false))",
        "--decoder=\(files.decoderURL.path(percentEncoded: false))",
        "--joiner=\(files.joinerURL.path(percentEncoded: false))",
        "--tokens=\(files.tokensURL.path(percentEncoded: false))",
        "--num-threads=\(threads)",
        wavURL.path(percentEncoded: false),
      ]
      readOnlyDir = model.locationURL

    case .parakeetGGUF:
      guard case .success(let info) = SpeechModelFormatValidator.inspectGGUF(
        at: model.locationURL, minSizeBytes: minModelBytes
      ), case .success = SpeechModelFormatValidator.classifyGGUF(
        info: info, filename: model.locationURL.lastPathComponent
      ) else {
        throw SpeechError.modelUnavailable(model.id)
      }
      rawArgs = [
        "transcribe",
        "--model", info.resolvedURL.path(percentEncoded: false),
        "--input", wavURL.path(percentEncoded: false),
        "--threads", String(threads),
        "--json",
      ]
      readOnlyDir = info.resolvedURL.deletingLastPathComponent()

    case .parakeetCoreML:
      guard case .success(let info) = SpeechModelFormatValidator.validateParakeetCoreMLDirectory(
        at: model.locationURL
      ) else {
        throw SpeechError.modelUnavailable(model.id)
      }
      rawArgs = [
        "--model-dir", info.resolvedURL.path(percentEncoded: false),
        "--wav", wavURL.path(percentEncoded: false),
        "--lang", normalizedLanguage,
        "--json",
      ]
      readOnlyDir = info.resolvedURL

    case .whisperGGMLBin:
      throw SpeechError.runtimeUnavailable("Expected a Parakeet model for ParakeetTranscriber.")
    }

    let wrapped = try SpeechSandbox.wrap(
      executableURL: executableURL,
      arguments: rawArgs,
      readOnlyPaths: [runtimePaths.rootURL, readOnlyDir, wavURL.deletingLastPathComponent()],
      writableTempDir: tempDir,
      requireSandbox: requireSandbox
    )
    let env: [String: String] = [
      "PATH": "/usr/bin:/bin",
      "LC_ALL": "C",
      "HOME": tempDir.path(percentEncoded: false),
      "TMPDIR": tempDir.path(percentEncoded: false),
    ]
    let start = ContinuousClock.now
    let result = try await SpeechProcessRunner.run(
      executableURL: wrapped.executableURL,
      arguments: wrapped.arguments,
      environment: env,
      timeout: timeout
    )
    let elapsedMs = UInt64(max(0, (ContinuousClock.now - start) / .milliseconds(1)))

    switch model.format {
    case .parakeetONNX:
      return try Self.parseSherpaONNXOutput(
        status: result.exitStatus,
        stdout: result.stdout,
        stderr: result.stderr,
        requestedModelID: modelID.isEmpty ? model.id : modelID,
        requestedLanguage: normalizedLanguage,
        totalElapsedMs: elapsedMs
      )
    case .parakeetGGUF, .parakeetCoreML:
      return try Self.parseJSONOutput(
        status: result.exitStatus,
        stdout: result.stdout,
        stderr: result.stderr,
        requestedModelID: modelID.isEmpty ? model.id : modelID,
        requestedLanguage: normalizedLanguage,
        totalElapsedMs: elapsedMs
      )
    case .whisperGGMLBin:
      throw SpeechError.failed("Invalid runtime format.")
    }
  }

  /// Parses `sherpa-onnx-offline` stdout (both JSON output and standard `Recognition result:` / `----` blocks).
  static func parseSherpaONNXOutput(
    status: Int32,
    stdout: Data,
    stderr: Data,
    requestedModelID: String,
    requestedLanguage: String,
    totalElapsedMs: UInt64? = nil
  ) throws -> SpeechTranscript {
    let errText = String(decoding: stderr, as: UTF8.self)
    guard status == 0 else {
      throw AfterquillTranscriber.mapCLIError(stderr: errText, modelID: requestedModelID)
    }
    let trimmedRaw = String(decoding: stdout, as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmedRaw.isEmpty else {
      throw SpeechError.noSpeech
    }
    // Try JSON payload first (sherpa-onnx outputs {"text": "...", "tokens": [...], ...} in newer/wrapped builds).
    if trimmedRaw.hasPrefix("{") {
      return try parseJSONOutput(
        status: status,
        stdout: Data(trimmedRaw.utf8),
        stderr: stderr,
        requestedModelID: requestedModelID,
        requestedLanguage: requestedLanguage,
        totalElapsedMs: totalElapsedMs
      )
    }
    // Parse standard `sherpa-onnx-offline.cc` plain text output.
    var extracted = ""
    let lines = trimmedRaw.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }
    if let idx = lines.firstIndex(where: { $0.lowercased().hasPrefix("recognition result:") }) {
      let rest = lines.dropFirst(idx + 1)
      let content = rest.prefix(while: {
        !$0.hasPrefix("----")
          && !$0.lowercased().hasPrefix("num threads:")
          && !$0.lowercased().hasPrefix("decoding method:")
          && !$0.lowercased().hasPrefix("elapsed seconds:")
          && !$0.lowercased().hasPrefix("real time factor")
          && !$0.lowercased().hasPrefix("wave duration:")
      })
      extracted = content.joined(separator: " ")
    } else if let firstDash = lines.firstIndex(where: { $0.hasPrefix("----") }) {
      let afterFirst = lines.dropFirst(firstDash + 1)
      let content = afterFirst.prefix(while: {
        !$0.hasPrefix("----")
          && !$0.lowercased().hasPrefix("num threads:")
          && !$0.lowercased().hasPrefix("elapsed seconds:")
          && !$0.lowercased().hasPrefix("real time factor")
      })
      extracted = content.joined(separator: " ")
    } else {
      extracted = lines.filter {
        !$0.lowercased().hasPrefix("num threads:")
          && !$0.lowercased().hasPrefix("decoding method:")
          && !$0.lowercased().hasPrefix("elapsed seconds:")
          && !$0.lowercased().hasPrefix("real time factor")
          && !$0.lowercased().hasPrefix("wave duration:")
      }.joined(separator: " ")
    }
    let normalized = extracted.trimmingCharacters(in: .whitespacesAndNewlines)
    if normalized.isEmpty || AfterquillTranscriber.isNonSpeechPlaceholder(normalized) {
      throw SpeechError.noSpeech
    }
    let reasons = AfterquillTranscriber.assessUncertainty(
      text: normalized, detectedLanguage: nil, requestedLanguage: requestedLanguage
    )
    return SpeechTranscript(
      text: normalized,
      modelID: requestedModelID,
      requestedLanguage: requestedLanguage,
      detectedLanguage: nil,
      workerElapsedMs: totalElapsedMs,
      totalElapsedMs: totalElapsedMs,
      isUncertain: !reasons.isEmpty,
      uncertaintyReasons: reasons
    )
  }

  /// Parses JSON output from `parakeet-cli --json` or `parakeet-coreml-cli --json`.
  static func parseJSONOutput(
    status: Int32,
    stdout: Data,
    stderr: Data,
    requestedModelID: String,
    requestedLanguage: String,
    totalElapsedMs: UInt64? = nil
  ) throws -> SpeechTranscript {
    guard status == 0 else {
      let errText = String(decoding: stderr, as: UTF8.self)
      throw AfterquillTranscriber.mapCLIError(stderr: errText, modelID: requestedModelID)
    }
    guard let obj = try? JSONSerialization.jsonObject(with: stdout) as? [String: Any],
      let rawText = obj["text"] as? String
    else {
      throw SpeechError.invalidResponse
    }
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || AfterquillTranscriber.isNonSpeechPlaceholder(trimmed) {
      throw SpeechError.noSpeech
    }
    let rawLang = (obj["detectedLanguage"] as? String) ?? (obj["language"] as? String)
    let detected = rawLang.flatMap { code -> String? in
      let clean = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      guard !clean.isEmpty, clean != "auto", clean.count <= 16 else { return nil }
      return clean
    }
    let workerMs = (obj["workerElapsedMs"] as? NSNumber)?.uint64Value
      ?? (obj["elapsedMs"] as? NSNumber)?.uint64Value
      ?? totalElapsedMs
    let reasons = AfterquillTranscriber.assessUncertainty(
      text: trimmed, detectedLanguage: detected, requestedLanguage: requestedLanguage
    )
    return SpeechTranscript(
      text: trimmed,
      modelID: requestedModelID,
      requestedLanguage: requestedLanguage,
      detectedLanguage: detected,
      workerElapsedMs: workerMs,
      totalElapsedMs: totalElapsedMs,
      isUncertain: !reasons.isEmpty,
      uncertaintyReasons: reasons
    )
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
    if let readinessProblem = runtimePaths.validateAfterquill(requireSandbox: false) {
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
    if let readinessProblem = runtimePaths.validateAfterquill(requireSandbox: false) {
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
    if let readinessProblem = runtimePaths.validateAfterquill(requireSandbox: false) {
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
    if let readinessProblem = runtimePaths.validateAfterquill(requireSandbox: false) {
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
    if let readinessProblem = runtimePaths.validateAfterquill(requireSandbox: false) {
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

    var installedModels: [SpeechModelDescriptor] = []
    for item in installedRaw {
      guard (item["kind"] as? String) == "speech",
        let id = item["id"] as? String,
        AfterquillTranscriber.isSafeModelID(id)
      else { continue }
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
      let installed = installedModels.first { $0.id == id }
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
          installedAtUnix: installed?.installedAtUnix,
          verifiedAtUnix: installed?.verifiedAtUnix,
          totalSizeBytes: installed?.totalSizeBytes,
          fileSHA256: (files.first?["sha256"] as? String) ?? installed?.fileSHA256,
          isCompatible: compatible,
          isVerified: installed != nil
        )
      )
    }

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

// MARK: - Observable Service Coordinator

@MainActor @Observable final class LocalSpeechService {
  static let shared = LocalSpeechService()
  nonisolated static let defaultModelID = "whisper-small-q5_1"
  static let languageKey = "windwake.speech.language"

  private(set) var readiness: SpeechReadiness
  private(set) var runtimeCapabilities: SpeechRuntimeCapabilities
  private(set) var catalogModels: [SpeechModelDescriptor] = []
  private(set) var installedModels: [SpeechModelDescriptor] = []
  private(set) var discoveredModels: [DiscoveredSpeechModel] = []
  private(set) var unsupportedModels: [UnsupportedSpeechCandidate] = []
  private(set) var authorizedFolders: [AuthorizedModelFolder] = []
  private(set) var discoveryWarnings: [String] = []
  private(set) var selectedModelID: String?
  private(set) var language: String
  private(set) var migrationNotice: String?
  private(set) var isRefreshing = false
  private(set) var isTranscribing = false
  private(set) var installingModelID: String?
  private(set) var installProgressText = ""
  private(set) var lastError: String?

  var isReady: Bool { readiness.isReady }
  /// Compatible, locally available, AND runnable with the currently bundled runtimes.
  var compatibleInstalledModels: [SpeechModelDescriptor] {
    installedModels.filter { $0.isRunnable }
  }
  /// Discovered models that are valid on disk but missing their matching standalone runtime.
  var runtimeMissingModels: [SpeechModelDescriptor] {
    installedModels.filter { $0.isCompatible && $0.isInstalled && !$0.runtimeAvailable }
  }
  var selectedModel: SpeechModelDescriptor? {
    guard let selectedModelID else { return nil }
    return compatibleInstalledModels.first { $0.id == selectedModelID }
  }

  @ObservationIgnored let runtimePaths: SpeechRuntimePaths
  @ObservationIgnored let dataDirectory: URL
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let transcriber: any SpeechTranscribing
  @ObservationIgnored private let usesCustomTranscriber: Bool
  @ObservationIgnored private let modelManager: any SpeechModelManaging
  @ObservationIgnored private let requireSandbox: Bool
  @ObservationIgnored private let usesCustomModelManager: Bool
  @ObservationIgnored private let explicitKnownCacheRoots: [SpeechCacheRoot]?
  @ObservationIgnored private let folderStore: SpeechFolderAuthorizationStore
  @ObservationIgnored private let scanner: SpeechModelScanner
  @ObservationIgnored private let minDiscoveredModelBytes: UInt64
  @ObservationIgnored private var managedModelIDs = Set<String>()
  @ObservationIgnored private var discoveredByID: [String: DiscoveredSpeechModel] = [:]
  @ObservationIgnored private var curatedMatchToDiscovered: [String: DiscoveredSpeechModel] = [:]
  @ObservationIgnored private var hasRefreshed = false
  @ObservationIgnored private var refreshGeneration = 0
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var installTask: Task<Void, Never>?
  @ObservationIgnored private var activeTranscriptionTask: Task<SpeechTranscript, Error>?

  init(
    runtimePaths: SpeechRuntimePaths = .bundleDefault(),
    dataDirectory: URL = SpeechRuntimePaths.defaultDataDirectory(),
    userDefaults: UserDefaults = .standard,
    transcriber: (any SpeechTranscribing)? = nil,
    modelManager: (any SpeechModelManaging)? = nil,
    requireSandbox: Bool = true,
    knownCacheRoots: [SpeechCacheRoot]? = nil,
    folderStore: SpeechFolderAuthorizationStore? = nil,
    minDiscoveredModelBytes: UInt64 = SpeechModelFormatValidator.defaultMinModelBytes
  ) {
    self.runtimePaths = runtimePaths
    self.dataDirectory = dataDirectory
    self.defaults = userDefaults
    self.requireSandbox = requireSandbox
    self.usesCustomTranscriber = transcriber != nil
    self.usesCustomModelManager = modelManager != nil
    self.explicitKnownCacheRoots = knownCacheRoots
    self.folderStore = folderStore ?? SpeechFolderAuthorizationStore(defaults: userDefaults)
    self.scanner = SpeechModelScanner()
    self.minDiscoveredModelBytes = minDiscoveredModelBytes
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
    self.runtimeCapabilities = runtimePaths.capabilities(requireSandbox: requireSandbox)
    self.authorizedFolders = self.folderStore.loadFolders()
    self.migrationNotice = SpeechPreferencesMigration.run(defaults: userDefaults)
    self.selectedModelID = userDefaults.string(forKey: SpeechPreferencesMigration.selectedModelKey)
    self.language = AfterquillTranscriber.sanitizeLanguage(
      userDefaults.string(forKey: Self.languageKey) ?? "auto"
    )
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

    let runtimeProblem = runtimePaths.validate(requireSandbox: requireSandbox)
    let caps = runtimePaths.capabilities(requireSandbox: requireSandbox)
    runtimeCapabilities = caps
    authorizedFolders = folderStore.loadFolders()

    let roots = explicitKnownCacheRoots
      ?? (usesCustomModelManager ? [] : SpeechModelScanner.knownCacheRoots(dataDirectory: dataDirectory))
    let foldersSnapshot = authorizedFolders
    let scanner = self.scanner
    let minBytes = minDiscoveredModelBytes
    let manager = modelManager
    let shouldQueryManager = usesCustomModelManager || caps.hewnHelperAvailable
    let runtimesOK = (runtimeProblem == nil)

    let task = Task { @MainActor [weak self] in
      do {
        var catalogSnapshot: SpeechCatalogSnapshot?
        var managerError: Error?
        if runtimesOK && shouldQueryManager {
          do {
            catalogSnapshot = try await manager.listModels()
          } catch is CancellationError {
            throw CancellationError()
          } catch {
            managerError = error
          }
        }
        guard !Task.isCancelled else { return }

        // Build curated registry from dynamic catalog when available + pinned defaults.
        let curatedRegistry = Self.buildCuratedRegistry(from: catalogSnapshot)
        let discovery = await Task.detached(priority: .utility) {
          scanner.scan(
            knownRoots: roots,
            authorizedFolders: foldersSnapshot,
            curatedModels: curatedRegistry,
            minModelBytes: minBytes
          )
        }.value

        guard let self, self.refreshGeneration == gen, !Task.isCancelled else { return }
        self.hasRefreshed = true
        self.applyRefreshResults(
          runtimeProblem: runtimeProblem,
          capabilities: caps,
          catalogSnapshot: catalogSnapshot,
          managerError: managerError,
          discovery: discovery
        )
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

  /// Grants Windwake permission to scan a user-selected folder for compatible Whisper/Parakeet models.
  @discardableResult
  func addAuthorizedFolder(_ url: URL) async -> String? {
    lastError = nil
    switch folderStore.addFolder(url) {
    case .success(let folder):
      authorizedFolders = folderStore.loadFolders()
      await refresh()
      return "Added folder “\(folder.displayName)”."
    case .failure(let issue):
      lastError = issue.reason
      return nil
    }
  }

  /// Revokes a saved folder bookmark without deleting any user files on disk.
  func removeAuthorizedFolder(id: String) async {
    lastError = nil
    folderStore.removeFolder(id: id)
    authorizedFolders = folderStore.loadFolders()
    await refresh()
  }

  /// Returns whether downloading `id` is permitted and actually needed (prevents duplicate downloads).
  func canDownloadModel(_ id: String) -> Bool {
    guard let entry = catalogModels.first(where: { $0.id == id }) else { return false }
    if entry.isInstalled || entry.reusesExistingModel { return false }
    if curatedMatchToDiscovered[id] != nil { return false }
    return entry.source == .curated && entry.isCompatible && runtimeCapabilities.hewnHelperAvailable
  }

  /// Filters catalog + local + discovered models across name, ID, engine, format, language, license, and cache label.
  func searchModels(query: String, in list: [SpeechModelDescriptor]? = nil) -> [SpeechModelDescriptor] {
    let source = list ?? combinedSearchPool()
    let tokens = query
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
    guard !tokens.isEmpty else { return source }
    return source.filter { model in
      let haystack = [
        model.id,
        model.displayName,
        model.engine.label,
        model.formatLabel,
        model.runtimeName,
        model.licenseName,
        model.source.label,
        model.cacheLabel ?? "",
        model.statusNote ?? "",
        model.unavailableReason ?? "",
        model.languages.joined(separator: " "),
      ].joined(separator: " ").lowercased()
      return tokens.allSatisfy { haystack.contains($0) }
    }
  }

  @discardableResult
  func selectModel(_ id: String) -> Bool {
    if compatibleInstalledModels.contains(where: { $0.id == id }) {
      selectedModelID = id
      defaults.set(id, forKey: SpeechPreferencesMigration.selectedModelKey)
      lastError = nil
      reconcileSelectionAndReadiness()
      return true
    }
    if let missingRuntime = installedModels.first(where: { $0.id == id && !$0.runtimeAvailable }) {
      lastError = missingRuntime.unavailableReason
        ?? "The required standalone speech runtime for “\(missingRuntime.displayName)” isn’t bundled in this Windwake build."
      return false
    }
    return false
  }

  func setLanguage(_ code: String) {
    let sanitized = AfterquillTranscriber.sanitizeLanguage(code)
    language = sanitized
    defaults.set(sanitized, forKey: Self.languageKey)
  }

  func installModel(_ id: String) async {
    guard installingModelID == nil else { return }
    // Avoid duplicate downloads when a matching verified local file already exists.
    if let existing = curatedMatchToDiscovered[id] {
      let label = existing.origin.badgeLabel
      lastError = nil
      installProgressText = ""
      if selectedModelID == nil {
        _ = selectModel(id)
      }
      lastError = "Already available locally in \(label); reusing it instead of downloading a duplicate."
      return
    }
    if let installed = installedModels.first(where: { $0.id == id && $0.isRunnable }) {
      if selectedModelID == nil { _ = selectModel(installed.id) }
      lastError = "“\(installed.displayName)” is already available locally; no download needed."
      return
    }
    guard runtimeCapabilities.hewnHelperAvailable || usesCustomModelManager else {
      lastError = "Curated catalog downloads require the bundled Windwake speech helper (hewn). Add an existing Whisper .bin or Parakeet model folder instead."
      return
    }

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
    let ext = url.pathExtension.lowercased()
    if ext == "gguf" {
      switch SpeechModelFormatValidator.inspectGGUF(at: url, minSizeBytes: minDiscoveredModelBytes) {
      case .success(let info):
        switch SpeechModelFormatValidator.classifyGGUF(info: info, filename: url.lastPathComponent) {
        case .success:
          let parent = url.deletingLastPathComponent()
          _ = await addAuthorizedFolder(parent)
        case .failure(let issue):
          lastError = issue.reason
        }
      case .failure(let issue):
        lastError = issue.reason
      }
      return
    }
    if ext == "bin" {
      if case .failure(let issue) = SpeechModelFormatValidator.validateWhisperGGMLBin(
        at: url, minSizeBytes: minDiscoveredModelBytes
      ) {
        lastError = issue.reason
        return
      }
      // Avoid duplicating an existing Whisper file if `hewn` isn't bundled or if the file matches a known local/curated model.
      if !runtimeCapabilities.hewnHelperAvailable && !usesCustomModelManager {
        _ = await addAuthorizedFolder(url.deletingLastPathComponent())
        return
      }
      if let sha = try? SpeechSHA256.hashFile(at: url) {
        if let existing = installedModels.first(where: { $0.fileSHA256?.lowercased() == sha }) {
          if selectedModelID == nil { _ = selectModel(existing.id) }
          lastError = "This model file is already available as “\(existing.displayName)”; skipped duplicate import."
          return
        }
      }
    } else if let issue = SpeechModelFormatValidator.classifyUnsupportedExtension(for: url) {
      lastError = issue.reason
      return
    }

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
    if let discovered = discoveredByID[id] ?? curatedMatchToDiscovered[id],
      !managedModelIDs.contains(id)
    {
      let minBytes = minDiscoveredModelBytes
      let folderStore = self.folderStore
      let result: Result<String, Error> = await Task.detached(priority: .utility) {
        let verifyBlock: () -> Result<String, Error> = {
          switch discovered.format {
          case .whisperGGMLBin:
            switch SpeechModelFormatValidator.validateWhisperGGMLBin(at: discovered.locationURL, minSizeBytes: minBytes) {
            case .success(let info):
              let sha = (try? SpeechSHA256.hashFile(at: info.resolvedURL)) ?? ""
              if let expected = discovered.fileSHA256?.lowercased(), !expected.isEmpty, sha != expected {
                return .failure(SpeechError.modelUnavailable(id))
              }
              return .success("Verified \(discovered.displayName) (\(sha.prefix(12))…)")
            case .failure(let issue):
              return .failure(SpeechError.invalidModel(issue.reason))
            }
          case .parakeetCoreML:
            switch SpeechModelFormatValidator.validateParakeetCoreMLDirectory(at: discovered.locationURL) {
            case .success(let info):
              return .success("Verified \(discovered.displayName) (\(info.variantLabel))")
            case .failure(let issue):
              return .failure(SpeechError.invalidModel(issue.reason))
            }
          case .parakeetONNX:
            switch SpeechModelFormatValidator.validateParakeetONNXDirectory(at: discovered.locationURL) {
            case .success(let info):
              return .success("Verified \(discovered.displayName) (ONNX \(info.precisionLabel))")
            case .failure(let issue):
              return .failure(SpeechError.invalidModel(issue.reason))
            }
          case .parakeetGGUF:
            switch SpeechModelFormatValidator.inspectGGUF(at: discovered.locationURL, minSizeBytes: minBytes) {
            case .success(let info):
              switch SpeechModelFormatValidator.classifyGGUF(info: info, filename: discovered.locationURL.lastPathComponent) {
              case .success:
                return .success("Verified \(discovered.displayName) (GGUF v\(info.version))")
              case .failure(let issue):
                return .failure(SpeechError.invalidModel(issue.reason))
              }
            case .failure(let issue):
              return .failure(SpeechError.invalidModel(issue.reason))
            }
          }
        }
        if let folderID = discovered.folderAuthorizationID {
          return folderStore.withAccess(folderID: folderID) { _ in verifyBlock() }
            ?? .failure(SpeechError.modelUnavailable(id))
        }
        return verifyBlock()
      }.value
      switch result {
      case .success(let summary): return summary
      case .failure(let err):
        lastError = err.localizedDescription
        return nil
      }
    }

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
    if !managedModelIDs.contains(id), (discoveredByID[id] != nil || curatedMatchToDiscovered[id] != nil) {
      lastError = "External cache and folder models aren’t deleted by Windwake. Remove the folder permission in Authorized Folders if you don’t want it listed."
      return
    }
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
    timeout: Duration = .seconds(180)
  ) async throws -> SpeechTranscript {
    try await transcribeInternal(
      wavURL,
      language: overrideLanguage,
      modelID: overrideModelID,
      timeout: timeout,
      marksTranscribing: true,
      allowFallback: true
    )
  }

  /// Transcribes a bounded rolling partial snapshot without taking the user-visible final
  /// `isTranscribing` flag. Uses the same model selection, fallback policy, sandbox, and cleanup as
  /// final transcription; callers serialize partial work with final work and drop stale revisions.
  func transcribePartial(
    _ wavURL: URL,
    language overrideLanguage: String? = nil,
    modelID overrideModelID: String? = nil,
    timeout: Duration = .seconds(20)
  ) async throws -> SpeechTranscript {
    try await transcribeInternal(
      wavURL,
      language: overrideLanguage,
      modelID: overrideModelID,
      timeout: timeout,
      marksTranscribing: false,
      allowFallback: true
    )
  }

  private func transcribeInternal(
    _ wavURL: URL,
    language overrideLanguage: String?,
    modelID overrideModelID: String?,
    timeout: Duration,
    marksTranscribing: Bool,
    allowFallback: Bool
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
    guard let preferredModelID = chosenID else {
      reconcileSelectionAndReadiness()
      throw error(for: readiness)
    }
    if overrideModelID == nil, !compatibleInstalledModels.contains(where: { $0.id == preferredModelID }) {
      readiness = .selectedModelMissing(preferredModelID)
      throw error(for: readiness)
    }
    if marksTranscribing {
      guard !isTranscribing else {
        throw SpeechError.busy
      }
      isTranscribing = true
    } else if isTranscribing {
      throw SpeechError.busy
    }
    defer {
      if marksTranscribing { isTranscribing = false }
    }

    let lang = AfterquillTranscriber.sanitizeLanguage(overrideLanguage ?? language)
    var candidates: [String] = [preferredModelID]
    if allowFallback {
      candidates += fallbackCandidates(
        excluding: preferredModelID,
        preferredEngine: installedModels.first(where: { $0.id == preferredModelID })?.engine
          ?? discoveredByID[preferredModelID]?.engine
      )
    }

    var firstError: Error?
    for (index, candidateID) in candidates.enumerated() {
      if Task.isCancelled { throw CancellationError() }
      do {
        let transcript = try await runTranscriptionAttempt(
          wavURL: wavURL,
          modelID: candidateID,
          language: lang,
          timeout: timeout,
          marksTranscribing: marksTranscribing
        )
        if index == 0 { return transcript }
        return transcript.markingFallback(from: preferredModelID)
      } catch {
        if index == 0 { firstError = error }
        guard allowFallback, index + 1 < candidates.count,
          SpeechFallbackPolicy.shouldFallback(after: error)
        else {
          if index == 0 { throw error }
          throw firstError ?? error
        }
      }
    }
    throw firstError ?? SpeechError.failed("No local speech model could transcribe the recording.")
  }

  /// Orders fallback candidates: alternate engine (Whisper ↔ Parakeet) first, then same-engine
  /// remaining models, deduplicated against the preferred model.
  private func fallbackCandidates(
    excluding preferredID: String,
    preferredEngine: SpeechEngineKind?
  ) -> [String] {
    let compatible = compatibleInstalledModels.filter { $0.id != preferredID }
    let alternate: [SpeechModelDescriptor]
    let sameEngine: [SpeechModelDescriptor]
    if let preferredEngine {
      alternate = compatible.filter { $0.engine != preferredEngine }
      sameEngine = compatible.filter { $0.engine == preferredEngine }
    } else {
      alternate = compatible
      sameEngine = []
    }
    var seen = Set<String>([preferredID])
    return (alternate + sameEngine).compactMap { model in
      seen.insert(model.id).inserted ? model.id : nil
    }
  }

  private func runTranscriptionAttempt(
    wavURL: URL,
    modelID: String,
    language: String,
    timeout: Duration,
    marksTranscribing: Bool
  ) async throws -> SpeechTranscript {
    if let descriptor = installedModels.first(where: { $0.id == modelID }), !descriptor.runtimeAvailable {
      throw SpeechError.runtimeUnavailable(
        descriptor.unavailableReason
          ?? "The required standalone speech runtime for “\(descriptor.displayName)” isn’t bundled in this Windwake build."
      )
    }

    let resolvedDiscovered = discoveredByID[modelID]
      ?? (!managedModelIDs.contains(modelID) ? curatedMatchToDiscovered[modelID] : nil)
    let folderID = resolvedDiscovered?.folderAuthorizationID
    let runner: any SpeechTranscribing
    if usesCustomTranscriber && (resolvedDiscovered == nil || resolvedDiscovered?.engine == .whisper && managedModelIDs.contains(modelID)) {
      runner = transcriber
    } else if let discovered = resolvedDiscovered {
      switch discovered.format {
      case .whisperGGMLBin:
        runner = WhisperDirectTranscriber(
          runtimePaths: runtimePaths,
          modelURL: discovered.locationURL,
          modelID: modelID,
          requireSandbox: requireSandbox,
          minModelBytes: minDiscoveredModelBytes
        )
      case .parakeetCoreML, .parakeetONNX, .parakeetGGUF:
        guard runtimeCapabilities.isAvailable(for: discovered.runtime) else {
          throw SpeechError.runtimeUnavailable(discovered.runtime.missingRuntimeExplanation)
        }
        runner = ParakeetTranscriber(
          runtimePaths: runtimePaths,
          model: discovered,
          requireSandbox: requireSandbox,
          minModelBytes: minDiscoveredModelBytes
        )
      }
    } else if !runtimeCapabilities.hewnHelperAvailable && runtimeCapabilities.whisperCLIAvailable,
      let managedDiscovered = discoveredByID[modelID]
    {
      runner = WhisperDirectTranscriber(
        runtimePaths: runtimePaths,
        modelURL: managedDiscovered.locationURL,
        modelID: modelID,
        requireSandbox: requireSandbox,
        minModelBytes: minDiscoveredModelBytes
      )
    } else {
      runner = transcriber
    }

    let store = folderStore
    let task = Task.detached(priority: .userInitiated) {
      if let folderID {
        guard let folderURL = store.resolveAccessURL(folderID: folderID) else {
          throw SpeechError.modelUnavailable(modelID)
        }
        let needsAccess = folderURL.windwakeStartSecurityScope()
        defer { if needsAccess { folderURL.windwakeStopSecurityScope() } }
        return try await runner.transcribe(
          wavURL: wavURL, modelID: modelID, language: language, timeout: timeout)
      }
      return try await runner.transcribe(
        wavURL: wavURL, modelID: modelID, language: language, timeout: timeout)
    }
    if marksTranscribing { activeTranscriptionTask = task }
    defer {
      if marksTranscribing, activeTranscriptionTask == task {
        activeTranscriptionTask = nil
      }
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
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

  // MARK: - Merge & Reconciliation

  private func applyRefreshResults(
    runtimeProblem: SpeechReadiness?,
    capabilities: SpeechRuntimeCapabilities,
    catalogSnapshot: SpeechCatalogSnapshot?,
    managerError: Error?,
    discovery: SpeechDiscoveryResult
  ) {
    discoveredModels = discovery.compatibleModels
    unsupportedModels = discovery.unsupportedCandidates
    discoveryWarnings = discovery.warnings

    var managed = catalogSnapshot?.installedModels ?? []
    managedModelIDs = Set(managed.map(\.id))

    var newDiscoveredByID: [String: DiscoveredSpeechModel] = [:]
    var newCuratedMatch: [String: DiscoveredSpeechModel] = [:]
    var externalDescriptors: [SpeechModelDescriptor] = []

    for model in discovery.compatibleModels {
      if model.origin == .managedStore {
        // When `hewn` is absent (or standalone whisper-cli mode), surface managed blobs directly.
        if catalogSnapshot == nil && !managedModelIDs.contains(model.id) {
          let runtimeOK = capabilities.isAvailable(for: model.runtime)
          newDiscoveredByID[model.id] = model
          managed.append(descriptor(from: model, runtimeAvailable: runtimeOK))
        } else if newDiscoveredByID[model.id] == nil {
          newDiscoveredByID[model.id] = model
        }
        continue
      }

      if let curatedID = model.matchedCuratedID {
        if newCuratedMatch[curatedID] == nil {
          newCuratedMatch[curatedID] = model
        }
        // Skip adding a duplicate row if Windwake already manages this exact model ID.
        if managedModelIDs.contains(curatedID) {
          continue
        }
      }
      newDiscoveredByID[model.id] = model
      let runtimeOK = capabilities.isAvailable(for: model.runtime)
      externalDescriptors.append(descriptor(from: model, runtimeAvailable: runtimeOK))
    }

    discoveredByID = newDiscoveredByID
    curatedMatchToDiscovered = newCuratedMatch

    // Enrich curated catalog models: mark already-discovered verified Whisper matches so duplicate downloads are prevented.
    let baseCatalog = catalogSnapshot?.catalogModels ?? (capabilities.whisperCLIAvailable ? Self.fallbackCatalogDescriptors() : [])
    catalogModels = baseCatalog.map { entry in
      if entry.isInstalled {
        let runtimeOK = capabilities.whisperCLIAvailable
        return SpeechModelDescriptor(
          id: entry.id, displayName: entry.displayName, modelVersion: entry.modelVersion,
          source: entry.source, languages: entry.languages,
          downloadSizeBytes: entry.downloadSizeBytes,
          requiredStorageBytes: entry.requiredStorageBytes,
          licenseName: entry.licenseName, licenseURL: entry.licenseURL, sourceURL: entry.sourceURL,
          statusNote: entry.statusNote, isDefault: entry.isDefault, isInstalled: true,
          installedAtUnix: entry.installedAtUnix, verifiedAtUnix: entry.verifiedAtUnix,
          totalSizeBytes: entry.totalSizeBytes, fileSHA256: entry.fileSHA256,
          isCompatible: entry.isCompatible, isVerified: entry.isVerified,
          engine: .whisper, formatLabel: SpeechModelFormat.whisperGGMLBin.label,
          runtimeName: SpeechRuntimeKind.whisperCLI.binaryName,
          runtimeAvailable: runtimeOK,
          localPath: entry.localPath, cacheLabel: entry.cacheLabel,
          reusesExistingModel: false,
          unavailableReason: runtimeOK ? nil : SpeechRuntimeKind.whisperCLI.missingRuntimeExplanation,
          matchedCuratedID: entry.id
        )
      }
      if let reused = newCuratedMatch[entry.id] {
        let runtimeOK = capabilities.isAvailable(for: reused.runtime)
        return SpeechModelDescriptor(
          id: entry.id, displayName: entry.displayName, modelVersion: entry.modelVersion,
          source: .curated, languages: entry.languages,
          downloadSizeBytes: entry.downloadSizeBytes,
          requiredStorageBytes: entry.requiredStorageBytes,
          licenseName: entry.licenseName, licenseURL: entry.licenseURL, sourceURL: entry.sourceURL,
          statusNote: "Available locally in \(reused.origin.badgeLabel) — reused without downloading again.",
          isDefault: entry.isDefault, isInstalled: true,
          installedAtUnix: nil, verifiedAtUnix: nil,
          totalSizeBytes: reused.sizeBytes, fileSHA256: reused.fileSHA256 ?? entry.fileSHA256,
          isCompatible: true, isVerified: true,
          engine: .whisper, formatLabel: reused.format.label,
          runtimeName: reused.runtime.binaryName,
          runtimeAvailable: runtimeOK,
          localPath: reused.locationURL.path(percentEncoded: false),
          cacheLabel: reused.origin.badgeLabel,
          reusesExistingModel: true,
          unavailableReason: runtimeOK ? nil : reused.runtime.missingRuntimeExplanation,
          matchedCuratedID: entry.id
        )
      }
      return SpeechModelDescriptor(
        id: entry.id, displayName: entry.displayName, modelVersion: entry.modelVersion,
        source: entry.source, languages: entry.languages,
        downloadSizeBytes: entry.downloadSizeBytes,
        requiredStorageBytes: entry.requiredStorageBytes,
        licenseName: entry.licenseName, licenseURL: entry.licenseURL, sourceURL: entry.sourceURL,
        statusNote: capabilities.hewnHelperAvailable
          ? entry.statusNote
          : "Catalog downloads require the bundled hewn helper; place or authorize an existing local .bin file to reuse it directly.",
        isDefault: entry.isDefault, isInstalled: false,
        installedAtUnix: nil, verifiedAtUnix: nil,
        totalSizeBytes: nil, fileSHA256: entry.fileSHA256,
        isCompatible: entry.isCompatible, isVerified: false,
        engine: .whisper, formatLabel: SpeechModelFormat.whisperGGMLBin.label,
        runtimeName: SpeechRuntimeKind.whisperCLI.binaryName,
        runtimeAvailable: capabilities.whisperCLIAvailable,
        localPath: nil, cacheLabel: nil, reusesExistingModel: false,
        unavailableReason: capabilities.whisperCLIAvailable ? nil : SpeechRuntimeKind.whisperCLI.missingRuntimeExplanation,
        matchedCuratedID: entry.id
      )
    }

    // Reused curated matches are surfaced once under their curated ID inside installedModels too.
    var mergedInstalled: [SpeechModelDescriptor] = managed.map { model in
      let runtimeOK = capabilities.whisperCLIAvailable
      return SpeechModelDescriptor(
        id: model.id, displayName: model.displayName, modelVersion: model.modelVersion,
        source: model.source, languages: model.languages,
        downloadSizeBytes: model.downloadSizeBytes,
        requiredStorageBytes: model.requiredStorageBytes,
        licenseName: model.licenseName, licenseURL: model.licenseURL, sourceURL: model.sourceURL,
        statusNote: model.statusNote, isDefault: model.isDefault, isInstalled: model.isInstalled,
        installedAtUnix: model.installedAtUnix, verifiedAtUnix: model.verifiedAtUnix,
        totalSizeBytes: model.totalSizeBytes, fileSHA256: model.fileSHA256,
        isCompatible: model.isCompatible, isVerified: model.isVerified,
        engine: model.engine, formatLabel: model.formatLabel,
        runtimeName: model.runtimeName, runtimeAvailable: runtimeOK,
        localPath: newDiscoveredByID[model.id]?.locationURL.path(percentEncoded: false) ?? model.localPath,
        cacheLabel: model.source == .imported ? "Imported" : "Managed",
        reusesExistingModel: false,
        unavailableReason: runtimeOK ? nil : SpeechRuntimeKind.whisperCLI.missingRuntimeExplanation,
        matchedCuratedID: model.matchedCuratedID
      )
    }
    for (curatedID, reused) in newCuratedMatch where !managedModelIDs.contains(curatedID) {
      let runtimeOK = capabilities.isAvailable(for: reused.runtime)
      let catalogEntry = catalogModels.first { $0.id == curatedID }
      mergedInstalled.append(
        SpeechModelDescriptor(
          id: curatedID,
          displayName: catalogEntry?.displayName ?? reused.displayName,
          modelVersion: catalogEntry?.modelVersion ?? curatedID,
          source: .discovered,
          languages: catalogEntry?.languages ?? reused.languages,
          downloadSizeBytes: reused.sizeBytes,
          requiredStorageBytes: reused.sizeBytes,
          licenseName: catalogEntry?.licenseName ?? reused.licenseName,
          licenseURL: catalogEntry?.licenseURL,
          sourceURL: catalogEntry?.sourceURL,
          statusNote: "Available locally in \(reused.origin.badgeLabel) — reused without downloading again.",
          isDefault: catalogEntry?.isDefault ?? (curatedID == Self.defaultModelID),
          isInstalled: true,
          installedAtUnix: nil,
          verifiedAtUnix: nil,
          totalSizeBytes: reused.sizeBytes,
          fileSHA256: reused.fileSHA256,
          isCompatible: true,
          isVerified: true,
          engine: reused.engine,
          formatLabel: reused.format.label,
          runtimeName: reused.runtime.binaryName,
          runtimeAvailable: runtimeOK,
          localPath: reused.locationURL.path(percentEncoded: false),
          cacheLabel: reused.origin.badgeLabel,
          reusesExistingModel: true,
          unavailableReason: runtimeOK ? nil : reused.runtime.missingRuntimeExplanation,
          matchedCuratedID: curatedID
        )
      )
    }
    for ext in externalDescriptors where ext.matchedCuratedID == nil {
      mergedInstalled.append(ext)
    }

    installedModels = mergedInstalled

    if let runtimeProblem {
      readiness = runtimeProblem
      return
    }
    if let managerError, installedModels.isEmpty {
      lastError = managerError.localizedDescription
      readiness = .missingHelper(managerError.localizedDescription)
      return
    }
    if let managerError {
      discoveryWarnings.append("Managed catalog helper unavailable: \(managerError.localizedDescription)")
    }
    reconcileSelectionAndReadiness()
  }

  private func descriptor(from model: DiscoveredSpeechModel, runtimeAvailable: Bool) -> SpeechModelDescriptor {
    SpeechModelDescriptor(
      id: model.id,
      displayName: model.displayName,
      modelVersion: model.format.label,
      source: .discovered,
      languages: model.languages,
      downloadSizeBytes: 0,
      requiredStorageBytes: model.sizeBytes,
      licenseName: model.licenseName,
      licenseURL: nil,
      sourceURL: nil,
      statusNote: runtimeAvailable ? model.statusNote : model.runtime.missingRuntimeExplanation,
      isDefault: model.matchedCuratedID == Self.defaultModelID,
      isInstalled: true,
      installedAtUnix: nil,
      verifiedAtUnix: nil,
      totalSizeBytes: model.sizeBytes,
      fileSHA256: model.fileSHA256,
      isCompatible: true,
      isVerified: model.isVerified,
      engine: model.engine,
      formatLabel: model.format.label,
      runtimeName: model.runtime.binaryName,
      runtimeAvailable: runtimeAvailable,
      localPath: model.locationURL.path(percentEncoded: false),
      cacheLabel: model.origin.badgeLabel,
      reusesExistingModel: model.origin != .managedStore,
      unavailableReason: runtimeAvailable ? nil : model.runtime.missingRuntimeExplanation,
      matchedCuratedID: model.matchedCuratedID
    )
  }

  private func combinedSearchPool() -> [SpeechModelDescriptor] {
    var seen = Set<String>()
    var out: [SpeechModelDescriptor] = []
    for item in installedModels where seen.insert(item.id).inserted {
      out.append(item)
    }
    for item in catalogModels where seen.insert(item.id).inserted {
      out.append(item)
    }
    return out
  }

  private static func buildCuratedRegistry(from snapshot: SpeechCatalogSnapshot?) -> [KnownCuratedSpeechModel] {
    var byID = Dictionary(uniqueKeysWithValues: KnownCuratedSpeechModel.defaults.map { ($0.id, $0) })
    if let snapshot {
      for model in snapshot.catalogModels {
        if let sha = model.fileSHA256?.lowercased(), sha.count == 64, model.downloadSizeBytes > 0 {
          byID[model.id] = KnownCuratedSpeechModel(
            id: model.id,
            displayName: model.displayName,
            sizeBytes: model.downloadSizeBytes,
            sha256: sha,
            languages: model.languages,
            licenseName: model.licenseName
          )
        }
      }
    }
    return Array(byID.values)
  }

  private static func fallbackCatalogDescriptors() -> [SpeechModelDescriptor] {
    KnownCuratedSpeechModel.defaults.map { entry in
      SpeechModelDescriptor(
        id: entry.id,
        displayName: entry.displayName,
        modelVersion: entry.id,
        source: .curated,
        languages: entry.languages,
        downloadSizeBytes: entry.sizeBytes,
        requiredStorageBytes: entry.sizeBytes,
        licenseName: entry.licenseName,
        licenseURL: nil,
        sourceURL: nil,
        statusNote: "Reused automatically if found locally.",
        isDefault: entry.id == LocalSpeechService.defaultModelID,
        isInstalled: false,
        installedAtUnix: nil,
        verifiedAtUnix: nil,
        totalSizeBytes: nil,
        fileSHA256: entry.sha256,
        isCompatible: true,
        isVerified: false,
        engine: .whisper,
        formatLabel: SpeechModelFormat.whisperGGMLBin.label,
        runtimeName: SpeechRuntimeKind.whisperCLI.binaryName,
        runtimeAvailable: true,
        matchedCuratedID: entry.id
      )
    }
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
      if let selectedModelID,
        let pending = installedModels.first(where: { $0.id == selectedModelID && !$0.runtimeAvailable })
      {
        readiness = .selectedModelMissing(pending.id)
      } else {
        readiness = .noModelInstalled
      }
      return
    }
    if let selectedModelID, !compatible.contains(where: { $0.id == selectedModelID }) {
      // Never silently switch away from a previously selected model that disappeared or lacks a runtime.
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
