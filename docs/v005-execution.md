# v0.0.5 Execution Session & Steering

Date: 2026-12-26
Branch: `feat/v005-realtime`
Scope: continuous steerable `AgentLoop` session, `AgentController` facade, shared types, offline agent tests, and exact API for later UI wiring.

Owned files:
- `Sources/OpenfallCore/AgentSession.swift` (new)
- `Sources/OpenfallCore/AgentLoop.swift`
- `Sources/OpenfallCore/AgentTypes.swift`
- `Sources/Openfall/AgentController.swift`
- `Tests/OpenfallCoreTests/AgentTests.swift`
- `Tests/OpenfallCoreTests/main.swift` (combined offline runner wiring for `TransportTests` alongside `AgentTests`)

Concurrent UI files (`QuickBar.swift`, `AppModel.swift`) were read for integration compatibility and were not edited here.

## 1. Session Lifecycle Semantics

`AgentLoop` remains the single source of truth. Existing `AgentLoop.State`, `start(goal:granted:brain:sites:opening:)`, `stop(_:)`, `clear()`, `respond(_:)`, `answer(_:)`, and `resolveVisualConsent(id:approved:)` callers keep working. New steering/pause APIs are additive.

### Starting and resetting

- `start(...)` stops an active previous run, allocates a new `activeTaskID`, resets revision/directives/pending directives/counters/dedupe/step timers, resets bounded context using the current `contextBudget`, sets state `.thinking`, and launches the run task.
- `baseGoal` is the bounded initial goal; existing `goal` starts as bounded `baseGoal`, and after answers/directive application reflects the active bounded goal summary.
- `clear()` stops, releases prompts, resets context/directives/revision/generation/counters/pause/grants/log/goal, and ends in state `.idle`.

### Append clause: `appendClause` / `steer(..., kind: .appendClause)`

- Validates the clause, deduplicates its `id`, increments `revision`, and queues a directive with the session's `grantedApps` (blocked apps filtered out).
- **Does not cancel** an in-flight model planning call (`interruptedPlanning` is `false`). If a planning result returns after the clause was queued, that stale response is discarded (`discardedPlanCount` increments) and the loop re-plans with the clause.
- **Preserves** pending action confirmations (`pendingConfirmationID`), non-visual questions (`pendingQuestionID`), and visual consent prompts (`pendingVisualConsentID`). The clause waits for the atomic step or preserved prompt to resolve. If idle and paused, it is applied immediately for the paused snapshot and the per-directive step budget resets on resume.
- Applied directives are recorded in the prompt's `USER UPDATES` section as `[rN ADDED via <source>] ...`.

### Correction: `correct` / `steer(..., kind: .correction)`

- Validates/deduplicates/increments `revision`, queues a directive, and sets immediate replan intent.
- **Interrupts in-flight planning** (cancels the active model planning child task when one exists and invalidates visual-hook preparation). `AgentCommandResult.accepted(..., interruptedPlanning:)` is `true` only when an active model planning call was cancelled; prompt superseding alone does not set it to `true`.
- **Supersedes stale unexecuted prompts:** a pending action confirmation is resumed as `.superseded(directive)` and its ID is invalidated synchronously; a pending non-visual question is likewise superseded. The superseded prompt cannot be approved/answered afterward.
- **Never supersedes or declines visual consent.** A pending `resolveVisualConsent` prompt stays pending with the same ID. If a correction arrives while visual consent is pending, the prompt remains pending; once resolved:
  - approval is preserved (no `visualConsentDeclined` call) and the loop re-plans with the correction, re-preparing visual context on the new generation;
  - decline sets the Accessibility-only fallback and records decline through the hook.
- Drops remaining queued/planned steps, clears typed pairing, resets attempts/failures and per-directive step budget, and increments `planGeneration`.
- **Fail-closed policy words:** `.correction` resets the policy words to the correction text so superseded risky verbs from the old goal cannot silently authorize searches/actions. The prompt still includes the original `GOAL` plus `USER UPDATES` where older directives before the latest correction are marked `(superseded)`.
- Late replies from an interrupted call can never act or add tokens; stale hooks/frames are discarded without revoking granted visual consent (except explicit approval-retry failure, which calls `visualConsentDeclined`).

### Pause / resume / stop

- `pause(_ reason:) -> Bool`: returns `false` when inactive or already paused. Otherwise sets `isPaused`, trims `reason` (empty becomes `"Paused by user."`), marks a re-observe on resume, invalidates/cancels in-flight planning (`planGeneration` increments), and emits a snapshot. State remains active; `sessionPhase` overlays `.paused(reason:waitingForUser:)`.
- A paused run does not start new planning or new actions. An atomic `world.perform` already running is allowed to finish, then the loop waits at the safe boundary. Pending confirmations/questions/visual consent are **preserved**; `waitingForUser` is `true` while a prompt is pending and `false` after it is resolved. Resolving a prompt while paused does not execute the action/plan until `resume()`.
- On resume, screen observation is refreshed before acting; if controls changed while paused, a preserved/approved action is failed as `"Screen changed while paused"` with zero side effects. Pending prompts resolve at most once.
- `stop(_ reason:)`: immediately cancels the run task and active plan, resolves pending confirmations/questions as cancelled and visual consent as `false`, clears pause/reobserve/queued directives, marks a running log entry failed `"Stopped"`, sets `.stopped(reason)`, calls `captureHook.endTask(taskID:reason:)`, and ignores later stale results/actions.
- `clear()` after stop resets to `.idle`.

### Prompt/response resolution APIs

- Action confirmation: legacy `respond(_ approved: Bool)` or ID-checked `respond(id: UUID, approved: Bool) -> Bool`. Wrong/stale IDs return `false`; at-most-once; clears pending ID synchronously and moves state to `.thinking` until the run executes.
- Non-visual question: legacy `answer(_ text: String)` or ID-checked `answer(id: UUID, text: String) -> Bool`. Plain typed/spoken answers can never resolve visual consent (`visualConsent != nil` rejects answer).
- Visual consent: only `resolveVisualConsent(id: UUID? = nil, approved: Bool) -> Bool`. If `id` is provided it must match; omitted resolves the active visual prompt. Wrong IDs/stale calls return `false`; at-most-once.

### Duplicate-input and duplicate-action protection

- `AgentInputDeduplicator`: bounded 256-entry ring of processed directive UUIDs per session. Reusing an accepted directive ID returns `.ignoredDuplicate(id:)` and does not increment revision or re-queue. Reset on `start`/`clear`.
- `AgentActionDeduplicator`: per-session bounded (256) completed one-shot side-effect fingerprints and dispatched plan-step keys `(runID, planGeneration, batchIndex)`. One-shot side effects are `.search`, `.url`, `.type(..., submit: true)`, `.press(.enter)` immediately after typing, and clicks whose label is risky per `AgentPolicy`. Repeating the same side effect on an unchanged screen (same app/window/rendered-screen hash) is skipped before confirmation/action; `skippedDuplicateCount` increments. Completed fingerprints are recorded only after successful execution. Reset on `start`/`clear`.
- Action ownership token (`activeActionRun`) ensures late completion of an old run's action cannot clear or mutate a replacement task's state/log/timings/tokens.

### Bounded context

`contextBudget` (`AgentContextBudget`, clamped on init) is applied on `start`:
- Goal/effective-goal length, directive count/length, history entries/length, notes count/length, policy-word length, and total user-prompt character budget are bounded.
- `buildUserPrompt` trims in priority order: oldest history, oldest notes, oldest directives (always keeping the newest authoritative directive), then sites; then trims screen text while preserving the marker and newest directive/reply contract; for unusually tight custom budgets it locally shrinks the displayed goal/directive text without mutating stored session goal. Final fallback preserves head + newest tail and is hard-bounded.
- `effectiveGoal` keeps head context and the newest appended/corrected clauses rather than dropping them.
- `contextStats` exposes only numeric/bounded metrics (no raw prompt/screen/user words): goal chars, history/notes/directive counts and dropped counts, approved-policy words chars, total prompt budget, estimated prompt chars.
- Per-directive step budget is 30 steps (`maxSteps`); total session hard cap is 120 steps (`maxSessionSteps`).

## 2. Public API Reference

### `OpenfallCore` (`AgentTypes.swift`, `AgentSession.swift`)

```swift
public enum AgentInputSource: String, Equatable, Sendable {
  case typed, voice, system
}

public enum AgentSteerKind: String, Equatable, Sendable {
  case appendClause
  case correction
}

public struct AgentDirective: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let kind: AgentSteerKind
  public let source: AgentInputSource
  public let text: String
  public let revision: Int
  public let acceptedAt: Date
}

public enum AgentCommandResult: Equatable, Sendable {
  case accepted(directiveID: UUID, revision: Int, interruptedPlanning: Bool)
  case ignoredDuplicate(id: UUID)
  case ignoredInactive
  case rejected(String)
}

public enum AgentSessionPhase: Equatable, Sendable {
  case idle
  case thinking
  case acting
  case paused(reason: String, waitingForUser: Bool)
  case confirming(id: UUID, step: String, reason: String)
  case asking(id: UUID, text: String, isVisualConsent: Bool)
  case finished(String)
  case stopped(String)
  public var isActive: Bool { get }
}

public struct AgentContextBudget: Equatable, Sendable {
  public var maxGoalCharacters: Int            // default 2_000, min 120
  public var maxDirectiveCharacters: Int       // default 1_000, min 1
  public var maxDirectives: Int                // default 12, min 1
  public var maxHistoryEntries: Int            // default 20, min 1
  public var maxHistoryEntryCharacters: Int    // default 400, min 80
  public var maxNotes: Int                     // default 12, min 0
  public var maxNoteCharacters: Int            // default 600, min 40
  public var maxPolicyWordsCharacters: Int     // default 4_000, min 200
  public var maxTotalPromptCharacters: Int     // default 30_000, min 1_000
  public static let `default`: AgentContextBudget
}

public struct AgentContextStats: Equatable, Sendable {
  public let goalCharacters: Int
  public let historyCount: Int
  public let droppedHistoryCount: Int
  public let notesCount: Int
  public let droppedNotesCount: Int
  public let directiveCount: Int
  public let droppedDirectiveCount: Int
  public let approvedWordsCharacters: Int
  public let totalPromptBudgetCharacters: Int
  public let estimatedPromptCharacters: Int
  public static func empty(budget: AgentContextBudget = .default) -> AgentContextStats
}

public struct AgentSessionSnapshot: Equatable, Sendable {
  public let taskID: UUID
  public let sessionID: UUID? // real interactive session UUID (not the per-task taskID)
  public let phase: AgentSessionPhase
  public let loopState: AgentLoop.State
  public let isPaused: Bool
  public let pausedReason: String?
  public let revision: Int
  public let planGeneration: UInt64
  public let pendingConfirmationID: UUID?
  public let pendingQuestionID: UUID?
  public let pendingVisualConsentID: UUID?
  public let queuedDirectiveCount: Int
  public let appliedDirectiveCount: Int
  public let discardedPlanCount: Int
  public let skippedDuplicateCount: Int
  public let contextStats: AgentContextStats
  public let baseGoal: String
  public let effectiveGoal: String
  public let grantedApps: [String]
}
```

`AgentStep` also exposes `isOneShotSideEffect(on:afterTyping:)` for action-dedupe classification.

### `AgentLoop` additions (all existing API preserved)

```swift
@MainActor @Observable public final class AgentLoop {
  // Existing: state, log, tokens, goal, activeTaskID, pendingVisualConsentID, approvals, captureHook, onChange, start/stop/clear/respond/answer/resolveVisualConsent...

  public private(set) var pendingConfirmationID: UUID?
  public private(set) var pendingQuestionID: UUID?
  public private(set) var isPaused: Bool
  public private(set) var pausedReason: String?
  public private(set) var baseGoal: String
  public private(set) var effectiveGoal: String
  public private(set) var revision: Int
  public private(set) var planGeneration: UInt64
  public private(set) var directives: [AgentDirective]
  public private(set) var pendingDirectives: [AgentDirective]
  public private(set) var discardedPlanCount: Int
  public private(set) var skippedDuplicateCount: Int
  public private(set) var contextStats: AgentContextStats
  @ObservationIgnored public var contextBudget: AgentContextBudget
  @ObservationIgnored public var onSessionChange: ((AgentSessionSnapshot) -> Void)?
  public var sessionPhase: AgentSessionPhase { get }
  public var sessionSnapshot: AgentSessionSnapshot { get }

  @discardableResult
  public func appendClause(_ text: String, id: UUID = UUID(), source: AgentInputSource = .typed,
                           requireCompleteClause: Bool? = nil, grantedApps: [String] = []) -> AgentCommandResult
  @discardableResult
  public func correct(_ text: String, id: UUID = UUID(), source: AgentInputSource = .typed,
                      requireCompleteClause: Bool? = nil, grantedApps: [String] = []) -> AgentCommandResult
  @discardableResult
  public func steer(_ text: String, kind: AgentSteerKind, id: UUID = UUID(),
                    source: AgentInputSource = .typed, requireCompleteClause: Bool? = nil,
                    grantedApps: [String] = []) -> AgentCommandResult
  @discardableResult public func pause(_ reason: String = "Paused by user.") -> Bool
  @discardableResult public func resume() -> Bool
  public func stop(_ reason: String = "Stopped.")
  @discardableResult public func respond(id: UUID, approved: Bool) -> Bool
  @discardableResult public func answer(id: UUID, text: String) -> Bool

  // Real bounded interactive session lifecycle (separate from per-task activeTaskID):
  public private(set) var activeSessionID: UUID?
  @discardableResult public func beginSession(id: UUID = UUID()) -> UUID
  public func endSession(reason: String = "Session ended.")
  public func endSession(id: UUID, reason: String = "Session ended.")
}
```

`AgentLoop` notifies `VisualCaptureHook.beginVisualSession(id:)` before the first task and
`endVisualSession(id:)` on session end (explicit end, `stop`, `clear`, or auto-session task completion)
without granting upload consent. `AgentController.start` begins an explicit session before
`capture.beginTask` and ends it on finish/stop/disconnect/quit/reset paths.

Validation (`AgentInputValidator`, internal):
- Rejects empty/whitespace-only; raw length > `contextBudget.maxDirectiveCharacters`; line breaks, control characters, and bidi formatting controls; trims accepted text.
- Spoken completeness (`SpokenRequest.judge`) enforced by default when `source == .voice` unless `requireCompleteClause` explicitly overrides; typed directives may be terse unless `requireCompleteClause: true`.
- Invalid directives do not consume revision or ID dedupe.

### `AgentController` facade (internal, `@MainActor @Observable`)

Existing `start(...)`, `stopIfUsing(account:reason:)`, `onChange`, `onObservationStatus`, `observationStatus`, `isListening`, `activeSelection`, `activeAccount` are unchanged. Added:

```swift
@ObservationIgnored var onSessionChange: ((AgentSessionSnapshot) -> Void)?
var sessionSnapshot: AgentSessionSnapshot { get }
var isActive: Bool { get }
var isPaused: Bool { get }

@discardableResult func appendClause(_ text: String, id: UUID = UUID(), source: AgentInputSource = .typed,
                                     requireCompleteClause: Bool? = nil) -> AgentCommandResult
@discardableResult func correct(_ text: String, id: UUID = UUID(), source: AgentInputSource = .typed,
                                requireCompleteClause: Bool? = nil) -> AgentCommandResult
@discardableResult func steer(_ text: String, kind: AgentSteerKind, id: UUID = UUID(),
                              source: AgentInputSource = .typed,
                              requireCompleteClause: Bool? = nil) -> AgentCommandResult
@discardableResult func pause(_ reason: String = "Paused by user.") -> Bool
@discardableResult func resume() -> Bool
func stop(_ reason: String = "Stopped.") // also calls capture.emergencyStop
@discardableResult func respond(id: UUID, approved: Bool) -> Bool
@discardableResult func answer(id: UUID, text: String) -> Bool
@discardableResult func resolveVisualConsent(id: UUID? = nil, approved: Bool) -> Bool
```

`AgentController.steer` computes named non-blocked installed apps from `text` via `AgentPolicy.appsNamed` and passes them as `grantedApps`. Its `stop` halts screen capture before stopping the loop; existing Esc monitor and account disconnect paths remain intact. `onSessionChange` forwards loop snapshots; session state changes are emitted only when the snapshot actually changes.

## 3. UI Wiring Contract (for later integration)

`QuickBar.swift` and `AppModel.swift` are concurrently owned; current wiring already matches this API:
- `bar.steerAgent` maps `agent.correct(instruction, source: .typed)` to `nil` on `.accepted`, otherwise a user-facing message (`ignoredDuplicate`, `ignoredInactive`, `rejected(reason)`).
- `bar.safeClauseHandler` maps `agent.appendClause(text, id: id, source: .voice, requireCompleteClause: true)` to `true` only on `.accepted`.
- `bar.agentSessionSnapshot` returns `agent.sessionSnapshot`; `agent.onSessionChange` calls `bar.observeAgentSession(snapshot)`. Redirect completion is detected by `appliedDirectiveCount` increasing above the baseline captured when the redirect was submitted.
- Later pause/resume/stop UI: call `agent.pause(reason)`, `agent.resume()`, `agent.stop(reason)`; display `snapshot.isPaused`/`snapshot.pausedReason`/`snapshot.phase` (`.paused(reason:waitingForUser:)`). Never mutate loop fields directly.
- Later confirmation/question/visual UI: use ID-returning methods:
  - confirm sheet `respond(id: snapshot.pendingConfirmationID, approved:)`;
  - non-visual question `answer(id: snapshot.pendingQuestionID, text:)`;
  - visual consent sheet `resolveVisualConsent(id: snapshot.pendingVisualConsentID, approved:)` only.
  - Use `snapshot.phase` `.confirming/.asking` IDs for phase UI; `.asking(..., isVisualConsent: true)` distinguishes visual consent from regular questions. Plain text/spoken answers cannot resolve visual consent.
- Pause-aware controls should keep pending prompt UI resolvable while paused (resolving clears `waitingForUser` but execution waits for resume). `isActive` stays `true` while paused.
- Diagnostics/presenters can use `contextStats`, `discardedPlanCount`, `skippedDuplicateCount`, `revision`, `planGeneration`; these contain no raw prompts/screen data. `baseGoal`/`effectiveGoal` contain user goal text and should be treated as user content by UI privacy rules.

## 4. Verification (Offline)

Environment: Linux `x86_64`, Swift 6.1.2 at `/home/prakhar-pandey/dev/.tools/swift/usr/bin` (SwiftPM tools-version 6.2 metadata is newer than installed driver, so validation compiles the real source files directly with `swiftc -swift-version 6 -package-name Openfall`).

Validated:
- `swiftc -typecheck -swift-version 6 -package-name Openfall Sources/OpenfallCore/*.swift` — clean (no link/runtime shim; only unrelated concurrent files emit existing warnings).
- Built `OpenfallCore` from all `Sources/OpenfallCore/*.swift` and compiled all `Tests/OpenfallCoreTests/*.swift`; ran the full offline `OpenfallChecks` executable: **passes 70 existing groups + AgentTests + TransportTests (15d19fe) + provider/ChatGPT/privacy/screen-capture/session-consent tests**.
- Combined runner audit: `Tests/OpenfallCoreTests/main.swift` now calls `try await TransportTests().all()` directly after `try await AgentTests().all()`. Every `*Tests` type under `Tests/OpenfallCoreTests` is wired (`AgentTests`, `BarTests`, `ChatGPTTests`, `InstalledAppTests`, `IntakeTests`, `LaunchBatchTests`, `LocalActionTests`, `PlannerTests`, `PrivacyTests`, `ProviderTests`, `ScreenCaptureTests`, `SearchTests`, `SequenceTests`, `SpeedTests`, `SuggestionTests`, `TransportTests`, `VisualConsentSessionTests`, `WorkflowTests`); no core test type remains unwired. Speech v005 tests are wired by `scripts/check-voice-session.sh` (`VoiceIncrementalTests`, `VoiceFallbackTests`, `WindwakeSpeechTests`) and Status/UI v005 tests by `scripts/check-v005-ui.sh` (`WindwakeStatusTests`, `WindwakeUITests`).
- Dedicated new agent tests in `AgentTests.swift`:
  - `steeringValidationAndDeduplication`
  - `correctionInterruptsPlanningAndSupersedesStalePrompts`
  - `correctionPromptMarksOldDirectivesAndFailsClosedPolicy`
  - `appendClauseQueuesWithoutInterruptingOrDroppingPrompts`
  - `pauseResumeStopsAtSafeBoundariesAndPreservesPrompts` (covers planning pause/resume, paused approvals with screen-change recheck and unchanged execution, paused questions, atomic action pause, paused stop)
  - `duplicateSideEffectsAndStaleActionResultsAreDiscarded`
  - `visualConsentSurvivesCorrectionPauseAndDecline`
  - `boundedContextAndSessionSnapshots`
  - `pausedSteeringAndClearReset`
  - `sessionLifecycleIsExplicitBoundedAndNeverAutoGrants` (explicit session spans tasks, stale/mismatched end ignored, auto session ends at completion, stop/clear end once)
- Note: linking the Linux test executable against the bundled Swift 6.1.2 runtime required a local runtime-symbol shim for `swift::threading::fatal` (environment runtime mismatch) and `LD_LIBRARY_PATH` libxml2 compatibility symlink; no production code depends on either. Core `-typecheck` requires neither.

## 5. Known Gaps / Follow-Ups

- **Darwin/AppKit build and UI smoke not run offline:** `AgentController`, `QuickBar`, `AppModel`, SwiftUI/AppKit integration, and `Openfall` app executable cannot be compiled on Linux. Run `swift run OpenfallChecks`, `scripts/check-readiness.sh`, and debug UI smokes on macOS before release.
- **Provider cancellation depends on `AgentBrain`/transport cooperation:** `AgentLoop` cancels the planning child `Task` and ignores late completions, but an underlying provider must observe cooperative cancellation to abort network/socket work immediately. Late results are discarded safely regardless.
- **Visual consent hook coordination:** revocation/decline recovery relies on `VisualCaptureHook` honoring `resolveVisualConsent`/persisting granted consent and returning `.attached` on the next `prepareVisualContext`; fake hooks cover loop semantics, not real ScreenCaptureKit behavior. Screen-capture changes are owned by another concurrent workstream.
- **In-flight atomic action:** pause cannot undo an already-executing `world.perform`; it lets it complete and then waits. Corrections arriving during an action drop subsequent planned steps and replan after the action completes.
- **Queue visibility:** snapshots expose counts and applied directives (`directives`/`pendingDirectives` on `AgentLoop`), not a separate UI queue model; queued busy-letter routing remains in `CommandIntake`/`QuickBar`.
- **No persistence:** session state, directives, dedupe rings, and bounded context are in-memory per `AgentLoop` instance.
- **Custom extreme budgets:** very small `maxTotalPromptCharacters` are hard-bounded with a head/tail fallback; the newest directive marker text could be truncated in pathological budgets below fixed prompt labels.
