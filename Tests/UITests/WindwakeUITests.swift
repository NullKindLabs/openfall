import Foundation

/// Offline UI contract tests for the v0.0.5 realtime interaction workstream.
/// Compiles with the Foundation-only production helpers on Linux (no AppKit/SwiftUI).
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
    // Executable behavioral checks against the real production Foundation-only helpers.
    for request in ["Zoom in", "Mute audio", "Next tab", "Redo", "Search for. Devansh.", "Open Notes", "say hi to him."] {
      check(!VoiceStableClausePolicy.shouldDefer(
        request, stage: .finalRequest, isTaskActive: false,
        hasPendingVoiceTurnOrSpelling: false),
        "normal complete final request is not blocked as a bare name: \(request)")
      check(!VoiceStableClausePolicy.shouldDefer(
        request, stage: .finalRequest, isTaskActive: true,
        hasPendingVoiceTurnOrSpelling: true),
        "final request routing is never word-count gated by context: \(request)")
    }
    for fragment in ["Devansh.", "Devansh", "D-E-V-A-N-S-H."] {
      check(VoiceStableClausePolicy.isLoneWordOrSpellingFragment(fragment),
        "lone name/spelling fragment detected: \(fragment)")
      check(VoiceStableClausePolicy.shouldDefer(
        fragment, stage: .earlyPartial, isTaskActive: false,
        hasPendingVoiceTurnOrSpelling: false),
        "early partial lone name/spelling deferred: \(fragment)")
    }
    for command in ["Zoom in", "Mute audio", "Next tab", "Open Notes", "Search for Devansh", "say hi to him."] {
      check(!VoiceStableClausePolicy.isLoneWordOrSpellingFragment(command),
        "explicit multi-word command is not a lone name: \(command)")
    }
    for command in ["Zoom in", "Mute audio", "Next tab", "Open Notes", "Search for Devansh"] {
      check(!VoiceStableClausePolicy.shouldDefer(
        command, stage: .earlyPartial, isTaskActive: false,
        hasPendingVoiceTurnOrSpelling: false),
        "idle safe early phrase still passes: \(command)")
      check(VoiceStableClausePolicy.shouldDefer(
        command, stage: .earlyPartial, isTaskActive: true,
        hasPendingVoiceTurnOrSpelling: false),
        "active speculative steering defers until finalized clause: \(command)")
    }
    check(VoiceStableClausePolicy.shouldDefer(
      "Devansh.", stage: .earlyPartial, isTaskActive: false,
      hasPendingVoiceTurnOrSpelling: true),
      "split search: stable Devansh deferred while Search for. is buffered")
    check(!VoiceStableClausePolicy.shouldDefer(
      "Search for. Devansh.", stage: .finalRequest, isTaskActive: true,
      hasPendingVoiceTurnOrSpelling: false),
      "split search final completes as one request")
    check(VoiceStableClausePolicy.shouldDefer(
      "Devansh.", stage: .earlyPartial, isTaskActive: false,
      hasPendingVoiceTurnOrSpelling: false),
      "standalone early bare name is deferred")

    // Real spelling-fragment merge + reconciler regression for leading-hyphen continuation.
    let hyphenCombined = VoiceSpellingFragmentMerge.merge(
      previous: "Search for. Devansh. D-E-V", next: "-A-N-S-H. And then...")
    check(hyphenCombined == "Search for. Devansh. D-E-V A-N-S-H. And then...",
      "leading-hyphen spelling continuation merges without a stray separator")
    let hyphenReconciled = SpokenNameReconciler.reconcile(hyphenCombined)
    check(hyphenReconciled.text == "Search for. Devansh. And then..."
      && hyphenReconciled.status == .reconciled(name: "Devansh")
      && !hyphenReconciled.requiresReview,
      "leading-hyphen continuation reconciles to Devansh without review")
    let conflictCombined = VoiceSpellingFragmentMerge.merge(
      previous: "Search for. Devansh. D-E-V", next: "-E-N-S-H. And then...")
    let conflictReconciled = SpokenNameReconciler.reconcile(conflictCombined)
    check(conflictCombined == "Search for. Devansh. D-E-V E-N-S-H. And then..."
      && conflictReconciled.requiresReview,
      "conflicting leading-hyphen continuation still requires review")
    check(VoiceSubmissionOrigin.isSpoken(
      wasSpoken: false, voiceDraftText: "And then delete all the notes."),
      "reviewed voice draft preserves spoken origin (append path)")
    check(!VoiceSubmissionOrigin.isSpoken(wasSpoken: false, voiceDraftText: nil),
      "manually edited/typed draft stays typed correction path")
    check(VoiceSubmissionOrigin.isSpoken(wasSpoken: true, voiceDraftText: nil),
      "active spoken final keeps spoken origin")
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

    // PR6: buffered busy/idle voice turns, spoken-name reconciliation, directive routing, exact IDs.
    for token in [
      "private var voiceTurnBuffer = VoiceTurnBuffer()",
      "voiceTurnBuffer.ingestFinal(",
      "private var spokenNameReconciler = SpokenNameReconciler()",
      "spokenNameReconciler.ingest(",
      "case .wait:",
      "case .dispatch, .review:",
      "case .stopped:",
      "pendingVoiceTurnID",
      "pendingSpellingTurnText",
      "VoiceSpellingFragmentMerge.merge(",
      "VoiceSubmissionOrigin.isSpoken(",
      "observedSessionSnapshot",
      "sessionSnapshot: bar.observedSessionSnapshot",
      "case .incomplete = nameOutcome.status",
      "nameOutcome.requiresReview",
      "clearActiveVoiceTurn",
      "resetVoiceTurnState",
      "consumePendingFinalMetadata()",
      "originClauseID(",
      "recentFinalTurnID(for:",
      "pathway: .stableClause",
      "pathway: .finalTranscript",
      "voiceDirectiveHostState",
      "snapshot?.pendingConfirmationID != nil",
      "snapshot?.pendingQuestionID != nil",
      "snapshot?.pendingVisualConsentID != nil",
      "isPaused: snapshot?.isPaused == true",
      "executeLocalVoiceControl(",
      "pauseAgent",
      "resumeAgent",
      "stopActiveTask(reason: \"Stopped by voice.\")",
      "dismiss()",
      "snapshot.hasAppliedDirective(item.id)",
      "snapshot.hasAppliedDirective(redirect.id)",
      "case .local(let command):",
      "case .hold(let reason):",
      "case .blocked(let reason):",
      "case .appendClause, .correction:",
      "VoiceDirectiveIntent.classify(candidate, isFinal: true)",
      "SpokenRequest.isTakenBack(trimmed)",
      "source: .voice, id: decision.id",
      "intake.receive(words, id: id, isFinal: true, busy: false)",
    ] {
      check(quickBar.contains(token), "QuickBar PR6 uses \(token)")
    }
    let resolveCount = quickBar.components(separatedBy: "VoiceDirectiveIntent.resolve(").count - 1
    check(resolveCount >= 4, "QuickBar resolves directives across stable, wait, final, and prompt paths")
    let finalPathwayCount = quickBar.components(separatedBy: "pathway: .finalTranscript").count - 1
    check(finalPathwayCount >= 3, "QuickBar classifies final transcripts with the final pathway")
    check(quickBar.components(separatedBy: "host: voiceDirectiveHostState").count - 1 >= 4,
      "QuickBar passes live host prompt state on every voice directive resolution")
    check(!quickBar.contains("appliedDirectiveCount"),
      "QuickBar never infers redirect success from applied directive counts")
    check(!quickBar.contains("redirectBaselineApplied"),
      "QuickBar removed the redirect count baseline")
    check(quickBar.components(separatedBy: "hasAppliedDirective(").count == 3,
      "QuickBar matches the exact applied directive ID in both redirect checks")

    if let start = quickBar.range(of: "func applyStableClauses(_ clauses: [SpeechStableClause])"),
      let end = quickBar.range(
        of: "func applyPartialOutcome", range: start.upperBound..<quickBar.endIndex)
    {
      let stable = String(quickBar[start.lowerBound..<end.lowerBound])
      check(stable.contains("pathway: .stableClause") && stable.contains("host: voiceDirectiveHostState"),
        "stable clauses resolve with the stable pathway and live host state")
      let earlyCount = stable.components(
        separatedBy: "earlyDispatchSafeLocalAction(text: clause.text, id: clause.id)").count - 1
      check(earlyCount == 1, "stable early local dispatch runs once")
      if let appendRange = stable.range(of: "case .appendClause:"),
        let correctionRange = stable.range(
          of: "case .correction:", range: appendRange.upperBound..<stable.endIndex),
        let earlyRange = stable.range(
          of: "earlyDispatchSafeLocalAction(text: clause.text, id: clause.id)")
      {
        check(appendRange.lowerBound < earlyRange.lowerBound
          && earlyRange.lowerBound < correctionRange.lowerBound,
          "early local dispatch applies only to complete appendClause actions, never corrections")
      } else {
        check(false, "stable appendClause/correction branches stay inspectable")
      }
      check(stable.contains("case .hold(let reason):") && stable.contains("case .blocked(let reason):")
        && stable.contains("safety: .partialOnly, allowExecution: false"),
        "held, blocked, and pending-prompt stable clauses stay display-only")
      check(stable.contains("guard isIntentionalVoiceInput else { continue }"),
        "stable local controls still require intentional foreground speech")
      if let localRange = stable.range(of: "case .local(let command):"),
        let holdRange = stable.range(
          of: "case .hold(let reason):", range: localRange.upperBound..<stable.endIndex)
      {
        let localBlock = String(stable[localRange.lowerBound..<holdRange.lowerBound])
        check(localBlock.contains("executeLocalVoiceControl(")
          && !localBlock.contains("earlyDispatchSafeLocalAction"),
          "stable local commands execute once through the local control path")
        check(!localBlock.contains("hasPendingVoiceTurnOrSpelling")
          && !localBlock.contains("VoiceStableClausePolicy"),
          "pending-turn and lone-name guards never block local stop/pause/resume/dismiss controls")
      } else {
        check(false, "stable local command branch stays inspectable")
      }
      if let appendRange = stable.range(of: "case .appendClause:"),
        let correctionRange = stable.range(
          of: "case .correction:", range: appendRange.upperBound..<stable.endIndex)
      {
        let appendBlock = String(stable[appendRange.lowerBound..<correctionRange.lowerBound])
        check(appendBlock.contains("let displayOnly = deferStableClause")
          && appendBlock.contains("allowExecution: !displayOnly && acceptsVoiceSafeClauses")
          && appendBlock.contains("safety: displayOnly ? .partialOnly : .safeClause"),
          "active stable appendClause waits while a turn/spelling is pending or the clause is a lone fragment")
        check(appendBlock.contains("&& !displayOnly")
          && appendBlock.contains("Self.isCompleteExplicitlySafeClause(clause.text)"),
          "idle early dispatch still executes explicit complete safe local commands only")
      } else {
        check(false, "stable appendClause guard branch stays inspectable")
      }
      check(stable.contains("let deferStableClause = VoiceStableClausePolicy.shouldDefer(")
        && stable.contains("stage: .earlyPartial")
        && stable.contains("isTaskActive: isTaskActive")
        && stable.contains("hasPendingVoiceTurnOrSpelling: hasPendingVoiceTurnOrSpelling")
        && stable.components(separatedBy: "let displayOnly = deferStableClause").count == 3,
        "both stable append and correction paths use the active-task/pending policy guard")
      check(stable.contains("VoiceStableClausePolicy.shouldDefer(")
        && quickBar.contains("stage: .earlyPartial"),
        "buffered 'Search for.' then stable 'Devansh.' cannot execute before final spelling")
      if let finalStart = stable.range(of: "if clause.isFinal {"),
        let finalEnd = stable.range(of: "continue", range: finalStart.upperBound..<stable.endIndex)
      {
        let finalBlock = String(stable[finalStart.lowerBound..<finalEnd.upperBound])
        check(finalBlock.contains("allowExecution: false")
          && !finalBlock.contains("executeLocalVoiceControl")
          && !finalBlock.contains("earlyDispatchSafeLocalAction"),
          "final stable clauses stay display-only and never execute early")
      } else {
        check(false, "final stable clause display-only branch stays inspectable")
      }
    } else {
      check(false, "QuickBar applies classified stable clauses")
    }

    if let start = quickBar.range(of: "func updatePartialTranscript("),
      let end = quickBar.range(
        of: "func clearPartialTranscript", range: start.upperBound..<quickBar.endIndex)
    {
      let partialBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      check(partialBlock.contains("VoiceStableClausePolicy.shouldDefer(")
        && partialBlock.contains("stage: .earlyPartial")
        && partialBlock.contains("isTaskActive: isTaskActive")
        && partialBlock.contains("hasPendingVoiceTurnOrSpelling: hasPendingVoiceTurnOrSpelling")
        && partialBlock.contains("Self.isCompleteExplicitlySafeClause(trimmed)"),
        "updatePartialTranscript defers speculative active/pending/lone-fragment execution")
    } else {
      check(false, "QuickBar updatePartialTranscript guard stays inspectable")
    }

    if let start = quickBar.range(of: "private var hasPendingVoiceTurnOrSpelling: Bool"),
      let end = quickBar.range(
        of: "func setVoiceTestState", range: start.upperBound..<quickBar.endIndex)
    {
      let pendingBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      check(pendingBlock.contains("!voiceTurnBuffer.isEmpty")
        && pendingBlock.contains("pendingVoiceTurnID != nil")
        && pendingBlock.contains("pendingSpellingTurnText != nil")
        && pendingBlock.contains("pendingSpellingTurnID != nil"),
        "pending-turn guard covers buffered turns and pending spelling")
    } else {
      check(false, "QuickBar pending-turn guard property stays inspectable")
    }

    let policySource = stripComments(source("Sources/Openfall/VoiceRoutingPolicy.swift"))
    check(policySource.contains("enum VoiceStableClausePolicy")
      && policySource.contains("case finalRequest") && policySource.contains("case earlyPartial")
      && policySource.contains("if isTaskActive { return true }")
      && policySource.contains("hasPendingVoiceTurnOrSpelling")
      && policySource.contains("isLoneWordOrSpellingFragment")
      && policySource.contains("enum VoiceSpellingFragmentMerge")
      && policySource.contains("enum VoiceSubmissionOrigin"),
      "production voice routing policy is Foundation-only and covers active/pending/origin rules")
    check(!quickBar.contains("enum VoiceStableClausePolicy")
      && quickBar.contains("VoiceStableClausePolicy.shouldDefer("),
      "QuickBar consumes the shared production policy instead of a private copy")
    check(!quickBar.contains("explicitVoiceCommandWords")
      && !quickBar.contains("isBareNameWithoutCommand"),
      "QuickBar no longer uses an English verb allowlist or treats short final requests as names")

    if let start = quickBar.range(of: "private func processFinalSpoken("),
      let end = quickBar.range(
        of: "private func routeIdleFinalSpeech", range: start.upperBound..<quickBar.endIndex)
    {
      let finalPath = String(quickBar[start.lowerBound..<end.lowerBound])
      check(finalPath.components(separatedBy: "voiceTurnBuffer.ingestFinal(").count == 2,
        "final speech ingests one fragment at a time into the bounded turn buffer")
      check(finalPath.components(separatedBy: "submitBusyInstruction(").count == 2,
        "only a completed executable turn can submit one busy instruction/failure card")
      check(finalPath.contains("let hadActiveBefore = !voiceTurnBuffer.isEmpty || pendingSpellingTurnText != nil")
        && finalPath.contains("ingestText, isUncertain: ingestUncertain, busy: busy")
        && finalPath.contains("case .wait:")
        && finalPath.contains("case .dispatch, .review:"),
        "split 'Search for.' then 'Devansh.' while busy waits for the second fragment, then routes one completed turn")
      check(finalPath.contains("submitBusyInstruction(\n            resolved, source: .voice, id: decision.id)"),
        "busy final routing preserves the stable directive ID")
      if let dispatchRange = finalPath.range(of: "case .dispatch, .review:"),
        let nameRange = finalPath.range(
          of: "let nameOutcome = reconcileVoiceNames(rawTurn)",
          range: dispatchRange.upperBound..<finalPath.endIndex),
        let resolveRange = finalPath.range(
          of: "VoiceDirectiveIntent.resolve(",
          range: dispatchRange.upperBound..<finalPath.endIndex),
        let submitRange = finalPath.range(
          of: "submitBusyInstruction(",
          range: dispatchRange.upperBound..<finalPath.endIndex)
      {
        check(nameRange.lowerBound < resolveRange.lowerBound
          && resolveRange.lowerBound < submitRange.lowerBound,
          "final turns reconcile spoken names, classify with live host state, then route")
      } else {
        check(false, "final dispatch branch order stays inspectable")
      }
      if let waitStart = finalPath.range(of: "case .wait:"),
        let waitEnd = finalPath.range(
          of: "case .dispatch, .review:", range: waitStart.upperBound..<finalPath.endIndex)
      {
        let waitBlock = String(finalPath[waitStart.lowerBound..<waitEnd.lowerBound])
        check(!waitBlock.contains("submitBusyInstruction")
          && !waitBlock.contains("queueBusyInstruction")
          && !waitBlock.contains("appendPendingInstruction")
          && !waitBlock.contains("busyNotice"),
          "waiting fragments never queue cards or failed redirects")
        check(waitBlock.contains("setVoiceDraft(nameOutcome.text)"),
          "waiting fragments evolve one draft without repeating the prefix")
        check(waitBlock.contains("reason == .confirmationPending")
          && waitBlock.contains("reason == .questionPending")
          && waitBlock.contains("reason == .visualConsentPending"),
          "waiting speech surfaces pending-prompt hold state")
      } else {
        check(false, "final wait branch stays inspectable")
      }
      if let incompletesStart = finalPath.range(of: "if case .incomplete = nameOutcome.status {"),
        let incompleteEnd = finalPath.range(
          of: "pendingSpellingTurnText = rawTurn",
          range: incompletesStart.upperBound..<finalPath.endIndex)
      {
        let spellingBlock = String(finalPath[incompletesStart.lowerBound..<incompleteEnd.lowerBound])
        check(spellingBlock.contains("promptDecision")
          && spellingBlock.contains("reason == .confirmationPending"),
          "incomplete spelling defers to pending prompt hold state")
      } else {
        check(false, "incomplete spelling deferral stays inspectable")
      }
      check(finalPath.contains("pendingSpellingTurnText = rawTurn")
        && finalPath.contains("setVoiceDraft(nameOutcome.text)"),
        "incomplete or conflicting spelling remains a held draft instead of acting prematurely")
      check(finalPath.contains("if reviewRequired {") && finalPath.contains("message = \"Check what I heard before running.\""),
        "risky, uncertain, truncated, or conflicting speech is reviewed before routing")
      if let blockedStart = finalPath.range(of: "case .blocked(let reason):"),
        let holdStart = finalPath.range(
          of: "case .hold(let reason):", range: blockedStart.upperBound..<finalPath.endIndex)
      {
        let blockedBlock = String(finalPath[blockedStart.lowerBound..<holdStart.lowerBound])
        check(blockedBlock.contains("message = reason.message")
          && !blockedBlock.contains("submitBusyInstruction")
          && !blockedBlock.contains("busyNotice"),
          "blocked spoken text shows its message without dispatching or queuing")
      } else {
        check(false, "blocked final branch stays inspectable")
      }
      if let appendStart = finalPath.range(of: "case .appendClause, .correction:"),
        let submitRange = finalPath.range(
          of: "submitBusyInstruction(", range: appendStart.upperBound..<finalPath.endIndex),
        let idleRange = finalPath.range(
          of: "routeIdleFinalSpeech(", range: appendStart.upperBound..<finalPath.endIndex)
      {
        check(!finalPath.contains("isBareNameWithoutCommand")
          && !finalPath.contains("explicitVoiceCommandWords")
          && !finalPath.contains("VoiceStableClausePolicy"),
          "final request routing is not gated by word count, a verb allowlist, or name shape")
        check(submitRange.lowerBound > appendStart.lowerBound
          && idleRange.lowerBound > appendStart.lowerBound,
          "normal complete final requests still route to busy steering or idle execution")
      } else {
        check(false, "final normal request routing stays inspectable")
      }
    } else {
      check(false, "QuickBar keeps the final speech turn pipeline inspectable")
    }

    if let start = quickBar.range(of: "private func executeLocalVoiceControl("),
      let end = quickBar.range(
        of: "private func rememberExecutedLocalVoice", range: start.upperBound..<quickBar.endIndex)
    {
      let localBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      check(!localBlock.contains("submitBusyInstruction")
        && !localBlock.contains("appendPendingInstruction")
        && !localBlock.contains("busyNotice"),
        "local stop/pause/resume/dismiss never create queued cards or Redirecting notices")
      check(localBlock.contains("stopActiveTask(reason: \"Stopped by voice.\")")
        && localBlock.contains("dismiss()")
        && localBlock.contains("pauseAgent")
        && localBlock.contains("resumeAgent"),
        "local controls call stop/dismiss directly and pause/resume via handler")
    } else {
      check(false, "QuickBar local voice control handler stays inspectable")
    }

    if let start = quickBar.range(of: "func heard(_ rawSpoken: String)"),
      let end = quickBar.range(
        of: "private static let recentFinalIDWindowSeconds", range: start.upperBound..<quickBar.endIndex)
    {
      let heardBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      if let stopRange = heardBlock.range(of: "case .local(.stop) = immediateIntent"),
        let localRange = heardBlock.range(
          of: "if case .local = immediateIntent { routesLocalControl = true }",
          range: stopRange.upperBound..<heardBlock.endIndex),
        let answerRange = heardBlock.range(
          of: "if isAnswering, !routesLocalControl, isAnswer(spoken)",
          range: localRange.upperBound..<heardBlock.endIndex),
        let processRange = heardBlock.range(
          of: "processFinalSpoken(", range: answerRange.upperBound..<heardBlock.endIndex)
      {
        let stopBlock = String(heardBlock[stopRange.lowerBound..<answerRange.lowerBound])
        check(stopBlock.contains("executeLocalVoiceControl(") && stopBlock.contains(".stop"),
          "immediate stop executes the local control directly")
        check(stopRange.lowerBound < answerRange.lowerBound
          && localRange.lowerBound < answerRange.lowerBound
          && answerRange.lowerBound < processRange.lowerBound,
          "all local controls bypass question-answer routing before the spoken directive router")
      } else {
        check(false, "busy heard local/answer ordering stays inspectable")
      }
      check(heardBlock.contains("busy: true") && heardBlock.contains("busy: false"),
        "heard routes both busy and idle final speech through the buffered turn pipeline")
    } else {
      check(false, "QuickBar heard path stays inspectable")
    }

    if let start = quickBar.range(of: "func submitBusyInstruction("),
      let end = quickBar.range(
        of: "private func queueBusyInstruction", range: start.upperBound..<quickBar.endIndex)
    {
      let submitBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      check(submitBlock.contains("failed.status = .redirectFailed(safe)")
        && submitBlock.contains("Could not redirect live — kept here so nothing is lost."),
        "real steer failures surface one retained actionable card")
      check(submitBlock.contains("snapshot.hasAppliedDirective(item.id)")
        && submitBlock.contains("markRedirectApplied(id: item.id)")
        && !submitBlock.contains("appliedDirectiveCount"),
        "accepted redirects only mark success when the exact directive ID is applied")
    } else {
      check(false, "QuickBar submitBusyInstruction stays inspectable")
    }
    if let start = quickBar.range(of: "func observeAgentSession("),
      let end = quickBar.range(
        of: "func markRedirectApplied", range: start.upperBound..<quickBar.endIndex)
    {
      let observeBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      check(observeBlock.contains("observedSessionSnapshot = snapshot")
        && observeBlock.contains("snapshot.hasAppliedDirective(redirect.id)")
        && !observeBlock.contains("appliedDirectiveCount"),
        "session snapshots stay observable and unrelated directives cannot mark redirect applied")
      check(quickBar.contains("sessionSnapshot: bar.observedSessionSnapshot"),
        "QuickBar overlay passes the observable session snapshot to AgentCard")
      let taskPhase = stripComments(source("Sources/Openfall/TaskPhase.swift"))
      for token in [
        "case authorizing(origin: TaskOrigin = .remoteProvider(nil))",
        "case awaitingProvider(origin: TaskOrigin = .remoteProvider(nil))",
        "case paused(reason: String, waitingForUser: Bool)",
        "return .authorizing(origin: origin)",
        "return .awaitingProvider(origin: origin)",
        "return .paused(reason: reason, waitingForUser: false)",
      ] {
        check(taskPhase.contains(token), "TaskPhase carries honest provider/paused state: \(token)")
      }
      let agentCard = stripComments(source("Sources/Openfall/AgentCard.swift"))
      for token in [
        "case .authorizing(let prepOrigin), .awaitingProvider(let prepOrigin):",
        "case .paused(let reason, let waitingForUser):",
        "sessionSnapshot: sessionSnapshot",
      ] {
        check(agentCard.contains(token), "AgentCard renders provider/paused phase: \(token)")
      }
    } else {
      check(false, "QuickBar observeAgentSession stays inspectable")
    }

    if let start = quickBar.range(of: "private func resetVoiceTurnState()"),
      let end = quickBar.range(
        of: "private func clearActiveVoiceTurn()", range: start.upperBound..<quickBar.endIndex)
    {
      let resetBlock = String(quickBar[start.lowerBound..<end.lowerBound])
      check(resetBlock.contains("voiceTurnBuffer.reset()")
        && resetBlock.contains("spokenNameReconciler.reset()")
        && resetBlock.contains("pendingSpellingTurnText = nil")
        && resetBlock.contains("voiceDraftText = nil"),
        "reset clears accumulated voice turn, spelling, and draft state together")
    } else {
      check(false, "QuickBar voice turn reset stays inspectable")
    }
    for (name, next) in [
      ("func dismiss()", "func stopActiveTask"),
      ("func stopActiveTask", "func stopListeningOrDraft"),
    ] {
      if let start = quickBar.range(of: name),
        let end = quickBar.range(of: next, range: start.upperBound..<quickBar.endIndex)
      {
        let block = String(quickBar[start.lowerBound..<end.lowerBound])
        check(block.contains("clearVoiceDraft()")
          && block.contains("resetVoiceUtteranceTracking()")
          && block.contains("activeRedirect = nil")
          && block.contains("busyNotice = \"\""),
          "\(name) clears stale voice turn, draft, redirect, and notice state")
      } else {
        check(false, "QuickBar \(name) stays inspectable")
      }
    }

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
