import AppKit
import Foundation
import Observation
import OpenfallCore
import UniformTypeIdentifiers

/// Owns the workflow library, queue UI state, approvals/interventions, imports and opt-in trigger
/// monitoring for the automation window. Shared app files are integrated only through closures.
@MainActor @Observable final class WorkflowAutomationController {
  nonisolated static let defaultStoreURL = URL.applicationSupportDirectory
    .appendingPathComponent("Openfall")
    .appendingPathComponent("workflows.json")

  let store: WorkflowStore
  private(set) var library = WorkflowLibrary()
  private(set) var loadError: String?
  var status = "Workflows stay on this Mac. Approvals are requested for every sensitive step."
  var selectedWorkflowID: UUID?

  @ObservationIgnored let queue: WorkflowRunQueue
  private(set) var queueEntries: [WorkflowQueueEntry] = []
  private(set) var queueRevision = 0

  private(set) var notifications: [WorkflowNotification] = []
  var pendingApproval: WorkflowApprovalRequest?
  var pendingIntervention: WorkflowIntervention?
  var pendingImport: WorkflowImportPreview?
  var showImportReview = false
  private(set) var triggersEnabled = false

  @ObservationIgnored private var approvalContinuation: CheckedContinuation<
    WorkflowApprovalDecision, Never
  >?
  @ObservationIgnored private var interventionContinuation: CheckedContinuation<
    WorkflowInterventionResponse, Never
  >?
  @ObservationIgnored private var observeScreen: @MainActor () async throws -> ScreenState
  @ObservationIgnored private var performStep: @MainActor (AgentStep, ScreenState) async throws -> Void
  @ObservationIgnored private var approvalsProvider: @MainActor () -> Approvals
  @ObservationIgnored private var safetyCheck: @MainActor (WorkflowSafetyContext) -> AgentPolicy.Verdict
  @ObservationIgnored private var triggerEngine = WorkflowTriggerEngine()
  @ObservationIgnored private var triggerMonitor: WorkflowTriggerMonitor?
  @ObservationIgnored private var isInteractive = false
  @ObservationIgnored var submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)?
  @ObservationIgnored var onNotification: (@MainActor (WorkflowNotification) -> Void)?

  init(
    store: WorkflowStore = WorkflowStore(file: WorkflowAutomationController.defaultStoreURL),
    observe: @escaping @MainActor () async throws -> ScreenState = {
      throw Problem("Connect a desktop observer before running workflows.")
    },
    perform: @escaping @MainActor (AgentStep, ScreenState) async throws -> Void = { _, _ in
      throw Problem("Connect the desktop task runner before running workflows.")
    },
    approvals: @escaping @MainActor () -> Approvals = { Approvals() },
    safetyCheck: @escaping @MainActor (WorkflowSafetyContext) -> AgentPolicy.Verdict = {
      WorkflowSafety.defaultCheck($0)
    },
    submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)? = nil,
    queue: WorkflowRunQueue? = nil
  ) {
    self.store = store
    self.observeScreen = observe
    self.performStep = perform
    self.approvalsProvider = approvals
    self.safetyCheck = safetyCheck
    self.submitTask = submitTask
    self.queue = queue ?? WorkflowRunQueue()
    load()
  }

  /// Re-reads the store, preserving a displayed load error when the file is malformed.
  func load() {
    do {
      library = try store.loadLibrary()
      loadError = nil
    } catch {
      loadError = error.localizedDescription
    }
    syncQueue()
    refreshTriggerMonitor()
  }

  func setInteractive(_ interactive: Bool) {
    isInteractive = interactive
    if !interactive {
      if pendingApproval != nil {
        resolveApproval(.deferred(reason: "Automation window closed before approval."))
      }
      if pendingIntervention != nil {
        resolveIntervention(.stop)
      }
    }
  }

  // MARK: Workflows

  @discardableResult
  func saveWorkflow(_ workflow: WorkflowDefinition) -> Bool {
    do {
      let clean = try workflow.validated()
      try store.save(clean)
      selectedWorkflowID = clean.id
      reloadLibrary()
      status = "Saved “\(clean.name)” locally. Nothing runs until you approve a step."
      return true
    } catch {
      status = error.localizedDescription
      return false
    }
  }

  func deleteWorkflow(id: UUID) {
    do {
      try store.deleteWorkflow(id: id)
      if selectedWorkflowID == id { selectedWorkflowID = nil }
      reloadLibrary()
      status = "Deleted workflow and any quicklinks pointing to it."
    } catch {
      status = error.localizedDescription
    }
  }

  func setWorkflowEnabled(id: UUID, enabled: Bool) {
    do {
      _ = try store.setWorkflowEnabled(id: id, enabled: enabled)
      reloadLibrary()
      status = enabled ? "Workflow enabled." : "Workflow disabled."
    } catch {
      status = error.localizedDescription
    }
  }

  func reviewImportedWorkflow(id: UUID) {
    do {
      let reviewed = try store.reviewImportedWorkflow(id: id)
      reloadLibrary()
      status = "Reviewed “\(reviewed.name)”. It stays disabled until you enable it."
    } catch {
      status = error.localizedDescription
    }
  }

  // MARK: Quicklinks

  @discardableResult
  func saveQuicklink(_ quicklink: Quicklink) -> Bool {
    do {
      let clean = try quicklink.validated()
      try store.saveQuicklink(clean)
      reloadLibrary()
      status = "Saved quicklink “\(clean.name)”."
      return true
    } catch {
      status = error.localizedDescription
      return false
    }
  }

  func deleteQuicklink(id: UUID) {
    do {
      try store.deleteQuicklink(id: id)
      reloadLibrary()
      status = "Deleted quicklink."
    } catch {
      status = error.localizedDescription
    }
  }

  func setQuicklinkEnabled(id: UUID, enabled: Bool) {
    do {
      _ = try store.setQuicklinkEnabled(id: id, enabled: enabled)
      reloadLibrary()
      status = enabled ? "Quicklink enabled." : "Quicklink disabled."
    } catch {
      status = error.localizedDescription
    }
  }

  func reviewImportedQuicklink(id: UUID) {
    do {
      let reviewed = try store.reviewImportedQuicklink(id: id)
      reloadLibrary()
      status = "Reviewed “\(reviewed.name)”. It stays disabled until you enable it."
    } catch {
      status = error.localizedDescription
    }
  }

  private func reloadLibrary() {
    do {
      library = try store.loadLibrary()
      loadError = nil
    } catch {
      loadError = error.localizedDescription
    }
    refreshTriggerMonitor()
  }

  // MARK: Aliases and invocation

  func resolveAlias(_ phrase: String) -> WorkflowAliasTarget? {
    WorkflowAliasIndex(library: library).resolve(phrase)
  }

  /// Runs an alias or quicklink phrase. Returns nil when nothing matches. Every sensitive action
  /// still calls the approval hook; nothing is auto-approved.
  @discardableResult
  func runPhrase(_ phrase: String, parameters: [String: String] = [:]) async -> WorkflowRunResult? {
    guard let target = resolveAlias(phrase) else { return nil }
    let now = Date()
    switch target {
    case .workflow(let id):
      let invocation = WorkflowInvocation(
        source: .alias(phrase), occurredAt: now, workflowID: id)
      return await enqueueAndRun(workflowID: id, parameters: parameters, invocation: invocation)
    case .quicklink(let id):
      guard let quicklink = library.quicklinks.first(where: { $0.id == id }) else { return nil }
      let invocation = WorkflowInvocation(
        source: .quicklink(id), occurredAt: now, workflowID: quicklink.id)
      switch quicklink.action {
      case .workflow(let workflowID):
        return await enqueueAndRun(
          workflowID: workflowID, parameters: parameters, invocation: invocation)
      case .url(_), .openApp(_):
        guard quicklink.isRunnable else {
          status = "Quicklink “\(quicklink.name)” is disabled or awaiting review."
          return nil
        }
        let result = await makeRuntime().run(
          quicklink, in: library, parameters: parameters, invocation: invocation)
        await receiveResultSummary(result)
        return result
      }
    }
  }

  @discardableResult
  func runWorkflow(id: UUID, parameters: [String: String] = [:]) async -> WorkflowRunResult? {
    let invocation = WorkflowInvocation(
      source: .manual, occurredAt: Date(), workflowID: id)
    return await enqueueAndRun(workflowID: id, parameters: parameters, invocation: invocation)
  }

  private func enqueueAndRun(
    workflowID: UUID, parameters: [String: String], invocation: WorkflowInvocation
  ) async -> WorkflowRunResult? {
    guard let workflow = library.workflows.first(where: { $0.id == workflowID }) else {
      status = "Workflow was not found."
      return nil
    }
    do {
      let admission = try queue.enqueue(
        workflow: workflow, parameters: parameters, invocation: invocation,
        now: invocation.occurredAt)
      syncQueue()
      switch admission {
      case .enqueued(let runID):
        let results = await drainQueue()
        return results.last(where: { $0.id == runID })
      case .duplicate:
        status = "“\(workflow.name)” is already queued."
        return nil
      case .full:
        status = "The workflow queue is full. Wait for a run to finish."
        return nil
      }
    } catch {
      status = error.localizedDescription
      return nil
    }
  }

  // MARK: Runtime wiring

  private func makeRuntime() -> WorkflowRuntime {
    let hooks = WorkflowRuntimeHooks(
      observe: { [weak self] in
        guard let self else { throw Problem("Automation controller closed.") }
        return try await self.observeScreen()
      },
      perform: { [weak self] step, screen in
        guard let self else { throw Problem("Automation controller closed.") }
        try await self.performStep(step, screen)
      },
      approvals: { [weak self] in
        guard let self else { return Approvals() }
        return self.approvalsProvider()
      },
      safetyCheck: { [weak self] context in
        guard let self else { return .refuse("Safety check is unavailable.") }
        return self.safetyCheck(context)
      },
      requestApproval: { [weak self] request in
        guard let self else { return .deferred(reason: "Automation controller closed.") }
        return await self.awaitApproval(request)
      },
      intervene: { [weak self] intervention in
        guard let self else { return .cancel }
        return await self.awaitIntervention(intervention)
      },
      notify: { [weak self] notification in
        _ = await self?.receive(notification)
      },
      now: { Date() }
    )
    return WorkflowRuntime(hooks: hooks)
  }

  private func awaitApproval(
    _ request: WorkflowApprovalRequest
  ) async -> WorkflowApprovalDecision {
    guard isInteractive, approvalContinuation == nil, pendingApproval == nil else {
      return .deferred(reason: "Open Automations to approve this step.")
    }
    pendingApproval = request
    return await withCheckedContinuation { continuation in
      approvalContinuation = continuation
    }
  }

  /// Resolves the displayed approval request. Called by the approval sheet buttons.
  func resolveApproval(_ decision: WorkflowApprovalDecision) {
    guard let continuation = approvalContinuation else {
      pendingApproval = nil
      return
    }
    approvalContinuation = nil
    pendingApproval = nil
    continuation.resume(returning: decision)
  }

  private func awaitIntervention(
    _ intervention: WorkflowIntervention
  ) async -> WorkflowInterventionResponse {
    guard isInteractive, interventionContinuation == nil, pendingIntervention == nil else {
      return .stop
    }
    pendingIntervention = intervention
    return await withCheckedContinuation { continuation in
      interventionContinuation = continuation
    }
  }

  func resolveIntervention(_ response: WorkflowInterventionResponse) {
    guard let continuation = interventionContinuation else {
      pendingIntervention = nil
      return
    }
    interventionContinuation = nil
    pendingIntervention = nil
    continuation.resume(returning: response)
  }

  private func receive(_ notification: WorkflowNotification) async {
    notifications.insert(notification, at: 0)
    if notifications.count > 50 { notifications.removeLast(notifications.count - 50) }
    onNotification?(notification)
  }

  private func receiveResultSummary(_ result: WorkflowRunResult) async {
    switch result.outcome {
    case .completed:
      status = "Workflow “\(result.workflowName)” completed."
    case .stopped(let reason):
      status = reason
    case .failed(_, let reason):
      status = reason
    case .invalid(let reason):
      status = reason
    case .refused(_, let reason):
      status = "Refused: \(reason)"
    case .needsApproval(_, _, let reason):
      status = "Needs approval: \(reason)"
    case .declined(_, _):
      status = "Declined. Nothing else ran."
    case .cancelled:
      status = "Cancelled."
    }
  }

  // MARK: Queue and triggers

  func handleTriggerEvent(
    _ event: WorkflowTriggerEvent, calendar: Calendar = Calendar(identifier: .gregorian)
  ) async -> [WorkflowInvocation] {
    let invocations = triggerEngine.ingest(event, library: library, calendar: calendar)
    guard !invocations.isEmpty else { return [] }
    var admitted: [WorkflowInvocation] = []
    for invocation in invocations {
      guard let workflowID = invocation.workflowID,
        let workflow = library.workflows.first(where: { $0.id == workflowID && $0.isRunnable })
      else { continue }
      do {
        let admission = try queue.enqueue(
          workflow: workflow, invocation: invocation, now: event.occurredAt)
        if case .enqueued(_) = admission { admitted.append(invocation) }
      } catch {
        status = error.localizedDescription
      }
    }
    syncQueue()
    if !admitted.isEmpty {
      let results = await drainQueue()
      if let last = results.last {
        await receiveResultSummary(last)
      }
    }
    return admitted
  }

  /// Entry point for an EventKit or other calendar source wired by the host app.
  @discardableResult
  func ingestCalendarSignal(_ signal: WorkflowCalendarSignal) async -> [WorkflowInvocation] {
    await handleTriggerEvent(WorkflowTriggerEvent(kind: .calendar(signal)))
  }

  private func drainQueue() async -> [WorkflowRunResult] {
    let runtime = makeRuntime()
    let snapshot = library
    let submit = submitTask
    let results = await queue.drain { run in
      if let submit {
        return await submit(run)
      }
      guard let workflow = snapshot.workflows.first(where: { $0.id == run.workflowID }),
        workflow.isRunnable
      else {
        return WorkflowRunResult(
          id: run.id, workflowID: run.workflowID, workflowName: run.workflowName,
          invocation: run.invocation, startedAt: run.enqueuedAt, finishedAt: Date(),
          outcome: .invalid("Workflow is disabled or was deleted before it ran."), steps: [])
      }
      return await runtime.run(
        workflow, parameters: run.parameters, invocation: run.invocation, runID: run.id)
    }
    syncQueue()
    return results
  }

  func removeQueuedRun(id: UUID) {
    _ = queue.remove(id: id)
    syncQueue()
  }

  func clearFinishedQueue() {
    queue.clearFinished()
    syncQueue()
  }

  private func syncQueue() {
    queueEntries = queue.entries
    queueRevision += 1
  }

  func setTriggersEnabled(_ enabled: Bool) {
    guard enabled != triggersEnabled else { return }
    triggersEnabled = enabled
    if enabled {
      startTriggerMonitor()
      status =
        "Watching opted-in triggers while Windwake runs. Clipboard monitoring reads only the change counter."
    } else {
      triggerMonitor?.stop()
      status = "Automation triggers are off."
    }
  }

  private func startTriggerMonitor() {
    let monitor = triggerMonitor ?? WorkflowTriggerMonitor()
    triggerMonitor = monitor
    monitor.start(
      configuration: {
        [weak self] in self?.monitorConfiguration() ?? WorkflowTriggerMonitorConfiguration()
      },
      onEvent: { [weak self] event in
        Task { @MainActor in
          guard let self else { return }
          let results = await self.handleTriggerEvent(event)
          if !results.isEmpty {
            self.status = "A trigger queued \(results.count) workflow run(s)."
          }
        }
      })
  }

  private func monitorConfiguration() -> WorkflowTriggerMonitorConfiguration {
    var configuration = WorkflowTriggerMonitorConfiguration()
    var paths = Set<String>()
    for workflow in library.workflows where workflow.isRunnable {
      for trigger in workflow.triggers {
        switch trigger {
        case .schedule(_):
          configuration.pollsTime = true
        case .appLaunch(_):
          configuration.observesAppLaunches = true
        case .fileFolder(let path, _):
          paths.insert(path)
        case .calendar(_, _, _):
          break
        case .clipboardChange(let explicitOptIn):
          if explicitOptIn { configuration.observesClipboard = true }
        }
      }
    }
    configuration.watchedPaths = paths.sorted()
    return configuration
  }

  private func refreshTriggerMonitor() {
    guard triggersEnabled else { return }
    triggerMonitor?.refresh()
  }

  func shutdown() {
    triggerMonitor?.stop()
    triggerMonitor = nil
    triggersEnabled = false
  }

  // MARK: Import and export

  func previewImport(data: Data) {
    do {
      let preview = try store.importShare(data)
      pendingImport = preview
      showImportReview = true
      status = "Review the imported definitions before adding them. They stay disabled."
    } catch {
      pendingImport = nil
      showImportReview = false
      status = error.localizedDescription
    }
  }

  func confirmPendingImport() {
    guard let preview = pendingImport else { return }
    do {
      let result = try store.applyImport(preview)
      pendingImport = nil
      showImportReview = false
      reloadLibrary()
      status =
        "Imported \(result.workflowIDs.count) workflow(s) and \(result.quicklinkIDs.count) quicklink(s). They are disabled and untrusted until you review and enable each one."
    } catch {
      status = error.localizedDescription
    }
  }

  func cancelPendingImport() {
    pendingImport = nil
    showImportReview = false
  }

  func chooseImportFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.json]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.message = "Choose a Windwake workflow share to review as untrusted."
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      previewImport(data: try Data(contentsOf: url))
    } catch {
      status = error.localizedDescription
    }
  }

  func exportShareData(
    workflowIDs: [UUID]? = nil, includeQuicklinks: Bool = false, includeTriggers: Bool = false
  ) -> Data? {
    do {
      let data = try store.exportShare(
        workflowIDs: workflowIDs, includeQuicklinks: includeQuicklinks,
        includeTriggers: includeTriggers)
      status = "Prepared a share for another Mac. Triggers are \(includeTriggers ? "included" : "excluded")."
      return data
    } catch {
      status = error.localizedDescription
      return nil
    }
  }

  func exportShareToFile(
    workflowIDs: [UUID]? = nil, includeQuicklinks: Bool = false, includeTriggers: Bool = false
  ) {
    guard
      let data = exportShareData(
        workflowIDs: workflowIDs, includeQuicklinks: includeQuicklinks,
        includeTriggers: includeTriggers)
    else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = "windwake-workflow-share.json"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try data.write(to: url, options: .atomic)
      status = "Exported workflow share. Importing it elsewhere keeps it disabled until reviewed."
    } catch {
      status = error.localizedDescription
    }
  }

  func clearNotifications() {
    notifications.removeAll()
  }
}
