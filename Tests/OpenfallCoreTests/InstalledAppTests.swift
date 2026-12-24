import Foundation
import OpenfallCore

struct InstalledAppTests {
  private func reply(_ content: String, tokens: Int? = 9) throws -> Data {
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

  private func proposal(_ action: String, _ value: String, tokens: Int? = 9) throws -> Data {
    try reply(try json(["action": action, "value": value]), tokens: tokens)
  }

  private func steps(_ pairs: [(String, String)], tokens: Int? = 9) throws -> Data {
    try reply(
      try json(["steps": pairs.map { ["action": $0.0, "value": $0.1] }]), tokens: tokens)
  }

  func opensInstalledAppsLocally() {
    expect(localAction("open Brave Browser") == nil)
    expect(localAction("open Brave Browser", installedApps: []) == nil)
    expect(
      localAction("open Brave Browser", installedApps: ["Brave Browser"])
        == .open("Brave Browser"))
    expect(
      localAction("  OPEN   brave browser \n", installedApps: ["Brave Browser"])
        == .open("Brave Browser"))
    expect(
      localAction("open Brave Browser", installedApps: ["Slack", "Brave Browser"])
        == .open("Brave Browser"))
    expect(
      localAction("open Slack", installedApps: ["Brave Browser", "Slack"]) == .open("Slack"))
    expect(
      localAction("open Safari", installedApps: ["Brave Browser", "Slack"]) == .open("Safari"))

    let rejected = [
      "open not Brave Browser",
      "do not open Brave Browser",
      "don't open Brave Browser",
      "open Brave Browser --args",
      "open Brave Browser and Notes",
      "open Brave Browser and Slack",
      "open Brave Browser then reload",
      "open Brave Browser; reload",
      "open Brave Browser\nreload",
      "open /Applications/Brave Browser.app",
      "open Brave Browser.app",
      "open ../Brave Browser",
      "open Unknown App",
      "open Terminal",
    ]
    for input in rejected {
      expect(localAction(input, installedApps: ["Brave Browser", "Slack"]) == nil)
    }
  }

  func parsesInstalledAppSequences() throws {
    let installed = ["Brave Browser", "Slack"]
    expect(throws: Problem.self) {
      _ = try SequencePlan.parse("open Brave Browser then scroll down", target: "Finder")
    }

    let brave = try require(
      try SequencePlan.parse(
        "open Brave Browser then scroll down", target: "Finder", installedApps: installed))
    expect(brave.steps == [.open("Brave Browser"), .scroll("down")])
    expect(brave.index == 0)
    expect(brave.current == .open("Brave Browser"))

    let multi = try require(
      try SequencePlan.parse(
        "open Brave Browser then open Slack then open Safari then reload",
        target: "Finder", installedApps: installed))
    expect(
      multi.steps == [
        .open("Brave Browser"), .open("Slack"), .open("Safari"), .shortcut("reload"),
      ])
    expect(multi.index == 0)
    expect(multi.current == .open("Brave Browser"))

    expect(throws: Problem.self) {
      _ = try SequencePlan.parse(
        "open Brave Browser then reload", target: "Safari", installedApps: installed)
    }

    for input in [
      "open Unknown App then scroll down",
      "open /Applications/Brave Browser.app then scroll down",
      "open Brave Browser and Slack then scroll down",
      "open not Brave Browser then scroll down",
    ] {
      expect(throws: Problem.self) {
        _ = try SequencePlan.parse(input, target: "Finder", installedApps: installed)
      }
    }
  }

  func reviewsOnlyMentionedLaunchApps() throws {
    let context = Context(
      goal: "Open Brave Browser and add a bookmark",
      app: "Finder",
      buttons: ["Slack", "Save"],
      history: ["Open Slack"],
      installedApps: ["Brave Browser", "Slack", "Zoom"])

    let object = try require(
      try JSONSerialization.jsonObject(with: Data(context.json.utf8)) as? [String: Any])
    expect(object["launchApps"] as? [String] == ["Brave Browser"])
    expect(object["installedApps"] == nil)

    let caseInsensitive = Context(
      goal: "please open brave browser", app: "Finder", buttons: [], history: [],
      installedApps: ["Brave Browser", "Slack"])
    let lowercaseObject = try require(
      try JSONSerialization.jsonObject(with: Data(caseInsensitive.json.utf8)) as? [String: Any])
    expect(lowercaseObject["launchApps"] as? [String] == ["Brave Browser"])

    let noMention = Context(
      goal: "Add a bookmark",
      app: "Finder",
      buttons: ["Brave Browser"],
      history: ["Open Brave Browser"],
      installedApps: ["Brave Browser", "Slack"])
    let noMentionObject = try require(
      try JSONSerialization.jsonObject(with: Data(noMention.json.utf8)) as? [String: Any])
    expect(noMentionObject["launchApps"] == nil)
    expect(noMentionObject["installedApps"] == nil)

    let request = try Planner.request(
      context, key: "test-key", provider: .console, sessionID: UUID())
    let body = try require(request.httpBody)
    let requestJSON = try require(
      try JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try require(requestJSON["messages"] as? [[String: String]])
    let content = try require(messages[1]["content"])
    let contentJSON = try require(
      try JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
    expect(contentJSON["launchApps"] as? [String] == ["Brave Browser"])
    expect(contentJSON["installedApps"] == nil)
    expect(!content.contains("Zoom"))
  }

  func decodesOnlyReviewedInstalledApps() throws {
    let context = Context(
      goal: "Open Brave Browser and add a bookmark",
      app: "Finder",
      buttons: [],
      history: [],
      installedApps: ["Brave Browser", "Slack"])

    let (action, tokens) = try Planner.decode(
      try proposal("open", "Brave Browser"), context: context)
    expect(action == .open("Brave Browser"))
    expect(tokens == 9)

    for app in ["Slack", "Terminal", "brave browser", "Brave Browser.app"] {
      expect(throws: Problem.self) {
        _ = try Planner.decode(try proposal("open", app), context: context)
      }
    }

    let (suggestion, suggestionTokens) = try Planner.decodeSuggestion(
      try steps([("open", "Brave Browser"), ("scroll", "down")]), context: context)
    guard case .sequence(let plan) = suggestion else {
      fatalError("Expected sequence suggestion")
    }
    expect(plan.steps == [.open("Brave Browser"), .scroll("down")])
    expect(suggestionTokens == 9)
    expect(throws: Problem.self) {
      _ = try Planner.decodeSuggestion(
        try steps([("open", "Slack"), ("scroll", "down")]), context: context)
    }

    let notInstalled = Context(
      goal: "Open Brave Browser", app: "Finder", buttons: [], history: [])
    expect(throws: Problem.self) {
      _ = try Planner.decode(try proposal("open", "Brave Browser"), context: notInstalled)
    }
  }

  func keepsInstalledAppsOutOfLaunchBatches() throws {
    let installed = ["Brave Browser", "Slack"]
    var dynamicOnly = try require(
      try SequencePlan.parse(
        "open Brave Browser then open Slack", target: "Finder", installedApps: installed))
    expect(dynamicOnly.steps == [.open("Brave Browser"), .open("Slack")])
    expect(!dynamicOnly.canRunRemainingLaunches)
    expect(throws: Problem.self) {
      try dynamicOnly.recordLaunch(.open("Brave Browser"))
    }
    expect(dynamicOnly.index == 0)
    expect(dynamicOnly.current == .open("Brave Browser"))

    var mixed = try require(
      try SequencePlan.parse(
        "open Safari then open Brave Browser", target: "Finder", installedApps: installed))
    expect(!mixed.canRunRemainingLaunches)
    try mixed.recordLaunch(.open("Safari"))
    expect(mixed.current == .open("Brave Browser"))
    expect(!mixed.canRunRemainingLaunches)
    expect(throws: Problem.self) {
      try mixed.recordLaunch(.open("Brave Browser"))
    }
  }
}
