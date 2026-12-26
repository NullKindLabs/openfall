# Next voice: conversational speech & performance wiring

This document is for the integrator who owns `QuickBar.swift`, `AppModel.swift`, `HomeWindow.swift`,
`Panel.swift`, `SettingsPages.swift`, and `Tests/OpenfallCoreTests/main.swift`. The voice agent
implemented these files:

- `Sources/Openfall/LocalSpeech.swift` — language/Hinglish mapping, local personal dictionary
  persistence, latency metrics, warm-up probe, battery/power decisions.
- `Sources/Openfall/VoiceSession.swift` — push-to-talk/hands-free recording, contextual dictation,
  final-transcript follow-ups, read-aloud follow-ups, interruptible speech.
- `Sources/Openfall/MicListener.swift` — streaming mic with noise profiles, mic picker, partial
  display-only transcription, duplex feedback suppression, dictionary corrections on final text.
- `Sources/OpenfallCore/SpeechSegmenter.swift` — `SpeechNoiseProfile`, quiet-speech boost,
  `inProgressSamples`, and custom wake aliases (`WakePhrase.command(in:customAliases:)`).
- `Sources/Openfall/VoiceLanguage.swift` — `SpeechLanguageOption` and `Hinglish`.
- `Sources/Openfall/VoiceDictionary.swift` — `PersonalDictionary` corrections and snippets.
- `Sources/Openfall/VoiceFollowUp.swift` — `FollowUpResolver`, `ReadAloudPolicy`,
  `SensitiveFieldGuard`, `DictationFormatter`.
- `Sources/Openfall/VoicePerformance.swift` — `VoiceInputMode`, `VoicePerformanceSettings`,
  `SpeechPowerPolicy`, `SpeechLatencyTracker`, `VoiceDuplexGate`, `VoiceFeedbackGuard`,
  `PartialTranscriptionPolicy`, `HandsFreeSilenceTracker`.
- `Sources/Openfall/SpokenResponse.swift` — local, interruptible `AVSpeechSynthesizer`; shared
  instance is `SpokenResponse.shared`.
- `Sources/Openfall/MicrophonePicker.swift` — `MicrophoneCatalog.shared`.
- `Sources/Openfall/VoicePreferences.swift` — `WakeAliasStore.shared`, `VoicePreferencesStore.shared`.
- `Sources/Openfall/VoiceAccessibility.swift` — `VoiceAccessibility.dictationContext()`,
  `.selectedText()`, `.insertDictation(_:)`.
- `Sources/Openfall/SpeechSettingsView.swift` + `VoiceSettingsPanels.swift` — Voice settings UI.
- `Sources/Openfall/VoiceBar.swift` — adds an interrupt button when `voice.isSpeakingResponse`.

No shared/owned-by-integrator file was modified. Apply the snippets below.

## Guarantees (do not weaken when wiring)

- **Audio and speech stay local.** Afterquill (`hewn` + `whisper-cli`) transcribes; model/worker/helper
  validation stays bundle-only. Spoken responses use the system speech synthesizer; no network.
- **Never execute provisional text.** `MicListener.onPartial` / `VoiceSession.partialText` are for
  display only. Commands run only from `onText`/`onFinal` (final settled phrase). Dictation inserts
  only final, non-uncertain text.
- **Sensitive-field guard.** Contextual dictation requires `DictationFieldContext`; secure fields,
  password/PIN/OTP/CVV/card labels, and blocked apps are denied in both `VoiceSession` and
  `VoiceAccessibility.insertDictation`. No fallback typing into a denied field.
- **Explicit microphone activation.** Nothing in settings or views calls `requestAccess`. The mic
  opens only from `VoiceSession.start` / `pushToTalkDown`, `MicListener.start`, or an explicitly
  opted-in wake-listening toggle.
- **No feedback loop.** `SpokenResponse` updates `VoiceFeedbackGuard.shared`; `MicListener.receive`
  drops input while speaking and during the 0.35 s echo tail; `VoiceSession.start` stops speech and
  waits out the tail before recording. Pressing record is the barge-in/interrupt gesture.
- **Wake listening is still opt-in.** `QuickBar.listensForName` remains the user's explicit choice;
  custom aliases only affect matching when listening is already on.

## 1. `QuickBar.swift`

Add a display-only partial field next to `message` (never feed it to `intake.receive` or `submit`):

```swift
private(set) var partialText = ""
```

In `init(isCheck:speech:)`, after the `mic.onProblem` assignment:

```swift
mic.onPartial = { [weak self] text in
  self?.partialText = text
}
```

In `updateMic()`, refresh the segmenter profile/boost before opening the mic, and clear partial
display on turn changes:

```swift
private func updateMic() {
  let needed = listensForName || isListening
  let isBusy = isAgentActive?() == true
  mic.joinsPhrases = isAnswering || (isListening && !isBusy)
  mic.pause = isPatient || isAnswering ? 0.8 : isBusy ? 0.5 : isListening ? 0.35 : 0.8
  mic.refreshPerformanceSettings()
  if needed, !mic.isOn, !isCheck { mic.start() }
  if !needed, mic.isOn { mic.stop() }
}
```

In `heard(_ spoken:)`, replace the wake match and normalize Hinglish **after** the wake phrase is
removed (the `MicListener` default leaves command text untouched for this reason):

```swift
func heard(_ spoken: String) {
  let command = WakePhrase.command(
    in: spoken, customAliases: WakeAliasStore.shared.enabledAliases)
  if isOpen, SpokenRequest.closesBar(spoken, isAnswer: hasQuestion)
    || SpokenRequest.closesBar(command ?? "", isAnswer: hasQuestion)
  {
    return close()
  }
  // ... existing busy-agent branch unchanged ...
  var words = spoken
  if isOpen {
    guard isListening else { return }
    if let command { words = command }
  } else {
    guard listensForName, let command else { return }
    words = command
    wasSummoned = !command.isEmpty
    open()
    wasSummoned = false
  }
  words = Hinglish.normalizeCommand(words)
  // ... rest of heard unchanged ...
}
```

Optional partial display in `hint` (still never executed; `mic.onText` remains the only command path
and `mic.onPartial` stays display-only):

```swift
var hint: String {
  if mic.isSpeaking, !partialText.isEmpty { return partialText }
  if !message.isEmpty, !mic.isSpeaking { return message }
  // ... existing hint branches unchanged ...
}
```

In `beginStart(after:)` the existing loop waits for `mic.isSpeaking || mic.isTranscribing`; keep it,
since partial transcription does not set `isTranscribing`. `mic.forget()` clears partial text and
cancels any provisional transcription task.

## 2. `AppModel.swift`

Keep `let speech = LocalSpeechService.shared` as-is. Add shared stores if the views need them:

```swift
let voicePreferences = VoicePreferencesStore.shared
let wakeAliases = WakeAliasStore.shared
let microphones = MicrophoneCatalog.shared
```

Whenever the app gains voice permission / the user enables voice, make sure power state is fresh
and only warm when the user has opted into listening or a capture is starting:

```swift
func prepareVoiceIfNeeded() {
  speech.refreshPowerState()
  guard bar.listensForName || bar.isListening else { return }
  Task { await speech.warmUpIfAppropriate() }
}
```

Call `model.prepareVoiceIfNeeded()` from `HomeWindow` on appear (below) and after the user changes
`bar.listensForName` in Settings. Do **not** call it in `init()` while no voice feature is in use.
`LocalSpeechService.transcribe` cancels an in-flight warm probe before a real phrase, and the
battery policy in `speech.performanceDecision` can disable warm-up and partials automatically.

If AppModel/another view needs a one-off local spoken response (e.g. agent finished), go through the
shared interruptible speaker (same instance as `VoiceSession`):

```swift
func speakResponse(_ text: String) {
  speech.refreshPowerState()
  _ = SpokenResponse.shared.speak(text)
}

func stopSpeaking() {
  SpokenResponse.shared.stop()
}
```

## 3. `HomeWindow.swift`

In the existing `.onAppear` block on the root view:

```swift
.onAppear {
  bar.isHomeShown = true
  model.prepareVoiceIfNeeded()
}
```

For a local "Read selection" control (reads only non-sensitive focused selection, bounds it to
2,400 chars, and can be interrupted by pressing it again or starting voice):

```swift
Button {
  if SpokenResponse.shared.isSpeaking {
    SpokenResponse.shared.stop()
  } else if let selection = VoiceAccessibility.selectedText() {
    _ = SpokenResponse.shared.readSelection(selection)
  }
} label: {
  Label(
    SpokenResponse.shared.isSpeaking ? "Stop speaking" : "Read selection",
    systemImage: SpokenResponse.shared.isSpeaking ? "speaker.slash.fill" : "speaker.wave.2")
}
.help("Read the selected text aloud on this Mac")
```

The existing `Missing` microphone/speech rows and the "Speech · …" settings link need no signature
change. `SpeechSettingsSection` still receives `model.speech`.

## 4. `Panel.swift`

The existing `VoiceBar(voice:busy:onRecord:onFinish:onCancel:)` call still compiles unchanged. The bar
automatically shows the interrupt button whenever `voice.isSpeakingResponse` is true; optionally
pass the hook explicitly (it defaults to `voice.interruptSpeech()`):

```swift
VoiceBar(
  voice: voice,
  busy: busy,
  onRecord: { startVoice() },
  onFinish: { finishVoice() },
  onCancel: { cancelVoice() },
  onInterruptSpeech: { voice.interruptSpeech() })
```

In `init(model:)`, configure the session from shared preferences and the selection provider:

```swift
init(model: AppModel? = nil) {
  self.model = model
  let session = VoiceSession(speech: model?.speech)
  VoicePreferencesStore.shared.apply(to: session, speech: model?.speech)
  session.selectionProvider = { VoiceAccessibility.selectedText() }
  _voice = State(initialValue: session)
  _bar = State(initialValue: QuickBar(speech: model?.speech))
  // ... rest of init unchanged ...
}
```

In `startVoice()` keep command mode explicit and apply the current language:

```swift
func startVoice() {
  voice.interactionMode = .command
  voice.onDictation = nil
  voice.language = (model?.speech ?? .shared).language
  guard let handler = beginVoiceSession() else { return }
  voice.start(onFinal: handler)
}
```

Push-to-talk key wiring (if Panel gets a hold shortcut/button):

```swift
func pushToTalkChanged(_ isDown: Bool) {
  if isDown {
    voice.inputMode = .pushToTalk
    voice.interactionMode = .command
    voice.language = (model?.speech ?? .shared).language
    voice.pushToTalkDown { [weak self] text, id in
      // Same body as the closure returned by beginVoiceSession().
      self?.receiveVoiceFinal(text, id: id)
    }
  } else {
    voice.pushToTalkUp()
  }
}
```

(If you do not want a new helper, call `voice.pushToTalkDown(onFinal: beginVoiceSession()!)`
and `voice.pushToTalkUp()` directly; guard `beginVoiceSession()` first.)

Contextual dictation into the focused field (explicit user action only):

```swift
func startDictationInFocusedField() {
  guard let handler = beginVoiceSession() else { return }
  voice.interactionMode = .dictation
  voice.automaticPunctuation = true
  voice.dictationContextProvider = { VoiceAccessibility.dictationContext() }
  voice.onDictation = { [weak self] text, _ in
    let inserted = VoiceAccessibility.insertDictation(text)
    if inserted { self?.voiceToken = nil }
    return inserted
  }
  voice.language = (model?.speech ?? .shared).language
  voice.start(onFinal: handler)
}
```

`beginVoiceSession()`'s existing `onUncertain` closure already drafts uncertain text instead of
running it; in dictation mode `VoiceSession` refuses to insert uncertain text and never calls
`onFinal`/`onDictation`. The existing `voice.message` display already shows the sensitive-field
denial reason and "Transcribing locally…" status.

When the agent answers or offers choices, record context so follow-ups work ("summarize that",
"read the second one", "the second one", "do that again"):

```swift
voice.recordAnswer(answerText)
voice.recordOptions(["Notes", "Calendar"])   // whatever choices the UI shows
// On the agent card/completion:
_ = voice.speak(answerText)                  // local, interruptible
// Read-aloud follow-up resolves through voice.selectionProvider or lastAnswer/lastOptions.
```

If you want option-selection follow-ups routed into Panel instead of delivered as text:

```swift
voice.onSelectOption = { [weak self] index, optionText in
  self?.handleOptionChosen(index: index, text: optionText)
}
```

Panel can also wire an explicit "Read selection" button directly to the session (the same local
synthesizer is shared with `voice.speak`):

```swift
Button("Read selection") {
  _ = voice.readSelection()
}
```

`voice.readSelection()` uses `VoiceAccessibility.selectedText()` through `selectionProvider`; if
nothing is selected it sets `voice.message` to "Select some text to read aloud." and speaks nothing.
Pressing the interrupt button in `VoiceBar`, or starting voice again, calls `voice.interruptSpeech()`
and stops immediately.

## 5. `SettingsPages.swift`

No new initializer is required. `SpeechSettingsSection(service: model.speech)` now embeds the new
sections (spoken language/Hinglish, push-to-talk/hands-free, custom wake phrases, microphone picker,
noise/quiet speech, partial transcription, personal dictionary/snippets, battery/warm helper/latency
and reset). The existing `Toggle("Listen for “Hey Windwake”", ..., $bar.listensForName)` remains the
explicit wake-listening opt-in:

```swift
@ViewBuilder private var voice: some View {
  @Bindable var bar = model.bar
  Section {
    toggle(
      "Listen for “Hey Windwake”",
      "Keeps the microphone on while Windwake runs. Custom wake phrases and the built-in name are matched locally.",
      $bar.listensForName)
    toggle(
      "Wait longer before starting",
      "Windwake starts soon after you stop talking. Turn this on if it cuts you off.", $bar.isPatient)
  } footer: {
    Text("While the bar is listening, talk nearby that sounds like a request can start one. The microphone button silences it.")
      .foregroundStyle(.secondary)
  }
  SpeechSettingsSection(service: model.speech)
}
```

After toggling `listensForName` on, optionally warm only if the user enabled it:

```swift
.onChange(of: bar.listensForName) { _, isOn in
  if isOn { Task { await model.speech.warmUpIfAppropriate() } }
}
```

## 6. `Tests/OpenfallCoreTests/main.swift`

This file is integrator-owned. The roadmap adds Swift checks to
`Tests/SpeechTests/WindwakeSpeechTests.swift` (run by `scripts/check-voice-session.sh`) and Python
offline checks in `scripts/check-voice-roadmap-offline.py` (run by
`scripts/check-voice-roadmap-offline.sh` and `scripts/check-voice-offline.sh`), so no change is required
for coverage. If you want the `OpenfallChecks` executable to smoke-test the new pure core APIs too,
add these exact lines after the existing `BarTests()` registrations in `main.swift`:

```swift
BarTests().cutsPhrases()
BarTests().hearsTheName()
// New core voice roadmap smoke checks (same-module OpenfallCore APIs):
expect(
  WakePhrase.command(in: "Hey Jarvis, open Notes", customAliases: ["Jarvis"])
    == "open Notes")
var profileSegmenter = SpeechSegmenter(pause: 0.8, profile: .quiet)
expect(profileSegmenter.inProgressSamples.isEmpty)
expect(profileSegmenter.boostedQuietSpeech([0.01, -0.01]).count == 2)
```

Do not move the existing speech tests into `main.swift`; they need `SpeechTests/WindwakeSpeechTests.swift`
and the mock `hewn` helper fixture compiled by `scripts/check-voice-session.sh`.

## Verification

```sh
scripts/check-voice-offline.sh        # Python static + reference rules (Linux/macOS)
scripts/check-voice-roadmap-offline.sh
scripts/check-voice-session.sh        # Swift speech suite on macOS (mock helper, no live mic)
scripts/check-voice.sh                # staged Afterquill bundle end-to-end (optional real model)
```

Offline checks verify: no Hex/Parakeet/providers/network in voice sources, process-group
cancellation preserved, provisional text never reaches final/insert callbacks, sensitive fields
denied, dictionary file mode 0600, dictionary/snippet, follow-up, Hinglish, wake alias, partial,
duplex, hands-free, latency, and power-policy rules.

## Known gaps / follow-ups

- The private IPC protocol of the bundled `hewn-whisper-helper` binary is not defined in this
  repository. Warm-up therefore checks that the helper is present, gates on battery/thermal policy,
  and performs a verified silent-WAV probe through `hewn` to warm the model/cache path; it does not
  speak an invented helper protocol. Replace the probe with a documented helper IPC when available.
- Speech settings and the voice controllers were verified with offline Python contracts and source
  checks here; the Linux environment has no `swiftc`, so the Swift suite (`check-voice-session.sh`)
  and full app build must run on the macOS 26 CI/runner. Live microphone, `say`/TTS audio output,
  CoreAudio device switching, and accessibility device insertion require a real macOS session.
- `AVSpeechSynthesizer` voice availability varies by installed system voices; `SpokenResponse`
  falls back to the requested BCP-47 language or `en-US`. Barge-in from spoken-command wake words
  while TTS is playing is intentionally not enabled (the mic is suppressed to avoid feedback);
  use the interrupt button/hotkey or start push-to-talk.
- Hinglish command normalization covers common romanized/Devanagari command verbs listed in
  `VoiceLanguage.swift`; arbitrary code-switched sentences pass through untouched for the
  multilingual model/agent to interpret. Dictation intentionally does not translate or rewrite
  Hindi/English script.
- Partial transcription and `MicrophoneCatalog` device selection are wired into the streaming
  `MicListener` (`AVAudioEngine`) path. The `VoiceSession` push-to-talk path uses `AVAudioRecorder`,
  which has no public per-recorder device selector on macOS, so it uses the system default input
  and does not show partial text until the final Afterquill transcript. Route push-to-talk through
  `MicListener`/`AVAudioEngine` later if both must honor the picker and partial display.
- `VoiceSession` hands-free auto-end uses `AVAudioRecorder` dB metering with a fixed threshold per
  sensitivity profile; it is not full voice activity detection. Tune thresholds on real hardware if
  needed. Live microphone, CoreAudio device switching, accessibility insertion, and TTS audio were
  not exercised in this Linux-only implementation environment.
