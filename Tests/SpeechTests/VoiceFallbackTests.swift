#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Foundation

final class FallbackMockModelManager: SpeechModelManaging, @unchecked Sendable {
  private let snapshot: SpeechCatalogSnapshot
  init(snapshot: SpeechCatalogSnapshot) { self.snapshot = snapshot }
  func listModels() async throws -> SpeechCatalogSnapshot { snapshot }
  func installModel(id: String, onProgress: @escaping @Sendable (String) -> Void) async throws {}
  func importModel(from fileURL: URL, displayName: String?) async throws {}
  func verifyModel(id: String) async throws -> String { "Verified \(id)" }
  func removeModel(id: String) async throws {}
}

final class ScriptedTranscriber: SpeechTranscribing, @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [String] = []
  private let behavior: @Sendable (String) throws -> SpeechTranscript

  init(_ behavior: @escaping @Sendable (String) throws -> SpeechTranscript) {
    self.behavior = behavior
  }

  var calls: [String] { lock.withLock { recorded } }

  func transcribe(
    wavURL: URL, modelID: String, language: String, timeout: Duration
  ) async throws -> SpeechTranscript {
    lock.withLock { recorded.append(modelID) }
    return try behavior(modelID)
  }
}

@MainActor
@main
struct VoiceFallbackTests {
  static var failures = 0

  static func check(_ ok: Bool, _ label: String, _ detail: String = "") {
    if ok {
      print("PASS \(label)")
    } else {
      let suffix = detail.isEmpty ? "" : " (\(detail))"
      print("FAIL \(label)\(suffix)")
      failures += 1
    }
  }

  static func makeWAV(samples: Int = 3_200) -> Data {
    let dataBytes = UInt32(samples * 2)
    var payload = Data()
    func add<T: FixedWidthInteger>(_ v: T, to out: inout Data) {
      withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
    }
    payload.append(contentsOf: "WAVE".utf8)
    payload.append(contentsOf: "fmt ".utf8)
    add(UInt32(16), to: &payload)
    add(UInt16(1), to: &payload)
    add(UInt16(1), to: &payload)
    add(UInt32(16_000), to: &payload)
    add(UInt32(32_000), to: &payload)
    add(UInt16(2), to: &payload)
    add(UInt16(16), to: &payload)
    payload.append(contentsOf: "data".utf8)
    add(dataBytes, to: &payload)
    payload.append(Data(count: Int(dataBytes)))
    var riff = Data()
    riff.append(contentsOf: "RIFF".utf8)
    add(UInt32(payload.count), to: &riff)
    riff.append(payload)
    return riff
  }

  static func descriptor(
    id: String,
    engine: SpeechEngineKind,
    runtime: SpeechRuntimeKind,
    format: SpeechModelFormat,
    isDefault: Bool = false
  ) -> SpeechModelDescriptor {
    SpeechModelDescriptor(
      id: id,
      displayName: id,
      modelVersion: id,
      source: .curated,
      languages: ["en"],
      downloadSizeBytes: 1024,
      requiredStorageBytes: 1024,
      licenseName: "Test",
      licenseURL: nil,
      sourceURL: nil,
      statusNote: nil,
      isDefault: isDefault,
      isInstalled: true,
      installedAtUnix: nil,
      verifiedAtUnix: nil,
      totalSizeBytes: 1024,
      fileSHA256: nil,
      isCompatible: true,
      isVerified: true,
      engine: engine,
      formatLabel: format.label,
      runtimeName: runtime.binaryName,
      runtimeAvailable: true,
      localPath: nil,
      cacheLabel: nil,
      reusesExistingModel: false,
      unavailableReason: nil,
      matchedCuratedID: nil
    )
  }

  struct Fixture {
    let root: URL
    let dataDir: URL
    let runtimePaths: SpeechRuntimePaths
    let wavURL: URL
    let defaultsSuite: String
  }

  static func makeFixture() throws -> Fixture {
    let root = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("WindwakeVoiceFallback-\(UUID().uuidString)", isDirectory: true)
    let speechDir = root.appendingPathComponent("speech", isDirectory: true)
    let dataDir = root.appendingPathComponent("data", isDirectory: true)
    try FileManager.default.createDirectory(
      at: speechDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755]
    )
    try FileManager.default.createDirectory(
      at: dataDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
    )
    let worker = speechDir.appendingPathComponent(SpeechRuntimePaths.workerBinaryName)
    try Data("#!/bin/sh\nexit 0\n".utf8).write(to: worker)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worker.path)
    let wavURL = root.appendingPathComponent("fixture.wav")
    try makeWAV().write(to: wavURL)
    let suite = "windwake.voice.fallback.\(UUID().uuidString)"
    return Fixture(
      root: root,
      dataDir: dataDir,
      runtimePaths: SpeechRuntimePaths.resolve(in: speechDir),
      wavURL: wavURL,
      defaultsSuite: suite
    )
  }

  static func makeService(
    fixture: Fixture,
    models: [SpeechModelDescriptor],
    transcriber: ScriptedTranscriber
  ) async -> LocalSpeechService {
    let defaults = UserDefaults(suiteName: fixture.defaultsSuite)!
    defaults.removePersistentDomain(forName: fixture.defaultsSuite)
    let snapshot = SpeechCatalogSnapshot(
      catalogModels: models,
      installedModels: models,
      dataRoot: fixture.dataDir.path(percentEncoded: false)
    )
    let service = LocalSpeechService(
      runtimePaths: fixture.runtimePaths,
      dataDirectory: fixture.dataDir,
      userDefaults: defaults,
      transcriber: transcriber,
      modelManager: FallbackMockModelManager(snapshot: snapshot),
      requireSandbox: false,
      knownCacheRoots: []
    )
    await service.refresh()
    return service
  }

  static func cleanup(_ fixture: Fixture) {
    try? FileManager.default.removeItem(at: fixture.root)
    UserDefaults(suiteName: fixture.defaultsSuite)?.removePersistentDomain(forName: fixture.defaultsSuite)
  }

  static func main() async {
    testFallbackPolicies()
    await testWhisperToParakeetFallback()
    await testParakeetToWhisperFallback()
    await testPartialUsesSameFallback()
    await testNoFallbackOnNonFallbackErrors()
    await testNoFallbackCandidate()

    if failures > 0 {
      print("\(failures) voice fallback check(s) failed")
      exit(1)
    }
    print("All voice fallback checks passed")
  }

  static func testFallbackPolicies() {
    let fallbackErrors: [SpeechError] = [
      .runtimeUnavailable("missing"),
      .modelUnavailable("model"),
      .workerUnavailable,
      .helperUnavailable,
      .failed("worker failed"),
      .invalidResponse,
      .timedOut,
      .launchFailed,
      .outputLimitExceeded,
    ]
    for error in fallbackErrors {
      check(SpeechFallbackPolicy.shouldFallback(after: error), "fallback allowed for \(error)")
    }
    let terminalErrors: [SpeechError] = [
      .sandboxUnavailable,
      .busy,
      .noSpeech,
      .cancelled,
      .recordingTooLong,
      .unreadableRecording,
      .unsupportedRecordingFormat("bad"),
      .downloadFailed("bad"),
      .downloadNotAllowed,
      .modelAlreadyAvailable("dup"),
      .invalidModel("bad"),
    ]
    for error in terminalErrors {
      check(!SpeechFallbackPolicy.shouldFallback(after: error), "fallback refused for \(error)")
    }
    check(!SpeechFallbackPolicy.shouldFallback(after: CancellationError()), "fallback refused for cancellation")
  }

  static func testWhisperToParakeetFallback() async {
    guard let fixture = try? makeFixture() else {
      check(false, "fixture created")
      return
    }
    defer { cleanup(fixture) }
    let models = [
      descriptor(
        id: LocalSpeechService.defaultModelID, engine: .whisper, runtime: .whisperCLI,
        format: .whisperGGMLBin, isDefault: true),
      descriptor(
        id: "parakeet-gguf-test", engine: .parakeet, runtime: .parakeetGGUF, format: .parakeetGGUF),
    ]
    let transcriber = ScriptedTranscriber { modelID in
      if modelID == LocalSpeechService.defaultModelID {
        throw SpeechError.runtimeUnavailable("whisper runtime failed")
      }
      return SpeechTranscript(
        text: "Open Notes", modelID: modelID, requestedLanguage: "auto", detectedLanguage: "en",
        workerElapsedMs: 4, totalElapsedMs: 9, isUncertain: false, uncertaintyReasons: []
      )
    }
    let service = await makeService(fixture: fixture, models: models, transcriber: transcriber)
    do {
      let transcript = try await service.transcribe(fixture.wavURL)
      check(transcript.text == "Open Notes", "whisper→parakeet transcript text")
      check(transcript.modelID == "parakeet-gguf-test", "fallback reports actual Parakeet model ID")
      check(transcript.usedFallback, "fallback transcript flagged usedFallback")
      check(
        transcript.fallbackFromModelID == LocalSpeechService.defaultModelID,
        "fallback records failed preferred model ID"
      )
      check(
        transcriber.calls == [LocalSpeechService.defaultModelID, "parakeet-gguf-test"],
        "whisper→parakeet attempts selected model then alternate engine",
        "\(transcriber.calls)"
      )
      check(!service.isTranscribing, "service isTranscribing cleared after fallback")
    } catch {
      check(false, "whisper→parakeet fallback succeeded", "\(error)")
    }
  }

  static func testParakeetToWhisperFallback() async {
    guard let fixture = try? makeFixture() else {
      check(false, "fixture created")
      return
    }
    defer { cleanup(fixture) }
    let models = [
      descriptor(
        id: LocalSpeechService.defaultModelID, engine: .whisper, runtime: .whisperCLI,
        format: .whisperGGMLBin, isDefault: true),
      descriptor(
        id: "parakeet-gguf-test", engine: .parakeet, runtime: .parakeetGGUF, format: .parakeetGGUF),
    ]
    let transcriber = ScriptedTranscriber { modelID in
      if modelID == "parakeet-gguf-test" {
        throw SpeechError.failed("parakeet failed")
      }
      return SpeechTranscript(
        text: "Open Safari", modelID: modelID, requestedLanguage: "auto", detectedLanguage: "en",
        workerElapsedMs: 4, totalElapsedMs: 9, isUncertain: false, uncertaintyReasons: []
      )
    }
    let service = await makeService(fixture: fixture, models: models, transcriber: transcriber)
    check(service.selectModel("parakeet-gguf-test"), "select Parakeet model for reverse fallback")
    do {
      let transcript = try await service.transcribe(fixture.wavURL)
      check(transcript.text == "Open Safari", "parakeet→whisper transcript text")
      check(transcript.modelID == LocalSpeechService.defaultModelID, "fallback reports Whisper model ID")
      check(transcript.usedFallback, "reverse fallback flagged")
      check(transcript.fallbackFromModelID == "parakeet-gguf-test", "reverse fallback source recorded")
      check(
        transcriber.calls == ["parakeet-gguf-test", LocalSpeechService.defaultModelID],
        "parakeet→whisper attempts selected model then Whisper",
        "\(transcriber.calls)"
      )
    } catch {
      check(false, "parakeet→whisper fallback succeeded", "\(error)")
    }
  }

  static func testPartialUsesSameFallback() async {
    guard let fixture = try? makeFixture() else {
      check(false, "fixture created")
      return
    }
    defer { cleanup(fixture) }
    let models = [
      descriptor(
        id: LocalSpeechService.defaultModelID, engine: .whisper, runtime: .whisperCLI,
        format: .whisperGGMLBin, isDefault: true),
      descriptor(
        id: "parakeet-gguf-test", engine: .parakeet, runtime: .parakeetGGUF, format: .parakeetGGUF),
    ]
    let transcriber = ScriptedTranscriber { modelID in
      if modelID == LocalSpeechService.defaultModelID {
        throw SpeechError.invalidResponse
      }
      return SpeechTranscript(
        text: "partial draft", modelID: modelID, requestedLanguage: "auto", detectedLanguage: "en",
        workerElapsedMs: 2, totalElapsedMs: 5, isUncertain: false, uncertaintyReasons: []
      )
    }
    let service = await makeService(fixture: fixture, models: models, transcriber: transcriber)
    do {
      let transcript = try await service.transcribePartial(fixture.wavURL, timeout: .seconds(5))
      check(transcript.text == "partial draft", "partial transcription uses fallback")
      check(transcript.usedFallback, "partial fallback flagged")
      check(transcript.modelID == "parakeet-gguf-test", "partial fallback model ID")
      check(!service.isTranscribing, "partial transcription does not toggle final isTranscribing")
      check(
        transcriber.calls == [LocalSpeechService.defaultModelID, "parakeet-gguf-test"],
        "partial fallback attempt order",
        "\(transcriber.calls)"
      )
    } catch {
      check(false, "partial transcription fallback succeeded", "\(error)")
    }
  }

  static func testNoFallbackOnNonFallbackErrors() async {
    guard let fixture = try? makeFixture() else {
      check(false, "fixture created")
      return
    }
    defer { cleanup(fixture) }
    let models = [
      descriptor(
        id: LocalSpeechService.defaultModelID, engine: .whisper, runtime: .whisperCLI,
        format: .whisperGGMLBin, isDefault: true),
      descriptor(
        id: "parakeet-gguf-test", engine: .parakeet, runtime: .parakeetGGUF, format: .parakeetGGUF),
    ]
    let transcriber = ScriptedTranscriber { _ in
      throw SpeechError.noSpeech
    }
    let service = await makeService(fixture: fixture, models: models, transcriber: transcriber)
    do {
      _ = try await service.transcribe(fixture.wavURL)
      check(false, "noSpeech should be thrown")
    } catch SpeechError.noSpeech {
      check(true, "noSpeech error propagates")
    } catch {
      check(false, "noSpeech error propagates", "\(error)")
    }
    check(transcriber.calls.count == 1, "noSpeech does not fan out to fallback models")
  }

  static func testNoFallbackCandidate() async {
    guard let fixture = try? makeFixture() else {
      check(false, "fixture created")
      return
    }
    defer { cleanup(fixture) }
    let models = [
      descriptor(
        id: LocalSpeechService.defaultModelID, engine: .whisper, runtime: .whisperCLI,
        format: .whisperGGMLBin, isDefault: true)
    ]
    let transcriber = ScriptedTranscriber { _ in
      throw SpeechError.failed("only model failed")
    }
    let service = await makeService(fixture: fixture, models: models, transcriber: transcriber)
    do {
      _ = try await service.transcribe(fixture.wavURL)
      check(false, "failure with no alternate should throw")
    } catch SpeechError.failed(let detail) {
      check(detail == "only model failed", "original failure preserved when no fallback exists")
    } catch {
      check(false, "original failure preserved when no fallback exists", "\(error)")
    }
    check(transcriber.calls.count == 1, "single-model failure attempts once")
  }
}
