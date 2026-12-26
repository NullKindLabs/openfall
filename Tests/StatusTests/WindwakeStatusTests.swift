import Foundation

@MainActor @main struct WindwakeStatusTests {
  private static var passed = 0
  private static var failed = 0

  private static func check(_ condition: Bool, _ label: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
      passed += 1
    } else {
      failed += 1
      print("FAIL [\(file):\(line)] \(label)")
    }
  }

  private static func containsIgnoringCase(_ haystack: String, _ needle: String) -> Bool {
    haystack.range(of: needle, options: .caseInsensitive) != nil
  }

  static func main() {
// 1. Screenshot regression: ChatGPT failure while speech has no model installed.
do {
  let speech = SpeechStatusSummary.from(
    readiness: .noModelInstalled,
    isRefreshing: false,
    micStatus: .authorized
  )
  check(!speech.isReady, "noModelInstalled is not ready")
  check(speech.footerLabel == "Speech · No model", "footer reports exact 'Speech · No model'")
  check(speech.needsAttention, "noModelInstalled needs attention")
  check(!containsIgnoringCase(speech.setupDetail, "engine not found"), "noModelInstalled never says engine not found")
  check(containsIgnoringCase(speech.idleHint, "typing works"), "noModelInstalled reassures typing works")

  let diag = FailureDiagnostics.classify(
    reason: "ChatGPT authorization was rejected. Reconnect your account.",
    origin: .remoteProvider("ChatGPT"),
    stepCount: 0,
    speechStatusLabel: speech.footerLabel
  )
  check(diag.category == .providerAuth, "ChatGPT auth error classified as providerAuth")
  check(diag.origin == .remoteProvider("ChatGPT"), "origin stays ChatGPT")
  check(diag.primaryActions == [.openAISettings, .retry], "auth error offers AI settings and Retry")
  check(diag.category.subtitle == "AI sign-in or key needs attention", "honest subtitle for auth error")
  check(containsIgnoringCase(diag.recoveryHint, "Settings → AI"), "actionable recovery hint points to AI settings")
  check(!containsIgnoringCase(diag.diagnosticText, "Local ready"), "diagnostics never claim Local ready")

  // Even if stale message or mic.isSpeaking were true, hint MUST NOT say "Listening on this Mac".
  let hint = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "Still listening",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: true,
      isActivelyListening: true,
      isStartingAudio: false,
      hasText: false,
      taskKind: .failed(diag.category),
      speechSummary: speech,
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(!containsIgnoringCase(hint.text, "listening"), "failed ChatGPT hint never claims Listening")
  check(containsIgnoringCase(hint.text, "retry"), "failed ChatGPT hint offers retry recovery")
}

// 2. Helper missing vs worker missing vs sandbox unavailable vs selected model missing vs ready vs checking.
do {
  let cases: [(SpeechReadinessSnapshot, Bool, String, Bool)] = [
    (.noModelInstalled, true, "Speech · Checking…", false),
    (.missingHelper("Bundled speech helper missing."), true, "Speech · Helper missing", true),
    (.missingWorker("whisper-cli missing."), false, "Speech · Worker missing", true),
    (.sandboxUnavailable("sandbox-exec unavailable."), false, "Speech · Isolation unavailable", true),
    (.noModelInstalled, false, "Speech · No model", true),
    (.selectedModelMissing("whisper-small-q5_1"), false, "Speech · Model missing", true),
    (.ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small"), false, "Speech · Whisper Small", false),
    (.ready(installedCount: 2, activeModelID: "custom", modelDisplayName: nil), false, "Speech · On-device", false),
  ]
  for (readiness, refreshing, expectedFooter, expectedNeedsAttention) in cases {
    let summary = SpeechStatusSummary.from(
      readiness: readiness,
      isRefreshing: refreshing,
      micStatus: .authorized
    )
    check(summary.footerLabel == expectedFooter, "footer matches \(expectedFooter) (got \(summary.footerLabel))")
    check(summary.needsAttention == expectedNeedsAttention, "needsAttention matches for \(expectedFooter)")
    check(summary.isReady == readiness.isReady, "isReady matches for \(expectedFooter)")
    if !summary.isReady {
      let hint = QuickBarHintResolver.resolve(
        QuickBarHintInput(
          message: "",
          isStarting: false,
          isTranscribing: false,
          isSpeaking: false,
          isActivelyListening: true, // even if caller tries to lie, resolver must refuse
          isStartingAudio: false,
          hasText: false,
          taskKind: .none,
          speechSummary: summary,
          micStatus: .authorized,
          voiceUnavailableNotice: false,
          messageNeedsAISettings: false
        )
      )
      check(!containsIgnoringCase(hint.text, "listening"), "unready speech (\(expectedFooter)) never claims Listening")
      check(!containsIgnoringCase(hint.text, "say “close”"), "unready speech (\(expectedFooter)) never instructs voice close")
      check(containsIgnoringCase(hint.text, "typing"), "unready speech (\(expectedFooter)) preserves typing guidance")
    }
  }
}

// 3. Microphone permission blocked while speech runtime IS ready.
do {
  let ready = SpeechReadinessSnapshot.ready(
    installedCount: 1,
    activeModelID: "whisper-small-q5_1",
    modelDisplayName: "Whisper Small"
  )
  for status in [MicrophonePermissionState.denied, .restricted] {
    let summary = SpeechStatusSummary.from(readiness: ready, isRefreshing: false, micStatus: status)
    check(!summary.isReady, "blocked mic (\(status)) prevents ready voice")
    check(summary.footerLabel == "Speech · Mic blocked", "blocked mic footer is truthful")
    let hint = QuickBarHintResolver.resolve(
      QuickBarHintInput(
        message: "",
        isStarting: false,
        isTranscribing: false,
        isSpeaking: false,
        isActivelyListening: true,
        isStartingAudio: false,
        hasText: false,
        taskKind: .none,
        speechSummary: summary,
        micStatus: status,
        voiceUnavailableNotice: true,
        messageNeedsAISettings: false
      )
    )
    check(!containsIgnoringCase(hint.text, "listening"), "blocked mic hint never claims Listening")
    check(hint.suggestedAction == .openMicrophoneSettings, "blocked mic offers Microphone settings")
  }
}

// 4. Starting microphone (permission prompt / AVAudioEngine spin-up) never claims live listening prematurely.
do {
  let ready = SpeechReadinessSnapshot.ready(
    installedCount: 1,
    activeModelID: "whisper-small-q5_1",
    modelDisplayName: "Whisper Small"
  )
  let summary = SpeechStatusSummary.from(readiness: ready, isRefreshing: false, micStatus: .notDetermined)
  let pendingPerm = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: false,
      isActivelyListening: false,
      isStartingAudio: true,
      hasText: false,
      taskKind: .none,
      speechSummary: summary,
      micStatus: .notDetermined,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(containsIgnoringCase(pendingPerm.text, "permission"), "notDetermined starting mic reports permission wait")
  check(!containsIgnoringCase(pendingPerm.text, "listening on this mac"), "notDetermined starting mic never claims Listening")

  let startingEngine = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: false,
      isActivelyListening: false,
      isStartingAudio: true,
      hasText: false,
      taskKind: .none,
      speechSummary: summary,
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(containsIgnoringCase(startingEngine.text, "starting microphone"), "starting audio reports Starting microphone")
  check(!containsIgnoringCase(startingEngine.text, "listening on this mac"), "starting audio never claims Listening")

  let live = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: false,
      isActivelyListening: true,
      isStartingAudio: false,
      hasText: false,
      taskKind: .none,
      speechSummary: SpeechStatusSummary.from(readiness: ready, isRefreshing: false, micStatus: .authorized),
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(live.text == "Listening on this Mac. Speak or type.", "genuinely live ready mic shows honest Listening hint")
  check(!containsIgnoringCase(live.text, "say “close”") && !containsIgnoringCase(live.text, "say \"close\""), "live listening hint has no persistent say-close prompt")
}

// 5. Typing works and overrides idle/unavailable hints cleanly; provider start blockers offer AI settings.
do {
  let noModel = SpeechStatusSummary.from(readiness: .noModelInstalled, isRefreshing: false, micStatus: .authorized)
  let typed = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: false,
      isActivelyListening: false,
      isStartingAudio: false,
      hasText: true,
      taskKind: .none,
      speechSummary: noModel,
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(typed.text == "Press Return to run it.", "draft text shows Return hint even without speech model")

  let blocker = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "Sign in with ChatGPT in Settings → AI to run this request.",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: true, // ambient noise must never hide start blocker
      isActivelyListening: false,
      isStartingAudio: false,
      hasText: true,
      taskKind: .none,
      speechSummary: noModel,
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: true
    )
  )
  check(blocker.suggestedAction == .openAISettings, "provider start blocker surfaces AI settings action")
  check(containsIgnoringCase(blocker.text, "Sign in with ChatGPT"), "ambient noise never hides provider blocker")
}

// 6. Failure classification & cancellation vs failure separation.
do {
  for cancel in [
    "",
    "Stopped with Esc.",
    "Stopped by voice.",
    "Stopped by user.",
    "Stopped.",
    "Cancelled.",
    "Canceled.",
    "Replaced by a new task.",
    "Account disconnected.",
  ] {
    check(FailureDiagnostics.isCancellation(cancel), "cancellation recognized: '\(cancel)'")
  }
  for err in [
    "No installed app is called \"Ghost\".",
    "The reply was not one valid JSON step.",
    "ChatGPT authorization was rejected.",
    "Stopped after 30 steps without finishing.",
  ] {
    check(!FailureDiagnostics.isCancellation(err), "failure NOT misclassified as cancel: '\(err)'")
  }

  check(
    FailureDiagnostics.classify(reason: "ChatGPT plan usage limit reached (429).", origin: .remoteProvider("ChatGPT")).category == .providerQuota,
    "429/plan limit -> providerQuota"
  )
  check(
    FailureDiagnostics.classify(reason: "Enable ChatGPT plan usage in Settings → AI to run this request.", origin: .remoteProvider("ChatGPT")).category == .providerAuth,
    "plan usage permission missing -> providerAuth"
  )
  check(
    FailureDiagnostics.classify(reason: "Model “gpt-5-missing” is no longer in the catalog.", origin: .remoteProvider("ChatGPT")).category == .providerModel,
    "missing catalog model -> providerModel"
  )
  check(
    FailureDiagnostics.classify(reason: "The Internet connection appears to be offline.", origin: .remoteProvider("ChatGPT")).category == .providerNetwork,
    "offline error -> providerNetwork"
  )
  check(
    FailureDiagnostics.classify(reason: "The reply was not one valid JSON step.", origin: .remoteProvider("ChatGPT")).category == .providerResponse,
    "invalid JSON -> providerResponse"
  )
  check(
    FailureDiagnostics.classify(reason: "Turn on Windwake in System Settings → Privacy & Security → Accessibility.", origin: .unknown).primaryActions == [.openAccessibilitySettings, .retry],
    "Accessibility failure offers Accessibility settings"
  )
  check(
    FailureDiagnostics.classify(reason: "No installed app is called \"Ghost\".", origin: .localCommand).category == .localApp,
    "missing app -> localApp"
  )
  check(
    FailureDiagnostics.classify(reason: "Stopped after 30 steps without finishing.", origin: .remoteProvider("OpenCode Go")).category == .stepLimit,
    "max steps -> stepLimit"
  )
}

// 7. Privacy-safe diagnostics scrubbing.
do {
  let leaky = """
  Request failed for user@example.com at https://api.openai.com/v1/responses?access_token=topsecret123&foo=bar#frag
  Header: Bearer abc.def.ghi_jkl Key: sk-1234567890abcdef123456 OpenCode: oc_sk_1234567890abcdef
  JWT: eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signaturepart
  """
  let diag = FailureDiagnostics.classify(
    reason: leaky,
    origin: .remoteProvider("ChatGPT"),
    stepCount: 2,
    speechStatusLabel: "Speech · No model"
  )
  for forbidden in [
    "user@example.com",
    "topsecret123",
    "foo=bar",
    "#frag",
    "abc.def.ghi_jkl",
    "sk-1234567890abcdef123456",
    "oc_sk_1234567890abcdef",
    "eyJhbGciOiJIUzI1NiJ9",
    "signaturepart",
  ] {
    check(!diag.diagnosticText.contains(forbidden), "diagnostic scrubs secret/PII: \(forbidden)")
    check(!diag.safeSummary.contains(forbidden), "safeSummary scrubs secret/PII: \(forbidden)")
  }
  check(diag.diagnosticText.contains("https://api.openai.com/v1/responses"), "diagnostic preserves safe endpoint path")
  check(diag.diagnosticText.contains("Outcome: Failed"), "diagnostic includes outcome")
  check(diag.diagnosticText.contains("Origin: ChatGPT"), "diagnostic includes non-secret origin")
  check(diag.diagnosticText.contains("Steps recorded: 2"), "diagnostic includes step count")
  check(diag.diagnosticText.contains("Speech: Speech · No model"), "diagnostic includes speech status")
}

// 8. Origin labels never report "Local ready".
do {
  check(TaskOrigin.unknown.shortLabel == nil, "unknown origin omits short label")
  check(TaskOrigin.localCommand.shortLabel == "Local", "localCommand short label is Local")
  check(TaskOrigin.localSpeech.shortLabel == "Speech", "localSpeech short label is Speech")
  check(TaskOrigin.remoteProvider("ChatGPT").shortLabel == "ChatGPT", "ChatGPT origin keeps provider name")
  check(TaskOrigin.remoteProvider(nil).shortLabel == "Remote AI", "nil provider defaults to Remote AI")
  for origin in [TaskOrigin.unknown, .localCommand, .localSpeech, .remoteProvider("ChatGPT"), .remoteProvider(nil)] {
    check(origin.shortLabel != "Local ready", "origin never says Local ready")
  }
}

// 9. Combinatorial hint matrix: no contradiction across task/speech/mic/speaking combinations.
do {
  let readinessStates: [SpeechReadinessSnapshot] = [
    .ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small"),
    .checking,
    .missingHelper("Helper missing."),
    .missingWorker("Worker missing."),
    .sandboxUnavailable("Sandbox unavailable."),
    .noModelInstalled,
    .selectedModelMissing("old-model"),
  ]
  let micStates: [MicrophonePermissionState] = [.authorized, .notDetermined, .denied, .restricted]
  let taskKinds: [TaskBannerKind] = [
    .none, .working, .confirming, .asking, .completed, .cancelled,
    .failed(.providerAuth), .failed(.providerNetwork), .failed(.accessibility),
  ]
  for readiness in readinessStates {
    for mic in micStates {
      let summary = SpeechStatusSummary.from(readiness: readiness, isRefreshing: false, micStatus: mic)
      for task in taskKinds {
        for speaking in [false, true] {
          for live in [false, true] {
            for startingAudio in [false, true] {
              let hint = QuickBarHintResolver.resolve(
                QuickBarHintInput(
                  message: "",
                  isStarting: false,
                  isTranscribing: false,
                  isSpeaking: speaking,
                  isActivelyListening: live,
                  isStartingAudio: startingAudio,
                  hasText: false,
                  taskKind: task,
                  speechSummary: summary,
                  micStatus: mic,
                  voiceUnavailableNotice: false,
                  messageNeedsAISettings: false
                )
              )
              if case .failed = task {
                check(!containsIgnoringCase(hint.text, "listening"), "matrix failed never says Listening")
              }
              if !summary.isReady || mic.isBlocked {
                check(!containsIgnoringCase(hint.text, "listening"), "matrix unready/blocked never says Listening")
              }
              if startingAudio && !live {
                check(!containsIgnoringCase(hint.text, "listening on this mac"), "matrix startingAudio never claims live")
              }
              check(!containsIgnoringCase(hint.text, "local ready"), "matrix hint never says Local ready")
            }
          }
        }
      }
    }
  }

  // Mic denied error message before AVAuthorizationStatus refresh still offers Microphone settings.
  let ready = SpeechStatusSummary.from(
    readiness: .ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small"),
    isRefreshing: false,
    micStatus: .notDetermined
  )
  let deniedPrompt = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "Allow the microphone for Windwake in System Settings → Privacy & Security.",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: true,
      isActivelyListening: false,
      isStartingAudio: false,
      hasText: false,
      taskKind: .none,
      speechSummary: ready,
      micStatus: .notDetermined,
      voiceUnavailableNotice: true,
      messageNeedsAISettings: false
    )
  )
  check(deniedPrompt.suggestedAction == .openMicrophoneSettings, "mic permission error offers Microphone settings")
  check(containsIgnoringCase(deniedPrompt.text, "Allow the microphone"), "mic permission error not hidden by ambient noise")

  // Asking with voice genuinely live vs unready.
  let askLive = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: false,
      isActivelyListening: true,
      isStartingAudio: false,
      hasText: false,
      taskKind: .asking,
      speechSummary: ready,
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(containsIgnoringCase(askLive.text, "say or type"), "asking with live ready voice allows spoken answer")

  let noModel = SpeechStatusSummary.from(readiness: .noModelInstalled, isRefreshing: false, micStatus: .authorized)
  let askNoModel = QuickBarHintResolver.resolve(
    QuickBarHintInput(
      message: "",
      isStarting: false,
      isTranscribing: false,
      isSpeaking: false,
      isActivelyListening: true,
      isStartingAudio: false,
      hasText: false,
      taskKind: .asking,
      speechSummary: noModel,
      micStatus: .authorized,
      voiceUnavailableNotice: false,
      messageNeedsAISettings: false
    )
  )
  check(!containsIgnoringCase(askNoModel.text, "say"), "asking without speech model never says Say")

  // Long model display names fall back to compact model ID in footer.
  let longName = SpeechStatusSummary.from(
    readiness: .ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small Multilingual Quantized Extra Long Name"),
    isRefreshing: false,
    micStatus: .authorized
  )
  check(longName.footerLabel == "Speech · whisper-small-q5_1", "long model display name uses compact ID in footer")

  // Diagnostic text truncates very long errors cleanly without newlines/control chars.
  let huge = String(repeating: "x", count: 600) + "\u{07}\nsecond"
  let scrubbed = FailureDiagnostics.sanitize(huge, maxLength: 80)
  check(scrubbed.count == 80, "sanitize bounds length to maxLength")
  check(!scrubbed.contains("\n") && !scrubbed.contains("\u{07}"), "sanitize strips newlines and control chars")

  // Local command / permission errors stay visible even when ambient noise sets isSpeaking = true.
  let readyAuthorized = SpeechStatusSummary.from(
    readiness: .ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small"),
    isRefreshing: false,
    micStatus: .authorized
  )
  for stickyMessage in [
    "No browser is available.",
    "No installed app is called \"Ghost\".",
    "Calendar is not available.",
    "Access is blocked.",
    "Microphone is restricted.",
  ] {
    let resolved = QuickBarHintResolver.resolve(
      QuickBarHintInput(
        message: stickyMessage,
        isStarting: false,
        isTranscribing: false,
        isSpeaking: true,
        isActivelyListening: true,
        isStartingAudio: false,
        hasText: false,
        taskKind: .none,
        speechSummary: readyAuthorized,
        micStatus: .authorized,
        voiceUnavailableNotice: false,
        messageNeedsAISettings: false
      )
    )
    check(resolved.text == stickyMessage, "ambient noise never hides sticky error: \(stickyMessage)")
    check(!containsIgnoringCase(resolved.text, "listening"), "sticky error never replaced by Listening: \(stickyMessage)")
  }
}


// 10. v0.0.5 timing policy: fast mode minimizes avoidable waits; patient mode preserves longer waits.
do {
  check(
    VoiceDispatchTiming.startDelayMs(routeDelayMs: 0, isComplete: true, isPatient: false) == 0,
    "instant local route starts with no delay")
  check(
    VoiceDispatchTiming.startDelayMs(routeDelayMs: 650, isComplete: true, isPatient: false) == 650,
    "fast complete route keeps its route-derived safety wait")
  check(
    VoiceDispatchTiming.startDelayMs(routeDelayMs: 0, isComplete: true, isPatient: true)
      == VoiceDispatchTiming.patientCompleteDelayMs,
    "patient mode preserves complete-request delay")
  let fastUnfinished = VoiceDispatchTiming.startDelayMs(
    routeDelayMs: 0, isComplete: false, isPatient: false)
  let patientUnfinished = VoiceDispatchTiming.startDelayMs(
    routeDelayMs: 0, isComplete: false, isPatient: true)
  check(fastUnfinished > 0 && fastUnfinished < patientUnfinished, "fast unfinished wait is shorter than patient")
  check(patientUnfinished == VoiceDispatchTiming.patientUnfinishedDelayMs, "patient unfinished wait preserved")
  check(
    VoiceDispatchTiming.micPauseSeconds(isPatient: true, isAnswering: true, isBusy: true, isListening: true)
      == VoiceDispatchTiming.patientMicPauseSeconds,
    "patient mode preserves its longer microphone pause")
  check(
    VoiceDispatchTiming.micPauseSeconds(isPatient: false, isAnswering: false, isBusy: true, isListening: true)
      < 0.5,
    "fast busy microphone pause is minimized")
  check(
    VoiceDispatchTiming.micPauseSeconds(isPatient: false, isAnswering: true, isBusy: true, isListening: true)
      < 0.8,
    "fast answering microphone pause is minimized")
  check(
    VoiceDispatchTiming.micPauseSeconds(isPatient: false, isAnswering: false, isBusy: false, isListening: true)
      <= 0.35,
    "fast listening microphone pause is minimized")
}

// 11. v0.0.5 contextual hints: listening, acting, redirecting, queued, confirmations, patient mode.
do {
  let ready = SpeechStatusSummary.from(
    readiness: .ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small"),
    isRefreshing: false,
    micStatus: .authorized)
  func hint(
    message: String = "",
    isStarting: Bool = false,
    isTranscribing: Bool = false,
    isSpeaking: Bool = false,
    isActivelyListening: Bool = false,
    isStartingAudio: Bool = false,
    hasText: Bool = false,
    taskKind: TaskBannerKind = .none,
    isPatient: Bool = false,
    startDelayMs: Int? = nil,
    canSteer: Bool = false,
    isRedirecting: Bool = false,
    pendingBusyCount: Int = 0
  ) -> String {
    QuickBarHintResolver.resolve(
      QuickBarHintInput(
        message: message,
        isStarting: isStarting,
        isTranscribing: isTranscribing,
        isSpeaking: isSpeaking,
        isActivelyListening: isActivelyListening,
        isStartingAudio: isStartingAudio,
        hasText: hasText,
        taskKind: taskKind,
        speechSummary: ready,
        micStatus: .authorized,
        voiceUnavailableNotice: false,
        messageNeedsAISettings: false,
        isPatient: isPatient,
        startDelayMs: startDelayMs,
        canSteer: canSteer,
        isRedirecting: isRedirecting,
        pendingBusyCount: pendingBusyCount
      )
    ).text
  }
  check(hint(taskKind: .confirming).contains("Allow once"), "confirmation hint points to explicit approval")
  check(hint(taskKind: .confirming).contains("cannot approve"), "confirmation hint blocks typed/spoken approval")
  check(hint(isActivelyListening: true, taskKind: .asking).contains("Say or type"), "asking with live mic allows spoken answer")
  check(hint(isActivelyListening: false, taskKind: .asking).contains("Type your answer"), "asking without live mic keeps typed answer")
  check(hint(taskKind: .asking).contains("above") && !containsIgnoringCase(hint(taskKind: .asking), "listening"), "asking hint never claims listening")

  check(hint(taskKind: .working, canSteer: true).contains("redirect"), "working task advertises live redirect")
  check(hint(taskKind: .working, canSteer: true).contains("Stop"), "working task advertises Stop")
  check(hint(taskKind: .working, canSteer: false).contains("queued"), "working task without steering explains queueing")
  check(hint(taskKind: .working, isRedirecting: true).contains("Redirecting"), "redirecting state is explicit")
  check(hint(taskKind: .working, canSteer: true, pendingBusyCount: 2).contains("2 instructions queued"), "queued count is explicit")

  let patient = hint(
    isStarting: true, isPatient: true, startDelayMs: VoiceDispatchTiming.patientCompleteDelayMs)
  check(patient.contains("Patient mode"), "patient countdown is labeled")
  check(patient.contains("Run now"), "countdown offers Run now")
  let fast = hint(isStarting: true, isPatient: false, startDelayMs: 450)
  check(fast.contains("Starting in"), "fast countdown reports measured delay")
  let immediate = hint(isStarting: true, isPatient: false, startDelayMs: 0)
  check(immediate.contains("Starting now"), "zero-delay countdown says starting now")

  check(hint(message: "Saved while task runs: “open Notes”", taskKind: .working).contains("Saved while task runs"), "queue notice is not hidden")
  check(hint(message: "Redirecting: “open Notes”", isSpeaking: true, taskKind: .working).contains("Redirecting"), "redirect message survives ambient speech")
  check(hint(hasText: true).contains("Press Return"), "typed draft remains runnable")
  check(hint(isTranscribing: true).contains("Transcribing locally"), "transcription status stays local")
  check(!containsIgnoringCase(hint(isActivelyListening: true), "say “close”"), "live listening hint never asks user to say close")
  check(!containsIgnoringCase(hint(taskKind: .working, canSteer: true), "say “stop”"), "working hint never asks user to say stop instead of Stop control")
}

// 12. v0.0.5 busy instruction router: no silent drops and no typed/spoken approval bypass.
do {
  check(
    BusyInstructionRouter.route("   ", source: .typed, isConfirming: false, canSteer: false, currentQueueCount: 0)
      == .ignoredEmpty,
    "empty busy instruction is ignored explicitly")
  for phrase in ["Stop", "stop now!", "Never mind", "cancel that", "Stop Windwake"] {
    check(
      BusyInstructionRouter.route(phrase, source: .voice, isConfirming: false, canSteer: true, currentQueueCount: 0)
        == .stopRequested,
      "busy stop phrase stops task: \(phrase)")
  }
  for phrase in ["yes", "Yes, please.", "allow once", "Approve", "run remaining steps", "send it", "confirm", "go ahead"] {
    let disposition = BusyInstructionRouter.route(
      phrase, source: .typed, isConfirming: true, canSteer: false, currentQueueCount: 0)
    if case .approvalBlocked(let reason) = disposition {
      check(reason.contains("cannot approve"), "approval phrase blocked with explanation: \(phrase)")
    } else {
      check(false, "approval phrase must never approve: \(phrase)")
    }
  }
  if case .queued(let item) = BusyInstructionRouter.route(
    "open Notes instead", source: .typed, isConfirming: true, canSteer: false, currentQueueCount: 0)
  {
    check(item.status == .awaitingConfirmation, "non-approval typed while confirming is saved")
    check(item.source == .typed, "saved instruction retains source")
  } else {
    check(false, "non-approval while confirming must be queued, never dropped")
  }
  if case .steered(let item) = BusyInstructionRouter.route(
    "use the second one", source: .voice, isConfirming: false, canSteer: true, currentQueueCount: 0)
  {
    check(item.status == .sendingRedirect, "steerable instruction is marked redirecting")
  } else {
    check(false, "steerable busy instruction should steer")
  }
  if case .queued(let item) = BusyInstructionRouter.route(
    "open Notes after this", source: .typed, isConfirming: false, canSteer: false, currentQueueCount: 1)
  {
    check(item.status == .queued, "non-steerable busy instruction is queued")
    check(item.reason.contains("nothing is lost"), "queued item explains retention")
  } else {
    check(false, "non-steerable busy instruction must queue")
  }
  if case .queueFull(let reason) = BusyInstructionRouter.route(
    "another", source: .typed, isConfirming: false, canSteer: false,
    currentQueueCount: BusyInstructionRouter.maxQueued)
  {
    check(reason.contains("Queue full"), "queue full is explained, not silent")
  } else {
    check(false, "full queue should report queueFull")
  }
  check(BusyInstructionRouter.canonicalPhrase("  Please, Stop!  ") == "stop", "canonical phrase trims punctuation/please")
  check(BusyInstructionRouter.isStopPhrase("STOP."), "stop phrase ignores case/punctuation")
  check(BusyInstructionRouter.isApprovalPhrase("Approve and run once"), "approval phrase detects exact approval")
  check(!BusyInstructionRouter.isApprovalPhrase("open the app"), "ordinary instruction is not approval")
}

// 13. v0.0.5 partial transcript state: display-only by default; only safe clauses allow execution.
do {
  let partial = PartialTranscriptState(text: "open No", isFinal: false, safety: .partialOnly)
  check(partial.displayBadge == "Draft", "partial draft badge")
  check(!partial.allowsExecution, "partial transcript never allows execution")
  let safe = PartialTranscriptState(text: "open Notes", isFinal: false, safety: .safeClause)
  check(safe.displayBadge == "Safe clause", "safe clause badge")
  check(safe.allowsExecution, "safe clause is the only executable classification")
  let final = PartialTranscriptState(text: "open Notes", isFinal: true, safety: .finalTranscript)
  check(final.displayBadge == "Heard" && final.isFinal, "final transcript badge")
  check(!final.allowsExecution, "final transcript executes only through final submit path")
  let blocked = PartialTranscriptState(text: "yes", isFinal: false, safety: .blockedApproval)
  check(blocked.displayBadge == "Blocked" && !blocked.allowsExecution, "approval phrase is visibly blocked")
}

// 14. v0.0.5 performance feedback: strictly measured values, no invented estimates.
do {
  check(PerformanceFeedback.formatDuration(ms: 0) == "0 ms", "duration formats milliseconds")
  check(PerformanceFeedback.formatDuration(ms: 650) == "650 ms", "duration formats sub-second")
  check(PerformanceFeedback.formatDuration(ms: 1300) == "1.3 s", "duration formats seconds")
  check(PerformanceFeedback.formatDuration(ms: 42_000) == "42 s", "duration formats whole seconds")
  check(PerformanceFeedback.formatDuration(ms: 125_000) == "2m 05s", "duration formats minutes")
  check(PerformanceFeedback.formatSeconds(2.5) == "2.5 s", "duration formats measured seconds")

  var perf = PerformanceFeedback(
    routeLabel: "ChatGPT", isPatient: true, isActive: false, outcomeLabel: "done",
    sttMs: 400, dispatchDelayMs: 1300, firstFeedbackMs: 900, elapsedMs: 3200,
    modelWaitSeconds: 1.2, actionSeconds: 0.4, stepCount: 2, tokenCount: 57)
  check(perf.waitLabel == "Patient wait 1.3 s (configured)", "patient wait label is explicitly configured")
  check(perf.compactSummary == "ChatGPT · done · 3.2 s · 2 steps · 57 tok", "compact summary includes measured fields")
  let detail = perf.detailLine
  for token in ["STT 400 ms", "Patient wait 1.3 s (configured)", "First response 900 ms", "Model 1.2 s", "Mac 400 ms", "Total 3.2 s", "2 steps", "57 tokens"] {
    check(detail.contains(token), "detail line includes \(token)")
  }
  perf.isPatient = false
  perf.dispatchDelayMs = 0
  check(perf.waitLabel == "Instant", "instant wait label")
  perf.dispatchDelayMs = 450
  check(perf.waitLabel == "Safety wait 450 ms (configured)", "fast safety wait label is explicitly configured")
  let empty = PerformanceFeedback(routeLabel: "Local")
  check(empty.detailLine == "Local · No timing recorded yet.", "missing timing stays honest")
  check(!empty.compactSummary.contains("%"), "performance never invents percentages")
}

// 15. v0.0.5 interaction presentation: clear contextual modes, typed input, confirmations, dismiss vs stop.
do {
  let confirming = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, isConfirming: true, origin: .remoteProvider("ChatGPT")))
  check(confirming.mode == .confirming, "confirming mode")
  check(!confirming.allowsTypedInput, "confirming disables typed approval input")
  check(confirming.stopLabel == "Stop task", "confirming offers Stop task")
  check(confirming.dismissLabel == "Dismiss", "confirming offers Dismiss")
  check(confirming.dismissHelp.contains("approval stays pending"), "dismiss leaves approval pending")
  check(confirming.shortcutHint.contains("Esc stops task") && confirming.shortcutHint.contains("dismisses"), "confirming shortcut hint distinguishes Esc vs dismiss")

  let visual = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, isAsking: true, isVisualConsent: true, isActivelyListening: true))
  check(visual.mode == .asking(canSpeakAnswer: false, isVisualConsent: true), "visual consent cannot be answered by voice")
  check(visual.primaryStatus.contains("explicit button"), "visual consent requires explicit button")
  check(!visual.allowsTypedInput, "asking hides main typed input because card owns answer")
  let spokenAsk = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, isAsking: true, isActivelyListening: true))
  check(spokenAsk.mode == .asking(canSpeakAnswer: true, isVisualConsent: false), "live mic allows spoken answer")
  check(spokenAsk.primaryStatus.contains("spoken or typed"), "spoken ask status is contextual")

  let acting = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, canSteer: true, origin: .remoteProvider("ChatGPT"), detail: "Reading Mail controls"))
  check(acting.mode == .acting(origin: .remoteProvider("ChatGPT"), detail: "Reading Mail controls", canSteer: true), "acting mode carries detail/origin/steer")
  check(acting.allowsTypedInput, "acting keeps typed input available")
  check(acting.typedSubmitTitle == "Redirect", "acting with steering offers Redirect")
  check(acting.stopLabel == "Stop task" && acting.dismissLabel == "Dismiss", "acting separates Stop task and Dismiss")
  check(acting.dismissHelp.contains("task keeps running"), "dismiss explains task continues")
  let queued = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, canSteer: false, origin: .localCommand, detail: ""))
  check(queued.typedSubmitTitle == "Queue", "acting without steering offers Queue")
  check(queued.primaryStatus.contains("queue"), "queued status explains safe queueing")

  let redirecting = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, canSteer: true, activeRedirectText: "use the second account", origin: .remoteProvider("ChatGPT")))
  check(redirecting.mode == .redirecting(instruction: "use the second account", origin: .remoteProvider("ChatGPT")), "redirecting mode carries instruction")
  check(redirecting.primaryStatus.contains("Applying"), "redirecting status shows instruction preview")
  check(redirecting.allowsTypedInput, "redirecting allows another instruction")

  let busyQueued = InteractionPresentation.resolve(
    InteractionInput(hasActiveTask: true, canSteer: false, pendingBusyCount: 3, origin: .remoteProvider("ChatGPT")))
  check(busyQueued.mode == .busyQueued(count: 3, origin: .remoteProvider("ChatGPT")), "busy queued mode carries count")
  check(busyQueued.primaryStatus.contains("3 instructions queued"), "busy queued count is visible")

  let listening = InteractionPresentation.resolve(
    InteractionInput(isActivelyListening: true, hasDraft: true))
  check(listening.mode == .listening, "listening mode takes precedence over draft")
  check(listening.allowsTypedInput, "listening keeps typed input available")
  check(listening.stopLabel == "Stop listening", "listening stop silences microphone")
  check(listening.dismissHelp.contains("stop listening"), "dismiss also stops foreground listening")
  check(listening.typedSubmitTitle == "Run", "listening submit title")

  let transcribing = InteractionPresentation.resolve(InteractionInput(isTranscribing: true))
  check(transcribing.mode == .transcribing && transcribing.stopLabel == "Stop listening", "transcribing has stop listening")
  check(transcribing.allowsTypedInput, "transcribing keeps typed input available")

  let startingMic = InteractionPresentation.resolve(
    InteractionInput(isStartingMicrophone: true, micPermission: .notDetermined))
  check(startingMic.mode == .voiceStarting(waitingForPermission: true), "starting mic reports permission wait")
  check(startingMic.primaryStatus.contains("permission"), "starting mic permission status")

  let fastCountdown = InteractionPresentation.resolve(
    InteractionInput(isStartingCountdown: true, startDelayMs: 450, isPatient: false, hasDraft: true))
  check(fastCountdown.mode == .startingCountdown(delayMs: 450, isPatient: false), "fast countdown mode")
  check(fastCountdown.typedSubmitTitle == "Run now", "countdown offers Run now")
  check(fastCountdown.stopLabel == "Cancel start", "countdown stop cancels start")
  let patientCountdown = InteractionPresentation.resolve(
    InteractionInput(isStartingCountdown: true, startDelayMs: 1300, isPatient: true))
  check(patientCountdown.badgeText == "Patient wait", "patient badge")
  check(patientCountdown.primaryStatus.contains("Patient mode"), "patient status")

  let drafting = InteractionPresentation.resolve(InteractionInput(hasDraft: true))
  check(drafting.mode == .drafting, "drafting mode")
  check(drafting.stopLabel == "Clear draft", "draft stop clears draft")
  check(drafting.dismissLabel == "Dismiss", "draft dismiss hides overlay")

  let failed = InteractionPresentation.resolve(
    InteractionInput(failedCategory: .providerQuota))
  check(failed.mode == .failed(.providerQuota) && failed.stopLabel == nil, "failed mode has no stop")
  check(failed.primaryStatus == "AI plan limit or credits reached", "failed status uses honest category subtitle")
  let cancelled = InteractionPresentation.resolve(InteractionInput(taskCancelled: true))
  check(cancelled.mode == .cancelled && cancelled.stopLabel == nil, "cancelled mode has no stop")
  let completed = InteractionPresentation.resolve(
    InteractionInput(origin: .localCommand, taskCompleted: true))
  check(completed.mode == .completed(origin: .localCommand) && completed.stopLabel == nil, "completed mode carries origin")
  let idle = InteractionPresentation.resolve(InteractionInput())
  check(idle.mode == .idle && idle.allowsTypedInput, "idle mode keeps typed input")
  check(idle.stopLabel == nil && idle.dismissLabel == "Dismiss", "idle only offers dismiss")
  for state in [confirming, visual, spokenAsk, acting, queued, redirecting, busyQueued, listening, transcribing, startingMic, fastCountdown, patientCountdown, drafting] {
    if let stop = state.stopLabel {
      check(stop != state.dismissLabel, "stop and dismiss labels are distinct: \(state.mode)")
    }
  }
}

// 16. Honest provider wait phases: neutral unknown, separate authorizing vs waiting, no secret leakage.
do {
  let unknown = ProviderWaitPresentation.resolve(
    stage: .unknown, origin: .remoteProvider("ChatGPT"))
  check(unknown.badgeText == "Preparing", "unknown provider phase uses neutral badge")
  check(unknown.statusText == "Preparing request", "unknown provider phase stays neutral")
  check(!containsIgnoringCase(unknown.statusText, "waiting"), "unknown provider phase never claims waiting")
  check(!containsIgnoringCase(unknown.statusText, "authoriz"), "unknown provider phase never claims authorizing")
  check(!unknown.statusText.contains("ChatGPT"), "unknown provider phase does not invent provider copy")

  let authorizing = ProviderWaitPresentation.resolve(
    stage: .loadingCredentials, origin: .remoteProvider("ChatGPT"))
  check(authorizing.badgeText == "Authorizing", "loading credentials badge says Authorizing")
  check(authorizing.statusText == "Authorizing ChatGPT…", "loading credentials copy names authorization")
  check(authorizing.isAuthorizing && !authorizing.isAwaitingProviderResponse, "loading credentials flags are distinct")
  check(!containsIgnoringCase(authorizing.statusText, "waiting for chatgpt response"), "authorizing never claims waiting for response")
  check(authorizing.accessibilityLabel.contains("credentials"), "authorizing accessibility explains credentials")

  let waiting = ProviderWaitPresentation.resolve(
    stage: .awaitingProvider, origin: .remoteProvider("ChatGPT"))
  check(waiting.badgeText == "Waiting", "awaiting provider badge says Waiting")
  check(waiting.statusText == "Waiting for ChatGPT response", "awaiting provider copy names provider wait")
  check(waiting.isAwaitingProviderResponse && !waiting.isAuthorizing, "awaiting provider flags are distinct")
  check(!containsIgnoringCase(waiting.statusText, "authoriz"), "waiting never claims authorization")
  check(waiting.accessibilityLabel.contains("Credentials are ready"), "waiting accessibility states credentials ready")

  let authorizingUnknown = ProviderWaitPresentation.resolve(
    stage: .loadingCredentials, origin: .unknown)
  check(authorizingUnknown.statusText == "Authorizing AI provider…", "unknown provider authorizing stays neutral")
  let waitingUnknown = ProviderWaitPresentation.resolve(
    stage: .awaitingProvider, origin: .unknown)
  check(waitingUnknown.statusText == "Waiting for AI provider response", "unknown provider waiting stays neutral")

  let leakyProvider = "ChatGPT sk-1234567890abcdef123456 user@example.com"
  let origin = TaskOrigin.remoteProvider(leakyProvider)
  check(!(origin.shortLabel ?? "").contains("sk-1234567890abcdef123456"), "origin scrubs key-like provider text")
  check(!(origin.displayName).contains("user@example.com"), "origin scrubs email provider text")
  let leakyWait = ProviderWaitPresentation.resolve(
    stage: .loadingCredentials, origin: .remoteProvider(leakyProvider))
  for forbidden in ["sk-1234567890abcdef123456", "user@example.com"] {
    check(!leakyWait.statusText.contains(forbidden), "provider wait copy never exposes secret: \(forbidden)")
    check(!leakyWait.accessibilityLabel.contains(forbidden), "provider wait accessibility never exposes secret: \(forbidden)")
  }
  let queryOrigin = TaskOrigin.remoteProvider(
    "ChatGPT https://api.example.com/v1/responses?access_token=topsecret123#frag")
  let queryWait = ProviderWaitPresentation.resolve(
    stage: .awaitingProvider, origin: queryOrigin)
  check(!queryWait.statusText.contains("topsecret123") && !queryWait.statusText.contains("#frag"),
    "provider wait copy strips URL credentials")
  let originDiag = FailureDiagnostics.classify(
    reason: "Authorization failed.", origin: .remoteProvider(leakyProvider))
  check(!originDiag.diagnosticText.contains("sk-1234567890abcdef123456"), "diagnostics scrub provider secret")
  check(!originDiag.recoveryHint.contains("user@example.com"), "recovery hint scrubs provider email")
}

// 17. Configured delay is never presented as measured latency; observed latency is separate.
do {
  var activePerf = PerformanceFeedback(routeLabel: "ChatGPT", isActive: true, dispatchDelayMs: 650)
  check(activePerf.compactSummary == "ChatGPT", "active compact summary omits configured 650ms delay")
  check(!activePerf.compactSummary.contains("650"), "configured delay never appears as latency in summary")
  check(activePerf.waitLabel == "Safety wait 650 ms (configured)", "configured delay label is explicit")
  check(activePerf.detailLine.contains("Safety wait 650 ms (configured)"), "detail identifies configured wait")
  check(!activePerf.detailLine.contains("Latency"), "configured wait is not labeled measured latency")
  activePerf.measuredLatencyMs = 42
  check(activePerf.compactSummary == "ChatGPT · Latency 42 ms", "measured latency can appear in active summary")
  check(activePerf.detailLine.contains("Latency 42 ms"), "measured latency appears separately in detail")
  check(activePerf.detailLine.contains("Safety wait 650 ms (configured)"), "detail keeps configured wait distinct")

  let separated = PerformanceFeedback(
    routeLabel: "ChatGPT", isPatient: false, isActive: false, outcomeLabel: "done",
    dispatchDelayMs: 650, measuredLatencyMs: 42, firstFeedbackMs: 120, elapsedMs: 1500,
    stepCount: 1, tokenCount: 12)
  check(separated.compactSummary == "ChatGPT · done · 1.5 s · 1 step · 12 tok", "measured summary stays elapsed-based")
  check(!separated.compactSummary.contains("650"), "completed summary never displays configured delay as latency")
  check(separated.detailLine.contains("Safety wait 650 ms (configured)"), "detail labels configured delay")
  check(separated.detailLine.contains("Latency 42 ms"), "detail reports measured latency")
  check(separated.detailLine.contains("First response 120 ms"), "detail reports measured first response")

  let zeroDelay = PerformanceFeedback(
    routeLabel: "Local", isPatient: false, isActive: false, outcomeLabel: "done", dispatchDelayMs: 0)
  check(zeroDelay.waitLabel == "Instant", "zero configured delay remains instant")
  check(zeroDelay.compactSummary == "Local · done", "zero configured delay is not latency")

  var aliasPerf = PerformanceFeedback(routeLabel: "ChatGPT", configuredDelayMs: 650, measuredLatencyMs: 88)
  check(aliasPerf.configuredDelayMs == 650 && aliasPerf.dispatchDelayMs == 650, "configured alias maps to dispatchDelayMs")
  check(aliasPerf.latencyMs == 88 && aliasPerf.measuredLatencyMs == 88, "latency alias maps to measuredLatencyMs")
  aliasPerf.latencyMs = 99
  aliasPerf.configuredDelayMs = 300
  check(aliasPerf.measuredLatencyMs == 99 && aliasPerf.dispatchDelayMs == 300, "aliases update canonical fields")

  let secretPerf = PerformanceFeedback(
    routeLabel: "ChatGPT sk-1234567890abcdef123456", isActive: false,
    outcomeLabel: "failed user@example.com", elapsedMs: 1000)
  check(!secretPerf.compactSummary.contains("sk-1234567890abcdef123456"), "performance summary scrubs route secrets")
  check(!secretPerf.compactSummary.contains("user@example.com"), "performance summary scrubs outcome secrets")
  check(!secretPerf.detailLine.contains("sk-1234567890abcdef123456"), "performance detail scrubs route secrets")
}

// 18. Success/failure conflict handling: terminal outcomes never get masked and failures stay failures.
do {
  for failed in [
    "No browser is available.",
    "ChatGPT authorization was rejected. Reconnect your account.",
    "Queue full (5). Approve or decline above.",
    "The reply was not one valid JSON step.",
  ] {
    check(FailureDiagnostics.isFailureMessage(failed), "failure message detected: \(failed)")
  }
  for notice in [
    "Done. What next?",
    "Cancelled. What next?",
    "Go on, I’m listening…",
    "Saved while task runs: “open Notes”",
    "Opening…",
  ] {
    check(!FailureDiagnostics.isFailureMessage(notice), "non-failure notice not misclassified: \(notice)")
  }

  let failedWins = InteractionPresentation.resolve(
    InteractionInput(
      hasActiveTask: true, isConfirming: true, isActivelyListening: true,
      hasDraft: true, canSteer: true, origin: .remoteProvider("ChatGPT"),
      taskCompleted: true, taskCancelled: true, failedCategory: .providerAuth))
  check(failedWins.mode == .failed(.providerAuth), "failure wins over completion/cancellation/activity")
  check(failedWins.badgeText == "Failed" && failedWins.stopLabel == nil, "failure presentation offers no stop")
  check(failedWins.primaryStatus == FailureCategory.providerAuth.subtitle, "failure keeps honest subtitle")

  let cancelledWins = InteractionPresentation.resolve(
    InteractionInput(
      hasActiveTask: true, isActivelyListening: true, hasDraft: true, taskCompleted: true,
      taskCancelled: true))
  check(cancelledWins.mode == .cancelled, "cancellation wins over completion/activity")
  check(cancelledWins.badgeText == "Cancelled", "cancelled badge stays honest")

  let completedWins = InteractionPresentation.resolve(
    InteractionInput(
      hasActiveTask: true, isActivelyListening: true, hasDraft: true,
      origin: .localCommand, taskCompleted: true))
  check(completedWins.mode == .completed(origin: .localCommand), "completion wins over stale activity flags")
  check(completedWins.badgeText == "Completed", "completion badge stays honest")
}

print("WindwakeStatusTests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
  }
}
