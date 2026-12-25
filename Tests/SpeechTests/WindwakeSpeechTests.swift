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

    func check(_ ok: Bool, _ label: String) {
      print("\(ok ? "PASS" : "FAIL") \(label)")
      if !ok { failures += 1 }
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

    // 2. JSON parsing & error mapping.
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

    // 3. models list JSON filters to speech models only.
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
              },
              {
                "id": "gemma-4-e2b-it-q4_0",
                "kind": "translate",
                "displayName": "Gemma 4",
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

    // 4. Legacy Hex preference migration.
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

    // 5. Private temp file modes & bundle path validation.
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

    // 6. Mock `hewn` helper executable for real process-group cancellation & env stripping.
    let bundleDir = tmpRoot.appendingPathComponent("speech-bundle", isDirectory: true)
    let dataDir = tmpRoot.appendingPathComponent("speech-data", isDirectory: true)
    try? FileManager.default.createDirectory(
      at: bundleDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755]
    )
    let mockWorker = bundleDir.appendingPathComponent("whisper-cli")
    let mockHelper = bundleDir.appendingPathComponent("hewn")
    let pidFile = tmpRoot.appendingPathComponent("grandchild.pid")
    let silentName = shellQuote(silentURL.lastPathComponent)
    let fixtureName = shellQuote(fixtureURL.lastPathComponent)
    let quotedPIDFile = shellQuote(pidFile.path(percentEncoded: false))

    try? "#!/bin/sh\nexit 0\n".write(to: mockWorker, atomically: true, encoding: .utf8)
    chmod(mockWorker.path(percentEncoded: false), 0o755)

    // Use /bin/sh so the mock helper runs under the stripped PATH even if python3 is only
    // installed outside /usr/bin:/bin, and publish the grandchild PID atomically.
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
    do {
      try mockHelperScript.write(to: mockHelper, atomically: true, encoding: .utf8)
    } catch {
      check(false, "write mock speech helper (\(error))")
    }
    chmod(mockHelper.path(percentEncoded: false), 0o755)

    let paths = SpeechRuntimePaths.resolve(in: bundleDir)
    check(paths.validate(requireSandbox: false) == nil, "valid mock bundle passes runtime path check")

    let symlinkHelperDir = tmpRoot.appendingPathComponent("bad-bundle", isDirectory: true)
    try? FileManager.default.createDirectory(at: symlinkHelperDir, withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(
      at: symlinkHelperDir.appendingPathComponent("hewn"), withDestinationURL: mockHelper
    )
    try? Data("x".utf8).write(to: symlinkHelperDir.appendingPathComponent("whisper-cli"))
    chmod(symlinkHelperDir.appendingPathComponent("whisper-cli").path(percentEncoded: false), 0o755)
    check(
      SpeechRuntimePaths.resolve(in: symlinkHelperDir).validate(requireSandbox: false) != nil,
      "symlinked helper is rejected"
    )

    // Real VoiceSession.testFile against mock `hewn` (silent + cancel + grandchild kill).
    let transcriber = AfterquillTranscriber(
      runtimePaths: paths, dataDirectory: dataDir, requireSandbox: false, busyGate: SpeechBusyGate()
    )
    let session = VoiceSession(transcriber: transcriber)
    session.selectedModelID = "whisper-small-q5_1"

    let silentFinal = Flag()
    session.testFile(silentURL) { _, _ in silentFinal.value = true }
    check(!session.isRecording, "silent testFile does not start live microphone")
    let silentExpected = SpeechError.noSpeech.errorDescription ?? ""
    let silentDone = await wait(10) {
      !session.isActive && session.message == silentExpected
    }
    if !silentDone {
      print("diag: silent fixture (active=\(session.isActive), message=\(session.message))")
    }
    check(silentDone && !silentFinal.value, "silent 16 kHz WAV emits error and no callback")

    let cancelFinal = Flag()
    session.testFile(fixtureURL) { _, _ in cancelFinal.value = true }
    let childStarted = await wait(10) { livePID(inFile: pidFile) != nil }
    let grandchildPID = livePID(inFile: pidFile)
    let cancelStarted = childStarted && grandchildPID != nil && session.isActive
    if !cancelStarted {
      let rawPID = (try? String(contentsOf: pidFile, encoding: .utf8)) ?? "<missing>"
      print(
        "diag: cancel fixture start (active=\(session.isActive), message=\(session.message), pidFile=\(rawPID))"
      )
    }
    check(cancelStarted, "cancel fixture starts live grandchild worker")

    session.cancel()
    let cancelIdle = await wait(5) { !session.isActive && !session.isRecording }
    let exitTimeout = SpeechProcessRunner.defaultGracePeriod + 5.0
    let grandchildExited: Bool
    if let grandchildPID, grandchildPID > 0 {
      grandchildExited = await wait(exitTimeout) { !processExists(grandchildPID) }
    } else {
      grandchildExited = false
    }
    if !(cancelStarted && grandchildExited) {
      let stillAlive = grandchildPID.map { processExists($0) } ?? false
      let rawPID = (try? String(contentsOf: pidFile, encoding: .utf8)) ?? "<missing>"
      print(
        "diag: cancel termination (pid=\(grandchildPID.map { String($0) } ?? "nil"), alive=\(stillAlive), idle=\(cancelIdle), message=\(session.message), pidFile=\(rawPID))"
      )
    }
    check(cancelIdle && !cancelFinal.value, "cancel clears state and suppresses callback")
    check(
      cancelStarted && grandchildExited, "cancel terminates grandchild worker process group")
    if let grandchildPID, processExists(grandchildPID) {
      _ = kill(grandchildPID, SIGKILL)
    }

    // Uncertain transcript routes to onUncertain rather than onFinal.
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

    // LocalSpeechService removal never silently switches active model.
    if let snap {
      let manager = MockModelManager(snapshot: snap)
      let serviceDefaults = UserDefaults(suiteName: suiteName)!
      let service = LocalSpeechService(
        runtimePaths: paths, dataDirectory: dataDir, userDefaults: serviceDefaults,
        transcriber: transcriber, modelManager: manager, requireSandbox: false
      )
      await service.refresh()
      check(service.isReady && service.selectedModelID == "whisper-small-q5_1", "service selects installed default")
      await service.removeModel("whisper-small-q5_1")
      check(!service.isReady, "service becomes not ready after active model removed")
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
