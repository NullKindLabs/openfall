# v0.0.5 Continuous Capture & Live Observation API

Date: 2026-12-26
Scope: `Sources/OpenfallCore/ScreenCapture.swift`, `Sources/Openfall/ScreenCaptureController.swift`, `Sources/Openfall/ScreenCaptureService.swift`, and dedicated capture tests. Consent/session extensions, presentation views, and `VisualConsent.swift` remain owned by Agent 5 and are intentionally unchanged here.

## Summary

- **Live mode is continuously observed for the whole task** with a task-scoped ScreenCaptureKit `SCStream`, local change detection, and bounded fresh frame buffering.
- **Live mode never silently falls back to still screenshots.** If the live stream is warming, suspended, unavailable, paused for sensitive input, or has no fresh changed frame, the router returns an explicit Accessibility fallback reason/note instead of calling `captureStill`.
- **Sampling is local, bounded, change-aware, and freshness-checked.** `FrameChangeDetector` skips idle/cooldown/out-of-order frames; `BoundedFrameBuffer` keeps a small ring; samples older than `maxFrameAgeSeconds` are rejected and counted as stale.
- **Target transitions rebind cleanly.** Permitted app/window changes tear down and rebuild the stream, clear buffered frames, and require a frame matching the new target. Stale frames from the old target cannot be reused.
- **Preserved behavior:** Adaptive still-capture behavior, Screenshot on-demand stills, Accessibility-only defaults, explicit remote visual consent, exclusions, audio-off hard locks, video-upload hard locks, and explicit opt-in local-only MP4 replay (`SCRecordingOutput`, H.265, no audio).

## Mode capability contract

`ObservationMode` exposes pure capability flags used by both controller and router:

| Mode | `usesScreenCapture` | `streamsLive` | `requiresContinuousStream` | `allowsStillCapture` | `allowsLiveStream` | `allowsLocalReplayRecording` |
| --- | --- | --- | --- | --- | --- | --- |
| `.accessibility` | false | false | false | false | false | false |
| `.screenshot` | true | false | false | true | false | false |
| `.live` | true | true | true | false | true | true |
| `.adaptive` | true | true | false | true | true | true |

`CapturePolicy.effectiveLocalReplayRecordingEnabled` is true only when `localReplayRecordingEnabled` is explicitly true **and** the mode allows local replay recording. A stray local replay flag on Accessibility or Screenshot is ignored.

### Policy additions

- `liveWarmupTimeoutSeconds: TimeInterval` (default `5.0`, clamped `1...30`): a freshly started stream may remain warming without a complete frame for this long before the service stops it and reports an explicit unavailable state.
- `liveRetryBackoffSeconds: TimeInterval` (default `3.0`, clamped `0.5...60`): minimum spacing between failed live stream (re)start attempts. Clock skew never bypasses the backoff.
- `requiresLiveStreamRestart(comparedTo:)`: true when a policy change requires stopping and rebuilding the live stream (mode, target, exclusions, effective local replay, recording/stream/sampling/image settings, warmup timeout). Freshness/retry policy changes do not require rebuilding the running stream.
- Existing hard locks remain: `capturesAudio == false`, `allowsVideoUpload == false`, `allowsUnseenFrameUpload == false`.

## Public core API (`OpenfallCore`)

### `LiveStreamState`

Truthful sub-state of the continuous stream, separate from `CaptureStatus`:

```swift
public enum LiveStreamState: Equatable, Sendable {
  case idle
  case warming(target: String, startedAt: Date, reason: String)
  case active(target: String, sampledFrames: Int, droppedIdleFrames: Int, lastSampledAt: Date?)
  case suspended(target: String, reason: String)
  case unavailable(reason: String)
  case pausedSensitive(reason: String)
}
```

Helpers: `isWarming`, `isActive`, `isSuspended`, `isUnavailable`, `isPausedSensitive`, `isFallbackToAX` (true for warming/suspended/unavailable/pausedSensitive), and `summary`. Summaries explicitly name warming/unavailable/suspended states and the **Accessibility fallback** so logs and notes are truthful.

`LiveObservationRouter.captureStatus(for:mode:targetLabel:isRecording:recordingSeconds:)` maps states onto existing `CaptureStatus` cases without breaking exhaustive UI switches:

- `.idle` → `.armed`
- `.warming` → `.live(...)` with target text `"... (warming… · Accessibility fallback)"`
- `.active` → `.live(...)` with sampled/dropped counts and recording seconds
- `.suspended` → `.pausedSensitive(reason: "... suspended ... Using Accessibility fallback")`
- `.unavailable` → `.failed("Live unavailable · <reason> · Using Accessibility fallback")`
- `.pausedSensitive` → `.pausedSensitive(reason:)`

### `FrameAcquisitionPlan` and `LiveObservationRouter`

```swift
public enum FrameAcquisitionPlan: Equatable, Sendable {
  case useLiveFrame(CapturedFrame, note: String)
  case captureStill(note: String)
  case fallbackToAccessibility(reason: String)
}
```

`LiveObservationRouter` is a pure, offline-testable policy router:

- `shouldStartContinuousStream(for:)`: true for `.live`, and for `.adaptive` only when `effectiveLocalReplayRecordingEnabled` is true. Screenshot/Accessibility never start a stream.
- `isFresh(_:maxAge:now:)`: rejects frames timestamped more than 5 seconds in the future and frames older than `maxAge`.
- `isFrameEligible(_:expectedSource:policy:currentTarget:sessionPID:taskID:allowedApps:now:)`: requires matching source, `targetApproved`, freshness, non-sensitive context, non-excluded window/app, matching task ID/target/PID/window/scope, and allowed app set.
- `hasWarmupTimedOut(state:timeoutSeconds:now:)`: true only for `.warming` whose `startedAt` is at/after the timeout.
- `canRetryStart(lastFailureAt:policy:now:)`: enforces `liveRetryBackoffSeconds`; a future failure timestamp fails closed.
- `decideAcquisition(...)`:
  - Accessibility → `.fallbackToAccessibility`.
  - Excluded target or sensitive context → `.fallbackToAccessibility` before any mode branch.
  - Screenshot → `.captureStill` always (never consumes live samples).
  - Live → eligible buffered live sample yields `.useLiveFrame`; otherwise always `.fallbackToAccessibility` with an explicit state reason (warming/suspended/active-no-new-frame/unavailable/paused/idle). **Never `.captureStill`.**
  - Adaptive → eligible buffered live sample yields `.useLiveFrame`; otherwise retains its existing on-demand `.captureStill` fallback (including while local-replay stream is warming/suspended/active or unavailable), except explicit sensitive pause which falls back to Accessibility.

### Change detection, buffer, and freshness

- `FrameChangeDetector.evaluate(signature:at:)` adds `.staleTimestamp`, `lastEvaluatedAt`, `lastDelta`, `skippedStaleCount`, and reset coverage. Out-of-order timestamps never replace the last sampled signature.
- `BoundedFrameBuffer<Frame>` adds `droppedStaleCount` and `takeLatestIfValid(where:)`: the newest frame is returned only if it satisfies the predicate; otherwise the entire buffer is cleared and stale/discarded frames are counted so outdated or mismatched frames cannot be resurrected.
- `CapturedFrame` is `Equatable` for deterministic offline tests and plan comparisons.

## Controller & native service behavior

### `ScreenCaptureController`

- Tracks observable `liveStreamState`, `droppedStaleFrames`, `droppedBufferFrames`, `lastLiveFrameAt`, and `status`.
- `beginTask` starts continuous observation for Live (and Adaptive with local replay) and remains responsive until task end/stop/Emergency Stop. If no front-task app name is known yet, it waits for the first observation turn to resolve the target instead of failing into backoff.
- Policy changes that affect the stream reset state, stop/revoke as appropriate, and restart the stream when a task is active (`requiresLiveStreamRestart`, target/exclusion/Restart settings). Switching modes clears incompatible pending previews and authorizes state generations.
- `prepareVisualContext` still rebinds on target changes: permitted target transitions stop the old stream/clear old buffered frames, revoke non-provider consent as before, and start a new stream for the new target; same-window title changes clear buffered frames and enter `.warming` until a new complete frame arrives.
- Live preview (`captureSinglePreview`) uses only `takeLatestFreshFrame` from an active session and validates source/freshness/target/exclusions/sensitivity. It never calls `captureStill`; without a fresh live sample it reports an explicit unavailable/warming message and suggests switching to Screenshot mode.
- Live acquisition only consumes fresh validated live samples; failed/expired/wrong-target/mismatched-source samples fall back to Accessibility with an explicit note.
- `confirmUploadStillAllowed` rejects Live uploads unless the authorized frame source is `.liveSample`, rejects Screenshot unless `.still`, and checks `lastAuthorizedCapturedAt` freshness in addition to consent/state generations and exclusions.
- Adaptive and Screenshot behavior, consent gate calls, pending preview flow, local replay listing/deletion, and teardown on `willTerminateNotification` are preserved.

### `ScreenCaptureService` / `LiveCaptureSession`

- `SCStreamConfiguration` keeps `capturesAudio = false`, `captureMicrophone = false`, frame output guard `outputType == .screen`, and local replay uses `SCRecordingOutputConfiguration` (MP4/H.265, private local-only path, no audio).
- `captureStill` refuses Live/Accessibility modes with `ScreenCaptureServiceError.stillCaptureForbiddenInLiveMode`.
- `LiveCaptureSession` handles explicit frame statuses: `.complete` samples; `.idle` signals idle; `.blank`/`.started` invalidate buffered frames; `.suspended` clears buffered frames/epoch and emits a suspended event; `.stopped` stops the session and reports unavailable. All non-complete statuses fail closed.
- Stats include cumulative sampled/idle/cooldown counts, buffer drops, stale drops, current-epoch frame availability, and last sampled timestamp.
- `takeLatestFreshFrame(maxAge:)` validates `.liveSample` source and freshness under the session lock.
- The capability monitor runs while live even when local replay is off, firing prompt sensitivity aborts, warmup timeouts, recording duration/size caps, and periodic stats.
- `clearBufferedFrames()` increments the frame epoch, clears the buffer, resets the detector, and clears current-epoch frame availability so stale target/signal frames cannot be sampled.

## Preserved privacy & consent guarantees

- Defaults remain Accessibility-only with no Screen Recording prompt, no audio, no persistence.
- Mandatory blocked apps/bundle IDs plus user exclusions are enforced during enumeration, filter resolution, frame eligibility, router decisions, and upload gates.
- Remote visual upload requires explicit `VisualConsentStore` consent through `VisualUploadGate`; Live never uploads implicitly and never converts a missing live frame into a hidden still capture.
- Local replay MP4 files remain strictly local-only under private `0700`/`0600` paths with duration/size/storage limits and no network access.
- No audio or video uploads are introduced; video MIME remains forbidden by `VisualUploadGate`.

## Tests & verification

Dedicated offline coverage lives in `Tests/OpenfallCoreTests/ScreenCaptureTests.swift` (registered in `main.swift`):

- `defaultsAreSafeAccessibilityOnly`, `uploadGateEnforcesConsentVisionExclusionsAndNoVideo`, target tracker/front-window matcher, replay layout/pruning, agent-loop teardown/consent tests (existing).
- `capturePolicyModesGateLiveAndLocalReplaySafely`
- `changeDetectorRejectsStaleAndOutOfOrderFrames`
- `boundedBufferDropsStaleFramesInsteadOfResurrectingThem`
- `liveRouterNeverFallsBackToStillAndExplainsFallbacks`
- `liveStreamStatesAndStatusMappingsAreExplicit`
- `liveFrameEligibilityEnforcesFreshnessTargetsAndExclusions`
- `adaptiveAndScreenshotAcquisitionKeepOwnFallbacks`
- `liveWarmupTimeoutBackoffAndFreshnessMathWork`

Offline structural verification: `scripts/check-capture-offline.sh` verifies contracts, explicit status handling, no `captureStill` in the Live router branch, stale-buffer/change-detector APIs, controller invariants, docs, and balanced delimiters. `scripts/check-privacy.sh` continues to pass.

## Known gaps / follow-up

- macOS ScreenCaptureKit runtime verification (real `SCStream` frame statuses, occlusion suspension, target transitions, recording finalization, permission flows) must run on Apple silicon/macOS 26; this branch was verified offline on Linux without a live screen or model.
- SwiftPM in this environment is Swift 6.1.2 while `Package.swift` requires tools 6.2; offline Swift tests were compiled/run directly with the bundled `swiftc`, and `swift run OpenfallChecks` remains the expected macOS verification command.
- No live model/network calls were made; consent UI/session-scoped extras owned by Agent 5 remain outside this change.
