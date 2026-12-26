# v0.0.5 Scoped Session Visual Consent & Wiring Contract

Date: 2026-12-26

Scope of Agent 5 deliverables:

- `Sources/OpenfallCore/VisualConsent.swift` — core consent scopes, session target binding, store expiration/revocation, upload gate, entitlement token, multimodal request builders.
- `Sources/OpenfallCore/VisualSessionConsent.swift` — prompt deduplication tracker, privacy copy, visible sharing descriptor.
- `Sources/Openfall/ScreenCaptureController.swift` — controller lifecycle, task/session boundaries, planning/gate/upload enforcement, prompt tracker, and instant revocation.
- `Sources/Openfall/ScreenCaptureController+SessionConsent.swift` — app-side extension API (`@MainActor extension ScreenCaptureController`), kept access-control safe in its own file.
- `Sources/Openfall/ScreenCaptureViews.swift` — settings consent/session approval controls, visible sharing indicator, consent sheet, local replay disclosure.
- `Sources/Openfall/HomeWindow.swift` / `Sources/Openfall/SettingsPages.swift` — visible sharing pill and explicit session approval/revoke wiring.
- `Tests/OpenfallCoreTests/VisualConsentSessionTests.swift` — dedicated offline tests (registered in `Tests/OpenfallCoreTests/main.swift`).

Sections 4–5 controller/view wiring plus the final app-level session lifecycle and provider-selection integration (section 7) are applied: `AgentLoop`/`AgentController` own a real bounded interactive session UUID, `AppModel`/`ProviderController` expire consent on selection changes, and `QuickBar` wires visible sharing state plus all stop/close/terminal session-end paths. Controller-side enforcement also continues to fail closed if any UI callback is missed.

---

## 1. Product/privacy contract

### What session sharing permits

`VisualConsentScope.session` authorizes sending **sampled still frames** (JPEG/PNG/WebP, never video/audio) from only the explicitly user-approved, non-excluded apps in `VisualSessionTargetBinding`, during one active session (`sessionID`), to one exact account/provider/model, in the authorized observation mode and capture target selection.

- Front task window (`policy.target == .frontTaskWindow`): user may approve multiple apps; switching between those approved apps does not re-prompt. Any unapproved, excluded, or sensitive app is blocked.
- Fixed window/application target: pinned to that exact `scopeKey`; only the target app is accepted into the binding. Approving other apps cannot widen the target and is rejected/ignored as appropriate.
- Display target (`policy.target == .display(id)`): requires explicit matching `approvedDisplayScopeKeys == ["display:<id>"]`; apps cannot substitute for display approval. Display scope keys are normalized to match `policyTargetScopeKey` only.
- Bundle IDs are pinned when known (`VisualApprovedApp` normalizes case/whitespace). An unpinned candidate cannot weaken an existing pinned app name; adding a pinned bundle replaces an older unpinned entry for the same app name.
- `VisualApprovedApp` and `VisualSessionTargetBinding` normalize/filter during `Codable` decode (tampered extra display keys, whitespace/case, or missing normalized fields cannot widen scope).

### What is always blocked or unchanged

- Accessibility mode: grants rejected (`.accessibilityMode`); gate returns `.accessibilityMode`; existing consent expires immediately.
- Unverified custom/text-only models: `.visionCapabilityUnverified` / `.visionModelUnavailable`.
- Sensitive context (`frame.isSensitiveContext`, secure input, secure field): blocked before any consumption; session consent is not used to bypass.
- Exclusions: `CaptureExclusions` always blocks Windwake/Openfall, terminals, password managers, Keychain Access, System Settings, Script Editor, Automator, and user-excluded bundles/apps/windows. Excluded apps cannot be granted into a session (reported in `rejectedExcludedApps`); adding exclusions prunes session approvals and expires the grant if none remain.
- Target validation: `VisualUploadGate.authorize` rejects frames whose `targetScopeKey` does not match the selected capture target (`frontTaskWindow` requires non-display window frames; `.window`, `.application`, and `.display` require exact `policy.target.scopeKey`; display IDs must match). `VisualConsentPromptTracker.evaluate` applies the same target/sensitive/exclusion/allowed-app checks before prompting and never prompts for blocked targets.
- Media: video/audio MIME is always `.videoUploadForbidden`; only JPEG/PNG/WebP stills pass; size/dimension/freshness/task checks remain.
- `AuthorizedVisualFrame` remains an internal-init capability token (`init(frame:selection:authorizedAt:)` is internal; no public init). Only `VisualUploadGate.authorize` can mint it; `VisualRequestBuilder` re-verifies account/provider/model/trusted endpoint before sending.
- One-shot and task semantics are preserved:
  - `.once` binds exact frame ID, task ID (including nil taskless), account, provider, model, target scope, and SHA-256 of bytes; accepted once atomically via `consumeOnceIfMatched`, then `.onceConsumed`. Failed checks do not consume it.
  - `.task` authorizes repeated frames for that task/account/provider/model/target scope; revoked at task boundary (`revokeTask`, `revokeTaskScopedConsent`) without clearing session/provider grants.
  - `.provider` explicit opt-in authorizes across tasks within its account/provider/model, still subject to sensitive/exclusion/target/gate checks.
- `Live` never implies upload permission:
  - Entering/switching to Live mode, enabling local replay, starting a stream, or having a changed frame never grants consent.
  - Session consent is bound to `authorizedMode`; a Screenshot grant cannot authorize `.liveSample` frames and a Live grant cannot authorize `.still` frames (Adaptive accepts both). The gate rejects mismatched source/mode; mode changes expire session/task/once consent.
  - `VisualConsentPromptTracker` prompts explicitly (or suppresses re-prompts after decline); its Live copy says frames are NOT uploaded automatically and declining keeps Live local-only. Even the first Live prompt records `liveAutoPromptedKeys` so automatic prompts cannot loop; explicit user action can re-open one prompt.
  - Descriptor/UI copy shows `Upload off` and “Live mode never uploads frames automatically.”
- Local replay vs sampled frames copy (shown in settings, consent sheet, replay sheet/status):
  - **Local replay video (MP4)**: off by default, no audio, written strictly on this Mac under private paths, **never uploaded to any AI provider**.
  - **Sampled still frames**: individual in-memory JPEG/PNG/WebP images selected on change or still preview; only these can be sent to the selected vision model, and only after explicit user approval in the covered scope.

### Expiration and revocation matrix

| Event | Implementation | Result |
| --- | --- | --- |
| User revoke all / Stop & Revoke | `revokeAllConsent()` / `instantRevokeAllSharing()` / `VisualConsentStore.revokeAll(reason:)` | Clears active record (`.once`, `.task`, `.session`, `.provider`), bumps controller consent/state generations, clears pending preview, stops capture; reason `.revokedByUser`. |
| Session ends | `revokeSession(id)` / `endVisualSession(id:)` / extension `expireVisualSession(id, reason: .sessionEnded)` | Clears matching `.session`; reason `.sessionEnded`; provider opt-in preserved. |
| Task ends | `revokeTask(taskID)`, `revokeTaskScopedConsent()`, tracker `resetForTaskEnd(taskID)` | Clears task/once only; preserves `.session` and `.provider`. |
| User removes approved app | `revokeAppFromSession(appName:bundleID:sessionID:)` | Removes one entry; if no apps and no display scope remain, clears session with `.lastApprovedAppRemoved`. Fixed targets contain only the pinned app so removal expires. |
| Account disconnected | `revokeAccount(account)` (existing `revokeConsent(for:)`) | Clears all consent bound to that account; reason `.accountDisconnected`. |
| Provider/account/model selection changes | `expireIfSelectionChanged(to:selection, includeProvider:)` default `includeProvider: true`; extension `handleProviderSelectionChange(to:)`; tracker `evaluate` also expires on selection change | Clears active consent permanently so switching back cannot resurrect it; reasons `.providerChanged` / `.accountChanged` / `.modelChanged` / `.selectionCleared`. |
| Mode changes (incl. escalation to Live) | `expireForModeChange()` / extension `handleObservationModeChange()` / `handleCapturePolicyChange(from:to:)`; `expireIfPolicyChanged` for session mode mismatch | Clears `.once`, `.task`, `.session` with `.modeChanged`; explicit `.provider` opt-in persists across mode (still fully gated; expires on account/provider/model changes or revoke/accessibility). |
| Target selection changes | `expireForTargetChange()` / extension `handleCaptureTargetChange()` / `handleCapturePolicyChange(from:to:)`; `expireIfPolicyChanged` for session target mismatch | Clears `.once`, `.task`, `.session` with `.targetChanged`; `.provider` opt-in persists but remains target-validated by the gate. |
| Exclusions change | `expireIfPolicyChanged(to:)` (extension `handleCapturePolicyChange(to:)`) | Prunes excluded apps from session binding; expires if none remain (`.lastApprovedAppRemoved`). |
| Accessibility mode | `expireIfPolicyChanged(to:)` / `revokeAll(reason: .accessibilityMode)` | Clears all scopes including provider; `.accessibilityMode`. |
| One-shot consumed | `consumeOnceIfMatched` during `VisualUploadGate.authorize` | Clears `.once`; reason `.onceConsumed`; second use fails. |

Expiration reasons are exposed via `VisualConsentStore.lastExpirationReason()` and delivered to `addObserver` callbacks; `VisualSharingDescriptor` displays the truthful message while off.

---

## 2. Public/core API added for v0.0.5 consent

### Scope and record (`OpenfallCore`)

```swift
public enum VisualConsentScope: Equatable, Codable, Sendable {
  case none
  case once(frameID: UUID, taskID: UUID?, account: ProviderAccountRef, provider: Provider,
            modelID: String, targetScopeKey: String, imageSHA256: String)
  case task(taskID: UUID, account: ProviderAccountRef, provider: Provider,
            modelID: String, targetScopeKey: String)
  case session(sessionID: UUID, account: ProviderAccountRef, provider: Provider,
               modelID: String, targetBinding: VisualSessionTargetBinding,
               authorizedMode: ObservationMode)
  case provider(account: ProviderAccountRef, provider: Provider, modelID: String)
}

public struct VisualApprovedApp: Equatable, Hashable, Codable, Sendable {
  public let appName: String
  public let normalizedAppName: String
  public let bundleID: String?
  public init(appName: String, bundleID: String? = nil)
  public func matches(appName: String, bundleID: String?) -> Bool
  public func isExcluded(by exclusions: CaptureExclusions) -> Bool
}

public struct VisualSessionTargetBinding: Equatable, Codable, Sendable {
  public let policyTargetScopeKey: String
  public let approvedApps: Set<VisualApprovedApp>
  public let approvedDisplayScopeKeys: Set<String>
  public init(policyTargetScopeKey: String, approvedApps: Set<VisualApprovedApp>,
              approvedDisplayScopeKeys: Set<String> = [])
  public var allowsFrontTaskWindowSwitching: Bool
  public var sortedAppNames: [String]      // case-insensitive unique sorted names
  public var isEmpty: Bool
  public func allowsDisplayScope(_ scopeKey: String) -> Bool
  public func matches(appName: String, bundleID: String?, targetScopeKey: String) -> Bool
}

public struct VisualConsentRecord: Equatable, Codable, Sendable {
  public static let currentDisclosureVersion = 2
  public var isActive: Bool
  public var scopeKind: VisualConsentScopeKind
  public var isSessionScoped: Bool
  public var sessionID: UUID?
  public var authorizedMode: ObservationMode?
  public var sessionTargetBinding: VisualSessionTargetBinding?
  public var approvedDisplayScopeKeys: Set<String>
  public var approvedApps: [VisualApprovedApp]
  public var approvedAppNames: [String]
  public var account: ProviderAccountRef?
  public var provider: Provider?
  public var modelID: String?
  public var destinationLabel: String?
  public var summary: String
}

public enum VisualSessionGrantResult: Equatable, Sendable {
  case granted(record: VisualConsentRecord, acceptedApps: [VisualApprovedApp],
               rejectedExcludedApps: [VisualApprovedApp])
  case rejected(VisualUploadDenial)
}
```

### Store methods (`VisualConsentStore`)

Existing methods remain (`grantOnce`, `grantForTask`, `grantForProvider`, `revokeTask`, `revokeNonProviderConsent`, `revokeAccount`, `revokeAll`, `matchesOnce`, `matchesTaskOrProvider`, `matchesForPlanning`, `matchesForSessionPlanning`, observer registration, `revision()`, `lastExpirationReason()`), with these v0.0.5 additions/updates:

- `grantForSession(sessionID:selection:policy:approvedApps:approvedDisplayScopeKeys:now:) -> VisualSessionGrantResult`
  - Validates screen-capable mode, verified vision model, requested apps nonexcluded, display approval explicit, fixed target pinned app present; stores normalized session binding/mode.
- `approveAppsInSession(sessionID:selection:policy:additionalApps:now:) -> VisualSessionGrantResult`
  - Only expands an existing matching **front-window** session; never creates consent, never widens account/provider/model/mode/target, never weakens pins.
- `revokeAppFromSession(appName:bundleID:sessionID:) -> Bool`
- `revokeSession(_ sessionID: UUID? = nil, reason: VisualConsentExpirationReason = .sessionEnded) -> Bool` (nil revokes current session or once/task; provider preserved; non-nil only matching session/once/task rules)
- `expireIfSelectionChanged(to selection: ModelSelection?, includeProvider: Bool = true) -> Bool`
- `expireIfPolicyChanged(to policy: CapturePolicy) -> Bool`
- `expireForModeChange() -> Bool` (once/task/session; preserves provider)
- `expireForTargetChange() -> Bool` (once/task/session; preserves provider)
- `matchesSession(sessionID:selection:policy:appName:bundleID:targetScopeKey:source:) -> Bool`
  - Checks session ID, account/provider/model, authorized mode == policy mode, policy target scope key, source compatibility for the authorized mode, exclusions, and approved app/display binding. Legacy `matchesForPlanning` intentionally returns false for `.session` (fail closed).
- `VisualUploadGate.authorize(frame:policy:selection:consentStore:activeTaskID:allowedTargetApps:activeSessionID:now:)`
  - New `activeSessionID` parameter defaults `nil` for legacy callers. Session consent fails closed (and expires with `.sessionEnded`) if `activeSessionID` is nil/mismatched. Mismatches in provider/account/model/mode/target expire the session record. `.once`/`.task`/`.provider` checks and atomic once consumption preserved.

### Prompt tracker (`VisualConsentPromptTracker` in `OpenfallCore`)

- State: single pending request (`pendingRequestID`), declined scope keys, Live auto-prompted keys.
- `evaluate(selection:policy:consentStore:sessionID:taskID:appName:bundleID:windowID:frameScopeKey:source:isSensitiveContext:targetApproved:allowedTargetApps:candidateSessionApps:pendingFrame:isExplicitUserAction:) -> VisualConsentPreparationDecision`
  - Returns `.alreadyAuthorized`, `.alreadyPending(requestID:)`, `.promptRequired(requestID:prompt:suggestedApps:isLiveMode:)`, `.declined(reason:)`, or `.blocked(VisualUploadDenial)`.
  - Deduplication key covers owner (session/task/global), account, provider, model, mode, and target (front-window app+bundle or fixed target scope). Window title/ID changes for the same approved front-window app do not re-prompt; only one prompt may be pending at a time.
  - Expires stale selection/policy consent before planning. Declining suppresses automatic re-prompts for that scope; explicit user action may prompt again. Live captures are never implicitly authorized; the prompt explicitly asks before sending sampled frames and warns Live stays local unless approved.
- `resolve(requestID:approved:) -> Bool`, `cancelPending() -> UUID?`, `resetForTaskEnd(_:)`, `resetAll() -> UUID?`.

### Descriptor/copy (`OpenfallCore`)

- `VisualSharingDescriptor.make(consent:status:policy:hasPendingPrompt:lastExpiration:)` exposes `isSharingEnabled`, `showsIndicator`, `scopeKind`, `symbol`, `shortLabel`, `label`, `destinationLabel`, `approvedAppsLabel`, `detail`, `expirationSummary`, `canRevokeImmediately`, `canStopCapture`, and combined `accessibilityLabel`. Indicators never rely on color alone (distinct SF Symbol + text + VoiceOver label); session labels name approved apps and destination; recording labels clearly distinguish local MP4 from remote sharing; paused sensitive state is explicit.
- `VisualPrivacyCopy`: `localReplayVsSampledFramesTitle/Body`, `localReplayDetail`, `sampledFramesDetail`, `liveModeNoImplicitUploadNote`, `alwaysBlockedExplanation`, `expirationRulesSummary`, `providerScopeWarning`, and `sessionScopeExplanation(...)`.

---

## 3. App-side extension API already implemented (do not duplicate in controller)

`Sources/Openfall/ScreenCaptureController+SessionConsent.swift` is a separate-file `@MainActor extension ScreenCaptureController` that compiles against current internal controller members. It provides:

- `activeVisualConsent: VisualConsentRecord?`
- `hasActiveVisualConsent: Bool`
- `activeSessionVisualConsent(sessionID:) -> VisualConsentRecord?`
- `shouldShowSharingIndicator: Bool`
- `visualSharingDescriptor: VisualSharingDescriptor`
- `instantRevokeAllSharing(reason:)` — calls `revokeAllConsent()` and stops active capture/recording via `emergencyStop(reason:)`.
- `handleProviderSelectionChange(to:) -> Bool` — expires all scopes (including provider) on selection change and dismisses pending preview.
- `handleCapturePolicyChange(to:) -> Bool` — calls `expireIfPolicyChanged`.
- `handleCapturePolicyChange(from:to:) -> Bool` — exact full transition hook: evaluate new policy first (Accessibility -> `.accessibilityMode`), then expire once/task scopes on mode/target changes if new policy uses screen capture; preserves explicit `.provider` opt-in across mode/target; prunes session apps on exclusion changes.
- `handleObservationModeChange() -> Bool`
- `handleCaptureTargetChange() -> Bool`
- `expireVisualSession(_:reason:) -> Bool`
- `grantSessionVisualConsent(sessionID:selection:approvedApps:approveCurrentDisplay:now:) -> VisualSessionGrantResult`
  - Uses `selection ?? pendingConsentSelection ?? currentSelection()`, passes display approval only when `approveCurrentDisplay` and current target is `.display(id)`. Does **not** clear private pending state (impossible across extension boundary); controller wrapper below is required for UI/sheet flows.
- `approveAppsForVisualSession(sessionID:selection:additionalApps:now:) -> VisualSessionGrantResult`
- `revokeApprovedSessionApp(appName:bundleID:sessionID:) -> Bool` (dismisses pending preview if session consent fully expired)
- `candidateSessionApps(fallbackAppName:allowedApps:) -> [VisualApprovedApp]` — deduped eligible apps from pending frame/available apps/allowed names, filtering exclusions.
- `authorizeVisualFrame(frame:selection:activeTaskID:activeSessionID:allowedTargetApps:now:)` — convenience wrapper forwarding `activeSessionID` to `VisualUploadGate.authorize`.

Access-control rule: the extension can only read `consentStore`, `policy`, `status`, `consentSummary`, `pendingPreviewFrame`, `pendingConsentSelection`, `pendingConsentTaskID`, `pendingConsentRequestID`, `showsConsentSheet`, `availableApps`, `currentSelection`, and call `dismissPendingPreview()`, `revokeAllConsent()`, `emergencyStop`, `captureSinglePreview()`. It cannot touch private `clearPendingConsent`, `consentGeneration`, `stateGeneration`, `activeTaskID`, `activeSessionID`, pending-state setters, tracker mutation, or `lastAuthorized*`. Session grant/revoke lifecycle methods that must mutate those live in `ScreenCaptureController.swift` (see section 4). Keep all listed members at least internal (not `private`).

---

## 4. Applied `ScreenCaptureController.swift` wiring (contract preserved)

Implemented in `Sources/Openfall/ScreenCaptureController.swift` against the existing private fields/helpers. All invariants below remain required and are covered by regression/static tests.

### 4.1 Add stored state

```swift
@ObservationIgnored private(set) var activeSessionID: UUID?
@ObservationIgnored let visualConsentPromptTracker = VisualConsentPromptTracker()
@ObservationIgnored private var lastAuthorizedConsumedOnce = false
@ObservationIgnored private var lastAuthorizedOnceFrameID: UUID?
```

`activeSessionID` must represent the real app/agent session ID (the same session lifetime used by `AgentSession`/`AgentController`, not a task ID). Never auto-create or auto-grant consent when it is set.

### 4.2 Session lifecycle methods

```swift
func beginVisualSession(id: UUID) {
  activeSessionID = id
  visualConsentPromptTracker.resetAll()
  // Do NOT grant or retain implicit upload permission. Existing session consent from a
  // prior session must already have been expired in endVisualSession(id:).
}

func endVisualSession(id: UUID) {
  if activeSessionID == id { activeSessionID = nil }
  visualConsentPromptTracker.resetAll()
  if expireVisualSession(id, reason: .sessionEnded) {
    // expireVisualSession already revoked store + dismissed pending preview.
  } else {
    clearPendingConsent(notifyDismissed: true)
  }
  consentGeneration &+= 1
  stateGeneration &+= 1
  lastAuthorizedConsentGeneration = nil
  lastAuthorizedStateGeneration = nil
  lastAuthorizedCapturedAt = nil
  lastAuthorizedConsumedOnce = false
  lastAuthorizedOnceFrameID = nil
  resetLiveStreamState()
  scheduleLiveSessionStop(reason: "Session ended.", abortedForSensitivity: false)
  refreshConsentSummary()
  refreshStatus()
}
```

Call `beginVisualSession(id:)` when a session starts (before the first task) and `endVisualSession(id:)` on every session end/cancel/quit/reset path (in addition to stopping the active task). Calling `revokeSession` expires only that session grant; an explicit `.provider` opt-in remains until account/provider/model change/revoke/accessibility.

### 4.3 Session grant/decline methods in controller (need private-state access)

```swift
@discardableResult
func grantConsentForActiveSession(
  approvedApps: [VisualApprovedApp],
  sessionID: UUID? = nil,
  approveCurrentDisplay: Bool = false
) -> Bool {
  guard let sessionID = sessionID ?? activeSessionID else {
    lastError = "No active session for session-scoped visual sharing."
    return false
  }
  guard let selection = pendingConsentSelection ?? currentSelection() else {
    lastError = "Select a verified vision-capable model before approving session visual sharing."
    return false
  }
  if let frame = pendingPreviewFrame,
    !isFrameEligibleForConsent(frame: frame, selection: selection, expectedTaskID: pendingConsentTaskID)
  {
    lastError = "This preview is no longer eligible for session approval. Capture a fresh preview."
    clearPendingConsent(notifyDismissed: false)
    return false
  }
  let result = grantSessionVisualConsent(
    sessionID: sessionID,
    selection: selection,
    approvedApps: approvedApps,
    approveCurrentDisplay: approveCurrentDisplay
  )
  switch result {
  case .granted:
    let resolvedID = pendingConsentRequestID
    pendingConsentReason = nil
    pendingConsentRequestID = nil
    showsConsentSheet = false
    if let resolvedID {
      _ = visualConsentPromptTracker.resolve(requestID: resolvedID, approved: true)
    }
    refreshConsentSummary()
    return true
  case .rejected(let denial):
    lastError = denial.localizedDescription
    refreshConsentSummary()
    return false
  }
}
```

- The sheet/UI callback must pass `approveCurrentDisplay: isDisplayTarget` (or determine from `policy.target`). For front-target grants, pass the checked `approvedApps` from `VisualConsentSheet`/`CaptureSettingsSection`.
- `grantConsentOnceForPendingFrame()` and `grantConsentForCurrentTask()` must also resolve the tracker request when they succeed:

```swift
if let requestID = pendingConsentRequestID {
  _ = visualConsentPromptTracker.resolve(requestID: requestID, approved: true)
}
```

- `dismissPendingPreview()`, `clearPendingConsent` paths that represent user decline/cancel, `visualConsentDeclined(taskID:)`, `revokeAllConsent()`, `revokeConsent(for:)`, policy/selection expiry, and `endVisualSession` must resolve/cancel any tracker request (`resolve(requestID: id, approved: false)` or `tracker.resetAll()` / `tracker.cancelPending()`). Ensure a declined request is not shown again automatically.
- Optional helper if UI wants controller to remove a session app directly:

```swift
@discardableResult
func revokeSessionApp(_ app: VisualApprovedApp, sessionID: UUID? = nil) -> Bool {
  let removed = revokeApprovedSessionApp(
    appName: app.appName, bundleID: app.bundleID, sessionID: sessionID ?? activeSessionID
  )
  if removed {
    consentGeneration &+= 1
    lastAuthorizedConsentGeneration = nil
    lastAuthorizedStateGeneration = nil
    lastAuthorizedCapturedAt = nil
    refreshConsentSummary()
  }
  return removed
}
```

### 4.4 Policy `didSet` wiring

The applied `didSet` captures `previous`, expires on mode switches, prunes session apps on exclusion changes, and does not call `revokeNonProviderConsent()` on target change:

1. At the start of `didSet` after `persistPolicy()` capture `let previous = oldValue`.
2. On any `policy.mode` change, reset tracker pending/auto state and expire task/session consent; on target change expire task/session consent; on exclusion change prune session approved apps. Use the extension transition hook once:

```swift
let expired = handleCapturePolicyChange(from: previous, to: policy)
if expired || previous.mode != policy.mode || previous.target != policy.target
  || previous.exclusions != policy.exclusions
{
  consentGeneration &+= 1
  lastAuthorizedConsentGeneration = nil
  lastAuthorizedStateGeneration = nil
  lastAuthorizedCapturedAt = nil
  lastAuthorizedConsumedOnce = false
  lastAuthorizedOnceFrameID = nil
  if previous.mode != policy.mode { visualConsentPromptTracker.resetAll() }
}
```

3. Remove the old `consentStore.revokeNonProviderConsent()` call in the target-change branch; `handleCapturePolicyChange(from:to:)` expires session/task/once with `.targetChanged` while preserving `.provider`. In the Accessibility branch call `handleCapturePolicyChange(to: policy)` / `consentStore.revokeAll(reason: .accessibilityMode)` instead of default-reason `revokeAll()`; do not later overwrite `.accessibilityMode` with another reason. Ensure `clearPendingConsent(notifyDismissed: true)` and `resetLiveStreamState()` still run, and Live escalation never calls any grant API.
4. Existing pending-preview source clearing (`.liveSample` when leaving stream modes, `.still` when entering Live) and restart/stop scheduling remain unchanged. Exclusion-change branch must also stop/clear active capture when the active target becomes excluded (existing behavior) and keep session consent pruned (via hook).

### 4.5 Selection/account changes

When the selected provider/account/model changes (provider switch, model selection, ChatGPT profile/account switch, or account disconnect) call:

```swift
if handleProviderSelectionChange(to: currentSelection()) {
  consentGeneration &+= 1
  lastAuthorizedConsentGeneration = nil
  lastAuthorizedStateGeneration = nil
  lastAuthorizedCapturedAt = nil
  lastAuthorizedConsumedOnce = false
  lastAuthorizedOnceFrameID = nil
  visualConsentPromptTracker.resetAll()
}
```

- `handleProviderSelectionChange` expires `.once`, `.task`, `.session`, and `.provider` on provider/account/model change (default `includeProvider: true`), and dismisses pending preview.
- Also optionally defensively call `handleProviderSelectionChange(to: selection ?? currentSelection())` and `handleCapturePolicyChange(to: policy)` at the start of `prepareVisualContext`/before `VisualUploadGate.authorize`; no consent may authorize a stale selection/mode even if a UI callback missed the notification.
- Existing `revokeConsent(for account:)` should additionally reset `visualConsentPromptTracker.resetAll()`, bump `consentGeneration`/`lastAuthorized*`, and clear pending preview whenever the pending selection or active consent belongs to that account (existing `consentStore.revokeAccount` already clears `.session` with `.accountDisconnected`).
- `revokeAllConsent()` should clear tracker via `visualConsentPromptTracker.resetAll()` and reset `lastAuthorizedConsumedOnce`/`lastAuthorizedOnceFrameID` in addition to `consentStore.revokeAll()`. `instantRevokeAllSharing()` remains the Stop & Revoke path (revoke all + stop capture).

### 4.6 Task boundaries must preserve session consent

The applied task/session boundaries preserve `.session`/`.provider` (no `revokeNonProviderConsent()` in `beginTask`, `emergencyStop`, `stopCapture(taskID:)`, or target rebind):

- `beginTask`: replace `consentStore.revokeNonProviderConsent()` with `revokeTaskScopedConsent()` (clears old `.once`/`.task`), reset `visualConsentPromptTracker.resetForTaskEnd(previousTaskID)` if known (or preserve session-scoped declined keys; `resetAll` only when session changed), clear pending preview as existing, bump `consentGeneration`/lastAuthorized fields as existing, set new task/target. **Preserve active `.session` and `.provider`.**
- `stopCapture(taskID:reason:)` / `endTask(taskID:reason:)`: call `consentStore.revokeTask(taskID)`, revoke task-scoped `.once` if needed (`revokeTaskScopedConsent()` when finishing current task), `visualConsentPromptTracker.resetForTaskEnd(taskID)`, bump generations/clear pending as existing. **Do not clear `.session` or `.provider` on task end.** In-flight uploads must fail via generation/consent check.
- `emergencyStop`: still stops live session/recording and clears task state; revoke only task/once (`revokeTask(finishedTaskID)`, `revokeTaskScopedConsent()`), reset tracker for that task, bump generations, clear pending preview, and preserve `.session` + `.provider` so session sharing can continue across tasks until `endVisualSession`/Revoke/Stop & Revoke. The explicit `revokeAllConsent()`/`instantRevokeAllSharing()` paths clear everything.
- `prepareVisualContext` target rebind (`targetChange == .reboundRequired || liveSessionMismatch`) and excluded/unauthorized target branches: clear pending preview/buffered frames/stop stream as existing, expire `.once`/`.task` via `revokeTaskScopedConsent()` for target change, but do **not** call `revokeNonProviderConsent()` because that kills `.session` while the user switches among approved front-window apps. Gate validation and prompt tracker will reject an unapproved target without destroying an active session grant; if the current fixed target selection itself changed policy-level, the policy hook expires the session.
- Mode change: session/task/once expire via policy hook; provider opt-in preserved by design (still gated); see expiration matrix.

### 4.7 `prepareVisualContext` consent integration

1. **Planning check** — replace `matchesForPlanning(...)` with session-aware planning:

```swift
let expectedSource: CaptureFrameSource? = {
  switch policySnapshot.mode {
  case .live: .liveSample
  case .screenshot: .still
  case .adaptive, .accessibility: nil
  }
}()
let hasConsent = consentStore.matchesForSessionPlanning(
  selection: selection,
  taskID: taskID,
  sessionID: activeSessionID,
  policy: policySnapshot,
  appName: currentTarget.appName,
  bundleID: currentTarget.bundleID,
  targetScopeKey: planningScopeKey,
  source: expectedSource,
  pendingFrame: pendingPreviewFrame
)
```

`matchesForSessionPlanning` supports `.once`, `.task`, `.session`, and `.provider` while enforcing session app/target/source checks; legacy `matchesForPlanning` intentionally ignores `.session`.

2. **Approved pending preview** — include session match so a preview approved under session scope attaches directly:

```swift
let matchesSessionPending = consentStore.matchesSession(
  sessionID: activeSessionID,
  selection: selection,
  policy: policySnapshot,
  appName: pending.targetAppName,
  bundleID: pending.targetBundleID,
  targetScopeKey: pending.targetScopeKey,
  source: pending.source
)
// approvedPendingFrame condition:
pendingPreviewGeneration == gen && (
  consentStore.matchesOnce(frame: pending, selection: selection, taskID: taskID)
    || consentStore.matchesTaskOrProvider(selection: selection, taskID: taskID,
          targetScopeKey: pending.targetScopeKey)
    || matchesSessionPending
) && LiveObservationRouter.isFrameEligible(...)
```

3. **VisualUploadGate call** — pass session ID:

```swift
let verdict = VisualUploadGate.authorize(
  frame: frame,
  policy: policySnapshot,
  selection: selection,
  consentStore: consentStore,
  activeTaskID: taskID,
  allowedTargetApps: allowedApps,
  activeSessionID: activeSessionID
)
```

4. **Prompt dedupe/prompt tracker** — in `.captureLocalOnly` when a vision model and local frame exist, and again in `.captureAndAttach` on gate `.consentRequired`, evaluate `visualConsentPromptTracker` before opening a sheet:

```swift
let decision = visualConsentPromptTracker.evaluate(
  selection: selection,
  policy: policySnapshot,
  consentStore: consentStore,
  sessionID: activeSessionID,
  taskID: taskID,
  appName: frame.targetAppName,
  bundleID: frame.targetBundleID,
  windowID: frame.targetWindowID,
  frameScopeKey: frame.targetScopeKey,
  source: frame.source,
  isSensitiveContext: frame.isSensitiveContext || ScreenCaptureService.isSecureInputActive(),
  targetApproved: frame.targetApproved,
  allowedTargetApps: allowedApps,
  candidateSessionApps: candidateSessionApps(
    fallbackAppName: frame.targetAppName, allowedApps: allowedApps),
  pendingFrame: frame,
  isExplicitUserAction: false
)
switch decision {
case .alreadyAuthorized:
  // Proceed to gate/attach using session-aware checks; never send without gate success.
case .alreadyPending(let requestID):
  // Do not open a second sheet or mutate pending controls. If the pending sheet is already
  // visible for this request, return .noteOnly("Visual consent review is already pending; nothing was sent.")
case .promptRequired(let requestID, let prompt, _, _):
  pendingPreviewFrame = frame
  pendingConsentTaskID = taskID
  pendingConsentSelection = selection
  pendingConsentRequestID = requestID
  pendingPreviewGeneration = gen
  pendingConsentReason = prompt
  showsConsentSheet = true
  onConsentSheetRequested?()
  return .requestConsent(id: requestID, prompt: prompt)
case .declined(let reason):
  return .noteOnly(reason) // no implicit upload; continue Accessibility/local only
case .blocked(let denial):
  return .noteOnly(denial.localizedDescription)
}
```

For `.captureAndAttach`, if gate succeeds, also record whether a `.once` record was consumed for `confirmUploadStillAllowed`:

```swift
let hadOnce: Bool = {
  if case .once = consentStore.current()?.scope { return true }
  return false
}()
// authorize(...) success:
lastAuthorizedConsumedOnce = hadOnce
lastAuthorizedOnceFrameID = hadOnce ? frame.id : nil
lastAuthorizedConsentGeneration = consentGeneration
lastAuthorizedStateGeneration = stateGeneration
lastAuthorizedCapturedAt = frame.capturedAt
```

Also before setting pending fields on grant paths clear tracker request as described in 4.3. Never bypass tracker on `.captureLocalOnly`: revoked/declined scopes must not show repeated prompts; explicit Settings preview button can pass `isExplicitUserAction: true` if intentionally re-prompting after decline.

### 4.8 `confirmUploadStillAllowed` pre-upload revalidation (critical instant-revoke fix)

The applied method fails closed on nil/revoked/expired consent, rechecks selection/policy, active session/task/scope/destination, freshness/exclusions/apps, and one-shot consumption. Final consent block:

```swift
// Source/mode checks (keep existing live/screenshot guards; Adaptive accepts both):
if policy.mode == .adaptive {
  guard frame.source == .still || frame.source == .liveSample else { return false }
}

let current = consentStore.current()
if let current, current.isActive {
  switch current.scope {
  case .session:
    guard consentStore.matchesSession(
      sessionID: activeSessionID,
      selection: selection,
      policy: policy,
      appName: frame.targetAppName,
      bundleID: running.bundleID,
      targetScopeKey: frame.targetScopeKey,
      source: frame.source
    ) else { return false }
  case .task, .provider:
    guard consentStore.matchesTaskOrProvider(
      selection: selection, taskID: taskID, targetScopeKey: frame.targetScopeKey
    ) else { return false }
  case .once:
    // A fresh active .once record here is never the one just consumed by authorize().
    return false
  case .none:
    return false
  }
} else {
  // The only valid nil-consent window is the atomic one-shot consumed by this authorize().
  guard lastAuthorizedConsumedOnce,
    lastAuthorizedOnceFrameID == frame.frameID,
    consentStore.lastExpirationReason() == .onceConsumed
  else { return false }
}
```

This ensures any direct store mutation (including extension `expireVisualSession`, `revokeApprovedSessionApp`, tracker/evaluate expiry, or stray `consentStore.revokeAll`) blocks an in-flight upload even if controller `consentGeneration` was not bumped. Reset `lastAuthorizedConsumedOnce`/`lastAuthorizedOnceFrameID` on every stop/revoke/expiry/selection/policy change.

### 4.9 Optional controller wrappers for extension expiration

If UI/AgentController calls extension methods directly (`expireVisualSession`, `handleCapturePolicyChange`), the store enforcement above already blocks uploads. For clean UI/status updates also expose controller wrappers that bump generations and clear pending state, or have AppModel call `capture.instantRevokeAllSharing()` / `capture.revokeAllConsent()` for full revocation and `capture.endVisualSession(id:)` on session end. All session mutation paths must keep `consentSummary`/status refreshed (`refreshConsentSummary()`, `refreshStatus()`).

---

## 5. Applied SwiftUI / parent wiring

`ScreenCaptureViews.swift`, `HomeWindow.swift`, and `SettingsPages.swift` now wire session approval directly through the controller's `activeSessionID`/`grantConsentForActiveSession`/`revokeSessionApp` APIs (so pending state, generations, tracker resolution, and errors all update). `HomeWindow` passes `candidateVisualSessionApps` and `onGrantSession` to `VisualConsentSheet`; `SettingsPages` passes session wiring when `capture.activeSessionID != nil` and falls back to the controller's built-in session controls otherwise. Because `AppModel.swift`/`AgentController.swift`/`QuickBar.swift` are owned by another worker, their session lifecycle callbacks remain the integration hooks listed in section 7.

1. **Pass real session ID and callbacks to Settings** in `Sources/Openfall/SettingsPages.swift`:

```swift
CaptureSettingsSection(
  capture: model.capture,
  providers: model.providers,
  activeSessionID: model.activeSessionID, // expose from AgentSession/AppModel
  candidateSessionApps: model.capture.candidateSessionApps(), // or coordinator-approved list
  onGrantSession: { apps in
    model.capture.grantConsentForActiveSession(
      approvedApps: apps,
      sessionID: model.activeSessionID,
      approveCurrentDisplay: {
        if case .display = model.capture.policy.target { return true }
        return false
      }()
    )
  },
  onRevokeSessionApp: { app in
    _ = model.capture.revokeSessionApp(app, sessionID: model.activeSessionID)
  }
)
```

Settings includes an explicit inline checklist + “Allow checked apps/selected display for this session” confirmation (no silent grant-all). If callbacks are nil it falls back to the extension `grantSessionVisualConsent` with `providers.activeSelection`; parent wiring should be supplied so pending/controller generations are updated and errors surface.

2. **Pass session parameters to the consent sheet** in `Sources/Openfall/HomeWindow.swift`:

```swift
VisualConsentSheet(
  capture: model.capture,
  selection: model.capture.pendingConsentSelection ?? model.providers.activeSelection,
  sessionApprovalApps: model.capture.candidateSessionApps(
    fallbackAppName: model.capture.pendingPreviewFrame?.targetAppName,
    allowedApps: model.activeAllowedApps
  ),
  onGrantSession: { apps in
    model.capture.grantConsentForActiveSession(
      approvedApps: apps,
      approveCurrentDisplay: {
        if case .display = model.capture.policy.target { return true }
        return false
      }()
    )
  }
) { approved, requestID in
  if let requestID {
    task.resolveVisualConsent(id: requestID, approved: approved)
  }
}
```

The sheet requires `onGrantSession` to show “Allow for this session”; without it only once/task options appear. It pre-checks only the current previewed app (not every candidate), displays apps as explicit toggles plus scope explanation, supports display targets without apps, and disables session approval when the target/model cannot support it. The parent closure must return the controller grant result so `onDecision` reflects actual success/failure.

3. **Show the sharing pill whenever consent is active** in `HomeWindow.swift`:

```swift
if model.capture.shouldShowSharingIndicator {
  CaptureStatusPill(capture: model.capture)
}
```

Using `status.showsPill` alone hides a visible “Sharing session…” indicator when status is `.armed` or capture is stopped but session consent is still active. `CaptureStatusPill` includes instant “Stop & Revoke” / “Revoke” / “Stop” actions, distinct symbol+text, and VoiceOver labels; Settings shows the same descriptor and “Remove” per approved app.

4. **Expose active session ID/coordinator state** from `AppModel`/`AgentController` to `HomeWindow`, `SettingsPages`, and `ScreenCaptureController` (`beginVisualSession`/`endVisualSession`). `VisualConsentSheet` currently requires `pendingPreviewFrame != nil` via HomeWindow sheet binding; manual previews get a preview. If session approval is offered without a preview (e.g., direct Settings action), use the Settings inline controls or a sheet binding not tied to existing frame.

5. **Toolbar/status surfaces**: any other view consuming `CaptureStatusPill`/consent summary should use `capture.shouldShowSharingIndicator` / `capture.visualSharingDescriptor` instead of raw `status.showsPill` so session consent and pending review are never hidden. Local replay UI remains clearly separate (`ScreenReplayView` subtitle: stored privately on this Mac, no audio, never uploaded, separate from consented sampled frames).

---

## 6. Offline verification / access-control checks

Dedicated tests live in `Tests/OpenfallCoreTests/VisualConsentSessionTests.swift` and are registered in `Tests/OpenfallCoreTests/main.swift`:

```swift
try VisualConsentSessionTests().all()
```

Coverage includes:

- `VisualApprovedApp` normalization/pinning/exclusion, binding strictness, Codable normalization/tamper filtering.
- `grantForSession` validation (Accessibility, text-only/unverified vision, empty/excluded, fixed app/window pinning, explicit display approval, front-window multi-app binding, live/screenshot/adaptive mode binding).
- Upload gate session success across approved apps, unapproved/excluded/sensitive/video rejection, target-scope validation, source/mode strictness, wrong-session expiry, selection/provider/account/model mismatch expiry, fixed/display targets.
- Selection/model/account/provider, mode, target, exclusion and accessibility expiration; helpers preserving provider opt-in; explicit provider expiry on selection change.
- Session revocation by ID/nil, observer notifications, per-app removal/expiry, account disconnect, task/once/provider preservation across task/session boundaries (including the `revokeSession` pattern-precedence regression).
- `approveAppsInSession` never creates/widens fixed targets, rejects excluded/empty, preserves bundle pins, strengthens unpinned entries.
- One-shot/task/provider semantics (atomic consume, non-consumption on rejected frames/targets/models, repeated task frames, provider target/sensitive/exclusion gates).
- Prompt dedupe/decline/explicit retry/blocked checks/display/fixed target validation, Live prompt/no-implied-upload/suppression, selection expiry during planning, task reset.
- Regression: prompt dedupe across window-title updates/one pending sheet and switching approved vs unapproved (declined) apps without losing approvals.
- Regression: revoke/account-disconnect between planning and upload fails closed for session/task/once/provider (one-shot not consumed by rejected upload).
- Regression: switching approved apps across task IDs authorizes without re-prompting; unapproved app and removed app denied; revoking one app preserves narrower remaining approval and revoking last expires.
- Static controller/view contract: policy/task/target boundaries preserve `.session`/`.provider`, `prepareVisualContext` tracks dedupe/prompt decisions, `confirmUploadStillAllowed` fails closed on nil/revoked/direct-mutated consent, active session/task/scope/destination/freshness/one-shot checks, extension access control, HomeWindow/SettingsPages session wiring.
- Descriptor/pill/accessibility state + privacy copy (local-only replay vs sampled frames, no implicit Live upload, expiration text, approved apps).
- Codable round-trip of session records authorizing through the gate.
- Static source access-control checks: extension imports `OpenfallCore` (not `@testable`), never touches private controller field names/assignments; required controller internal members exist; `AuthorizedVisualFrame` has no public init and retains internal gate-only init.

Offline Swift note: the provided Linux toolchain at `/home/prakhar-pandey/dev/.tools/swift/usr/bin` is Swift 6.1.2 while `Package.swift` declares tools 6.2/macOS 26, so `swift build/test` cannot run directly there. Dedicated core tests can be compiled/run with `swiftc` against `Sources/OpenfallCore` plus the test file and a small main runner using the local Swift compatibility library; on macOS 26/Swift 6.2 run `swift run OpenfallChecks` and `scripts/check-capture-offline.sh`. The SwiftUI app target requires macOS/AppKit/SwiftUI and was not built in the Linux environment.

---

## 7. Status, final app integration, and verification gaps

### Applied final integration

- **Controller lifecycle/enforcement:** `activeSessionID`, `visualConsentPromptTracker`, consumed-one-shot snapshot state, `beginVisualSession(id:)`, `endVisualSession(id:)`, `grantConsentForActiveSession(...)`, `revokeSessionApp(_:sessionID:)`, and `candidateVisualSessionApps`. `beginVisualSession` is idempotent for the same session id; `endVisualSession` ignores stale ids so late async task cleanup cannot close a newer session; `grantConsentForActiveSession` requires the live active session id and rejects a stale selection. `prepareVisualContext` uses `matchesForSessionPlanning` and session-aware pending-preview matching, forwards `activeSessionID` to `VisualUploadGate.authorize`, evaluates the prompt tracker for both local-only and gate-required flows, and records one-shot consumption. `confirmUploadStillAllowed` fails closed on nil/revoked/direct-mutated consent and rechecks current selection/policy, task, target scope/app/exclusions, freshness, destination account/provider/model, active session binding, and consumed one-shot frame ID/reason. Policy `didSet`, task boundaries, target rebind, and selection/account expiration preserve narrower approvals and never wipe `.session`/`.provider` on task end or target rebuild. Accessibility mode records `.accessibilityMode`; Live mode never grants via escalation or falls back to still capture.
- **Real interactive session lifecycle:** `AgentLoop.activeSessionID` (also in `AgentSessionSnapshot.sessionID`) is distinct from per-task `activeTaskID`. `AgentLoop.beginSession(id:)` binds an explicit bounded session and calls the `VisualCaptureHook` session hooks before the first task; `endSession(id:reason:)` ignores stale ids and calls `endVisualSession(id:)`; `stop`/`clear`/natural auto-session completion end it. `AgentController.start` begins the explicit session and calls `capture.beginVisualSession(id:)` before `capture.beginTask`; Successful Quick Bar tasks keep the session until the overlay closes. Other paths including `stop`, `stopIfUsing`, Esc, `changed(.idle)`, and `willTerminateNotification` call `endActiveVisualSession(reason:)`, which pairs `capture.endVisualSession(id:)` with `loop.endSession(id:reason:)`. `AppModel` exposes `activeSessionID` and `QuickBar` wires `endVisualSession` through stop/dismiss/close/finished/stopped paths. Session starts never grant or imply upload consent, and `beginTask`/`endTask` remain task-scoped so they preserve `.session`/`.provider` across tasks.
- **Provider/account/model selection changes:** `ProviderController.onSelectionChange` fires when provider, model, or ChatGPT account selection actually changes (including async catalog resolution and account switch/removal), ignoring transient equal states. `AppModel` wires it to `AgentController.handleProviderSelectionChange`, which calls `capture.handleProviderSelectionChange(to:)` and invalidates generations/tracker/pending preview/status (`invalidateVisualConsentAfterProviderSelectionChange`). Account disconnect still calls `capture.revokeConsent(for:)` plus `AgentController.stopIfUsing`, preserving the `.accountDisconnected` reason before any session/selection cleanup. Queued QuickBar instructions run only after the old session ends, so they start a fresh session with no stale approval.
- **Visible sharing & views:** `HomeWindow` shows `CaptureStatusPill` whenever `capture.shouldShowSharingIndicator` and passes `candidateVisualSessionApps` + `onGrantSession` to `VisualConsentSheet`. `CaptureSettingsSection` resolves `activeSessionID` from the controller, calls `grantConsentForActiveSession`/`revokeSessionApp` directly when parent callbacks are absent, and shows explicit per-app session approvals with remove buttons. `SettingsPages` supplies explicit session wiring whenever a session is active. Consent sheet/session controls disable session approval without a real active session; local replay disclosure remains separate from sampled frames. `QuickBar`'s compact consent pill reads the descriptor-derived `pendingConsentSummary` (`showsSharingIndicator` semantics) and exposes the full descriptor label via help/accessibility text.
- **Tests:** dedicated core regression tests cover prompt dedupe/pending suppression/decline, revoke between planning/upload for session/task/once/provider/account, switching approved vs unapproved apps across tasks, preserving narrower approvals, session end/revoke/new-session behavior, `AgentLoop` explicit/auto session begin-end-stop-clear paths, and static controller/view/app/extension wiring including fail-closed confirm logic and no automatic grants.

### Remaining non-blocking notes

- **No permanent background session:** app sessions are explicitly bounded to the active interactive agent run and end on task finish/stop/cancel/account disconnect/quit/reset; raw `AgentLoop.start` auto-sessions end with the task, while explicit `AgentLoop.beginSession` sessions require explicit `endSession`/`stop`/`clear`.
- **macOS verification still required:** Linux typecheck/parse plus standalone offline core test binaries were run with the bundled Swift 6.1.2 toolchain. The SwiftUI/AppKit app target (`AppModel`, `QuickBar`, `AgentController`, `ProviderController`, `ScreenCaptureController` + extension/views) was syntax-parsed/static-checked but must still be built and smoke-tested on macOS 26/Swift 6.2 with ScreenCaptureKit hardware.

### Known non-blocking gaps / product notes

- **Provider opt-in persistence:** `.provider` is an explicit user choice to share across tasks/sessions for one account/provider/model; it is preserved across task/session/mode/target changes (still fully gated by exclusions/sensitivity/target/vision checks) and expires on any account/provider/model selection change, disconnect, revoke, or Accessibility. Current tests lock this documented behavior.
- **Prompt tracker pending model:** only one pending consent prompt exists at a time (by design for one sheet); requesting another scope while a prompt is pending returns `.alreadyPending(existingID)` until resolved rather than stacking sheets.
- **Display approval UI:** core/store/gate and Settings/Sheet support explicit display approval when a display target is selected and `approveCurrentDisplay` is wired; the default/new-user target remains front task window, and no default startup flow auto-selects a display.
- **macOS verification:** `scripts/check-capture-offline.sh`, `scripts/check-v005-ui.sh`, and core `VisualConsentSessionTests` run on Linux. The SwiftUI/AppKit app target (`ScreenCaptureController.swift` + extension + views + AppModel/QuickBar/AgentController/ProviderController) was syntax-parsed and statically checked with the bundled Swift 6.1.2 toolchain, not built with macOS 26/Swift 6.2/ScreenCaptureKit here. Re-run `swift run OpenfallChecks` plus a macOS Xcode/SwiftPM build after final integration, especially to validate `ScreenCaptureKit` conditional compilation around live-session changes.
- **Access control:** `ScreenCaptureController+SessionConsent.swift` remains separate and access-control tested: it does not touch private controller state/generations/tracker; required controller members remain internal (`activeSessionID` getter, `consentStore`, `policy`, pending preview fields, `dismissPendingPreview`, `revokeAllConsent`, `emergencyStop`, `captureSinglePreview`) so the extension continues to compile against the controller.
