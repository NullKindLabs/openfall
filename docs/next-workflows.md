# Next workflows: Watch & Learn, Quicklinks and scheduling

This document describes the Watch & Learn recorder, editable/parameterised workflows, custom voice aliases, quicklinks, deterministic replay, recovery and user intervention, share/import review, scheduling triggers, the in-memory run queue, notifications and the task-management UI API.

All implementation lives in owned new files and an expanded `Sources/OpenfallCore/WorkflowStore.swift`. Shared files (`AppModel.swift`, `HomeWindow.swift`, `QuickBar.swift`, `Panel.swift`, `Tests/OpenfallCoreTests/main.swift`, `scripts/check-readiness.sh`, `scripts/build-app.sh`, `README.md`, `Package.swift`) were intentionally not edited; exact wiring snippets are below.

## Files

| File | Purpose |
| --- | --- |
| `Sources/OpenfallCore/WorkflowStore.swift` | Legacy `SavedWorkflow` API preserved; versioned library persistence, review/enable gates, import/export, atomic local `0600` writes in a `0700` folder. |
| `Sources/OpenfallCore/WorkflowAutomation.swift` | Validated domain models: parameters, semantic actions, schedules, triggers, trust, quicklinks, alias index, template rendering, shared validation. |
| `Sources/OpenfallCore/WorkflowCoding.swift` | Strict JSON DTOs for `workflows.json` v2, legacy array migration, `WorkflowShareCodec` export/import preview. |
| `Sources/OpenfallCore/WorkflowRecorder.swift` | Consent-based Watch & Learn core; semantic AX events only; visible indicator state; sensitive-field skipping; typed text becomes empty required parameter; action/time limits. |
| `Sources/OpenfallCore/WorkflowTriggers.swift` | Pure trigger evaluator for time/recurrence, app launch, file/folder, calendar and explicit opt-in clipboard triggers. |
| `Sources/OpenfallCore/WorkflowRuntime.swift` | Deterministic replay, safety closure, approvals (including unattended), intervention recovery, quicklink replay, in-memory queue, notifications, coordinator. |
| `Sources/Openfall/WorkflowRecorderView.swift` | Consent/start/stop/review UI and always-visible floating recording panel using semantic Accessibility control labels; no key monitors. |
| `Sources/Openfall/WorkflowAutomationController.swift` | Observable controller for library CRUD, aliases/quicklinks, queue, approvals/interventions, import/export, notification list and opt-in trigger monitor. |
| `Sources/Openfall/WorkflowAutomationView.swift` | Task-management window: workflow editor (parameters, actions, voice aliases, triggers), quicklinks editor, queue, notifications, import review and approval/recovery sheets. |
| `Sources/Openfall/WorkflowTriggerMonitor.swift` | Opt-in app-launch/clipboard/time/file source adapter. Clipboard reads only `changeCount`; file watcher uses coarse vnode events. |
| `Tests/OpenfallCoreTests/WorkflowAutomationTests.swift` | Offline Swift tests, registerable in `main.swift` (snippet below). |
| `scripts/check-workflows-offline.py` | Linux/macOS static offline verification that runs without Swift. |

## Security and privacy invariants

- **Watch & Learn is consent-based and visibly recording.** `WorkflowRecorder.authorize(app:bundleIdentifier:now:)` issues a short-lived single-app `RecorderConsent`; `start(consent:)` requires that exact token before expiry. `showsVisibleIndicator` is always `isRecording`, and the app layer shows a non-closable floating red recording panel across Spaces. There is no hidden-mode API.
- **Semantic AX actions only.** `SemanticAXEvent.Kind` has only `controlActivated(label:kind:)`, `textEntered(label:kind:text:isSecure:)`, `shortcut(String)` and `scroll(direction:)`. There is no key code, raw key event, coordinate click, clipboard content or screenshot field. The UI uses Accessibility (`AXUIElementCopyElementAtPosition`, focused/control roles and labels) and only a global left-mouse-up monitor to resolve a click to a semantic control; it does not register `keyDown` monitors, event taps or synthetic key events.
- **No secrets in recordings.** Secure fields and sensitive labels (password, passcode, PIN, token, API key, card number, CVC, SSN, recovery/seed phrase, 2FA, etc.) are skipped before reading `kAXValueAttribute`. Typed text in ordinary fields is never placed in an action or parameter default: the draft contains only `{{key}}` and an empty required parameter marked `isSensitive: true` with no stored default. Blocked apps (terminals, password managers, Keychain, System Settings, script editors, Windwake/Openfall, shell names) are refused in UI and core. Recording stops automatically at 30 actions or 20 minutes. The draft can be saved only after review in the editor.
- **No shell/script action.** The action enum has no shell, script or process case. Opening apps/files uses the host closure; the core never runs `Process`, `NSTask`, `/bin/sh`, `osascript` or AppleScript.
- **Uploads/exports are conservative.** Exports strip sensitive parameter defaults; triggers (which can include local paths/schedules) are excluded unless `includeTriggers: true`; quicklinks are excluded unless `includeQuicklinks: true`. Export refuses unreviewed imports. No clipboard content, typed parameter values or calendar titles are stored or exported.
- **Untrusted imports stay disabled.** `WorkflowShareCodec.decodeImport` strictly rejects unknown fields, wrong format/version, oversized documents (`> 512 KB`), too many entries, duplicate IDs and blocked/unsafe actions. Every imported workflow and quicklink gets a new UUID, `trust = .untrustedImport`, `isEnabled = false`; imports are re-validated when applied. Imported definitions are invisible to `WorkflowAliasIndex`, ignored by `WorkflowTriggerEngine` and refused by `WorkflowRuntime`/`WorkflowRunQueue` until `reviewImportedWorkflow(id:)`/`reviewImportedQuicklink(id:)` changes trust to `.reviewedImport` **and** the user separately calls `setWorkflowEnabled(id:enabled:true)`/`setQuicklinkEnabled(id:enabled:true)`. Matching names/aliases/phrases reject the import rather than silently renaming.
- **Approvals are preserved, including unattended triggers.** Replay renders each step, checks `WorkflowSafety.defaultCheck` (which calls `AgentPolicy.decide`) or the integrator's safety closure, and routes every `.confirm` to `WorkflowRequestApproval` → `hooks.requestApproval`, with `isUnattended` set for schedule/app-launch/file/calendar/clipboard invocations. The default approval hook returns `.deferred` (never approves). The controller defers when its UI is not interactive. A queued item that needs approval stays `awaitingApproval`; it is not retried automatically. Refusals are hard stops and never reach approval/intervention.
- **Intervention/recovery only recovers, never escalates.** Missing/ambiguous targets, unexpected app, failed step and missing/invalid parameters call `hooks.intervene`. The runtime accepts only retry (bounded to 4 attempts for a step), skip, stop, cancel or a supplied parameter value. It never invents a control, picks the first of several matches, or retries a sensitive approval without asking again.
- **Clipboard triggers are explicitly opted in.** `WorkflowTrigger.clipboardChange(explicitOptIn:)` fails validation unless `explicitOptIn == true`. Trigger events carry only `changeCount`; the monitor reads `NSPasteboard.general.changeCount` and never reads clipboard contents. `WorkflowSchedulerState` keeps no clipboard payload.
- **Calendar triggers carry only match metadata.** `WorkflowCalendarSignal` carries kind/calendar ID/title/event ID for matching; the scheduler state stores none of it and notifications never include it. The host app supplies calendar events through a closure/host source because `NSCalendarsFullAccessUsageDescription` lives in shared build files.
- **File/folder scope is narrow.** Paths must be absolute or `~`-expanded, and the root `/` or whole home directory are rejected. Matching is exact path or descendant with a path boundary.
- **Queue is in memory only.** `QueuedWorkflowRun.parameters` (including supplied sensitive values) never leave memory and are not persisted. Queue capacity and deduplication prevent trigger storms; awaiting-approval items count as active.

## API for task-management UI

### Store and definitions (`OpenfallCore`)

```swift
public struct WorkflowStore: Sendable {
  public init(file: URL)
  // Legacy API (unchanged behaviour, now stored in v2 file):
  public func load() throws -> [SavedWorkflow]
  public func save(name: String, target: String, plan: SequencePlan) throws
  public func delete(id: UUID) throws
  // Library API:
  public func loadLibrary() throws -> WorkflowLibrary
  public func save(_ workflow: WorkflowDefinition) throws
  public func deleteWorkflow(id: UUID) throws       // also removes quicklinks pointing to it
  public func saveQuicklink(_ quicklink: Quicklink) throws
  public func deleteQuicklink(id: UUID) throws
  public func saveLibrary(_ library: WorkflowLibrary) throws
  public func reviewImportedWorkflow(id: UUID, at: Date = Date()) throws -> WorkflowDefinition
  public func setWorkflowEnabled(id: UUID, enabled: Bool, at: Date = Date()) throws -> WorkflowDefinition
  public func reviewImportedQuicklink(id: UUID, at: Date = Date()) throws -> Quicklink
  public func setQuicklinkEnabled(id: UUID, enabled: Bool, at: Date = Date()) throws -> Quicklink
  public func exportShare(workflowIDs: [UUID]? = nil, includeQuicklinks: Bool = false,
                          includeTriggers: Bool = false, now: Date = Date()) throws -> Data
  public func importShare(_ data: Data, now: Date = Date()) throws -> WorkflowImportPreview
  @discardableResult public func applyImport(_ preview: WorkflowImportPreview, at: Date = Date()) throws -> WorkflowImportResult
}

public struct WorkflowDefinition: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name, target: String
  public var actions: [WorkflowAction]
  public var parameters: [WorkflowParameter]
  public var voiceAliases: [String]
  public var triggers: [WorkflowTrigger]
  public var notifications: WorkflowNotificationPreference // .always, .onFailure, .never
  public var isEnabled: Bool
  public var trust: WorkflowTrust // .local, .reviewedImport, .untrustedImport
  public var isRunnable: Bool // isEnabled && trust != .untrustedImport
  public func validated() throws -> WorkflowDefinition
}

public struct Quicklink: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var name, phrase: String
  public var action: QuicklinkAction // .workflow(UUID), .url(URL), .openApp(String)
  public var isEnabled: Bool
  public var trust: WorkflowTrust
  public var isRunnable: Bool
  public func validated() throws -> Quicklink
}

public struct WorkflowAliasIndex {
  public init(library: WorkflowLibrary)
  public func resolve(_ phrase: String) -> WorkflowAliasTarget? // .workflow(UUID) / .quicklink(UUID)
}

public enum WorkflowAction: Equatable, Sendable {
  case openApp(String)
  case search(String)                         // supports {{parameter}}
  case openURL(URL)                           // http/https only, no credentials
  case shortcut(String)                       // newTab, find, reload, back, address, new
  case scroll(String)                         // up/down
  case click(label: String, kind: ScreenControl.Kind?)
  case type(label: String, kind: ScreenControl.Kind?, value: String, submit: Bool)
}

public enum WorkflowTrigger: Equatable, Sendable {
  case schedule(WorkflowSchedule)             // once, daily, weekly, interval (60 s...7 days)
  case appLaunch(app: String)
  case fileFolder(path: String, changes: [FileChangeKind]) // created/modified/deleted/renamed
  case calendar(event: CalendarTriggerEvent, calendarID: String?, titleContains: String?) // starts/ends/created
  case clipboardChange(explicitOptIn: Bool)   // must be true
}
```

`WorkflowParameter` kinds are `.text`, `.choice`, `.number` and `.toggle`; keys use `[a-z][a-z0-9_]*`; placeholders are `{{key}}`; labels and keywords are validated with control/bidi rejection. Parameter values are validated and never included in notifications/step summaries. Parameters marked `isSensitive` cannot have a default (`validated()` rejects one) and are stripped on export. `WorkflowDefinition.maximumActions == 30`, `maximumParameters == 20`, `maximumAliases == 10`, `maximumTriggers == 10`.

### Controller for the task-management UI

`WorkflowAutomationController` is `@MainActor @Observable`. The view `WorkflowAutomationView(controller:)` is self-contained; integrator only needs to mount it and optionally wire notifications/calendar.

```swift
@MainActor @Observable final class WorkflowAutomationController {
  init(
    store: WorkflowStore = WorkflowStore(file: WorkflowAutomationController.defaultStoreURL),
    observe: @escaping @MainActor () async throws -> ScreenState,   // e.g. DesktopWorld.observe
    perform: @escaping @MainActor (AgentStep, ScreenState) async throws -> Void, // e.g. DesktopWorld.perform
    approvals: @escaping @MainActor () -> Approvals = { Approvals() },
    safetyCheck: @escaping @MainActor (WorkflowSafetyContext) -> AgentPolicy.Verdict = { WorkflowSafety.defaultCheck($0) },
    submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)? = nil,
    queue: WorkflowRunQueue? = nil
  )

  // Observable UI state
  private(set) var library: WorkflowLibrary
  private(set) var loadError: String?
  var status: String
  var selectedWorkflowID: UUID?
  private(set) var queueEntries: [WorkflowQueueEntry]
  private(set) var notifications: [WorkflowNotification]
  var pendingApproval: WorkflowApprovalRequest?
  var pendingIntervention: WorkflowIntervention?
  var pendingImport: WorkflowImportPreview?
  var showImportReview: Bool
  private(set) var triggersEnabled: Bool
  @ObservationIgnored var submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)?
  @ObservationIgnored var onNotification: (@MainActor (WorkflowNotification) -> Void)?
  @ObservationIgnored let queue: WorkflowRunQueue

  // UI/task actions
  func load()
  func setInteractive(_ interactive: Bool)             // view lifecycle; defers prompts when false
  @discardableResult func saveWorkflow(_ workflow: WorkflowDefinition) -> Bool
  func deleteWorkflow(id: UUID)
  func setWorkflowEnabled(id: UUID, enabled: Bool)
  func reviewImportedWorkflow(id: UUID)
  @discardableResult func saveQuicklink(_ quicklink: Quicklink) -> Bool
  func deleteQuicklink(id: UUID)
  func setQuicklinkEnabled(id: UUID, enabled: Bool)
  func reviewImportedQuicklink(id: UUID)
  func resolveAlias(_ phrase: String) -> WorkflowAliasTarget?
  @discardableResult func runPhrase(_ phrase: String, parameters: [String: String] = [:]) async -> WorkflowRunResult?
  @discardableResult func runWorkflow(id: UUID, parameters: [String: String] = [:]) async -> WorkflowRunResult?
  @discardableResult func handleTriggerEvent(_ event: WorkflowTriggerEvent, calendar: Calendar = Calendar(identifier: .gregorian)) async -> [WorkflowInvocation]
  @discardableResult func ingestCalendarSignal(_ signal: WorkflowCalendarSignal) async -> [WorkflowInvocation]
  func removeQueuedRun(id: UUID); func clearFinishedQueue()
  func setTriggersEnabled(_ enabled: Bool)
  func resolveApproval(_ decision: WorkflowApprovalDecision)   // .approved/.denied(reason:)/.deferred(reason:)
  func resolveIntervention(_ response: WorkflowInterventionResponse) // .retry/.skip/.stop/.provideValue(String)/.cancel
  func previewImport(data: Data); func chooseImportFile()
  func confirmPendingImport(); func cancelPendingImport()
  func exportShareData(workflowIDs: [UUID]? = nil, includeQuicklinks: Bool = false, includeTriggers: Bool = false) -> Data?
  func exportShareToFile(workflowIDs: [UUID]? = nil, includeQuicklinks: Bool = false, includeTriggers: Bool = false)
  func clearNotifications()
  func shutdown()
}
```

UI note: task-management views can render `queueEntries` with `WorkflowQueueStatus` (`.pending`, `.running`, `.awaitingApproval(stepIndex:action:reason:)`, `.finished(WorkflowRunResult.Outcome)`) and `notifications`. `WorkflowRunResult.summaryText`, `succeeded`, `steps` (`WorkflowStepOutcome.Status`) are safe display strings that never include resolved sensitive values.

### Runtime, queue and trigger engine (`OpenfallCore`)

```swift
@MainActor public struct WorkflowRuntimeHooks {
  public init(
    observe: @escaping @MainActor () async throws -> ScreenState,
    perform: @escaping @MainActor (AgentStep, ScreenState) async throws -> Void,
    approvals: @escaping @MainActor () -> Approvals = { Approvals() },
    safetyCheck: @escaping @MainActor (WorkflowSafetyContext) -> AgentPolicy.Verdict = { WorkflowSafety.defaultCheck($0) },
    requestApproval: @escaping @MainActor (WorkflowApprovalRequest) async -> WorkflowApprovalDecision = { _ in .deferred(reason: "Approval is required before this step can run.") },
    intervene: @escaping @MainActor (WorkflowIntervention) async -> WorkflowInterventionResponse = { _ in .stop },
    notify: @escaping @MainActor (WorkflowNotification) async -> Void = { _ in },
    now: @escaping @MainActor () -> Date = { Date() }
  )
}

@MainActor public struct WorkflowRuntime {
  public init(hooks: WorkflowRuntimeHooks)
  public func run(_ definition: WorkflowDefinition,
                  parameters: [String: String] = [:],
                  invocation: WorkflowInvocation? = nil,
                  runID: UUID = UUID()) async -> WorkflowRunResult
  public func run(_ quicklink: Quicklink, in library: WorkflowLibrary,
                  parameters: [String: String] = [:],
                  invocation: WorkflowInvocation? = nil,
                  runID: UUID = UUID()) async -> WorkflowRunResult
}

public struct WorkflowTriggerEvent {
  public enum Kind { case time(Date), appLaunched(app: String),
                     fileFolderChanged(path: String, change: FileChangeKind),
                     calendar(WorkflowCalendarSignal), clipboardChanged(changeCount: Int) }
  public init(id: UUID = UUID(), occurredAt: Date = Date(), kind: Kind)
}

public struct WorkflowTriggerEngine {
  public init(state: WorkflowSchedulerState = .init())
  public mutating func ingest(_ event: WorkflowTriggerEvent, library: WorkflowLibrary,
                              calendar: Calendar = Calendar(identifier: .gregorian)) -> [WorkflowInvocation]
  public func nextScheduledFire(after: Date, workflow: WorkflowDefinition, triggerIndex: Int,
                                calendar: Calendar) -> Date?
  public mutating func reset()
}

@MainActor public final class WorkflowRunQueue {
  public init(maximumPending: Int = 25, deduplicatesWorkflows: Bool = true)
  @discardableResult public func enqueue(workflow: WorkflowDefinition,
                                         parameters: [String: String] = [:],
                                         invocation: WorkflowInvocation? = nil,
                                         now: Date = Date()) throws -> WorkflowQueueAdmission
  public func drain(using execute: @MainActor (QueuedWorkflowRun) async -> WorkflowRunResult) async -> [WorkflowRunResult]
  public func remove(id: UUID) -> Bool
  public func clearFinished()
  public var entries: [WorkflowQueueEntry] { get }
  public var pendingCount/activeCount/awaitingApprovalCount: Int { get }
}

@MainActor public final class WorkflowAutomationCoordinator {
  public init(library: WorkflowLibrary, hooks: WorkflowRuntimeHooks,
              queue: WorkflowRunQueue? = nil,
              triggerEngine: WorkflowTriggerEngine = WorkflowTriggerEngine(),
              submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)? = nil)
  @discardableResult public func handle(_ event: WorkflowTriggerEvent,
                                        calendar: Calendar = Calendar(identifier: .gregorian)) -> [WorkflowInvocation]
  public func drain() async -> [WorkflowRunResult]
}
```

## Exact wiring snippets for the integrator

### 1. AppModel and existing desktop/task safety closures (no shared file edited by this workstream)

Add to `AppModel` (owned by integrator). Uses the existing `AgentController.world` (`DesktopWorld`), existing `approvals`, and existing `AgentPolicy` via `WorkflowSafety.defaultCheck`. `submitTask` stays `nil` to use the built-in deterministic replay through the closures; set it if an existing queue should receive runs.

```swift
// In AppModel (imports OpenfallCore are already present):
@ObservationIgnored private var automationStorage: WorkflowAutomationController?

var automation: WorkflowAutomationController {
  if let existing = automationStorage { return existing }
  let controller = WorkflowAutomationController(
    store: WorkflowStore(
      file: URL.applicationSupportDirectory
        .appendingPathComponent("Openfall")
        .appendingPathComponent("workflows.json")),
    observe: { [weak self] in
      guard let self else { throw Problem("Windwake is closing.") }
      return try await self.agent.world.observe()
    },
    perform: { [weak self] step, screen in
      guard let self else { throw Problem("Windwake is closing.") }
      try await self.agent.world.perform(step, on: screen)
    },
    approvals: { [weak self] in self?.approvals ?? Approvals() },
    safetyCheck: { context in
      // Equivalent explicit wiring of the existing safety check:
      let verdict = AgentPolicy.decide(
        context.step, on: context.screen, goal: context.goal,
        granted: context.granted, known: [], approvals: context.approvals)
      if case .allow = verdict, case .open(let app) = context.step,
        !context.granted.contains(app), !context.approvals.everyday
      {
        return .confirm("Lets Windwake read \(app) and act in it for this task.")
      }
      return verdict
    },
    submitTask: nil
  )
  automationStorage = controller
  return controller
}
```

`DesktopWorld.observe()`/`perform(_:on:)` are `@MainActor` internal methods already in `Openfall`; this snippet is compiled in the app module. The default `requestApproval`/`intervene`/`notify` hooks are replaced by `WorkflowAutomationController` with its own UI; approvals remain required.

The controller's default `submitTask = nil` executes queued runs with `WorkflowRuntime` using the `observe`/`perform`/`approvals`/`safetyCheck` closures above. If an existing task queue owns execution, wire its adapter to the exact closure signature `(QueuedWorkflowRun) async -> WorkflowRunResult`:

```swift
model.automation.submitTask = { run in
  // Existing task-queue adapter: accept the immutable run, keep parameters in memory, and return
  // the resulting WorkflowRunResult. Sensitive steps must still call the interactive approval hook.
  await existingTaskQueueAdapter.submit(run)
}
```

`existingTaskQueueAdapter.submit` is the integrator-owned adapter name; its required signature is `@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult`. If you do not have such a queue, leave `submitTask` nil; the built-in `WorkflowRunQueue` and `WorkflowRuntime` already queue and execute runs. Do not call `queue.drain()` recursively from `submitTask`.

For standalone (non-UI) wiring, the complete closure path uses `WorkflowAutomationCoordinator`:

```swift
let coordinator = WorkflowAutomationCoordinator(
  library: try store.loadLibrary(),
  hooks: hooks,                       // same hooks/closure shape shown above
  submitTask: { run in
    // Hand `run` to your existing task queue and return its WorkflowRunResult.
    await myTaskQueue.submit(workflowID: run.workflowID,
                             parameters: run.parameters,
                             invocation: run.invocation,
                             runID: run.id)
  })
for invocation in coordinator.handle(WorkflowTriggerEvent(kind: .appLaunched(app: "Safari"))) {
  _ = invocation
}
let results = await coordinator.drain()
```

### 2. Mount the automation window and Watch & Learn sheet

Add state/button to `HomeWindow` (integrator-owned) and present:

```swift
@State private var showsAutomation = false
@State private var showsWatchLearn = false

// In HomeWindow body:
.sheet(isPresented: $showsAutomation) {
  WorkflowAutomationView(controller: model.automation)
    .frame(minWidth: 920, minHeight: 640)
}
.sheet(isPresented: $showsWatchLearn) {
  WorkflowRecorderView { workflow in
    model.automation.saveWorkflow(workflow)
  }
}
```

`WorkflowAutomationView` calls `controller.setInteractive(true/false)` on appear/disappear so pending approvals do not hang when the window is closed. `WorkflowRecorderView` requires an explicit app picker choice and checked consent; while recording it keeps a floating red `RecorderIndicatorPanel` across Spaces. Its `onSave` receives a validated `WorkflowDefinition` from `RecordedDemonstration.makeWorkflow`; return the `Bool` from `saveWorkflow`.

### 3. Voice aliases and quicklinks from the existing bar

Existing bar parsing stays first for built-in commands. Intercept custom aliases/quicklinks before starting an AI task:

```swift
// In AppModel.start(), after the existing bar.startAgent assignment:
let existingStartAgent = bar.startAgent
bar.startAgent = { [weak self] request, front in
  guard let self else { return "Windwake is closing." }
  if self.automation.resolveAlias(request) != nil {
    Task { @MainActor in
      if let result = await self.automation.runPhrase(request) {
        self.record(request, result.succeeded ? .done : .stopped, result.summaryText)
      }
    }
    return nil
  }
  return existingStartAgent?(request, front)
}
```

Aliases/quicklink phrases match the whole phrase, trimmed, case-insensitive, collapsing whitespace. Only enabled, trusted definitions resolve. If a phrase requires a parameter with no default, the run asks for intervention; while the automation window is closed it stops safely and reports no run. To supply parameters, call `await model.automation.runPhrase("my phrase", parameters: ["query": "cats"])` or use `runWorkflow(id:parameters:)`; values stay in memory.

### 4. Notifications

In-app notifications already populate `controller.notifications`. For macOS notifications, wire the closure after requesting authorization (requires a signed app bundle and user permission; not enabled automatically by this code):

```swift
import UserNotifications

model.automation.onNotification = { note in
  let content = UNMutableNotificationContent()
  content.title = note.title
  content.body = note.body
  let request = UNNotificationRequest(
    identifier: note.id.uuidString, content: content, trigger: nil)
  Task { try? await UNUserNotificationCenter.current().add(request) }
}
Task {
  try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
}
```

### 5. Calendar trigger source (EventKit)

The built-in opt-in monitor handles time polling, app launches, file/folder vnode events and clipboard `changeCount`. Calendar events are intentionally a host-wired closure because adding `NSCalendarsFullAccessUsageDescription` requires editing shared build files (`scripts/build-app.sh`/`build-dmg.sh`, owned by integrator).

```swift
import EventKit

// Integrator must also add to Info.plist in build-app.sh:
//   <key>NSCalendarsFullAccessUsageDescription</key>
//   <string>Windwake uses calendar events only for automations you enable.</string>
let eventStore = EKEventStore()
let calendarAccess = try await eventStore.requestFullAccessToEvents()
guard calendarAccess else { /* show a non-blocking status */ return }

var seenCalendarEvents: [String: (start: Date, end: Date)] = [:]
NotificationCenter.default.addObserver(
  forName: .EKEventStoreChanged, object: eventStore, queue: .main
) { _ in
  Task { @MainActor in
    let now = Date()
    let predicate = eventStore.predicateForEvents(
      withStart: now.addingTimeInterval(-60), end: now.addingTimeInterval(3600), calendars: nil)
    for event in eventStore.events(matching: predicate) {
      guard let id = event.eventIdentifier, let start = event.startDate, let end = event.endDate else { continue }
      let previous = seenCalendarEvents[id]
      if previous == nil {
        seenCalendarEvents[id] = (start, end)
        if abs(start.timeIntervalSince(now)) < 60 {
          await model.automation.ingestCalendarSignal(
            WorkflowCalendarSignal(kind: .starts, calendarID: event.calendar.calendarIdentifier,
                                   title: event.title, eventID: id))
        }
      } else if previous?.start != start {
        seenCalendarEvents[id] = (start, end)
        if abs(start.timeIntervalSince(now)) < 60 {
          await model.automation.ingestCalendarSignal(
            WorkflowCalendarSignal(kind: .starts, calendarID: event.calendar.calendarIdentifier,
                                   title: event.title, eventID: id))
        }
      }
    }
  }
})
// Call model.automation.setTriggersEnabled(true) only after explicit user toggle.
```

The host must deduplicate/label transitions as `.starts`, `.ends` or `.created`; the controller's `ingestCalendarSignal` turns one signal into one trigger event. (See gaps: the core does not persist calendar transition state.)

### 6. Background triggers and clipboard opt-in

`WorkflowAutomationController` starts `WorkflowTriggerMonitor` only after the user enables the **Triggers** switch (`setTriggersEnabled(true)`). It polls time every 30 s only when an enabled, reviewed workflow has a schedule trigger; observes `NSWorkspace.didLaunchApplicationNotification` only when an enabled workflow has an app-launch trigger; opens `DispatchSource` vnode watchers for enabled file/folder trigger paths; and polls `NSPasteboard.general.changeCount` only when an enabled workflow has an explicit clipboard trigger. It never reads clipboard contents. `WorkflowTrigger` validation and `monitorConfiguration()` both require `explicitOptIn == true`. Call `model.automation.shutdown()` on app termination if desired.

### 7. Offline tests and verification

Register the new offline Swift suite in `Tests/OpenfallCoreTests/main.swift` (shared file, integrator-owned):

```swift
// Add alongside the other registered suites:
try await WorkflowAutomationTests().all()
```

Run on macOS with Swift 6.2/macOS 26 SDK:

```sh
swift run OpenfallChecks
```

Run the Linux/macOS static offline check (no Swift required):

```sh
python3 scripts/check-workflows-offline.py .
```

The Swift tests cover legacy compatibility, extended store round-trip, validation of blocked apps/parameters/aliases/triggers, untrusted import disabled→reviewed→enabled gates, export privacy and trigger exclusion, tampered/unknown/oversized share rejection, recorder consent/expiry/visibility/sensitive skipping/typed-text parameterization/action limit, deterministic replay, unattended approvals and refusals, target/ambiguous/app/failure recovery, parameter intervention, aliases, all trigger kinds and path boundaries, queue capacity/dedupe/awaitingApproval, notification preferences and coordinator/task-closure integration.

## Gaps and limits (reported honestly)

1. **Shared-file wiring is not applied by this workstream.** `AppModel`, `HomeWindow`, `QuickBar`, existing `Panel`, `Tests/OpenfallCoreTests/main.swift`, `scripts/check-readiness.sh`, `build-app.sh`/`build-dmg.sh` and `README.md`/`DEVELOPMENT.md` were not edited. The snippets above are exact integration points. The Swift suite was not run here because this Linux environment has no Swift toolchain; only the Python offline check was runnable. The existing `Workflows` popover in `Panel.swift` continues to show only legacy-compatible workflows via `load()`; full management is in the new `WorkflowAutomationView`.
2. **Watch & Learn UI scope.** The app-layer recorder records semantic control activations resolved through Accessibility on left mouse-up and text-field values when focus/click leaves the field or Stop is pressed. It does not capture scroll gestures, keyboard shortcuts, menu selections, drags, or app-switch steps inside a single recording (the core supports `.scroll`/`.shortcut` events and `.openApp` actions for an AX event source or manual editing). Text entry is deliberately reduced to an empty, sensitive, required parameter named after the field—users must set values/parameters before deterministic replay. Secure fields and sensitive labels are skipped and never read; heuristically mislabeled ordinary fields are not solved (the text is still never persisted). One recording is scoped to one consented app; clicking another app is ignored. The floating panel has Stop and the sheet `onDisappear` cancels recording, so no hidden recording path exists.
3. **No live trigger or EventKit adapter in core.** Time polling uses 30 s ticks; file/folder watching uses vnode events, so it cannot always distinguish `created` from `modified` on a directory (vnode write maps to `.modified`; created/modified/deleted/renamed events are accepted from host closures too), only watches paths that exist when enabled, and stops if a path disappears. Calendar triggers need the integrator EventKit snippet and `NSCalendarsFullAccessUsageDescription`; transition deduplication (starts/ends/created) is the host's responsibility. Clipboard triggers report change counters only. Background triggers run only while Windwake is running with the explicit Triggers toggle on.
4. **Approvals and resume.** A deferred/unattended `needsApproval` result moves the queue entry to `awaitingApproval`, sends a notification and never auto-runs. There is no persisted resume-past-approval checkpoint: after approval the user must run again (or the host must re-enqueue) and every sensitive action is checked again. The controller's interactive approval/recovery sheets are only active while `WorkflowAutomationView` is on screen; outside it, runs stop/defer safely.
5. **Import/export trust.** Shares are validated but not cryptographically signed; "review" is an explicit user acknowledgement in this store, not identity verification. Name/alias/phrase collisions reject an import instead of auto-renaming; imports assign new UUIDs and remap quicklinks. Export excludes untrusted imports, strips sensitive defaults and triggers unless opted in, but non-sensitive parameter defaults and action templates are included (review text hides parameter values in the UI, though a user opening the JSON can see non-sensitive defaults). No cloud sync/publication exists.
6. **Scheduling details.** Recurrence is evaluated on event ticks with at most one catch-up firing per workflow when missed; intervals anchor at workflow creation time (`createdAt`), and schedules do not fire before `createdAt`. Time zones require IANA identifiers. There is no background daemon, persistence of last-fired state across launches, retry backoff for failed triggers, or calendar-trigger live implementation in core. Notifications default to in-app; system notifications require the host wiring and permission.
7. **Workflow language limits.** No shell/script/arbitrary key/coordinate actions exist by design. Actions are semantic and capped at 30; templates render into search queries, control/field labels and typed values only; URLs must be http(s) without credentials; blocked apps and sensitive-field typing are refused statically and at runtime. Existing `Panel` still has its original five-app legacy workflow limitations for the old popover, while new definitions support any non-blocked app target resolved by the host executor.
