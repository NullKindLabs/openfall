import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum GGUFParseError: LocalizedError, Equatable, Sendable {
  case invalidMagic
  case unsupportedVersion(UInt32)
  case truncated
  case malformed(String)
  case metadataTooLarge

  public var errorDescription: String? {
    switch self {
    case .invalidMagic: "Not a GGUF file (missing GGUF magic)."
    case .unsupportedVersion(let version): "Unsupported GGUF version \(version)."
    case .truncated: "GGUF file ended unexpectedly."
    case .malformed(let reason): "Malformed GGUF metadata: \(reason)"
    case .metadataTooLarge: "GGUF metadata exceeded the bounded parser limit."
    }
  }
}

public struct GGUFMetadata: Equatable, Codable, Sendable {
  public var formatVersion: UInt32
  public var name: String?
  public var architecture: String?
  public var quantization: String?
  public var fileType: UInt32?
  public var parameterCount: UInt64?
  public var contextLength: Int?
  public var blockCount: Int?
  public var embeddingLength: Int?
  public var headCount: Int?
  public var headCountKV: Int?
  public var visionExplicit: Bool
  public var parsedKeyCount: Int
  public var tensorCount: UInt64
  public var truncated: Bool

  public init(
    formatVersion: UInt32 = 3,
    name: String? = nil,
    architecture: String? = nil,
    quantization: String? = nil,
    fileType: UInt32? = nil,
    parameterCount: UInt64? = nil,
    contextLength: Int? = nil,
    blockCount: Int? = nil,
    embeddingLength: Int? = nil,
    headCount: Int? = nil,
    headCountKV: Int? = nil,
    visionExplicit: Bool = false,
    parsedKeyCount: Int = 0,
    tensorCount: UInt64 = 0,
    truncated: Bool = false
  ) {
    self.formatVersion = formatVersion
    self.name = name
    self.architecture = architecture
    self.quantization = quantization
    self.fileType = fileType
    self.parameterCount = parameterCount
    self.contextLength = contextLength
    self.blockCount = blockCount
    self.embeddingLength = embeddingLength
    self.headCount = headCount
    self.headCountKV = headCountKV
    self.visionExplicit = visionExplicit
    self.parsedKeyCount = parsedKeyCount
    self.tensorCount = tensorCount
    self.truncated = truncated
  }
}

public struct LocalQuantizationOption: Equatable, Codable, Sendable {
  public let name: String
  public let bitsPerWeight: Double
  public let fileType: UInt32?

  public init(name: String, bitsPerWeight: Double, fileType: UInt32? = nil) {
    self.name = name
    self.bitsPerWeight = bitsPerWeight
    self.fileType = fileType
  }
}

public enum LocalQuantization {
  public static let suggestions: [LocalQuantizationOption] = [
    LocalQuantizationOption(name: "Q8_0", bitsPerWeight: 8.5, fileType: 7),
    LocalQuantizationOption(name: "Q6_K", bitsPerWeight: 6.56, fileType: 18),
    LocalQuantizationOption(name: "Q5_K_M", bitsPerWeight: 5.68, fileType: 17),
    LocalQuantizationOption(name: "Q4_K_M", bitsPerWeight: 4.85, fileType: 15),
    LocalQuantizationOption(name: "Q3_K_M", bitsPerWeight: 3.91, fileType: 12),
    LocalQuantizationOption(name: "Q2_K", bitsPerWeight: 2.75, fileType: 10),
  ]

  public static func label(for fileType: UInt32) -> String {
    switch fileType {
    case 0: "F32"
    case 1: "F16"
    case 2: "Q4_0"
    case 3: "Q4_1"
    case 7: "Q8_0"
    case 8: "Q5_0"
    case 9: "Q5_1"
    case 10: "Q2_K"
    case 11: "Q3_K_S"
    case 12: "Q3_K_M"
    case 13: "Q3_K_L"
    case 14: "Q4_K_S"
    case 15: "Q4_K_M"
    case 16: "Q5_K_S"
    case 17: "Q5_K_M"
    case 18: "Q6_K"
    case 19: "IQ2_XXS"
    case 20: "IQ2_XS"
    case 21: "IQ3_XXS"
    case 22: "IQ1_S"
    case 23: "IQ4_NL"
    case 24: "IQ3_S"
    case 25: "IQ2_S"
    case 26: "IQ4_XS"
    case 27: "IQ1_M"
    case 28: "BF16"
    case 29: "Q4_0_4_4"
    case 30: "Q4_0_4_8"
    case 31: "Q4_0_8_8"
    case 32: "TQ1_0"
    case 33: "TQ2_0"
    default: "Type \(fileType)"
    }
  }

  public static func bitsPerWeight(for fileType: UInt32) -> Double? {
    switch fileType {
    case 0: 32
    case 1, 28: 16
    case 2, 3, 29, 30, 31: 4.5
    case 7: 8.5
    case 8: 5.5
    case 9: 6.0
    case 10: 2.75
    case 11, 12, 13, 24: 3.5
    case 14, 15: 4.85
    case 16, 17: 5.68
    case 18: 6.56
    case 19, 20, 21, 25: 3.0
    case 22: 2.0
    case 23: 4.5
    case 26: 4.25
    case 27: 1.75
    case 32: 1.75
    case 33: 2.25
    default: nil
    }
  }
}

/// Bounded streaming GGUF parser. Reads metadata and tensor shapes without loading model weights.
public enum GGUFMetadataParser {
  public static func parse(
    fileURL: URL,
    maxMetadataBytes: Int = 4 * 1024 * 1024
  ) throws -> GGUFMetadata {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw GGUFParseError.malformed("File not found.")
    }
    let reader = try GGUFByteReader(url: fileURL, limit: maxMetadataBytes)
    let magic = try reader.readExact(4)
    guard magic == Data("GGUF".utf8) else {
      throw GGUFParseError.invalidMagic
    }
    let version = try reader.readUInt32LE()
    guard version >= 1 && version <= 3 else {
      throw GGUFParseError.unsupportedVersion(version)
    }
    let tensorCount = try reader.readUInt64LE()
    let kvCount = try reader.readUInt64LE()
    guard tensorCount <= 2_000_000, kvCount <= 500_000 else {
      throw GGUFParseError.malformed("Header counts are unreasonably large.")
    }

    var metadata = GGUFMetadata(formatVersion: version, tensorCount: tensorCount)
    var parsedKeys = 0
    var truncated = false

    for _ in 0..<kvCount {
      do {
        let key = try reader.readString(maxLength: 1024)
        let type = try reader.readUInt32LE()
        let value = try readValue(reader: reader, type: type, depth: 0)
        parsedKeys += 1
        apply(key: key, value: value, metadata: &metadata)
      } catch let error as GGUFParseError where error == .truncated || error == .metadataTooLarge {
        truncated = true
        break
      }
    }
    metadata.parsedKeyCount = parsedKeys

    // Tensor infos follow the KV section. Parse shapes to estimate parameters when metadata omitted it.
    if !truncated, metadata.parameterCount == nil, tensorCount > 0 {
      var totalParameters: UInt64 = 0
      var parsedTensors: UInt64 = 0
      let limit = min(tensorCount, 8192)
      for _ in 0..<limit {
        do {
          _ = try reader.readString(maxLength: 512)
          let nDims = try reader.readUInt32LE()
          guard nDims <= 8 else {
            truncated = true
            break
          }
          var elements: UInt64 = 1
          for _ in 0..<nDims {
            let dimension = try reader.readUInt64LE()
            let (product, overflow) = elements.multipliedReportingOverflow(by: dimension)
            elements = overflow ? UInt64.max / 4 : product
          }
          _ = try reader.readUInt32LE() // ggml tensor type
          _ = try reader.readUInt64LE() // tensor offset
          let (sum, overflow) = totalParameters.addingReportingOverflow(elements)
          totalParameters = overflow ? UInt64.max / 4 : sum
          parsedTensors += 1
        } catch let error as GGUFParseError where error == .truncated || error == .metadataTooLarge {
          truncated = true
          break
        }
      }
      if parsedTensors > 0 {
        metadata.parameterCount = totalParameters
      }
    }

    if let fileType = metadata.fileType {
      metadata.quantization = LocalQuantization.label(for: fileType)
    }
    metadata.truncated = truncated
    return metadata
  }

  private static func apply(key: String, value: GGUFValue, metadata: inout GGUFMetadata) {
    func intValue(_ value: GGUFValue) -> Int? {
      switch value {
      case .uint(let v):
        guard v <= UInt64(Int.max) else { return nil }
        return Int(v)
      case .int(let v):
        guard v >= 0, v <= Int64(Int.max) else { return nil }
        return Int(v)
      case .array(let items):
        let values = items.compactMap { item -> Int? in
          switch item {
          case .uint(let v):
            return v <= UInt64(Int.max) ? Int(v) : nil
          case .int(let v):
            return v >= 0 && v <= Int64(Int.max) ? Int(v) : nil
          default:
            return nil
          }
        }
        return values.max()
      default:
        return nil
      }
    }
    func uintValue(_ value: GGUFValue) -> UInt64? {
      switch value {
      case .uint(let v): return v
      case .int(let v): return v >= 0 ? UInt64(v) : nil
      default: return nil
      }
    }

    switch key {
    case "general.name":
      if case .string(let name) = value, !name.isEmpty { metadata.name = name }
    case "general.architecture":
      if case .string(let architecture) = value, !architecture.isEmpty {
        metadata.architecture = architecture
      }
    case "general.file_type":
      if let type = uintValue(value), type <= UInt64(UInt32.max) {
        metadata.fileType = UInt32(type)
      }
    case "general.parameter_count":
      if let count = uintValue(value), count > 0 { metadata.parameterCount = count }
    case "general.vision", "general.has_vision", "clip.has_vision_encoder", "vision.enabled":
      if case .bool(let enabled) = value, enabled {
        metadata.visionExplicit = true
      }
    default:
      break
    }

    if key.hasSuffix(".context_length") {
      if let value = intValue(value), value > 0 { metadata.contextLength = value }
    } else if key.hasSuffix(".block_count") {
      if let value = intValue(value), value > 0 { metadata.blockCount = value }
    } else if key.hasSuffix(".embedding_length") {
      if let value = intValue(value), value > 0 { metadata.embeddingLength = value }
    } else if key.hasSuffix(".attention.head_count") {
      if let value = intValue(value), value > 0 { metadata.headCount = value }
    } else if key.hasSuffix(".attention.head_count_kv") {
      if let value = intValue(value), value > 0 { metadata.headCountKV = value }
    }
  }

  private enum GGUFValue {
    case uint(UInt64)
    case int(Int64)
    case float(Double)
    case bool(Bool)
    case string(String)
    case array([GGUFValue])
  }

  private static func readValue(
    reader: GGUFByteReader,
    type: UInt32,
    depth: Int
  ) throws -> GGUFValue {
    if depth > 8 { throw GGUFParseError.metadataTooLarge }
    switch type {
    case 0: return .uint(UInt64(try reader.readUInt8()))
    case 1: return .int(Int64(try reader.readInt8LE()))
    case 2: return .uint(UInt64(try reader.readUInt16LE()))
    case 3: return .int(Int64(try reader.readInt16LE()))
    case 4: return .uint(UInt64(try reader.readUInt32LE()))
    case 5: return .int(Int64(try reader.readInt32LE()))
    case 6: return .float(try reader.readFloat32LE())
    case 7: return .bool(try reader.readUInt8() != 0)
    case 8: return .string(try reader.readString(maxLength: 65_536))
    case 9:
      let elementType = try reader.readUInt32LE()
      let count = try reader.readUInt64LE()
      guard count <= 4096 else { throw GGUFParseError.metadataTooLarge }
      var items: [GGUFValue] = []
      items.reserveCapacity(Int(count))
      for _ in 0..<count {
        items.append(try readValue(reader: reader, type: elementType, depth: depth + 1))
      }
      return .array(items)
    case 10: return .uint(try reader.readUInt64LE())
    case 11: return .int(try reader.readInt64LE())
    case 12: return .float(try reader.readFloat64LE())
    default:
      throw GGUFParseError.malformed("Unknown metadata value type \(type).")
    }
  }
}

private final class GGUFByteReader {
  private let handle: FileHandle
  private let limit: Int
  private var buffer = Data()
  private var cursor = 0
  private var fetched = 0

  init(url: URL, limit: Int) throws {
    self.handle = try FileHandle(forReadingFrom: url)
    self.limit = max(64, limit)
  }

  deinit {
    try? handle.close()
  }

  private func ensure(_ count: Int) throws {
    guard count >= 0 else { throw GGUFParseError.malformed("Negative read length.") }
    if count > limit { throw GGUFParseError.metadataTooLarge }
    while buffer.count - cursor < count {
      let remaining = limit - fetched
      if remaining <= 0 { throw GGUFParseError.metadataTooLarge }
      let chunk = try handle.read(upToCount: min(65_536, remaining)) ?? Data()
      if chunk.isEmpty { break }
      buffer.append(chunk)
      fetched += chunk.count
    }
    guard buffer.count - cursor >= count else { throw GGUFParseError.truncated }
    if cursor > 65_536 {
      buffer.removeFirst(cursor)
      cursor = 0
    }
  }

  func readExact(_ count: Int) throws -> Data {
    try ensure(count)
    let start = buffer.index(buffer.startIndex, offsetBy: cursor)
    let end = buffer.index(start, offsetBy: count)
    let data = Data(buffer[start..<end])
    cursor += count
    return data
  }

  func readUInt8() throws -> UInt8 {
    let data = try readExact(1)
    return data[data.startIndex]
  }

  func readUInt16LE() throws -> UInt16 {
    let bytes = [UInt8](try readExact(2))
    return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
  }

  func readUInt32LE() throws -> UInt32 {
    let bytes = [UInt8](try readExact(4))
    return UInt32(bytes[0])
      | (UInt32(bytes[1]) << 8)
      | (UInt32(bytes[2]) << 16)
      | (UInt32(bytes[3]) << 24)
  }

  func readUInt64LE() throws -> UInt64 {
    let bytes = [UInt8](try readExact(8))
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(bytes[index]) << (index * 8)
    }
    return value
  }

  func readInt8LE() throws -> Int8 { Int8(bitPattern: try readUInt8()) }
  func readInt16LE() throws -> Int16 { Int16(bitPattern: try readUInt16LE()) }
  func readInt32LE() throws -> Int32 { Int32(bitPattern: try readUInt32LE()) }
  func readInt64LE() throws -> Int64 { Int64(bitPattern: try readUInt64LE()) }
  func readFloat32LE() throws -> Double { Double(Float(bitPattern: try readUInt32LE())) }
  func readFloat64LE() throws -> Double { Double(bitPattern: try readUInt64LE()) }

  func readString(maxLength: Int) throws -> String {
    let length = try readUInt64LE()
    guard length <= UInt64(maxLength), length <= UInt64(limit) else {
      throw GGUFParseError.metadataTooLarge
    }
    let data = try readExact(Int(length))
    guard let text = String(data: data, encoding: .utf8) else {
      throw GGUFParseError.malformed("Invalid UTF-8 string.")
    }
    return text
  }
}

public enum LocalModelOrigin: String, Codable, Equatable, Sendable {
  case imported
  case downloaded
  case existing
}

public struct LocalModelRecord: Equatable, Codable, Identifiable, Sendable {
  public let id: UUID
  public var displayName: String
  public var fileName: String
  public var filePath: String
  public var fileSizeBytes: Int64
  public var metadata: GGUFMetadata
  public var capabilities: ModelCapabilities
  public var servedModelID: String?
  public var sourceURL: URL?
  public var sha256Hex: String?
  public var origin: LocalModelOrigin
  public var isManagedCopy: Bool
  public var addedAt: Date

  public init(
    id: UUID = UUID(),
    displayName: String,
    fileName: String,
    filePath: String,
    fileSizeBytes: Int64,
    metadata: GGUFMetadata,
    capabilities: ModelCapabilities,
    servedModelID: String? = nil,
    sourceURL: URL? = nil,
    sha256Hex: String? = nil,
    origin: LocalModelOrigin = .existing,
    isManagedCopy: Bool = false,
    addedAt: Date = Date()
  ) {
    self.id = id
    self.displayName = displayName
    self.fileName = fileName
    self.filePath = filePath
    self.fileSizeBytes = fileSizeBytes
    self.metadata = metadata
    self.capabilities = capabilities
    self.servedModelID = servedModelID
    self.sourceURL = sourceURL
    self.sha256Hex = sha256Hex
    self.origin = origin
    self.isManagedCopy = isManagedCopy
    self.addedAt = addedAt
  }

  public var fileURL: URL { URL(fileURLWithPath: filePath) }

  public static func defaultCapabilities(for metadata: GGUFMetadata) -> ModelCapabilities {
    ModelCapabilities(
      supportsChat: true,
      supportsTextInput: true,
      supportsTextOutput: true,
      supportsImageInput: metadata.visionExplicit,
      supportsReasoning: false,
      reasoningEfforts: [],
      tokenLimitParameter: .maxTokens,
      maxOutputTokens: nil,
      contextWindow: metadata.contextLength,
      isVerified: true
    )
  }

  public var descriptorModelID: String {
    if let servedModelID, !servedModelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return servedModelID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    let base = fileName.lowercased().hasSuffix(".gguf")
      ? String(fileName.dropLast(".gguf".count)) : fileName
    return base.isEmpty ? fileName : base
  }

  public var sizeLabel: String {
    let bytes = Double(max(0, fileSizeBytes))
    let gib = bytes / 1_073_741_824
    if gib >= 1 { return String(format: "%.2f GB", gib) }
    let mib = bytes / 1_048_576
    if mib >= 1 { return String(format: "%.1f MB", mib) }
    let kib = bytes / 1024
    if kib >= 1 { return String(format: "%.1f KB", kib) }
    return "\(fileSizeBytes) B"
  }

  public func modelDescriptor(for provider: Provider) -> ModelDescriptor {
    let id = descriptorModelID
    let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    let note = "Local GGUF · \(metadata.quantization ?? "unknown quant") · \(sizeLabel)"
    return ModelDescriptor(
      id: id,
      displayName: name.isEmpty ? id : name,
      provider: provider,
      ownedBy: metadata.architecture,
      transport: provider.transport,
      capabilities: capabilities,
      isCustom: false,
      sourceNote: note
    )
  }
}

public enum LocalModelStoreError: LocalizedError, Equatable, Sendable {
  case invalidExtension(String)
  case invalidFileName(String)
  case fileNotFound
  case metadataInvalid(String)
  case fileExists(String)
  case notFound(UUID)
  case copyFailed(String)
  case persistFailed(String)

  public var errorDescription: String? {
    switch self {
    case .invalidExtension(let name): "“\(name)” is not a .gguf model file."
    case .invalidFileName(let name): "Invalid model file name “\(name)”."
    case .fileNotFound: "The selected model file could not be found."
    case .metadataInvalid(let reason): "Could not read GGUF metadata: \(reason)"
    case .fileExists(let name): "A model named “\(name)” already exists."
    case .notFound: "The local model entry no longer exists."
    case .copyFailed(let reason): "Could not copy the model into the managed folder: \(reason)"
    case .persistFailed(let reason): "Could not save the local model index: \(reason)"
    }
  }
}

/// Non-secret local GGUF library stored in Application Support. Never executes commands or spawns servers.
public final class LocalModelStore: @unchecked Sendable {
  public let directory: URL
  private let indexURL: URL
  private let lock = NSLock()
  private var records: [LocalModelRecord]

  public init(directory: URL? = nil) {
    let resolved: URL
    if let directory {
      resolved = directory.standardizedFileURL
    } else {
      let base =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(
          "Library/Application Support", isDirectory: true)
      resolved = base.appendingPathComponent("Openfall/models", isDirectory: true)
    }
    let index = resolved.appendingPathComponent("local-models.json", isDirectory: false)
    self.directory = resolved
    self.indexURL = index
    self.records = Self.loadRecords(from: index)
  }

  public var managedDirectoryURL: URL { directory }

  public func prepareManagedDirectory() throws {
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw LocalModelStoreError.persistFailed(error.localizedDescription)
    }
  }

  public func allRecords() -> [LocalModelRecord] {
    lock.lock()
    defer { lock.unlock() }
    return records.sorted { $0.addedAt > $1.addedAt }
  }

  public func record(id: UUID) -> LocalModelRecord? {
    lock.lock()
    defer { lock.unlock() }
    return records.first { $0.id == id }
  }

  public func registerExistingModel(
    at url: URL,
    displayName: String? = nil,
    servedModelID: String? = nil
  ) throws -> LocalModelRecord {
    let standardized = url.standardizedFileURL
    guard FileManager.default.fileExists(atPath: standardized.path) else {
      throw LocalModelStoreError.fileNotFound
    }
    let fileName = standardized.lastPathComponent
    try Self.validateGGUFFileName(fileName)
    let metadata = try Self.parseMetadata(for: standardized)
    let size = try Self.fileSize(of: standardized)
    let served = try Self.validatedServedModelID(servedModelID)
    let capabilities = LocalModelRecord.defaultCapabilities(for: metadata)

    lock.lock()
    defer { lock.unlock() }
    if let index = records.firstIndex(where: {
      URL(fileURLWithPath: $0.filePath).standardizedFileURL == standardized
    }) {
      var updated = records[index]
      if let displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
        !displayName.isEmpty
      {
        updated.displayName = displayName
      }
      if let served { updated.servedModelID = served }
      updated.metadata = metadata
      updated.fileSizeBytes = size
      updated.capabilities = capabilities
      records[index] = updated
      try persistLocked()
      return updated
    }
    let record = LocalModelRecord(
      displayName: Self.resolvedDisplayName(displayName, metadata: metadata, fileName: fileName),
      fileName: fileName,
      filePath: standardized.path,
      fileSizeBytes: size,
      metadata: metadata,
      capabilities: capabilities,
      servedModelID: served,
      origin: .existing,
      isManagedCopy: false
    )
    records.append(record)
    try persistLocked()
    return record
  }

  public func importModel(
    from url: URL,
    displayName: String? = nil,
    servedModelID: String? = nil
  ) throws -> LocalModelRecord {
    let source = url.standardizedFileURL
    guard FileManager.default.fileExists(atPath: source.path) else {
      throw LocalModelStoreError.fileNotFound
    }
    let fileName = source.lastPathComponent
    try Self.validateGGUFFileName(fileName)
    let metadata = try Self.parseMetadata(for: source)
    let size = try Self.fileSize(of: source)
    let served = try Self.validatedServedModelID(servedModelID)
    let capabilities = LocalModelRecord.defaultCapabilities(for: metadata)
    try prepareManagedDirectory()
    let destination = directory.appendingPathComponent(fileName, isDirectory: false)
    if FileManager.default.fileExists(atPath: destination.path) {
      throw LocalModelStoreError.fileExists(fileName)
    }
    do {
      try FileManager.default.copyItem(at: source, to: destination)
    } catch {
      throw LocalModelStoreError.copyFailed(error.localizedDescription)
    }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    let record = LocalModelRecord(
      displayName: Self.resolvedDisplayName(displayName, metadata: metadata, fileName: fileName),
      fileName: fileName,
      filePath: destination.path,
      fileSizeBytes: size,
      metadata: metadata,
      capabilities: capabilities,
      servedModelID: served,
      origin: .imported,
      isManagedCopy: true
    )
    lock.lock()
    records.append(record)
    do {
      try persistLocked()
    } catch {
      records.removeAll { $0.id == record.id }
      lock.unlock()
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
    lock.unlock()
    return record
  }

  public func addDownloadedModel(
    at url: URL,
    fileName: String,
    displayName: String? = nil,
    servedModelID: String? = nil,
    sourceURL: URL?,
    sha256Hex: String?
  ) throws -> LocalModelRecord {
    let standardized = url.standardizedFileURL
    guard FileManager.default.fileExists(atPath: standardized.path) else {
      throw LocalModelStoreError.fileNotFound
    }
    try Self.validateGGUFFileName(fileName)
    let metadata = try Self.parseMetadata(for: standardized)
    let size = try Self.fileSize(of: standardized)
    let served = try Self.validatedServedModelID(servedModelID)
    let capabilities = LocalModelRecord.defaultCapabilities(for: metadata)
    let record = LocalModelRecord(
      displayName: Self.resolvedDisplayName(displayName, metadata: metadata, fileName: fileName),
      fileName: fileName,
      filePath: standardized.path,
      fileSizeBytes: size,
      metadata: metadata,
      capabilities: capabilities,
      servedModelID: served,
      sourceURL: sourceURL,
      sha256Hex: sha256Hex,
      origin: .downloaded,
      isManagedCopy: true
    )
    lock.lock()
    records.append(record)
    do {
      try persistLocked()
    } catch {
      records.removeAll { $0.id == record.id }
      lock.unlock()
      throw error
    }
    lock.unlock()
    return record
  }

  @discardableResult
  public func updateCapabilities(id: UUID, capabilities: ModelCapabilities) throws -> LocalModelRecord {
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }) else {
      throw LocalModelStoreError.notFound(id)
    }
    records[index].capabilities = capabilities
    try persistLocked()
    return records[index]
  }

  @discardableResult
  public func updateServedModelID(id: UUID, servedModelID: String?) throws -> LocalModelRecord {
    let served = try Self.validatedServedModelID(servedModelID)
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }) else {
      throw LocalModelStoreError.notFound(id)
    }
    records[index].servedModelID = served
    try persistLocked()
    return records[index]
  }

  @discardableResult
  public func updateDisplayName(id: UUID, displayName: String) throws -> LocalModelRecord {
    let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 160 else {
      throw LocalModelStoreError.invalidFileName(displayName)
    }
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }) else {
      throw LocalModelStoreError.notFound(id)
    }
    records[index].displayName = trimmed
    try persistLocked()
    return records[index]
  }

  public func removeRecord(id: UUID, deleteManagedFile: Bool = true) throws {
    lock.lock()
    defer { lock.unlock() }
    guard let index = records.firstIndex(where: { $0.id == id }) else {
      throw LocalModelStoreError.notFound(id)
    }
    let record = records.remove(at: index)
    if deleteManagedFile, record.isManagedCopy {
      let fileURL = URL(fileURLWithPath: record.filePath).standardizedFileURL
      let root = directory.standardizedFileURL.path
      if fileURL.path.hasPrefix(root + "/") {
        try? FileManager.default.removeItem(at: fileURL)
      }
    }
    try persistLocked()
  }

  private func persistLocked() throws {
    do {
      try prepareManagedDirectory()
      let data = try JSONEncoder().encode(records)
      try data.write(to: indexURL, options: [.atomic])
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: indexURL.path)
    } catch let error as LocalModelStoreError {
      throw error
    } catch {
      throw LocalModelStoreError.persistFailed(error.localizedDescription)
    }
  }

  private static func loadRecords(from url: URL) -> [LocalModelRecord] {
    guard let data = try? Data(contentsOf: url),
      let decoded = try? JSONDecoder().decode([LocalModelRecord].self, from: data)
    else { return [] }
    return decoded
  }

  private static func resolvedDisplayName(
    _ override: String?,
    metadata: GGUFMetadata,
    fileName: String
  ) -> String {
    if let override = override?.trimmingCharacters(in: .whitespacesAndNewlines), !override.isEmpty {
      return override
    }
    if let name = metadata.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      return name
    }
    if fileName.lowercased().hasSuffix(".gguf") {
      return String(fileName.dropLast(".gguf".count))
    }
    return fileName
  }

  private static func validateGGUFFileName(_ name: String) throws {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed == name, trimmed.count <= 255,
      !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains(":"),
      !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      trimmed != ".", trimmed != "..",
      URL(fileURLWithPath: trimmed).lastPathComponent == trimmed
    else {
      throw LocalModelStoreError.invalidFileName(name)
    }
    guard trimmed.lowercased().hasSuffix(".gguf") else {
      throw LocalModelStoreError.invalidExtension(name)
    }
  }

  private static func validatedServedModelID(_ raw: String?) throws -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return nil }
    guard trimmed.count <= 200,
      !trimmed.unicodeScalars.contains(where: {
        CharacterSet.whitespacesAndNewlines.contains($0)
          || CharacterSet.controlCharacters.contains($0)
      })
    else {
      throw LocalModelStoreError.invalidFileName(raw)
    }
    return trimmed
  }

  private static func parseMetadata(for url: URL) throws -> GGUFMetadata {
    do {
      return try GGUFMetadataParser.parse(fileURL: url)
    } catch {
      throw LocalModelStoreError.metadataInvalid(error.localizedDescription)
    }
  }

  private static func fileSize(of url: URL) throws -> Int64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    if let number = attributes[.size] as? NSNumber { return number.int64Value }
    if let size = attributes[.size] as? Int64 { return size }
    if let size = attributes[.size] as? Int { return Int64(size) }
    return 0
  }
}

public enum LocalModelDownloadError: LocalizedError, Equatable, Sendable {
  case urlNotAllowed(String)
  case invalidFileName(String)
  case destinationExists(String)
  case fileTooLarge(Int64, Int64)
  case downloadFailed(String)
  case invalidGGUF(String)
  case checksumMismatch(expected: String, actual: String)

  public var errorDescription: String? {
    switch self {
    case .urlNotAllowed(let reason): "Model download URL is not allowed: \(reason)"
    case .invalidFileName(let name): "Invalid model file name “\(name)”. Use a simple .gguf file name."
    case .destinationExists(let name): "A model file named “\(name)” already exists."
    case .fileTooLarge(let size, let limit):
      "Downloaded model (\(size) bytes) exceeds the \(limit)-byte limit."
    case .downloadFailed(let reason): "Model download failed: \(reason)"
    case .invalidGGUF(let reason): "Downloaded file is not a valid GGUF model: \(reason)"
    case .checksumMismatch(let expected, let actual):
      "SHA-256 mismatch: expected \(expected), got \(actual)."
    }
  }
}

public enum LocalModelDownloadPolicy {
  public static let allowedHostSuffixes: [String] = [
    "huggingface.co", "hf.co", "modelscope.cn",
  ]

  public static func validate(url: URL, allowsCustomHTTPSHosts: Bool = false) throws {
    guard url.user == nil, url.password == nil, url.fragment == nil,
      let scheme = url.scheme?.lowercased(), scheme == "https",
      let host = url.host?.lowercased(), !host.isEmpty
    else {
      throw LocalModelDownloadError.urlNotAllowed("Only HTTPS download URLs without credentials are allowed.")
    }
    if let port = url.port, port != 443 {
      throw LocalModelDownloadError.urlNotAllowed("Only the standard HTTPS port is allowed.")
    }
    guard url.path.lowercased().hasSuffix(".gguf") else {
      throw LocalModelDownloadError.urlNotAllowed("The URL must point directly to a .gguf file.")
    }
    if !allowsCustomHTTPSHosts {
      let allowed = allowedHostSuffixes.contains { suffix in
        host == suffix || host.hasSuffix("." + suffix)
      }
      guard allowed else {
        throw LocalModelDownloadError.urlNotAllowed(
          "Host “\(host)” is not in the model download allowlist.")
      }
    }
  }

  public static func fileName(from url: URL, override: String? = nil) throws -> String {
    let raw: String
    if let override {
      raw = override.trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      let last = url.lastPathComponent
      raw = last.removingPercentEncoding ?? last
    }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= 255,
      !trimmed.contains("/"), !trimmed.contains("\\"), !trimmed.contains(":"),
      !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      trimmed != ".", trimmed != "..",
      URL(fileURLWithPath: trimmed).lastPathComponent == trimmed
    else {
      throw LocalModelDownloadError.invalidFileName(raw)
    }
    guard trimmed.lowercased().hasSuffix(".gguf") else {
      throw LocalModelDownloadError.invalidFileName(trimmed)
    }
    return trimmed
  }
}

public protocol ModelFileDownloader: Sendable {
  func download(request: URLRequest, to destination: URL) async throws
}

/// Downloads one GGUF file into the managed folder with validation, optional SHA-256 check, and cleanup on failure.
public actor LocalModelDownloadManager {
  private let store: LocalModelStore
  private let downloader: any ModelFileDownloader
  private let maxFileSizeBytes: Int64
  private let allowsCustomHosts: Bool

  public init(
    store: LocalModelStore,
    downloader: any ModelFileDownloader,
    maxFileSizeBytes: Int64 = 64 * 1024 * 1024 * 1024,
    allowsCustomHosts: Bool = false
  ) {
    self.store = store
    self.downloader = downloader
    self.maxFileSizeBytes = max(1, maxFileSizeBytes)
    self.allowsCustomHosts = allowsCustomHosts
  }

  public func download(
    urlString: String,
    fileName: String? = nil,
    displayName: String? = nil,
    servedModelID: String? = nil,
    expectedSHA256: String? = nil,
    expectedSizeBytes: Int64? = nil
  ) async throws -> LocalModelRecord {
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let url = URL(string: trimmed), !trimmed.isEmpty else {
      throw LocalModelDownloadError.urlNotAllowed("Invalid URL.")
    }
    try LocalModelDownloadPolicy.validate(url: url, allowsCustomHTTPSHosts: allowsCustomHosts)
    let name = try LocalModelDownloadPolicy.fileName(from: url, override: fileName)
    if let expectedSizeBytes, expectedSizeBytes > maxFileSizeBytes {
      throw LocalModelDownloadError.fileTooLarge(expectedSizeBytes, maxFileSizeBytes)
    }
    try store.prepareManagedDirectory()
    let destination = store.managedDirectoryURL.appendingPathComponent(name, isDirectory: false)
    if FileManager.default.fileExists(atPath: destination.path) {
      throw LocalModelDownloadError.destinationExists(name)
    }
    let partURL = store.managedDirectoryURL.appendingPathComponent(
      ".download-\(UUID().uuidString).part", isDirectory: false)
    var request = URLRequest(url: url, timeoutInterval: 3600)
    request.httpMethod = "GET"
    request.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
    do {
      try Task.checkCancellation()
      try await downloader.download(request: request, to: partURL)
      try Task.checkCancellation()
      let partSize = try Self.fileSize(of: partURL)
      if partSize <= 0 {
        throw LocalModelDownloadError.downloadFailed("Downloaded file was empty.")
      }
      if partSize > maxFileSizeBytes {
        throw LocalModelDownloadError.fileTooLarge(partSize, maxFileSizeBytes)
      }
      if let expectedSizeBytes, partSize != expectedSizeBytes {
        throw LocalModelDownloadError.downloadFailed(
          "Downloaded size \(partSize) did not match expected \(expectedSizeBytes) bytes.")
      }
      let actualSHA = try SHA256Streaming.hexDigest(ofFileAt: partURL)
      if let expected = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
        !expected.isEmpty
      {
        let normalizedExpected = expected.lowercased().replacingOccurrences(
          of: "sha256:", with: "")
        if normalizedExpected != actualSHA.lowercased() {
          throw LocalModelDownloadError.checksumMismatch(
            expected: normalizedExpected, actual: actualSHA)
        }
      }
      do {
        _ = try GGUFMetadataParser.parse(fileURL: partURL)
      } catch {
        throw LocalModelDownloadError.invalidGGUF(error.localizedDescription)
      }
      try Task.checkCancellation()
      try FileManager.default.moveItem(at: partURL, to: destination)
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: destination.path)
      do {
        return try store.addDownloadedModel(
          at: destination,
          fileName: name,
          displayName: displayName,
          servedModelID: servedModelID,
          sourceURL: url,
          sha256Hex: actualSHA
        )
      } catch {
        try? FileManager.default.removeItem(at: destination)
        throw error
      }
    } catch {
      try? FileManager.default.removeItem(at: partURL)
      throw error
    }
  }

  private static func fileSize(of url: URL) throws -> Int64 {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    if let number = attributes[.size] as? NSNumber { return number.int64Value }
    if let size = attributes[.size] as? Int64 { return size }
    if let size = attributes[.size] as? Int { return Int64(size) }
    return 0
  }
}
