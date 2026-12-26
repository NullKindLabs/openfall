import Foundation
import OpenfallCore

/// Offline behavioral tests for `VoiceTurnBuffer`.
/// Register `VoiceTurnBufferTests().all()` in `Tests/OpenfallCoreTests/main.swift` when wiring tests.
struct VoiceTurnBufferTests {
  private func expectIncomplete(
    _ safety: SpeechClauseSafety, file: StaticString = #file, line: UInt = #line
  ) {
    if case .incomplete = safety { return }
    expect(false, file: file, line: line)
  }

  private func expectRisky(
    _ safety: SpeechClauseSafety, containing fragment: String? = nil,
    file: StaticString = #file, line: UInt = #line
  ) {
    guard case .risky(let reason) = safety else {
      expect(false, file: file, line: line)
      return
    }
    if let fragment {
      expect(
        reason.lowercased().contains(fragment.lowercased()), file: file, line: line)
    }
  }

  private func expectUncertain(
    _ safety: SpeechClauseSafety, file: StaticString = #file, line: UInt = #line
  ) {
    if case .uncertain = safety { return }
    expect(false, file: file, line: line)
  }

  func conversationWaitsForFinalFragmentAndNeverDispatchesOnTimeout() {
    var buffer = VoiceTurnBuffer()
    expect(buffer.isEmpty && buffer.snapshot == nil && buffer.safety == .nothing)

    let first = "And then over there you need to."
    let second = "Search for."
    let third = "Devansh. D-E-V-A-N-S-H. And then..."
    let fourth = "say hi to him."

    let a = buffer.ingestFinal(first, timestampSeconds: 1)
    expect(a.action == .wait && a.text == first && a.fragmentCount == 1)
    expect(!a.isComplete && !a.requiresReview && !a.isSafeToDispatch)
    expectIncomplete(a.safety)
    expect(buffer.text == first && buffer.fragmentCount == 1)

    // A timer never turns an incomplete piece into a dispatch, review, or error card.
    let timedOut = buffer.timeout(after: 86_400)
    expect(timedOut.action == .wait && timedOut.text == first)
    expect(!timedOut.isComplete && !timedOut.requiresReview && !timedOut.isSafeToDispatch)
    expect(buffer.text == first && buffer.fragmentCount == 1)

    let b = buffer.ingestFinal(second, timestampSeconds: 2)
    let afterSecond = first + " " + second
    expect(b.action == .wait && b.text == afterSecond && b.fragmentCount == 2)
    expectIncomplete(b.safety)

    let c = buffer.ingestFinal(third, timestampSeconds: 3)
    let afterThird = afterSecond + " " + third
    expect(c.action == .wait && c.text == afterThird && c.fragmentCount == 3)
    expect(c.text.contains("D-E-V-A-N-S-H"))
    expectIncomplete(c.safety)
    expect(buffer.timeout(after: 999).action == .wait)

    let d = buffer.ingestFinal(fourth, timestampSeconds: 4)
    let completed = afterThird + " " + fourth
    expect(d.action == .dispatch && d.isSafeToDispatch)
    expect(d.text == completed && d.fragmentCount == 4)
    expect(d.isComplete && !d.requiresReview && d.safety == .safe && !d.isBusy)
    expect(!d.duplicateSuppressed)

    // A dispatched turn clears the active buffer.
    expect(buffer.isEmpty && buffer.text.isEmpty && buffer.fragmentCount == 0)
    expect(buffer.snapshot == nil && buffer.safety == .nothing)
    let afterDispatchTimeout = buffer.timeout(after: 60)
    expect(afterDispatchTimeout.action == .none && afterDispatchTimeout.turn == nil)
    expect(afterDispatchTimeout.text.isEmpty)
  }

  func buffersIdenticallyWhileBusyAndPreservesBusyMetadata() {
    var buffer = VoiceTurnBuffer()
    let a = buffer.ingestFinal("And then over there you need to.", busy: true, timestampSeconds: 1)
    expect(a.action == .wait && a.isBusy && !a.isSafeToDispatch)

    let b = buffer.ingestFinal("Search for.", busy: true, timestampSeconds: 2)
    expect(b.action == .wait && b.isBusy)

    let c = buffer.ingestFinal("say hi to him.", busy: false, timestampSeconds: 3)
    expect(c.action == .dispatch && c.isSafeToDispatch && !c.isBusy)
    expect(c.text == "And then over there you need to. Search for. say hi to him.")
    expect(buffer.isEmpty)

    // A fresh complete fragment also dispatches while busy.
    let d = buffer.ingestFinal("say hello to him.", busy: true, timestampSeconds: 4)
    expect(d.action == .dispatch && d.isBusy)
    expect(d.text == "say hello to him.")
  }

  func deduplicatesExactAndOverlappingTranscripts() {
    var buffer = VoiceTurnBuffer()
    let first = "And then over there you need to."
    expect(buffer.ingestFinal(first, timestampSeconds: 10).action == .wait)

    // Exact repeat (case/punctuation insensitive) does not duplicate text or fragment count.
    let duplicate = buffer.ingestFinal("and then over there you need to.", timestampSeconds: 11)
    expect(duplicate.action == .wait && duplicate.duplicateSuppressed)
    expect(duplicate.text == first && duplicate.fragmentCount == 1)
    expect(buffer.text == first && buffer.fragmentCount == 1)

    // Suffix/prefix overlap drops only the repeated words and keeps the new tail.
    let overlap = buffer.ingestFinal("you need to. Search for.", timestampSeconds: 12)
    let afterOverlap = first + " Search for."
    expect(overlap.action == .wait && !overlap.duplicateSuppressed)
    expect(overlap.text == afterOverlap && overlap.fragmentCount == 2)
    expect(!overlap.text.contains("you need to. you need to."))

    // A repeat of the just-merged fragment is suppressed as well.
    let repeatTail = buffer.ingestFinal("Search for.", timestampSeconds: 13)
    expect(repeatTail.action == .wait && repeatTail.duplicateSuppressed)
    expect(repeatTail.text == afterOverlap && repeatTail.fragmentCount == 2)

    // A longer rolling transcript that already contains the whole active turn adds only the tail.
    let rolling = buffer.ingestFinal(
      "you need to. Search for. Devansh. D-E-V-A-N-S-H. And then...",
      timestampSeconds: 14)
    let afterRolling = afterOverlap + " Devansh. D-E-V-A-N-S-H. And then..."
    expect(rolling.action == .wait && !rolling.duplicateSuppressed)
    expect(rolling.text == afterRolling && rolling.fragmentCount == 3)

    let final = buffer.ingestFinal("say hi to him.", timestampSeconds: 15)
    let completed = afterRolling + " say hi to him."
    expect(final.action == .dispatch && final.text == completed && final.fragmentCount == 4)

    // Replays shortly after completion are suppressed instead of starting a duplicate turn.
    let replayFragment = buffer.ingestFinal("say hi to him.", timestampSeconds: 16)
    expect(replayFragment.action == .none && replayFragment.duplicateSuppressed)
    expect(replayFragment.turn == nil && buffer.isEmpty)
    let replayTurn = buffer.ingestFinal(completed, timestampSeconds: 17)
    expect(replayTurn.action == .none && replayTurn.duplicateSuppressed)
    expect(buffer.isEmpty)

    // Outside the dedup window the same safe turn is accepted again.
    let later = buffer.ingestFinal("say hi to him.", timestampSeconds: 60)
    expect(later.action == .dispatch && !later.duplicateSuppressed)
    expect(later.text == "say hi to him.")
  }

  func deduplicatesOverlapAcrossCompletedTurnsIncludingSingleWords() {
    var buffer = VoiceTurnBuffer()
    let open = buffer.ingestFinal("Open Notes.", timestampSeconds: 1)
    expect(open.action == .dispatch && open.text == "Open Notes.")

    let continuation = buffer.ingestFinal("Open Notes. And then...", timestampSeconds: 2)
    expect(continuation.action == .wait)
    expect(continuation.text == "And then...")
    expect(!continuation.text.contains("Open Notes"))

    let singleWord = buffer.stop()
    expect(singleWord.action == .stopped && buffer.isEmpty)

    let openAgain = buffer.ingestFinal("Open Brave.", timestampSeconds: 3)
    expect(openAgain.action == .dispatch && openAgain.text == "Open Brave.")
    let overlapsOne = buffer.ingestFinal("Brave. And then...", timestampSeconds: 4)
    expect(overlapsOne.action == .wait)
    expect(overlapsOne.text == "And then...")
  }

  func stopAndResetClearStateAndStopPhrasesCancelEvenWhileBusy() {
    var buffer = VoiceTurnBuffer()
    let waiting = buffer.ingestFinal("And then over there you need to.", timestampSeconds: 1)
    expect(waiting.action == .wait && !buffer.isEmpty)

    let stopped = buffer.stop()
    expect(stopped.action == .stopped && stopped.turn == nil && stopped.text.isEmpty)
    expect(buffer.isEmpty && buffer.text.isEmpty && buffer.fragmentCount == 0)
    expect(buffer.snapshot == nil && buffer.safety == .nothing && !buffer.requiresReview)

    // A fresh turn starts cleanly after stop.
    let fresh = buffer.ingestFinal("say hi to him.", timestampSeconds: 2)
    expect(fresh.action == .dispatch && fresh.text == "say hi to him.")

    // Spoken stop/takeback fragments clear a pending turn even while busy.
    expect(buffer.ingestFinal("And then over there you need to.", timestampSeconds: 3).action == .wait)
    let spokenStop = buffer.ingestFinal("Never mind.", busy: true, timestampSeconds: 4)
    expect(spokenStop.action == .stopped && spokenStop.turn == nil)
    expect(buffer.isEmpty)

    expect(buffer.ingestFinal("And then over there you need to.", timestampSeconds: 5).action == .wait)
    let pleaseStop = buffer.ingestFinal("Please stop.", busy: true, timestampSeconds: 6)
    expect(pleaseStop.action == .stopped && buffer.isEmpty)

    // reset() also clears deduplication history so a previously suppressed turn can recur.
    let completed = buffer.ingestFinal("Open Brave.", timestampSeconds: 7)
    expect(completed.action == .dispatch)
    let suppressed = buffer.ingestFinal("Open Brave.", timestampSeconds: 8)
    expect(suppressed.action == .none && suppressed.duplicateSuppressed)
    buffer.reset()
    expect(buffer.isEmpty && buffer.snapshot == nil && buffer.safety == .nothing)
    let afterReset = buffer.ingestFinal("Open Brave.", timestampSeconds: 9)
    expect(afterReset.action == .dispatch && afterReset.text == "Open Brave.")
  }

  func preservesRiskyAndUncertainReviewAcrossFragments() {
    // Complete risky fragment becomes review, never dispatch.
    var buffer = VoiceTurnBuffer()
    let riskyComplete = buffer.ingestFinal("Open Terminal.", timestampSeconds: 1)
    expect(riskyComplete.action == .review && riskyComplete.requiresReview)
    expect(!riskyComplete.isSafeToDispatch && riskyComplete.isComplete)
    expectRisky(riskyComplete.safety, containing: "Terminal")
    expect(buffer.isEmpty)

    // An incomplete risky fragment waits but keeps its risky review classification.
    let incompleteRisky = buffer.ingestFinal("And then delete all the", timestampSeconds: 2)
    expect(incompleteRisky.action == .wait && !incompleteRisky.isComplete)
    expect(incompleteRisky.requiresReview && !incompleteRisky.isSafeToDispatch)
    expectRisky(incompleteRisky.safety)
    expect(incompleteRisky.text == "And then delete all the")

    // A later safe fragment cannot downgrade the earlier risk; it completes into review.
    let completedRisky = buffer.ingestFinal("old notes.", timestampSeconds: 3)
    expect(completedRisky.action == .review && completedRisky.requiresReview)
    expect(!completedRisky.isSafeToDispatch && completedRisky.isComplete)
    expectRisky(completedRisky.safety)
    expect(completedRisky.text == "And then delete all the old notes.")
    expect(buffer.isEmpty)

    // Risk formed only by joining two fragments is still detected across the boundary.
    let partial = buffer.ingestFinal("And then open", timestampSeconds: 4)
    expect(partial.action == .wait && !partial.requiresReview)
    let joinedRisk = buffer.ingestFinal("Terminal.", timestampSeconds: 5)
    expect(joinedRisk.action == .review && joinedRisk.requiresReview)
    expectRisky(joinedRisk.safety, containing: "Terminal")
    expect(joinedRisk.text == "And then open Terminal.")

    // Uncertainty is preserved while waiting and on the completed review turn.
    let uncertainPartial = buffer.ingestFinal(
      "And then over there you need to.", isUncertain: true, timestampSeconds: 6)
    expect(uncertainPartial.action == .wait && uncertainPartial.requiresReview)
    expectUncertain(uncertainPartial.safety)
    let uncertainComplete = buffer.ingestFinal("say hi to him.", timestampSeconds: 7)
    expect(uncertainComplete.action == .review && uncertainComplete.requiresReview)
    expect(!uncertainComplete.isSafeToDispatch)
    expectUncertain(uncertainComplete.safety)
    expect(uncertainComplete.text == "And then over there you need to. say hi to him.")

    let directlyUncertain = buffer.ingestFinal(
      "say hello to him.", isUncertain: true, timestampSeconds: 8)
    expect(directlyUncertain.action == .review && directlyUncertain.requiresReview)
    expectUncertain(directlyUncertain.safety)
    expect(directlyUncertain.text == "say hello to him.")
  }

  func ignoresEmptyFillersAndPlaceholdersWithoutErrors() {
    var buffer = VoiceTurnBuffer()
    for ignored in ["", "   ", "um", "uh", "[BLANK_AUDIO]"] {
      let result = buffer.ingestFinal(ignored, timestampSeconds: 1)
      expect(result.action == .none && result.turn == nil && !result.duplicateSuppressed)
    }
    expect(buffer.isEmpty)

    let waiting = buffer.ingestFinal("And then over there you need to.", timestampSeconds: 2)
    expect(waiting.action == .wait)
    let filler = buffer.ingestFinal("um", timestampSeconds: 3)
    expect(filler.action == .wait && !filler.duplicateSuppressed)
    expect(filler.text == "And then over there you need to." && filler.fragmentCount == 1)
    expect(buffer.fragmentCount == 1)
  }

  func boundsLengthAndFragmentsWithSafeReviewInsteadOfErrors() {
    let shortConfig = VoiceTurnBufferConfig(
      maxCharacters: 80, maxFragments: 2, dedupWindowSeconds: 12)
    var shortBuffer = VoiceTurnBuffer(config: shortConfig)
    expect(shortBuffer.ingestFinal("And then over there you need to.").action == .wait)

    let overflow = shortBuffer.ingestFinal(String(repeating: "x", count: 500))
    expect(overflow.action == .review && overflow.requiresReview && overflow.wasTruncated)
    expect(!overflow.isSafeToDispatch && overflow.text.count <= 80)
    expectRisky(overflow.safety)
    expect(shortBuffer.isEmpty)

    let fragmentConfig = VoiceTurnBufferConfig(maxCharacters: 1000, maxFragments: 1)
    var fragmentBuffer = VoiceTurnBuffer(config: fragmentConfig)
    expect(fragmentBuffer.ingestFinal("And then over there you need to.").action == .wait)
    let tooMany = fragmentBuffer.ingestFinal("say hi to him.")
    expect(tooMany.action == .review && tooMany.requiresReview && tooMany.wasTruncated)
    expect(!tooMany.isSafeToDispatch && tooMany.text.count <= 1000)
    expectRisky(tooMany.safety, containing: "fragments")
    expect(fragmentBuffer.isEmpty)

    // Clamping keeps hostile configuration values finite and positive.
    let clamped = VoiceTurnBufferConfig(
      maxCharacters: -10, maxFragments: 0, maxRememberedFragments: 0,
      maxRememberedWords: 0, dedupWindowSeconds: .infinity, minimumOverlapWords: 0)
    expect(clamped.maxCharacters >= 32 && clamped.maxFragments == 1)
    expect(clamped.maxRememberedFragments >= 8 && clamped.maxRememberedWords >= 32)
    expect(clamped.dedupWindowSeconds.isFinite && clamped.minimumOverlapWords == 1)
  }

  func preservesSpelledNamesVerbatimWithoutSpellingNormalization() {
    var buffer = VoiceTurnBuffer()
    let first = buffer.ingestFinal("Devansh. D-E-V-A-N-S-H. And then...", timestampSeconds: 1)
    expect(first.action == .wait)
    expect(first.text == "Devansh. D-E-V-A-N-S-H. And then...")

    let second = buffer.ingestFinal("say hi to him.", timestampSeconds: 2)
    expect(second.action == .dispatch)
    expect(second.text == "Devansh. D-E-V-A-N-S-H. And then... say hi to him.")
    expect(second.text.contains("D-E-V-A-N-S-H"))
    expect(!second.text.contains("DEVANSH"))
  }

  func all() throws {
    conversationWaitsForFinalFragmentAndNeverDispatchesOnTimeout()
    buffersIdenticallyWhileBusyAndPreservesBusyMetadata()
    deduplicatesExactAndOverlappingTranscripts()
    deduplicatesOverlapAcrossCompletedTurnsIncludingSingleWords()
    stopAndResetClearStateAndStopPhrasesCancelEvenWhileBusy()
    preservesRiskyAndUncertainReviewAcrossFragments()
    ignoresEmptyFillersAndPlaceholdersWithoutErrors()
    boundsLengthAndFragmentsWithSafeReviewInsteadOfErrors()
    preservesSpelledNamesVerbatimWithoutSpellingNormalization()
  }
}
