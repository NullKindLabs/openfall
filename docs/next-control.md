# Desktop control and accessibility roadmap (next)

Owner: control / accessibility workstream. Everything below is implemented in the owned files and runs **offline** (no shell, no raw coordinate step from the model, no new capture permission, no audio/video upload).

Owned production files:

- `Sources/OpenfallCore/AgentTypes.swift` — pure control types, geometry, paces, numbering, grid, explainer, dwell engine, Voice Control command parser, outcome and status.
- `Sources/OpenfallCore/AgentPolicy.swift` — `judgeGesture` for user-started guarded pointer gestures.
- `Sources/OpenfallCore/Approvals.swift` — `Approvals.pointer` (extra pointer questions, default on; structural refusals never change).
- `Sources/OpenfallCore/AgentLoop.swift` — pause/resume, live steering, undo stack, bounded observation retry, safe checkpoints.
- `Sources/Openfall/DesktopWorld.swift` — pacing, background AX actions, target highlight / agent cursor callbacks, verified pointer targets, numbered survey, guarded pointer click/dwell/drag, window and scroll commands, mouse takeover guard.
- `Sources/Openfall/Desktop.swift` — `activates:` option for background opening.
- `Sources/Openfall/AgentController.swift` — orchestration, persistence, Voice Control dispatch, dwell sampler, Esc/stop cleanup.
- `Sources/Openfall/ControlOverlay.swift` — click-through multi-display overlay (distinct agent cursor, highlights, annotations, numbered badges, grid, dwell ring, takeover banner).
- `Sources/Openfall/ControlViews.swift` — `ControlCenterView`, `ControlSettingsSection`, `ControlAgentActions`, `ControlAccessibility`.

New tests:

- `Tests/OpenfallCoreTests/ControlTests.swift` (Swift, macOS 26; register in `main.swift` — reserved for the integrator).
- `scripts/check-control-offline.py` (Python 3, Linux/macOS; run `python3 scripts/check-control-offline.py`).

**Shared files were not edited** (`AppModel.swift`, `Panel.swift`, `SettingsPages.swift`, `HomeWindow.swift`, `QuickBar.swift`, `AgentCard.swift`, `Tests/OpenfallCoreTests/main.swift`). Integration snippets are in [Shared-file integration](#shared-file-integration).

---

## What works now

| Roadmap item | Behavior | Where |
| --- | --- | --- |
| Live interruption / steering | `AgentLoop.steer(_:)` queues a user instruction. It is applied before the next model decision and before any step runs, drops any stale planned batch, and **never approves** a pending confirmation or visual-consent question. If a model reply or approved step is held back by steering, it is discarded and the model re-decides with the instruction. | `AgentLoop`, `AgentController.steer` |
| Pause and resume | `AgentLoop.pause()` pauses between steps; a provider request already in flight may return, then the loop holds before acting/asking/finishing. `resume()` continues from the same place. `stop()` / Esc while paused releases the gate immediately. Pause applies while `thinking`/`acting`; answering/approving is already user-gated. | `AgentLoop.isPaused/pauseReason/canPause/canResume`, `AgentController.pause/resume` |
| Intentional mouse takeover and return | `AgentController.takeOverPointer()` pauses the task, hides the agent cursor, shows a “You have the mouse” banner and marks the pointer user-owned. `DesktopWorld.perform` refuses agent steps while takeover is active. `returnControl()` hands the pointer back and resumes. | `AgentController`, `DesktopWorld.pointerTakenOver`, `ControlOverlay` |
| Distinct visual cursor | The overlay draws Windwake's own ring + “Windwake” tag, never the system arrow. Agent AX actions show it on the target centre until the action settles. | `ControlOverlayController.setCursor`, `DesktopWorld.focus(on:label:)` |
| Target highlighting and screen annotations | Before an agent action the target frame gets a halo + label; failures/refusals and explanations can show timed callouts. | `ControlHighlight`, `ControlAnnotation`, `DesktopWorld.onHighlight/onCursor`, `ControlOverlayController.annotate` |
| Careful / balanced / fast pacing | Persisted `ControlPace` changes key delay (36/12/4 ms), post-action settle (120/30/0 ms), drag step delay and scroll fraction (0.45/0.70/0.95). Pacing never changes approvals. | `ControlPace`, `DesktopWorld.pace`, `AgentController.setPace` |
| Multi-monitor | Overlay spans the union of `NSScreen.screens`; display space ↔ Cocoa conversion helpers are pure and tested; every guarded pointer action and scroll verifies the point lies on an active display and inside the app's front window. Grid covers a window spanning displays. | `ControlGeometry`, `DesktopWorld.activeDisplayBounds/pointIsOnDisplay`, `ControlOverlay.unionFrame/applyFrame` |
| Safe drag/drop and guarded coordinate actions | Only user-started `ControlGesture`s (`click`, `dwell`, `drag`) can reach coordinates. Policy refuses blocked apps, password fields, non-finite/off-display/off-target points, cross-app drags and unarmed pointer control; drags and unnamed spots ask unless pointer questions are off. `DesktopWorld` re-verifies owner PID, role, label, secure input, display and front window right before posting; drags are confined to the app's front window, never put files/text on a pasteboard, and always release the mouse button in a `defer`. | `AgentPolicy.judgeGesture`, `DesktopWorld.performGuardedGesture/verifyPointerTarget/postClick/postDrag` |
| Error recovery | Observation failures retry twice with 300 ms backoff before failing the task; failures still feed `FAILED:` history. `AgentController.retryLastTask()` retries the most recent request with fresh permission checks. `undoLast()` refuses when the field changed or is gone. | `AgentLoop.observeScreen`, `AgentController.retryLastTask`, `AgentLoop.undoLast` |
| Background where supported | Persisted `backgroundPreferred` opens apps with `activates = false`, tries Accessibility `AXPress` on targets without raising the app, reads in the background, and falls back to raising the app when a read exposes no controls or a control has no press action. Typing and key presses still require the app in front. | `Desktop.activates`, `DesktopWorld.observed/perform(.open/.click)`, `AgentController.setBackgroundPreferred` |
| Undo reversible steps | After a successful non-submit text entry or scroll, an in-memory, capped (16) undo entry is recorded (never logged/sent). `undoLast()` re-observes, finds the unique same-kind/same-label field, requires its current value to equal what Windwake typed, and restores the previous value, or scrolls the opposite way. Secure fields, submit typing and arbitrary clicks are not undoable. | `AgentLoop.UndoEntry/UndoResult/undoLast`, `AgentController.undoLast` |
| Voice Control style numbering & grid | `ControlNumbering` numbers up to 99 enabled controls with usable frames in reading order; badges and dashed outlines are drawn. `ControlGrid` is an A–L / 1–10 grid (default 8×6) over the front window, with pill cell labels. Numbered clicks use verified AX `AXPress` (centre-click fallback) rather than raw coordinates. | `ControlTarget`, `NumberedTarget`, `ControlGrid`, `DesktopWorld.controlSurvey/performSurveyClick`, `AgentController.showNumbers/clickNumber/showGrid/clickGrid` |
| Dwell clicking | Off by default. A 33 ms sampler hit-tests the pointer (cached while still), runs a deterministic `DwellClickEngine` (default 1.2 s hover, 14 pt slop, fires once per stable hover, re-arms on leaving or target change), draws a progress ring, and only dwell-clicks when Windwake is idle/paused/finished. | `DwellClickEngine`, `AgentController.setDwellEnabled/sampleDwell`, overlay `dwellLayer` |
| Scrolling & window management | User commands scroll up/down/left/right and cycle, minimise or zoom the front window of the task app (or frontmost other app when idle), restricted to non-blocked apps. | `VoiceControlCommand`, `DesktopWorld.performScrollCommand/performWindowCommand` |
| Explain pointed elements | `ElementExplainer` produces plain-language descriptions for numbered or pointed elements with role, label, state and hint; secure fields say off limits and never include values. The controller announces the text and shows a callout. | `ElementExplainer`, `AgentController.explainPointer/explainNumber` |
| Accessible keyboard / VoiceOver / contrast | `ControlCenterView` uses real focusable buttons, labels, hints, values and headings; state changes post VoiceOver announcements; `WordButton`/existing views remain keyboard reachable. Both explicit “High contrast overlay” and system Increase Contrast switch the overlay to thick yellow/black high-contrast styling. | `ControlViews.swift`, `ControlOverlayCanvas` (`colorSchemeContrast`) |

### Safety invariants preserved

- **No raw untrusted action execution.** `AgentStep` is unchanged; `AgentPrompt` has no coordinate, drag, pointer, shell or app-launch-by-path steps. Coordinates can only come from `AgentController` methods started by a person (UI/voice command) or the dwell sampler. Nothing invokes a shell or pasteboard.
- **Blocked apps stay off limits** for agent steps, numbering, pointer gestures, dwell, window/scroll commands and drags (`AgentPolicy.blockedApps`; `isBlocked` checked in policy and again in `DesktopWorld`).
- **Password fields** are never read (no `kAXValueAttribute` read for secure roles), never numbered/clickable (policy refuses; `performSurveyClick`/`performGuardedGesture` refuse), and `IsSecureEventInputEnabled()` blocks guarded actions, typing and drags.
- **Permissions:** `AXIsProcessTrusted()` is checked before surveys, pointer targets, guarded gestures, numbered clicks, window/scroll commands; `AgentController.start` still prompts and refuses without it.
- **Approvals & consent:** `AgentPolicy.decide` and the visual-consent hook are unchanged. Steering never calls `respond`/`answer`/`resolveVisualConsent`. Pointer drags/unnamed spots go through `Approvals.pointer` and `AgentController.confirmPointerAction` (defaults to declining).
- **Emergency stop:** global Esc stops both capture and loop, and now also releases any pause gate and cleans overlay/takeover state (`AgentLoop.stop` → `release()`; `AgentController.changed` → `cleanupTransientControl`). `clear()` and new `start()` reset pause/steering/undo.
- **Capture isolation:** overlay and control files import only AppKit/SwiftUI/Observation/OpenfallCore; no ScreenCaptureKit, no audio/video, no new privacy prompt. `scripts/check-privacy.sh` stays green.

---

## API reference

### Pure core (`OpenfallCore`)

```swift
// Coordinates (global display space: main-display top-left origin, y down; same as AX/CG events)
public struct ControlPoint: Equatable, Sendable { let x, y: Double; var isFinite: Bool }
public struct ControlRect: Equatable, Sendable {
  let x, y, width, height: Double
  var minX, minY, maxX, maxY, midX, midY: Double
  var center: ControlPoint
  var isUsable: Bool
  func contains(_ point: ControlPoint) -> Bool
  func insetBy(_ amount: Double) -> ControlRect
  func intersects(_ other: ControlRect) -> Bool
  func union(_ other: ControlRect) -> ControlRect
}
public enum ControlGeometry {
  static func cocoaPoint(fromDisplay:primaryHeight:) -> ControlPoint
  static func cocoaRect(fromDisplay:primaryHeight:) -> ControlRect
  static func overlayPoint(fromDisplay:overlayDisplayOrigin:) -> ControlPoint
  static func overlayRect(fromDisplay:overlayDisplayOrigin:) -> ControlRect
}

public enum ControlPace: String, CaseIterable, Hashable, Sendable { case careful, balanced, fast
  var label, detail: String
  var keyDelayMilliseconds: Int      // 36 / 12 / 4
  var postClickMilliseconds: Int     // 120 / 30 / 0
  var scrollFraction: Double         // 0.45 / 0.70 / 0.95
  var keyDelay, postClickDelay: Duration
  static func from(raw: String?) -> ControlPace  // unknown/nil → .balanced
}

public struct PointerTarget: Equatable, Sendable {
  let app: String; let bundleID: String?; let pid: Int32
  let role, label: String; let isSecure, isText: Bool
  let frame: ControlRect?; let isBlockedApp: Bool
  var spokenName: String; var identityKey: String
}
public enum ControlGesture: Equatable, Sendable {
  case click(at: ControlPoint, target: PointerTarget?)
  case dwell(at: ControlPoint, target: PointerTarget)
  case drag(from: ControlPoint, to: ControlPoint, source: PointerTarget, destination: PointerTarget)
  var isDrag: Bool; var summary: String
}

public struct ControlTarget: Equatable, Sendable {
  let id: Int; let kind: ScreenControl.Kind; let label: String
  let isSecure, isEnabled: Bool; let frame: ControlRect?
  var spokenName: String
}
public struct NumberedTarget: Equatable, Sendable { let number: Int; let target: ControlTarget; var spokenLabel: String }
public enum ControlNumbering { static let maxNumbers = 99; static func numbered([ControlTarget]) -> [NumberedTarget] }

public struct GridCell: Equatable, Sendable { let label: String; let frame: ControlRect; var center: ControlPoint }
public enum ControlGrid {
  static let defaultColumns = 8, defaultRows = 6, maxColumns = 12, maxRows = 10
  static func columnLabel(_ index: Int) -> String?
  static func normalizedLabel(_ text: String) -> String?
  static func isValidLabel(_ label: String) -> Bool
  static func cells(in:columns:rows:) -> [GridCell]       // A1…H6 by default
  static func cell(named:in:columns:rows:) -> GridCell?
  static func cell(at:in:columns:rows:) -> GridCell?
}

public enum ElementExplainer {
  static func kindWords(_ role: String) -> String
  static func kindWords(_ kind: ScreenControl.Kind) -> String
  static func hint(for: ScreenControl.Kind) -> String
  static func hint(forRole: String, isText: Bool) -> String
  static func explain(_ target: ControlTarget, number: Int? = nil, secureInput: Bool = false) -> String
  static func explain(_ target: PointerTarget, secureInput: Bool = false) -> String
}

public struct ControlHighlight: Equatable, Sendable { enum Style { case target, action, refusal }; let frame: ControlRect; let label: String; let style: Style }
public struct ControlAnnotation: Identifiable, Equatable, Sendable { let id: UUID; let frame: ControlRect; let text: String; let style: ControlHighlight.Style }
public struct DwellClickEngine: Sendable {
  struct Configuration: Equatable, Sendable { let duration: TimeInterval; let movementTolerance: Double } // clamps 0.2s / 2pt
  struct Event: Equatable, Sendable { enum Kind { case started, cancelled, fired }; let kind: Kind; let targetID: String?; let point: ControlPoint }
  private(set) var targetID, anchor, startedAt, progress, didFire
  var isHovering: Bool
  mutating func reset()
  mutating func update(point:targetID:now:enabled:configuration:) -> Event?
}
public enum ControlWindowCommand: String, CaseIterable, Sendable { case nextWindow, previousWindow, minimize, zoom; var label: String }
public enum VoiceControlCommand: Equatable, Sendable {
  case showNumbers, hideNumbers, showGrid, hideGrid
  case clickNumber(Int), clickGrid(String)
  case pause, resume, stop, undo
  case takeOverMouse, handBackMouse
  case scroll(String), nextWindow, previousWindow, minimizeWindow, zoomWindow
  case explainNumber(Int), explainThis
  static func parse(_ raw: String) -> VoiceControlCommand?   // strict; no shell/open-app commands
}
public enum ControlOutcome: Equatable, Sendable { case done(String), refused(String); var message: String; var isDone: Bool }
public struct ControlStatus: Equatable, Sendable {
  enum Activity: String, Sendable { case idle, working, paused, awaitingUser, mouseTakenOver, finished, stopped }
  let activity, pauseReason, pendingSteering, canUndo, pace, backgroundPreferred,
      pointerControlEnabled, dwellEnabled, numbersVisible, gridVisible, pointerTakenOver, message
  var isPaused: Bool; var badgeText: String
}
```

`VoiceControlCommand.parse` accepts: `show/hide numbers` (and “numbered elements”), `show/hide grid`, `click 3`, `choose number 3`, `click B3` / `click cell B3` / `tap b3`, `dwell 2`, `pause`, `resume`, `stop`, `undo` / `undo last step`, `take over mouse`, `hand back control` / `hand back mouse`, `scroll up/down/left/right`, `next/previous window`, `minimize/minimise window`, `zoom/maximize window`, `explain 4`, `what is 4`, `explain this` / `explain pointer`. Everything else returns `nil`.

### `AgentPolicy.judgeGesture` / `Approvals`

```swift
public static func judgeGesture(
  _ gesture: ControlGesture, on screen: ScreenState, goal: String,
  granted: Set<String>, approvals: Approvals = .all, pointerArmed: Bool = false
) -> Verdict
```

Rules, in order:

1. Screen's app blocked → `.refuse`.
2. Non-finite point or `pointerArmed == false` → `.refuse` (“Guarded pointer control is off…”).
3. Target app blocked/`isBlockedApp` → `.refuse`; not in `granted` → `.confirm` (“has not been allowed to act in … yet”).
4. Empty role or non-positive pid → `.refuse`; `isSecure` → `.refuse("Password fields are off limits.")`; target frame unusable or point outside it → `.refuse`.
5. Drag requires same pid and app for both targets (`"Dragging between apps is off limits."`), and checks both endpoints.
6. `.click` with nil target, unnamed target, and all drags → `.confirm` unless `!approvals.everyday && approvals.pointer` (user switched pointer questions off).
7. Named click/dwell on a verified target with pointer control armed → `.allow`.

`Approvals` keeps existing initializers: `Approvals(everyday:serious:)` and `Approvals(everyday:serious:pointer:)`; `Approvals()` = no everyday questions, serious on, pointer questions on; `Approvals.all` = everyday + serious + pointer questions on. Pointer questions only add a second question for user-started drags/unnamed spots; no structural refusal is ever skipped.

### `AgentLoop` (all `@MainActor`)

```swift
public private(set) var isPaused: Bool
public private(set) var pauseReason: String
public private(set) var pendingSteering: [String]
public private(set) var undoStack: [UndoEntry]           // cap 16, in memory only
public var canPause: Bool                                 // state is thinking/acting and not paused
public var canResume: Bool
public var canUndo: Bool
public var nextUndoSummary: String?
@ObservationIgnored public var onControlChange: (() -> Void)?

@discardableResult public func pause(_ reason: String = "Paused by the user.") -> Bool
@discardableResult public func resume() -> Bool
@discardableResult public func steer(_ instruction: String) -> Bool
public func undoLast() async -> UndoResult
public enum UndoEntry: Equatable, Sendable { case text(kind:label:previous:typed:), scroll(direction:) }
public enum UndoResult: Equatable, Sendable { case undone(String), nothingToUndo, busy(String), refused(String) }
```

- `pause()` triggers `onControlChange` and `onChange(state)` so existing UI observers refresh; `state` is unchanged (no new `State` case, so existing exhaustive switches keep compiling). A paused task still has `state.isActive == true`; `stop()`/Esc work.
- Safe checkpoints: top of every step (before decision), right after a model reply (before answer/ask/confirm/act), before every action after approvals, and after an action before the next read.
- If `steer` arrives after a reply or approval but before the action, the action is held back (`Held back, because you steered: …`).
- `undoLast()` requires `!state.isActive || isPaused`; it re-observes through `world.observe()` (no retry wrapper), refuses if blocked field/control gone/value changed; on success removes the entry, appends `Entry(text: "Undo: …", outcome: .done)` and queues `USER UNDO: …` into model history for a paused run.
- Observation recovery: `observeScreen(run:)` retries any non-cancellation `world.observe()` error twice (300 ms apart) before rethrowing; cancellation/stop is immediate.
- Undo is recorded only for successful `.type(id:text:submit:false)` when the original control accepted text, was not secure, text was non-empty and old value ≤ 500 chars, and for every successful `.scroll(direction:)`. Submit typing, clicks, secure fields and presses are never recorded. `start()`/`clear()` reset pause, steering and undo.

### `DesktopWorld` / `Desktop` (AppKit, `@MainActor`)

```swift
var pace: ControlPace                     // default .balanced
var backgroundPreferred: Bool             // default false
var onHighlight: ((ControlHighlight?) -> Void)?
var onCursor: ((ControlPoint?) -> Void)?
private(set) var pointerTakenOver: Bool
var taskAppName: String?                  // live task app display name
var isSecureInputActive: Bool
func takeOverPointer() / func returnPointer()

func controlSurvey(preferTaskApp: Bool = true) async -> ControlSurveyResult
// .ready(ControlSurvey(app, window, windowFrame, targets, screen, elements, pid)) | .refused(String) | .unavailable(String)
func pointerTarget(at point: ControlPoint) -> PointerTarget?
func performSurveyClick(_ survey: ControlSurvey, target: ControlTarget) async throws -> String
func performGuardedGesture(_ gesture: ControlGesture) async throws -> String
func performWindowCommand(_ command: ControlWindowCommand, preferTaskApp: Bool = true) async throws -> String
func performScrollCommand(_ direction: String, preferTaskApp: Bool = true) async throws -> String
```

- `Desktop.perform(_:target:pid:expected:activates:)` adds `activates: Bool = true`; `.open` sets `OpenConfiguration.activates = activates` and only calls `unhide()` when activating. Calculator still waits for a window; in background mode it does not demand active/front.
- `perform` refuses every step while `pointerTakenOver`. It highlights/focuses AX targets (cursor at element centre) and uses `pace.keyDelay` between typed chunks, `pace.postClickDelay` after clicks/scrolls and `pace.scrollFraction` for wheel deltas.
- Background mode (`backgroundPreferred`): `observe()` skips the initial raise (the existing empty-control fallback still raises), `perform(.open)` opens without activating, and `.click` tries `AXPress` on the verified background element before falling back to bringing the app forward + centre click. Typing, key presses and scrolling still raise the app. `browse` opens URLs with `activates = !backgroundPreferred`.
- `controlSurvey` reads the task app when preferred (or the frontmost non-Windwake window app via owner-PID/layer metadata only), builds `ControlTarget`s with AX frames and enabled state, and never reads values. It is read-only and does not consume pixels or titles.
- `pointerTarget(at:)` is an AX system-wide hit test that never reads `kAXValueAttribute`; it returns nil outside active displays.
- `performSurveyClick` re-verifies exact element pid, non-secure role/subrole, kind, enabled state and label; tries `kAXPressAction` (works in background); falls back to centre click only after raising, and refuses if the user holds the pointer.
- `performGuardedGesture` requires Accessibility trust, no secure input, no pointer takeover; resolves the live app by pid/name; re-hit-tests at the point and requires matching pid/role/label plus point inside the front window rect and on an active display; refuses blocked/secure targets and cross-app drags; posts tagged (`eventSourceUserData = eventTag`) mouse events; `postDrag` warps, presses, drags 12 steps (paced), and always posts `leftMouseUp` in `defer` at the last point.
- `performWindowCommand`: requires ≥2 windows for next/previous, raises/main-focuses the chosen window; minimize sets `kAXMinimizedAttribute`; zoom presses `kAXZoomButtonAttribute` when available, else resizes to the display bounds inset 24 pt. `performScrollCommand` supports up/down/left/right with owner-hit-tested points.

### `AgentController` (AppKit/SwiftUI, `@MainActor @Observable`)

Owned observable state (all persisted settings use `UserDefaults`):

| Property / method | Key | Default |
| --- | --- | --- |
| `pace`, `setPace(_:)` | `windwake.control.pace` | `.balanced` |
| `backgroundPreferred`, `setBackgroundPreferred(_:)` | `windwake.control.background` | `false` |
| `pointerControlEnabled`, `setPointerControlEnabled(_:)` | `windwake.control.pointer` | `false` |
| `dwellEnabled`, `setDwellEnabled(_:)` | `windwake.control.dwell` | `false` (enabling also enables pointer control) |
| `highContrastOverlay`, `setHighContrastOverlay(_:)` | `windwake.control.highContrast` | `false` |
| `numbersVisible`, `numberedTargets` | — | `false`, `[]` |
| `gridVisible` | — | `false` |
| `pointerTakenOver` | — | `false` |
| `lastControlMessage`, `lastExplanation` | — | `""` |
| `controlStatus` | — | derived `ControlStatus` |

```swift
// Lifecycle
@discardableResult func pause() -> Bool
@discardableResult func resume() -> Bool
@discardableResult func steer(_ instruction: String) -> Bool
@discardableResult func takeOverPointer() -> Bool
@discardableResult func returnControl() -> Bool
@discardableResult func undoLast() async -> AgentLoop.UndoResult
@discardableResult func retryLastTask() -> String?

// Elements / pointer / voice
@discardableResult func showNumbers() async -> ControlOutcome
@discardableResult func hideNumbers() -> ControlOutcome
@discardableResult func showGrid() async -> ControlOutcome
@discardableResult func hideGrid() -> ControlOutcome
@discardableResult func clickNumber(_ number: Int) async -> ControlOutcome
@discardableResult func clickPoint(_ point: ControlPoint) async -> ControlOutcome
@discardableResult func drag(from: ControlPoint, to: ControlPoint) async -> ControlOutcome
@discardableResult func clickGrid(_ label: String) async -> ControlOutcome
@discardableResult func explainNumber(_ number: Int) async -> ControlOutcome
@discardableResult func explainPointer() -> ControlOutcome
@discardableResult func handleVoiceControl(_ raw: String) async -> ControlOutcome

// Callbacks for UI integration
@ObservationIgnored var onControlStatusChange: (() -> Void)?
@ObservationIgnored var confirmPointerAction: ((String) async -> Bool)?
```

Semantics:

- `pause()` returns false while awaiting approval/input (`canPause` false) and explains that pause applies between steps. `resume()` refuses while the user holds the mouse.
- `takeOverPointer()` requires `canPause`, pauses first, then sets takeover/hides agent cursor/shows banner; refuses while awaiting user or idle. `returnControl()` always returns when takeover is active and resumes.
- `undoLast()` works while paused or after finish/stop; sets message and announces.
- `clickNumber` re-surveys, re-number-attaches, runs `AgentPolicy.decide(.click(id), on: survey.screen, goal: loop.goal, granted: [app], approvals:)` (risky labels/empty labels/drag-less pointer policies still ask), then `performSurveyClick`. It does **not** require pointer control because it uses Accessibility press rather than coordinates.
- `showGrid`/`clickGrid`/`clickPoint`/`drag`/dwell gestures require `pointerControlEnabled`. `clickGrid` refreshes the survey/grid, maps cell label → centre, hit-tests, then `performGesture` runs `judgeGesture` (with `confirmPointerAction` for `.confirm`) and `world.performGuardedGesture`. `drag(from:to:)` snapshots the readable source and destination targets first and refuses cross-app or non-control endpoints; the world additionally requires both ends inside the same front window. While a task is active, pointer/grid/dwell/drag gestures must target the task app.
- `explainNumber`/`explainPointer` are read-only; they fill `lastExplanation`, annotate the overlay, announce to VoiceOver, and return `.done(text)`.
- Dwell sampling runs only when `dwellEnabled && pointerControlEnabled`; it skips while the agent is actively working (must be idle/paused/finished), skips secure input, caches hit tests while the pointer is still, and refreshes every 0.25 s. A fired dwell calls the same guarded gesture path (policy + `confirmPointerAction` for unnamed/secure issues; secure always refused).
- Cleanup: task finish/stop/idle clears numbers, grid, annotations, cursor, takeover and re-arms dwell; win termination stops capture, restores AX flags and dismisses the overlay; Esc still emergency-stops.
- `ControlAccessibility.announce` posts `.announcementRequested` to VoiceOver.

Direct call examples for other workers:

```swift
_ = agent.loop.pause()                               // loop-only pause (AgentCard/QuickBar with just a loop)
_ = agent.pause()                                    // controller pause with messages + VoiceOver announcement
_ = agent.resume()
_ = agent.steer("Use the second account")             // queued, never approves a question
_ = agent.takeOverPointer(); _ = agent.returnControl()
_ = await agent.handleVoiceControl("click 3")        // strict control-layer dispatch
Text(agent.controlStatus.badgeText)                  // Ready / Working / Paused / Waiting for you / Mouse is yours
```

### UI files

- `ControlOverlayController` (`Sources/Openfall/ControlOverlay.swift`): `@MainActor`, owns `ControlOverlayModel` + `ControlOverlayPanel` (`canBecomeKey == false`, `canBecomeMain == false`, `ignoresMouseEvents = true`, `isOpaque = false`, `hasShadow = false`, `level = .statusBar`, `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]`, `orderFrontRegardless()`), an `NSHostingView<ControlOverlayCanvas>` spanning the union of screens, and screen-change observer. API: `setCursor(_:)`, `setTarget(_:)`, `setPointerTakenOver(_:)`, `setNumbered(_:)`, `setGrid(_:)`, `setDwell(_:progress:)`, `setHighContrast(_:)`, `annotate(_:duration:)`, `clearTask()`, `dismiss()`.
- `ControlCenterView(agent:)`: complete control panel (status, pause/resume/stop, takeover/hand back, live steer field, undo, numbers/grid/explain, guarded pointer & dwell toggles, pace picker, background & high-contrast toggles, message/explanation text). Every control has an accessibility label/hint; headings use `.isHeader`; contrast follows `colorSchemeContrast` and `highContrastOverlay`.
- `ControlSettingsSection(agent:)`: `Section` for `SettingsForm`.
- `ControlAgentActions(loop:)`: compact Pause/Resume + Steer row for `AgentCard` (works from the loop alone).
- `ControlAccessibility.announce(_:)`.

---

## Shared-file integration

These files are reserved for the integrator and were **not** modified. The snippets match the current files in this branch. Apply only what is useful; the control files compile on their own without them (the overlay and controller are instantiated by `AgentController`).

### 1. `Sources/Openfall/AppModel.swift`

Persist the new pointer-question approval and wire pause/voice-control into the bar.

In `approvals` (`didSet`):

```swift
  var approvals: Approvals {
    didSet {
      UserDefaults.standard.set(approvals.everyday, forKey: "asksEveryday")
      UserDefaults.standard.set(approvals.serious, forKey: "asksSerious")
      UserDefaults.standard.set(approvals.pointer, forKey: "asksPointer")
    }
  }
```

In `init()`:

```swift
    approvals = Approvals(
      everyday: defaults.bool(forKey: "asksEveryday"),
      serious: defaults.object(forKey: "asksSerious") as? Bool ?? true,
      pointer: defaults.bool(forKey: "asksPointer"))
```

In `start()` next to the existing `bar.isAgentActive = …` wiring:

```swift
    bar.isAgentPaused = { [agent] in agent.loop.isPaused || agent.pointerTakenOver }
    bar.handleVoiceControl = { [weak self] raw in
      guard let self else { return }
      Task { @MainActor in _ = await self.agent.handleVoiceControl(raw) }
    }
    agent.onControlStatusChange = { [weak self] in
      guard let self else { return }
      // Optional: refresh any bar/menu button that mirrors `agent.controlStatus`.
      self.bar.agentChanged(self.agent.loop.state)
    }
```

`SettingsPages.swift` already receives `model`; add the Control section there (below). If you add a pointer-approval toggle in `SettingsForm.permissions`, bind it with `Binding(get: { model.approvals.pointer }, set: { model.approvals.pointer = $0 })` and title “Ask before guarded pointer drags and unnamed spots”.

### 2. `Sources/Openfall/Panel.swift`

After the `AgentCard(loop: agent.loop, observationStatus: { agent.observationStatus })` call in `ScrollView`'s VStack (currently around line 629), show the control center whenever there is something to control:

```swift
      AgentCard(loop: agent.loop, observationStatus: { agent.observationStatus })
      if agent.loop.state.isActive || agent.loop.isPaused || agent.loop.canUndo
        || agent.numbersVisible || agent.gridVisible || agent.pointerTakenOver
      {
        ControlCenterView(agent: agent)
          .padding(.horizontal, 4)
      }
```

`Panel` already owns `@State var agent = AgentController()`, and `ControlCenterView` reads `agent.loop` (observable) and `agent` (observable), so pause/resume/steer render without extra bindings. If the panel should stay compact, host `ControlCenterView(agent: agent)` in the existing settings popover instead (`showSettings` at line ~155), or add a `.popover(isPresented: $showControl)` next to the gear button.

To let the preview flow also start with guarded pointer control armed for the task, call `agent.setPointerControlEnabled(true)` before `agent.start(...)` only when a user explicitly toggled it; do not enable silently.

### 3. `Sources/Openfall/SettingsPages.swift`

Add a Control tab (or fold the section into `permissions`).

```swift
enum SettingsPage: String, CaseIterable {
  case general = "General"
  case voice = "Voice"
  case ai = "AI"
  case permissions = "Permissions"
  case control = "Control"
}
```

In `SettingsView.body`'s `TabView`:

```swift
      Tab(SettingsPage.control.rawValue, systemImage: "cursorarrow.rays", value: .control) {
        SettingsForm(model: model, page: .control)
      }
```

In `SettingsForm.body` switch:

```swift
      case .control: control
```

In `SettingsForm` add:

```swift
  @ViewBuilder private var control: some View {
    ControlSettingsSection(agent: model.agent)
  }
```

Optional pointer-approval row in `permissions` (below the existing serious toggle):

```swift
      toggle(
        "Ask before guarded pointer drags and unnamed spots",
        "Grid clicks, dwell clicks and drags still verify the app, window and control first. Password fields and blocked apps are always refused.",
        Binding(
          get: { model.approvals.pointer },
          set: { model.approvals.pointer = $0 }))
```

### 4. `Sources/Openfall/HomeWindow.swift`

Add a state flag near `@State private var showsDrawer = true`:

```swift
  @State private var showsControl = false
```

In `header(isNarrow:)`, next to the existing Settings `Button` (currently around lines 144–160), add:

```swift
      Button {
        showsControl.toggle()
      } label: {
        Image(systemName: model.agent.loop.isPaused ? "play.circle" : "cursorarrow.rays")
      }
      .buttonStyle(SymbolButton())
      .accessibilityLabel("Desktop control")
      .accessibilityValue(model.agent.controlStatus.badgeText)
      .accessibilityHint("Pause, steer, take over the mouse, show numbers or a grid.")
      .help("Desktop control")
      .popover(isPresented: $showsControl, arrowEdge: .bottom) {
        ControlCenterView(agent: model.agent)
          .frame(width: 360)
          .padding(4)
      }
```

If you prefer inline controls while a task runs, also insert under the `AgentCard(...)` in `heroStage`:

```swift
        if task.state.isActive || task.isPaused {
          ControlCenterView(agent: model.agent)
            .frame(maxWidth: 420)
            .padding(.horizontal, isNarrow ? 18 : 30)
            .padding(.bottom, 16)
        }
```

Optionally add to `MenuBarContents` after the request-bar button:

```swift
    if model.agent.loop.isPaused {
      Button("Resume Windwake") { _ = model.agent.resume() }
    } else if model.agent.loop.canPause {
      Button("Pause Windwake") { _ = model.agent.pause() }
    }
    if model.agent.pointerTakenOver {
      Button("Hand back mouse") { _ = model.agent.returnControl() }
    }
```

### 5. `Sources/Openfall/QuickBar.swift`

Add properties next to `isAgentActive` / `stopAgent`:

```swift
  @ObservationIgnored var isAgentPaused: (() -> Bool)?
  @ObservationIgnored var handleVoiceControl: ((String) -> Void)?
```

In `agentChanged(_:)` change the working case so a paused loop reads honestly:

```swift
    case .thinking, .acting:
      message = isAgentPaused?() == true ? "Paused · Resume when you’re ready" : Self.working
```

In `heard(_:)`, inside the active-task branch before `intake.receive(...)` (note: `SpokenRequest.closesBar` runs earlier in this function; if you want “pause”, “resume” and “undo” while the bar is open, place this check before that `closesBar` return too):

```swift
    if isAgentActive?() == true {
      if VoiceControlCommand.parse(command ?? spoken) != nil, let handleVoiceControl {
        handleVoiceControl(command ?? spoken)
        return
      }
      if intake.receive(command ?? spoken, id: UUID(), isFinal: true, busy: true) == .stop {
        stopAgent?()
      } else if isAnswering, isAnswer(spoken) {
        answerAgent?(spoken)
      }
      return
    }
```

Wiring (`AppModel.start()` snippet above) sets `isAgentPaused` and `handleVoiceControl`. `VoiceControlCommand.parse` never recognises “open …”, “search …”, shell text or questions, so ordinary spoken tasks/answers are unaffected. `stopAgent`/Esc remain authoritative.

### 6. `Sources/Openfall/AgentCard.swift`

Two small additions; no state case changes are required.

In `body`'s VStack, after the `if showsSteps, !loop.log.isEmpty { steps }` line:

```swift
        if loop.state.isActive {
          ControlAgentActions(loop: loop)
        }
```

In `statusSubtitle` at the top of the computed property:

```swift
  private var statusSubtitle: String {
    if loop.isPaused {
      return loop.pauseReason.isEmpty ? "Paused · Nothing new runs until you resume" : loop.pauseReason
    }
    let liveStatus = observationStatus().trimmingCharacters(in: .whitespacesAndNewlines)
    …
```

If you also want takeover in the floating card, pass the controller in `AgentController.float()` (owned file) rather than adding state to `AgentCard`; `Panel`/`HomeWindow` can host `ControlCenterView(agent:)` directly as shown above. `ControlAgentActions` only needs `loop` and calls `pause/resume/steer`, so it stays testable with fake loops.

### 7. `Tests/OpenfallCoreTests/main.swift`

Register the offline suite after `AgentTests`:

```swift
try await AgentTests().all()
try await ControlTests().all()
```

Optionally update the final summary print to mention control tests (and the 70-group count if you keep that wording). The suite is fully offline and uses only `Foundation` + `OpenfallCore` (`ControlTestWorld`, `ControlTestBrain`); no Accessibility, AppKit, Screen Recording or network is touched.

To include the Linux-runnable static/pure checks in the readiness gate (`scripts/check-readiness.sh`, optionally owned by the integrator):

```sh
run_step "00b-check-control" python3 "$root/scripts/check-control-offline.py" "$root"
```

---

## Offline verification

```sh
python3 scripts/check-control-offline.py        # Linux/macOS, no Swift required
scripts/check-privacy.sh                        # existing privacy audit stays green
# On macOS 26 / Swift 6.2 after registering ControlTests in main.swift:
swift run OpenfallChecks
```

`scripts/check-control-offline.py` checks:

- balanced delimiters/comments/strings in every owned Swift file;
- required public types/APIs and safety tokens in all owned files (blocked apps, secure-field refusals, `AXIsProcessTrusted()`, `IsSecureEventInputEnabled()`, pointer takeover pause ordering, drag mouse-up `defer`, Esc stop, overlay non-key/click-through flags, no ScreenCaptureKit/CGEvent/NSPasteboard/shell in the wrong files);
- `AgentStep` and `AgentPrompt` have **no** coordinate/drag/shell/pointer step;
- the Swift test suite defines every roadmap scenario and `all()` calls them;
- docs contain every shared-file section and required snippets;
- Python mirrors of paces, display↔Cocoa geometry (including a display above the primary), multi-monitor grid labels/containment, dwell state machine (fire once, re-arm on leave, cancel on disable/target change, clamp), Voice Control parser strictness, and guarded-gesture policy truth table.

`Tests/OpenfallCoreTests/ControlTests.swift` covers the real Swift implementations: pace timings; geometry and multi-monitor grid; numbering cap (99), skipped disabled/off-frame targets and explanations (including secure-field non-leak); dwell transitions; command parsing; `judgeGesture` refusals/confirmations/allows and `Approvals` compatibility; pause/resume holding a provider reply; steering while paused re-deciding; steering dropping a planned batch; steering during confirmation holding back the approved click without approving it; Stop releasing a paused gate; undo of text and scroll plus refusal when text changed; transient observation retry and persistent failure; new-task/clear resetting control state.

---

## Known limits and follow-ups (honest gaps)

- **No Swift toolchain in this Linux workspace**, so the Swift sources were not compiled here; `ControlTests.swift` and the macOS 26 UI files must be built/run by the integrator on Apple silicon. The Python checker covers static invariants and pure-spec mirrors, not Swift type-checking.
- **`ControlTests` registration is pending** in `Tests/OpenfallCoreTests/main.swift`, and the shared UI files (`Panel`, `HomeWindow`, `SettingsPages`, `QuickBar`, `AgentCard`, `AppModel`) are intentionally untouched; until the snippets above are applied, control features are reachable only through `AgentController`/overlay APIs (not the main window/bar/settings).
- **Background support is partial:** opening apps, reading, and AX press clicks can stay in the background; typing, key presses, scroll and centre-click fallbacks raise the app. Some apps expose no usable background AX tree/action and fall back to foreground.
- **Pointer actions are conservative:** drags are limited to the app's single front window and do not support file drops (no pasteboard use); coordinate clicks require a readable AX target under the point; nil/unreadable points are refused even after confirmation. `confirmPointerAction` defaults to declining, so a drag/unnamed-spot UI confirmation must be wired by the integrator.
- **Undo scope:** only typed text (non-submit) and scroll are reversible, one current task at a time, capped at 16 entries, and only when the same unique field/value is still on screen. Clicks, checkboxes, submits, drags and window changes are not undone.
- **Pause scope:** pause applies while the model is thinking or the Mac is acting; approval/ask prompts are already waiting and cannot be paused. A provider reply already in flight is allowed to finish before the loop holds; there is no mid-request cancellation beyond Stop/Esc.
- **Dwell & Voice Control:** dwell clicking is off by default and does not fire while the agent is actively working (pause/take over or wait until idle). The command parser is a strict control-layer dispatcher; wiring it into spoken/typed bar input is left to the integrator and should be placed carefully relative to existing “stop/cancel” handling.
- **Window management:** next/previous/minimise/zoom only; no free move/resize or multi-window drag. Zoom fallback resizes to the display bounds inset 24 pt and does not remember the previous frame.
- **Overlay & Accessibility:** the overlay has not been visually exercised with live apps/screens in this environment; it is click-through and Accessibility-hidden by design. VoiceOver announcements use `NSAccessibility.post`; keyboard access relies on the hosting panel/card focusing ordinary controls (Tab/VoiceOver), and no global pause/undo hotkeys were added beyond existing Esc-to-stop.
- **Shared-file behavior after integration:** pause/resume notifies `onChange` with the unchanged state, so existing bar/card summaries stay truthful only after the `QuickBar`/`AgentCard` snippets are applied; `AppModel.changed` otherwise continues to show the working text while paused.
