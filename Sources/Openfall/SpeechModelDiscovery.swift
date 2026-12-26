#if canImport(CryptoKit)
  import CryptoKit
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Foundation

// MARK: - Engine, Runtime & Format Taxonomy

enum SpeechEngineKind: String, Codable, Equatable, Sendable {
  case whisper
  case parakeet

  var label: String {
    switch self {
    case .whisper: "Whisper"
    case .parakeet: "Parakeet"
    }
  }
}

enum SpeechRuntimeKind: String, Codable, Equatable, Sendable, CaseIterable {
  case whisperCLI
  case parakeetCoreML
  case parakeetONNX
  case parakeetGGUF

  var binaryName: String {
    switch self {
    case .whisperCLI: "whisper-cli"
    case .parakeetCoreML: "parakeet-coreml-cli"
    case .parakeetONNX: "sherpa-onnx-offline"
    case .parakeetGGUF: "parakeet-cli"
    }
  }

  var displayName: String {
    switch self {
    case .whisperCLI: "whisper.cpp (whisper-cli)"
    case .parakeetCoreML: "Parakeet CoreML runtime (parakeet-coreml-cli)"
    case .parakeetONNX: "Parakeet ONNX runtime (sherpa-onnx-offline)"
    case .parakeetGGUF: "Parakeet GGUF runtime (parakeet-cli)"
    }
  }

  var engine: SpeechEngineKind {
    switch self {
    case .whisperCLI: .whisper
    case .parakeetCoreML, .parakeetONNX, .parakeetGGUF: .parakeet
    }
  }

  var missingRuntimeExplanation: String {
    switch self {
    case .whisperCLI:
      "The bundled whisper-cli runtime is missing from Windwake’s speech directory. Reinstall Windwake or continue by typing."
    case .parakeetCoreML:
      "Valid Parakeet CoreML (.mlmodelc) model detected, but no standalone CoreML Parakeet runtime (parakeet-coreml-cli) is bundled in this Windwake build. Use a Whisper ggml (.bin) model, or install a Windwake build with the Parakeet CoreML runtime bundled."
    case .parakeetONNX:
      "Valid Parakeet ONNX (sherpa-onnx) model detected, but no standalone ONNX Parakeet runtime (sherpa-onnx-offline) is bundled in this Windwake build. Use a Whisper ggml (.bin) model, or install a Windwake build with sherpa-onnx-offline bundled."
    case .parakeetGGUF:
      "Valid Parakeet GGUF model detected, but no standalone Parakeet GGUF runtime (parakeet-cli) is bundled in this Windwake build. Use a Whisper ggml (.bin) model, or install a Windwake build with parakeet-cli bundled."
    }
  }
}

enum SpeechModelFormat: String, Codable, Equatable, Sendable {
  case whisperGGMLBin
  case parakeetCoreML
  case parakeetONNX
  case parakeetGGUF

  var label: String {
    switch self {
    case .whisperGGMLBin: "whisper.cpp ggml (.bin)"
    case .parakeetCoreML: "Parakeet CoreML (.mlmodelc)"
    case .parakeetONNX: "Parakeet ONNX (sherpa-onnx)"
    case .parakeetGGUF: "Parakeet GGUF (.gguf)"
    }
  }

  var engine: SpeechEngineKind {
    switch self {
    case .whisperGGMLBin: .whisper
    case .parakeetCoreML, .parakeetONNX, .parakeetGGUF: .parakeet
    }
  }

  var runtime: SpeechRuntimeKind {
    switch self {
    case .whisperGGMLBin: .whisperCLI
    case .parakeetCoreML: .parakeetCoreML
    case .parakeetONNX: .parakeetONNX
    case .parakeetGGUF: .parakeetGGUF
    }
  }
}

enum SpeechDiscoveryOrigin: Equatable, Sendable {
  case managedStore
  case knownCache(label: String)
  case authorizedFolder(label: String)

  var badgeLabel: String {
    switch self {
    case .managedStore: "Managed"
    case .knownCache(let label): "Reused · \(label)"
    case .authorizedFolder(let label): "Folder · \(label)"
    }
  }

  var priority: Int {
    switch self {
    case .managedStore: 0
    case .knownCache: 1
    case .authorizedFolder: 2
    }
  }
}

struct ParakeetONNXFiles: Equatable, Sendable {
  let encoderURL: URL
  let decoderURL: URL
  let joinerURL: URL
  let tokensURL: URL
}

struct DiscoveredSpeechModel: Identifiable, Equatable, Sendable {
  let id: String
  let displayName: String
  let engine: SpeechEngineKind
  let runtime: SpeechRuntimeKind
  let format: SpeechModelFormat
  let locationURL: URL
  let onnxFiles: ParakeetONNXFiles?
  let sizeBytes: UInt64
  let fileSHA256: String?
  let matchedCuratedID: String?
  let origin: SpeechDiscoveryOrigin
  let languages: [String]
  let licenseName: String
  let isVerified: Bool
  let statusNote: String?
  let folderAuthorizationID: String?
}

struct UnsupportedSpeechCandidate: Identifiable, Equatable, Sendable {
  let id: String
  let url: URL
  let displayName: String
  let formatLabel: String
  let reason: String
  let origin: SpeechDiscoveryOrigin
}

struct AuthorizedModelFolder: Identifiable, Codable, Equatable, Sendable {
  let id: String
  let path: String
  let displayName: String
  let bookmarkBase64: String?
  var isAccessible: Bool
  var statusMessage: String?
}

struct SpeechDiscoveryResult: Equatable, Sendable {
  let compatibleModels: [DiscoveredSpeechModel]
  let unsupportedCandidates: [UnsupportedSpeechCandidate]
  let scannedRoots: [String]
  let warnings: [String]
}

struct KnownCuratedSpeechModel: Equatable, Sendable {
  let id: String
  let displayName: String
  let sizeBytes: UInt64
  let sha256: String
  let languages: [String]
  let licenseName: String

  static let defaults: [KnownCuratedSpeechModel] = [
    KnownCuratedSpeechModel(
      id: "whisper-small-q5_1",
      displayName: "Whisper Small (multilingual, q5_1)",
      sizeBytes: 190_085_487,
      sha256: "ae85e4a935d7a567bd102fe55afc16bb595bdb618e11b2fc7591bc08120411bb",
      languages: ["en", "es", "fr", "hi", "kn"],
      licenseName: "MIT"
    ),
    KnownCuratedSpeechModel(
      id: "whisper-large-v3-q5_0",
      displayName: "Whisper Large v3 (multilingual, q5_0)",
      sizeBytes: 1_081_140_203,
      sha256: "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1",
      languages: ["auto"],
      licenseName: "MIT"
    ),
  ]
}

// MARK: - Streaming SHA-256 (CryptoKit on Darwin, pure Swift FIPS 180-4 fallback on Linux)

enum SpeechSHA256 {
  static func hashFile(at url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    #if canImport(CryptoKit)
      var hasher = SHA256()
      while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
        hasher.update(data: chunk)
      }
      return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    #else
      var hasher = PortableSHA256()
      while let chunk = try handle.read(upToCount: 256 * 1024), !chunk.isEmpty {
        hasher.update(chunk)
      }
      return hasher.finalizeHex()
    #endif
  }

  static func hashData(_ data: Data) -> String {
    #if canImport(CryptoKit)
      return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    #else
      var hasher = PortableSHA256()
      hasher.update(data)
      return hasher.finalizeHex()
    #endif
  }

  private struct PortableSHA256 {
    private static let k: [UInt32] = [
      0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
      0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
      0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
      0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
      0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
      0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
      0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
      0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]
    private var h: [UInt32] = [
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    private var buffer: [UInt8] = []
    private var totalBytes: UInt64 = 0

    init() {
      buffer.reserveCapacity(64)
    }

    mutating func update(_ data: Data) {
      totalBytes &+= UInt64(data.count)
      var offset = data.startIndex
      while offset < data.endIndex {
        let need = 64 - buffer.count
        let avail = data.distance(from: offset, to: data.endIndex)
        let take = min(need, avail)
        let next = data.index(offset, offsetBy: take)
        buffer.append(contentsOf: data[offset..<next])
        offset = next
        if buffer.count == 64 {
          processBlock(buffer)
          buffer.removeAll(keepingCapacity: true)
        }
      }
    }

    mutating func finalizeHex() -> String {
      let bitLen = totalBytes &* 8
      buffer.append(0x80)
      while buffer.count % 64 != 56 {
        buffer.append(0)
        if buffer.count == 64 {
          processBlock(buffer)
          buffer.removeAll(keepingCapacity: true)
        }
      }
      for shift in stride(from: 56, through: 0, by: -8) {
        buffer.append(UInt8((bitLen >> UInt64(shift)) & 0xff))
      }
      processBlock(buffer)
      buffer.removeAll(keepingCapacity: false)
      return h.map { String(format: "%08x", $0) }.joined()
    }

    private mutating func processBlock(_ block: [UInt8]) {
      var w = [UInt32](repeating: 0, count: 64)
      for i in 0..<16 {
        let j = i * 4
        w[i] = (UInt32(block[j]) << 24)
          | (UInt32(block[j + 1]) << 16)
          | (UInt32(block[j + 2]) << 8)
          | UInt32(block[j + 3])
      }
      for i in 16..<64 {
        let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
        let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
        w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
      }
      var a = h[0], b = h[1], c = h[2], d = h[3]
      var e = h[4], f = h[5], g = h[6], hh = h[7]
      for i in 0..<64 {
        let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
        let ch = (e & f) ^ ((~e) & g)
        let temp1 = hh &+ s1 &+ ch &+ Self.k[i] &+ w[i]
        let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
        let maj = (a & b) ^ (a & c) ^ (b & c)
        let temp2 = s0 &+ maj
        hh = g
        g = f
        f = e
        e = d &+ temp1
        d = c
        c = b
        b = a
        a = temp1 &+ temp2
      }
      h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d
      h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
    }

    private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
      (x >> n) | (x << (32 - n))
    }
  }
}

// MARK: - Format Validators

struct SpeechFormatIssue: Error, Equatable, Sendable {
  let formatLabel: String
  let reason: String
}

struct WhisperBinInfo: Equatable, Sendable {
  let resolvedURL: URL
  let sizeBytes: UInt64
}

struct GGUFModelInfo: Equatable, Sendable {
  let resolvedURL: URL
  let version: UInt32
  let tensorCount: UInt64
  let metadataCount: UInt64
  let architecture: String?
  let name: String?
  let sizeBytes: UInt64
}

struct ParakeetCoreMLInfo: Equatable, Sendable {
  let resolvedURL: URL
  let variantLabel: String
  let totalSizeBytes: UInt64
  let vocabURL: URL
  let languages: [String]
}

struct ParakeetONNXInfo: Equatable, Sendable {
  let resolvedURL: URL
  let files: ParakeetONNXFiles
  let totalSizeBytes: UInt64
  let precisionLabel: String
}

enum SpeechModelFormatValidator {
  static let defaultMinModelBytes: UInt64 = 1_048_576  // 1 MiB
  private static let maxGGUFStringBytes: UInt64 = 8 * 1024 * 1024
  private static let maxGGUFMetadataEntries: UInt64 = 10_000
  private static let partialExtensions: Set<String> = [
    "part", "partial", "download", "tmp", "incomplete", "crdownload",
  ]
  private static let unsupportedWeightExtensions: [String: (String, String)] = [
    "mlpackage": (
      "CoreML package (.mlpackage)",
      "Uncompiled CoreML .mlpackage detected. Parakeet CoreML requires compiled .mlmodelc directories."
    ),
    "nemo": (
      "NeMo archive (.nemo)",
      "PyTorch/NeMo .nemo archives cannot run directly offline in Windwake. Use Parakeet ONNX (sherpa-onnx), Parakeet GGUF (parakeet.cpp), Parakeet CoreML (.mlmodelc), or a Whisper ggml (.bin) model."
    ),
    "safetensors": (
      "Safetensors (.safetensors)",
      "Safetensors weights aren’t supported directly by Windwake’s offline speech runtimes. Use Whisper ggml (.bin) or a supported Parakeet ONNX/GGUF/CoreML model."
    ),
    "pt": (
      "PyTorch (.pt)",
      "PyTorch checkpoints aren’t supported directly by Windwake’s offline speech runtimes."
    ),
    "pth": (
      "PyTorch (.pth)",
      "PyTorch checkpoints aren’t supported directly by Windwake’s offline speech runtimes."
    ),
    "ckpt": (
      "Checkpoint (.ckpt)",
      "Training checkpoints aren’t supported directly by Windwake’s offline speech runtimes."
    ),
    "mlx": (
      "MLX weights (.mlx)",
      "MLX model weights aren’t supported by Windwake’s bundled offline speech runtimes."
    ),
  ]
  private static let llmArchHints = [
    "llama", "qwen", "smollm", "gemma", "mistral", "phi", "gpt", "deepseek",
    "starcoder", "command-r", "falcon", "mpt", "internlm", "yi", "baichuan",
  ]
  private static let parakeetArchHints = [
    "parakeet", "nemo", "fastconformer", "conformer", "tdt",
  ]

  static func isPartialName(_ name: String) -> Bool {
    let lower = name.lowercased()
    let ext = (lower as NSString).pathExtension
    if partialExtensions.contains(ext) { return true }
    return lower.contains(".weight.bin.partial") || lower.hasSuffix(".downloading")
  }

  static func resolveSafeRegularFile(
    _ url: URL, withinRoot root: URL?
  ) -> Result<(resolved: URL, sizeBytes: UInt64), SpeechFormatIssue> {
    let path = url.path(percentEncoded: false)
    var st = stat()
    guard lstat(path, &st) == 0 else {
      return .failure(SpeechFormatIssue(formatLabel: "Model file", reason: "The file couldn’t be read or no longer exists."))
    }
    let kind = st.st_mode & S_IFMT
    let resolved: URL
    if kind == S_IFLNK {
      guard let root else {
        return .failure(SpeechFormatIssue(formatLabel: "Symlink", reason: "Symbolic links aren’t allowed for standalone model imports."))
      }
      resolved = url.resolvingSymlinksInPath()
      guard isStrictlyInside(resolved, root: root) else {
        return .failure(SpeechFormatIssue(formatLabel: "Symlink", reason: "Symbolic link points outside the scanned model cache folder and was skipped for safety."))
      }
      var targetStat = stat()
      guard stat(resolved.path(percentEncoded: false), &targetStat) == 0,
        (targetStat.st_mode & S_IFMT) == S_IFREG
      else {
        return .failure(SpeechFormatIssue(formatLabel: "Symlink", reason: "Symbolic link target is missing or not a regular file."))
      }
      return .success((resolved, UInt64(max(0, targetStat.st_size))))
    }
    guard kind == S_IFREG else {
      return .failure(SpeechFormatIssue(formatLabel: "Model path", reason: "Expected a regular file."))
    }
    resolved = url.resolvingSymlinksInPath()
    if let root, !isStrictlyInside(resolved, root: root) {
      return .failure(SpeechFormatIssue(formatLabel: "Model path", reason: "File resolves outside the scanned folder."))
    }
    return .success((resolved, UInt64(max(0, st.st_size))))
  }

  static func resolveSafeDirectory(
    _ url: URL, withinRoot root: URL?
  ) -> Result<URL, SpeechFormatIssue> {
    let path = url.path(percentEncoded: false)
    var st = stat()
    guard lstat(path, &st) == 0 else {
      return .failure(SpeechFormatIssue(formatLabel: "Model folder", reason: "The folder couldn’t be read or no longer exists."))
    }
    let kind = st.st_mode & S_IFMT
    if kind == S_IFLNK {
      guard let root else {
        return .failure(SpeechFormatIssue(formatLabel: "Symlink", reason: "Symbolic link folders aren’t allowed here."))
      }
      let resolved = url.resolvingSymlinksInPath()
      guard isStrictlyInside(resolved, root: root) else {
        return .failure(SpeechFormatIssue(formatLabel: "Symlink", reason: "Folder symlink escapes the scanned cache root and was skipped."))
      }
      var targetStat = stat()
      guard stat(resolved.path(percentEncoded: false), &targetStat) == 0,
        (targetStat.st_mode & S_IFMT) == S_IFDIR
      else {
        return .failure(SpeechFormatIssue(formatLabel: "Symlink", reason: "Folder symlink target is missing or not a directory."))
      }
      return .success(resolved)
    }
    guard kind == S_IFDIR else {
      return .failure(SpeechFormatIssue(formatLabel: "Model folder", reason: "Expected a directory."))
    }
    let resolved = url.resolvingSymlinksInPath()
    if let root, !isEqualOrInside(resolved, root: root) {
      return .failure(SpeechFormatIssue(formatLabel: "Model folder", reason: "Folder resolves outside the scanned root."))
    }
    return .success(resolved)
  }

  static func isStrictlyInside(_ candidate: URL, root: URL) -> Bool {
    let candPath = canonicalPath(candidate)
    let rootPath = canonicalPath(root)
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    return candPath.hasPrefix(prefix)
  }

  static func isEqualOrInside(_ candidate: URL, root: URL) -> Bool {
    let candPath = canonicalPath(candidate)
    let rootPath = canonicalPath(root)
    if candPath == rootPath { return true }
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    return candPath.hasPrefix(prefix)
  }

  static func canonicalPath(_ url: URL) -> String {
    url.standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
  }

  static func validateWhisperGGMLBin(
    at url: URL,
    minSizeBytes: UInt64 = defaultMinModelBytes,
    allowWithinRoot root: URL? = nil
  ) -> Result<WhisperBinInfo, SpeechFormatIssue> {
    if isPartialName(url.lastPathComponent) {
      return .failure(SpeechFormatIssue(
        formatLabel: "Incomplete download",
        reason: "This looks like an incomplete download. Finish or remove the partial file in its source folder."
      ))
    }
    let resolvedResult = resolveSafeRegularFile(url, withinRoot: root)
    guard case .success(let fileInfo) = resolvedResult else {
      if case .failure(let issue) = resolvedResult { return .failure(issue) }
      return .failure(SpeechFormatIssue(formatLabel: "Whisper .bin", reason: "The file couldn’t be accessed."))
    }
    guard fileInfo.sizeBytes >= minSizeBytes else {
      return .failure(SpeechFormatIssue(
        formatLabel: "whisper.cpp .bin (invalid)",
        reason: "File is too small (\(formatBytes(fileInfo.sizeBytes))) to be a valid whisper.cpp ggml model."
      ))
    }
    guard let handle = try? FileHandle(forReadingFrom: fileInfo.resolved) else {
      return .failure(SpeechFormatIssue(formatLabel: "Whisper .bin", reason: "Couldn’t open file for reading."))
    }
    defer { try? handle.close() }
    guard let magicData = try? handle.read(upToCount: 4), magicData.count == 4 else {
      return .failure(SpeechFormatIssue(formatLabel: "Whisper .bin", reason: "Couldn’t read model header."))
    }
    let magic = [UInt8](magicData)
    // Verified whisper.cpp ggml header is 0x67676d6c stored little-endian ("lmgg").
    if magic == Array("lmgg".utf8) {
      return .success(WhisperBinInfo(resolvedURL: fileInfo.resolved, sizeBytes: fileInfo.sizeBytes))
    }
    if magic == Array("ggml".utf8) {
      return .failure(SpeechFormatIssue(
        formatLabel: "Legacy/wrong-endian ggml (.bin)",
        reason: "Header reads big-endian 'ggml' instead of whisper.cpp’s little-endian 'lmgg' format. Re-download a whisper.cpp ggml .bin model."
      ))
    }
    if magic == Array("GGUF".utf8) {
      return .failure(SpeechFormatIssue(
        formatLabel: "GGUF file with .bin extension",
        reason: "This file uses the GGUF container format rather than whisper.cpp ggml (.bin, 'lmgg' magic). Bundled whisper-cli requires ggml .bin."
      ))
    }
    return .failure(SpeechFormatIssue(
      formatLabel: "Unsupported .bin file",
      reason: "Header doesn’t match whisper.cpp ggml ('lmgg'). Choose a valid whisper.cpp .bin model file."
    ))
  }

  static func inspectGGUF(
    at url: URL,
    minSizeBytes: UInt64 = defaultMinModelBytes,
    allowWithinRoot root: URL? = nil
  ) -> Result<GGUFModelInfo, SpeechFormatIssue> {
    let resolvedResult = resolveSafeRegularFile(url, withinRoot: root)
    guard case .success(let fileInfo) = resolvedResult else {
      if case .failure(let issue) = resolvedResult { return .failure(issue) }
      return .failure(SpeechFormatIssue(formatLabel: "GGUF model", reason: "The file couldn’t be accessed."))
    }
    guard fileInfo.sizeBytes >= max(32, minSizeBytes) else {
      return .failure(SpeechFormatIssue(
        formatLabel: "GGUF (truncated/invalid)",
        reason: "File is too small (\(formatBytes(fileInfo.sizeBytes))) to be a valid GGUF model."
      ))
    }
    guard let handle = try? FileHandle(forReadingFrom: fileInfo.resolved) else {
      return .failure(SpeechFormatIssue(formatLabel: "GGUF model", reason: "Couldn’t open file for reading."))
    }
    defer { try? handle.close() }
    var cursor = GGUFCursor(handle: handle, fileLength: fileInfo.sizeBytes)
    guard let magic = cursor.readBytes(4) else {
      return .failure(SpeechFormatIssue(formatLabel: "GGUF (corrupt)", reason: "Couldn’t read GGUF header."))
    }
    guard magic == Array("GGUF".utf8) else {
      return .failure(SpeechFormatIssue(formatLabel: "Unsupported .gguf file", reason: "File is missing the GGUF magic header."))
    }
    guard let version = cursor.readUInt32LE(), (2...3).contains(version) else {
      return .failure(SpeechFormatIssue(formatLabel: "GGUF (unsupported version)", reason: "Only GGUF versions 2 and 3 are supported."))
    }
    guard let tensorCount = cursor.readUInt64LE(),
      let metadataCount = cursor.readUInt64LE()
    else {
      return .failure(SpeechFormatIssue(formatLabel: "GGUF (truncated)", reason: "Truncated GGUF header counts."))
    }
    let minAllowedEntries = cursor.remaining / 12 + 1
    guard metadataCount <= minAllowedEntries, metadataCount <= maxGGUFMetadataEntries else {
      return .failure(SpeechFormatIssue(formatLabel: "GGUF (invalid metadata)", reason: "GGUF metadata entry count is invalid or exceeds file bounds."))
    }
    var arch: String?
    var name: String?
    for _ in 0..<metadataCount {
      guard let key = cursor.readString(),
        let valueType = cursor.readUInt32LE()
      else {
        return .failure(SpeechFormatIssue(formatLabel: "GGUF (truncated metadata)", reason: "GGUF metadata ended unexpectedly."))
      }
      let wantString = (key == "general.architecture" || key == "general.name")
      guard let value = cursor.readOrSkipValue(type: valueType, wantString: wantString) else {
        return .failure(SpeechFormatIssue(formatLabel: "GGUF (invalid metadata)", reason: "GGUF metadata contains an invalid or unsupported value."))
      }
      if let value {
        if key == "general.architecture" { arch = value }
        if key == "general.name" { name = value }
      }
    }
    return .success(
      GGUFModelInfo(
        resolvedURL: fileInfo.resolved,
        version: version,
        tensorCount: tensorCount,
        metadataCount: metadataCount,
        architecture: arch,
        name: name,
        sizeBytes: fileInfo.sizeBytes
      )
    )
  }

  static func classifyGGUF(info: GGUFModelInfo, filename: String) -> Result<GGUFModelInfo, SpeechFormatIssue> {
    let archLower = (info.architecture ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let nameLower = ((info.name ?? "") + " " + filename).lowercased()
    if archLower.contains("whisper") || (archLower.isEmpty && nameLower.contains("whisper")) {
      return .failure(SpeechFormatIssue(
        formatLabel: "Whisper GGUF (.gguf)",
        reason: "Whisper GGUF isn’t supported by whisper-cli. Windwake’s bundled whisper-cli requires whisper.cpp ggml (.bin, 'lmgg' header) format."
      ))
    }
    if llmArchHints.contains(where: { archLower.contains($0) }) {
      let label = archLower.isEmpty ? "text/chat" : archLower
      return .failure(SpeechFormatIssue(
        formatLabel: "Text/chat GGUF (\(label))",
        reason: "This GGUF file is a text/chat model (\(label)), not a speech recognition model."
      ))
    }
    if parakeetArchHints.contains(where: { archLower.contains($0) }) {
      return .success(info)
    }
    let archLabel = archLower.isEmpty ? "missing general.architecture" : archLower
    return .failure(SpeechFormatIssue(
      formatLabel: "Unsupported GGUF (\(archLabel))",
      reason: "GGUF architecture “\(archLabel)” isn’t recognized as a Parakeet speech model. Windwake only accepts Parakeet/NeMo/TDT GGUF models for parakeet-cli."
    ))
  }

  static func validateParakeetCoreMLDirectory(
    at url: URL,
    allowWithinRoot root: URL? = nil
  ) -> Result<ParakeetCoreMLInfo, SpeechFormatIssue> {
    let resolvedDirResult = resolveSafeDirectory(url, withinRoot: root)
    guard case .success(let dir) = resolvedDirResult else {
      if case .failure(let issue) = resolvedDirResult { return .failure(issue) }
      return .failure(SpeechFormatIssue(formatLabel: "CoreML model", reason: "Couldn’t access model directory."))
    }
    let fm = FileManager.default
    guard let topNames = try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else {
      return .failure(SpeechFormatIssue(formatLabel: "CoreML model", reason: "Couldn’t read model directory contents."))
    }
    let topSet = Set(topNames)

    // Detect WhisperKit CoreML separately for a clear explanation.
    if topSet.contains("AudioEncoder.mlmodelc") && topSet.contains("TextDecoder.mlmodelc") {
      return .failure(SpeechFormatIssue(
        formatLabel: "WhisperKit CoreML (.mlmodelc)",
        reason: "WhisperKit CoreML models aren’t supported by Windwake’s bundled whisper-cli runtime. Download or point to a whisper.cpp ggml (.bin) model instead."
      ))
    }

    // Check for partial/interrupted download markers anywhere shallowly inside the model directory.
    if let partialName = findPartialDescendant(in: dir, maxEntries: 300) {
      return .failure(SpeechFormatIssue(
        formatLabel: "Incomplete CoreML download",
        reason: "Incomplete download marker “\(partialName)” found inside this folder. Finish downloading or delete the incomplete model folder in its source app before using it."
      ))
    }

    // FluidAudio Parakeet TDT (v2/v3/ultra) layout.
    let tdtRequired = [
      "Preprocessor.mlmodelc",
      "Encoder.mlmodelc",
      "Decoder.mlmodelc",
      "JointDecision.mlmodelc",
    ]
    let unifiedRequired = [
      "parakeet_unified_preprocessor.mlmodelc",
      "parakeet_unified_decoder.mlmodelc",
    ]
    let isTDT = tdtRequired.allSatisfy { topSet.contains($0) }
    let hasUnifiedEncoder = topNames.contains {
      $0.hasPrefix("parakeet_unified_encoder") && $0.hasSuffix(".mlmodelc")
    }
    let hasUnifiedJoint = topNames.contains {
      $0.hasPrefix("parakeet_unified_joint_decision") && $0.hasSuffix(".mlmodelc")
    }
    let isUnified = unifiedRequired.allSatisfy { topSet.contains($0) } && hasUnifiedEncoder && hasUnifiedJoint

    guard isTDT || isUnified else {
      return .failure(SpeechFormatIssue(
        formatLabel: "Unrecognized CoreML folder",
        reason: "Missing required Parakeet CoreML bundles (.mlmodelc) for FluidAudio TDT or Unified layout."
      ))
    }

    let bundlesToCheck: [String]
    let vocabCandidates: [String]
    let variantLabel: String
    if isTDT {
      bundlesToCheck = tdtRequired
      vocabCandidates = ["parakeet_vocab.json", "vocab.json"]
      let lowerName = dir.lastPathComponent.lowercased()
      if lowerName.contains("v2") {
        variantLabel = "Parakeet TDT v2 CoreML"
      } else if lowerName.contains("v3") {
        variantLabel = "Parakeet TDT v3 CoreML"
      } else {
        variantLabel = "Parakeet TDT CoreML"
      }
    } else {
      let encoderName = topNames.first(where: { $0 == "parakeet_unified_encoder_int8.mlmodelc" })
        ?? topNames.first(where: { $0 == "parakeet_unified_encoder.mlmodelc" })
        ?? topNames.first(where: { $0.hasPrefix("parakeet_unified_encoder") && $0.hasSuffix(".mlmodelc") })!
      let jointName = topNames.first(where: {
        $0.hasPrefix("parakeet_unified_joint_decision") && $0.hasSuffix(".mlmodelc")
      })!
      bundlesToCheck = unifiedRequired + [encoderName, jointName]
      vocabCandidates = ["vocab.json", "parakeet_vocab.json"]
      variantLabel = "Parakeet Unified CoreML"
    }

    var totalSize: UInt64 = 0
    for bundleName in bundlesToCheck {
      let bundleURL = dir.appendingPathComponent(bundleName, isDirectory: true)
      guard case .success(let resolvedBundle) = resolveSafeDirectory(bundleURL, withinRoot: dir) else {
        return .failure(SpeechFormatIssue(
          formatLabel: variantLabel,
          reason: "Required CoreML bundle “\(bundleName)” is missing or points outside the model folder."
        ))
      }
      let coremlData = resolvedBundle.appendingPathComponent("coremldata.bin")
      let modelMIL = resolvedBundle.appendingPathComponent("model.mil")
      let hasManifest = fm.fileExists(atPath: coremlData.path(percentEncoded: false))
        || fm.fileExists(atPath: modelMIL.path(percentEncoded: false))
      guard hasManifest else {
        return .failure(SpeechFormatIssue(
          formatLabel: variantLabel,
          reason: "CoreML bundle “\(bundleName)” is incomplete (missing coremldata.bin / model.mil)."
        ))
      }
      let weightFile = resolvedBundle.appendingPathComponent("weights/weight.bin")
      if fm.fileExists(atPath: weightFile.path(percentEncoded: false)) {
        var ws = stat()
        guard lstat(weightFile.path(percentEncoded: false), &ws) == 0,
          (ws.st_mode & S_IFMT) == S_IFREG,
          ws.st_size > 0
        else {
          return .failure(SpeechFormatIssue(
            formatLabel: variantLabel,
            reason: "CoreML bundle “\(bundleName)” has an empty or invalid weight.bin file."
          ))
        }
      }
      totalSize += directorySize(at: resolvedBundle, maxEntries: 100)
    }

    guard let vocabName = vocabCandidates.first(where: { topSet.contains($0) }) else {
      return .failure(SpeechFormatIssue(
        formatLabel: variantLabel,
        reason: "Missing vocabulary file (\(vocabCandidates.joined(separator: " or ")))."
      ))
    }
    let vocabURL = dir.appendingPathComponent(vocabName)
    guard case .success(let vocabFile) = resolveSafeRegularFile(vocabURL, withinRoot: dir),
      vocabFile.sizeBytes > 0,
      vocabFile.sizeBytes <= 16 * 1024 * 1024,
      let vocabData = try? Data(contentsOf: vocabFile.resolved),
      (try? JSONSerialization.jsonObject(with: vocabData)) != nil
    else {
      return .failure(SpeechFormatIssue(
        formatLabel: variantLabel,
        reason: "Vocabulary file “\(vocabName)” is missing, empty, or invalid JSON."
      ))
    }
    totalSize += vocabFile.sizeBytes

    let lowerName = dir.lastPathComponent.lowercased()
    let languages: [String] = lowerName.contains("v3")
      ? ["en", "bg", "hr", "cs", "da", "nl", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"]
      : ["en"]

    return .success(
      ParakeetCoreMLInfo(
        resolvedURL: dir,
        variantLabel: variantLabel,
        totalSizeBytes: totalSize,
        vocabURL: vocabFile.resolved,
        languages: languages
      )
    )
  }

  static func validateParakeetONNXDirectory(
    at url: URL,
    allowWithinRoot root: URL? = nil
  ) -> Result<ParakeetONNXInfo, SpeechFormatIssue> {
    let resolvedDirResult = resolveSafeDirectory(url, withinRoot: root)
    guard case .success(let dir) = resolvedDirResult else {
      if case .failure(let issue) = resolvedDirResult { return .failure(issue) }
      return .failure(SpeechFormatIssue(formatLabel: "ONNX model", reason: "Couldn’t access model directory."))
    }
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else {
      return .failure(SpeechFormatIssue(formatLabel: "ONNX model", reason: "Couldn’t list directory contents."))
    }
    if let partialName = entries.first(where: { isPartialName($0) }) {
      return .failure(SpeechFormatIssue(
        formatLabel: "Incomplete ONNX download",
        reason: "Incomplete download file “\(partialName)” found inside this folder. Finish downloading or remove it before using this model."
      ))
    }

    let sorted = entries.sorted()
    func pickONNX(prefix: String, preferInt8: Bool) -> String? {
      let matches = sorted.filter {
        let low = $0.lowercased()
        return low.hasPrefix(prefix) && low.hasSuffix(".onnx")
      }
      if preferInt8, let exact = matches.first(where: { $0.lowercased().contains(".int8.") }) {
        return exact
      }
      return matches.first(where: { $0.lowercased() == "\(prefix).onnx" }) ?? matches.first
    }

    let preferInt8 = sorted.contains { $0.lowercased().hasPrefix("encoder") && $0.lowercased().contains(".int8.onnx") }
    guard let encoderName = pickONNX(prefix: "encoder", preferInt8: preferInt8),
      let decoderName = pickONNX(prefix: "decoder", preferInt8: preferInt8),
      let joinerName = pickONNX(prefix: "joiner", preferInt8: preferInt8),
      let tokensName = sorted.first(where: { $0.lowercased() == "tokens.txt" })
    else {
      return .failure(SpeechFormatIssue(
        formatLabel: "Incomplete ONNX directory",
        reason: "Parakeet ONNX (sherpa-onnx) requires encoder*.onnx, decoder*.onnx, joiner*.onnx, and tokens.txt."
      ))
    }

    var totalSize: UInt64 = 0
    var resolvedONNX: [URL] = []
    for name in [encoderName, decoderName, joinerName] {
      let fileURL = dir.appendingPathComponent(name)
      guard case .success(let info) = resolveSafeRegularFile(fileURL, withinRoot: dir) else {
        return .failure(SpeechFormatIssue(
          formatLabel: "Parakeet ONNX",
          reason: "ONNX component “\(name)” is unreadable or escapes the model folder."
        ))
      }
      guard info.sizeBytes >= 1024 else {
        return .failure(SpeechFormatIssue(
          formatLabel: "Parakeet ONNX (invalid)",
          reason: "ONNX component “\(name)” is too small (\(formatBytes(info.sizeBytes))) to be valid."
        ))
      }
      if let handle = try? FileHandle(forReadingFrom: info.resolved) {
        let head = (try? handle.read(upToCount: 16)) ?? Data()
        try? handle.close()
        if let first = head.first, first == 0x3C || first == 0x7B {  // '<' (HTML) or '{' (JSON error)
          return .failure(SpeechFormatIssue(
            formatLabel: "Parakeet ONNX (corrupt)",
            reason: "ONNX component “\(name)” appears to contain HTML/JSON error text instead of binary model weights."
          ))
        }
      }
      totalSize += info.sizeBytes
      resolvedONNX.append(info.resolved)
    }

    let tokensURL = dir.appendingPathComponent(tokensName)
    guard case .success(let tokensInfo) = resolveSafeRegularFile(tokensURL, withinRoot: dir),
      tokensInfo.sizeBytes > 0,
      tokensInfo.sizeBytes <= 8 * 1024 * 1024,
      let tokensData = try? Data(contentsOf: tokensInfo.resolved),
      let tokensText = String(data: tokensData, encoding: .utf8),
      tokensText.split(whereSeparator: \.isNewline).count >= 2
    else {
      return .failure(SpeechFormatIssue(
        formatLabel: "Parakeet ONNX (invalid tokens)",
        reason: "Vocabulary file “tokens.txt” is empty or not valid UTF-8."
      ))
    }
    totalSize += tokensInfo.sizeBytes

    let precision = encoderName.lowercased().contains(".int8.") ? "int8" : "fp32"
    return .success(
      ParakeetONNXInfo(
        resolvedURL: dir,
        files: ParakeetONNXFiles(
          encoderURL: resolvedONNX[0],
          decoderURL: resolvedONNX[1],
          joinerURL: resolvedONNX[2],
          tokensURL: tokensInfo.resolved
        ),
        totalSizeBytes: totalSize,
        precisionLabel: precision
      )
    )
  }

  static func classifyUnsupportedExtension(for url: URL) -> SpeechFormatIssue? {
    if isPartialName(url.lastPathComponent) {
      return SpeechFormatIssue(
        formatLabel: "Incomplete download",
        reason: "Partial download file detected. Finish or remove it in its source folder."
      )
    }
    let ext = url.pathExtension.lowercased()
    if let (label, reason) = unsupportedWeightExtensions[ext] {
      return SpeechFormatIssue(formatLabel: label, reason: reason)
    }
    return nil
  }

  private static func findPartialDescendant(in dir: URL, maxEntries: Int) -> String? {
    guard let enumerator = FileManager.default.enumerator(
      at: dir,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else { return nil }
    var seen = 0
    for case let item as URL in enumerator {
      seen += 1
      if seen > maxEntries { break }
      let name = item.lastPathComponent
      if isPartialName(name) { return name }
    }
    return nil
  }

  private static func directorySize(at dir: URL, maxEntries: Int) -> UInt64 {
    guard let enumerator = FileManager.default.enumerator(
      at: dir,
      includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
      options: []
    ) else { return 0 }
    var total: UInt64 = 0
    var seen = 0
    for case let item as URL in enumerator {
      seen += 1
      if seen > maxEntries { break }
      if let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
        values.isRegularFile == true,
        let size = values.fileSize, size > 0
      {
        total += UInt64(size)
      }
    }
    return total
  }

  fileprivate static func formatBytes(_ bytes: UInt64) -> String {
    guard bytes > 0 else { return "0 B" }
    if bytes >= 1_000_000_000 {
      return String(format: "%.2f GB", Double(bytes) / 1_000_000_000.0)
    }
    if bytes >= 1_000_000 {
      return String(format: "%.0f MB", Double(bytes) / 1_000_000.0)
    }
    return String(format: "%.0f KB", max(1.0, Double(bytes) / 1_000.0))
  }
}

private struct GGUFCursor {
  let handle: FileHandle
  let fileLength: UInt64
  var position: UInt64 = 0

  var remaining: UInt64 {
    fileLength > position ? fileLength - position : 0
  }

  mutating func readBytes(_ count: UInt64) -> [UInt8]? {
    guard count <= remaining, count <= 16 * 1024 * 1024 else { return nil }
    do {
      try handle.seek(toOffset: position)
      guard let data = try handle.read(upToCount: Int(count)), UInt64(data.count) == count else {
        return nil
      }
      position += count
      return [UInt8](data)
    } catch {
      return nil
    }
  }

  mutating func skip(_ count: UInt64) -> Bool {
    guard count <= remaining else { return false }
    position += count
    return true
  }

  mutating func readUInt32LE() -> UInt32? {
    guard let b = readBytes(4) else { return nil }
    return UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
  }

  mutating func readUInt64LE() -> UInt64? {
    guard let b = readBytes(8) else { return nil }
    var value: UInt64 = 0
    for i in 0..<8 {
      value |= UInt64(b[i]) << UInt64(i * 8)
    }
    return value
  }

  mutating func readString() -> String? {
    guard let len = readUInt64LE(), len <= 8 * 1024 * 1024, let bytes = readBytes(len) else {
      return nil
    }
    return String(bytes: bytes, encoding: .utf8)
  }

  private static func scalarSize(_ type: UInt32) -> UInt64? {
    switch type {
    case 0, 1, 7: 1
    case 2, 3: 2
    case 4, 5, 6: 4
    case 10, 11, 12: 8
    default: nil
    }
  }

  mutating func readOrSkipValue(type: UInt32, wantString: Bool) -> String?? {
    if type == 8 {
      if wantString {
        guard let str = readString() else { return nil }
        return .some(str)
      }
      guard let len = readUInt64LE(), skip(len) else { return nil }
      return .some(nil)
    }
    if type == 9 {
      guard !wantString, let elemType = readUInt32LE(), let count = readUInt64LE() else {
        return nil
      }
      if let size = Self.scalarSize(elemType) {
        let (total, overflow) = size.multipliedReportingOverflow(by: count)
        guard !overflow, skip(total) else { return nil }
        return .some(nil)
      }
      guard count <= remaining else { return nil }
      if elemType == 8 {
        for _ in 0..<count {
          guard let len = readUInt64LE(), skip(len) else { return nil }
        }
        return .some(nil)
      }
      return nil
    }
    guard !wantString, let size = Self.scalarSize(type), skip(size) else { return nil }
    return .some(nil)
  }
}

// MARK: - Authorized Folder Permission Store

extension URL {
  func windwakeStartSecurityScope() -> Bool {
    #if os(macOS)
      return startAccessingSecurityScopedResource()
    #else
      return false
    #endif
  }

  func windwakeStopSecurityScope() {
    #if os(macOS)
      stopAccessingSecurityScopedResource()
    #endif
  }
}

final class SpeechFolderAuthorizationStore: @unchecked Sendable {
  static let defaultsKey = "windwake.speech.authorizedFolders"

  private let defaults: UserDefaults
  private let lock = NSLock()

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  func loadFolders() -> [AuthorizedModelFolder] {
    lock.lock()
    defer { lock.unlock() }
    guard let data = defaults.data(forKey: Self.defaultsKey),
      let decoded = try? JSONDecoder().decode([AuthorizedModelFolder].self, from: data)
    else {
      return []
    }
    return decoded.map { Self.refreshAccessibility($0) }
  }

  @discardableResult
  func addFolder(_ url: URL) -> Result<AuthorizedModelFolder, SpeechFormatIssue> {
    guard url.isFileURL else {
      return .failure(SpeechFormatIssue(formatLabel: "Folder", reason: "Choose a local folder on this Mac."))
    }
    let needsAccess = url.windwakeStartSecurityScope()
    defer { if needsAccess { url.windwakeStopSecurityScope() } }

    let canonical = SpeechModelFormatValidator.canonicalPath(url)
    var st = stat()
    guard stat(canonical, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
      return .failure(SpeechFormatIssue(formatLabel: "Folder", reason: "The selected path isn’t an accessible folder."))
    }

    var bookmarkBase64: String?
    #if os(macOS)
      if let data = try? url.bookmarkData(
        options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      ) {
        bookmarkBase64 = data.base64EncodedString()
      }
    #endif

    let folderID = "folder-" + SpeechSHA256.hashData(Data(canonical.utf8)).prefix(16)
    let displayName = url.lastPathComponent.isEmpty ? canonical : url.lastPathComponent
    let entry = AuthorizedModelFolder(
      id: folderID,
      path: canonical,
      displayName: displayName,
      bookmarkBase64: bookmarkBase64,
      isAccessible: true,
      statusMessage: nil
    )

    lock.lock()
    var current = loadRawUnlocked()
    current.removeAll { $0.id == folderID || $0.path == canonical }
    current.append(entry)
    saveRawUnlocked(current)
    lock.unlock()
    return .success(entry)
  }

  func removeFolder(id: String) {
    lock.lock()
    var current = loadRawUnlocked()
    current.removeAll { $0.id == id }
    saveRawUnlocked(current)
    lock.unlock()
  }

  func withAccess<T>(folderID: String?, _ body: (URL) throws -> T) rethrows -> T? {
    guard let folderID else { return nil }
    lock.lock()
    let match = loadRawUnlocked().first(where: { $0.id == folderID })
    lock.unlock()
    guard let match else { return nil }
    return try Self.withFolderURL(match, body)
  }

  static func withFolderURL<T>(_ folder: AuthorizedModelFolder, _ body: (URL) throws -> T) rethrows -> T? {
    let resolvedURL = resolveURL(for: folder).url
    guard let resolvedURL else { return nil }
    let needsAccess = resolvedURL.windwakeStartSecurityScope()
    defer { if needsAccess { resolvedURL.windwakeStopSecurityScope() } }
    return try body(resolvedURL)
  }

  func resolveAccessURL(folderID: String) -> URL? {
    lock.lock()
    let match = loadRawUnlocked().first(where: { $0.id == folderID })
    lock.unlock()
    guard let match else { return nil }
    return Self.resolveURL(for: match).url
  }

  private func loadRawUnlocked() -> [AuthorizedModelFolder] {
    guard let data = defaults.data(forKey: Self.defaultsKey),
      let decoded = try? JSONDecoder().decode([AuthorizedModelFolder].self, from: data)
    else {
      return []
    }
    return decoded
  }

  private func saveRawUnlocked(_ folders: [AuthorizedModelFolder]) {
    if let data = try? JSONEncoder().encode(folders) {
      defaults.set(data, forKey: Self.defaultsKey)
    }
  }

  private static func refreshAccessibility(_ folder: AuthorizedModelFolder) -> AuthorizedModelFolder {
    var updated = folder
    let resolution = resolveURL(for: folder)
    guard let url = resolution.url else {
      updated.isAccessible = false
      updated.statusMessage = resolution.problem ?? "Folder permission expired. Remove and re-add this folder."
      return updated
    }
    let needsAccess = url.windwakeStartSecurityScope()
    defer { if needsAccess { url.windwakeStopSecurityScope() } }
    var st = stat()
    if stat(url.path(percentEncoded: false), &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR {
      updated.isAccessible = true
      updated.statusMessage = nil
    } else {
      updated.isAccessible = false
      updated.statusMessage = "Folder isn’t currently accessible (it may have been moved or disconnected)."
    }
    return updated
  }

  private static func resolveURL(for folder: AuthorizedModelFolder) -> (url: URL?, problem: String?) {
    #if os(macOS)
      if let b64 = folder.bookmarkBase64, let data = Data(base64Encoded: b64) {
        var stale = false
        if let resolved = try? URL(
          resolvingBookmarkData: data,
          options: [.withSecurityScope],
          relativeTo: nil,
          bookmarkDataIsStale: &stale
        ) {
          return (resolved, stale ? "Bookmark is stale; re-add this folder if access fails." : nil)
        }
        return (nil, "Folder permission was revoked or stale. Remove and add the folder again.")
      }
    #endif
    return (URL(fileURLWithPath: folder.path, isDirectory: true), nil)
  }
}

// MARK: - Read-Only Known Cache & Folder Scanner

struct SpeechCacheRoot: Equatable, Sendable {
  let url: URL
  let origin: SpeechDiscoveryOrigin
  let folderAuthorizationID: String?
}

final class SpeechModelScanner: @unchecked Sendable {
  private struct HashCacheKey: Hashable {
    let path: String
    let sizeBytes: UInt64
    let mtimeUnix: Double
  }

  private let lock = NSLock()
  private var shaCache: [HashCacheKey: String] = [:]

  /// Returns read-only known speech model cache directories.
  /// Intentionally excludes `~/Documents`, `~/Desktop`, and `~/Downloads` so Windwake never
  /// triggers unexpected macOS TCC folder prompts without explicit user consent.
  /// Never executes or references `/Applications/Hex.app` or `/Applications/Afterquill.app`.
  static func knownCacheRoots(dataDirectory: URL) -> [SpeechCacheRoot] {
    var roots: [SpeechCacheRoot] = [
      SpeechCacheRoot(
        url: dataDirectory.appendingPathComponent("models", isDirectory: true),
        origin: .managedStore,
        folderAuthorizationID: nil
      )
    ]
    let home = FileManager.default.homeDirectoryForCurrentUser
    #if os(macOS)
      let appSupport =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? home.appendingPathComponent("Library/Application Support", isDirectory: true)
      let candidates: [(URL, String)] = [
        (appSupport.appendingPathComponent("FluidAudio/Models", isDirectory: true), "FluidAudio"),
        (appSupport.appendingPathComponent("Hex", isDirectory: true), "Hex cache"),
        (appSupport.appendingPathComponent("com.kitlangton.Hex", isDirectory: true), "Hex cache"),
        (appSupport.appendingPathComponent("is.anomaly.hex", isDirectory: true), "Hex cache"),
        (appSupport.appendingPathComponent("dev.nullkind.hewn/models", isDirectory: true), "Afterquill cache"),
        (appSupport.appendingPathComponent("MacWhisper", isDirectory: true), "MacWhisper"),
        (appSupport.appendingPathComponent("superwhisper", isDirectory: true), "superwhisper"),
        (appSupport.appendingPathComponent("Handy", isDirectory: true), "Handy"),
        (home.appendingPathComponent(".cache/whisper", isDirectory: true), "whisper cache"),
        (home.appendingPathComponent(".cache/whisper.cpp", isDirectory: true), "whisper.cpp cache"),
        (home.appendingPathComponent(".cache/parakeet", isDirectory: true), "Parakeet cache"),
        (home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true), "Hugging Face"),
        (home.appendingPathComponent(".local/share/whisper", isDirectory: true), "local whisper"),
        (home.appendingPathComponent(".local/share/dev.nullkind.hewn/models", isDirectory: true), "Afterquill cache"),
      ]
      for (url, label) in candidates {
        roots.append(SpeechCacheRoot(url: url, origin: .knownCache(label: label), folderAuthorizationID: nil))
      }
    #else
      let env = ProcessInfo.processInfo.environment
      let xdgData = env["XDG_DATA_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        ?? home.appendingPathComponent(".local/share", isDirectory: true)
      let xdgCache = env["XDG_CACHE_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        ?? home.appendingPathComponent(".cache", isDirectory: true)
      let candidates: [(URL, String)] = [
        (xdgData.appendingPathComponent("dev.nullkind.hewn/models", isDirectory: true), "Afterquill cache"),
        (xdgData.appendingPathComponent("whisper", isDirectory: true), "local whisper"),
        (xdgCache.appendingPathComponent("whisper", isDirectory: true), "whisper cache"),
        (xdgCache.appendingPathComponent("whisper.cpp", isDirectory: true), "whisper.cpp cache"),
        (xdgCache.appendingPathComponent("parakeet", isDirectory: true), "Parakeet cache"),
        (xdgCache.appendingPathComponent("huggingface/hub", isDirectory: true), "Hugging Face"),
      ]
      for (url, label) in candidates {
        roots.append(SpeechCacheRoot(url: url, origin: .knownCache(label: label), folderAuthorizationID: nil))
      }
    #endif
    return roots
  }

  func scan(
    knownRoots: [SpeechCacheRoot],
    authorizedFolders: [AuthorizedModelFolder],
    curatedModels: [KnownCuratedSpeechModel] = KnownCuratedSpeechModel.defaults,
    minModelBytes: UInt64 = SpeechModelFormatValidator.defaultMinModelBytes,
    maxDepth: Int = 5,
    maxEntriesPerRoot: Int = 1_500
  ) -> SpeechDiscoveryResult {
    var compatible: [DiscoveredSpeechModel] = []
    var unsupported: [UnsupportedSpeechCandidate] = []
    var scannedRoots: [String] = []
    var warnings: [String] = []

    let curatedBySize = Dictionary(grouping: curatedModels, by: \.sizeBytes)

    for root in knownRoots {
      var st = stat()
      guard stat(root.url.path(percentEncoded: false), &st) == 0,
        (st.st_mode & S_IFMT) == S_IFDIR
      else {
        continue
      }
      scannedRoots.append(SpeechModelFormatValidator.canonicalPath(root.url))
      scanRoot(
        root,
        curatedBySize: curatedBySize,
        minModelBytes: minModelBytes,
        maxDepth: maxDepth,
        maxEntries: maxEntriesPerRoot,
        compatible: &compatible,
        unsupported: &unsupported
      )
    }

    for folder in authorizedFolders {
      let result: Void? = SpeechFolderAuthorizationStore.withFolderURL(folder) { url in
        var st = stat()
        guard stat(url.path(percentEncoded: false), &st) == 0,
          (st.st_mode & S_IFMT) == S_IFDIR
        else {
          warnings.append("Authorized folder “\(folder.displayName)” isn’t accessible.")
          return
        }
        let root = SpeechCacheRoot(
          url: url,
          origin: .authorizedFolder(label: folder.displayName),
          folderAuthorizationID: folder.id
        )
        scannedRoots.append(SpeechModelFormatValidator.canonicalPath(url))
        scanRoot(
          root,
          curatedBySize: curatedBySize,
          minModelBytes: minModelBytes,
          maxDepth: maxDepth,
          maxEntries: maxEntriesPerRoot,
          compatible: &compatible,
          unsupported: &unsupported
        )
      }
      if result == nil {
        warnings.append("Permission for folder “\(folder.displayName)” expired; remove and add it again.")
      }
    }

    let dedupedCompatible = deduplicateCompatible(compatible)
    let dedupedUnsupported = deduplicateUnsupported(unsupported)
    return SpeechDiscoveryResult(
      compatibleModels: dedupedCompatible,
      unsupportedCandidates: dedupedUnsupported,
      scannedRoots: scannedRoots,
      warnings: warnings
    )
  }

  private func scanRoot(
    _ root: SpeechCacheRoot,
    curatedBySize: [UInt64: [KnownCuratedSpeechModel]],
    minModelBytes: UInt64,
    maxDepth: Int,
    maxEntries: Int,
    compatible: inout [DiscoveredSpeechModel],
    unsupported: inout [UnsupportedSpeechCandidate]
  ) {
    let canonicalRoot = root.url.standardizedFileURL.resolvingSymlinksInPath()
    let fm = FileManager.default

    // 1. Inspect Hewn/Afterquill-style `models/installed/*.json` stores (blobs have no `.bin` extension).
    scanHewnStyleStoreIfPresent(
      at: canonicalRoot,
      root: root,
      curatedBySize: curatedBySize,
      minModelBytes: minModelBytes,
      compatible: &compatible,
      unsupported: &unsupported
    )

    // 2. Bounded breadth-first walk (avoids recursing into validated CoreML/ONNX model directories).
    var queue: [(url: URL, depth: Int)] = [(canonicalRoot, 0)]
    var visitedDirs = Set<String>()
    var entriesSeen = 0

    while !queue.isEmpty, entriesSeen < maxEntries {
      let (dir, depth) = queue.removeFirst()
      let dirCanonical = SpeechModelFormatValidator.canonicalPath(dir)
      if visitedDirs.contains(dirCanonical) { continue }
      visitedDirs.insert(dirCanonical)

      // Skip raw blob stores already read via installed/*.json.
      if dir.lastPathComponent == "blobs" && dir.deletingLastPathComponent().lastPathComponent == "models" {
        continue
      }

      guard let items = try? fm.contentsOfDirectory(atPath: dir.path(percentEncoded: false)) else {
        continue
      }
      let sortedItems = items.sorted()

      // Check whether this directory itself is a CoreML or ONNX model bundle.
      if depth > 0 || root.origin != .managedStore {
        if let dirOutcome = inspectDirectoryAsModel(
          dir,
          entries: sortedItems,
          withinRoot: canonicalRoot,
          root: root,
          compatible: &compatible,
          unsupported: &unsupported
        ), dirOutcome {
          continue
        }
      }

      for name in sortedItems {
        if name == ".DS_Store" || name == ".git" { continue }
        entriesSeen += 1
        if entriesSeen > maxEntries { break }
        let itemURL = dir.appendingPathComponent(name)
        var st = stat()
        guard lstat(itemURL.path(percentEncoded: false), &st) == 0 else { continue }
        let fileType = st.st_mode & S_IFMT

        if fileType == S_IFLNK {
          let resolved = itemURL.resolvingSymlinksInPath()
          guard SpeechModelFormatValidator.isStrictlyInside(resolved, root: canonicalRoot) else {
            if isInterestingCandidateName(name) {
              unsupported.append(
                UnsupportedSpeechCandidate(
                  id: candidateID(for: itemURL),
                  url: itemURL,
                  displayName: name,
                  formatLabel: "External symlink",
                  reason: "Symbolic link points outside this model folder and was skipped for safety.",
                  origin: root.origin
                )
              )
            }
            continue
          }
          var targetStat = stat()
          guard stat(resolved.path(percentEncoded: false), &targetStat) == 0 else { continue }
          if (targetStat.st_mode & S_IFMT) == S_IFREG {
            inspectFile(
              itemURL,
              withinRoot: canonicalRoot,
              root: root,
              curatedBySize: curatedBySize,
              minModelBytes: minModelBytes,
              compatible: &compatible,
              unsupported: &unsupported
            )
          } else if (targetStat.st_mode & S_IFMT) == S_IFDIR, depth < maxDepth {
            queue.append((resolved, depth + 1))
          }
          continue
        }

        if fileType == S_IFDIR {
          if name.lowercased().hasSuffix(".mlpackage") {
            unsupported.append(
              UnsupportedSpeechCandidate(
                id: candidateID(for: itemURL),
                url: itemURL,
                displayName: name,
                formatLabel: "CoreML package (.mlpackage)",
                reason: "Uncompiled CoreML .mlpackage detected. Parakeet CoreML requires compiled .mlmodelc directories.",
                origin: root.origin
              )
            )
            continue
          }
          if name.lowercased().hasSuffix(".mlmodelc") {
            continue
          }
          if depth < maxDepth {
            queue.append((itemURL, depth + 1))
          }
          continue
        }

        if fileType == S_IFREG {
          inspectFile(
            itemURL,
            withinRoot: canonicalRoot,
            root: root,
            curatedBySize: curatedBySize,
            minModelBytes: minModelBytes,
            compatible: &compatible,
            unsupported: &unsupported
          )
        }
      }
    }
  }

  private func scanHewnStyleStoreIfPresent(
    at rootURL: URL,
    root: SpeechCacheRoot,
    curatedBySize: [UInt64: [KnownCuratedSpeechModel]],
    minModelBytes: UInt64,
    compatible: inout [DiscoveredSpeechModel],
    unsupported: inout [UnsupportedSpeechCandidate]
  ) {
    let installedDir = rootURL.appendingPathComponent("installed", isDirectory: true)
    let blobsDir = rootURL.appendingPathComponent("blobs/sha256", isDirectory: true)
    let fm = FileManager.default
    guard let recordNames = try? fm.contentsOfDirectory(atPath: installedDir.path(percentEncoded: false)) else {
      return
    }
    for name in recordNames.sorted() where name.hasSuffix(".json") {
      let recordURL = installedDir.appendingPathComponent(name)
      guard let data = try? Data(contentsOf: recordURL),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let kind = json["kind"] as? String,
        kind == "speech",
        let id = json["id"] as? String,
        let files = json["files"] as? [[String: Any]],
        let first = files.first,
        let sha = first["blobSha256"] as? String,
        isValidHexSHA256(sha)
      else {
        continue
      }
      let blobURL = blobsDir.appendingPathComponent(sha)
      switch SpeechModelFormatValidator.validateWhisperGGMLBin(
        at: blobURL, minSizeBytes: minModelBytes, allowWithinRoot: rootURL
      ) {
      case .success(let info):
        // Avoid emitting Windwake's own managed store as a duplicate external discovery — LocalSpeechService
        // already lists managed records via AfterquillModelManager (or uses this when `hewn` is absent).
        if root.origin == .managedStore {
          let curated = matchCurated(
            sizeBytes: info.sizeBytes,
            fileURL: info.resolvedURL,
            expectedSHA: sha,
            curatedBySize: curatedBySize
          )
          let displayName = (json["displayName"] as? String) ?? curated?.displayName ?? id
          compatible.append(
            DiscoveredSpeechModel(
              id: id,
              displayName: displayName,
              engine: .whisper,
              runtime: .whisperCLI,
              format: .whisperGGMLBin,
              locationURL: info.resolvedURL,
              onnxFiles: nil,
              sizeBytes: info.sizeBytes,
              fileSHA256: sha,
              matchedCuratedID: curated?.id ?? (curatedBySize.values.flatMap { $0 }.contains { $0.id == id } ? id : nil),
              origin: .managedStore,
              languages: curated?.languages ?? [],
              licenseName: (json["licenseName"] as? String) ?? curated?.licenseName ?? "Unknown",
              isVerified: true,
              statusNote: "Stored in Windwake’s local speech directory.",
              folderAuthorizationID: nil
            )
          )
          continue
        }
        let curated = matchCurated(
          sizeBytes: info.sizeBytes,
          fileURL: info.resolvedURL,
          expectedSHA: sha,
          curatedBySize: curatedBySize
        )
        let displayName = (json["displayName"] as? String) ?? curated?.displayName ?? id
        compatible.append(
          DiscoveredSpeechModel(
            id: discoveredID(format: .whisperGGMLBin, seed: curated?.sha256 ?? info.resolvedURL.path(percentEncoded: false)),
            displayName: displayName,
            engine: .whisper,
            runtime: .whisperCLI,
            format: .whisperGGMLBin,
            locationURL: info.resolvedURL,
            onnxFiles: nil,
            sizeBytes: info.sizeBytes,
            fileSHA256: curated?.sha256 ?? sha,
            matchedCuratedID: curated?.id,
            origin: root.origin,
            languages: curated?.languages ?? [],
            licenseName: (json["licenseName"] as? String) ?? curated?.licenseName ?? "Unknown",
            isVerified: curated != nil,
            statusNote: curated != nil
              ? "Verified match found in \(root.origin.badgeLabel); reused without downloading again."
              : "Detected in \(root.origin.badgeLabel); used directly without copying.",
            folderAuthorizationID: root.folderAuthorizationID
          )
        )
      case .failure(let issue):
        unsupported.append(
          UnsupportedSpeechCandidate(
            id: candidateID(for: blobURL),
            url: blobURL,
            displayName: (json["displayName"] as? String) ?? id,
            formatLabel: issue.formatLabel,
            reason: issue.reason,
            origin: root.origin
          )
        )
      }
    }
  }

  /// Returns `true` if `dir` was consumed as a model bundle (valid or unsupported) so the walker does not descend into its internals.
  private func inspectDirectoryAsModel(
    _ dir: URL,
    entries: [String],
    withinRoot rootURL: URL,
    root: SpeechCacheRoot,
    compatible: inout [DiscoveredSpeechModel],
    unsupported: inout [UnsupportedSpeechCandidate]
  ) -> Bool? {
    let lowerEntries = entries.map { $0.lowercased() }
    let hasMLModelC = lowerEntries.contains { $0.hasSuffix(".mlmodelc") }
    let hasONNX = lowerEntries.contains { $0.hasSuffix(".onnx") }
    guard hasMLModelC || hasONNX else { return nil }

    if hasMLModelC {
      switch SpeechModelFormatValidator.validateParakeetCoreMLDirectory(at: dir, allowWithinRoot: rootURL) {
      case .success(let info):
        let name = humanModelName(from: dir.lastPathComponent, fallback: info.variantLabel)
        compatible.append(
          DiscoveredSpeechModel(
            id: discoveredID(format: .parakeetCoreML, seed: SpeechModelFormatValidator.canonicalPath(info.resolvedURL)),
            displayName: name,
            engine: .parakeet,
            runtime: .parakeetCoreML,
            format: .parakeetCoreML,
            locationURL: info.resolvedURL,
            onnxFiles: nil,
            sizeBytes: info.totalSizeBytes,
            fileSHA256: nil,
            matchedCuratedID: nil,
            origin: root.origin,
            languages: info.languages,
            licenseName: "CC-BY-4.0 / local cache",
            isVerified: true,
            statusNote: "\(info.variantLabel) bundle detected in \(root.origin.badgeLabel).",
            folderAuthorizationID: root.folderAuthorizationID
          )
        )
      case .failure(let issue):
        unsupported.append(
          UnsupportedSpeechCandidate(
            id: candidateID(for: dir),
            url: dir,
            displayName: dir.lastPathComponent,
            formatLabel: issue.formatLabel,
            reason: issue.reason,
            origin: root.origin
          )
        )
      }
      return true
    }

    if hasONNX {
      switch SpeechModelFormatValidator.validateParakeetONNXDirectory(at: dir, allowWithinRoot: rootURL) {
      case .success(let info):
        let lowerDir = dir.lastPathComponent.lowercased()
        if !lowerDir.contains("parakeet") && !lowerDir.contains("nemo") && !lowerDir.contains("tdt") {
          unsupported.append(
            UnsupportedSpeechCandidate(
              id: candidateID(for: dir),
              url: dir,
              displayName: dir.lastPathComponent,
              formatLabel: "Non-Parakeet ONNX bundle",
              reason: "Valid sherpa-onnx transducer files were found, but the folder doesn’t identify a Parakeet/NeMo TDT model. Rename or select a Parakeet ONNX model directory.",
              origin: root.origin
            )
          )
          return true
        }
        let name = humanModelName(from: dir.lastPathComponent, fallback: "Parakeet ONNX (\(info.precisionLabel))")
        let languages = lowerDir.contains("v3")
          ? ["en", "bg", "hr", "cs", "da", "nl", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro", "sk", "sl", "es", "sv", "ru", "uk"]
          : ["en"]
        compatible.append(
          DiscoveredSpeechModel(
            id: discoveredID(format: .parakeetONNX, seed: SpeechModelFormatValidator.canonicalPath(info.resolvedURL)),
            displayName: name,
            engine: .parakeet,
            runtime: .parakeetONNX,
            format: .parakeetONNX,
            locationURL: info.resolvedURL,
            onnxFiles: info.files,
            sizeBytes: info.totalSizeBytes,
            fileSHA256: nil,
            matchedCuratedID: nil,
            origin: root.origin,
            languages: languages,
            licenseName: "CC-BY-4.0 / local cache",
            isVerified: true,
            statusNote: "Parakeet ONNX (\(info.precisionLabel)) bundle detected in \(root.origin.badgeLabel).",
            folderAuthorizationID: root.folderAuthorizationID
          )
        )
      case .failure(let issue):
        unsupported.append(
          UnsupportedSpeechCandidate(
            id: candidateID(for: dir),
            url: dir,
            displayName: dir.lastPathComponent,
            formatLabel: issue.formatLabel,
            reason: issue.reason,
            origin: root.origin
          )
        )
      }
      return true
    }

    return nil
  }

  private func inspectFile(
    _ url: URL,
    withinRoot rootURL: URL,
    root: SpeechCacheRoot,
    curatedBySize: [UInt64: [KnownCuratedSpeechModel]],
    minModelBytes: UInt64,
    compatible: inout [DiscoveredSpeechModel],
    unsupported: inout [UnsupportedSpeechCandidate]
  ) {
    let name = url.lastPathComponent
    let lower = name.lowercased()
    let ext = url.pathExtension.lowercased()

    if let issue = SpeechModelFormatValidator.classifyUnsupportedExtension(for: url) {
      if isInterestingCandidateName(name) || SpeechModelFormatValidator.isPartialName(name) {
        unsupported.append(
          UnsupportedSpeechCandidate(
            id: candidateID(for: url),
            url: url,
            displayName: name,
            formatLabel: issue.formatLabel,
            reason: issue.reason,
            origin: root.origin
          )
        )
      }
      return
    }

    if ext == "bin" {
      // Skip non-speech auxiliary `.bin` files (like CoreML analytics) unless named like a whisper model
      // or sitting directly inside a whisper/user-chosen folder.
      let likelyWhisper = lower.contains("ggml") || lower.contains("whisper")
        || root.origin != .knownCache(label: "FluidAudio")
      guard likelyWhisper else { return }
      switch SpeechModelFormatValidator.validateWhisperGGMLBin(
        at: url, minSizeBytes: minModelBytes, allowWithinRoot: rootURL
      ) {
      case .success(let info):
        let curated = matchCurated(
          sizeBytes: info.sizeBytes,
          fileURL: info.resolvedURL,
          expectedSHA: nil,
          curatedBySize: curatedBySize
        )
        let displayName = curated?.displayName ?? humanModelName(from: url.deletingPathExtension().lastPathComponent, fallback: name)
        compatible.append(
          DiscoveredSpeechModel(
            id: discoveredID(format: .whisperGGMLBin, seed: curated?.sha256 ?? SpeechModelFormatValidator.canonicalPath(info.resolvedURL)),
            displayName: displayName,
            engine: .whisper,
            runtime: .whisperCLI,
            format: .whisperGGMLBin,
            locationURL: info.resolvedURL,
            onnxFiles: nil,
            sizeBytes: info.sizeBytes,
            fileSHA256: curated?.sha256,
            matchedCuratedID: curated?.id,
            origin: root.origin,
            languages: curated?.languages ?? [],
            licenseName: curated?.licenseName ?? "User/cache file",
            isVerified: curated != nil,
            statusNote: curated != nil
              ? "Verified match found in \(root.origin.badgeLabel); reused without downloading again."
              : "Detected in \(root.origin.badgeLabel); used directly without copying.",
            folderAuthorizationID: root.folderAuthorizationID
          )
        )
      case .failure(let issue):
        if lower.contains("whisper") || lower.contains("ggml") || isAuthorizedFolder(root.origin) {
          unsupported.append(
            UnsupportedSpeechCandidate(
              id: candidateID(for: url),
              url: url,
              displayName: name,
              formatLabel: issue.formatLabel,
              reason: issue.reason,
              origin: root.origin
            )
          )
        }
      }
      return
    }

    if ext == "gguf" {
      switch SpeechModelFormatValidator.inspectGGUF(
        at: url, minSizeBytes: minModelBytes, allowWithinRoot: rootURL
      ) {
      case .success(let info):
        switch SpeechModelFormatValidator.classifyGGUF(info: info, filename: name) {
        case .success(let verified):
          let displayName = verified.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? verified.name!
            : humanModelName(from: url.deletingPathExtension().lastPathComponent, fallback: name)
          compatible.append(
            DiscoveredSpeechModel(
              id: discoveredID(format: .parakeetGGUF, seed: SpeechModelFormatValidator.canonicalPath(verified.resolvedURL)),
              displayName: displayName,
              engine: .parakeet,
              runtime: .parakeetGGUF,
              format: .parakeetGGUF,
              locationURL: verified.resolvedURL,
              onnxFiles: nil,
              sizeBytes: verified.sizeBytes,
              fileSHA256: nil,
              matchedCuratedID: nil,
              origin: root.origin,
              languages: lower.contains("v3") ? ["en", "eu"] : ["en"],
              licenseName: "User/cache file",
              isVerified: true,
              statusNote: "Parakeet GGUF (\(verified.architecture ?? "tdt")) detected in \(root.origin.badgeLabel).",
              folderAuthorizationID: root.folderAuthorizationID
            )
          )
        case .failure(let issue):
          unsupported.append(
            UnsupportedSpeechCandidate(
              id: candidateID(for: url),
              url: url,
              displayName: name,
              formatLabel: issue.formatLabel,
              reason: issue.reason,
              origin: root.origin
            )
          )
        }
      case .failure(let issue):
        unsupported.append(
          UnsupportedSpeechCandidate(
            id: candidateID(for: url),
            url: url,
            displayName: name,
            formatLabel: issue.formatLabel,
            reason: issue.reason,
            origin: root.origin
          )
        )
      }
    }
  }

  private func matchCurated(
    sizeBytes: UInt64,
    fileURL: URL,
    expectedSHA: String?,
    curatedBySize: [UInt64: [KnownCuratedSpeechModel]]
  ) -> KnownCuratedSpeechModel? {
    guard let candidates = curatedBySize[sizeBytes], !candidates.isEmpty else {
      return nil
    }
    let sha: String
    if let expectedSHA = expectedSHA?.lowercased(), isValidHexSHA256(expectedSHA) {
      sha = expectedSHA
    } else if let computed = cachedSHA256(for: fileURL, sizeBytes: sizeBytes) {
      sha = computed
    } else {
      return nil
    }
    return candidates.first { $0.sha256.lowercased() == sha }
  }

  private func cachedSHA256(for url: URL, sizeBytes: UInt64) -> String? {
    let path = SpeechModelFormatValidator.canonicalPath(url)
    let mtime = ((try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0
    let key = HashCacheKey(path: path, sizeBytes: sizeBytes, mtimeUnix: mtime)
    lock.lock()
    if let cached = shaCache[key] {
      lock.unlock()
      return cached
    }
    lock.unlock()

    guard let computed = try? SpeechSHA256.hashFile(at: url) else { return nil }
    lock.lock()
    if shaCache.count > 256 { shaCache.removeAll(keepingCapacity: true) }
    shaCache[key] = computed
    lock.unlock()
    return computed
  }

  private func deduplicateCompatible(_ models: [DiscoveredSpeechModel]) -> [DiscoveredSpeechModel] {
    var bestByKey: [String: DiscoveredSpeechModel] = [:]
    for model in models {
      let key: String
      if let sha = model.fileSHA256?.lowercased(), !sha.isEmpty {
        key = "\(model.format.rawValue)|sha|\(sha)"
      } else {
        key = "\(model.format.rawValue)|path|\(SpeechModelFormatValidator.canonicalPath(model.locationURL))"
      }
      if let existing = bestByKey[key] {
        if model.origin.priority < existing.origin.priority {
          bestByKey[key] = model
        }
      } else {
        bestByKey[key] = model
      }
    }
    return bestByKey.values.sorted {
      if $0.origin.priority != $1.origin.priority {
        return $0.origin.priority < $1.origin.priority
      }
      if $0.engine != $1.engine {
        return $0.engine.label < $1.engine.label
      }
      return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
    }
  }

  private func deduplicateUnsupported(_ items: [UnsupportedSpeechCandidate]) -> [UnsupportedSpeechCandidate] {
    var seen = Set<String>()
    var out: [UnsupportedSpeechCandidate] = []
    for item in items {
      let key = SpeechModelFormatValidator.canonicalPath(item.url)
      if seen.insert(key).inserted { out.append(item) }
    }
    return out.sorted {
      $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
    }
  }

  private func isInterestingCandidateName(_ name: String) -> Bool {
    let lower = name.lowercased()
    return lower.contains("whisper") || lower.contains("parakeet") || lower.contains("ggml")
      || lower.contains("tdt") || lower.contains("nemo") || lower.hasSuffix(".gguf")
      || lower.hasSuffix(".nemo") || lower.hasSuffix(".mlpackage") || lower.hasSuffix(".safetensors")
      || lower.hasSuffix(".pt") || lower.hasSuffix(".pth") || lower.hasSuffix(".ckpt")
      || lower.hasSuffix(".mlx")
  }

  private func isAuthorizedFolder(_ origin: SpeechDiscoveryOrigin) -> Bool {
    if case .authorizedFolder = origin { return true }
    return false
  }

  private func discoveredID(format: SpeechModelFormat, seed: String) -> String {
    let prefix: String
    switch format {
    case .whisperGGMLBin: prefix = "local-whisper-"
    case .parakeetCoreML: prefix = "local-parakeet-coreml-"
    case .parakeetONNX: prefix = "local-parakeet-onnx-"
    case .parakeetGGUF: prefix = "local-parakeet-gguf-"
    }
    return prefix + SpeechSHA256.hashData(Data(seed.utf8)).prefix(12)
  }

  private func candidateID(for url: URL) -> String {
    "unsupported-" + SpeechSHA256.hashData(Data(SpeechModelFormatValidator.canonicalPath(url).utf8)).prefix(12)
  }

  private func isValidHexSHA256(_ value: String) -> Bool {
    value.count == 64 && value.utf8.allSatisfy {
      ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 70) || ($0 >= 97 && $0 <= 102)
    }
  }

  private func humanModelName(from raw: String, fallback: String) -> String {
    var cleaned = raw
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "-", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    if cleaned.lowercased().hasPrefix("ggml ") {
      cleaned = "Whisper " + cleaned.dropFirst(5)
    }
    cleaned = cleaned.split(separator: " ").map { token -> String in
      let s = String(token)
      switch s.lowercased() {
      case "whisper": return "Whisper"
      case "parakeet": return "Parakeet"
      case "tdt": return "TDT"
      case "onnx": return "ONNX"
      case "gguf": return "GGUF"
      case "coreml": return "CoreML"
      case "int8": return "INT8"
      case "fp32": return "FP32"
      case "nemo": return "NeMo"
      case "sherpa": return "Sherpa"
      default: return s.prefix(1).uppercased() + s.dropFirst()
      }
    }.joined(separator: " ")
    return cleaned.isEmpty ? fallback : cleaned
  }
}
