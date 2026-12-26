import Foundation
#if canImport(OpenfallCore)
  import OpenfallCore
#endif

/// A decoder can extend an app name ("Brave Browser") after "Open Brave" already ran.
/// Only route a recognizable new instruction automatically. Other tails stay editable.
enum VoiceTail {
  static func isIndependent(_ text: String) -> Bool {
    let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }
    guard let verb = words.first else { return false }
    switch verb {
    case "stop", "dismiss", "pause", "resume": return words.count == 1
    case "open", "launch", "switch", "go", "navigate", "search", "find",
         "show", "read", "scroll", "look", "select", "click", "type", "write":
      return words.count > 1
    default: return false
    }
  }
}

/// Honest origin of a task, action, or outcome. Never reports "Local ready" for a failure.
enum TaskOrigin: Equatable, Sendable {
  case unknown
  case localCommand
  case localSpeech
  case remoteProvider(String?)

  /// Compact label shown after "·" inside a `StateBadge` or history row.
  var shortLabel: String? {
    switch self {
    case .unknown: return nil
    case .localCommand: return "Local"
    case .localSpeech: return "Speech"
    case .remoteProvider(let name):
      if let clean = Self.cleanProviderName(name) { return clean }
      return "Remote AI"
    }
  }

  /// Human-readable origin name used in VoiceOver descriptions and diagnostics.
  var displayName: String {
    switch self {
    case .unknown: return "Task"
    case .localCommand: return "Local action"
    case .localSpeech: return "Local speech"
    case .remoteProvider(let name):
      if let clean = Self.cleanProviderName(name) { return clean }
      return "AI provider"
    }
  }

  var isRemote: Bool {
    if case .remoteProvider = self { return true }
    return false
  }

  /// Trims, bounds, and scrubs provider labels so status and diagnostics never echo secrets.
  static func cleanProviderName(_ raw: String?) -> String? {
    guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    let clean = FailureDiagnostics.sanitize(raw, maxLength: 40)
    return clean.isEmpty ? nil : clean
  }
}

/// Pure representation of microphone authorization so status rules stay platform-independent.
enum MicrophonePermissionState: Equatable, Sendable {
  case authorized
  case notDetermined
  case denied
  case restricted

  var isBlocked: Bool { self == .denied || self == .restricted }
}

/// Pure mirror of `LocalSpeech.swift`'s `SpeechReadiness` for unified, testable UI copy.
enum SpeechReadinessSnapshot: Equatable, Sendable {
  case ready(installedCount: Int, activeModelID: String, modelDisplayName: String?)
  case checking
  case missingHelper(String)
  case missingWorker(String)
  case sandboxUnavailable(String)
  case noModelInstalled
  case selectedModelMissing(String)

  var isReady: Bool {
    if case .ready = self { return true }
    return false
  }

  var statusLabel: String {
    switch self {
    case .ready: "Ready"
    case .checking: "Checking…"
    case .missingHelper: "Helper missing"
    case .missingWorker: "Worker missing"
    case .sandboxUnavailable: "Isolation unavailable"
    case .noModelInstalled: "No model"
    case .selectedModelMissing: "Model missing"
    }
  }

  var detail: String {
    switch self {
    case .ready(let count, let modelID, let displayName):
      let name = (displayName?.isEmpty == false ? displayName! : modelID)
      return count == 1
        ? "Local speech is ready using \(name)."
        : "Local speech is ready (\(count) models installed; active: \(name))."
    case .checking:
      return "Checking local speech setup on this Mac… Typing works anytime."
    case .missingHelper(let reason):
      let clean = reason.trimmingCharacters(in: .whitespacesAndNewlines)
      return clean.isEmpty
        ? "Bundled speech helper isn’t available. Reinstall Windwake or continue by typing."
        : clean
    case .missingWorker(let reason):
      let clean = reason.trimmingCharacters(in: .whitespacesAndNewlines)
      return clean.isEmpty
        ? "Bundled whisper-cli speech worker isn’t available. Reinstall Windwake or continue by typing."
        : clean
    case .sandboxUnavailable(let reason):
      let clean = reason.trimmingCharacters(in: .whitespacesAndNewlines)
      return clean.isEmpty
        ? "Local speech network isolation isn’t available on this system. Typing works without it."
        : clean
    case .noModelInstalled:
      return "No local speech model is installed. Download one in Voice settings, or keep typing."
    case .selectedModelMissing(let id):
      let clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
      if clean.isEmpty {
        return "The previously selected speech model isn’t installed. Choose or reinstall one in Voice settings."
      }
      return "Previously selected model “\(clean)” isn’t installed. Choose or reinstall it in Voice settings."
    }
  }
}

/// Real availability of local voice capture right now.
enum VoiceAvailability: Equatable, Sendable {
  case ready
  case checking
  case speechUnavailable(SpeechReadinessSnapshot)
  case microphoneBlocked(MicrophonePermissionState)
  case startingMicrophone

  var canCapture: Bool { self == .ready }
}

/// Single source of truth for speech status strings across footer, setup drawer, overlay, and mic button.
struct SpeechStatusSummary: Equatable, Sendable {
  let effectiveReadiness: SpeechReadinessSnapshot
  let footerValue: String
  let footerLabel: String
  let isReady: Bool
  let needsAttention: Bool
  let setupDetail: String
  let setupButtonTitle: String
  let idleHint: String
  let unavailableMessage: String
  let micTooltip: String
  let micAccessibilityLabel: String
  let micAccessibilityValue: String
  let micAccessibilityHint: String

  static func from(
    readiness: SpeechReadinessSnapshot,
    isRefreshing: Bool,
    micStatus: MicrophonePermissionState
  ) -> SpeechStatusSummary {
    let effective: SpeechReadinessSnapshot
    switch readiness {
    case .noModelInstalled where isRefreshing:
      effective = .checking
    default:
      effective = readiness
    }

    if effective.isReady, micStatus.isBlocked {
      let reason = micStatus == .restricted
        ? "Microphone access is restricted on this Mac. Typing works without it."
        : "Microphone access is denied. Allow Windwake in System Settings → Privacy & Security → Microphone, or keep typing."
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "Mic blocked",
        footerLabel: "Speech · Mic blocked",
        isReady: false,
        needsAttention: true,
        setupDetail: reason,
        setupButtonTitle: "Open Settings",
        idleHint: "Typing works anytime. Microphone access is blocked in System Settings.",
        unavailableMessage: reason,
        micTooltip: "Microphone blocked. Allow Windwake in System Settings to use voice.",
        micAccessibilityLabel: "Voice unavailable",
        micAccessibilityValue: "Microphone blocked",
        micAccessibilityHint: "Opens microphone permission settings. Typing still works."
      )
    }

    switch effective {
    case .ready(_, let modelID, let displayName):
      let name = (displayName?.isEmpty == false ? displayName! : "On-device")
      let shortName = name.count > 26 ? modelID : name
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: shortName,
        footerLabel: "Speech · \(shortName)",
        isReady: true,
        needsAttention: micStatus != .authorized,
        setupDetail: micStatus == .authorized
          ? effective.detail
          : "Requested only when you enable voice input.",
        setupButtonTitle: "Allow",
        idleHint: "Local commands work anytime. Type a request or click the microphone.",
        unavailableMessage: "",
        micTooltip: "Listen on this Mac",
        micAccessibilityLabel: "Listen",
        micAccessibilityValue: "Off",
        micAccessibilityHint: "Starts capturing speech locally on this Mac."
      )

    case .checking:
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "Checking…",
        footerLabel: "Speech · Checking…",
        isReady: false,
        needsAttention: false,
        setupDetail: effective.detail,
        setupButtonTitle: "Voice settings",
        idleHint: "Checking local speech setup… Typing works anytime.",
        unavailableMessage: "Still checking local speech setup. Wait a moment or keep typing.",
        micTooltip: "Checking local speech setup… Typing works anytime.",
        micAccessibilityLabel: "Voice checking",
        micAccessibilityValue: "Checking",
        micAccessibilityHint: "Local speech readiness is being checked. Typing still works."
      )

    case .missingHelper:
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "Helper missing",
        footerLabel: "Speech · Helper missing",
        isReady: false,
        needsAttention: true,
        setupDetail: effective.detail,
        setupButtonTitle: "Voice settings",
        idleHint: "Typing works anytime. Local speech helper isn’t available — check Voice settings.",
        unavailableMessage: effective.detail,
        micTooltip: "Voice unavailable: speech helper missing. Typing still works.",
        micAccessibilityLabel: "Voice unavailable",
        micAccessibilityValue: "Helper missing",
        micAccessibilityHint: "Shows why local speech isn’t ready. Typing still works."
      )

    case .missingWorker:
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "Worker missing",
        footerLabel: "Speech · Worker missing",
        isReady: false,
        needsAttention: true,
        setupDetail: effective.detail,
        setupButtonTitle: "Voice settings",
        idleHint: "Typing works anytime. Local speech worker isn’t available — check Voice settings.",
        unavailableMessage: effective.detail,
        micTooltip: "Voice unavailable: speech worker missing. Typing still works.",
        micAccessibilityLabel: "Voice unavailable",
        micAccessibilityValue: "Worker missing",
        micAccessibilityHint: "Shows why local speech isn’t ready. Typing still works."
      )

    case .sandboxUnavailable:
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "Isolation unavailable",
        footerLabel: "Speech · Isolation unavailable",
        isReady: false,
        needsAttention: true,
        setupDetail: effective.detail,
        setupButtonTitle: "Voice settings",
        idleHint: "Typing works anytime. Local speech isolation isn’t available on this system.",
        unavailableMessage: effective.detail,
        micTooltip: "Voice unavailable: isolation unavailable. Typing still works.",
        micAccessibilityLabel: "Voice unavailable",
        micAccessibilityValue: "Isolation unavailable",
        micAccessibilityHint: "Shows why local speech isn’t ready. Typing still works."
      )

    case .noModelInstalled:
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "No model",
        footerLabel: "Speech · No model",
        isReady: false,
        needsAttention: true,
        setupDetail: effective.detail,
        setupButtonTitle: "Voice settings",
        idleHint: "Typing works anytime. No local speech model installed — set one up in Voice settings.",
        unavailableMessage: effective.detail,
        micTooltip: "Voice unavailable: no speech model installed. Open Voice settings or keep typing.",
        micAccessibilityLabel: "Voice unavailable",
        micAccessibilityValue: "No model",
        micAccessibilityHint: "Opens why local speech isn’t ready. Typing still works."
      )

    case .selectedModelMissing:
      return SpeechStatusSummary(
        effectiveReadiness: effective,
        footerValue: "Model missing",
        footerLabel: "Speech · Model missing",
        isReady: false,
        needsAttention: true,
        setupDetail: effective.detail,
        setupButtonTitle: "Voice settings",
        idleHint: "Typing works anytime. Your selected speech model is missing — check Voice settings.",
        unavailableMessage: effective.detail,
        micTooltip: "Voice unavailable: selected speech model missing. Open Voice settings or keep typing.",
        micAccessibilityLabel: "Voice unavailable",
        micAccessibilityValue: "Model missing",
        micAccessibilityHint: "Shows why local speech isn’t ready. Typing still works."
      )
    }
  }
}

/// Actionable recovery button types surfaced honestly next to errors or unavailable states.
enum RecoveryAction: Equatable, Sendable {
  case retry
  case openAISettings
  case openAccessibilitySettings
  case openVoiceSettings
  case openMicrophoneSettings

  var title: String {
    switch self {
    case .retry: "Retry"
    case .openAISettings: "AI settings"
    case .openAccessibilitySettings: "Accessibility settings"
    case .openVoiceSettings: "Voice settings"
    case .openMicrophoneSettings: "Microphone settings"
    }
  }
}

/// Honest error classification for stopped tasks and start blockers.
enum FailureCategory: Equatable, Sendable {
  case providerAuth
  case providerQuota
  case providerModel
  case providerNetwork
  case providerResponse
  case accessibility
  case localApp
  case stepLimit
  case other

  var label: String {
    switch self {
    case .providerAuth: "Provider authentication"
    case .providerQuota: "Provider quota or credits"
    case .providerModel: "Provider model"
    case .providerNetwork: "Provider network"
    case .providerResponse: "Provider response"
    case .accessibility: "Accessibility permission"
    case .localApp: "Local app action"
    case .stepLimit: "Step limit"
    case .other: "Task error"
    }
  }

  var subtitle: String {
    switch self {
    case .providerAuth: "AI sign-in or key needs attention"
    case .providerQuota: "AI plan limit or credits reached"
    case .providerModel: "Selected AI model is unavailable"
    case .providerNetwork: "Could not reach the AI provider"
    case .providerResponse: "AI provider returned an invalid reply"
    case .accessibility: "Accessibility permission is required"
    case .localApp: "Could not open or control the target app"
    case .stepLimit: "Stopped after the step limit"
    case .other: "Task stopped with an error"
    }
  }
}

/// Classified failure with actionable recovery guidance and privacy-safe diagnostic text.
struct FailureDiagnostics: Equatable, Sendable {
  let category: FailureCategory
  let origin: TaskOrigin
  let recoveryHint: String
  let primaryActions: [RecoveryAction]
  let safeSummary: String
  let diagnosticText: String

  private static let cancelMarkers = [
    "stopped with esc",
    "stopped by voice",
    "stopped.",
    "stopped by user",
    "cancelled",
    "canceled",
    "replaced by a new task",
    "account disconnected",
    "test does not answer",
  ]

  static func isCancellation(_ reason: String) -> Bool {
    let lower = reason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return lower.isEmpty || cancelMarkers.contains(where: { lower.hasPrefix($0) || lower == $0 })
  }

  /// Conservative detection for local/bar error copy when no `AgentLoop` is attached.
  /// Informational notices (queueing, drafts, countdowns) are not failures.
  static func isFailureMessage(_ raw: String) -> Bool {
    let lower = sanitize(raw, maxLength: 260).lowercased()
    guard !lower.isEmpty else { return false }
    let failureMarkers = [
      "denied", "allow the microphone", "microphone access", "unavailable",
      "not available", "no browser", "no installed app", "blocked", "restricted",
      "could not", "couldn’t", "missing", "failed", "error", "fewer than",
      "queue full", "cannot approve", "not one valid", "no longer in the catalog",
      "authorization was rejected", "reconnect your account", "isn’t available",
    ]
    return failureMarkers.contains { lower.contains($0) }
  }

  static func classify(
    reason: String,
    origin: TaskOrigin,
    stepCount: Int = 0,
    speechStatusLabel: String? = nil,
    redact: ((String) -> String)? = nil
  ) -> FailureDiagnostics {
    let safeSummary = sanitize(reason, maxLength: 260, redact: redact)
    let lower = safeSummary.lowercased()
    let providerName: String = {
      if case .remoteProvider(let name) = origin, let clean = TaskOrigin.cleanProviderName(name) {
        return clean
      }
      if lower.contains("chatgpt") || lower.contains("openai") { return "ChatGPT" }
      if lower.contains("opencode") { return "OpenCode" }
      return "AI provider"
    }()
    let resolvedOrigin: TaskOrigin = {
      if origin != .unknown { return origin }
      if lower.contains("chatgpt") || lower.contains("openai") { return .remoteProvider("ChatGPT") }
      if lower.contains("opencode") { return .remoteProvider("OpenCode") }
      return .unknown
    }()

    let category: FailureCategory
    let recoveryHint: String
    let actions: [RecoveryAction]

    if lower.contains("accessibility") || lower.contains("axistrusted") {
      category = .accessibility
      recoveryHint = "Turn on Windwake in System Settings → Privacy & Security → Accessibility, then retry."
      actions = [.openAccessibilitySettings, .retry]
    } else if containsAny(lower, [
      "quota", "rate limit", "rate-limit", "429", "usage limit", "credits",
      "insufficient balance", "allowance", "limit reached", "billing",
    ]) {
      category = .providerQuota
      recoveryHint =
        "Check your \(providerName) usage limit or switch providers in Settings → AI. Local commands still work."
      actions = [.openAISettings, .retry]
    } else if containsAny(lower, [
      "authorization", "unauthorized", "401", "sign in", "sign-in", "reconnect",
      "identity token", "opencode key", "add your opencode", "api key", "invalid key",
      "plan usage permission", "enable chatgpt plan usage", "plan usage is not enabled",
      "not eligible", "token exchange", "disconnected", "forbidden", "403",
    ]) {
      category = .providerAuth
      recoveryHint =
        "Check or reconnect \(providerName) in Settings → AI, then retry. Local commands still work."
      actions = [.openAISettings, .retry]
    } else if containsAny(lower, [
      "no longer in the catalog", "choose a model", "model “", "model \"",
      "unavailable model", "model not found", "unknown model", "unsupported model",
      "does not support", "selected model",
    ]) {
      category = .providerModel
      recoveryHint = "Pick a supported model for \(providerName) in Settings → AI, then retry."
      actions = [.openAISettings, .retry]
    } else if containsAny(lower, [
      "timed out", "timeout", "internet connection", "network", "offline",
      "could not connect", "cannot connect", "host could not be found", "dns",
      "connection lost", "server error", "502", "503", "504", "bad gateway",
      "service unavailable",
    ]) {
      category = .providerNetwork
      recoveryHint =
        "Check your connection or \(providerName) status and retry. Local commands still work."
      actions = [.retry, .openAISettings]
    } else if containsAny(lower, [
      "valid json", "unexpected response", "incomplete", "ended with status",
      "malformed", "invalid step", "response was empty", "no output",
    ]) {
      category = .providerResponse
      recoveryHint =
        "Retry, or switch models for \(providerName) in Settings → AI if this keeps happening."
      actions = [.retry, .openAISettings]
    } else if containsAny(lower, ["without finishing", "max steps", "same step kept having no effect"]) {
      category = .stepLimit
      recoveryHint = "Try a simpler or more specific request, or switch models in Settings → AI."
      actions = [.retry, .openAISettings]
    } else if containsAny(lower, [
      "no installed app", "no browser is available", "not available",
      "couldn’t open", "could not open", "cannot open", "blocked",
    ]) {
      category = .localApp
      recoveryHint = "Check that the app is installed and allowed, then try again."
      actions = [.retry]
    } else if resolvedOrigin.isRemote {
      category = .other
      recoveryHint = "Retry, or review \(providerName) in Settings → AI. Local commands still work."
      actions = [.retry, .openAISettings]
    } else {
      category = .other
      recoveryHint = "Retry or edit your request. Local commands like “Open Notes” still work."
      actions = [.retry]
    }

    var lines = [
      "Outcome: Failed",
      "Category: \(category.label)",
      "Origin: \(resolvedOrigin.displayName)",
      "Steps recorded: \(max(0, stepCount))",
    ]
    if let speechStatusLabel, !speechStatusLabel.isEmpty {
      lines.append("Speech: \(sanitize(speechStatusLabel, maxLength: 60, redact: redact))")
    }
    lines.append("Detail: \(safeSummary.isEmpty ? "No error detail was returned." : safeSummary)")

    return FailureDiagnostics(
      category: category,
      origin: resolvedOrigin,
      recoveryHint: recoveryHint,
      primaryActions: actions,
      safeSummary: safeSummary.isEmpty ? "The task stopped with an error." : safeSummary,
      diagnosticText: lines.joined(separator: "\n")
    )
  }

  /// Scrubs tokens, keys, URL query/fragment parameters, emails, and control whitespace.
  /// Never returns raw multi-line dumps or unbounded strings.
  static func sanitize(
    _ raw: String,
    maxLength: Int = 260,
    redact: ((String) -> String)? = nil
  ) -> String {
    var text = raw
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return "" }

    if let redact {
      text = redact(text)
    } else {
      #if canImport(OpenfallCore)
        text = SecretRedactor.redact(text)
      #endif
    }

    // Apply local defense-in-depth scrubbing (covers standalone tests and URL/email leaks).
    let rules: [(String, String)] = [
      (#"(?i)Bearer\s+[A-Za-z0-9\-._~+/]+=*"#, "Bearer <redacted>"),
      (#"\boc_sk_[A-Za-z0-9\-_]{8,}\b"#, "<redacted>"),
      (#"\bsk-[A-Za-z0-9\-_]{12,}\b"#, "<redacted>"),
      (#"\beyJ[A-Za-z0-9\-_]{8,}\.[A-Za-z0-9\-_]{8,}\.[A-Za-z0-9\-_]{4,}\b"#, "<redacted>"),
      (#"(?i)(access_token|refresh_token|id_token_hint|id_token|login_hint|code_verifier|authorization_code|code|client_secret|api_key|state|nonce)=([^&\s]+)"#, "$1=<redacted>"),
      (#"(?i)"(access_token|refresh_token|id_token|code_verifier|client_secret|api_key)"\s*:\s*"[^"]+""#, "\"$1\":\"<redacted>\""),
      // Strip URL query strings and fragments while keeping origin + path for debugging.
      (#"(https?://[^\s?#]+)(?:\?[^\s#]*)?(?:#[^\s]*)"#, "$1"),
      (#"(https?://[^\s?#]+)\?[^\s#]+"#, "$1"),
      // Scrub email addresses from error messages/diagnostics.
      (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "<email>"),
    ]
    for (pattern, replacement) in rules {
      guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
      let range = NSRange(text.startIndex..., in: text)
      text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }

    // Collapse repeated spaces and drop control characters.
    let scalars = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    text = String(String.UnicodeScalarView(scalars))
      .components(separatedBy: .whitespaces)
      .filter { !$0.isEmpty }
      .joined(separator: " ")

    if text.count > maxLength, maxLength > 1 {
      return String(text.prefix(maxLength - 1)) + "…"
    }
    return text
  }

  private static func containsAny(_ haystack: String, _ needles: [String]) -> Bool {
    needles.contains { haystack.contains($0) }
  }
}

/// High-level state of any attached task card for hint selection.
enum TaskBannerKind: Equatable, Sendable {
  case none
  case working
  case confirming
  case asking
  case completed
  case cancelled
  case failed(FailureCategory)
}

struct QuickBarHintInput: Equatable, Sendable {
  let message: String
  let isStarting: Bool
  let isTranscribing: Bool
  let isSpeaking: Bool
  let isActivelyListening: Bool
  let isStartingAudio: Bool
  let hasText: Bool
  let taskKind: TaskBannerKind
  let speechSummary: SpeechStatusSummary
  let micStatus: MicrophonePermissionState
  let voiceUnavailableNotice: Bool
  let messageNeedsAISettings: Bool
  let isPatient: Bool
  let startDelayMs: Int?
  let canSteer: Bool
  let isRedirecting: Bool
  let pendingBusyCount: Int

  init(
    message: String,
    isStarting: Bool,
    isTranscribing: Bool,
    isSpeaking: Bool,
    isActivelyListening: Bool,
    isStartingAudio: Bool,
    hasText: Bool,
    taskKind: TaskBannerKind,
    speechSummary: SpeechStatusSummary,
    micStatus: MicrophonePermissionState,
    voiceUnavailableNotice: Bool,
    messageNeedsAISettings: Bool,
    isPatient: Bool = false,
    startDelayMs: Int? = nil,
    canSteer: Bool = false,
    isRedirecting: Bool = false,
    pendingBusyCount: Int = 0
  ) {
    self.message = message
    self.isStarting = isStarting
    self.isTranscribing = isTranscribing
    self.isSpeaking = isSpeaking
    self.isActivelyListening = isActivelyListening
    self.isStartingAudio = isStartingAudio
    self.hasText = hasText
    self.taskKind = taskKind
    self.speechSummary = speechSummary
    self.micStatus = micStatus
    self.voiceUnavailableNotice = voiceUnavailableNotice
    self.messageNeedsAISettings = messageNeedsAISettings
    self.isPatient = isPatient
    self.startDelayMs = startDelayMs
    self.canSteer = canSteer
    self.isRedirecting = isRedirecting
    self.pendingBusyCount = pendingBusyCount
  }
}

struct QuickBarHintResolution: Equatable, Sendable {
  let text: String
  let suggestedAction: RecoveryAction?
}

/// Deterministic single source of truth for the request input's status/recovery line.
/// Guarantees we never show "Listening on this Mac" when speech is unready, mic isn't live,
/// or a task just failed, and never emits persistent "say close" copy.
enum QuickBarHintResolver {
  static func resolve(_ input: QuickBarHintInput) -> QuickBarHintResolution {
    let cleanMessage = FailureDiagnostics.sanitize(input.message, maxLength: 220)
    let voiceBlocked = !input.speechSummary.isReady || input.micStatus.isBlocked
    let blockedAction: RecoveryAction? = input.micStatus.isBlocked
      ? .openMicrophoneSettings
      : (input.speechSummary.effectiveReadiness == .checking ? nil : .openVoiceSettings)

    // 1. Explicit failed task card: never hide behind mic.isSpeaking and never say "Listening".
    if case .failed(let category) = input.taskKind {
      let text: String
      switch category {
      case .providerAuth, .providerQuota, .providerModel:
        text = "Retry above, adjust AI settings, or type a local command."
      case .accessibility:
        text = "Allow Accessibility above, then retry or type a local command."
      case .providerNetwork, .providerResponse:
        text = "Retry above, check AI settings, or type a new request."
      default:
        text = "Retry above or type a new request. Local commands work anytime."
      }
      return QuickBarHintResolution(text: text, suggestedAction: nil)
    }

    // 2. Waiting for user decision or answer: never claim listening unless voice is genuinely live.
    if case .confirming = input.taskKind {
      return QuickBarHintResolution(
        text: "Use Allow once or Don’t allow above. Typed or spoken words cannot approve actions.",
        suggestedAction: nil
      )
    }
    if case .asking = input.taskKind {
      let text = input.isActivelyListening && !voiceBlocked
        ? "Say or type your answer above."
        : "Type your answer above."
      return QuickBarHintResolution(text: text, suggestedAction: nil)
    }

    // 3. Explicit provider start blocker or voice-unavailable feedback always stays visible.
    if input.messageNeedsAISettings, !cleanMessage.isEmpty {
      return QuickBarHintResolution(text: cleanMessage, suggestedAction: .openAISettings)
    }
    if input.voiceUnavailableNotice, voiceBlocked {
      return QuickBarHintResolution(
        text: input.speechSummary.unavailableMessage,
        suggestedAction: blockedAction
      )
    }

    // 4. Draft countdown and active local transcription.
    if input.isStarting, !input.isSpeaking {
      let text: String
      if input.isPatient {
        let wait = PerformanceFeedback.formatDuration(
          ms: input.startDelayMs ?? VoiceDispatchTiming.patientCompleteDelayMs
        )
        text = "Patient mode: starting in \(wait). Keep speaking, Run now, or press Esc."
      } else if let ms = input.startDelayMs, ms > 0 {
        text = "Starting in \(PerformanceFeedback.formatDuration(ms: ms)). Keep speaking, Run now, or press Esc."
      } else {
        text = "Starting now. Press Esc to cancel."
      }
      return QuickBarHintResolution(text: text, suggestedAction: nil)
    }
    if input.isTranscribing, !input.isSpeaking {
      return QuickBarHintResolution(
        text: "Transcribing locally on this Mac…",
        suggestedAction: nil
      )
    }

    // 5. Explicit status/error message (never drop failure-like or queue notices due to ambient noise).
    if !cleanMessage.isEmpty {
      let lower = cleanMessage.lowercased()
      let isGenericWorking = input.taskKind == .working && lower.hasPrefix("working")
      let isStickyError = lower.contains("denied")
        || lower.contains("allow the microphone")
        || lower.contains("microphone access")
        || lower.contains("unavailable")
        || lower.contains("not available")
        || lower.contains("no browser")
        || lower.contains("no installed app")
        || lower.contains("blocked")
        || lower.contains("restricted")
        || lower.contains("could not")
        || lower.contains("couldn’t")
        || lower.contains("missing")
        || lower.contains("error")
        || lower.contains("failed")
        || lower.contains("fewer than")
        || lower.contains("running.")
        || lower.contains("queue full")
        || lower.contains("queued")
        || lower.contains("saved while")
        || lower.contains("cannot approve")
        || lower.contains("redirecting")
        || lower.contains("redirect applied")
      if isStickyError || (!isGenericWorking && !input.isSpeaking) {
        let suppressedListening = voiceBlocked && lower.contains("listening")
        if !suppressedListening {
          let suggested: RecoveryAction? =
            (lower.contains("allow the microphone") || lower.contains("microphone access"))
            ? .openMicrophoneSettings
            : nil
          return QuickBarHintResolution(text: cleanMessage, suggestedAction: suggested)
        }
      }
    }

    // 6. Active task contextual guidance (steering / queued / working).
    if case .working = input.taskKind {
      if input.isRedirecting {
        return QuickBarHintResolution(
          text: "Redirecting active task with your instruction…",
          suggestedAction: nil
        )
      }
      if input.pendingBusyCount > 0 {
        let countLabel = input.pendingBusyCount == 1
          ? "1 instruction queued"
          : "\(input.pendingBusyCount) instructions queued"
        return QuickBarHintResolution(
          text: "\(countLabel) while this task runs. Stop & run or wait for it to finish.",
          suggestedAction: nil
        )
      }
      let text = input.canSteer
        ? "Task is working. Type or speak to redirect, or Stop to halt."
        : "Task is working. New instructions stay queued — Stop halts the task."
      return QuickBarHintResolution(text: text, suggestedAction: nil)
    }

    // 7. User has typed a draft.
    if input.hasText {
      return QuickBarHintResolution(text: "Press Return to run it.", suggestedAction: nil)
    }

    // 8. Microphone startup (not live yet — never claim "Listening on this Mac" prematurely).
    if input.isStartingAudio, !input.isActivelyListening, !voiceBlocked {
      let text = input.micStatus == .notDetermined
        ? "Waiting for microphone permission…"
        : "Starting microphone on this Mac…"
      return QuickBarHintResolution(text: text, suggestedAction: nil)
    }

    // 9. Genuinely live microphone with ready speech runtime (no persistent "say close" copy).
    if input.isActivelyListening, !voiceBlocked {
      return QuickBarHintResolution(
        text: "Listening on this Mac. Speak or type.",
        suggestedAction: nil
      )
    }

    // 10. Honest idle guidance when voice is unavailable or simply turned off.
    if voiceBlocked {
      return QuickBarHintResolution(
        text: input.speechSummary.idleHint,
        suggestedAction: blockedAction
      )
    }
    return QuickBarHintResolution(
      text: "Local commands work anytime. Type a request or click the microphone.",
      suggestedAction: nil
    )
  }
}

// MARK: - v0.0.5 Realtime Interaction, Timing, Steering & Performance Contracts

/// Central timing policy minimizing avoidable waits in fast mode while preserving patient mode.
enum VoiceDispatchTiming {
  static let patientCompleteDelayMs = 1300
  static let patientUnfinishedDelayMs = 3000
  static let fastUnfinishedDelayMs = 1400
  static let activeSpeechPollMs = 15

  static let patientMicPauseSeconds = 0.8
  static let fastAnsweringPauseSeconds = 0.6
  static let fastBusyPauseSeconds = 0.35
  static let fastListeningPauseSeconds = 0.3
  static let idleWakePauseSeconds = 0.8

  static func startDelayMs(routeDelayMs: Int, isComplete: Bool, isPatient: Bool) -> Int {
    if isComplete {
      return isPatient ? max(routeDelayMs, patientCompleteDelayMs) : max(0, routeDelayMs)
    }
    return isPatient ? patientUnfinishedDelayMs : fastUnfinishedDelayMs
  }

  static func micPauseSeconds(
    isPatient: Bool,
    isAnswering: Bool,
    isBusy: Bool,
    isListening: Bool
  ) -> Double {
    if isPatient { return patientMicPauseSeconds }
    if isAnswering { return fastAnsweringPauseSeconds }
    if isBusy { return fastBusyPauseSeconds }
    if isListening { return fastListeningPauseSeconds }
    return idleWakePauseSeconds
  }
}

/// Safety classification for interim speech transcripts and safe-clause integration hooks.
enum VoiceClauseSafety: Equatable, Sendable {
  /// Display-only interim draft. Never executes commands or approves actions.
  case partialOnly
  /// Explicitly verified safe, idempotent clause routed through a wired `safeClauseHandler`.
  case safeClause
  /// Final committed utterance.
  case finalTranscript
  /// Attempted voice approval while waiting for confirmation; blocked from execution.
  case blockedApproval
}

/// Interim transcript state displayed separately from committed typed drafts.
struct PartialTranscriptState: Equatable, Sendable {
  let id: UUID
  let text: String
  let isFinal: Bool
  let safety: VoiceClauseSafety
  let updatedAt: Date

  init(
    id: UUID = UUID(),
    text: String,
    isFinal: Bool = false,
    safety: VoiceClauseSafety = .partialOnly,
    updatedAt: Date = Date()
  ) {
    self.id = id
    self.text = text
    self.isFinal = isFinal
    self.safety = safety
    self.updatedAt = updatedAt
  }

  var displayBadge: String {
    switch safety {
    case .partialOnly: "Draft"
    case .safeClause: "Safe clause"
    case .finalTranscript: "Heard"
    case .blockedApproval: "Blocked"
    }
  }

  var allowsExecution: Bool {
    safety == .safeClause
  }
}

/// Instruction submitted while a task is already running, retained so nothing is silently dropped.
struct PendingBusyInstruction: Equatable, Identifiable, Sendable {
  enum Source: Equatable, Sendable {
    case typed
    case voice
  }

  enum Status: Equatable, Sendable {
    case queued
    case sendingRedirect
    case redirectApplied
    case redirectFailed(String)
    case awaitingConfirmation
  }

  let id: UUID
  let text: String
  let source: Source
  let createdAt: Date
  var status: Status
  var reason: String

  init(
    id: UUID = UUID(),
    text: String,
    source: Source,
    createdAt: Date = Date(),
    status: Status = .queued,
    reason: String = ""
  ) {
    self.id = id
    self.text = text
    self.source = source
    self.createdAt = createdAt
    self.status = status
    self.reason = reason
  }

  var statusBadge: String {
    switch status {
    case .queued: "Queued"
    case .sendingRedirect: "Redirecting"
    case .redirectApplied: "Redirected"
    case .redirectFailed: "Redirect failed"
    case .awaitingConfirmation: "Needs decision"
    }
  }

  var previewText: String {
    FailureDiagnostics.sanitize(text, maxLength: 90)
  }
}

/// Outcome of submitting a typed or spoken instruction while work is already active.
enum BusyInstructionDisposition: Equatable, Sendable {
  case ignoredEmpty
  case stopRequested
  case approvalBlocked(String)
  case steered(PendingBusyInstruction)
  case queued(PendingBusyInstruction)
  case queueFull(String)
}

/// Deterministic router ensuring busy instructions are never silently dropped and
/// typed/spoken approval words can never bypass explicit confirmations.
enum BusyInstructionRouter {
  static let maxQueued = 5

  private static let stopPhrases: Set<String> = [
    "stop",
    "stop windwake",
    "stop wind wake",
    "stop openfall",
    "stop open fall",
    "windwake stop",
    "wind wake stop",
    "openfall stop",
    "open fall stop",
    "cancel",
    "cancel that",
    "never mind",
    "nevermind",
  ]

  private static let approvalPhrases: Set<String> = [
    "yes",
    "yep",
    "yeah",
    "ok",
    "okay",
    "allow",
    "allow once",
    "approve",
    "approve and run once",
    "run remaining steps",
    "confirm",
    "send",
    "go ahead",
    "do it",
    "proceed",
  ]

  static func canonicalPhrase(_ text: String) -> String {
    var tokens: [String] = []
    for rawToken in text.lowercased().split(whereSeparator: { $0.isWhitespace }) {
      var token = String(rawToken)
      while let first = token.first, first.isPunctuation || first.isSymbol {
        token.removeFirst()
      }
      while let last = token.last, last.isPunctuation || last.isSymbol {
        token.removeLast()
      }
      if !token.isEmpty { tokens.append(token) }
    }
    while tokens.first == "please" { tokens.removeFirst() }
    while tokens.last == "please" { tokens.removeLast() }
    return tokens.joined(separator: " ")
  }

  /// Canonical phrase plus suffix-trimmed variants so polite/temporal particles ("now", "it",
  /// "please") cannot smuggle a stop or approval phrase past the router.
  private static func canonicalVariants(_ text: String) -> [String] {
    let base = canonicalPhrase(text)
    guard !base.isEmpty else { return [] }
    var variants = [base]
    var tokens = base.split(separator: " ").map(String.init)
    let trailing: Set<String> = ["please", "now", "it"]
    while let last = tokens.last, trailing.contains(last), tokens.count > 1 {
      tokens.removeLast()
      variants.append(tokens.joined(separator: " "))
    }
    return variants
  }

  static func isStopPhrase(_ text: String) -> Bool {
    canonicalVariants(text).contains(where: stopPhrases.contains)
  }

  static func isApprovalPhrase(_ text: String) -> Bool {
    canonicalVariants(text).contains(where: approvalPhrases.contains)
  }

  static func route(
    _ raw: String,
    source: PendingBusyInstruction.Source,
    isConfirming: Bool,
    canSteer: Bool,
    currentQueueCount: Int,
    id: UUID = UUID(),
    now: Date = Date()
  ) -> BusyInstructionDisposition {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return .ignoredEmpty }

    if isStopPhrase(trimmed) {
      return .stopRequested
    }

    if isConfirming && isApprovalPhrase(trimmed) {
      return .approvalBlocked(
        "Use Allow once or Don’t allow above. Typed or spoken words cannot approve actions."
      )
    }

    if isConfirming {
      guard currentQueueCount < maxQueued else {
        return .queueFull(
          "Queue full (\(maxQueued)). Approve or decline above, or discard a queued instruction."
        )
      }
      let item = PendingBusyInstruction(
        id: id,
        text: trimmed,
        source: source,
        createdAt: now,
        status: .awaitingConfirmation,
        reason: "Saved while approval is pending. Nothing runs until you choose."
      )
      return .queued(item)
    }

    if canSteer {
      let item = PendingBusyInstruction(
        id: id,
        text: trimmed,
        source: source,
        createdAt: now,
        status: .sendingRedirect,
        reason: "Sent to redirect the active task."
      )
      return .steered(item)
    }

    guard currentQueueCount < maxQueued else {
      return .queueFull(
        "Queue full (\(maxQueued)). Stop & run, edit, or discard a queued instruction first."
      )
    }
    let item = PendingBusyInstruction(
      id: id,
      text: trimmed,
      source: source,
      createdAt: now,
      status: .queued,
      reason: "Saved while the current task runs so nothing is lost. Stop & run when ready."
    )
    return .queued(item)
  }
}

/// Pure mirror of `AgentInferenceStage` / `AgentSessionPhase` provider wait stages.
/// Status copy must stay neutral until the stage is actually known.
enum ProviderWaitStage: Equatable, Sendable {
  case unknown
  case loadingCredentials
  case awaitingProvider

  var isAuthorizing: Bool { self == .loadingCredentials }
  var isAwaitingProviderResponse: Bool { self == .awaitingProvider }

  init(sessionPhase: String) {
    switch sessionPhase {
    case "loadingCredentials": self = .loadingCredentials
    case "awaitingProvider": self = .awaitingProvider
    default: self = .unknown
    }
  }
}

/// Honest, secret-safe provider wait copy. Only `.loadingCredentials` claims authorization
/// work and only `.awaitingProvider` claims a provider response is pending; unknown stages
/// stay neutral instead of inventing "Waiting for ChatGPT".
struct ProviderWaitPresentation: Equatable, Sendable {
  let stage: ProviderWaitStage
  let origin: TaskOrigin
  let providerName: String?
  let badgeText: String
  let statusText: String
  let accessibilityLabel: String

  var isAuthorizing: Bool { stage.isAuthorizing }
  var isAwaitingProviderResponse: Bool { stage.isAwaitingProviderResponse }

  static func resolve(
    stage: ProviderWaitStage,
    origin: TaskOrigin = .unknown
  ) -> ProviderWaitPresentation {
    let providerName: String? = {
      if case .remoteProvider(let name) = origin {
        return TaskOrigin.cleanProviderName(name)
      }
      return nil
    }()
    let badgeText: String
    let statusText: String
    let accessibilityLabel: String
    switch stage {
    case .unknown:
      badgeText = "Preparing"
      statusText = "Preparing request"
      accessibilityLabel = "Preparing request."
    case .loadingCredentials:
      badgeText = "Authorizing"
      statusText = providerName.map { "Authorizing \($0)…" } ?? "Authorizing AI provider…"
      accessibilityLabel = providerName.map {
        "Authorizing \($0). Checking credentials before contacting the provider."
      } ?? "Authorizing AI provider. Checking credentials before contacting the provider."
    case .awaitingProvider:
      badgeText = "Waiting"
      statusText = providerName.map { "Waiting for \($0) response" } ?? "Waiting for AI provider response"
      accessibilityLabel = providerName.map {
        "Waiting for \($0) response. Credentials are ready."
      } ?? "Waiting for AI provider response. Credentials are ready."
    }
    return ProviderWaitPresentation(
      stage: stage,
      origin: origin,
      providerName: providerName,
      badgeText: badgeText,
      statusText: statusText,
      accessibilityLabel: accessibilityLabel
    )
  }
}

/// Strictly measured performance feedback for a request lifecycle (zero fake estimates).
/// `dispatchDelayMs`/`configuredDelayMs` records the configured start grace (for example
/// the 650 ms agent countdown) and is never presented as measured latency. Observed latency
/// belongs in `measuredLatencyMs`/`latencyMs`, `firstFeedbackMs`, and `elapsedMs`.
struct PerformanceFeedback: Equatable, Sendable {
  let requestID: UUID
  var routeLabel: String
  var isPatient: Bool
  var isActive: Bool
  var outcomeLabel: String?
  var sttMs: Int?
  /// Configured start grace in milliseconds (not a measured duration).
  var dispatchDelayMs: Int?
  /// Measured latency observed for the request, never copied from the configured grace.
  var measuredLatencyMs: Int?
  var firstFeedbackMs: Int?
  var elapsedMs: Int?
  var modelWaitSeconds: Double?
  var actionSeconds: Double?
  var stepCount: Int
  var tokenCount: Int

  /// Explicit alias for the configured start delay (legacy `dispatchDelayMs` name kept).
  var configuredDelayMs: Int? {
    get { dispatchDelayMs }
    set { dispatchDelayMs = newValue }
  }

  /// Explicit alias for observed latency (mirrors `measuredLatencyMs`).
  var latencyMs: Int? {
    get { measuredLatencyMs }
    set { measuredLatencyMs = newValue }
  }

  init(
    requestID: UUID = UUID(),
    routeLabel: String,
    isPatient: Bool = false,
    isActive: Bool = true,
    outcomeLabel: String? = nil,
    sttMs: Int? = nil,
    dispatchDelayMs: Int? = nil,
    configuredDelayMs: Int? = nil,
    measuredLatencyMs: Int? = nil,
    latencyMs: Int? = nil,
    firstFeedbackMs: Int? = nil,
    elapsedMs: Int? = nil,
    modelWaitSeconds: Double? = nil,
    actionSeconds: Double? = nil,
    stepCount: Int = 0,
    tokenCount: Int = 0
  ) {
    self.requestID = requestID
    self.routeLabel = routeLabel
    self.isPatient = isPatient
    self.isActive = isActive
    self.outcomeLabel = outcomeLabel
    self.sttMs = sttMs
    self.dispatchDelayMs = configuredDelayMs ?? dispatchDelayMs
    self.measuredLatencyMs = measuredLatencyMs ?? latencyMs
    self.firstFeedbackMs = firstFeedbackMs
    self.elapsedMs = elapsedMs
    self.modelWaitSeconds = modelWaitSeconds
    self.actionSeconds = actionSeconds
    self.stepCount = max(0, stepCount)
    self.tokenCount = max(0, tokenCount)
  }

  static func formatDuration(ms: Int) -> String {
    let clamped = max(0, ms)
    if clamped < 1000 { return "\(clamped) ms" }
    if clamped < 10_000 {
      return String(format: "%.1f s", Double(clamped) / 1000.0)
    }
    if clamped < 60_000 {
      return "\(Int((Double(clamped) / 1000.0).rounded())) s"
    }
    let totalSeconds = clamped / 1000
    let minutes = totalSeconds / 60
    let seconds = totalSeconds % 60
    return String(format: "%dm %02ds", minutes, seconds)
  }

  static func formatSeconds(_ seconds: Double) -> String {
    formatDuration(ms: Int((max(0, seconds) * 1000.0).rounded()))
  }

  /// Configured start grace label, explicitly marked configured so it cannot read as latency.
  /// Hook for QuickBar: keep feeding `lastStartDelayMs` as `dispatchDelayMs`/`configuredDelayMs`,
  /// and populate `measuredLatencyMs` only from observed timing (never the configured grace).
  var waitLabel: String? {
    guard let delay = dispatchDelayMs else { return nil }
    let clamped = max(0, delay)
    if isPatient {
      return "Patient wait \(Self.formatDuration(ms: clamped)) (configured)"
    }
    if clamped == 0 {
      return "Instant"
    }
    return "Safety wait \(Self.formatDuration(ms: clamped)) (configured)"
  }

  var configuredWaitLabel: String? { waitLabel }

  private var safeRouteLabel: String {
    let clean = FailureDiagnostics.sanitize(routeLabel, maxLength: 40)
    return clean.isEmpty ? "Task" : clean
  }

  private var safeOutcomeLabel: String? {
    guard let outcomeLabel else { return nil }
    let clean = FailureDiagnostics.sanitize(outcomeLabel, maxLength: 24)
    return clean.isEmpty ? nil : clean
  }

  var compactSummary: String {
    var parts: [String] = [safeRouteLabel]
    if let outcomeLabel = safeOutcomeLabel, !isActive {
      parts.append(outcomeLabel)
    }
    if let elapsedMs {
      parts.append(Self.formatDuration(ms: elapsedMs))
    } else if let latency = measuredLatencyMs {
      parts.append("Latency \(Self.formatDuration(ms: latency))")
    }
    // Configured start delay is intentionally never shown as a bare duration here:
    // only observed elapsed/latency values appear in the compact summary.
    if stepCount > 0 {
      parts.append(stepCount == 1 ? "1 step" : "\(stepCount) steps")
    }
    if tokenCount > 0 {
      parts.append("\(tokenCount) tok")
    }
    return parts.joined(separator: " · ")
  }

  var detailLine: String {
    var parts: [String] = []
    if let sttMs {
      parts.append("STT \(Self.formatDuration(ms: sttMs))")
    }
    if let waitLabel {
      parts.append(waitLabel)
    }
    if let measuredLatencyMs {
      parts.append("Latency \(Self.formatDuration(ms: measuredLatencyMs))")
    }
    if let firstFeedbackMs {
      parts.append("First response \(Self.formatDuration(ms: firstFeedbackMs))")
    }
    if let modelWaitSeconds, modelWaitSeconds > 0 {
      parts.append("Model \(Self.formatSeconds(modelWaitSeconds))")
    }
    if let actionSeconds, actionSeconds > 0 {
      parts.append("Mac \(Self.formatSeconds(actionSeconds))")
    }
    if let elapsedMs {
      parts.append("Total \(Self.formatDuration(ms: elapsedMs))")
    }
    if stepCount > 0 {
      parts.append(stepCount == 1 ? "1 step" : "\(stepCount) steps")
    }
    if tokenCount > 0 {
      parts.append("\(tokenCount) tokens")
    }
    if parts.isEmpty {
      return "\(safeRouteLabel) · No timing recorded yet."
    }
    return parts.joined(separator: " · ")
  }
}

/// High-level contextual interaction mode uniting listening, acting, redirecting,
/// queueing, confirmations, and dismiss vs stop affordances.
enum InteractionMode: Equatable, Sendable {
  case idle
  case voiceStarting(waitingForPermission: Bool)
  case listening
  case transcribing
  case drafting
  case startingCountdown(delayMs: Int, isPatient: Bool)
  case acting(origin: TaskOrigin, detail: String, canSteer: Bool)
  case redirecting(instruction: String, origin: TaskOrigin)
  case busyQueued(count: Int, origin: TaskOrigin)
  case confirming
  case asking(canSpeakAnswer: Bool, isVisualConsent: Bool)
  case completed(origin: TaskOrigin)
  case cancelled
  case failed(FailureCategory)
}

struct InteractionInput: Equatable, Sendable {
  let hasActiveTask: Bool
  let isConfirming: Bool
  let isAsking: Bool
  let isVisualConsent: Bool
  let isActivelyListening: Bool
  let isStartingMicrophone: Bool
  let micPermission: MicrophonePermissionState
  let isTranscribing: Bool
  let isStartingCountdown: Bool
  let startDelayMs: Int?
  let isPatient: Bool
  let hasDraft: Bool
  let canSteer: Bool
  let activeRedirectText: String?
  let pendingBusyCount: Int
  let origin: TaskOrigin
  let taskCompleted: Bool
  let taskCancelled: Bool
  let failedCategory: FailureCategory?
  let detail: String

  init(
    hasActiveTask: Bool = false,
    isConfirming: Bool = false,
    isAsking: Bool = false,
    isVisualConsent: Bool = false,
    isActivelyListening: Bool = false,
    isStartingMicrophone: Bool = false,
    micPermission: MicrophonePermissionState = .authorized,
    isTranscribing: Bool = false,
    isStartingCountdown: Bool = false,
    startDelayMs: Int? = nil,
    isPatient: Bool = false,
    hasDraft: Bool = false,
    canSteer: Bool = false,
    activeRedirectText: String? = nil,
    pendingBusyCount: Int = 0,
    origin: TaskOrigin = .unknown,
    taskCompleted: Bool = false,
    taskCancelled: Bool = false,
    failedCategory: FailureCategory? = nil,
    detail: String = ""
  ) {
    self.hasActiveTask = hasActiveTask
    self.isConfirming = isConfirming
    self.isAsking = isAsking
    self.isVisualConsent = isVisualConsent
    self.isActivelyListening = isActivelyListening
    self.isStartingMicrophone = isStartingMicrophone
    self.micPermission = micPermission
    self.isTranscribing = isTranscribing
    self.isStartingCountdown = isStartingCountdown
    self.startDelayMs = startDelayMs
    self.isPatient = isPatient
    self.hasDraft = hasDraft
    self.canSteer = canSteer
    self.activeRedirectText = activeRedirectText
    self.pendingBusyCount = max(0, pendingBusyCount)
    self.origin = origin
    self.taskCompleted = taskCompleted
    self.taskCancelled = taskCancelled
    self.failedCategory = failedCategory
    self.detail = detail
  }
}

/// Single source of truth for contextual labels, typed input affordances,
/// separate Dismiss vs Stop controls, and shortcut hints across QuickBar and HomeWindow.
struct InteractionPresentation: Equatable, Sendable {
  let mode: InteractionMode
  let badgeText: String
  let primaryStatus: String
  let dismissLabel: String
  let dismissHelp: String
  let stopLabel: String?
  let stopHelp: String?
  let shortcutHint: String
  let allowsTypedInput: Bool
  let typedPlaceholder: String
  let typedSubmitTitle: String

  static func resolve(_ input: InteractionInput) -> InteractionPresentation {
    // Terminal outcomes win over stale activity/listening/draft flags so a failure can
    // never be masked as success or work, and failure > cancellation > completion.
    if let category = input.failedCategory {
      return InteractionPresentation(
        mode: .failed(category),
        badgeText: "Failed",
        primaryStatus: category.subtitle,
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: nil,
        stopHelp: nil,
        shortcutHint: "Esc dismisses",
        allowsTypedInput: true,
        typedPlaceholder: "Try a different request…",
        typedSubmitTitle: "Run"
      )
    }

    if input.taskCancelled {
      return InteractionPresentation(
        mode: .cancelled,
        badgeText: "Cancelled",
        primaryStatus: "Stopped before finishing",
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: nil,
        stopHelp: nil,
        shortcutHint: "Esc dismisses",
        allowsTypedInput: true,
        typedPlaceholder: "What next?",
        typedSubmitTitle: "Run"
      )
    }

    if input.taskCompleted {
      return InteractionPresentation(
        mode: .completed(origin: input.origin),
        badgeText: "Completed",
        primaryStatus: "Done",
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: nil,
        stopHelp: nil,
        shortcutHint: "Esc dismisses",
        allowsTypedInput: true,
        typedPlaceholder: "What next?",
        typedSubmitTitle: "Run"
      )
    }

    if input.hasActiveTask {
      if input.isConfirming {
        return InteractionPresentation(
          mode: .confirming,
          badgeText: "Needs approval",
          primaryStatus: "Review the proposed step before anything runs.",
          dismissLabel: "Dismiss",
          dismissHelp: "Hide overlay; approval stays pending (⌘W)",
          stopLabel: "Stop task",
          stopHelp: "Cancel the running task without approving (Esc)",
          shortcutHint: "Esc stops task · ⌘W dismisses",
          allowsTypedInput: false,
          typedPlaceholder: "Use Allow once or Don’t allow above",
          typedSubmitTitle: "Run"
        )
      }
      if input.isAsking {
        let canSpeak = !input.isVisualConsent && input.isActivelyListening
        let status = input.isVisualConsent
          ? "Visual consent requires an explicit button choice."
          : (canSpeak ? "Waiting for your spoken or typed answer." : "Waiting for your typed answer.")
        return InteractionPresentation(
          mode: .asking(canSpeakAnswer: canSpeak, isVisualConsent: input.isVisualConsent),
          badgeText: input.isVisualConsent ? "Consent needed" : "Needs input",
          primaryStatus: status,
          dismissLabel: "Dismiss",
          dismissHelp: "Hide overlay; question stays open (⌘W)",
          stopLabel: "Stop task",
          stopHelp: "Cancel the running task (Esc)",
          shortcutHint: "Esc stops task · ⌘W dismisses",
          allowsTypedInput: false,
          typedPlaceholder: input.isVisualConsent
            ? "Choose above — typing cannot approve upload"
            : "Type your answer above",
          typedSubmitTitle: "Answer"
        )
      }
      if let redirect = input.activeRedirectText, !redirect.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let preview = FailureDiagnostics.sanitize(redirect, maxLength: 60)
        return InteractionPresentation(
          mode: .redirecting(instruction: preview, origin: input.origin),
          badgeText: "Redirecting",
          primaryStatus: "Applying “\(preview)”",
          dismissLabel: "Dismiss",
          dismissHelp: "Hide overlay; task keeps running (⌘W)",
          stopLabel: "Stop task",
          stopHelp: "Stop the running task immediately (Esc)",
          shortcutHint: "Esc stops task · ⌘W dismisses",
          allowsTypedInput: true,
          typedPlaceholder: "Add another redirect or instruction…",
          typedSubmitTitle: input.canSteer ? "Redirect" : "Queue"
        )
      }
      if input.pendingBusyCount > 0 {
        let label = input.pendingBusyCount == 1
          ? "1 instruction queued"
          : "\(input.pendingBusyCount) instructions queued"
        return InteractionPresentation(
          mode: .busyQueued(count: input.pendingBusyCount, origin: input.origin),
          badgeText: "Queued",
          primaryStatus: "\(label) while task runs",
          dismissLabel: "Dismiss",
          dismissHelp: "Hide overlay; task and queue stay alive (⌘W)",
          stopLabel: "Stop task",
          stopHelp: "Stop the running task immediately (Esc)",
          shortcutHint: "Esc stops task · ⌘W dismisses",
          allowsTypedInput: true,
          typedPlaceholder: input.canSteer
            ? "Type to redirect active task…"
            : "Queue another instruction…",
          typedSubmitTitle: input.canSteer ? "Redirect" : "Queue"
        )
      }
      return InteractionPresentation(
        mode: .acting(origin: input.origin, detail: input.detail, canSteer: input.canSteer),
        badgeText: "Working",
        primaryStatus: input.detail.isEmpty
          ? (input.canSteer ? "Working · ready to redirect" : "Working · new instructions queue safely")
          : input.detail,
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay; task keeps running (⌘W)",
        stopLabel: "Stop task",
        stopHelp: "Stop the running task immediately (Esc)",
        shortcutHint: "Esc stops task · ⌘W dismisses",
        allowsTypedInput: true,
        typedPlaceholder: input.canSteer
          ? "Type to redirect this task…"
          : "Queue a follow-up instruction…",
        typedSubmitTitle: input.canSteer ? "Redirect" : "Queue"
      )
    }

    if input.isStartingCountdown {
      let delay = input.startDelayMs ?? (input.isPatient ? VoiceDispatchTiming.patientCompleteDelayMs : 0)
      let status = input.isPatient
        ? "Patient mode · starting in \(PerformanceFeedback.formatDuration(ms: delay))"
        : (delay > 0
          ? "Starting in \(PerformanceFeedback.formatDuration(ms: delay))"
          : "Starting now")
      return InteractionPresentation(
        mode: .startingCountdown(delayMs: delay, isPatient: input.isPatient),
        badgeText: input.isPatient ? "Patient wait" : "Starting",
        primaryStatus: status,
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: "Cancel start",
        stopHelp: "Cancel this pending run (Esc)",
        shortcutHint: "Return runs now · Esc cancels",
        allowsTypedInput: true,
        typedPlaceholder: "What should I do?",
        typedSubmitTitle: "Run now"
      )
    }

    if input.isTranscribing {
      return InteractionPresentation(
        mode: .transcribing,
        badgeText: "Transcribing",
        primaryStatus: "Transcribing locally on this Mac…",
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: "Stop listening",
        stopHelp: "Stop microphone and cancel transcription",
        shortcutHint: "Esc dismisses",
        allowsTypedInput: true,
        typedPlaceholder: "Type instead…",
        typedSubmitTitle: "Run"
      )
    }

    if input.isStartingMicrophone {
      let waitingPerm = input.micPermission == .notDetermined
      return InteractionPresentation(
        mode: .voiceStarting(waitingForPermission: waitingPerm),
        badgeText: "Starting mic",
        primaryStatus: waitingPerm ? "Waiting for microphone permission…" : "Starting microphone on this Mac…",
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: "Stop listening",
        stopHelp: "Cancel microphone startup",
        shortcutHint: "Esc dismisses",
        allowsTypedInput: true,
        typedPlaceholder: "What should I do?",
        typedSubmitTitle: "Run"
      )
    }

    if input.isActivelyListening {
      return InteractionPresentation(
        mode: .listening,
        badgeText: "Listening",
        primaryStatus: input.pendingBusyCount > 0
          ? "Listening · \(input.pendingBusyCount) queued"
          : "Listening on this Mac",
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay and stop listening (⌘W)",
        stopLabel: "Stop listening",
        stopHelp: "Turn off microphone while keeping bar open",
        shortcutHint: "Esc dismisses",
        allowsTypedInput: true,
        typedPlaceholder: "Speak or type what to do…",
        typedSubmitTitle: "Run"
      )
    }

    if input.hasDraft {
      return InteractionPresentation(
        mode: .drafting,
        badgeText: "Drafting",
        primaryStatus: "Not sent yet",
        dismissLabel: "Dismiss",
        dismissHelp: "Hide overlay (⌘W)",
        stopLabel: "Clear draft",
        stopHelp: "Clear the current text (Esc)",
        shortcutHint: "Return runs · Esc clears draft",
        allowsTypedInput: true,
        typedPlaceholder: "What should I do?",
        typedSubmitTitle: "Run"
      )
    }

    return InteractionPresentation(
      mode: .idle,
      badgeText: "Ready",
      primaryStatus: "Local commands available",
      dismissLabel: "Dismiss",
      dismissHelp: "Hide overlay (⌘W)",
      stopLabel: nil,
      stopHelp: nil,
      shortcutHint: "",
      allowsTypedInput: true,
      typedPlaceholder: "What should I do?",
      typedSubmitTitle: "Run"
    )
  }
}
