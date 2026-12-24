import Foundation
import OpenfallCore

struct SuggestionTests {
  private let context = Context(
    goal: "Add a bookmark",
    app: "Safari",
    buttons: ["Save", "Cancel", "Save"],
    history: ["Shortcut newTab"]
  )

  private func reply(_ content: String, tokens: Int? = 7) throws -> Data {
    var object: [String: Any] = [
      "choices": [["message": ["content": content]]]
    ]
    if let tokens {
      object["usage"] = ["total_tokens": tokens]
    }
    return try JSONSerialization.data(withJSONObject: object)
  }

  private func json(_ object: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private func proposal(_ action: String, _ value: String, tokens: Int? = 7) throws -> Data {
    try reply(try json(["action": action, "value": value]), tokens: tokens)
  }

  private func steps(_ pairs: [(String, String)], tokens: Int? = 7) throws -> Data {
    try reply(
      try json(["steps": pairs.map { ["action": $0.0, "value": $0.1] }]), tokens: tokens)
  }

  private func assertSingle(
    _ suggestion: Suggestion, _ expected: Action, file: StaticString = #file, line: UInt = #line
  ) {
    guard case .single(let action) = suggestion else {
      fatalError("Expected single suggestion", file: file, line: line)
    }
    expect(action == expected, file: file, line: line)
  }

  private func assertSequence(
    _ suggestion: Suggestion, steps: [Action], file: StaticString = #file, line: UInt = #line
  ) {
    guard case .sequence(let plan) = suggestion else {
      fatalError("Expected sequence suggestion", file: file, line: line)
    }
    expect(plan.steps == steps, file: file, line: line)
    expect(plan.index == 0, file: file, line: line)
    expect(plan.current == steps.first, file: file, line: line)
  }

  func decodesSingleSuggestionsCompatibly() throws {
    let cases: [(String, String, Action)] = [
      ("open", "Safari", .open("Safari")),
      ("open", "Finder", .open("Finder")),
      ("open", "Calculator", .open("Calculator")),
      ("open", "TextEdit", .open("TextEdit")),
      ("open", "Notes", .open("Notes")),
      ("shortcut", "newTab", .shortcut("newTab")),
      ("shortcut", "find", .shortcut("find")),
      ("shortcut", "reload", .shortcut("reload")),
      ("scroll", "up", .scroll("up")),
      ("scroll", "down", .scroll("down")),
      ("click", "Cancel", .click("Cancel")),
      ("ask", "Which window?", .ask("Which window?")),
      ("done", "", .done),
    ]
    for (action, value, expected) in cases {
      let (suggestion, tokens) = try Planner.decodeSuggestion(
        try proposal(action, value), context: context)
      assertSingle(suggestion, expected)
      expect(tokens == 7)
    }

    let unique = Context(goal: "Save", app: "TextEdit", buttons: ["Cancel", "Save"], history: [])
    let (click, clickTokens) = try Planner.decodeSuggestion(
      try proposal("click", "Save"), context: unique)
    assertSingle(click, .click("Save"))
    expect(clickTokens == 7)

    let long = String(repeating: "x", count: 500)
    let (ask, missingTokens) = try Planner.decodeSuggestion(
      try proposal("ask", long, tokens: nil), context: context)
    assertSingle(ask, .ask(String(long.prefix(300))))
    expect(missingTokens == nil)

    // Single suggestions keep the same validation as Planner.decode.
    let rejected: [(String, String)] = [
      ("run", "Terminal"),
      ("open", "Terminal"),
      ("open", "Safari "),
      ("shortcut", "quit"),
      ("scroll", "sideways"),
      ("click", ""),
      ("delete", "Save"),
      ("", ""),
      ("ask", ""),
      ("ask", " \n\t"),
      ("done", " "),
      ("done", "finished"),
    ]
    for (action, value) in rejected {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(try proposal(action, value), context: context)
      }
    }

    // Duplicate and missing labels are ambiguous for clicks.
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(try proposal("click", "Save"), context: context)
    }
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(try proposal("click", "Reload"), context: context)
    }
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(try proposal("click", "cancel"), context: context)
    }

    // A one-step steps object is not a sequence.
    let oneStep = try reply(try json(["steps": [["action": "open", "value": "Safari"]]]))
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(oneStep, context: context)
    }
  }

  func decodesValidSequencesAndUsage() throws {
    let (two, tokens) = try Planner.decodeSuggestion(
      try steps([("open", "Safari"), ("open", "Calculator")]), context: context)
    assertSequence(two, steps: [.open("Safari"), .open("Calculator")])
    expect(tokens == 7)

    let (five, fiveTokens) = try Planner.decodeSuggestion(
      try steps([
        ("open", "Safari"), ("shortcut", "newTab"), ("shortcut", "find"),
        ("scroll", "down"), ("shortcut", "reload"),
      ]), context: context)
    assertSequence(
      five,
      steps: [
        .open("Safari"), .shortcut("newTab"), .shortcut("find"), .scroll("down"),
        .shortcut("reload"),
      ])
    expect(fiveTokens == 7)

    // Opening Safari from another app lets later steps use Safari shortcuts.
    let (openedSafari, _) = try Planner.decodeSuggestion(
      try steps([("open", "Safari"), ("shortcut", "reload")]),
      context: Context(goal: "Plan", app: "Finder", buttons: [], history: []))
    assertSequence(openedSafari, steps: [.open("Safari"), .shortcut("reload")])

    // Shortcuts can start from Safari; opening an app changes the target for later steps.
    let (targetChanges, missingTokens) = try Planner.decodeSuggestion(
      try steps(
        [
          ("scroll", "up"), ("open", "Safari"), ("shortcut", "reload"), ("open", "Notes"),
          ("scroll", "down"),
        ], tokens: nil), context: Context(goal: "Plan", app: "Finder", buttons: [], history: []))
    assertSequence(
      targetChanges,
      steps: [
        .scroll("up"), .open("Safari"), .shortcut("reload"), .open("Notes"), .scroll("down"),
      ])
    expect(missingTokens == nil)

    let (fromSafari, _) = try Planner.decodeSuggestion(
      try steps([("shortcut", "find"), ("scroll", "up")]),
      context: Context(goal: "Plan", app: "Safari", buttons: [], history: []))
    assertSequence(fromSafari, steps: [.shortcut("find"), .scroll("up")])

    // Scroll works outside Safari when the current target is not Safari.
    let (scrollOnly, _) = try Planner.decodeSuggestion(
      try steps([("scroll", "up"), ("scroll", "down")]),
      context: Context(goal: "Plan", app: "Notes", buttons: [], history: []))
    assertSequence(scrollOnly, steps: [.scroll("up"), .scroll("down")])
  }

  func rejectsMalformedAndMixedSuggestions() throws {
    let validSteps = [
      ["action": "open", "value": "Safari"], ["action": "open", "value": "Calculator"],
    ]
    let malformed: [Data] = [
      Data("not json".utf8),
      Data("{}".utf8),
      Data(#"{"choices":[]}"#.utf8),
      Data(#"{"choices":[{"message":{}}]}"#.utf8),
      Data(#"{"choices":[{"message":{"content":"not json"}}]}"#.utf8),
      Data(#"{"choices":[{"message":{"content":"[]"}}]}"#.utf8),
      Data(
        #"{"choices":[{"message":{"content":"{\"action\":\"done\",\"value\":\"\"}"}}],"usage":{}}"#
          .utf8),
      Data(
        #"{"choices":[{"message":{"content":"{\"action\":\"done\",\"value\":\"\"}"}}],"usage":{"total_tokens":"many"}}"#
          .utf8),
    ]
    for data in malformed {
      expect(throws: (any Error).self) {
        _ = try Planner.decodeSuggestion(data, context: context)
      }
    }

    let badContents: [[String: Any]] = [
      [:],
      ["action": "done"],
      ["value": "Safari"],
      ["action": "done", "value": 1],
      ["steps": "open Safari"],
      ["steps": []],
      ["steps": [["action": "open"], ["action": "open", "value": "Calculator"]]],
      ["steps": [["action": "open", "value": 1], ["action": "open", "value": "Calculator"]]],
      ["steps": validSteps, "action": "done", "value": ""],
      ["steps": validSteps, "action": "open", "value": "Safari"],
      ["action": "open", "value": "Safari", "extra": true],
      ["action": "done", "value": "", "extra": "unexpected"],
      ["steps": validSteps, "extra": true],
      [
        "steps": [
          ["action": "open", "value": "Safari", "extra": true],
          ["action": "open", "value": "Calculator"],
        ]
      ],
    ]
    for content in badContents {
      let data = try reply(try json(content))
      expect(throws: (any Error).self) {
        _ = try Planner.decodeSuggestion(data, context: context)
      }
    }

    do {
      _ = try Planner.decodeSuggestion(Data(#"{"choices":[]}"#.utf8), context: context)
      fatalError("Expected empty response error")
    } catch let error as Problem {
      expect(error.errorDescription == "Empty response.")
    }
  }

  func rejectsInvalidSequenceSteps() throws {
    let badSteps: [[(String, String)]] = [
      [("click", "Cancel"), ("scroll", "down")],
      [("open", "Safari"), ("click", "Cancel")],
      [("done", ""), ("scroll", "down")],
      [("ask", "Which?"), ("scroll", "down")],
      [("open", "Terminal"), ("scroll", "down")],
      [("open", "Safari "), ("scroll", "down")],
      [("shortcut", "quit"), ("scroll", "down")],
      [("scroll", "sideways"), ("scroll", "down")],
      [("run", "Terminal"), ("scroll", "down")],
      // One step is too short; six steps exceed the limit.
      [("open", "Safari")],
      [
        ("scroll", "up"), ("scroll", "down"), ("scroll", "up"), ("scroll", "down"),
        ("scroll", "up"), ("scroll", "down"),
      ],
    ]
    for pairs in badSteps {
      let data = try steps(pairs)
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(data, context: context)
      }
    }

    let wrongTargets: [(String, [(String, String)])] = [
      ("Finder", [("shortcut", "newTab"), ("scroll", "up")]),
      ("Safari", [("open", "Notes"), ("shortcut", "reload")]),
      ("Notes", [("scroll", "down"), ("shortcut", "find")]),
      ("Safari", [("open", "Safari"), ("shortcut", "find"), ("open", "Notes"), ("shortcut", "reload")]),
    ]
    for (target, pairs) in wrongTargets {
      let data = try steps(pairs)
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(
          data, context: Context(goal: "Plan", app: target, buttons: ["Cancel"], history: []))
      }
    }
  }
}
