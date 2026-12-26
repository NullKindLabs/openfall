# Next: task workspace, personal memory, privacy center, and performance

This workstream adds **new owned files only** plus the explicitly owned existing capture files:
`ScreenCaptureController.swift`, `ScreenCaptureService.swift`, `VisualConsent.swift`, and
`ScreenCaptureViews.swift`. Shared files (`AppModel.swift`, `HomeWindow.swift`, `AgentLoop.swift`,
`SettingsPages.swift`, `Tests/OpenfallCoreTests/main.swift`) are **not edited here**; exact integration
snippets are below.

## New owned files

| Area | Files |
| --- | --- |
| Core workspace | `Sources/OpenfallCore/Workspace.swift`, `Sources/OpenfallCore/WorkspaceDiagnostics.swift` |
| Core privacy center | `Sources/OpenfallCore/PrivacyCenter.swift` |
| Core memory | `Sources/OpenfallCore/PersonalMemory.swift` |
| Core performance | `Sources/OpenfallCore/PerformancePolicy.swift` |
| App controllers | `Sources/Openfall/WorkspaceController.swift`, `Sources/Openfall/PrivacyController.swift`, `Sources/Openfall/MemoryController.swift` |
| UI | `Sources/Openfall/WorkspaceDashboardView.swift`, `Sources/Openfall/PrivacyCenterView.swift`, `Sources/Openfall/MemorySettingsView.swift` |
| Tests | `Tests/OpenfallCoreTests/WorkspaceTests.swift`, `Tests/OpenfallCoreTests/MemoryTests.swift`, `Tests/OpenfallCoreTests/PrivacyCenterTests.swift` |

Owned existing changes:
- `VisualConsent.swift`: adds fail-closed privacy checks to `VisualUploadGate.authorize` when
  `privacyPolicy` is supplied (private-browsing exclusion, sensitive-content pause, mandatory
  redaction attestation) and exposes `AuthorizedVisualFrame.redaction` / `redactionApplied`.
  Calls without `privacyPolicy` keep the original consent-only contract.
- `ScreenCaptureService.swift`: redacts frames before JPEG encoding (opaque regions or whole-frame
  blackout), filters private-browsing windows from target inventory/resolution, exposes
  `currentPowerState()` (Low Power Mode, thermal state, battery level via IOPowerSources), and
  wires adaptive sampling / battery-plan FPS into `LiveCaptureSession`.
- `ScreenCaptureController.swift`: adds `privacyPolicy` (default fail-closed), screenshot redaction
  plans + attestations, sensitive/private capture pauses, `powerStateProvider`, private-mode replay
  suppression, `onScreenshotRecorded` / `onReplayRecorded` callbacks.
- `ScreenCaptureViews.swift`: adds compact capture privacy/redaction/adaptive-sampling controls in
  `CaptureSettingsSection`.

## Verification notes and gaps

- The Swift test files are real offline fixtures (no network, temp directories, pure core types)
  and are registered by the snippets below. They were written in a Linux environment **without a
  Swift toolchain**, so `swift run OpenfallChecks` and a macOS build have not been run here.
  `scripts/check-privacy.sh` static privacy checks should be run on macOS/Linux, and the new tests
  should be run on Apple silicon macOS 26 with Swift 6.2+.
- `WorkspaceController` records usage cost only when `workspace.pricing` has a matching
  `TokenPricing` entry. `workspace.updatePricing(from: providers.catalog?.models ?? [])` maps
  advertised catalog input/output rates into that table (models without both token rates stay
  unpriced). Costs are always labelled estimates, not a billing ledger.
- Live visual capture redacts configured regions/whole-frame fallback, but automatic redaction of
  dynamic Accessibility control rectangles is not wired because `ScreenState` does not expose
  geometry; use configured normalized regions and/or the sensitive-content whole-frame fallback.
- `onOutgoingRequest` (below) previews text prompts. Visual previews are fed from captured frames
  with their redaction attestation in the AppModel hook; additional provider/search preview hooks
  can reuse `PrivacyController.previewSearch` / `previewURL`.
- Workflow execution in the dashboard uses the existing workflow UI/runner hook
  (`workspace.onRunWorkflow`); the snippet below returns a message until the workflow automation
  owner connects it.

---

## 1. `Sources/OpenfallCore/AgentLoop.swift` snippets

### 1.1 Add hooks (after `public var captureHook` / near the other callbacks)

```swift
  /// Optional privacy/profile/read-only gate evaluated before `AgentPolicy.decide`.
  @ObservationIgnored public var privacyEvaluator:
    ((AgentStep, ScreenState, Set<String>) -> PrivacyStepVerdict)?
  /// Optional opted-in local memory context. Bounded/redacted by the memory provider.
  @ObservationIgnored public var memoryContext: ((_ goal: String, _ taskID: UUID) -> String?)?
  /// Called just before a remote model request with the exact prompt text and visual flag.
  @ObservationIgnored public var onOutgoingRequest:
    ((_ system: String, _ user: String, _ hasVisualFrame: Bool) -> Void)?
```

### 1.2 Insert memory context into the prompt (replace the `promptUser` block)

Find:

```swift
            let promptUser = AgentPrompt.user(
              goal: goal, history: turnHistory, notes: notes, screen: visible, text: text, sites: sites)
```

Replace with:

```swift
            var promptNotes = notes
            if let memory = memoryContext?(goal, taskID) {
              promptNotes.insert(memory, at: 0)
            }
            let promptUser = AgentPrompt.user(
              goal: goal, history: turnHistory, notes: promptNotes, screen: visible, text: text, sites: sites)
```

Also replace the fallback prompt's `notes: notes` with `notes: promptNotes`:

```swift
                let fallbackUser = AgentPrompt.user(
                  goal: goal, history: fallbackHistory, notes: promptNotes, screen: visible, text: text, sites: sites)
```

### 1.3 Notify the outgoing preview right before sending

In the `stillAllowed` branch replace `(raw, used) = try await visualBrain.reply(` with:

```swift
                onOutgoingRequest?(AgentPrompt.system, promptUser, true)
                (raw, used) = try await visualBrain.reply(
```

In the visual-fallback branch add before `(raw, used) = try await brain.reply(`:

```swift
                onOutgoingRequest?(AgentPrompt.system, fallbackUser, false)
                (raw, used) = try await brain.reply(
```

In the text-only branch add before `(raw, used) = try await brain.reply(`:

```swift
              onOutgoingRequest?(AgentPrompt.system, promptUser, false)
              (raw, used) = try await brain.reply(
```

### 1.4 Gate steps before `AgentPolicy.decide` (after `let approvals = approvals()`)

```swift
        if let privacyEvaluator {
          switch privacyEvaluator(judged.0, judged.1, granted) {
          case .allow:
            break
          case .refuse(let reason):
            failures += 1
            guard failures < Self.maxFailures else { throw Problem(reason) }
            history.append("Refused by privacy policy: \(summary). \(reason)")
            planned = []
            continue
          }
        }
```

This hook evaluates `PrivacyPolicyEngine.evaluate(step:on:policy:granted:)`, which enforces
read-only mode, app/site permission profiles, hard-blocked apps, and private-browsing windows
before any action runs. It logs only the short refusal reason, never screen contents or secrets.

---

## 2. `Sources/Openfall/AppModel.swift` snippets

### 2.1 Add controllers near the other `let` services

```swift
  let privacy = PrivacyController()
  let workspace = WorkspaceController()
  let memory = MemoryController()
```

### 2.2 Wire controllers and hooks in `start()` (after `providers.start()`)

```swift
    memory.isPrivateModeProvider = { [weak self] in self?.privacy.isPrivateMode ?? false }
    memory.maximumAgeDaysProvider = {
      [weak self] in self?.privacy.policy.retention.maxMemoryAgeDays ?? 90
    }
    workspace.privacyProvider = { [weak self] in self?.privacy.policy ?? .default }
    workspace.memorySummaryProvider = {
      [weak self] in self?.memory.summaryForDiagnostics ?? .none
    }
    workspace.captureStatusProvider = {
      [weak self] in self?.capture.status ?? .accessibilityOnly
    }
    workspace.onRequestWipeMemory = { [weak self] in _ = self?.memory.wipe() }
    workspace.onLaunch = { [weak self] request in
      self?.launchWorkspaceTask(request) ?? "Windwake is closing."
    }
    workspace.onStop = { [weak self] _ in
      self?.agent.loop.stop("Stopped from workspace.")
      self?.capture.emergencyStop(reason: "Stopped from workspace.")
    }
    workspace.onApprove = { [weak self] _, approved in
      self?.agent.loop.respond(approved)
    }
    workspace.onResolveVisualConsent = { [weak self] _, requestID, approved in
      _ = self?.agent.loop.resolveVisualConsent(id: requestID, approved: approved)
    }
    workspace.onRunWorkflow = { workflow in
      // Connect the step-by-step workflow loader/runner here if available.
      return "Open the step-by-step window to run “\(workflow.name)”."
    }
    workspace.onDeleteReplay = { [weak self] id in
      guard let self, let record = self.capture.replays.first(where: { $0.id == id }) else { return }
      self.capture.deleteReplay(record)
    }
    workspace.onDeleteAllReplays = { [weak self] in self?.capture.deleteAllReplays() }

    privacy.memoryEnabledProvider = { [weak self] in self?.memory.isEnabled ?? false }
    privacy.onPolicyChanged = { [weak self] policy in
      guard let self else { return }
      self.capture.privacyPolicy = policy
      self.workspace.handlePrivateModeChanged(policy.privateMode)
      self.memory.handlePrivateModeChanged(policy.privateMode)
      self.privacy.refreshIndicator(
        captureStatus: self.capture.status, isListening: self.bar.isAnswering)
    }
    privacy.onNetworkEntry = { [weak self] entry in self?.workspace.recordNetwork(entry) }
    privacy.onWipe = { [weak self] scope in self?.workspace.wipe(scope) }
    privacy.onEmergencyStop = { [weak self] in
      guard let self else { return }
      self.capture.emergencyStop(reason: "Emergency stop.")
      self.agent.loop.stop("Emergency stop.")
      self.bar.silence()
    }

    capture.onScreenshotRecorded = { [weak self] frame, attestation in
      guard let self else { return }
      self.workspace.recordScreenshot(frame, attestation: attestation)
      if let selection = self.capture.currentSelection() ?? self.providers.activeSelection {
        self.privacy.previewVisual(
          targetAppName: frame.targetAppName, width: frame.width, height: frame.height,
          byteCount: frame.imageData.count, provider: selection.provider.shortName,
          modelID: selection.modelID, redaction: attestation)
      }
    }
    capture.onReplayRecorded = { [weak self] record in
      self?.workspace.recordReplay(record)
    }

    agent.loop.privacyEvaluator = { [weak self] step, screen, granted in
      guard let self else { return .allow }
      return PrivacyPolicyEngine.evaluate(
        step: step, on: screen, policy: self.privacy.policy, granted: granted)
    }
    agent.loop.memoryContext = { [weak self] goal, taskID in
      self?.memory.promptContext(goal: goal, taskID: taskID)
    }
    agent.loop.onOutgoingRequest = { [weak self] system, user, hasVisual in
      guard let self, !hasVisual else { return }
      let selection = self.providers.activeSelection ?? self.providers.selectionSnapshot()
      let providerName = selection?.provider.shortName ?? self.providers.provider.shortName
      let modelID = selection?.modelID ?? self.providers.selectedModel?.id ?? "no model"
      self.privacy.previewText(
        user: user, system: system, provider: providerName, modelID: modelID)
    }

    privacy.apply(to: capture)
    workspace.handlePrivateModeChanged(privacy.isPrivateMode)
    let workflowURL = URL.applicationSupportDirectory
      .appendingPathComponent("Openfall")
      .appendingPathComponent("workflows.json")
    workspace.workflows = (try? WorkflowStore(file: workflowURL).load()) ?? []
    workspace.syncReplays(from: capture.replays)
    privacy.refreshIndicator(captureStatus: capture.status)
```

### 2.3 Add the launcher helper to `AppModel`

```swift
  /// Launches a workspace request (retry, resume, queued task, or direct run) in the agent loop.
  private func launchWorkspaceTask(_ request: TaskLaunchRequest) -> String? {
    guard let selection = providers.selectionSnapshot() else {
      return providers.startBlockerMessage()
        ?? "Configure an AI provider and model in Settings → AI."
    }
    let problem = agent.start(
      goal: request.goal, target: "Finder", selection: selection,
      credentialProvider: providers.credentialProvider(for: selection),
      fromBar: false, usesTarget: false, sites: visited.book)
    if problem == nil { record(request.goal, .running, "") }
    return problem
  }
```

### 2.4 Observe loop state in `changed(_:)` (first line of the method)

```swift
    workspace.observeLoop(
      loop: agent.loop, state: state, selection: providers.activeSelection)
    workspace.updatePricing(from: providers.catalog?.models ?? [])
    privacy.refreshIndicator(
      captureStatus: capture.status, isListening: bar.isAnswering,
      hasPendingApproval: state != .idle && !workspace.pendingApprovals.isEmpty,
      hasPendingVisualConsent: agent.loop.pendingVisualConsentID != nil)
```

Also start the next queued task after a task ends when nothing is active. Add inside `changed(_:)`
after `bar.agentChanged(state)`:

```swift
    if !state.isActive, !workspace.queuedTasks.isEmpty, !privacy.isPrivateMode {
      _ = workspace.startNextQueued()
    }
```

---

## 3. `Sources/Openfall/HomeWindow.swift` snippets

### 3.1 Add sheet state near the other `@State` properties

```swift
  @State private var showsWorkspace = false
  @State private var showsPrivacyCenter = false
  @State private var showsMemory = false
```

### 3.2 Add header buttons (after `StateBadge(...)` in `header(isNarrow:)`)

```swift
      Button { showsWorkspace = true } label: { Image(systemName: "square.grid.2x2") }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Workspace dashboard")
        .help("Workspace")
      Button { showsPrivacyCenter = true } label: { Image(systemName: "hand.raised") }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Privacy center")
        .help("Privacy center")
      Button { showsMemory = true } label: { Image(systemName: "brain") }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Local memory")
        .help("Local memory")
```

### 3.3 Add sheets after the existing `.sheet` modifiers in `body`

```swift
    .sheet(isPresented: $showsWorkspace) {
      WorkspaceDashboardView(
        workspace: model.workspace, privacy: model.privacy,
        memory: model.memory, capture: model.capture)
    }
    .sheet(isPresented: $showsPrivacyCenter) {
      PrivacyCenterView(
        privacy: model.privacy, capture: model.capture, workspace: model.workspace)
    }
    .sheet(isPresented: $showsMemory) {
      MemorySettingsView(memory: model.memory, privacy: model.privacy)
    }
```

---

## 4. `Sources/Openfall/SettingsPages.swift` snippets

### 4.1 Extend `SettingsPage`

```swift
enum SettingsPage: String, CaseIterable {
  case general = "General"
  case voice = "Voice"
  case ai = "AI"
  case privacy = "Privacy"
  case memory = "Memory"
  case permissions = "Permissions"
}
```

### 4.2 Add tabs in `SettingsView.body`

```swift
      Tab(SettingsPage.privacy.rawValue, systemImage: "hand.raised", value: .privacy) { SettingsForm(model: model, page: .privacy) }
      Tab(SettingsPage.memory.rawValue, systemImage: "brain", value: .memory) { SettingsForm(model: model, page: .memory) }
```

Optional: widen `.frame(width: 560)` to `.frame(width: 760)` for the new views.

### 4.3 Add form cases and computed sections in `SettingsForm`

In the `switch page`:

```swift
      case .privacy: privacySettings
      case .memory: memorySettings
```

And before the closing brace of `SettingsForm`:

```swift
  @ViewBuilder private var privacySettings: some View {
    Section {
      PrivacyCenterView(privacy: model.privacy, capture: model.capture, workspace: model.workspace)
    }
  }

  @ViewBuilder private var memorySettings: some View {
    Section {
      MemorySettingsView(memory: model.memory, privacy: model.privacy)
    }
  }
```

---

## 5. `Tests/OpenfallCoreTests/main.swift` snippets

Add before the final `print(...)` line:

```swift
try WorkspaceTests().all()
try MemoryTests().all()
try PrivacyCenterTests().all()
```

Update the final print to mention the new suites, for example:

```swift
print("Passed 70 offline test groups, the agent loop tests, provider/ChatGPT tests, privacy tests, screen capture tests, and workspace/memory/privacy-center tests")
```

## 6. Offline test coverage added

- `WorkspaceTests`: queue/pop/adopt, favorites, redacted goal/result, searchable history, file
  persistence (`0600` file/`0700` dir), corrupt/unsupported file fail-closed, pending approvals &
  timeline, retries/resume plans, usage cost estimates, latency p95/averages, redacted diagnostics
  export, screenshot history storage/path safety/permissions, retention pruning, wipe scopes.
- `MemoryTests`: explicit opt-in default off, private mode no read/write, expiry defaults/pruning,
  aliases/preferences/corrections/folders/task context resolution, bounded prompt context,
  duplicate/secret/control-character rejection, export/delete/delete-all, `0600` persistence,
  corrupt/unsupported/secret archive rejection.
- `PrivacyCenterTests`: app/site rule precedence, read-only and profile step gating, private-browsing
  detection, sensitive-content categories/redaction/idempotence, capture assessment and redaction
  plans/regions, visual upload gate privacy failures leaving one-time consent unconsumed,
  outgoing previews, network log host/outcome sanitization and ring bounds, adaptive frame sampling
  backoff/battery/thermal behavior, performance advisor plans, and privacy indicators.
