import Foundation

/// Scope fingerprint used to deduplicate pending consent prompts and prevent prompt loops.
public struct VisualConsentPromptScope: Equatable, Hashable, Sendable {
  public let sessionID: UUID?
  public let taskID: UUID?
  public let accountID: String
  public let provider: Provider
  public let modelID: String
  public let mode: ObservationMode
  public let policyTargetScopeKey: String
  public let normalizedAppName: String
  public let bundleID: String?
  public let frameScopeKey: String

  public init(
    sessionID: UUID?,
    taskID: UUID?,
    selection: ModelSelection,
    policy: CapturePolicy,
    appName: String,
    bundleID: String? = nil,
    frameScopeKey: String
  ) {
    self.sessionID = sessionID
    self.taskID = taskID
    self.accountID = selection.account.id
    self.provider = selection.provider
    self.modelID = selection.modelID
    self.mode = policy.mode
    self.policyTargetScopeKey = policy.target.scopeKey
    self.normalizedAppName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let normBundle = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    self.bundleID = (normBundle?.isEmpty == false) ? normBundle : nil
    self.frameScopeKey = frameScopeKey
  }

  /// Coarser key for deduplicating prompts across window title/ID updates of the same approved app
  /// inside a single active session (or task).
  fileprivate var deduplicationKey: String {
    let owner = sessionID.map { "s:\($0.uuidString)" }
      ?? taskID.map { "t:\($0.uuidString)" }
      ?? "global"
    let targetPart: String
    if policyTargetScopeKey == CaptureTargetSelection.frontTaskWindow.scopeKey {
      targetPart = "\(normalizedAppName)|\(bundleID ?? "")"
    } else {
      targetPart = policyTargetScopeKey
    }
    return "\(owner)|\(accountID)|\(provider.rawValue)|\(modelID)|\(mode.rawValue)|\(targetPart)"
  }
}

/// Outcome of consulting `VisualConsentPromptTracker` before requesting remote upload consent.
public enum VisualConsentPreparationDecision: Equatable, Sendable {
  /// Active consent already covers this scope; proceed without prompting.
  case alreadyAuthorized
  /// An equivalent consent prompt is already awaiting user action; do not open a second sheet.
  case alreadyPending(requestID: UUID)
  /// First request for this unapproved scope; present one explicit consent prompt for `requestID`.
  case promptRequired(
    requestID: UUID,
    prompt: String,
    suggestedApps: [VisualApprovedApp],
    isLiveMode: Bool
  )
  /// User already declined this scope in the active task/session; continue with Accessibility only.
  case declined(reason: String)
  /// Hard policy/exclusion/sensitivity/vision failure; never prompt to bypass.
  case blocked(VisualUploadDenial)
}

/// Thread-safe prompt deduplicator ensuring zero duplicate prompts within an authorized or pending scope,
/// no implicit upload or prompt spam in Live mode, and immediate reset on end/selection/policy changes.
public final class VisualConsentPromptTracker: @unchecked Sendable {
  private struct PendingEntry: Sendable {
    let requestID: UUID
    let dedupeKey: String
    let scope: VisualConsentPromptScope
    let createdAt: Date
  }

  private let lock = NSLock()
  private var pending: PendingEntry?
  private var declinedKeys: Set<String> = []
  private var liveAutoPromptedKeys: Set<String> = []

  public init() {}

  public var pendingRequestID: UUID? {
    lock.lock()
    defer { lock.unlock() }
    return pending?.requestID
  }

  /// Evaluates whether a visual upload turn should proceed without prompting, reuse an existing prompt,
  /// emit exactly one prompt, skip after decline, or fail closed.
  public func evaluate(
    selection: ModelSelection?,
    policy: CapturePolicy,
    consentStore: VisualConsentStore,
    sessionID: UUID?,
    taskID: UUID?,
    appName: String,
    bundleID: String?,
    windowID: UInt32? = nil,
    frameScopeKey: String,
    source: CaptureFrameSource,
    isSensitiveContext: Bool,
    targetApproved: Bool,
    allowedTargetApps: Set<String>,
    candidateSessionApps: [VisualApprovedApp] = [],
    pendingFrame: CapturedFrame? = nil,
    isExplicitUserAction: Bool = false
  ) -> VisualConsentPreparationDecision {
    guard policy.mode.usesScreenCapture else {
      _ = consentStore.expireIfPolicyChanged(to: policy)
      return .blocked(.accessibilityMode)
    }
    if isSensitiveContext {
      return .blocked(.sensitiveContext("Sensitive or secure-input context is active."))
    }
    if frameScopeKey.hasPrefix("display:") {
      guard case .display = policy.target, frameScopeKey == policy.target.scopeKey else {
        return .blocked(.unapprovedTarget(appName))
      }
      guard targetApproved else {
        return .blocked(.unapprovedTarget(appName))
      }
    } else {
      switch policy.target {
      case .frontTaskWindow:
        break
      case .window, .application:
        guard frameScopeKey == policy.target.scopeKey else {
          return .blocked(.unapprovedTarget(appName))
        }
      case .display:
        return .blocked(.unapprovedTarget(appName))
      }
      if policy.exclusions.isExcludedWindow(
        windowID: windowID,
        ownerName: appName,
        ownerBundleID: bundleID
      ) {
        return .blocked(.excludedTarget(appName))
      }
      guard targetApproved else {
        return .blocked(.unapprovedTarget(appName))
      }
      if !allowedTargetApps.isEmpty {
        let normAllowed = Set(
          allowedTargetApps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let normApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normAllowed.contains(normApp) {
          return .blocked(.unapprovedTarget(appName))
        }
      }
    }
    guard let selection else {
      _ = consentStore.expireIfSelectionChanged(to: nil)
      return .blocked(.consentRequired("Select a verified vision-capable AI model first."))
    }
    _ = consentStore.expireIfSelectionChanged(to: selection)
    _ = consentStore.expireIfPolicyChanged(to: policy)
    guard selection.model.isVerified else {
      return .blocked(.visionCapabilityUnverified(selection.modelID))
    }
    guard selection.model.capabilities.supportsImageInput else {
      return .blocked(.visionModelUnavailable(selection.modelID))
    }

    if consentStore.matchesForSessionPlanning(
      selection: selection,
      taskID: taskID,
      sessionID: sessionID,
      policy: policy,
      appName: appName,
      bundleID: bundleID,
      targetScopeKey: frameScopeKey,
      source: source,
      pendingFrame: pendingFrame
    ) {
      return .alreadyAuthorized
    }

    let scope = VisualConsentPromptScope(
      sessionID: sessionID,
      taskID: taskID,
      selection: selection,
      policy: policy,
      appName: appName,
      bundleID: bundleID,
      frameScopeKey: frameScopeKey
    )
    let key = scope.deduplicationKey

    let suggestedApps: [VisualApprovedApp] = {
      var list: [VisualApprovedApp] = []
      var seen = Set<String>()
      let base = VisualApprovedApp(appName: appName, bundleID: bundleID)
      for entry in [base] + candidateSessionApps {
        guard !entry.normalizedAppName.isEmpty, !entry.isExcluded(by: policy.exclusions) else {
          continue
        }
        let entryKey = "\(entry.normalizedAppName)|\(entry.bundleID ?? "")"
        if seen.insert(entryKey).inserted {
          list.append(entry)
        }
      }
      return list
    }()

    lock.lock()
    defer { lock.unlock() }

    if let existing = pending {
      // Only one consent sheet may be pending at a time. Reuse it for an identical scope and
      // fail closed (without opening a second prompt) for another scope until it is resolved.
      return .alreadyPending(requestID: existing.requestID)
    }

    if !isExplicitUserAction && policy.mode == .live && liveAutoPromptedKeys.contains(key) {
      return .declined(
        reason: "Live mode never uploads automatically. Approve visual sharing in Windwake to send sampled frames."
      )
    }

    if !isExplicitUserAction && declinedKeys.contains(key) {
      return .declined(
        reason: "Visual upload was declined for \(appName) in this scope; continuing with Accessibility only."
      )
    }

    let requestID = UUID()
    pending = PendingEntry(
      requestID: requestID,
      dedupeKey: key,
      scope: scope,
      createdAt: Date()
    )
    if policy.mode == .live {
      liveAutoPromptedKeys.insert(key)
    }
    let prompt: String
    if policy.mode == .live {
      prompt =
        "Live capture is active for \(appName), but frames are NOT uploaded automatically. Approve sending sampled still frames to \(selection.provider.shortName) · \(selection.model.displayName), or decline to keep Live local only."
    } else {
      prompt =
        "Approve sending captured still frames from \(appName) to \(selection.provider.shortName) · \(selection.model.displayName) for this frame, task, or session. Replay video always stays local."
    }
    return .promptRequired(
      requestID: requestID,
      prompt: prompt,
      suggestedApps: suggestedApps,
      isLiveMode: policy.mode == .live
    )
  }

  /// Resolves a pending prompt. When declined, suppresses automatic re-prompts for that scope.
  @discardableResult
  public func resolve(requestID: UUID, approved: Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard let existing = pending, existing.requestID == requestID else { return false }
    pending = nil
    if approved {
      declinedKeys.remove(existing.dedupeKey)
      liveAutoPromptedKeys.remove(existing.dedupeKey)
    } else {
      declinedKeys.insert(existing.dedupeKey)
    }
    return true
  }

  /// Cancels any active pending prompt (returning its ID so callers can unblock `AgentLoop`).
  @discardableResult
  public func cancelPending() -> UUID? {
    lock.lock()
    defer { lock.unlock() }
    let cancelled = pending?.requestID
    pending = nil
    return cancelled
  }

  /// Clears declined/pending/auto-prompt state for a specific ended task without resetting unrelated session entries.
  public func resetForTaskEnd(_ taskID: UUID) {
    let prefix = "t:\(taskID.uuidString)|"
    lock.lock()
    defer { lock.unlock() }
    if pending?.scope.taskID == taskID {
      pending = nil
    }
    declinedKeys = declinedKeys.filter { !$0.hasPrefix(prefix) }
    liveAutoPromptedKeys = liveAutoPromptedKeys.filter { !$0.hasPrefix(prefix) }
  }

  /// Clears all pending/declined/auto-prompt state when the session ends or provider/account/model/policy changes.
  @discardableResult
  public func resetAll() -> UUID? {
    lock.lock()
    defer { lock.unlock() }
    let cancelled = pending?.requestID
    pending = nil
    declinedKeys.removeAll()
    liveAutoPromptedKeys.removeAll()
    return cancelled
  }
}

/// Truthful, centralized privacy copy explaining consent scopes, Live mode, and local replay vs sampled frames.
public enum VisualPrivacyCopy {
  public static let localReplayVsSampledFramesTitle = "Local replay video vs sampled frames"

  public static let localReplayVsSampledFramesBody =
    "Local replay video (MP4) is off by default, contains no audio, stays strictly on this Mac, and is never uploaded to any AI provider. Sampled still frames are separate individual in-memory images (JPEG/PNG/WebP) selected when the screen changes or you capture a still preview; only those sampled still frames can be sent to your verified vision model, and only after you explicitly approve consent."

  public static let localReplayDetail =
    "Off by default. Writes MP4 strictly on this Mac with no audio. Never uploaded to any AI provider."

  public static let sampledFramesDetail =
    "Held briefly in memory only (not saved to disk). Sent only to your verified vision model after explicit consent."

  public static let liveModeNoImplicitUploadNote =
    "Live mode never uploads frames automatically. Starting Live capture or enabling local replay does not grant upload permission."

  public static let alwaysBlockedExplanation =
    "Always blocked even during session sharing: Windwake, Openfall, terminals, password managers, Keychain Access, System Settings, Script Editor, Automator, secure input, password fields, and your excluded apps/windows."

  public static let expirationRulesSummary =
    "Session upload permission expires immediately when the session ends, you click Revoke/Stop, or the AI provider, account, model, observation mode, or capture target selection changes."

  public static let providerScopeWarning =
    "Persists across tasks and sessions until revoked or the provider/account/model changes. Prefer “Allow for this session” or “Allow for this task” for temporary sharing."

  public static func sessionScopeExplanation(
    approvedApps: [VisualApprovedApp],
    selection: ModelSelection?,
    mode: ObservationMode,
    target: CaptureTargetSelection
  ) -> String {
    let targetSummary: String
    switch target {
    case .frontTaskWindow:
      let names = approvedApps.map(\.appName).joined(separator: ", ")
      targetSummary = names.isEmpty ? "no approved apps selected" : "approved apps (\(names))"
    case .window, .application, .display:
      targetSummary = target.displayLabel
    }
    let destination = selection?.sourceLabel ?? "selected vision model"
    let modeNote =
      mode == .live
      ? "changed sampled still frames in Live mode"
      : "still frames in \(mode.title) mode"
    return "Allows sending \(modeNote) from \(targetSummary) to \(destination) during this active session without repeat prompts inside this scope. Excluded/sensitive apps stay blocked, and you can revoke immediately at any time. Local replay video stays on this Mac and is never uploaded; audio is always off."
  }
}

/// Pure view model driving the visible sharing indicator and instant revoke controls.
/// Always communicates state with distinct symbol + text (never color alone).
public struct VisualSharingDescriptor: Equatable, Sendable {
  public let isSharingEnabled: Bool
  public let isCapturing: Bool
  public let isRecordingLocalReplay: Bool
  public let isPendingReview: Bool
  public let showsIndicator: Bool
  public let scopeKind: VisualConsentScopeKind
  public let symbol: String
  public let shortLabel: String
  public let label: String
  public let destinationLabel: String?
  public let approvedAppsLabel: String?
  public let detail: String
  public let expirationSummary: String
  public let canRevokeImmediately: Bool
  public let canStopCapture: Bool
  public let accessibilityLabel: String

  public static func make(
    consent: VisualConsentRecord?,
    status: CaptureStatus,
    policy: CapturePolicy,
    hasPendingPrompt: Bool = false,
    lastExpiration: VisualConsentExpirationReason? = nil
  ) -> VisualSharingDescriptor {
    let activeConsent = (consent?.isActive == true) ? consent : nil
    let isSharing = activeConsent != nil
    let isCapturing = status.isCapturing
    let isRecording = status.isRecording
    let showsIndicator = status.showsPill || isSharing || hasPendingPrompt
    let destination = activeConsent?.destinationLabel

    let approvedAppsLabel: String? = {
      guard let activeConsent, case .session(_, _, _, _, let binding, _) = activeConsent.scope else {
        return nil
      }
      if !binding.approvedDisplayScopeKeys.isEmpty && binding.approvedApps.isEmpty {
        return "Selected display"
      }
      let names = binding.sortedAppNames
      return names.isEmpty ? nil : names.joined(separator: ", ")
    }()

    let symbol: String
    let shortLabel: String
    let label: String
    let detail: String
    let expirationSummary: String

    if let activeConsent {
      let isPaused: String? = {
        switch status {
        case .pausedSensitive(let reason): reason
        case .permissionDenied(let reason): reason
        case .failed(let reason): reason
        default: nil
        }
      }()
      switch activeConsent.scope {
      case .none:
        symbol = status.symbol
        shortLabel = status.shortLabel
        label = status.label
        detail = lastExpiration?.message ?? "Remote visual upload is off."
        expirationSummary = VisualPrivacyCopy.expirationRulesSummary
      case .once(_, _, _, let provider, let modelID, _, _):
        symbol = isPaused != nil ? "pause.circle.fill" : (isRecording ? "record.circle.fill" : "1.circle.fill")
        shortLabel = isPaused != nil ? "Paused · 1 frame" : "1 frame approved"
        label = isPaused != nil
          ? "Paused · 1-frame consent armed → \(provider.shortName) · \(modelID)"
          : "Sharing 1 frame → \(provider.shortName) · \(modelID)"
        detail = isPaused ?? "Consumed automatically after sending this previewed frame. Replay video stays local."
        expirationSummary = "Expires after 1 upload, revoke, or task/selection change."
      case .task(_, _, let provider, let modelID, _):
        symbol = isPaused != nil ? "pause.circle.fill" : (isRecording ? "record.circle.fill" : "checkmark.shield.fill")
        shortLabel = isPaused != nil ? "Paused · Task" : "Sharing · Task"
        label = isPaused != nil
          ? "Paused · Task consent armed → \(provider.shortName) · \(modelID)"
          : "Sharing task frames → \(provider.shortName) · \(modelID)"
        detail = isPaused ?? "Covers the current task target only. Replay video stays local; audio is off."
        expirationSummary = "Expires when this task ends, you revoke, or provider/account/model/target changes."
      case .session(_, _, let provider, let modelID, let binding, let mode):
        symbol = isPaused != nil ? "pause.circle.fill" : (isRecording ? "record.circle.fill" : "eye.circle.fill")
        let names = binding.sortedAppNames
        let scopeShort: String
        if names.isEmpty {
          scopeShort = "Selected display"
        } else if names.count <= 2 {
          scopeShort = names.joined(separator: ", ")
        } else {
          scopeShort = "\(names.prefix(2).joined(separator: ", ")) +\(names.count - 2)"
        }
        shortLabel = isPaused != nil ? "Paused · Session" : "Sharing · Session (\(scopeShort))"
        if isPaused != nil {
          label = "Paused · Session (\(scopeShort)) → \(provider.shortName) · \(modelID)"
        } else if isRecording {
          label = "Sharing session · \(scopeShort) + Local MP4 → \(provider.shortName) · \(modelID)"
        } else {
          label = "Sharing session · \(scopeShort) (\(mode.shortLabel)) → \(provider.shortName) · \(modelID)"
        }
        detail = isPaused ?? "Sampled still frames from approved apps only. Local replay video is never uploaded; audio is off."
        expirationSummary = VisualPrivacyCopy.expirationRulesSummary
      case .provider(_, let provider, let modelID):
        symbol = isPaused != nil ? "pause.circle.fill" : (isRecording ? "record.circle.fill" : "shield.lefthalf.filled")
        shortLabel = isPaused != nil ? "Paused · Model" : "Sharing · Model"
        label = isPaused != nil
          ? "Paused · Model opt-in armed → \(provider.shortName) · \(modelID)"
          : "Allowed across tasks → \(provider.shortName) · \(modelID)"
        detail = isPaused ?? "Persistent opt-in for this account/provider/model. Exclusions and approvals still apply."
        expirationSummary = "Expires when you revoke, disconnect this account, or the provider/account/model changes."
      }
    } else if hasPendingPrompt {
      symbol = "hand.raised.fill"
      shortLabel = "Approval needed"
      label = "Review frame before sharing · Upload off"
      detail = "Nothing is sent until you explicitly approve once, for this task, or for this session."
      expirationSummary = VisualPrivacyCopy.expirationRulesSummary
    } else {
      symbol = status.symbol
      shortLabel = status.shortLabel
      if case .live(let target, let sampled, _, let rec, let secs) = status {
        label = rec
          ? "Live + Local MP4 (\(secs)s) · \(target) · Upload off"
          : "Live local · \(target) · \(sampled) sampled · Upload off"
      } else {
        label = status.label
      }
      detail = lastExpiration?.message ?? (
        policy.mode == .live
          ? VisualPrivacyCopy.liveModeNoImplicitUploadNote
          : "Remote visual upload is off. Replay video stays strictly on this Mac."
      )
      expirationSummary = VisualPrivacyCopy.expirationRulesSummary
    }

    var a11yParts = [label]
    if let approvedAppsLabel {
      a11yParts.append("Approved apps: \(approvedAppsLabel)")
    }
    if isSharing {
      a11yParts.append("Revoke available immediately")
    }
    if isCapturing || isRecording {
      a11yParts.append("Stop available immediately")
    }

    return VisualSharingDescriptor(
      isSharingEnabled: isSharing,
      isCapturing: isCapturing,
      isRecordingLocalReplay: isRecording,
      isPendingReview: hasPendingPrompt,
      showsIndicator: showsIndicator,
      scopeKind: activeConsent?.scopeKind ?? .none,
      symbol: symbol,
      shortLabel: shortLabel,
      label: label,
      destinationLabel: destination,
      approvedAppsLabel: approvedAppsLabel,
      detail: detail,
      expirationSummary: expirationSummary,
      canRevokeImmediately: isSharing,
      canStopCapture: isCapturing || isRecording,
      accessibilityLabel: a11yParts.joined(separator: ". ")
    )
  }
}
