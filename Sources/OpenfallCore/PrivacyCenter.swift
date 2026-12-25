import Foundation

// MARK: - Sensitive content detection and redaction

public enum SensitiveCategory: String, CaseIterable, Codable, Sendable {
  case credential
  case secret
  case privateKey
  case email
  case governmentID
  case paymentCard
}

private struct SensitivePattern: Sendable {
  let category: SensitiveCategory
  let pattern: String
  let marker: String
}

private enum SensitivePatterns {
  static let all: [SensitivePattern] = [
    SensitivePattern(
      category: .privateKey,
      pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
      marker: "[redacted-private-key]"),
    SensitivePattern(
      category: .credential,
      pattern: #"\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
      marker: "[redacted-credential]"),
    SensitivePattern(
      category: .secret,
      pattern: #"\b(?:sk|pk|rk|ghp|gho|ghu|ghs|github_pat|xox[baprs]|AKIA)[-_A-Za-z0-9]{8,}\b"#,
      marker: "[redacted-secret]"),
    SensitivePattern(
      category: .secret,
      pattern: #"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b"#,
      marker: "[redacted-token]"),
    SensitivePattern(
      category: .credential,
      pattern: #"\b(?:password|passwd|pwd|passcode|secret|client[_-]?secret|token|access[_-]?token|refresh[_-]?token|api[_-]?key|authorization|cookie|session[_-]?id)\s*[:=]\s*(?:"[^"\n]*"|'[^'\n]*'|[^\s,;]+)"#,
      marker: "[redacted-credential]"),
    SensitivePattern(
      category: .governmentID,
      pattern: #"\b\d{3}-\d{2}-\d{4}\b"#,
      marker: "[redacted-government-id]"),
    SensitivePattern(
      category: .paymentCard,
      pattern: #"\b(?:\d[ -]*?){13,19}\b"#,
      marker: "[redacted-payment-card]"),
    SensitivePattern(
      category: .email,
      pattern: #"\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b"#,
      marker: "[redacted-email]"),
  ]
}

/// Pure deterministic redaction for logs, diagnostics, memory validation, previews, and UI history.
/// Never logs or returns the matched secret itself.
public enum PrivacyRedactor {
  public static func redact(_ text: String) -> String {
    guard !text.isEmpty else { return text }
    var result = text
    for item in SensitivePatterns.all {
      result = result.replacingOccurrences(
        of: item.pattern,
        with: item.marker,
        options: [.regularExpression, .caseInsensitive])
    }
    return result
  }

  /// Redacts then collapses whitespace/newlines and bounds length for concise summaries.
  public static func concise(_ text: String, limit: Int = 160) -> String {
    let redacted = redact(text)
    let flattened = redacted
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard flattened.count > limit else { return flattened }
    return String(flattened.prefix(max(0, limit - 1))) + "…"
  }

  public static func containsSecret(_ text: String) -> Bool {
    !SensitiveContentDetector.categories(in: text).isEmpty
  }
}

public enum SensitiveContentDetector {
  public static func categories(in text: String) -> [SensitiveCategory] {
    guard !text.isEmpty else { return [] }
    var seen = Set<SensitiveCategory>()
    var result: [SensitiveCategory] = []
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    for item in SensitivePatterns.all where !seen.contains(item.category) {
      guard let regex = try? NSRegularExpression(pattern: item.pattern, options: [.caseInsensitive]) else {
        continue
      }
      if regex.firstMatch(in: text, options: [], range: range) != nil {
        seen.insert(item.category)
        result.append(item.category)
      }
    }
    return result
  }

  public static func containsSensitiveContent(_ text: String) -> Bool {
    !categories(in: text).isEmpty
  }

  /// Returns redacted text plus whether anything was removed, without echoing the matched value.
  public static func sanitize(_ text: String) -> (text: String, redacted: Bool) {
    let redacted = PrivacyRedactor.redact(text)
    return (redacted, redacted != text)
  }
}

// MARK: - Permission profiles

public enum PermissionLevel: String, CaseIterable, Codable, Sendable {
  case allow
  case readOnly
  case block

  public var title: String {
    switch self {
    case .allow: "Allow"
    case .readOnly: "Read only"
    case .block: "Block"
    }
  }

  /// Restrictiveness order used to break ties between equally specific rules (fail closed).
  var restrictiveness: Int {
    switch self {
    case .allow: 0
    case .readOnly: 1
    case .block: 2
    }
  }
}

public struct AppPermissionRule: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public var pattern: String
  public var permission: PermissionLevel

  public init(id: UUID = UUID(), pattern: String, permission: PermissionLevel) {
    self.id = id
    self.pattern = Self.normalize(pattern)
    self.permission = permission
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    pattern = Self.normalize(try c.decode(String.self, forKey: .pattern))
    permission = try c.decode(PermissionLevel.self, forKey: .permission)
  }

  private enum CodingKeys: String, CodingKey { case id, pattern, permission }

  public static func normalize(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

public struct SitePermissionRule: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public var pattern: String
  public var permission: PermissionLevel

  public init(id: UUID = UUID(), pattern: String, permission: PermissionLevel) {
    self.id = id
    self.pattern = Self.normalize(pattern)
    self.permission = permission
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(UUID.self, forKey: .id)
    pattern = Self.normalize(try c.decode(String.self, forKey: .pattern))
    permission = try c.decode(PermissionLevel.self, forKey: .permission)
  }

  private enum CodingKeys: String, CodingKey { case id, pattern, permission }

  public static func normalize(_ value: String) -> String {
    var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let schemeRange = text.range(of: "://") {
      text = String(text[schemeRange.upperBound...])
    }
    if let slash = text.firstIndex(of: "/") {
      text = String(text[..<slash])
    }
    if let at = text.lastIndex(of: "@") {
      text = String(text[text.index(after: at)...])
    }
    if let colon = text.firstIndex(of: ":") {
      text = String(text[..<colon])
    }
    while text.hasSuffix(".") { text.removeLast() }
    return text
  }
}

public struct PermissionProfile: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public var name: String
  public var appRules: [AppPermissionRule]
  public var siteRules: [SitePermissionRule]
  public var defaultAppPermission: PermissionLevel
  public var defaultSitePermission: PermissionLevel
  public var excludePrivateBrowsing: Bool
  public var readOnly: Bool

  public init(
    id: UUID = UUID(),
    name: String,
    appRules: [AppPermissionRule] = [],
    siteRules: [SitePermissionRule] = [],
    defaultAppPermission: PermissionLevel = .allow,
    defaultSitePermission: PermissionLevel = .allow,
    excludePrivateBrowsing: Bool = true,
    readOnly: Bool = false
  ) {
    self.id = id
    self.name = name
    self.appRules = appRules
    self.siteRules = siteRules
    self.defaultAppPermission = defaultAppPermission
    self.defaultSitePermission = defaultSitePermission
    self.excludePrivateBrowsing = excludePrivateBrowsing
    self.readOnly = readOnly
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, appRules, siteRules, defaultAppPermission, defaultSitePermission
    case excludePrivateBrowsing, readOnly
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID(),
      name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Profile",
      appRules: try c.decodeIfPresent([AppPermissionRule].self, forKey: .appRules) ?? [],
      siteRules: try c.decodeIfPresent([SitePermissionRule].self, forKey: .siteRules) ?? [],
      defaultAppPermission: try c.decodeIfPresent(PermissionLevel.self, forKey: .defaultAppPermission) ?? .allow,
      defaultSitePermission: try c.decodeIfPresent(PermissionLevel.self, forKey: .defaultSitePermission) ?? .allow,
      excludePrivateBrowsing: try c.decodeIfPresent(Bool.self, forKey: .excludePrivateBrowsing) ?? true,
      readOnly: try c.decodeIfPresent(Bool.self, forKey: .readOnly) ?? false
    )
  }
}

// MARK: - Private browsing

public enum PrivateBrowsingDetector {
  private static let browserBundleIDs: Set<String> = [
    "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome",
    "com.google.chrome.beta", "com.google.chrome.canary", "com.brave.browser",
    "com.brave.browser.beta", "com.brave.browser.nightly", "org.mozilla.firefox",
    "org.mozilla.firefoxdeveloperedition", "com.microsoft.edgemac", "com.microsoft.edgemac.beta",
    "company.thebrowser.browser", "com.vivaldi.vivaldi", "app.zen-browser.zen",
    "org.chromium.chromium", "com.operasoftware.opera", "com.kagi.kagimacOS",
  ]

  private static let browserNameHints: [String] = [
    "safari", "chrome", "brave", "firefox", "edge", "arc", "vivaldi", "zen", "opera", "chromium",
  ]

  private static let privateWindowMarkers: [String] = [
    "private browsing", "new private window", "private window", "private tab",
    "new incognito window", "incognito", "new inprivate window", "inprivate",
    "never remember history", "private mode",
  ]

  public static func isBrowser(appName: String?, bundleID: String?) -> Bool {
    let bundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if browserBundleIDs.contains(bundle) { return true }
    let name = appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    if name.isEmpty { return false }
    return browserNameHints.contains { name.contains($0) }
  }

  /// Fail-closed window-title and bundle heuristic. Unknown apps are still excluded when their
  /// window title carries an explicit private/incognito marker.
  public static func isPrivateBrowsingWindow(
    appName: String?,
    bundleID: String?,
    windowTitle: String?
  ) -> Bool {
    let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    guard !title.isEmpty else { return false }
    if privateWindowMarkers.contains(where: { title.contains($0) }) { return true }
    guard isBrowser(appName: appName, bundleID: bundleID) else { return false }
    let tokens = title.split { !$0.isLetter && !$0.isNumber }.map(String.init)
    return tokens.contains(where: { ["private", "incognito", "inprivate"].contains($0) })
  }
}

// MARK: - Screenshot redaction

/// Normalized redaction rectangle in top-left origin coordinates (`0...1` of width/height).
public struct NormalizedRedactionRegion: Equatable, Codable, Sendable {
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double

  public init(x: Double, y: Double, width: Double, height: Double) {
    let safeX = min(max(x, 0), 1)
    let safeY = min(max(y, 0), 1)
    self.x = safeX
    self.y = safeY
    self.width = min(max(width, 0), 1 - safeX)
    self.height = min(max(height, 0), 1 - safeY)
  }

  private enum CodingKeys: String, CodingKey { case x, y, width, height }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      x: try c.decodeIfPresent(Double.self, forKey: .x) ?? 0,
      y: try c.decodeIfPresent(Double.self, forKey: .y) ?? 0,
      width: try c.decodeIfPresent(Double.self, forKey: .width) ?? 0,
      height: try c.decodeIfPresent(Double.self, forKey: .height) ?? 0
    )
  }

  public var isValid: Bool { width > 0 && height > 0 }
}

public struct ScreenshotRedactionPolicy: Equatable, Codable, Sendable {
  /// User-configured regions (for example a menu bar, notification corner, or account panel).
  public var regions: [NormalizedRedactionRegion]
  /// When true and sensitive text is detected in visible content, redact the whole frame instead
  /// of relying on pause-only behavior.
  public var redactWholeFrameForSensitiveContent: Bool

  public static let `default` = ScreenshotRedactionPolicy()

  public init(
    regions: [NormalizedRedactionRegion] = [],
    redactWholeFrameForSensitiveContent: Bool = false
  ) {
    self.regions = regions.filter(\.isValid)
    self.redactWholeFrameForSensitiveContent = redactWholeFrameForSensitiveContent
  }

  private enum CodingKeys: String, CodingKey { case regions, redactWholeFrameForSensitiveContent }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      regions: try c.decodeIfPresent([NormalizedRedactionRegion].self, forKey: .regions) ?? [],
      redactWholeFrameForSensitiveContent: try c.decodeIfPresent(
        Bool.self, forKey: .redactWholeFrameForSensitiveContent) ?? false
    )
  }
}

public struct ScreenshotRedactionPlan: Equatable, Codable, Sendable {
  public static let currentPolicyVersion = 1
  public let regions: [NormalizedRedactionRegion]
  public let redactWholeFrame: Bool

  public init(regions: [NormalizedRedactionRegion] = [], redactWholeFrame: Bool = false) {
    self.regions = regions.filter(\.isValid)
    self.redactWholeFrame = redactWholeFrame
  }

  public var hasWork: Bool { redactWholeFrame || !regions.isEmpty }
  public var attestation: ScreenshotRedactionAttestation {
    ScreenshotRedactionAttestation(
      applied: true,
      regionCount: regions.count,
      wholeFrameRedacted: redactWholeFrame,
      policyVersion: Self.currentPolicyVersion)
  }
}

public struct ScreenshotRedactionAttestation: Equatable, Codable, Sendable {
  public let applied: Bool
  public let regionCount: Int
  public let wholeFrameRedacted: Bool
  public let policyVersion: Int

  public init(applied: Bool, regionCount: Int = 0, wholeFrameRedacted: Bool = false, policyVersion: Int = 1) {
    self.applied = applied
    self.regionCount = max(0, regionCount)
    self.wholeFrameRedacted = wholeFrameRedacted
    self.policyVersion = policyVersion
  }

  public static let notApplied = ScreenshotRedactionAttestation(applied: false)
}

public struct CapturePrivacyPolicy: Equatable, Codable, Sendable {
  public var excludePrivateBrowsing: Bool
  public var pauseOnSensitiveContent: Bool
  public var redaction: ScreenshotRedactionPolicy
  /// Fail closed before remote upload if a frame has no auditable redaction attestation.
  public var requireRedactionAttestation: Bool
  /// Explicit opt-in to keep locally stored redacted screenshots for history. Off by default.
  public var storeScreenshotFiles: Bool

  public static let `default` = CapturePrivacyPolicy()

  public init(
    excludePrivateBrowsing: Bool = true,
    pauseOnSensitiveContent: Bool = true,
    redaction: ScreenshotRedactionPolicy = .default,
    requireRedactionAttestation: Bool = true,
    storeScreenshotFiles: Bool = false
  ) {
    self.excludePrivateBrowsing = excludePrivateBrowsing
    self.pauseOnSensitiveContent = pauseOnSensitiveContent
    self.redaction = redaction
    self.requireRedactionAttestation = requireRedactionAttestation
    self.storeScreenshotFiles = storeScreenshotFiles
  }

  private enum CodingKeys: String, CodingKey {
    case excludePrivateBrowsing, pauseOnSensitiveContent, redaction
    case requireRedactionAttestation, storeScreenshotFiles
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      excludePrivateBrowsing: try c.decodeIfPresent(Bool.self, forKey: .excludePrivateBrowsing) ?? true,
      pauseOnSensitiveContent: try c.decodeIfPresent(Bool.self, forKey: .pauseOnSensitiveContent) ?? true,
      redaction: try c.decodeIfPresent(ScreenshotRedactionPolicy.self, forKey: .redaction) ?? .default,
      requireRedactionAttestation: try c.decodeIfPresent(Bool.self, forKey: .requireRedactionAttestation) ?? true,
      storeScreenshotFiles: try c.decodeIfPresent(Bool.self, forKey: .storeScreenshotFiles) ?? false
    )
  }
}

// MARK: - Retention and wipe

public struct DataRetentionPolicy: Equatable, Codable, Sendable {
  public var maxHistoryTasks: Int
  public var maxTaskAgeDays: Int
  public var maxTimelineEventsPerTask: Int
  public var maxScreenshotHistory: Int
  public var maxScreenshotAgeDays: Int
  public var maxReplayHistory: Int
  public var maxReplayAgeDays: Int
  public var maxNetworkEntries: Int
  public var maxMemoryAgeDays: Int

  public static let `default` = DataRetentionPolicy()

  public init(
    maxHistoryTasks: Int = 200,
    maxTaskAgeDays: Int = 30,
    maxTimelineEventsPerTask: Int = 120,
    maxScreenshotHistory: Int = 50,
    maxScreenshotAgeDays: Int = 7,
    maxReplayHistory: Int = 25,
    maxReplayAgeDays: Int = 7,
    maxNetworkEntries: Int = 100,
    maxMemoryAgeDays: Int = 90
  ) {
    self.maxHistoryTasks = min(max(maxHistoryTasks, 10), 2000)
    self.maxTaskAgeDays = min(max(maxTaskAgeDays, 1), 3650)
    self.maxTimelineEventsPerTask = min(max(maxTimelineEventsPerTask, 10), 1000)
    self.maxScreenshotHistory = min(max(maxScreenshotHistory, 1), 500)
    self.maxScreenshotAgeDays = min(max(maxScreenshotAgeDays, 1), 365)
    self.maxReplayHistory = min(max(maxReplayHistory, 1), 200)
    self.maxReplayAgeDays = min(max(maxReplayAgeDays, 1), 365)
    self.maxNetworkEntries = min(max(maxNetworkEntries, 10), 1000)
    self.maxMemoryAgeDays = min(max(maxMemoryAgeDays, 1), 3650)
  }

  private enum CodingKeys: String, CodingKey {
    case maxHistoryTasks, maxTaskAgeDays, maxTimelineEventsPerTask
    case maxScreenshotHistory, maxScreenshotAgeDays, maxReplayHistory, maxReplayAgeDays
    case maxNetworkEntries, maxMemoryAgeDays
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      maxHistoryTasks: try c.decodeIfPresent(Int.self, forKey: .maxHistoryTasks) ?? 200,
      maxTaskAgeDays: try c.decodeIfPresent(Int.self, forKey: .maxTaskAgeDays) ?? 30,
      maxTimelineEventsPerTask: try c.decodeIfPresent(Int.self, forKey: .maxTimelineEventsPerTask) ?? 120,
      maxScreenshotHistory: try c.decodeIfPresent(Int.self, forKey: .maxScreenshotHistory) ?? 50,
      maxScreenshotAgeDays: try c.decodeIfPresent(Int.self, forKey: .maxScreenshotAgeDays) ?? 7,
      maxReplayHistory: try c.decodeIfPresent(Int.self, forKey: .maxReplayHistory) ?? 25,
      maxReplayAgeDays: try c.decodeIfPresent(Int.self, forKey: .maxReplayAgeDays) ?? 7,
      maxNetworkEntries: try c.decodeIfPresent(Int.self, forKey: .maxNetworkEntries) ?? 100,
      maxMemoryAgeDays: try c.decodeIfPresent(Int.self, forKey: .maxMemoryAgeDays) ?? 90
    )
  }
}

public struct WipeScope: OptionSet, Equatable, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }

  public static let history = WipeScope(rawValue: 1 << 0)
  public static let timeline = WipeScope(rawValue: 1 << 1)
  public static let screenshots = WipeScope(rawValue: 1 << 2)
  public static let replays = WipeScope(rawValue: 1 << 3)
  public static let memory = WipeScope(rawValue: 1 << 4)
  public static let networkActivity = WipeScope(rawValue: 1 << 5)
  public static let usage = WipeScope(rawValue: 1 << 6)
  public static let performance = WipeScope(rawValue: 1 << 7)
  public static let diagnostics = WipeScope(rawValue: 1 << 8)
  public static let everything: WipeScope = [
    .history, .timeline, .screenshots, .replays, .memory,
    .networkActivity, .usage, .performance, .diagnostics,
  ]

  public var summary: String {
    if isEmpty { return "Nothing selected" }
    if self == .everything { return "All local Windwake data" }
    var parts: [String] = []
    if contains(.history) { parts.append("task history") }
    if contains(.timeline) { parts.append("timelines") }
    if contains(.screenshots) { parts.append("screenshot history") }
    if contains(.replays) { parts.append("replays") }
    if contains(.memory) { parts.append("memory") }
    if contains(.networkActivity) { parts.append("network activity") }
    if contains(.usage) { parts.append("usage") }
    if contains(.performance) { parts.append("latency") }
    if contains(.diagnostics) { parts.append("diagnostics") }
    return parts.joined(separator: ", ")
  }
}

// MARK: - Policy

public struct PrivacyPolicy: Equatable, Codable, Sendable {
  public var readOnlyMode: Bool
  public var privateMode: Bool
  public var profiles: [PermissionProfile]
  public var activeProfileID: UUID?
  public var capture: CapturePrivacyPolicy
  public var performance: PerformancePolicy
  public var retention: DataRetentionPolicy
  public var networkActivityLimit: Int

  public static let `default` = PrivacyPolicy()

  public init(
    readOnlyMode: Bool = false,
    privateMode: Bool = false,
    profiles: [PermissionProfile] = [],
    activeProfileID: UUID? = nil,
    capture: CapturePrivacyPolicy = .default,
    performance: PerformancePolicy = .default,
    retention: DataRetentionPolicy = .default,
    networkActivityLimit: Int = 100
  ) {
    self.readOnlyMode = readOnlyMode
    self.privateMode = privateMode
    self.profiles = profiles
    self.activeProfileID = activeProfileID
    self.capture = capture
    self.performance = performance
    self.retention = retention
    self.networkActivityLimit = min(max(networkActivityLimit, 10), 1000)
  }

  private enum CodingKeys: String, CodingKey {
    case readOnlyMode, privateMode, profiles, activeProfileID, capture
    case performance, retention, networkActivityLimit
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      readOnlyMode: try c.decodeIfPresent(Bool.self, forKey: .readOnlyMode) ?? false,
      privateMode: try c.decodeIfPresent(Bool.self, forKey: .privateMode) ?? false,
      profiles: try c.decodeIfPresent([PermissionProfile].self, forKey: .profiles) ?? [],
      activeProfileID: try c.decodeIfPresent(UUID.self, forKey: .activeProfileID),
      capture: try c.decodeIfPresent(CapturePrivacyPolicy.self, forKey: .capture) ?? .default,
      performance: try c.decodeIfPresent(PerformancePolicy.self, forKey: .performance) ?? .default,
      retention: try c.decodeIfPresent(DataRetentionPolicy.self, forKey: .retention) ?? .default,
      networkActivityLimit: try c.decodeIfPresent(Int.self, forKey: .networkActivityLimit) ?? 100
    )
  }

  public var activeProfile: PermissionProfile? {
    guard let activeProfileID else { return nil }
    return profiles.first(where: { $0.id == activeProfileID })
  }

  public var isReadOnly: Bool {
    readOnlyMode || activeProfile?.readOnly == true
  }

  public var excludePrivateBrowsing: Bool {
    guard let activeProfile else { return capture.excludePrivateBrowsing }
    return capture.excludePrivateBrowsing && activeProfile.excludePrivateBrowsing
  }
}

public enum PrivacyStepVerdict: Equatable, Sendable {
  case allow
  case refuse(String)
}

/// App/window/site identity used to gate user-triggered desktop actions at execution boundaries.
public struct PrivacyActionContext: Equatable, Sendable {
  public let app: String
  public let bundleID: String?
  public let windowTitle: String?
  public let url: URL?
  public let isBrowser: Bool

  public init(
    app: String,
    bundleID: String? = nil,
    windowTitle: String? = nil,
    url: URL? = nil,
    isBrowser: Bool = false
  ) {
    self.app = app
    self.bundleID = bundleID
    self.windowTitle = windowTitle
    self.url = url
    self.isBrowser = isBrowser
  }

  public init(screen: ScreenState) {
    self.init(
      app: screen.app,
      bundleID: screen.bundleID,
      windowTitle: screen.window,
      url: screen.url,
      isBrowser: screen.isBrowser)
  }
}

public struct PrivacyCaptureAssessment: Equatable, Sendable {
  public enum Decision: Equatable, Sendable {
    case allow
    case allowRedacted
    case pause(String)
  }

  public let decision: Decision
  public let redactionPlan: ScreenshotRedactionPlan
  public let reason: String?

  public var isAllowed: Bool {
    if case .pause = decision { return false }
    return true
  }
}

/// Pure fail-closed policy decisions shared by the agent loop, capture controller, and upload gate.
public enum PrivacyPolicyEngine {
  private static func normalize(_ value: String?) -> String {
    value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
  }

  static func wildcardMatch(pattern: String, value: String) -> Bool {
    if pattern.isEmpty || value.isEmpty { return false }
    if !pattern.contains("*") { return pattern == value }
    let parts = pattern.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
    var remainder = value[...]
    var first = true
    for part in parts {
      if part.isEmpty { continue }
      if first && !pattern.hasPrefix("*") {
        guard remainder.hasPrefix(part) else { return false }
        remainder = remainder.dropFirst(part.count)
      } else if let range = remainder.range(of: part) {
        remainder = remainder[range.upperBound...]
      } else {
        return false
      }
      first = false
    }
    if !pattern.hasSuffix("*"), let last = parts.last, !last.isEmpty {
      return value.hasSuffix(last)
    }
    return true
  }

  public static func permission(forApp name: String, bundleID: String?, in profile: PermissionProfile?) -> PermissionLevel {
    guard let profile else { return .allow }
    let appName = normalize(name)
    let bundle = normalize(bundleID)
    var best: (specificity: Int, permission: PermissionLevel)?
    for rule in profile.appRules where !rule.pattern.isEmpty {
      let pattern = rule.pattern
      let matches = (!appName.isEmpty && wildcardMatch(pattern: pattern, value: appName))
        || (!bundle.isEmpty && wildcardMatch(pattern: pattern, value: bundle))
      guard matches else { continue }
      let specificity = pattern.filter { $0 != "*" }.count
      if let current = best {
        if specificity > current.specificity
          || (specificity == current.specificity && rule.permission.restrictiveness > current.permission.restrictiveness)
        {
          best = (specificity, rule.permission)
        }
      } else {
        best = (specificity, rule.permission)
      }
    }
    return best?.permission ?? profile.defaultAppPermission
  }

  public static func permission(forHost host: String, in profile: PermissionProfile?) -> PermissionLevel {
    guard let profile else { return .allow }
    let normalized = SitePermissionRule.normalize(host)
    guard !normalized.isEmpty else { return .block }
    var best: (specificity: Int, permission: PermissionLevel)?
    for rule in profile.siteRules where !rule.pattern.isEmpty {
      let pattern = rule.pattern
      let candidates = normalized.split(separator: ".").map(String.init)
      var matches = wildcardMatch(pattern: pattern, value: normalized)
      if !matches, pattern.hasPrefix("*.") {
        let suffix = String(pattern.dropFirst(2))
        matches = normalized == suffix || normalized.hasSuffix("." + suffix)
      }
      if !matches, !pattern.contains(".") {
        // A bare label such as "example" matches its registrable domain and subdomains.
        matches = candidates.contains(pattern)
      }
      guard matches else { continue }
      let specificity = pattern.filter { $0 != "*" }.count
      if let current = best {
        if specificity > current.specificity
          || (specificity == current.specificity && rule.permission.restrictiveness > current.permission.restrictiveness)
        {
          best = (specificity, rule.permission)
        }
      } else {
        best = (specificity, rule.permission)
      }
    }
    return best?.permission ?? profile.defaultSitePermission
  }

  public static func permission(for url: URL, in profile: PermissionProfile?) -> PermissionLevel {
    guard let host = url.host() else { return .block }
    return permission(forHost: host, in: profile)
  }

  public static func captureAssessment(
    policy: PrivacyPolicy,
    appName: String,
    bundleID: String?,
    windowTitle: String?,
    observedText: String? = nil
  ) -> PrivacyCaptureAssessment {
    if policy.excludePrivateBrowsing,
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: appName, bundleID: bundleID, windowTitle: windowTitle)
    {
      return PrivacyCaptureAssessment(
        decision: .pause("Private browsing windows are excluded from screen capture."),
        redactionPlan: ScreenshotRedactionPlan(),
        reason: "private-browsing")
    }
    if policy.capture.pauseOnSensitiveContent,
      let observedText,
      SensitiveContentDetector.containsSensitiveContent(observedText)
    {
      return PrivacyCaptureAssessment(
        decision: .pause("Sensitive content was detected on screen; screen capture is paused."),
        redactionPlan: ScreenshotRedactionPlan(),
        reason: "sensitive-content")
    }
    let redactWhole = policy.capture.redaction.redactWholeFrameForSensitiveContent
      && (observedText.map { SensitiveContentDetector.containsSensitiveContent($0) } ?? false)
    let plan = ScreenshotRedactionPlan(
      regions: policy.capture.redaction.regions,
      redactWholeFrame: redactWhole)
    return PrivacyCaptureAssessment(
      decision: plan.hasWork ? .allowRedacted : .allow,
      redactionPlan: plan,
      reason: nil)
  }

  private static func isObservationOnly(_ step: AgentStep) -> Bool {
    switch step {
    case .wait, .scroll, .answer, .ask:
      return true
    case .open, .search, .url, .click, .type, .press:
      return false
    }
  }

  private static func siteRulesRestrict(_ profile: PermissionProfile?) -> Bool {
    guard let profile else { return false }
    return profile.defaultSitePermission != .allow || !profile.siteRules.isEmpty
  }

  /// Gate for user-triggered actions: Control Center gestures, voice control, dwell, file drops,
  /// undo, local bar/Panel commands and workflow replay. Observation stays available in read-only
  /// mode, while blocked apps, private browsing windows, read-only app/site rules and unknown
  /// browser sites under restricted profiles fail closed for mutations.
  public static func evaluateDirectAction(
    _ action: String,
    context: PrivacyActionContext,
    policy: PrivacyPolicy,
    observationOnly: Bool = false
  ) -> PrivacyStepVerdict {
    let profile = policy.activeProfile
    if policy.isReadOnly && !observationOnly {
      return .refuse("Read-only mode is on; Windwake will only observe and answer.")
    }
    if AgentPolicy.isBlocked(app: context.app) {
      return .refuse("\(ScreenState.clean(context.app, 60)) is off limits to the agent.")
    }
    if policy.excludePrivateBrowsing,
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: context.app, bundleID: context.bundleID, windowTitle: context.windowTitle)
    {
      return .refuse("Private browsing windows are excluded.")
    }
    let screenPermission = permission(
      forApp: context.app, bundleID: context.bundleID, in: profile)
    if screenPermission == .block {
      return .refuse(
        "\(ScreenState.clean(context.app, 60)) is blocked by the active permission profile.")
    }
    if screenPermission == .readOnly && !observationOnly {
      return .refuse(
        "\(ScreenState.clean(context.app, 60)) is read-only in the active permission profile.")
    }
    if let url = context.url {
      let sitePermission = permission(for: url, in: profile)
      if sitePermission == .block {
        return .refuse("This site is blocked by the active permission profile.")
      }
      if sitePermission == .readOnly && !observationOnly {
        return .refuse("This site is read-only in the active permission profile.")
      }
    } else if context.isBrowser, !observationOnly, siteRulesRestrict(profile) {
      return .refuse(
        "The current site could not be identified; site rules are active in the permission profile.")
    }
    return .allow
  }

  /// Site-only gate for local commands that resolve an address before the browser is chosen.
  public static func evaluateSite(
    _ url: URL,
    policy: PrivacyPolicy,
    observationOnly: Bool = false
  ) -> PrivacyStepVerdict {
    if policy.isReadOnly && !observationOnly {
      return .refuse("Read-only mode is on; Windwake will only observe and answer.")
    }
    let profile = policy.activeProfile
    let sitePermission = permission(for: url, in: profile)
    if sitePermission == .block {
      return .refuse("This site is blocked by the active permission profile.")
    }
    if sitePermission == .readOnly && !observationOnly {
      return .refuse("This site is read-only in the active permission profile.")
    }
    return .allow
  }

  /// Evaluates a candidate agent step against read-only mode, app/site profiles, and private
  /// browsing exclusions. Refusals are fail-closed and contain no untrusted content excerpts.
  public static func evaluate(
    step: AgentStep,
    on screen: ScreenState,
    policy: PrivacyPolicy,
    granted: Set<String> = [],
    resolveBundleID: ((String) -> String?)? = nil,
    treatScrollAsMutation: Bool = false
  ) -> PrivacyStepVerdict {
    var observationOnly = isObservationOnly(step)
    if case .scroll = step, treatScrollAsMutation { observationOnly = false }
    let context = PrivacyActionContext(screen: screen)
    if case .refuse(let reason) = evaluateDirectAction(
      "step", context: context, policy: policy, observationOnly: observationOnly)
    {
      return .refuse(reason)
    }
    let profile = policy.activeProfile
    switch step {
    case .open(let app):
      if AgentPolicy.isBlocked(app: app) {
        return .refuse("\(ScreenState.clean(app, 60)) is off limits to the agent.")
      }
      let resolvedBundle =
        resolveBundleID?(app)
        ?? (app.caseInsensitiveCompare(screen.app) == .orderedSame ? screen.bundleID : nil)
      let targetPermission = permission(
        forApp: app, bundleID: resolvedBundle, in: profile)
      if targetPermission == .block {
        return .refuse("\(ScreenState.clean(app, 60)) is blocked by the active permission profile.")
      }
      return .allow
    case .url(let url):
      return evaluateSite(url, policy: policy, observationOnly: observationOnly)
    case .search:
      // Search navigates a browser to the default engine; evaluate a conservative host.
      let sitePermission = permission(forHost: "www.google.com", in: profile)
      if sitePermission == .block {
        return .refuse("Web search is blocked by the active permission profile.")
      }
      if sitePermission == .readOnly && !observationOnly {
        return .refuse("Web search is read-only in the active permission profile.")
      }
      return .allow
    case .click, .type, .press:
      return .allow
    case .scroll, .wait, .answer, .ask:
      return .allow
    }
  }
}

// MARK: - Outgoing data preview

public enum OutgoingPayloadKind: String, Codable, Sendable {
  case text
  case visual
  case search
  case url
  case memory
}

public struct OutgoingDataPreview: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let createdAt: Date
  public let kind: OutgoingPayloadKind
  public let destination: String
  public let provider: String?
  public let modelID: String?
  public let includesImage: Bool
  public let characterCount: Int
  public let byteCount: Int?
  public let estimatedTokens: Int?
  public let containsRedactions: Bool
  public let redactedPreview: String
  public let includedSections: [String]
  public let excludedSections: [String]
  public let sourceApps: [String]
  public let warnings: [String]

  public init(
    id: UUID = UUID(),
    createdAt: Date = Date(),
    kind: OutgoingPayloadKind,
    destination: String,
    provider: String? = nil,
    modelID: String? = nil,
    includesImage: Bool = false,
    characterCount: Int = 0,
    byteCount: Int? = nil,
    estimatedTokens: Int? = nil,
    containsRedactions: Bool = false,
    redactedPreview: String,
    includedSections: [String],
    excludedSections: [String],
    sourceApps: [String] = [],
    warnings: [String] = []
  ) {
    self.id = id
    self.createdAt = createdAt
    self.kind = kind
    self.destination = PrivacyRedactor.concise(destination, limit: 120)
    self.provider = provider.map { PrivacyRedactor.concise($0, limit: 80) }
    self.modelID = modelID.map { PrivacyRedactor.concise($0, limit: 120) }
    self.includesImage = includesImage
    self.characterCount = max(0, characterCount)
    self.byteCount = byteCount
    self.estimatedTokens = estimatedTokens
    self.containsRedactions = containsRedactions
    self.redactedPreview = String(redactedPreview.prefix(600))
    self.includedSections = includedSections
    self.excludedSections = excludedSections
    self.sourceApps = sourceApps
    self.warnings = warnings
  }
}

public enum OutgoingDataPreviewBuilder {
  public static func text(
    user: String,
    system: String = "",
    destination: String,
    provider: String? = nil,
    modelID: String? = nil,
    sourceApps: [String] = []
  ) -> OutgoingDataPreview {
    let sanitized = SensitiveContentDetector.sanitize(user)
    let preview = String(sanitized.text.prefix(400)) + (sanitized.text.count > 400 ? "…" : "")
    return OutgoingDataPreview(
      kind: .text,
      destination: destination,
      provider: provider,
      modelID: modelID,
      includesImage: false,
      characterCount: user.count,
      byteCount: user.utf8.count,
      estimatedTokens: max(1, user.count / 4),
      containsRedactions: sanitized.redacted,
      redactedPreview: preview,
      includedSections: [
        "Goal and current screen text (untrusted content markers preserved)",
        "Visible app controls and allowed app names",
        system.isEmpty ? "System instructions" : "System instructions (\(system.count) chars)",
      ],
      excludedSections: [
        "Password field values", "Blocked apps", "Hidden or ungranted app content",
        "Raw model reasoning", "Other tasks or memory unless opted in",
      ],
      sourceApps: sourceApps,
      warnings: ["Screen and page text can contain private information. Review before continuing."]
    )
  }

  public static func visual(
    targetAppName: String,
    width: Int,
    height: Int,
    byteCount: Int,
    destination: String,
    provider: String? = nil,
    modelID: String? = nil,
    redaction: ScreenshotRedactionAttestation,
    sourceApps: [String] = []
  ) -> OutgoingDataPreview {
    let target = PrivacyRedactor.concise(targetAppName, limit: 80)
    let redactionText = redaction.applied
      ? (redaction.wholeFrameRedacted ? "whole frame redacted" : "\(redaction.regionCount) redaction region(s) applied")
      : "not applied"
    var warnings = [
      "Explicit visual consent is required before a frame can be uploaded.",
      "Audio and replay video are never uploaded.",
    ]
    if !redaction.applied {
      warnings.append("No redaction attestation is available; upload will be refused when required.")
    }
    return OutgoingDataPreview(
      kind: .visual,
      destination: destination,
      provider: provider,
      modelID: modelID,
      includesImage: true,
      characterCount: 0,
      byteCount: max(0, byteCount),
      estimatedTokens: nil,
      containsRedactions: redaction.applied && (redaction.regionCount > 0 || redaction.wholeFrameRedacted),
      redactedPreview: "Image from \(target), \(max(0, width))×\(max(0, height)), \(max(0, byteCount)) bytes (\(redactionText)). Raw pixels are not shown in activity logs.",
      includedSections: ["One still frame", "Untrusted visual-context addendum"],
      excludedSections: ["Audio", "Video/replay", "Unapproved or excluded windows", "Private browsing windows"],
      sourceApps: sourceApps.isEmpty ? [target] : sourceApps,
      warnings: warnings
    )
  }

  public static func search(
    query: String,
    searchEngine: String = "Google",
    sourceApps: [String] = []
  ) -> OutgoingDataPreview {
    let sanitized = SensitiveContentDetector.sanitize(query)
    return OutgoingDataPreview(
      kind: .search,
      destination: searchEngine,
      includesImage: false,
      characterCount: query.count,
      byteCount: query.utf8.count,
      estimatedTokens: nil,
      containsRedactions: sanitized.redacted,
      redactedPreview: String(sanitized.text.prefix(300)),
      includedSections: ["Search query in browser address"],
      excludedSections: ["System prompt", "Screen content", "Memory"],
      sourceApps: sourceApps,
      warnings: ["Your default browser and search engine receive this query."]
    )
  }

  public static func url(_ url: URL, sourceApps: [String] = []) -> OutgoingDataPreview {
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.query = nil
    components?.fragment = nil
    components?.user = nil
    components?.password = nil
    let safe = components?.string ?? url.host() ?? "invalid URL"
    return OutgoingDataPreview(
      kind: .url,
      destination: url.host() ?? "unknown host",
      includesImage: false,
      characterCount: safe.count,
      byteCount: safe.utf8.count,
      containsRedactions: false,
      redactedPreview: safe,
      includedSections: ["Address without query or fragment"],
      excludedSections: ["Query strings", "Fragments", "Memory"],
      sourceApps: sourceApps,
      warnings: []
    )
  }

  public static func memory(text: String, destination: String) -> OutgoingDataPreview {
    let sanitized = SensitiveContentDetector.sanitize(text)
    return OutgoingDataPreview(
      kind: .memory,
      destination: destination,
      characterCount: text.count,
      byteCount: text.utf8.count,
      estimatedTokens: max(1, text.count / 4),
      containsRedactions: sanitized.redacted,
      redactedPreview: String(sanitized.text.prefix(300)),
      includedSections: ["Explicitly enabled local memory entries relevant to this request"],
      excludedSections: ["Expired entries", "Private mode", "Secrets and credentials"],
      warnings: ["Review local memory in Settings before sending a task."]
    )
  }
}

// MARK: - Network activity

public enum NetworkPurpose: String, CaseIterable, Codable, Sendable {
  case modelInference
  case modelCatalog
  case oauthSignIn
  case oauthTokenRefresh
  case connectionTest
  case searchNavigation
  case urlNavigation

  public var title: String {
    switch self {
    case .modelInference: "Model request"
    case .modelCatalog: "Model catalog"
    case .oauthSignIn: "Sign-in"
    case .oauthTokenRefresh: "Token refresh"
    case .connectionTest: "Connection test"
    case .searchNavigation: "Web search"
    case .urlNavigation: "Browser navigation"
    }
  }
}

public struct NetworkActivityEntry: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let timestamp: Date
  public let host: String
  public let method: String
  public let purpose: NetworkPurpose
  public let taskID: UUID?
  public let accountLabel: String?
  public let bytesOut: Int?
  public let statusCode: Int?
  public let outcome: String

  public init(
    id: UUID = UUID(),
    timestamp: Date = Date(),
    host: String,
    method: String,
    purpose: NetworkPurpose,
    taskID: UUID? = nil,
    accountLabel: String? = nil,
    bytesOut: Int? = nil,
    statusCode: Int? = nil,
    outcome: String = ""
  ) {
    self.id = id
    self.timestamp = timestamp
    self.host = NetworkActivityLog.sanitizeHost(host)
    self.method = method.uppercased()
    self.purpose = purpose
    self.taskID = taskID
    self.accountLabel = accountLabel.map { PrivacyRedactor.concise($0, limit: 60) }
    self.bytesOut = bytesOut
    self.statusCode = statusCode
    self.outcome = PrivacyRedactor.concise(outcome, limit: 120)
  }
}

/// Bounded metadata-only network activity log. It never stores URLs with queries, headers,
/// request bodies, credentials, or tokens.
public struct NetworkActivityLog: Equatable, Codable, Sendable {
  public internal(set) var entries: [NetworkActivityEntry]
  public var limit: Int

  public init(entries: [NetworkActivityEntry] = [], limit: Int = 100) {
    self.limit = min(max(limit, 10), 1000)
    self.entries = Array(entries.suffix(self.limit))
  }

  public static func sanitizeHost(_ raw: String) -> String {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let schemeRange = text.range(of: "://") {
      text = String(text[schemeRange.upperBound...])
    }
    if let slash = text.firstIndex(of: "/") { text = String(text[..<slash]) }
    if let question = text.firstIndex(of: "?") { text = String(text[..<question]) }
    if let hash = text.firstIndex(of: "#") { text = String(text[..<hash]) }
    if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
    if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
      text = String(text[text.index(after: text.startIndex)..<end])
    } else if let colon = text.firstIndex(of: ":") {
      text = String(text[..<colon])
    }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
    let cleaned = text.unicodeScalars.filter { allowed.contains($0) || $0 == ":" }.map(String.init).joined()
    return cleaned.isEmpty ? "unknown" : String(cleaned.prefix(120))
  }

  public mutating func record(_ entry: NetworkActivityEntry) {
    entries.append(entry)
    if entries.count > limit {
      entries.removeFirst(entries.count - limit)
    }
  }

  public mutating func record(
    host: String,
    method: String = "POST",
    purpose: NetworkPurpose,
    taskID: UUID? = nil,
    accountLabel: String? = nil,
    bytesOut: Int? = nil,
    statusCode: Int? = nil,
    outcome: String = "",
    at date: Date = Date()
  ) {
    record(
      NetworkActivityEntry(
        timestamp: date, host: host, method: method, purpose: purpose, taskID: taskID,
        accountLabel: accountLabel, bytesOut: bytesOut, statusCode: statusCode, outcome: outcome))
  }

  public mutating func record(url: URL, method: String = "GET", purpose: NetworkPurpose, taskID: UUID? = nil, statusCode: Int? = nil, outcome: String = "", at date: Date = Date()) {
    record(
      NetworkActivityEntry(
        timestamp: date, host: url.host() ?? "unknown", method: method, purpose: purpose,
        taskID: taskID, statusCode: statusCode, outcome: outcome))
  }

  public mutating func clear() {
    entries.removeAll()
  }

  public mutating func prune(keeping limit: Int) {
    self.limit = min(max(limit, 10), 1000)
    if entries.count > self.limit {
      entries.removeFirst(entries.count - self.limit)
    }
  }
}

// MARK: - Indicators

public struct PrivacyIndicator: Equatable, Codable, Sendable {
  public enum Level: Int, Codable, Comparable, Equatable, Sendable {
    case quiet = 0
    case active = 1
    case attention = 2
    case danger = 3

    public static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
  }

  public let title: String
  public let detail: String
  public let level: Level
  public let symbol: String
  public let isCaptureActive: Bool
  public let isRecording: Bool
  public let hasPendingApproval: Bool
  public let isReadOnly: Bool
  public let isPrivateMode: Bool
  public let isListening: Bool
  public let memoryEnabled: Bool

  public init(
    title: String,
    detail: String,
    level: Level,
    symbol: String,
    isCaptureActive: Bool = false,
    isRecording: Bool = false,
    hasPendingApproval: Bool = false,
    isReadOnly: Bool = false,
    isPrivateMode: Bool = false,
    isListening: Bool = false,
    memoryEnabled: Bool = false
  ) {
    self.title = title
    self.detail = detail
    self.level = level
    self.symbol = symbol
    self.isCaptureActive = isCaptureActive
    self.isRecording = isRecording
    self.hasPendingApproval = hasPendingApproval
    self.isReadOnly = isReadOnly
    self.isPrivateMode = isPrivateMode
    self.isListening = isListening
    self.memoryEnabled = memoryEnabled
  }
}

public enum PrivacyIndicatorBuilder {
  public static func make(
    captureStatus: CaptureStatus,
    policy: PrivacyPolicy,
    isListening: Bool = false,
    hasPendingApproval: Bool = false,
    hasPendingVisualConsent: Bool = false,
    memoryEnabled: Bool = false
  ) -> PrivacyIndicator {
    let readOnly = policy.isReadOnly
    let privateMode = policy.privateMode
    let listening = isListening
    let flags = (
      capture: captureStatus.isCapturing, recording: captureStatus.isRecording,
      pending: hasPendingApproval || hasPendingVisualConsent
    )
    func indicator(
      _ title: String, _ detail: String, _ level: PrivacyIndicator.Level, _ symbol: String
    ) -> PrivacyIndicator {
      PrivacyIndicator(
        title: title, detail: detail, level: level, symbol: symbol,
        isCaptureActive: flags.capture, isRecording: flags.recording,
        hasPendingApproval: flags.pending, isReadOnly: readOnly, isPrivateMode: privateMode,
        isListening: listening, memoryEnabled: memoryEnabled && !privateMode)
    }
    switch captureStatus {
    case .live(let target, _, _, let recording, let seconds):
      if recording {
        return indicator(
          "Local screen recording",
          "\(target) · \(seconds)s · Audio off · Stored only on this Mac",
          .danger, "record.circle.fill")
      }
      return indicator(
        "Live screen capture",
        "\(target) · Audio off · Only approved frames can leave this Mac",
        .active, "dot.radiowaves.left.and.right")
    case .capturingStill(let target):
      return indicator(
        "Capturing still frame", "\(target) · Audio off · Preview before upload",
        .active, "camera.viewfinder")
    case .requestingPermission:
      return indicator(
        "Requesting Screen Recording access", "Nothing is captured until macOS allows it.",
        .attention, "lock.shield")
    case .pausedSensitive(let reason):
      return indicator("Capture paused", reason, .attention, "pause.circle.fill")
    case .permissionDenied(let reason):
      return indicator("Screen access off", reason, .attention, "eye.slash")
    case .failed(let reason):
      return indicator("Capture error", reason, .danger, "exclamationmark.triangle.fill")
    case .stopping:
      return indicator("Stopping screen capture", "Releasing capture resources.", .quiet, "stop.circle")
    case .accessibilityOnly, .armed:
      if flags.capture {
        return indicator("Screen capture ready", captureStatus.label, .active, captureStatus.symbol)
      }
      if flags.pending {
        return indicator(
          "Approval needed",
          hasPendingVisualConsent ? "Review the screenshot preview before anything is sent." : "A step is waiting for your decision.",
          .attention, "hand.raised.fill")
      }
      if readOnly {
        return indicator("Read-only mode", "Windwake can observe and answer, but will not click, type, or navigate.", .attention, "lock.fill")
      }
      if privateMode {
        return indicator("Private mode", "Memory, persistent history, and saved screenshots are off.", .quiet, "eye.slash")
      }
      if listening {
        return indicator("Microphone listening", "On-device speech recognition only.", .active, "mic.fill")
      }
      return indicator("Private by default", "Accessibility-only observation · no screen capture", .quiet, "hand.raised")
    }
  }
}

// MARK: - Retention helpers (workspace state defined in Workspace.swift)

public struct RetentionPruneSummary: Equatable, Sendable {
  public var removedTasks = 0
  public var removedTimelineEvents = 0
  public var removedScreenshots = 0
  public var removedReplays = 0
  public var removedNetworkEntries = 0
  public var removedUsageRecords = 0
  public var removedPerformanceRecords = 0

  public init() {}

  public var isEmpty: Bool {
    removedTasks == 0 && removedTimelineEvents == 0 && removedScreenshots == 0
      && removedReplays == 0 && removedNetworkEntries == 0
      && removedUsageRecords == 0 && removedPerformanceRecords == 0
  }
}

public enum RetentionEngine {
  public static func prune(
    state: inout WorkspaceState,
    policy: DataRetentionPolicy,
    now: Date = Date()
  ) -> RetentionPruneSummary {
    var summary = RetentionPruneSummary()
    let taskCutoff = now.addingTimeInterval(-Double(policy.maxTaskAgeDays) * 86_400)
    let screenshotCutoff = now.addingTimeInterval(-Double(policy.maxScreenshotAgeDays) * 86_400)
    let replayCutoff = now.addingTimeInterval(-Double(policy.maxReplayAgeDays) * 86_400)

    let activeStatuses: Set<TaskStatus> = [.queued, .running, .pendingApproval, .paused]
    let expiredTaskIDs = Set(
      state.tasks.filter { !activeStatuses.contains($0.status) && $0.updatedAt < taskCutoff }.map(\.id))
    if !expiredTaskIDs.isEmpty {
      let before = state.tasks.count
      state.tasks.removeAll { expiredTaskIDs.contains($0.id) }
      state.pendingApprovals.removeAll { expiredTaskIDs.contains($0.taskID) }
      summary.removedTasks += before - state.tasks.count
    }

    if state.tasks.count > policy.maxHistoryTasks {
      let overflow = state.tasks.count - policy.maxHistoryTasks
      let candidates = state.tasks
        .filter { !activeStatuses.contains($0.status) }
        .sorted { lhs, rhs in
          if lhs.favorite != rhs.favorite { return !lhs.favorite && rhs.favorite }
          return lhs.updatedAt < rhs.updatedAt
        }
      let removeIDs = Set(candidates.prefix(overflow).map(\.id))
      let before = state.tasks.count
      state.tasks.removeAll { removeIDs.contains($0.id) }
      state.pendingApprovals.removeAll { removeIDs.contains($0.taskID) }
      summary.removedTasks += before - state.tasks.count
    }

    for index in state.tasks.indices {
      let timeline = state.tasks[index].timeline
      if timeline.count > policy.maxTimelineEventsPerTask {
        let drop = timeline.count - policy.maxTimelineEventsPerTask
        state.tasks[index].timeline.removeFirst(drop)
        summary.removedTimelineEvents += drop
      }
    }

    let beforeScreenshots = state.screenshotHistory.count
    let keptScreenshots = state.screenshotHistory
      .filter { $0.createdAt >= screenshotCutoff }
      .sorted { $0.createdAt > $1.createdAt }
      .prefix(policy.maxScreenshotHistory)
    state.screenshotHistory = Array(keptScreenshots)
    summary.removedScreenshots += beforeScreenshots - state.screenshotHistory.count

    let beforeReplays = state.replayHistory.count
    let keptReplays = state.replayHistory
      .filter { $0.endedAt >= replayCutoff }
      .sorted { $0.endedAt > $1.endedAt }
      .prefix(policy.maxReplayHistory)
    state.replayHistory = Array(keptReplays)
    summary.removedReplays += beforeReplays - state.replayHistory.count

    if state.networkActivity.entries.count > policy.maxNetworkEntries {
      let drop = state.networkActivity.entries.count - policy.maxNetworkEntries
      state.networkActivity.entries.removeFirst(drop)
      summary.removedNetworkEntries += drop
    }

    let beforeUsage = state.usage.count
    state.usage.removeAll { $0.timestamp < taskCutoff }
    summary.removedUsageRecords += beforeUsage - state.usage.count

    let beforePerformance = state.performance.count
    state.performance.removeAll { $0.timestamp < taskCutoff }
    summary.removedPerformanceRecords += beforePerformance - state.performance.count

    return summary
  }
}
