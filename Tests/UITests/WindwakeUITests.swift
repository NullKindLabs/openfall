import Foundation

/// Offline UI contract tests for the v0.0.5 realtime interaction workstream.
/// Compiles with `Sources/Openfall/StatusPresentation.swift` alone on Linux (no AppKit/SwiftUI).
@MainActor @main struct WindwakeUITests {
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

  private static func rootURL() -> URL {
    if CommandLine.arguments.count > 1 {
      return URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    }
    return URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private static func source(_ relativePath: String) -> String {
    let url = rootURL().appendingPathComponent(relativePath)
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }

  private static func stripComments(_ text: String) -> String {
    var result = ""
    var index = text.startIndex
    var inBlock = false
    var inLine = false
    var inString = false
    var escaped = false
    while index < text.endIndex {
      let char = text[index]
      let next = text.index(after: index)
      if inBlock {
        if char == "*", next < text.endIndex, text[next] == "/" {
          inBlock = false
          index = text.index(after: next)
          continue
        }
        if char == "\n" { result.append(char) }
        index = next
        continue
      }
      if inLine {
        if char == "\n" {
          inLine = false
          result.append(char)
        }
        index = next
        continue
      }
      if inString {
        result.append(char)
        if escaped {
          escaped = false
        } else if char == "\\" {
          escaped = true
        } else if char == "\"" {
          inString = false
        }
        index = next
        continue
      }
      if char == "/", next < text.endIndex, text[next] == "/" {
        inLine = true
        index = text.index(after: next)
        continue
      }
      if char == "/", next < text.endIndex, text[next] == "*" {
        inBlock = true
        index = text.index(after: next)
        continue
      }
      if char == "\"" {
        inString = true
      }
      result.append(char)
      index = next
    }
    return result
  }

  private static func hasNoPersistentSayClose(_ relativePath: String) {
    let code = stripComments(source(relativePath)).lowercased()
    for forbidden in [
      "say “close”", "say \"close\"", "say close", "say “stop”", "say \"stop\" to stop",
    ] {
      check(!code.contains(forbidden), "\(relativePath) never shows persistent say-close/stop copy")
    }
  }

  static func main() {
    for suffix in ["Browser", "Browser please", "um", "open", "put it in", ""] {
      check(!VoiceTail.isIndependent(suffix), "Review ambiguous suffix: \(suffix)")
    }
    for command in ["Open Notes", "search for cricket", "Go to Wikipedia", "stop"] {
      check(VoiceTail.isIndependent(command), "Recognize next command: \(command)")
    }
    check(source("Sources/Openfall/QuickBar.swift").contains("var agentSessionSnapshot:"),
      "QuickBar declares the session snapshot hook")
    let owned = [
      "Sources/Openfall/AppModel.swift",
      "Sources/Openfall/QuickBar.swift",
      "Sources/Openfall/StatusPresentation.swift",
      "Sources/Openfall/HomeWindow.swift",
      "Sources/Openfall/Panel.swift",
      "Sources/Openfall/SettingsPages.swift",
    ]
    for path in owned {
      let text = source(path)
      check(!text.isEmpty, "owned source is readable: \(path)")
      hasNoPersistentSayClose(path)
    }

    // QuickBar: contextual interaction, partial display, confirmations, queue/redirect, dismiss vs stop.
    let quickBar = stripComments(source("Sources/Openfall/QuickBar.swift"))
    for token in [
      "func dismiss()",
      "func stopActiveTask",
      "func stopListeningOrDraft",
      "var interaction: InteractionPresentation",
      "dismissLabel",
      "stopLabel",
      "dismissHelp",
      "allowsTypedInput",
      "typedPlaceholder",
      "typedSubmitTitle",
      "PartialTranscriptStrip",
      "PendingBusyInstructionsStrip",
      "updatePartialTranscript",
      "applyPartialDisplay",
      "applyStableClauses",
      "applyPartialOutcome",
      "applyFinalOutcome",
      "safeClauseHandler",
      "steerAgentWithSource",
      "markRedirectApplied",
      "markRedirectFailed",
      "runPendingInstruction",
      "editPendingInstruction",
      "discardPendingInstruction",
      "observeAgentSession",
      "agentSessionSnapshot",
      "cancelInFlightRequests",
      "stopCapture",
      "pendingConsentSummary",
      "VoiceDispatchTiming.startDelayMs",
      "VoiceDispatchTiming.micPauseSeconds",
      "interaction.shortcutHint",
      "mic.onPartialOutcome",
      "mic.onFinalOutcome",
      "mic.onPartialDisplayCleared",
      "mic.onTranscript",
      "mic.configurePauses",
      "applyStableClauses(outcome.stableClauses)",
      "profile: isPatient ? .patient : .balanced",
      "handledSafeClauseIDs",
      "handleFinalTranscript",
      "var isIntentionalVoiceInput: Bool",
      "var acceptsVoiceSafeClauses: Bool",
      "requiresVoiceReview",
      "func earlyDispatchSafeLocalAction",
      "func earlyLocalActionRoute",
      "isCompleteExplicitlySafeClause",
      "remainingTextAfterHandledClauses",
      "strippingLeadingContinuationConnectors",
      "claimSafeClauseExecution",
      "claimEarlyDispatchedClause",
      "earlyDispatchedActionKeys",
      "allowExecution",
      "final.isRetracted",
      "final.isCorrection",
      "final.duplicateSuppressed",
      "final.emittedClauseIDs",
      "final.safety != .safe",
      "self.text.isEmpty || wasSpoken",
      "BusyInstructionRouter.isApprovalPhrase",
      "BusyInstructionRouter.isStopPhrase",
    ] {
      check(quickBar.contains(token), "QuickBar wires \(token)")
    }
    check(!quickBar.contains("Self.working"), "QuickBar no longer uses old static say-stop copy")
    check(!quickBar.contains("say “stop”") && !quickBar.contains("say \"stop\""), "QuickBar has no old say-stop working message")
    check(quickBar.contains("!isVisualConsentPending") && quickBar.contains("!hasQuestion"),
      "QuickBar blocks safe-clause execution during visual consent and questions")
    check(quickBar.contains("isOpen && isListening && wantsVoice && isActivelyListening && !isDismissedWhileActive"),
      "QuickBar requires intentional foreground voice input, never ambient wake-only speech")
    check(quickBar.contains("case .suppress(let notice):") && quickBar.contains("case .replace(let replacement):"),
      "QuickBar final dedup suppresses handled/duplicate/retracted final text and routes only the remainder")
    if let start = quickBar.range(of: "func earlyDispatchSafeLocalAction"),
      let end = quickBar.range(
        of: "func recordSpeechLatency", range: start.upperBound..<quickBar.endIndex)
    {
      let earlyPath = String(quickBar[start.lowerBound..<end.lowerBound])
      check(!earlyPath.contains("mic.forget") && !earlyPath.contains("listenAgain"),
        "early local action preserves in-flight microphone/utterance tracking")
      check(!earlyPath.contains("releaseKeyboard") && !earlyPath.contains("pauseStart"),
        "early local action does not dismiss, undock, or cancel the active start state")
      check(!earlyPath.contains("submit()"),
        "early local action never re-enters submit or drops remaining clauses")
      check(earlyPath.contains("acceptsVoiceSafeClauses") && earlyPath.contains("!isTaskActive")
        && earlyPath.contains("!isConfirming") && earlyPath.contains("!isAsking")
        && earlyPath.contains("!isVisualConsentPending"),
        "early local action rechecks intentional non-busy state at the dispatch boundary")
      check(earlyPath.contains("claimEarlyDispatchedClause(id)")
        && earlyPath.contains("earlyDispatchedActionKeys.contains(key)"),
        "early local action dedups clause IDs and repeated action text")
    } else {
      check(false, "QuickBar keeps the early local-action dispatch path inspectable")
    }
    check(quickBar.contains("isConfirming") && quickBar.contains("isAsking"), "QuickBar distinguishes approval from questions")
    check(quickBar.contains("let resolvedSafety = safety == .safeClause && (isConfirming || isAsking || safeClauseHandler == nil)"),
      "QuickBar blocks safe-clause routing during confirmation/question or without handler")

    // StatusPresentation: no old persistent copy; interaction/timing/router/performance contracts present.
    let status = stripComments(source("Sources/Openfall/StatusPresentation.swift"))
    for token in [
      "enum VoiceDispatchTiming",
      "enum VoiceClauseSafety",
      "struct PartialTranscriptState",
      "struct PendingBusyInstruction",
      "enum BusyInstructionRouter",
      "struct PerformanceFeedback",
      "struct InteractionPresentation",
      "static func resolve(_ input: InteractionInput) -> InteractionPresentation",
      "dismissLabel: \"Dismiss\"",
      "stopLabel: \"Stop task\"",
      "allowsTypedInput: false",
      "Patient mode",
    ] {
      check(status.contains(token), "StatusPresentation defines \(token)")
    }

    // AppModel: only real available APIs are wired; no invented missing calls.
    let appModel = stripComments(source("Sources/Openfall/AppModel.swift"))
    for token in [
      "bar.steerAgent =",
      "bar.steerAgentWithSource =",
      "submitRedirect(", "requireCompleteClause: source == .voice ? true : nil",
      "result = agent.correct(\n        instruction, source: source, requireCompleteClause: requireCompleteClause)",
      "bar.safeClauseHandler =",
      "self.agent.appendClause(",
      "self.bar.acceptsVoiceSafeClauses",
      "case .accepted, .ignoredDuplicate:",
      "case .ignoredInactive:",
      "return self.bar.earlyDispatchSafeLocalAction(text: text, id: id)",
      "!self.bar.isConfirming, !self.bar.isAsking, !self.bar.isVisualConsentPending",
      "bar.cancelInFlightRequests =",
      "EphemeralHTTPTransport",
      "cancelAll()",
      "bar.pendingConsentSummary =",
      "visualSharingDescriptor",
      "bar.agentSessionSnapshot =",
      "self?.bar.observeAgentSession(snapshot)",
      "bar.stopCapture =",
      "capture.emergencyStop(reason: reason)",
      "bar.onPerformance =",
      "func stopActiveTask",
      "func dismissOverlay",
    ] {
      check(appModel.contains(token), "AppModel wires \(token)")
    }
    check(!appModel.contains("// - bar.steerAgent"), "AppModel no longer leaves steering as an unwired TODO")
    check(!appModel.contains("guard let self, self.agent.loop.state.isActive else { return false }"),
      "AppModel safeClauseHandler no longer rejects idle early local actions")
    check(appModel.components(separatedBy: "return self.bar.earlyDispatchSafeLocalAction(text: text, id: id)").count == 3,
      "AppModel handles both idle early dispatch and the ignoredInactive busy-state race")
    check(appModel.contains("guard !self.bar.isConfirming, !self.bar.isAsking, !self.bar.isVisualConsentPending"),
      "AppModel refuses safe-clause execution during approvals, questions, or visual consent")

    // HomeWindow: retains Airflow look and exposes contextual input/strips/dismiss vs stop.
    let home = stripComments(source("Sources/Openfall/HomeWindow.swift"))
    for token in [
      "AirflowBackdrop()",
      "AirflowRibbon(",
      "AirflowProgressLine(",
      "Look.",
      "PartialTranscriptStrip(partial: partial)",
      "PendingBusyInstructionsStrip(bar: bar)",
      "current.allowsTypedInput",
      "current.typedPlaceholder",
      "current.typedSubmitTitle",
      "current.stopLabel",
      "current.dismissLabel",
      "bar.stopActiveTask",
      "bar.dismiss()",
      "bar.close()",
      "bar.hint",
    ] {
      check(home.contains(token), "HomeWindow wires \(token)")
    }
    check(!home.contains("get: { bar.isOpen ? bar.text : \"\" }"), "HomeWindow keeps active task input available")

    // Panel: busy typed input redirects instead of being silently ignored; stop uses controller stop.
    let panel = stripComments(source("Sources/Openfall/Panel.swift"))
    for token in [
      "if agentActive {",
      "agent.correct(request, source: .typed)",
      "voice.onReviewRequired =",
      "status = \"Check what I heard before running.\"",
      "previewActionTitle",
      "return \"Redirect\"",
      "previewActionHelp",
      "agent.stop(\"Stopped by user.\")",
    ] {
      check(panel.contains(token), "Panel wires \(token)")
    }
    check(!panel.contains("guard !busy, !agentActive else { return }"), "Panel no longer silently drops busy submissions")
    check(!panel.contains("agent.loop.stop()"), "Panel stops through AgentController to halt capture too")

    // Settings: patient mode copy preserved and dismiss vs stop explained.
    let settings = stripComments(source("Sources/Openfall/SettingsPages.swift"))
    for token in [
      "Wait longer before starting",
      "$bar.isPatient",
      "Patient mode is on",
      "Partial words are shown only as a draft",
      "Dismiss hides the bar without stopping a task; Stop halts the task.",
    ] {
      check(settings.contains(token), "SettingsPages preserves \(token)")
    }

    // Pure behavior checks covering the same contracts on Linux.
    let ready = SpeechStatusSummary.from(
      readiness: .ready(installedCount: 1, activeModelID: "whisper-small-q5_1", modelDisplayName: "Whisper Small"),
      isRefreshing: false,
      micStatus: .authorized)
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
        speechSummary: ready,
        micStatus: .authorized,
        voiceUnavailableNotice: false,
        messageNeedsAISettings: false))
    check(live.text == "Listening on this Mac. Speak or type.", "live hint has no persistent say-close prompt")

    let working = QuickBarHintResolver.resolve(
      QuickBarHintInput(
        message: "Working…",
        isStarting: false,
        isTranscribing: false,
        isSpeaking: false,
        isActivelyListening: false,
        isStartingAudio: false,
        hasText: false,
        taskKind: .working,
        speechSummary: ready,
        micStatus: .authorized,
        voiceUnavailableNotice: false,
        messageNeedsAISettings: false,
        canSteer: true))
    check(working.text.contains("redirect") && working.text.contains("Stop"), "working hint is contextual and allows redirect")

    let confirming = InteractionPresentation.resolve(
      InteractionInput(hasActiveTask: true, isConfirming: true, origin: .remoteProvider("ChatGPT")))
    check(!confirming.allowsTypedInput, "confirmation never accepts typed approval")
    check(confirming.stopLabel != nil && confirming.dismissLabel == "Dismiss", "confirmation separates Stop and Dismiss")
    let acting = InteractionPresentation.resolve(
      InteractionInput(hasActiveTask: true, canSteer: true, origin: .remoteProvider("ChatGPT"), detail: "Reading controls"))
    check(acting.allowsTypedInput && acting.typedSubmitTitle == "Redirect", "acting keeps typed redirect input")
    check(acting.stopLabel == "Stop task" && acting.dismissLabel == "Dismiss", "acting separates Stop and Dismiss")

    if case .approvalBlocked = BusyInstructionRouter.route(
      "yes", source: .typed, isConfirming: true, canSteer: false, currentQueueCount: 0)
    {
      // Expected.
    } else {
      check(false, "typed approval phrase is blocked during confirmation")
    }
    if case .queued(let item) = BusyInstructionRouter.route(
      "open Notes after this", source: .typed, isConfirming: false, canSteer: false, currentQueueCount: 0)
    {
      check(item.status == .queued, "busy instruction without steering is queued, never dropped")
    } else {
      check(false, "busy instruction must be queued when steering is unavailable")
    }

    print("WindwakeUITests: \(passed) passed, \(failed) failed")
    if failed > 0 { exit(1) }
  }
}
