import Foundation

/// When the agent stops for the user's OK.
public struct Approvals: Equatable, Sendable {
  /// Before each new app, site and unusual step.
  public var everyday: Bool
  /// Before paying, and before sending, deleting or running something the request did not ask for.
  public var serious: Bool
  /// Skip the extra pointer question for drags and unnamed spots a person explicitly starts.
  /// Structural guards (blocked apps, password fields, cross-app drags) still refuse either way.
  public var pointer: Bool
  public init(everyday: Bool = false, serious: Bool = true, pointer: Bool = false) {
    self.everyday = everyday
    self.serious = serious
    self.pointer = pointer
  }
  public static let all = Approvals(everyday: true, serious: true, pointer: false)
}

/// A kind of step that is hard to undo.
private struct SeriousAction {
  /// What its buttons say.
  let labels: Set<String>
  /// What a request says when it wants this.
  let requests: Set<String>
}

extension AgentPolicy {
  private static let paying: Set<String> = [
    "buy", "pay", "payment", "purchase", "order", "checkout", "subscribe", "donate", "book",
    "reserve", "transfer",
  ]
  private static let sending = SeriousAction(
    labels: [
      "send", "submit", "post", "publish", "share", "reply", "tweet", "comment", "invite", "forward",
    ],
    requests: [
      "send", "submit", "post", "publish", "share", "reply", "respond", "tweet", "comment", "invite",
      "forward", "message", "text", "email", "mail", "tell", "ask",
    ])
  private static let actions: [SeriousAction] = [
    sending,
    SeriousAction(
      labels: [
        "delete", "remove", "erase", "trash", "discard", "uninstall", "empty", "overwrite", "wipe",
        "replace",
      ],
      requests: [
        "delete", "remove", "erase", "trash", "discard", "uninstall", "empty", "overwrite", "wipe",
        "replace", "clear", "clean",
      ]),
    SeriousAction(labels: ["reset"], requests: ["reset", "restore"]),
    SeriousAction(
      labels: [
        "run", "rerun", "re-run", "trigger", "retry", "execute", "deploy", "merge", "rollback",
        "release", "start", "restart", "stop", "kill",
      ],
      requests: [
        "run", "rerun", "trigger", "retry", "execute", "deploy", "merge", "rollback", "release",
        "start", "restart", "stop", "kill", "launch",
      ]),
    SeriousAction(
      labels: ["authorize", "approve", "grant", "install"],
      requests: ["authorize", "approve", "grant", "install", "allow", "update"]),
  ]
  /// Words that are as often a thing as an action: "the blog post", "a failed run".
  private static let nouns: Set<String> = [
    "post", "reply", "comment", "share", "run", "release", "merge", "start", "stop", "message",
    "text", "email", "mail", "tell", "ask", "update", "tweet", "trash", "empty", "clean", "clear",
    "forward", "trigger", "launch",
  ]
  private static let composing: Set<String> = [
    "write", "type", "enter", "fill", "draft", "compose", "create", "add", "translate", "rewrite",
    "answer", "put", "insert", "note",
  ]

  /// True when the request itself wants one of `verbs` done.
  static func wants(_ verbs: Set<String>, in goal: String) -> Bool {
    let parts = goal.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && !"',.;:\n".contains($0) }.map(String.init)
    let before: Set<String> = [
      "and", "then", "to", "please", "you", "just", "click", "press", "hit", "also", "now", "i",
    ]
    for (index, part) in parts.enumerated() {
      let word = part.trimmingCharacters(in: .punctuationCharacters)
      guard verbs.contains(word) else { continue }
      let previous = index > 0 ? parts[index - 1] : ""
      if ["don't", "not", "never", "without", "dont"].contains(previous) { continue }
      // "Tell me" and "ask me" want an answer, not a message to somebody.
      if ["tell", "ask", "text", "email", "message"].contains(word), index + 1 < parts.count,
        ["me", "us"].contains(parts[index + 1].trimmingCharacters(in: .punctuationCharacters))
      { continue }
      let isStart = previous.isEmpty || previous.last.map { ",.;:".contains($0) } == true
      if !nouns.contains(word) || isStart || before.contains(previous) { return true }
    }
    return false
  }

  /// `judge`, with the questions the user switched off left out. What is off limits stays so.
  public static func decide(
    _ step: AgentStep, on screen: ScreenState, goal: String, granted: Set<String>,
    known: [KnownSite] = [], approvals: Approvals
  ) -> Verdict {
    guard !approvals.everyday else {
      return judge(step, on: screen, goal: goal, granted: granted, known: known)
    }
    let verdict = judge(
      step, on: screen, goal: goal, granted: granted.union([screen.app]), known: known)
    if case .refuse = verdict { return verdict }
    switch step {
    case .url(let url):
      // Text from a page could leave the Mac inside an address, so nobody asks: it is not opened.
      if known.contains(where: { $0.url == url }) { return .allow }
      return url.query() != nil || SiteBook.acts(url)
        ? .refuse("Open the plain address of the site and use its own controls, or use \"search\".")
        : .allow
    case .click, .type, .press, .scroll:
      // The model has not been shown this app, so it would act blindly.
      guard granted.contains(screen.app) else {
        return .refuse("\(screen.app) is not part of this task yet. Open the app you need first.")
      }
    default: return .allow
    }
    if approvals.serious, let reason = seriousReason(step, on: screen, goal: goal) {
      return .confirm(reason)
    }
    return .allow
  }

  private static func isMessage(_ control: ScreenControl) -> Bool {
    !Set(words(control.label)).isDisjoint(with: ["message", "comment", "reply", "chat", "post", "email"])
  }

  static func seriousReason(_ step: AgentStep, on screen: ScreenState, goal: String) -> String? {
    switch step {
    case .click(let id):
      guard let control = screen.control(id), !control.acceptsText else { return nil }
      // Whole words only: a project called "BILLING-DEPLOY" deploys nothing.
      let label = control.label.lowercased().split(whereSeparator: \.isWhitespace)
        .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
      // What a control does is said at its start; a long name is a title.
      let said = Set(label.count > 4 ? Array(label.prefix(3)) : label)
      if control.kind == .link {
        // A link opens a page. Few do more, and they say so.
        guard label.count <= 4 else { return nil }
        if !said.isDisjoint(with: paying), !said.isDisjoint(with: ["now", "place", "confirm"]) {
          return "This may spend money."
        }
      } else if !said.isDisjoint(with: paying),
        said.isDisjoint(with: ["history", "details", "status", "number", "summary"])
      {
        return "This may spend money."
      }
      for action in actions where !said.isDisjoint(with: action.labels) {
        if !wants(action.requests, in: goal) {
          return "This may be hard to undo, and your request did not ask for it."
        }
      }
      return nil
    case .type(let id, let text, let submit):
      guard let control = screen.control(id), !control.isBrowserUI, !control.isAddressBar else {
        return nil
      }
      let isSearch =
        control.isSearch || !Set(words(control.label)).isDisjoint(with: ["search", "filter", "find"])
      let isOwn = comesFromGoal(text, goal: goal)
      if wants(sending.requests, in: goal) || (isOwn && !(submit && isMessage(control))) { return nil }
      if submit { return isSearch ? nil : "Return may send this text, and your request did not ask for that." }
      // Pages can read a field as it is typed.
      if screen.isBrowser, !isSearch, !wants(composing, in: goal) {
        return "This text is not from your request, and the page can read it."
      }
      return nil
    case .press(.enter):
      // Only where something written is waiting to be sent.
      let hasDraft = screen.controls.contains {
        $0.acceptsText && !$0.isBrowserUI && !$0.value.isEmpty && ($0.kind == .area || isMessage($0))
      }
      return hasDraft && !wants(sending.requests, in: goal)
        ? "Return may send what is written here, and your request did not ask for that." : nil
    default: return nil
    }
  }
}
