#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Foundation

@MainActor
@main
struct VoiceIncrementalTests {
  static var failures = 0

  static func check(_ ok: Bool, _ label: String, _ detail: String = "") {
    if ok {
      print("PASS \(label)")
    } else {
      let suffix = detail.isEmpty ? "" : " (\(detail))"
      print("FAIL \(label)\(suffix)")
      failures += 1
    }
  }

  static func tone(frames: Int, amplitude: Float = 0.25) -> [Float] {
    let total = frames * SpeechSegmenter.frame
    var samples = [Float]()
    samples.reserveCapacity(total)
    for i in 0..<total {
      let phase = 2 * Float.pi * 440 * Float(i) / Float(SpeechSegmenter.sampleRate)
      samples.append(amplitude * sin(phase))
    }
    return samples
  }

  static func silence(frames: Int) -> [Float] {
    [Float](repeating: 0, count: frames * SpeechSegmenter.frame)
  }

  static func main() {
    for phrase in ["Open Brave. Then open Notes.", "Open Brave, then open Notes."] {
      var tracker = SpeechIncrementalTracker()
      let id = UUID()
      _ = tracker.ingestPartial(phrase, utteranceID: id, revision: 1)
      let next = tracker.ingestPartial(phrase, utteranceID: id, revision: 2)
      check(next.stableClauses.first?.text.lowercased().hasPrefix("open brave") == true,
        "stable first action before continuation", phrase)
    }
    for pause in [0.30, 0.35] {
      check(SpeechPauseProfile.balanced.fittedForPhraseEnd(pause).clausePause < pause,
        "fast mode settles before phrase end")
    }
    testPauseProfiles()
    testSegmenterPartials()
    testNaturalPauseContinuityAndFastStop()
    testPatientPausePreserved()
    testEarlyClauseAndFinalDedupAcrossNaturalPause()
    testJoinedPhraseReconciliationAndBounds()
    testClassifier()
    testTrackerAgreementAndDedup()
    testTrackerBoundedAndContinuation()
    testTrackerCorrectionsRetractionsAndSafety()
    testTrackerPauseProfilesAndHistory()

    if failures > 0 {
      print("\(failures) voice incremental check(s) failed")
      exit(1)
    }
    print("All voice incremental checks passed")
  }

  // MARK: - Pause profiles & partial config

  static func testPauseProfiles() {
    let clamped = SpeechPauseProfile(
      phrasePause: -1,
      patientPause: .nan,
      maybeUnfinishedPause: 999,
      unfinishedPause: 0,
      clausePause: .infinity,
      correctionGrace: 0
    )
    check(clamped.phrasePause == 0.15, "phrasePause clamps to lower bound")
    check(clamped.patientPause == 1.2, "non-finite patientPause falls back")
    check(clamped.maybeUnfinishedPause == 8.0, "maybeUnfinishedPause clamps to upper bound")
    check(clamped.unfinishedPause == 0.8, "unfinishedPause clamps to lower bound")
    check(clamped.clausePause == 0.38, "non-finite clausePause falls back")
    check(clamped.correctionGrace == 0.25, "correctionGrace clamps to lower bound")

    check(SpeechPauseProfile.responsive.activePause(isPatient: false) == 0.35, "responsive phrase pause")
    check(SpeechPauseProfile.patient.activePause(isPatient: true) == 1.8, "patient active pause")
    check(
      SpeechPauseProfile.balanced.commitPause(for: .unfinished, isPatient: true) == 3.0,
      "patient unfinished commit pause uses longer unfinished window when larger"
    )
    check(
      SpeechPauseProfile.balanced.commitPause(for: .maybeUnfinished, isPatient: false) == 2.0,
      "maybe-unfinished commit pause"
    )
    check(
      SpeechPauseProfile.balanced.commitDelay(for: .agent, state: .complete, isPatient: false)
        == .milliseconds(1000),
      "complete agent delay respects correction grace"
    )
    check(
      SpeechPauseProfile.patient.commitDelay(for: .open("Notes"), state: .complete, isPatient: true)
        == .milliseconds(1800),
      "patient complete delay uses patient pause/correction grace"
    )

    let partial = SpeechPartialConfig(
      enabled: true,
      intervalSeconds: 99,
      minSpeechSeconds: 0,
      maxWindowSeconds: 100,
      clauseSilenceSeconds: 0,
      minClauseTriggerIntervalSeconds: 99
    )
    check(partial.intervalSeconds == 3.0, "partial interval clamps")
    check(partial.minSpeechSeconds == 0.2, "partial minimum speech clamps")
    check(partial.maxWindowSeconds == 30.0, "partial max window clamps")
    check(partial.clauseSilenceSeconds == 0.15, "partial clause silence clamps")
    check(partial.minClauseTriggerIntervalSeconds == 2.0, "partial clause trigger interval clamps")
    check(SpeechPartialConfig.disabled.enabled == false, "disabled partial config")
  }

  // MARK: - Segmenter rolling partial events

  static func testSegmenterPartials() {
    // Default compatibility: partial events stay disabled unless configured.
    var plain = SpeechSegmenter(pause: 0.4)
    var plainEvents: [SpeechSegmenter.Event] = []
    for _ in 0..<20 { plainEvents.append(contentsOf: plain.process(tone(frames: 1))) }
    check(
      !plainEvents.contains { if case .partial = $0 { true } else { false } },
      "default segmenter emits no partials"
    )

    var segmenter = SpeechSegmenter(
      pause: 0.4,
      partialConfig: SpeechPartialConfig(
        enabled: true,
        intervalSeconds: 0.2,
        minSpeechSeconds: 0.2,
        maxWindowSeconds: 2.0,
        clauseSilenceSeconds: 0.15,
        minClauseTriggerIntervalSeconds: 0.15
      )
    )
    var events: [SpeechSegmenter.Event] = []
    for _ in 0..<130 {
      events.append(contentsOf: segmenter.process(tone(frames: 1)))
    }
    let partials = events.compactMap { event -> SpeechPartialAudio? in
      if case .partial(let audio) = event { return audio }
      return nil
    }
    check(events.contains { if case .started = $0 { true } else { false } }, "segmenter emits started")
    check(partials.count >= 4, "segmenter emits multiple rolling partials", "count=\(partials.count)")
    let firstID = partials.first?.utteranceID
    check(
      firstID != nil && partials.allSatisfy { $0.utteranceID == firstID },
      "partials share the same utterance ID"
    )
    check(
      zip(partials, partials.dropFirst()).allSatisfy { $0.revision < $1.revision },
      "partial revisions strictly increase"
    )
    let maxSamples = Int(2.0 * Double(SpeechSegmenter.sampleRate))
    check(
      partials.allSatisfy { $0.samples.count <= maxSamples },
      "partial audio windows stay bounded",
      "max=\(partials.map(\.samples.count).max() ?? 0)"
    )
    check(partials.contains { $0.isBoundedWindow }, "long speech yields bounded rolling window")
    if let bounded = partials.last(where: \.isBoundedWindow) {
      check(
        bounded.windowStartSample + bounded.samples.count == bounded.totalSampleCount,
        "bounded window tracks start/total sample offsets"
      )
      check(
        bounded.samples.count == maxSamples,
        "bounded window is capped at maxWindowSeconds",
        "count=\(bounded.samples.count)"
      )
      check(
        abs(bounded.elapsedSpeechSeconds - Double(bounded.totalSampleCount) / 16000.0) < 0.001,
        "elapsed speech seconds derives from total samples"
      )
    }

    // Ending after silence produces a phrase and clears active utterance state.
    for _ in 0..<30 {
      events.append(contentsOf: segmenter.process(silence(frames: 1)))
    }
    let ended = events.contains { if case .ended = $0 { true } else { false } }
    check(ended, "segmenter emits ended after quiet")
    check(!segmenter.isSpeaking, "segmenter stops speaking after ended")
    check(segmenter.activeUtteranceID == nil, "active utterance ID clears after ended")

    // Clause-silence partial trigger during continuing speech.
    var clauseSegmenter = SpeechSegmenter(
      pause: 0.8,
      partialConfig: SpeechPartialConfig(
        enabled: true,
        intervalSeconds: 2.0,
        minSpeechSeconds: 0.2,
        maxWindowSeconds: 5.0,
        clauseSilenceSeconds: 0.2,
        minClauseTriggerIntervalSeconds: 0.15
      )
    )
    var clauseEvents: [SpeechSegmenter.Event] = []
    for _ in 0..<60 {
      clauseEvents.append(contentsOf: clauseSegmenter.process(tone(frames: 1)))
    }
    for _ in 0..<12 {
      clauseEvents.append(contentsOf: clauseSegmenter.process(silence(frames: 1)))
    }
    let clausePartials = clauseEvents.compactMap { event -> SpeechPartialAudio? in
      if case .partial(let audio) = event { return audio }
      return nil
    }
    check(
      clausePartials.contains { $0.trailingSilenceSeconds >= 0.2 && $0.trailingSilenceSeconds < 0.3 },
      "brief clause silence triggers a partial with trailing silence",
      "trailing=\(clausePartials.map(\.trailingSilenceSeconds))"
    )
    check(clauseSegmenter.isSpeaking, "brief clause silence does not end the phrase")

    // Reset clears state.
    clauseSegmenter.reset()
    check(!clauseSegmenter.isSpeaking && clauseSegmenter.activeUtteranceID == nil, "reset clears segmenter state")
    check(clauseSegmenter.lastUtteranceID == nil, "reset clears last utterance ID")
  }

  // MARK: - Natural pause continuity, fast stop, patient mode

  static func hasEnded(_ events: [SpeechSegmenter.Event]) -> Bool {
    events.contains { if case .ended = $0 { true } else { false } }
  }

  static func partials(_ events: [SpeechSegmenter.Event]) -> [SpeechPartialAudio] {
    events.compactMap { event in
      if case .partial(let audio) = event { return audio }
      return nil
    }
  }

  static func testNaturalPauseContinuityAndFastStop() {
    var ongoing = SpeechSegmenter(
      pause: 0.35,
      partialConfig: SpeechPartialConfig(
        enabled: true,
        intervalSeconds: 2.0,
        minSpeechSeconds: 0.2,
        maxWindowSeconds: 5.0,
        clauseSilenceSeconds: 0.34,
        minClauseTriggerIntervalSeconds: 0.15
      )
    )
    var events = ongoing.process(tone(frames: 60))  // 1.2 s
    let firstID = ongoing.activeUtteranceID
    check(ongoing.isSpeaking && !hasEnded(events), "ongoing speech starts without ending")
    events += ongoing.process(silence(frames: 18))  // 360 ms natural pause
    check(ongoing.isSpeaking, "natural 350ms pause does not end ongoing speech")
    check(!hasEnded(events), "natural 350ms pause emits no ended event")
    let pausePartials = partials(events)
    check(
      pausePartials.contains {
        $0.utteranceID == firstID && $0.trailingSilenceSeconds >= 0.34
      },
      "natural pause still provides early clause-settlement partial",
      "trailing=\(pausePartials.map(\.trailingSilenceSeconds))"
    )
    events += ongoing.process(tone(frames: 30))
    check(
      ongoing.isSpeaking && ongoing.activeUtteranceID == firstID,
      "speech resumes inside the same utterance")
    events += ongoing.process(silence(frames: 40))
    let endedPhrases = events.compactMap { event -> [Float]? in
      if case .ended(let phrase) = event { return phrase }
      return nil
    }
    check(endedPhrases.count == 1, "natural pause flow emits one complete phrase", "count=\(endedPhrases.count)")
    if let phrase = endedPhrases.first {
      let seconds = Double(phrase.count) / Double(SpeechSegmenter.sampleRate)
      check(
        seconds > 1.7,
        "complete phrase keeps audio from both sides of pause",
        "seconds=\(seconds)"
      )
    }
    check(
      !ongoing.isSpeaking && ongoing.activeUtteranceID == nil,
      "ongoing phrase clears after ended"
    )
    check(ongoing.lastUtteranceID == firstID, "last utterance ID retained after ended")

    // Short stop-like burst still ends at the fast configured 0.35 s pause.
    var fastStop = SpeechSegmenter(pause: 0.35)
    var fastEvents = fastStop.process(tone(frames: 10))
    fastEvents += fastStop.process(silence(frames: 17))
    check(!hasEnded(fastEvents), "fast stop has not ended before its fast pause")
    fastEvents += fastStop.process(silence(frames: 1))
    check(hasEnded(fastEvents), "short fast-stop utterance ends at configured 0.35s pause")

    // Longer stop/close phrases can be ended on the next quiet frame once partial text names them.
    var recognizedStop = SpeechSegmenter(pause: 0.35)
    _ = recognizedStop.process(tone(frames: 40))
    var recognizedEvents = recognizedStop.process(silence(frames: 18))
    check(
      recognizedStop.isSpeaking && !hasEnded(recognizedEvents),
      "long stop phrase is held until stop text is recognized"
    )
    recognizedStop.requestEnd()
    recognizedEvents += recognizedStop.process(silence(frames: 1))
    check(hasEnded(recognizedEvents), "requestEnd finalizes recognized stop on next quiet frame")
    check(recognizedStop.activeUtteranceID == nil, "requestEnd clears active utterance")

    // requestEnd must never leak into the next utterance.
    _ = recognizedStop.process(tone(frames: 40))
    let nextPause = recognizedStop.process(silence(frames: 18))
    check(
      recognizedStop.isSpeaking && !hasEnded(nextPause),
      "requestEnd does not leak into the next utterance"
    )

    check(SpeechSegmenter.isFastStopPhrase("Stop."), "stop phrase recognized")
    check(SpeechSegmenter.isFastStopPhrase("Stop now."), "stop-now phrase recognized")
    check(SpeechSegmenter.isFastStopPhrase("never mind"), "cancel phrase recognized")
    check(SpeechSegmenter.isFastStopPhrase("Close the bar"), "close bar phrase recognized")
    check(
      !SpeechSegmenter.isFastStopPhrase("stop the music"),
      "stop prefix with an object is not an immediate stop phrase"
    )
    check(!SpeechSegmenter.isFastStopPhrase("open Notes"), "benign command is not fast stop")
  }

  static func testPatientPausePreserved() {
    var patient = SpeechSegmenter(pause: 0.8)
    _ = patient.process(tone(frames: 50))
    let before = patient.process(silence(frames: 36))  // 720 ms
    check(
      patient.isSpeaking && !hasEnded(before),
      "patient pause holds through 720ms silence"
    )
    let after = patient.process(silence(frames: 4))
    check(hasEnded(after), "patient pause ends at 0.8s silence")

    var slow = SpeechSegmenter(pause: 0.9, naturalPause: 0.4)
    _ = slow.process(tone(frames: 40))
    let slower = slow.process(silence(frames: 44))  // 880 ms < 900 ms
    check(
      slow.isSpeaking && !hasEnded(slower),
      "naturalPause never shortens a longer configured pause"
    )

    var customHold = SpeechSegmenter(pause: 0.35, naturalPause: 0.5)
    _ = customHold.process(tone(frames: 40))
    let held = customHold.process(silence(frames: 18))
    check(customHold.isSpeaking && !hasEnded(held), "naturalPause controls ongoing hold")
    let released = customHold.process(silence(frames: 7))  // 25 frames = 0.5 s
    check(hasEnded(released), "ongoing speech ends at configured naturalPause")
  }

  static func testEarlyClauseAndFinalDedupAcrossNaturalPause() {
    let profile = SpeechPauseProfile.balanced.fittedForPhraseEnd(0.35)
    var segmenter = SpeechSegmenter(
      pause: 0.35,
      partialConfig: SpeechPartialConfig(
        enabled: true,
        intervalSeconds: 0.2,
        minSpeechSeconds: 0.2,
        maxWindowSeconds: 5.0,
        clauseSilenceSeconds: profile.clausePause,
        minClauseTriggerIntervalSeconds: 0.15
      )
    )
    var events = segmenter.process(tone(frames: 60))
    events += segmenter.process(silence(frames: 18))
    check(segmenter.isSpeaking && !hasEnded(events), "early clause stays inside ongoing phrase")
    let pausePartials = partials(events)
    check(pausePartials.count >= 2, "natural pause yields multiple bounded partials")
    check(
      pausePartials.contains { $0.trailingSilenceSeconds >= profile.clausePause },
      "clause partial reaches fitted clause pause",
      "trailing=\(pausePartials.map(\.trailingSilenceSeconds))"
    )
    guard let utteranceID = pausePartials.first?.utteranceID else {
      check(false, "partials carry utterance id")
      return
    }

    var tracker = SpeechIncrementalTracker()
    var stableClauses: [SpeechStableClause] = []
    for partial in pausePartials {
      let outcome = tracker.ingestPartial(
        "Open Notes",
        utteranceID: utteranceID,
        revision: partial.revision,
        isBoundedWindow: partial.isBoundedWindow,
        trailingSilenceSeconds: partial.trailingSilenceSeconds,
        pauseProfile: profile
      )
      stableClauses.append(contentsOf: outcome.stableClauses)
    }
    check(stableClauses.count == 1, "early safe clause stabilizes during natural pause")
    guard let earlyClause = stableClauses.first else { return }
    check(earlyClause.text == "Open Notes", "early safe clause text")
    check(earlyClause.isSafeToAct && earlyClause.safety == .safe, "early clause remains safe to act")
    check(!earlyClause.isFinal, "early clause is not final")
    check(earlyClause.agreementCount >= 2, "early clause records agreement")

    // The phrase continues after the natural pause, then ends with an extension.
    events += segmenter.process(tone(frames: 30))
    events += segmenter.process(silence(frames: 40))
    check(hasEnded(events), "extended ongoing phrase ends once silence passes natural hold")

    let final = tracker.ingestFinal(
      "Open Notes and open Safari",
      utteranceID: utteranceID,
      timestampSeconds: 1_000
    )
    check(final.final?.duplicateSuppressed == false, "extended final is not a duplicate")
    check(
      final.final?.emittedClauseIDs.contains(earlyClause.id) == true,
      "final references already-emitted stable clause id"
    )
    check(
      !final.stableClauses.contains { $0.text == "Open Notes" },
      "final does not repeat the early stable clause"
    )
    check(
      final.stableClauses.map(\.text) == ["and open Safari"],
      "final emits only the uncommitted tail",
      "clauses=\(final.stableClauses.map(\.text))"
    )
    check(final.stableClauses.first?.isFinal == true, "final tail clause is marked final")
  }

  // MARK: - Joined phrase reconciliation and bounded audio

  static func testJoinedPhraseReconciliationAndBounds() {
    let prefix = SpeechTranscriptReconciliation.reconcileJoined(
      transcriptText: "Open Brave and open Notes",
      previouslyKeptText: "Open Brave"
    )
    check(prefix.trackerInput == "and open Notes", "joined transcript strips kept prefix for tracker")
    check(prefix.displayText == "Open Brave and open Notes", "joined display keeps full request")
    check(prefix.keptText == "Open Brave and open Notes", "joined kept text records full request")

    let verbatim = SpeechTranscriptReconciliation.reconcileJoined(
      transcriptText: "Open Notes",
      previouslyKeptText: "Open Notes"
    )
    check(
      verbatim.trackerInput == "Open Notes",
      "verbatim joined repeat reaches tracker for duplicate suppression"
    )
    check(verbatim.displayText == "Open Notes", "verbatim joined repeat keeps display stable")

    let overlap = SpeechTranscriptReconciliation.reconcileJoined(
      transcriptText: "open Notes and play music",
      previouslyKeptText: "Open Brave then open Notes"
    )
    check(
      overlap.trackerInput == "and play music",
      "truncated joined audio realigns on suffix overlap",
      "input=\(overlap.trackerInput)"
    )
    check(
      overlap.displayText == "Open Brave then open Notes and play music",
      "truncated joined audio reconstructs full request without loss or repetition",
      "display=\(overlap.displayText)"
    )

    let rewrite = SpeechTranscriptReconciliation.reconcileJoined(
      transcriptText: "Open Safari",
      previouslyKeptText: "Open Notes"
    )
    check(rewrite.trackerInput == "Open Safari", "unmatched rewrite reaches tracker in full")
    check(rewrite.displayText == "Open Safari", "unmatched rewrite replaces display")
    check(
      SpeechTranscriptReconciliation.trackerInput(
        transcriptText: "raw text", previouslyKeptText: "   "
      ) == "raw text",
      "empty kept prefix preserves raw tracker input"
    )

    var buffer = SpeechJoinedAudioBuffer(maxSamples: 8)
    let firstAudio = buffer.appendAudio([Float](repeating: 1, count: 5))
    check(firstAudio.count == 5 && !buffer.isTruncated, "joined buffer accepts bounded audio")
    let secondAudio = buffer.appendAudio([Float](repeating: 2, count: 5))
    check(secondAudio.count == 8 && buffer.isTruncated, "joined buffer caps at max samples")
    check(
      Array(secondAudio.suffix(5)) == [Float](repeating: 2, count: 5),
      "joined buffer retains newest audio after trim"
    )
    let recorded = buffer.reconcile(transcriptText: "Open Notes")
    buffer.record(recorded)
    let followUp = buffer.reconcile(transcriptText: "Open Notes and play")
    check(followUp.trackerInput == "and play", "joined buffer reconciles next phrase tail")
    check(followUp.keptText == "Open Notes and play", "joined buffer keeps reconciled text")
    buffer.reset()
    check(
      buffer.samples.isEmpty && buffer.text.isEmpty && !buffer.isTruncated,
      "joined buffer reset clears audio, text, and truncation flag"
    )

    var oversized = SpeechJoinedAudioBuffer(maxSamples: 4)
    let sliced = oversized.appendAudio([1, 2, 3, 4, 5, 6])
    check(sliced == [3, 4, 5, 6], "oversized joined chunk keeps bounded suffix")
    check(oversized.isTruncated, "oversized joined chunk marks truncation")

    check(
      SpeechJoinedAudioBuffer.defaultMaxSamples == SpeechSegmenter.sampleRate * 60,
      "joined audio default bound is 60 seconds"
    )
  }

  // MARK: - Safety classifier

  static func testClassifier() {
    check(
      SpeechClauseSafetyClassifier.classify("Open Notes") == .safe,
      "complete benign request is safe"
    )
    check(
      SpeechClauseSafetyClassifier.classify("open the") == .incomplete(reason: "Phrase appears incomplete."),
      "unfinished request is incomplete"
    )
    check(
      SpeechClauseSafetyClassifier.classify("put it in", isFinal: true)
        == .incomplete(reason: "Phrase ended on an incomplete word 'in'."),
      "final phrase ending on dangling preposition is incomplete"
    )
    check(
      SpeechClauseSafetyClassifier.classify("what is this about", isFinal: true) == .safe,
      "complete question ending in 'about' is safe on final"
    )
    check(
      SpeechClauseSafetyClassifier.classify("what is this about", isFinal: false)
        == .incomplete(reason: "Waiting for possible continuation."),
      "maybe-unfinished phrase waits mid-speech"
    )
    check(
      SpeechClauseSafetyClassifier.isNonSpeechPlaceholder("[BLANK_AUDIO]"),
      "blank audio placeholder recognized"
    )
    check(
      SpeechClauseSafetyClassifier.classify("[BLANK_AUDIO]") == .nothing,
      "blank audio classifies as nothing"
    )
    check(
      SpeechClauseSafetyClassifier.classify("um") == .nothing,
      "filler classifies as nothing"
    )
    if case .risky = SpeechClauseSafetyClassifier.classify("delete all") {} else {
      check(false, "destructive request is risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("don't open Safari") {} else {
      check(false, "negated request is risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("yes") {} else {
      check(false, "standalone approval is risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("okay approve") {} else {
      check(false, "polite approval variant is risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("open Terminal") {} else {
      check(false, "blocked app is risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("open Notes\nrm") {} else {
      check(false, "control characters are risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("open Notes", maxCharacters: 5) {} else {
      check(false, "overlong clause is risky")
    }
    if case .risky = SpeechClauseSafetyClassifier.classify("open Notes", isRetracted: true) {} else {
      check(false, "retracted clause is risky")
    }
    if case .uncertain = SpeechClauseSafetyClassifier.classify("open Notes", isUncertain: true) {} else {
      check(false, "uncertain clause is uncertain")
    }
    if case .incomplete = SpeechClauseSafetyClassifier.classify("open Notes actually", isFinal: true) {} else {
      check(false, "trailing correction marker is incomplete")
    }
  }

  // MARK: - Tracker: agreement, stale revisions, bounded display, partial/final dedup

  static func testTrackerAgreementAndDedup() {
    var tracker = SpeechIncrementalTracker()
    let uid = UUID()
    let first = tracker.ingestPartial("Open Notes", utteranceID: uid, revision: 1)
    check(first.display?.text == "Open Notes", "partial display shows provisional text")
    check(first.stableClauses.isEmpty, "one hypothesis is not stable")
    let second = tracker.ingestPartial(
      "Open Notes", utteranceID: uid, revision: 2, trailingSilenceSeconds: 0.5
    )
    check(second.stableClauses.count == 1, "agreed complete clause stabilizes")
    if let clause = second.stableClauses.first {
      check(clause.text == "Open Notes", "stable clause text")
      check(clause.safety == .safe && clause.isSafeToAct, "safe clause is safe to act")
      check(!clause.isFinal && !clause.isCorrection, "mid-speech clause flags")
      check(clause.agreementCount >= 2, "agreement count recorded")
    }
    let third = tracker.ingestPartial(
      "Open Notes", utteranceID: uid, revision: 3, trailingSilenceSeconds: 0.5
    )
    check(third.stableClauses.isEmpty, "repeat partial does not duplicate stable clause")
    let stale = tracker.ingestPartial("Open Notes", utteranceID: uid, revision: 2)
    check(stale.ignoredStale && stale.display == nil && stale.stableClauses.isEmpty, "stale revision rejected")

    let final = tracker.ingestFinal("Open Notes", utteranceID: uid, timestampSeconds: 100)
    check(final.final?.duplicateSuppressed == true, "final matching emitted clause suppresses duplicate")
    check(final.stableClauses.isEmpty, "final does not re-emit already-stable clause")
    check(final.final?.safety == .safe, "final carries safety classification")
    check(final.final?.emittedClauseIDs.count == 1, "final lists emitted clause IDs")
    check(final.final?.uncommittedTail.isEmpty == true, "no uncommitted tail when exact match")

    // Repeated identical final utterance within the dedup window is suppressed.
    let uid2 = UUID()
    let repeatFinal = tracker.ingestFinal("Open Notes", utteranceID: uid2, timestampSeconds: 102)
    check(repeatFinal.final?.duplicateSuppressed == true, "repeated final within window suppressed")
    check(repeatFinal.stableClauses.isEmpty, "suppressed final emits no clauses")

    // Outside the dedup window it is accepted.
    let uid3 = UUID()
    let laterFinal = tracker.ingestFinal("Open Notes", utteranceID: uid3, timestampSeconds: 110)
    check(laterFinal.final?.duplicateSuppressed == false, "final outside dedup window accepted")
    check(laterFinal.stableClauses.count == 1 && laterFinal.stableClauses[0].isFinal, "late final emits final clause")

    // Prefix extension on final emits only the tail clause.
    var ext = SpeechIncrementalTracker()
    let extID = UUID()
    _ = ext.ingestPartial("Open Notes", utteranceID: extID, revision: 1)
    _ = ext.ingestPartial("Open Notes", utteranceID: extID, revision: 2, trailingSilenceSeconds: 0.5)
    let extFinal = ext.ingestFinal("Open Notes in Safari", utteranceID: extID, timestampSeconds: 200)
    check(extFinal.final?.duplicateSuppressed == false, "final prefix extension not a duplicate")
    check(extFinal.final?.uncommittedTail == "in Safari", "final uncommitted tail excludes committed prefix")
    check(extFinal.stableClauses.count == 1, "final emits tail clause")
    check(extFinal.stableClauses.first?.text == "in Safari", "tail clause text")
    check(extFinal.stableClauses.first?.isFinal == true, "tail clause is final")

    // Prefix-bounded display text truncation is bounded.
    var boundedConfig = SpeechIncrementalConfig()
    boundedConfig.maxDisplayCharacters = 120
    var displayTracker = SpeechIncrementalTracker(config: boundedConfig)
    let longText = Array(repeating: "word", count: 80).joined(separator: " ")
    let longOutcome = displayTracker.ingestPartial(longText, utteranceID: UUID(), revision: 1)
    check(
      (longOutcome.display?.text.count ?? 0) <= 120 && longOutcome.display?.text.hasPrefix("…") == true,
      "display text respects maxDisplayCharacters",
      "count=\(longOutcome.display?.text.count ?? -1)"
    )
    check(longOutcome.display?.isBounded == true, "truncated display marked bounded")
  }

  // MARK: - Rolling windows, continuation, risky escalation

  static func testTrackerBoundedAndContinuation() {
    var tracker = SpeechIncrementalTracker()
    let uid = UUID()
    _ = tracker.ingestPartial("Open Notes.", utteranceID: uid, revision: 1)
    let agreed = tracker.ingestPartial(
      "Open Notes.", utteranceID: uid, revision: 2, trailingSilenceSeconds: 0.5
    )
    check(agreed.stableClauses.map(\.text) == ["Open Notes."], "punctuated clause stabilizes")
    check(agreed.display?.committedPrefix == "Open Notes.", "committed prefix exposed")
    check(agreed.display?.liveTail == "", "live tail empty after commit")

    // Bounded rolling window contains only the overlap tail; stitch must not duplicate words.
    let window = tracker.ingestPartial(
      "Notes. Open Safari.",
      utteranceID: uid,
      revision: 3,
      isBoundedWindow: true,
      trailingSilenceSeconds: 0.1
    )
    check(
      window.display?.text == "Open Notes. Open Safari.",
      "bounded rolling window stitches onto committed prefix",
      "display=\(window.display?.text ?? "nil")"
    )
    check(window.display?.isBounded == true, "bounded window marks display bounded")
    check(window.stableClauses.isEmpty, "new clause waits for agreement")
    let window2 = tracker.ingestPartial(
      "Notes. Open Safari.",
      utteranceID: uid,
      revision: 4,
      isBoundedWindow: true,
      trailingSilenceSeconds: 0.5
    )
    check(
      window2.stableClauses.map(\.text) == ["Open Safari."],
      "bounded window second clause stabilizes",
      "clauses=\(window2.stableClauses.map(\.text))"
    )
    let final = tracker.ingestFinal("Open Notes. Open Safari.", utteranceID: uid, timestampSeconds: 300)
    check(final.final?.duplicateSuppressed == true, "bounded final dedups emitted clauses")
    check(final.stableClauses.isEmpty, "bounded final emits no duplicate clauses")

    // Continuation after an early unpunctuated safe clause escalates risky request immediately.
    var cont = SpeechIncrementalTracker()
    let contID = UUID()
    _ = cont.ingestPartial("Open Notes", utteranceID: contID, revision: 1)
    let safe = cont.ingestPartial(
      "Open Notes", utteranceID: contID, revision: 2, trailingSilenceSeconds: 0.5
    )
    let safeClause = safe.stableClauses.first
    check(safeClause?.isSafeToAct == true, "initial clause safe before continuation")
    let escalated = cont.ingestPartial(
      "Open Notes and delete all",
      utteranceID: contID,
      revision: 3,
      trailingSilenceSeconds: 0.5
    )
    check(escalated.stableClauses.count == 1, "continuation revises clause once")
    if let revised = escalated.stableClauses.first {
      check(revised.isCorrection, "continuation revision flagged correction")
      check(revised.replacesClauseID == safeClause?.id, "revision replaces prior clause ID")
      check(revised.text == "Open Notes and delete all", "revision contains continuation")
      if case .risky = revised.safety {} else { check(false, "continuation escalation is risky") }
      check(!revised.isSafeToAct, "risky continuation never safe to act")
    }
    let repeated = cont.ingestPartial(
      "Open Notes and delete all",
      utteranceID: contID,
      revision: 4,
      trailingSilenceSeconds: 0.5
    )
    check(repeated.stableClauses.isEmpty, "continued clause does not re-emit")
    let riskyFinal = cont.ingestFinal("Open Notes and delete all", utteranceID: contID, timestampSeconds: 400)
    check(riskyFinal.final?.duplicateSuppressed == true, "risky final dedups emitted revision")
    if case .risky = riskyFinal.final?.safety {} else { check(false, "risky final safety preserved") }

    // Bounded rolling window path also handles continuation (no duplicate append).
    var boundedCont = SpeechIncrementalTracker()
    let bcID = UUID()
    _ = boundedCont.ingestPartial("Open Notes", utteranceID: bcID, revision: 1)
    let bcSafe = boundedCont.ingestPartial(
      "Open Notes", utteranceID: bcID, revision: 2, trailingSilenceSeconds: 0.5
    )
    let bcRevised = boundedCont.ingestPartial(
      "Notes and delete all",
      utteranceID: bcID,
      revision: 3,
      isBoundedWindow: true,
      trailingSilenceSeconds: 0.5
    )
    check(bcRevised.stableClauses.count == 1, "bounded continuation emits one revised clause")
    check(
      bcRevised.stableClauses.first?.text == "Open Notes and delete all",
      "bounded continuation stitches and revises"
    )
    check(
      bcRevised.stableClauses.first?.replacesClauseID == bcSafe.stableClauses.first?.id,
      "bounded continuation replaces prior clause"
    )
    if case .risky = bcRevised.stableClauses.first?.safety {} else {
      check(false, "bounded continuation risky")
    }
  }

  // MARK: - Corrections, retractions, incomplete and risky handling

  static func testTrackerCorrectionsRetractionsAndSafety() {
    // Incomplete clauses stay partial-only until complete/final.
    var incomplete = SpeechIncrementalTracker()
    let incID = UUID()
    _ = incomplete.ingestPartial("open the", utteranceID: incID, revision: 1)
    let incSecond = incomplete.ingestPartial(
      "open the", utteranceID: incID, revision: 2, trailingSilenceSeconds: 0.5
    )
    check(incSecond.stableClauses.isEmpty, "incomplete phrase is not emitted as stable clause")
    check(incSecond.display?.text == "open the", "incomplete phrase remains visible as draft")
    check(incSecond.display?.committedPrefix == "", "incomplete phrase is not committed")
    let incFinal = incomplete.ingestFinal("open the", utteranceID: incID, timestampSeconds: 500)
    check(incFinal.stableClauses.count == 1, "final emits incomplete clause for review")
    if case .incomplete = incFinal.stableClauses.first?.safety {} else {
      check(false, "final incomplete safety")
    }
    check(incFinal.stableClauses.first?.isSafeToAct == false, "incomplete clause never safe to act")
    if case .incomplete = incFinal.final?.safety {} else {
      check(false, "final update incomplete safety")
    }

    // Risky clause mid-speech is delivered with risky safety and never safe to act.
    var risky = SpeechIncrementalTracker()
    let riskyID = UUID()
    _ = risky.ingestPartial("do not open Notes", utteranceID: riskyID, revision: 1)
    let riskySecond = risky.ingestPartial(
      "do not open Notes", utteranceID: riskyID, revision: 2, trailingSilenceSeconds: 0.5
    )
    check(riskySecond.stableClauses.count == 1, "risky clause stabilizes for warning")
    check(riskySecond.stableClauses.first?.isSafeToAct == false, "risky clause never safe to act")
    if case .risky = riskySecond.stableClauses.first?.safety {} else { check(false, "negation is risky") }
    let riskyFinal = risky.ingestFinal("do not open Notes", utteranceID: riskyID, timestampSeconds: 520)
    check(riskyFinal.final?.duplicateSuppressed == true, "risky final dedups partial clause")

    // Retraction is emitted once and dedups on repeat/final.
    var retract = SpeechIncrementalTracker()
    let retractID = UUID()
    _ = retract.ingestPartial("Open Notes", utteranceID: retractID, revision: 1)
    _ = retract.ingestPartial(
      "Open Notes", utteranceID: retractID, revision: 2, trailingSilenceSeconds: 0.5
    )
    let retracted = retract.ingestPartial(
      "Open Notes never mind", utteranceID: retractID, revision: 3, trailingSilenceSeconds: 0.5
    )
    check(retracted.stableClauses.count == 1, "retraction emitted")
    check(retracted.stableClauses.first?.isRetracted == true, "retraction flagged")
    check(retracted.stableClauses.first?.isSafeToAct == false, "retraction never safe to act")
    let retractedRepeat = retract.ingestPartial(
      "Open Notes never mind", utteranceID: retractID, revision: 4, trailingSilenceSeconds: 0.5
    )
    check(retractedRepeat.stableClauses.isEmpty, "repeat retraction not re-emitted")
    let retractFinal = retract.ingestFinal(
      "Open Notes never mind", utteranceID: retractID, timestampSeconds: 540
    )
    check(retractFinal.final?.duplicateSuppressed == true, "retracted final suppress duplicate")
    check(retractFinal.final?.isRetracted == true, "final retraction flag")

    // Mid-speech verbal correction replaces the prior clause and dedups.
    var correction = SpeechIncrementalTracker()
    let corrID = UUID()
    _ = correction.ingestPartial("Open Safari", utteranceID: corrID, revision: 1)
    let prior = correction.ingestPartial(
      "Open Safari", utteranceID: corrID, revision: 2, trailingSilenceSeconds: 0.5
    )
    let priorID = prior.stableClauses.first?.id
    let corrected = correction.ingestPartial(
      "Open Safari, wait no, open Notes", utteranceID: corrID, revision: 3, trailingSilenceSeconds: 0.5
    )
    let correctedRepeat = correction.ingestPartial(
      "Open Safari, wait no, open Notes", utteranceID: corrID, revision: 4, trailingSilenceSeconds: 0.5
    )
    check(corrected.stableClauses.count == 1, "self-correction emits replacement")
    check(correctedRepeat.stableClauses.isEmpty, "repeat self-correction does not re-emit")
    if let clause = corrected.stableClauses.first {
      check(clause.text == "open Notes", "self-correction replacement text")
      check(clause.isCorrection, "self-correction flagged")
      check(clause.replacesClauseID == priorID, "self-correction replaces prior clause")
      check(clause.isSafeToAct, "corrected safe clause safe to act")
    }
    let corrFinal = correction.ingestFinal(
      "Open Safari, wait no, open Notes", utteranceID: corrID, timestampSeconds: 560
    )
    check(corrFinal.final?.duplicateSuppressed == true, "corrected final dedups emitted clause")
    check(corrFinal.final?.isCorrection == true, "corrected final flagged correction")

    // Final-only self-correction resolves replacement text.
    var finalCorr = SpeechIncrementalTracker()
    let fcFinal = finalCorr.ingestFinal(
      "Open Safari, wait no, open Notes", utteranceID: UUID(), timestampSeconds: 580
    )
    check(fcFinal.final?.text == "open Notes", "final-only correction resolves replacement")
    check(fcFinal.final?.isCorrection == true, "final-only correction flag")
    check(fcFinal.stableClauses.count == 1, "final-only correction emits clause")
    check(fcFinal.stableClauses.first?.text == "open Notes", "final-only clause text")

    // Uncertain partial/final never safe to act.
    var uncertain = SpeechIncrementalTracker()
    let uID = UUID()
    _ = uncertain.ingestPartial("Open Notes", utteranceID: uID, revision: 1, isUncertain: true)
    let uStable = uncertain.ingestPartial(
      "Open Notes", utteranceID: uID, revision: 2, isUncertain: true, trailingSilenceSeconds: 0.5
    )
    check(uStable.stableClauses.first?.isSafeToAct == false, "uncertain clause never safe to act")
    if case .uncertain = uStable.stableClauses.first?.safety {} else { check(false, "uncertain safety") }
    let uFinal = uncertain.ingestFinal("Open Notes", utteranceID: uID, isUncertain: true, timestampSeconds: 600)
    check(uFinal.final?.isUncertain == true, "uncertain final flag")
    check(uFinal.stableClauses.isEmpty, "uncertain final dedups emitted clause")
  }

  // MARK: - Configurable pause profiles and history merge

  static func testTrackerPauseProfilesAndHistory() {
    let responsive = SpeechPauseProfile(phrasePause: 0.35, patientPause: 0.85, maybeUnfinishedPause: 1.5, unfinishedPause: 2.2, clausePause: 0.2, correctionGrace: 0.75)
    let patient = SpeechPauseProfile(phrasePause: 1.1, patientPause: 1.8, maybeUnfinishedPause: 2.8, unfinishedPause: 4.2, clausePause: 1.0, correctionGrace: 1.5)

    var fast = SpeechIncrementalTracker()
    let fastID = UUID()
    _ = fast.ingestPartial("Open Notes", utteranceID: fastID, revision: 1, pauseProfile: responsive)
    let fastSecond = fast.ingestPartial(
      "Open Notes", utteranceID: fastID, revision: 2,
      trailingSilenceSeconds: 0.5, pauseProfile: responsive
    )
    check(fastSecond.stableClauses.count == 1, "short clause pause stabilizes at 0.5s silence")

    var slow = SpeechIncrementalTracker()
    let slowID = UUID()
    _ = slow.ingestPartial("Open Notes", utteranceID: slowID, revision: 1, pauseProfile: patient)
    let slowSecond = slow.ingestPartial(
      "Open Notes", utteranceID: slowID, revision: 2,
      trailingSilenceSeconds: 0.5, pauseProfile: patient
    )
    check(slowSecond.stableClauses.isEmpty, "longer patient pause holds clause at 0.5s silence")
    let slowThird = slow.ingestPartial(
      "Open Notes", utteranceID: slowID, revision: 3,
      trailingSilenceSeconds: 1.2, pauseProfile: patient
    )
    check(slowThird.stableClauses.count == 1, "patient clause stabilizes after patient silence")

    // History merge keeps final dedup across per-utterance trackers.
    var live = SpeechIncrementalTracker()
    var snapshot = live
    let firstID = UUID()
    let firstFinal = snapshot.ingestFinal("Open Notes", utteranceID: firstID, timestampSeconds: 700)
    check(firstFinal.final?.duplicateSuppressed == false, "snapshot final accepted")
    live.absorbHistory(from: snapshot)
    let repeatedFinal = live.ingestFinal("Open Notes", utteranceID: UUID(), timestampSeconds: 701)
    check(
      repeatedFinal.final?.duplicateSuppressed == true,
      "absorbed history suppresses cross-tracker duplicate final"
    )
  }
}
