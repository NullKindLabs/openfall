import Foundation

/// One control the agent may address by id. Ids are valid for one observation only.
public struct ScreenControl: Equatable, Sendable {
  public enum Kind: String, Sendable {
    case button, link, field, area, checkbox, radio, menu, tab, item
  }
  public let id: Int
  public let kind: Kind
  public let label: String
  public let value: String
  public let isSecure: Bool
  /// The address or search field of a browser's own toolbar, never one inside a page.
  public let isAddressBar: Bool
  /// Part of the browser itself, such as its find bar. No page can read it.
  public let isBrowserUI: Bool
  /// The page itself says this is a search field.
  public let isSearch: Bool
  public init(
    id: Int, kind: Kind, label: String, value: String = "", isSecure: Bool = false,
    isAddressBar: Bool = false, isBrowserUI: Bool = false, isSearch: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.label = label
    self.value = value
    self.isSecure = isSecure
    self.isAddressBar = isAddressBar
    self.isBrowserUI = isBrowserUI
    self.isSearch = isSearch
  }
  public var acceptsText: Bool { kind == .field || kind == .area }
}

public enum ScreenLine: Equatable, Sendable {
  case control(ScreenControl)
  case text(String)
}

/// What is visible in the front window, in reading order.
public struct ScreenState: Equatable, Sendable {
  public let app: String
  public let window: String
  public let isBrowser: Bool
  public let lines: [ScreenLine]
  /// The lines in view, when the page has more than that.
  public let inView: Range<Int>?
  public init(
    app: String, window: String, isBrowser: Bool = false, lines: [ScreenLine],
    inView: Range<Int>? = nil
  ) {
    self.inView = inView
    self.app = app
    self.window = window
    self.isBrowser = isBrowser
    self.lines = lines
  }
  public var controls: [ScreenControl] {
    lines.compactMap { if case .control(let control) = $0 { control } else { nil } }
  }
  public func control(_ id: Int) -> ScreenControl? {
    for case .control(let control) in lines where control.id == id { return control }
    return nil
  }
  /// True when both show the same controls under the same ids, whatever text or values changed.
  func hasSameControls(as other: ScreenState) -> Bool {
    guard app == other.app, window == other.window else { return false }
    let (mine, theirs) = (controls, other.controls)
    return mine.count == theirs.count
      && zip(mine, theirs).allSatisfy {
        $0.id == $1.id && $0.kind == $1.kind && $0.label == $1.label && $0.isSecure == $1.isSecure
      }
  }

  static let maxCharacters = 18_000

  /// The screen as the model reads it. Values of secure fields never appear.
  ///
  /// A page that fits is given whole. Of a longer one, what is in view comes first, and scrolling
  /// moves on from there. Written in one pass that stops at the limit: long pages have thousands of
  /// lines, and only the first few hundred are ever sent.
  public var rendered: String {
    var page = Page()
    write(lines[...], to: &page)
    if page.isOver, let inView, inView.lowerBound > 0, inView.upperBound <= lines.count {
      page = Page()
      _ = page.add("(more above, scroll up to see it)")
      write(lines[inView.lowerBound...], to: &page)
    }
    return page.text.isEmpty ? "(nothing readable)" : page.text
  }

  /// Rows up to the limit, counted as they are added.
  private struct Page {
    var text = ""
    var count = 0
    /// The rows with their line ends are more than fit.
    var isOver = false
    private var isFull = false
    init() { text.reserveCapacity(4096) }
    /// False once nothing more fits.
    mutating func add(_ row: String) -> Bool {
      guard !isFull else { return false }
      let length = ScreenState.length(row)
      if count + length + 1 > ScreenState.maxCharacters { isOver = true }
      guard count + length <= ScreenState.maxCharacters else {
        text += "(more below, scroll to see it)\n"
        isFull = true
        return false
      }
      text += row
      text += "\n"
      count += length + 1
      return true
    }
  }

  private func write(_ lines: ArraySlice<ScreenLine>, to page: inout Page) {
    // Pages split a sentence into many pieces; neighbors become one line again.
    var text: String?
    var length = 0
    func flush() -> Bool {
      guard let whole = text else { return true }
      text = nil
      return page.add("- " + Self.clean(whole, 300))
    }
    for line in lines {
      switch line {
      case .text(let next):
        let more = Self.length(next)
        if let previous = text, length + more < 280 {
          text = previous + " " + next
          length = Self.length(text!)
        } else {
          guard flush() else { return }
          text = next
          length = more
        }
      case .control(let control):
        guard flush(), page.add(Self.row(control)) else { return }
      }
    }
    _ = flush()
  }

  private static func row(_ control: ScreenControl) -> String {
    var text = "[\(control.id)] \(control.kind.rawValue) \"\(clean(control.label, 100))\""
    if control.isAddressBar { text += " (address bar)" }
    if control.isSearch { text += " (search field)" }
    if control.isSecure {
      text += " (password, off limits)"
    } else if !control.value.isEmpty {
      text += " = \"\(clean(control.value, 120))\""
    }
    return text
  }

  /// `text.count`, without looking for grapheme clusters where there can be none.
  static func length(_ text: String) -> Int {
    var text = text
    let bytes: Int? = text.withUTF8 { bytes in
      // Of plain characters only a carriage return joins the next one.
      bytes.allSatisfy { $0 < 0x80 && $0 != 0x0D } ? bytes.count : nil
    }
    return bytes ?? text.count
  }

  /// One line without control characters or quotes, and at most `limit` characters long.
  public static func clean(_ text: String, _ limit: Int) -> String {
    var text = text
    // Most text is plain ASCII, where a byte is a character.
    let plain: String? = text.withUTF8 { bytes in
      var line: [UInt8] = []
      line.reserveCapacity(min(bytes.count, limit + 2))
      var hasGap = false
      for byte in bytes {
        guard byte < 0x80 else { return nil }
        if byte <= 0x20 || byte == 0x7F || byte == 0x22 {
          hasGap = !line.isEmpty
          continue
        }
        if hasGap { line.append(0x20) }
        hasGap = false
        line.append(byte)
        // What follows may still not be ASCII, but it is cut off either way.
        if line.count > limit { return String(decoding: line.prefix(limit - 1), as: UTF8.self) + "…" }
      }
      return String(decoding: line, as: UTF8.self)
    }
    if let plain { return plain }
    var flat = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      let isSpace =
        scalar.isASCII
        ? scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\""
        : CharacterSet.controlCharacters.contains(scalar)
      flat.append(isSpace ? " " : scalar)
    }
    let line = String(flat).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
  }
}

public enum AgentKey: String, CaseIterable, Sendable {
  case enter, escape, tab, up, down, left, right
  case newTab, closeTab, find, reload, back, address, new
}

public enum AgentStep: Equatable, Sendable {
  case open(String)
  case search(String)
  case url(URL)
  case click(Int)
  case type(id: Int, text: String, submit: Bool)
  case press(AgentKey)
  case scroll(String)
  case wait
  case answer(String)
  case ask(String)

  /// Acts on a control or the keyboard, so another such step may follow without a new decision.
  /// The rest end what one look at the screen is good for.
  var canFollow: Bool {
    switch self {
    case .click, .type, .press: true
    default: false
    }
  }

  /// True when repeating the exact same step on the unchanged screen risks a duplicate side effect
  /// (for example sending a message, deleting, paying, submitting a form, or navigating again).
  public func isOneShotSideEffect(on screen: ScreenState, afterTyping: Bool = false) -> Bool {
    switch self {
    case .search, .url:
      return true
    case .type(_, _, let submit):
      return submit
    case .press(.enter):
      return afterTyping
    case .click(let id):
      guard let control = screen.control(id), !control.acceptsText else { return false }
      return AgentPolicy.isRisky(control.label)
    default:
      return false
    }
  }

  /// A short line for the card and the model's history, resolved against the screen it was made for.
  public func summary(on screen: ScreenState) -> String {
    func name(_ id: Int) -> String {
      guard let control = screen.control(id) else { return "control \(id)" }
      let label = ScreenState.clean(control.label, 60)
      return label.isEmpty ? "unlabeled \(control.kind.rawValue)" : "“\(label)”"
    }
    switch self {
    case .open(let app): return "Open \(app)"
    case .search(let query): return "Search the web for “\(query)”"
    case .url(let url): return "Go to \(url.absoluteString)"
    case .click(let id): return "Click \(name(id))"
    case .type(let id, let text, let submit):
      return "Type “\(ScreenState.clean(text, 80))” in \(name(id))" + (submit ? " and press Return" : "")
    case .press(let key): return "Press \(key.rawValue)"
    case .scroll(let direction): return "Scroll \(direction)"
    case .wait: return "Wait for the screen"
    case .answer(let text): return text
    case .ask(let text): return text
    }
  }
}

/// The desktop as the loop sees it. Tests use a simulated one.
@MainActor public protocol AgentWorld: AnyObject {
  /// Resolves what the model called an app to one installed app.
  func resolveApp(_ name: String) -> String?
  func observe() async throws -> ScreenState
  /// Performs a step made for `screen`. Throws `Problem` when the target is gone or nothing was done.
  func perform(_ step: AgentStep, on screen: ScreenState) async throws
}

/// Coarse wait stage reported while a brain is preparing an inference reply.
public enum AgentInferenceStage: Equatable, Sendable {
  /// Waiting for credentials or an OAuth token refresh before the provider request starts.
  case loadingCredentials
  /// Credentials are ready; waiting for the provider to produce a reply.
  case awaitingProvider
}

/// Chooses the next step from a prompt. Tests use a scripted one.
public protocol AgentBrain: Sendable {
  func reply(system: String, user: String) async throws -> (String, tokens: Int)
  /// Called when a task starts, while the screen is read, to open the connection. Sends nothing of
  /// the task.
  func prepare() async
  /// Reports coarse wait stages while replying when the brain supports them.
  func reply(
    system: String,
    user: String,
    onStage: @escaping @Sendable (AgentInferenceStage) async -> Void
  ) async throws -> (String, tokens: Int)
}
extension AgentBrain {
  public func prepare() async {}
  public func reply(
    system: String,
    user: String,
    onStage: @escaping @Sendable (AgentInferenceStage) async -> Void
  ) async throws -> (String, tokens: Int) {
    try await reply(system: system, user: user)
  }
}
extension VisualAgentBrain {
  public func reply(
    system: String,
    user: String,
    visualFrame: AuthorizedVisualFrame,
    onStage: @escaping @Sendable (AgentInferenceStage) async -> Void
  ) async throws -> (String, tokens: Int) {
    try await reply(system: system, user: user, visualFrame: visualFrame)
  }
}

/// Where a steering directive or clause originated.
public enum AgentInputSource: String, Equatable, Sendable {
  case typed
  case voice
  case system
}

/// How a mid-task directive modifies an active agent session.
public enum AgentSteerKind: String, Equatable, Sendable {
  /// Appends a complete follow-up clause without dropping preserved approvals or questions.
  case appendClause
  /// Corrects or redirects the active task: interrupts in-flight planning, drops stale queued steps,
  /// invalidates any stale unexecuted action approval (never visual consent), and re-plans.
  case correction
}

/// One validated mid-task user directive accepted by an agent session.
public struct AgentDirective: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let kind: AgentSteerKind
  public let source: AgentInputSource
  public let text: String
  public let revision: Int
  public let acceptedAt: Date

  public init(
    id: UUID,
    kind: AgentSteerKind,
    source: AgentInputSource,
    text: String,
    revision: Int,
    acceptedAt: Date = Date()
  ) {
    self.id = id
    self.kind = kind
    self.source = source
    self.text = text
    self.revision = revision
    self.acceptedAt = acceptedAt
  }
}

/// Synchronous result returned when steering, appending a clause, or submitting a session directive.
public enum AgentCommandResult: Equatable, Sendable {
  /// Accepted into the active session. `interruptedPlanning` is true when an in-flight model call was cancelled.
  case accepted(directiveID: UUID, revision: Int, interruptedPlanning: Bool)
  /// Dropped because a directive with the same `id` was already processed in this session.
  case ignoredDuplicate(id: UUID)
  /// Ignored because no session is currently active.
  case ignoredInactive
  /// Rejected by validation (empty, incomplete clause, over-length, control/bidi characters, etc.).
  case rejected(String)
}

/// Fine-grained session phase preserving compatibility with `AgentLoop.State`.
public enum AgentSessionPhase: Equatable, Sendable {
  case idle
  case thinking
  /// Waiting for credential resolution or refresh before contacting the provider.
  case loadingCredentials
  /// Credentials are available and the provider reply is pending.
  case awaitingProvider
  case acting
  case paused(reason: String, waitingForUser: Bool)
  case confirming(id: UUID, step: String, reason: String)
  case asking(id: UUID, text: String, isVisualConsent: Bool)
  case finished(String)
  case stopped(String)

  public var isActive: Bool {
    switch self {
    case .thinking, .loadingCredentials, .awaitingProvider, .acting, .paused, .confirming, .asking:
      true
    case .idle, .finished, .stopped: false
    }
  }
}

/// Character and entry budgets enforced by `AgentBoundedContext`.
public struct AgentContextBudget: Equatable, Sendable {
  public var maxGoalCharacters: Int
  public var maxDirectiveCharacters: Int
  public var maxDirectives: Int
  public var maxHistoryEntries: Int
  public var maxHistoryEntryCharacters: Int
  public var maxNotes: Int
  public var maxNoteCharacters: Int
  public var maxPolicyWordsCharacters: Int
  public var maxTotalPromptCharacters: Int

  public static let `default` = AgentContextBudget()

  public init(
    maxGoalCharacters: Int = 2_000,
    maxDirectiveCharacters: Int = 1_000,
    maxDirectives: Int = 12,
    maxHistoryEntries: Int = 20,
    maxHistoryEntryCharacters: Int = 400,
    maxNotes: Int = 12,
    maxNoteCharacters: Int = 600,
    maxPolicyWordsCharacters: Int = 4_000,
    maxTotalPromptCharacters: Int = 30_000
  ) {
    self.maxGoalCharacters = max(120, maxGoalCharacters)
    self.maxDirectiveCharacters = max(1, maxDirectiveCharacters)
    self.maxDirectives = max(1, maxDirectives)
    self.maxHistoryEntries = max(1, maxHistoryEntries)
    self.maxHistoryEntryCharacters = max(80, maxHistoryEntryCharacters)
    self.maxNotes = max(0, maxNotes)
    self.maxNoteCharacters = max(40, maxNoteCharacters)
    self.maxPolicyWordsCharacters = max(200, maxPolicyWordsCharacters)
    self.maxTotalPromptCharacters = max(1_000, maxTotalPromptCharacters)
  }
}

/// Privacy-safe bounded-context metrics (no raw prompts, screen contents, or user words).
public struct AgentContextStats: Equatable, Sendable {
  public let goalCharacters: Int
  public let historyCount: Int
  public let droppedHistoryCount: Int
  public let notesCount: Int
  public let droppedNotesCount: Int
  public let directiveCount: Int
  public let droppedDirectiveCount: Int
  public let approvedWordsCharacters: Int
  public let totalPromptBudgetCharacters: Int
  public let estimatedPromptCharacters: Int

  public static func empty(budget: AgentContextBudget = .default) -> AgentContextStats {
    AgentContextStats(
      goalCharacters: 0,
      historyCount: 0,
      droppedHistoryCount: 0,
      notesCount: 0,
      droppedNotesCount: 0,
      directiveCount: 0,
      droppedDirectiveCount: 0,
      approvedWordsCharacters: 0,
      totalPromptBudgetCharacters: budget.maxTotalPromptCharacters,
      estimatedPromptCharacters: 0
    )
  }
}

/// Coherent read-only snapshot of the active or most recent agent session for UI wiring.
public struct AgentSessionSnapshot: Equatable, Sendable {
  public let taskID: UUID
  /// Real interactive session UUID (distinct from the per-task `taskID`).
  public let sessionID: UUID?
  public let phase: AgentSessionPhase
  public let loopState: AgentLoop.State
  public let isPaused: Bool
  public let pausedReason: String?
  public let revision: Int
  public let planGeneration: UInt64
  public let pendingConfirmationID: UUID?
  public let pendingQuestionID: UUID?
  public let pendingVisualConsentID: UUID?
  public let queuedDirectiveCount: Int
  public let appliedDirectiveCount: Int
  /// Exact IDs of the applied directives retained in the session context, in application order.
  /// UI should match its own directive ID here instead of inferring completion from count changes.
  public let appliedDirectiveIDs: [UUID]
  public let discardedPlanCount: Int
  public let skippedDuplicateCount: Int
  public let contextStats: AgentContextStats
  public let baseGoal: String
  public let effectiveGoal: String
  public let grantedApps: [String]

  public init(
    taskID: UUID,
    sessionID: UUID? = nil,
    phase: AgentSessionPhase,
    loopState: AgentLoop.State,
    isPaused: Bool,
    pausedReason: String?,
    revision: Int,
    planGeneration: UInt64,
    pendingConfirmationID: UUID?,
    pendingQuestionID: UUID?,
    pendingVisualConsentID: UUID?,
    queuedDirectiveCount: Int,
    appliedDirectiveCount: Int,
    appliedDirectiveIDs: [UUID] = [],
    discardedPlanCount: Int,
    skippedDuplicateCount: Int,
    contextStats: AgentContextStats,
    baseGoal: String,
    effectiveGoal: String,
    grantedApps: [String]
  ) {
    self.taskID = taskID
    self.sessionID = sessionID
    self.phase = phase
    self.loopState = loopState
    self.isPaused = isPaused
    self.pausedReason = pausedReason
    self.revision = revision
    self.planGeneration = planGeneration
    self.pendingConfirmationID = pendingConfirmationID
    self.pendingQuestionID = pendingQuestionID
    self.pendingVisualConsentID = pendingVisualConsentID
    self.queuedDirectiveCount = queuedDirectiveCount
    self.appliedDirectiveCount = appliedDirectiveCount
    self.appliedDirectiveIDs = appliedDirectiveIDs
    self.discardedPlanCount = discardedPlanCount
    self.skippedDuplicateCount = skippedDuplicateCount
    self.contextStats = contextStats
    self.baseGoal = baseGoal
    self.effectiveGoal = effectiveGoal
    self.grantedApps = grantedApps
  }

  /// True when the exact directive `id` has been applied and is retained in the session context.
  public func hasAppliedDirective(_ id: UUID) -> Bool {
    appliedDirectiveIDs.contains(id)
  }
}
