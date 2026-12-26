import Foundation

/// A validated input a workflow can ask for before replay.
public enum WorkflowParameterKind: String, Codable, Sendable, CaseIterable, Hashable {
  case text
  case choice
  case number
  case toggle
}

public struct WorkflowParameter: Equatable, Sendable {
  public var key: String
  public var label: String
  public var kind: WorkflowParameterKind
  public var defaultValue: String
  public var choices: [String]
  public var isRequired: Bool
  public var maxLength: Int
  public var isSensitive: Bool

  public init(
    key: String,
    label: String,
    kind: WorkflowParameterKind = .text,
    defaultValue: String = "",
    choices: [String] = [],
    isRequired: Bool = true,
    maxLength: Int = 120,
    isSensitive: Bool = false
  ) {
    self.key = key
    self.label = label
    self.kind = kind
    self.defaultValue = defaultValue
    self.choices = choices
    self.isRequired = isRequired
    self.maxLength = maxLength
    self.isSensitive = isSensitive
  }

  public func validated() throws -> WorkflowParameter {
    var value = self
    guard let key = WorkflowValidation.parameterKey(key) else {
      throw Problem("Parameter key must start with a lowercase letter and use a-z, 0-9 or _.")
    }
    value.key = key
    value.label = try WorkflowValidation.text(
      label, max: 60, what: "Parameter label")
    guard (1...2000).contains(maxLength) else {
      throw Problem("Parameter length limit must be between 1 and 2000.")
    }
    value.maxLength = maxLength
    if isSensitive, !defaultValue.isEmpty {
      throw Problem("Sensitive parameters cannot store a default value.")
    }
    switch kind {
    case .text:
      value.choices = []
      if !defaultValue.isEmpty {
        _ = try WorkflowValidation.parameterValue(defaultValue, maxLength: maxLength, what: "Default value")
      }
    case .choice:
      guard (1...20).contains(choices.count) else {
        throw Problem("Choice parameters need 1 to 20 choices.")
      }
      var seen = Set<String>()
      var cleaned: [String] = []
      for choice in choices {
        let item = try WorkflowValidation.text(choice, max: 80, what: "Choice")
        let key = item.lowercased()
        guard seen.insert(key).inserted else {
          throw Problem("Choices must be unique.")
        }
        guard item.count <= maxLength else {
          throw Problem("A choice is longer than the parameter limit.")
        }
        cleaned.append(item)
      }
      value.choices = cleaned
      if !defaultValue.isEmpty {
        guard cleaned.contains(defaultValue) else {
          throw Problem("Default value must be one of the choices.")
        }
      }
    case .number:
      value.choices = []
      if !defaultValue.isEmpty {
        _ = try WorkflowValidation.number(defaultValue, maxLength: maxLength)
      }
    case .toggle:
      value.choices = []
      if !defaultValue.isEmpty, !["true", "false"].contains(defaultValue) {
        throw Problem("Toggle defaults must be true or false.")
      }
    }
    return value
  }

  public func validatedValue(_ raw: String) throws -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      if isRequired {
        throw Problem("\(label) is required.")
      }
      return ""
    }
    switch kind {
    case .text:
      return try WorkflowValidation.parameterValue(
        trimmed, maxLength: maxLength, what: label)
    case .choice:
      guard choices.contains(trimmed) else {
        throw Problem("\(label) must be one of the listed choices.")
      }
      return trimmed
    case .number:
      return try WorkflowValidation.number(trimmed, maxLength: maxLength)
    case .toggle:
      let lower = trimmed.lowercased()
      guard ["true", "false"].contains(lower) else {
        throw Problem("\(label) must be true or false.")
      }
      return lower
    }
  }
}

/// Semantic, validated actions. There is deliberately no shell, script or arbitrary key-code kind.
public enum WorkflowAction: Equatable, Sendable {
  case openApp(String)
  case search(String)
  case openURL(URL)
  case shortcut(String)
  case scroll(String)
  case click(label: String, kind: ScreenControl.Kind?)
  case type(label: String, kind: ScreenControl.Kind?, value: String, submit: Bool)

  public static let supportedShortcutNames: Set<String> = [
    "newTab", "find", "reload", "back", "address", "new",
  ]

  public func validated(parameters: [WorkflowParameter]) throws -> WorkflowAction {
    let keys = Set(parameters.map(\.key))
    switch self {
    case .openApp(let app):
      return .openApp(try WorkflowValidation.appName(app))
    case .search(let query):
      let template = try WorkflowValidation.template(
        query, max: 400, parameters: keys, what: "Search query")
      return .search(template)
    case .openURL(let url):
      return .openURL(try WorkflowValidation.url(url.absoluteString))
    case .shortcut(let name):
      guard Self.supportedShortcutNames.contains(name) else {
        throw Problem("Unsupported shortcut in workflow.")
      }
      return .shortcut(name)
    case .scroll(let direction):
      guard ["up", "down"].contains(direction) else {
        throw Problem("Unsupported scroll direction in workflow.")
      }
      return .scroll(direction)
    case .click(let label, let kind):
      let template = try WorkflowValidation.template(
        label, max: 120, parameters: keys, what: "Control label")
      return .click(label: template, kind: kind)
    case .type(let label, let kind, let value, let submit):
      let template = try WorkflowValidation.template(
        label, max: 120, parameters: keys, what: "Field label")
      if !template.contains("{{"), WorkflowValidation.isSensitiveControlLabel(template) {
        throw Problem("Typing into password or sensitive fields is off limits.")
      }
      let valueTemplate = try WorkflowValidation.template(
        value, max: 2000, parameters: keys, what: "Typed value")
      return .type(label: template, kind: kind, value: valueTemplate, submit: submit)
    }
  }

  /// A description that never contains a resolved parameter value.
  public var summary: String {
    switch self {
    case .openApp(let app): return "Open \(app)"
    case .search: return "Search the web"
    case .openURL(let url): return "Go to \(url.host ?? "a web address")"
    case .shortcut(let name): return "Shortcut \(name)"
    case .scroll(let direction): return "Scroll \(direction)"
    case .click(let label, _): return "Click “\(label)”"
    case .type(let label, _, _, let submit):
      return "Type in “\(label)”" + (submit ? " and press Return" : "")
    }
  }

  public var templates: [String] {
    switch self {
    case .search(let query): return [query]
    case .click(let label, _): return [label]
    case .type(let label, _, let value, _): return [label, value]
    default: return []
    }
  }
}

public enum FileChangeKind: String, Codable, Sendable, CaseIterable, Hashable {
  case created
  case modified
  case deleted
  case renamed
}

public enum CalendarTriggerEvent: String, Codable, Sendable, CaseIterable, Hashable {
  case starts
  case ends
  case created
}

public enum WorkflowSchedule: Equatable, Sendable {
  case once(Date)
  case daily(hour: Int, minute: Int, timeZone: String?)
  case weekly(weekdays: [Int], hour: Int, minute: Int, timeZone: String?)
  case interval(seconds: Int)

  public static let minimumIntervalSeconds = 60
  public static let maximumIntervalSeconds = 7 * 24 * 60 * 60

  public func validated() throws -> WorkflowSchedule {
    switch self {
    case .once(let at):
      return .once(at)
    case .daily(let hour, let minute, let timeZone):
      try Self.validateClock(hour: hour, minute: minute, timeZone: timeZone)
      return .daily(hour: hour, minute: minute, timeZone: try Self.cleanTimeZone(timeZone))
    case .weekly(let weekdays, let hour, let minute, let timeZone):
      try Self.validateClock(hour: hour, minute: minute, timeZone: timeZone)
      guard !weekdays.isEmpty, weekdays.count <= 7 else {
        throw Problem("Weekly schedules need 1 to 7 weekdays.")
      }
      guard weekdays.allSatisfy({ (1...7).contains($0) }) else {
        throw Problem("Weekdays must be between 1 (Sunday) and 7 (Saturday).")
      }
      guard Set(weekdays).count == weekdays.count else {
        throw Problem("Weekdays must not repeat.")
      }
      return .weekly(
        weekdays: weekdays.sorted(), hour: hour, minute: minute,
        timeZone: try Self.cleanTimeZone(timeZone))
    case .interval(let seconds):
      guard (Self.minimumIntervalSeconds...Self.maximumIntervalSeconds).contains(seconds) else {
        throw Problem("The recurrence interval must be between 1 minute and 7 days.")
      }
      return .interval(seconds: seconds)
    }
  }

  private static func validateClock(hour: Int, minute: Int, timeZone: String?) throws {
    guard (0...23).contains(hour), (0...59).contains(minute) else {
      throw Problem("Schedule time must be a valid hour and minute.")
    }
    _ = try cleanTimeZone(timeZone)
  }

  private static func cleanTimeZone(_ raw: String?) throws -> String? {
    guard let raw else { return nil }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { return nil }
    guard value.count <= 80,
      !value.unicodeScalars.contains(where: {
        $0 == "\n" || $0 == "\r" || CharacterSet.controlCharacters.contains($0)
      })
    else {
      throw Problem("Schedule time zone is invalid.")
    }
    guard TimeZone(identifier: value) != nil else {
      throw Problem("Schedule time zone is not recognized.")
    }
    return value
  }

  public var summary: String {
    switch self {
    case .once(let at):
      return "Once at \(ISO8601DateFormatter().string(from: at))"
    case .daily(let hour, let minute, let timeZone):
      let zone = timeZone.map { " (\($0))" } ?? ""
      return String(format: "Daily at %02d:%02d", hour, minute) + zone
    case .weekly(let weekdays, let hour, let minute, let timeZone):
      let zone = timeZone.map { " (\($0))" } ?? ""
      return String(format: "Weekly on %@ at %02d:%02d", weekdays.map(String.init).joined(separator: ","), hour, minute) + zone
    case .interval(let seconds):
      return "Every \(seconds) seconds"
    }
  }
}

/// The sources a workflow may opt into. Clipboard triggers require explicit opt-in.
public enum WorkflowTrigger: Equatable, Sendable {
  case schedule(WorkflowSchedule)
  case appLaunch(app: String)
  case fileFolder(path: String, changes: [FileChangeKind])
  case calendar(event: CalendarTriggerEvent, calendarID: String?, titleContains: String?)
  case clipboardChange(explicitOptIn: Bool)

  public func validated() throws -> WorkflowTrigger {
    switch self {
    case .schedule(let schedule):
      return .schedule(try schedule.validated())
    case .appLaunch(let app):
      return .appLaunch(app: try WorkflowValidation.appName(app))
    case .fileFolder(let path, let changes):
      let cleanedPath = try WorkflowValidation.filePath(path)
      guard !changes.isEmpty else {
        throw Problem("Choose at least one file change to watch.")
      }
      guard Set(changes).count == changes.count else {
        throw Problem("File change kinds must not repeat.")
      }
      return .fileFolder(path: cleanedPath, changes: changes)
    case .calendar(let event, let calendarID, let titleContains):
      var cleanID: String?
      if let calendarID {
        let trimmed = calendarID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          cleanID = try WorkflowValidation.text(trimmed, max: 120, what: "Calendar identifier")
        }
      }
      var cleanTitle: String?
      if let titleContains {
        let trimmed = titleContains.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
          cleanTitle = try WorkflowValidation.text(trimmed, max: 80, what: "Calendar title filter")
        }
      }
      return .calendar(event: event, calendarID: cleanID, titleContains: cleanTitle)
    case .clipboardChange(let explicitOptIn):
      guard explicitOptIn else {
        throw Problem("Clipboard triggers require explicit opt-in.")
      }
      return .clipboardChange(explicitOptIn: true)
    }
  }

  public var summary: String {
    switch self {
    case .schedule(let schedule): return schedule.summary
    case .appLaunch(let app): return "When \(app) launches"
    case .fileFolder(let path, let changes):
      return "When \(path) changes (\(changes.map(\.rawValue).sorted().joined(separator: ", ")))"
    case .calendar(let event, _, let titleContains):
      let filter = titleContains.map { " matching “\($0)”" } ?? ""
      return "When a calendar event \(event.rawValue)\(filter)"
    case .clipboardChange(let explicitOptIn):
      return explicitOptIn ? "When the clipboard changes (opt-in)" : "Clipboard trigger (off)"
    }
  }
}

public enum WorkflowNotificationPreference: String, Codable, Sendable, CaseIterable, Hashable {
  case always
  case onFailure
  case never
}

public enum WorkflowTrust: String, Codable, Sendable, Hashable {
  case local
  case reviewedImport
  case untrustedImport
}

/// A complete, validated workflow: semantic actions, parameters, aliases and triggers.
public struct WorkflowDefinition: Identifiable, Equatable, Sendable {
  public static let maximumActions = 30
  public static let maximumParameters = 20
  public static let maximumAliases = 10
  public static let maximumTriggers = 10

  public let id: UUID
  public var name: String
  public var target: String
  public var actions: [WorkflowAction]
  public var parameters: [WorkflowParameter]
  public var voiceAliases: [String]
  public var triggers: [WorkflowTrigger]
  public var notifications: WorkflowNotificationPreference
  public var isEnabled: Bool
  public var trust: WorkflowTrust
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(),
    name: String,
    target: String,
    actions: [WorkflowAction],
    parameters: [WorkflowParameter] = [],
    voiceAliases: [String] = [],
    triggers: [WorkflowTrigger] = [],
    notifications: WorkflowNotificationPreference = .onFailure,
    isEnabled: Bool = true,
    trust: WorkflowTrust = .local,
    createdAt: Date = Date(),
    updatedAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.target = target
    self.actions = actions
    self.parameters = parameters
    self.voiceAliases = voiceAliases
    self.triggers = triggers
    self.notifications = notifications
    self.isEnabled = isEnabled
    self.trust = trust
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
  }

  public var isRunnable: Bool {
    isEnabled && trust != .untrustedImport
  }

  public var usesClipboardTrigger: Bool {
    triggers.contains {
      if case .clipboardChange(let optIn) = $0 { return optIn }
      return false
    }
  }

  public var hasScheduleTrigger: Bool {
    triggers.contains {
      if case .schedule(_) = $0 { return true }
      return false
    }
  }

  public func validated() throws -> WorkflowDefinition {
    var value = self
    value.name = try WorkflowValidation.workflowName(name)
    value.target = try WorkflowValidation.appName(target)
    guard (1...Self.maximumActions).contains(actions.count) else {
      throw Problem("A workflow must have 1 to \(Self.maximumActions) actions.")
    }
    guard parameters.count <= Self.maximumParameters else {
      throw Problem("A workflow can have at most \(Self.maximumParameters) parameters.")
    }
    var seenKeys = Set<String>()
    var cleanedParameters: [WorkflowParameter] = []
    cleanedParameters.reserveCapacity(parameters.count)
    for parameter in parameters {
      let clean = try parameter.validated()
      guard seenKeys.insert(clean.key).inserted else {
        throw Problem("Parameter keys must be unique.")
      }
      cleanedParameters.append(clean)
    }
    value.parameters = cleanedParameters
    value.actions = try actions.map { try $0.validated(parameters: cleanedParameters) }

    guard voiceAliases.count <= Self.maximumAliases else {
      throw Problem("A workflow can have at most \(Self.maximumAliases) voice aliases.")
    }
    var seenAliases = Set<String>()
    value.voiceAliases = try voiceAliases.map { alias in
      let clean = try WorkflowValidation.alias(alias)
      let key = WorkflowValidation.normalizedInvocation(clean)
      guard seenAliases.insert(key).inserted else {
        throw Problem("Voice aliases must be unique within a workflow.")
      }
      return clean
    }

    guard triggers.count <= Self.maximumTriggers else {
      throw Problem("A workflow can have at most \(Self.maximumTriggers) triggers.")
    }
    value.triggers = try triggers.map { try $0.validated() }
    if value.trust == .untrustedImport, value.isEnabled {
      throw Problem("Imported workflows must be reviewed before they can be enabled.")
    }
    return value
  }
}

public enum QuicklinkAction: Equatable, Sendable {
  case workflow(UUID)
  case url(URL)
  case openApp(String)

  public func validated() throws -> QuicklinkAction {
    switch self {
    case .workflow(let id): return .workflow(id)
    case .url(let url): return .url(try WorkflowValidation.url(url.absoluteString))
    case .openApp(let app): return .openApp(try WorkflowValidation.appName(app))
    }
  }
}

public struct Quicklink: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var phrase: String
  public var action: QuicklinkAction
  public var isEnabled: Bool
  public var trust: WorkflowTrust
  public var createdAt: Date
  public var updatedAt: Date

  public init(
    id: UUID = UUID(),
    name: String,
    phrase: String,
    action: QuicklinkAction,
    isEnabled: Bool = true,
    trust: WorkflowTrust = .local,
    createdAt: Date = Date(),
    updatedAt: Date? = nil
  ) {
    self.id = id
    self.name = name
    self.phrase = phrase
    self.action = action
    self.isEnabled = isEnabled
    self.trust = trust
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
  }

  public var isRunnable: Bool {
    isEnabled && trust != .untrustedImport
  }

  public func validated() throws -> Quicklink {
    var value = self
    value.name = try WorkflowValidation.text(name, max: 60, what: "Quicklink name")
    value.phrase = try WorkflowValidation.alias(phrase)
    value.action = try action.validated()
    if value.trust == .untrustedImport, value.isEnabled {
      throw Problem("Imported quicklinks must be reviewed before they can be enabled.")
    }
    return value
  }
}

/// Everything persisted in workflows.json.
public struct WorkflowLibrary: Equatable, Sendable {
  public var workflows: [WorkflowDefinition]
  public var quicklinks: [Quicklink]

  public init(workflows: [WorkflowDefinition] = [], quicklinks: [Quicklink] = []) {
    self.workflows = workflows
    self.quicklinks = quicklinks
  }

  public static let empty = WorkflowLibrary()

  public func validated() throws -> WorkflowLibrary {
    var workflowIDs = Set<UUID>()
    var workflowNames = Set<String>()
    var quicklinkIDs = Set<UUID>()
    var quicklinkNames = Set<String>()
    var invokedPhrases = Set<String>()

    var cleanWorkflows: [WorkflowDefinition] = []
    cleanWorkflows.reserveCapacity(workflows.count)
    for workflow in workflows {
      let clean = try workflow.validated()
      guard workflowIDs.insert(clean.id).inserted else {
        throw Problem("Duplicate workflow ID.")
      }
      guard workflowNames.insert(WorkflowValidation.nameKey(clean.name)).inserted else {
        throw Problem("Duplicate workflow name.")
      }
      for alias in clean.voiceAliases {
        let key = WorkflowValidation.normalizedInvocation(alias)
        guard invokedPhrases.insert(key).inserted else {
          throw Problem("Voice alias “\(alias)” is already used by another workflow or quicklink.")
        }
      }
      cleanWorkflows.append(clean)
    }

    var cleanQuicklinks: [Quicklink] = []
    cleanQuicklinks.reserveCapacity(quicklinks.count)
    for quicklink in quicklinks {
      let clean = try quicklink.validated()
      guard quicklinkIDs.insert(clean.id).inserted else {
        throw Problem("Duplicate quicklink ID.")
      }
      guard quicklinkNames.insert(WorkflowValidation.nameKey(clean.name)).inserted else {
        throw Problem("Duplicate quicklink name.")
      }
      let key = WorkflowValidation.normalizedInvocation(clean.phrase)
      guard invokedPhrases.insert(key).inserted else {
        throw Problem("Quicklink phrase “\(clean.phrase)” is already used by another workflow or quicklink.")
      }
      if case .workflow(let targetID) = clean.action {
        guard workflowIDs.contains(targetID) else {
          throw Problem("Quicklink references a missing workflow.")
        }
      }
      cleanQuicklinks.append(clean)
    }

    return WorkflowLibrary(workflows: cleanWorkflows, quicklinks: cleanQuicklinks)
  }
}

public enum WorkflowAliasTarget: Equatable, Sendable {
  case workflow(UUID)
  case quicklink(UUID)
}

/// Resolves custom voice aliases and quicklink phrases strictly (whole phrase, case-insensitive).
public struct WorkflowAliasIndex: Equatable, Sendable {
  private let entries: [String: WorkflowAliasTarget]

  public init(library: WorkflowLibrary) {
    var map: [String: WorkflowAliasTarget] = [:]
    for workflow in library.workflows where workflow.isRunnable {
      for alias in workflow.voiceAliases {
        let key = WorkflowValidation.normalizedInvocation(alias)
        if !key.isEmpty, map[key] == nil { map[key] = .workflow(workflow.id) }
      }
    }
    for quicklink in library.quicklinks where quicklink.isRunnable {
      let key = WorkflowValidation.normalizedInvocation(quicklink.phrase)
      if !key.isEmpty, map[key] == nil { map[key] = .quicklink(quicklink.id) }
    }
    entries = map
  }

  public func resolve(_ phrase: String) -> WorkflowAliasTarget? {
    let key = WorkflowValidation.normalizedInvocation(phrase)
    guard !key.isEmpty else { return nil }
    return entries[key]
  }

  public var count: Int { entries.count }
}

/// Shared validation rules so store, recorder, runtime and UI reject the same unsafe data.
public enum WorkflowValidation {
  public static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067,
    0x2068, 0x2069,
  ]

  private static let forbiddenAppNames: Set<String> = [
    "sh", "bash", "zsh", "fish", "dash", "python", "python3", "ruby", "perl", "osascript",
    "script editor", "automator", "shortcuts", "terminal",
  ]

  private static let reservedCommands: Set<String> = [
    "open safari", "open finder", "open notes", "open calculator", "open textedit",
    "new tab", "find", "reload", "scroll up", "scroll down", "stop", "cancel",
  ]

  private static let sensitiveWords: Set<String> = [
    "password", "passcode", "passwd", "secret", "pin", "token", "apikey", "cvv", "cvc",
    "ssn", "seed", "mnemonic", "recovery", "otp", "2fa", "verification", "credential",
    "credentials", "keychain", "passphrase",
  ]

  private static let sensitivePhrases: [String] = [
    "api key", "private key", "secret key", "credit card", "card number", "security code",
    "one time code", "one-time code", "social security", "recovery phrase", "seed phrase",
    "verification code", "passcode", "sign in password",
  ]

  public static func isSensitiveControlLabel(_ label: String) -> Bool {
    let text = label.lowercased()
      .replacingOccurrences(of: "_", with: " ")
      .replacingOccurrences(of: "-", with: " ")
      .replacingOccurrences(of: "’", with: "'")
    let words = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
    if !words.isDisjoint(with: sensitiveWords) { return true }
    return sensitivePhrases.contains { text.contains($0) }
  }

  public static func nameKey(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  public static func normalizedInvocation(_ raw: String) -> String {
    raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  public static func hasUnsupportedCharacters(_ raw: String, allowWhitespace: Bool = false) -> Bool {
    for scalar in raw.unicodeScalars {
      if bidiControls.contains(scalar.value) { return true }
      if scalar == "\n" || scalar == "\r" || scalar == "\t" {
        if !allowWhitespace { return true }
        continue
      }
      if CharacterSet.controlCharacters.contains(scalar) { return true }
    }
    return false
  }

  public static func text(_ raw: String, max: Int, what: String) throws -> String {
    guard !hasUnsupportedCharacters(raw) else {
      throw Problem("\(what) contains unsupported characters.")
    }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else {
      throw Problem("Enter \(what.lowercased()).")
    }
    guard value.count <= max else {
      throw Problem("\(what) must be \(max) characters or fewer.")
    }
    return value
  }

  public static func workflowName(_ raw: String) throws -> String {
    try text(raw, max: 60, what: "Workflow name")
  }

  public static func alias(_ raw: String) throws -> String {
    let value = try text(raw, max: 60, what: "Voice phrase")
    let normalized = Self.normalizedInvocation(value)
    guard !normalized.isEmpty, !reservedCommands.contains(normalized) else {
      throw Problem("That voice phrase is reserved for a built-in command.")
    }
    return value
  }

  public static func appName(_ raw: String) throws -> String {
    let value = try text(raw, max: 120, what: "App name")
    guard !value.contains("/"), !value.contains("\\") else {
      throw Problem("App names cannot contain path separators.")
    }
    guard !AgentPolicy.isBlocked(app: value),
      !forbiddenAppNames.contains(value.lowercased())
    else {
      throw Problem("\(value) is off limits to workflows.")
    }
    return value
  }

  public static func url(_ raw: String) throws -> URL {
    let value = try text(raw, max: 2000, what: "Web address")
    guard let url = URL(string: value), let scheme = url.scheme?.lowercased(),
      ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil
    else {
      throw Problem("Only http or https web addresses without a username or password are supported.")
    }
    return url
  }

  public static func filePath(_ raw: String) throws -> String {
    let value = try text(raw, max: 1024, what: "File or folder path")
    guard !value.contains("\0") else {
      throw Problem("File or folder path is invalid.")
    }
    let expanded = (value as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/") else {
      throw Problem("File or folder path must be absolute.")
    }
    let standardized = URL(fileURLWithPath: expanded).standardizedFileURL.path
    let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
    guard standardized != "/", standardized != home else {
      throw Problem("Choose a specific file or folder, not the whole home folder or disk.")
    }
    return standardized
  }

  public static func parameterKey(_ raw: String) -> String? {
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (1...32).contains(value.count) else { return nil }
    let scalars = Array(value.unicodeScalars)
    guard let first = scalars.first, (0x61...0x7A).contains(first.value) else { return nil }
    for scalar in scalars.dropFirst() {
      let v = scalar.value
      let ok = (0x61...0x7A).contains(v) || (0x30...0x39).contains(v) || v == 0x5F
      guard ok else { return nil }
    }
    return value
  }

  public static func parameterValue(_ raw: String, maxLength: Int, what: String) throws -> String {
    guard !hasUnsupportedCharacters(raw) else {
      throw Problem("\(what) contains unsupported characters.")
    }
    guard raw.count <= maxLength else {
      throw Problem("\(what) must be \(maxLength) characters or fewer.")
    }
    return raw
  }

  public static func number(_ raw: String, maxLength: Int) throws -> String {
    let value = try text(raw, max: min(maxLength, 32), what: "Number")
    guard Int64(value) != nil else {
      throw Problem("Enter a whole number.")
    }
    return value
  }

  public static func template(
    _ raw: String, max: Int, parameters: Set<String>, what: String
  ) throws -> String {
    guard !hasUnsupportedCharacters(raw) else {
      throw Problem("\(what) contains unsupported characters.")
    }
    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else {
      throw Problem("Enter \(what.lowercased()).")
    }
    guard value.count <= max else {
      throw Problem("\(what) must be \(max) characters or fewer.")
    }
    let keys = try WorkflowTemplate.placeholders(in: value)
    for key in keys {
      guard parameters.contains(key) else {
        throw Problem("\(what) uses unknown parameter “\(key)”.")
      }
    }
    return value
  }
}

public enum WorkflowTemplate {
  public static func placeholders(in template: String) throws -> [String] {
    var keys: [String] = []
    try Self.scan(template) { key in
      keys.append(key)
    }
    return keys
  }

  public static func render(_ template: String, values: [String: String]) throws -> String {
    var result = ""
    var index = template.startIndex
    while index < template.endIndex {
      if template[index...].hasPrefix("{{") {
        guard let close = template.range(of: "}}", range: template.index(index, offsetBy: 2)..<template.endIndex)
        else { throw Problem("Template has an unclosed placeholder.") }
        let rawKey = String(template[template.index(index, offsetBy: 2)..<close.lowerBound])
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains("{"), !key.contains("}") else {
          throw Problem("Template placeholder is malformed.")
        }
        guard let value = values[key] else {
          throw Problem("Missing value for parameter “\(key)”.")
        }
        result += value
        index = close.upperBound
      } else if template[index...].hasPrefix("}}") {
        throw Problem("Template has an unmatched closing brace.")
      } else {
        result.append(template[index])
        index = template.index(after: index)
      }
    }
    return result
  }

  private static func scan(_ template: String, _ accept: (String) throws -> Void) throws {
    var index = template.startIndex
    while index < template.endIndex {
      if template[index...].hasPrefix("{{") {
        guard let close = template.range(
          of: "}}", range: template.index(index, offsetBy: 2)..<template.endIndex)
        else { throw Problem("Template has an unclosed placeholder.") }
        let rawKey = String(template[template.index(index, offsetBy: 2)..<close.lowerBound])
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains("{"), !key.contains("}"),
          key.unicodeScalars.allSatisfy({
            let v = $0.value
            return (0x61...0x7A).contains(v) || (0x30...0x39).contains(v) || v == 0x5F
          })
        else { throw Problem("Template placeholder is malformed.") }
        try accept(key)
        index = close.upperBound
      } else if template[index...].hasPrefix("}}") {
        throw Problem("Template has an unmatched closing brace.")
      } else {
        index = template.index(after: index)
      }
    }
  }
}
