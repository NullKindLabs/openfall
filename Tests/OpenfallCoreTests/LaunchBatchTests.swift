import OpenfallCore

struct LaunchBatchTests {
  func singleRemainingLaunchCannotBatch() throws {
    var plan = try require(try SequencePlan.parse("open Safari then open Notes", target: "Finder"))
    expect(plan.canRunRemainingLaunches)
    try plan.recordLaunch(.open("Safari"))
    expect(plan.index == 1)
    expect(plan.current == .open("Notes"))
    expect(!plan.canRunRemainingLaunches)

    try plan.recordLaunch(.open("Notes"))
    expect(plan.index == 2)
    expect(plan.current == nil)
    expect(!plan.canRunRemainingLaunches)
  }

  func mixedPlansBatchOnlyRemainingLaunches() throws {
    var allLaunches = try require(
      try SequencePlan.parse("open Safari then open Finder then open Notes", target: "Notes"))
    expect(allLaunches.canRunRemainingLaunches)
    try allLaunches.recordLaunch(.open("Safari"))
    expect(allLaunches.canRunRemainingLaunches)
    try allLaunches.recordLaunch(.open("Finder"))
    expect(!allLaunches.canRunRemainingLaunches)

    var afterShortcut = try require(
      try SequencePlan.parse("reload then open Safari then open Notes", target: "Safari"))
    expect(!afterShortcut.canRunRemainingLaunches)
    expect(throws: Problem.self) {
      try afterShortcut.recordLaunch(.shortcut("reload"))
    }
    expect(afterShortcut.index == 0)
    try afterShortcut.advance(after: .shortcut("reload"))
    expect(afterShortcut.index == 1)
    expect(afterShortcut.canRunRemainingLaunches)
    try afterShortcut.recordLaunch(.open("Safari"))
    expect(afterShortcut.current == .open("Notes"))
    expect(!afterShortcut.canRunRemainingLaunches)
    try afterShortcut.recordLaunch(.open("Notes"))
    expect(afterShortcut.current == nil)

    var trailingShortcut = try require(
      try SequencePlan.parse(
        "open Safari then open Notes then open Safari then reload", target: "Finder"))
    expect(!trailingShortcut.canRunRemainingLaunches)
    try trailingShortcut.recordLaunch(.open("Safari"))
    expect(trailingShortcut.current == .open("Notes"))
    expect(!trailingShortcut.canRunRemainingLaunches)

    var trailingScroll = try require(
      try SequencePlan.parse("open Safari then scroll up then open Notes", target: "Finder"))
    expect(!trailingScroll.canRunRemainingLaunches)
    try trailingScroll.recordLaunch(.open("Safari"))
    expect(trailingScroll.current == .scroll("up"))
    expect(!trailingScroll.canRunRemainingLaunches)
  }

  func rejectsMismatchedLaunch() throws {
    var plan = try require(try SequencePlan.parse("open Safari then open Notes", target: "Finder"))
    expect(throws: Problem.self) {
      try plan.recordLaunch(.open("Finder"))
    }
    expect(plan.index == 0)
    expect(plan.current == .open("Safari"))

    try plan.recordLaunch(.open("Safari"))
    expect(throws: Problem.self) {
      try plan.recordLaunch(.open("Safari"))
    }
    expect(plan.index == 1)
    expect(plan.current == .open("Notes"))
  }

  func rejectsNonLaunchActions() throws {
    var plan = try require(try SequencePlan.parse("open Safari then open Notes", target: "Finder"))
    let actions: [Action] = [
      .shortcut("reload"), .scroll("up"), .click("Save"), .done, .ask("Continue?"),
    ]
    for action in actions {
      expect(throws: Problem.self) {
        try plan.recordLaunch(action)
      }
      expect(plan.index == 0)
      expect(plan.current == .open("Safari"))
    }
  }

  func rejectsUnsupportedAppLaunches() throws {
    var plan = try require(try SequencePlan.parse("open Safari then open Notes", target: "Finder"))
    for app in ["Terminal", "safari", "Notes ", "", "Open Safari"] {
      expect(throws: Problem.self) {
        try plan.recordLaunch(.open(app))
      }
      expect(plan.index == 0)
      expect(plan.current == .open("Safari"))
    }

    for app in ["Safari", "Finder", "Notes", "TextEdit", "Calculator"] {
      var pair = try require(
        try SequencePlan.parse("open Safari then open \(app)", target: "Finder"))
      try pair.recordLaunch(.open("Safari"))
      try pair.recordLaunch(.open(app))
      expect(pair.current == nil)
      expect(!pair.canRunRemainingLaunches)
    }
  }

  func searchBlocksLaunchBatchingUntilApproved() throws {
    var leadingSearch = try require(
      try SequencePlan.parse("google Swift then open Safari then open Notes", target: "Finder"))
    expect(
      leadingSearch.steps == [.search("Swift"), .open("Safari"), .open("Notes")])
    expect(!leadingSearch.canRunRemainingLaunches)
    expect(throws: Problem.self) {
      try leadingSearch.recordLaunch(.search("Swift"))
    }
    expect(leadingSearch.index == 0)
    try leadingSearch.advance(after: .search("Swift"))
    expect(leadingSearch.canRunRemainingLaunches)
    try leadingSearch.recordLaunch(.open("Safari"))
    expect(!leadingSearch.canRunRemainingLaunches)
    try leadingSearch.recordLaunch(.open("Notes"))
    expect(leadingSearch.current == nil)

    var trailingSearch = try require(
      try SequencePlan.parse("open Safari then open Notes then google Swift", target: "Finder"))
    expect(!trailingSearch.canRunRemainingLaunches)
    try trailingSearch.recordLaunch(.open("Safari"))
    expect(trailingSearch.current == .open("Notes"))
    expect(!trailingSearch.canRunRemainingLaunches)
    try trailingSearch.recordLaunch(.open("Notes"))
    expect(trailingSearch.current == .search("Swift"))
    expect(!trailingSearch.canRunRemainingLaunches)
    try trailingSearch.advance(after: .search("Swift"))
    expect(trailingSearch.current == nil)

    var middleSearch = try require(
      try SequencePlan.parse("open Safari then google Swift then open Notes", target: "Finder"))
    expect(!middleSearch.canRunRemainingLaunches)
    try middleSearch.recordLaunch(.open("Safari"))
    expect(middleSearch.current == .search("Swift"))
    expect(!middleSearch.canRunRemainingLaunches)
    expect(throws: Problem.self) {
      try middleSearch.recordLaunch(.search("Swift"))
    }
    try middleSearch.advance(after: .search("Swift"))
    expect(middleSearch.current == .open("Notes"))
    expect(!middleSearch.canRunRemainingLaunches)
  }

  func handlesCompletePlan() throws {
    var plan = try require(try SequencePlan.parse("open Safari then open Notes", target: "Finder"))
    try plan.recordLaunch(.open("Safari"))
    try plan.recordLaunch(.open("Notes"))
    expect(plan.index == 2)
    expect(plan.current == nil)
    expect(!plan.canRunRemainingLaunches)

    expect(throws: Problem.self) {
      try plan.recordLaunch(.open("Notes"))
    }
    expect(plan.index == 2)
    expect(plan.current == nil)
    expect(!plan.canRunRemainingLaunches)
  }
}
