import Foundation
import OpenfallCore

struct WorkflowTests {
  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OpenfallWorkflowTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makePlan(_ input: String, target: String) throws -> SequencePlan {
    try require(try SequencePlan.parse(input, target: target))
  }

  private func reply(_ content: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "choices": [["message": ["content": content]]]
    ])
  }

  private func steps(_ pairs: [(String, String)]) throws -> Data {
    let object: [String: Any] = [
      "steps": pairs.map { ["action": $0.0, "value": $0.1] }
    ]
    let content = String(
      decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    return try reply(content)
  }

  func roundTripsThroughNewStore() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let store = WorkflowStore(file: file)
    expect(try store.load().isEmpty)

    let plan = try makePlan("open Safari then reload then scroll down", target: "Finder")
    try store.save(name: "Research", target: "Finder", plan: plan)

    let first = try WorkflowStore(file: file).load()
    let second = try WorkflowStore(file: file).load()
    expect(first == second)
    expect(first.count == 1)
    let workflow = try require(first.first)
    expect(workflow.name == "Research")
    expect(workflow.target == "Finder")
    expect(workflow.plan == plan)
    expect(workflow.plan.steps == [.open("Safari"), .shortcut("reload"), .scroll("down")])
    expect(workflow.plan.index == 0)
    expect(workflow.plan.current == .open("Safari"))

    try WorkflowStore(file: file).delete(id: workflow.id)
    expect(try WorkflowStore(file: file).load().isEmpty)
  }

  func preservesLiteralThenInAISearchQueries() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")

    let context = Context(
      goal: "Research cats then dogs and Swift", app: "Finder", buttons: [], history: [])
    let (suggestion, _) = try Planner.decodeSuggestion(
      try steps([("search", "cats then dogs"), ("scroll", "down")]), context: context)
    guard case .sequence(let plan) = suggestion else {
      fatalError("Expected sequence suggestion")
    }
    expect(plan.steps == [.search("cats then dogs"), .scroll("down")])

    try WorkflowStore(file: file).save(name: "AI research", target: "Finder", plan: plan)
    let loaded = try WorkflowStore(file: file).load()
    expect(loaded.count == 1)
    let workflow = try require(loaded.first)
    expect(workflow.plan == plan)
    expect(workflow.plan.steps == [.search("cats then dogs"), .scroll("down")])
    expect(workflow.plan.current == .search("cats then dogs"))
  }

  func preservesOrderingAndDeletesByID() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let store = WorkflowStore(file: file)
    let plan = try makePlan("open Safari then reload", target: "Finder")

    try store.save(name: "First", target: "Finder", plan: plan)
    try store.save(name: "Second", target: "Finder", plan: plan)
    try store.save(name: "Third", target: "Finder", plan: plan)

    let loaded = try WorkflowStore(file: file).load()
    expect(loaded.map(\.name) == ["First", "Second", "Third"])

    try WorkflowStore(file: file).delete(id: loaded[1].id)
    let remaining = try WorkflowStore(file: file).load()
    expect(remaining.map(\.name) == ["First", "Third"])
    expect(remaining[0].id == loaded[0].id)
    expect(remaining[1].id == loaded[2].id)
  }

  func rejectsInvalidAndDuplicateNames() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let store = WorkflowStore(file: file)
    let plan = try makePlan("open Safari then reload", target: "Finder")

    for name in ["", "   ", "\n", "bad\nname", "bad\tname", "bad\u{0001}name", "bad\u{0000}name"] {
      expect(throws: Problem.self) {
        try store.save(name: name, target: "Finder", plan: plan)
      }
    }
    expect(try store.load().isEmpty)

    let maxName = String(repeating: "a", count: 60)
    try store.save(name: maxName, target: "Finder", plan: plan)
    expect(try store.load().map(\.name) == [maxName])

    expect(throws: Problem.self) {
      try store.save(name: maxName + "a", target: "Finder", plan: plan)
    }

    expect(throws: Problem.self) {
      try store.save(name: "  \(maxName.uppercased())  ", target: "Finder", plan: plan)
    }
    expect(throws: Problem.self) {
      try WorkflowStore(file: file).save(name: "  \(maxName)  ", target: "Finder", plan: plan)
    }
    expect(try WorkflowStore(file: file).load().count == 1)

    try WorkflowStore(file: file).save(name: "  Saved Trip  ", target: "Finder", plan: plan)
    expect(throws: Problem.self) {
      try WorkflowStore(file: file).save(name: "saved trip", target: "Finder", plan: plan)
    }
    let names = try WorkflowStore(file: file).load().map(\.name)
    expect(names.count == 2)
    expect(names.contains("Saved Trip"))
  }

  func rejectsBadTargetsAndProgressedPlans() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let store = WorkflowStore(file: file)
    let plan = try makePlan("open Safari then reload", target: "Finder")

    for target in ["Terminal", "", "  "] {
      expect(throws: Problem.self) {
        try store.save(name: "Bad target", target: target, plan: plan)
      }
    }
    expect(try store.load().isEmpty)

    var progressed = try makePlan("open Safari then reload then scroll up", target: "Finder")
    try progressed.advance(after: .open("Safari"))
    expect(throws: Problem.self) {
      try store.save(name: "Progressed", target: "Finder", plan: progressed)
    }
    expect(try store.load().isEmpty)

    var finished = try makePlan("open Safari then reload", target: "Finder")
    try finished.advance(after: .open("Safari"))
    try finished.advance(after: .shortcut("reload"))
    expect(throws: Problem.self) {
      try store.save(name: "Finished", target: "Finder", plan: finished)
    }
    expect(try store.load().isEmpty)
  }

  func rejectsCorruptAndInvalidSavedData() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")

    let corrupt = Data("not a workflow file {\"workflows\": [".utf8)
    try corrupt.write(to: file)
    let corruptStore = WorkflowStore(file: file)
    expect(throws: (any Error).self) {
      _ = try corruptStore.load()
    }
    let plan = try makePlan("open Safari then reload", target: "Finder")
    expect(throws: (any Error).self) {
      try corruptStore.save(name: "Replacement", target: "Finder", plan: plan)
    }
    expect(try Data(contentsOf: file) == corrupt)

    let invalidFile = directory.appendingPathComponent("invalid-app.json")
    let invalidStore = WorkflowStore(file: invalidFile)
    let calculatorPlan = try makePlan("open Safari then open Calculator", target: "Finder")
    try invalidStore.save(name: "Calculator flow", target: "Finder", plan: calculatorPlan)
    let raw = try String(contentsOf: invalidFile, encoding: .utf8)
    expect(raw.contains("Calculator"))
    let tampered = raw.replacingOccurrences(of: "Calculator", with: "Terminal")
    expect(tampered != raw)
    try tampered.write(to: invalidFile, atomically: true, encoding: .utf8)
    expect(throws: Problem.self) {
      _ = try WorkflowStore(file: invalidFile).load()
    }
  }
}
