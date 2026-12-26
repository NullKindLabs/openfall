import Foundation

/// Bounds and deduplication policy for `VoiceTurnBuffer`.
/// Every limit is clamped to a safe finite range so callers cannot grow the buffer without bound.
public struct VoiceTurnBufferConfig: Equatable, Sendable {
  /// Maximum characters retained in one conversational turn.
  public var maxCharacters: Int
  /// Maximum final transcript fragments retained in one conversational turn.
  public var maxFragments: Int
  /// Maximum recently accepted fragments remembered for exact-duplicate suppression.
  public var maxRememberedFragments: Int
  /// Maximum recently accepted normalized words remembered for overlap suppression.
  public var maxRememberedWords: Int
  /// Window in seconds for exact duplicate suppression (0 disables time-based history matching).
  public var dedupWindowSeconds: Double
  /// Minimum contiguous words required for textual overlap deduplication.
  public var minimumOverlapWords: Int

  public init(
    maxCharacters: Int = 1000,
    maxFragments: Int = 24,
    maxRememberedFragments: Int = 64,
    maxRememberedWords: Int = 160,
    dedupWindowSeconds: Double = 12.0,
    minimumOverlapWords: Int = 2
  ) {
    self.maxCharacters = max(32, min(4000, maxCharacters))
    self.maxFragments = max(1, min(64, maxFragments))
    self.maxRememberedFragments = max(8, min(256, maxRememberedFragments))
    self.maxRememberedWords = max(32, min(1024, maxRememberedWords))
    self.dedupWindowSeconds = dedupWindowSeconds.isFinite
      ? min(30.0, max(0.0, dedupWindowSeconds))
      : 12.0
    self.minimumOverlapWords = max(1, min(8, minimumOverlapWords))
  }
}

/// One accumulated conversational turn or an in-progress snapshot of one.
public struct VoiceTurn: Equatable, Sendable {
  public let text: String
  public let safety: SpeechClauseSafety
  public let fragmentCount: Int
  public let isComplete: Bool
  public let requiresReview: Bool
  public let isBusy: Bool
  /// True when the turn exceeded either `maxCharacters` or `maxFragments` and was bounded.
  public let wasTruncated: Bool

  public init(
    text: String,
    safety: SpeechClauseSafety,
    fragmentCount: Int,
    isComplete: Bool,
    requiresReview: Bool,
    isBusy: Bool,
    wasTruncated: Bool = false
  ) {
    self.text = text
    self.safety = safety
    self.fragmentCount = fragmentCount
    self.isComplete = isComplete
    self.requiresReview = requiresReview
    self.isBusy = isBusy
    self.wasTruncated = wasTruncated
  }

  /// True only when this turn is complete, safe, untruncated and does not need review.
  public var isSafeToDispatch: Bool {
    isComplete && !requiresReview && safety == .safe && !wasTruncated
  }
}

/// What the caller should do after feeding a final fragment or firing a timeout.
/// There is intentionally no error case: incomplete or ignored speech stays quiet.
public enum VoiceTurnAction: Equatable, Sendable {
  /// Nothing is buffered and nothing was emitted.
  case none
  /// An incomplete fragment is buffered. Wait for more speech; never dispatch on a timer.
  case wait
  /// The complete, safe turn is ready to dispatch.
  case dispatch
  /// The complete turn is risky, uncertain, or truncated and must be reviewed, never auto-run.
  case review
  /// Stop or cancellation cleared the buffered turn.
  case stopped
}

/// Result of ingesting one final fragment, timing out, or stopping the buffer.
public struct VoiceTurnOutcome: Equatable, Sendable {
  public let action: VoiceTurnAction
  public let turn: VoiceTurn?
  public let duplicateSuppressed: Bool

  public init(
    action: VoiceTurnAction,
    turn: VoiceTurn?,
    duplicateSuppressed: Bool = false
  ) {
    self.action = action
    self.turn = turn
    self.duplicateSuppressed = duplicateSuppressed
  }

  public var text: String { turn?.text ?? "" }
  public var safety: SpeechClauseSafety { turn?.safety ?? .nothing }
  public var fragmentCount: Int { turn?.fragmentCount ?? 0 }
  public var isComplete: Bool { turn?.isComplete ?? false }
  public var requiresReview: Bool { turn?.requiresReview ?? false }
  public var isBusy: Bool { turn?.isBusy ?? false }
  public var wasTruncated: Bool { turn?.wasTruncated ?? false }
  public var isSafeToDispatch: Bool {
    action == .dispatch && (turn?.isSafeToDispatch ?? false)
  }
}

/// Pure, bounded buffer that gathers final spoken fragments across idle and busy states into
/// one conversational turn.
///
/// - Incomplete fragments (for example "And then over there you need to." or "Search for.")
///   accumulate and return `.wait`; time passing never dispatches them or creates an error card.
/// - Complete safe turns return `.dispatch` once and clear the active turn.
/// - Risky, uncertain, or truncated turns preserve their classification and return `.review`;
///   risky material from an earlier fragment is never downgraded by a later safe fragment.
/// - Exact and suffix/prefix-overlapping transcripts are deduplicated without altering the
///   preserved wording (including spelled names such as `D-E-V-A-N-S-H`; spelling normalization
///   belongs to a separate component).
/// - `stop()` and recognized spoken stop phrases clear the active turn; `reset()` clears all state.
public struct VoiceTurnBuffer: Sendable {
  public var config: VoiceTurnBufferConfig

  private struct RememberedFragment: Sendable {
    let normalized: String
    let timestampSeconds: Double
  }

  private struct RememberedTurn: Sendable {
    let normalized: String
    let timestampSeconds: Double
  }

  private var activeText = ""
  private var activeFragmentCount = 0
  private var activeSafety: SpeechClauseSafety = .nothing
  private var activeRiskReason: String?
  private var activeUncertainReason: String?
  private var activeIsBusy = false
  private var activeFragments: [RememberedFragment] = []

  private var recentFragments: [RememberedFragment] = []
  private var recentTurnKeys: [RememberedTurn] = []
  private var recentWords: [String] = []
  private var lastCompletedTimestamp: Double?

  private static let stopPhrases: Set<String> = [
    "stop", "stop it", "stop listening", "stop windwake", "stop wind wake", "windwake stop",
    "wind wake stop", "stop openfall", "stop open fall", "openfall stop", "open fall stop",
    "cancel", "cancel that", "cancel request", "cancel that request", "never mind", "nevermind",
    "forget it",
  ]

  public init(config: VoiceTurnBufferConfig = VoiceTurnBufferConfig()) {
    self.config = config
  }

  public var isEmpty: Bool { activeText.isEmpty }
  public var text: String { activeText }
  public var fragmentCount: Int { activeFragmentCount }
  public var safety: SpeechClauseSafety { activeText.isEmpty ? .nothing : activeSafety }
  public var requiresReview: Bool {
    activeText.isEmpty ? false : Self.requiresReview(activeSafety)
  }
  /// Snapshot of the currently buffered incomplete turn, or nil when empty.
  public var snapshot: VoiceTurn? { activeTurn() }

  /// Ingests one finalized spoken fragment.
  ///
  /// - Parameters:
  ///   - rawText: Final transcript text for one spoken fragment. Partial hypotheses should not be
  ///     passed here; only final fragments are buffered.
  ///   - isUncertain: Whether the speech engine marked this transcript uncertain.
  ///   - busy: Whether the agent/task is currently busy when this fragment arrived. The buffer
  ///     accumulates identically while idle or busy and reports the flag on the outcome.
  ///   - timestampSeconds: Optional monotonic timestamp for deterministic dedup tests.
  @discardableResult
  public mutating func ingestFinal(
    _ rawText: String,
    isUncertain: Bool = false,
    busy: Bool = false,
    timestampSeconds: Double? = nil
  ) -> VoiceTurnOutcome {
    let now = Self.validTimestamp(timestampSeconds) ?? ProcessInfo.processInfo.systemUptime
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    let incomingWords = Self.normalizedWords(trimmed)
    guard !trimmed.isEmpty, !incomingWords.isEmpty else {
      return pendingOutcome()
    }

    let incomingKey = incomingWords.joined(separator: " ")
    if Self.stopPhrases.contains(Self.stopCanonical(incomingWords))
      || SpokenRequest.isTakenBack(trimmed)
    {
      return stop()
    }

    guard !SpeechClauseSafetyClassifier.isNonSpeechPlaceholder(trimmed),
      SpokenRequest.judge(trimmed) != .nothing
    else {
      return pendingOutcome()
    }

    // Exact repeats while a turn is buffered or shortly after it completed never accumulate twice.
    if activeFragments.contains(where: {
      $0.normalized == incomingKey && withinDedupWindow($0.timestampSeconds, now: now)
    }) || recentFragments.contains(where: {
      $0.normalized == incomingKey && withinDedupWindow($0.timestampSeconds, now: now)
    }) || recentTurnKeys.contains(where: {
      $0.normalized == incomingKey && withinDedupWindow($0.timestampSeconds, now: now)
    }) || Self.normalizedWords(activeText).joined(separator: " ") == incomingKey
    {
      return pendingOutcome(duplicateSuppressed: true)
    }

    // Strip a repeated suffix/prefix overlap against the active turn plus recently emitted words.
    // Completed-turn overlap only applies inside the dedup window, so a deliberate repeat later
    // starts a fresh turn instead of being swallowed.
    var fragment = trimmed
    var fragmentWords = incomingWords
    let recentIsRelevant = lastCompletedTimestamp.map {
      withinDedupWindow($0, now: now)
    } ?? false
    let relevantRecentWords = recentIsRelevant ? recentWords : []
    let contextWords: [String]
    if activeText.isEmpty {
      contextWords = relevantRecentWords
    } else {
      contextWords = relevantRecentWords + Self.normalizedWords(activeText)
    }
    if let overlap = Self.overlapLength(
      context: contextWords,
      prefix: incomingWords,
      minimumWords: config.minimumOverlapWords,
      maxOverlap: min(config.maxRememberedWords, max(incomingWords.count, 1))
    ) {
      let deduplicated = Self.dropLeadingWords(overlap, from: trimmed)
      let deduplicatedWords = Self.normalizedWords(deduplicated)
      guard !deduplicated.isEmpty, !deduplicatedWords.isEmpty else {
        return pendingOutcome(duplicateSuppressed: true)
      }
      fragment = deduplicated
      fragmentWords = deduplicatedWords
    }

    let fragmentKey = fragmentWords.joined(separator: " ")
    if activeFragments.contains(where: {
      $0.normalized == fragmentKey && withinDedupWindow($0.timestampSeconds, now: now)
    }) {
      return pendingOutcome(duplicateSuppressed: true)
    }

    if SpeechClauseSafetyClassifier.isNonSpeechPlaceholder(fragment)
      || SpokenRequest.judge(fragment) == .nothing
    {
      return pendingOutcome()
    }

    let fragmentSafety = SpeechClauseSafetyClassifier.classify(
      fragment, isUncertain: false, isFinal: true, maxCharacters: config.maxCharacters)
    if case .nothing = fragmentSafety {
      return pendingOutcome()
    }

    let candidate = activeText.isEmpty ? fragment : activeText + " " + fragment
    let newFragmentCount = activeFragmentCount + 1
    let newFragment = RememberedFragment(normalized: fragmentKey, timestampSeconds: now)

    // Overflow never dispatches: keep only a bounded prefix and route the turn to review.
    if candidate.count > config.maxCharacters || newFragmentCount > config.maxFragments {
      let reason: String
      if candidate.count > config.maxCharacters {
        reason = "Conversation turn exceeded the maximum length of \(config.maxCharacters) characters."
      } else {
        reason = "Conversation turn exceeded the maximum of \(config.maxFragments) fragments."
      }
      let bounded = String(candidate.prefix(config.maxCharacters))
      let completeness = Self.completeness(of: bounded, maxCharacters: config.maxCharacters)
      let safety: SpeechClauseSafety
      if let risk = activeRiskReason {
        safety = .risky(reason: risk)
      } else {
        safety = .risky(reason: reason)
      }
      let turn = VoiceTurn(
        text: bounded,
        safety: safety,
        fragmentCount: newFragmentCount,
        isComplete: completeness.isComplete,
        requiresReview: true,
        isBusy: busy,
        wasTruncated: true
      )
      rememberCompleted(
        turnText: bounded,
        fragments: activeFragments + [newFragment],
        timestampSeconds: now
      )
      clearActive()
      return VoiceTurnOutcome(action: .review, turn: turn)
    }

    let candidateSafety = SpeechClauseSafetyClassifier.classify(
      candidate, isUncertain: false, isFinal: true, maxCharacters: config.maxCharacters)
    var riskReason = activeRiskReason
    if riskReason == nil, case .risky(let reason) = fragmentSafety {
      riskReason = reason
    }
    if riskReason == nil, case .risky(let reason) = candidateSafety {
      riskReason = reason
    }
    var uncertainReason = activeUncertainReason
    if uncertainReason == nil, isUncertain {
      uncertainReason = "Transcript uncertainty was flagged by the speech engine."
    }
    if uncertainReason == nil, case .uncertain(let reason) = candidateSafety {
      uncertainReason = reason
    }

    let completeness = Self.completeness(of: candidate, maxCharacters: config.maxCharacters)
    let safety: SpeechClauseSafety
    if let riskReason {
      safety = .risky(reason: riskReason)
    } else if let uncertainReason {
      safety = .uncertain(reason: uncertainReason)
    } else if !completeness.isComplete {
      safety = .incomplete(reason: completeness.reason ?? "Waiting for more speech.")
    } else {
      switch candidateSafety {
      case .safe:
        safety = .safe
      case .risky(let reason):
        safety = .risky(reason: reason)
      case .uncertain(let reason):
        safety = .uncertain(reason: reason)
      case .incomplete(let reason):
        safety = .incomplete(reason: reason)
      case .nothing:
        safety = .incomplete(reason: "Waiting for more speech.")
      }
    }

    if !completeness.isComplete {
      activeText = candidate
      activeFragmentCount = newFragmentCount
      activeSafety = safety
      activeRiskReason = riskReason
      activeUncertainReason = uncertainReason
      activeIsBusy = busy
      activeFragments.append(newFragment)
      return pendingOutcome()
    }

    let requiresReview = Self.requiresReview(safety) || safety != .safe
    let turn = VoiceTurn(
      text: candidate,
      safety: safety,
      fragmentCount: newFragmentCount,
      isComplete: true,
      requiresReview: requiresReview,
      isBusy: busy,
      wasTruncated: false
    )
    var fragments = activeFragments
    fragments.append(newFragment)
    rememberCompleted(turnText: candidate, fragments: fragments, timestampSeconds: now)
    clearActive()
    return VoiceTurnOutcome(
      action: requiresReview ? .review : .dispatch,
      turn: turn
    )
  }

  /// Advances a timer without adding speech. Incomplete turns stay `.wait` forever; time alone
  /// never dispatches a turn and never turns it into an error or review card.
  @discardableResult
  public mutating func timeout(after seconds: Double = 0) -> VoiceTurnOutcome {
    _ = seconds
    return pendingOutcome()
  }

  /// Clears the active buffered turn after a stop/cancellation signal.
  @discardableResult
  public mutating func stop() -> VoiceTurnOutcome {
    clearActive()
    return VoiceTurnOutcome(action: .stopped, turn: nil)
  }

  /// Clears the active turn and all deduplication history, restoring a fresh buffer.
  public mutating func reset() {
    clearActive()
    recentFragments.removeAll()
    recentTurnKeys.removeAll()
    recentWords.removeAll()
    lastCompletedTimestamp = nil
  }

  // MARK: - Helpers

  private struct Completeness {
    let isComplete: Bool
    let reason: String?
  }

  private func activeTurn() -> VoiceTurn? {
    guard !activeText.isEmpty else { return nil }
    return VoiceTurn(
      text: activeText,
      safety: activeSafety,
      fragmentCount: activeFragmentCount,
      isComplete: false,
      requiresReview: Self.requiresReview(activeSafety),
      isBusy: activeIsBusy,
      wasTruncated: false
    )
  }

  private func pendingOutcome(duplicateSuppressed: Bool = false) -> VoiceTurnOutcome {
    guard let turn = activeTurn() else {
      return VoiceTurnOutcome(action: .none, turn: nil, duplicateSuppressed: duplicateSuppressed)
    }
    return VoiceTurnOutcome(action: .wait, turn: turn, duplicateSuppressed: duplicateSuppressed)
  }

  private static func requiresReview(_ safety: SpeechClauseSafety) -> Bool {
    switch safety {
    case .risky, .uncertain: return true
    case .safe, .incomplete, .nothing: return false
    }
  }

  private static func completeness(of text: String, maxCharacters: Int) -> Completeness {
    let judge = SpokenRequest.judge(text)
    let classified = SpeechClauseSafetyClassifier.classify(
      text, isUncertain: false, isFinal: true, maxCharacters: maxCharacters)
    if case .incomplete(let reason) = classified {
      return Completeness(isComplete: false, reason: reason)
    }
    if judge != .complete {
      let reason: String
      switch judge {
      case .unfinished: reason = "Phrase appears incomplete."
      case .maybeUnfinished: reason = "Waiting for possible continuation."
      case .nothing: reason = "Nothing spoken yet."
      case .complete: reason = "Waiting for more speech."
      }
      return Completeness(isComplete: false, reason: reason)
    }
    return Completeness(isComplete: true, reason: nil)
  }

  private static func validTimestamp(_ timestamp: Double?) -> Double? {
    guard let timestamp, timestamp.isFinite else { return nil }
    return timestamp
  }

  private func withinDedupWindow(_ previous: Double, now: Double) -> Bool {
    guard config.dedupWindowSeconds > 0 else { return false }
    return now >= previous && (now - previous) <= config.dedupWindowSeconds
  }

  private mutating func rememberCompleted(
    turnText: String,
    fragments: [RememberedFragment],
    timestampSeconds: Double
  ) {
    let words = Self.normalizedWords(turnText)
    let key = words.joined(separator: " ")
    if !key.isEmpty {
      recentTurnKeys.append(RememberedTurn(normalized: key, timestampSeconds: timestampSeconds))
      if recentTurnKeys.count > config.maxRememberedFragments {
        recentTurnKeys.removeFirst(recentTurnKeys.count - config.maxRememberedFragments)
      }
    }
    recentFragments.append(contentsOf: fragments)
    if recentFragments.count > config.maxRememberedFragments {
      recentFragments.removeFirst(recentFragments.count - config.maxRememberedFragments)
    }
    recentWords.append(contentsOf: words)
    if recentWords.count > config.maxRememberedWords {
      recentWords.removeFirst(recentWords.count - config.maxRememberedWords)
    }
    lastCompletedTimestamp = timestampSeconds
  }

  private mutating func clearActive() {
    activeText = ""
    activeFragmentCount = 0
    activeSafety = .nothing
    activeRiskReason = nil
    activeUncertainReason = nil
    activeIsBusy = false
    activeFragments.removeAll()
  }

  private static func normalizedWords(_ text: String) -> [String] {
    text.lowercased()
      .replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
      .map(String.init)
  }

  private static func stopCanonical(_ words: [String]) -> String {
    var tokens = words
    while tokens.first == "please" { tokens.removeFirst() }
    while tokens.last == "please" { tokens.removeLast() }
    return tokens.joined(separator: " ")
  }

  private static func overlapLength(
    context: [String],
    prefix: [String],
    minimumWords: Int,
    maxOverlap: Int
  ) -> Int? {
    let limit = min(context.count, prefix.count, maxOverlap)
    guard limit > 0 else { return nil }
    for overlap in stride(from: limit, through: 1, by: -1) {
      let suffix = context[(context.count - overlap)..<context.count]
      let incoming = prefix[0..<overlap]
      guard suffix.elementsEqual(incoming) else { continue }
      if overlap >= minimumWords {
        return overlap
      }
      if overlap == 1, let token = prefix.first, token.count >= 4 {
        return overlap
      }
    }
    return nil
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
}
