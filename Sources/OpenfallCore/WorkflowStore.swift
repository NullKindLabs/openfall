#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Foundation

/// A saved sequence with no approval progress. Loaded plans always start at step zero.
public struct SavedWorkflow: Identifiable, Sendable, Equatable {
  public let id: UUID
  public let name: String
  public let target: String
  public let plan: SequencePlan

  public init(id: UUID = UUID(), name: String, target: String, plan: SequencePlan) {
    self.id = id
    self.name = name
    self.target = target
    self.plan = plan
  }
}

/// Stores validated workflow definitions in a local atomic JSON file.
public struct WorkflowStore: Sendable {
  private let file: URL

  private static let supportedApps: Set<String> = [
    "Safari", "Finder", "Notes", "Calculator", "TextEdit",
  ]
  private static let supportedShortcuts: Set<String> = ["newTab", "find", "reload"]
  private static let supportedScrolls: Set<String> = ["up", "down"]
  private static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067,
    0x2068, 0x2069,
  ]

  public init(file: URL) {
    self.file = file
  }

  public func load() throws -> [SavedWorkflow] {
    try requireLocalFile()
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
      return []
    }
    guard !isDirectory.boolValue else {
      throw Problem("Saved workflows file is invalid.")
    }

    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch {
      throw Problem("Could not read saved workflows.")
    }

    let records: [WorkflowDTO]
    do {
      records = try JSONDecoder().decode([WorkflowDTO].self, from: data)
    } catch {
      throw Problem("Saved workflows file is malformed.")
    }
    return try Self.validatedWorkflows(from: records)
  }

  public func save(name: String, target: String, plan: SequencePlan) throws {
    guard plan.index == 0 else {
      throw Problem("Only fresh workflows can be saved.")
    }
    let validatedName = try Self.validatedName(name)
    let validatedTarget = try Self.validatedTarget(target)
    let validatedPlan = try Self.validatedPlan(steps: plan.steps, target: validatedTarget)

    let existing = try load()
    let newKey = Self.nameKey(validatedName)
    guard !existing.contains(where: { Self.nameKey($0.name) == newKey }) else {
      throw Problem("A workflow with that name already exists.")
    }

    let existingIDs = Set(existing.map(\.id))
    var id = UUID()
    while existingIDs.contains(id) {
      id = UUID()
    }

    var updated = existing
    updated.append(
      SavedWorkflow(
        id: id, name: validatedName, target: validatedTarget, plan: validatedPlan))
    try write(updated)
  }

  public func delete(id: UUID) throws {
    let existing = try load()
    guard let position = existing.firstIndex(where: { $0.id == id }) else {
      return
    }
    var updated = existing
    updated.remove(at: position)
    try write(updated)
  }

  private func requireLocalFile() throws {
    guard file.isFileURL else {
      throw Problem("Workflow file URL must be local.")
    }
  }

  private func write(_ workflows: [SavedWorkflow]) throws {
    try requireLocalFile()
    let records: [WorkflowDTO]
    do {
      records = try workflows.map { workflow in
        WorkflowDTO(
          id: workflow.id,
          name: workflow.name,
          target: workflow.target,
          steps: try workflow.plan.steps.map(Self.stepDTO))
      }
    } catch let problem as Problem {
      throw problem
    } catch {
      throw Problem("Could not encode workflows.")
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data: Data
    do {
      data = try encoder.encode(records)
    } catch {
      throw Problem("Could not encode workflows.")
    }

    let parent = file.deletingLastPathComponent()
    try Self.createParentIfNeeded(parent)

    let manager = FileManager.default
    let temporary = parent.appendingPathComponent(
      ".\(file.lastPathComponent).\(UUID().uuidString).tmp")
    guard
      manager.createFile(
        atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
    else {
      throw Problem("Could not save workflows.")
    }

    do {
      try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
      let status = temporary.path.withCString { source in
        file.path.withCString { destination in
          rename(source, destination)
        }
      }
      guard status == 0 else {
        throw Problem("Could not save workflows.")
      }
    } catch {
      try? manager.removeItem(at: temporary)
      if let problem = error as? Problem {
        throw problem
      }
      throw Problem("Could not save workflows.")
    }
  }

  private static func createParentIfNeeded(_ parent: URL) throws {
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    if manager.fileExists(atPath: parent.path, isDirectory: &isDirectory) {
      guard isDirectory.boolValue else {
        throw Problem("Workflow folder is invalid.")
      }
      return
    }

    var missing: [URL] = []
    var current = parent.standardizedFileURL
    while !manager.fileExists(atPath: current.path) {
      missing.append(current)
      let next = current.deletingLastPathComponent()
      if next.path == current.path { break }
      current = next
    }

    for directory in missing.reversed() {
      do {
        try manager.createDirectory(
          at: directory, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        try manager.setAttributes(
          [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      } catch {
        throw Problem("Could not create workflow folder.")
      }
    }
  }

  private static func validatedWorkflows(from records: [WorkflowDTO]) throws -> [SavedWorkflow] {
    var ids = Set<UUID>()
    var names = Set<String>()
    var workflows: [SavedWorkflow] = []
    workflows.reserveCapacity(records.count)

    for record in records {
      guard ids.insert(record.id).inserted else {
        throw Problem("Duplicate workflow ID.")
      }
      let name = try validatedName(record.name)
      guard names.insert(nameKey(name)).inserted else {
        throw Problem("Duplicate workflow name.")
      }
      let target = try validatedTarget(record.target)
      let steps = try record.steps.map { try action(from: $0) }
      let plan = try validatedPlan(steps: steps, target: target)
      workflows.append(
        SavedWorkflow(id: record.id, name: name, target: target, plan: plan))
    }
    return workflows
  }

  private static func validatedName(_ raw: String) throws -> String {
    for scalar in raw.unicodeScalars {
      if CharacterSet.controlCharacters.contains(scalar)
        || CharacterSet.newlines.contains(scalar)
        || bidiControls.contains(scalar.value)
      {
        throw Problem("Workflow name contains unsupported characters.")
      }
    }
    let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      throw Problem("Enter a workflow name.")
    }
    guard name.count <= 60 else {
      throw Problem("Workflow name must be 60 characters or fewer.")
    }
    return name
  }

  private static func nameKey(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private static func validatedTarget(_ target: String) throws -> String {
    guard supportedApps.contains(target) else {
      throw Problem("Unsupported workflow target.")
    }
    return target
  }

  private static func validatedPlan(steps: [Action], target: String) throws -> SequencePlan {
    let normalized = try steps.map { action -> Action in
      switch action {
      case .open(let app):
        guard supportedApps.contains(app) else {
          throw Problem("Unsupported app in workflow.")
        }
        return .open(app)
      case .shortcut(let name):
        guard supportedShortcuts.contains(name) else {
          throw Problem("Unsupported shortcut in workflow.")
        }
        return .shortcut(name)
      case .scroll(let direction):
        guard supportedScrolls.contains(direction) else {
          throw Problem("Unsupported scroll direction in workflow.")
        }
        return .scroll(direction)
      case .search(let query):
        return .search(try WebSearch.validatedQuery(query))
      case .click, .done, .ask:
        throw Problem("Unsupported workflow step.")
      }
    }
    return try SequencePlan.validate(steps: normalized, target: target)
  }

  private static func action(from step: StepDTO) throws -> Action {
    switch step.action {
    case "open":
      return .open(step.value)
    case "shortcut":
      return .shortcut(step.value)
    case "scroll":
      return .scroll(step.value)
    case "search":
      return .search(step.value)
    default:
      throw Problem("Unsupported workflow step.")
    }
  }

  private static func stepDTO(_ action: Action) throws -> StepDTO {
    switch action {
    case .open(let value):
      return StepDTO(action: "open", value: value)
    case .shortcut(let value):
      return StepDTO(action: "shortcut", value: value)
    case .scroll(let value):
      return StepDTO(action: "scroll", value: value)
    case .search(let value):
      return StepDTO(action: "search", value: value)
    case .click, .done, .ask:
      throw Problem("Unsupported workflow step.")
    }
  }
}

private struct StepDTO: Codable {
  let action: String
  let value: String

  private enum CodingKeys: String, CodingKey {
    case action
    case value
  }

  init(action: String, value: String) {
    self.action = action
    self.value = value
  }

  init(from decoder: Decoder) throws {
    let raw = try decoder.container(keyedBy: AnyCodingKey.self)
    let keys = Set(raw.allKeys.map(\.stringValue))
    guard keys == ["action", "value"] else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(
          codingPath: decoder.codingPath, debugDescription: "Invalid workflow step."))
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    action = try container.decode(String.self, forKey: .action)
    value = try container.decode(String.self, forKey: .value)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(action, forKey: .action)
    try container.encode(value, forKey: .value)
  }
}

private struct WorkflowDTO: Codable {
  let id: UUID
  let name: String
  let target: String
  let steps: [StepDTO]

  private enum CodingKeys: String, CodingKey {
    case id
    case name
    case target
    case steps
  }

  init(id: UUID, name: String, target: String, steps: [StepDTO]) {
    self.id = id
    self.name = name
    self.target = target
    self.steps = steps
  }

  init(from decoder: Decoder) throws {
    let raw = try decoder.container(keyedBy: AnyCodingKey.self)
    let keys = Set(raw.allKeys.map(\.stringValue))
    guard keys == ["id", "name", "target", "steps"] else {
      throw DecodingError.dataCorrupted(
        DecodingError.Context(
          codingPath: decoder.codingPath, debugDescription: "Invalid workflow record."))
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(UUID.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    target = try container.decode(String.self, forKey: .target)
    steps = try container.decode([StepDTO].self, forKey: .steps)
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encode(target, forKey: .target)
    try container.encode(steps, forKey: .steps)
  }
}

private struct AnyCodingKey: CodingKey {
  let stringValue: String
  let intValue: Int?

  init?(stringValue: String) {
    self.stringValue = stringValue
    self.intValue = nil
  }

  init?(intValue: Int) {
    self.stringValue = String(intValue)
    self.intValue = intValue
  }
}
