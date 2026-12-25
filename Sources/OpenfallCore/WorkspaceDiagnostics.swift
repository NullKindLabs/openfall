import Foundation

// MARK: - Concise action summaries

public enum ActionSummaryBuilder {
  /// Summarizes a loop log entry for the timeline without recording typed text or secrets.
  public static func summarize(_ entry: AgentLoop.Entry) -> String {
    var text = entry.text
    if text.hasPrefix("Type "), let separator = text.range(of: " in ") {
      text = "Typed into " + text[separator.upperBound...]
    }
    let concise = PrivacyRedactor.concise(text, limit: 110)
    switch entry.outcome {
    case .running:
      return concise
    case .done:
      return concise
    case .failed(let reason):
      let safeReason = PrivacyRedactor.concise(reason, limit: 60)
      return "\(concise) — failed\(safeReason.isEmpty ? "" : ": \(safeReason)")"
    case .declined:
      return "\(concise) — declined"
    }
  }

  public static func timelineKind(for outcome: AgentLoop.Entry.Outcome) -> ExecutionEventKind {
    switch outcome {
    case .failed: .actionFailed
    case .declined: .declined
    case .running, .done: .action
    }
  }

  public static func summarizeResult(_ text: String, limit: Int = 500) -> String {
    PrivacyRedactor.concise(text, limit: limit)
  }

  public static func summarizeError(_ text: String, limit: Int = 300) -> String {
    PrivacyRedactor.concise(text, limit: limit)
  }
}

// MARK: - Retry and resume plans

public enum RetryResumeKind: String, Codable, Sendable {
  case retry
  case resume

  public var title: String {
    switch self {
    case .retry: "Retry"
    case .resume: "Resume"
    }
  }
}

public struct ResumePlan: Equatable, Codable, Sendable {
  public let sourceTaskID: UUID
  public let kind: RetryResumeKind
  public let goal: String
  public let launchGoal: String
  public let attempt: Int
  public let retryOf: UUID
  public let origin: TaskOrigin
  public let favorite: Bool
  public let profileID: UUID?
  public let workflowID: UUID?
  public let completedActions: [String]
  public let resumeNote: String?

  public init(
    sourceTaskID: UUID,
    kind: RetryResumeKind,
    goal: String,
    launchGoal: String,
    attempt: Int,
    retryOf: UUID,
    origin: TaskOrigin,
    favorite: Bool,
    profileID: UUID?,
    workflowID: UUID?,
    completedActions: [String],
    resumeNote: String?
  ) {
    self.sourceTaskID = sourceTaskID
    self.kind = kind
    self.goal = goal
    self.launchGoal = launchGoal
    self.attempt = attempt
    self.retryOf = retryOf
    self.origin = origin
    self.favorite = favorite
    self.profileID = profileID
    self.workflowID = workflowID
    self.completedActions = completedActions
    self.resumeNote = resumeNote
  }
}

public enum RetryResumePlanner {
  public static func retryPlan(for task: WorkspaceTask) -> ResumePlan? {
    guard task.status.isTerminal else { return nil }
    let actions = Array(task.completedActionSummaries.suffix(6))
    return ResumePlan(
      sourceTaskID: task.id,
      kind: .retry,
      goal: task.goal,
      launchGoal: task.goal,
      attempt: task.attempt + 1,
      retryOf: task.id,
      origin: .retry,
      favorite: task.favorite,
      profileID: task.profileID,
      workflowID: task.workflowID,
      completedActions: actions,
      resumeNote: nil)
  }

  public static func resumePlan(for task: WorkspaceTask) -> ResumePlan? {
    guard task.canResume else { return nil }
    let actions = Array(task.completedActionSummaries.suffix(6))
    let note: String
    if actions.isEmpty {
      note = "Previous attempt stopped before completing a step. Resume the same goal with a fresh approach."
    } else {
      note = "Already completed in the previous attempt: "
        + actions.joined(separator: "; ")
        + ". Continue from there without repeating completed actions."
    }
    return ResumePlan(
      sourceTaskID: task.id,
      kind: .resume,
      goal: task.goal,
      launchGoal: task.goal + "\n\nResume context: " + note,
      attempt: task.attempt + 1,
      retryOf: task.id,
      origin: .resume,
      favorite: task.favorite,
      profileID: task.profileID,
      workflowID: task.workflowID,
      completedActions: actions,
      resumeNote: note)
  }
}

// MARK: - Redacted diagnostics

public struct DiagnosticMemorySummary: Equatable, Codable, Sendable {
  public let memoryEnabled: Bool
  public let privateMode: Bool
  public let entryCount: Int
  public let expiredCount: Int

  public init(memoryEnabled: Bool, privateMode: Bool, entryCount: Int, expiredCount: Int) {
    self.memoryEnabled = memoryEnabled
    self.privateMode = privateMode
    self.entryCount = max(0, entryCount)
    self.expiredCount = max(0, expiredCount)
  }

  public static let none = DiagnosticMemorySummary(
    memoryEnabled: false, privateMode: false, entryCount: 0, expiredCount: 0)
}

private struct DiagnosticPolicySummary: Codable {
  let readOnlyMode: Bool
  let privateMode: Bool
  let activeProfileName: String?
  let profileCount: Int
  let excludePrivateBrowsing: Bool
  let pauseOnSensitiveContent: Bool
  let redactionRegionCount: Int
  let redactWholeFrameForSensitiveContent: Bool
  let requireRedactionAttestation: Bool
  let storeScreenshotFiles: Bool
  let adaptiveSamplingEnabled: Bool
  let batterySaverEnabled: Bool
  let pauseReplayInBatterySaver: Bool
  let maxHistoryTasks: Int
  let maxTaskAgeDays: Int
  let maxScreenshotAgeDays: Int
  let maxReplayAgeDays: Int
  let maxMemoryAgeDays: Int
}

private struct DiagnosticCaptureSummary: Codable {
  let label: String
  let isCapturing: Bool
  let isRecording: Bool
  let audioCaptured: Bool
  let videoUploadAllowed: Bool
}

private struct DiagnosticEvent: Codable {
  let timestamp: Date
  let kind: String
  let summary: String
  let durationMs: Int?
}

private struct DiagnosticTask: Codable {
  let id: UUID
  let title: String
  let status: String
  let origin: String
  let favorite: Bool
  let createdAt: Date
  let startedAt: Date?
  let finishedAt: Date?
  let durationMs: Int?
  let attempt: Int
  let retryOf: UUID?
  let profileID: UUID?
  let workflowID: UUID?
  let tokenCount: Int
  let thinkTimeSeconds: Double
  let actTimeSeconds: Double
  let resultSummary: String?
  let errorSummary: String?
  let grantedApps: [String]
  let timeline: [DiagnosticEvent]
}

private struct DiagnosticUsage: Codable {
  let requestCount: Int
  let totalTokens: Int
  let inputTokens: Int
  let outputTokens: Int
  let totalEstimatedCostUSD: Double?
  let pricedRecordCount: Int
  let unpricedRecordCount: Int
  let allCostsEstimated: Bool
}

private struct DiagnosticScreenshot: Codable {
  let id: UUID
  let taskID: UUID?
  let createdAt: Date
  let targetAppName: String
  let width: Int
  let height: Int
  let byteCount: Int
  let redactionApplied: Bool
  let redactionRegionCount: Int
  let wholeFrameRedacted: Bool
  let source: String
  let hasLocalFile: Bool
}

private struct DiagnosticReport: Codable {
  let schemaVersion: Int
  let generatedAt: Date
  let appVersion: String
  let osVersion: String
  let notice: String
  let policy: DiagnosticPolicySummary
  let capture: DiagnosticCaptureSummary
  let memory: DiagnosticMemorySummary
  let tasks: [DiagnosticTask]
  let pendingApprovals: [PendingApproval]
  let usage: DiagnosticUsage
  let performance: LatencySummary
  let networkActivity: [NetworkActivityEntry]
  let screenshots: [DiagnosticScreenshot]
  let replays: [ReplayHistoryReference]
}

public enum DiagnosticExporter {
  public static let notice = "Redacted diagnostic export. Contains no credentials, raw prompts, hidden reasoning, or pixels."

  /// Builds a deterministic redacted JSON report. Defense in depth: every free-form string is
  /// redacted while constructing records and the encoded document is redacted once more.
  public static func redactedJSON(
    state: WorkspaceState,
    policy: PrivacyPolicy,
    captureStatus: CaptureStatus,
    memorySummary: DiagnosticMemorySummary = .none,
    appVersion: String = "Windwake 0.2",
    osVersion: String = ProcessInfo.processInfo.operatingSystemVersionString,
    generatedAt: Date = Date(),
    homeDirectory: String = NSHomeDirectory()
  ) -> String {
    let profile = policy.activeProfile
    let policySummary = DiagnosticPolicySummary(
      readOnlyMode: policy.isReadOnly,
      privateMode: policy.privateMode,
      activeProfileName: profile.map { PrivacyRedactor.concise($0.name, limit: 60) },
      profileCount: policy.profiles.count,
      excludePrivateBrowsing: policy.excludePrivateBrowsing,
      pauseOnSensitiveContent: policy.capture.pauseOnSensitiveContent,
      redactionRegionCount: policy.capture.redaction.regions.count,
      redactWholeFrameForSensitiveContent: policy.capture.redaction.redactWholeFrameForSensitiveContent,
      requireRedactionAttestation: policy.capture.requireRedactionAttestation,
      storeScreenshotFiles: policy.capture.storeScreenshotFiles,
      adaptiveSamplingEnabled: policy.performance.adaptiveSampling.isEnabled,
      batterySaverEnabled: policy.performance.batterySaverEnabled,
      pauseReplayInBatterySaver: policy.performance.pauseReplayInBatterySaver,
      maxHistoryTasks: policy.retention.maxHistoryTasks,
      maxTaskAgeDays: policy.retention.maxTaskAgeDays,
      maxScreenshotAgeDays: policy.retention.maxScreenshotAgeDays,
      maxReplayAgeDays: policy.retention.maxReplayAgeDays,
      maxMemoryAgeDays: policy.retention.maxMemoryAgeDays)
    let captureSummary = DiagnosticCaptureSummary(
      label: PrivacyRedactor.concise(captureStatus.label, limit: 140),
      isCapturing: captureStatus.isCapturing,
      isRecording: captureStatus.isRecording,
      audioCaptured: false,
      videoUploadAllowed: false)
    let tasks = state.tasks.map { task in
      DiagnosticTask(
        id: task.id,
        title: task.title,
        status: task.status.rawValue,
        origin: task.origin.rawValue,
        favorite: task.favorite,
        createdAt: task.createdAt,
        startedAt: task.startedAt,
        finishedAt: task.finishedAt,
        durationMs: task.durationMs,
        attempt: task.attempt,
        retryOf: task.retryOf,
        profileID: task.profileID,
        workflowID: task.workflowID,
        tokenCount: task.tokenCount,
        thinkTimeSeconds: task.thinkTimeSeconds,
        actTimeSeconds: task.actTimeSeconds,
        resultSummary: task.resultSummary,
        errorSummary: task.errorSummary,
        grantedApps: task.grantedApps.map { PrivacyRedactor.concise($0, limit: 60) },
        timeline: task.timeline.map { event in
          DiagnosticEvent(
            timestamp: event.timestamp,
            kind: event.kind.rawValue,
            summary: PrivacyRedactor.concise(event.summary, limit: 140),
            durationMs: event.durationMs)
        })
    }
    let usage = UsageSummarizer.summarize(state.usage)
    let usageSummary = DiagnosticUsage(
      requestCount: usage.requestCount,
      totalTokens: usage.totalTokens,
      inputTokens: usage.inputTokens,
      outputTokens: usage.outputTokens,
      totalEstimatedCostUSD: usage.totalEstimatedCostUSD,
      pricedRecordCount: usage.pricedRecordCount,
      unpricedRecordCount: usage.unpricedRecordCount,
      allCostsEstimated: usage.allCostsEstimated)
    let screenshots = state.screenshotHistory.map { entry in
      DiagnosticScreenshot(
        id: entry.id,
        taskID: entry.taskID,
        createdAt: entry.createdAt,
        targetAppName: entry.targetAppName,
        width: entry.width,
        height: entry.height,
        byteCount: entry.byteCount,
        redactionApplied: entry.redactionApplied,
        redactionRegionCount: entry.redactionRegionCount,
        wholeFrameRedacted: entry.wholeFrameRedacted,
        source: entry.source.rawValue,
        hasLocalFile: entry.relativePath != nil)
    }
    let replays = state.replayHistory.map { replay in
      ReplayHistoryReference(
        id: replay.id,
        taskID: replay.taskID,
        startedAt: replay.startedAt,
        endedAt: replay.endedAt,
        durationSeconds: replay.durationSeconds,
        sizeBytes: replay.sizeBytes,
        targetLabel: replay.targetLabel,
        targetAppName: replay.targetAppName,
        mode: replay.mode,
        sampledFrameCount: replay.sampledFrameCount,
        stoppedReason: replay.stoppedReason,
        wasAbortedForSensitivity: replay.wasAbortedForSensitivity)
    }
    let pending = state.pendingApprovals.map { approval in
      PendingApproval(
        id: approval.id,
        taskID: approval.taskID,
        kind: approval.kind,
        summary: PrivacyRedactor.concise(approval.summary, limit: 120),
        reason: PrivacyRedactor.concise(approval.reason, limit: 260),
        createdAt: approval.createdAt,
        requestID: approval.requestID)
    }
    let report = DiagnosticReport(
      schemaVersion: 1,
      generatedAt: generatedAt,
      appVersion: PrivacyRedactor.concise(appVersion, limit: 40),
      osVersion: PrivacyRedactor.concise(osVersion, limit: 80),
      notice: notice,
      policy: policySummary,
      capture: captureSummary,
      memory: DiagnosticMemorySummary(
        memoryEnabled: memorySummary.memoryEnabled && !policy.privateMode,
        privateMode: policy.privateMode,
        entryCount: memorySummary.entryCount,
        expiredCount: memorySummary.expiredCount),
      tasks: tasks,
      pendingApprovals: pending,
      usage: usageSummary,
      performance: PerformanceMetrics.summarize(state.performance),
      networkActivity: state.networkActivity.entries.map { entry in
        NetworkActivityEntry(
          id: entry.id,
          timestamp: entry.timestamp,
          host: NetworkActivityLog.sanitizeHost(entry.host),
          method: entry.method,
          purpose: entry.purpose,
          taskID: entry.taskID,
          accountLabel: entry.accountLabel.map { PrivacyRedactor.concise($0, limit: 60) },
          bytesOut: entry.bytesOut,
          statusCode: entry.statusCode,
          outcome: PrivacyRedactor.concise(entry.outcome, limit: 120))
      },
      screenshots: screenshots,
      replays: replays)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(report),
      let raw = String(data: data, encoding: .utf8)
    else {
      return "{\"schemaVersion\":1,\"notice\":\"\(notice)\"}"
    }
    /// Applies redaction only inside JSON string literals so encoded numbers and syntax stay intact
    /// (for example a long decimal fraction matching the payment-card digit pattern).
    var redacted = redactJSONStrings(raw)
    if !homeDirectory.isEmpty, homeDirectory != "/" {
      redacted = redacted.replacingOccurrences(of: homeDirectory, with: "~")
    }
    return redacted
  }

  private static func redactJSONStrings(_ raw: String) -> String {
    var result = ""
    result.reserveCapacity(raw.count)
    var literal = ""
    var inString = false
    var escaped = false
    for character in raw {
      if inString {
        if escaped {
          literal.append(character)
          escaped = false
        } else if character == "\\" {
          literal.append(character)
          escaped = true
        } else if character == "\"" {
          result.append(PrivacyRedactor.redact(literal))
          result.append(character)
          literal.removeAll(keepingCapacity: true)
          inString = false
        } else {
          literal.append(character)
        }
      } else if character == "\"" {
        result.append(character)
        literal.removeAll(keepingCapacity: true)
        inString = true
      } else {
        result.append(character)
      }
    }
    if inString {
      result.append(PrivacyRedactor.redact(literal))
    }
    return result
  }
}
