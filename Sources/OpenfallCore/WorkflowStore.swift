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

/// Stores validated workflow definitions and quicklinks in a local atomic JSON file.
///
/// The legacy `load()`, `save(name:target:plan:)` and `delete(id:)` API is preserved for existing
/// callers. New automation uses `loadLibrary()`, `save(_:)`, quicklink and share methods. Files are
/// upgraded from the legacy array format on the next write; legacy arrays remain readable.
public struct WorkflowStore: Sendable {
  private let file: URL

  static let supportedApps: Set<String> = [
    "Safari", "Finder", "Notes", "Calculator", "TextEdit",
  ]
  static let supportedShortcuts: Set<String> = ["newTab", "find", "reload"]
  static let supportedScrolls: Set<String> = ["up", "down"]

  public init(file: URL) {
    self.file = file
  }

  public func load() throws -> [SavedWorkflow] {
    let library = try loadLibrary()
    return library.workflows.compactMap { Self.savedWorkflow(from: $0) }
  }

  /// Adds a legacy sequence workflow. New code may prefer `save(_:)` with a `WorkflowDefinition`.
  public func save(name: String, target: String, plan: SequencePlan) throws {
    guard plan.index == 0 else {
      throw Problem("Only fresh workflows can be saved.")
    }
    let validatedName = try WorkflowValidation.workflowName(name)
    guard Self.supportedApps.contains(target) else {
      throw Problem("Unsupported workflow target.")
    }
    let validatedPlan = try Self.legacyValidatedPlan(steps: plan.steps, target: target)
    let actions = try Self.legacyActions(from: validatedPlan.steps)

    var library = try loadLibrary()
    let newKey = WorkflowValidation.nameKey(validatedName)
    guard !library.workflows.contains(where: {
      WorkflowValidation.nameKey($0.name) == newKey
    }) else {
      throw Problem("A workflow with that name already exists.")
    }

    let existingIDs = Set(library.workflows.map(\.id))
    var id = UUID()
    while existingIDs.contains(id) {
      id = UUID()
    }
    let now = Date()
    let workflow = try Self.legacyDefinition(
      id: id, name: validatedName, target: target, actions: actions, createdAt: now, updatedAt: now)
    library.workflows.append(workflow)
    try write(library)
  }

  public func loadLibrary() throws -> WorkflowLibrary {
    try requireLocalFile()
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
      return WorkflowLibrary()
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
    return try WorkflowCoding.decodeLibrary(data)
  }

  /// Inserts or replaces a workflow after validating the whole resulting library.
  public func save(_ workflow: WorkflowDefinition) throws {
    let validated = try workflow.validated()
    var library = try loadLibrary()
    if let index = library.workflows.firstIndex(where: { $0.id == validated.id }) {
      library.workflows[index] = validated
    } else {
      library.workflows.append(validated)
    }
    try write(library)
  }

  public func delete(id: UUID) throws {
    try deleteWorkflow(id: id)
  }

  public func deleteWorkflow(id: UUID) throws {
    var library = try loadLibrary()
    guard let position = library.workflows.firstIndex(where: { $0.id == id }) else {
      return
    }
    library.workflows.remove(at: position)
    library.quicklinks.removeAll {
      if case .workflow(let target) = $0.action { return target == id }
      return false
    }
    try write(library)
  }

  public func saveQuicklink(_ quicklink: Quicklink) throws {
    let validated = try quicklink.validated()
    var library = try loadLibrary()
    if let index = library.quicklinks.firstIndex(where: { $0.id == validated.id }) {
      library.quicklinks[index] = validated
    } else {
      library.quicklinks.append(validated)
    }
    try write(library)
  }

  public func deleteQuicklink(id: UUID) throws {
    var library = try loadLibrary()
    guard let position = library.quicklinks.firstIndex(where: { $0.id == id }) else {
      return
    }
    library.quicklinks.remove(at: position)
    try write(library)
  }

  public func saveLibrary(_ library: WorkflowLibrary) throws {
    let validated = try library.validated()
    try write(validated)
  }

  /// Reviews an imported workflow. It stays disabled until enabled separately.
  @discardableResult
  public func reviewImportedWorkflow(id: UUID, at: Date = Date()) throws -> WorkflowDefinition {
    var library = try loadLibrary()
    guard let index = library.workflows.firstIndex(where: { $0.id == id }) else {
      throw Problem("Workflow not found.")
    }
    if library.workflows[index].trust == .untrustedImport {
      library.workflows[index].trust = .reviewedImport
      library.workflows[index].isEnabled = false
      library.workflows[index].updatedAt = at
      try write(library)
    }
    return library.workflows[index]
  }

  @discardableResult
  public func setWorkflowEnabled(id: UUID, enabled: Bool, at: Date = Date()) throws
    -> WorkflowDefinition
  {
    var library = try loadLibrary()
    guard let index = library.workflows.firstIndex(where: { $0.id == id }) else {
      throw Problem("Workflow not found.")
    }
    if enabled, library.workflows[index].trust == .untrustedImport {
      throw Problem("Review this imported workflow before enabling it.")
    }
    library.workflows[index].isEnabled = enabled
    library.workflows[index].updatedAt = at
    try write(library)
    return library.workflows[index]
  }

  @discardableResult
  public func reviewImportedQuicklink(id: UUID, at: Date = Date()) throws -> Quicklink {
    var library = try loadLibrary()
    guard let index = library.quicklinks.firstIndex(where: { $0.id == id }) else {
      throw Problem("Quicklink not found.")
    }
    if library.quicklinks[index].trust == .untrustedImport {
      library.quicklinks[index].trust = .reviewedImport
      library.quicklinks[index].isEnabled = false
      library.quicklinks[index].updatedAt = at
      try write(library)
    }
    return library.quicklinks[index]
  }

  @discardableResult
  public func setQuicklinkEnabled(id: UUID, enabled: Bool, at: Date = Date()) throws -> Quicklink {
    var library = try loadLibrary()
    guard let index = library.quicklinks.firstIndex(where: { $0.id == id }) else {
      throw Problem("Quicklink not found.")
    }
    if enabled, library.quicklinks[index].trust == .untrustedImport {
      throw Problem("Review this imported quicklink before enabling it.")
    }
    library.quicklinks[index].isEnabled = enabled
    library.quicklinks[index].updatedAt = at
    try write(library)
    return library.quicklinks[index]
  }

  /// Exports reviewed/local definitions as a share document. Sensitive parameter defaults are
  /// stripped; triggers are omitted unless `includeTriggers` is true.
  public func exportShare(
    workflowIDs: [UUID]? = nil,
    includeQuicklinks: Bool = false,
    includeTriggers: Bool = false,
    now: Date = Date()
  ) throws -> Data {
    let library = try loadLibrary()
    return try WorkflowShareCodec.export(
      library: library, workflowIDs: workflowIDs, includeQuicklinks: includeQuicklinks,
      includeTriggers: includeTriggers, now: now)
  }

  /// Parses and validates an untrusted share against the current library without writing it.
  public func importShare(_ data: Data, now: Date = Date()) throws -> WorkflowImportPreview {
    let preview = try WorkflowShareCodec.decodeImport(data: data, now: now)
    let current = try loadLibrary()
    var merged = current
    merged.workflows += preview.workflows
    merged.quicklinks += preview.quicklinks
    _ = try merged.validated()
    return preview
  }

  /// Adds a previewed import as untrusted and disabled records. They never run until reviewed and
  /// explicitly enabled.
  @discardableResult
  public func applyImport(_ preview: WorkflowImportPreview, at: Date = Date()) throws
    -> WorkflowImportResult
  {
    var library = try loadLibrary()
    let workflows = preview.workflows.map { workflow in
      WorkflowDefinition(
        id: workflow.id, name: workflow.name, target: workflow.target, actions: workflow.actions,
        parameters: workflow.parameters, voiceAliases: workflow.voiceAliases,
        triggers: workflow.triggers, notifications: workflow.notifications, isEnabled: false,
        trust: .untrustedImport, createdAt: workflow.createdAt, updatedAt: at)
    }
    let quicklinks = preview.quicklinks.map { quicklink in
      Quicklink(
        id: quicklink.id, name: quicklink.name, phrase: quicklink.phrase, action: quicklink.action,
        isEnabled: false, trust: .untrustedImport, createdAt: quicklink.createdAt, updatedAt: at)
    }
    library.workflows += workflows
    library.quicklinks += quicklinks
    let validated = try library.validated()
    try write(validated)
    return WorkflowImportResult(
      workflowIDs: workflows.map(\.id), quicklinkIDs: quicklinks.map(\.id))
  }

  // MARK: Legacy conversion

  static func legacyDefinition(
    id: UUID,
    name: String,
    target: String,
    actions: [WorkflowAction],
    createdAt: Date,
    updatedAt: Date
  ) throws -> WorkflowDefinition {
    let validatedName = try WorkflowValidation.workflowName(name)
    guard supportedApps.contains(target) else {
      throw Problem("Unsupported workflow target.")
    }
    guard (2...5).contains(actions.count) else {
      throw Problem("Saved workflow must have 2 to 5 steps.")
    }
    let steps = try Self.legacySteps(from: actions)
    _ = try SequencePlan.validate(steps: steps, target: target)
    let definition = WorkflowDefinition(
      id: id, name: validatedName, target: target, actions: actions, parameters: [],
      voiceAliases: [], triggers: [], notifications: .onFailure, isEnabled: true, trust: .local,
      createdAt: createdAt, updatedAt: updatedAt)
    return try definition.validated()
  }

  private static func legacyValidatedPlan(steps: [Action], target: String) throws -> SequencePlan {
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

  private static func legacyActions(from steps: [Action]) throws -> [WorkflowAction] {
    try steps.map { action in
      switch action {
      case .open(let app): return .openApp(app)
      case .shortcut(let name): return .shortcut(name)
      case .scroll(let direction): return .scroll(direction)
      case .search(let query): return .search(query)
      case .click, .done, .ask: throw Problem("Unsupported workflow step.")
      }
    }
  }

  private static func legacySteps(from actions: [WorkflowAction]) throws -> [Action] {
    try actions.map { action in
      switch action {
      case .openApp(let app):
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
      default:
        throw Problem("Unsupported workflow step.")
      }
    }
  }

  private static func savedWorkflow(from workflow: WorkflowDefinition) -> SavedWorkflow? {
    guard supportedApps.contains(workflow.target) else { return nil }
    let steps = try? Self.legacySteps(from: workflow.actions)
    guard let steps, let plan = try? SequencePlan.validate(steps: steps, target: workflow.target)
    else { return nil }
    return SavedWorkflow(id: workflow.id, name: workflow.name, target: workflow.target, plan: plan)
  }

  // MARK: File IO

  private func requireLocalFile() throws {
    guard file.isFileURL else {
      throw Problem("Workflow file URL must be local.")
    }
  }

  private func write(_ library: WorkflowLibrary) throws {
    try requireLocalFile()
    let data = try WorkflowCoding.encodeLibrary(library)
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
}
