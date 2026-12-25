@preconcurrency import AVFoundation
import OpenfallCore

/// Microphone to phrases. Audio stays in memory until a phrase ends; the phrase is written to a
/// private temporary file for the local transcriber and deleted right after.
@MainActor @Observable final class MicListener {
  private(set) var isOn = false
  private(set) var isSpeaking = false
  private(set) var level: Float = 0
  private(set) var isTranscribing = false

  @ObservationIgnored var useParakeet = true
  @ObservationIgnored var onText: ((String) -> Void)?
  @ObservationIgnored var onProblem: ((String) -> Void)?
  /// Something was heard, but no words.
  @ObservationIgnored var onNothing: (() -> Void)?
  /// Off while only waiting for the name, where each phrase stands alone.
  @ObservationIgnored var joinsPhrases = false
  /// The quiet that ends a phrase. Short when later words are added anyway, longer when each phrase
  /// is acted on as it is.
  @ObservationIgnored var pause = 0.8 { didSet { segmenter.pause = pause } }
  @ObservationIgnored private var kept: [Float] = []
  @ObservationIgnored private var waiting: [Float] = []
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var engine: AVAudioEngine?
  @ObservationIgnored private var pump: Task<Void, Never>?
  @ObservationIgnored private var segmenter = SpeechSegmenter()
  @ObservationIgnored private var session = 0
  @ObservationIgnored private var changes: (any NSObjectProtocol)?

  func start() {
    guard !isOn else { return }
    isOn = true
    session += 1
    let id = session
    segmenter = SpeechSegmenter(pause: pause)
    Task {
      let granted = await AVCaptureDevice.requestAccess(for: .audio)
      guard session == id, isOn else { return }
      guard granted else {
        stop()
        onProblem?("Allow the microphone for Openfall in System Settings → Privacy & Security.")
        return
      }
      do { try open(id) } catch {
        stop()
        onProblem?("The microphone could not be started.")
      }
    }
  }

  func stop() {
    session += 1
    isOn = false
    isSpeaking = false
    isTranscribing = false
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
    let events = segmenter.process(samples)
    // Many times a second: setting a value draws whatever shows it, so only real changes are set.
    if abs(segmenter.level - level) > 0.02 { level = segmenter.level }
    if segmenter.isSpeaking != isSpeaking { isSpeaking = segmenter.isSpeaking }
    for event in events {
      if case .ended(let phrase) = event { transcribe(phrase) }
    }
  }

  /// Forgets what was said, so that the next phrase begins a new request.
  func forget() {
    kept = []
    waiting = []
    generation += 1
  }

  /// Phrases build on each other until `forget`: after a pause the whole request is transcribed
  /// again from its start, which is more reliable than joining the words of short pieces.
  private func transcribe(_ phrase: [Float]) {
    waiting += phrase
    guard !isTranscribing else { return }
    isTranscribing = true
    let id = session
    Task {
      while session == id, !waiting.isEmpty {
        let turn = generation
        let audio = Array((kept + waiting).suffix(SpeechSegmenter.sampleRate * 60))
        waiting = []
        let (text, problem) = await Self.text(of: audio, parakeet: useParakeet)
        guard session == id else { return }
        guard turn == generation else { continue }
        if let text {
          kept = audio
          // More was said meanwhile: only the whole of it counts.
          if waiting.isEmpty || !joinsPhrases { onText?(text) }
          // The name may just have opened the bar; then this phrase is the start of a request.
          if !joinsPhrases { kept = [] }
        } else if let problem {
          onProblem?(problem)
        } else {
          onNothing?()
        }
      }
      if session == id { isTranscribing = false }
    }
  }

  private static func text(of audio: [Float], parakeet: Bool) async -> (String?, String?) {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("OpenfallVoice-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      let file = folder.appendingPathComponent("phrase.wav")
      try SpeechSegmenter.wav(audio).write(to: file, options: [.withoutOverwriting])
      let text = try await HexTranscriber.transcribe(file, useParakeet: parakeet)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return (text.isEmpty ? nil : text, nil)
    } catch HexTranscriberError.noSpeech {
      return (nil, nil)
    } catch { return (nil, error.localizedDescription) }
  }
}
