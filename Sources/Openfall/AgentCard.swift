import AppKit
import OpenfallCore
import SwiftUI

/// One task in Windwake's Airflow style: goal, honest state/origin, expandable steps,
/// structured approval details, question prompt, result, or honest error/cancel with retry.
struct AgentCard: View {
  let loop: AgentLoop
  var sessionSnapshot: AgentSessionSnapshot? = nil
  var isCard = true
  var isListening: () -> Bool = { false }
  var observationStatus: () -> String = { "" }
  var onRetry: (() -> Void)?
  var onReviewVisualConsent: (() -> Void)?
  var origin: () -> TaskOrigin = { .unknown }
  var speechStatusLabel: (() -> String)?
  var onOpenAISettings: (() -> Void)?
  var onOpenAccessibilitySettings: (() -> Void)?

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var textHeight: CGFloat = 18
  @State private var reply = ""
  @State private var copied = false
  @State private var copiedDiagnostics = false
  @State private var showsSteps = false
  @State private var showsDiagnostics = false
  @FocusState private var isReplying: Bool

  private var runOrigin: TaskOrigin { origin() }
  private var phase: TaskPhase {
    TaskPhase.from(loop: loop, origin: runOrigin, sessionSnapshot: sessionSnapshot)
  }
  private var failureDiagnostics: FailureDiagnostics? {
    guard case .failed(let reason, let resolvedOrigin) = phase else { return nil }
    return FailureDiagnostics.classify(
      reason: reason,
      origin: resolvedOrigin,
      stepCount: loop.log.count,
      speechStatusLabel: speechStatusLabel?()
    )
  }

  var body: some View {
    if loop.state != .idle {
      VStack(alignment: .leading, spacing: 12) {
        header
        if phase.showsProgressLine {
          AirflowProgressLine(height: 2.5)
        }
        if showsSteps, !loop.log.isEmpty { steps }
        detail
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(isCard ? 18 : 0)
      .background {
        if isCard {
          let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
          shape.fill(Look.surface.opacity(0.96))
            .overlay { shape.strokeBorder(Look.surfaceStroke, lineWidth: 1) }
            .shadow(color: Color.black.opacity(0.24), radius: 18, x: 0, y: 8)
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: loop.state)
      .onChange(of: loop.goal) {
        showsSteps = false
        showsDiagnostics = false
        reply = ""
        copied = false
        copiedDiagnostics = false
        textHeight = 18
      }
      .onChange(of: loop.state) { _, state in
        reply = ""
        copied = false
        copiedDiagnostics = false
        showsDiagnostics = false
        textHeight = 18
        if case .asking = state { isReplying = true } else { isReplying = false }
      }
    }
  }

  // MARK: Header

  private var header: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 6) {
        Text(loop.goal)
          .font(Look.yours(16.5))
          .foregroundStyle(Look.ink)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
          .help(loop.goal)
        HStack(spacing: 8) {
          StateBadge(phase: phase, showsSource: phase.source.displaysInBadge && phase.origin != .unknown)
          Text(statusSubtitle)
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityLabel(statusSubtitleAccessibility)
          if !loop.log.isEmpty {
            Button(showsSteps ? "Hide steps" : loop.log.count == 1 ? "1 step" : "\(loop.log.count) steps") {
              showsSteps.toggle()
            }
            .buttonStyle(.plain)
            .font(Look.ours(11.5, .medium).monospacedDigit())
            .foregroundStyle(Look.falls)
            .fixedSize()
            .accessibilityHint("Shows or hides each recorded action for this task.")
          }
        }
      }
      Spacer(minLength: 0)
      HStack(spacing: 6) {
        if loop.state.isActive {
          Button {
            loop.stop("Stopped by user.")
          } label: {
            Label("Stop", systemImage: "stop.fill")
          }
          .buttonStyle(WordButton())
          .accessibilityLabel("Stop task")
          .help("Stop (Esc)")
          .testButton("Agent Stop")
        } else {
          if case .finished(let answer) = loop.state { copyButton(answer) }
          if case .stopped = loop.state {
            if let diagnostics = failureDiagnostics {
              if diagnostics.primaryActions.contains(.openAISettings), let onOpenAISettings {
                Button("AI settings", action: onOpenAISettings)
                  .buttonStyle(WordButton())
                  .accessibilityLabel("Open AI settings")
              } else if diagnostics.primaryActions.contains(.openAccessibilitySettings),
                let onOpenAccessibilitySettings
              {
                Button("Accessibility settings", action: onOpenAccessibilitySettings)
                  .buttonStyle(WordButton())
                  .accessibilityLabel("Open Accessibility settings")
              }
            }
            if let onRetry {
              Button("Retry", action: onRetry)
                .buttonStyle(WordButton(isMain: true))
                .accessibilityLabel("Retry task")
            }
          }
          if isCard {
            Button { loop.clear() } label: { Image(systemName: "xmark") }
              .buttonStyle(SymbolButton())
              .accessibilityLabel("Dismiss")
              .help("Dismiss")
              .testButton("Agent Clear")
          }
        }
      }
    }
  }

  private var liveStatus: String {
    FailureDiagnostics.sanitize(observationStatus(), maxLength: 220)
  }

  private var statusSubtitle: String {
    let live = liveStatus
    switch phase {
    case .idle:
      return ""
    case .startingMic:
      return "Starting microphone on this Mac"
    case .typing:
      return "Drafting"
    case .listening:
      return "Microphone live"
    case .transcribing:
      return "Local processing on this Mac"
    case .preparing(_, let prepOrigin):
      if !live.isEmpty {
        return live
      } else {
        let origin = prepOrigin == .unknown ? runOrigin : prepOrigin
        return TaskPhase.providerWait(loop: loop, sessionSnapshot: sessionSnapshot, origin: origin)
          .statusText
      }
    case .authorizing(let prepOrigin), .awaitingProvider(let prepOrigin):
      if !live.isEmpty {
        return live
      } else {
        let origin = prepOrigin == .unknown ? runOrigin : prepOrigin
        return TaskPhase.providerWait(loop: loop, sessionSnapshot: sessionSnapshot, origin: origin)
          .statusText
      }
    case .paused(let reason, let waitingForUser):
      if waitingForUser {
        return "Paused until you respond"
      } else {
        return reason.isEmpty ? "Paused" : "Paused · \(reason)"
      }
    case .acting(let target, let detail, _):
      if !live.isEmpty {
        return live
      } else if let target, !detail.lowercased().contains(target.lowercased()) {
        return "\(target) · \(detail)"
      } else {
        return detail
      }
    case .needsApproval:
      return "Paused until you approve or decline"
    case .needsInput:
      return "Paused until you answer"
    case .completed:
      return "Result returned"
    case .cancelled:
      return "No further actions"
    case .failed:
      return failureDiagnostics?.category.subtitle ?? "Task stopped with an error"
    }
  }

  private var statusSubtitleAccessibility: String {
    switch phase {
    case .preparing, .authorizing, .awaitingProvider:
      if liveStatus.isEmpty {
        let origin = phase.origin == .unknown ? runOrigin : phase.origin
        return TaskPhase.providerWait(loop: loop, sessionSnapshot: sessionSnapshot, origin: origin)
          .accessibilityLabel
      }
    case .paused(let reason, let waitingForUser):
      return waitingForUser
        ? "Paused until you respond." : (reason.isEmpty ? "Paused." : "Paused. \(reason)")
    default:
      break
    }
    return statusSubtitle
  }

  // MARK: Steps

  private var steps: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(loop.log) { entry in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(entry.outcome))
              .font(Look.ours(10, .semibold))
              .foregroundStyle(Self.color(entry.outcome))
              .frame(width: 13)
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.text).foregroundStyle(Look.ink).lineLimit(2)
              if case .failed(let reason) = entry.outcome {
                Text(reason).foregroundStyle(Look.danger).lineLimit(2)
              } else if case .declined = entry.outcome {
                Text("Declined — not performed").foregroundStyle(Look.quiet).lineLimit(1)
              }
            }
          }
          .font(Look.ours(12))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.spoken(entry))
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .defaultScrollAnchor(.bottom)
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(CGFloat(loop.log.count) * 26 + 20, 152))
    .background(Look.fill.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Look.line, lineWidth: 0.75) }
  }

  private static func symbol(_ outcome: AgentLoop.Entry.Outcome) -> String {
    switch outcome {
    case .running: "ellipsis"
    case .done: "checkmark"
    case .failed: "exclamationmark.triangle"
    case .declined: "minus.circle"
    }
  }

  private static func color(_ outcome: AgentLoop.Entry.Outcome) -> Color {
    switch outcome {
    case .running: Look.falls
    case .done: Look.moss
    case .failed: Look.danger
    case .declined: Look.quiet
    }
  }

  private static func spoken(_ entry: AgentLoop.Entry) -> String {
    switch entry.outcome {
    case .running: "Running: \(entry.text)"
    case .done: "Done: \(entry.text)"
    case .failed(let reason): "Failed: \(entry.text). \(reason)"
    case .declined: "Declined: \(entry.text)"
    }
  }

  // MARK: Detail

  @ViewBuilder private var detail: some View {
    switch loop.state {
    case .confirming(let step, let reason):
      confirmation(ApprovalDetails.parse(step: step, reason: reason))
    case .asking(let text):
      question(text)
    case .finished(let answer):
      long(answer, Look.ours(13.5), limit: 240)
    case .stopped(let reason):
      let diagnostics = failureDiagnostics
      let isFailure = diagnostics != nil
      let displayReason = diagnostics?.safeSummary ?? FailureDiagnostics.sanitize(reason, maxLength: 260)
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: isFailure ? "exclamationmark.triangle.fill" : "stop.circle")
            .font(Look.ours(12.5, .semibold))
            .foregroundStyle(isFailure ? Look.danger : Look.quiet)
            .padding(.top, 1)
          VStack(alignment: .leading, spacing: 4) {
            Text(displayReason)
              .font(Look.ours(13))
              .foregroundStyle(Look.ink)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            if let diagnostics {
              Text(diagnostics.recoveryHint)
                .font(Look.ours(11.5))
                .foregroundStyle(Look.quiet)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        if let diagnostics {
          HStack(spacing: 10) {
            Button(showsDiagnostics ? "Hide diagnostics" : "Diagnostics") {
              showsDiagnostics.toggle()
            }
            .buttonStyle(.plain)
            .font(Look.ours(11, .medium))
            .foregroundStyle(Look.falls)
            .accessibilityHint("Shows or hides privacy-safe error details without prompts, keys, or screen contents.")
            Button(copiedDiagnostics ? "Copied" : "Copy diagnostics") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(diagnostics.diagnosticText, forType: .string)
              copiedDiagnostics = true
            }
            .buttonStyle(.plain)
            .font(Look.ours(11, .medium))
            .foregroundStyle(Look.quiet)
            Spacer(minLength: 0)
          }
          if showsDiagnostics {
            Text(diagnostics.diagnosticText)
              .font(Look.mono(10.5, .regular))
              .foregroundStyle(Look.quiet)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
              .padding(8)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Look.fill.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          }
        }
      }
      .padding(11)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        (isFailure ? Look.danger : Look.ink).opacity(0.06),
        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder((isFailure ? Look.danger : Look.ink).opacity(0.18), lineWidth: 0.75)
      }
    case .idle, .thinking, .acting:
      EmptyView()
    }
  }

  private func confirmation(_ details: ApprovalDetails) -> some View {
    VStack(alignment: .leading, spacing: 11) {
      VStack(alignment: .leading, spacing: 7) {
        approvalRow("Action", details.action, isPrimary: true)
        if let destination = details.destination {
          approvalRow("Destination", destination, isPrimary: false)
        }
        if let payload = details.payload, !payload.isEmpty {
          VStack(alignment: .leading, spacing: 3) {
            Text("Payload")
              .font(Look.ours(11, .semibold))
              .foregroundStyle(Look.quiet)
            long(payload, Look.mono(12, .regular), limit: 76)
              .padding(.horizontal, 9)
              .padding(.vertical, 6)
              .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          }
        }
        if !details.reason.isEmpty {
          Text(details.reason)
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 2)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Look.amber.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Look.amber.opacity(0.28), lineWidth: 0.9)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(approvalSpokenLabel(details))

      HStack(spacing: 8) {
        Text("Nothing runs until you choose")
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
        Spacer(minLength: 6)
        Button("Don’t allow") {
          guard case .confirming = loop.state else { return }
          loop.respond(false)
        }
        .buttonStyle(WordButton())
        .accessibilityHint("Declines this proposed action without performing it.")
        .testButton("Agent Decline")
        Button("Allow once") {
          guard case .confirming = loop.state else { return }
          loop.respond(true)
        }
        .buttonStyle(WordButton(isMain: true))
        .accessibilityHint("Performs only this proposed step once.")
        .testButton("Agent Allow")
      }
    }
  }

  private func approvalRow(_ label: String, _ value: String, isPrimary: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(label)
        .font(Look.ours(11, .semibold))
        .foregroundStyle(Look.quiet)
        .frame(width: 72, alignment: .leading)
      Text(value)
        .font(Look.ours(isPrimary ? 13.5 : 12.5, isPrimary ? .semibold : .medium))
        .foregroundStyle(Look.ink)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func approvalSpokenLabel(_ details: ApprovalDetails) -> String {
    var parts = ["Approval needed.", "Action: \(details.action)."]
    if let destination = details.destination { parts.append("Destination: \(destination).") }
    if let payload = details.payload { parts.append("Payload: \(payload).") }
    if !details.reason.isEmpty { parts.append(details.reason) }
    return parts.joined(separator: " ")
  }

  @ViewBuilder private func question(_ text: String) -> some View {
    if let consentID = loop.pendingVisualConsentID {
      VStack(alignment: .leading, spacing: 10) {
        long(text, Look.ours(14, .medium), limit: 120)
        HStack(spacing: 8) {
          Text("Typed replies cannot approve image upload")
            .font(Look.ours(11))
            .foregroundStyle(Look.quiet)
            .lineLimit(1)
          Spacer(minLength: 6)
          if let onReviewVisualConsent {
            Button("Review preview…", action: onReviewVisualConsent)
              .buttonStyle(WordButton())
          }
          Button("Continue AX only") {
            _ = loop.resolveVisualConsent(id: consentID, approved: false)
          }
          .buttonStyle(WordButton(isMain: true))
          .accessibilityHint("Declines sending the captured image and continues with Accessibility only.")
        }
      }
    } else {
      VStack(alignment: .leading, spacing: 10) {
        long(text, Look.ours(14, .medium), limit: 120)
        HStack(spacing: 8) {
          TextField(
            "Your answer", text: $reply,
            prompt: Text(isListening() ? "Say or type your answer" : "Type your answer")
              .foregroundStyle(Look.quiet))
            .textFieldStyle(.plain)
            .font(Look.yours(14, .regular))
            .foregroundStyle(Look.ink)
            .focused($isReplying)
            .onSubmit(answer)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(Look.fill, in: Capsule())
            .overlay { Capsule().strokeBorder(isReplying ? Look.falls : Look.line, lineWidth: isReplying ? 1.5 : 0.85) }
            .onAppear { isReplying = true }
            .accessibilityLabel("Answer to question")
          Button("Answer", action: answer)
            .buttonStyle(WordButton(isMain: true))
            .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .testButton("Agent Reply")
        }
      }
    }
  }

  private func answer() {
    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, case .asking = loop.state, loop.pendingVisualConsentID == nil else { return }
    reply = ""
    loop.answer(text)
  }

  private func copyButton(_ text: String) -> some View {
    Button(copied ? "Copied" : "Copy") {
      guard case .finished = loop.state else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copied = true
    }
    .buttonStyle(WordButton())
    .accessibilityLabel(copied ? "Answer copied" : "Copy answer")
  }

  private func long(_ text: String, _ font: Font, limit: CGFloat) -> some View {
    ScrollView {
      Text(text)
        .font(font)
        .foregroundStyle(Look.ink)
        .lineSpacing(2)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
    }
    .frame(height: min(max(textHeight, 1), limit))
    .scrollBounceBehavior(.basedOnSize)
  }
}
