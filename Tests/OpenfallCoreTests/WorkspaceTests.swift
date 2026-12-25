import Foundation
import OpenfallCore

/// Offline fixture tests for the task workspace, queue, approvals, retries/resume, usage/latency,
/// retention/wipe, redacted diagnostics, and optional screenshot history storage.
struct WorkspaceTests {
  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OpenfallWorkspaceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func permissions(_ url: URL) -> Int? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue
  }

  func queueFavoritesSearchAndPersistence() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("workspace.json")
    let fileStore = WorkspaceFileStore(file: file)
    var store = WorkspaceStore()

    let first = store.enqueue(goal: "Open Notes and draft password=hunter2-secret", origin: .typed)
    let second = store.enqueue(goal: "Send weekly report", origin: .voice, favorite: true)
    expect(first.status == .queued)
    expect(store.queuedTasks.map(\.id) == [first.id, second.id])
    // Stored goals are redacted at rest.
    expect(!first.goal.contains("hunter2-secret"))
    expect(first.goal.contains("[redacted"))

    let popped = try require(store.popNextQueued())
    expect(popped.id == first.id)
    let loopID = UUID()
    let adopted = try require(
      store.adoptRunningTask(
        queuedTaskID: first.id, loopTaskID: loopID, startedAt: popped.startedAt ?? Date()))
    expect(adopted.id == loopID)
    expect(adopted.status == .running)
    expect(store.task(id: first.id) == nil)

    _ = store.appendEvent(taskID: loopID, kind: .action, summary: "Clicked “Save”")
    _ = store.finishTask(
      taskID: loopID, status: .completed,
      resultSummary: "Saved report with api_key=sk-abc123456789",
      tokenCount: 321, thinkTimeSeconds: 1.5, actTimeSeconds: 0.5, durationMs: 2100)
    let completed = try require(store.task(id: loopID))
    expect(completed.status == .completed)
    expect(completed.resultSummary?.contains("sk-abc123456789") == false)
    expect(completed.resultSummary?.contains("[redacted") == true)
    expect(completed.timeline.last?.kind == .completed)
    _ = store.toggleFavorite(taskID: loopID)

    // Search by result text, action summary, status and favorites only.
    let searchable = WorkspaceStore(state: store.state)
    expect(searchable.search(WorkspaceSearchQuery(text: "Save")).map(\.id) == [loopID])
    expect(searchable.search(WorkspaceSearchQuery(text: "weekly")).map(\.id) == [second.id])
    expect(searchable.search(WorkspaceSearchQuery(favoritesOnly: true)).count == 2)
    expect(searchable.search(WorkspaceSearchQuery(statuses: [.completed])).map(\.id) == [loopID])
    expect(searchable.search(WorkspaceSearchQuery(text: "Save", includeActive: false)).map(\.id) == [loopID])

    try fileStore.save(store.state)
    expect(permissions(file) == 0o600)
    expect(permissions(directory) == 0o700)
    let loaded = try fileStore.load()
    expect(loaded.tasks.map(\.id) == store.state.tasks.map(\.id))
    expect(loaded.tasks.map(\.status) == store.state.tasks.map(\.status))
    expect(loaded.tasks.map(\.goal) == store.state.tasks.map(\.goal))
    expect(loaded.usage == store.state.usage)
    expect(loaded.tasks.count == 2)

    // Corrupt and unsupported files fail closed.
    try Data("not-json".utf8).write(to: file)
    expect(throws: Problem.self) { _ = try fileStore.load() }
    try Data("{\"schemaVersion\":999,\"tasks\":[]}".utf8).write(to: file)
    expect(throws: Problem.self) { _ = try fileStore.load() }
    expect(throws: Problem.self) {
      _ = try WorkspaceFileStore(file: URL(string: "https://example.com/workspace.json")!).load()
    }
  }

  func pendingApprovalsTimelineAndStop() throws {
    let store = WorkspaceStore()
    var live = store
    let loopID = UUID()
    _ = live.beginRunning(taskID: loopID, goal: "Delete old files", origin: .typed)
    let first = try require(
      live.setPendingApproval(
        taskID: loopID, kind: .confirmation, summary: "Click “Delete”",
        reason: "This may be hard to undo."))
    let duplicate = try require(
      live.setPendingApproval(
        taskID: loopID, kind: .confirmation, summary: "Click “Delete”",
        reason: "This may be hard to undo."))
    expect(first.id == duplicate.id)
    expect(live.task(id: loopID)?.status == .pendingApproval)
    expect(live.state.pendingApprovals.count == 1)

    let resolved = try require(live.resolvePendingApproval(taskID: loopID, approved: false))
    expect(resolved.id == first.id)
    expect(live.state.pendingApprovals.isEmpty)
    expect(live.task(id: loopID)?.status == .running)
    expect(live.task(id: loopID)?.timeline.map(\.kind).contains(.approvalRequested) == true)
    expect(live.task(id: loopID)?.timeline.map(\.kind).contains(.declined) == true)

    _ = live.setPendingApproval(
      taskID: loopID, kind: .question, summary: "Answer needed",
      reason: "Where should the files go?")
    live.clearPendingApproval(taskID: loopID)
    expect(live.state.pendingApprovals.isEmpty)
    expect(live.task(id: loopID)?.status == .running)

    let stopped = try require(
      live.finishTask(
        taskID: loopID, status: .stopped, errorSummary: "Stopped with Esc.",
        tokenCount: 12, durationMs: 500))
    expect(stopped.status == .stopped)
    expect(stopped.errorSummary == "Stopped with Esc.")
    expect(live.finishTask(taskID: loopID, status: .completed)?.status == .stopped)

    // Concise summaries redact and bound long values.
    let redacted = ActionSummaryBuilder.summarizeResult(
      "Bearer abcdefgh12345678 and sam@example.com")
    expect(!redacted.contains("abcdefgh12345678"))
    expect(!redacted.contains("sam@example.com"))
    expect(redacted.contains("redacted"))
    expect(ActionSummaryBuilder.summarizeError(String(repeating: "x", count: 900)).count <= 300)
  }

  func retryAndResumePlans() throws {
    var store = WorkspaceStore()
    let task = store.enqueue(goal: "Fill the timesheet", origin: .typed)
    _ = store.beginRunning(taskID: task.id, goal: task.goal, origin: .typed)
    _ = store.appendEvent(taskID: task.id, kind: .action, summary: "Clicked “Open timesheet”")
    _ = store.appendEvent(taskID: task.id, kind: .action, summary: "Typed hours")
    _ = store.finishTask(
      taskID: task.id, status: .failed, errorSummary: "Network error", durationMs: 900)
    let failed = try require(store.task(id: task.id))

    let resume = try require(RetryResumePlanner.resumePlan(for: failed))
    expect(resume.kind == .resume)
    expect(resume.origin == .resume)
    expect(resume.attempt == 2)
    expect(resume.retryOf == failed.id)
    expect(resume.sourceTaskID == failed.id)
    expect(resume.completedActions == ["Clicked “Open timesheet”", "Typed hours"])
    expect(resume.resumeNote?.contains("Clicked “Open timesheet”") == true)
    expect(resume.launchGoal.contains("Resume context:"))
    expect(resume.launchGoal.hasPrefix(failed.goal))

    let retry = try require(RetryResumePlanner.retryPlan(for: failed))
    expect(retry.kind == .retry)
    expect(retry.origin == .retry)
    expect(retry.launchGoal == failed.goal)
    expect(retry.attempt == 2)

    let active = WorkspaceTask(goal: "Still running", status: .running)
    expect(RetryResumePlanner.retryPlan(for: active) == nil)
    expect(RetryResumePlanner.resumePlan(for: active) == nil)
    let completed = WorkspaceTask(goal: "Done", status: .completed, attempt: 1)
    expect(RetryResumePlanner.resumePlan(for: completed) == nil)
    expect(RetryResumePlanner.retryPlan(for: completed)?.attempt == 2)
  }

  func usageCostAndLatencySummaries() throws {
    let pricing = TokenPricing(
      modelID: "model-a", inputUSDPerMillionTokens: 2, outputUSDPerMillionTokens: 8)
    let split = try require(
      CostEstimator.estimate(
        pricing: pricing, inputTokens: 1_000_000, outputTokens: 1_000_000, totalTokens: 2_000_000))
    expect(abs(split.amountUSD - 10) < 0.0001)
    expect(split.isEstimated)
    let estimated = try require(
      CostEstimator.estimate(pricing: pricing, inputTokens: nil, outputTokens: nil, totalTokens: 1_000_000))
    expect(abs(estimated.amountUSD - 2) < 0.0001)
    expect(estimated.note.contains("input rate"))
    expect(CostEstimator.estimate(pricing: nil, inputTokens: nil, outputTokens: nil, totalTokens: 10) == nil)

    let table = PricingTable(entries: [pricing])
    expect(table.pricing(for: "MODEL-A")?.outputUSDPerMillionTokens == 8)

    var store = WorkspaceStore()
    store.recordUsage(
      UsageRecord(
        provider: .go, modelID: "model-a", totalTokens: 1_000_000,
        estimatedCostUSD: 2.0))
    store.recordUsage(
      UsageRecord(provider: .go, modelID: "model-b", totalTokens: 500_000))
    let usage = store.usageSummary()
    expect(usage.requestCount == 2)
    expect(usage.totalTokens == 1_500_000)
    expect(usage.pricedRecordCount == 1)
    expect(usage.unpricedRecordCount == 1)
    expect(usage.totalEstimatedCostUSD == 2.0)
    expect(usage.allCostsEstimated)
    expect(usage.costLabel.contains("est."))

    store.recordLatency(
      LatencyRecord(totalDurationMs: 100, modelTimeMs: 40, actionTimeMs: 50, stepCount: 1, tokens: 10))
    store.recordLatency(
      LatencyRecord(totalDurationMs: 200, modelTimeMs: 80, actionTimeMs: 100, stepCount: 2, tokens: 30))
    store.recordLatency(
      LatencyRecord(totalDurationMs: 1000, modelTimeMs: 300, actionTimeMs: 600, stepCount: 5, tokens: 100))
    let latency = store.latencySummary()
    expect(latency.count == 3)
    expect(abs(latency.averageTotalMs - 1300.0 / 3.0) < 0.01)
    expect(latency.p95TotalMs == 1000)
    expect(abs(latency.averageModelMs - 140) < 0.01)
    expect(abs(latency.averageActionMs - 250) < 0.01)
    expect(latency.averageTokensPerSecond != nil)
  }

  func redactedDiagnosticsExport() throws {
    var store = WorkspaceStore()
    let task = store.enqueue(
      goal: "Email sam@example.com about api_key=sk-abc123456789", origin: .voice)
    _ = store.beginRunning(taskID: task.id, goal: task.goal, origin: .voice)
    _ = store.appendEvent(
      taskID: task.id, kind: .action,
      summary: "Typed password=hunter2 into login and Bearer abcdefgh12345678")
    _ = store.finishTask(
      taskID: task.id, status: .failed,
      errorSummary: "Failed with token=supersecret123", durationMs: 450)
    store.recordNetwork(
      NetworkActivityEntry(
        host: "user:pass@api.example.com/path?token=leak", method: "POST",
        purpose: .modelInference, outcome: "Bearer abcdefgh12345678"))
    store.recordUsage(
      UsageRecord(
        provider: .go, modelID: "model-a", totalTokens: 100, estimatedCostUSD: 0.001))
    store.recordLatency(LatencyRecord(totalDurationMs: 450, tokens: 100))

    var policy = PrivacyPolicy()
    policy.profiles = [PermissionProfile(name: "work password=hunter2", appRules: [])]
    let status = CaptureStatus.live(
      target: "Brave Browser · sam@example.com", sampledFrames: 3,
      droppedIdleFrames: 4, isRecording: false, recordingSeconds: 5)
    let json = DiagnosticExporter.redactedJSON(
      state: store.state, policy: policy, captureStatus: status,
      memorySummary: DiagnosticMemorySummary(
        memoryEnabled: true, privateMode: false, entryCount: 4, expiredCount: 1),
      appVersion: "Windwake test", osVersion: "macOS test",
      generatedAt: Date(timeIntervalSince1970: 1_800_000_000),
      homeDirectory: "/Users/sam")

    for secret in [
      "hunter2", "sk-abc123456789", "abcdefgh12345678", "supersecret123",
      "sam@example.com", "token=leak", "user:pass",
    ] {
      expect(!json.contains(secret))
    }
    expect(json.contains("[redacted"))
    expect(json.contains("\"memory\""))
    expect(json.contains("\"storeScreenshotFiles\""))
    expect(json.contains("private-browsing") == false)
    let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8))
    expect(parsed is [String: Any])
  }

  func screenshotHistoryStoreAndRetention() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let root = directory.appendingPathComponent("screenshots", isDirectory: true)
    let store = ScreenshotHistoryStore(rootURL: root)
    let id = UUID()
    let relative = try store.saveRedactedJPEG(id: id, data: Data([0xFF, 0xD8, 0xFF, 0xD9]))
    expect(relative == ScreenshotHistoryStore.relativePath(for: id))
    expect(ScreenshotHistoryStore.isSafeRelativePath(relative))
    expect(!ScreenshotHistoryStore.isSafeRelativePath("../evil/screenshot.jpg"))
    expect(!ScreenshotHistoryStore.isSafeRelativePath("/tmp/screenshot.jpg"))
    expect(!ScreenshotHistoryStore.isSafeRelativePath("\(id.uuidString)/other.jpg"))

    let entry = ScreenshotHistoryEntry(
      id: id, taskID: nil, targetAppName: "Brave Browser", width: 640, height: 480,
      byteCount: 4, redactionApplied: true, redactionRegionCount: 2,
      wholeFrameRedacted: false, source: .still, relativePath: relative)
    let fileURL = try require(store.fileURL(for: entry))
    expect(FileManager.default.fileExists(atPath: fileURL.path))
    expect(permissions(fileURL) == 0o600)
    expect(permissions(root.appendingPathComponent(id.uuidString)) == 0o700)
    expect(entry.redactionSummary == "2 region(s) redacted")
    expect(store.totalBytes(entries: [entry]) == 4)

    let forged = ScreenshotHistoryEntry(
      id: UUID(), taskID: nil, targetAppName: "Brave Browser", width: 1, height: 1,
      byteCount: 4, redactionApplied: true, redactionRegionCount: 0,
      wholeFrameRedacted: false, source: .still, relativePath: relative)
    expect(store.fileURL(for: forged) == nil)
    store.delete(id: id, relativePath: relative)
    expect(!FileManager.default.fileExists(atPath: fileURL.path))

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var state = WorkspaceState()
    let old = now.addingTimeInterval(-10 * 86_400)
    let recent = now.addingTimeInterval(-3_600)
    let activeOld = WorkspaceTask(
      goal: "Still running", status: .running, createdAt: old, updatedAt: old)
    let oldDone = WorkspaceTask(
      goal: "Old done", status: .completed, createdAt: old, updatedAt: old)
    var favoriteOld = WorkspaceTask(
      goal: "Favorite done", status: .completed, favorite: true, createdAt: old,
      updatedAt: now.addingTimeInterval(-3_600))
    for index in 0..<12 {
      favoriteOld.timeline.append(
        ExecutionEvent(
          taskID: favoriteOld.id, timestamp: now, kind: .action, summary: "Step \(index)"))
    }
    state.tasks = [activeOld, oldDone, favoriteOld]
    state.screenshotHistory = [
      ScreenshotHistoryEntry(
        id: UUID(), createdAt: old, targetAppName: "Old", width: 1, height: 1, byteCount: 1,
        redactionApplied: true, redactionRegionCount: 0, wholeFrameRedacted: false, source: .still),
      ScreenshotHistoryEntry(
        id: UUID(), createdAt: recent, targetAppName: "New", width: 1, height: 1, byteCount: 1,
        redactionApplied: true, redactionRegionCount: 0, wholeFrameRedacted: false, source: .still),
    ]
    state.replayHistory = [
      ReplayHistoryReference(
        id: UUID(), startedAt: old, endedAt: old, durationSeconds: 5, sizeBytes: 100,
        targetLabel: "Old", targetAppName: "Brave", mode: .live, sampledFrameCount: 1,
        stoppedReason: "Done"),
    ]
    for index in 0..<15 {
      state.networkActivity.record(
        host: "api.example.com", purpose: .modelInference, outcome: "ok \(index)")
    }
    state.usage = [UsageRecord(timestamp: old, provider: .go, modelID: "m", totalTokens: 1)]
    state.performance = [LatencyRecord(timestamp: old, totalDurationMs: 1)]

    let policy = DataRetentionPolicy(
      maxHistoryTasks: 10, maxTaskAgeDays: 1, maxTimelineEventsPerTask: 10,
      maxScreenshotHistory: 1, maxScreenshotAgeDays: 2,
      maxReplayHistory: 1, maxReplayAgeDays: 2,
      maxNetworkEntries: 10, maxMemoryAgeDays: 30)
    var live = WorkspaceStore(state: state)
    let summary = live.prune(policy: policy, now: now)
    expect(summary.removedTasks == 1) // oldDone expired; activeOld retained despite age
    expect(live.task(id: activeOld.id) != nil)
    expect(live.task(id: oldDone.id) == nil)
    let keptFavorite = try require(live.task(id: favoriteOld.id))
    expect(keptFavorite.favorite)
    expect(keptFavorite.timeline.count == 10)
    expect(summary.removedTimelineEvents == 2)
    expect(live.state.screenshotHistory.count == 1)
    expect(live.state.screenshotHistory.first?.targetAppName == "New")
    expect(summary.removedScreenshots == 1)
    expect(live.state.replayHistory.isEmpty)
    expect(summary.removedReplays == 1)
    expect(live.state.networkActivity.entries.count == 10)
    expect(summary.removedNetworkEntries == 5)
    expect(live.state.usage.isEmpty)
    expect(summary.removedUsageRecords == 1)
    expect(live.state.performance.isEmpty)
    expect(summary.removedPerformanceRecords == 1)
  }

  func wipeScopes() throws {
    var store = WorkspaceStore()
    let active = store.enqueue(goal: "Active task", origin: .typed)
    _ = store.beginRunning(taskID: active.id, goal: active.goal, origin: .typed)
    let done = store.enqueue(goal: "Finished task", origin: .typed)
    _ = store.beginRunning(taskID: done.id, goal: done.goal, origin: .typed)
    _ = store.finishTask(taskID: done.id, status: .completed, resultSummary: "Done")
    store.recordUsage(UsageRecord(provider: .go, modelID: "m", totalTokens: 10))
    store.recordLatency(LatencyRecord(totalDurationMs: 10))
    store.recordNetwork(
      NetworkActivityEntry(host: "example.com", method: "POST", purpose: .modelInference))
    store.addScreenshot(
      ScreenshotHistoryEntry(
        targetAppName: "Notes", width: 10, height: 10, byteCount: 10,
        redactionApplied: true, redactionRegionCount: 0, wholeFrameRedacted: false, source: .still))
    store.upsertReplay(ReplayHistoryReference(
      startedAt: Date(), endedAt: Date(), durationSeconds: 1, sizeBytes: 1,
      targetLabel: "Notes", targetAppName: "Notes", mode: .live, sampledFrameCount: 1,
      stoppedReason: "Done"))

    store.wipe(.networkActivity)
    expect(store.state.networkActivity.entries.isEmpty)
    expect(!store.state.usage.isEmpty)

    store.wipe([.history, .timeline])
    expect(store.task(id: done.id) == nil)
    expect(store.task(id: active.id) != nil)
    expect(store.task(id: active.id)?.timeline.isEmpty == true)

    store.wipe([.screenshots, .replays, .usage, .performance])
    expect(store.state.screenshotHistory.isEmpty)
    expect(store.state.replayHistory.isEmpty)
    expect(store.state.usage.isEmpty)
    expect(store.state.performance.isEmpty)

    // Re-add all categories and wipe everything.
    store.recordUsage(UsageRecord(provider: .go, modelID: "m", totalTokens: 1))
    store.recordLatency(LatencyRecord(totalDurationMs: 1))
    store.recordNetwork(
      NetworkActivityEntry(host: "example.com", method: "POST", purpose: .modelInference))
    store.wipe(.everything)
    expect(store.state.networkActivity.entries.isEmpty)
    expect(store.state.usage.isEmpty)
    expect(store.state.performance.isEmpty)
    expect(WipeScope.everything.summary.contains("All local"))
    expect(WipeScope.history.summary.contains("task history"))
  }

  func all() throws {
    try queueFavoritesSearchAndPersistence()
    try pendingApprovalsTimelineAndStop()
    try retryAndResumePlans()
    try usageCostAndLatencySummaries()
    try redactedDiagnosticsExport()
    try screenshotHistoryStoreAndRetention()
    try wipeScopes()
  }
}
