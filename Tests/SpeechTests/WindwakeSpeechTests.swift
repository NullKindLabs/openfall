#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Foundation
import Observation

@MainActor final class Flag {
  var value = false
  var text = ""
}

final class MockModelManager: SpeechModelManaging, @unchecked Sendable {
  private let lock = NSLock()
  private var _snapshot: SpeechCatalogSnapshot
  private var _installRequests: [String] = []

  init(snapshot: SpeechCatalogSnapshot) {
    self._snapshot = snapshot
  }

  var installRequests: [String] {
    lock.withLock { _installRequests }
  }

  func listModels() async throws -> SpeechCatalogSnapshot {
    lock.withLock { _snapshot }
  }

  func installModel(id: String, onProgress: @escaping @Sendable (String) -> Void) async throws {
    lock.withLock { _installRequests.append(id) }
    onProgress("Downloading \(id)…")
  }

  func importModel(from fileURL: URL, displayName: String?) async throws {}
  func verifyModel(id: String) async throws -> String { "Verified \(id)" }
  func removeModel(id: String) async throws {
    lock.withLock {
      let snapshot = _snapshot
      let remaining = snapshot.installedModels.filter { $0.id != id }
      let catalog = snapshot.catalogModels.map { model in
        model.id == id
          ? SpeechModelDescriptor(
            id: model.id, displayName: model.displayName, modelVersion: model.modelVersion,
            source: model.source, languages: model.languages,
            downloadSizeBytes: model.downloadSizeBytes,
            requiredStorageBytes: model.requiredStorageBytes,
            licenseName: model.licenseName, licenseURL: model.licenseURL,
            sourceURL: model.sourceURL,
            statusNote: model.statusNote, isDefault: model.isDefault, isInstalled: false,
            installedAtUnix: nil, verifiedAtUnix: nil, totalSizeBytes: nil,
            fileSHA256: model.fileSHA256, isCompatible: model.isCompatible, isVerified: false
          )
          : model
      }
      _snapshot = SpeechCatalogSnapshot(
        catalogModels: catalog, installedModels: remaining, dataRoot: snapshot.dataRoot
      )
    }
  }
}

final class StubTranscriber: SpeechTranscribing, @unchecked Sendable {
  let handler: @Sendable (URL, String, String, Duration) async throws -> SpeechTranscript

  init(_ handler: @escaping @Sendable (URL, String, String, Duration) async throws -> SpeechTranscript) {
    self.handler = handler
  }

  func transcribe(wavURL: URL, modelID: String, language: String, timeout: Duration) async throws
    -> SpeechTranscript
  {
    try await handler(wavURL, modelID, language, timeout)
  }
}

@MainActor
@main
struct WindwakeSpeechTests {
  static func main() async {
    let args = CommandLine.arguments
    guard args.count == 3 else {
      print("usage: WindwakeSpeechTests <silent.wav> <fixture.wav>")
      exit(2)
    }
    let silentURL = URL(fileURLWithPath: args[1])
    let fixtureURL = URL(fileURLWithPath: args[2])
    var failures = 0

    func check(_ ok: Bool, _ label: String, _ detail: String = "") {
      if ok {
        print("PASS \(label)")
      } else {
        let suffix = detail.isEmpty ? "" : " (\(detail))"
        print("FAIL \(label)\(suffix)")
        failures += 1
      }
    }

    func wait(_ seconds: Double, until ready: @MainActor () -> Bool) async -> Bool {
      let end = Date().addingTimeInterval(seconds)
      while !ready() {
        if Date() >= end { return false }
        try? await Task.sleep(nanoseconds: 25_000_000)
      }
      return true
    }

    func shellQuote(_ value: String) -> String {
      "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func processExists(_ pid: Int32) -> Bool {
      pid > 0 && kill(pid, 0) == 0
    }

    func livePID(inFile url: URL) -> Int32? {
      guard let raw = try? String(contentsOf: url, encoding: .utf8),
        let pid = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
        pid > 0,
        processExists(pid)
      else { return nil }
      return pid
    }

    func makeWAV(
      sampleRate: UInt32 = 16_000,
      channels: UInt16 = 1,
      bitsPerSample: UInt16 = 16,
      audioFormat: UInt16 = 1,
      samples: Int = 4_000,
      extraJunk: Bool = false
    ) -> Data {
      let blockAlign = channels * (bitsPerSample / 8)
      let byteRate = sampleRate * UInt32(blockAlign)
      let dataBytes = UInt32(samples) * UInt32(blockAlign)
      var payload = Data()
      payload.append(contentsOf: "WAVE".utf8)
      func add<T: FixedWidthInteger>(_ v: T, to out: inout Data) {
        withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
      }
      if extraJunk {
        payload.append(contentsOf: "JUNK".utf8)
        add(UInt32(4), to: &payload)
        payload.append(contentsOf: [0, 0, 0, 0])
      }
      payload.append(contentsOf: "fmt ".utf8)
      add(UInt32(16), to: &payload)
      add(audioFormat, to: &payload)
      add(channels, to: &payload)
      add(sampleRate, to: &payload)
      add(byteRate, to: &payload)
      add(blockAlign, to: &payload)
      add(bitsPerSample, to: &payload)
      payload.append(contentsOf: "data".utf8)
      add(dataBytes, to: &payload)
      payload.append(Data(count: Int(dataBytes)))
      var riff = Data()
      riff.append(contentsOf: "RIFF".utf8)
      add(UInt32(payload.count), to: &riff)
      riff.append(payload)
      return riff
    }

    func makeGGUF(arch: String, name: String? = nil, version: UInt32 = 3, padBytes: Int = 4096) -> Data {
      func addU32(_ v: UInt32, to d: inout Data) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
      }
      func addU64(_ v: UInt64, to d: inout Data) {
        withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
      }
      func addStr(_ s: String, to d: inout Data) {
        let bytes = Array(s.utf8)
        addU64(UInt64(bytes.count), to: &d)
        d.append(contentsOf: bytes)
      }
      var kvs: [(String, UInt32, Data)] = []
      var archData = Data()
      addStr(arch, to: &archData)
      kvs.append(("general.architecture", 8, archData))
      if let name {
        var nameData = Data()
        addStr(name, to: &nameData)
        kvs.append(("general.name", 8, nameData))
      }
      var arrData = Data()
      addU32(8, to: &arrData)
      addU64(2, to: &arrData)
      addStr("a", to: &arrData)
      addStr("b", to: &arrData)
      kvs.append(("tokenizer.ggml.tokens", 9, arrData))

      var out = Data()
      out.append(contentsOf: "GGUF".utf8)
      addU32(version, to: &out)
      addU64(12, to: &out)
      addU64(UInt64(kvs.count), to: &out)
      for (k, t, v) in kvs {
        addStr(k, to: &out)
        addU32(t, to: &out)
        out.append(v)
      }
      out.append(Data(count: padBytes))
      return out
    }

    func makeFakeMLModelC(at dir: URL, withWeight: Bool = true) throws {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("coreml".utf8).write(to: dir.appendingPathComponent("coremldata.bin"))
      if withWeight {
        let weights = dir.appendingPathComponent("weights", isDirectory: true)
        try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 16).write(to: weights.appendingPathComponent("weight.bin"))
      }
    }

    func makeFakeONNXDir(at dir: URL, int8: Bool = true, partial: Bool = false) throws {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let suffix = int8 ? ".int8.onnx" : ".onnx"
      let binHeader = Data([0x08, 0x07, 0x12, 0x02, 0x00, 0x00]) + Data(count: 2048)
      try binHeader.write(to: dir.appendingPathComponent("encoder\(suffix)"))
      try binHeader.write(to: dir.appendingPathComponent("decoder\(suffix)"))
      try binHeader.write(to: dir.appendingPathComponent("joiner\(suffix)"))
      try Data("<blk> 0\nhello 1\nworld 2\n".utf8).write(to: dir.appendingPathComponent("tokens.txt"))
      if partial {
        try Data("partial".utf8).write(to: dir.appendingPathComponent("encoder.onnx.partial"))
      }
    }

    let tmpRoot = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("WindwakeSpeechTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpRoot) }
    try? FileManager.default.createDirectory(
      at: tmpRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )

    // 1. WAV validation (both Windwake formats + invalid formats).
    let minWAV = tmpRoot.appendingPathComponent("min.wav")
    let chunkedWAV = tmpRoot.appendingPathComponent("chunked.wav")
    try? makeWAV(extraJunk: false).write(to: minWAV)
    try? makeWAV(extraJunk: true).write(to: chunkedWAV)
    check((try? SpeechWAVValidator.validateFile(at: minWAV)) != nil, "accepts minimal 16 kHz mono WAV")
    let chunkInfo = try? SpeechWAVValidator.validateFile(at: chunkedWAV)
    check(chunkInfo?.hadExtraChunks == true, "accepts chunked RIFF WAV with JUNK chunk")
    check((try? SpeechWAVValidator.validateFile(at: silentURL)) != nil, "accepts silent fixture WAV")
    check((try? SpeechWAVValidator.validateFile(at: fixtureURL)) != nil, "accepts speech fixture WAV")

    let stereoWAV = tmpRoot.appendingPathComponent("stereo.wav")
    try? makeWAV(channels: 2).write(to: stereoWAV)
    check((try? SpeechWAVValidator.validateFile(at: stereoWAV)) == nil, "rejects stereo WAV")

    let rateWAV = tmpRoot.appendingPathComponent("44k.wav")
    try? makeWAV(sampleRate: 44_100).write(to: rateWAV)
    check((try? SpeechWAVValidator.validateFile(at: rateWAV)) == nil, "rejects 44.1 kHz WAV")

    let floatWAV = tmpRoot.appendingPathComponent("float.wav")
    try? makeWAV(bitsPerSample: 32, audioFormat: 3).write(to: floatWAV)
    check((try? SpeechWAVValidator.validateFile(at: floatWAV)) == nil, "rejects float WAV")

    let emptyDataWAV = tmpRoot.appendingPathComponent("empty-data.wav")
    try? makeWAV(samples: 0).write(to: emptyDataWAV)
    check((try? SpeechWAVValidator.validateFile(at: emptyDataWAV)) == nil, "rejects zero-length WAV data")

    let symlinkWAV = tmpRoot.appendingPathComponent("link.wav")
    try? FileManager.default.createSymbolicLink(at: symlinkWAV, withDestinationURL: minWAV)
    check((try? SpeechWAVValidator.validateFile(at: symlinkWAV)) == nil, "rejects symlink WAV")

    // 2. Portable SHA-256 matches known NIST vector.
    check(
      SpeechSHA256.hashData(Data("abc".utf8))
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
      "SHA-256 matches NIST vector for 'abc'"
    )
    check(
      SpeechSHA256.hashData(Data())
        == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
      "SHA-256 matches NIST vector for empty data"
    )

    // 3. JSON parsing & error mapping.
    let validJSON = Data(
      #"{"model":"whisper-small-q5_1","language":"auto","text":"  Open Calculator  ","detectedLanguage":"en","workerElapsedMs":412,"totalElapsedMs":480}"#.utf8
    )
    let parsed = try? AfterquillTranscriber.parseTranscribeResult(
      status: 0, stdout: validJSON, stderr: Data(),
      requestedModelID: "whisper-small-q5_1", requestedLanguage: "auto"
    )
    check(parsed?.text == "Open Calculator" && parsed?.isUncertain == false, "parses valid JSON transcript")

    let blankJSON = Data(#"{"text":"[BLANK_AUDIO]","detectedLanguage":"en"}"#.utf8)
    do {
      _ = try AfterquillTranscriber.parseTranscribeResult(
        status: 0, stdout: blankJSON, stderr: Data(),
        requestedModelID: "whisper-small-q5_1", requestedLanguage: "auto"
      )
      check(false, "treats [BLANK_AUDIO] as noSpeech")
    } catch SpeechError.noSpeech {
      check(true, "treats [BLANK_AUDIO] as noSpeech")
    } catch {
      check(false, "treats [BLANK_AUDIO] as noSpeech (got \(error))")
    }

    let uncertainJSON = Data(#"{"text":"open something"}"#.utf8)
    let uncertain = try? AfterquillTranscriber.parseTranscribeResult(
      status: 0, stdout: uncertainJSON, stderr: Data(),
      requestedModelID: "whisper-small-q5_1", requestedLanguage: "auto"
    )
    check(uncertain?.isUncertain == true, "flags auto transcript without detectedLanguage as uncertain")

    let badJSON = Data("not json".utf8)
    do {
      _ = try AfterquillTranscriber.parseTranscribeResult(
        status: 0, stdout: badJSON, stderr: Data(),
        requestedModelID: "whisper-small-q5_1", requestedLanguage: "auto"
      )
      check(false, "rejects malformed JSON")
    } catch SpeechError.invalidResponse {
      check(true, "rejects malformed JSON")
    } catch {
      check(false, "rejects malformed JSON (got \(error))")
    }

    let secretErr = AfterquillTranscriber.mapCLIError(
      stderr: "unexpected failure SECRET_TRANSCRIPT_DO_NOT_LEAK", modelID: "whisper-small-q5_1"
    )
    check(
      !(secretErr.errorDescription ?? "").contains("SECRET_TRANSCRIPT_DO_NOT_LEAK"),
      "generic error mapping never leaks raw stderr or transcript"
    )
    check(
      AfterquillTranscriber.mapCLIError(
        stderr: "model is not installed: whisper-small-q5_1", modelID: "whisper-small-q5_1"
      ) == .modelUnavailable("whisper-small-q5_1"),
      "maps missing model error"
    )

    // 4. models list JSON filters to speech models only.
    let listJSON = Data(#"""
      {
        "dataRoot": "/tmp/speech",
        "catalog": {
          "catalog": {
            "models": [
              {
                "id": "whisper-small-q5_1",
                "kind": "speech",
                "displayName": "Whisper Small",
                "modelVersion": "whisper-small-q5_1",
                "runtime": "whisper-cli",
                "languages": ["en", "hi"],
                "downloadSizeBytes": 190085487,
                "requiredStorageBytes": 260000000,
                "isDefault": true,
                "license": {"name": "MIT", "url": "https://example.com"},
                "provenance": {"sourceUrl": "https://example.com"}
              },
              {
                "id": "smollm2-360m-instruct-q4km",
                "kind": "rewrite",
                "displayName": "SmolLM2",
                "runtime": "llama-cli"
              }
            ]
          }
        },
        "installed": [
          {
            "id": "whisper-small-q5_1",
            "kind": "speech",
            "displayName": "Whisper Small",
            "modelVersion": "whisper-small-q5_1",
            "source": "curated",
            "runtime": "whisper-cli",
            "files": [{"blobSha256": "abc", "sizeBytes": 190085487}]
          }
        ]
      }
      """#.utf8)
    let snap = try? AfterquillModelManager.parseModelsList(stdout: listJSON)
    check(
      snap?.catalogModels.map(\.id) == ["whisper-small-q5_1"]
        && snap?.installedModels.map(\.id) == ["whisper-small-q5_1"],
      "models list filters strictly to speech models"
    )

    // 5. Format validators (Whisper ggml, Parakeet CoreML TDT/Unified, ONNX, GGUF, unsupported formats).
    let formatsDir = tmpRoot.appendingPathComponent("formats", isDirectory: true)
    try? FileManager.default.createDirectory(at: formatsDir, withIntermediateDirectories: true)

    let validWhisperBin = formatsDir.appendingPathComponent("ggml-tiny.bin")
    let whisperPayload = Data("lmgg".utf8) + Data(repeating: 0x11, count: 4096)
    let whisperSHA = SpeechSHA256.hashData(whisperPayload)
    try? whisperPayload.write(to: validWhisperBin)
    if case .success = SpeechModelFormatValidator.validateWhisperGGMLBin(at: validWhisperBin, minSizeBytes: 1024) {
      check(true, "validator accepts little-endian lmgg whisper.cpp .bin")
    } else {
      check(false, "validator accepts little-endian lmgg whisper.cpp .bin")
    }

    let bigEndianBin = formatsDir.appendingPathComponent("ggml-bad-endian.bin")
    try? (Data("ggml".utf8) + Data(count: 4096)).write(to: bigEndianBin)
    if case .failure(let issue) = SpeechModelFormatValidator.validateWhisperGGMLBin(at: bigEndianBin, minSizeBytes: 1024) {
      check(issue.reason.contains("ggml"), "validator explains big-endian ggml rejection")
    } else {
      check(false, "validator rejects big-endian ggml header")
    }

    let tinyBin = formatsDir.appendingPathComponent("ggml-tiny-truncated.bin")
    try? Data("lmgg1234".utf8).write(to: tinyBin)
    if case .failure = SpeechModelFormatValidator.validateWhisperGGMLBin(at: tinyBin, minSizeBytes: 1024) {
      check(true, "validator rejects truncated whisper .bin")
    } else {
      check(false, "validator rejects truncated whisper .bin")
    }

    // Parakeet CoreML TDT + Unified + incomplete + WhisperKit CoreML.
    let coremlTDT = formatsDir.appendingPathComponent("parakeet-tdt-0.6b-v3-coreml", isDirectory: true)
    try? makeFakeMLModelC(at: coremlTDT.appendingPathComponent("Preprocessor.mlmodelc"))
    try? makeFakeMLModelC(at: coremlTDT.appendingPathComponent("Encoder.mlmodelc"))
    try? makeFakeMLModelC(at: coremlTDT.appendingPathComponent("Decoder.mlmodelc"))
    try? makeFakeMLModelC(at: coremlTDT.appendingPathComponent("JointDecision.mlmodelc"))
    try? Data(#"["<blk>","hello"]"#.utf8).write(to: coremlTDT.appendingPathComponent("parakeet_vocab.json"))
    if case .success(let info) = SpeechModelFormatValidator.validateParakeetCoreMLDirectory(at: coremlTDT) {
      check(info.variantLabel.contains("v3"), "validator accepts Parakeet TDT v3 CoreML directory")
    } else {
      check(false, "validator accepts Parakeet TDT v3 CoreML directory")
    }

    let coremlPartial = formatsDir.appendingPathComponent("parakeet-tdt-partial-coreml", isDirectory: true)
    try? makeFakeMLModelC(at: coremlPartial.appendingPathComponent("Preprocessor.mlmodelc"))
    try? makeFakeMLModelC(at: coremlPartial.appendingPathComponent("Encoder.mlmodelc"))
    try? makeFakeMLModelC(at: coremlPartial.appendingPathComponent("Decoder.mlmodelc"))
    try? makeFakeMLModelC(at: coremlPartial.appendingPathComponent("JointDecision.mlmodelc"))
    try? Data(#"["<blk>","hello"]"#.utf8).write(to: coremlPartial.appendingPathComponent("parakeet_vocab.json"))
    try? Data("x".utf8).write(
      to: coremlPartial.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin.partial")
    )
    if case .failure(let issue) = SpeechModelFormatValidator.validateParakeetCoreMLDirectory(at: coremlPartial) {
      check(issue.reason.lowercased().contains("incomplete"), "validator rejects incomplete CoreML download")
    } else {
      check(false, "validator rejects incomplete CoreML download")
    }

    let whisperKitDir = formatsDir.appendingPathComponent("openai_whisper-small", isDirectory: true)
    try? makeFakeMLModelC(at: whisperKitDir.appendingPathComponent("AudioEncoder.mlmodelc"))
    try? makeFakeMLModelC(at: whisperKitDir.appendingPathComponent("TextDecoder.mlmodelc"))
    if case .failure(let issue) = SpeechModelFormatValidator.validateParakeetCoreMLDirectory(at: whisperKitDir) {
      check(issue.formatLabel.contains("WhisperKit"), "validator explains WhisperKit CoreML unsupported format")
    } else {
      check(false, "validator explains WhisperKit CoreML unsupported format")
    }

    let onnxDir = formatsDir.appendingPathComponent("sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8", isDirectory: true)
    try? makeFakeONNXDir(at: onnxDir, int8: true)
    if case .success(let info) = SpeechModelFormatValidator.validateParakeetONNXDirectory(at: onnxDir) {
      check(info.precisionLabel == "int8", "validator accepts Parakeet ONNX int8 directory")
    } else {
      check(false, "validator accepts Parakeet ONNX int8 directory")
    }

    let onnxPartial = formatsDir.appendingPathComponent("sherpa-onnx-nemo-parakeet-partial", isDirectory: true)
    try? makeFakeONNXDir(at: onnxPartial, int8: true, partial: true)
    if case .failure(let issue) = SpeechModelFormatValidator.validateParakeetONNXDirectory(at: onnxPartial) {
      check(issue.reason.lowercased().contains("incomplete"), "validator rejects ONNX partial download")
    } else {
      check(false, "validator rejects ONNX partial download")
    }

    let parakeetGGUF = formatsDir.appendingPathComponent("parakeet-tdt-110m-q8_0.gguf")
    try? makeGGUF(arch: "parakeet", name: "Parakeet TDT 110M").write(to: parakeetGGUF)
    if case .success(let info) = SpeechModelFormatValidator.inspectGGUF(at: parakeetGGUF, minSizeBytes: 1024),
      case .success = SpeechModelFormatValidator.classifyGGUF(info: info, filename: parakeetGGUF.lastPathComponent)
    {
      check(true, "validator accepts Parakeet GGUF v3 header (arch=parakeet)")
    } else {
      check(false, "validator accepts Parakeet GGUF v3 header (arch=parakeet)")
    }

    let whisperGGUF = formatsDir.appendingPathComponent("whisper-small.gguf")
    try? makeGGUF(arch: "whisper", name: "Whisper Small").write(to: whisperGGUF)
    if case .success(let info) = SpeechModelFormatValidator.inspectGGUF(at: whisperGGUF, minSizeBytes: 1024),
      case .failure(let issue) = SpeechModelFormatValidator.classifyGGUF(info: info, filename: whisperGGUF.lastPathComponent)
    {
      check(issue.formatLabel.contains("Whisper GGUF"), "validator rejects Whisper GGUF with clear explanation")
    } else {
      check(false, "validator rejects Whisper GGUF with clear explanation")
    }

    let llmGGUF = formatsDir.appendingPathComponent("smollm2-360m.gguf")
    try? makeGGUF(arch: "llama", name: "SmolLM2").write(to: llmGGUF)
    if case .success(let info) = SpeechModelFormatValidator.inspectGGUF(at: llmGGUF, minSizeBytes: 1024),
      case .failure(let issue) = SpeechModelFormatValidator.classifyGGUF(info: info, filename: llmGGUF.lastPathComponent)
    {
      check(issue.reason.contains("text/chat"), "validator rejects LLM GGUF with clear explanation")
    } else {
      check(false, "validator rejects LLM GGUF with clear explanation")
    }

    // 6. Discovery scanner: known caches, HF intra-root symlink, escape symlink, Hewn store, dedupe, unsupported formats.
    let cacheA = tmpRoot.appendingPathComponent("cache-a", isDirectory: true)
    let hfRepo = cacheA.appendingPathComponent("models--example--whisper", isDirectory: true)
    let hfBlobs = hfRepo.appendingPathComponent("blobs", isDirectory: true)
    let hfSnap = hfRepo.appendingPathComponent("snapshots/abc123", isDirectory: true)
    try? FileManager.default.createDirectory(at: hfBlobs, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: hfSnap, withIntermediateDirectories: true)
    let hfBlobFile = hfBlobs.appendingPathComponent("blobdata")
    try? whisperPayload.write(to: hfBlobFile)
    try? FileManager.default.createSymbolicLink(
      at: hfSnap.appendingPathComponent("ggml-tiny.bin"),
      withDestinationURL: hfBlobFile
    )
    // Escaping symlink MUST be rejected.
    let outsideFile = tmpRoot.appendingPathComponent("outside-whisper.bin")
    try? whisperPayload.write(to: outsideFile)
    try? FileManager.default.createSymbolicLink(
      at: cacheA.appendingPathComponent("ggml-escape.bin"),
      withDestinationURL: outsideFile
    )
    // Unsupported single files in cacheA.
    try? Data("nemo".utf8).write(to: cacheA.appendingPathComponent("parakeet.nemo"))
    try? Data("st".utf8).write(to: cacheA.appendingPathComponent("parakeet.safetensors"))
    try? FileManager.default.createDirectory(
      at: cacheA.appendingPathComponent("model.mlpackage"), withIntermediateDirectories: true
    )

    // Hewn-style store with extensionless blob.
    let hewnModels = tmpRoot.appendingPathComponent("hewn-models", isDirectory: true)
    let hewnInstalled = hewnModels.appendingPathComponent("installed", isDirectory: true)
    let hewnBlobs = hewnModels.appendingPathComponent("blobs/sha256", isDirectory: true)
    try? FileManager.default.createDirectory(at: hewnInstalled, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: hewnBlobs, withIntermediateDirectories: true)
    try? whisperPayload.write(to: hewnBlobs.appendingPathComponent(whisperSHA))
    let hewnRecord = """
      {"id":"whisper-small-q5_1","kind":"speech","displayName":"Whisper Small (Reused)","files":[{"blobSha256":"\(whisperSHA)","sizeBytes":\(whisperPayload.count)}]}
      """
    try? hewnRecord.write(
      to: hewnInstalled.appendingPathComponent("whisper-small-q5_1.json"), atomically: true, encoding: .utf8
    )

    let curatedFixture = [
      KnownCuratedSpeechModel(
        id: "whisper-small-q5_1",
        displayName: "Whisper Small",
        sizeBytes: UInt64(whisperPayload.count),
        sha256: whisperSHA,
        languages: ["en", "hi"],
        licenseName: "MIT"
      )
    ]
    let scanner = SpeechModelScanner()
    let scanRes = scanner.scan(
      knownRoots: [
        SpeechCacheRoot(url: hewnModels, origin: .knownCache(label: "Afterquill cache"), folderAuthorizationID: nil),
        SpeechCacheRoot(url: cacheA, origin: .knownCache(label: "HF cache"), folderAuthorizationID: nil),
        SpeechCacheRoot(url: formatsDir, origin: .knownCache(label: "Formats"), folderAuthorizationID: nil),
      ],
      authorizedFolders: [],
      curatedModels: curatedFixture,
      minModelBytes: 1024
    )
    check(
      scanRes.compatibleModels.contains { $0.matchedCuratedID == "whisper-small-q5_1" },
      "scanner matches existing Whisper blob to curated whisper-small-q5_1 by size+SHA-256"
    )
    let matchedWhisperCount = scanRes.compatibleModels.filter { $0.matchedCuratedID == "whisper-small-q5_1" }.count
    check(matchedWhisperCount == 1, "scanner deduplicates identical Whisper models across caches", "count=\(matchedWhisperCount)")
    check(
      scanRes.compatibleModels.contains { $0.format == .parakeetCoreML }
        && scanRes.compatibleModels.contains { $0.format == .parakeetONNX }
        && scanRes.compatibleModels.contains { $0.format == .parakeetGGUF },
      "scanner discovers CoreML, ONNX, and GGUF Parakeet models"
    )
    check(
      scanRes.unsupportedCandidates.contains { $0.displayName == "ggml-escape.bin" }
        && scanRes.unsupportedCandidates.contains { $0.displayName == "parakeet.nemo" }
        && scanRes.unsupportedCandidates.contains { $0.displayName == "parakeet.safetensors" }
        && scanRes.unsupportedCandidates.contains { $0.displayName == "model.mlpackage" },
      "scanner reports escaping symlinks, .nemo, .safetensors, and .mlpackage as unsupported"
    )

    // 7. Authorized folder persistence (remove revokes permission without deleting files).
    let folderSuite = "windwake.speech.folder.\(UUID().uuidString)"
    let folderDefaults = UserDefaults(suiteName: folderSuite)!
    defer { folderDefaults.removePersistentDomain(forName: folderSuite) }
    let folderStore = SpeechFolderAuthorizationStore(defaults: folderDefaults)
    let userFolder = tmpRoot.appendingPathComponent("user-models", isDirectory: true)
    try? FileManager.default.createDirectory(at: userFolder, withIntermediateDirectories: true)
    let userModelFile = userFolder.appendingPathComponent("custom-whisper.bin")
    try? whisperPayload.write(to: userModelFile)
    if case .success(let added) = folderStore.addFolder(userFolder) {
      check(folderStore.loadFolders().count == 1, "authorized folder persists in UserDefaults")
      folderStore.removeFolder(id: added.id)
      check(
        folderStore.loadFolders().isEmpty && FileManager.default.fileExists(atPath: userModelFile.path(percentEncoded: false)),
        "removing authorized folder revokes permission without deleting user files"
      )
    } else {
      check(false, "authorized folder added")
    }

    // 8. Legacy Hex preference migration.
    let suiteName = "windwake.speech.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set(true, forKey: SpeechPreferencesMigration.legacyParakeetKey)
    let notice = SpeechPreferencesMigration.run(defaults: defaults)
    check(
      notice != nil && defaults.object(forKey: SpeechPreferencesMigration.legacyParakeetKey) == nil,
      "migration retires usesParakeet and emits notice"
    )
    SpeechPreferencesMigration.dismiss(defaults: defaults)
    check(
      SpeechPreferencesMigration.run(defaults: defaults) == nil,
      "dismissed migration notice stays dismissed"
    )

    // 9. Private temp file modes.
    if let privDir = try? SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeTestTemp"),
      let privFile = try? SpeechTempFiles.writePrivateWAV(makeWAV(), in: privDir)
    {
      var ds = stat()
      var fs = stat()
      _ = lstat(privDir.path(percentEncoded: false), &ds)
      _ = lstat(privFile.path(percentEncoded: false), &fs)
      check((ds.st_mode & 0o777) == 0o700 && (fs.st_mode & 0o777) == 0o600, "temp dir/file are 0700/0600")
      SpeechTempFiles.removeIfPresent(privDir)
      check(!FileManager.default.fileExists(atPath: privDir.path(percentEncoded: false)), "temp dir removed")
    } else {
      check(false, "temp dir/file creation")
    }

    // 10. Bundle path security + mock executables for Whisper direct, Parakeet ONNX/GGUF/CoreML, and process-group cancel.
    let bundleDir = tmpRoot.appendingPathComponent("speech-bundle", isDirectory: true)
    let soloDir = tmpRoot.appendingPathComponent("speech-solo", isDirectory: true)
    let parakeetBundleDir = tmpRoot.appendingPathComponent("speech-parakeet", isDirectory: true)
    let dataDir = tmpRoot.appendingPathComponent("speech-data", isDirectory: true)
    try? FileManager.default.createDirectory(at: bundleDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try? FileManager.default.createDirectory(at: soloDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try? FileManager.default.createDirectory(at: parakeetBundleDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])

    let mockWhisperScript = """
      #!/bin/sh
      if [ -n "${OPENCODE_API_KEY+set}" ] || [ -n "${OPENAI_API_KEY+set}" ]; then
        printf '%s\\n' 'leaked api key' >&2
        exit 3
      fi
      printf '%s\\n' 'whisper_full_with_state: auto-detected language: en (p = 0.99)' >&2
      printf '%s\\n' 'whisper_print_timings:    total time =   42.10 ms' >&2
      printf '%s\\n' 'Open Calculator'
      exit 0
      """
    let mockWorker = bundleDir.appendingPathComponent("whisper-cli")
    try? mockWhisperScript.write(to: mockWorker, atomically: true, encoding: .utf8)
    chmod(mockWorker.path(percentEncoded: false), 0o755)
    try? mockWhisperScript.write(to: soloDir.appendingPathComponent("whisper-cli"), atomically: true, encoding: .utf8)
    chmod(soloDir.appendingPathComponent("whisper-cli").path(percentEncoded: false), 0o755)

    let mockHelper = bundleDir.appendingPathComponent("hewn")
    let pidFile = tmpRoot.appendingPathComponent("grandchild.pid")
    let silentName = shellQuote(silentURL.lastPathComponent)
    let fixtureName = shellQuote(fixtureURL.lastPathComponent)
    let quotedPIDFile = shellQuote(pidFile.path(percentEncoded: false))
    let mockHelperScript = """
      #!/bin/sh
      wav=""
      expect_wav=0
      for arg in "$@"; do
        if [ "$expect_wav" = "1" ]; then
          wav="$arg"
          expect_wav=0
        elif [ "$arg" = "--wav" ]; then
          expect_wav=1
        fi
      done
      name="${wav##*/}"
      if [ "$name" = \(silentName) ]; then
        printf '%s\\n' 'transcription failed: no speech was recognized' >&2
        exit 1
      fi
      if [ -n "${OPENCODE_API_KEY+set}" ] || [ -n "${OPENAI_API_KEY+set}" ]; then
        printf '%s\\n' 'leaked api key' >&2
        exit 3
      fi
      if [ "$name" = \(fixtureName) ]; then
        /bin/sleep 30 &
        child=$!
        pid_tmp=\(quotedPIDFile).tmp
        printf '%s\\n' "$child" > "$pid_tmp"
        mv -f "$pid_tmp" \(quotedPIDFile)
        wait "$child"
        exit 0
      fi
      printf '{"model":"whisper-small-q5_1","language":"auto","worker":"%s","text":"Open Calculator","detectedLanguage":"en","workerElapsedMs":12,"totalElapsedMs":15}\\n' "$HEWN_WHISPER_CLI"
      exit 0
      """
    try? mockHelperScript.write(to: mockHelper, atomically: true, encoding: .utf8)
    chmod(mockHelper.path(percentEncoded: false), 0o755)

    // Full Parakeet-capable mock bundle.
    try? mockWhisperScript.write(to: parakeetBundleDir.appendingPathComponent("whisper-cli"), atomically: true, encoding: .utf8)
    chmod(parakeetBundleDir.appendingPathComponent("whisper-cli").path(percentEncoded: false), 0o755)
    let mockSherpa = """
      #!/bin/sh
      printf '%s\\n' '----' 'Recognition result:' 'Hello from Parakeet ONNX' 'Elapsed seconds: 0.123 s'
      exit 0
      """
    try? mockSherpa.write(to: parakeetBundleDir.appendingPathComponent("sherpa-onnx-offline"), atomically: true, encoding: .utf8)
    chmod(parakeetBundleDir.appendingPathComponent("sherpa-onnx-offline").path(percentEncoded: false), 0o755)
    let mockPKGGUF = """
      #!/bin/sh
      if [ -n "${OPENCODE_API_KEY+set}" ] || [ -n "${OPENAI_API_KEY+set}" ]; then
        printf '%s\\n' 'leaked api key' >&2
        exit 3
      fi
      if [ "$1" != "transcribe" ]; then
        exit 2
      fi
      saw_model=0
      saw_input=0
      saw_threads=0
      saw_json=0
      for arg in "$@"; do
        case "$arg" in
          --model) saw_model=1 ;;
          --input) saw_input=1 ;;
          --threads) saw_threads=1 ;;
          --json) saw_json=1 ;;
        esac
      done
      if [ "$saw_model" != "1" ] || [ "$saw_input" != "1" ] || [ "$saw_threads" != "1" ] || [ "$saw_json" != "1" ]; then
        exit 2
      fi
      printf '{"text":"Hello from Parakeet GGUF","frame_sec":0.080000,"words":[],"tokens":[]}\\n'
      exit 0
      """
    try? mockPKGGUF.write(to: parakeetBundleDir.appendingPathComponent("parakeet-cli"), atomically: true, encoding: .utf8)
    chmod(parakeetBundleDir.appendingPathComponent("parakeet-cli").path(percentEncoded: false), 0o755)
    let mockPKCoreML = """
      #!/bin/sh
      printf '{"text":"Hello from Parakeet CoreML","detectedLanguage":"en","workerElapsedMs":18}\\n'
      exit 0
      """
    try? mockPKCoreML.write(to: parakeetBundleDir.appendingPathComponent("parakeet-coreml-cli"), atomically: true, encoding: .utf8)
    chmod(parakeetBundleDir.appendingPathComponent("parakeet-coreml-cli").path(percentEncoded: false), 0o755)

    let paths = SpeechRuntimePaths.resolve(in: bundleDir)
    check(paths.validate(requireSandbox: false) == nil, "valid full mock bundle passes runtime path check")
    check(
      SpeechRuntimePaths.resolve(in: soloDir).validate(requireSandbox: false) == nil,
      "standalone whisper-cli bundle passes without hewn"
    )
    check(
      SpeechRuntimePaths.resolve(in: soloDir).validateAfterquill(requireSandbox: false) != nil,
      "validateAfterquill still requires hewn"
    )

    // Symlinked hewn alongside valid whisper-cli MUST still be rejected.
    let symlinkHelperDir = tmpRoot.appendingPathComponent("bad-bundle", isDirectory: true)
    try? FileManager.default.createDirectory(at: symlinkHelperDir, withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(
      at: symlinkHelperDir.appendingPathComponent("hewn"), withDestinationURL: mockHelper
    )
    try? Data("x".utf8).write(to: symlinkHelperDir.appendingPathComponent("whisper-cli"))
    chmod(symlinkHelperDir.appendingPathComponent("whisper-cli").path(percentEncoded: false), 0o755)
    check(
      SpeechRuntimePaths.resolve(in: symlinkHelperDir).validate(requireSandbox: false) != nil,
      "symlinked helper is rejected even when whisper-cli is regular"
    )

    // Symlinked Parakeet binary alongside valid whisper-cli MUST be rejected.
    let symlinkPKDir = tmpRoot.appendingPathComponent("bad-pk-bundle", isDirectory: true)
    try? FileManager.default.createDirectory(at: symlinkPKDir, withIntermediateDirectories: true)
    try? Data("x".utf8).write(to: symlinkPKDir.appendingPathComponent("whisper-cli"))
    chmod(symlinkPKDir.appendingPathComponent("whisper-cli").path(percentEncoded: false), 0o755)
    try? FileManager.default.createSymbolicLink(
      at: symlinkPKDir.appendingPathComponent("sherpa-onnx-offline"),
      withDestinationURL: parakeetBundleDir.appendingPathComponent("sherpa-onnx-offline")
    )
    check(
      SpeechRuntimePaths.resolve(in: symlinkPKDir).validate(requireSandbox: false) != nil,
      "symlinked Parakeet runtime is rejected"
    )

    // Direct standalone whisper-cli transcription (no hewn required).
    let soloPaths = SpeechRuntimePaths.resolve(in: soloDir)
    let directWhisper = WhisperDirectTranscriber(
      runtimePaths: soloPaths, modelURL: validWhisperBin, modelID: "local-whisper-tiny",
      requireSandbox: false, busyGate: SpeechBusyGate(), minModelBytes: 1024
    )
    if let tx = try? await directWhisper.transcribe(wavURL: minWAV, modelID: "local-whisper-tiny") {
      check(
        tx.text == "Open Calculator" && tx.detectedLanguage == "en" && tx.workerElapsedMs == 42,
        "standalone whisper-cli transcribes directly and parses language + timing"
      )
    } else {
      check(false, "standalone whisper-cli transcribes directly")
    }

    // Standalone Parakeet ONNX / GGUF / CoreML transcription.
    let pkPaths = SpeechRuntimePaths.resolve(in: parakeetBundleDir)
    if let onnxModel = scanRes.compatibleModels.first(where: { $0.format == .parakeetONNX }) {
      let pkONNX = ParakeetTranscriber(
        runtimePaths: pkPaths, model: onnxModel, requireSandbox: false, busyGate: SpeechBusyGate(), minModelBytes: 1024
      )
      if let tx = try? await pkONNX.transcribe(wavURL: minWAV, modelID: onnxModel.id) {
        check(tx.text == "Hello from Parakeet ONNX", "Parakeet ONNX transcriber parses sherpa-onnx-offline output")
      } else {
        check(false, "Parakeet ONNX transcriber parses sherpa-onnx-offline output")
      }
      // Missing runtime honesty check against solo bundle (whisper-cli only).
      let missingPK = ParakeetTranscriber(
        runtimePaths: soloPaths, model: onnxModel, requireSandbox: false, busyGate: SpeechBusyGate(), minModelBytes: 1024
      )
      do {
        _ = try await missingPK.transcribe(wavURL: minWAV, modelID: onnxModel.id)
        check(false, "missing Parakeet runtime throws runtimeUnavailable")
      } catch SpeechError.runtimeUnavailable(let detail) {
        check(detail.contains("sherpa-onnx-offline"), "missing Parakeet runtime explains missing binary")
      } catch {
        check(false, "missing Parakeet runtime throws runtimeUnavailable (got \(error))")
      }
    } else {
      check(false, "ONNX fixture discovered for Parakeet test")
    }

    if let ggufModel = scanRes.compatibleModels.first(where: { $0.format == .parakeetGGUF }) {
      let pkGGUF = ParakeetTranscriber(
        runtimePaths: pkPaths, model: ggufModel, requireSandbox: false, busyGate: SpeechBusyGate(), minModelBytes: 1024
      )
      if let txAuto = try? await pkGGUF.transcribe(wavURL: minWAV, modelID: ggufModel.id, language: "auto"),
        let txEn = try? await pkGGUF.transcribe(wavURL: minWAV, modelID: ggufModel.id, language: "en")
      {
        check(
          txAuto.text == "Hello from Parakeet GGUF"
            && txAuto.detectedLanguage == nil
            && txAuto.isUncertain
            && txEn.text == "Hello from Parakeet GGUF"
            && !txEn.isUncertain,
          "Parakeet GGUF transcriber matches parakeet.cpp v0.6.1 CLI/JSON contract"
        )
      } else {
        check(false, "Parakeet GGUF transcriber matches parakeet.cpp v0.6.1 CLI/JSON contract")
      }
    } else {
      check(false, "GGUF fixture discovered for Parakeet test")
    }

    if let coremlModel = scanRes.compatibleModels.first(where: { $0.format == .parakeetCoreML }) {
      let pkCoreML = ParakeetTranscriber(
        runtimePaths: pkPaths, model: coremlModel, requireSandbox: false, busyGate: SpeechBusyGate(), minModelBytes: 1024
      )
      if let tx = try? await pkCoreML.transcribe(wavURL: minWAV, modelID: coremlModel.id) {
        check(tx.text == "Hello from Parakeet CoreML" && tx.detectedLanguage == "en", "Parakeet CoreML transcriber parses JSON output")
      } else {
        check(false, "Parakeet CoreML transcriber parses JSON output")
      }
    } else {
      check(false, "CoreML fixture discovered for Parakeet test")
    }

    // 11. Real process-group cancellation & grandchild kill directly against AfterquillTranscriber.
    let transcriber = AfterquillTranscriber(
      runtimePaths: paths, dataDirectory: dataDir, requireSandbox: false, busyGate: SpeechBusyGate()
    )
    let cancelTask = Task {
      try await transcriber.transcribe(wavURL: fixtureURL, modelID: "whisper-small-q5_1", language: "auto", timeout: .seconds(30))
    }
    let childStarted = await wait(10) { livePID(inFile: pidFile) != nil }
    let grandchildPID = livePID(inFile: pidFile)
    check(childStarted && grandchildPID != nil, "cancel fixture starts live grandchild worker")
    cancelTask.cancel()
    _ = try? await cancelTask.value
    let exitTimeout = SpeechProcessRunner.defaultGracePeriod + 5.0
    let grandchildExited: Bool
    if let grandchildPID, grandchildPID > 0 {
      grandchildExited = await wait(exitTimeout) { !processExists(grandchildPID) }
    } else {
      grandchildExited = false
    }
    check(childStarted && grandchildExited, "cancel terminates grandchild worker process group")
    if let grandchildPID, processExists(grandchildPID) {
      _ = kill(grandchildPID, SIGKILL)
    }

    // 12. VoiceSession-level tests (macOS where AVFoundation exists).
    #if canImport(AVFoundation)
      let session = VoiceSession(transcriber: transcriber)
      session.selectedModelID = "whisper-small-q5_1"
      let silentFinal = Flag()
      session.testFile(silentURL) { _, _ in silentFinal.value = true }
      check(!session.isRecording, "silent testFile does not start live microphone")
      let silentExpected = SpeechError.noSpeech.errorDescription ?? ""
      let silentDone = await wait(10) { !session.isActive && session.message == silentExpected }
      check(silentDone && !silentFinal.value, "silent 16 kHz WAV emits error and no callback")

      let uncertainFinal = Flag()
      let uncertainHook = Flag()
      let uncertainSession = VoiceSession(
        transcriber: StubTranscriber { _, modelID, lang, _ in
          SpeechTranscript(
            text: "send email", modelID: modelID, requestedLanguage: lang, detectedLanguage: nil,
            workerElapsedMs: 1, totalElapsedMs: 1, isUncertain: true,
            uncertaintyReasons: ["unconfirmed language"]
          )
        }
      )
      uncertainSession.onUncertain = { _, _ in uncertainHook.value = true }
      uncertainSession.testFile(minWAV) { _, _ in uncertainFinal.value = true }
      let uncDone = await wait(5) { !uncertainSession.isActive }
      check(uncDone && uncertainHook.value && !uncertainFinal.value, "uncertain transcript routes to onUncertain")
    #endif

    // 13. LocalSpeechService: removal, duplicate-download avoidance, search, missing-runtime guard.
    if let snap {
      let manager = MockModelManager(snapshot: snap)
      let serviceDefaults = UserDefaults(suiteName: suiteName)!
      let service = LocalSpeechService(
        runtimePaths: paths, dataDirectory: dataDir, userDefaults: serviceDefaults,
        transcriber: transcriber, modelManager: manager, requireSandbox: false, knownCacheRoots: []
      )
      await service.refresh()
      check(service.isReady && service.selectedModelID == "whisper-small-q5_1", "service selects installed default")
      await service.removeModel("whisper-small-q5_1")
      check(!service.isReady, "service becomes not ready after active model removed")

      // Service with standalone whisper-cli + existing cache avoids duplicate download of whisper-small-q5_1.
      let dedupSuite = "windwake.speech.dedup.\(UUID().uuidString)"
      let dedupDefaults = UserDefaults(suiteName: dedupSuite)!
      defer { dedupDefaults.removePersistentDomain(forName: dedupSuite) }
      let dedupManager = MockModelManager(
        snapshot: SpeechCatalogSnapshot(
          catalogModels: [
            SpeechModelDescriptor(
              id: "whisper-small-q5_1", displayName: "Whisper Small", modelVersion: "whisper-small-q5_1",
              source: .curated, languages: ["en", "hi"],
              downloadSizeBytes: UInt64(whisperPayload.count),
              requiredStorageBytes: UInt64(whisperPayload.count),
              licenseName: "MIT", licenseURL: nil, sourceURL: nil, statusNote: nil,
              isDefault: true, isInstalled: false, installedAtUnix: nil, verifiedAtUnix: nil,
              totalSizeBytes: nil, fileSHA256: whisperSHA, isCompatible: true, isVerified: false
            )
          ],
          installedModels: [],
          dataRoot: dataDir.path(percentEncoded: false)
        )
      )
      let dedupService = LocalSpeechService(
        runtimePaths: soloPaths, dataDirectory: dataDir, userDefaults: dedupDefaults,
        modelManager: dedupManager, requireSandbox: false,
        knownCacheRoots: [
          SpeechCacheRoot(url: hewnModels, origin: .knownCache(label: "Afterquill cache"), folderAuthorizationID: nil),
          SpeechCacheRoot(url: formatsDir, origin: .knownCache(label: "Formats"), folderAuthorizationID: nil),
        ],
        minDiscoveredModelBytes: 1024
      )
      await dedupService.refresh()
      check(
        dedupService.isReady && dedupService.selectedModelID == "whisper-small-q5_1",
        "service reuses verified existing Whisper model without needing hewn"
      )
      check(
        !dedupService.canDownloadModel("whisper-small-q5_1"),
        "canDownloadModel returns false when matching verified model already exists locally"
      )
      await dedupService.installModel("whisper-small-q5_1")
      check(dedupManager.installRequests.isEmpty, "installModel skips duplicate download for reused model")

      let parakeetHits = dedupService.searchModels(query: "parakeet onnx")
      check(!parakeetHits.isEmpty && parakeetHits.allSatisfy { $0.engine == .parakeet }, "searchModels matches 'parakeet onnx'")

      if let missingPKModel = dedupService.runtimeMissingModels.first(where: { $0.engine == .parakeet }) {
        check(!dedupService.selectModel(missingPKModel.id), "selectModel refuses Parakeet model when runtime is missing")
        check((dedupService.lastError ?? "").contains("not") || (dedupService.lastError ?? "").contains("bundled"), "missing runtime selection sets clear error")
      } else {
        check(false, "runtimeMissingModels exposes Parakeet models lacking bundled runtime")
      }
      await dedupService.removeModel("whisper-small-q5_1")
      check(
        FileManager.default.fileExists(atPath: hewnBlobs.appendingPathComponent(whisperSHA).path(percentEncoded: false)),
        "removeModel never deletes files inside external caches"
      )
    } else {
      check(false, "snapshot available for service test")
    }

    if failures > 0 {
      print("\(failures) Windwake speech check(s) failed")
      exit(1)
    }
    print("All Windwake speech checks passed")
  }
}
