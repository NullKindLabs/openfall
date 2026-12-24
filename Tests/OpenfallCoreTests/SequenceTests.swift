import OpenfallCore

struct SequenceTests {
  func parsesSupportedSequences() throws {
    expect(try SequencePlan.parse("open Safari", target: "Finder") == nil)
    expect(try SequencePlan.parse("reload", target: "Safari") == nil)
    expect(try SequencePlan.parse("", target: "Safari") == nil)
    expect(try SequencePlan.parse("open Safari and reload", target: "Safari") == nil)
    expect(try SequencePlan.parse("open Safari, reload", target: "Safari") == nil)

    let basic = try require(try SequencePlan.parse("open Safari then reload", target: "Finder"))
    expect(basic.steps == [.open("Safari"), .shortcut("reload")])
    expect(basic.index == 0)
    expect(basic.current == .open("Safari"))

    let mixed = try require(
      try SequencePlan.parse("OPEN Safari, and then New Tab then SCROLL Down", target: "Notes"))
    expect(mixed.steps == [.open("Safari"), .shortcut("newTab"), .scroll("down")])
    expect(mixed.index == 0)
    expect(mixed.current == .open("Safari"))

    let fromSafari = try require(
      try SequencePlan.parse("  find  and then  scroll up  ", target: "Safari"))
    expect(fromSafari.steps == [.shortcut("find"), .scroll("up")])

    let comma = try require(
      try SequencePlan.parse("open Calculator, then scroll down", target: "Finder"))
    expect(comma.steps == [.open("Calculator"), .scroll("down")])

    let targetChanges = try require(
      try SequencePlan.parse(
        "scroll up then open Safari and then reload then find then new tab", target: "Notes"))
    expect(
      targetChanges.steps == [
        .scroll("up"), .open("Safari"), .shortcut("reload"), .shortcut("find"),
        .shortcut("newTab"),
      ])
    expect(targetChanges.index == 0)
    expect(targetChanges.current == .scroll("up"))
  }

  func rejectsMalformedAndUnsupportedSequences() throws {
    let invalid = [
      "then reload",
      "open Safari then",
      "open Safari then then reload",
      "open Safari then   ",
      "open Safari then open Terminal",
      "open Safari then click Save",
      "click Save then reload",
      "open Safari then done",
      "open Safari then ask what now",
      "open Safari then open Safari --args",
      "open Safari then reload then find then new tab then scroll up then scroll down",
    ]
    for input in invalid {
      expect(throws: Problem.self) {
        _ = try SequencePlan.parse(input, target: "Safari")
      }
    }

    let badTargets: [(String, String)] = [
      ("new tab then reload", "Finder"),
      ("reload then open Safari", "Notes"),
      ("open Safari then open Notes then reload", "Safari"),
    ]
    for (input, target) in badTargets {
      expect(throws: Problem.self) {
        _ = try SequencePlan.parse(input, target: target)
      }
    }

    let scrollOutsideSafari = try require(
      try SequencePlan.parse("scroll up then scroll down", target: "Notes"))
    expect(scrollOutsideSafari.steps == [.scroll("up"), .scroll("down")])
  }

  func advancesOneStepAtATime() throws {
    var plan = try require(
      try SequencePlan.parse("open Safari then reload then scroll up", target: "Finder"))
    expect(plan.steps == [.open("Safari"), .shortcut("reload"), .scroll("up")])
    expect(plan.index == 0)
    expect(plan.current == .open("Safari"))

    expect(throws: Problem.self) {
      try plan.advance(after: .open("Finder"))
    }
    expect(plan.index == 0)
    expect(plan.current == .open("Safari"))

    try plan.advance(after: .open("Safari"))
    expect(plan.index == 1)
    expect(plan.current == .shortcut("reload"))

    expect(throws: Problem.self) {
      try plan.advance(after: .scroll("up"))
    }
    expect(plan.index == 1)
    expect(plan.current == .shortcut("reload"))

    try plan.advance(after: .shortcut("reload"))
    expect(plan.index == 2)
    expect(plan.current == .scroll("up"))

    try plan.advance(after: .scroll("up"))
    expect(plan.index == 3)
    expect(plan.current == nil)

    expect(throws: Problem.self) {
      try plan.advance(after: .scroll("up"))
    }
    expect(plan.index == 3)
    expect(plan.current == nil)
  }
}
