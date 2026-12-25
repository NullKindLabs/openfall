import AppKit
import OpenfallCore
import SwiftUI

/// One task: what you asked for, how it goes, and whatever it needs from you right now. The bar and
/// the window show it as part of themselves; `isCard` gives it a surface of its own.
struct AgentCard: View {
  let loop: AgentLoop
  var isCard = true
  var isListening: () -> Bool = { false }

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var textHeight: CGFloat = 18
  @State private var reply = ""
  @State private var copied = false
  @State private var showsSteps = false
  @FocusState private var isReplying: Bool

  var body: some View {
    if loop.state != .idle {
      VStack(alignment: .leading, spacing: 12) {
        header
        if showsSteps, !loop.log.isEmpty { steps }
        detail
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(isCard ? 16 : 0)
      .background {
        if isCard { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Look.ground) }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: loop.state)
      .onChange(of: loop.goal) { showsSteps = false }
      .onChange(of: loop.state) { _, state in
        reply = ""
        copied = false
        if case .asking = state { isReplying = true } else { isReplying = false }
      }
    }
  }

  // MARK: What was asked, and how it goes

  private var header: some View {
    HStack(alignment: .top, spacing: 12) {
      VStack(alignment: .leading, spacing: 5) {
        Text(loop.goal)
          .font(Look.yours(16))
          .foregroundStyle(Look.ink)
          .lineLimit(2)
          .help(loop.goal)
        HStack(spacing: 7) {
          sign
          Text(status)
            .font(Look.ours(12))
            .foregroundStyle(statusColor)
            .lineLimit(1)
            .truncationMode(.middle)
            .contentTransition(.opacity)
          if !loop.log.isEmpty {
            Button(showsSteps ? "Hide steps" : loop.log.count == 1 ? "1 step" : "\(loop.log.count) steps") {
              showsSteps.toggle()
            }
            .buttonStyle(.plain)
            .font(Look.ours(12).monospacedDigit())
            .foregroundStyle(Look.quiet)
            .underline()
            .fixedSize()
          }
        }
        .accessibilityElement(children: .combine)
      }
      Spacer(minLength: 0)
      if loop.state.isActive {
        Button("Stop") { loop.stop() }
          .buttonStyle(WordButton())
          .accessibilityLabel("Stop task")
          .help("Stop (Esc)")
          .testButton("Agent Stop")
      } else {
        if case .finished(let answer) = loop.state { copy(answer) }
        // In the bar and the window the next request takes its place, so one less cross there.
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

  private var status: String {
    switch loop.state {
    case .idle: ""
    case .thinking: "Thinking"
    case .acting: loop.log.last?.text ?? "Working"
    case .confirming: "Needs your OK"
    case .asking: "Has a question"
    case .finished: "Done"
    case .stopped: "Stopped"
    }
  }
  private var statusColor: Color {
    switch loop.state {
    case .confirming, .asking: Look.amber
    case .finished: Look.moss
    default: Look.quiet
    }
  }

  @ViewBuilder private var sign: some View {
    switch loop.state {
    case .thinking, .acting: ProgressView().controlSize(.mini).tint(Look.falls)
    case .confirming, .asking: Image(systemName: "hand.raised").font(Look.ours(11, .medium)).foregroundStyle(Look.amber)
    case .finished: Image(systemName: "checkmark").font(Look.ours(10.5, .semibold)).foregroundStyle(Look.moss)
    case .stopped, .idle: EmptyView()
    }
  }

  private var steps: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(loop.log) { entry in
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(entry.outcome))
              .font(Look.ours(9.5, .semibold))
              .foregroundStyle(Self.color(entry.outcome))
              .frame(width: 12)
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.text).foregroundStyle(Look.ink).lineLimit(2)
              if case .failed(let reason) = entry.outcome {
                Text(reason).foregroundStyle(Look.quiet).lineLimit(2)
              }
            }
          }
          .font(Look.ours(12))
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Self.spoken(entry))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .defaultScrollAnchor(.bottom)
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(CGFloat(loop.log.count) * 22 + 8, 140))
  }

  private static func symbol(_ outcome: AgentLoop.Entry.Outcome) -> String {
    switch outcome {
    case .running: "ellipsis"
    case .done: "checkmark"
    case .failed: "exclamationmark"
    case .declined: "minus"
    }
  }
  private static func color(_ outcome: AgentLoop.Entry.Outcome) -> Color {
    switch outcome {
    case .running: Look.falls
    case .done: Look.moss
    case .failed: Look.amber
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

  // MARK: What it needs, or found

  @ViewBuilder private var detail: some View {
    switch loop.state {
    case .confirming(let step, let reason): confirmation(step, reason)
    case .asking(let text): question(text)
    case .finished(let answer): long(answer, Look.ours(14), limit: 260)
    case .stopped(let reason):
      Text(reason).font(Look.ours(13)).foregroundStyle(Look.ink).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    case .idle, .thinking, .acting: EmptyView()
    }
  }

  private func confirmation(_ step: String, _ reason: String) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 4) {
        long(step, Look.ours(14, .medium), limit: 96)
        Text(reason).font(Look.ours(12)).foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Don’t allow") { loop.respond(false) }
          .buttonStyle(WordButton())
          .testButton("Agent Decline")
        Button("Allow") { loop.respond(true) }
          .buttonStyle(WordButton(isMain: true))
          .testButton("Agent Allow")
      }
    }
  }

  private func question(_ text: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      long(text, Look.ours(14, .medium), limit: 120)
      HStack(spacing: 8) {
        TextField(
          "Your answer", text: $reply,
          prompt: Text(isListening() ? "Say or type your answer" : "Type your answer").foregroundStyle(Look.quiet))
          .textFieldStyle(.plain)
          .font(Look.yours(14))
          .foregroundStyle(Look.ink)
          .focused($isReplying)
          .onSubmit(answer)
          .padding(.horizontal, 12)
          .frame(height: 30)
          .background(Look.fill, in: Capsule())
          .overlay { Capsule().strokeBorder(isReplying ? Look.falls : .clear, lineWidth: 1.5) }
          .onAppear { isReplying = true }
        Button("Answer", action: answer)
          .buttonStyle(WordButton(isMain: true))
          .disabled(reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .testButton("Agent Reply")
      }
    }
  }

  private func answer() {
    let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, case .asking = loop.state else { return }
    reply = ""
    loop.answer(text)
  }

  private func copy(_ text: String) -> some View {
    Button(copied ? "Copied" : "Copy") {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copied = true
    }
    .buttonStyle(WordButton())
    .accessibilityLabel(copied ? "Answer copied" : "Copy answer")
  }

  /// Text as high as it needs to be, which scrolls beyond `limit`.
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
