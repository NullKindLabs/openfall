import Foundation

/// One semantic event captured from Accessibility. There is deliberately no key-code, raw key or
/// pointer-coordinate case, and clipboard content is never represented here.
public struct SemanticAXEvent: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case controlActivated(label: String, kind: ScreenControl.Kind)
    case textEntered(label: String, kind: ScreenControl.Kind, text: String, isSecure: Bool)
    case shortcut(String)
    case scroll(direction: String)
  }

  public let app: String
  public let window: String?
  public let kind: Kind
  public let occurredAt: Date

  public init(
    app: String, window: String? = nil, kind: Kind, occurredAt: Date = Date()
  ) {
    self.app = app
    self.window = window
    self.kind = kind
    self.occurredAt = occurredAt
  }
}

/// Explicit, short-lived consent for one recording session in one app.
public struct RecorderConsent: Equatable, Sendable {
  public let sessionID: UUID
  public let app: String
  public let bundleIdentifier: String?
  public let grantedAt: Date
  public let expiresAt: Date

  fileprivate init(
    sessionID: UUID, app: String, bundleIdentifier: String?, grantedAt: Date, expiresAt: Date
  ) {
    self.sessionID = sessionID
    self.app = app
    self.bundleIdentifier = bundleIdentifier
    self.grantedAt = grantedAt
    self.expiresAt = expiresAt
  }
}

/// What a finished demonstration produced. Raw typed text is never stored: every text entry becomes
/// an empty, sensitive parameter referenced by a `{{key}}` placeholder.
public struct RecordedDemonstration: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let app: String
  public let bundleIdentifier: String?
  public let startedAt: Date
  public let endedAt: Date
  public let actions: [WorkflowAction]
  public let parameters: [WorkflowParameter]
  public let skippedSensitiveEvents: Int
  public let wasAutoStopped: Bool

  public func makeWorkflow(
    name: String,
    voiceAliases: [String] = [],
    triggers: [WorkflowTrigger] = [],
    notifications: WorkflowNotificationPreference = .onFailure,
    now: Date = Date()
  ) throws -> WorkflowDefinition {
    guard !actions.isEmpty else {
      throw Problem("Record at least one action before saving a workflow.")
    }
    return try WorkflowDefinition(
      id: id, name: name, target: app, actions: actions, parameters: parameters,
      voiceAliases: voiceAliases, triggers: triggers, notifications: notifications,
      isEnabled: true, trust: .local, createdAt: startedAt, updatedAt: now
    ).validated()
  }
}

public enum RecorderIngestOutcome: Equatable, Sendable {
  case recorded
  case ignored(String)
  case autoStopped(RecordedDemonstration)
}

/// Consent-based Watch & Learn recorder core. It consumes semantic AX events only and enforces
/// visibility, app scope, sensitive-field skipping, action limits and time limits.
public struct WorkflowRecorder: Sendable {
  public static let maximumActions = 30
  public static let maximumDuration: TimeInterval = 20 * 60
  public static let consentLifetime: TimeInterval = 2 * 60

  private enum Phase: Equatable, Sendable {
    case idle
    case authorized(RecorderConsent)
    case recording(RecorderConsent)
    case stopped
  }

  private var phase: Phase = .idle
  private var actions: [WorkflowAction] = []
  private var parameters: [WorkflowParameter] = []
  private var usedParameterKeys = Set<String>()
  private var skippedSensitiveEvents = 0
  private var startedAt: Date?
  private var sessionID: UUID?

  public init() {}

  public var isRecording: Bool {
    if case .recording(_) = phase { return true }
    return false
  }

  /// The visible recording indicator is always shown while recording; there is no hidden mode.
  public var showsVisibleIndicator: Bool { isRecording }

  public var isAuthorized: Bool {
    if case .authorized(_) = phase { return true }
    return false
  }

  public var recordedActionCount: Int { actions.count }

  public var currentConsent: RecorderConsent? {
    switch phase {
    case .authorized(let consent), .recording(let consent): return consent
    case .idle, .stopped: return nil
    }
  }

  private static let restrictedBundleIdentifiers: Set<String> = [
    "com.apple.terminal", "com.1password.1password", "com.apple.keychainaccess",
    "com.apple.systempreferences", "app.openfall.desktop", "com.apple.scripteditor2",
    "com.apple.automator", "com.bitwarden.desktop", "com.lastpass.lastpass",
    "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc", "com.apple.passwords",
  ]

  /// Grants short-lived consent for one app. No recording can start without this and an explicit
  /// `start(consent:)` call.
  public mutating func authorize(
    app: String, bundleIdentifier: String? = nil, now: Date = Date()
  ) throws -> RecorderConsent {
    if isRecording {
      throw Problem("Stop the current demonstration before starting another.")
    }
    let cleanApp = try WorkflowValidation.appName(app)
    if let bundleIdentifier, !bundleIdentifier.isEmpty {
      let lower = bundleIdentifier.lowercased()
      guard !Self.restrictedBundleIdentifiers.contains(lower),
        !lower.contains("terminal"), !lower.contains("password")
      else {
        throw Problem("\(cleanApp) is off limits to Watch & Learn.")
      }
    }
    let consent = RecorderConsent(
      sessionID: UUID(), app: cleanApp,
      bundleIdentifier: bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
      grantedAt: now, expiresAt: now.addingTimeInterval(Self.consentLifetime))
    phase = .authorized(consent)
    actions = []
    parameters = []
    usedParameterKeys = []
    skippedSensitiveEvents = 0
    startedAt = nil
    sessionID = consent.sessionID
    return consent
  }

  public mutating func cancelAuthorization() {
    if isRecording { return }
    phase = .idle
    sessionID = nil
    actions = []
    parameters = []
    usedParameterKeys = []
    skippedSensitiveEvents = 0
    startedAt = nil
  }

  /// Starts recording only for the exact current consent token, before it expires.
  public mutating func start(consent: RecorderConsent, now: Date = Date()) throws {
    guard case .authorized(let pending) = phase, pending == consent,
      pending.sessionID == sessionID
    else {
      throw Problem("Confirm Watch & Learn consent before starting.")
    }
    guard now >= consent.grantedAt, now <= consent.expiresAt else {
      phase = .idle
      sessionID = nil
      throw Problem("Watch & Learn consent expired. Confirm again to start.")
    }
    phase = .recording(consent)
    actions = []
    parameters = []
    usedParameterKeys = []
    skippedSensitiveEvents = 0
    startedAt = now
  }

  public mutating func record(
    _ event: SemanticAXEvent, now: Date? = nil
  ) -> RecorderIngestOutcome {
    guard case .recording(let consent) = phase, let startedAt else {
      return .ignored("Not recording with active consent.")
    }
    let eventAt = now ?? event.occurredAt
    if eventAt.timeIntervalSince(startedAt) > Self.maximumDuration {
      if let draft = finish(now: startedAt.addingTimeInterval(Self.maximumDuration), auto: true) {
        return .autoStopped(draft)
      }
      return .ignored("Recording limit reached.")
    }
    guard event.app.caseInsensitiveCompare(consent.app) == .orderedSame else {
      return .ignored("Event from another app is outside this consent.")
    }

    switch event.kind {
    case .controlActivated(let label, let kind):
      if WorkflowValidation.isSensitiveControlLabel(label) {
        skippedSensitiveEvents += 1
        return .ignored("Sensitive control skipped.")
      }
      guard let clean = try? WorkflowValidation.text(label, max: 120, what: "Control label") else {
        return .ignored("Control label is empty or too long.")
      }
      guard
        let action = try? WorkflowAction.click(label: clean, kind: kind).validated(parameters: [])
      else { return .ignored("Control label is not supported.") }
      return append(action, now: eventAt)

    case .textEntered(let label, let kind, let text, let isSecure):
      if isSecure || WorkflowValidation.isSensitiveControlLabel(label) {
        skippedSensitiveEvents += 1
        return .ignored("Sensitive field skipped.")
      }
      guard kind == .field || kind == .area else {
        return .ignored("Only text entry controls are recorded.")
      }
      // The raw text is only checked for emptiness; it is never stored, logged or placed in a draft.
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        return .ignored("Empty text entry skipped.")
      }
      guard let cleanLabel = try? WorkflowValidation.text(label, max: 120, what: "Field label")
      else { return .ignored("Field label is empty or too long.") }
      let key = nextParameterKey(for: cleanLabel)
      let shortLabel = String(cleanLabel.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
      let parameter = WorkflowParameter(
        key: key, label: shortLabel.isEmpty ? key : shortLabel, kind: .text, defaultValue: "",
        choices: [], isRequired: true, maxLength: 2000, isSensitive: true)
      guard let cleanParameter = try? parameter.validated() else {
        return .ignored("Could not add an input parameter.")
      }
      let typeAction = WorkflowAction.type(
        label: cleanLabel, kind: kind, value: "{{\(key)}}", submit: false)
      var candidateParameters = parameters
      candidateParameters.append(cleanParameter)
      guard let cleanAction = try? typeAction.validated(parameters: candidateParameters) else {
        return .ignored("Could not record this text field.")
      }
      parameters = candidateParameters
      usedParameterKeys.insert(key)
      return append(cleanAction, now: eventAt)

    case .shortcut(let name):
      guard WorkflowAction.supportedShortcutNames.contains(name) else {
        return .ignored("Unsupported shortcut.")
      }
      guard let action = try? WorkflowAction.shortcut(name).validated(parameters: []) else {
        return .ignored("Unsupported shortcut.")
      }
      return append(action, now: eventAt)

    case .scroll(let direction):
      guard ["up", "down"].contains(direction) else {
        return .ignored("Unsupported scroll direction.")
      }
      guard let action = try? WorkflowAction.scroll(direction).validated(parameters: []) else {
        return .ignored("Unsupported scroll direction.")
      }
      return append(action, now: eventAt)
    }
  }

  public mutating func stop(now: Date = Date()) -> RecordedDemonstration? {
    finish(now: now, auto: false)
  }

  public mutating func cancel() {
    phase = .idle
    actions = []
    parameters = []
    usedParameterKeys = []
    skippedSensitiveEvents = 0
    startedAt = nil
    sessionID = nil
  }

  private mutating func append(_ action: WorkflowAction, now: Date) -> RecorderIngestOutcome {
    guard actions.count < Self.maximumActions else {
      if let draft = finish(now: now, auto: true) { return .autoStopped(draft) }
      return .ignored("Recording limit reached.")
    }
    actions.append(action)
    if actions.count >= Self.maximumActions, let draft = finish(now: now, auto: true) {
      return .autoStopped(draft)
    }
    return .recorded
  }

  private mutating func finish(now: Date, auto: Bool) -> RecordedDemonstration? {
    guard case .recording(let consent) = phase, let startedAt else { return nil }
    let endedAt = now < startedAt ? startedAt : now
    let draft = RecordedDemonstration(
      id: consent.sessionID, app: consent.app, bundleIdentifier: consent.bundleIdentifier,
      startedAt: startedAt, endedAt: endedAt, actions: actions, parameters: parameters,
      skippedSensitiveEvents: skippedSensitiveEvents, wasAutoStopped: auto)
    phase = .stopped
    actions = []
    parameters = []
    usedParameterKeys = []
    skippedSensitiveEvents = 0
    self.startedAt = nil
    sessionID = consent.sessionID
    return draft
  }

  private mutating func nextParameterKey(for label: String) -> String {
    var slug = ""
    var previousWasUnderscore = false
    for scalar in label.lowercased().unicodeScalars {
      let value = scalar.value
      if (0x61...0x7A).contains(value) || (0x30...0x39).contains(value) {
        if slug.count < 24 {
          slug.append(String(scalar))
          previousWasUnderscore = false
        }
      } else if !slug.isEmpty, !previousWasUnderscore, slug.count < 24 {
        slug += "_"
        previousWasUnderscore = true
      }
    }
    slug = slug.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    if slug.isEmpty { slug = "field" }
    guard let first = slug.unicodeScalars.first, (0x61...0x7A).contains(first.value) else {
      slug = "field_" + slug
    }
    var candidate = slug
    var suffix = 2
    while usedParameterKeys.contains(candidate) {
      candidate = "\(slug)_\(suffix)"
      suffix += 1
    }
    return candidate
  }
}
