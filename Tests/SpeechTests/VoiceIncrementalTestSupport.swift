import Foundation

// Minimal stand-ins for OpenfallCore collaborators referenced by SpeechSegmenter.swift.
// This file is only compiled into the standalone incremental voice test binary by
// scripts/check-voice-session.sh, never into the app or SwiftPM targets.

public struct KnownSite: Equatable, Sendable {
  public init() {}
}

public struct SiteBook: Sendable {
  public struct Match {
    public let isWhole: Bool
    public let best: KnownSite?
  }
  public init() {}
  public func match(_ input: String) -> Match {
    Match(isWhole: false, best: nil)
  }
}

public struct Percentage: Equatable, Sendable {
  public let expression: String
  public let result: String
  public let openCalculator: Bool
  public init?(_ input: String) {
    self.expression = ""
    self.result = ""
    self.openCalculator = false
    return nil
  }
}

public enum CommandLanguage {
  public static func normalize(_ input: String) -> String {
    input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

public enum Action: Equatable, Sendable {
  case open(String)
  case search(String)
}

public func localAction(_ input: String, installedApps: [String] = []) -> Action? {
  nil
}

public enum AgentPolicy {
  static let blockedApps: Set<String> = [
    "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "keychain access",
    "passwords", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings",
    "openfall", "windwake", "script editor", "automator",
  ]
  static func isBlocked(app: String) -> Bool {
    blockedApps.contains(app.lowercased().trimmingCharacters(in: .whitespaces))
  }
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
}
