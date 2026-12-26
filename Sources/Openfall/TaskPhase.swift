import Foundation
import OpenfallCore
import SwiftUI

extension ProviderWaitStage {
  /// Maps Agent 7's `AgentSessionPhase` to the pure provider wait stage used by UI copy.
  init(sessionPhase: AgentSessionPhase) {
    switch sessionPhase {
    case .loadingCredentials: self = .loadingCredentials
    case .awaitingProvider: self = .awaitingProvider
    default: self = .unknown
    }
  }
}

/// Honest origin of current activity, distinguished both visually and for VoiceOver.
/// Outcomes never fall back to `.idle` ("Local ready").
enum ActivitySource: Equatable, Sendable {
  case idle
  case microphoneLive
  case localProcessing
  case drafting
  case localCommand
  case remoteRequest(String?)
  case waitingForUser
  case completedUnknown
  case cancelled
  case failedUnknown

  var label: String {
    switch self {
    case .idle: "Ready · Local commands available"
    case .microphoneLive: "Microphone live · On this Mac"
    case .localProcessing: "Local processing · On this Mac"
    case .drafting: "Draft on this Mac · not sent yet"
    case .localCommand: "Local action · On this Mac"
    case .remoteRequest(let provider):
      if let clean = TaskOrigin.cleanProviderName(provider) {
        "Remote AI provider: \(clean)"
      } else {
        "Working on request · provider not confirmed"
      }
    case .waitingForUser: "Waiting for you"
    case .completedUnknown: "Task finished"
    case .cancelled: "Stopped before finishing"
    case .failedUnknown: "Task stopped with an error"
    }
  }

  var shortLabel: String {
    switch self {
    case .idle: "Local ready"
    case .microphoneLive: "Mic live"
    case .localProcessing: "On this Mac"
    case .drafting: "Not sent"
    case .localCommand: "Local"
    case .remoteRequest(let provider):
      if let clean = TaskOrigin.cleanProviderName(provider) { clean } else { "Working" }
    case .waitingForUser: "Waiting"
    case .completedUnknown: "Done"
    case .cancelled: "Stopped"
    case .failedUnknown: "Error"
    }
  }

  /// Whether `StateBadge` should append `· shortLabel` after the phase badge text.
  var displaysInBadge: Bool {
    switch self {
    case .idle, .completedUnknown, .cancelled, .failedUnknown: false
    case .remoteRequest(let provider): TaskOrigin.cleanProviderName(provider) != nil
    case .microphoneLive, .localProcessing, .drafting, .localCommand, .waitingForUser: true
    }
  }

  var symbol: String {
    switch self {
    case .idle: "sparkle"
    case .microphoneLive: "waveform"
    case .localProcessing: "desktopcomputer"
    case .drafting: "text.cursor"
    case .localCommand: "macwindow"
    case .remoteRequest: "arrow.up.right.circle"
    case .waitingForUser: "hand.raised"
    case .completedUnknown: "checkmark.circle"
    case .cancelled: "stop.circle"
    case .failedUnknown: "exclamationmark.triangle"
    }
  }
}

/// Structured view of an `AgentLoop.State.confirming(step:reason:)` prompt.
/// Derived strictly from the real policy/step text without fabricating fields.
struct ApprovalDetails: Equatable, Sendable {
  let rawStep: String
  let action: String
  let destination: String?
  let payload: String?
  let reason: String

  static func parse(step: String, reason: String) -> ApprovalDetails {
    let trimmed = step.trimmingCharacters(in: .whitespacesAndNewlines)
    let cleanReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)

    if trimmed.hasPrefix("Open ") {
      let app = String(trimmed.dropFirst(5))
      return ApprovalDetails(
        rawStep: trimmed, action: "Open app", destination: app.isEmpty ? nil : app,
        payload: nil, reason: cleanReason)
    }

    if trimmed.hasPrefix("Go to ") {
      let addr = String(trimmed.dropFirst(6))
      let host = URL(string: addr)?.host()
      return ApprovalDetails(
        rawStep: trimmed, action: "Open web address", destination: host ?? addr,
        payload: host != nil ? addr : nil, reason: cleanReason)
    }

    if trimmed.hasPrefix("Search the web for ") {
      let query = stripQuotes(String(trimmed.dropFirst("Search the web for ".count)))
      return ApprovalDetails(
        rawStep: trimmed, action: "Web search", destination: "Default browser",
        payload: query.isEmpty ? nil : query, reason: cleanReason)
    }

    if trimmed.hasPrefix("Click ") {
      let target = stripQuotes(String(trimmed.dropFirst(6)))
      return ApprovalDetails(
        rawStep: trimmed, action: "Click control", destination: target.isEmpty ? nil : target,
        payload: nil, reason: cleanReason)
    }

    if trimmed.hasPrefix("Type ") {
      let submits = trimmed.hasSuffix(" and press Return")
      let body = submits ? String(trimmed.dropLast(" and press Return".count)) : trimmed
      let afterType = String(body.dropFirst(5))
      if let sep = afterType.range(of: "” in ", options: .backwards) {
        let typed = stripQuotes(String(afterType[..<sep.lowerBound]) + "”")
        let target = stripQuotes(String(afterType[sep.upperBound...]))
        return ApprovalDetails(
          rawStep: trimmed,
          action: submits ? "Type and press Return" : "Type text",
          destination: target.isEmpty ? nil : target,
          payload: typed.isEmpty ? nil : typed,
          reason: cleanReason)
      }
      return ApprovalDetails(
        rawStep: trimmed,
        action: submits ? "Type and press Return" : "Type text",
        destination: nil,
        payload: stripQuotes(afterType),
        reason: cleanReason)
    }

    if trimmed.hasPrefix("Press ") {
      let key = String(trimmed.dropFirst(6))
      return ApprovalDetails(
        rawStep: trimmed, action: "Press key", destination: nil,
        payload: key.isEmpty ? nil : key, reason: cleanReason)
    }

    if trimmed.hasPrefix("Scroll ") {
      let dir = String(trimmed.dropFirst(7))
      return ApprovalDetails(
        rawStep: trimmed, action: "Scroll", destination: nil,
        payload: dir.isEmpty ? nil : dir, reason: cleanReason)
    }

    return ApprovalDetails(
      rawStep: trimmed, action: trimmed, destination: nil, payload: nil, reason: cleanReason)
  }

  private static func stripQuotes(_ value: String) -> String {
    var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if result.hasPrefix("“"), result.hasSuffix("”"), result.count >= 2 {
      result.removeFirst()
      result.removeLast()
    } else if result.hasPrefix("\""), result.hasSuffix("\""), result.count >= 2 {
      result.removeFirst()
      result.removeLast()
    }
    return result
  }
}

/// Unified presentation state mapped from `QuickBar`, `AgentLoop.State`, and local speech state.
/// No separate runner; never invents completion percentages or reports "Local ready" for failures.
enum TaskPhase: Equatable, Sendable {
  case idle
  case startingMic
  case listening
  case typing
  case transcribing
  case preparing(grace: Duration?, origin: TaskOrigin = .remoteProvider(nil))
  case authorizing(origin: TaskOrigin = .remoteProvider(nil))
  case awaitingProvider(origin: TaskOrigin = .remoteProvider(nil))
  case paused(reason: String, waitingForUser: Bool)
  case acting(target: String?, detail: String, origin: TaskOrigin = .remoteProvider(nil))
  case needsApproval(ApprovalDetails)
  case needsInput(String)
  case completed(String, origin: TaskOrigin = .unknown)
  case cancelled(String, origin: TaskOrigin = .unknown)
  case failed(String, origin: TaskOrigin = .unknown)

  var badgeText: String {
    switch self {
    case .idle: "Ready"
    case .startingMic: "Starting mic"
    case .listening: "Listening"
    case .typing: "Drafting"
    case .transcribing: "Transcribing"
    case .preparing: "Preparing"
    case .authorizing: "Authorizing"
    case .awaitingProvider: "Waiting"
    case .paused: "Paused"
    case .acting: "Working"
    case .needsApproval: "Needs approval"
    case .needsInput: "Needs input"
    case .completed: "Completed"
    case .cancelled: "Cancelled"
    case .failed: "Failed"
    }
  }

  var symbol: String {
    switch self {
    case .idle: "circle"
    case .startingMic: "mic"
    case .listening: "waveform"
    case .typing: "text.cursor"
    case .transcribing: "waveform.and.magnifyingglass"
    case .preparing: "ellipsis"
    case .authorizing: "key.fill"
    case .awaitingProvider: "ellipsis"
    case .paused: "pause.circle.fill"
    case .acting: "arrow.trianglehead.2.clockwise"
    case .needsApproval: "hand.raised.fill"
    case .needsInput: "questionmark.bubble.fill"
    case .completed: "checkmark.circle.fill"
    case .cancelled: "stop.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    }
  }

  var origin: TaskOrigin {
    switch self {
    case .idle, .typing, .paused: .unknown
    case .startingMic, .listening, .transcribing: .localSpeech
    case .preparing(let grace, let origin): grace != nil ? .localCommand : origin
    case .authorizing(let origin), .awaitingProvider(let origin): origin
    case .acting(_, _, let origin): origin
    case .needsApproval, .needsInput: .unknown
    case .completed(_, let origin): origin
    case .cancelled(_, let origin): origin
    case .failed(_, let origin): origin
    }
  }

  var source: ActivitySource {
    switch self {
    case .idle: .idle
    case .startingMic: .localProcessing
    case .listening: .microphoneLive
    case .typing: .drafting
    case .transcribing: .localProcessing
    case .preparing(let grace, let origin):
      grace != nil ? .localProcessing : Self.activitySource(for: origin, fallback: .remoteRequest(nil))
    case .authorizing(let origin), .awaitingProvider(let origin):
      Self.activitySource(for: origin, fallback: .remoteRequest(nil))
    case .paused(_, let waitingForUser):
      waitingForUser ? .waitingForUser : .localProcessing
    case .acting(_, _, let origin):
      Self.activitySource(for: origin, fallback: .remoteRequest(nil))
    case .needsApproval, .needsInput: .waitingForUser
    case .completed(_, let origin):
      Self.activitySource(for: origin, fallback: .completedUnknown)
    case .cancelled:
      .cancelled
    case .failed(_, let origin):
      Self.activitySource(for: origin, fallback: .failedUnknown)
    }
  }

  var badgeAccessibilityLabel: String {
    "\(badgeText). \(source.label)."
  }

  var isActive: Bool {
    switch self {
    case .startingMic, .listening, .transcribing, .preparing, .authorizing, .awaitingProvider,
      .paused, .acting, .needsApproval, .needsInput:
      true
    default: false
    }
  }

  var showsProgressLine: Bool {
    switch self {
    case .transcribing, .preparing, .authorizing, .awaitingProvider, .acting: true
    default: false
    }
  }

  var isMicLive: Bool {
    if case .listening = self { return true }
    return false
  }

  /// Distinguishes explicit user stop/cancellation from errors/failures honestly.
  static func classifyStopped(_ reason: String, origin: TaskOrigin = .unknown) -> TaskPhase {
    let safe = FailureDiagnostics.sanitize(reason, maxLength: 260)
    if FailureDiagnostics.isCancellation(safe) {
      return .cancelled(safe.isEmpty ? "Stopped." : safe, origin: origin)
    }
    let resolvedOrigin = FailureDiagnostics.classify(reason: safe, origin: origin).origin
    return .failed(safe.isEmpty ? "The task stopped with an error." : safe, origin: resolvedOrigin)
  }

  @MainActor static func from(
    loop: AgentLoop,
    origin: TaskOrigin = .unknown,
    sessionSnapshot: AgentSessionSnapshot? = nil
  ) -> TaskPhase {
    let sessionPhase = sessionSnapshot?.phase ?? loop.sessionPhase
    // A manual pause at a safe boundary wins over thinking/acting; leave prompt-driven pauses
    // as needsApproval/needsInput so the pending decision stays visible.
    if case .paused(let reason, let waiting) = sessionPhase, !waiting {
      return .paused(reason: reason, waitingForUser: false)
    }
    switch loop.state {
    case .idle:
      return .idle
    case .thinking:
      switch sessionPhase {
      case .loadingCredentials:
        return .authorizing(origin: origin)
      case .awaitingProvider:
        return .awaitingProvider(origin: origin)
      default:
        return .preparing(grace: nil, origin: origin)
      }
    case .acting:
      let last = loop.log.last?.text
      let target = inferTargetApp(from: loop.log)
      return .acting(
        target: target,
        detail: last ?? (target.map { "Reading \($0) controls" } ?? "Working"),
        origin: origin)
    case .confirming(let step, let reason):
      return .needsApproval(ApprovalDetails.parse(step: step, reason: reason))
    case .asking(let question):
      return .needsInput(question)
    case .finished(let answer):
      return .completed(answer, origin: origin)
    case .stopped(let reason):
      return classifyStopped(reason, origin: origin)
    }
  }

  /// Honest provider wait copy from Agent 7's observed session phase. Unknown phases stay neutral;
  /// credentials loading is authorizing, not waiting for a provider response.
  /// Pass the observable `AgentSessionSnapshot` from `onSessionChange` because
  /// `AgentLoop.inferenceStage` is observation-ignored; `loop.sessionPhase` is the fallback.
  @MainActor static func providerWait(
    loop: AgentLoop,
    sessionSnapshot: AgentSessionSnapshot? = nil,
    origin: TaskOrigin = .unknown
  ) -> ProviderWaitPresentation {
    let sessionPhase = sessionSnapshot?.phase ?? loop.sessionPhase
    return ProviderWaitPresentation.resolve(
      stage: ProviderWaitStage(sessionPhase: sessionPhase),
      origin: origin)
  }

  @MainActor static func from(
    bar: QuickBar,
    loop: AgentLoop?,
    sessionSnapshot: AgentSessionSnapshot? = nil
  ) -> TaskPhase {
    if let loop, loop.state != .idle {
      return from(
        loop: loop, origin: bar.currentAgentOrigin, sessionSnapshot: sessionSnapshot)
    }
    if bar.mic.isTranscribing {
      return .transcribing
    }
    if bar.isStarting {
      return .preparing(grace: bar.startDelay > .zero ? bar.startDelay : nil, origin: .localCommand)
    }
    if bar.isStartingMicrophone {
      return .startingMic
    }
    if bar.isActivelyListening {
      return .listening
    }
    if !bar.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .typing
    }
    let cleanMessage = FailureDiagnostics.sanitize(bar.message, maxLength: 260)
    let lowerMessage = cleanMessage.lowercased()
    if bar.message.hasPrefix("Opening") {
      return .acting(target: nil, detail: cleanMessage, origin: .localCommand)
    }
    let performanceOutcome = cleanMessage.isEmpty ? nil : bar.performance?.outcomeLabel
    if lowerMessage.hasPrefix("cancelled") || lowerMessage.hasPrefix("canceled")
      || performanceOutcome == "cancelled"
    {
      return .cancelled(cleanMessage.isEmpty ? "Stopped." : cleanMessage, origin: .localCommand)
    }
    if bar.messageNeedsAISettings || FailureDiagnostics.isFailureMessage(cleanMessage)
      || performanceOutcome == "failed"
    {
      let reason = cleanMessage.isEmpty ? "The task stopped with an error." : cleanMessage
      let origin: TaskOrigin = bar.messageNeedsAISettings ? .unknown : .localCommand
      let classified = classifyStopped(reason, origin: origin)
      if case .failed = classified { return classified }
      return .failed(reason, origin: origin)
    }
    if cleanMessage.hasPrefix("Done") {
      return .completed(cleanMessage, origin: bar.lastLocalOutcomeOrigin)
    }
    return .idle
  }

  private static func activitySource(for origin: TaskOrigin, fallback: ActivitySource) -> ActivitySource {
    switch origin {
    case .unknown: fallback
    case .localCommand: .localCommand
    case .localSpeech: .localProcessing
    case .remoteProvider(let name):
      .remoteRequest(TaskOrigin.cleanProviderName(name))
    }
  }

  private static func inferTargetApp(from log: [AgentLoop.Entry]) -> String? {
    for entry in log.reversed() {
      if entry.text.hasPrefix("Open ") {
        let candidate = String(entry.text.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.isEmpty { return candidate }
      }
      if entry.text.hasPrefix("Go to ") {
        let addr = String(entry.text.dropFirst(6))
        if let host = URL(string: addr)?.host(), !host.isEmpty { return host }
      }
    }
    return nil
  }

  func tintColor() -> Color {
    switch self {
    case .idle, .typing, .cancelled, .paused: Look.quiet
    case .startingMic, .listening, .transcribing, .preparing, .authorizing, .awaitingProvider,
      .acting:
      Look.falls
    case .needsApproval, .needsInput: Look.amber
    case .completed: Look.moss
    case .failed: Look.danger
    }
  }
}

/// Visual summary for a session history row's outcome (read-only over `AppModel.Activity`).
enum HistoryStatus: Equatable {
  case running, completed, cancelled, failed

  static func from(
    outcome: AppModel.Activity.Outcome,
    result: String,
    performanceSummary: String? = nil
  ) -> HistoryStatus {
    switch outcome {
    case .running:
      return .running
    case .failed:
      return .failed
    case .done:
      // Local failures were recorded with `.done` by legacy callers; never label a
      // `failed`/`cancelled` performance summary as Completed.
      if let summary = performanceSummary {
        let parts = summary.lowercased()
          .split(separator: "·")
          .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if parts.contains("failed") { return .failed }
        if parts.contains("cancelled") { return .cancelled }
      }
      return .completed
    case .stopped:
      if case .failed = TaskPhase.classifyStopped(result) {
        return .failed
      } else {
        return .cancelled
      }
    }
  }

  var label: String {
    switch self {
    case .running: "Running"
    case .completed: "Completed"
    case .cancelled: "Cancelled"
    case .failed: "Failed"
    }
  }

  func label(origin: TaskOrigin) -> String {
    guard self != .cancelled, let short = origin.shortLabel else { return label }
    return "\(label) · \(short)"
  }

  var symbol: String {
    switch self {
    case .running: "arrow.trianglehead.2.clockwise"
    case .completed: "checkmark.circle.fill"
    case .cancelled: "stop.circle"
    case .failed: "exclamationmark.triangle.fill"
    }
  }

  var color: Color {
    switch self {
    case .running: Look.falls
    case .completed: Look.moss
    case .cancelled: Look.quiet
    case .failed: Look.danger
    }
  }

  var isRetryProminent: Bool { self == .failed || self == .cancelled }
}
