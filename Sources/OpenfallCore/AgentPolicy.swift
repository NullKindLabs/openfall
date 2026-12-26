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

  /// Decides an explicitly user-started file drop. Valid drops are **always** confirmed, even
  /// when pointer questions are switched off. Structural problems are refused and can never be
  /// overridden by a confirmation. The model has no step that can produce a file drop.
  public static func judgeFileDrop(
    _ drop: ControlFileDrop, granted: Set<String>, pointerArmed: Bool = false,
    home: String = NSHomeDirectory(), trustedRoots: [String]? = nil
  ) -> Verdict {
    if let issue = ControlFilePolicy.issue(
      for: drop, granted: granted, pointerArmed: pointerArmed, home: home,
      trustedRoots: trustedRoots)
    {
      return .refuse(issue)
    }
    return .confirm(drop.confirmationPrompt)
  }
}

/// Pure safety rules for explicitly user-started file drops. The filesystem facts (symlinks,
/// file type, readability, writability and collisions) are checked again by `DesktopWorld`.
public enum ControlFilePolicy {
  public static let trustedFolderNames = [
    "Desktop", "Documents", "Downloads", "Pictures", "Movies", "Music",
  ]
  /// File drops are deliberately limited to Finder windows; other apps are excluded.
  public static let fileManagerApps: Set<String> = ["finder"]
  public static let excludedAppNames: Set<String> = [
    "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "keychain access",
    "passwords", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings",
    "system preferences", "script editor", "automator", "openfall", "windwake",
  ]
  public static let excludedPathComponents: Set<String> = [
    "library", "keychains", "applications", "system", "private", "volumes", "network", "trash",
    ".trash",
  ]
  public static let sensitiveWords: Set<String> = [
    "password", "passwords", "passcode", "passphrase", "secret", "secrets", "token", "tokens",
    "key", "keys", "keychain", "credential", "credentials", "recovery", "seed", "mnemonic", "ssn",
    "cvv", "pin", "bank", "banking", "payment", "billing", "wallet", "wallets", "auth",
    "authenticate", "authentication", "login", "signin", "unlock", "private",
  ]
  public static let sensitiveExtensions: Set<String> = [
    "key", "pem", "p12", "pfx", "keychain", "keychain-db", "kdbx", "mobileconfig", "ovpn", "gpg",
    "asc", "env", "netrc", "pgpass", "app", "command", "tool", "scpt", "workflow", "action",
    "pkg", "bundle", "framework", "kext", "plugin",
  ]
  public static let blockedFileNames: Set<String> = [
    "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "authorized_keys", "known_hosts", "netrc",
    "pgpass", "credentials", "secrets",
  ]
  public static let sourceRoles: Set<String> = [
    "AXImage", "AXCell", "AXRow", "AXStaticText", "AXGroup", "AXUnknown",
  ]
  public static let destinationRoles: Set<String> = [
    "AXImage", "AXCell", "AXRow", "AXFolder", "AXGroup", "AXScrollArea", "AXList", "AXOutline",
    "AXWindow", "AXLayoutArea", "AXUnknown",
  ]
  public static let textRoles: Set<String> = [
    "AXTextField", "AXTextArea", "AXSearchField", "AXSecureTextField", "AXComboBox",
  ]
  public static let destinationContentRoles: Set<String> = [
    "AXWindow", "AXScrollArea", "AXGroup", "AXOutline", "AXList", "AXLayoutArea",
  ]

  public static func words(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  public static func isSensitiveText(_ text: String) -> Bool {
    let parts = words(text)
    if parts.contains(where: sensitiveWords.contains) { return true }
    let joined = " " + parts.joined(separator: " ") + " "
    return ["private key", "seed phrase", "recovery key", "credit card", "social security", "sign in", "log in"]
      .contains { joined.contains(" \($0) ") }
  }

  public static func isSensitiveFileName(_ name: String) -> Bool {
    let lower = name.lowercased()
    if lower.hasPrefix(".") || blockedFileNames.contains(lower) { return true }
    let ext = (name as NSString).pathExtension.lowercased()
    if !ext.isEmpty, sensitiveExtensions.contains(ext) { return true }
    return isSensitiveText(name)
  }

  /// Lexical normalization only: rejects relative paths, NUL/control characters, `~` and `..`.
  public static func normalizedPath(_ path: String) -> String? {
    let path = path.precomposedStringWithCanonicalMapping
    guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
    guard !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
      return nil
    }
    let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard !parts.isEmpty, parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.isEmpty }) else {
      return nil
    }
    return "/" + parts.joined(separator: "/")
  }

  public static func defaultTrustedRoots(home: String = NSHomeDirectory()) -> [String] {
    guard let home = normalizedPath(home) else { return [] }
    return trustedFolderNames.map { home + "/" + $0 }
  }

  /// True only inside one of the trusted user folders, without hidden, excluded or sensitive
  /// path components. This is a lexical check; DesktopWorld also rejects symlinks.
  public static func isTrustedPath(
    _ path: String, home: String = NSHomeDirectory(), roots: [String]? = nil
  ) -> Bool {
    guard let normalized = normalizedPath(path) else { return false }
    let parts = normalized.split(separator: "/").map(String.init)
    for part in parts {
      let lower = part.lowercased()
      if part.hasPrefix(".") || excludedPathComponents.contains(lower) { return false }
      if isSensitiveText(part) { return false }
    }
    let trusted = (roots ?? defaultTrustedRoots(home: home)).compactMap(normalizedPath)
    return trusted.contains { root in
      normalized == root || normalized.hasPrefix(root + "/")
    }
  }

  public static func pathIssue(
    source: ControlFileReference, destinationFolder: ControlFileReference,
    home: String = NSHomeDirectory(), trustedRoots: [String]? = nil
  ) -> String? {
    guard source.url.isFileURL, destinationFolder.url.isFileURL else {
      return "File drops only work with local file paths."
    }
    guard let sourcePath = normalizedPath(source.url.path),
      let destinationPath = normalizedPath(destinationFolder.url.path)
    else {
      return "Choose clean absolute paths without shortcuts or “..”."
    }
    let roots = (trustedRoots ?? defaultTrustedRoots(home: home)).compactMap(normalizedPath)
    guard !roots.isEmpty else { return "No trusted user folders are available for file drops." }
    guard isTrustedPath(sourcePath, home: home, roots: roots) else {
      return "That source is outside the trusted user folders or is sensitive."
    }
    guard isTrustedPath(destinationPath, home: home, roots: roots) else {
      return "That destination is outside the trusted user folders or is sensitive."
    }
    guard sourcePath != destinationPath else {
      return "The source and destination are the same."
    }
    let sourceParts = sourcePath.split(separator: "/").map(String.init)
    guard let sourceName = sourceParts.last else { return "Choose a specific source file." }
    if roots.contains(sourcePath) {
      return "Choose a file inside a trusted folder, not the folder itself."
    }
    let sourceParent =
      sourceParts.count > 1 ? "/" + sourceParts.dropLast().joined(separator: "/") : "/"
    if sourceParent == destinationPath {
      return "The file is already in that folder."
    }
    if destinationPath.hasPrefix(sourcePath + "/") {
      return "The destination cannot be inside the source."
    }
    guard let destinationName = destinationPath.split(separator: "/").last.map(String.init) else {
      return "Choose a specific destination folder."
    }
    if isSensitiveFileName(sourceName) {
      return "That file is sensitive and cannot be dropped by Windwake."
    }
    if isSensitiveFileName(destinationName) {
      return "That folder is sensitive and cannot be a drop destination."
    }
    return nil
  }

  public static func windowIssue(_ window: ControlWindowIdentity) -> String? {
    guard window.pid > 0, window.frame.isUsable else {
      return "That window has no usable frame."
    }
    if window.isBlockedApp || AgentPolicy.isBlocked(app: window.app) {
      return "\(window.app) is off limits to the agent."
    }
    if excludedAppNames.contains(window.app.lowercased()) {
      return "\(window.app) is off limits to file drops."
    }
    guard fileManagerApps.contains(window.app.lowercased()) else {
      return "File drops are limited to allowed Finder windows, not \(window.app)."
    }
    if isSensitiveText(window.title) {
      return "That window is sensitive and cannot be used for a file drop."
    }
    return nil
  }

  public static func targetIssue(
    _ target: ControlFileDropTarget, file: ControlFileReference, isDestination: Bool
  ) -> String? {
    guard target.matchCount == 1 else {
      return target.matchCount < 1
        ? "That drop target is not readable."
        : "That drop target is ambiguous: \(target.matchCount) controls match."
    }
    guard target.point.isFinite, target.target.pid > 0,
      let frame = target.target.frame, frame.isUsable, frame.contains(target.point),
      target.window.frame.isUsable, target.window.frame.contains(target.point),
      frame.intersects(target.window.frame)
    else { return "That drop target has no usable accessible frame." }
    guard target.target.app == target.window.app, target.target.pid == target.window.pid,
      target.target.bundleID == nil || target.window.bundleID == nil
        || target.target.bundleID == target.window.bundleID
    else { return "The drop target does not match its window." }
    guard !target.target.isBlockedApp, !target.window.isBlockedApp,
      !AgentPolicy.isBlocked(app: target.target.app),
      !AgentPolicy.isBlocked(app: target.window.app)
    else { return "\(target.target.app) is off limits to the agent." }
    if let issue = windowIssue(target.window) { return issue }
    guard !target.target.isSecure, target.target.role != "AXSecureTextField",
      !target.target.isText, !textRoles.contains(target.target.role)
    else { return "Text fields and password fields cannot be file drop targets." }
    if isSensitiveText(target.target.label) || isSensitiveText(target.window.title) {
      return "That target is sensitive and cannot be used for a file drop."
    }
    let allowedRoles = isDestination ? destinationRoles : sourceRoles
    guard allowedRoles.contains(target.target.role) else {
      return isDestination
        ? "That control cannot receive a file drop." : "That control is not a file item drop source."
    }
    guard let path = normalizedPath(file.url.path),
      let fileName = path.split(separator: "/").last.map(String.init)
    else { return "Choose a clean file path for the drop." }
    let label = target.target.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let title = target.window.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let name = fileName.lowercased()
    if isDestination {
      let folderMatch = label == name
      let windowMatch = title == name
      let contentTarget = destinationContentRoles.contains(target.target.role)
        && (label.isEmpty || folderMatch)
      guard folderMatch || (windowMatch && contentTarget) else {
        return "The destination control does not match the folder “\(fileName)”."
      }
    } else {
      let stem = (fileName as NSString).deletingPathExtension.lowercased()
      guard label == name || (!stem.isEmpty && label == stem) else {
        return "The source control does not match the file “\(fileName)”."
      }
    }
    return nil
  }

  public static func issue(
    for drop: ControlFileDrop, granted: Set<String>, pointerArmed: Bool = false,
    home: String = NSHomeDirectory(), trustedRoots: [String]? = nil
  ) -> String? {
    guard pointerArmed else {
      return "Guarded pointer control is off. Turn it on before dropping files."
    }
    for window in [drop.source.window, drop.destination.window] {
      if let issue = windowIssue(window) { return issue }
      guard granted.contains(window.app) else {
        return "Windwake has not been allowed to work in \(window.app) yet."
      }
    }
    if let issue = pathIssue(
      source: drop.sourceFile, destinationFolder: drop.destinationFolder, home: home,
      trustedRoots: trustedRoots)
    {
      return issue
    }
    if let issue = targetIssue(drop.source, file: drop.sourceFile, isDestination: false) {
      return issue
    }
    if let issue = targetIssue(drop.destination, file: drop.destinationFolder, isDestination: true) {
      return issue
    }
    if drop.source.window.app == drop.destination.window.app,
      drop.source.window.pid == drop.destination.window.pid,
      drop.source.window.title == drop.destination.window.title,
      drop.source.point == drop.destination.point
    {
      return "Choose different source and destination targets."
    }
    return nil
  }
}
