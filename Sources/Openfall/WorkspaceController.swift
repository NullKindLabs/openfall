import AppKit
import Foundation
import OpenfallCore
import SwiftUI

/// A launch request handed from the workspace UI/queue/retry planner to the host's task launcher.
struct TaskLaunchRequest: Equatable, Sendable {
  enum Source: Equatable, Sendable {
    case direct
    case queuedTask(UUID)
    case retry(UUID)
    case resume(UUID)
    case workflow(UUID)
  }

  let goal: String
  let origin: TaskOrigin
  let attempt: Int
  let retryOf: UUID?
  let favorite: Bool
  let profileID: UUID?
  let workflowID: UUID?
  let source: Source
}

/// App-layer task workspace: queue, active/pending approvals, searchable history, favorites,
/// workflows, timelines, screenshot/replay history, retry/resume, diagnostics, usage and latency.
/// Private mode hides local history and disables disk writes; no prompts or secrets are stored.
@MainActor @Observable final class WorkspaceController {
  private let fileStore: WorkspaceFileStore
  private let screenshotStore: ScreenshotHistoryStore

  private(set) var state: WorkspaceState
  private(set) var lastError: String?
  private(set) var lastDiagnostics: String?
  var workflows: [SavedWorkflow] = []

  @ObservationIgnored private var store: WorkspaceStore
  @ObservationIgnored private var currentTaskID: UUID?
  @ObservationIgnored private var tokenBaselines: [UUID: Int] = [:]
  @ObservationIgnored private var recordedEntryOutcomes: [UUID: [Int: AgentLoop.Entry.Outcome]] = [:]
  @ObservationIgnored private var pendingLaunch: TaskLaunchRequest?
  @ObservationIgnored private var pendingQueuedTaskID: UUID?
  @ObservationIgnored private var privateModeActive = false

  @ObservationIgnored var onLaunch: ((TaskLaunchRequest) -> String?)?
  @ObservationIgnored var onStop: ((UUID) -> Void)?
  @ObservationIgnored var onApprove: ((UUID, Bool) -> Void)?
  @ObservationIgnored var onResolveVisualConsent: ((UUID, UUID?, Bool) -> Void)?
  @ObservationIgnored var onRunWorkflow: ((SavedWorkflow) -> String?)?
  @ObservationIgnored var onDeleteReplay: ((UUID) -> Void)?
  @ObservationIgnored var onDeleteAllReplays: (() -> Void)?
  @ObservationIgnored var onRequestWipeMemory: (() -> Void)?
  @ObservationIgnored var privacyProvider: () -> PrivacyPolicy = { .default }
  @ObservationIgnored var memorySummaryProvider: () -> DiagnosticMemorySummary = { .none }
  @ObservationIgnored var captureStatusProvider: () -> CaptureStatus = { .accessibilityOnly }
  @ObservationIgnored var nowProvider: () -> Date = { Date() }
  @ObservationIgnored var pricing = PricingTable()

  nonisolated static func defaultFileStore() -> WorkspaceFileStore {
    WorkspaceFileStore(file: applicationSupportDirectory().appendingPathComponent("workspace.json"))
  }

  nonisolated static func defaultScreenshotStore() -> ScreenshotHistoryStore {
    ScreenshotHistoryStore(
      rootURL: applicationSupportDirectory().appendingPathComponent("screenshots", isDirectory: true))
  }

  private nonisolated static func applicationSupportDirectory() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support", isDirectory: true)
    return base.appendingPathComponent("app.openfall.desktop", isDirectory: true)
  }

  init(fileStore: WorkspaceFileStore? = nil, screenshotStore: ScreenshotHistoryStore? = nil) {
    let resolvedFileStore = fileStore ?? Self.defaultFileStore()
    let resolvedScreenshotStore = screenshotStore ?? Self.defaultScreenshotStore()
    self.fileStore = resolvedFileStore
    self.screenshotStore = resolvedScreenshotStore
    var loadedState = WorkspaceState()
    var loadError: String?
    do {
      loadedState = try resolvedFileStore.load()
    } catch {
      loadError = error.localizedDescription
    }
    self.store = WorkspaceStore(state: loadedState)
    self.state = loadedState
    self.lastError = loadError
  }

  // MARK: Derived collections

  var activeTasks: [WorkspaceTask] { state.tasks.filter { $0.isActive }.sorted { $0.updatedAt > $1.updatedAt } }
  var queuedTasks: [WorkspaceTask] { state.tasks.filter { $0.status == .queued }.sorted { $0.createdAt < $1.createdAt } }
  var historyTasks: [WorkspaceTask] { state.tasks.filter { $0.status.isTerminal }.sorted { $0.updatedAt > $1.updatedAt } }
  var favoriteTasks: [WorkspaceTask] { state.tasks.filter(\.favorite).sorted { $0.updatedAt > $1.updatedAt } }
  var pendingApprovals: [PendingApproval] { state.pendingApprovals.sorted { $0.createdAt < $1.createdAt } }
  var usageSummary: UsageSummary { UsageSummarizer.summarize(state.usage) }
  var latencySummary: LatencySummary { PerformanceMetrics.summarize(state.performance) }
  var networkActivity: [NetworkActivityEntry] { state.networkActivity.entries.reversed() }
  var screenshots: [ScreenshotHistoryEntry] { state.screenshotHistory.sorted { $0.createdAt > $1.createdAt } }
  var replays: [ReplayHistoryReference] { state.replayHistory.sorted { $0.endedAt > $1.endedAt } }

  func task(id: UUID) -> WorkspaceTask? { state.tasks.first { $0.id == id } }
  func pendingApproval(for taskID: UUID) -> PendingApproval? {
    state.pendingApprovals.first { $0.taskID == taskID }
  }

  func search(
    text: String = "",
    favoritesOnly: Bool = false,
    statuses: Set<TaskStatus> = [],
    sort: WorkspaceSort = .newest,
    includeActive: Bool = true
  ) -> [WorkspaceTask] {
    storeSearch(
      WorkspaceSearchQuery(
        text: text, statuses: statuses, favoritesOnly: favoritesOnly,
        sort: sort, includeActive: includeActive))
  }

  private func storeSearch(_ query: WorkspaceSearchQuery) -> [WorkspaceTask] {
    WorkspaceStore(state: state).search(query)
  }

  // MARK: Mutation plumbing

  private func mutate(_ body: (inout WorkspaceStore) -> Void) {
    body(&store)
    state = store.state
  }

  private var isPrivate: Bool {
    privateModeActive || privacyProvider().privateMode
  }

  private func persist() {
    guard !isPrivate else { return }
    do {
      try fileStore.save(state)
      if lastError != nil { lastError = nil }
    } catch {
      lastError = error.localizedDescription
    }
  }

  private func commit(_ body: (inout WorkspaceStore) -> Void) {
    mutate(body)
    persist()
  }

  func handlePrivateModeChanged(_ isPrivateMode: Bool) {
    if isPrivateMode {
      privateModeActive = true
      mutate { $0 = WorkspaceStore() }
    } else {
      privateModeActive = false
      refreshFromDisk()
    }
  }

  func refreshFromDisk() {
    do {
      let loaded = try fileStore.load()
      store = WorkspaceStore(state: loaded)
      state = loaded
      lastError = nil
    } catch {
      lastError = error.localizedDescription
    }
  }

  // MARK: Queue, retry, resume, workflows

  @discardableResult
  func enqueue(goal: String, origin: TaskOrigin = .typed) -> WorkspaceTask? {
    let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      lastError = "Enter a task before adding it to the queue."
      return nil
    }
    var created: WorkspaceTask?
    commit { store in
      created = store.enqueue(
        goal: trimmed, origin: origin,
        profileID: privacyProvider().activeProfileID, now: nowProvider())
    }
    return created
  }

  @discardableResult
  func runNow(goal: String, origin: TaskOrigin = .typed) -> String? {
    let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      lastError = "Enter a task before running it."
      return lastError
    }
    let request = TaskLaunchRequest(
      goal: trimmed, origin: origin, attempt: 1, retryOf: nil, favorite: false,
      profileID: privacyProvider().activeProfileID, workflowID: nil, source: .direct)
    return beginLaunch(request)
  }

  @discardableResult
  func startNextQueued() -> String? {
    guard let next = queuedTasks.first else { return nil }
    let request = TaskLaunchRequest(
      goal: next.goal,
      origin: next.origin == .typed ? .queue : next.origin,
      attempt: next.attempt,
      retryOf: next.retryOf,
      favorite: next.favorite,
      profileID: next.profileID ?? privacyProvider().activeProfileID,
      workflowID: next.workflowID,
      source: .queuedTask(next.id))
    return beginLaunch(request)
  }

  @discardableResult
  func requestRetry(taskID: UUID) -> String? {
    guard let task = task(id: taskID), let plan = RetryResumePlanner.retryPlan(for: task) else {
      lastError = "Only finished or stopped tasks can be retried."
      return lastError
    }
    let request = TaskLaunchRequest(
      goal: plan.launchGoal, origin: plan.origin, attempt: plan.attempt, retryOf: plan.retryOf,
      favorite: plan.favorite, profileID: plan.profileID, workflowID: plan.workflowID,
      source: .retry(plan.sourceTaskID))
    return beginLaunch(request)
  }

  @discardableResult
  func requestResume(taskID: UUID) -> String? {
    guard let task = task(id: taskID), let plan = RetryResumePlanner.resumePlan(for: task) else {
      lastError = "Only interrupted, failed, or stopped tasks can be resumed."
      return lastError
    }
    let request = TaskLaunchRequest(
      goal: plan.launchGoal, origin: plan.origin, attempt: plan.attempt, retryOf: plan.retryOf,
      favorite: plan.favorite, profileID: plan.profileID, workflowID: plan.workflowID,
      source: .resume(plan.sourceTaskID))
    return beginLaunch(request)
  }

  private func beginLaunch(_ request: TaskLaunchRequest) -> String? {
    guard let onLaunch else {
      lastError = "Task launcher is not connected yet."
      return lastError
    }
    let previousLaunch = pendingLaunch
    let previousQueued = pendingQueuedTaskID
    pendingLaunch = request
    if case .queuedTask(let queuedID) = request.source {
      pendingQueuedTaskID = queuedID
    } else {
      pendingQueuedTaskID = nil
    }
    if let problem = onLaunch(request) {
      pendingLaunch = previousLaunch
      pendingQueuedTaskID = previousQueued
      lastError = problem
      return problem
    }
    lastError = nil
    return nil
  }

  /// Maps catalog token pricing (if advertised) into the estimator table. Nil rates are skipped;
  /// every resulting cost is still labelled an estimate, never a billing ledger.
  func updatePricing(from models: [ModelDescriptor]) {
    let entries: [TokenPricing] = models.compactMap { model in
      guard let pricing = model.pricing,
        let input = pricing.inputUSDPerMillionTokens,
        let output = pricing.outputUSDPerMillionTokens
      else { return nil }
      return TokenPricing(
        modelID: model.id, inputUSDPerMillionTokens: input, outputUSDPerMillionTokens: output)
    }
    let next = PricingTable(entries: entries)
    if next != pricing { pricing = next }
  }

  @discardableResult
  func runWorkflow(_ workflow: SavedWorkflow) -> String? {
    guard let onRunWorkflow else {
      lastError = "Workflow runner is not connected yet."
      return lastError
    }
    let problem = onRunWorkflow(workflow)
    lastError = problem
    return problem
  }

  // MARK: Active approvals & stop

  @discardableResult
  func approvePending(approvalID: UUID, approved: Bool) -> Bool {
    guard let approval = state.pendingApprovals.first(where: { $0.id == approvalID }) else {
      return false
    }
    commit { store in
      _ = store.resolvePendingApproval(
        taskID: approval.taskID, approved: approved, now: nowProvider())
    }
    switch approval.kind {
    case .confirmation, .memoryConsent:
      onApprove?(approval.taskID, approved)
    case .visualConsent:
      onResolveVisualConsent?(approval.taskID, approval.requestID, approved)
    case .question:
      break
    }
    return true
  }

  func stopTask(taskID: UUID) {
    guard let task = task(id: taskID) else { return }
    if task.status == .queued {
      commit { _ = $0.cancelQueued(taskID: taskID, now: nowProvider()) }
      return
    }
    if task.status == .pendingApproval {
      // Resolve any pending UI approval as declined, then ask host to stop the loop.
      commit { store in
        _ = store.resolvePendingApproval(taskID: taskID, approved: false, now: nowProvider())
      }
    }
    onStop?(taskID)
  }

  @discardableResult
  func toggleFavorite(taskID: UUID) -> Bool {
    var result = false
    commit { result = $0.toggleFavorite(taskID: taskID, now: nowProvider()) }
    return result
  }

  @discardableResult
  func cancelQueued(taskID: UUID) -> Bool {
    var result = false
    commit { result = $0.cancelQueued(taskID: taskID, now: nowProvider()) }
    return result
  }

  func deleteTask(id: UUID) {
    commit { $0.deleteTask(id: id) }
  }

  func clearHistory() {
    commit { $0.clearHistory() }
  }

  // MARK: AgentLoop observation

  private func grantedApps(for goal: String) -> [String] {
    AgentPolicy.appsNamed(in: goal, installed: Array(Desktop.apps.keys))
  }

  func observeLoop(loop: AgentLoop, state loopState: AgentLoop.State, selection: ModelSelection?) {
    let now = nowProvider()
    let policy = privacyProvider()
    if isPrivate {
      if !loopState.isActive {
        currentTaskID = nil
      }
      return
    }
    let taskID = loop.activeTaskID
    if loopState.isActive {
      if currentTaskID != taskID {
        currentTaskID = taskID
        tokenBaselines[taskID] = loop.tokens
        recordedEntryOutcomes[taskID] = [:]
        let launch = pendingLaunch
        pendingLaunch = nil
        let queuedID = pendingQueuedTaskID
        pendingQueuedTaskID = nil
        var adoptedQueued = false
        mutate { store in
          if let queuedID, store.task(id: queuedID) != nil {
            _ = store.adoptRunningTask(
              queuedTaskID: queuedID, loopTaskID: taskID, startedAt: now, now: now)
            store.updateProgress(
              taskID: taskID, grantedApps: grantedApps(for: loop.goal), now: now)
            adoptedQueued = true
          }
        }
        if !adoptedQueued {
          let goal = launch?.goal ?? loop.goal
          mutate { store in
            _ = store.beginRunning(
              taskID: taskID,
              goal: goal,
              origin: launch?.origin ?? .typed,
              profileID: launch?.profileID ?? policy.activeProfileID,
              retryOf: launch?.retryOf,
              attempt: launch?.attempt ?? 1,
              workflowID: launch?.workflowID,
              grantedApps: grantedApps(for: goal),
              now: now)
          }
        }
        persist()
      }
      syncLoopLog(taskID: taskID, loop: loop, now: now)
      let tokens = max(0, loop.tokens - (tokenBaselines[taskID] ?? loop.tokens))
      mutate { store in
        store.updateProgress(
          taskID: taskID,
          tokenCount: tokens,
          thinkTimeSeconds: loop.thinkTime,
          actTimeSeconds: loop.actTime,
          now: now)
        switch loopState {
        case .confirming(let step, let reason):
          _ = store.setPendingApproval(
            taskID: taskID, kind: .confirmation, summary: step, reason: reason, now: now)
        case .asking(let prompt):
          if let requestID = loop.pendingVisualConsentID {
            _ = store.setPendingApproval(
              taskID: taskID, kind: .visualConsent,
              summary: "Screenshot upload approval", reason: prompt,
              requestID: requestID, now: now)
          } else {
            _ = store.setPendingApproval(
              taskID: taskID, kind: .question,
              summary: "Answer needed", reason: prompt, now: now)
          }
        case .thinking, .acting:
          if store.pendingApproval(for: taskID) != nil {
            store.clearPendingApproval(taskID: taskID, now: now)
          }
        default:
          break
        }
      }
      persist()
      return
    }

    // Terminal states: finished / stopped / idle.
    guard let trackedID = currentTaskID ?? (store.task(id: taskID) != nil ? taskID : nil) else {
      return
    }
    syncLoopLog(taskID: trackedID, loop: loop, now: now)
    if let existing = store.task(id: trackedID), existing.status.isTerminal {
      currentTaskID = nil
      recordedEntryOutcomes[trackedID] = nil
      tokenBaselines[trackedID] = nil
      return
    }
    let terminalStatus: TaskStatus
    var resultSummary: String?
    var errorSummary: String?
    switch loopState {
    case .finished(let text):
      terminalStatus = .completed
      resultSummary = text
    case .stopped(let reason):
      terminalStatus = .stopped
      errorSummary = reason
    case .idle:
      terminalStatus = .stopped
      errorSummary = "Task cleared."
    default:
      return
    }
    let tokens = max(0, loop.tokens - (tokenBaselines[trackedID] ?? loop.tokens))
    let existing = store.task(id: trackedID)
    let started = existing?.startedAt ?? existing?.createdAt ?? now
    let durationMs = max(0, Int(now.timeIntervalSince(started) * 1000))
    var recordedTask: WorkspaceTask?
    mutate { store in
      recordedTask = store.finishTask(
        taskID: trackedID,
        status: terminalStatus,
        resultSummary: resultSummary,
        errorSummary: errorSummary,
        tokenCount: tokens,
        thinkTimeSeconds: loop.thinkTime,
        actTimeSeconds: loop.actTime,
        durationMs: durationMs,
        now: now)
      if let selection, tokens > 0 {
        let cost = CostEstimator.estimate(
          pricing: pricing.pricing(for: selection.modelID),
          inputTokens: nil, outputTokens: nil, totalTokens: tokens)
        store.recordUsage(
          UsageRecord(
            taskID: trackedID, timestamp: now, provider: selection.provider,
            modelID: selection.modelID, totalTokens: tokens,
            estimatedCostUSD: cost?.amountUSD))
        store.recordNetwork(
          NetworkActivityEntry(
            timestamp: now,
            host: selection.provider.inferenceURL.host() ?? "unknown",
            method: "POST",
            purpose: .modelInference,
            taskID: trackedID,
            accountLabel: selection.account.displayLabel,
            outcome: "\(terminalStatus.title) · \(tokens) tokens"))
      }
      store.recordLatency(
        LatencyRecord(
          taskID: trackedID, timestamp: now, totalDurationMs: durationMs,
          modelTimeMs: Int(loop.thinkTime * 1000),
          actionTimeMs: Int(loop.actTime * 1000),
          stepCount: loop.log.count,
          tokens: tokens))
      _ = store.prune(policy: policy.retention, now: now)
    }
    persist()
    currentTaskID = nil
    recordedEntryOutcomes[trackedID] = nil
    tokenBaselines[trackedID] = nil
    if recordedTask == nil, lastError == nil {
      lastError = "Could not finalize the task record."
    }
  }

  private func syncLoopLog(taskID: UUID, loop: AgentLoop, now: Date) {
    var outcomes = recordedEntryOutcomes[taskID] ?? [:]
    var newEvents: [(ExecutionEventKind, String)] = []
    for entry in loop.log {
      if let previous = outcomes[entry.id] {
        if previous != entry.outcome {
          outcomes[entry.id] = entry.outcome
          if entry.outcome != .running && entry.outcome != .done {
            newEvents.append(
              (ActionSummaryBuilder.timelineKind(for: entry.outcome),
               ActionSummaryBuilder.summarize(entry)))
          }
        }
      } else {
        outcomes[entry.id] = entry.outcome
        newEvents.append(
          (ActionSummaryBuilder.timelineKind(for: entry.outcome),
           ActionSummaryBuilder.summarize(entry)))
      }
    }
    recordedEntryOutcomes[taskID] = outcomes
    guard !newEvents.isEmpty else { return }
    mutate { store in
      for (kind, summary) in newEvents {
        _ = store.appendEvent(taskID: taskID, kind: kind, summary: summary, now: now)
      }
    }
  }

  // MARK: Screenshot, replay, network, diagnostics

  func recordScreenshot(_ frame: CapturedFrame, attestation: ScreenshotRedactionAttestation) {
    let policy = privacyProvider()
    guard !policy.privateMode else { return }
    let now = nowProvider()
    var relativePath: String?
    if policy.capture.storeScreenshotFiles {
      if attestation.applied {
        do {
          relativePath = try screenshotStore.saveRedactedJPEG(id: frame.id, data: frame.imageData)
        } catch {
          lastError = error.localizedDescription
        }
      } else {
        lastError = "Refused to store screenshot without redaction attestation."
      }
    }
    let entry = ScreenshotHistoryEntry(
      id: frame.id,
      taskID: frame.taskID ?? currentTaskID,
      createdAt: now,
      targetAppName: frame.targetAppName,
      width: frame.width,
      height: frame.height,
      byteCount: frame.imageData.count,
      redactionApplied: attestation.applied,
      redactionRegionCount: attestation.regionCount,
      wholeFrameRedacted: attestation.wholeFrameRedacted,
      source: frame.source,
      relativePath: relativePath)
    commit { store in
      store.addScreenshot(entry)
      _ = store.prune(policy: policy.retention, now: now)
    }
  }

  func recordReplay(_ record: ScreenReplayRecord) {
    let policy = privacyProvider()
    guard !policy.privateMode else { return }
    let now = nowProvider()
    let reference = ReplayHistoryReference(record: record, taskID: currentTaskID)
    commit { store in
      store.upsertReplay(reference)
      _ = store.prune(policy: policy.retention, now: now)
    }
  }

  func syncReplays(from records: [ScreenReplayRecord]) {
    let policy = privacyProvider()
    guard !policy.privateMode else { return }
    var existingByID: [UUID: ReplayHistoryReference] = [:]
    for item in state.replayHistory { existingByID[item.id] = item }
    let refs = records.map { record in
      ReplayHistoryReference(record: record, taskID: existingByID[record.id]?.taskID ?? currentTaskID)
    }
    guard refs != state.replayHistory else { return }
    commit { store in
      store.state.replayHistory = refs
      _ = store.prune(policy: policy.retention, now: nowProvider())
    }
  }

  func deleteScreenshot(id: UUID) {
    if let entry = state.screenshotHistory.first(where: { $0.id == id }) {
      screenshotStore.delete(id: id, relativePath: entry.relativePath)
    }
    commit { $0.removeScreenshot(id: id) }
  }

  func deleteReplay(id: UUID) {
    onDeleteReplay?(id)
    commit { $0.removeReplay(id: id) }
  }

  func deleteAllReplays() {
    onDeleteAllReplays?()
    commit { $0.clearReplays() }
  }

  func recordNetwork(_ entry: NetworkActivityEntry) {
    guard !isPrivate else { return }
    commit { store in
      store.recordNetwork(entry)
      store.state.networkActivity.limit = privacyProvider().networkActivityLimit
      store.state.networkActivity.prune(keeping: privacyProvider().networkActivityLimit)
    }
  }

  // MARK: Wipe

  func wipe(_ scope: WipeScope) {
    guard !scope.isEmpty else { return }
    mutate { $0.wipe(scope) }
    if scope.contains(.screenshots) {
      screenshotStore.deleteAll()
    }
    if scope.contains(.replays) {
      onDeleteAllReplays?()
    }
    if scope.contains(.memory) {
      onRequestWipeMemory?()
    }
    if scope.contains(.diagnostics) {
      lastDiagnostics = nil
    }
    let workspaceDiskScopes: WipeScope = [
      .history, .timeline, .screenshots, .replays, .networkActivity, .usage, .performance,
    ]
    if isPrivate && !scope.intersection(workspaceDiskScopes).isEmpty {
      do {
        try fileStore.deleteArchive()
      } catch {
        lastError = error.localizedDescription
      }
    } else {
      persist()
    }
  }

  // MARK: Diagnostics

  @discardableResult
  func exportDiagnostics() -> String {
    let json = DiagnosticExporter.redactedJSON(
      state: state,
      policy: privacyProvider(),
      captureStatus: captureStatusProvider(),
      memorySummary: memorySummaryProvider(),
      appVersion: "Windwake 0.2",
      homeDirectory: NSHomeDirectory())
    lastDiagnostics = json
    return json
  }

  func clearDiagnosticsPreview() {
    lastDiagnostics = nil
  }
}
