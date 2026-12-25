import Foundation

// MARK: - Modes & activation

/// How the microphone is held open. Push-to-talk records only while the user holds/toggles down;
/// hands-free keeps listening between phrases and ends automatically on silence.
enum VoiceInputMode: String, CaseIterable, Codable, Equatable, Sendable {
  case pushToTalk
  case handsFree

  var displayName: String {
    switch self {
    case .pushToTalk: "Push to talk"
    case .handsFree: "Hands-free"
    }
  }

  var detail: String {
    switch self {
    case .pushToTalk: "Records only while you hold the key or press Record, then stops on release."
    case .handsFree:
      "Keeps listening while hands-free is on and ends phrases after a pause. Microphone is never opened without your action."
    }
  }
}

enum VoiceInteractionMode: String, CaseIterable, Codable, Equatable, Sendable {
  case command
  case dictation

  var displayName: String {
    switch self {
    case .command: "Commands"
    case .dictation: "Dictation"
    }
  }
}

/// Explicit activation rules. Windwake never starts capture merely because a view appeared,
/// a response was read, or wake listening was previously enabled without fresh user intent.
enum VoiceActivationPolicy {
  static let microphoneRequiresExplicitActivation = true

  static func allowsCapture(
    explicitlyRequested: Bool,
    hasPermission: Bool,
    wakeListeningOptIn: Bool = false,
    isResponseSpeaking: Bool = false
  ) -> Bool {
    guard explicitlyRequested, hasPermission else { return false }
    _ = wakeListeningOptIn
    if isResponseSpeaking { return false }
    return true
  }

  static func shouldIgnoreInputForFeedback(isResponseSpeaking: Bool, inTail: Bool) -> Bool {
    isResponseSpeaking || inTail
  }
}

// MARK: - Noise / quiet speech sensitivity (app-level preference)

enum SpeechSensitivity: String, CaseIterable, Codable, Equatable, Sendable {
  case quiet
  case balanced
  case noisy

  var displayName: String {
    switch self {
    case .quiet: "Quiet speech"
    case .balanced: "Balanced"
    case .noisy: "Noisy room"
    }
  }

  var detail: String {
    switch self {
    case .quiet: "More sensitive for soft voices, distant microphones, and quiet rooms."
    case .balanced: "Default tuning for everyday rooms and headsets."
    case .noisy: "Tolerates louder background noise before deciding a phrase started or ended."
    }
  }
}

// MARK: - Performance / battery policy

struct SpeechPerformanceSettings: Codable, Equatable, Sendable {
  var warmHelperEnabled: Bool
  var partialTranscriptionEnabled: Bool
  var batterySaverEnabled: Bool
  var allowWarmHelperOnBattery: Bool
  var boostsQuietSpeech: Bool
  var sensitivity: SpeechSensitivity
  var idleReleaseSeconds: Double

  static let `default` = SpeechPerformanceSettings(
    warmHelperEnabled: true,
    partialTranscriptionEnabled: true,
    batterySaverEnabled: true,
    allowWarmHelperOnBattery: false,
    boostsQuietSpeech: true,
    sensitivity: .balanced,
    idleReleaseSeconds: 60
  )

  init(
    warmHelperEnabled: Bool = true,
    partialTranscriptionEnabled: Bool = true,
    batterySaverEnabled: Bool = true,
    allowWarmHelperOnBattery: Bool = false,
    boostsQuietSpeech: Bool = true,
    sensitivity: SpeechSensitivity = .balanced,
    idleReleaseSeconds: Double = 60
  ) {
    self.warmHelperEnabled = warmHelperEnabled
    self.partialTranscriptionEnabled = partialTranscriptionEnabled
    self.batterySaverEnabled = batterySaverEnabled
    self.allowWarmHelperOnBattery = allowWarmHelperOnBattery
    self.boostsQuietSpeech = boostsQuietSpeech
    self.sensitivity = sensitivity
    self.idleReleaseSeconds = min(max(idleReleaseSeconds, 10), 600)
  }
}

enum ThermalPressure: String, Codable, Equatable, Sendable {
  case nominal
  case fair
  case serious
  case critical
}

struct SpeechPowerInput: Equatable, Sendable {
  let isLowPowerMode: Bool
  let isOnBattery: Bool
  let thermal: ThermalPressure

  init(
    isLowPowerMode: Bool = false,
    isOnBattery: Bool = false,
    thermal: ThermalPressure = .nominal
  ) {
    self.isLowPowerMode = isLowPowerMode
    self.isOnBattery = isOnBattery
    self.thermal = thermal
  }
}

struct SpeechPerformanceDecision: Equatable, Sendable {
  let allowsPartialTranscription: Bool
  let allowsWarmHelper: Bool
  let reason: String?

  static let unrestricted = SpeechPerformanceDecision(
    allowsPartialTranscription: true, allowsWarmHelper: true, reason: nil)
}

enum SpeechPowerPolicy {
  static func decide(
    settings: SpeechPerformanceSettings,
    power: SpeechPowerInput
  ) -> SpeechPerformanceDecision {
    let thermalHot = power.thermal == .serious || power.thermal == .critical
    let batterySaving = settings.batterySaverEnabled
      && (power.isLowPowerMode || power.isOnBattery || thermalHot)
    var reason: String?
    if power.thermal == .critical {
      reason = "Thermal critical"
    } else if power.thermal == .serious {
      reason = "Thermal pressure"
    } else if power.isLowPowerMode {
      reason = "Low Power Mode"
    } else if settings.batterySaverEnabled && power.isOnBattery {
      reason = "On battery"
    }

    let partialAllowed =
      settings.partialTranscriptionEnabled && !batterySaving && power.thermal != .critical
    let warmAllowed =
      settings.warmHelperEnabled
      && power.thermal != .serious && power.thermal != .critical
      && !power.isLowPowerMode
      && !(settings.batterySaverEnabled && power.isOnBattery && !settings.allowWarmHelperOnBattery)
    return SpeechPerformanceDecision(
      allowsPartialTranscription: partialAllowed,
      allowsWarmHelper: warmAllowed,
      reason: (partialAllowed && warmAllowed) ? nil : reason
    )
  }
}

// MARK: - Feedback / duplex guard

/// Suppresses microphone processing while Windwake speaks and for a short echo tail afterwards.
/// Prevents the assistant's own voice from being transcribed back into a command.
struct VoiceDuplexGate: Equatable, Sendable {
  var tail: TimeInterval
  private var speaking = false
  private var endedAt: TimeInterval = -.greatestFiniteMagnitude

  init(tail: TimeInterval = 0.35) {
    self.tail = max(0, tail)
  }

  mutating func beginSpeaking(at now: TimeInterval) {
    speaking = true
    _ = now
  }

  mutating func endSpeaking(at now: TimeInterval) {
    speaking = false
    endedAt = now
  }

  mutating func reset() {
    speaking = false
    endedAt = -.greatestFiniteMagnitude
  }

  func suppressesMicrophone(at now: TimeInterval) -> Bool {
    if speaking { return true }
    return now < endedAt + tail
  }
}

/// Shared main-actor flag updated by `SpokenResponse` and checked by microphone listeners.
@MainActor final class VoiceFeedbackGuard {
  static let shared = VoiceFeedbackGuard()
  private var gate = VoiceDuplexGate()

  func responseStarted() {
    gate.beginSpeaking(at: Date().timeIntervalSinceReferenceDate)
  }

  func responseEnded() {
    gate.endSpeaking(at: Date().timeIntervalSinceReferenceDate)
  }

  func reset() {
    gate.reset()
  }

  func suppressMicrophone(at now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Bool {
    gate.suppressesMicrophone(at: now)
  }
}

// MARK: - Partial transcription policy (provisional display only)

struct PartialTranscriptionPolicy: Equatable, Sendable {
  var isEnabled: Bool
  var minInterval: TimeInterval
  var minSpeechDuration: TimeInterval
  var maxWindowSeconds: Double

  init(
    isEnabled: Bool = true,
    minInterval: TimeInterval = 1.1,
    minSpeechDuration: TimeInterval = 0.5,
    maxWindowSeconds: Double = 12
  ) {
    self.isEnabled = isEnabled
    self.minInterval = max(0.1, minInterval)
    self.minSpeechDuration = max(0, minSpeechDuration)
    self.maxWindowSeconds = min(max(1, maxWindowSeconds), 30)
  }

  static let `default` = PartialTranscriptionPolicy()
  /// Matches `SpeechSegmenter.sampleRate` (16 kHz mono); kept local so the pure policy has no
  /// module dependency on the OpenfallCore segmenter.
  static let sampleRate = 16_000

  func shouldTranscribe(
    speechDuration: TimeInterval,
    sinceLastPartial: TimeInterval?,
    isFinalizing: Bool,
    isSuppressed: Bool = false
  ) -> Bool {
    guard isEnabled, !isFinalizing, !isSuppressed else { return false }
    guard speechDuration >= minSpeechDuration else { return false }
    if let sinceLastPartial, sinceLastPartial < minInterval { return false }
    return true
  }

  /// Bounds the rolling audio window sent for a provisional transcript.
  func window(from samples: [Float]) -> [Float]? {
    guard !samples.isEmpty else { return nil }
    let cap = Int(maxWindowSeconds * Double(Self.sampleRate))
    guard cap > 0 else { return nil }
    return Array(samples.suffix(cap))
  }
}

// MARK: - Hands-free silence tracking

/// Pure phrase boundary logic for hands-free push-to-talk-less recording using recorder dB levels.
struct HandsFreeSilenceTracker: Equatable, Sendable {
  enum Decision: Equatable, Sendable {
    case keepListening
    case finish
    case noSpeech
  }

  var speechThreshold: Float
  var silenceDuration: TimeInterval
  var initialTimeout: TimeInterval
  var maxDuration: TimeInterval
  private(set) var elapsed: TimeInterval = 0
  private(set) var hasSpeech = false
  private var quietFor: TimeInterval = 0

  init(
    speechThreshold: Float = -40,
    silenceDuration: TimeInterval = 0.9,
    initialTimeout: TimeInterval = 5.0,
    maxDuration: TimeInterval = 30.0
  ) {
    self.speechThreshold = speechThreshold
    self.silenceDuration = max(0.2, silenceDuration)
    self.initialTimeout = max(0.5, initialTimeout)
    self.maxDuration = max(1, maxDuration)
  }

  mutating func update(level: Float, dt: TimeInterval) -> Decision {
    let step = max(0, dt)
    elapsed += step
    if level.isFinite && level > speechThreshold {
      hasSpeech = true
      quietFor = 0
      if elapsed >= maxDuration { return .finish }
      return .keepListening
    }
    if hasSpeech {
      quietFor += step
      if quietFor >= silenceDuration || elapsed >= maxDuration { return .finish }
      return .keepListening
    }
    if elapsed >= maxDuration {
      return .finish
    }
    if elapsed >= initialTimeout {
      return .noSpeech
    }
    return .keepListening
  }
}

// MARK: - Latency instrumentation

struct SpeechLatencySample: Codable, Equatable, Sendable {
  let modelID: String
  let audioDurationMs: Double
  let workerElapsedMs: Double?
  let totalElapsedMs: Double
  let wasProvisional: Bool
  let wasWarm: Bool
  let usedDictionary: Bool
  let at: Date

  init(
    modelID: String,
    audioDurationMs: Double,
    workerElapsedMs: Double? = nil,
    totalElapsedMs: Double,
    wasProvisional: Bool = false,
    wasWarm: Bool = false,
    usedDictionary: Bool = false,
    at: Date = Date()
  ) {
    self.modelID = modelID
    self.audioDurationMs = max(0, audioDurationMs)
    self.workerElapsedMs = workerElapsedMs
    self.totalElapsedMs = max(0, totalElapsedMs)
    self.wasProvisional = wasProvisional
    self.wasWarm = wasWarm
    self.usedDictionary = usedDictionary
    self.at = at
  }

  var realTimeFactor: Double? {
    guard audioDurationMs > 0 else { return nil }
    return totalElapsedMs / audioDurationMs
  }
}

struct SpeechLatencySummary: Equatable, Sendable {
  let count: Int
  let lastMs: Double?
  let medianMs: Double?
  let p95Ms: Double?
  let maxMs: Double?
  let medianWorkerMs: Double?
  let medianRealTimeFactor: Double?
  let provisionalCount: Int
  let label: String

  static let empty = SpeechLatencySummary(
    count: 0, lastMs: nil, medianMs: nil, p95Ms: nil, maxMs: nil,
    medianWorkerMs: nil, medianRealTimeFactor: nil, provisionalCount: 0,
    label: "No latency samples yet")
}

struct SpeechLatencyTracker: Sendable {
  private(set) var samples: [SpeechLatencySample] = []
  let maxSamples: Int

  init(maxSamples: Int = 60) {
    self.maxSamples = max(1, maxSamples)
  }

  mutating func record(_ sample: SpeechLatencySample) {
    samples.append(sample)
    if samples.count > maxSamples {
      samples.removeFirst(samples.count - maxSamples)
    }
  }

  mutating func reset() {
    samples.removeAll()
  }

  var summary: SpeechLatencySummary {
    Self.summarize(samples)
  }

  static func percentile(_ sorted: [Double], _ q: Double) -> Double? {
    guard !sorted.isEmpty else { return nil }
    let clamped = min(1, max(0, q))
    let position = Int(ceil(clamped * Double(sorted.count))) - 1
    let index = min(max(position, 0), sorted.count - 1)
    return sorted[index]
  }

  static func median(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let count = sorted.count
    if count % 2 == 1 { return sorted[count / 2] }
    return (sorted[count / 2 - 1] + sorted[count / 2]) / 2
  }

  static func summarize(_ samples: [SpeechLatencySample]) -> SpeechLatencySummary {
    guard !samples.isEmpty else { return .empty }
    let totals = samples.map(\.totalElapsedMs).sorted()
    let workers = samples.compactMap(\.workerElapsedMs).sorted()
    let factors = samples.compactMap(\.realTimeFactor).sorted()
    let medianMs = median(samples.map(\.totalElapsedMs))
    let p95Ms = percentile(totals, 0.95)
    let maxMs = totals.last
    let lastMs = samples.last?.totalElapsedMs
    let medianWorkerMs = median(workers)
    let medianRTF = median(factors)
    let provisionalCount = samples.filter(\.wasProvisional).count
    let label: String
    if let medianMs, let p95Ms {
      let suffix = samples.count == 1 ? "" : "s"
      label =
        "\(Int(medianMs.rounded())) ms median · \(Int(p95Ms.rounded())) ms p95 · \(samples.count) sample\(suffix)"
    } else {
      label = "\(samples.count) latency samples"
    }
    return SpeechLatencySummary(
      count: samples.count,
      lastMs: lastMs,
      medianMs: medianMs,
      p95Ms: p95Ms,
      maxMs: maxMs,
      medianWorkerMs: medianWorkerMs,
      medianRealTimeFactor: medianRTF,
      provisionalCount: provisionalCount,
      label: label
    )
  }
}

struct VoiceTurnTiming: Equatable, Sendable {
  let recordingMs: Double
  let transcriptionMs: Double
  let totalMs: Double
  let wasHandsFree: Bool
}
