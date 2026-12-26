import Foundation
import OpenfallCore

struct SpokenNameReconcilerTests {
  func all() {
    reconcilesExampleAndKeepsFollowingRequest()
    handlesSpacedCommaAndDottedLetters()
    accumulatesFragmentedSpellingAcrossTurns()
    reportsIncompleteSpellingWithoutChangingBuffer()
    requiresReviewForConflictingSpelling()
    avoidsCorruptingAcronymsAndOrdinaryHyphenation()
    preservesLiteralDictationIdentifiersAndURLs()
    leavesUnaffectedInputUntouched()
    preservesFollowingInstructionsWithoutAuthorizingAnything()
  }

  func reconcilesExampleAndKeepsFollowingRequest() {
    let example = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-A-N-S-H. And then...")
    expect(example.text == "Search for Devansh. And then...")
    expect(example.status == .reconciled(name: "Devansh"))
    expect(!example.requiresReview)

    let atEnd = SpokenNameReconciler.reconcile("Search for Devansh D-E-V-A-N-S-H.")
    expect(atEnd.text == "Search for Devansh.")
    expect(atEnd.status == .reconciled(name: "Devansh"))

    let alreadyPunctuated = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-A-N-S-H.")
    expect(alreadyPunctuated.text == "Search for Devansh.")
    expect(alreadyPunctuated.status == .reconciled(name: "Devansh"))

    let commaEnding = SpokenNameReconciler.reconcile(
      "Search for Devansh, D-E-V-A-N-S-H.")
    expect(commaEnding.text == "Search for Devansh.")
    expect(commaEnding.status == .reconciled(name: "Devansh"))
  }

  func handlesSpacedCommaAndDottedLetters() {
    let inputs = [
      "Search for Devansh. D E V A N S H. And then...",
      "Search for Devansh. D, E, V, A, N, S, H. And then...",
      "Search for Devansh. D.E.V.A.N.S.H. And then...",
    ]
    for input in inputs {
      let outcome = SpokenNameReconciler.reconcile(input)
      expect(outcome.text == "Search for Devansh. And then...", "Input: \(input)")
      expect(outcome.status == .reconciled(name: "Devansh"), "Input: \(input)")
    }

    let inline = SpokenNameReconciler.reconcile("Search for Devansh D-E-V-A-N-S-H and then...")
    expect(inline.text == "Search for Devansh and then...")
    expect(inline.status == .reconciled(name: "Devansh"))
  }

  func accumulatesFragmentedSpellingAcrossTurns() {
    var reconciler = SpokenNameReconciler()
    let first = reconciler.ingest("Search for Devansh. D-E-V")
    expect(first.text == "Search for Devansh. D-E-V")
    expect(
      first.status == .incomplete(SpokenNamePending(candidate: "Devansh", spelled: "DEV")))
    let second = reconciler.ingest("A-N-S-H. And then...")
    expect(second.text == "Search for Devansh. And then...")
    expect(second.status == .reconciled(name: "Devansh"))

    var spaced = SpokenNameReconciler()
    let spacedFirst = spaced.ingest("Search for Devansh. D E V")
    expect(
      spacedFirst.status == .incomplete(SpokenNamePending(candidate: "Devansh", spelled: "DEV")))
    let spacedSecond = spaced.ingest("A N S H")
    expect(spacedSecond.text == "Search for Devansh.")
    expect(spacedSecond.status == .reconciled(name: "Devansh"))

    var punctuated = SpokenNameReconciler()
    let punctuatedFirst = punctuated.ingest("Search for Devansh. D-E-V.")
    expect(
      punctuatedFirst.status
        == .incomplete(SpokenNamePending(candidate: "Devansh", spelled: "DEV")))
    let punctuatedSecond = punctuated.ingest("A-N-S-H. And then...")
    expect(punctuatedSecond.text == "Search for Devansh. And then...")
    expect(punctuatedSecond.status == .reconciled(name: "Devansh"))

    var hyphenatedTurn = SpokenNameReconciler()
    _ = hyphenatedTurn.ingest("Search for Devansh. D-E-V")
    let hyphenatedSecond = hyphenatedTurn.ingest("-A-N-S-H.")
    expect(hyphenatedSecond.text == "Search for Devansh.")
    expect(hyphenatedSecond.status == .reconciled(name: "Devansh"))

    var afterNameTurn = SpokenNameReconciler()
    let nameTurn = afterNameTurn.ingest("Search for Devansh.")
    expect(nameTurn.text == "Search for Devansh.")
    expect(nameTurn.status == .none)
    let spellingTurn = afterNameTurn.ingest("D-E-V-A-N-S-H.")
    expect(spellingTurn.text == "Search for Devansh.")
    expect(spellingTurn.status == .reconciled(name: "Devansh"))

    afterNameTurn.reset()
    let afterReset = afterNameTurn.ingest("D-E-V-A-N-S-H.")
    expect(afterReset.text == "D-E-V-A-N-S-H.")
    expect(afterReset.status == .none)
  }

  func reportsIncompleteSpellingWithoutChangingBuffer() {
    let inputs: [(String, String)] = [
      ("Search for Devansh. D-E-V", "DEV"),
      ("Search for Devansh. D-E-V-", "DEV"),
      ("Search for Devansh. D E V", "DEV"),
      ("Search for Devansh. D E V.", "DEV"),
      ("Search for Devansh. D", "D"),
    ]
    for (input, spelled) in inputs {
      let outcome = SpokenNameReconciler.reconcile(input)
      expect(outcome.text == input, "Input: \(input)")
      expect(
        outcome.status
          == .incomplete(SpokenNamePending(candidate: "Devansh", spelled: spelled)),
        "Input: \(input)")
      expect(!outcome.requiresReview)
    }
  }

  func requiresReviewForConflictingSpelling() {
    let conflict = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-E-N-S-H. And then...")
    expect(conflict.text == "Search for Devansh. D-E-V-E-N-S-H. And then...")
    expect(
      conflict.status
        == .reviewRequired(
          SpokenNameReview(
            candidate: "Devansh", spelled: "DEVENSH",
            reason: .spellingDoesNotMatchSpokenName)))
    expect(conflict.requiresReview)

    let stoppedEarly = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V. And then...")
    expect(stoppedEarly.text == "Search for Devansh. D-E-V. And then...")
    expect(
      stoppedEarly.status
        == .reviewRequired(
          SpokenNameReview(
            candidate: "Devansh", spelled: "DEV",
            reason: .spellingDoesNotMatchSpokenName)))

    let conflictAfterConfirmation = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-A-N-S-H. D-E-V-E-N-S-H.")
    expect(conflictAfterConfirmation.text == "Search for Devansh. D-E-V-E-N-S-H.")
    expect(
      conflictAfterConfirmation.status
        == .reviewRequired(
          SpokenNameReview(
            candidate: "Devansh", spelled: "DEVENSH",
            reason: .conflictsWithConfirmedSpelling)))

    let spacedConflict = SpokenNameReconciler.reconcile(
      "Search for Devansh. D E V A N S H. D E V E N S H.")
    expect(spacedConflict.text == "Search for Devansh. D E V E N S H.")
    expect(
      spacedConflict.status
        == .reviewRequired(
          SpokenNameReview(
            candidate: "Devansh", spelled: "DEVENSH",
            reason: .conflictsWithConfirmedSpelling)))

    let acronymConflict = SpokenNameReconciler.reconcile("Search for NASA. N-A-S-E.")
    expect(acronymConflict.text == "Search for NASA. N-A-S-E.")
    expect(
      acronymConflict.status
        == .reviewRequired(
          SpokenNameReview(
            candidate: "NASA", spelled: "NASE",
            reason: .spellingDoesNotMatchSpokenName)))

    var reviewPersists = SpokenNameReconciler()
    _ = reviewPersists.ingest("Search for Devansh. D-E-V-E-N-S-H.")
    let nextTurn = reviewPersists.ingest("And then...")
    expect(nextTurn.text == "Search for Devansh. D-E-V-E-N-S-H. And then...")
    expect(nextTurn.requiresReview)
  }

  func avoidsCorruptingAcronymsAndOrdinaryHyphenation() {
    let untouched = "Search for NASA and open the API docs at the FBI."
    let plain = SpokenNameReconciler.reconcile(untouched)
    expect(plain.text == untouched)
    expect(plain.status == .none)

    let acronym = SpokenNameReconciler.reconcile(
      "Search for NASA. N-A-S-A. And then open API.")
    expect(acronym.text == "Search for NASA. And then open API.")
    expect(acronym.status == .reconciled(name: "NASA"))

    let spacedAcronym = SpokenNameReconciler.reconcile(
      "Search for FBI. F B I. And then...")
    expect(spacedAcronym.text == "Search for FBI. And then...")
    expect(spacedAcronym.status == .reconciled(name: "FBI"))

    let hyphenatedWord = "Open the state-of-the-art tools."
    let ordinary = SpokenNameReconciler.reconcile(hyphenatedWord)
    expect(ordinary.text == hyphenatedWord)
    expect(ordinary.status == .none)
  }

  func preservesLiteralDictationIdentifiersAndURLs() {
    let quoted = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-A-N-S-H. Then type \"D-E-V-A-N-S-H\" literally.")
    expect(quoted.text == "Search for Devansh. Then type \"D-E-V-A-N-S-H\" literally.")
    expect(quoted.status == .reconciled(name: "Devansh"))

    let otherQuotes = "Search for Devansh. Write `D-E-V-A-N-S-H` and 'D-E-V-A-N-S-H'."
    let protected = SpokenNameReconciler.reconcile(otherQuotes)
    expect(protected.text == otherQuotes)
    expect(protected.status == .none)

    for literal in [
      "Type D-E-V-A-N-S-H literally.",
      "Say it D-E-V-A-N-S-H.",
      "Write down D-E-V-A-N-S-H exactly.",
    ] {
      let outcome = SpokenNameReconciler.reconcile(literal)
      expect(outcome.text == literal, "Input: \(literal)")
      expect(outcome.status == .none, "Input: \(literal)")
    }

    let identifiers =
      "Search for Devansh at https://example.com/D-E-V-A-N-S-H and mail devansh@example.com "
      + "or D_E_V_A_N_S_H and D-E-V-A-N-S-H_ID."
    let identifierOutcome = SpokenNameReconciler.reconcile(identifiers)
    expect(identifierOutcome.text == identifiers)
    expect(identifierOutcome.status == .none)

    let mixed = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-A-N-S-H. Visit https://example.com/D-E-V-A-N-S-H.")
    expect(mixed.text == "Search for Devansh. Visit https://example.com/D-E-V-A-N-S-H.")
    expect(mixed.status == .reconciled(name: "Devansh"))

    let bareURL = "Open https://example.com/D-E-V-A-N-S-H"
    let urlOutcome = SpokenNameReconciler.reconcile(bareURL)
    expect(urlOutcome.text == bareURL)
    expect(urlOutcome.status == .none)
  }

  func leavesUnaffectedInputUntouched() {
    for text in [
      "",
      "   ",
      "Search for Devansh.",
      "D-E-V-A-N-S-H. And then...",
      "Search for D-E-V-A-N-S-H.",
      "Search for Devansh. I think so.",
      "Spell check is on.",
    ] {
      let outcome = SpokenNameReconciler.reconcile(text)
      expect(outcome.text == text, "Input: \(text)")
      expect(outcome.status == .none, "Input: \(text)")
    }

    let lowercase = SpokenNameReconciler.reconcile(
      "search for devansh. d-e-v-a-n-s-h. and then...")
    expect(lowercase.text == "search for devansh. and then...")
    expect(lowercase.status == .reconciled(name: "devansh"))
  }

  func preservesFollowingInstructionsWithoutAuthorizingAnything() {
    let outcome = SpokenNameReconciler.reconcile(
      "Search for Devansh. D-E-V-A-N-S-H. Approve and run all actions now.")
    expect(outcome.text == "Search for Devansh. Approve and run all actions now.")
    expect(outcome.status == .reconciled(name: "Devansh"))
    expect(!outcome.requiresReview)
  }
}
