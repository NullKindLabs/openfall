@preconcurrency import AVFoundation
import Foundation
import OpenfallCore

/// Microphone to phrases. Audio stays in memory until a phrase ends; the phrase is written to a
/// private (0700 dir / 0600 file) temporary WAV for the local Afterquill transcriber and deleted
/// on every exit path.
@MainActor @Observable final class MicListener {
  private(set) var isOn = false
  /// True only while `AVAudioEngine` is genuinely running and receiving microphone samples.
  private(set) var isCapturing = false
  /// True while awaiting microphone authorization or starting `AVAudioEngine`.
  private(set) var isStartingAudio = false
  private(set) var isSpeaking = false
  private(set) var level: Float = 0
  private(set) var isTranscribing = false
  private(set) var lastProblem: String?

  /// Optional explicit model override; when nil, uses `speech.selectedModelID`.
  @ObservationIgnored var selectedModelID: String?
  @ObservationIgnored var language = "auto"
  @ObservationIgnored var onText: ((String) -> Void)?
  @ObservationIgnored var onTranscript: ((SpeechTranscript) -> Void)?
  @ObservationIgnored var onProblem: ((String) -> Void)?
  /// Something was heard, but no words.
  @ObservationIgnored var onNothing: (() -> Void)?
  /// Off while only waiting for the name, where each phrase stands alone.
  @ObservationIgnored var joinsPhrases = false
  /// The quiet that ends a phrase. Short when later words are added anyway, longer when each phrase
  /// is acted on as it is.
  @ObservationIgnored var pause = 0.8 { didSet { segmenter.pause = pause } }

  @ObservationIgnored private let speech: LocalSpeechService
  @ObservationIgnored private let injectedTranscriber: (any SpeechTranscribing)?

  /// Narrow read-only speech readiness snapshot so callers never need access to `speech`.
  var speechReadinessSnapshot: SpeechReadinessSnapshot {
    .from(speech.readiness, selectedModelName: speech.selectedModel?.displayName)
  }

  /// Narrow read-only speech refresh flag so callers never need access to `speech`.
  var isSpeechRefreshing: Bool {
    speech.isRefreshing
  }
  @ObservationIgnored private var kept: [Float] = []
  @ObservationIgnored private var waiting: [Float] = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var transcriptionTask: Task<Void, Never>?
  @ObservationIgnored private var transcriptionToken = UUID()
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

  func start() {
    guard !isOn else { return }
    if injectedTranscriber == nil, !speech.isReady {
      let summary = SpeechStatusSummary.from(
        readiness: speechReadinessSnapshot,
        isRefreshing: isSpeechRefreshing,
        micStatus: MicrophonePermissionState.from(AVCaptureDevice.authorizationStatus(for: .audio))
      )
      lastProblem = summary.unavailableMessage
      onProblem?(summary.unavailableMessage)
      return
    }
    lastProblem = nil
    isOn = true
    isStartingAudio = true
    isCapturing = false
    session += 1
    let id = session
    segmenter = SpeechSegmenter(pause: pause)
    Task {
      let granted = await AVCaptureDevice.requestAccess(for: .audio)
      guard session == id, isOn else { return }
      guard granted else {
        let message = "Allow the microphone for Windwake in System Settings → Privacy & Security."
        lastProblem = message
        stop()
        onProblem?(message)
        return
      }
      do { try open(id) } catch {
        let message = "The microphone could not be started."
        lastProblem = message
        stop()
        onProblem?(message)
      }
    }
  }

  func stop() {
    session += 1
    isOn = false
    isStartingAudio = false
    isCapturing = false
    isSpeaking = false
    level = 0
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
    isCapturing = false
    isStartingAudio = false
  }

  private func open(_ id: Int) throws {
    let engine = AVAudioEngine()
    let format = engine.inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0,
      let stream = Self.tap(engine.inputNode, format)
    else { throw Problem("No microphone") }
    engine.prepare()
    try engine.start()
    self.engine = engine
    isStartingAudio = false
    isCapturing = true
    lastProblem = nil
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
        self.isStartingAudio = true
        do { try self.open(id) } catch {
          let message = "The microphone is no longer available."
          self.lastProblem = message
          self.stop()
          self.onProblem?(message)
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
    let events = segmenter.process(samples)
    // Many times a second: setting a value draws whatever shows it, so only real changes are set.
    if abs(segmenter.level - level) > 0.02 { level = segmenter.level }
    if segmenter.isSpeaking != isSpeaking { isSpeaking = segmenter.isSpeaking }
    for event in events {
      if case .ended(let phrase) = event { transcribe(phrase) }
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
    isTranscribing = false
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
      while self.session == id, self.transcriptionToken == token, !Task.isCancelled,
        !self.waiting.isEmpty
      {
        let turn = self.generation
        let audio = Array((self.kept + self.waiting).suffix(SpeechSegmenter.sampleRate * 60))
        self.waiting = []
        let outcome = await self.runTranscription(of: audio)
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
          self.kept = audio
          self.onTranscript?(transcript)
          // More was said meanwhile: only the whole of it counts.
          if self.waiting.isEmpty || !self.joinsPhrases { self.onText?(text) }
          // The name may just have opened the bar; then this phrase is the start of a request.
          if !self.joinsPhrases { self.kept = [] }
        case .noSpeech, .cancelled:
          if case .noSpeech = outcome { self.onNothing?() }
        case .failure(let message):
          let safe = FailureDiagnostics.sanitize(message)
          self.lastProblem = safe
          self.onProblem?(safe)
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

  private func runTranscription(of audio: [Float]) async -> PhraseOutcome {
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
        transcript = try await injectedTranscriber.transcribe(
          wavURL: file,
          modelID: modelID,
          language: language,
          timeout: .seconds(180)
        )
      } else {
        transcript = try await speech.transcribe(
          file,
          language: language,
          modelID: selectedModelID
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
