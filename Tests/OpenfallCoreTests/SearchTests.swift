import Foundation
import OpenfallCore

struct SearchTests {
  private func json(_ object: [String: Any]) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
  }

  private func reply(_ content: String, tokens: Int? = 11) throws -> Data {
    var object: [String: Any] = [
      "choices": [["message": ["content": content]]]
    ]
    if let tokens {
      object["usage"] = ["total_tokens": tokens]
    }
    return try JSONSerialization.data(withJSONObject: object)
  }

  private func proposal(_ action: String, _ value: String, tokens: Int? = 11) throws -> Data {
    try reply(try json(["action": action, "value": value]), tokens: tokens)
  }

  private func steps(_ pairs: [(String, String)], tokens: Int? = 11) throws -> Data {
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

  func parsesLocalSearchCommands() {
    expect(localAction("search for Swift concurrency") == .search("Swift concurrency"))
    expect(localAction("Search For C++ & Swift") == .search("C++ & Swift"))
    expect(localAction("google openai") == .search("openai"))
    expect(localAction("  GOOGLE 東京  ") == .search("東京"))
    expect(localAction("search the web for Swift & SwiftUI") == .search("Swift & SwiftUI"))
    expect(localAction("Search the Web for 100% Swift") == .search("100% Swift"))

    let maxQuery = String(repeating: "q", count: 256)
    expect(localAction("google \(maxQuery)") == .search(maxQuery))
    expect(localAction("google \(maxQuery)q") == nil)

    let rejected = [
      "search for", "search for   ", "google", "google   ", "search the web for",
      "search the web for   ", "search formerly cats", "search the web forever",
      "googler cats", "searchfor cats", "search for cats\u{202E}",
      "google cats\nthen open Safari", "search for cats\u{0001}",
    ]
    for input in rejected {
      expect(localAction(input) == nil)
    }
  }

  func buildsEncodedSearchURLs() throws {
    let swift = try WebSearch.url(for: "C++ & Swift")
    expect(swift.absoluteString == "https://www.google.com/search?q=C%2B%2B%20%26%20Swift")

    let unicode = try WebSearch.url(for: "東京 café")
    expect(
      unicode.absoluteString
        == "https://www.google.com/search?q=%E6%9D%B1%E4%BA%AC%20caf%C3%A9")

    let injected = "cats&q=evil#frag"
    let injectedURL = try WebSearch.url(for: injected)
    let components = try require(URLComponents(url: injectedURL, resolvingAgainstBaseURL: false))
    expect(components.scheme == "https")
    expect(components.host == "www.google.com")
    expect(components.path == "/search")
    expect(components.fragment == nil)
    expect(components.queryItems?.count == 1)
    expect(components.queryItems?.first?.name == "q")
    expect(components.queryItems?.first?.value == injected)
    expect(!injectedURL.absoluteString.contains("&q="))
  }

  func rejectsInvalidSearchQueries() throws {
    let maxQuery = String(repeating: "a", count: 256)
    let maxURL = try WebSearch.url(for: maxQuery)
    expect(maxURL.absoluteString == "https://www.google.com/search?q=" + maxQuery)

    expect(throws: Problem.self) {
      _ = try WebSearch.url(for: maxQuery + "a")
    }
    expect(throws: Problem.self) {
      _ = try WebSearch.url(for: "")
    }

    let invalidQueries = [
      "", "   ", "line\nbreak", "tab\tbreak", "carriage\rreturn", "nul\u{0000}",
      "escape\u{001B}", "delete\u{007F}", "bidi \u{202E}override",
      "embed \u{202A}text\u{202C}", "isolate \u{2066}text\u{2069}",
    ]
    for query in invalidQueries {
      expect(throws: Problem.self) {
        _ = try WebSearch.url(for: query)
      }
    }
  }

  func decodesGoalDerivedSearchSuggestions() throws {
    let context = Context(
      goal: "Learn Swift concurrency and C++ & Swift",
      app: "Safari",
      buttons: ["Search", "Cancel"],
      history: ["Shortcut reload"])
    let (exact, tokens) = try Planner.decodeSuggestion(
      try proposal("search", "Swift concurrency"), context: context)
    assertSingle(exact, .search("Swift concurrency"))
    expect(tokens == 11)

    let (mixedCase, _) = try Planner.decodeSuggestion(
      try proposal("search", "swift CONCURRENCY"), context: context)
    assertSingle(mixedCase, .search("swift CONCURRENCY"))

    let (symbols, _) = try Planner.decodeSuggestion(
      try proposal("search", "C++ & Swift"), context: context)
    assertSingle(symbols, .search("C++ & Swift"))

    let literalContext = Context(
      goal: "Search Swift docs", app: "Safari", buttons: [], history: [])
    let (caseInsensitive, _) = try Planner.decodeSuggestion(
      try proposal("search", "swift docs"), context: literalContext)
    assertSingle(caseInsensitive, .search("swift docs"))
    for value in [".", "Swift.*", "Swift docs$", "Swift docs.*"] {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(try proposal("search", value), context: literalContext)
      }
    }

    let screenContext = Context(
      goal: "Add a bookmark",
      app: "Safari",
      buttons: ["Search for cats", "Save"],
      history: ["Search for cats"])
    for value in ["Safari", "Search for cats", "cats", "Save", "bookmark!"] {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(try proposal("search", value), context: screenContext)
      }
    }

    let maxQuery = String(repeating: "s", count: 256)
    let maxContext = Context(goal: maxQuery, app: "Safari", buttons: [], history: [])
    let (maxSuggestion, _) = try Planner.decodeSuggestion(
      try proposal("search", maxQuery), context: maxContext)
    assertSingle(maxSuggestion, .search(maxQuery))

    let tooLong = maxQuery + "s"
    let tooLongContext = Context(goal: tooLong, app: "Safari", buttons: [], history: [])
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(try proposal("search", tooLong), context: tooLongContext)
    }

    for query in ["", "   ", "line\nbreak", "query\u{202E}evil", "isolate\u{2066}query\u{2069}"] {
      let invalidContext = Context(goal: query, app: "Safari", buttons: [], history: [])
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(try proposal("search", query), context: invalidContext)
      }
    }
  }

  func parsesLocalSearchSequences() throws {
    expect(try SequencePlan.parse("google cats", target: "Finder") == nil)

    let two = try require(
      try SequencePlan.parse("search for Swift concurrency then scroll down", target: "Finder"))
    expect(two.steps == [.search("Swift concurrency"), .scroll("down")])
    expect(two.current == .search("Swift concurrency"))

    let shortcutAfterSearch = try require(
      try SequencePlan.parse("open Notes then google cats then reload", target: "Finder"))
    expect(shortcutAfterSearch.steps == [.open("Notes"), .search("cats"), .shortcut("reload")])

    let five = try require(
      try SequencePlan.parse(
        "scroll up then search the web for Swift & SwiftUI then reload then open Notes then scroll down",
        target: "Finder"))
    expect(
      five.steps == [
        .scroll("up"), .search("Swift & SwiftUI"), .shortcut("reload"), .open("Notes"),
        .scroll("down"),
      ])
  }

  func rejectsInvalidLocalSearchSequences() {
    let maxQuery = String(repeating: "q", count: 256)
    let invalid = [
      "google then reload",
      "search for then reload",
      "search for cats then then reload",
      "google cats then   ",
      "open Safari then google",
      "search for cats\u{202E} then reload",
      "google cats\u{0001} then reload",
      "google \(maxQuery)q then reload",
      "reload then google cats",
      "google cats then open Notes then reload",
      "scroll up then scroll down then google cats then reload then open Notes then scroll up",
    ]
    for input in invalid {
      expect(throws: Problem.self) {
        _ = try SequencePlan.parse(input, target: "Notes")
      }
    }
  }

  func decodesAISequenceSearchSuggestions() throws {
    let context = Context(
      goal: "Research Swift concurrency and C++ & Swift",
      app: "Finder",
      buttons: ["Search", "Cancel"],
      history: ["Shortcut reload"])
    let (two, tokens) = try Planner.decodeSuggestion(
      try steps([("search", "Swift concurrency"), ("scroll", "down")]), context: context)
    assertSequence(two, steps: [.search("Swift concurrency"), .scroll("down")])
    expect(tokens == 11)

    let (caseInsensitive, _) = try Planner.decodeSuggestion(
      try steps([("search", "swift CONCURRENCY"), ("shortcut", "reload")]), context: context)
    assertSequence(
      caseInsensitive, steps: [.search("swift CONCURRENCY"), .shortcut("reload")])

    let (five, _) = try Planner.decodeSuggestion(
      try steps([
        ("open", "Notes"), ("search", "C++ & Swift"), ("shortcut", "find"),
        ("scroll", "up"), ("open", "Safari"),
      ]), context: context)
    assertSequence(
      five,
      steps: [
        .open("Notes"), .search("C++ & Swift"), .shortcut("find"), .scroll("up"),
        .open("Safari"),
      ])
  }

  func rejectsInvalidAISequenceSearchQueries() throws {
    let context = Context(
      goal: "Research Swift concurrency and C++ & Swift",
      app: "Finder",
      buttons: ["Search cats", "Save"],
      history: ["Shortcut reload", "Open Notes"])
    let (accepted, _) = try Planner.decodeSuggestion(
      try steps([("search", "research swift"), ("scroll", "down")]), context: context)
    assertSequence(accepted, steps: [.search("research swift"), .scroll("down")])

    for query in ["Search cats", "cats", "Save", "Shortcut reload", "reload", "SwiftUI"] {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(
          try steps([("search", query), ("scroll", "down")]), context: context)
      }
    }

    // A goal substring remains valid even when it also overlaps a label or history.
    let overlapContext = Context(
      goal: "Research Swift and cats",
      app: "Finder",
      buttons: ["Research Swift", "cats"],
      history: ["Swift and cats"])
    let overlapQueries = ["Research Swift", "cats", "Swift and cats"]
    for query in overlapQueries {
      let (suggestion, _) = try Planner.decodeSuggestion(
        try steps([("search", query), ("scroll", "down")]), context: overlapContext)
      assertSequence(suggestion, steps: [.search(query), .scroll("down")])
    }

    let invalidContext = Context(
      goal: "cats\nand cats\u{202E} and \u{2066}Swift\u{2069}",
      app: "Safari",
      buttons: [],
      history: [])
    for query in ["cats\n", "cats\u{202E}", "\u{2066}Swift\u{2069}"] {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(
          try steps([("search", query), ("scroll", "down")]), context: invalidContext)
      }
    }

    let longQuery = String(repeating: "s", count: 257)
    let longContext = Context(
      goal: longQuery,
      app: "Safari",
      buttons: [],
      history: [])
    for query in ["", "   ", longQuery] {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(
          try steps([("search", query), ("scroll", "down")]), context: longContext)
      }
    }

    let wrongTargets: [[(String, String)]] = [
      [("search", "Research Swift"), ("open", "Notes"), ("shortcut", "reload")],
      [("shortcut", "reload"), ("search", "Research Swift")],
    ]
    for pairs in wrongTargets {
      let data = try steps(pairs)
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(
          data,
          context: Context(
            goal: "Research Swift and cats", app: "Finder", buttons: [], history: []))
      }
    }
  }

  func rejectsMalformedSearchSequences() throws {
    let context = Context(
      goal: "Research Swift concurrency", app: "Safari", buttons: [], history: [])

    let oneStep = try steps([("search", "Swift concurrency")])
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(oneStep, context: context)
    }

    let sixSteps = try steps([
      ("open", "Safari"), ("search", "Swift concurrency"), ("shortcut", "reload"),
      ("scroll", "down"), ("open", "Notes"), ("scroll", "up"),
    ])
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(sixSteps, context: context)
    }

    let mixed = try reply(
      try json([
        "action": "search", "value": "Swift concurrency",
        "steps": [
          ["action": "open", "value": "Safari"], ["action": "open", "value": "Calculator"],
        ],
      ]))
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(mixed, context: context)
    }

    let badStepShapes: [Data] = [
      try reply(
        try json([
          "steps": [
            ["action": "search", "value": "Swift concurrency"],
            ["action": "search", "value": "Swift concurrency", "extra": true],
          ]
        ])),
      try reply(
        try json([
          "steps": [
            ["action": "search", "value": 1],
            ["action": "scroll", "value": "down"],
          ]
        ])),
    ]
    for data in badStepShapes {
      expect(throws: Problem.self) {
        _ = try Planner.decodeSuggestion(data, context: context)
      }
    }
  }
}
