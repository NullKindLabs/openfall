import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenfallCore

/// Offline local-model tests. Builds synthetic GGUF bytes in memory/temp files; never downloads or runs servers.
struct LocalModelTests {
  private enum GGUFFixture {
    struct Spec {
      var name = "Test Model 8B"
      var architecture = "llama"
      var contextLength: UInt32 = 8192
      var blockCount: UInt32 = 32
      var embeddingLength: UInt32 = 4096
      var headCount: UInt32 = 32
      var headCountKV: UInt32 = 8
      var fileType: UInt32 = 15
      var vision: Bool = false
      var tensorShapes: [[UInt64]] = [[1024, 1024]]
      var omitParameterCount = true
    }

    static func make(_ spec: Spec = Spec()) -> Data {
      var entries: [Data] = []
      entries.append(kvString("general.name", spec.name))
      entries.append(kvString("general.architecture", spec.architecture))
      entries.append(kvU32("\(spec.architecture).context_length", spec.contextLength))
      entries.append(kvU32("\(spec.architecture).block_count", spec.blockCount))
      entries.append(kvU32("\(spec.architecture).embedding_length", spec.embeddingLength))
      entries.append(kvU32("\(spec.architecture).attention.head_count", spec.headCount))
      entries.append(kvU32("\(spec.architecture).attention.head_count_kv", spec.headCountKV))
      entries.append(kvU32("general.file_type", spec.fileType))
      if spec.vision {
        entries.append(kvBool("clip.has_vision_encoder", true))
      }
      var data = Data()
      data.append(contentsOf: Array("GGUF".utf8))
      data.append(le32(3))
      data.append(le64(UInt64(spec.tensorShapes.count)))
      data.append(le64(UInt64(entries.count)))
      for entry in entries { data.append(entry) }
      for (index, shape) in spec.tensorShapes.enumerated() {
        data.append(ggufString("tensor.\(index)"))
        data.append(le32(UInt32(shape.count)))
        for dim in shape { data.append(le64(dim)) }
        data.append(le32(0))
        data.append(le64(UInt64(index) * 4096))
      }
      return data
    }

    static func kvString(_ key: String, _ value: String) -> Data {
      ggufString(key) + le32(8) + ggufString(value)
    }

    static func kvBool(_ key: String, _ value: Bool) -> Data {
      ggufString(key) + le32(7) + Data([value ? 1 : 0])
    }

    static func kvU32(_ key: String, _ value: UInt32) -> Data {
      ggufString(key) + le32(4) + le32(value)
    }

    static func ggufString(_ value: String) -> Data {
      var data = le64(UInt64(value.utf8.count))
      data.append(contentsOf: value.utf8)
      return data
    }

    static func le32(_ value: UInt32) -> Data {
      Data([
        UInt8(value & 0xff),
        UInt8((value >> 8) & 0xff),
        UInt8((value >> 16) & 0xff),
        UInt8((value >> 24) & 0xff),
      ])
    }

    static func le64(_ value: UInt64) -> Data {
      var data = Data()
      for index in 0..<8 {
        data.append(UInt8((value >> (index * 8)) & 0xff))
      }
      return data
    }
  }

  private func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("windwake-local-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  private func writeFixture(
    _ data: Data,
    name: String = "test-model.gguf",
    in directory: URL
  ) throws -> URL {
    let url = directory.appendingPathComponent(name, isDirectory: false)
    try data.write(to: url)
    return url
  }

  func sha256StreamingMatchesKnownVectors() throws {
    expect(
      SHA256Streaming.hexDigest(of: Data())
        == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    expect(
      SHA256Streaming.hexDigest(of: Data("abc".utf8))
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let long = Data(repeating: 0x61, count: 100_000)
    var chunked = SHA256Streaming()
    var offset = 0
    while offset < long.count {
      let end = min(offset + 777, long.count)
      chunked.update(long.subdata(in: offset..<end))
      offset = end
    }
    let streamedHex = chunked.finalize().map { String(format: "%02x", $0) }.joined()
    expect(streamedHex == SHA256Streaming.hexDigest(of: long))

    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("hash.bin")
    try long.write(to: url)
    let fileHex = try SHA256Streaming.hexDigest(ofFileAt: url)
    expect(fileHex == streamedHex)
  }

  func ggufParserReadsMetadataAndTensorParameterCount() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let spec = GGUFFixture.Spec()
    let url = try writeFixture(GGUFFixture.make(spec), in: directory)
    let metadata = try GGUFMetadataParser.parse(fileURL: url)
    expect(metadata.formatVersion == 3)
    expect(metadata.name == "Test Model 8B")
    expect(metadata.architecture == "llama")
    expect(metadata.contextLength == 8192)
    expect(metadata.blockCount == 32)
    expect(metadata.embeddingLength == 4096)
    expect(metadata.headCount == 32)
    expect(metadata.headCountKV == 8)
    expect(metadata.fileType == 15)
    expect(metadata.quantization == "Q4_K_M")
    expect(metadata.parameterCount == 1024 * 1024)
    expect(!metadata.visionExplicit)
    expect(!metadata.truncated)

    var visionSpec = spec
    visionSpec.vision = true
    let visionURL = try writeFixture(GGUFFixture.make(visionSpec), name: "vision.gguf", in: directory)
    let visionMetadata = try GGUFMetadataParser.parse(fileURL: visionURL)
    expect(visionMetadata.visionExplicit)

    let badURL = try writeFixture(Data("NOPE1234".utf8), name: "bad.gguf", in: directory)
    do {
      _ = try GGUFMetadataParser.parse(fileURL: badURL)
      fatalError("Expected invalidMagic")
    } catch let error as GGUFParseError {
      expect(error == .invalidMagic)
    }

    let emptyURL = try writeFixture(Data(), name: "empty.gguf", in: directory)
    do {
      _ = try GGUFMetadataParser.parse(fileURL: emptyURL)
      fatalError("Expected truncated")
    } catch let error as GGUFParseError {
      expect(error == .truncated)
    }

    var badVersion = Data("GGUF".utf8)
    badVersion.append(GGUFFixture.le32(99))
    badVersion.append(GGUFFixture.le64(0))
    badVersion.append(GGUFFixture.le64(0))
    let versionURL = try writeFixture(badVersion, name: "version.gguf", in: directory)
    do {
      _ = try GGUFMetadataParser.parse(fileURL: versionURL)
      fatalError("Expected unsupportedVersion")
    } catch let error as GGUFParseError {
      expect(error == .unsupportedVersion(99))
    }

    // Large array metadata after essential keys is bounded and marks the result truncated, not fatal.
    var bounded = Data("GGUF".utf8)
    bounded.append(GGUFFixture.le32(3))
    bounded.append(GGUFFixture.le64(0))
    bounded.append(GGUFFixture.le64(2))
    bounded.append(GGUFFixture.kvString("general.name", "Bounded"))
    bounded.append(GGUFFixture.ggufString("tokenizer.ggml.tokens"))
    bounded.append(GGUFFixture.le32(9))
    bounded.append(GGUFFixture.le32(8))
    bounded.append(GGUFFixture.le64(5000))
    bounded.append(GGUFFixture.le64(0))
    let boundedURL = try writeFixture(bounded, name: "bounded.gguf", in: directory)
    let boundedMeta = try GGUFMetadataParser.parse(fileURL: boundedURL)
    expect(boundedMeta.name == "Bounded")
    expect(boundedMeta.truncated)
    expect(boundedMeta.parsedKeyCount == 1)
  }

  func localModelStoreManagesAndValidatesRecords() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sourceDir = directory.appendingPathComponent("source", isDirectory: true)
    let managedDir = directory.appendingPathComponent("managed", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
    let sourceURL = try writeFixture(GGUFFixture.make(), name: "llama-test.gguf", in: sourceDir)

    let store = LocalModelStore(directory: managedDir)
    let record = try store.registerExistingModel(at: sourceURL)
    expect(record.displayName == "Test Model 8B")
    expect(record.origin == .existing)
    expect(!record.isManagedCopy)
    expect(record.capabilities.contextWindow == 8192)
    expect(!record.capabilities.supportsImageInput)
    expect(record.modelDescriptor(for: .llamaCpp).id == "llama-test")
    expect(record.modelDescriptor(for: .llamaCpp).isVerified)

    let updated = try store.updateCapabilities(
      id: record.id,
      capabilities: record.capabilities.overriding(supportsImageInput: true, isVerified: true)
    )
    expect(updated.capabilities.supportsImageInput)
    let served = try store.updateServedModelID(id: record.id, servedModelID: "llama-test:8b")
    expect(served.descriptorModelID == "llama-test:8b")

    // Persisted index reloads without secrets.
    let reloaded = LocalModelStore(directory: managedDir)
    expect(reloaded.allRecords().count == 1)
    expect(reloaded.allRecords().first?.servedModelID == "llama-test:8b")

    let imported = try store.importModel(from: sourceURL)
    expect(imported.isManagedCopy && imported.origin == .imported)
    expect(FileManager.default.fileExists(atPath: imported.filePath))
    expect(imported.filePath.hasPrefix(managedDir.standardizedFileURL.path))
    try store.removeRecord(id: imported.id)
    expect(!FileManager.default.fileExists(atPath: imported.filePath))
    expect(store.record(id: imported.id) == nil)
    expect(store.allRecords().count == 1)

    let badURL = try writeFixture(Data("not a model".utf8), name: "bad.gguf", in: sourceDir)
    do {
      _ = try store.registerExistingModel(at: badURL)
      fatalError("Expected metadataInvalid")
    } catch let error as LocalModelStoreError {
      if case .metadataInvalid = error {} else { fatalError("Unexpected error \(error)") }
    }
    let wrongExtension = try writeFixture(GGUFFixture.make(), name: "model.bin", in: sourceDir)
    do {
      _ = try store.registerExistingModel(at: wrongExtension)
      fatalError("Expected invalidExtension")
    } catch let error as LocalModelStoreError {
      if case .invalidExtension = error {} else { fatalError("Unexpected error \(error)") }
    }
    expect(throws: LocalModelStoreError.self) {
      try store.removeRecord(id: UUID())
    }
  }

  func downloadPolicyRejectsUnsafeURLsAndNames() throws {
    let allowed = URL(string: "https://huggingface.co/org/repo/resolve/main/model.gguf")!
    try LocalModelDownloadPolicy.validate(url: allowed)
    try LocalModelDownloadPolicy.validate(
      url: URL(string: "https://hf.co/org/repo/resolve/main/model.gguf")!)
    try LocalModelDownloadPolicy.validate(
      url: URL(string: "https://cdn-lfs.huggingface.co/repo/model.gguf")!)
    try LocalModelDownloadPolicy.validate(
      url: URL(string: "https://modelscope.cn/models/x/model.gguf")!)

    for bad in [
      "http://huggingface.co/org/repo/resolve/main/model.gguf",
      "https://user:pass@huggingface.co/org/model.gguf",
      "https://evil.example/model.gguf",
      "https://huggingface.co.evil.example/model.gguf",
      "https://huggingface.co/org/model.bin",
      "https://huggingface.co:8443/org/model.gguf",
    ] {
      do {
        try LocalModelDownloadPolicy.validate(url: URL(string: bad)!)
        fatalError("Expected rejection for \(bad)")
      } catch is LocalModelDownloadError {
      }
    }
    // Custom hosts are only allowed with explicit opt-in.
    let custom = URL(string: "https://models.example.com/model.gguf")!
    do {
      try LocalModelDownloadPolicy.validate(url: custom)
      fatalError("Expected custom host rejection")
    } catch is LocalModelDownloadError {}
    try LocalModelDownloadPolicy.validate(url: custom, allowsCustomHTTPSHosts: true)

    let derivedName = try LocalModelDownloadPolicy.fileName(from: allowed)
    let overrideName = try LocalModelDownloadPolicy.fileName(from: allowed, override: "custom.gguf")
    expect(derivedName == "model.gguf")
    expect(overrideName == "custom.gguf")
    for badName in ["../evil.gguf", "a/b.gguf", "a\\b.gguf", "..", "model.bin", "bad:name.gguf", "bad\nname.gguf"] {
      do {
        _ = try LocalModelDownloadPolicy.fileName(from: allowed, override: badName)
        fatalError("Expected bad filename rejection for \(badName)")
      } catch is LocalModelDownloadError {}
    }
  }

  func downloadManagerValidatesGGUFChecksumAndCleansUp() async throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = LocalModelStore(directory: directory.appendingPathComponent("models"))
    let payload = GGUFFixture.make()
    let digest = SHA256Streaming.hexDigest(of: payload)
    let url = "https://huggingface.co/org/repo/resolve/main/fixture.gguf"

    let downloader = RecordingModelDownloader(payload: payload)
    let manager = LocalModelDownloadManager(store: store, downloader: downloader)
    let record = try await manager.download(
      urlString: url,
      expectedSHA256: digest,
      expectedSizeBytes: Int64(payload.count)
    )
    expect(record.origin == .downloaded)
    expect(record.isManagedCopy)
    expect(record.sha256Hex == digest)
    expect(record.sourceURL?.absoluteString == url)
    expect(record.metadata.architecture == "llama")
    expect(FileManager.default.fileExists(atPath: record.filePath))
    expect(store.allRecords().count == 1)

    do {
      _ = try await manager.download(urlString: url)
      fatalError("Expected destinationExists")
    } catch let error as LocalModelDownloadError {
      if case .destinationExists = error {} else { fatalError("Unexpected \(error)") }
    }

    do {
      _ = try await manager.download(
        urlString: "https://huggingface.co/org/repo/resolve/main/other.gguf",
        expectedSHA256: String(repeating: "0", count: 64)
      )
      fatalError("Expected checksumMismatch")
    } catch let error as LocalModelDownloadError {
      if case .checksumMismatch = error {} else { fatalError("Unexpected \(error)") }
    }
    expect(store.allRecords().count == 1)
    let leftover = try FileManager.default.contentsOfDirectory(
      atPath: store.managedDirectoryURL.path
    ).filter { $0.hasSuffix(".part") || $0 == "other.gguf" }
    expect(leftover.isEmpty)

    let badDownloader = RecordingModelDownloader(payload: Data("not gguf".utf8))
    let badManager = LocalModelDownloadManager(store: store, downloader: badDownloader)
    do {
      _ = try await badManager.download(
        urlString: "https://huggingface.co/org/repo/resolve/main/bad.gguf")
      fatalError("Expected invalidGGUF")
    } catch let error as LocalModelDownloadError {
      if case .invalidGGUF = error {} else { fatalError("Unexpected \(error)") }
    }

    let tinyManager = LocalModelDownloadManager(
      store: store, downloader: downloader, maxFileSizeBytes: Int64(payload.count - 1))
    do {
      _ = try await tinyManager.download(
        urlString: "https://huggingface.co/org/repo/resolve/main/tiny.gguf")
      fatalError("Expected fileTooLarge")
    } catch let error as LocalModelDownloadError {
      if case .fileTooLarge = error {} else { fatalError("Unexpected \(error)") }
    }

    let requestsBeforeEvil = await downloader.requestCount
    do {
      _ = try await manager.download(urlString: "https://evil.example/model.gguf")
      fatalError("Expected urlNotAllowed")
    } catch let error as LocalModelDownloadError {
      if case .urlNotAllowed = error {} else { fatalError("Unexpected \(error)") }
    }
    let requestsAfterEvil = await downloader.requestCount
    expect(requestsAfterEvil == requestsBeforeEvil)
  }

  func hardwareAdvisorRecommendationsAndDetector() throws {
    let hardware16 = LocalHardwareProfile(
      totalMemoryBytes: 16 * 1024 * 1024 * 1024,
      cpuCoreCount: 10,
      isAppleSilicon: true
    )
    expect(hardware16.usableModelMemoryBytes == Int64(Double(16 * 1024 * 1024 * 1024) * 0.70))
    let metadata = GGUFMetadata(
      formatVersion: 3,
      name: "Test 8B",
      architecture: "llama",
      quantization: "Q4_K_M",
      fileType: 15,
      parameterCount: 8_000_000_000,
      contextLength: 8192,
      blockCount: 32,
      embeddingLength: 4096,
      headCount: 32,
      headCountKV: 8,
      visionExplicit: false,
      parsedKeyCount: 10,
      tensorCount: 1,
      truncated: false
    )
    let weights: Int64 = 4 * 1024 * 1024 * 1024
    let kv = try require(LocalHardwareAdvisor.estimateKVCacheBytesPerToken(metadata: metadata))
    expect(kv == Int64(32 * 8 * 128 * 2 * 2))
    let comfortable = LocalHardwareAdvisor.recommendation(
      fileSizeBytes: weights, metadata: metadata, hardware: hardware16)
    expect(comfortable.fit == .comfortable)
    expect(comfortable.recommendedContextTokens == 8192)
    expect(comfortable.suggestions.first(where: { $0.name == "Q4_K_M" })?.fits == true)
    expect(comfortable.suggestions.first(where: { $0.name == "Q4_K_M" })?.isCurrent == true)
    expect(comfortable.suggestions.first(where: { $0.name == "Q8_0" }) != nil)

    let hardware8 = LocalHardwareProfile(
      totalMemoryBytes: 8 * 1024 * 1024 * 1024,
      cpuCoreCount: 8,
      isAppleSilicon: true
    )
    let tight = LocalHardwareAdvisor.recommendation(
      fileSizeBytes: weights, metadata: metadata, hardware: hardware8)
    expect(tight.fit == .tight)
    expect((tight.recommendedContextTokens ?? 0) > 0)
    expect((tight.recommendedContextTokens ?? 0) < 8192)
    expect(tight.notes.contains { $0.contains("tokens of context") })

    let hardware4 = LocalHardwareProfile(
      totalMemoryBytes: 4 * 1024 * 1024 * 1024,
      cpuCoreCount: 8,
      isAppleSilicon: true
    )
    let insufficient = LocalHardwareAdvisor.recommendation(
      fileSizeBytes: weights, metadata: metadata, hardware: hardware4)
    expect(insufficient.fit == .insufficient)
    expect(insufficient.notes.contains { $0.contains("smaller quantization") })

    let unknownMetadata = GGUFMetadata()
    let unknown = LocalHardwareAdvisor.recommendation(
      fileSizeBytes: weights, metadata: unknownMetadata, hardware: hardware16)
    expect(unknown.estimatedKVCacheBytesPerToken == nil)
    expect(unknown.suggestions.isEmpty)
    expect(unknown.notes.contains { $0.contains("KV cache size could not be estimated") })
    expect(unknown.fit == .comfortable)

    let detected = LocalHardwareDetector.current()
    expect(detected.totalMemoryBytes > 0)
    expect(detected.cpuCoreCount > 0)
  }

  func all() async throws {
    try sha256StreamingMatchesKnownVectors()
    try ggufParserReadsMetadataAndTensorParameterCount()
    try localModelStoreManagesAndValidatesRecords()
    try downloadPolicyRejectsUnsafeURLsAndNames()
    try await downloadManagerValidatesGGUFChecksumAndCleansUp()
    try hardwareAdvisorRecommendationsAndDetector()
  }
}

private actor RecordingModelDownloader: ModelFileDownloader {
  let payload: Data
  private(set) var requestCount = 0

  init(payload: Data) {
    self.payload = payload
  }

  func download(request: URLRequest, to destination: URL) async throws {
    requestCount += 1
    try payload.write(to: destination)
  }
}
