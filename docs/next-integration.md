# Next integration report — Windwake shared app wiring

This report covers the shared macOS/app integration on `feat/windwake-next` after the voice,
desktop-control, control-followup, workflow, workspace/privacy/memory, and provider workstreams.
It records what is wired, the verification that actually ran, and the gaps that remain.

## Integrated shared files

Owned/shared files changed by this integration:

- `Sources/Openfall/QuickBar.swift`
- `Sources/Openfall/AppModel.swift`
- `Sources/Openfall/Openfall.swift`
- `Sources/Openfall/SettingsPages.swift`
- `Sources/Openfall/HomeWindow.swift`
- `Sources/Openfall/Panel.swift`
- `Sources/Openfall/AgentCard.swift`
- `Sources/OpenfallCore/AgentLoop.swift`
- `Sources/OpenfallCore/VisualConsent.swift`
- `Tests/OpenfallCoreTests/main.swift`
- `scripts/build-app.sh` (calendar usage description only)
- New integration glue:
  - `Sources/Openfall/NextIntegration.swift`
  - `Sources/Openfall/FileDropView.swift`
  - `Sources/Openfall/WorkflowSystemBridges.swift`

Other workers' files were not edited. Their fixes (`c9b27be`, `f0ddeaa`, `f4df6d2`, `585fe29`,
`3c465fe`, `57064b8`, `b80be49`, `1a97c5a`) are used as-is.

## What is wired and reachable

### Voice and local speech

- `QuickBar` keeps provisional speech in display-only `partialText`; `mic.onPartial` only updates
  the hint and never reaches `intake.receive`/`submit`. Custom wake aliases come from
  `WakeAliasStore.shared.enabledAliases`; Hinglish command normalization runs only after wake
  phrase removal. Partial display, wake listening, and `mic.refreshPerformanceSettings()` refresh
  before opening the mic.
- `AppModel` exposes `voicePreferences`, `wakeAliases`, `microphones`; `prepareVoiceIfNeeded()`
  warms only when wake listening is actually opted in; `speakResponse`/`stopSpeaking` use the
  shared local system synthesizer and the spoken language setting.
- `Panel` applies `VoicePreferencesStore.shared` to its `VoiceSession`, wires the selection
  provider, starts command voice with the current language, supports contextual dictation through
  `VoiceAccessibility.dictationContext()`/`insertDictation(_:)` (button in the composer), records
  `voice.recordAnswer` on completion, speaks answers only for voice requests, and exposes an
  interrupt/read-selection button. `VoiceBar` receives `onInterruptSpeech`.
- `HomeWindow` and `AgentCard` provide local "Read selection"/"Read answer aloud" controls.
  `AgentCard` shows pause/steer actions and paused status.
- Settings → Voice keeps the explicit wake-listening opt-in and embeds `SpeechSettingsSection`
  (language/Hinglish, input mode, aliases, microphone picker, noise/quiet speech, partials,
  dictionary, battery/performance); turning wake listening on warms the helper only then.

### Desktop control and file copy/move

- `AppModel` persists `Approvals.pointer` with correct real semantics: internal
  `Approvals.pointer` is the opt-out ("skip pointer questions"), while `asksPointer` stores the
  positive UI choice and defaults to on. Settings → Permissions has the matching reconciled toggle.
  `bar.isAgentPaused`, `bar.handleVoiceControl`, `agent.onControlStatusChange` and
  `agent.confirmPointerAction` are wired; `confirmPointerAction` uses a native confirmation alert.
- `AgentCard` embeds `ControlAgentActions(loop:)` while active and shows pause reason/status.
  `Panel` shows `ControlCenterView(agent:)` while active/paused/undoable or when numbers/grid/
  takeover are visible. `HomeWindow` has a desktop-control header popover and paused/undo/hand-back
  actions in the menu bar (`Openfall.swift`). Settings → Control has `ControlSettingsSection`.
- `QuickBar.heard` dispatches strict `VoiceControlCommand` commands through
  `AgentController.handleVoiceControl` while open/active and reports the result in the bar;
  `pause`/`resume`/`undo` also work while the bar is open.
- Control follow-up: `agent.confirmFileDrop` is wired to an explicit alert that shows the
  controller's exact prompt verbatim and labels the affirmative button `Copy file`/`Move file`
  from the operation prefix. In `AppModel` the hook refuses if Privacy read-only mode is active.
  Users reach file copy/move from the HomeWindow drawer button **Copy or move file…**, which opens
  `FileDropView`. That sheet collects an explicit source file (`NSOpenPanel`), explicit destination
  folder (`NSOpenPanel`), a Copy/Move segmented choice, and explicit source/destination pointer
  coordinates (numeric X/Y or a 3-second pointer capture), then calls `agent.dropFile(...)`. It
  clearly states this is a direct Finder copy/move verified by Accessibility, not a synthesized
  drag, and that completed operations cannot be rolled back. The UI honors read-only mode and the
  guarded-pointer control gate; `AgentController`/`AgentPolicy.judgeFileDrop` still perform every
  refusal, ticket, symlink, collision, target-verification, and secure-input check.
- `Tests/OpenfallCoreTests/main.swift` registers `ControlTests().all()`; the follow-up suite's
  checkbox/window undo and file-drop policy tests are included by the worker's `all()`.

### Workflows / Watch & Learn / automations

- `AppModel.automation` is a lazily created `WorkflowAutomationController` using the real
  `DesktopWorld.observe()`/`perform(_:on:)` closures, live approvals, and a safety closure that
  first applies the privacy policy (`PrivacyPolicyEngine.evaluate`) and then `AgentPolicy.decide`
  (including the existing extra confirmation for an ungranted `.open`). Built-in
  `WorkflowRunQueue`/`WorkflowRuntime` execution is used (`submitTask: nil`), so queued runs execute
  instead of being placeholders. Unattended trigger runs still go through the controller's
  approval hook; when the automation window is not interactive, approvals defer safely.
- `HomeWindow` mounts `WorkflowAutomationView` and `WorkflowRecorderView` (Watch & Learn) sheets
  with automatic workspace refresh on open/dismiss; the drawer also has direct Watch & Learn and
  Automations buttons. `workspace.onRunWorkflow` is connected to the real automation controller
  (reloads the library, runs the matching definition, reports result/status into activity and the
  bar) rather than returning a success placeholder.
- Bar aliases/quicklinks are intercepted in `AppModel`'s `bar.startAgent` wrapper before starting an
  AI task; matching uses `automation.resolveAlias`; results are recorded in activity and shown in
  the bar.
- In-app notifications always populate `WorkflowAutomationController.notifications`.
  `WorkflowSystemBridges` adds opt-in macOS notifications (Settings → Permissions toggle; requests
  authorization only when toggled on; delivers only when opt-in and authorized).
- Calendar triggers: `scripts/build-app.sh` now adds
  `NSCalendarsFullAccessUsageDescription`. `WorkflowSystemBridges` has an explicit calendar opt-in
  toggle in Settings → Permissions; it never requests or reads calendar data until that toggle is
  on. When on, it starts an `EKEventStore` observer and 15-second poll, but only reads events while
  Automations **Triggers** are on, and only if at least one enabled/reviewed workflow has a calendar
  trigger. It matches inside the local store and calls
  `automation.ingestCalendarSignal(_:)`; transitions are tracked in memory (`.starts`, `.ends`,
  `.created`).
- Clipboard triggers remain explicitly opted-in per workflow in `WorkflowTriggerMonitor`, which
  observes only `NSPasteboard.general.changeCount`; no clipboard contents are read or stored.
- `Tests/OpenfallCoreTests/main.swift` registers `WorkflowAutomationTests().all()`.

### Workspace, privacy, local memory, and capture

- `AppModel` owns `PrivacyController`, `WorkspaceController`, and `MemoryController`; `start()`
  wires:
  - workspace privacy/memory/capture-status providers, launch/stop/approve/visual-consent
    callbacks, memory wipe, replay delete callbacks, and real workflow execution;
  - `privacy.onPolicyChanged` applies the policy to `ScreenCaptureController`, updates
    workspace/memory private-mode state, and refreshes indicators;
  - `capture.onScreenshotRecorded` records workspace screenshot metadata and feeds the privacy
    outgoing visual preview; `capture.onReplayRecorded` records replay metadata;
  - `agent.loop.privacyEvaluator`, `memoryContext`, `onOutgoingRequest`, `requestEvaluator`, and
    `onProviderUsage` (see below);
  - `privacy.onEmergencyStop` stops capture and the loop, stops local speech, silences the bar, and
    shuts down automation triggers; `shutdown()` also stops speech/bar/capture/automation/system
    bridges and is invoked from `NSApplication.willTerminateNotification`.
- `AgentLoop` has the workspace hooks added as localized edits:
  - initial `opening` URL navigation is gated by `privacyEvaluator`;
  - privacy policy refusal blocks an action before `AgentPolicy.decide` (read-only, profiles,
    blocked apps, private browsing), and a refused screen read hides screen content from provider
    prompts while still allowing the goal to be answered;
  - `memoryContext` is inserted into `promptNotes` only from the opt-in, non-private memory
    controller; `onOutgoingRequest` fires immediately before text/visual/fallback provider sends.
- UI: HomeWindow header has Workspace, Privacy Center (indicator symbol/value), Local memory,
  Desktop control, and Automations buttons; sheets mount `WorkspaceDashboardView`,
  `PrivacyCenterView`, `MemorySettingsView`; Settings has Privacy and Memory tabs (full-height
  views) plus Control/Voice/AI tabs. The Privacy Center and Workspace dashboard expose emergency
  stop, private/read-only modes, profiles, capture privacy/redaction, network metadata, memory opt-in
  and wipe.
- `Tests/OpenfallCoreTests/main.swift` registers `WorkspaceTests().all()`, `MemoryTests().all()`,
  and `PrivacyCenterTests().all()` (see diagnostics below).

### Providers, local models, routing, budgets, and egress

- `SettingsPages` AI tab lists all providers, uses the non-OpenCode/no-ChatGPT account fields
  (`ProviderAccountFields`) inside the provider section, keeps the existing OpenCode key and
  ChatGPT sign-in UI, mounts `ProviderEgressRoutingView`, `ProviderBudgetView`,
  `ProviderFallbackView`, and `ProviderLocalModelsView`, and has exhaustive provider summaries and
  footers. `ModelPickerView`/`Panel` picker already use the provider worker's expanded catalogs.
- `Panel`'s compact check-host settings menu now gives an exhaustive provider summary and uses
  `ProviderAccountInlineView` for non-OpenCode/non-ChatGPT providers; `sendToPlanner` routes via
  `.reasoning` and records returned tokens in the provider budget ledger.
- `AppModel` uses routed selections everywhere it starts model work: agent/workspace tasks via
  `selectionSnapshot(for: .reasoning)`, visual capture selection via
  `selectionSnapshot(for: .vision)`, and connection tests remain routed by the controller. The
  HomeWindow visual-consent sheet never falls back to a cloud selection disallowed by local-only or
  unpermitted hybrid mode.
- Local-only / egress enforcement:
  - Provider routing blocks cloud targets, cloud fallback, cloud catalogs, and connection tests in
    local-only mode; hybrid cloud permission is checked before dispatch;
  - `AgentLoop` runs an optional `requestEvaluator(estimatedTokens:)` before **every** text,
    fallback, and visual provider request. `AppModel` wires it to check the live egress mode/cloud
    permission for the task's captured selection and then the provider budget policy. A mid-task
    switch to local-only (or revoking hybrid cloud permission) stops further model/visual sends;
  - `VisualConsent.swift` adds an optional `egressMode` parameter to `VisualUploadGate.authorize`
    (default nil preserves existing callers) that fails closed for a cloud selection in local-only
    mode with a new `VisualUploadDenial.egressBlocked(String)`. `ScreenCaptureController` already
    receives only routed vision selections from `AppModel` and mid-task sends are blocked by the
    loop gate.
- Per-step usage/budget with no double counting:
  - `ProviderBrain` now has `replyWithUsage` methods using
    `ProviderInference.completeWithUsage`, and an optional `onUsage` initializer hook (nil keeps
    existing callers/source compatibility). Visual usage is accounted as total tokens because the
    visual client returns a token count only.
  - `AgentLoop` reports each completed provider reply exactly once through `onProviderUsage`
    (unless a custom `ProviderBrain` already supplies its own `onUsage`, in which case the loop
    skips its fallback report). `AppModel` records that normalized usage once in
    `ProviderController.recordUsage(_:model:taskID:)` with the task's immutable model selection.
  - Before each request, `AgentLoop` also runs the budget preflight with estimated tokens
    (`(system + prompt) / 4`), using the same policy limits and conservative pricing rules as
    `ProviderBudgetLedger.check`. There is no task-end approximate record anymore, so usage is not
    counted twice. `WorkspaceController`'s separate workspace cost estimate is display-only.
- `Tests/OpenfallCoreTests/main.swift` registers `ProviderRoadmapTests().all()` and
  `LocalModelTests().all()`.

## Verification actually run

Environment: Linux x86_64 workspace with Swift 6.1.2 at
`/home/prakhar-pandey/dev/.tools/swift/usr/bin` (no macOS SDK/AppKit/SwiftUI/EventKit), Python 3.

Passed:

```sh
python3 scripts/check-control-offline.py .
python3 scripts/check-workflows-offline.py .
bash scripts/check-privacy.sh
python3 scripts/check-capture-offline.py .
bash scripts/check-packaging-offline.sh
bash scripts/check-voice-offline.sh
```

- `check-privacy.sh`: 100 production Swift files checked; ScreenCaptureKit isolation, capture gate,
  no audio/video upload, packaging/identity checks pass.
- `check-packaging-offline.sh`: build-app/build-dmg regression tests including Info.plist checks
  pass with the added calendar usage description.
- Swift syntax sweep (`swiftc -parse`) over every owned/integration Swift file passed.
- Full `OpenfallCore` build passed with Swift 6.1.2 using a temporary copy of the exact current
  `Sources/OpenfallCore` + `Tests/OpenfallCoreTests` and a compatible tools-version 6.1 manifest
  outside the repository (no source exclusions or patched source copies):

```sh
cd /tmp/opencode/windwake-integration-final
swift build --target OpenfallCore   # PASS (warnings only from existing ChatGPTAuth/Providers)
```

- A small integration harness linked against the exact current `OpenfallCore` passed:
  privacy refusal blocks the click and lets the model answer safely; memory context appears in the
  prompt only through the hook; usage is reported exactly once with tokens; `requestEvaluator`
  stops before the provider send with the egress message; `VisualUploadGate` rejects a cloud
  visual in local-only mode with `.egressBlocked`.

Failed / remaining diagnostics from the full `OpenfallChecks` build (temporary compatible manifest,
no exclusions/patched copies):

```sh
swift build --product OpenfallChecks   # FAIL: 26 errors, all in other workers' test files
```

- `Tests/OpenfallCoreTests/WorkspaceTests.swift` (7 errors):
  - lines 98/102/111: `WorkspaceStore` has no `pendingApprovals` member; pending approvals live on
    `store.state.pendingApprovals` (or use the store mutators);
  - line 38: `WorkspaceStore.adoptRunningTask` missing `startedAt:` argument;
  - line 40: status `.running` not inferred without the full call signature;
  - lines 367/395: `NetworkActivityEntry(host:purpose:)` missing `method:`.
- `Tests/OpenfallCoreTests/PrivacyCenterTests.swift` (19 errors):
  - line 94: `SitePermissionRule.normalize` is internal in `OpenfallCore`, inaccessible from the
    separate test module;
  - lines 107–143: `PrivacyPolicyEngine.evaluate(...)` calls omit the required `step:` label.

These unresolved test-file errors are outside the shared files owned by this integration; no
OpenfallCore source/build errors remain. Fixing those tests (or widening the intended API) is
required before `swift run OpenfallChecks` can execute the full suite.

## Exact unintegrated or limited gaps

- **macOS app target not built here.** SwiftUI/AppKit/EventKit/UserNotifications sources and the
  full `Openfall` executable target were only syntax-parsed (`swiftc -parse`); type-checking and
  linking require macOS 26 + Swift 6.2/Xcode. Live microphone, CoreAudio, Accessibility
  interactions, EventKit permission dialogs, notifications, Finder file drops, TCC prompts, and
  visual consent sheets were not exercised in this Linux environment.
- **Workspace/privacy test compile diagnostics** above prevent the full `OpenfallChecks` executable
  (and therefore `swift run OpenfallChecks`) until those two test files/APIs are fixed.
- **Privacy read-only vs user-started control actions.** `privacyEvaluator` gates model-driven
  agent steps and initial page opening, and the file-drop UI/hook refuses in read-only mode. User-
  started `ControlCenterView` actions (numbered click, dwell, scroll, window commands, pointer
  drag) still execute through `AgentController` without consulting the privacy policy; closing that
  requires adding a privacy gate in the control-owned controller/views (not edited here).
- **Mid-task workspace/panel queued starts.** Workspace queued tasks auto-start after a task ends
  via `workspace.startNextQueued()`; provider budget/egress checks apply to the new task via the
  normal hooks. If a provider lacks a valid credential or model, the queued task records the
  blocker and stays queued; there is no periodic background retry loop.
- **Workflow calendar bridge is an approximation.** It reads EventKit only after explicit calendar
  opt-in + triggers enabled + a runnable calendar workflow; it polls every 15 s and on
  `EKEventStoreChanged`, keeps transition state in memory only, includes all-day events, and
  classifies newly appearing events as `.created` (with `.starts` when they begin within the
  90-second observation window). It does not persist scheduler state across launches, does not
  watch calendars in the background while Windwake is closed, and calendar triggers remain
  dependent on the host bridge. Calendar metadata is only passed to the controller's matcher.
- **System notification opt-in.** System notifications are off by default and require the Settings →
  Permissions toggle; in-app notifications in the Automations window remain the source of truth.
  Notification delivery after the app is closed is not provided.
- **Workflow/Workspace queue integration.** `AppModel.automation` uses the built-in
  `WorkflowRunQueue`/`WorkflowRuntime` (`submitTask: nil`), not the workspace's legacy task queue;
  running a workflow from the Workspace dashboard while the Automations window is closed will
  safely defer/stop at the first approval requirement (open Automations to interactively approve).
  The workspace dashboard's legacy workflow list is reloaded from the store on launch/button/sheet
  dismiss, so a definition saved elsewhere is visible after refresh. Panel's existing legacy
  workflow popover remains unchanged and manages only legacy saved plans.
- **Workflow trigger freshness.** `WorkflowAutomationController.refreshTriggerMonitor()` is not
  called after editing workflows through `WorkspaceController`; the Automations editor refreshes
  its own monitor. External edits to `workflows.json` require reopening/reloading the library.
- **Provider budgets are in-memory.** `ProviderBudgetLedger` (provider worker design) resets on app
  restart. Usage is recorded per completed reply; a reply already in flight is allowed to finish
  before the next budget refusal. Visual replies account only total tokens (no prompt/completion
  split), so conservative pricing is used. `ProviderController`'s `testConnection` and Panel's
  `sendToPlanner` record token totals separately. There is no mid-request cancellation for budget
  exceedance.
- **Local-only boundary.** App model/vision routes and mid-task requests are gated as described.
  `VisualUploadGate.authorize(egressMode:)` is available for direct callers, but
  `ScreenCaptureController` (workspace-owned) does not pass `egressMode` directly; the app relies
  on `AppModel`'s gated vision selection plus the `AgentLoop.requestEvaluator` before any visual
  send. Visual consent strings in `ScreenCaptureViews`/`ScreenCaptureController` still say "Remote
  visual upload" for local providers (optional wording left untouched outside the authorized
  `VisualConsent.swift` edit). ChatGPT OAuth sign-in/catalog discovery in local-only mode has its
  own provider-controller guards; no live provider/network calls were made.
- **Voice bits not wired by this pass.** `Panel` doesn't bind a hold-to-talk global shortcut or
  `voice.onSelectOption` because there is no options UI/caller; `VoiceBar` record/finish/cancel
  works and push-to-talk preference is applied to the session. Wake listening remains strictly the
  user's Settings toggle. Spoken-answer auto-read is limited to voice-originated requests in
  Panel/QuickBar plus the explicit Read answer/selection buttons; wake-word barge-in during TTS is
  intentionally absent (interrupt button/shortcut/starting push-to-talk is the barge-in path).
- **File copy/move UI limits.** It deliberately handles one explicit regular file and one existing
  folder; both Finder controls must be visible/unique on active displays (activate the task's
  granted Finder windows if a task is running). The coordinate capture is a 3-second delayed
  pointer read plus editable numeric X/Y, not a drag gesture; the operation is direct
  `FileManager` copy/move with no rollback claim. The confirmation alert displays the controller's
  prompt verbatim and uses Copy/Move labels, but no generic OS drag is provided.
- **No publication/push/PR/artifacts** were performed by this integration (per instructions); test
  artifacts are only relevant from an open PR.
