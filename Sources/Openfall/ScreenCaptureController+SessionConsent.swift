import Foundation
import OpenfallCore

/// Safe extension on `ScreenCaptureController` exposing session-consent inspection,
/// instant revoke, and selection/policy expiration hooks without modifying
/// `ScreenCaptureController.swift` (owned by Agent 3).
///
/// Full runtime wiring for `activeSessionID`, `VisualConsentPromptTracker`, and
/// `grantForSession` lives in `docs/v005-consent.md`.
@MainActor extension ScreenCaptureController {
  /// Currently stored visual consent record (`.none` / `nil` when remote upload is off).
  var activeVisualConsent: VisualConsentRecord? {
    guard let record = consentStore.current(), record.isActive else { return nil }
    return record
  }

  /// True whenever any remote visual upload consent (`.once`, `.task`, `.session`, or `.provider`) is active.
  var hasActiveVisualConsent: Bool {
    activeVisualConsent != nil
  }

  /// True when the visible sharing pill should be displayed (active capture, active consent, or pending prompt).
  var shouldShowSharingIndicator: Bool {
    visualSharingDescriptor.showsIndicator
  }

  /// Truthful sharing status descriptor combining local capture state and active upload consent.
  var visualSharingDescriptor: VisualSharingDescriptor {
    // Touch the observable consent summary so SwiftUI views re-evaluate visibility on consent changes.
    _ = consentSummary
    return VisualSharingDescriptor.make(
      consent: consentStore.current(),
      status: status,
      policy: policy,
      hasPendingPrompt: pendingConsentRequestID != nil || (showsConsentSheet && pendingPreviewFrame != nil),
      lastExpiration: consentStore.lastExpirationReason()
    )
  }

  /// Immediately revokes ALL remote visual upload consent (`.once`, `.task`, `.session`, `.provider`)
  /// and stops any active capture or local replay recording.
  func instantRevokeAllSharing(reason: String = "Sharing revoked by user.") {
    revokeAllConsent()
    if status.isCapturing || status.isRecording {
      emergencyStop(reason: reason)
    }
  }

  /// Permanently expires active consent (including explicit provider opt-in) immediately when
  /// the active provider, account, or model changes so switching back cannot resurrect it.
  @discardableResult
  func handleProviderSelectionChange(to selection: ModelSelection?) -> Bool {
    let expired = consentStore.expireIfSelectionChanged(to: selection, includeProvider: true)
    if expired {
      dismissPendingPreview()
    }
    return expired
  }

  /// Permanently expires consent when capture policy transitions to Accessibility, switches
  /// observation mode (including escalating to Live), or changes target selection/exclusions.
  @discardableResult
  func handleCapturePolicyChange(to newPolicy: CapturePolicy) -> Bool {
    let expired = consentStore.expireIfPolicyChanged(to: newPolicy)
    if expired {
      dismissPendingPreview()
    }
    return expired
  }

  /// Full policy-transition hook comparing old and new policy. Expires `.once`, `.task`,
  /// `.session`, and (on Accessibility) `.provider` consent, pruning session apps on
  /// exclusion changes while preserving explicit `.provider` opt-in across mode/target changes.
  @discardableResult
  func handleCapturePolicyChange(from oldPolicy: CapturePolicy, to newPolicy: CapturePolicy) -> Bool {
    // Evaluate the new policy first so Accessibility reports `.accessibilityMode` and
    // session binding mismatches report their exact reason. Then cover task/once scopes
    // whose records do not store a mode/target snapshot.
    var expired = handleCapturePolicyChange(to: newPolicy)
    if newPolicy.mode.usesScreenCapture {
      if oldPolicy.mode != newPolicy.mode {
        expired = consentStore.expireForModeChange() || expired
      }
      if oldPolicy.target != newPolicy.target {
        expired = consentStore.expireForTargetChange() || expired
      }
    }
    return expired
  }

  /// Permanently expires task/session-scoped consent on observation-mode changes (including
  /// escalation to Live) without destroying an explicit `.provider` opt-in.
  @discardableResult
  func handleObservationModeChange() -> Bool {
    let expired = consentStore.expireForModeChange()
    if expired {
      dismissPendingPreview()
    }
    return expired
  }

  /// Permanently expires task/session-scoped consent on a capture target selection change.
  @discardableResult
  func handleCaptureTargetChange() -> Bool {
    let expired = consentStore.expireForTargetChange()
    if expired {
      dismissPendingPreview()
    }
    return expired
  }

  /// Active `.session` consent only when it matches `sessionID` (nil for other scopes or sessions).
  func activeSessionVisualConsent(sessionID: UUID?) -> VisualConsentRecord? {
    guard let sessionID, let record = activeVisualConsent,
      case .session(let activeID, _, _, _, _, _) = record.scope,
      activeID == sessionID
    else { return nil }
    return record
  }

  /// Permanently expires `.session` consent for `sessionID` (or any session when nil) with the
  /// supplied reason. Agent 3 must also clear `activeSessionID`, bump `consentGeneration`,
  /// invalidate any authorized-frame snapshot, dismiss pending preview, and reset the prompt
  /// tracker in `VisualSessionConsent.swift`'s tracker; see `docs/v005-consent.md`.
  @discardableResult
  func expireVisualSession(
    _ sessionID: UUID? = nil,
    reason: VisualConsentExpirationReason = .sessionEnded
  ) -> Bool {
    let expired = consentStore.revokeSession(sessionID, reason: reason)
    if expired {
      dismissPendingPreview()
    }
    return expired
  }

  /// Explicitly grants scoped session image sharing for `approvedApps` (and/or the currently
  /// selected display when `approveCurrentDisplay` is true) to the active session.
  /// Never grants implicitly; excluded/invalid apps are rejected by the store.
  /// The controller-level integration must also clear pending consent state, record the
  /// prompt decision, update `consentSummary`, and bump consent generation (see docs).
  @discardableResult
  func grantSessionVisualConsent(
    sessionID: UUID,
    selection: ModelSelection? = nil,
    approvedApps: [VisualApprovedApp],
    approveCurrentDisplay: Bool = false,
    now: Date = Date()
  ) -> VisualSessionGrantResult {
    guard let resolved = selection ?? pendingConsentSelection ?? currentSelection() else {
      return .rejected(.consentRequired("Select a verified vision-capable AI model first."))
    }
    var displayScopes: Set<String> = []
    if approveCurrentDisplay, case .display(let id, _, _, _) = policy.target {
      displayScopes = ["display:\(id)"]
    }
    return consentStore.grantForSession(
      sessionID: sessionID,
      selection: resolved,
      policy: policy,
      approvedApps: approvedApps,
      approvedDisplayScopeKeys: displayScopes,
      now: now
    )
  }

  /// Explicitly expands an existing front-window `.session` grant with new user-approved,
  /// non-excluded apps; never creates a session or widens selection/mode/target scope.
  @discardableResult
  func approveAppsForVisualSession(
    sessionID: UUID,
    selection: ModelSelection? = nil,
    additionalApps: [VisualApprovedApp],
    now: Date = Date()
  ) -> VisualSessionGrantResult {
    guard let resolved = selection ?? pendingConsentSelection ?? currentSelection() else {
      return .rejected(.consentRequired("Select a verified vision-capable AI model first."))
    }
    return consentStore.approveAppsInSession(
      sessionID: sessionID,
      selection: resolved,
      policy: policy,
      additionalApps: additionalApps,
      now: now
    )
  }

  /// Removes a single approved app from the active `.session`; expires the whole session if
  /// no approved apps (and no approved display scope) remain.
  @discardableResult
  func revokeApprovedSessionApp(
    appName: String,
    bundleID: String? = nil,
    sessionID: UUID? = nil
  ) -> Bool {
    let removed = consentStore.revokeAppFromSession(
      appName: appName,
      bundleID: bundleID,
      sessionID: sessionID
    )
    if removed && activeVisualConsent == nil {
      dismissPendingPreview()
    }
    return removed
  }

  /// Builds a deduplicated, exclusion-filtered list of candidate apps for explicit session approval.
  func candidateSessionApps(
    fallbackAppName: String? = nil,
    allowedApps: Set<String> = []
  ) -> [VisualApprovedApp] {
    var candidates: [VisualApprovedApp] = []
    if let frame = pendingPreviewFrame, !frame.targetScopeKey.hasPrefix("display:") {
      candidates.append(
        VisualApprovedApp(appName: frame.targetAppName, bundleID: frame.targetBundleID)
      )
    }
    if let fallbackAppName, !fallbackAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let matchedBundle = availableApps.first {
        $0.appName.caseInsensitiveCompare(fallbackAppName) == .orderedSame
      }?.bundleID
      candidates.append(VisualApprovedApp(appName: fallbackAppName, bundleID: matchedBundle))
    }
    let normalizedAllowed = Set(
      allowedApps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    )
    if !normalizedAllowed.isEmpty {
      for app in availableApps where normalizedAllowed.contains(app.appName.lowercased()) {
        candidates.append(VisualApprovedApp(appName: app.appName, bundleID: app.bundleID))
      }
      for name in allowedApps.sorted() {
        candidates.append(VisualApprovedApp(appName: name, bundleID: nil))
      }
    }
    var result: [VisualApprovedApp] = []
    var seenNames = Set<String>()
    for entry in candidates {
      guard !entry.normalizedAppName.isEmpty,
        !entry.isExcluded(by: policy.exclusions),
        seenNames.insert(entry.normalizedAppName).inserted
      else { continue }
      result.append(entry)
    }
    return result
  }

  /// Convenience gate wrapper forwarding `activeSessionID` for session-scoped upload authorization.
  func authorizeVisualFrame(
    frame: CapturedFrame,
    selection: ModelSelection,
    activeTaskID: UUID?,
    activeSessionID: UUID?,
    allowedTargetApps: Set<String>,
    now: Date = Date()
  ) -> Result<AuthorizedVisualFrame, VisualUploadDenial> {
    VisualUploadGate.authorize(
      frame: frame,
      policy: policy,
      selection: selection,
      consentStore: consentStore,
      activeTaskID: activeTaskID,
      allowedTargetApps: allowedTargetApps,
      activeSessionID: activeSessionID,
      now: now
    )
  }
}
