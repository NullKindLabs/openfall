import Foundation
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - Task models

public enum TaskStatus: String, CaseIterable, Codable, Sendable {
  case queued
  case running
  case pendingApproval
  case paused
  case completed
  case failed
  case stopped
  case cancelled

  public var title: String {
    switch self {
    case .queued: "Queued"
    case .running: "Running"
    case .pendingApproval: "Approval needed"
    case .paused: "Paused"
    case .completed: "Completed"
    case .failed: "Failed"
    case .stopped: "Stopped"
    case .cancelled: "Cancelled"
    }
  }

  public var isActive: Bool {
    switch self {
    case .queued, .running, .pendingApproval, .paused: true
    default: false
    }
  }

  public var isTerminal: Bool { !isActive }

  public var symbol: String {
    switch self {
    case .queued: "clock"
    case .running: "bolt.fill"
    case .pendingApproval: "hand.raised.fill"
    case .paused: "pause.fill"
    case .completed: "checkmark.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    case .stopped: "stop.circle.fill"
    case .cancelled: "xmark.circle"
    }
  }
}

public enum TaskOrigin: String, CaseIterable, Codable, Sendable {
  case typed
  case voice
  case retry
  case resume
  case workflow
  case queue

  public var title: String {
    switch self {
    case .typed: "Typed"
    case .voice: "Voice"
    case .retry: "Retry"
    case .resume: "Resume"
    case .workflow: "Workflow"
    case .queue: "Queue"
    }
  }
}

public struct PendingApproval: Identifiable, Equatable, Codable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case confirmation
    case visualConsent
    case question
    case memoryConsent

    public var title: String {
      switch self {
      case .confirmation: "Approve step"
      case .visualConsent: "Approve screenshot upload"
      case .question: "Answer needed"
      case .memoryConsent: "Memory opt-in"
      }
    }
  }

  public let id: UUID
  public let taskID: UUID
  public let kind: Kind
  public let summary: String
  public let reason: String
  public let createdAt: Date
  public let requestID: UUID?

  public init(
    id: UUID = UUID(),
    taskID: UUID,
    kind: Kind,
    summary: String,
    reason: String,
    createdAt: Date = Date(),
    requestID: UUID? = nil
  ) {
    self.id = id
    self.taskID = taskID
    self.kind = kind
    self.summary = PrivacyRedactor.concise(summary, limit: 120)
    self.reason = PrivacyRedactor.concise(reason, limit: 260)
    self.createdAt = createdAt
    self.requestID = requestID
  }
}

public enum ExecutionEventKind: String, Codable, Sendable {
  case queued
  case started
  case action
  case actionFailed
  case approvalRequested
  case approved
  case declined
  case visualPreview
  case visualApproved
  case visualDeclined
  case screenshot
  case replay
  case retry
  case resumed
  case memoryUsed
  case completed
  case failed
  case stopped
  case cancelled
  case note

  public var title: String {
    switch self {
    case .queued: "Queued"
    case .started: "Started"
    case .action: "Action"
    case .actionFailed: "Action failed"
    case .approvalRequested: "Approval requested"
    case .approved: "Approved"
    case .declined: "Declined"
    case .visualPreview: "Preview captured"
    case .visualApproved: "Visual upload approved"
    case .visualDeclined: "Visual upload declined"
    case .screenshot: "Screenshot"
    case .replay: "Replay"
    case .retry: "Retry"
    case .resumed: "Resumed"
    case .memoryUsed: "Memory used"
    case .completed: "Completed"
    case .failed: "Failed"
    case .stopped: "Stopped"
    case .cancelled: "Cancelled"
    case .note: "Note"
    }
  }
}

public struct ExecutionEvent: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let taskID: UUID
  public let timestamp: Date
  public let kind: ExecutionEventKind
  public let summary: String
  public let durationMs: Int?

  public init(
    id: UUID = UUID(),
    taskID: UUID,
    timestamp: Date = Date(),
    kind: ExecutionEventKind,
    summary: String,
    durationMs: Int? = nil
  ) {
    self.id = id
    self.taskID = taskID
    self.timestamp = timestamp
    self.kind = kind
    self.summary = PrivacyRedactor.concise(summary, limit: 140)
    self.durationMs = durationMs
  }
}

public struct ReplayHistoryReference: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let taskID: UUID?
  public let startedAt: Date
  public let endedAt: Date
  public let durationSeconds: Double
  public let sizeBytes: UInt64
  public let targetLabel: String
  public let targetAppName: String
  public let mode: ObservationMode
  public let sampledFrameCount: Int
  public let stoppedReason: String
  public let wasAbortedForSensitivity: Bool

  public init(
    id: UUID = UUID(),
    taskID: UUID? = nil,
    startedAt: Date,
    endedAt: Date,
    durationSeconds: Double,
    sizeBytes: UInt64,
    targetLabel: String,
    targetAppName: String,
    mode: ObservationMode,
    sampledFrameCount: Int,
    stoppedReason: String,
    wasAbortedForSensitivity: Bool = false
  ) {
    self.id = id
    self.taskID = taskID
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.durationSeconds = max(0, durationSeconds)
    self.sizeBytes = sizeBytes
    self.targetLabel = PrivacyRedactor.concise(targetLabel, limit: 80)
    self.targetAppName = PrivacyRedactor.concise(targetAppName, limit: 60)
    self.mode = mode
    self.sampledFrameCount = max(0, sampledFrameCount)
    self.stoppedReason = PrivacyRedactor.concise(stoppedReason, limit: 120)
    self.wasAbortedForSensitivity = wasAbortedForSensitivity
  }

  public init(record: ScreenReplayRecord, taskID: UUID? = nil) {
    self.init(
      id: record.id,
      taskID: taskID,
      startedAt: record.startedAt,
      endedAt: record.endedAt,
      durationSeconds: record.durationSeconds,
      sizeBytes: record.sizeBytes,
      targetLabel: record.targetLabel,
      targetAppName: record.targetAppName,
      mode: record.mode,
      sampledFrameCount: record.sampledFrameCount,
      stoppedReason: record.stoppedReason,
      wasAbortedForSensitivity: record.wasAbortedForSensitivity)
  }

  public var sizeLabel: String {
    if sizeBytes >= 1_000_000 {
      return String(format: "%.1f MB", Double(sizeBytes) / 1_000_000.0)
    }
    return "\(max(1, sizeBytes / 1024)) KB"
  }
}

public struct ScreenshotHistoryEntry: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let taskID: UUID?
  public let createdAt: Date
  public let targetAppName: String
  public let width: Int
  public let height: Int
  public let byteCount: Int
  public let redactionApplied: Bool
  public let redactionRegionCount: Int
  public let wholeFrameRedacted: Bool
  public let source: CaptureFrameSource
  /// Relative path inside `ScreenshotHistoryStore.rootURL` when local file storage was opted in.
  public let relativePath: String?

  public init(
    id: UUID = UUID(),
    taskID: UUID? = nil,
    createdAt: Date = Date(),
    targetAppName: String,
    width: Int,
    height: Int,
    byteCount: Int,
    redactionApplied: Bool,
    redactionRegionCount: Int,
    wholeFrameRedacted: Bool,
    source: CaptureFrameSource,
    relativePath: String? = nil
  ) {
    self.id = id
    self.taskID = taskID
    self.createdAt = createdAt
    self.targetAppName = PrivacyRedactor.concise(targetAppName, limit: 60)
    self.width = max(0, width)
    self.height = max(0, height)
    self.byteCount = max(0, byteCount)
    self.redactionApplied = redactionApplied
    self.redactionRegionCount = max(0, redactionRegionCount)
    self.wholeFrameRedacted = wholeFrameRedacted
    self.source = source
    self.relativePath = relativePath
  }

  public var sizeLabel: String {
    if byteCount >= 1_000_000 {
      return String(format: "%.1f MB", Double(byteCount) / 1_000_000.0)
    }
    return "\(max(1, byteCount / 1024)) KB"
  }

  public var redactionSummary: String {
    guard redactionApplied else { return "Not attested" }
    if wholeFrameRedacted { return "Whole frame redacted" }
    return redactionRegionCount > 0 ? "\(redactionRegionCount) region(s) redacted" : "No sensitive regions"
  }
}

// MARK: - Usage and cost

public struct TokenPricing: Equatable, Codable, Sendable {
  public let modelID: String
  public let inputUSDPerMillionTokens: Double
  public let outputUSDPerMillionTokens: Double

  public init(modelID: String, inputUSDPerMillionTokens: Double, outputUSDPerMillionTokens: Double) {
    self.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
    self.inputUSDPerMillionTokens = max(0, inputUSDPerMillionTokens)
    self.outputUSDPerMillionTokens = max(0, outputUSDPerMillionTokens)
  }
}

public struct PricingTable: Equatable, Codable, Sendable {
  public var entries: [TokenPricing]

  public init(entries: [TokenPricing] = []) {
    self.entries = entries
  }

  public func pricing(for modelID: String) -> TokenPricing? {
    let needle = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return entries.first { $0.modelID.lowercased() == needle }
  }
}

public struct CostEstimate: Equatable, Codable, Sendable {
  public let amountUSD: Double
  public let isEstimated: Bool
  public let note: String

  public init(amountUSD: Double, isEstimated: Bool = true, note: String = "Estimated from configured rates; not a billing ledger.") {
    self.amountUSD = max(0, amountUSD)
    self.isEstimated = isEstimated
    self.note = note
  }
}

public enum CostEstimator {
  /// Estimates cost in USD from explicit input/output tokens when available. If only total tokens
  /// are known, it assumes the input rate and clearly marks the result as an estimate.
  public static func estimate(
    pricing: TokenPricing?,
    inputTokens: Int?,
    outputTokens: Int?,
    totalTokens: Int
  ) -> CostEstimate? {
    guard let pricing else { return nil }
    if let inputTokens, let outputTokens {
      let amount = (Double(max(0, inputTokens)) * pricing.inputUSDPerMillionTokens
        + Double(max(0, outputTokens)) * pricing.outputUSDPerMillionTokens) / 1_000_000
      return CostEstimate(amountUSD: amount)
    }
    if let inputTokens, totalTokens >= inputTokens {
      let derivedOutput = totalTokens - inputTokens
      let amount = (Double(max(0, inputTokens)) * pricing.inputUSDPerMillionTokens
        + Double(max(0, derivedOutput)) * pricing.outputUSDPerMillionTokens) / 1_000_000
      return CostEstimate(amountUSD: amount)
    }
    let amount = Double(max(0, totalTokens)) * pricing.inputUSDPerMillionTokens / 1_000_000
    return CostEstimate(
      amountUSD: amount,
      note: "Estimated using input rate for all tokens; split usage was unavailable.")
  }
}

public struct UsageRecord: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let taskID: UUID?
  public let timestamp: Date
  public let provider: Provider
  public let modelID: String
  public let inputTokens: Int?
  public let outputTokens: Int?
  public let totalTokens: Int
  public let estimatedCostUSD: Double?
  public let costIsEstimated: Bool

  public init(
    id: UUID = UUID(),
    taskID: UUID? = nil,
    timestamp: Date = Date(),
    provider: Provider,
    modelID: String,
    inputTokens: Int? = nil,
    outputTokens: Int? = nil,
    totalTokens: Int,
    estimatedCostUSD: Double? = nil,
    costIsEstimated: Bool = true
  ) {
    self.id = id
    self.taskID = taskID
    self.timestamp = timestamp
    self.provider = provider
    self.modelID = PrivacyRedactor.concise(modelID, limit: 120)
    self.inputTokens = inputTokens.map { max(0, $0) }
    self.outputTokens = outputTokens.map { max(0, $0) }
    self.totalTokens = max(0, totalTokens)
    self.estimatedCostUSD = estimatedCostUSD.map { max(0, $0) }
    self.costIsEstimated = costIsEstimated
  }
}

public struct UsageSummary: Equatable, Codable, Sendable {
  public let requestCount: Int
  public let totalTokens: Int
  public let inputTokens: Int
  public let outputTokens: Int
  public let totalEstimatedCostUSD: Double?
  public let pricedRecordCount: Int
  public let unpricedRecordCount: Int
  public let allCostsEstimated: Bool
  public let tokensByModel: [String: Int]

  public static let empty = UsageSummary(
    requestCount: 0, totalTokens: 0, inputTokens: 0, outputTokens: 0,
    totalEstimatedCostUSD: nil, pricedRecordCount: 0, unpricedRecordCount: 0,
    allCostsEstimated: true, tokensByModel: [:])

  public init(
    requestCount: Int,
    totalTokens: Int,
    inputTokens: Int,
    outputTokens: Int,
    totalEstimatedCostUSD: Double?,
    pricedRecordCount: Int,
    unpricedRecordCount: Int,
    allCostsEstimated: Bool,
    tokensByModel: [String: Int]
  ) {
    self.requestCount = requestCount
    self.totalTokens = totalTokens
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.totalEstimatedCostUSD = totalEstimatedCostUSD
    self.pricedRecordCount = pricedRecordCount
    self.unpricedRecordCount = unpricedRecordCount
    self.allCostsEstimated = allCostsEstimated
    self.tokensByModel = tokensByModel
  }

  public var costLabel: String {
    guard let totalEstimatedCostUSD else { return "Not priced" }
    return String(format: "~$%.4f est.", totalEstimatedCostUSD)
  }
}

public enum UsageSummarizer {
  public static func summarize(_ records: [UsageRecord]) -> UsageSummary {
    guard !records.isEmpty else { return .empty }
    var totalTokens = 0
    var input = 0
    var output = 0
    var cost = 0.0
    var priced = 0
    var unpriced = 0
    var byModel: [String: Int] = [:]
    for record in records {
      totalTokens += record.totalTokens
      input += record.inputTokens ?? 0
      output += record.outputTokens ?? 0
      if let estimate = record.estimatedCostUSD {
        cost += estimate
        priced += 1
      } else {
        unpriced += 1
      }
      byModel[record.modelID, default: 0] += record.totalTokens
    }
    return UsageSummary(
      requestCount: records.count,
      totalTokens: totalTokens,
      inputTokens: input,
      outputTokens: output,
      totalEstimatedCostUSD: priced > 0 ? cost : nil,
      pricedRecordCount: priced,
      unpricedRecordCount: unpriced,
      allCostsEstimated: true,
      tokensByModel: byModel)
  }
}

// MARK: - Latency and performance

public struct LatencyRecord: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public let taskID: UUID?
  public let timestamp: Date
  public let totalDurationMs: Int
  public let modelTimeMs: Int
  public let actionTimeMs: Int
  public let stepCount: Int
  public let tokens: Int

  public init(
    id: UUID = UUID(),
    taskID: UUID? = nil,
    timestamp: Date = Date(),
    totalDurationMs: Int,
    modelTimeMs: Int = 0,
    actionTimeMs: Int = 0,
    stepCount: Int = 0,
    tokens: Int = 0
  ) {
    self.id = id
    self.taskID = taskID
    self.timestamp = timestamp
    self.totalDurationMs = max(0, totalDurationMs)
    self.modelTimeMs = max(0, modelTimeMs)
    self.actionTimeMs = max(0, actionTimeMs)
    self.stepCount = max(0, stepCount)
    self.tokens = max(0, tokens)
  }
}

public struct LatencySummary: Equatable, Codable, Sendable {
  public let count: Int
  public let averageTotalMs: Double
  public let p95TotalMs: Double
  public let averageModelMs: Double
  public let averageActionMs: Double
  public let averageStepCount: Double
  public let averageTokensPerSecond: Double?

  public static let empty = LatencySummary(
    count: 0, averageTotalMs: 0, p95TotalMs: 0, averageModelMs: 0, averageActionMs: 0,
    averageStepCount: 0, averageTokensPerSecond: nil)

  public init(
    count: Int,
    averageTotalMs: Double,
    p95TotalMs: Double,
    averageModelMs: Double,
    averageActionMs: Double,
    averageStepCount: Double,
    averageTokensPerSecond: Double?
  ) {
    self.count = count
    self.averageTotalMs = averageTotalMs
    self.p95TotalMs = p95TotalMs
    self.averageModelMs = averageModelMs
    self.averageActionMs = averageActionMs
    self.averageStepCount = averageStepCount
    self.averageTokensPerSecond = averageTokensPerSecond
  }
}

public enum PerformanceMetrics {
  public static func summarize(_ records: [LatencyRecord]) -> LatencySummary {
    guard !records.isEmpty else { return .empty }
    let count = records.count
    let totals = records.map { Double($0.totalDurationMs) }.sorted()
    let sum = totals.reduce(0, +)
    let p95Index = min(count - 1, max(0, Int(ceil(Double(count) * 0.95)) - 1))
    let model = records.reduce(0) { $0 + Double($1.modelTimeMs) }
    let action = records.reduce(0) { $0 + Double($1.actionTimeMs) }
    let steps = records.reduce(0) { $0 + Double($1.stepCount) }
    var tokensPerSecondSamples: [Double] = []
    for record in records where record.totalDurationMs > 0 && record.tokens > 0 {
      tokensPerSecondSamples.append(Double(record.tokens) / (Double(record.totalDurationMs) / 1000))
    }
    return LatencySummary(
      count: count,
      averageTotalMs: sum / Double(count),
      p95TotalMs: totals[p95Index],
      averageModelMs: model / Double(count),
      averageActionMs: action / Double(count),
      averageStepCount: steps / Double(count),
      averageTokensPerSecond: tokensPerSecondSamples.isEmpty
        ? nil : tokensPerSecondSamples.reduce(0, +) / Double(tokensPerSecondSamples.count))
  }
}

// MARK: - Task record

public struct WorkspaceTask: Identifiable, Equatable, Codable, Sendable {
  public let id: UUID
  public var goal: String
  public var origin: TaskOrigin
  public var status: TaskStatus
  public var favorite: Bool
  public var createdAt: Date
  public var updatedAt: Date
  public var startedAt: Date?
  public var finishedAt: Date?
  public var resultSummary: String?
  public var errorSummary: String?
  public var retryOf: UUID?
  public var attempt: Int
  public var profileID: UUID?
  public var workflowID: UUID?
  public var timeline: [ExecutionEvent]
  public var tokenCount: Int
  public var thinkTimeSeconds: Double
  public var actTimeSeconds: Double
  public var durationMs: Int?
  public var grantedApps: [String]

  public init(
    id: UUID = UUID(),
    goal: String,
    origin: TaskOrigin = .typed,
    status: TaskStatus = .queued,
    favorite: Bool = false,
    createdAt: Date = Date(),
    updatedAt: Date? = nil,
    startedAt: Date? = nil,
    finishedAt: Date? = nil,
    resultSummary: String? = nil,
    errorSummary: String? = nil,
    retryOf: UUID? = nil,
    attempt: Int = 1,
    profileID: UUID? = nil,
    workflowID: UUID? = nil,
    timeline: [ExecutionEvent] = [],
    tokenCount: Int = 0,
    thinkTimeSeconds: Double = 0,
    actTimeSeconds: Double = 0,
    durationMs: Int? = nil,
    grantedApps: [String] = []
  ) {
    self.id = id
    self.goal = Self.sanitizedGoal(goal)
    self.origin = origin
    self.status = status
    self.favorite = favorite
    self.createdAt = createdAt
    self.updatedAt = updatedAt ?? createdAt
    self.startedAt = startedAt
    self.finishedAt = finishedAt
    self.resultSummary = resultSummary.map { PrivacyRedactor.concise($0, limit: 500) }
    self.errorSummary = errorSummary.map { PrivacyRedactor.concise($0, limit: 300) }
    self.retryOf = retryOf
    self.attempt = max(1, attempt)
    self.profileID = profileID
    self.workflowID = workflowID
    self.timeline = timeline
    self.tokenCount = max(0, tokenCount)
    self.thinkTimeSeconds = max(0, thinkTimeSeconds)
    self.actTimeSeconds = max(0, actTimeSeconds)
    self.durationMs = durationMs.map { max(0, $0) }
    self.grantedApps = grantedApps
  }

  public static func sanitizedGoal(_ goal: String) -> String {
    let redacted = PrivacyRedactor.concise(goal, limit: 500)
    return redacted.isEmpty ? "Untitled task" : redacted
  }

  public var isActive: Bool { status.isActive && status != .queued }
  public var canRetry: Bool { status.isTerminal }
  public var canResume: Bool {
    switch status {
    case .failed, .stopped, .cancelled: true
    default: false
    }
  }

  public var title: String {
    let goal = PrivacyRedactor.concise(self.goal, limit: 80)
    return goal.isEmpty ? "Untitled task" : goal
  }

  public var completedActionSummaries: [String] {
    timeline.filter { $0.kind == .action }.suffix(8).map(\.summary)
  }

  public var durationLabel: String {
    guard let durationMs else { return "—" }
    if durationMs < 1000 { return "\(durationMs) ms" }
    return String(format: "%.1f s", Double(durationMs) / 1000)
  }
}

// MARK: - Search and queue

public enum WorkspaceSort: String, CaseIterable, Codable, Sendable {
  case newest
  case oldest
  case longest
  case tokens

  public var title: String {
    switch self {
    case .newest: "Newest first"
    case .oldest: "Oldest first"
    case .longest: "Longest duration"
    case .tokens: "Most tokens"
    }
  }
}

public struct WorkspaceSearchQuery: Equatable, Sendable {
  public var text: String
  public var statuses: Set<TaskStatus>
  public var favoritesOnly: Bool
  public var origin: TaskOrigin?
  public var from: Date?
  public var to: Date?
  public var sort: WorkspaceSort
  public var includeActive: Bool

  public init(
    text: String = "",
    statuses: Set<TaskStatus> = [],
    favoritesOnly: Bool = false,
    origin: TaskOrigin? = nil,
    from: Date? = nil,
    to: Date? = nil,
    sort: WorkspaceSort = .newest,
    includeActive: Bool = true
  ) {
    self.text = text
    self.statuses = statuses
    self.favoritesOnly = favoritesOnly
    self.origin = origin
    self.from = from
    self.to = to
    self.sort = sort
    self.includeActive = includeActive
  }

  public func matches(_ task: WorkspaceTask) -> Bool {
    if favoritesOnly && !task.favorite { return false }
    if !includeActive && !task.status.isTerminal { return false }
    if !statuses.isEmpty && !statuses.contains(task.status) { return false }
    if let origin, task.origin != origin { return false }
    if let from, task.createdAt < from { return false }
    if let to, task.createdAt > to { return false }
    let needle = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !needle.isEmpty else { return true }
    let haystack: [String] = [
      task.goal, task.title, task.resultSummary ?? "", task.errorSummary ?? "",
      task.status.title, task.origin.title,
      task.timeline.map(\.summary).joined(separator: " "),
      task.grantedApps.joined(separator: " "),
    ]
    return haystack.contains { $0.lowercased().contains(needle) }
  }
}

// MARK: - State and store

public struct WorkspaceState: Equatable, Codable, Sendable {
  public static let currentSchemaVersion = 1
  public var schemaVersion: Int
  public var tasks: [WorkspaceTask]
  public var pendingApprovals: [PendingApproval]
  public var usage: [UsageRecord]
  public var performance: [LatencyRecord]
  public var networkActivity: NetworkActivityLog
  public var screenshotHistory: [ScreenshotHistoryEntry]
  public var replayHistory: [ReplayHistoryReference]

  public init(
    schemaVersion: Int = WorkspaceState.currentSchemaVersion,
    tasks: [WorkspaceTask] = [],
    pendingApprovals: [PendingApproval] = [],
    usage: [UsageRecord] = [],
    performance: [LatencyRecord] = [],
    networkActivity: NetworkActivityLog = NetworkActivityLog(),
    screenshotHistory: [ScreenshotHistoryEntry] = [],
    replayHistory: [ReplayHistoryReference] = []
  ) {
    self.schemaVersion = schemaVersion
    self.tasks = tasks
    self.pendingApprovals = pendingApprovals
    self.usage = usage
    self.performance = performance
    self.networkActivity = networkActivity
    self.screenshotHistory = screenshotHistory
    self.replayHistory = replayHistory
  }

  private enum CodingKeys: String, CodingKey {
    case schemaVersion, tasks, pendingApprovals, usage, performance
    case networkActivity, screenshotHistory, replayHistory
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      schemaVersion: try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion,
      tasks: try c.decodeIfPresent([WorkspaceTask].self, forKey: .tasks) ?? [],
      pendingApprovals: try c.decodeIfPresent([PendingApproval].self, forKey: .pendingApprovals) ?? [],
      usage: try c.decodeIfPresent([UsageRecord].self, forKey: .usage) ?? [],
      performance: try c.decodeIfPresent([LatencyRecord].self, forKey: .performance) ?? [],
      networkActivity: try c.decodeIfPresent(NetworkActivityLog.self, forKey: .networkActivity) ?? NetworkActivityLog(),
      screenshotHistory: try c.decodeIfPresent([ScreenshotHistoryEntry].self, forKey: .screenshotHistory) ?? [],
      replayHistory: try c.decodeIfPresent([ReplayHistoryReference].self, forKey: .replayHistory) ?? []
    )
  }
}

public struct WorkspaceStore: Sendable {
  public var state: WorkspaceState

  public init(state: WorkspaceState = WorkspaceState()) {
    self.state = state
  }

  // MARK: Lookup

  public func task(id: UUID) -> WorkspaceTask? {
    state.tasks.first { $0.id == id }
  }

  public func index(of id: UUID) -> Int? {
    state.tasks.firstIndex { $0.id == id }
  }

  public func pendingApproval(for taskID: UUID) -> PendingApproval? {
    state.pendingApprovals.first { $0.taskID == taskID }
  }

  public var queuedTasks: [WorkspaceTask] {
    state.tasks.filter { $0.status == .queued }.sorted { $0.createdAt < $1.createdAt }
  }

  public var activeTasks: [WorkspaceTask] {
    state.tasks.filter { $0.isActive }.sorted { $0.updatedAt > $1.updatedAt }
  }

  public var historyTasks: [WorkspaceTask] {
    state.tasks.filter { $0.status.isTerminal }.sorted { $0.updatedAt > $1.updatedAt }
  }

  public var favoriteTasks: [WorkspaceTask] {
    state.tasks.filter(\.favorite).sorted { $0.updatedAt > $1.updatedAt }
  }

  public func search(_ query: WorkspaceSearchQuery) -> [WorkspaceTask] {
    let filtered = state.tasks.filter { query.matches($0) }
    switch query.sort {
    case .newest: return filtered.sorted { $0.updatedAt > $1.updatedAt }
    case .oldest: return filtered.sorted { $0.createdAt < $1.createdAt }
    case .longest: return filtered.sorted { ($0.durationMs ?? 0) > ($1.durationMs ?? 0) }
    case .tokens: return filtered.sorted { $0.tokenCount > $1.tokenCount }
    }
  }

  // MARK: Task lifecycle

  @discardableResult
  public mutating func enqueue(
    goal: String,
    origin: TaskOrigin = .typed,
    favorite: Bool = false,
    retryOf: UUID? = nil,
    attempt: Int = 1,
    profileID: UUID? = nil,
    workflowID: UUID? = nil,
    now: Date = Date()
  ) -> WorkspaceTask {
    let id = UUID()
    let event = ExecutionEvent(
      taskID: id, timestamp: now, kind: .queued,
      summary: "Queued “\(PrivacyRedactor.concise(goal, limit: 70))”")
    let task = WorkspaceTask(
      id: id,
      goal: goal,
      origin: origin,
      status: .queued,
      favorite: favorite,
      createdAt: now,
      updatedAt: now,
      retryOf: retryOf,
      attempt: attempt,
      profileID: profileID,
      workflowID: workflowID,
      timeline: [event])
    state.tasks.append(task)
    return task
  }

  /// Creates a task for a running loop if it is not yet known, then marks it running.
  @discardableResult
  public mutating func beginRunning(
    taskID: UUID,
    goal: String,
    origin: TaskOrigin = .typed,
    profileID: UUID? = nil,
    retryOf: UUID? = nil,
    attempt: Int = 1,
    workflowID: UUID? = nil,
    grantedApps: [String] = [],
    alreadyStartedAt: Date? = nil,
    now: Date = Date()
  ) -> WorkspaceTask {
    if let index = index(of: taskID) {
      var task = state.tasks[index]
      if task.status == .queued || task.status == .paused {
        task.status = .running
      }
      if task.startedAt == nil { task.startedAt = alreadyStartedAt ?? now }
      if task.goal == "Untitled task", !goal.isEmpty { task.goal = WorkspaceTask.sanitizedGoal(goal) }
      if !grantedApps.isEmpty { task.grantedApps = grantedApps }
      task.updatedAt = now
      if !task.timeline.contains(where: { $0.kind == .started }) {
        task.timeline.append(
          ExecutionEvent(taskID: taskID, timestamp: now, kind: .started, summary: "Task started"))
      }
      state.tasks[index] = task
      return task
    }
    let started = alreadyStartedAt ?? now
    var task = WorkspaceTask(
      id: taskID,
      goal: goal,
      origin: origin,
      status: .running,
      createdAt: started,
      updatedAt: now,
      startedAt: started,
      retryOf: retryOf,
      attempt: attempt,
      profileID: profileID,
      workflowID: workflowID,
      timeline: [ExecutionEvent(taskID: taskID, timestamp: started, kind: .started, summary: "Task started")],
      grantedApps: grantedApps)
    if retryOf != nil {
      task.timeline.append(
        ExecutionEvent(taskID: taskID, timestamp: now, kind: .retry, summary: "Retry attempt \(task.attempt)"))
    }
    if origin == .resume {
      task.timeline.append(
        ExecutionEvent(taskID: taskID, timestamp: now, kind: .resumed, summary: "Resumed from previous attempt"))
    }
    state.tasks.append(task)
    return task
  }

  public mutating func updateProgress(
    taskID: UUID,
    tokenCount: Int? = nil,
    thinkTimeSeconds: Double? = nil,
    actTimeSeconds: Double? = nil,
    grantedApps: [String]? = nil,
    now: Date = Date()
  ) {
    guard let index = index(of: taskID) else { return }
    if let tokenCount { state.tasks[index].tokenCount = max(0, tokenCount) }
    if let thinkTimeSeconds { state.tasks[index].thinkTimeSeconds = max(0, thinkTimeSeconds) }
    if let actTimeSeconds { state.tasks[index].actTimeSeconds = max(0, actTimeSeconds) }
    if let grantedApps { state.tasks[index].grantedApps = grantedApps }
    state.tasks[index].updatedAt = now
  }

  @discardableResult
  public mutating func setPendingApproval(
    taskID: UUID,
    kind: PendingApproval.Kind = .confirmation,
    summary: String,
    reason: String,
    requestID: UUID? = nil,
    now: Date = Date()
  ) -> PendingApproval? {
    guard let index = index(of: taskID) else { return nil }
    let sanitizedSummary = PrivacyRedactor.concise(summary, limit: 120)
    let sanitizedReason = PrivacyRedactor.concise(reason, limit: 260)
    if let existing = state.pendingApprovals.first(where: { $0.taskID == taskID }) {
      if existing.kind == kind && existing.summary == sanitizedSummary && existing.reason == sanitizedReason
        && existing.requestID == requestID
      {
        return existing
      }
      state.pendingApprovals.removeAll { $0.taskID == taskID }
    }
    let approval = PendingApproval(
      taskID: taskID,
      kind: kind,
      summary: sanitizedSummary,
      reason: sanitizedReason,
      createdAt: now,
      requestID: requestID)
    state.pendingApprovals.append(approval)
    if state.tasks[index].status != .pendingApproval {
      state.tasks[index].status = .pendingApproval
      state.tasks[index].timeline.append(
        ExecutionEvent(
          taskID: taskID, timestamp: now, kind: .approvalRequested,
          summary: "\(kind.title): \(sanitizedSummary)"))
    }
    state.tasks[index].updatedAt = now
    return approval
  }

  @discardableResult
  public mutating func resolvePendingApproval(
    taskID: UUID,
    approved: Bool,
    now: Date = Date()
  ) -> PendingApproval? {
    guard let pending = state.pendingApprovals.first(where: { $0.taskID == taskID }) else {
      return nil
    }
    state.pendingApprovals.removeAll { $0.taskID == taskID }
    if let index = index(of: taskID), state.tasks[index].status == .pendingApproval {
      state.tasks[index].status = .running
      state.tasks[index].timeline.append(
        ExecutionEvent(
          taskID: taskID, timestamp: now,
          kind: approved ? .approved : .declined,
          summary: "\(approved ? "Approved" : "Declined"): \(pending.summary)"))
      state.tasks[index].updatedAt = now
    }
    return pending
  }

  public mutating func clearPendingApproval(taskID: UUID, now: Date = Date()) {
    state.pendingApprovals.removeAll { $0.taskID == taskID }
    if let index = index(of: taskID), state.tasks[index].status == .pendingApproval {
      state.tasks[index].status = .running
      state.tasks[index].updatedAt = now
    }
  }

  @discardableResult
  public mutating func appendEvent(
    taskID: UUID,
    kind: ExecutionEventKind,
    summary: String,
    durationMs: Int? = nil,
    now: Date = Date()
  ) -> ExecutionEvent? {
    guard let index = index(of: taskID) else { return nil }
    let event = ExecutionEvent(
      taskID: taskID, timestamp: now, kind: kind, summary: summary, durationMs: durationMs)
    state.tasks[index].timeline.append(event)
    state.tasks[index].updatedAt = now
    return event
  }

  @discardableResult
  public mutating func finishTask(
    taskID: UUID,
    status: TaskStatus,
    resultSummary: String? = nil,
    errorSummary: String? = nil,
    tokenCount: Int? = nil,
    thinkTimeSeconds: Double? = nil,
    actTimeSeconds: Double? = nil,
    durationMs: Int? = nil,
    now: Date = Date()
  ) -> WorkspaceTask? {
    guard status.isTerminal, let index = index(of: taskID) else { return nil }
    if state.tasks[index].status.isTerminal {
      // Idempotent: do not duplicate completion events.
      return state.tasks[index]
    }
    var task = state.tasks[index]
    let started = task.startedAt ?? task.createdAt
    let computedDuration = durationMs ?? max(0, Int(now.timeIntervalSince(started) * 1000))
    task.status = status
    task.finishedAt = now
    task.updatedAt = now
    task.durationMs = max(0, computedDuration)
    if let resultSummary { task.resultSummary = PrivacyRedactor.concise(resultSummary, limit: 500) }
    if let errorSummary { task.errorSummary = PrivacyRedactor.concise(errorSummary, limit: 300) }
    if let tokenCount { task.tokenCount = max(0, tokenCount) }
    if let thinkTimeSeconds { task.thinkTimeSeconds = max(0, thinkTimeSeconds) }
    if let actTimeSeconds { task.actTimeSeconds = max(0, actTimeSeconds) }
    let eventKind: ExecutionEventKind
    let eventSummary: String
    switch status {
    case .completed:
      eventKind = .completed
      eventSummary = task.resultSummary.map { "Completed: \(PrivacyRedactor.concise($0, limit: 100))" } ?? "Completed"
    case .failed:
      eventKind = .failed
      eventSummary = task.errorSummary.map { "Failed: \(PrivacyRedactor.concise($0, limit: 100))" } ?? "Failed"
    case .stopped:
      eventKind = .stopped
      eventSummary = task.errorSummary.map { "Stopped: \(PrivacyRedactor.concise($0, limit: 100))" } ?? "Stopped"
    case .cancelled:
      eventKind = .cancelled
      eventSummary = "Cancelled"
    default:
      eventKind = .note
      eventSummary = status.title
    }
    task.timeline.append(
      ExecutionEvent(
        taskID: taskID, timestamp: now, kind: eventKind, summary: eventSummary,
        durationMs: task.durationMs))
    state.tasks[index] = task
    state.pendingApprovals.removeAll { $0.taskID == taskID }
    return task
  }

  @discardableResult
  public mutating func pauseTask(taskID: UUID, now: Date = Date()) -> Bool {
    guard let index = index(of: taskID), state.tasks[index].status == .running else { return false }
    state.tasks[index].status = .paused
    state.tasks[index].updatedAt = now
    state.tasks[index].timeline.append(
      ExecutionEvent(taskID: taskID, timestamp: now, kind: .note, summary: "Paused"))
    return true
  }

  @discardableResult
  public mutating func cancelQueued(taskID: UUID, now: Date = Date()) -> Bool {
    guard let index = index(of: taskID), state.tasks[index].status == .queued else { return false }
    state.tasks[index].status = .cancelled
    state.tasks[index].finishedAt = now
    state.tasks[index].updatedAt = now
    state.tasks[index].timeline.append(
      ExecutionEvent(taskID: taskID, timestamp: now, kind: .cancelled, summary: "Cancelled before starting"))
    return true
  }

  /// Removes and marks the oldest queued task running. The caller launches it and records the
  /// actual loop task ID via `beginRunning(taskID:goal:...)` or `adoptRunningTask`.
  public mutating func popNextQueued(now: Date = Date()) -> WorkspaceTask? {
    guard let next = queuedTasks.first, let index = index(of: next.id) else { return nil }
    state.tasks[index].status = .running
    state.tasks[index].startedAt = now
    state.tasks[index].updatedAt = now
    state.tasks[index].timeline.append(
      ExecutionEvent(taskID: next.id, timestamp: now, kind: .started, summary: "Started from queue"))
    return state.tasks[index]
  }

  /// Re-keys a popped queued task to the real AgentLoop task ID while preserving its history.
  @discardableResult
  public mutating func adoptRunningTask(
    queuedTaskID: UUID,
    loopTaskID: UUID,
    startedAt: Date,
    now: Date = Date()
  ) -> WorkspaceTask? {
    guard let index = index(of: queuedTaskID) else { return nil }
    var task = state.tasks[index]
    let id = loopTaskID
    task = WorkspaceTask(
      id: id,
      goal: task.goal,
      origin: task.origin,
      status: .running,
      favorite: task.favorite,
      createdAt: task.createdAt,
      updatedAt: now,
      startedAt: startedAt,
      finishedAt: nil,
      resultSummary: nil,
      errorSummary: nil,
      retryOf: task.retryOf,
      attempt: task.attempt,
      profileID: task.profileID,
      workflowID: task.workflowID,
      timeline: task.timeline.map { event in
        ExecutionEvent(
          id: event.id, taskID: id, timestamp: event.timestamp, kind: event.kind,
          summary: event.summary, durationMs: event.durationMs)
      },
      tokenCount: task.tokenCount,
      thinkTimeSeconds: task.thinkTimeSeconds,
      actTimeSeconds: task.actTimeSeconds,
      durationMs: task.durationMs,
      grantedApps: task.grantedApps)
    state.tasks[index] = task
    state.pendingApprovals = state.pendingApprovals.map { approval in
      guard approval.taskID == queuedTaskID else { return approval }
      return PendingApproval(
        id: approval.id, taskID: id, kind: approval.kind, summary: approval.summary,
        reason: approval.reason, createdAt: approval.createdAt, requestID: approval.requestID)
    }
    state.screenshotHistory = state.screenshotHistory.map { entry in
      guard entry.taskID == queuedTaskID else { return entry }
      return ScreenshotHistoryEntry(
        id: entry.id, taskID: id, createdAt: entry.createdAt, targetAppName: entry.targetAppName,
        width: entry.width, height: entry.height, byteCount: entry.byteCount,
        redactionApplied: entry.redactionApplied, redactionRegionCount: entry.redactionRegionCount,
        wholeFrameRedacted: entry.wholeFrameRedacted, source: entry.source,
        relativePath: entry.relativePath)
    }
    return task
  }

  @discardableResult
  public mutating func toggleFavorite(taskID: UUID, now: Date = Date()) -> Bool {
    guard let index = index(of: taskID) else { return false }
    state.tasks[index].favorite.toggle()
    state.tasks[index].updatedAt = now
    return state.tasks[index].favorite
  }

  @discardableResult
  public mutating func setFavorite(taskID: UUID, favorite: Bool) -> Bool {
    guard let index = index(of: taskID) else { return false }
    state.tasks[index].favorite = favorite
    return favorite
  }

  public mutating func deleteTask(id: UUID) {
    state.tasks.removeAll { $0.id == id }
    state.pendingApprovals.removeAll { $0.taskID == id }
  }

  public mutating func clearHistory() {
    let removed = Set(state.tasks.filter { $0.status.isTerminal }.map(\.id))
    state.tasks.removeAll { $0.status.isTerminal }
    state.pendingApprovals.removeAll { removed.contains($0.taskID) }
  }

  // MARK: Usage, performance, media, network

  public mutating func recordUsage(_ record: UsageRecord) {
    state.usage.append(record)
  }

  public mutating func recordLatency(_ record: LatencyRecord) {
    state.performance.append(record)
  }

  public mutating func recordNetwork(_ entry: NetworkActivityEntry) {
    state.networkActivity.limit = max(state.networkActivity.limit, 10)
    state.networkActivity.record(entry)
  }

  public mutating func addScreenshot(_ entry: ScreenshotHistoryEntry) {
    state.screenshotHistory.removeAll { $0.id == entry.id }
    state.screenshotHistory.append(entry)
  }

  public mutating func removeScreenshot(id: UUID) {
    state.screenshotHistory.removeAll { $0.id == id }
  }

  public mutating func clearScreenshots() {
    state.screenshotHistory.removeAll()
  }

  public mutating func upsertReplay(_ reference: ReplayHistoryReference) {
    state.replayHistory.removeAll { $0.id == reference.id }
    state.replayHistory.append(reference)
  }

  public mutating func removeReplay(id: UUID) {
    state.replayHistory.removeAll { $0.id == id }
  }

  public mutating func clearReplays() {
    state.replayHistory.removeAll()
  }

  public func usageSummary() -> UsageSummary {
    UsageSummarizer.summarize(state.usage)
  }

  public func latencySummary() -> LatencySummary {
    PerformanceMetrics.summarize(state.performance)
  }

  // MARK: Retention and wipe

  @discardableResult
  public mutating func prune(policy: DataRetentionPolicy, now: Date = Date()) -> RetentionPruneSummary {
    if state.networkActivity.limit != policy.maxNetworkEntries {
      state.networkActivity.limit = policy.maxNetworkEntries
    }
    return RetentionEngine.prune(state: &state, policy: policy, now: now)
  }

  public mutating func wipe(_ scope: WipeScope) {
    if scope.contains(.history) {
      state.tasks.removeAll { $0.status.isTerminal }
      let remainingTaskIDs = Set(state.tasks.map(\.id))
      state.pendingApprovals.removeAll { !remainingTaskIDs.contains($0.taskID) }
    }
    if scope.contains(.timeline) {
      for index in state.tasks.indices {
        state.tasks[index].timeline.removeAll()
      }
    }
    if scope.contains(.screenshots) {
      state.screenshotHistory.removeAll()
    }
    if scope.contains(.replays) {
      state.replayHistory.removeAll()
    }
    if scope.contains(.networkActivity) {
      state.networkActivity.clear()
    }
    if scope.contains(.usage) {
      state.usage.removeAll()
    }
    if scope.contains(.performance) {
      state.performance.removeAll()
    }
  }
}

// MARK: - File persistence

/// Persists workspace history atomically in an owner-only file (`0600`, directory `0700`).
/// Corrupt, unsupported, or non-local files fail closed instead of loading partial state.
public struct WorkspaceFileStore: Sendable {
  public let file: URL

  public init(file: URL) {
    self.file = file
  }

  public func load() throws -> WorkspaceState {
    guard file.isFileURL else { throw Problem("Workspace file URL must be local.") }
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    guard manager.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
      return WorkspaceState()
    }
    guard !isDirectory.boolValue else {
      throw Problem("Workspace file is invalid.")
    }
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch {
      throw Problem("Could not read workspace data.")
    }
    let decoder = JSONDecoder()
    let state: WorkspaceState
    do {
      state = try decoder.decode(WorkspaceState.self, from: data)
    } catch {
      throw Problem("Workspace data is malformed.")
    }
    guard state.schemaVersion == WorkspaceState.currentSchemaVersion else {
      throw Problem("Workspace data uses an unsupported version.")
    }
    var ids = Set<UUID>()
    for task in state.tasks {
      guard ids.insert(task.id).inserted else {
        throw Problem("Workspace data contains duplicate task IDs.")
      }
      guard task.attempt >= 1, task.tokenCount >= 0 else {
        throw Problem("Workspace data contains an invalid task.")
      }
    }
    var screenshotIDs = Set<UUID>()
    for entry in state.screenshotHistory {
      guard screenshotIDs.insert(entry.id).inserted else {
        throw Problem("Workspace data contains duplicate screenshot IDs.")
      }
      guard !entry.redactionApplied || entry.byteCount >= 0 else {
        throw Problem("Workspace data contains an invalid screenshot record.")
      }
    }
    var replayIDs = Set<UUID>()
    for replay in state.replayHistory {
      guard replayIDs.insert(replay.id).inserted else {
        throw Problem("Workspace data contains duplicate replay IDs.")
      }
    }
    guard state.networkActivity.limit >= 10, state.networkActivity.limit <= 1000 else {
      throw Problem("Workspace data contains an invalid network activity limit.")
    }
    return state
  }

  public func save(_ state: WorkspaceState) throws {
    guard file.isFileURL else { throw Problem("Workspace file URL must be local.") }
    let parent = file.deletingLastPathComponent()
    let manager = FileManager.default
    do {
      try manager.createDirectory(
        at: parent, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
    } catch {
      throw Problem("Could not create the workspace folder.")
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data: Data
    do {
      data = try encoder.encode(state)
    } catch {
      throw Problem("Could not encode workspace data.")
    }
    let temporary = parent.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString).tmp")
    guard manager.createFile(
      atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
    else {
      throw Problem("Could not save workspace data.")
    }
    do {
      try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
      let status = temporary.path.withCString { source in
        file.path.withCString { destination in
          rename(source, destination)
        }
      }
      guard status == 0 else {
        throw Problem("Could not save workspace data.")
      }
    } catch {
      try? manager.removeItem(at: temporary)
      if let problem = error as? Problem { throw problem }
      throw Problem("Could not save workspace data.")
    }
  }

  public func deleteArchive() throws {
    guard file.isFileURL else { throw Problem("Workspace file URL must be local.") }
    let manager = FileManager.default
    if manager.fileExists(atPath: file.path) {
      do {
        try manager.removeItem(at: file)
      } catch {
        throw Problem("Could not delete workspace data.")
      }
    }
  }
}

// MARK: - Optional local screenshot history storage

/// Stores redacted screenshot files only when the user opts in. Uses a private `0700` folder and
/// `0600` files with validated relative paths; never stores raw unredacted frames by itself.
public struct ScreenshotHistoryStore: Sendable {
  public static let fileName = "screenshot.jpg"
  public let rootURL: URL

  public init(rootURL: URL) {
    self.rootURL = rootURL
  }

  public static func relativePath(for id: UUID) -> String {
    "\(id.uuidString)/\(fileName)"
  }

  public static func isSafeRelativePath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("..") else {
      return false
    }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return false }
    return parts[1] == fileName
  }

  public func saveRedactedJPEG(id: UUID, data: Data) throws -> String {
    guard !data.isEmpty else { throw Problem("Refusing to store an empty screenshot.") }
    let manager = FileManager.default
    let directory = rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    do {
      try manager.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)
      try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    } catch {
      throw Problem("Could not create screenshot history folder.")
    }
    let fileURL = directory.appendingPathComponent(Self.fileName, isDirectory: false)
    let temporary = directory.appendingPathComponent(".tmp-\(UUID().uuidString)")
    guard manager.createFile(
      atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
    else {
      throw Problem("Could not store screenshot.")
    }
    do {
      try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
      if manager.fileExists(atPath: fileURL.path) {
        try manager.removeItem(at: fileURL)
      }
      try manager.moveItem(at: temporary, to: fileURL)
    } catch {
      try? manager.removeItem(at: temporary)
      throw Problem("Could not store screenshot.")
    }
    return Self.relativePath(for: id)
  }

  public func fileURL(for entry: ScreenshotHistoryEntry) -> URL? {
    guard let relativePath = entry.relativePath,
      Self.isSafeRelativePath(relativePath),
      relativePath.hasPrefix(entry.id.uuidString + "/")
    else { return nil }
    let candidate = rootURL.appendingPathComponent(relativePath, isDirectory: false).standardizedFileURL
    let expectedRoot = rootURL.standardizedFileURL.path + "/"
    guard candidate.path.hasPrefix(expectedRoot) else { return nil }
    guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
      values.isRegularFile == true, values.isSymbolicLink != true
    else { return nil }
    return candidate
  }

  public func delete(id: UUID, relativePath: String? = nil) {
    if let relativePath, !Self.isSafeRelativePath(relativePath) { return }
    let directory = rootURL.appendingPathComponent(id.uuidString, isDirectory: true).standardizedFileURL
    let expectedRoot = rootURL.standardizedFileURL.path + "/"
    guard directory.path.hasPrefix(expectedRoot) else { return }
    try? FileManager.default.removeItem(at: directory)
  }

  public func deleteAll() {
    let manager = FileManager.default
    guard manager.fileExists(atPath: rootURL.path) else { return }
    guard let children = try? manager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else {
      return
    }
    for child in children where UUID(uuidString: child.lastPathComponent) != nil {
      try? manager.removeItem(at: child)
    }
  }

  public func totalBytes(entries: [ScreenshotHistoryEntry]) -> UInt64 {
    entries.reduce(UInt64(0)) { partial, entry in
      guard let url = fileURL(for: entry),
        let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
        let size = values.fileSize
      else { return partial }
      return partial &+ UInt64(max(0, size))
    }
  }
}
