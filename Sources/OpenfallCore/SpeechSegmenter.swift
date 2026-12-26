import Foundation

/// Configurable silence and grace timings for end-of-phrase detection, clause settlement,
/// and patient command pacing. All durations are clamped to safe positive finite bounds.
public struct SpeechPauseProfile: Equatable, Sendable {
  public var phrasePause: Double
  public var patientPause: Double
  public var maybeUnfinishedPause: Double
  public var unfinishedPause: Double
  public var clausePause: Double
  public var correctionGrace: Double

  public static let responsive = SpeechPauseProfile(
    phrasePause: 0.35,
    patientPause: 0.85,
    maybeUnfinishedPause: 1.5,
    unfinishedPause: 2.2,
    clausePause: 0.28,
    correctionGrace: 0.75
  )

  public static let balanced = SpeechPauseProfile(
    phrasePause: 0.65,
    patientPause: 1.2,
    maybeUnfinishedPause: 2.0,
    unfinishedPause: 3.0,
    clausePause: 0.38,
    correctionGrace: 1.0
  )

  public static let patient = SpeechPauseProfile(
    phrasePause: 1.1,
    patientPause: 1.8,
    maybeUnfinishedPause: 2.8,
    unfinishedPause: 4.2,
    clausePause: 0.55,
    correctionGrace: 1.5
  )

  public init(
    phrasePause: Double = 0.65,
    patientPause: Double = 1.2,
    maybeUnfinishedPause: Double = 2.0,
    unfinishedPause: Double = 3.0,
    clausePause: Double = 0.38,
    correctionGrace: Double = 1.0
  ) {
    self.phrasePause = Self.clamp(phrasePause, min: 0.15, max: 5.0, fallback: 0.65)
    self.patientPause = Self.clamp(patientPause, min: 0.35, max: 6.0, fallback: 1.2)
    self.maybeUnfinishedPause = Self.clamp(maybeUnfinishedPause, min: 0.5, max: 8.0, fallback: 2.0)
    self.unfinishedPause = Self.clamp(unfinishedPause, min: 0.8, max: 10.0, fallback: 3.0)
    self.clausePause = Self.clamp(clausePause, min: 0.15, max: 3.0, fallback: 0.38)
    self.correctionGrace = Self.clamp(correctionGrace, min: 0.25, max: 5.0, fallback: 1.0)
  }

  /// Active end-of-phrase silence threshold for the current patient mode.
  public func activePause(isPatient: Bool) -> Double {
    isPatient ? patientPause : phrasePause
  }

  /// Recommended commit silence threshold based on request completeness.
  public func commitPause(for state: SpokenRequest, isPatient: Bool) -> Double {
    switch state {
    case .nothing: activePause(isPatient: isPatient)
    case .unfinished: isPatient ? max(unfinishedPause, patientPause) : unfinishedPause
    case .maybeUnfinished: isPatient ? max(maybeUnfinishedPause, patientPause) : maybeUnfinishedPause
    case .complete: activePause(isPatient: isPatient)
    }
  }

  /// Recommended grace delay before acting on a stable clause or final transcript.
  public func commitDelay(for route: BarRoute, state: SpokenRequest, isPatient: Bool) -> Duration {
    switch state {
    case .nothing, .unfinished:
      return .milliseconds(Int((commitPause(for: state, isPatient: isPatient) * 1000).rounded()))
    case .maybeUnfinished:
      return .milliseconds(Int((maybeUnfinishedPause * 1000).rounded()))
    case .complete:
      if isPatient {
        return .milliseconds(Int((max(patientPause, correctionGrace) * 1000).rounded()))
      }
      return max(route.delay(isPatient: false), .milliseconds(Int((correctionGrace * 1000).rounded())))
    }
  }

  static func clamp(_ value: Double, min lo: Double, max hi: Double, fallback: Double) -> Double {
    guard value.isFinite else { return fallback }
    return Swift.min(hi, Swift.max(lo, value))
  }

  /// Returns a copy whose clause settlement fits just inside a phrase-ending silence threshold.
  /// Fast mode ends phrases at 0.30/0.35 s while the balanced clause pause is 0.38 s; clamping
  /// keeps one final clause-settlement opportunity before the segmenter emits `.ended`.
  public func fittedForPhraseEnd(_ phraseEndSilence: Double) -> SpeechPauseProfile {
    var fitted = self
    let lastOpportunity = SpeechSegmenter.lastClauseOpportunitySeconds(forPause: phraseEndSilence)
    fitted.clausePause = Swift.min(
      clausePause, Swift.max(SpeechSegmenter.frameDurationSeconds, lastOpportunity))
    return fitted
  }
}

/// Controls bounded rolling partial audio snapshots emitted while the user is still speaking.
public struct SpeechPartialConfig: Equatable, Sendable {
  public var enabled: Bool
  /// Target cadence between consecutive rolling partial snapshots.
  public var intervalSeconds: Double
  /// Minimum buffered speech duration before emitting the first partial snapshot.
  public var minSpeechSeconds: Double
  /// Maximum audio window sent to partial decoding (bounded rolling window).
  public var maxWindowSeconds: Double
  /// Brief intra-utterance pause that triggers an early partial snapshot for fast clause detection.
  public var clauseSilenceSeconds: Double
  /// Minimum spacing used by callers that rate-limit pause-triggered partial snapshots.
  public var minClauseTriggerIntervalSeconds: Double

  public init(
    enabled: Bool = true,
    intervalSeconds: Double = 0.6,
    minSpeechSeconds: Double = 0.45,
    maxWindowSeconds: Double = 12.0,
    clauseSilenceSeconds: Double = 0.32,
    minClauseTriggerIntervalSeconds: Double = 0.25
  ) {
    self.enabled = enabled
    self.intervalSeconds = SpeechPauseProfile.clamp(intervalSeconds, min: 0.2, max: 3.0, fallback: 0.6)
    self.minSpeechSeconds = SpeechPauseProfile.clamp(minSpeechSeconds, min: 0.2, max: 2.0, fallback: 0.45)
    self.maxWindowSeconds = SpeechPauseProfile.clamp(maxWindowSeconds, min: 2.0, max: 30.0, fallback: 12.0)
    self.clauseSilenceSeconds = SpeechPauseProfile.clamp(clauseSilenceSeconds, min: 0.15, max: 2.0, fallback: 0.32)
    self.minClauseTriggerIntervalSeconds = SpeechPauseProfile.clamp(
      minClauseTriggerIntervalSeconds, min: 0.15, max: 2.0, fallback: 0.25
    )
  }

  public static let disabled = SpeechPartialConfig(enabled: false)
}

/// A bounded rolling audio snapshot emitted while speech continues.
public struct SpeechPartialAudio: Equatable, Sendable {
  public let samples: [Float]
  public let utteranceID: UUID
  public let revision: Int
  public let windowStartSample: Int
  public let totalSampleCount: Int
  public let isBoundedWindow: Bool
  public let trailingSilenceSeconds: Double
  public let elapsedSpeechSeconds: Double

  public init(
    samples: [Float],
    utteranceID: UUID,
    revision: Int,
    windowStartSample: Int,
    totalSampleCount: Int,
    isBoundedWindow: Bool,
    trailingSilenceSeconds: Double,
    elapsedSpeechSeconds: Double
  ) {
    self.samples = samples
    self.utteranceID = utteranceID
    self.revision = revision
    self.windowStartSample = windowStartSample
    self.totalSampleCount = totalSampleCount
    self.isBoundedWindow = isBoundedWindow
    self.trailingSilenceSeconds = trailingSilenceSeconds
    self.elapsedSpeechSeconds = elapsedSpeechSeconds
  }
}

/// Cuts a 16 kHz microphone stream into spoken phrases by loudness against the room's own noise.
/// Keeps nothing but a short run-up while nobody speaks.
/// Optionally emits bounded rolling `.partial` snapshots while speech continues so incremental
/// on-device transcription can display partials and detect stable complete clauses early.
public struct SpeechSegmenter: Sendable {
  public enum Event: Equatable, Sendable {
    case started
    case partial(SpeechPartialAudio)
    case ended([Float])
    /// Too short to be speech, such as a click or a cough.
    case dropped
  }
  public static let sampleRate = 16_000
  static let frame = 320  // 20 ms
  public static let frameDurationSeconds = 0.02
  static let runUp = 25  // 500 ms, so that the first word is whole
  static let longest = 1500  // 30 s
  /// Silence used to end ongoing speech when `pause` is configured shorter for fast commands.
  /// A natural 350 ms pause between words stays below this hold so one spoken task stays whole.
  public static let defaultNaturalPause = 0.6
  /// Short utterances up to this duration still end at the fast `pause` threshold, so brief
  /// commands such as "stop" or "cancel" stay immediate.
  public static let defaultFastStopMaxSpeechSeconds = 0.45

  /// The quiet that ends a phrase, in seconds. May change while someone speaks.
  public var pause: Double
  /// Optional rolling-partial configuration; disabled by default for backward compatibility.
  public var partialConfig: SpeechPartialConfig
  /// Longer end-of-phrase silence for ongoing speech when `pause` is shorter. Patient mode
  /// passes a longer `pause` directly, so it is never shortened by this value.
  public var naturalPause: Double
  /// Speech shorter than or equal to this duration ends at `pause` (fast stop/command path).
  /// Longer ongoing speech uses `max(pause, naturalPause)` unless a fast stop is recognized
  /// from a partial decode via `requestEnd()`.
  public var fastStopMaxSpeechSeconds: Double
  static func quietFrames(forPause pause: Double) -> Int {
    let safe = pause.isFinite ? min(6.0, max(0.1, pause)) : 0.8
    return max(5, Int((safe / frameDurationSeconds).rounded()))
  }
  private static func safeNaturalPause(_ value: Double) -> Double {
    SpeechPauseProfile.clamp(value, min: 0.15, max: 6.0, fallback: defaultNaturalPause)
  }
  private static func safeFastStopMaxSpeech(_ value: Double) -> Double {
    SpeechPauseProfile.clamp(value, min: 0.1, max: 2.0, fallback: defaultFastStopMaxSpeechSeconds)
  }
  /// Trailing silence at the last quiet frame before a phrase ends.
  public static func lastClauseOpportunitySeconds(forPause pause: Double) -> Double {
    Double(max(1, quietFrames(forPause: pause) - 1)) * frameDurationSeconds
  }
  private var quietFrames: Int { Self.quietFrames(forPause: pause) }
  private var pending: [Float] = []
  private var before: [[Float]] = []
  private var speech: [Float] = []
  private var noise: Float = -55
  private var loudRun = 0
  private var quietRun = 0
  private var loudTotal = 0
  private var utteranceID: UUID?
  private var lastStartedUtteranceID: UUID?
  private var partialRevision = 0
  private var samplesSinceLastPartial = 0
  private var clausePauseTriggered = false
  private var finalOpportunityTriggered = false
  private var endRequested = false
  private var speakingFrames = 0
  public private(set) var isSpeaking = false
  /// The active utterance identifier while `isSpeaking` is true.
  public var activeUtteranceID: UUID? { utteranceID }
  /// Most recently started utterance identifier, retained through `.ended`/`.dropped` so callers
  /// processing a batch of events can still correlate `.started` with that utterance.
  public var lastUtteranceID: UUID? { lastStartedUtteranceID }
  /// 0 to 1, for a level display.
  public private(set) var level: Float = 0

  public init(
    pause: Double = 0.8,
    partialConfig: SpeechPartialConfig = .disabled,
    naturalPause: Double = SpeechSegmenter.defaultNaturalPause,
    fastStopMaxSpeechSeconds: Double = SpeechSegmenter.defaultFastStopMaxSpeechSeconds
  ) {
    self.pause = pause
    self.partialConfig = partialConfig
    self.naturalPause = naturalPause
    self.fastStopMaxSpeechSeconds = fastStopMaxSpeechSeconds
  }

  /// Asks the current utterance to end on the next quiet frame. Used when a partial decode
  /// recognizes a fast stop/close command while the utterance is long enough to be held open.
  public mutating func requestEnd() {
    guard isSpeaking else { return }
    endRequested = true
  }

  /// True for short control phrases that must end promptly even when `pause` is fast.
  public static func isFastStopPhrase(_ text: String) -> Bool {
    let normalized = text.lowercased().replacingOccurrences(of: "’", with: "'")
    var words = normalized.split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    while words.first == "please" { words.removeFirst() }
    while words.last == "please" { words.removeLast() }
    guard !words.isEmpty else { return false }
    let stops: Set<String> = [
      "stop", "stop windwake", "stop wind wake", "stop openfall", "stop open fall",
      "windwake stop", "wind wake stop", "openfall stop", "open fall stop",
      "cancel", "cancel that", "never mind", "nevermind", "forget it",
      "close", "close it", "close bar", "dismiss", "that's all", "that is all",
    ]
    var variants = [words]
    while let last = words.last, ["now", "it"].contains(last), words.count > 1 {
      words.removeLast()
      variants.append(words)
    }
    return variants.contains { variant in
      let phrase = variant.joined(separator: " ")
      return stops.contains(phrase) || SpokenRequest.isTakenBack(phrase)
        || SpokenRequest.closesBar(phrase)
    }
  }

  private var effectiveEndQuietFrames: Int {
    let base = Self.quietFrames(forPause: pause)
    let hold = Self.quietFrames(forPause: Self.safeNaturalPause(naturalPause))
    guard hold > base else { return base }
    let maxFastFrames = max(
      1,
      Int((Self.safeFastStopMaxSpeech(fastStopMaxSpeechSeconds) / Self.frameDurationSeconds).rounded())
    )
    let activeFrames = max(0, speakingFrames - quietRun)
    return activeFrames <= maxFastFrames ? base : hold
  }

  public mutating func reset() {
    pending = []
    before = []
    speech = []
    noise = -55
    loudRun = 0
    quietRun = 0
    loudTotal = 0
    utteranceID = nil
    lastStartedUtteranceID = nil
    partialRevision = 0
    samplesSinceLastPartial = 0
    clausePauseTriggered = false
    finalOpportunityTriggered = false
    endRequested = false
    speakingFrames = 0
    isSpeaking = false
    level = 0
  }

  public mutating func process(_ samples: [Float]) -> [Event] {
    pending += samples
    var events: [Event] = []
    var start = 0
    while pending.count - start >= Self.frame {
      let stepEvents = step(Array(pending[start..<start + Self.frame]))
      events.append(contentsOf: stepEvents)
      start += Self.frame
    }
    pending.removeFirst(start)
    return events
  }

  private mutating func step(_ frame: [Float]) -> [Event] {
    var power: Float = 0
    for sample in frame where sample.isFinite { power += sample * sample }
    power /= Float(frame.count)
    let loudness = max(-90, 10 * log10(power + 1e-10))
    level = min(1, max(0, (loudness + 60) / 45))
    let isLoud = loudness > max(noise + 10, -50)
    if !isSpeaking {
      // Falls quickly to a quieter room, rises slowly, so speech does not count as noise.
      noise += (loudness - noise) * (loudness < noise ? 0.2 : 0.01)
      noise = min(noise, -25)
      before.append(frame)
      if before.count > Self.runUp { before.removeFirst() }
      loudRun = isLoud ? loudRun + 1 : max(0, loudRun - 1)
      guard loudRun >= 4 else { return [] }
      isSpeaking = true
      let startedID = UUID()
      utteranceID = startedID
      lastStartedUtteranceID = startedID
      partialRevision = 0
      samplesSinceLastPartial = 0
      clausePauseTriggered = false
      finalOpportunityTriggered = false
      endRequested = false
      speech = before.flatMap { $0 }
      before = []
      quietRun = 0
      loudTotal = loudRun
      speakingFrames = loudRun
      return [.started]
    }
    speech += frame
    speakingFrames += 1
    samplesSinceLastPartial += frame.count
    if isLoud { loudTotal += 1 }
    // Speech ends a little above where it began, or a loud room would never end it.
    let wasQuiet = loudness <= max(noise + 7, -53)
    quietRun = wasQuiet ? quietRun + 1 : 0
    if !wasQuiet {
      clausePauseTriggered = false
      finalOpportunityTriggered = false
      endRequested = false
    }

    let isLong = speech.count >= Self.longest * Self.frame
    let requestedStopEnd = endRequested && quietRun > 0
    let shouldEnd = requestedStopEnd || quietRun >= effectiveEndQuietFrames || isLong
    if shouldEnd {
      let phrase = speech
      let wasSpeech = loudTotal >= 10
      // What stayed loud for 30 s is the room, not a person.
      if isLong { noise = min(-25, loudness) }
      isSpeaking = false
      speech = []
      loudRun = 0
      loudTotal = 0
      quietRun = 0
      utteranceID = nil
      partialRevision = 0
      samplesSinceLastPartial = 0
      clausePauseTriggered = false
      finalOpportunityTriggered = false
      endRequested = false
      speakingFrames = 0
      return [wasSpeech ? .ended(phrase) : .dropped]
    }

    if let partial = maybeEmitPartial() {
      return [.partial(partial)]
    }
    return []
  }

  private mutating func maybeEmitPartial() -> SpeechPartialAudio? {
    guard partialConfig.enabled, isSpeaking, let utteranceID else { return nil }
    // Require enough real loud frames so room hum doesn't trigger partial decodes.
    guard loudTotal >= 8 else { return nil }
    let minSpeechSamples = Int((partialConfig.minSpeechSeconds * Double(Self.sampleRate)).rounded())
    guard speech.count >= minSpeechSamples else { return nil }
    let intervalSamples = Int((partialConfig.intervalSeconds * Double(Self.sampleRate)).rounded())
    let quietEndFrames = effectiveEndQuietFrames
    // A phrase ends before the next frame once quietRun reaches quietEndFrames. Clamp clause
    // silence to the frame just before that so a fast phrase end (.30/.35 s) still gets one
    // final clause-settlement partial instead of being preempted by the .38 s clause pause.
    let lastOpportunityFrame = max(1, quietEndFrames - 1)
    let configuredClauseFrames = max(5, Int((partialConfig.clauseSilenceSeconds / Self.frameDurationSeconds).rounded()))
    let clauseFrames = max(1, min(configuredClauseFrames, lastOpportunityFrame))
    let atFinalOpportunity = quietRun >= lastOpportunityFrame && !finalOpportunityTriggered
    let crossedClauseSilence = quietRun >= clauseFrames && !clausePauseTriggered
    let dueByCadence = samplesSinceLastPartial >= intervalSamples
    // Always give the first frame of clause-level silence a settlement opportunity even if a
    // cadence partial fired just before it; `clausePauseTriggered` prevents repeats until speech
    // resumes, so early safe actions still settle at the clause pause, not only near phrase end.
    let dueByClausePause = crossedClauseSilence || atFinalOpportunity
    guard dueByCadence || dueByClausePause else { return nil }

    if crossedClauseSilence { clausePauseTriggered = true }
    if atFinalOpportunity { finalOpportunityTriggered = true }
    samplesSinceLastPartial = 0
    partialRevision += 1
    let maxWindowSamples = max(
      Self.frame,
      Int((partialConfig.maxWindowSeconds * Double(Self.sampleRate)).rounded())
    )
    let totalCount = speech.count
    let isBounded = totalCount > maxWindowSamples
    let windowSamples = isBounded ? Array(speech.suffix(maxWindowSamples)) : speech
    let startSample = totalCount - windowSamples.count
    return SpeechPartialAudio(
      samples: windowSamples,
      utteranceID: utteranceID,
      revision: partialRevision,
      windowStartSample: startSample,
      totalSampleCount: totalCount,
      isBoundedWindow: isBounded,
      trailingSilenceSeconds: Double(quietRun) * 0.02,
      elapsedSpeechSeconds: Double(totalCount) / Double(Self.sampleRate)
    )
  }

  /// A 16-bit mono WAV file of the samples.
  public static func wav(_ samples: [Float]) -> Data {
    var data = Data(capacity: 44 + samples.count * 2)
    func add<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    let size = UInt32(samples.count * 2)
    data.append(contentsOf: "RIFF".utf8)
    add(36 + size)
    data.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16)); add(UInt16(1)); add(UInt16(1))
    add(UInt32(sampleRate)); add(UInt32(sampleRate * 2)); add(UInt16(2)); add(UInt16(16))
    data.append(contentsOf: "data".utf8)
    add(size)
    for sample in samples {
      add(Int16(max(-1, min(1, sample.isFinite ? sample : 0)) * 32767))
    }
    return data
  }
}

public enum WakePhrase {
  /// What follows "Hey Windwake" (or legacy "Hey Openfall") at the start of a phrase;
  /// empty when nothing does, nil without it.
  public static func command(in text: String) -> String? {
    let windwake =
      /^\s*(?:hey|hi|okay|ok|a)?[\s,.!]*wind[\s\-]?wake\b[\s,.!?:]*(.*)$/
      .ignoresCase()
    let windwakeLoose =
      /^\s*(?:hey|hi|okay|ok)[\s,.!]+(?:wind[\s\-]?(?:wait|way|wave|weight)|win[\s\-]?wake)\b[\s,.!?:]*(.*)$/
      .ignoresCase()
    let openfall =
      /^\s*(?:hey|hi|okay|ok|a)?[\s,.!]*open[\s\-]?(?:fall|fault|fold|full)\b[\s,.!?:]*(.*)$/
      .ignoresCase()
    let openfallBare = /^\s*open[\s\-](?:fault|fold|full)\b/.ignoresCase()
    if let match = text.wholeMatch(of: windwake) {
      return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    if let match = text.wholeMatch(of: windwakeLoose) {
      return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    // "Open Fall" alone is a likely hearing of the legacy name; the looser ones need the greeting.
    if text.firstMatch(of: openfallBare) != nil { return nil }
    guard let match = text.wholeMatch(of: openfall) else { return nil }
    return String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// What a request from the bar does. One press or one spoken phrase starts it, so only steps that
/// are harmless run at once.
public enum BarRoute: Equatable, Sendable {
  case result(String)
  case open(String)
  case search(String)
  /// A page of the user's own that is clearly meant.
  case site(KnownSite)
  case agent
  public static func route(
    _ input: String, installedApps: [String], sites: SiteBook = SiteBook()
  ) -> BarRoute {
    if let percentage = Percentage(input), !percentage.openCalculator {
      return .result(percentage.expression + " = " + percentage.result)
    }
    switch localAction(CommandLanguage.normalize(input), installedApps: installedApps) {
    case .open(let app): return AgentPolicy.isBlocked(app: app) ? .agent : .open(app)
    case .search(let query):
      // "Search for X and tell me" wants an answer, not only a page of results.
      let more = /\b(and|then)\s+(then\s+)?(tell|show|give|open|click|read|say|summari[sz]e|find|go|write|compare|check|pick|play)\b/
      return query.lowercased().contains(more) ? .agent : .search(query)
    default:
      let match = sites.match(input)
      if match.isWhole, let best = match.best { return .site(best) }
      return .agent
    }
  }

  /// How long a spoken request is shown before it starts, so that it can be called off or added to.
  /// Opening something is easily undone, so it does not wait; a task that acts by itself does.
  public func delay(isPatient: Bool = false) -> Duration {
    if isPatient { return .milliseconds(1300) }
    return switch self {
    case .open, .result: .zero
    case .site, .search: .milliseconds(450)
    case .agent: .milliseconds(650)
    }
  }

  /// "this page", "here": the user means the app in front.
  public static func meansFrontApp(_ input: String) -> Bool {
    input.lowercased().contains(
      /\b(this|here|current|these)\b/)
  }
}

/// Whether a spoken request sounds complete, so that a pause for thought does not start half of it.
public enum SpokenRequest: Equatable, Sendable {
  /// Only a sound such as "um".
  case nothing
  /// Cannot be a request yet, like "open" or "search for".
  case unfinished
  /// Ends in a word that usually goes on, like "in the", but may be done: "what is this about".
  case maybeUnfinished
  case complete

  private static let fillers: Set<String> = [
    "um", "uh", "hmm", "hm", "mm", "mhm", "ah", "oh", "er", "erm", "okay", "ok", "so", "well",
    "hey", "hi", "please", "and", "thank", "you", "thanks",
  ]
  private static let starts: Set<String> = [
    "open", "open up", "launch", "start", "search", "search for", "search the web",
    "search the web for", "google", "look up", "look for", "go", "go to", "navigate", "navigate to",
    "switch", "switch to", "click", "click on", "press", "type", "write", "tell", "tell me", "show",
    "show me", "find me", "give me", "summarize", "read", "play", "create", "make", "send", "what",
    "what is", "what's", "who", "who is", "how", "how do i", "i want", "i want to", "i need",
    "i need to", "can you", "could you", "would you", "i would like to", "i'd like to", "let's",
  ]
  private static let dangling: Set<String> = [
    "the", "a", "an", "my", "your", "and", "or", "then", "to", "for", "of", "with", "from", "into",
    "in", "on", "at", "by", "about", "open", "launch", "called", "named", "is", "are", "that",
    "which", "but", "because", "if",
  ]

  public static func judge(_ text: String) -> SpokenRequest {
    var words = text.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    if words.allSatisfy(fillers.contains) { return .nothing }
    let polite: Set<String> = ["please", "okay", "ok", "um", "uh", "hey", "so", "well"]
    while let first = words.first, polite.contains(first) { words.removeFirst() }
    while let last = words.last, last == "please" || last == "um" || last == "uh" { words.removeLast() }
    var phrase = words.joined(separator: " ")
    if starts.contains(phrase) { return .unfinished }
    for lead in ["can you ", "could you ", "would you ", "i want to ", "i need to ", "let's "]
    where phrase.hasPrefix(lead) {
      phrase = phrase.dropFirst(lead.count).replacingOccurrences(of: "please ", with: "")
      if starts.contains(phrase) { return .unfinished }
      break
    }
    // "Open the", "search for a": still no object.
    let articles: Set<String> = ["the", "a", "an", "my"]
    if let last = words.last, articles.contains(last) { return .unfinished }
    return words.last.map(dangling.contains) == true ? .maybeUnfinished : .complete
  }

  /// "Close", "that's all": the bar itself should go. While a question is open only its name counts.
  public static func closesBar(_ text: String, isAnswer: Bool = false) -> Bool {
    let words = text.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && $0 != "'" }.map(String.init)
      .filter { !["please", "okay", "ok", "now", "hey", "the", "you", "can"].contains($0) }
      .joined(separator: " ")
    let named: Set<String> = [
      "close windwake", "close wind wake", "hide windwake", "hide wind wake",
      "windwake close", "wind wake close",
      "close openfall", "close open fall", "hide openfall", "hide open fall",
      "openfall close", "open fall close",
      "close bar", "close request bar", "hide bar", "stop listening",
    ]
    let plain: Set<String> = [
      "close", "close it", "close yourself", "go away", "dismiss", "goodbye", "bye", "bye bye",
      "that's all", "that is all", "i'm done", "we're done",
    ]
    return named.contains(words) || (!isAnswer && plain.contains(words))
  }

  /// "Open Notes" may have started when "and write a poem" follows: then both are one request.
  public static func joined(_ next: String, to last: String) -> String? {
    let words = next.trimmingCharacters(in: .whitespacesAndNewlines)
    let first = words.lowercased().prefix { $0.isLetter }
    guard ["and", "then", "also"].contains(String(first)), words.count > first.count + 1 else { return nil }
    let start = last.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?;")))
    return start + " " + words.prefix(1).lowercased() + words.dropFirst()
  }

  /// True when a phrase said after a pause calls the whole request off.
  public static func isTakenBack(_ text: String) -> Bool {
    let words = text.lowercased().split { !$0.isLetter }.joined(separator: " ")
    return ["cancel", "cancel that", "never mind", "nevermind", "forget it"].contains {
      words == $0 || words.hasSuffix(" " + $0)
    }
  }
}

// MARK: - Incremental Clause Detection, Safety, Deduplication, and Corrections

/// Safety classification for a partial, stable clause, or final transcript segment.
public enum SpeechClauseSafety: Equatable, Sendable {
  /// Complete, non-risky, non-negated, non-approval, non-retracted, and non-uncertain.
  case safe
  /// Incomplete fragment or dangling phrase; keep waiting for more speech.
  case incomplete(reason: String)
  /// Risky, destructive, negated, approval, retracted, or policy-disallowed phrase.
  case risky(reason: String)
  /// Underlying speech engine flagged the transcript as uncertain.
  case uncertain(reason: String)
  /// Empty or filler-only sound (e.g. "um", "uh", "[BLANK_AUDIO]").
  case nothing
}

/// Bounded live partial display payload (display only — never execute actions from this).
public struct SpeechPartialDisplay: Equatable, Sendable {
  public let utteranceID: UUID
  public let revision: Int
  public let text: String
  public let committedPrefix: String
  public let liveTail: String
  public let isBounded: Bool
  public let isUncertain: Bool
  public let modelID: String
  public let usedFallback: Bool
  public let elapsedMs: UInt64

  public init(
    utteranceID: UUID,
    revision: Int,
    text: String,
    committedPrefix: String,
    liveTail: String,
    isBounded: Bool,
    isUncertain: Bool,
    modelID: String,
    usedFallback: Bool,
    elapsedMs: UInt64
  ) {
    self.utteranceID = utteranceID
    self.revision = revision
    self.text = text
    self.committedPrefix = committedPrefix
    self.liveTail = liveTail
    self.isBounded = isBounded
    self.isUncertain = isUncertain
    self.modelID = modelID
    self.usedFallback = usedFallback
    self.elapsedMs = elapsedMs
  }
}

/// A stabilized clause detected while speech continues or upon utterance finalization.
public struct SpeechStableClause: Equatable, Sendable {
  public let id: UUID
  public let utteranceID: UUID
  public let sequenceIndex: Int
  public let text: String
  public let rawText: String
  public let safety: SpeechClauseSafety
  public let isSafeToAct: Bool
  public let isCorrection: Bool
  public let replacesClauseID: UUID?
  public let isRetracted: Bool
  public let isFinal: Bool
  public let modelID: String
  public let usedFallback: Bool
  public let agreementCount: Int
  public let confidenceNote: String?

  public init(
    id: UUID = UUID(),
    utteranceID: UUID,
    sequenceIndex: Int,
    text: String,
    rawText: String,
    safety: SpeechClauseSafety,
    isSafeToAct: Bool,
    isCorrection: Bool = false,
    replacesClauseID: UUID? = nil,
    isRetracted: Bool = false,
    isFinal: Bool = false,
    modelID: String = "",
    usedFallback: Bool = false,
    agreementCount: Int = 1,
    confidenceNote: String? = nil
  ) {
    self.id = id
    self.utteranceID = utteranceID
    self.sequenceIndex = sequenceIndex
    self.text = text
    self.rawText = rawText
    self.safety = safety
    self.isSafeToAct = isSafeToAct
    self.isCorrection = isCorrection
    self.replacesClauseID = replacesClauseID
    self.isRetracted = isRetracted
    self.isFinal = isFinal
    self.modelID = modelID
    self.usedFallback = usedFallback
    self.agreementCount = agreementCount
    self.confidenceNote = confidenceNote
  }
}

/// Finalized utterance summary with partial/final deduplication metadata.
public struct SpeechFinalUpdate: Equatable, Sendable {
  public let utteranceID: UUID
  public let text: String
  /// Portion of the utterance not already emitted as an unchanged stable clause.
  public let uncommittedTail: String
  public let emittedClauseIDs: [UUID]
  public let duplicateSuppressed: Bool
  public let isCorrection: Bool
  public let isRetracted: Bool
  public let safety: SpeechClauseSafety
  public let isUncertain: Bool
  public let modelID: String
  public let usedFallback: Bool

  public init(
    utteranceID: UUID,
    text: String,
    uncommittedTail: String,
    emittedClauseIDs: [UUID],
    duplicateSuppressed: Bool,
    isCorrection: Bool,
    isRetracted: Bool,
    safety: SpeechClauseSafety,
    isUncertain: Bool,
    modelID: String,
    usedFallback: Bool
  ) {
    self.utteranceID = utteranceID
    self.text = text
    self.uncommittedTail = uncommittedTail
    self.emittedClauseIDs = emittedClauseIDs
    self.duplicateSuppressed = duplicateSuppressed
    self.isCorrection = isCorrection
    self.isRetracted = isRetracted
    self.safety = safety
    self.isUncertain = isUncertain
    self.modelID = modelID
    self.usedFallback = usedFallback
  }
}

/// Configuration for `SpeechIncrementalTracker`.
public struct SpeechIncrementalConfig: Equatable, Sendable {
  /// Number of consecutive agreeing hypotheses required before stabilizing a clause mid-speech.
  public var requiredAgreement: Int
  /// Maximum character length returned in `SpeechPartialDisplay.text`.
  public var maxDisplayCharacters: Int
  /// Maximum characters permitted per clause before safety blocks it.
  public var maxClauseCharacters: Int
  /// Maximum recent final utterances retained for boundary duplicate suppression.
  public var maxRememberedFinals: Int
  /// Time window (seconds) in which an identical consecutive final utterance is deduplicated.
  public var dedupWindowSeconds: Double
  /// Minimum words required to stabilize an unpunctuated clause mid-speech.
  public var minClauseWords: Int

  public init(
    requiredAgreement: Int = 2,
    maxDisplayCharacters: Int = 600,
    maxClauseCharacters: Int = 1000,
    maxRememberedFinals: Int = 64,
    dedupWindowSeconds: Double = 4.0,
    minClauseWords: Int = 2
  ) {
    self.requiredAgreement = max(1, min(5, requiredAgreement))
    self.maxDisplayCharacters = max(120, min(4000, maxDisplayCharacters))
    self.maxClauseCharacters = max(80, min(1000, maxClauseCharacters))
    self.maxRememberedFinals = max(8, min(256, maxRememberedFinals))
    self.dedupWindowSeconds = SpeechPauseProfile.clamp(dedupWindowSeconds, min: 0.0, max: 30.0, fallback: 4.0)
    self.minClauseWords = max(1, min(10, minClauseWords))
  }
}

/// Output of processing a single rolling partial hypothesis.
public struct SpeechPartialOutcome: Equatable, Sendable {
  public let display: SpeechPartialDisplay?
  public let stableClauses: [SpeechStableClause]
  public let ignoredStale: Bool

  public init(
    display: SpeechPartialDisplay?,
    stableClauses: [SpeechStableClause],
    ignoredStale: Bool = false
  ) {
    self.display = display
    self.stableClauses = stableClauses
    self.ignoredStale = ignoredStale
  }
}

/// Output of finalizing an utterance.
public struct SpeechFinalOutcome: Equatable, Sendable {
  public let final: SpeechFinalUpdate?
  public let display: SpeechPartialDisplay?
  public let stableClauses: [SpeechStableClause]

  public init(
    final: SpeechFinalUpdate?,
    display: SpeechPartialDisplay?,
    stableClauses: [SpeechStableClause]
  ) {
    self.final = final
    self.display = display
    self.stableClauses = stableClauses
  }
}

/// Conservative classifier for incomplete, risky, negated, approval, or disallowed spoken clauses.
public enum SpeechClauseSafetyClassifier {
  private static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067,
    0x2068, 0x2069,
  ]

  private static let approvalPhrases: Set<String> = [
    "yes", "approve", "approve and run once", "run remaining steps", "confirm", "send", "go ahead",
  ]

  private static let extraRiskyWords: Set<String> = [
    "sudo", "rm", "wipe", "format", "shutdown", "reboot", "passcode", "password", "secret",
    "token", "forward", "unsubscribe", "wire", "crypto", "withdraw",
  ]

  private static let extraRiskyPhrases: [String] = [
    "api key", "credit card", "bank account", "wire money", "drop table", "force push",
    "reset hard", "delete all", "remove all", "erase all", "send email", "send message",
    "reply to", "post to", "publish to", "git push", "rm rf",
  ]

  private static let negationWords: Set<String> = [
    "no", "not", "never", "dont", "cannot", "cant", "wont", "wouldnt", "couldnt", "shouldnt",
    "didnt", "doesnt", "isnt", "arent", "wasnt", "werent", "aint", "mustnt", "neednt",
    "without", "except", "unless", "instead", "avoid", "refuse", "prevent",
  ]

  private static let hardDanglingEndings: Set<String> = [
    "the", "a", "an", "my", "your", "and", "or", "but", "then", "to", "for", "of", "with",
    "from", "into", "called", "named", "is", "are", "that", "which", "because", "if",
    "in", "at", "by", "onto", "under", "near", "between",
  ]

  private static let unresolvedCorrectionEndings: [String] = [
    "wait no", "no wait", "i mean", "i meant", "scratch that", "actually", "instead",
    "rather",
  ]

  private static let softRiskyOverlapAllow: Set<String> = [
    "open", "start", "launch", "ok", "yes",
  ]

  private static let nonSpeechPlaceholders: Set<String> = [
    "blank_audio", "blank audio", "music", "silence", "inaudible", "no speech", "sound",
  ]

  private static let selfApps: Set<String> = ["openfall", "windwake"]

  public static func isNonSpeechPlaceholder(_ text: String) -> Bool {
    let normalized = text
      .trimmingCharacters(in: CharacterSet(charactersIn: "[](){}<>.,!?;: \t\r\n"))
      .lowercased()
    return nonSpeechPlaceholders.contains(normalized)
  }

  public static func classify(
    _ rawText: String,
    isUncertain: Bool = false,
    isFinal: Bool = false,
    isRetracted: Bool = false,
    maxCharacters: Int = 1000
  ) -> SpeechClauseSafety {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || isNonSpeechPlaceholder(trimmed) {
      return .nothing
    }
    if trimmed.count > maxCharacters {
      return .risky(reason: "Clause exceeds maximum length of \(maxCharacters) characters.")
    }
    for scalar in rawText.unicodeScalars {
      if CharacterSet.newlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
        || bidiControls.contains(scalar.value)
      {
        return .risky(reason: "Clause contains disallowed control or formatting characters.")
      }
    }
    if isRetracted {
      return .risky(reason: "Clause was retracted or cancelled by the speaker.")
    }
    if isUncertain {
      return .uncertain(reason: "Transcript uncertainty was flagged by the speech engine.")
    }

    let requestState = SpokenRequest.judge(trimmed)
    if requestState == .nothing {
      return .nothing
    }

    let canonical = canonicalPhrase(trimmed)
    if approvalPhrases.contains(canonical) {
      return .risky(reason: "Voice approval is not accepted for action consent.")
    }

    let tokens = normalizedWords(trimmed)
    let joined = " " + tokens.joined(separator: " ") + " "

    // Check blocked apps (excluding Windwake/Openfall when closing the bar itself).
    let closingSelf = SpokenRequest.closesBar(trimmed)
    for app in AgentPolicy.blockedApps {
      if closingSelf && selfApps.contains(app) { continue }
      let appTokens = normalizedWords(app).joined(separator: " ")
      if !appTokens.isEmpty && joined.contains(" " + appTokens + " ") {
        return .risky(reason: "Mentions restricted app '\(app)'.")
      }
    }

    // Check negations/conditions before allowing early action (e.g., "don't open Safari").
    for token in tokens {
      let stripped = token.replacingOccurrences(of: "'", with: "")
      if negationWords.contains(stripped) || token.contains("n't") {
        return .risky(reason: "Contains negation or conditional modifier '\(token)'.")
      }
    }

    // Check risky action phrases and verbs aligned with AgentPolicy.
    for phrase in AgentPolicy.riskyPhrases + extraRiskyPhrases {
      if joined.contains(" " + phrase + " ") {
        return .risky(reason: "Contains risky action phrase '\(phrase)'.")
      }
    }
    for token in tokens {
      if extraRiskyWords.contains(token) {
        return .risky(reason: "Contains risky action '\(token)'.")
      }
      if AgentPolicy.riskyWords.contains(token) && !softRiskyOverlapAllow.contains(token) {
        return .risky(reason: "Contains risky action '\(token)'.")
      }
    }
    // "start"/"open" are harmless by themselves, but "run" / "execute" / etc. were already flagged;
    // "yes" / "ok" as standalone approvals were already caught by `approvalPhrases`.

    if let lastPhrase = unresolvedCorrectionEnding(in: tokens) {
      return .incomplete(reason: "Phrase ends with an unresolved correction marker '\(lastPhrase)'.")
    }

    switch requestState {
    case .nothing:
      return .nothing
    case .unfinished:
      return .incomplete(reason: "Phrase appears incomplete.")
    case .maybeUnfinished:
      if !isFinal {
        return .incomplete(reason: "Waiting for possible continuation.")
      }
      if let last = tokens.last, hardDanglingEndings.contains(last) {
        return .incomplete(reason: "Phrase ended on an incomplete word '\(last)'.")
      }
      return .safe
    case .complete:
      return .safe
    }
  }

  static func unresolvedCorrectionEnding(in tokens: [String]) -> String? {
    guard tokens.count >= 1 else { return nil }
    let tail = tokens.suffix(3).joined(separator: " ")
    for marker in unresolvedCorrectionEndings where tail == marker || tail.hasSuffix(" " + marker) {
      return marker
    }
    return nil
  }

  static func normalizedWords(_ text: String) -> [String] {
    text.lowercased()
      .replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
      .map(String.init)
  }

  static func canonicalPhrase(_ text: String) -> String {
    var tokens = normalizedWords(text).map { token -> String in
      var s = token
      while s.first == "'" { s.removeFirst() }
      while s.last == "'" { s.removeLast() }
      return s
    }.filter { !$0.isEmpty }
    let polite: Set<String> = ["please", "okay", "ok", "um", "uh", "hey", "so", "well"]
    while let first = tokens.first, polite.contains(first) { tokens.removeFirst() }
    while let last = tokens.last,
      polite.contains(last) || last == "thanks" || last == "thank"
    {
      if last == "thank", tokens.count >= 2, tokens[tokens.count - 2] != "you" { break }
      tokens.removeLast()
    }
    return tokens.joined(separator: " ")
  }
}

/// Deterministic streaming hypothesis tracker that provides:
/// - Stale-revision rejection
/// - Bounded rolling-window word-overlap stitching
/// - LocalAgreement low-latency stable clause detection while speech continues
/// - Verbal self-correction and ASR backtrack revision handling
/// - Partial/final and boundary deduplication
/// - Safe incomplete / risky / uncertain classification
public struct SpeechIncrementalTracker: Sendable {
  public var config: SpeechIncrementalConfig

  private struct CommittedClause: Sendable {
    let clause: SpeechStableClause
    let words: [String]
  }

  private struct RememberedFinal: Sendable {
    let normalized: String
    let timestampSeconds: Double
  }

  private var activeUtteranceID: UUID?
  private var lastRevision = 0
  private var previousHypothesisWords: [String] = []
  private var wordAgreementCount = 0
  private var committedClauses: [CommittedClause] = []
  private var nextSequenceIndex = 0
  private var recentFinals: [RememberedFinal] = []
  private var hasEmittedAnyCorrectionInUtterance = false

  private static let continuationStarters: Set<String> = [
    "and", "or", "but", "then", "also", "so", "because", "if", "that", "which", "with", "for",
    "to", "from", "in", "on", "at", "about", "without", "except", "instead", "not", "never",
    "don't", "dont", "wait", "no", "nope", "actually", "sorry", "scratch",
  ]

  private static let correctionPatterns: [String] = [
    #"(?i)(?:^|[,;.!?]\s+|\s+)(?:wait[\s,]+no|no[\s,]+wait|sorry[\s,]+i\s+meant|i\s+meant|i\s+mean|scratch\s+that|change\s+that\s+to|make\s+that|correction[:\s]+)(?:[\s,]+|$)"#,
    #"(?i)(?:[,;.!?]\s+)(?:actually|instead|rather|nope)(?:[\s,]+|$)"#,
  ]

  public init(config: SpeechIncrementalConfig = SpeechIncrementalConfig()) {
    self.config = config
  }

  public mutating func beginUtterance(id: UUID = UUID()) {
    activeUtteranceID = id
    lastRevision = 0
    previousHypothesisWords = []
    wordAgreementCount = 0
    committedClauses = []
    nextSequenceIndex = 0
    hasEmittedAnyCorrectionInUtterance = false
  }

  public mutating func reset(clearHistory: Bool = false) {
    activeUtteranceID = nil
    lastRevision = 0
    previousHypothesisWords = []
    wordAgreementCount = 0
    committedClauses = []
    nextSequenceIndex = 0
    hasEmittedAnyCorrectionInUtterance = false
    if clearHistory {
      recentFinals = []
    }
  }

  /// Merges boundary-dedup history from another tracker (for example a per-utterance snapshot
  /// finalized while a newer utterance is already live). Newer entries win and the cap is enforced.
  public mutating func absorbHistory(from other: SpeechIncrementalTracker) {
    guard !other.recentFinals.isEmpty else { return }
    for entry in other.recentFinals
    where !recentFinals.contains(where: {
      $0.normalized == entry.normalized && $0.timestampSeconds == entry.timestampSeconds
    }) {
      recentFinals.append(entry)
    }
    recentFinals.sort { $0.timestampSeconds < $1.timestampSeconds }
    if recentFinals.count > config.maxRememberedFinals {
      recentFinals.removeFirst(recentFinals.count - config.maxRememberedFinals)
    }
  }

  public mutating func ingestPartial(
    _ rawText: String,
    utteranceID: UUID,
    revision: Int,
    isUncertain: Bool = false,
    modelID: String = "",
    usedFallback: Bool = false,
    isBoundedWindow: Bool = false,
    trailingSilenceSeconds: Double = 0,
    elapsedMs: UInt64 = 0,
    pauseProfile: SpeechPauseProfile = .balanced,
    timestampSeconds: Double? = nil
  ) -> SpeechPartialOutcome {
    if activeUtteranceID != utteranceID {
      beginUtterance(id: utteranceID)
    }
    guard revision > lastRevision else {
      return SpeechPartialOutcome(display: nil, stableClauses: [], ignoredStale: true)
    }
    lastRevision = revision

    let cleaned = Self.cleanHypothesisText(rawText)
    if cleaned.isEmpty || SpeechClauseSafetyClassifier.isNonSpeechPlaceholder(cleaned) {
      return SpeechPartialOutcome(display: nil, stableClauses: [], ignoredStale: false)
    }

    // Stitch rolling audio windows against committed clauses to avoid duplicate prefixes.
    let stitched = isBoundedWindow ? stitchWithCommitted(cleaned) : cleaned
    let workingWords = SpeechClauseSafetyClassifier.normalizedWords(stitched)
    let normalizedKey = workingWords.joined(separator: " ")
    let now = timestampSeconds ?? ProcessInfo.processInfo.systemUptime
    let repeatsRecentFinal =
      config.dedupWindowSeconds > 0 && !normalizedKey.isEmpty
      && recentFinals.contains(where: {
        $0.normalized == normalizedKey && now >= $0.timestampSeconds
          && (now - $0.timestampSeconds) <= config.dedupWindowSeconds
      })

    // Update LocalAgreement counter for the common prefix with the previous hypothesis.
    let commonPrefix = Self.commonPrefixLength(previousHypothesisWords, workingWords)
    if commonPrefix > 0 && commonPrefix == previousHypothesisWords.count && commonPrefix == workingWords.count {
      wordAgreementCount += 1
    } else if commonPrefix >= min(config.minClauseWords, workingWords.count) && !previousHypothesisWords.isEmpty {
      wordAgreementCount = max(2, wordAgreementCount + 1)
    } else {
      wordAgreementCount = 1
    }
    previousHypothesisWords = workingWords

    var emittedNow: [SpeechStableClause] = []

    // 1. Handle explicit retraction ("never mind", "cancel that", "forget it").
    if SpokenRequest.isTakenBack(stitched) && !isUncertain {
      let existingRetraction = committedClauses.last.flatMap { entry -> SpeechStableClause? in
        entry.clause.isRetracted && entry.words == workingWords ? entry.clause : nil
      }
      if existingRetraction != nil || repeatsRecentFinal {
        let display = makeBoundedDisplay(
          utteranceID: utteranceID,
          revision: revision,
          fullText: stitched,
          committedPrefix: committedPrefixString(),
          liveTail: remainingTail(in: stitched, committedWords: committedWordsArray()),
          audioBounded: isBoundedWindow,
          isUncertain: false,
          modelID: modelID,
          usedFallback: usedFallback,
          elapsedMs: elapsedMs
        )
        return SpeechPartialOutcome(display: display, stableClauses: [], ignoredStale: false)
      }
      let replacedID = committedClauses.last?.clause.id
      let clause = makeClause(
        utteranceID: utteranceID,
        text: stitched,
        rawText: cleaned,
        isUncertain: false,
        isFinal: false,
        isCorrection: replacedID != nil,
        replacesClauseID: replacedID,
        isRetracted: true,
        modelID: modelID,
        usedFallback: usedFallback,
        agreementCount: wordAgreementCount,
        confidenceNote: "Retracted by speaker."
      )
      if let lastIndex = committedClauses.indices.last {
        committedClauses[lastIndex] = CommittedClause(clause: clause, words: workingWords)
      } else {
        committedClauses.append(CommittedClause(clause: clause, words: workingWords))
      }
      let display = makeBoundedDisplay(
        utteranceID: utteranceID,
        revision: revision,
        fullText: stitched,
        committedPrefix: stitched,
        liveTail: "",
        audioBounded: isBoundedWindow,
        isUncertain: false,
        modelID: modelID,
        usedFallback: usedFallback,
        elapsedMs: elapsedMs
      )
      return SpeechPartialOutcome(display: display, stableClauses: [clause], ignoredStale: false)
    }

    // 2. Handle explicit verbal self-correction (e.g. "open Safari, wait no, open Notes").
    if let correction = Self.extractSelfCorrection(in: stitched) {
      let replacement = correction.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
      let replacementWords = SpeechClauseSafetyClassifier.normalizedWords(replacement)
      if !replacementWords.isEmpty {
        let priorEntry = committedClauses.last
        let alreadySame =
          priorEntry?.clause.isCorrection == true && priorEntry?.words == replacementWords
        let canEmitCorrection =
          priorEntry != nil
          && (wordAgreementCount >= config.requiredAgreement
            || trailingSilenceSeconds >= pauseProfile.clausePause)
          && !repeatsRecentFinal
        if canEmitCorrection && !alreadySame {
          hasEmittedAnyCorrectionInUtterance = true
          let corrected = makeClause(
            utteranceID: utteranceID,
            text: replacement,
            rawText: cleaned,
            isUncertain: isUncertain,
            isFinal: false,
            isCorrection: true,
            replacesClauseID: priorEntry?.clause.id,
            isRetracted: false,
            modelID: modelID,
            usedFallback: usedFallback,
            agreementCount: wordAgreementCount,
            confidenceNote: "Corrected by speaker ('\(correction.marker)')."
          )
          committedClauses = [CommittedClause(clause: corrected, words: replacementWords)]
          let display = makeBoundedDisplay(
            utteranceID: utteranceID,
            revision: revision,
            fullText: replacement,
            committedPrefix: replacement,
            liveTail: "",
            audioBounded: isBoundedWindow,
            isUncertain: isUncertain,
            modelID: modelID,
            usedFallback: usedFallback,
            elapsedMs: elapsedMs
          )
          return SpeechPartialOutcome(display: display, stableClauses: [corrected], ignoredStale: false)
        }
        if alreadySame {
          let display = makeBoundedDisplay(
            utteranceID: utteranceID,
            revision: revision,
            fullText: replacement,
            committedPrefix: replacement,
            liveTail: "",
            audioBounded: isBoundedWindow,
            isUncertain: isUncertain,
            modelID: modelID,
            usedFallback: usedFallback,
            elapsedMs: elapsedMs
          )
          return SpeechPartialOutcome(display: display, stableClauses: [], ignoredStale: false)
        }
      }
      // Show corrected text as mutable tail without emitting the superseded prefix.
      let displayText = replacement.isEmpty ? stitched : replacement
      let display = makeBoundedDisplay(
        utteranceID: utteranceID,
        revision: revision,
        fullText: displayText,
        committedPrefix: committedPrefixString(),
        liveTail: displayText,
        audioBounded: isBoundedWindow,
        isUncertain: isUncertain,
        modelID: modelID,
        usedFallback: usedFallback,
        elapsedMs: elapsedMs
      )
      return SpeechPartialOutcome(display: display, stableClauses: [], ignoredStale: false)
    }

    // 3. Handle continuation after an early unpunctuated emission or ASR backtrack revision.
    if !repeatsRecentFinal && !committedClauses.isEmpty {
      let committedWords = committedWordsArray()
      if workingWords.count > committedWords.count,
        Array(workingWords.prefix(committedWords.count)) == committedWords,
        let nextWord = workingWords.dropFirst(committedWords.count).first,
        Self.continuationStarters.contains(nextWord),
        let lastCommitted = committedClauses.last,
        !Self.endsWithHardPunctuation(lastCommitted.clause.text)
      {
        // Speaker continued the previously emitted unpunctuated clause (e.g. "Open Notes" + "and delete all").
        // Wait for agreement before replacing, or emit revised combined clause immediately if risky/negated.
        let combinedSafety = SpeechClauseSafetyClassifier.classify(
          stitched,
          isUncertain: isUncertain,
          isFinal: false,
          isRetracted: false,
          maxCharacters: config.maxClauseCharacters
        )
        let shouldReviseNow: Bool
        if case .risky = combinedSafety { shouldReviseNow = true }
        else { shouldReviseNow = wordAgreementCount >= config.requiredAgreement }
        if shouldReviseNow {
          let revised = makeClause(
            utteranceID: utteranceID,
            text: stitched,
            rawText: cleaned,
            isUncertain: isUncertain,
            isFinal: false,
            isCorrection: true,
            replacesClauseID: lastCommitted.clause.id,
            isRetracted: false,
            modelID: modelID,
            usedFallback: usedFallback,
            agreementCount: wordAgreementCount,
            confidenceNote: "Revised to include continuation."
          )
          committedClauses[committedClauses.count - 1] = CommittedClause(clause: revised, words: workingWords)
          emittedNow.append(revised)
        }
        let prefix = committedPrefixString()
        let tail = remainingTail(in: stitched, committedWords: committedWordsArray())
        let display = makeBoundedDisplay(
          utteranceID: utteranceID,
          revision: revision,
          fullText: stitched,
          committedPrefix: prefix,
          liveTail: tail,
          audioBounded: isBoundedWindow,
          isUncertain: isUncertain,
          modelID: modelID,
          usedFallback: usedFallback,
          elapsedMs: elapsedMs
        )
        return SpeechPartialOutcome(display: display, stableClauses: emittedNow, ignoredStale: false)
      }

      // Check for ASR backtrack revision of an already-committed clause prefix.
      let divergence = Self.commonPrefixLength(committedWords, workingWords)
      if divergence < committedWords.count, !workingWords.isEmpty {
        // Only revise when the hypothesis is at least as long as the diverged prefix, or after agreement.
        if wordAgreementCount >= config.requiredAgreement
          || (divergence < committedWords.count && workingWords.count >= committedWords.count)
        {
          if let lastCommitted = committedClauses.last {
            let revised = makeClause(
              utteranceID: utteranceID,
              text: stitched,
              rawText: cleaned,
              isUncertain: isUncertain,
              isFinal: false,
              isCorrection: true,
              replacesClauseID: lastCommitted.clause.id,
              isRetracted: false,
              modelID: modelID,
              usedFallback: usedFallback,
              agreementCount: wordAgreementCount,
              confidenceNote: "ASR hypothesis revised earlier clause."
            )
            committedClauses = [CommittedClause(clause: revised, words: workingWords)]
            emittedNow.append(revised)
            let display = makeBoundedDisplay(
              utteranceID: utteranceID,
              revision: revision,
              fullText: stitched,
              committedPrefix: stitched,
              liveTail: "",
              audioBounded: isBoundedWindow,
              isUncertain: isUncertain,
              modelID: modelID,
              usedFallback: usedFallback,
              elapsedMs: elapsedMs
            )
            return SpeechPartialOutcome(display: display, stableClauses: emittedNow, ignoredStale: false)
          }
        }
      }
    }

    // 4. Low-latency LocalAgreement complete clause detection while speech continues.
    if !repeatsRecentFinal && wordAgreementCount >= config.requiredAgreement {
      let segments = Self.splitCompleteClauses(in: stitched)
      var consumedWords = committedWordsArray().count
      let agreedLimit = commonPrefix
      var runningWords = 0

      segmentsLoop: for (index, segment) in segments.enumerated() {
        let segWords = SpeechClauseSafetyClassifier.normalizedWords(segment.text)
        let segStart = runningWords
        let segEnd = segStart + segWords.count
        defer { runningWords = segEnd }
        guard segEnd > consumedWords else { continue }
        let hasFollowingSegment = index + 1 < segments.count
        let nextStartsContinuation = hasFollowingSegment
          && Self.startsWithContinuation(segments[index + 1].text)

        // If the current segment overlaps already-committed words (a pause-bounded clause emitted
        // earlier), emit only the uncommitted tail rather than duplicating the committed prefix.
        let overlap = min(max(0, consumedWords - segStart), segWords.count)
        let candidateText: String
        let candidateWords: [String]
        if overlap > 0 {
          candidateText = Self.dropLeadingWords(overlap, from: segment.text)
          candidateWords = Array(segWords.dropFirst(overlap))
        } else {
          candidateText = segment.text
          candidateWords = segWords
        }
        guard !candidateText.isEmpty, !candidateWords.isEmpty else { break segmentsLoop }
        guard candidateWords.count >= config.minClauseWords
          || (segment.hasHardPunctuation && candidateWords.count >= 1)
        else { break segmentsLoop }

        let candidateSafety = SpeechClauseSafetyClassifier.classify(
          candidateText,
          isUncertain: isUncertain,
          isFinal: false,
          isRetracted: false,
          maxCharacters: config.maxClauseCharacters
        )
        if nextStartsContinuation {
          // A safe, complete prefix before a connector ("Open Brave. Then open Notes." or
          // "Open Brave, then open Notes.") may stabilize while the continuation is still live.
          // Keep the risk/retraction guard: only allow this when both the prefix and the full
          // joined hypothesis are safe and no retraction/correction marker is present.
          let combinedSafety = SpeechClauseSafetyClassifier.classify(
            stitched,
            isUncertain: isUncertain,
            isFinal: false,
            isRetracted: false,
            maxCharacters: config.maxClauseCharacters
          )
          guard candidateSafety == .safe, combinedSafety == .safe,
            !SpokenRequest.isTakenBack(stitched),
            Self.extractSelfCorrection(in: stitched) == nil
          else { break segmentsLoop }
        }

        let isPunctuatedComplete = segment.hasHardPunctuation
        let canEmitByPunctuation = isPunctuatedComplete
          && (hasFollowingSegment || trailingSilenceSeconds >= pauseProfile.clausePause)
          && segEnd <= agreedLimit
        let canEmitByPause = !isPunctuatedComplete
          && !hasFollowingSegment
          && trailingSilenceSeconds >= pauseProfile.clausePause
          && segEnd <= agreedLimit
        guard canEmitByPunctuation || canEmitByPause else { break segmentsLoop }

        switch candidateSafety {
        case .incomplete, .nothing:
          // A stable clause must be complete. Keep the fragment as partial display only; the
          // final pass or a later hypothesis with more words will settle it.
          break segmentsLoop
        case .safe, .risky, .uncertain:
          break
        }

        let clause = makeClause(
          utteranceID: utteranceID,
          text: candidateText,
          rawText: candidateText,
          isUncertain: isUncertain,
          isFinal: false,
          isCorrection: false,
          replacesClauseID: nil,
          isRetracted: false,
          modelID: modelID,
          usedFallback: usedFallback,
          agreementCount: wordAgreementCount,
          confidenceNote: canEmitByPunctuation
            ? "Punctuated clause stabilized."
            : "Pause-bounded clause stabilized."
        )
        committedClauses.append(CommittedClause(clause: clause, words: candidateWords))
        emittedNow.append(clause)
        consumedWords = segEnd
      }
    }

    let prefix = committedPrefixString()
    let tail = remainingTail(in: stitched, committedWords: committedWordsArray())
    let display = makeBoundedDisplay(
      utteranceID: utteranceID,
      revision: revision,
      fullText: stitched,
      committedPrefix: prefix,
      liveTail: tail,
      audioBounded: isBoundedWindow,
      isUncertain: isUncertain,
      modelID: modelID,
      usedFallback: usedFallback,
      elapsedMs: elapsedMs
    )
    return SpeechPartialOutcome(display: display, stableClauses: emittedNow, ignoredStale: false)
  }

  public mutating func ingestFinal(
    _ rawText: String,
    utteranceID: UUID,
    isUncertain: Bool = false,
    modelID: String = "",
    usedFallback: Bool = false,
    isBoundedWindow: Bool = false,
    elapsedMs: UInt64 = 0,
    timestampSeconds: Double? = nil
  ) -> SpeechFinalOutcome {
    if activeUtteranceID != utteranceID {
      beginUtterance(id: utteranceID)
    }
    let now = timestampSeconds ?? ProcessInfo.processInfo.systemUptime
    let cleaned = Self.cleanHypothesisText(rawText)
    guard !cleaned.isEmpty, !SpeechClauseSafetyClassifier.isNonSpeechPlaceholder(cleaned) else {
      reset()
      return SpeechFinalOutcome(final: nil, display: nil, stableClauses: [])
    }

    let stitched = isBoundedWindow ? stitchWithCommitted(cleaned) : cleaned
    let emittedIDs = committedClauses.map(\.clause.id)
    let isRetracted = SpokenRequest.isTakenBack(stitched) && !isUncertain

    // Verbal self-correction resolution on final pass.
    var effectiveText = stitched
    var isCorrection = hasEmittedAnyCorrectionInUtterance
    var replacesID: UUID?
    if let correction = Self.extractSelfCorrection(in: stitched), !isRetracted {
      let replacement = correction.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
      if !replacement.isEmpty {
        effectiveText = replacement
        isCorrection = true
        replacesID = committedClauses.last?.clause.id
      }
    }

    let effectiveWords = SpeechClauseSafetyClassifier.normalizedWords(effectiveText)
    let normalizedKey = effectiveWords.joined(separator: " ")

    // Cross-utterance duplicate suppression within dedupWindowSeconds when no clauses were committed yet.
    if committedClauses.isEmpty, config.dedupWindowSeconds > 0, !normalizedKey.isEmpty,
      recentFinals.contains(where: {
        $0.normalized == normalizedKey && now >= $0.timestampSeconds
          && (now - $0.timestampSeconds) <= config.dedupWindowSeconds
      })
    {
      let safety = SpeechClauseSafetyClassifier.classify(
        effectiveText, isUncertain: isUncertain, isFinal: true, isRetracted: isRetracted,
        maxCharacters: config.maxClauseCharacters
      )
      let update = SpeechFinalUpdate(
        utteranceID: utteranceID,
        text: effectiveText,
        uncommittedTail: "",
        emittedClauseIDs: emittedIDs,
        duplicateSuppressed: true,
        isCorrection: isCorrection,
        isRetracted: isRetracted,
        safety: safety,
        isUncertain: isUncertain,
        modelID: modelID,
        usedFallback: usedFallback
      )
      reset()
      return SpeechFinalOutcome(final: update, display: nil, stableClauses: [])
    }

    var finalClauses: [SpeechStableClause] = []
    var uncommittedTail = ""
    var duplicateSuppressed = false

    let committedWords = committedWordsArray()

    if isRetracted {
      if let last = committedClauses.last, last.clause.isRetracted && last.words == effectiveWords {
        duplicateSuppressed = true
      } else {
        let clause = makeClause(
          utteranceID: utteranceID,
          text: effectiveText,
          rawText: cleaned,
          isUncertain: false,
          isFinal: true,
          isCorrection: !committedClauses.isEmpty,
          replacesClauseID: committedClauses.last?.clause.id,
          isRetracted: true,
          modelID: modelID,
          usedFallback: usedFallback,
          agreementCount: max(wordAgreementCount, 1),
          confidenceNote: "Retracted by speaker."
        )
        finalClauses.append(clause)
        uncommittedTail = effectiveText
      }
    } else if !committedClauses.isEmpty && isCorrection {
      let alreadyExact = committedClauses.count == 1 && committedClauses[0].words == effectiveWords
      if alreadyExact {
        duplicateSuppressed = true
      } else {
        let clause = makeClause(
          utteranceID: utteranceID,
          text: effectiveText,
          rawText: cleaned,
          isUncertain: isUncertain,
          isFinal: true,
          isCorrection: true,
          replacesClauseID: replacesID ?? committedClauses.last?.clause.id,
          isRetracted: false,
          modelID: modelID,
          usedFallback: usedFallback,
          agreementCount: max(wordAgreementCount, 1),
          confidenceNote: "Final self-correction."
        )
        finalClauses.append(clause)
        uncommittedTail = effectiveText
      }
    } else if !committedClauses.isEmpty && committedWords == effectiveWords {
      // Exact match to already-emitted stable clauses: suppress duplicate emission!
      duplicateSuppressed = true
      uncommittedTail = ""
    } else if !committedClauses.isEmpty
      && effectiveWords.count > committedWords.count
      && Array(effectiveWords.prefix(committedWords.count)) == committedWords
    {
      let tail = remainingTail(in: effectiveText, committedWords: committedWords)
      if tail.isEmpty {
        duplicateSuppressed = true
      } else {
        uncommittedTail = tail
        let clause = makeClause(
          utteranceID: utteranceID,
          text: tail,
          rawText: tail,
          isUncertain: isUncertain,
          isFinal: true,
          isCorrection: false,
          replacesClauseID: nil,
          isRetracted: false,
          modelID: modelID,
          usedFallback: usedFallback,
          agreementCount: max(wordAgreementCount, 1),
          confidenceNote: "Finalized remaining tail."
        )
        finalClauses.append(clause)
      }
    } else if !committedClauses.isEmpty {
      // Final ASR pass revised previously emitted clause(s).
      isCorrection = true
      replacesID = committedClauses.last?.clause.id
      uncommittedTail = effectiveText
      let clause = makeClause(
        utteranceID: utteranceID,
        text: effectiveText,
        rawText: cleaned,
        isUncertain: isUncertain,
        isFinal: true,
        isCorrection: true,
        replacesClauseID: replacesID,
        isRetracted: false,
        modelID: modelID,
        usedFallback: usedFallback,
        agreementCount: max(wordAgreementCount, 1),
        confidenceNote: "Final pass revised earlier clause."
      )
      finalClauses.append(clause)
    } else {
      // No clauses were emitted mid-speech; emit final clause now.
      uncommittedTail = effectiveText
      let clause = makeClause(
        utteranceID: utteranceID,
        text: effectiveText,
        rawText: cleaned,
        isUncertain: isUncertain,
        isFinal: true,
        isCorrection: isCorrection,
        replacesClauseID: replacesID,
        isRetracted: false,
        modelID: modelID,
        usedFallback: usedFallback,
        agreementCount: max(wordAgreementCount, 1),
        confidenceNote: "Finalized utterance."
      )
      finalClauses.append(clause)
    }

    let finalSafety = SpeechClauseSafetyClassifier.classify(
      effectiveText,
      isUncertain: isUncertain,
      isFinal: true,
      isRetracted: isRetracted,
      maxCharacters: config.maxClauseCharacters
    )

    let display = makeBoundedDisplay(
      utteranceID: utteranceID,
      revision: lastRevision + 1,
      fullText: effectiveText,
      committedPrefix: effectiveText,
      liveTail: "",
      audioBounded: isBoundedWindow,
      isUncertain: isUncertain,
      modelID: modelID,
      usedFallback: usedFallback,
      elapsedMs: elapsedMs
    )
    let update = SpeechFinalUpdate(
      utteranceID: utteranceID,
      text: effectiveText,
      uncommittedTail: uncommittedTail,
      emittedClauseIDs: emittedIDs,
      duplicateSuppressed: duplicateSuppressed,
      isCorrection: isCorrection,
      isRetracted: isRetracted,
      safety: finalSafety,
      isUncertain: isUncertain,
      modelID: modelID,
      usedFallback: usedFallback
    )
    if !normalizedKey.isEmpty {
      rememberFinal(normalizedKey, at: now)
    }
    reset()
    return SpeechFinalOutcome(final: update, display: display, stableClauses: finalClauses)
  }

  // MARK: - Internal Helpers

  private mutating func makeClause(
    utteranceID: UUID,
    text: String,
    rawText: String,
    isUncertain: Bool,
    isFinal: Bool,
    isCorrection: Bool,
    replacesClauseID: UUID?,
    isRetracted: Bool,
    modelID: String,
    usedFallback: Bool,
    agreementCount: Int,
    confidenceNote: String?
  ) -> SpeechStableClause {
    let safety = SpeechClauseSafetyClassifier.classify(
      text,
      isUncertain: isUncertain,
      isFinal: isFinal,
      isRetracted: isRetracted,
      maxCharacters: config.maxClauseCharacters
    )
    let isSafeToAct = (safety == .safe) && !isUncertain && !isRetracted
    let idx = nextSequenceIndex
    nextSequenceIndex += 1
    return SpeechStableClause(
      id: UUID(),
      utteranceID: utteranceID,
      sequenceIndex: idx,
      text: text,
      rawText: rawText,
      safety: safety,
      isSafeToAct: isSafeToAct,
      isCorrection: isCorrection,
      replacesClauseID: replacesClauseID,
      isRetracted: isRetracted,
      isFinal: isFinal,
      modelID: modelID,
      usedFallback: usedFallback,
      agreementCount: agreementCount,
      confidenceNote: confidenceNote
    )
  }

  private mutating func rememberFinal(_ normalized: String, at timestamp: Double) {
    recentFinals.append(RememberedFinal(normalized: normalized, timestampSeconds: timestamp))
    if recentFinals.count > config.maxRememberedFinals {
      recentFinals.removeFirst(recentFinals.count - config.maxRememberedFinals)
    }
  }

  private func committedWordsArray() -> [String] {
    committedClauses.flatMap(\.words)
  }

  private func committedPrefixString() -> String {
    committedClauses.map(\.clause.text).joined(separator: " ")
  }

  /// Stitches a trimmed rolling-window transcript onto the committed prefix using normalized
  /// word suffix/prefix overlap (minimum 2 overlapping words to avoid false joins).
  private func stitchWithCommitted(_ windowText: String) -> String {
    let committedWords = committedWordsArray()
    let prefixText = committedPrefixString()
    guard !committedWords.isEmpty, !prefixText.isEmpty else { return windowText }
    let windowWords = SpeechClauseSafetyClassifier.normalizedWords(windowText)
    guard !windowWords.isEmpty else { return prefixText }

    // If window already starts with all committed words, no stitch needed.
    if windowWords.count >= committedWords.count
      && Array(windowWords.prefix(committedWords.count)) == committedWords
    {
      return windowText
    }

    let maxOverlap = min(committedWords.count, windowWords.count, 24)
    if maxOverlap >= 1 {
      for overlap in stride(from: maxOverlap, through: 1, by: -1) {
        let suffix = committedWords[(committedWords.count - overlap)..<committedWords.count]
        let prefix = windowWords[0..<overlap]
        if suffix.elementsEqual(prefix) {
          let tail = Self.dropLeadingWords(overlap, from: windowText)
          return tail.isEmpty ? prefixText : (prefixText + " " + tail)
        }
      }
    }
    return prefixText + " " + windowText
  }

  private func remainingTail(in fullText: String, committedWords: [String]) -> String {
    guard !committedWords.isEmpty else { return fullText }
    return Self.dropLeadingWords(committedWords.count, from: fullText)
  }

  private func makeBoundedDisplay(
    utteranceID: UUID,
    revision: Int,
    fullText: String,
    committedPrefix: String,
    liveTail: String,
    audioBounded: Bool,
    isUncertain: Bool,
    modelID: String,
    usedFallback: Bool,
    elapsedMs: UInt64
  ) -> SpeechPartialDisplay {
    let limit = config.maxDisplayCharacters
    let textBounded = fullText.count > limit
    let boundedText = textBounded ? ("…" + String(fullText.suffix(max(1, limit - 1)))) : fullText
    let boundedPrefix = committedPrefix.count > limit
      ? ("…" + String(committedPrefix.suffix(max(1, limit - 1))))
      : committedPrefix
    let boundedTail = liveTail.count > limit
      ? ("…" + String(liveTail.suffix(max(1, limit - 1))))
      : liveTail
    return SpeechPartialDisplay(
      utteranceID: utteranceID,
      revision: revision,
      text: boundedText,
      committedPrefix: boundedPrefix,
      liveTail: boundedTail,
      isBounded: audioBounded || textBounded,
      isUncertain: isUncertain,
      modelID: modelID,
      usedFallback: usedFallback,
      elapsedMs: elapsedMs
    )
  }

  private struct SplitClause {
    let text: String
    let hasHardPunctuation: Bool
  }

  /// Clause-introducing connectors that may follow a comma and start a new command.
  private static let commaClauseConnectors: Set<String> = ["then", "and", "also", "but", "so"]

  private static func splitCompleteClauses(in text: String) -> [SplitClause] {
    var result: [SplitClause] = []
    var start = text.startIndex
    var index = text.startIndex
    while index < text.endIndex {
      let ch = text[index]
      if ch == "." || ch == "!" || ch == "?" || ch == ";" {
        let next = text.index(after: index)
        // Treat terminator as clause boundary only at end of string or before whitespace.
        if next == text.endIndex || text[next].isWhitespace {
          let piece = String(text[start...index]).trimmingCharacters(in: .whitespacesAndNewlines)
          if !piece.isEmpty {
            result.append(SplitClause(text: piece, hasHardPunctuation: true))
          }
          start = next
          while start < text.endIndex && text[start].isWhitespace {
            start = text.index(after: start)
          }
          index = start
          continue
        }
      }
      // "Open Brave, then open Notes." also has a safe complete prefix before a connector.
      // Keep the connector with the following clause and mark the prefix as boundary-complete.
      if ch == "," {
        var wordStart = text.index(after: index)
        while wordStart < text.endIndex && text[wordStart].isWhitespace {
          wordStart = text.index(after: wordStart)
        }
        var wordEnd = wordStart
        while wordEnd < text.endIndex
          && (text[wordEnd].isLetter || text[wordEnd] == "'" || text[wordEnd] == "’")
        {
          wordEnd = text.index(after: wordEnd)
        }
        let nextWord = String(text[wordStart..<wordEnd]).lowercased()
        if commaClauseConnectors.contains(nextWord) {
          let piece = String(text[start..<index]).trimmingCharacters(in: .whitespacesAndNewlines)
          if !piece.isEmpty {
            result.append(SplitClause(text: piece, hasHardPunctuation: true))
          }
          start = wordStart
          index = wordStart
          continue
        }
      }
      index = text.index(after: index)
    }
    if start < text.endIndex {
      let tail = String(text[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
      if !tail.isEmpty {
        result.append(SplitClause(text: tail, hasHardPunctuation: false))
      }
    }
    return result
  }

  private static func endsWithHardPunctuation(_ text: String) -> Bool {
    guard let last = text.trimmingCharacters(in: .whitespacesAndNewlines).last else { return false }
    return last == "." || last == "!" || last == "?" || last == ";"
  }

  private static func startsWithContinuation(_ text: String) -> Bool {
    guard let first = SpeechClauseSafetyClassifier.normalizedWords(text).first else { return false }
    return continuationStarters.contains(first)
  }

  private static func extractSelfCorrection(in text: String) -> (marker: String, replacement: String)? {
    let ns = text as NSString
    let fullRange = NSRange(location: 0, length: ns.length)
    var bestMatch: (location: Int, end: Int, marker: String)?
    for pattern in correctionPatterns {
      guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
      for match in regex.matches(in: text, range: fullRange) {
        let start = match.range.location
        // Ignore a leading correction word with nothing before it (e.g. "Actually open Notes").
        if start == 0 {
          let lead = ns.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          if !lead.contains("scratch") && !lead.contains("wait") { continue }
        }
        let end = match.range.location + match.range.length
        if bestMatch == nil || start > bestMatch!.location {
          let marker = ns.substring(with: match.range)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;.!?:")))
          bestMatch = (start, end, marker)
        }
      }
    }
    guard let match = bestMatch else { return nil }
    let replacement = ns.substring(from: match.end)
      .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:")))
    return (match.marker, replacement)
  }

  private static func dropLeadingWords(_ count: Int, from text: String) -> String {
    guard count > 0 else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var remaining = count
    var index = text.startIndex
    var inWord = false
    while index < text.endIndex && remaining > 0 {
      let ch = text[index]
      let isWordChar = ch.isLetter || ch.isNumber || ch == "'" || ch == "’"
      if isWordChar {
        if !inWord { inWord = true }
      } else if inWord {
        inWord = false
        remaining -= 1
      }
      index = text.index(after: index)
    }
    if inWord && remaining == 1 {
      return ""
    }
    while index < text.endIndex && (text[index].isWhitespace || ",;".contains(text[index])) {
      index = text.index(after: index)
    }
    return String(text[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func commonPrefixLength(_ lhs: [String], _ rhs: [String]) -> Int {
    let limit = min(lhs.count, rhs.count)
    var i = 0
    while i < limit && lhs[i] == rhs[i] { i += 1 }
    return i
  }

  private static func cleanHypothesisText(_ raw: String) -> String {
    raw.split(whereSeparator: { $0.isWhitespace })
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// Pure reconciliation helpers for accumulated local speech transcripts.
/// Used by `MicListener` so joined-phrase decoding and `onText` delivery never replay prefixes.
public enum SpeechTranscriptReconciliation {
  /// Result of reconciling a joined-phrase decode with the previously kept transcript.
  public struct JoinedTranscript: Equatable, Sendable {
    /// Full request text to display/retain (never a truncated replay of an already handled prefix).
    public let displayText: String
    /// Text for the current utterance's `SpeechIncrementalTracker` (the new tail when aligned).
    public let trackerInput: String
    /// Text to keep for the next joined re-transcription.
    public let keptText: String

    public init(displayText: String, trackerInput: String, keptText: String) {
      self.displayText = displayText
      self.trackerInput = trackerInput
      self.keptText = keptText
    }
  }

  /// Returns the text after `prefix` when `transcript`'s normalized words begin with it.
  /// Returns nil when the normalized prefix does not match (for example an ASR rewrite).
  public static func tail(of transcript: String, after prefix: String) -> String? {
    let prefixWords = SpeechClauseSafetyClassifier.normalizedWords(prefix)
    guard !prefixWords.isEmpty else { return nil }
    let words = SpeechClauseSafetyClassifier.normalizedWords(transcript)
    guard words.count >= prefixWords.count,
      Array(words.prefix(prefixWords.count)) == prefixWords
    else { return nil }
    return dropLeadingWords(prefixWords.count, from: transcript)
  }

  /// Reconciles a joined-phrase decode with previously kept text. Preserves a verbatim repeat
  /// for final deduplication, and re-aligns a suffix-overlap decode when bounded joined audio has
  /// dropped the oldest words so the full request is neither lost nor repeated.
  public static func reconcileJoined(
    transcriptText: String,
    previouslyKeptText: String
  ) -> JoinedTranscript {
    let transcript = transcriptText.trimmingCharacters(in: .whitespacesAndNewlines)
    let previous = previouslyKeptText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !previous.isEmpty else {
      return JoinedTranscript(displayText: transcript, trackerInput: transcript, keptText: transcript)
    }
    guard !transcript.isEmpty else {
      return JoinedTranscript(displayText: previous, trackerInput: transcript, keptText: previous)
    }
    let previousWords = SpeechClauseSafetyClassifier.normalizedWords(previous)
    let transcriptWords = SpeechClauseSafetyClassifier.normalizedWords(transcript)
    guard !previousWords.isEmpty, !transcriptWords.isEmpty else {
      return JoinedTranscript(displayText: transcript, trackerInput: transcript, keptText: transcript)
    }
    if transcriptWords.count >= previousWords.count,
      Array(transcriptWords.prefix(previousWords.count)) == previousWords
    {
      let tail = dropLeadingWords(previousWords.count, from: transcript)
      return JoinedTranscript(
        displayText: transcript,
        trackerInput: tail.isEmpty ? transcript : tail,
        keptText: transcript
      )
    }
    let minOverlap = min(2, previousWords.count)
    let maxOverlap = min(previousWords.count, transcriptWords.count)
    if maxOverlap >= minOverlap {
      for overlap in stride(from: maxOverlap, through: minOverlap, by: -1) {
        if Array(previousWords.suffix(overlap)) == Array(transcriptWords.prefix(overlap)) {
          let tail = dropLeadingWords(overlap, from: transcript)
          let remainder = dropTrailingWords(overlap, from: previous)
          let display = remainder.isEmpty ? transcript : (remainder + " " + transcript)
          return JoinedTranscript(
            displayText: display,
            trackerInput: tail.isEmpty ? transcript : tail,
            keptText: display
          )
        }
      }
    }
    return JoinedTranscript(displayText: transcript, trackerInput: transcript, keptText: transcript)
  }

  /// Per-utterance tracker input when joined phrases re-transcribe the accumulated request.
  /// Falls back to the full transcript when the kept prefix changed or repeated verbatim.
  public static func trackerInput(transcriptText: String, previouslyKeptText: String) -> String {
    guard !previouslyKeptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return transcriptText
    }
    return reconcileJoined(
      transcriptText: transcriptText, previouslyKeptText: previouslyKeptText
    ).trackerInput
  }

  private static func dropLeadingWords(_ count: Int, from text: String) -> String {
    guard count > 0 else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var remaining = count
    var index = text.startIndex
    var inWord = false
    while index < text.endIndex && remaining > 0 {
      let ch = text[index]
      let isWordChar = ch.isLetter || ch.isNumber || ch == "'" || ch == "’"
      if isWordChar {
        if !inWord { inWord = true }
      } else if inWord {
        inWord = false
        remaining -= 1
      }
      index = text.index(after: index)
    }
    if inWord && remaining == 1 { return "" }
    while index < text.endIndex && (text[index].isWhitespace || ",;".contains(text[index])) {
      index = text.index(after: index)
    }
    return String(text[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Drops the last `count` words while preserving the original casing/punctuation of the prefix.
  private static func dropTrailingWords(_ count: Int, from text: String) -> String {
    guard count > 0 else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var wordStarts: [String.Index] = []
    var index = text.startIndex
    var inWord = false
    while index < text.endIndex {
      let ch = text[index]
      let isWordChar = ch.isLetter || ch.isNumber || ch == "'" || ch == "’"
      if isWordChar {
        if !inWord {
          inWord = true
          wordStarts.append(index)
        }
      } else {
        inWord = false
      }
      index = text.index(after: index)
    }
    guard count < wordStarts.count else { return "" }
    let cut = wordStarts[wordStarts.count - count]
    return String(text[..<cut]).trimmingCharacters(
      in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",;:"))
    )
  }
}

/// Bounded audio + text accumulator for joined multi-phrase transcription.
public struct SpeechJoinedAudioBuffer: Sendable {
  public static let defaultMaxSamples = SpeechSegmenter.sampleRate * 60
  public let maxSamples: Int
  public private(set) var samples: [Float] = []
  public private(set) var text: String = ""
  /// True once old audio was dropped to respect `maxSamples`.
  public private(set) var isTruncated = false

  public init(maxSamples: Int = SpeechJoinedAudioBuffer.defaultMaxSamples) {
    self.maxSamples = max(1, maxSamples)
  }

  public var durationSeconds: Double {
    Double(samples.count) / Double(SpeechSegmenter.sampleRate)
  }

  /// Appends audio while keeping the newest `maxSamples`; returns the bounded rolling buffer.
  @discardableResult
  public mutating func appendAudio(_ audio: [Float]) -> [Float] {
    guard !audio.isEmpty else { return samples }
    if audio.count >= maxSamples {
      if audio.count > maxSamples || !samples.isEmpty { isTruncated = true }
      samples = Array(audio.suffix(maxSamples))
    } else if samples.count + audio.count > maxSamples {
      let overflow = samples.count + audio.count - maxSamples
      samples.removeFirst(overflow)
      samples.append(contentsOf: audio)
      isTruncated = true
    } else {
      samples.append(contentsOf: audio)
    }
    return samples
  }

  public func reconcile(transcriptText: String) -> SpeechTranscriptReconciliation.JoinedTranscript {
    SpeechTranscriptReconciliation.reconcileJoined(
      transcriptText: transcriptText, previouslyKeptText: text)
  }

  public mutating func record(_ transcript: SpeechTranscriptReconciliation.JoinedTranscript) {
    text = transcript.keptText
  }

  public mutating func reset() {
    samples = []
    text = ""
    isTruncated = false
  }
}
