import Foundation

/// How much room noise and how soft a voice the segmenter tolerates.
/// `.balanced` keeps the original Windwake tuning; `.quiet` catches soft speech;
/// `.noisy` tolerates louder rooms by ending phrases only well above the room's own noise.
public enum SpeechNoiseProfile: String, CaseIterable, Codable, Equatable, Sendable {
  case quiet
  case balanced
  case noisy

  public var label: String {
    switch self {
    case .quiet: "Quiet speech"
    case .balanced: "Balanced"
    case .noisy: "Noisy room"
    }
  }

  public var detail: String {
    switch self {
    case .quiet: "More sensitive for softly spoken or distant microphones."
    case .balanced: "Default tuning for everyday rooms and headsets."
    case .noisy: "Ignores more background noise before a phrase starts or ends."
    }
  }
}

/// Cuts a 16 kHz microphone stream into spoken phrases by loudness against the room's own noise.
/// Keeps nothing but a short run-up while nobody speaks.
public struct SpeechSegmenter: Sendable {
  public enum Event: Equatable, Sendable {
    case started
    case ended([Float])
    /// Too short to be speech, such as a click or a cough.
    case dropped
  }
  public static let sampleRate = 16_000
  static let frame = 320  // 20 ms
  static let runUp = 25  // 500 ms, so that the first word is whole
  static let longest = 1500  // 30 s

  /// The quiet that ends a phrase, in seconds. May change while someone speaks.
  public var pause: Double
  /// Room noise / quiet speech profile. Changing it keeps the learned noise floor.
  public var profile: SpeechNoiseProfile
  /// Boosts very quiet phrases before handing them to the local transcriber.
  public var boostsQuietSpeech: Bool

  private var quietFrames: Int { max(5, Int(pause / 0.02)) }
  private var pending: [Float] = []
  private var before: [[Float]] = []
  private var speech: [Float] = []
  private var noise: Float = -55
  private var loudRun = 0
  private var quietRun = 0
  private var loudTotal = 0
  public private(set) var isSpeaking = false
  /// 0 to 1, for a level display.
  public private(set) var level: Float = 0

  public init(
    pause: Double = 0.8,
    profile: SpeechNoiseProfile = .balanced,
    boostsQuietSpeech: Bool = true
  ) {
    self.pause = pause
    self.profile = profile
    self.boostsQuietSpeech = boostsQuietSpeech
  }

  private var loudFloor: Float {
    switch profile {
    case .quiet: -62
    case .balanced: -50
    case .noisy: -44
    }
  }
  private var loudOverNoise: Float {
    switch profile {
    case .quiet: 5
    case .balanced: 10
    case .noisy: 8
    }
  }
  private var endOverNoise: Float {
    switch profile {
    case .quiet: 4
    case .balanced: 7
    case .noisy: 6
    }
  }
  private var endFloor: Float {
    switch profile {
    case .quiet: -62
    case .balanced: -53
    case .noisy: -47
    }
  }
  private var onsetFrames: Int {
    profile == .quiet ? 3 : 4
  }
  private var minimumSpeechFrames: Int {
    profile == .quiet ? 8 : 10
  }

  /// Speech heard so far in the phrase that is currently in progress, including the run-up.
  /// Empty while nobody is speaking. Display/provisional transcription only.
  public var inProgressSamples: [Float] {
    isSpeaking ? speech : []
  }

  /// The learned room noise floor in dB, for diagnostics.
  public var noiseFloor: Float { noise }

  public mutating func process(_ samples: [Float]) -> [Event] {
    pending += samples
    var events: [Event] = []
    var start = 0
    while pending.count - start >= Self.frame {
      if let event = step(Array(pending[start..<start + Self.frame])) { events.append(event) }
      start += Self.frame
    }
    pending.removeFirst(start)
    return events
  }

  private mutating func step(_ frame: [Float]) -> Event? {
    var power: Float = 0
    for sample in frame where sample.isFinite { power += sample * sample }
    power /= Float(frame.count)
    let loudness = max(-90, 10 * log10(power + 1e-10))
    level = min(1, max(0, (loudness + 60) / 45))
    let isLoud = loudness > max(noise + loudOverNoise, loudFloor)
    if !isSpeaking {
      // Falls quickly to a quieter room, rises slowly, so speech does not count as noise.
      noise += (loudness - noise) * (loudness < noise ? 0.2 : 0.01)
      noise = min(noise, -25)
      before.append(frame)
      if before.count > Self.runUp { before.removeFirst() }
      loudRun = isLoud ? loudRun + 1 : max(0, loudRun - 1)
      guard loudRun >= onsetFrames else { return nil }
      isSpeaking = true
      speech = before.flatMap { $0 }
      before = []
      quietRun = 0
      loudTotal = loudRun
      return .started
    }
    speech += frame
    if isLoud { loudTotal += 1 }
    // Speech ends a little above where it began, or a loud room would never end it.
    quietRun = loudness > max(noise + endOverNoise, endFloor) ? 0 : quietRun + 1
    let isLong = speech.count >= Self.longest * Self.frame
    guard quietRun >= quietFrames || isLong else { return nil }
    let phrase = speech
    let wasSpeech = loudTotal >= minimumSpeechFrames
    // What stayed loud for 30 s is the room, not a person.
    if isLong { noise = min(-25, loudness) }
    isSpeaking = false
    speech = []
    loudRun = 0
    loudTotal = 0
    guard wasSpeech else { return .dropped }
    return .ended(boostsQuietSpeech ? Self.boostedQuietSpeech(phrase) : phrase)
  }

  /// Lifts very quiet speech toward a comfortable level for the local transcriber without
  /// touching normal-volume phrases. Never amplifies silence or non-finite samples.
  public static func boostedQuietSpeech(_ samples: [Float]) -> [Float] {
    var peak: Float = 0
    var energy: Float = 0
    var count = 0
    for sample in samples where sample.isFinite {
      let magnitude = abs(sample)
      if magnitude > peak { peak = magnitude }
      energy += sample * sample
      count += 1
    }
    guard count > 0, peak > 0.0005 else { return samples }
    let rms = (energy / Float(count)).squareRoot()
    let gainRMS = 0.08 / max(rms, 0.0001)
    let gainPeak = 0.55 / peak
    let gain = min(max(min(gainRMS, gainPeak), 1), 18)
    guard gain > 1.15 else { return samples }
    return samples.map { sample in
      guard sample.isFinite else { return 0 }
      return max(-1, min(1, sample * gain))
    }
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

  /// Matches any user-configured wake phrase at the start of a phrase first (with an optional
  /// greeting such as "hey", "hi", or "okay"), then falls back to the built-in Windwake/Openfall names.
  /// Returns what follows the wake phrase, empty when only the name was said, nil when none matched.
  public static func command(in text: String, customAliases: [String]) -> String? {
    if let custom = WakePhraseRules.command(in: text, customAliases: customAliases) {
      return custom
    }
    return command(in: text)
  }
}

/// One user-configured wake phrase. Stored locally in `WakeAliasStore`; never uploaded.
public struct WakePhraseAlias: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public var phrase: String
  public var isEnabled: Bool

  public init(id: UUID = UUID(), phrase: String, isEnabled: Bool = true) {
    self.id = id
    self.phrase = phrase
    self.isEnabled = isEnabled
  }
}

/// Validation and matching for custom wake phrases (multiple aliases supported).
public enum WakePhraseRules {
  public static let builtInAliases = ["Hey Windwake", "Hey Openfall"]
  public static let maxAliases = 8
  public static let minCharacterCount = 2
  public static let maxCharacterCount = 40
  public static let maxWordCount = 5
  private static let greetings: Set<String> = ["hey", "hi", "okay", "ok", "a", "hello"]

  /// Returns a clean single-space phrase, or nil when it is empty, too long, punctuation-heavy,
  /// or only a greeting.
  public static func normalizedPhrase(_ raw: String) -> String? {
    let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard collapsed.count >= minCharacterCount, collapsed.count <= maxCharacterCount else {
      return nil
    }
    var words: [String] = []
    var current = ""
    var sawLetterOrNumber = false
    for character in collapsed {
      if character.isLetter || character.isNumber {
        current.append(character)
        sawLetterOrNumber = true
      } else if character == "-" || character == "'" {
        guard !current.isEmpty else { return nil }
        current.append(character)
      } else if character == " " {
        if !current.isEmpty {
          words.append(current)
          current = ""
        }
      } else {
        return nil
      }
    }
    if !current.isEmpty { words.append(current) }
    guard sawLetterOrNumber, !words.isEmpty, words.count <= maxWordCount else { return nil }
    let lowered = words.map { $0.lowercased() }
    guard !lowered.allSatisfy(greetings.contains) else { return nil }
    return words.joined(separator: " ")
  }

  /// True when the phrase is one of the built-in Windwake/Openfall names (with or without greeting).
  public static func isBuiltInAlias(_ raw: String) -> Bool {
    let words = tokens(in: raw).map { $0.word.lowercased() }
    guard !words.isEmpty else { return false }
    let withoutGreeting = greetings.contains(words[0]) ? Array(words.dropFirst()) : words
    let joined = withoutGreeting.joined(separator: " ")
    return ["windwake", "wind wake", "openfall", "open fall"].contains(joined)
  }

  /// Returns what follows a custom alias at the start of `text`, nil when none matched.
  public static func command(in text: String, customAliases: [String]) -> String? {
    let aliases =
      customAliases
      .compactMap { normalizedPhrase($0) }
      .sorted { lhs, rhs in
        if lhs.count != rhs.count { return lhs.count > rhs.count }
        return lhs.lowercased() < rhs.lowercased()
      }
    guard !aliases.isEmpty else { return nil }
    let textTokens = tokens(in: text)
    guard !textTokens.isEmpty else { return nil }
    for alias in aliases {
      let aliasWords = tokens(in: alias).map { $0.word.lowercased() }
      guard !aliasWords.isEmpty, textTokens.count >= aliasWords.count else { continue }
      let start: Int?
      if matches(textTokens, aliasWords, at: 0) {
        start = 0
      } else if textTokens.count > aliasWords.count,
        greetings.contains(textTokens[0].word.lowercased()),
        matches(textTokens, aliasWords, at: 1)
      {
        start = 1
      } else {
        start = nil
      }
      guard let start else { continue }
      let lastIndex = start + aliasWords.count - 1
      var rest = text[textTokens[lastIndex].range.upperBound...]
      while let first = rest.first,
        first.isWhitespace || ",.!?:;-".contains(first)
      {
        rest = rest.dropFirst()
      }
      return String(rest)
    }
    return nil
  }

  struct Token {
    let word: String
    let range: Range<String.Index>
  }

  static func tokens(in text: String) -> [Token] {
    var result: [Token] = []
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      if character.isLetter || character.isNumber {
        let start = index
        var word = String(character)
        index = text.index(after: index)
        while index < text.endIndex {
          let next = text[index]
          guard next.isLetter || next.isNumber else { break }
          word.append(next)
          index = text.index(after: index)
        }
        result.append(Token(word: word, range: start..<index))
      } else {
        index = text.index(after: index)
      }
    }
    return result
  }

  private static func matches(_ textTokens: [Token], _ aliasWords: [String], at start: Int) -> Bool {
    guard start >= 0, start + aliasWords.count <= textTokens.count else { return false }
    for offset in 0..<aliasWords.count {
      if textTokens[start + offset].word.lowercased() != aliasWords[offset] { return false }
    }
    return true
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
