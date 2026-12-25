import Foundation

/// Decides, in code and never by the model, what a step needs before it runs.
public enum AgentPolicy {
  public enum Verdict: Equatable, Sendable {
    case allow
    case confirm(String)
    case refuse(String)
  }

  /// Apps the agent neither reads nor controls.
  static let blockedApps: Set<String> = [
    "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "keychain access",
    "passwords", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings",
    "openfall", "windwake", "script editor", "automator",
  ]
  public static func isBlocked(app: String) -> Bool {
    blockedApps.contains(app.lowercased().trimmingCharacters(in: .whitespaces))
  }

  /// A name or number that exists only on this Mac or its own network.
  static func isPrivate(host: String) -> Bool {
    if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") { return true }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
    if parts.count == 4, !parts.contains(nil) {
      let (a, b) = (parts[0]!, parts[1]!)
      return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && (16...31).contains(b))
    }
    return !host.contains(".") && !host.contains(":")
  }

  /// Apps the user names as the place to work. "take notes" does not name Notes; "in Notes" does.
  public static func appsNamed(in goal: String, installed: [String]) -> [String] {
    let text = AppNames.normalizedName(goal)
    let builtins = AppNames.builtinNames.filter { name in
      let word = name.lowercased()
      return text.range(
        of: #"\b(open|launch|start|switch to|in|into|to|from|using|use|with)\s+((the|my)\s+)?\#(word)\b"#,
        options: .regularExpression) != nil
    }
    return (builtins + AppNames.mentioned(in: goal, installedApps: installed))
      .filter { !isBlocked(app: $0) }
  }

  /// Words in a control's name that make a click hard to undo or visible to others.
  static let riskyWords: Set<String> = [
    "send", "submit", "post", "publish", "share", "reply", "tweet", "comment", "invite",
    "delete", "remove", "erase", "trash", "discard", "clear", "reset", "uninstall", "empty",
    "buy", "pay", "purchase", "order", "checkout", "subscribe", "donate", "book", "reserve",
    "confirm", "accept", "agree", "allow", "authorize", "approve", "grant", "install", "enable",
    "disable", "transfer", "merge", "deploy", "unsubscribe", "logout", "quit", "overwrite",
    "replace", "save", "download", "upload", "call", "join", "unfollow", "follow", "block",
    "login", "register", "continue", "ok", "yes", "run", "rerun", "trigger", "retry", "execute",
    "start", "restart", "stop", "kill", "rollback", "release", "schedule",
  ]
  static let riskyPhrases = ["sign in", "sign up", "sign out", "log in", "log out", "place order"]

  static func words(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }
  static func isRisky(_ label: String) -> Bool {
    let parts = words(label)
    let joined = " " + parts.joined(separator: " ") + " "
    return parts.contains(where: riskyWords.contains)
      || riskyPhrases.contains { joined.contains(" \($0) ") }
  }

  private static let fillers: Set<String> = [
    "a", "an", "the", "of", "for", "in", "on", "to", "and", "or", "with", "vs", "is", "what", "how",
    "official", "site", "latest", "available",
  ]
  /// True when text leaving the Mac comes from the user's own request, not from something on screen.
  static func comesFromGoal(_ text: String, goal: String) -> Bool {
    let known = Set(words(goal)).union(fillers)
    let parts = words(text)
    return !parts.isEmpty && parts.allSatisfy(known.contains)
  }

  /// `granted` holds the apps the user has allowed for this task.
  public static func judge(
    _ step: AgentStep, on screen: ScreenState, goal: String, granted: Set<String>,
    known: [KnownSite] = []
  ) -> Verdict {
    switch step {
    case .answer, .ask, .wait: return .allow
    case .open(let app):
      return isBlocked(app: app) ? .refuse("\(app) is off limits to the agent.") : .allow
    case .search(let query):
      return comesFromGoal(query, goal: goal)
        ? .allow : .confirm("This search uses words that are not in your request.")
    case .url(let url):
      guard ["http", "https"].contains(url.scheme), let host = url.host()?.lowercased(),
        url.user() == nil
      else { return .refuse("Only web addresses can be opened.") }
      // Sites of the user's own that fit the request.
      let origin = KnownSite.origin(of: url)
      if known.contains(where: { $0.url == url }) { return .allow }
      if url.query() == nil, !SiteBook.acts(url), known.contains(where: { $0.origin == origin }) { return .allow }
      // Without encryption anyone on the way can read and change a page; at home that is common.
      guard url.scheme == "https" || isPrivate(host: host) else {
        return .refuse("Only https web addresses can be opened, except on your own network.")
      }
      let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
      let isPlain = url.query() == nil && url.fragment() == nil
      let site = bare.split(separator: ".").first.map(String.init) ?? bare
      let asked = goal.lowercased().contains(bare) || (words(goal).contains(site))
      return asked && isPlain ? .allow : .confirm("You did not name this address in your request.")
    default: break
    }

    // Everything below acts inside the front app.
    if isBlocked(app: screen.app) { return .refuse("\(screen.app) is off limits to the agent.") }
    guard granted.contains(screen.app) else {
      return .confirm("First action in \(screen.app).")
    }
    switch step {
    case .click(let id):
      guard let control = screen.control(id) else { return .refuse("Control \(id) is not on screen.") }
      if control.isSecure { return .refuse("Password fields are off limits.") }
      if control.acceptsText { return .allow }
      if control.label.trimmingCharacters(in: .whitespaces).isEmpty {
        return .confirm("This control has no name.")
      }
      // A link only opens a page; a long title may contain any word.
      if control.kind == .link, words(control.label).count > 4 { return .allow }
      return isRisky(control.label) ? .confirm("This may be hard to undo.") : .allow
    case .type(let id, let text, let submit):
      guard let control = screen.control(id) else { return .refuse("Control \(id) is not on screen.") }
      if control.isSecure { return .refuse("Password fields are off limits.") }
      guard control.acceptsText else { return .refuse("Control \(id) does not accept text.") }
      if text.contains(where: \.isNewline), control.kind == .field {
        return .refuse("A single-line field cannot take several lines.")
      }
      if control.isBrowserUI, !control.isAddressBar { return .allow }
      if submit {
        let isSearch =
          control.isAddressBar || control.isSearch
          || !Set(words(control.label)).isDisjoint(with: ["search", "filter", "find"])
        return isSearch && comesFromGoal(text, goal: goal)
          ? .allow : .confirm("Return may send this text.")
      }
      // Pages can read a field as it is typed.
      if screen.isBrowser, !comesFromGoal(text, goal: goal) {
        return .confirm("This text is not from your request.")
      }
      return .allow
    case .press(let key):
      switch key {
      case .enter: return .confirm("Return may submit or send something.")
      case .closeTab: return .confirm("This closes a tab.")
      default: return .allow
      }
    default: return .allow
    }
  }

  private static func pointerQuestion(_ approvals: Approvals, _ reason: String) -> Verdict {
    // Drags and unnamed spots ask unless the user has turned pointer questions off.
    approvals.everyday || !approvals.pointer ? .confirm(reason) : .allow
  }

  /// Decides whether a guarded pointer gesture a person explicitly started may run.
  ///
  /// The model cannot produce gestures: `AgentPrompt` has no coordinate or drag steps. Structural
  /// safety is always enforced here and verified again in `DesktopWorld` right before posting:
  /// blocked apps, password fields, points outside the target, cross-app drags and unarmed
  /// pointer control are refused. Drags and unnamed spots still ask unless pointer questions
  /// are switched off.
  public static func judgeGesture(
    _ gesture: ControlGesture, on screen: ScreenState, goal: String, granted: Set<String>,
    approvals: Approvals = .all, pointerArmed: Bool = false
  ) -> Verdict {
    if isBlocked(app: screen.app) { return .refuse("\(screen.app) is off limits to the agent.") }

    func check(_ target: PointerTarget, at point: ControlPoint) -> Verdict? {
      if target.isBlockedApp || isBlocked(app: target.app) {
        return .refuse("\(target.app) is off limits to the agent.")
      }
      guard granted.contains(target.app) else {
        return .confirm("Windwake has not been allowed to act in \(target.app) yet.")
      }
      guard target.pid > 0, !target.role.isEmpty else {
        return .refuse("That spot is not a usable control.")
      }
      guard point.isFinite else { return .refuse("That pointer position is not on a display.") }
      if target.isSecure { return .refuse("Password fields are off limits.") }
      if let frame = target.frame {
        guard frame.isUsable else { return .refuse("That control has no usable size.") }
        guard frame.contains(point) else {
          return .refuse("That pointer position is not on the target control.")
        }
      }
      return nil
    }

    switch gesture {
    case .click(let point, let target):
      guard point.isFinite else { return .refuse("That pointer position is not on a display.") }
      guard pointerArmed else {
        return .refuse("Guarded pointer control is off. Turn it on before clicking a spot.")
      }
      guard let target else {
        return pointerQuestion(approvals, "This clicks a spot with no readable control.")
      }
      if let refusal = check(target, at: point) { return refusal }
      if target.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return pointerQuestion(approvals, "This control has no name.")
      }
      return .allow
    case .dwell(let point, let target):
      guard point.isFinite else { return .refuse("That pointer position is not on a display.") }
      guard pointerArmed else {
        return .refuse("Guarded pointer control is off. Turn it on before dwell clicking.")
      }
      if let refusal = check(target, at: point) { return refusal }
      if target.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return pointerQuestion(approvals, "This control has no name.")
      }
      return .allow
    case .drag(let from, let to, let source, let destination):
      guard from.isFinite, to.isFinite else {
        return .refuse("That pointer position is not on a display.")
      }
      guard pointerArmed else {
        return .refuse("Guarded pointer control is off. Turn it on before dragging.")
      }
      guard source.pid == destination.pid, source.app == destination.app else {
        return .refuse("Dragging between apps is off limits.")
      }
      if let refusal = check(source, at: from) { return refusal }
      if let refusal = check(destination, at: to) { return refusal }
      return pointerQuestion(approvals, "Dragging can move or drop content. Allow this drag?")
    }
  }
}
