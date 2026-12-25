import Foundation
import OpenfallCore
import SwiftUI

/// Honest origin of current activity, distinguished both visually and for VoiceOver.
enum ActivitySource: Equatable, Sendable {
  case idle
  case microphoneLive
  case localProcessing
  case remoteRequest
  case waitingForUser

  var label: String {
    switch self {
    case .idle: "Ready · Local commands available"
    case .microphoneLive: "Microphone live · On this Mac"
    case .localProcessing: "Local processing · On this Mac"
    case .remoteRequest: "Remote request · AI provider"
    case .waitingForUser: "Waiting for you"
    }
  }

  var shortLabel: String {
    switch self {
    case .idle: "Local ready"
    case .microphoneLive: "Mic live"
    case .localProcessing: "On this Mac"
    case .remoteRequest: "Remote AI"
    case .waitingForUser: "Waiting"
    }
  }

  var symbol: String {
    switch self {
    case .idle: "sparkle"
    case .microphoneLive: "waveform"
    case .localProcessing: "desktopcomputer"
    case .remoteRequest: "arrow.up.right.circle"
    case .waitingForUser: "hand.raised"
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
/// No separate runner; never invents completion percentages.
enum TaskPhase: Equatable, Sendable {
  case idle
  case listening
  case typing
  case transcribing
  case preparing(grace: Duration?)
  case acting(target: String?, detail: String)
  case needsApproval(ApprovalDetails)
  case needsInput(String)
  case completed(String)
  case cancelled(String)
  case failed(String)

  var badgeText: String {
    switch self {
    case .idle: "Ready"
    case .listening: "Listening"
    case .typing: "Drafting"
    case .transcribing: "Transcribing"
    case .preparing: "Preparing"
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
    case .listening: "waveform"
    case .typing: "text.cursor"
    case .transcribing: "waveform.and.magnifyingglass"
    case .preparing: "ellipsis"
    case .acting: "arrow.trianglehead.2.clockwise"
    case .needsApproval: "hand.raised.fill"
    case .needsInput: "questionmark.bubble.fill"
    case .completed: "checkmark.circle.fill"
    case .cancelled: "stop.circle.fill"
    case .failed: "exclamationmark.triangle.fill"
    }
  }

  var source: ActivitySource {
    switch self {
    case .idle, .typing: .idle
    case .listening: .microphoneLive
    case .transcribing: .localProcessing
    case .preparing(let grace): grace != nil ? .localProcessing : .remoteRequest
    case .acting: .remoteRequest
    case .needsApproval, .needsInput: .waitingForUser
    case .completed, .cancelled, .failed: .idle
    }
  }

  var isActive: Bool {
    switch self {
    case .listening, .transcribing, .preparing, .acting, .needsApproval, .needsInput: true
    default: false
    }
  }

  var showsProgressLine: Bool {
    switch self {
    case .transcribing, .preparing, .acting: true
    default: false
    }
  }

  var isMicLive: Bool {
    if case .listening = self { return true }
    return false
  }

  /// Distinguishes explicit user stop/cancellation from errors/failures honestly.
  static func classifyStopped(_ reason: String) -> TaskPhase {
    let lower = reason.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let cancelMarkers = [
      "stopped with esc",
      "stopped by voice",
      "stopped.",
      "stopped by user",
      "cancelled",
      "canceled",
      "replaced by a new task",
      "test does not answer",
    ]
    if lower.isEmpty || cancelMarkers.contains(where: { lower.hasPrefix($0) || lower == $0 }) {
      return .cancelled(reason.isEmpty ? "Stopped." : reason)
    }
    return .failed(reason)
  }

  @MainActor static func from(loop: AgentLoop) -> TaskPhase {
    switch loop.state {
    case .idle:
      return .idle
    case .thinking:
      return .preparing(grace: nil)
    case .acting:
      let last = loop.log.last?.text
      let target = inferTargetApp(from: loop.log)
      return .acting(target: target, detail: last ?? (target.map { "Reading \($0) controls" } ?? "Working"))
    case .confirming(let step, let reason):
      return .needsApproval(ApprovalDetails.parse(step: step, reason: reason))
    case .asking(let question):
      return .needsInput(question)
    case .finished(let answer):
      return .completed(answer)
    case .stopped(let reason):
      return classifyStopped(reason)
    }
  }

  @MainActor static func from(bar: QuickBar, loop: AgentLoop?) -> TaskPhase {
    if let loop, loop.state != .idle {
      let loopPhase = from(loop: loop)
      if case .needsInput = loopPhase, bar.isAnswering {
        return loopPhase
      }
      return loopPhase
    }
    if bar.mic.isTranscribing {
      return .transcribing
    }
    if bar.isStarting {
      return .preparing(grace: bar.startDelay > .zero ? bar.startDelay : nil)
    }
    if bar.isOpen && bar.isListening {
      return .listening
    }
    if !bar.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return .typing
    }
    if bar.message.hasPrefix("Opening") {
      return .acting(target: nil, detail: bar.message)
    }
    if bar.message.hasPrefix("Done") {
      return .completed(bar.message)
    }
    if bar.message.lowercased().hasPrefix("cancelled") || bar.message.lowercased().hasPrefix("canceled") {
      return .cancelled(bar.message)
    }
    return .idle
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
    case .idle, .typing, .cancelled: Look.quiet
    case .listening, .transcribing, .preparing, .acting: Look.falls
    case .needsApproval, .needsInput: Look.amber
    case .completed: Look.moss
    case .failed: Look.danger
    }
  }
}

/// Visual summary for a session history row's outcome (read-only over `AppModel.Activity`).
enum HistoryStatus: Equatable {
  case running, completed, cancelled, failed

  static func from(outcome: AppModel.Activity.Outcome, result: String) -> HistoryStatus {
    switch outcome {
    case .running: .running
    case .done: .completed
    case .stopped:
      if case .failed = TaskPhase.classifyStopped(result) { .failed } else { .cancelled }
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
