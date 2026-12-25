import Foundation
import OpenfallCore

struct PlannerTests {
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

  private func proposal(_ action: String, _ value: String) throws -> Data {
    try reply(
      try String(
        decoding: JSONSerialization.data(withJSONObject: [
          "action": action, "value": value,
        ]), as: UTF8.self))
  }

  func requestContract() throws {
    let request = try Planner.request(
      context, key: "test-key", provider: .console, sessionID: UUID())
    let id = UUID()
    let go = try Planner.request(context, key: "test-key", provider: .go, sessionID: id)
    expect(go.url?.absoluteString == "https://opencode.ai/inference/go/openai/v1/chat/completions")
    expect(go.value(forHTTPHeaderField: "x-opencode-session") == id.uuidString)
    expect(go.value(forHTTPHeaderField: "User-Agent") == ProviderClientIdentity.userAgent)
    expect(go.value(forHTTPHeaderField: "User-Agent") == "Windwake/0.2")
    let goBody = try require(go.httpBody)
    let goJSON = try require(try JSONSerialization.jsonObject(with: goBody) as? [String: Any])
    expect(goJSON["model"] as? String == "deepseek-v4.1-flash")
    expect(goJSON["reasoning_effort"] as? String == "max")
    let url = try require(request.url)
    expect(url.absoluteString == "https://opencode.ai/inference/openai/v1/chat/completions")
    expect(request.httpMethod == "POST")
    expect(request.timeoutInterval == 60)
    expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")

    let body = try require(request.httpBody)
    let json = try require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    expect(json["model"] as? String == "deepseek-v4.1-flash")
    expect(json["model"] as? String != "deepseek-v4.1-flash-fast")
    expect(json["reasoning_effort"] as? String == "max")
    expect(json["max_tokens"] as? Int == 2048)

    let messages = try require(json["messages"] as? [[String: String]])
    expect(messages.count == 2)
    expect(messages[0]["role"] == "system")
    expect(messages[0]["content"] == Planner.instructions)
    expect(messages[1]["role"] == "user")
    expect(messages[1]["content"] == context.json)
    expect(messages[1]["content"]?.contains("Add a bookmark") == true)
  }

  func requestRejectsEmptyKey() {
    expect(throws: Problem.self) {
      _ = try Planner.request(context, key: "", provider: .go, sessionID: UUID())
    }
  }

  func decodesValidActionsAndTokens() throws {
    let cases: [(String, String, Action)] = [
      ("open", "Safari", .open("Safari")),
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
      let (decoded, tokens) = try Planner.decode(try proposal(action, value), context: context)
      expect(decoded == expected)
      expect(tokens == 7)
    }
    expect(Action.shortcut("newTab").description == "Shortcut ⌘T (New Tab)")
    expect(Action.shortcut("find").description == "Shortcut ⌘F (Find)")
    expect(Action.shortcut("reload").description == "Shortcut ⌘R (Reload)")
  }

  func handlesMissingUsageAndLongAsk() throws {
    let message = String(repeating: "x", count: 500)
    let content = try String(
      decoding: JSONSerialization.data(withJSONObject: [
        "action": "ask", "value": message,
      ]), as: UTF8.self)
    let (action, tokens) = try Planner.decode(try reply(content, tokens: nil), context: context)
    expect(action == .ask(String(message.prefix(300))))
    expect(tokens == nil)
  }

  func rejectsUnknownActions() throws {
    let bad: [(String, String)] = [
      ("run", "Terminal"),
      ("open", "Terminal"),
      ("open", "Safari "),
      ("shortcut", "quit"),
      ("scroll", "sideways"),
      ("click", ""),
      ("delete", "Save"),
      ("", ""),
    ]
    for (action, value) in bad {
      let data = try proposal(action, value)
      expect(throws: Problem.self) {
        _ = try Planner.decode(data, context: context)
      }
    }
  }

  func rejectsInvalidClicks() throws {
    // "Save" is listed twice, so it is ambiguous.
    expect(throws: Problem.self) {
      _ = try Planner.decode(try proposal("click", "Save"), context: context)
    }
    // "Reload" is not in the listed buttons.
    expect(throws: Problem.self) {
      _ = try Planner.decode(try proposal("click", "Reload"), context: context)
    }
    // Matching is exact, not case-insensitive.
    expect(throws: Problem.self) {
      _ = try Planner.decode(try proposal("click", "cancel"), context: context)
    }
  }

  func rejectsMalformedReplies() throws {
    let malformed: [Data] = [
      Data("not json".utf8),
      Data("{}".utf8),
      Data(#"{"choices":[]}"#.utf8),
      Data(#"{"choices":[{"message":{}}]}"#.utf8),
      Data(#"{"choices":[{"message":{"content":"not json"}}]}"#.utf8),
      Data(#"{"choices":[{"message":{"content":"{}"}}]}"#.utf8),
      Data(#"{"choices":[{"message":{"content":"{\"action\":\"done\"}"}}]}"#.utf8),
      Data(#"{"choices":[{"message":{"content":"{\"action\":\"done\",\"value\":1}"}}]}"#.utf8),
      Data(
        #"{"choices":[{"message":{"content":"{\"action\":\"click\",\"value\":\"Cancel\"}"}}],"usage":{}}"#
          .utf8),
      Data(
        #"{"choices":[{"message":{"content":"{\"action\":\"done\",\"value\":\"\"}"}}],"usage":{"total_tokens":"many"}}"#
          .utf8),
    ]
    for data in malformed {
      expect(throws: (any Error).self) {
        _ = try Planner.decode(data, context: context)
      }
    }
    // Missing choices reports the empty response problem.
    do {
      _ = try Planner.decode(Data(#"{"choices":[]}"#.utf8), context: context)
      fatalError("Expected empty response error")
    } catch let error as Problem {
      expect(error.errorDescription == "Empty response.")
    }
  }
}
