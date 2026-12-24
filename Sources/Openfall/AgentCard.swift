import AppKit
import OpenfallCore
import SwiftUI

/// A calm, minimal card for one `AgentLoop` run: status, recent steps, and
/// whatever the loop needs from the person right now.
struct AgentCard: View {
  let loop: AgentLoop
  var isListening: () -> Bool = { false }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var confirmHeight: CGFloat = 18
  @State private var answerHeight: CGFloat = 18
  @State private var reply = ""
  @State private var copied = false
  @State private var copyToken = 0
  @FocusState private var replyFocused: Bool

  var body: some View {
    Group {
      if case .idle = loop.state {
        EmptyView()
      } else {
        card
      }
    }
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: loop.state)
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: loop.log)
    .onChange(of: loop.state) { _, state in
      reply = ""
      copied = false
      copyToken += 1
      if case .asking = state {
        replyFocused = true
      } else {
        replyFocused = false
      }
    }
  }

  // MARK: - Card

  private var card: some View {
    VStack(alignment: .leading, spacing: 10) {
      header
      if !loop.log.isEmpty {
        steps
      }
      detail
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(CardPalette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(CardPalette.border, lineWidth: 1)
    }
    .tint(CardPalette.accent)
    .environment(\.colorScheme, .dark)
  }

  // MARK: - Header

  private var header: some View {
    HStack(spacing: 8) {
      statusIcon
      Text(statusTitle)
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(CardPalette.textPrimary)
        .lineLimit(1)
      Spacer(minLength: 8)
      headerAction
    }
    .frame(minHeight: 24)
  }

  private var statusTitle: String {
    switch loop.state {
    case .idle: return ""
    case .thinking: return "Thinking"
    case .acting: return "Working"
    case .confirming: return "Needs your OK"
    case .asking: return "Has a question"
    case .finished: return "Done"
    case .stopped: return "Stopped"
    }
  }

  @ViewBuilder private var statusIcon: some View {
    Group {
      switch loop.state {
      case .thinking, .acting:
        ProgressView()
          .controlSize(.small)
          .tint(CardPalette.lavender)
      case .confirming:
        Image(systemName: "hand.raised.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(CardPalette.lavender)
      case .asking:
        Image(systemName: "questionmark.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(CardPalette.lavender)
      case .finished:
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(CardPalette.success)
      case .stopped:
        Image(systemName: "stop.circle.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(CardPalette.textSecondary)
      case .idle:
        EmptyView()
      }
    }
    .frame(width: 16, height: 16)
    .accessibilityHidden(true)
  }

  @ViewBuilder private var headerAction: some View {
    switch loop.state {
    case .thinking, .acting, .confirming, .asking:
      Button {
        loop.stop()
      } label: {
        Label {
          Text("Stop").font(.system(size: 11.5, weight: .semibold))
        } icon: {
          Image(systemName: "stop.fill").font(.system(size: 8.5, weight: .bold))
        }
        .accessibilityLabel("Stop agent")
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .buttonBorderShape(.roundedRectangle(radius: 7))
      .keyboardShortcut(.cancelAction)
      .help("Stop the agent")
      .testButton("Agent Stop")
    case .finished, .stopped:
      clearButton
    case .idle:
      EmptyView()
    }
  }

  private var clearButton: some View {
    Button {
      loop.clear()
    } label: {
      Image(systemName: "xmark")
        .font(.system(size: 9, weight: .bold))
        .foregroundStyle(CardPalette.textSecondary)
        .frame(width: 22, height: 22)
        .background(
          CardPalette.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(CardPalette.border, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Clear agent")
    .help("Clear")
    .testButton("Agent Clear")
  }

  // MARK: - Steps

  private var steps: some View {
    let visible = Array(loop.log.suffix(CardMetrics.maxVisibleSteps))
    let earlier = loop.log.count - visible.count
    return VStack(alignment: .leading, spacing: 6) {
      if earlier > 0 {
        Text("+\(earlier) earlier steps")
          .font(.system(size: 10.5, weight: .medium))
          .foregroundStyle(CardPalette.textFaint)
          .padding(.leading, 23)
          .accessibilityLabel(Text("\(earlier) earlier steps"))
      }
      ForEach(visible) { entry in
        stepRow(entry)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func stepRow(_ entry: AgentLoop.Entry) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 7) {
        stepIcon(entry.outcome)
        Text(entry.text)
          .font(.system(size: 12))
          .foregroundStyle(stepTextColor(entry.outcome))
          .lineLimit(1)
          .truncationMode(.tail)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .help(entry.text)
      if case .failed(let reason) = entry.outcome {
        Text(reason)
          .font(.system(size: 11))
          .foregroundStyle(CardPalette.textSecondary)
          .lineLimit(2)
          .truncationMode(.tail)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.leading, 23)
          .help(reason)
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(stepAccessibilityLabel(entry)))
  }

  @ViewBuilder private func stepIcon(_ outcome: AgentLoop.Entry.Outcome) -> some View {
    Group {
      switch outcome {
      case .running:
        ProgressView()
          .controlSize(.small)
          .tint(CardPalette.lavender)
      case .done:
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(CardPalette.success)
      case .failed:
        Image(systemName: "exclamationmark.triangle.fill")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(CardPalette.failure)
      case .declined:
        Image(systemName: "slash.circle.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(CardPalette.textSecondary)
      }
    }
    .frame(width: 16, height: 16)
  }

  private func stepTextColor(_ outcome: AgentLoop.Entry.Outcome) -> Color {
    switch outcome {
    case .running, .failed: return CardPalette.textPrimary
    case .done: return Color.white.opacity(0.84)
    case .declined: return CardPalette.textSecondary
    }
  }

  private func stepAccessibilityLabel(_ entry: AgentLoop.Entry) -> String {
    switch entry.outcome {
    case .running: return "Running: \(entry.text)"
    case .done: return "Done: \(entry.text)"
    case .failed(let reason): return "Failed: \(entry.text). \(reason)"
    case .declined: return "Declined: \(entry.text)"
    }
  }

  // MARK: - State detail

  @ViewBuilder private var detail: some View {
    switch loop.state {
    case .confirming(let step, let reason):
      confirmation(step: step, reason: reason)
    case .asking(let question):
      questionSection(question)
    case .finished(let answer):
      finishedSection(answer)
    case .stopped(let reason):
      stoppedSection(reason)
    case .idle, .thinking, .acting:
      EmptyView()
    }
  }

  private func confirmation(step: String, reason: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 6) {
        ScrollView(.vertical) {
          Text(step)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(CardPalette.textPrimary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
              proxy.size.height
            } action: { height in
              if abs(height - confirmHeight) > 0.5 { confirmHeight = height }
            }
        }
        .frame(height: min(max(confirmHeight, 1), CardMetrics.confirmMaxHeight))
        .scrollBounceBehavior(.basedOnSize)

        Text(reason)
          .font(.system(size: 11))
          .foregroundStyle(CardPalette.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(CardPalette.inset, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(CardPalette.insetBorder, lineWidth: 0.75)
      }

      HStack(spacing: 8) {
        Button {
          loop.respond(false)
        } label: {
          Text("Don't allow")
            .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .accessibilityLabel("Don't allow")
        .help("Decline this step")
        .testButton("Agent Decline")

        Button {
          loop.respond(true)
        } label: {
          Label {
            Text("Allow").font(.system(size: 12, weight: .semibold))
          } icon: {
            Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold))
          }
          .accessibilityLabel("Allow")
        }
        .buttonStyle(.borderedProminent)
        .tint(CardPalette.accent)
        .controlSize(.regular)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .help("Approve this step")
        .testButton("Agent Allow")
      }
      .frame(maxWidth: .infinity, alignment: .trailing)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func questionSection(_ question: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(question)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(CardPalette.textPrimary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)

      if isListening() {
        Label("Listening. Say your answer, or type it", systemImage: "waveform")
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(CardPalette.lavender)
      }

      HStack(spacing: 8) {
        TextField(
          "Your answer",
          text: $reply,
          prompt: Text("Your answer").foregroundStyle(Color.white.opacity(0.32))
        )
        .textFieldStyle(.plain)
        .font(.system(size: 12.5))
        .foregroundStyle(CardPalette.textPrimary)
        .focused($replyFocused)
        .onSubmit { submitReply() }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(CardPalette.inset, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(
              replyFocused ? CardPalette.accent.opacity(0.72) : CardPalette.border, lineWidth: 1)
        }
        .accessibilityLabel("Your answer")
        .onAppear { replyFocused = true }

        Button {
          submitReply()
        } label: {
          Label {
            Text("Reply").font(.system(size: 12, weight: .semibold))
          } icon: {
            Image(systemName: "arrow.up").font(.system(size: 10, weight: .bold))
          }
          .accessibilityLabel("Reply")
        }
        .buttonStyle(.borderedProminent)
        .tint(CardPalette.accent)
        .controlSize(.regular)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .help("Send answer")
        .testButton("Agent Reply")
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func submitReply() {
    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, case .asking = loop.state else { return }
    reply = ""
    loop.answer(text)
  }

  private func finishedSection(_ answer: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
      ScrollView(.vertical) {
        Text(answer)
          .font(.system(size: 12.5))
          .foregroundStyle(CardPalette.textPrimary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
          } action: { height in
            if abs(height - answerHeight) > 0.5 { answerHeight = height }
          }
      }
      .frame(height: min(max(answerHeight, 1), CardMetrics.answerMaxHeight))
      .scrollBounceBehavior(.basedOnSize)

      copyButton(answer)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func copyButton(_ answer: String) -> some View {
    Button {
      copy(answer)
    } label: {
      Image(systemName: copied ? "checkmark" : "doc.on.doc")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(copied ? CardPalette.success : CardPalette.textSecondary)
        .frame(width: 24, height: 24)
        .background(
          CardPalette.controlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(CardPalette.border, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel(copied ? "Answer copied" : "Copy answer")
    .help(copied ? "Copied" : "Copy answer")
  }

  private func copy(_ answer: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(answer, forType: .string)
    copyToken += 1
    let token = copyToken
    copied = true
    Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.5))
      guard token == copyToken else { return }
      copied = false
    }
  }

  private func stoppedSection(_ reason: String) -> some View {
    Text(reason)
      .font(.system(size: 12))
      .foregroundStyle(CardPalette.textSecondary)
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

// MARK: - Metrics & palette

private enum CardMetrics {
  static let confirmMaxHeight: CGFloat = 96
  static let answerMaxHeight: CGFloat = 260
  static let maxVisibleSteps = 6
}

private enum CardPalette {
  static let surface = Color(red: 25.0 / 255.0, green: 26.0 / 255.0, blue: 31.0 / 255.0)
  static let inset = Color.black.opacity(0.22)
  static let border = Color.white.opacity(0.085)
  static let insetBorder = Color.white.opacity(0.07)
  static let controlFill = Color.white.opacity(0.055)
  static let accent = Color(red: 0.37, green: 0.42, blue: 0.82)
  static let lavender = Color(red: 0.72, green: 0.75, blue: 1.0)
  static let textPrimary = Color.white.opacity(0.95)
  static let textSecondary = Color.white.opacity(0.56)
  static let textFaint = Color.white.opacity(0.40)
  static let success = Color(red: 0.39, green: 0.80, blue: 0.58)
  static let failure = Color(red: 0.92, green: 0.50, blue: 0.47)
}
