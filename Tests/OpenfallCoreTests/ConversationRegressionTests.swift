import Foundation
import OpenfallCore

/// A scripted model reply with a deterministic delay so tests can place spoken directives while
/// inference is genuinely in flight.
actor ConversationScriptedBrain: AgentBrain {
  private struct Reply: Sendable {
    let text: String
    let tokens: Int
  }

  private let replies: [Reply]
  private let delay: Duration
  private var next = 0
  private(set) var prompts: [String] = []
  private(set) var callCount = 0
  private(set) var completed = 0
  private(set) var cancelled = 0

  init(replies: [String], delay: Duration = .milliseconds(90), tokens: Int = 7) {
    self.replies = replies.map { Reply(text: $0, tokens: tokens) }
    self.delay = delay
  }

  func reply(system: String, user: String) async throws -> (String, tokens: Int) {
    prompts.append(user)
    callCount += 1
    let index = next
    next += 1
    // A detached sleep keeps this simulated provider slow even when the agent cancels its plan
    // task, so tests prove stale late replies are discarded by the production loop.
    let duration = delay
    await Task.detached { try? await Task.sleep(for: duration) }.value
    if Task.isCancelled { cancelled += 1 }
    guard index < replies.count else {
      throw Problem("Scripted conversation brain ran out of replies.")
    }
    completed += 1
    return (replies[index].text, replies[index].tokens)
  }
}

/// Minimal local desktop used by the conversation regression tests. No app, window, or network is
/// touched; only `performed` records what the production agent loop tried to act on.
@MainActor final class ConversationTestWorld: AgentWorld {
  var app: String
  var performed: [AgentStep] = []

  init(app: String = "Desktop") {
    self.app = app
  }

  func resolveApp(_ name: String) -> String? {
    switch name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
    case "notes": return "Notes"
    case "mail": return "Mail"
    case "brave", "brave browser": return "Brave Browser"
    default: return nil
    }
  }

  func observe() async throws -> ScreenState {
    if app == "Mail" {
      return ScreenState(
        app: "Mail", window: "Inbox",
        lines: [
          .control(ScreenControl(id: 1, kind: .button, label: "Send")),
          .text("Draft is ready"),
        ])
    }
    return ScreenState(
      app: app, window: "\(app) Window",
      lines: [.text("\(app) is ready")])
  }

  func perform(_ step: AgentStep, on screen: ScreenState) async throws {
    performed.append(step)
    if case .open(let name) = step {
      app = name
    }
  }
}

/// End-to-end offline conversation regressions. Each test drives the real production components
/// together with deterministic spoken fragments, pauses, timestamps, and delayed model replies:
/// `SpeechIncrementalTracker`, `VoiceTurnBuffer`, `SpokenNameReconciler`, `VoiceDirectiveIntent`,
/// and `AgentLoop`.
@MainActor
struct ConversationRegressionTests {
  private func waitUntil(
    _ what: String,
    timeout: Duration = .seconds(4),
    _ condition: @escaping @MainActor () async -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while !(await condition()) {
      if clock.now >= deadline {
        throw Problem("Timed out waiting for \(what).")
      }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  /// The exact four spoken fragments from the reported realtime conversation. Nothing is
  /// dispatched before the final fragment, spelling is reconciled before reaching the agent, the
  /// delayed in-flight plan cannot act on stale input, and duplicate partial/final/directive
  /// deliveries never cause a second append or action.
  func fragmentedConversationWaitsForSpellingAndAppendsOnce() async throws {
    let fragments = [
      "And then over there you need to.",
      "Search for.",
      "Devansh. D-E-V-A-N-S-H. And then...",
      "say hi to him.",
    ]
    let completedTurn =
      "And then over there you need to. Search for. Devansh. D-E-V-A-N-S-H. And then... say hi to him."
    let reconciledTurn =
      "And then over there you need to. Search for. Devansh. And then... say hi to him."

    var tracker = SpeechIncrementalTracker()
    var buffer = VoiceTurnBuffer()
    var reconciler = SpokenNameReconciler()

    let world = ConversationTestWorld()
    let brain = ConversationScriptedBrain(
      replies: [
        #"{"do":"answer","text":"Old plan ignored."}"#,
        #"{"do":"answer","text":"Done with Devansh."}"#,
      ],
      delay: .milliseconds(140),
      tokens: 7
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Help with the notes", granted: [], brain: brain)
    try await waitUntil("initial delayed plan started") { await brain.callCount == 1 }
    expect(loop.state == .thinking)

    var timestamp = 1.0
    let stableDirectiveID = UUID()
    for (index, fragment) in fragments.enumerated() {
      let utteranceID = UUID()

      // Duplicate and stale partial revisions do not create extra clauses.
      let partial1 = tracker.ingestPartial(
        fragment, utteranceID: utteranceID, revision: 1,
        trailingSilenceSeconds: 0.1, timestampSeconds: timestamp)
      expect(!partial1.ignoredStale)
      let stalePartial = tracker.ingestPartial(
        fragment, utteranceID: utteranceID, revision: 1,
        trailingSilenceSeconds: 0.1, timestampSeconds: timestamp + 0.05)
      expect(stalePartial.ignoredStale && stalePartial.stableClauses.isEmpty)
      let partial2 = tracker.ingestPartial(
        fragment, utteranceID: utteranceID, revision: 2,
        trailingSilenceSeconds: 0.1, timestampSeconds: timestamp + 0.1)
      expect(!partial2.ignoredStale)

      let final = tracker.ingestFinal(
        fragment, utteranceID: utteranceID, timestampSeconds: timestamp + 0.2)
      guard let finalUpdate = final.final else {
        expect(false)
        return
      }
      expect(finalUpdate.text == fragment)
      expect(!finalUpdate.duplicateSuppressed)
      expect(finalUpdate.safety != .nothing)

      // Duplicate final delivery for the just-finished utterance is suppressed by the tracker.
      let duplicateFinal = tracker.ingestFinal(
        fragment, utteranceID: utteranceID, timestampSeconds: timestamp + 0.25)
      guard let duplicateUpdate = duplicateFinal.final else {
        expect(false)
        return
      }
      expect(duplicateUpdate.duplicateSuppressed)
      expect(duplicateFinal.stableClauses.isEmpty)

      let outcome = buffer.ingestFinal(
        finalUpdate.text, timestampSeconds: timestamp + 0.3)
      let duplicateOutcome = buffer.ingestFinal(
        finalUpdate.text, timestampSeconds: timestamp + 0.35)
      expect(duplicateOutcome.duplicateSuppressed)

      let reconciled = reconciler.ingest(fragment)

      if index < 3 {
        expect(outcome.action == .wait && !outcome.isSafeToDispatch)
        expect(duplicateOutcome.action == .wait)
        expect(duplicateOutcome.fragmentCount == outcome.fragmentCount)
        expect(buffer.text == outcome.text)
        expect(buffer.fragmentCount == index + 1)
        expect(buffer.timeout(after: 86_400).action == .wait)
        expect(buffer.text == outcome.text)

        if index < 2 {
          expect(reconciled.status == .none)
          expect(reconciled.text == outcome.text)
        } else {
          expect(
            reconciled.text
              == "And then over there you need to. Search for. Devansh. And then...")
          expect(reconciled.status == .reconciled(name: "Devansh"))
        }
        expect(!reconciled.requiresReview)

        // Speech alone never steers the agent before the final complete safe fragment arrives.
        expect(loop.revision == 0)
        expect(loop.sessionSnapshot.appliedDirectiveCount == 0)
        expect(loop.sessionSnapshot.queuedDirectiveCount == 0)
        expect(loop.pendingDirectives.isEmpty)
        expect(world.performed.isEmpty)
        expect(loop.state == .thinking)
      } else {
        expect(outcome.action == .dispatch && outcome.isSafeToDispatch)
        expect(outcome.text == completedTurn)
        expect(outcome.fragmentCount == 4)
        expect(buffer.isEmpty && buffer.snapshot == nil)
        expect(duplicateOutcome.action == .none && duplicateOutcome.duplicateSuppressed)
        expect(duplicateOutcome.turn == nil)

        expect(reconciled.text == reconciledTurn)
        expect(reconciled.status == .reconciled(name: "Devansh"))
        expect(!reconciled.requiresReview)

        let decision = VoiceDirectiveIntent.resolve(
          reconciled.text, id: stableDirectiveID, source: .voice,
          pathway: .finalTranscript, host: .active)
        expect(decision.id == stableDirectiveID)
        expect(decision.intent == .appendClause)
        expect(decision.text == reconciledTurn)
        expect(decision.directiveText == reconciledTurn)

        // The first delayed model call is still in flight when the finalized turn arrives.
        expect(await brain.callCount == 1)
        guard let directiveText = decision.directiveText else {
          expect(false)
          return
        }
        let accepted = loop.appendClause(
          directiveText, id: decision.id, source: .voice, requireCompleteClause: true)
        guard case .accepted(let acceptedID, let revision, let interrupted) = accepted else {
          expect(false)
          return
        }
        expect(acceptedID == stableDirectiveID && revision == 1 && !interrupted)
        expect(loop.revision == 1)
        expect(loop.sessionSnapshot.queuedDirectiveCount == 1)

        // A duplicate final delivery with the same stable utterance ID is ignored.
        let duplicateDirective = loop.appendClause(
          directiveText, id: decision.id, source: .voice, requireCompleteClause: true)
        expect(duplicateDirective == .ignoredDuplicate(id: stableDirectiveID))
        expect(loop.revision == 1)

        try await waitUntil("appended conversation turn finished") {
          loop.state == .finished("Done with Devansh.")
        }

        // The stale plan reply never overrode the appended request or acted on the Mac.
        expect(world.performed.isEmpty)
        expect(loop.log.isEmpty)
        expect(loop.tokens == 7)
        expect(loop.sessionSnapshot.appliedDirectiveCount == 1)
        expect(loop.sessionSnapshot.appliedDirectiveIDs == [stableDirectiveID])
        expect(loop.sessionSnapshot.queuedDirectiveCount == 0)
        expect(loop.sessionSnapshot.discardedPlanCount == 1)
        expect(await brain.cancelled == 0)
        expect(await brain.completed == 2)
        expect(await brain.callCount == 2)

        let prompts = await brain.prompts
        expect(prompts.count == 2)
        expect(prompts[0].contains("GOAL: Help with the notes"))
        expect(!prompts[0].contains("Devansh"))
        expect(prompts[1].contains("[r1 ADDED via voice] \(reconciledTurn)"))
        expect(prompts[1].contains("say hi to him."))
        expect(!prompts[1].contains("D-E-V-A-N-S-H"))
        expect(!prompts[1].contains("Old plan ignored."))
      }

      timestamp += 2.0
    }
  }

  /// Repeated partial hypotheses stabilize a safe clause once, duplicate finals stay suppressed,
  /// and replaying the same stable clause ID into the agent cannot run a second time.
  func duplicatePartialsAndFinalsEmitStableClauseOnceAndNeverRepeatAction() async throws {
    let fragment = "say hi to him."
    let utteranceID = UUID()
    var tracker = SpeechIncrementalTracker()

    let partial1 = tracker.ingestPartial(
      fragment, utteranceID: utteranceID, revision: 1,
      trailingSilenceSeconds: 0.4, timestampSeconds: 30)
    expect(partial1.stableClauses.isEmpty)
    let partial2 = tracker.ingestPartial(
      fragment, utteranceID: utteranceID, revision: 2,
      trailingSilenceSeconds: 0.4, timestampSeconds: 30.1)
    guard let stableClause = partial2.stableClauses.first else {
      expect(false)
      return
    }
    expect(partial2.stableClauses.count == 1)
    expect(stableClause.text == fragment)
    expect(stableClause.safety == .safe)
    expect(stableClause.isSafeToAct)
    expect(!stableClause.isFinal && !stableClause.isCorrection && !stableClause.isRetracted)

    let repeatedPartial = tracker.ingestPartial(
      fragment, utteranceID: utteranceID, revision: 3,
      trailingSilenceSeconds: 0.4, timestampSeconds: 30.2)
    expect(!repeatedPartial.ignoredStale)
    expect(repeatedPartial.stableClauses.isEmpty)

    let final = tracker.ingestFinal(
      fragment, utteranceID: utteranceID, timestampSeconds: 30.3)
    guard let finalUpdate = final.final else {
      expect(false)
      return
    }
    expect(finalUpdate.duplicateSuppressed)
    expect(final.stableClauses.isEmpty)
    expect(finalUpdate.emittedClauseIDs == [stableClause.id])

    let duplicateFinal = tracker.ingestFinal(
      fragment, utteranceID: UUID(), timestampSeconds: 30.4)
    expect(duplicateFinal.final?.duplicateSuppressed == true)
    expect(duplicateFinal.stableClauses.isEmpty)

    // The final-fragment buffer also drops a replay without dispatching a second turn.
    var buffer = VoiceTurnBuffer()
    let firstBuffer = buffer.ingestFinal("say hi to him.", timestampSeconds: 30.5)
    expect(firstBuffer.action == .dispatch && firstBuffer.isSafeToDispatch)
    let repeatedBuffer = buffer.ingestFinal("say hi to him.", timestampSeconds: 30.6)
    expect(repeatedBuffer.action == .none && repeatedBuffer.duplicateSuppressed)
    expect(repeatedBuffer.turn == nil)

    let directive = VoiceDirectiveIntent.resolve(
      stableClause.text, id: stableClause.id, source: .voice,
      pathway: .stableClause, host: .active)
    expect(directive.id == stableClause.id)
    expect(directive.intent == .appendClause)
    expect(directive.directiveText == fragment)

    let world = ConversationTestWorld()
    let brain = ConversationScriptedBrain(
      replies: [
        #"{"do":"answer","text":"Old plan ignored."}"#,
        #"{"do":"open","app":"Notes"}"#,
        #"{"do":"answer","text":"Opened Notes."}"#,
      ],
      delay: .milliseconds(90),
      tokens: 5
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Open Notes", granted: ["Notes"], brain: brain)
    try await waitUntil("initial plan started") { await brain.callCount == 1 }

    guard let directiveText = directive.directiveText else {
      expect(false)
      return
    }
    let accepted = loop.appendClause(
      directiveText, id: directive.id, source: .voice, requireCompleteClause: true)
    guard case .accepted(let acceptedID, let revision, _) = accepted else {
      expect(false)
      return
    }
    expect(acceptedID == stableClause.id && revision == 1)

    let duplicateClause = loop.appendClause(
      directiveText, id: stableClause.id, source: .voice, requireCompleteClause: true)
    expect(duplicateClause == .ignoredDuplicate(id: stableClause.id))

    // Reclassifying the same stable ID via the final pathway remains the same one directive.
    let finalPathway = VoiceDirectiveIntent.resolve(
      fragment, id: stableClause.id, source: .voice,
      pathway: .finalTranscript, host: .active)
    expect(finalPathway.id == stableClause.id && finalPathway.intent == .appendClause)
    guard let finalText = finalPathway.directiveText else {
      expect(false)
      return
    }
    let duplicateFinalPathway = loop.appendClause(
      finalText, id: finalPathway.id, source: .voice, requireCompleteClause: true)
    expect(duplicateFinalPathway == .ignoredDuplicate(id: stableClause.id))
    expect(loop.revision == 1)
    expect(loop.pendingDirectives.count == 1)
    expect(loop.directives.isEmpty)

    try await waitUntil("Notes opened once") {
      loop.state == .finished("Opened Notes.")
    }
    expect(world.performed == [.open("Notes")])
    expect(world.performed.count == 1)
    expect(loop.tokens == 10)
    expect(loop.directives.count == 1)
    expect(loop.directives.first?.id == stableClause.id)
    expect(loop.sessionSnapshot.appliedDirectiveCount == 1)
    expect(await brain.callCount == 3)

    let prompts = await brain.prompts
    expect(prompts.count == 3)
    expect(prompts[0].contains("GOAL: Open Notes"))
    expect(prompts[1].contains("[r1 ADDED via voice] \(fragment)"))
    expect(prompts[2].contains("[r1 ADDED via voice] \(fragment)"))
    let marker = "[r1 ADDED via voice] \(fragment)"
    expect(prompts[1].components(separatedBy: marker).count - 1 == 1)
    expect(prompts[2].components(separatedBy: marker).count - 1 == 1)
  }

  /// An explicit spoken correction cancels a delayed model call, replans once, and the stale late
  /// reply can never open an app. Additive phrasing on the same conversation remains an append.
  func spokenCorrectionInterruptsDelayedModelWithoutLateAction() async throws {
    let world = ConversationTestWorld()
    let brain = ConversationScriptedBrain(
      replies: [
        #"{"do":"open","app":"Notes"}"#,
        #"{"do":"answer","text":"Corrected plan finished."}"#,
      ],
      delay: .milliseconds(130),
      tokens: 11
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Search for Devansh", granted: ["Notes"], brain: brain)
    try await waitUntil("delayed plan started") { await brain.callCount == 1 }

    let correctionID = UUID()
    let decision = VoiceDirectiveIntent.resolve(
      "actually search for Rahul instead", id: correctionID, source: .voice,
      pathway: .finalTranscript, host: .active)
    expect(decision.id == correctionID)
    expect(decision.intent == .correction)
    expect(decision.directiveText == "actually search for Rahul instead")
    guard let directiveText = decision.directiveText else {
      expect(false)
      return
    }
    let accepted = loop.correct(
      directiveText, id: decision.id, source: .voice, requireCompleteClause: true)
    guard case .accepted(let acceptedID, let revision, let interrupted) = accepted else {
      expect(false)
      return
    }
    expect(acceptedID == correctionID && revision == 1 && interrupted)

    let duplicate = loop.correct(
      directiveText, id: decision.id, source: .voice, requireCompleteClause: true)
    expect(duplicate == .ignoredDuplicate(id: correctionID))
    expect(loop.revision == 1)

    try await waitUntil("corrected plan finished") {
      loop.state == .finished("Corrected plan finished.")
    }
    try await waitUntil("late stale reply delivered") { await brain.completed == 2 }
    try await Task.sleep(for: .milliseconds(30))

    expect(loop.state == .finished("Corrected plan finished."))
    expect(world.performed.isEmpty)
    expect(loop.tokens == 11)
    expect(loop.revision == 1)
    expect(loop.directives.count == 1)
    expect(loop.directives.first?.kind == .correction)
    expect(loop.directives.first?.text == directiveText)
    expect(loop.directives.first?.source == .voice)
    expect(loop.sessionSnapshot.discardedPlanCount == 1)
    expect(await brain.callCount == 2)
    expect(await brain.cancelled == 1)

    let prompts = await brain.prompts
    expect(prompts.count == 2)
    expect(prompts[0].contains("GOAL: Search for Devansh"))
    expect(prompts[1].contains("[r1 CORRECTION via voice] \(directiveText)"))
    expect(!prompts[1].contains("Open Notes"))

    // Additive follow-up phrasing is still an append, not a correction, on the same pathway.
    let appendDecision = VoiceDirectiveIntent.resolve(
      "and then say hi to him.", id: UUID(), source: .voice,
      pathway: .finalTranscript, host: .active)
    expect(appendDecision.intent == .appendClause)
    expect(appendDecision.intent != .correction)
  }

  /// Spoken stop clears buffered fragments and stops a delayed task without letting the late
  /// model reply act. Local stop/pause/resume/dismiss stay local even with pending prompts.
  func spokenStopClearsBufferedConversationAndStopsDelayedModel() async throws {
    var buffer = VoiceTurnBuffer()
    let first = buffer.ingestFinal(
      "And then over there you need to.", busy: true, timestampSeconds: 50)
    let second = buffer.ingestFinal("Search for.", busy: true, timestampSeconds: 51)
    expect(first.action == .wait && second.action == .wait)
    expect(buffer.fragmentCount == 2)

    let stoppedBuffer = buffer.ingestFinal("Never mind.", busy: true, timestampSeconds: 52)
    expect(stoppedBuffer.action == .stopped && stoppedBuffer.turn == nil)
    expect(buffer.isEmpty && buffer.text.isEmpty && buffer.fragmentCount == 0)
    expect(buffer.snapshot == nil && buffer.safety == .nothing)

    // A fresh complete turn can still be buffered after the cancellation.
    let fresh = buffer.ingestFinal("say hi to him.", timestampSeconds: 53)
    expect(fresh.action == .dispatch && fresh.text == "say hi to him.")

    let world = ConversationTestWorld()
    let brain = ConversationScriptedBrain(
      replies: [#"{"do":"open","app":"Notes"}"#],
      delay: .milliseconds(140),
      tokens: 9
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Open Notes", granted: ["Notes"], brain: brain)
    try await waitUntil("delayed plan started") { await brain.callCount == 1 }
    expect(loop.state == .thinking)

    let stopID = UUID()
    let stopDecision = VoiceDirectiveIntent.resolve(
      "stop", id: stopID, source: .voice,
      pathway: .finalTranscript, host: .confirming)
    expect(stopDecision.id == stopID)
    expect(stopDecision.intent == .local(.stop))
    expect(stopDecision.directiveText == nil)

    loop.stop("Stopped by voice.")
    expect(loop.state == .stopped("Stopped by voice."))
    expect(loop.pendingConfirmationID == nil)
    expect(loop.pendingQuestionID == nil)
    expect(loop.pendingVisualConsentID == nil)

    try await waitUntil("late model reply delivered") { await brain.completed == 1 }
    try await Task.sleep(for: .milliseconds(30))
    expect(loop.state == .stopped("Stopped by voice."))
    expect(world.performed.isEmpty)
    expect(loop.tokens == 0)
    expect(loop.log.isEmpty)
    expect(loop.revision == 0)
    expect(await brain.callCount == 1)
    expect(await brain.cancelled == 1)

    for (phrase, command) in [
      ("stop", VoiceLocalCommand.stop),
      ("pause", VoiceLocalCommand.pause),
      ("resume", VoiceLocalCommand.resume),
      ("dismiss", VoiceLocalCommand.dismiss),
    ] {
      for host in [
        VoiceDirectiveHostState.confirming,
        VoiceDirectiveHostState.asking,
        VoiceDirectiveHostState.visualConsent,
      ] {
        let decision = VoiceDirectiveIntent.resolve(
          phrase, id: UUID(), source: .voice,
          pathway: .finalTranscript, host: host)
        expect(decision.intent == .local(command))
        expect(decision.directiveText == nil)
        expect(decision.localCommand == command)
      }
    }
  }

  /// Risky commands, approval words, and instructions arriving while a confirmation is pending
  /// never auto-run or resolve the prompt; only explicit local stop clears the pending action.
  func riskyCommandsAndSpokenApprovalsNeverAutoActOrResolvePrompts() async throws {
    var riskyBuffer = VoiceTurnBuffer()
    let risky = riskyBuffer.ingestFinal(
      "And then delete all the notes.", timestampSeconds: 60)
    expect(risky.action == .review && risky.requiresReview)
    expect(!risky.isSafeToDispatch)
    expect(risky.isComplete)
    guard case .risky(let riskyReason) = risky.safety else {
      expect(false)
      return
    }
    expect(riskyReason.lowercased().contains("delete all"))
    expect(riskyBuffer.isEmpty)

    // The directive classifier is language-only; the risky turn safety is the gate that keeps
    // this from ever being routed to the agent.
    let languageOnly = VoiceDirectiveIntent.resolve(
      risky.text, id: UUID(), source: .voice,
      pathway: .finalTranscript, host: .active)
    expect(languageOnly.intent == .appendClause)

    let joinedFirst = riskyBuffer.ingestFinal("And then open", timestampSeconds: 61)
    expect(joinedFirst.action == .wait && !joinedFirst.requiresReview)
    let joinedRisk = riskyBuffer.ingestFinal("Terminal.", timestampSeconds: 62)
    expect(joinedRisk.action == .review && joinedRisk.requiresReview)
    expect(!joinedRisk.isSafeToDispatch)
    expect(joinedRisk.text == "And then open Terminal.")
    if case .risky = joinedRisk.safety {} else {
      expect(false)
    }
    expect(riskyBuffer.isEmpty)

    let approvalBuffer = riskyBuffer.ingestFinal("yes", timestampSeconds: 63)
    expect(approvalBuffer.action == .review && approvalBuffer.requiresReview)
    expect(!approvalBuffer.isSafeToDispatch)
    let blocked = VoiceDirectiveIntent.resolve(
      "yes", id: UUID(), source: .voice,
      pathway: .finalTranscript, host: .active)
    expect(blocked.intent == .blocked(.approval))
    expect(blocked.directiveText == nil)

    // Live pending confirmation: voice approval/correction/appends are blocked or held, and a
    // local stop cancels the prompt without executing the delayed action.
    let world = ConversationTestWorld(app: "Mail")
    let brain = ConversationScriptedBrain(
      replies: [#"{"do":"click","id":1}"#],
      delay: .milliseconds(5),
      tokens: 3
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Send the message", granted: ["Mail"], brain: brain)
    try await waitUntil("confirmation pending") {
      if case .confirming = loop.state { return true }
      return false
    }
    guard let confirmationID = loop.pendingConfirmationID else {
      expect(false)
      return
    }
    expect(world.performed.isEmpty && loop.revision == 0)

    let pendingHost = VoiceDirectiveHostState(
      isTaskActive: true,
      isPaused: false,
      isConfirming: true,
      isAsking: false,
      isVisualConsentPending: false
    )
    let spokenApproval = VoiceDirectiveIntent.resolve(
      "yes please", id: UUID(), source: .voice,
      pathway: .finalTranscript, host: pendingHost)
    expect(spokenApproval.intent == .blocked(.approval))
    expect(spokenApproval.directiveText == nil)

    let heldCorrection = VoiceDirectiveIntent.resolve(
      "actually search for Rahul instead", id: UUID(), source: .voice,
      pathway: .finalTranscript, host: pendingHost)
    expect(heldCorrection.intent == .hold(.confirmationPending))
    expect(heldCorrection.directiveText == nil)

    let heldAppend = VoiceDirectiveIntent.resolve(
      "and then say hi to him.", id: UUID(), source: .voice,
      pathway: .stableClause, host: pendingHost)
    expect(heldAppend.intent == .hold(.confirmationPending))
    expect(heldAppend.directiveText == nil)

    expect(loop.pendingConfirmationID == confirmationID)
    expect(loop.revision == 0 && loop.directives.isEmpty)
    expect(world.performed.isEmpty)

    let stopDecision = VoiceDirectiveIntent.resolve(
      "stop", id: UUID(), source: .voice,
      pathway: .finalTranscript, host: pendingHost)
    expect(stopDecision.intent == .local(.stop))
    loop.stop("Stopped by voice.")
    expect(loop.state == .stopped("Stopped by voice."))
    expect(loop.pendingConfirmationID == nil)
    expect(!loop.respond(id: confirmationID, approved: true))
    expect(world.performed.isEmpty)
  }

  /// Split spelling and conflicting spelling checks. `VoiceTurnBuffer` alone treats a fragment
  /// ending mid-spelling as a complete safe turn, so this test documents why callers must consult
  /// `SpokenNameReconciler` before dispatching and never submits the pending/review turns.
  func splitAndConflictingSpellingNeedReconcilerGateBeforeDispatch() {
    var reconciler = SpokenNameReconciler()
    let spellingFirst = reconciler.ingest("Search for Devansh. D-E-V")
    expect(spellingFirst.text == "Search for Devansh. D-E-V")
    expect(
      spellingFirst.status
        == .incomplete(SpokenNamePending(candidate: "Devansh", spelled: "DEV")))
    expect(!spellingFirst.requiresReview)
    let spellingSecond = reconciler.ingest("A-N-S-H. And then...")
    expect(spellingSecond.text == "Search for Devansh. And then...")
    expect(spellingSecond.status == .reconciled(name: "Devansh"))
    expect(!spellingSecond.requiresReview)
    reconciler.reset()
    expect(reconciler.ingest("D-E-V-A-N-S-H.").status == .none)

    var splitBuffer = VoiceTurnBuffer()
    let splitPrefix = splitBuffer.ingestFinal("Search for.", timestampSeconds: 80)
    expect(splitPrefix.action == .wait)
    let splitTurn = splitBuffer.ingestFinal("Devansh. D-E-V", timestampSeconds: 81)
    expect(splitTurn.action == .dispatch)
    expect(splitTurn.isSafeToDispatch)
    let pendingSpelling = SpokenNameReconciler.reconcile(splitTurn.text)
    expect(pendingSpelling.text == "Search for. Devansh. D-E-V")
    expect(
      pendingSpelling.status
        == .incomplete(SpokenNamePending(candidate: "Devansh", spelled: "DEV")))
    expect(!pendingSpelling.requiresReview)

    var conflictBuffer = VoiceTurnBuffer()
    let conflictPrefix = conflictBuffer.ingestFinal(
      "Search for Devansh. D-E-V-E-N-S-H. And then...", timestampSeconds: 82)
    expect(conflictPrefix.action == .wait)
    let conflictTurn = conflictBuffer.ingestFinal("say hi to him.", timestampSeconds: 83)
    expect(conflictTurn.action == .dispatch && conflictTurn.isSafeToDispatch)
    let conflict = SpokenNameReconciler.reconcile(conflictTurn.text)
    expect(
      conflict.text
        == "Search for Devansh. D-E-V-E-N-S-H. And then... say hi to him.")
    expect(conflict.requiresReview)
    guard case .reviewRequired(let review) = conflict.status else {
      expect(false)
      return
    }
    expect(review.candidate == "Devansh")
    expect(review.spelled == "DEVENSH")
    expect(review.reason == .spellingDoesNotMatchSpokenName)
  }

  func all() async throws {
    try await fragmentedConversationWaitsForSpellingAndAppendsOnce()
    try await duplicatePartialsAndFinalsEmitStableClauseOnceAndNeverRepeatAction()
    try await spokenCorrectionInterruptsDelayedModelWithoutLateAction()
    try await spokenStopClearsBufferedConversationAndStopsDelayedModel()
    try await riskyCommandsAndSpokenApprovalsNeverAutoActOrResolvePrompts()
    splitAndConflictingSpellingNeedReconcilerGateBeforeDispatch()
  }
}
