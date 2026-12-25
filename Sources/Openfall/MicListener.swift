@preconcurrency import AVFoundation
import Foundation
import OpenfallCore

/// Microphone to phrases. Audio stays in memory until a phrase ends; the phrase is written to a
/// private (0700 dir / 0600 file) temporary WAV for the local Afterquill transcriber and deleted
/// on every exit path.
///
/// Partial transcripts are display-only (`onPartial`); only settled phrases reach
/// `onTranscript` / `onText`. Input is ignored while `VoiceFeedbackGuard` reports a spoken
/// response so Windwake never transcribes its own voice.
@MainActor @Observable final class MicListener {
  private(set) var isOn = false
  private(set) var isSpeaking = false
  private(set) var level: Float = 0
  private(set) var isTranscribing = false
  /// Latest provisional transcript for display. Never executed as a command.
  private(set) var partialText = ""

  /// Optional explicit model override; when nil, uses `speech.selectedModelID`.
  @ObservationIgnored var selectedModelID: String?
  @ObservationIgnored var language = "auto"
  @ObservationIgnored var onText: ((String) -> Void)?
  @ObservationIgnored var onTranscript: ((SpeechTranscript) -> Void)?
  /// Provisional text while someone is still speaking. Display only; never run this text.
  @ObservationIgnored var onPartial: ((String) -> Void)?
  @ObservationIgnored var onProblem: ((String) -> Void)?
  /// Something was heard, but no words.
  @ObservationIgnored var onNothing: (() -> Void)?
  /// Off while only waiting for the name, where each phrase stands alone.
  @ObservationIgnored var joinsPhrases = false
  /// The quiet that ends a phrase. Short when later words are added anyway, longer when each phrase
  /// is acted on as it is.
  @ObservationIgnored var pause = 0.8 { didSet { segmenter.pause = pause } }
  /// Partial transcription toggle/policy. Service battery/noise policy can also gate partials.
  @ObservationIgnored var partialsEnabled = true
  @ObservationIgnored var partialPolicy = PartialTranscriptionPolicy()
  /// nil uses `speech.performance.sensitivity` / `.boostsQuietSpeech`.
  @ObservationIgnored var sensitivity: SpeechSensitivity? { didSet { applySegmenterSettings() } }
  @ObservationIgnored var boostsQuietSpeech: Bool? { didSet { applySegmenterSettings() } }
  /// Off by default so wake-phrase prefixes are stripped by the caller before Hinglish command
  /// normalization; enable only for callers that normalize after wake/summon handling.
  @ObservationIgnored var normalizesHinglishCommands = false

  @ObservationIgnored private let speech: LocalSpeechService
  @ObservationIgnored private let injectedTranscriber: (any SpeechTranscribing)?
  @ObservationIgnored private var kept: [Float] = []
  @ObservationIgnored private var waiting: [Float] = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
  @ObservationIgnored private var transcriptionToken = UUID()
  @ObservationIgnored private var partialTask: Task<Void, Never>?
  @ObservationIgnored private var awaitablePartial: Task<Void, Never>?
  @ObservationIgnored private var partialToken = UUID()
  @ObservationIgnored private var speechStartedAt: Date?
  @ObservationIgnored private var lastPartialAt: Date?
  @ObservationIgnored private var inputSuppressed = false
  @ObservationIgnored private var engine: AVAudioEngine?
  @ObservationIgnored private var pump: Task<Void, Never>?
  @ObservationIgnored private var segmenter = SpeechSegmenter()
  @ObservationIgnored private var session = 0
  @ObservationIgnored private var changes: (any NSObjectProtocol)?

  init(
    speech: LocalSpeechService? = nil,
    transcriber: (any SpeechTranscribing)? = nil
  ) {
    self.speech = speech ?? .shared
    self.injectedTranscriber = transcriber
  }

  private var noiseProfile: SpeechNoiseProfile {
    let selected = sensitivity ?? speech.performance.sensitivity
    return SpeechNoiseProfile(rawValue: selected.rawValue) ?? .balanced
  }

  private var quietSpeechBoost: Bool {
    boostsQuietSpeech ?? speech.performance.boostsQuietSpeech
  }

  private func applySegmenterSettings() {
    segmenter.profile = noiseProfile
    segmenter.boostsQuietSpeech = quietSpeechBoost
  }

  /// Re-reads sensitivity / quiet-speech settings from `LocalSpeechService` while listening.
  func refreshPerformanceSettings() {
    applySegmenterSettings()
  }

  private func resetSegmenter() {
    segmenter = SpeechSegmenter(
      pause: pause, profile: noiseProfile, boostsQuietSpeech: quietSpeechBoost)
  }

  /// Explicit user activation (or opt-in wake listening). Never invoked by view appearance.
  func start() {
    guard !isOn else { return }
    isOn = true
    session += 1
    let id = session
    speech.refreshPowerState()
    resetSegmenter()
    inputSuppressed = false
    partialText = ""
    Task {
      let granted = await AVCaptureDevice.requestAccess(for: .audio)
      guard session == id, isOn else { return }
      guard granted else {
        stop()
        onProblem?("Allow the microphone for Windwake in System Settings → Privacy & Security.")
        return
      }
      do { try open(id) } catch {
        stop()
        onProblem?("The microphone could not be started.")
      }
      _ = await speech.warmUpIfAppropriate()
    }
  }

  func stop() {
    session += 1
    isOn = false
    isSpeaking = false
    level = 0
    partialText = ""
    inputSuppressed = false
    forget()
    close()
  }

  private func close() {
    if let changes { NotificationCenter.default.removeObserver(changes) }
    changes = nil
    pump?.cancel()
    pump = nil
    engine?.inputNode.removeTap(onBus: 0)
    engine?.stop()
    engine = nil
  }

  private func open(_ id: Int) throws {
    let engine = AVAudioEngine()
    // Honor the user's microphone picker when one is selected; fall back to the system default.
    _ = MicrophoneCatalog.shared.apply(to: engine)
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0,
      let stream = Self.tap(engine.inputNode, format)
    else { throw Problem("No microphone") }
    engine.prepare()
    try engine.start()
    self.engine = engine
    pump = Task { [weak self] in
      for await samples in stream {
        guard let self, self.session == id else { return }
        self.receive(samples)
      }
    }
    // Headphones came or went: the engine stops by itself, so start on the new input.
    changes = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.session == id, self.isOn else { return }
        self.close()
        do { try self.open(id) } catch {
          self.stop()
          self.onProblem?("The microphone is no longer available.")
        }
      }
    }
  }

  /// Runs on the audio thread, so it must not touch the main actor.
  nonisolated private static func tap(_ node: AVAudioInputNode, _ format: AVAudioFormat)
    -> AsyncStream<[Float]>?
  {
    guard
      let mono = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechSegmenter.sampleRate),
        channels: 1, interleaved: false),
      let converter = AVAudioConverter(from: format, to: mono)
    else { return nil }
    let (stream, continuation) = AsyncStream<[Float]>.makeStream(
      bufferingPolicy: .bufferingNewest(200))
    let box = Converter(converter: converter, output: mono)
    node.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
      let samples = box.convert(buffer)
      if !samples.isEmpty { continuation.yield(samples) }
    }
    return stream
  }

  private final class Converter: @unchecked Sendable {
    let converter: AVAudioConverter
    let output: AVAudioFormat
    init(converter: AVAudioConverter, output: AVAudioFormat) {
      self.converter = converter
      self.output = output
    }
    func convert(_ buffer: AVAudioPCMBuffer) -> [Float] {
      let ratio = output.sampleRate / buffer.format.sampleRate
      let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
      guard let result = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
        return []
      }
      nonisolated(unsafe) var isUsed = false
      nonisolated(unsafe) let input = buffer
      var error: NSError?
      converter.convert(to: result, error: &error) { _, status in
        if isUsed {
          status.pointee = .noDataNow
          return nil
        }
        isUsed = true
        status.pointee = .haveData
        return input
      }
      guard error == nil, let data = result.floatChannelData else { return [] }
      return Array(UnsafeBufferPointer(start: data[0], count: Int(result.frameLength)))
    }
  }

  func receive(_ samples: [Float]) {
    // Never listen to ourselves: ignore input while Windwake speaks and during the echo tail.
    if VoiceFeedbackGuard.shared.suppressMicrophone() {
      if !inputSuppressed || segmenter.isSpeaking || isSpeaking {
        inputSuppressed = true
        resetInFlightForFeedback()
      }
      return
    }
    if inputSuppressed {
      inputSuppressed = false
      resetSegmenter()
    }
    let events = segmenter.process(samples)
    // Many times a second: setting a value draws whatever shows it, so only real changes are set.
    if abs(segmenter.level - level) > 0.02 { level = segmenter.level }
    if segmenter.isSpeaking != isSpeaking { isSpeaking = segmenter.isSpeaking }
    for event in events {
      switch event {
      case .started:
        speechStartedAt = Date()
        lastPartialAt = nil
        partialToken = UUID()
        partialText = ""
        onPartial?("")
      case .ended(let phrase):
        cancelPartialForFinal()
        speechStartedAt = nil
        lastPartialAt = nil
        partialText = ""
        transcribe(phrase)
      case .dropped:
        cancelPartialForFinal()
        speechStartedAt = nil
        lastPartialAt = nil
        partialText = ""
      }
    }
    maybeStartPartial()
  }

  private func resetInFlightForFeedback() {
    cancelPartialForFinal()
    speechStartedAt = nil
    lastPartialAt = nil
    partialText = ""
    isSpeaking = false
    level = 0
    resetSegmenter()
  }

  private func cancelPartialForFinal() {
    partialToken = UUID()
    if let task = partialTask {
      task.cancel()
      awaitablePartial = task
      partialTask = nil
    }
  }

  /// Forgets what was said, cancels any in-flight transcription worker, and starts a fresh turn.
  func forget() {
    kept = []
    waiting = []
    generation += 1
    transcriptionToken = UUID()
    transcriptionTask?.cancel()
    transcriptionTask = nil
    cancelPartialForFinal()
    partialToken = UUID()
    awaitablePartial = nil
    speechStartedAt = nil
    lastPartialAt = nil
    partialText = ""
    isTranscribing = false
  }

  /// Starts a provisional transcription while someone is still speaking. Provisional text is
  /// display-only and never reaches `onText` or `onTranscript`.
  private func maybeStartPartial() {
    guard partialsEnabled, speech.allowsPartialTranscription, !isTranscribing,
      partialTask == nil, segmenter.isSpeaking, let startedAt = speechStartedAt
    else { return }
    let policy = partialPolicy
    let speechDuration = Date().timeIntervalSince(startedAt)
    let sinceLast = lastPartialAt.map { Date().timeIntervalSince($0) }
    guard
      policy.shouldTranscribe(
        speechDuration: speechDuration,
        sinceLastPartial: sinceLast,
        isFinalizing: isTranscribing,
        isSuppressed: VoiceFeedbackGuard.shared.suppressMicrophone()
      )
    else { return }
    let inProgress = segmenter.inProgressSamples
    guard !inProgress.isEmpty,
      let audio = policy.window(from: kept + inProgress), !audio.isEmpty
    else { return }
    let token = partialToken
    let id = session
    lastPartialAt = Date()
    let task = Task { [weak self] in
      guard let self else { return }
      let outcome = await self.runTranscription(of: audio, isProvisional: true)
      guard self.session == id, self.partialToken == token, !Task.isCancelled else { return }
      self.partialTask = nil
      switch outcome {
      case .success(let transcript):
        let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, self.session == id {
          self.partialText = text
          self.onPartial?(text)
        }
      case .noSpeech, .cancelled, .failure:
        break
      }
    }
    partialTask = task
  }

  /// Phrases build on each other until `forget`: after a pause the whole request is transcribed
  /// again from its start, which is more reliable than joining the words of short pieces.
  private func transcribe(_ phrase: [Float]) {
    waiting += phrase
    guard !isTranscribing else { return }
    isTranscribing = true
    let id = session
    let token = UUID()
    transcriptionToken = token
    let task = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.session == id, self.transcriptionToken == token {
          self.transcriptionTask = nil
          self.isTranscribing = false
        }
      }
      // Settle any cancelled provisional worker before starting the final Afterquill run.
      if let pending = self.awaitablePartial {
        self.awaitablePartial = nil
        await pending.value
      }
      while self.session == id, self.transcriptionToken == token, !Task.isCancelled,
        !self.waiting.isEmpty
      {
        let turn = self.generation
        let audio = Array((self.kept + self.waiting).suffix(SpeechSegmenter.sampleRate * 60))
        self.waiting = []
        let outcome = await self.runTranscription(of: audio, isProvisional: false)
        guard self.session == id, self.transcriptionToken == token, !Task.isCancelled else {
          return
        }
        guard turn == self.generation else { continue }
        switch outcome {
        case .success(let transcript):
          let text = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !text.isEmpty else {
            self.onNothing?()
            continue
          }
          let corrected = self.speech.applyPersonalDictionary(to: text).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
          guard !corrected.isEmpty else {
            self.onNothing?()
            continue
          }
          let updated = SpeechTranscript(
            text: corrected,
            modelID: transcript.modelID,
            requestedLanguage: transcript.requestedLanguage,
            detectedLanguage: transcript.detectedLanguage,
            workerElapsedMs: transcript.workerElapsedMs,
            totalElapsedMs: transcript.totalElapsedMs,
            isUncertain: transcript.isUncertain,
            uncertaintyReasons: transcript.uncertaintyReasons
          )
          self.kept = audio
          self.onTranscript?(updated)
          let command =
            self.normalizesHinglishCommands ? Hinglish.normalizeCommand(corrected) : corrected
          // More was said meanwhile: only the whole of it counts.
          if self.waiting.isEmpty || !self.joinsPhrases { self.onText?(command) }
          // The name may just have opened the bar; then this phrase is the start of a request.
          if !self.joinsPhrases { self.kept = [] }
        case .noSpeech, .cancelled:
          if case .noSpeech = outcome { self.onNothing?() }
        case .failure(let message):
          self.onProblem?(message)
        }
      }
    }
    transcriptionTask = task
  }

  private enum PhraseOutcome: Sendable {
    case success(SpeechTranscript)
    case noSpeech
    case cancelled
    case failure(String)
  }

  private func runTranscription(of audio: [Float], isProvisional: Bool = false) async -> PhraseOutcome {
    let folder: URL
    let file: URL
    do {
      folder = try SpeechTempFiles.createPrivateDirectory(prefix: "WindwakeVoice")
      let wavData = SpeechSegmenter.wav(audio)
      file = try SpeechTempFiles.writePrivateWAV(wavData, in: folder, name: "phrase.wav")
      try SpeechWAVValidator.validateFile(at: file)
    } catch {
      return .failure(error.localizedDescription)
    }
    defer { SpeechTempFiles.removeIfPresent(folder) }

    do {
      let transcript: SpeechTranscript
      if let injectedTranscriber {
        let modelID = selectedModelID ?? speech.selectedModelID ?? LocalSpeechService.defaultModelID
        let code = SpeechLanguageOption.whisperCode(for: language)
        transcript = try await injectedTranscriber.transcribe(
          wavURL: file,
          modelID: modelID,
          language: code,
          timeout: .seconds(isProvisional ? 12 : 180)
        )
      } else {
        transcript = try await speech.transcribe(
          file,
          language: language,
          modelID: selectedModelID,
          isProvisional: isProvisional
        )
      }
      if Task.isCancelled { return .cancelled }
      return .success(transcript)
    } catch is CancellationError {
      return .cancelled
    } catch SpeechError.cancelled {
      return .cancelled
    } catch SpeechError.noSpeech {
      return .noSpeech
    } catch {
      return .failure(error.localizedDescription)
    }
  }
}
