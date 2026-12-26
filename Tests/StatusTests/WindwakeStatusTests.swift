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
  check(live.text == "Listening on this Mac. Speak or type, and say “close” when done.", "genuinely live ready mic shows honest Listening hint")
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

print("WindwakeStatusTests: \(passed) passed, \(failed) failed")
if failed > 0 { exit(1) }
  }
}
