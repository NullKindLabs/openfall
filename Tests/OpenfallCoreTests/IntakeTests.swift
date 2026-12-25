import Foundation
import OpenfallCore

struct IntakeTests {
  private func assertBlocked(
    _ decision: InputDecision, file: StaticString = #file, line: UInt = #line
  ) {
    guard case .blocked = decision else {
      fatalError("Expected blocked decision, got \(decision)", file: file, line: line)
    }
  }

  func emitsDraftsForPartialsAndPreviewsForFinals() {
    var intake = CommandIntake()

    let first = UUID()
    expect(
      intake.receive(
        "Could you please launch Safari?", id: first, isFinal: false, busy: false)
        == .draft("Could you please launch Safari?"))
    expect(
      intake.receive(
        "Could you please launch Safari?", id: first, isFinal: true, busy: false)
        == .preview("open Safari"))

    expect(
      intake.receive(
        "Please open Safari, then launch Calculator.", id: UUID(), isFinal: true, busy: false)
        == .preview("open Safari then open Calculator"))
    expect(
      intake.receive("Open a new tab.", id: UUID(), isFinal: false, busy: false)
        == .draft("Open a new tab."))
    expect(
      intake.receive("Refresh the page", id: UUID(), isFinal: true, busy: false)
        == .preview("reload"))
  }

  func deduplicatesTerminalEventIDs() {
    var intake = CommandIntake()

    let first = UUID()
    expect(
      intake.receive("open Safari", id: first, isFinal: true, busy: false)
        == .preview("open Safari"))
    expect(intake.receive("open Safari", id: first, isFinal: false, busy: false) == .ignore)
    expect(intake.receive("open Safari", id: first, isFinal: true, busy: false) == .ignore)

    let second = UUID()
    expect(
      intake.receive(
        "Please launch Safari.", id: second, isFinal: false, busy: false)
        == .draft("Please launch Safari."))
    expect(
      intake.receive(
        "Please launch Safari.", id: second, isFinal: false, busy: false)
        == .draft("Please launch Safari."))
    expect(
      intake.receive(
        "Please launch Safari.", id: second, isFinal: true, busy: false)
        == .preview("open Safari"))
    expect(
      intake.receive(
        "Please launch Safari.", id: second, isFinal: false, busy: false) == .ignore)
    expect(
      intake.receive(
        "Please launch Safari.", id: second, isFinal: true, busy: false) == .ignore)

    let third = UUID()
    expect(
      intake.receive("open Safari", id: third, isFinal: true, busy: false)
        == .preview("open Safari"))

    supersedesDraftIDs()
  }

  func supersedesDraftIDs() {
    var intake = CommandIntake()

    let first = UUID()
    let second = UUID()
    expect(
      intake.receive("open Saf", id: first, isFinal: false, busy: false)
        == .draft("open Saf"))
    expect(
      intake.receive("open Safari", id: second, isFinal: false, busy: false)
        == .draft("open Safari"))
    expect(intake.receive("open Saf", id: first, isFinal: true, busy: false) == .ignore)
    expect(intake.receive("open Saf", id: first, isFinal: false, busy: false) == .ignore)
    expect(
      intake.receive("open Safari", id: second, isFinal: true, busy: false)
        == .preview("open Safari"))
    expect(intake.receive("open Safari", id: second, isFinal: false, busy: false) == .ignore)
    expect(intake.receive("open Safari", id: second, isFinal: true, busy: false) == .ignore)

    let third = UUID()
    let fourth = UUID()
    expect(
      intake.receive("reload", id: third, isFinal: false, busy: false) == .draft("reload"))
    expect(
      intake.receive("scroll down", id: fourth, isFinal: true, busy: false)
        == .preview("scroll down"))
    expect(intake.receive("reload", id: third, isFinal: true, busy: false) == .ignore)
    expect(intake.receive("reload", id: third, isFinal: false, busy: false) == .ignore)

    let fifth = UUID()
    let busyDraft = UUID()
    expect(
      intake.receive("new tab", id: fifth, isFinal: false, busy: false)
        == .draft("new tab"))
    expect(
      intake.receive("find", id: busyDraft, isFinal: false, busy: true) == .draft("find"))
    expect(
      intake.receive("new tab", id: fifth, isFinal: true, busy: false)
        == .preview("new tab"))

    let sixth = UUID()
    let busyStop = UUID()
    expect(
      intake.receive("reload", id: sixth, isFinal: false, busy: false) == .draft("reload"))
    expect(intake.receive("Stop!", id: busyStop, isFinal: true, busy: true) == .stop)
    expect(intake.receive("reload", id: sixth, isFinal: true, busy: false) == .ignore)
    expect(intake.receive("reload", id: sixth, isFinal: false, busy: false) == .ignore)
  }

  func ignoresBusyInputExceptFinalStop() {
    var intake = CommandIntake()

    let partial = UUID()
    expect(
      intake.receive(
        "Please launch Safari.", id: partial, isFinal: false, busy: true)
        == .draft("Please launch Safari."))
    expect(
      intake.receive(
        "Please launch Safari.", id: partial, isFinal: true, busy: false)
        == .preview("open Safari"))

    expect(intake.receive("open Safari", id: UUID(), isFinal: true, busy: true) == .ignore)
    expect(intake.receive("yes", id: UUID(), isFinal: true, busy: true) == .ignore)
    expect(
      intake.receive("stop", id: UUID(), isFinal: false, busy: true) == .draft("stop"))
    expect(
      intake.receive("Stop, please!", id: UUID(), isFinal: true, busy: true) == .stop)
  }

  func recognizesStandaloneStops() {
    let stops = [
      "stop", "Stop!", "stop.", "stop, please", "please stop", "Please stop!",
      "stop Windwake", "Stop wind wake!", "Windwake, stop", "wind wake stop",
      "stop Openfall", "Stop open fall!", "Openfall stop", "open fall stop",
      "cancel", "Cancel.", "cancel please", "Please cancel!",
      "never mind", "Never mind.", "Never mind!", "never mind, please", "Never mind please.",
    ]
    for phrase in stops {
      var intake = CommandIntake()
      expect(intake.receive(phrase, id: UUID(), isFinal: true, busy: false) == .stop)
      var busyIntake = CommandIntake()
      expect(busyIntake.receive(phrase, id: UUID(), isFinal: true, busy: true) == .stop)
    }

    var intake = CommandIntake()
    expect(
      intake.receive("stop the music", id: UUID(), isFinal: true, busy: false) != .stop)

    let stopID = UUID()
    expect(
      intake.receive("Cancel, please!", id: stopID, isFinal: true, busy: false) == .stop)
    expect(
      intake.receive("open Safari", id: stopID, isFinal: true, busy: false) == .ignore)
  }

  func blocksStandaloneApprovals() {
    let approvals = [
      "yes", "approve", "approve and run once", "run remaining steps", "confirm", "send",
      "go ahead",
    ]
    for phrase in approvals {
      var intake = CommandIntake()
      assertBlocked(intake.receive(phrase, id: UUID(), isFinal: true, busy: false))
    }

    var intake = CommandIntake()
    let id = UUID()
    assertBlocked(intake.receive("approve", id: id, isFinal: true, busy: false))
    expect(intake.receive("open Safari", id: id, isFinal: false, busy: false) == .ignore)
    expect(intake.receive("open Safari", id: id, isFinal: true, busy: false) == .ignore)
  }

  func blocksUnsafeText() {
    let unsafe = [
      "open Safari\nreload",
      "open Safari\rreload",
      "open Safari\r\nreload",
      "open Safari\u{2028}reload",
      "open Safari\u{0000}",
      "open Safari\u{0001}",
      "open Safari\u{0007}",
      "open Safari\u{001B}",
      "open Safari\u{007F}",
      "open Safari\u{200F}",
      "open Safari\u{202E}",
      "open Safari\u{2066}text\u{2069}",
    ]
    for text in unsafe {
      var intake = CommandIntake()
      assertBlocked(intake.receive(text, id: UUID(), isFinal: true, busy: false))
    }

    let limit = String(repeating: "a", count: 1000)
    var intake = CommandIntake()
    expect(
      intake.receive(limit, id: UUID(), isFinal: true, busy: false) == .preview(limit))
    assertBlocked(intake.receive(limit + "a", id: UUID(), isFinal: true, busy: false))
  }

  func normalizesSpokenCommands() {
    expect(CommandLanguage.normalize("Could you please launch Safari?") == "open Safari")
    expect(
      CommandLanguage.normalize("Please open Safari, then launch Calculator.")
        == "open Safari then open Calculator")
    expect(CommandLanguage.normalize("Open a new tab.") == "new tab")
    expect(CommandLanguage.normalize("Refresh the page") == "reload")
    expect(CommandLanguage.normalize("Please scroll down.") == "scroll down")
  }

  func preservesPayloadsUnknownAndNegatedCommands() {
    let unchanged = [
      "search for launch Safari",
      "search for Refresh the page",
      "search for please scroll down",
      "search the web for Open a new tab.",
      "click Launch Safari",
      "click Refresh the page",
      "click Open a new tab.",
      "make coffee",
      "open Terminal",
      "do not open Safari",
      "do not launch Safari",
      "don't refresh the page",
      "never scroll down",
      "please do not open Safari",
    ]
    for text in unchanged {
      expect(CommandLanguage.normalize(text) == text)
    }
  }
}
