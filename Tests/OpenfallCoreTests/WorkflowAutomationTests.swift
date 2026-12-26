import Foundation
import OpenfallCore

/// Offline fixtures for Watch & Learn, quicklinks, deterministic replay, imports/exports and
/// scheduling. Register with `try await WorkflowAutomationTests().all()` in main.swift.
@MainActor
struct WorkflowAutomationTests {
  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OpenfallWorkflowAutomationTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
  }

  private func date(
    _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0
  ) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.timeZone = TimeZone(identifier: "UTC")
    return utcCalendar().date(from: components)!
  }

  private func screen(
    app: String = "Notes", controls: [ScreenControl], isBrowser: Bool = false
  ) -> ScreenState {
    ScreenState(
      app: app, window: "Window", isBrowser: isBrowser,
      lines: controls.map { .control($0) })
  }

  private func button(_ id: Int, _ label: String) -> ScreenControl {
    ScreenControl(id: id, kind: .button, label: label)
  }

  private func field(_ id: Int, _ label: String, value: String = "", isSecure: Bool = false)
    -> ScreenControl
  {
    ScreenControl(id: id, kind: .field, label: label, value: value, isSecure: isSecure)
  }

  private func workflow(
    name: String = "Test flow",
    target: String = "Notes",
    actions: [WorkflowAction],
    parameters: [WorkflowParameter] = [],
    aliases: [String] = [],
    triggers: [WorkflowTrigger] = [],
    notifications: WorkflowNotificationPreference = .onFailure,
    enabled: Bool = true,
    trust: WorkflowTrust = .local,
    createdAt: Date = Date(timeIntervalSince1970: 1_000),
    updatedAt: Date? = nil
  ) -> WorkflowDefinition {
    WorkflowDefinition(
      id: UUID(), name: name, target: target, actions: actions, parameters: parameters,
      voiceAliases: aliases, triggers: triggers, notifications: notifications, isEnabled: enabled,
      trust: trust, createdAt: createdAt, updatedAt: updatedAt ?? createdAt)
  }

  // MARK: Store, validation, import/export

  func storeRoundTripsExtendedDefinitionsAndQuicklinks() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let store = WorkflowStore(file: file)

    let definition = try workflow(
      name: "Morning notes",
      actions: [.search("{{query}}"), .click(label: "Details", kind: .button)],
      parameters: [
        WorkflowParameter(
          key: "query", label: "Search query", kind: .text, defaultValue: "cats",
          isRequired: true, maxLength: 120)
      ],
      aliases: ["morning research"],
      triggers: [
        .schedule(.daily(hour: 9, minute: 0, timeZone: "UTC")),
        .clipboardChange(explicitOptIn: true),
      ],
      notifications: .always,
      createdAt: date(2026, 1, 1), updatedAt: date(2026, 1, 2)
    ).validated()
    try store.save(definition)

    let quicklink = try Quicklink(
      name: "Research link", phrase: "open research", action: .workflow(definition.id)
    ).validated()
    try store.saveQuicklink(quicklink)

    let loaded = try WorkflowStore(file: file).loadLibrary()
    expect(loaded.workflows == [definition])
    expect(loaded.quicklinks == [quicklink])
    expect(try WorkflowStore(file: file).load().isEmpty)

    try WorkflowStore(file: file).setWorkflowEnabled(id: definition.id, enabled: false)
    var afterDisable = try WorkflowStore(file: file).loadLibrary()
    expect(afterDisable.workflows[0].isEnabled == false)

    try WorkflowStore(file: file).setWorkflowEnabled(id: definition.id, enabled: true)
    try WorkflowStore(file: file).deleteWorkflow(id: definition.id)
    let afterDelete = try WorkflowStore(file: file).loadLibrary()
    expect(afterDelete.workflows.isEmpty)
    expect(afterDelete.quicklinks.isEmpty)
  }

  func legacyArrayFilesLoadAndUpgrade() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let id = UUID()
    let legacy = """
      [{"id":"\(id.uuidString)","name":"Old flow","target":"Finder","steps":[{"action":"open","value":"Safari"},{"action":"scroll","value":"down"}]}]
      """
    try Data(legacy.utf8).write(to: file)
    let store = WorkflowStore(file: file)
    let saved = try store.load()
    expect(saved.count == 1)
    expect(saved[0].id == id)
    expect(saved[0].name == "Old flow")
    expect(saved[0].plan.steps == [.open("Safari"), .scroll("down")])
    expect(saved[0].plan.index == 0)

    let plan = try require(try SequencePlan.parse("open Safari then reload", target: "Finder"))
    try store.save(name: "Second flow", target: "Finder", plan: plan)
    let library = try store.loadLibrary()
    expect(library.workflows.map(\.name) == ["Old flow", "Second flow"])
    expect(try store.load().map(\.name) == ["Old flow", "Second flow"])
  }

  func validationRejectsUnsafeDefinitionsAndTriggers() throws {
    func expectInvalid(_ candidate: WorkflowDefinition) {
      expect(throws: Problem.self) { _ = try candidate.validated() }
    }
    expectInvalid(workflow(target: "Terminal", actions: [.openApp("Safari")]))
    expectInvalid(workflow(actions: [.openApp("1Password")]))
    expectInvalid(workflow(actions: [.openApp("bash")]))
    expectInvalid(workflow(actions: []))
    expectInvalid(workflow(actions: Array(repeating: .scroll("down"), count: 31)))
    expectInvalid(workflow(actions: [.click(label: "Details", kind: .button)], triggers: [.clipboardChange(explicitOptIn: false)]))
    expectInvalid(workflow(actions: [.scroll("down")], triggers: [.fileFolder(path: "relative/path", changes: [.modified])]))
    expectInvalid(workflow(actions: [.scroll("down")], triggers: [.fileFolder(path: "/", changes: [.modified])]))
    expectInvalid(workflow(actions: [.scroll("down")], triggers: [.schedule(.daily(hour: 25, minute: 0, timeZone: nil))]))
    expectInvalid(workflow(actions: [.scroll("down")], triggers: [.schedule(.interval(seconds: 5))]))
    expectInvalid(workflow(actions: [.scroll("down")], triggers: [.schedule(.daily(hour: 9, minute: 0, timeZone: "Not/AZone"))]))
    expectInvalid(workflow(actions: [.search("{{query}}")], parameters: [
      WorkflowParameter(key: "query", label: "Query", defaultValue: "secret", isSensitive: true)
    ]))
    expectInvalid(workflow(actions: [.search("{{missing}}")]))
    expectInvalid(workflow(actions: [.search("{{query}}")], parameters: [
      WorkflowParameter(key: "query", label: "Query"),
      WorkflowParameter(key: "query", label: "Again"),
    ]))
    expectInvalid(workflow(actions: [.type(label: "Password", kind: .field, value: "x", submit: false)]))
    expectInvalid(workflow(actions: [.scroll("down")], aliases: ["new tab"]))
    expectInvalid(workflow(actions: [.scroll("down")], aliases: ["same", " Same "]))
    expectInvalid(workflow(actions: [.scroll("down")], notifications: .onFailure, enabled: true, trust: .untrustedImport))
    expectInvalid(workflow(actions: [.openURL(URL(string: "file:///etc/passwd")!)]))

    var quicklink = Quicklink(
      name: "Bad link", phrase: "bad link", action: .workflow(UUID()))
    _ = try quicklink.validated()
    quicklink.phrase = "reload"
    expect(throws: Problem.self) { _ = try quicklink.validated() }
    let badURL = Quicklink(
      name: "Bad URL", phrase: "bad url", action: .url(URL(string: "javascript:alert(1)")!))
    expect(throws: Problem.self) { _ = try badURL.validated() }

    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkflowStore(file: directory.appendingPathComponent("workflows.json"))
    let missingReference = Quicklink(
      name: "Orphan", phrase: "orphan phrase", action: .workflow(UUID()))
    expect(throws: Problem.self) { try store.saveQuicklink(missingReference) }

    var duplicateA = workflow(name: "Same", actions: [.scroll("down")])
    duplicateA = try duplicateA.validated()
    var duplicateB = workflow(name: " same ", actions: [.scroll("down")])
    duplicateB = try duplicateB.validated()
    expect(throws: Problem.self) {
      _ = try WorkflowLibrary(workflows: [duplicateA, duplicateB]).validated()
    }
    var disabled = try workflow(name: "Disabled", actions: [.scroll("down")], enabled: false).validated()
    let trusted = try workflow(name: "Trusted", actions: [.scroll("down")]).validated()
    expect(disabled.isRunnable == false)
    expect(trusted.isRunnable)
    disabled.isEnabled = true
    expect(try disabled.validated().isRunnable)
  }

  func shareRoundTripKeepsImportsUntrustedAndReviewedGate() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let sourceFile = directory.appendingPathComponent("source.json")
    let destinationFile = directory.appendingPathComponent("destination.json")
    let source = WorkflowStore(file: sourceFile)
    let destination = WorkflowStore(file: destinationFile)

    var sourceWorkflow = try workflow(
      name: "Share me",
      actions: [.click(label: "Details", kind: .button)],
      parameters: [WorkflowParameter(key: "query", label: "Query", defaultValue: "cats")],
      aliases: ["share phrase"],
      triggers: [.schedule(.daily(hour: 9, minute: 0, timeZone: "UTC"))],
      notifications: .always,
      createdAt: date(2026, 1, 1), updatedAt: date(2026, 1, 1)
    ).validated()
    // Leave the parameter unused only to make sure exports keep unused parameters too.
    sourceWorkflow.voiceAliases = ["share phrase"]
    sourceWorkflow = try sourceWorkflow.validated()
    try source.save(sourceWorkflow)
    let sourceQuicklink = try Quicklink(
      name: "Source quicklink", phrase: "share quicklink",
      action: .workflow(sourceWorkflow.id)
    ).validated()
    try source.saveQuicklink(sourceQuicklink)

    let exported = try source.exportShare(
      workflowIDs: nil, includeQuicklinks: true, includeTriggers: false,
      now: date(2026, 1, 2))
    let exportedText = String(decoding: exported, as: UTF8.self)
    expect(exportedText.contains("\"triggers\":[]"))
    expect(exportedText.contains("Share me"))
    expect(exportedText.contains("share quicklink"))

    let preview = try destination.importShare(exported, now: date(2026, 1, 2))
    expect(preview.workflows.count == 1)
    expect(preview.quicklinks.count == 1)
    expect(preview.workflows[0].trust == .untrustedImport)
    expect(preview.workflows[0].isEnabled == false)
    expect(preview.quicklinks[0].trust == .untrustedImport)
    expect(preview.quicklinks[0].isEnabled == false)
    expect(preview.workflows[0].id != sourceWorkflow.id)
    expect(preview.reviewLines.contains(where: { $0.contains("Share me") }))
    expect(preview.reviewLines.allSatisfy { !$0.contains("cats") })

    let result = try destination.applyImport(preview, at: date(2026, 1, 2))
    expect(result.workflowIDs.count == 1)
    expect(result.quicklinkIDs.count == 1)
    let imported = try destination.loadLibrary()
    let importedWorkflow = imported.workflows[0]
    let importedQuicklink = imported.quicklinks[0]
    expect(importedWorkflow.trust == .untrustedImport)
    expect(importedWorkflow.isEnabled == false)
    expect(importedQuicklink.action == .workflow(importedWorkflow.id))
    expect(importedWorkflow.triggers.isEmpty)
    expect(importedWorkflow.parameters == sourceWorkflow.parameters)

    // Export never includes an unreviewed import.
    expect(throws: Problem.self) {
      _ = try destination.exportShare(
        workflowIDs: [importedWorkflow.id], includeTriggers: false,
        now: date(2026, 1, 3))
    }

    let lockedIndex = WorkflowAliasIndex(library: imported)
    expect(lockedIndex.resolve("share phrase") == nil)
    expect(lockedIndex.resolve("share quicklink") == nil)
    expect(throws: Problem.self) {
      _ = try destination.setWorkflowEnabled(id: importedWorkflow.id, enabled: true)
    }
    expect(throws: Problem.self) {
      _ = try destination.setQuicklinkEnabled(id: importedQuicklink.id, enabled: true)
    }

    let reviewed = try destination.reviewImportedWorkflow(id: importedWorkflow.id)
    expect(reviewed.trust == .reviewedImport)
    expect(reviewed.isEnabled == false)
    let reviewedQuicklink = try destination.reviewImportedQuicklink(id: importedQuicklink.id)
    expect(reviewedQuicklink.trust == .reviewedImport)
    expect(reviewedQuicklink.isEnabled == false)
    expect(WorkflowAliasIndex(library: try destination.loadLibrary()).resolve("share phrase") == nil)

    _ = try destination.setWorkflowEnabled(id: importedWorkflow.id, enabled: true)
    _ = try destination.setQuicklinkEnabled(id: importedQuicklink.id, enabled: true)
    let enabledLibrary = try destination.loadLibrary()
    let enabledIndex = WorkflowAliasIndex(library: enabledLibrary)
    expect(enabledIndex.resolve("share phrase") == .workflow(importedWorkflow.id))
    expect(enabledIndex.resolve("share quicklink") == .quicklink(importedQuicklink.id))

    // Importing the same name again is rejected before writing.
    expect(throws: Problem.self) {
      _ = try destination.importShare(exported, now: date(2026, 1, 3))
    }

    let withTriggers = try source.exportShare(
      workflowIDs: nil, includeQuicklinks: false, includeTriggers: true,
      now: date(2026, 1, 2))
    let withTriggersText = String(decoding: withTriggers, as: UTF8.self)
    expect(withTriggersText.contains("\"trigger\":\"schedule\""))
    expect(!withTriggersText.contains("share quicklink"))
    let third = WorkflowStore(file: directory.appendingPathComponent("third.json"))
    let withTriggersPreview = try third.importShare(withTriggers, now: date(2026, 1, 2))
    expect(withTriggersPreview.workflows[0].triggers.count == 1)
  }

  func shareRejectsMalformedTamperedAndOversizedDocuments() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = WorkflowStore(file: directory.appendingPathComponent("workflows.json"))
    let source = try workflow(
      name: "Tamper target", actions: [.click(label: "Details", kind: .button)]
    ).validated()
    let data = try WorkflowShareCodec.export(
      library: WorkflowLibrary(workflows: [source]), now: date(2026, 1, 1))
    let object = try require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any])

    let cleanPreview = try store.importShare(data, now: date(2026, 1, 1))
    expect(cleanPreview.workflows.count == 1)

    var wrongFormat = object
    wrongFormat["format"] = "other.format"
    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(
        data: try JSONSerialization.data(withJSONObject: wrongFormat), now: date(2026, 1, 1))
    }

    var wrongVersion = object
    wrongVersion["version"] = 99
    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(
        data: try JSONSerialization.data(withJSONObject: wrongVersion), now: date(2026, 1, 1))
    }

    var extraField = object
    extraField["unknown"] = true
    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(
        data: try JSONSerialization.data(withJSONObject: extraField), now: date(2026, 1, 1))
    }

    var tampered = object
    var workflows = try require(tampered["workflows"] as? [[String: Any]])
    var actions = try require(workflows[0]["actions"] as? [[String: Any]])
    actions[0]["action"] = "runShell"
    workflows[0]["actions"] = actions
    tampered["workflows"] = workflows
    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(
        data: try JSONSerialization.data(withJSONObject: tampered), now: date(2026, 1, 1))
    }

    var tamperedTarget = object
    var targetWorkflows = try require(tamperedTarget["workflows"] as? [[String: Any]])
    targetWorkflows[0]["name"] = "Tampered"
    targetWorkflows[0]["actions"] = [
      ["action": "openApp", "app": "Terminal"]
    ]
    tamperedTarget["workflows"] = targetWorkflows
    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(
        data: try JSONSerialization.data(withJSONObject: tamperedTarget), now: date(2026, 1, 1))
    }

    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(
        data: Data(repeating: 0x20, count: WorkflowShareCodec.maximumBytes + 1),
        now: date(2026, 1, 1))
    }
    expect(throws: Problem.self) {
      _ = try WorkflowShareCodec.decodeImport(data: Data("{}".utf8), now: date(2026, 1, 1))
    }
  }

  // MARK: Watch & Learn

  func recorderRequiresConsentAndSkippedSecretsNeverAppear() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workflows.json")
    let store = WorkflowStore(file: file)

    var recorder = WorkflowRecorder()
    let early = recorder.record(
      SemanticAXEvent(app: "Notes", kind: .controlActivated(label: "Details", kind: .button)))
    if case .ignored(_) = early {} else { fatalError("Recording must require consent.") }
    expect(!recorder.isRecording)
    expect(!recorder.showsVisibleIndicator)

    expect(throws: Problem.self) {
      _ = try recorder.authorize(app: "Terminal", now: date(2026, 1, 1))
    }
    expect(throws: Problem.self) {
      _ = try recorder.authorize(
        app: "Notes", bundleIdentifier: "com.apple.Terminal", now: date(2026, 1, 1))
    }

    let granted = try recorder.authorize(app: "Notes", now: date(2026, 1, 1))
    expect(recorder.isAuthorized)
    expect(!recorder.isRecording)
    expect(throws: Problem.self) {
      try recorder.start(consent: granted, now: date(2026, 1, 1, 0, 5))
    }
    expect(!recorder.isRecording)

    let startedAt = date(2026, 1, 1, 0, 0)
    var secondRecorder = WorkflowRecorder()
    let secondConsent = try secondRecorder.authorize(app: "Notes", now: startedAt)
    try secondRecorder.start(consent: secondConsent, now: startedAt)
    expect(secondRecorder.isRecording)
    expect(secondRecorder.showsVisibleIndicator)

    let secretOne = "top-secret-search-42"
    let secretTwo = "hunter2-not-a-password-field"
    let secureSecret = "secure-hunter2"
    let events: [SemanticAXEvent] = [
      .init(
        app: "Finder", kind: .controlActivated(label: "Details", kind: .button),
        occurredAt: startedAt),
      .init(
        app: "Notes", kind: .controlActivated(label: "Details", kind: .button),
        occurredAt: startedAt.addingTimeInterval(1)),
      .init(
        app: "Notes",
        kind: .textEntered(label: "Search", kind: .field, text: secretOne, isSecure: false),
        occurredAt: startedAt.addingTimeInterval(2)),
      .init(
        app: "Notes",
        kind: .textEntered(label: "Password", kind: .field, text: secureSecret, isSecure: true),
        occurredAt: startedAt.addingTimeInterval(3)),
      .init(
        app: "Notes",
        kind: .textEntered(label: "API Key", kind: .field, text: secretTwo, isSecure: false),
        occurredAt: startedAt.addingTimeInterval(4)),
      .init(
        app: "Notes",
        kind: .textEntered(label: "Search", kind: .field, text: secretTwo, isSecure: false),
        occurredAt: startedAt.addingTimeInterval(5)),
      .init(app: "Notes", kind: .shortcut("reload"), occurredAt: startedAt.addingTimeInterval(6)),
      .init(app: "Notes", kind: .scroll(direction: "up"), occurredAt: startedAt.addingTimeInterval(7)),
    ]
    for event in events {
      let outcome = secondRecorder.record(event, now: event.occurredAt)
      switch outcome {
      case .recorded, .ignored(_): break
      case .autoStopped: fatalError("Unexpected early stop.")
      }
    }
    expect(secondRecorder.recordedActionCount == 5)

    let stopped = try require(secondRecorder.stop(now: startedAt.addingTimeInterval(8)))
    expect(!secondRecorder.isRecording)
    expect(!secondRecorder.showsVisibleIndicator)
    expect(stopped.app == "Notes")
    expect(stopped.actions.count == 5)
    expect(stopped.skippedSensitiveEvents == 2)
    expect(stopped.actions[0] == .click(label: "Details", kind: .button))
    expect(
      stopped.actions[1]
        == .type(label: "Search", kind: .field, value: "{{search}}", submit: false))
    expect(stopped.actions[3] == .shortcut("reload"))
    expect(stopped.actions[4] == .scroll("up"))
    expect(stopped.parameters.count == 2)
    expect(stopped.parameters.map(\.key) == ["search", "search_2"])
    expect(stopped.parameters.allSatisfy { $0.isSensitive && $0.defaultValue.isEmpty })
    expect(stopped.parameters.allSatisfy { $0.kind == .text && $0.isRequired })

    let saved = try stopped.makeWorkflow(name: "Recorded notes")
    expect(saved.target == "Notes")
    expect(saved.trust == .local)
    expect(saved.isEnabled)
    try store.save(saved)
    let raw = try String(contentsOf: file, encoding: .utf8)
    expect(!raw.contains(secretOne))
    expect(!raw.contains(secretTwo))
    expect(!raw.contains(secureSecret))
    expect(raw.contains("{{search}}"))
    expect(raw.contains("{{search_2}}"))

    let after = secondRecorder.record(
      .init(
        app: "Notes", kind: .controlActivated(label: "Details", kind: .button),
        occurredAt: startedAt.addingTimeInterval(9)))
    if case .ignored(_) = after {} else { fatalError("Events after stop must be ignored.") }

    // Recording nothing cannot become a workflow.
    var emptyRecorder = WorkflowRecorder()
    let emptyConsent = try emptyRecorder.authorize(app: "Notes", now: startedAt)
    try emptyRecorder.start(consent: emptyConsent, now: startedAt)
    let emptyDraft = try require(emptyRecorder.stop(now: startedAt.addingTimeInterval(1)))
    expect(emptyDraft.actions.isEmpty)
    expect(throws: Problem.self) { _ = try emptyDraft.makeWorkflow(name: "Empty") }

    // Action limit auto-stops and returns a reviewable draft.
    var longRecorder = WorkflowRecorder()
    let longConsent = try longRecorder.authorize(app: "Notes", now: startedAt)
    try longRecorder.start(consent: longConsent, now: startedAt)
    var autoDraft: RecordedDemonstration?
    for index in 0..<WorkflowRecorder.maximumActions {
      let event = SemanticAXEvent(
        app: "Notes", kind: .controlActivated(label: "Control \(index)", kind: .button),
        occurredAt: startedAt.addingTimeInterval(Double(index + 1)))
      let outcome = longRecorder.record(event, now: event.occurredAt)
      if case .autoStopped(let draft) = outcome {
        autoDraft = draft
      }
    }
    expect(autoDraft?.actions.count == WorkflowRecorder.maximumActions)
    expect(autoDraft?.wasAutoStopped == true)
    expect(!longRecorder.isRecording)
    expect(longRecorder.showsVisibleIndicator == false)
    expect(longRecorder.stop(now: startedAt.addingTimeInterval(100)) == nil)
  }

  // MARK: Deterministic replay and safety

  @MainActor private final class RuntimeFixture {
    var screens: [ScreenState]
    var performed: [AgentStep] = []
    var approvalRequests: [WorkflowApprovalRequest] = []
    var approvalDecisions: [WorkflowApprovalDecision] = []
    var interventions: [WorkflowIntervention] = []
    var interventionResponses: [WorkflowInterventionResponse] = []
    var notifications: [WorkflowNotification] = []
    var safetyOverride: ((WorkflowSafetyContext) -> AgentPolicy.Verdict)?
    var failPerformures = 0
    var now = Date(timeIntervalSince1970: 2_000)

    init(screens: [ScreenState]) {
      self.screens = screens
    }

    func hooks(approvals: Approvals = Approvals()) -> WorkflowRuntimeHooks {
      WorkflowRuntimeHooks(
        observe: { [self] in
          guard !screens.isEmpty else { return ScreenState(app: "Notes", window: "", lines: []) }
          return screens.count == 1 ? screens[0] : screens.removeFirst()
        },
        perform: { [self] step, _ in
          if failPerformures > 0 {
            failPerformures -= 1
            throw Problem("Temporary failure.")
          }
          performed.append(step)
        },
        approvals: { approvals },
        safetyCheck: { [self] context in
          if let safetyOverride { return safetyOverride(context) }
          return WorkflowSafety.defaultCheck(context)
        },
        requestApproval: { [self] request in
          approvalRequests.append(request)
          if !approvalDecisions.isEmpty { return approvalDecisions.removeFirst() }
          return .deferred(reason: "Approval is required.")
        },
        intervene: { [self] intervention in
          interventions.append(intervention)
          if !interventionResponses.isEmpty { return interventionResponses.removeFirst() }
          return .stop
        },
        notify: { [self] notification in
          notifications.append(notification)
        },
        now: { [self] in now }
      )
    }
  }

  func replayRunsDeterministicallyInOrder() async throws {
    let definition = try workflow(
      actions: [
        .click(label: "Details", kind: .button),
        .type(label: "Search", kind: .field, value: "{{query}}", submit: false),
      ],
      parameters: [WorkflowParameter(key: "query", label: "Query", defaultValue: "cats")]
    ).validated()
    let screens = [
      screen(controls: [button(1, "Details")]),
      screen(controls: [field(2, "Search")]),
    ]
    let fixtureOne = RuntimeFixture(screens: screens)
    let fixtureTwo = RuntimeFixture(screens: screens)
    let runID = UUID()
    let invocation = WorkflowInvocation(source: .manual, occurredAt: date(2026, 1, 1))

    let first = await WorkflowRuntime(hooks: fixtureOne.hooks()).run(
      definition, parameters: [:], invocation: invocation, runID: runID)
    let second = await WorkflowRuntime(hooks: fixtureTwo.hooks()).run(
      definition, parameters: [:], invocation: invocation, runID: runID)

    expect(first.outcome == .completed)
    expect(first.id == runID)
    expect(first.steps.map(\.status) == [.completed, .completed])
    expect(first.steps.map(\.attempts) == [1, 1])
    expect(fixtureOne.performed == [.click(1), .type(id: 2, text: "cats", submit: false)])
    expect(fixtureTwo.performed == fixtureOne.performed)
    expect(first == second)
    expect(fixtureOne.approvalRequests.isEmpty)
    expect(fixtureOne.notifications.isEmpty)

    // Parameters override defaults; unknown parameters and disabled workflows never run.
    let overrideFixture = RuntimeFixture(screens: screens)
    let override = await WorkflowRuntime(hooks: overrideFixture.hooks()).run(
      definition, parameters: ["query": "dogs"])
    expect(override.outcome == .completed)
    expect(overrideFixture.performed == [.click(1), .type(id: 2, text: "dogs", submit: false)])
    let unknown = await WorkflowRuntime(hooks: overrideFixture.hooks()).run(
      definition, parameters: ["other": "x"])
    expect(unknown.outcome == .invalid("Unknown parameter “other”."))
    expect(overrideFixture.performed.count == 2)

    var disabled = definition
    disabled.isEnabled = false
    let disabledResult = await WorkflowRuntime(hooks: overrideFixture.hooks()).run(disabled)
    if case .invalid(_) = disabledResult.outcome {} else { fatalError("Disabled workflow ran.") }
    expect(overrideFixture.performed.count == 2)
  }

  func replayPreservesApprovalsEvenUnattended() async throws {
    let definition = try workflow(
      actions: [.click(label: "Delete", kind: .button)]
    ).validated()
    let screens = [screen(controls: [button(1, "Delete")])]

    let unattendedFixture = RuntimeFixture(screens: screens)
    let invocation = WorkflowInvocation(
      source: .scheduled(triggerIndex: 0), occurredAt: date(2026, 1, 1),
      workflowID: definition.id)
    let result = await WorkflowRuntime(hooks: unattendedFixture.hooks()).run(
      definition, invocation: invocation)
    guard case .needsApproval(let index, let action, let reason) = result.outcome else {
      fatalError("Unattended run bypassed approval.")
    }
    expect(index == 0)
    expect(action == "Click “Delete”")
    expect(!reason.isEmpty)
    expect(unattendedFixture.performed.isEmpty)
    expect(unattendedFixture.approvalRequests.count == 1)
    expect(unattendedFixture.approvalRequests[0].isUnattended)
    expect(unattendedFixture.approvalRequests[0].invocation.source.isUnattended)
    expect(unattendedFixture.notifications.map(\.kind) == [.needsApproval])

    let deniedFixture = RuntimeFixture(screens: screens)
    deniedFixture.approvalDecisions = [.denied(reason: "Not now.")]
    let denied = await WorkflowRuntime(hooks: deniedFixture.hooks()).run(
      definition, invocation: invocation)
    expect(denied.outcome == .declined(stepIndex: 0, action: "Click “Delete”"))
    expect(deniedFixture.performed.isEmpty)
    expect(deniedFixture.notifications.map(\.kind) == [.declined])

    let approvedFixture = RuntimeFixture(screens: screens)
    approvedFixture.approvalDecisions = [.approved]
    let approved = await WorkflowRuntime(hooks: approvedFixture.hooks()).run(
      definition, invocation: invocation)
    expect(approved.outcome == .completed)
    expect(approvedFixture.performed == [.click(1)])
    expect(approvedFixture.approvalRequests.count == 1)

    let explicitDenyFixture = RuntimeFixture(screens: screens)
    explicitDenyFixture.safetyOverride = { _ in .refuse("Blocked by policy.") }
    let refused = await WorkflowRuntime(hooks: explicitDenyFixture.hooks()).run(definition)
    expect(refused.outcome == .refused(stepIndex: 0, reason: "Blocked by policy."))
    expect(explicitDenyFixture.performed.isEmpty)
    expect(explicitDenyFixture.approvalRequests.isEmpty)
    expect(explicitDenyFixture.notifications.map(\.kind) == [.refused])
  }

  func replayRefusesSecureTargetsAndRecoversThroughIntervention() async throws {
    let secureDefinition = try workflow(
      actions: [.click(label: "Entry", kind: .field)]
    ).validated()
    let secureFixture = RuntimeFixture(
      screens: [screen(controls: [field(1, "Entry", value: "kept", isSecure: true)])])
    let secureResult = await WorkflowRuntime(hooks: secureFixture.hooks()).run(secureDefinition)
    expect(secureResult.outcome == .refused(stepIndex: 0, reason: "Password fields are off limits."))
    expect(secureFixture.performed.isEmpty)

    // Missing target: skip, then continue to the next step.
    let twoStep = try workflow(
      actions: [
        .click(label: "Missing", kind: .button),
        .click(label: "Details", kind: .button),
      ]
    ).validated()
    let skipFixture = RuntimeFixture(
      screens: [
        screen(controls: [button(5, "Other")]),
        screen(controls: [button(6, "Details")]),
      ])
    skipFixture.interventionResponses = [.skip]
    let skipped = await WorkflowRuntime(hooks: skipFixture.hooks()).run(twoStep)
    expect(skipped.outcome == .completed)
    expect(skipped.steps.map(\.status) == [.skipped, .completed])
    expect(skipFixture.performed == [.click(6)])
    expect(skipFixture.interventions.count == 1)
    expect(
      skipFixture.interventions[0]
        == .targetNotFound(stepIndex: 0, action: "Click “Missing”", app: "Notes"))

    // Missing target: retry after the screen appears.
    let retryFixture = RuntimeFixture(
      screens: [
        screen(controls: [button(5, "Other")]),
        screen(controls: [button(6, "Details")]),
      ])
    retryFixture.interventionResponses = [.retry]
    let oneStep = try workflow(actions: [.click(label: "Details", kind: .button)]).validated()
    let retried = await WorkflowRuntime(hooks: retryFixture.hooks()).run(oneStep)
    expect(retried.outcome == .completed)
    expect(retryFixture.performed == [.click(6)])

    // Ambiguous target is never guessed.
    let ambiguousFixture = RuntimeFixture(
      screens: [screen(controls: [button(1, "Details"), button(2, "Details")])])
    ambiguousFixture.interventionResponses = [.skip]
    let ambiguous = await WorkflowRuntime(hooks: ambiguousFixture.hooks()).run(oneStep)
    expect(ambiguous.outcome == .completed)
    expect(ambiguousFixture.performed.isEmpty)
    expect(
      ambiguousFixture.interventions[0]
        == .targetAmbiguous(stepIndex: 0, action: "Click “Details”", app: "Notes", matches: 2))

    // Unexpected app: intervention, never click blindly.
    let wrongAppFixture = RuntimeFixture(
      screens: [screen(app: "Finder", controls: [button(1, "Details")])])
    wrongAppFixture.interventionResponses = [.skip]
    let wrongApp = await WorkflowRuntime(hooks: wrongAppFixture.hooks()).run(oneStep)
    expect(wrongApp.outcome == .completed)
    expect(wrongAppFixture.performed.isEmpty)
    expect(
      wrongAppFixture.interventions[0]
        == .unexpectedApp(
          stepIndex: 0, action: "Click “Details”", expected: "Notes", actual: "Finder"))

    // Failed step retries after intervention and completes.
    let failFixture = RuntimeFixture(screens: [screen(controls: [button(1, "Details")])])
    failFixture.failPerformures = 1
    failFixture.interventionResponses = [.retry]
    let recovered = await WorkflowRuntime(hooks: failFixture.hooks()).run(oneStep)
    expect(recovered.outcome == .completed)
    expect(recovered.steps[0].attempts == 2)
    expect(failFixture.performed == [.click(1)])
    expect(failFixture.interventions.count == 1)

    // Missing required parameter asks the user, then replays the supplied value.
    let parameterized = try workflow(
      name: "cats flow",
      actions: [.search("{{query}}")],
      parameters: [WorkflowParameter(key: "query", label: "Search query")]
    ).validated()
    let parameterFixture = RuntimeFixture(screens: [screen(controls: [])])
    parameterFixture.interventionResponses = [.provideValue("cats")]
    let parameterResult = await WorkflowRuntime(hooks: parameterFixture.hooks()).run(parameterized)
    expect(parameterResult.outcome == .completed)
    expect(parameterFixture.performed == [.search("cats")])
    expect(
      parameterFixture.interventions[0]
        == .missingParameter(key: "query", label: "Search query"))
  }

  // MARK: Aliases, quicklinks, triggers, queue

  func aliasIndexResolvesOnlyEnabledReviewedDefinitions() throws {
    let local = try workflow(
      name: "Local flow", actions: [.scroll("down")], aliases: ["  Daily   Notes "]
    ).validated()
    let disabledWorkflow = try workflow(
      name: "Disabled flow", actions: [.scroll("down")], aliases: ["disabled phrase"],
      enabled: false
    ).validated()
    let untrustedWorkflow = try workflow(
      name: "Untrusted flow", actions: [.scroll("down")], aliases: ["hidden phrase"],
      enabled: false, trust: .untrustedImport
    ).validated()
    let quicklink = try Quicklink(
      name: "Open research", phrase: "open research", action: .workflow(local.id)
    ).validated()
    let disabledQuicklink = try Quicklink(
      name: "Off link", phrase: "off link", action: .workflow(local.id), isEnabled: false
    ).validated()
    let untrustedQuicklink = try Quicklink(
      name: "Hidden link", phrase: "hidden link", action: .workflow(local.id),
      isEnabled: false, trust: .untrustedImport
    ).validated()
    let library = try WorkflowLibrary(
      workflows: [local, disabledWorkflow, untrustedWorkflow],
      quicklinks: [quicklink, disabledQuicklink, untrustedQuicklink]
    ).validated()
    let index = WorkflowAliasIndex(library: library)
    expect(index.resolve("daily notes") == .workflow(local.id))
    expect(index.resolve("  DAILY   notes ") == .workflow(local.id))
    expect(index.resolve("open research") == .quicklink(quicklink.id))
    expect(index.resolve("disabled phrase") == nil)
    expect(index.resolve("hidden phrase") == nil)
    expect(index.resolve("hidden link") == nil)
    expect(index.resolve("off link") == nil)
    expect(index.resolve("unknown") == nil)
    expect(index.resolve("   ") == nil)
  }

  func triggerEngineMatchesAllSupportedSources() throws {
    let createdAt = date(2026, 1, 1, 8, 0)
    let daily = try workflow(
      name: "Daily",
      actions: [.scroll("down")],
      triggers: [.schedule(.daily(hour: 9, minute: 0, timeZone: "UTC"))],
      createdAt: createdAt
    ).validated()
    let engineCalendar = utcCalendar()
    var engine = WorkflowTriggerEngine()
    let library = WorkflowLibrary(workflows: [daily])

    let before = engine.ingest(
      WorkflowTriggerEvent(kind: .time(date(2026, 1, 1, 8, 59))), library: library,
      calendar: engineCalendar)
    expect(before.isEmpty)
    let first = engine.ingest(
      WorkflowTriggerEvent(
        id: UUID(), occurredAt: date(2026, 1, 1, 9, 0), kind: .time(date(2026, 1, 1, 9, 0))),
      library: library, calendar: engineCalendar)
    expect(first.count == 1)
    expect(first[0].workflowID == daily.id)
    expect(first[0].source == .scheduled(triggerIndex: 0))
    expect(first[0].occurredAt == date(2026, 1, 1, 9, 0))
    let sameDay = engine.ingest(
      WorkflowTriggerEvent(kind: .time(date(2026, 1, 1, 9, 30))), library: library,
      calendar: engineCalendar)
    expect(sameDay.isEmpty)
    let nextDay = engine.ingest(
      WorkflowTriggerEvent(kind: .time(date(2026, 1, 2, 9, 0))), library: library,
      calendar: engineCalendar)
    expect(nextDay.count == 1)
    let duplicateEventID = UUID()
    let duplicateEvent = WorkflowTriggerEvent(
      id: duplicateEventID, kind: .time(date(2026, 1, 3, 9, 0)))
    expect(
      engine.ingest(duplicateEvent, library: library, calendar: engineCalendar).count == 1)
    expect(
      engine.ingest(duplicateEvent, library: library, calendar: engineCalendar).isEmpty)

    // Weekly schedules use Calendar weekday numbers (1 = Sunday, 2 = Monday).
    let weekly = try workflow(
      name: "Weekly",
      actions: [.scroll("down")],
      triggers: [.schedule(.weekly(weekdays: [2], hour: 9, minute: 0, timeZone: "UTC"))],
      createdAt: date(2026, 1, 4, 12, 0)
    ).validated()
    var weeklyEngine = WorkflowTriggerEngine()
    expect(
      weeklyEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 4, 12, 0))),
        library: WorkflowLibrary(workflows: [weekly]), calendar: engineCalendar).isEmpty)
    let monday = weeklyEngine.ingest(
      WorkflowTriggerEvent(kind: .time(date(2026, 1, 5, 9, 0))),
      library: WorkflowLibrary(workflows: [weekly]), calendar: engineCalendar)
    expect(monday.count == 1)
    expect(monday[0].occurredAt == date(2026, 1, 5, 9, 0))

    let interval = try workflow(
      name: "Interval",
      actions: [.scroll("down")],
      triggers: [.schedule(.interval(seconds: 3600))],
      createdAt: date(2026, 1, 1, 0, 0)
    ).validated()
    var intervalEngine = WorkflowTriggerEngine()
    let intervalLibrary = WorkflowLibrary(workflows: [interval])
    expect(
      intervalEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 1, 0, 30))), library: intervalLibrary,
        calendar: engineCalendar).isEmpty)
    let hourOne = intervalEngine.ingest(
      WorkflowTriggerEvent(kind: .time(date(2026, 1, 1, 1, 0))), library: intervalLibrary,
      calendar: engineCalendar)
    expect(hourOne.count == 1)
    expect(hourOne[0].occurredAt == date(2026, 1, 1, 1, 0))
    expect(
      intervalEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 1, 1, 30))), library: intervalLibrary,
        calendar: engineCalendar).isEmpty)
    expect(
      intervalEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 1, 2, 0))), library: intervalLibrary,
        calendar: engineCalendar).count == 1)

    let onceAt = date(2026, 1, 2, 10, 0)
    let once = try workflow(
      name: "Once",
      actions: [.scroll("down")],
      triggers: [.schedule(.once(onceAt))],
      createdAt: date(2026, 1, 1, 0, 0)
    ).validated()
    var onceEngine = WorkflowTriggerEngine()
    let onceLibrary = WorkflowLibrary(workflows: [once])
    expect(
      onceEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 2, 9, 59))), library: onceLibrary,
        calendar: engineCalendar).isEmpty)
    expect(
      onceEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 2, 10, 0))), library: onceLibrary,
        calendar: engineCalendar).count == 1)
    expect(
      onceEngine.ingest(
        WorkflowTriggerEvent(kind: .time(date(2026, 1, 3, 10, 0))), library: onceLibrary,
        calendar: engineCalendar).isEmpty)

    // One engine testing app launch, file/folder boundary, calendar and clipboard.
    let root = "/tmp/windwake-trigger-fixture"
    let combined = try workflow(
      name: "All triggers",
      actions: [.scroll("down")],
      triggers: [
        .appLaunch(app: "Safari"),
        .fileFolder(path: root, changes: [.modified, .created]),
        .calendar(event: .starts, calendarID: "work", titleContains: "Standup"),
        .clipboardChange(explicitOptIn: true),
      ],
      createdAt: date(2026, 1, 1)
    ).validated()
    var combinedEngine = WorkflowTriggerEngine()
    let combinedLibrary = WorkflowLibrary(workflows: [combined])
    let appLaunch = combinedEngine.ingest(
      WorkflowTriggerEvent(kind: .appLaunched(app: "safari")), library: combinedLibrary)
    expect(appLaunch.map(\.source) == [.appLaunch(app: "Safari", triggerIndex: 0)])
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(kind: .appLaunched(app: "Notes")), library: combinedLibrary).isEmpty)
    let inside = combinedEngine.ingest(
      WorkflowTriggerEvent(
        kind: .fileFolderChanged(path: root + "/report.txt", change: .modified)),
      library: combinedLibrary)
    expect(inside.map(\.source) == [.fileFolder(path: root, change: .modified, triggerIndex: 1)])
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(
          kind: .fileFolderChanged(path: root + "-other/report.txt", change: .modified)),
        library: combinedLibrary).isEmpty)
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(kind: .fileFolderChanged(path: root, change: .deleted)),
        library: combinedLibrary).isEmpty)
    let calendar = combinedEngine.ingest(
      WorkflowTriggerEvent(
        kind: .calendar(
          WorkflowCalendarSignal(
            kind: .starts, calendarID: "work", title: "Daily Standup", eventID: "e1"))),
      library: combinedLibrary)
    expect(calendar.map(\.source) == [.calendar(event: .starts, triggerIndex: 2)])
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(
          kind: .calendar(
            WorkflowCalendarSignal(kind: .starts, calendarID: "home", title: "Daily Standup"))),
        library: combinedLibrary).isEmpty)
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(
          kind: .calendar(
            WorkflowCalendarSignal(kind: .ends, calendarID: "work", title: "Daily Standup"))),
        library: combinedLibrary).isEmpty)
    let clipboardFirst = combinedEngine.ingest(
      WorkflowTriggerEvent(kind: .clipboardChanged(changeCount: 5)), library: combinedLibrary)
    expect(clipboardFirst.map(\.source) == [.clipboard(changeCount: 5, triggerIndex: 3)])
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(kind: .clipboardChanged(changeCount: 5)),
        library: combinedLibrary).isEmpty)
    expect(
      combinedEngine.ingest(
        WorkflowTriggerEvent(kind: .clipboardChanged(changeCount: 6)),
        library: combinedLibrary).count == 1)

    // Disabled and unreviewed workflows never fire.
    var disabled = combined
    disabled.isEnabled = false
    var untrusted = combined
    untrusted = try workflow(
      name: "Untrusted", actions: [.scroll("down")], triggers: [.appLaunch(app: "Safari")],
      enabled: false, trust: .untrustedImport
    ).validated()
    var inertEngine = WorkflowTriggerEngine()
    expect(
      inertEngine.ingest(
        WorkflowTriggerEvent(kind: .appLaunched(app: "Safari")),
        library: WorkflowLibrary(workflows: [disabled, untrusted])).isEmpty)

    // Next scheduled fire preview for UI.
    expect(
      engine.nextScheduledFire(
        after: date(2026, 1, 1, 8, 0), workflow: daily, triggerIndex: 0,
        calendar: engineCalendar) == date(2026, 1, 1, 9, 0))
  }

  func queueNotificationsAndCoordinatorRespectApprovals() async throws {
    let safe = try workflow(
      name: "Safe queue flow", actions: [.click(label: "Details", kind: .button)]
    ).validated()
    let sensitive = try workflow(
      name: "Sensitive queue flow", actions: [.click(label: "Delete", kind: .button)]
    ).validated()
    let screens = [screen(controls: [button(1, "Details")])]

    let queue = WorkflowRunQueue(maximumPending: 2)
    let firstAdmission = try queue.enqueue(
      workflow: safe, invocation: WorkflowInvocation(source: .scheduled(triggerIndex: 0)))
    guard case .enqueued(let firstID) = firstAdmission else { fatalError("Expected queue.") }
    let duplicate = try queue.enqueue(workflow: safe)
    expect(duplicate == .duplicate(firstID))
    let fixture = RuntimeFixture(screens: screens)
    let runtime = WorkflowRuntime(hooks: fixture.hooks())
    let results = await queue.drain { run in
      await runtime.run(safe, invocation: run.invocation, runID: run.id)
    }
    expect(results.count == 1)
    expect(results[0].outcome == .completed)
    expect(fixture.performed == [.click(1)])
    let finishedEntry = try require(queue.entry(id: firstID))
    expect(finishedEntry.status == .finished(.completed))
    queue.clearFinished()
    expect(queue.entries.isEmpty)

    // A run needing approval stays queued as awaitingApproval and blocks duplicates.
    let sensitiveFixture = RuntimeFixture(screens: [screen(controls: [button(1, "Delete")])])
    let sensitiveRuntime = WorkflowRuntime(hooks: sensitiveFixture.hooks())
    let awaitingAdmission = try queue.enqueue(
      workflow: sensitive, invocation: WorkflowInvocation(source: .scheduled(triggerIndex: 0)))
    guard case .enqueued(let awaitingID) = awaitingAdmission else {
      fatalError("Expected awaiting run.")
    }
    let awaitingResults = await queue.drain { run in
      await sensitiveRuntime.run(sensitive, invocation: run.invocation, runID: run.id)
    }
    guard case .needsApproval = awaitingResults[0].outcome else {
      fatalError("Unattended sensitive run should need approval.")
    }
    let awaitingEntry = try require(queue.entry(id: awaitingID))
    guard case .awaitingApproval(let stepIndex, let action, let reason) = awaitingEntry.status
    else { fatalError("Expected awaitingApproval state.") }
    expect(stepIndex == 0)
    expect(action == "Click “Delete”")
    expect(!reason.isEmpty)
    expect(sensitiveFixture.performed.isEmpty)
    expect(queue.awaitingApprovalCount == 1)
    expect(try queue.enqueue(workflow: sensitive) == .duplicate(awaitingID))
    expect(queue.remove(id: awaitingID))
    expect(queue.entries.isEmpty)

    // Capacity and untrusted rejection.
    let capacityQueue = WorkflowRunQueue(maximumPending: 2)
    let second = try workflow(name: "Second", actions: [.scroll("down")]).validated()
    let third = try workflow(name: "Third", actions: [.scroll("down")]).validated()
    guard case .enqueued(_) = try capacityQueue.enqueue(workflow: safe) else {
      fatalError("First should fit.")
    }
    guard case .enqueued(_) = try capacityQueue.enqueue(workflow: second) else {
      fatalError("Second should fit.")
    }
    expect(try capacityQueue.enqueue(workflow: third) == .full)
    let untrusted = try workflow(
      name: "Unreviewed", actions: [.scroll("down")], enabled: false, trust: .untrustedImport
    ).validated()
    expect(throws: Problem.self) { _ = try capacityQueue.enqueue(workflow: untrusted) }
    let disabled = try workflow(name: "Off", actions: [.scroll("down")], enabled: false).validated()
    expect(throws: Problem.self) { _ = try capacityQueue.enqueue(workflow: disabled) }

    // Notification preference filtering.
    let always = try workflow(
      name: "Always notify", actions: [.click(label: "Details", kind: .button)],
      notifications: .always
    ).validated()
    let alwaysFixture = RuntimeFixture(screens: [screen(controls: [button(1, "Details")])])
    let alwaysResult = await WorkflowRuntime(hooks: alwaysFixture.hooks()).run(always)
    expect(alwaysResult.outcome == .completed)
    expect(alwaysFixture.notifications.map(\.kind) == [.completed])
    let never = try workflow(
      name: "Never notify", actions: [.click(label: "Details", kind: .button)],
      notifications: .never
    ).validated()
    let neverFixture = RuntimeFixture(screens: [screen(controls: [button(1, "Details")])])
    neverFixture.safetyOverride = { _ in .refuse("No.") }
    _ = await WorkflowRuntime(hooks: neverFixture.hooks()).run(never)
    expect(neverFixture.notifications.isEmpty)

    // Coordinator routes a trigger into the queue and drains through the task closure.
    let triggered = try workflow(
      name: "Triggered", actions: [.click(label: "Details", kind: .button)],
      triggers: [.appLaunch(app: "Notes")], notifications: .always
    ).validated()
    let coordinatorFixture = RuntimeFixture(screens: [screen(controls: [button(1, "Details")])])
    coordinatorFixture.now = date(2026, 1, 1, 12, 0)
    let coordinator = WorkflowAutomationCoordinator(
      library: WorkflowLibrary(workflows: [triggered]),
      hooks: coordinatorFixture.hooks())
    let invocations = coordinator.handle(
      WorkflowTriggerEvent(
        occurredAt: date(2026, 1, 1, 12, 0), kind: .appLaunched(app: "Notes")))
    expect(invocations.count == 1)
    expect(coordinator.queue.pendingCount == 1)
    let drained = await coordinator.drain()
    expect(drained.count == 1)
    expect(drained[0].outcome == .completed)
    expect(coordinatorFixture.performed == [.click(1)])
    expect(coordinatorFixture.notifications.map(\.kind) == [.completed])

    let taskQueue = TaskQueueFixture()
    let queuedFixture = RuntimeFixture(screens: [screen(controls: [button(1, "Details")])])
    let customCoordinator = WorkflowAutomationCoordinator(
      library: WorkflowLibrary(workflows: [triggered]),
      hooks: queuedFixture.hooks())
    customCoordinator.submitTask = { run in
      taskQueue.received.append(run.workflowID)
      return WorkflowRunResult(
        id: run.id, workflowID: run.workflowID, workflowName: run.workflowName,
        invocation: run.invocation, startedAt: run.enqueuedAt, finishedAt: Date(),
        outcome: .stopped("Handed to the existing task queue."), steps: [])
    }
    _ = customCoordinator.handle(
      WorkflowTriggerEvent(kind: .appLaunched(app: "Notes")))
    let customResults = await customCoordinator.drain()
    expect(customResults.count == 1)
    expect(customResults[0].outcome == .stopped("Handed to the existing task queue."))
    expect(taskQueue.received == [triggered.id])
    expect(queuedFixture.performed.isEmpty)
  }

  @MainActor private final class TaskQueueFixture {
    var received: [UUID] = []
  }

  func all() async throws {
    try storeRoundTripsExtendedDefinitionsAndQuicklinks()
    try legacyArrayFilesLoadAndUpgrade()
    try validationRejectsUnsafeDefinitionsAndTriggers()
    try shareRoundTripKeepsImportsUntrustedAndReviewedGate()
    try shareRejectsMalformedTamperedAndOversizedDocuments()
    try recorderRequiresConsentAndSkippedSecretsNeverAppear()
    try await replayRunsDeterministicallyInOrder()
    try await replayPreservesApprovalsEvenUnattended()
    try await replayRefusesSecureTargetsAndRecoversThroughIntervention()
    try aliasIndexResolvesOnlyEnabledReviewedDefinitions()
    try triggerEngineMatchesAllSupportedSources()
    try await queueNotificationsAndCoordinatorRespectApprovals()
  }
}
