import Foundation

/// A user-facing validation failure for a steering directive.
enum AgentInputValidationError: Error, Equatable, Sendable {
  case invalid(String)

  var message: String {
    switch self {
    case .invalid(let message): message
    }
  }
}

/// Validates mid-task clauses and corrections before they enter a live agent session.
enum AgentInputValidator {
  private static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
    0x2066, 0x2067, 0x2068, 0x2069,
  ]

  static func validate(
    _ raw: String,
    source: AgentInputSource,
    requireCompleteClause: Bool?,
    maxLength: Int
  ) -> Result<String, AgentInputValidationError> {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .failure(.invalid("Instruction cannot be empty."))
    }
    guard raw.count <= maxLength else {
      return .failure(.invalid("Instruction must be \(maxLength) characters or fewer."))
    }
    for scalar in raw.unicodeScalars {
      if CharacterSet.newlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
        || bidiControls.contains(scalar.value)
      {
        return .failure(
          .invalid(
            "Instruction cannot contain line breaks, control characters, or bidirectional formatting."
          ))
      }
    }
    let enforceComplete = requireCompleteClause ?? (source == .voice)
    if enforceComplete {
      switch SpokenRequest.judge(trimmed) {
      case .nothing:
        return .failure(.invalid("No complete clause detected."))
      case .unfinished, .maybeUnfinished:
        return .failure(.invalid("Incomplete clause; wait until the instruction is finished."))
      case .complete:
        break
      }
    }
    return .success(trimmed)
  }
}

/// Bounded ring of processed steering input IDs to drop duplicate deliveries (for example repeated
/// finalized transcripts or double-submitted UI actions).
struct AgentInputDeduplicator: Sendable {
  private let maxIDs: Int
  private var seen: Set<UUID> = []
  private var order: [UUID] = []

  init(maxIDs: Int = 256) {
    self.maxIDs = max(1, maxIDs)
  }

  /// Returns true when `id` is new and records it; false when already processed.
  mutating func claim(_ id: UUID) -> Bool {
    guard seen.insert(id).inserted else { return false }
    order.append(id)
    if order.count > maxIDs {
      let evicted = order.removeFirst()
      seen.remove(evicted)
    }
    return true
  }

  mutating func reset() {
    seen.removeAll(keepingCapacity: true)
    order.removeAll(keepingCapacity: true)
  }
}

/// Tracks dispatched planned steps and completed one-shot side effects so retries, pauses,
/// planning races, or corrections never execute the same side effect twice on an unchanged screen.
struct AgentActionDeduplicator: Sendable {
  private static let maxEntries = 256
  private var dispatchedPlanSteps: Set<String> = []
  private var dispatchedOrder: [String] = []
  private var completedEffects: Set<String> = []
  private var completedOrder: [String] = []

  mutating func reset() {
    dispatchedPlanSteps.removeAll(keepingCapacity: true)
    dispatchedOrder.removeAll(keepingCapacity: true)
    completedEffects.removeAll(keepingCapacity: true)
    completedOrder.removeAll(keepingCapacity: true)
  }

  /// Returns true the first time `(runID, generation, batchIndex)` attempts dispatch.
  mutating func claimPlanStep(runID: Int, generation: UInt64, batchIndex: Int) -> Bool {
    let key = "\(runID):\(generation):\(batchIndex)"
    guard dispatchedPlanSteps.insert(key).inserted else { return false }
    dispatchedOrder.append(key)
    if dispatchedOrder.count > Self.maxEntries {
      dispatchedPlanSteps.remove(dispatchedOrder.removeFirst())
    }
    return true
  }

  static func effectFingerprint(
    for step: AgentStep,
    on screen: ScreenState,
    renderedScreen: String,
    afterTyping: Bool
  ) -> String? {
    guard step.isOneShotSideEffect(on: screen, afterTyping: afterTyping) else { return nil }
    let digest = fnv1a64(renderedScreen)
    let actionPart: String
    switch step {
    case .search(let query):
      actionPart = "search:\(query.lowercased())"
    case .url(let url):
      actionPart = "url:\(url.absoluteString)"
    case .type(let id, let text, let submit):
      let label = screen.control(id)?.label ?? ""
      actionPart = "type:\(id):\(label):\(submit):\(text)"
    case .press(let key):
      actionPart = "press:\(key.rawValue)"
    case .click(let id):
      let control = screen.control(id)
      actionPart = "click:\(id):\(control?.kind.rawValue ?? ""):\(control?.label ?? "")"
    default:
      actionPart = step.summary(on: screen)
    }
    return "\(screen.app)|\(screen.window)|\(digest)|\(actionPart)"
  }

  static func confirmedEffectFingerprint(
    for step: AgentStep,
    on screen: ScreenState,
    renderedScreen: String
  ) -> String {
    let digest = fnv1a64(renderedScreen)
    return "confirmed|\(screen.app)|\(screen.window)|\(digest)|\(step.summary(on: screen))"
  }

  func hasCompleted(fingerprint: String) -> Bool {
    completedEffects.contains(fingerprint)
  }

  mutating func recordCompleted(fingerprint: String) {
    guard completedEffects.insert(fingerprint).inserted else { return }
    completedOrder.append(fingerprint)
    if completedOrder.count > Self.maxEntries {
      completedEffects.remove(completedOrder.removeFirst())
    }
  }

  /// Deterministic 64-bit FNV-1a digest (stable across runs, avoids retaining raw screen text).
  static func fnv1a64(_ text: String) -> String {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in text.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01B3
    }
    return String(hash, radix: 16)
  }
}

/// Keeps session goal, steering directives, policy words, history, notes, and final prompt size
/// strictly bounded over long continuous sessions.
struct AgentBoundedContext: Sendable {
  let budget: AgentContextBudget
  private(set) var baseGoal: String
  private(set) var promptGoal: String
  private(set) var policyUserWords: String
  private(set) var directives: [AgentDirective] = []
  private(set) var history: [String] = []
  private(set) var notes: [String] = []
  private(set) var droppedHistoryCount = 0
  private(set) var droppedNotesCount = 0
  private(set) var droppedDirectiveCount = 0
  private(set) var lastEstimatedPromptCharacters = 0

  init(baseGoal: String = "", budget: AgentContextBudget = .default) {
    self.budget = budget
    let capped = Self.truncate(baseGoal, limit: budget.maxGoalCharacters)
    self.baseGoal = capped
    self.promptGoal = capped
    self.policyUserWords = Self.truncate(baseGoal, limit: budget.maxPolicyWordsCharacters)
  }

  mutating func reset(baseGoal: String, budget: AgentContextBudget) {
    self = AgentBoundedContext(baseGoal: baseGoal, budget: budget)
  }

  /// Effective active goal summary for UI display.
  var effectiveGoal: String {
    guard !directives.isEmpty else { return promptGoal }
    if let lastCorrectionIndex = directives.lastIndex(where: { $0.kind == .correction }) {
      let active = directives[lastCorrectionIndex...]
      guard let first = active.first else { return promptGoal }
      let addition = active.dropFirst().map { " — " + $0.text }.joined()
      return Self.appendKeepingHeadAndTail(
        first.text, addition: addition, limit: budget.maxGoalCharacters)
    }
    let addition = directives.map { " — " + $0.text }.joined()
    return Self.appendKeepingHeadAndTail(
      promptGoal, addition: addition, limit: budget.maxGoalCharacters)
  }

  /// Applies a validated directive.
  /// - `.appendClause`: appends user text to `policyUserWords`.
  /// - `.correction`: resets `policyUserWords` to the correction text (fail-closed so superseded
  ///   risky verbs like "send" or "delete" from before the correction never silently carry over).
  mutating func apply(_ directive: AgentDirective) {
    let trimmed = Self.truncate(directive.text, limit: budget.maxDirectiveCharacters)
    let stored = AgentDirective(
      id: directive.id,
      kind: directive.kind,
      source: directive.source,
      text: trimmed,
      revision: directive.revision,
      acceptedAt: directive.acceptedAt
    )
    directives.append(stored)
    while directives.count > budget.maxDirectives {
      directives.removeFirst()
      droppedDirectiveCount += 1
    }
    switch stored.kind {
    case .appendClause:
      policyUserWords = Self.appendBounded(
        policyUserWords,
        line: stored.text,
        limit: budget.maxPolicyWordsCharacters
      )
    case .correction:
      policyUserWords = Self.truncate(stored.text, limit: budget.maxPolicyWordsCharacters)
    }
  }

  /// Records a user's answer to a non-visual `ask` step. Only the user's reply enters `policyUserWords`.
  mutating func recordAnswer(question: String, reply: String) {
    let line = "User's answer to \"\(ScreenState.clean(question, 200))\": " + reply
    promptGoal = Self.appendKeepingHeadAndTail(
      promptGoal,
      addition: "\n" + line,
      limit: budget.maxGoalCharacters
    )
    policyUserWords = Self.appendBounded(
      policyUserWords,
      line: reply,
      limit: budget.maxPolicyWordsCharacters
    )
    appendHistory("You asked: \(question)")
  }

  mutating func appendHistory(_ line: String) {
    let bounded = Self.truncate(line, limit: budget.maxHistoryEntryCharacters)
    history.append(bounded)
    while history.count > budget.maxHistoryEntries {
      history.removeFirst()
      droppedHistoryCount += 1
    }
  }

  mutating func appendNote(_ line: String) {
    guard budget.maxNotes > 0 else {
      droppedNotesCount += 1
      return
    }
    let bounded = Self.truncate(line, limit: budget.maxNoteCharacters)
    notes.append(bounded)
    while notes.count > budget.maxNotes {
      notes.removeFirst()
      droppedNotesCount += 1
    }
  }

  mutating func buildUserPrompt(
    screen: ScreenState,
    renderedScreen: String,
    sites: [KnownSite],
    transientObservationNote: String? = nil
  ) -> String {
    var turnHistory = history
    if let transientObservationNote, !transientObservationNote.isEmpty {
      turnHistory.append(
        Self.truncate("Observation note: \(transientObservationNote)", limit: budget.maxHistoryEntryCharacters)
      )
      while turnHistory.count > budget.maxHistoryEntries {
        turnHistory.removeFirst()
      }
    }
    var turnNotes = notes
    var turnDirectives = directives
    var turnSites = sites
    var turnGoal = promptGoal
    var screenBody = renderedScreen
    var isScreenTrimmed = false
    let limit = budget.maxTotalPromptCharacters
    let screenMarker = "\n(screen truncated to fit context budget)\n"

    func render() -> String {
      let body = isScreenTrimmed ? screenBody + screenMarker : screenBody
      return AgentPrompt.user(
        goal: turnGoal,
        history: turnHistory,
        notes: turnNotes,
        screen: screen,
        text: body,
        sites: turnSites,
        directives: turnDirectives
      )
    }

    var prompt = render()
    while prompt.count > limit && !turnHistory.isEmpty {
      turnHistory.removeFirst()
      prompt = render()
    }
    while prompt.count > limit && !turnNotes.isEmpty {
      turnNotes.removeFirst()
      prompt = render()
    }
    // Preserve the latest authoritative directive whenever possible.
    while prompt.count > limit && turnDirectives.count > 1 {
      turnDirectives.removeFirst()
      prompt = render()
    }
    while prompt.count > limit && !turnSites.isEmpty {
      turnSites.removeLast()
      prompt = render()
    }

    if prompt.count > limit, !screenBody.isEmpty {
      var body = screenBody
      isScreenTrimmed = true
      for _ in 0..<12 {
        screenBody = body
        prompt = render()
        guard prompt.count > limit else { break }
        let overflow = prompt.count - limit
        let target = max(0, body.count - overflow - screenMarker.count - 8)
        if target >= body.count { break }
        body = target == 0 ? "" : Self.truncate(body, limit: target)
      }
      screenBody = body
      prompt = render()
    }

    if prompt.count > limit, turnGoal.count > 1 {
      // A custom budget can be tighter than the configured per-field caps: shrink the displayed
      // goal locally without mutating the stored session goal.
      var goal = turnGoal
      for _ in 0..<12 {
        prompt = render()
        guard prompt.count > limit else { break }
        let overflow = prompt.count - limit
        let target = max(1, goal.count - overflow - 8)
        if target >= goal.count { break }
        goal = Self.truncate(goal, limit: target)
        turnGoal = goal
        if goal.count <= 1 { break }
      }
      prompt = render()
    }

    if prompt.count > limit, let newest = turnDirectives.last, newest.text.count > 1 {
      var directive = newest
      for _ in 0..<12 {
        prompt = render()
        guard prompt.count > limit else { break }
        let overflow = prompt.count - limit
        let target = max(1, directive.text.count - overflow - 8)
        if target >= directive.text.count { break }
        directive = AgentDirective(
          id: newest.id,
          kind: newest.kind,
          source: newest.source,
          text: Self.truncate(directive.text, limit: target),
          revision: newest.revision,
          acceptedAt: newest.acceptedAt)
        turnDirectives[turnDirectives.count - 1] = directive
        if directive.text.count <= 1 { break }
      }
      prompt = render()
    }

    if prompt.count > limit {
      // Extreme custom budgets: keep bounded head and newest tail (latest directive/reply contract).
      if limit <= 1 {
        prompt = Self.truncate(prompt, limit: limit)
      } else {
        let headCount = max(0, limit / 3)
        let tailCount = max(0, limit - headCount - 1)
        prompt =
          String(prompt.prefix(headCount)) + "…" + String(prompt.suffix(tailCount))
        if prompt.count > limit { prompt = Self.truncate(prompt, limit: limit) }
      }
    }

    lastEstimatedPromptCharacters = prompt.count
    return prompt
  }

  func stats(pendingDirectiveCount: Int = 0) -> AgentContextStats {
    AgentContextStats(
      goalCharacters: promptGoal.count,
      historyCount: history.count,
      droppedHistoryCount: droppedHistoryCount,
      notesCount: notes.count,
      droppedNotesCount: droppedNotesCount,
      directiveCount: directives.count + pendingDirectiveCount,
      droppedDirectiveCount: droppedDirectiveCount,
      approvedWordsCharacters: policyUserWords.count,
      totalPromptBudgetCharacters: budget.maxTotalPromptCharacters,
      estimatedPromptCharacters: lastEstimatedPromptCharacters
    )
  }

  static func truncate(_ text: String, limit: Int) -> String {
    guard limit > 0 else { return "" }
    guard text.count > limit else { return text }
    if limit == 1 { return "…" }
    return String(text.prefix(limit - 1)) + "…"
  }

  private static func appendBounded(_ existing: String, line: String, limit: Int) -> String {
    guard limit > 0 else { return "" }
    let combined = existing.isEmpty ? line : existing + "\n" + line
    guard combined.count > limit else { return combined }
    return String(combined.suffix(limit))
  }

  private static func appendKeepingHeadAndTail(
    _ existing: String,
    addition: String,
    limit: Int
  ) -> String {
    guard limit > 0 else { return "" }
    let combined = existing + addition
    guard combined.count > limit else { return combined }
    if addition.count >= limit - 2 {
      return "…" + String(addition.suffix(limit - 1))
    }
    let headBudget = max(1, limit - addition.count - 1)
    return String(existing.prefix(headBudget)) + "…" + addition
  }
}
