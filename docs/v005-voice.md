# v0.0.5 Incremental Local Speech

Date: 2026-12-26
Scope: `Sources/OpenfallCore/SpeechSegmenter.swift`, `Sources/Openfall/MicListener.swift`,
`Sources/Openfall/VoiceSession.swift`, `Sources/Openfall/LocalSpeech.swift`,
speech verification scripts, and unique offline tests.

The v0.0.5 voice path turns the existing phrase-at-a-time local transcription into a real
incremental loop: bounded rolling audio windows are transcribed locally while speech continues,
stable complete clauses are detected mid-speech, safety and dedup rules run in pure Swift, and
Whisper/Parakeet fallback is reported explicitly. No audio or transcript leaves the Mac.

## Summary of behavior

- **Bounded rolling partials:** `SpeechSegmenter` emits `.partial(SpeechPartialAudio)` events at a
  cadence, on brief clause silence, and while silence continues during an utterance. Every snapshot
  is capped at `SpeechPartialConfig.maxWindowSeconds` (2–30 s, default 12 s), carries a monotonic
  `revision`, stable `utteranceID`, `windowStartSample`, `totalSampleCount`, `isBoundedWindow`,
  `trailingSilenceSeconds`, and `elapsedSpeechSeconds`. Partials remain disabled by default on
  `SpeechSegmenter` for source compatibility; `MicListener` enables them by default.
- **Real incremental decoding in `MicListener`:** When `.partial` arrives, `MicListener` writes the
  bounded window to a private 0700/0600 WAV, validates it, and calls
  `LocalSpeechService.transcribePartial` (or an injected partial transcriber). At most one partial
  decode is in flight and only the newest pending window is kept; stale revisions and results from
  old utterances are discarded. Final phrase transcription cancels, drains, and supersedes partial
  work so the final transcript is always authoritative.
- **Stable complete clauses during speech:** `SpeechIncrementalTracker` applies word-level
  LocalAgreement (`requiredAgreement`, default 2), bounded-window stitching against already
  committed clauses, punctuation or pause settlement, self-correction replacement, and risky
  continuation escalation. Incomplete fragments (`.incomplete` / `.nothing`) are not committed as
  stable clauses; they remain visible in the partial display until complete or finalized.
- **Safe partial/final dedup:** Already-emitted clauses are not emitted again on repeated partials
  or when the final transcript matches them (`SpeechFinalUpdate.duplicateSuppressed`, empty
  `stableClauses`). Prefix extensions on final emit only `uncommittedTail`. Identical final
  utterances inside `dedupWindowSeconds` are suppressed. Retractions/self-corrections are emitted
  once and finalization suppresses their duplicates. `MicListener` snapshots a tracker per
  utterance and merges final history back into the live tracker.
- **Incomplete / risky handling:** `SpeechClauseSafetyClassifier` classifies `.safe`, `.incomplete`,
  `.risky`, `.uncertain`, or `.nothing`. It rejects control/format characters, overlong clauses,
  negations/conditionals, blocked apps, `AgentPolicy` risky words/phrases, extra destructive or
  credential phrases, standalone voice approvals, retractions, unresolved trailing correction
  markers, and non-speech placeholders. Only `.safe` clauses have `isSafeToAct == true`; uncertain
  or fallback-uncertain text stays review-first.
- **Configurable patient pauses:** `SpeechPauseProfile` exposes clamped `phrasePause`,
  `patientPause`, `maybeUnfinishedPause`, `unfinishedPause`, `clausePause`, and `correctionGrace`
  with `.responsive`, `.balanced`, and `.patient` presets plus `activePause(isPatient:)`,
  `commitPause(for:isPatient:)`, and `commitDelay(for:state:isPatient:)`. `MicListener` exposes
  `pause` (end-of-phrase silence, existing QuickBar contract), `isPatient`, optional `pauseProfile`,
  `partialConfig`, `incrementalConfig`, and `configurePauses(profile:isPatient:pause:)`.
- **Whisper/Parakeet fallback:** `LocalSpeechService` tries the preferred model first, then other
  runnable models with the alternate engine first (Whisper ↔ Parakeet; GGUF/ONNX/CoreML runtimes as
  available), then remaining same-engine models. Fallback is only attempted for retryable model,
  runtime, worker, helper, launch, timeout, invalid response, failed, or output-limit errors
  (`SpeechFallbackPolicy`). It never fans out on `.busy`, `.noSpeech`, `.cancelled`,
  `.sandboxUnavailable`, cancellation, or invalid WAV input. Successful fallback transcripts set
  `SpeechTranscript.usedFallback = true` and `fallbackFromModelID`, which flow into
  `SpeechPartialDisplay.usedFallback`, `SpeechStableClause.usedFallback`, and
  `SpeechFinalUpdate.usedFallback`.

## `MicListener` public API (UI integration contract)

All callbacks are invoked on `@MainActor`. Wire **either** the outcome callbacks **or** the granular
callbacks, not both, or clauses will be delivered twice.

Observable state (for SwiftUI/Observation binding):

```swift
private(set) var partialDisplay: SpeechPartialDisplay?      // display only
private(set) var lastStableClause: SpeechStableClause?      // latest mid-speech/final clause
private(set) var isPartialTranscribing: Bool
private(set) var isTranscribing: Bool                       // final phrase transcription only
```

Callbacks (all `@ObservationIgnored var`, assign once on the main actor):

```swift
var onPartialDisplay: ((SpeechPartialDisplay) -> Void)?
var onPartialOutcome: ((SpeechPartialOutcome) -> Void)?
var onStableClause: ((SpeechStableClause) -> Void)?
var onFinalOutcome: ((SpeechFinalOutcome) -> Void)?
var onFinalUpdate: ((SpeechFinalUpdate) -> Void)?
var onPartialDisplayCleared: ((UUID?) -> Void)?
```

Ordering per bounded partial decode:

1. `liveTracker.ingestPartial(...)` produces `SpeechPartialOutcome`.
2. `onPartialOutcome?(outcome)` (also called with `ignoredStale == true`; check the flag).
3. If `!outcome.ignoredStale`: update `partialDisplay` and call `onPartialDisplay?(display)` when
   `outcome.display != nil`, then call `onStableClause?(clause)` for each clause in
   `outcome.stableClauses` and update `lastStableClause`.

Ordering per final utterance:

1. Tracker `ingestFinal(...)` produces `SpeechFinalOutcome`.
2. Clear `partialDisplay` (fires `onPartialDisplayCleared`).
3. `onFinalOutcome?(outcome)`, then `onFinalUpdate?(outcome.final)` if non-nil.
4. `onStableClause?(clause)` for each final clause in `outcome.stableClauses` (`isFinal == true`).
5. Existing `onTranscript?(transcript)` and `onText?(text)` fire with the authoritative final text.
   `onText` remains the only path QuickBar should use to submit a completed spoken request.

Existing `MicListener` properties/callbacks (`isOn`, `isCapturing`, `isStartingAudio`, `isSpeaking`,
`level`, `isTranscribing`, `lastProblem`, `speechReadinessSnapshot`, `isSpeechRefreshing`,
`selectedModelID`, `language`, `onText`, `onTranscript`, `onProblem`, `onNothing`, `joinsPhrases`,
`pause`, `start()`, `stop()`, `forget()`, `receive(_:)`) are preserved.

## Exact QuickBar wiring (no QuickBar edits required by this workstream)

Concurrent QuickBar/Panel work already added `applyPartialDisplay(_:)`, `applyPartialOutcome(_:)`,
`applyStableClauses(_:)`, `applyFinalOutcome(_:)`, `configurePauses(...)`, and
`voice.onReviewRequired`. At the time of this workstream, QuickBar is already wired to these
`MicListener` callbacks (verified read-only; this workstream does not edit QuickBar). The contract is
equivalent to the following pattern inside `QuickBar` (for example in its initializer after `mic` is
created):

**Option A — outcome callbacks (recommended; matches existing QuickBar helpers):**

```swift
mic.onPartialOutcome = { [weak bar = self] outcome in
  bar?.applyPartialOutcome(outcome)
}
mic.onFinalOutcome = { [weak bar = self] outcome in
  bar?.applyFinalOutcome(outcome)
  // Final clauses are display-only (`isFinal == true` -> `.finalTranscript`), never executed.
  bar?.applyStableClauses(outcome.stableClauses)
}
mic.onTranscript = { [weak bar = self] transcript in
  if let ms = transcript.totalElapsedMs ?? transcript.workerElapsedMs, ms > 0,
    ms <= UInt64(Int.max)
  {
    bar?.recordSpeechLatency(milliseconds: Int(ms))
  }
}
mic.onPartialDisplay = nil
mic.onStableClause = nil
mic.onPartialDisplayCleared = { [weak bar = self] _ in
  bar?.clearPartialTranscript()
}
```

**Option B — granular callbacks:**

```swift
mic.onPartialOutcome = nil
mic.onPartialDisplay = { [weak bar = self] display in
  bar?.applyPartialDisplay(display)
}
mic.onStableClause = { [weak bar = self] clause in
  bar?.applyStableClauses([clause])
}
mic.onFinalOutcome = { [weak bar = self] outcome in
  bar?.applyFinalOutcome(outcome)
}
mic.onPartialDisplayCleared = { [weak bar = self] _ in
  bar?.clearPartialTranscript()
}
```

Safety rules for the UI:

- Partial displays are always `.partialOnly`; never execute commands or approvals from them.
- Only stable clauses with `isSafeToAct == true`, `safety == .safe`, `!isRetracted`, and
  `!isCorrection` may be passed to `applyStableClauses` / `safeClauseHandler`. `applyStableClauses`
  already enforces these filters and routes mid-speech safe clauses via `safeClauseHandler`; final
  clauses are mapped to `.finalTranscript` (display/review only).
- `AppModel.safeClauseHandler` already accepts only while an agent task is active and uses
  `appendClause(..., requireCompleteClause: true)`. Do not bypass it for local app-opening commands;
  `onText` remains the authoritative submit path for `QuickBar.heard(_:)`.
- Keep the existing `mic.pause = VoiceDispatchTiming.micPauseSeconds(...)` assignment. To make
  patient timing explicit, also bind `mic.isPatient = isPatient` in `updateMic()`, or call
  `mic.configurePauses(profile: isPatient ? .patient : .balanced, isPatient: isPatient)`; do not
  override `mic.pause` after `configurePauses` unless intentional.
- Do not read `mic.speech` (private); continue using `mic.speechReadinessSnapshot` and
  `mic.isSpeechRefreshing`.

## `VoiceSession` integration

`VoiceSession` is the batch-recording (`AVAudioRecorder`, up to 30 s) path used by the main panel,
so it does not emit rolling audio partials. It now runs final transcripts through
`SpeechIncrementalTracker` and exposes:

```swift
private(set) var lastFinalOutcome: SpeechFinalOutcome?
var onFinalOutcome: ((SpeechFinalOutcome) -> Void)?
var onStableClause: ((SpeechStableClause) -> Void)?
var onReviewRequired: ((SpeechTranscript, SpeechFinalUpdate, UUID) -> Void)?
var onUncertain: (@MainActor (SpeechTranscript, UUID) -> Void)?
var incrementalConfig: SpeechIncrementalConfig
```

Final handling:

- `onFinalOutcome` and `onStableClause` fire for every non-empty transcript with safety, correction,
  retraction, and dedup metadata.
- Automatic local speech fallback comes from `LocalSpeechService` and is visible in
  `transcript.usedFallback` / `transcript.fallbackFromModelID`.
- Duplicate/revision metadata is exposed through `lastFinalOutcome` and callbacks
  (`duplicateSuppressed`, `isCorrection`, `isRetracted`, `emittedClauseIDs`, `uncommittedTail`);
  explicit push-to-talk recordings still deliver their final callback so callers never lose a token.
- Uncertain transcripts preserve the existing `onUncertain(transcript, id)` review route.
- Risky/incomplete final text (`safety == .risky/.incomplete/.uncertain/.nothing`) routes to
  `onReviewRequired` when wired, otherwise `onUncertain` when wired, otherwise the existing
  review-first message + `onFinal` callback so callers never auto-run without a review step.
- Existing `cancel()`, `finish()`, `start(onFinal:)`, and `#if DEBUG testFile` APIs are unchanged.

## `LocalSpeech` API additions

```swift
func transcribePartial(
  _ wavURL: URL,
  language overrideLanguage: String? = nil,
  modelID overrideModelID: String? = nil,
  timeout: Duration = .seconds(20)
) async throws -> SpeechTranscript

enum SpeechFallbackPolicy {
  static func shouldFallback(after error: Error) -> Bool
}

struct SpeechTranscript {
  // existing fields preserved...
  let usedFallback: Bool
  let fallbackFromModelID: String?
}
```

- `transcribe(...)` keeps its existing signature and `isTranscribing` lifecycle; on preferred model
  failure it walks fallback candidates and returns the first successful transcript marked
  `usedFallback = true`.
- `transcribePartial(...)` uses the same model selection, fallback, sandbox, process-group
  cancellation, private temp cleanup, and WAV validation, but does **not** change the public
  final-transcription `isTranscribing` flag (it refuses to run while a final transcription is active
  and never toggles the UI state).
- Candidate order is deterministic: selected/preferred model, then runnable alternate-engine models
  (Whisper ↔ Parakeet), then remaining runnable same-engine models. Only models with
  `isInstalled && isCompatible && runtimeAvailable` are candidates.
- Fallback errors are surfaced only when every candidate fails; the preferred attempt's error is
  preserved when no alternate succeeds.

## Patient pause configuration

```swift
// Profiles are clamped to safe finite bounds.
let custom = SpeechPauseProfile(
  phrasePause: 0.65,
  patientPause: 1.2,
  maybeUnfinishedPause: 2.0,
  unfinishedPause: 3.0,
  clausePause: 0.38,
  correctionGrace: 1.0
)

// Apply at runtime:
mic.configurePauses(profile: custom, isPatient: true, pause: custom.activePause(isPatient: true))
```

`SpeechPauseProfile.responsive/.balanced/.patient` are the presets. The tracker receives
`pauseProfile` on every partial; `clausePause` controls pause-bounded stable clause settlement and
`mic.pause` remains the segmenter end-of-phrase silence. `MicListener` raises the segmenter's
effective partial `clauseSilenceSeconds` to at least the active profile's `clausePause` so a clause
settles without waiting for the next cadence tick.

## Verification

Owned scripts:

- `scripts/check-voice-session.sh` compiles and runs the existing speech suite, the new pure-Swift
  incremental suite (`Tests/SpeechTests/VoiceIncrementalTests.swift` with test-only support
  `VoiceIncrementalTestSupport.swift`), and the Whisper/Parakeet fallback suite
  (`Tests/SpeechTests/VoiceFallbackTests.swift`). On Linux it adds
  `-Xlinker --allow-shlib-undefined` for the Swift 6.1 `libswiftObservation.so` link quirk; on Darwin
  it also compiles `StatusPresentation.swift`, `VoiceSession.swift`, and `SpeechSegmenter.swift`.
- `scripts/check-voice-offline.sh` and `scripts/check-voice-offline.py` statically verify the new
  source contracts, docs wiring, and speech script source lists.

Local command used (Swift toolchain at `/home/prakhar-pandey/dev/.tools/swift/usr/bin`):

```sh
export PATH=/home/prakhar-pandey/dev/.tools/swift/usr/bin:$PATH
scripts/check-voice-session.sh
scripts/check-voice-offline.sh
```

## Known gaps / follow-ups

- **Offline verification only on Linux for core/fallback:** the incremental tracker, segmenter
  partial roller, safety classifier, pause profiles, and local fallback policy are exercised by
  compiled Swift tests on Linux (`x86_64-unknown-linux-gnu`, Swift 6.1.2). `MicListener` and
  `VoiceSession` live `AVAudioEngine`/`AVAudioRecorder` capture, real microphone permissions, and
  real Whisper/Parakeet binaries require macOS 26 / Apple silicon and are verified by the existing
  macOS CI build and voice checks (`scripts/check-readiness.sh`, `scripts/check-voice-session.sh`,
  `scripts/check-voice.sh`).
- **UI wiring is owned by concurrent agents:** QuickBar and AppModel are not edited by this
  workstream. The concurrent UI work has already wired `onPartialOutcome`, `onFinalOutcome`,
  `onPartialDisplayCleared`, `onTranscript`, and `configurePauses` in `QuickBar`, and
  `onReviewRequired`/`onUncertain` in `Panel`; the callbacks and docs above match that contract.
  Re-check QuickBar/Panel during integration if their wiring changes.
- **VoiceSession remains batch recording:** it has no rolling partial audio because it uses
  `AVAudioRecorder` to a WAV file. Real rolling partials are implemented on the continuous
  `MicListener` path. If push-to-talk panel recording should show live partials later, replace its
  recorder with an `AVAudioEngine` tap feeding `SpeechSegmenter`/`SpeechIncrementalTracker`.
- **Fallback skips genuine no-speech and busy errors by design:** a silent recording does not try
  every engine, and a concurrent final/partial worker cannot cause a fallback storm. Parakeet's
  existing `auto` language uncertainty and runtime limitations (GGUF bundled by default; ONNX/CoreML
  optional) are unchanged.
- **`joinsPhrases` multi-phrase batching:** partial tracker snapshots are per speech utterance; when
  `MicListener` re-transcribes accumulated audio across multiple phrases, the final tracker input
  strips the previously kept transcript prefix when it matches exactly. If the decoder revises
  earlier kept words, the final clause is reported as a correction, which is safe for display but
  may replace an earlier stable clause.
