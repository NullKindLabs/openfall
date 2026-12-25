import OpenfallCore
import SwiftUI

/// What you asked for and what came of it, under the line where you ask for more.
struct HomeWindow: View {
  @Bindable var model: AppModel
  @Environment(\.openSettings) private var openSettings
  @FocusState private var isTyping: Bool

  private var bar: QuickBar { model.bar }
  private var task: AgentLoop { model.agent.loop }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      request
        .padding(.horizontal, 32)
        .padding(.top, 48)
        .padding(.bottom, 22)
      Rectangle().fill(Look.line).frame(height: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if !model.missing.isEmpty { setup }
          if model.activity.isEmpty { examples } else { history }
        }
        .padding(.horizontal, 32)
        .padding(.vertical, 22)
        .frame(maxWidth: 760, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .ignoresSafeArea()
    .frame(minWidth: 480, minHeight: 420)
    .background(Look.ground.ignoresSafeArea())
    .containerBackground(Look.ground, for: .window)
    .tint(Look.falls)
    .overlay(alignment: .topTrailing) {
      Button { openSettings() } label: { Image(systemName: "gearshape") }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Settings")
        .help("Settings (⌘,)")
        .padding(12)
        .ignoresSafeArea()
    }
    .onAppear { bar.isHomeShown = true }
    .onDisappear {
      bar.isHomeShown = false
      bar.leaveWindow()
    }
    .onChange(of: bar.isDocked) { if bar.isDocked { isTyping = true } }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
      guard note.object as? NSWindow === AppDelegate.window, bar.isDocked else { return }
      bar.leaveWindow()
    }
  }

  // MARK: Asking

  private var request: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 14) {
        TextField(
          "", text: Binding(
            get: { bar.isOpen ? bar.text : "" },
            set: { value in
              if !bar.isOpen {
                guard !value.isEmpty else { return }
                bar.open(docked: true, listens: false)
              }
              bar.typed(value)
            }), prompt: Text("What should I do?").foregroundStyle(Look.quiet)
        )
        .textFieldStyle(.plain)
        .font(Look.yours(28))
        .foregroundStyle(Look.ink)
        .focused($isTyping)
        .onSubmit { bar.submit() }
        .onExitCommand { bar.escape() }
        .accessibilityLabel("Request")
        MicButton(bar: bar, size: 42) {
          if !bar.isOpen {
            bar.open(docked: true)
          } else if bar.isListening { bar.silence() } else { bar.listen() }
        }
      }
      Text(hint).font(Look.ours(12.5)).foregroundStyle(Look.quiet).lineLimit(2).help(hint)
    }
  }

  private var hint: String {
    if bar.isOpen, bar.isListening || !bar.message.hasPrefix("Done") { return bar.hint }
    return bar.usesHotKey
      ? "Press Return to run it. ⌥Space opens this over any app." : "Press Return to run it."
  }

  // MARK: Setting up

  private var setup: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Still to set up").font(Look.ours(13, .semibold)).foregroundStyle(Look.ink).padding(.bottom, 4)
      ForEach(model.missing) { item in
        HStack(spacing: 14) {
          VStack(alignment: .leading, spacing: 2) {
            Text(item.title).font(Look.ours(13.5, .medium)).foregroundStyle(Look.ink)
            Text(item.detail).font(Look.ours(12.5)).foregroundStyle(Look.quiet)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 12)
          Button(item.button) {
            switch item {
            case .key:
              model.settingsPage = .ai
              openSettings()
            case .control: model.allowControl()
            case .microphone: model.allowMicrophone()
            case .hex: NSWorkspace.shared.open(URL(string: "https://github.com/anomalyco/hex")!)
            }
          }
          .buttonStyle(WordButton(isMain: item == model.missing.first))
        }
        .padding(.vertical, 10)
      }
    }
    .padding(.bottom, 26)
  }

  private var examples: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Try one of these").font(Look.ours(13, .semibold)).foregroundStyle(Look.ink).padding(.bottom, 6)
      ForEach(
        ["Open Notes", "Search for the weather in Paris", "Find a quiet café near me and tell me when it opens"],
        id: \.self
      ) { example in
        Button {
          if !bar.isOpen { bar.open(docked: true, listens: false) }
          bar.typed(example)
          isTyping = true
        } label: {
          Text(example).font(Look.yours(17)).foregroundStyle(Look.falls).padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
  }

  // MARK: What happened

  private var history: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("This session").font(Look.ours(13, .semibold)).foregroundStyle(Look.ink)
        Spacer()
        Button("Clear") { model.clearActivity() }.buttonStyle(.plain)
          .font(Look.ours(12.5)).foregroundStyle(Look.quiet)
          .help("Requests are kept only until Openfall quits")
      }
      .padding(.bottom, 6)
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.activity) { item in
          if item.id != model.activity.first?.id { Rectangle().fill(Look.line).frame(height: 1) }
          if item.outcome == .running {
            AgentCard(loop: task, isCard: false, isListening: { bar.isAnswering }).padding(.vertical, 14)
          } else {
            HistoryRow(item: item, canRun: !task.state.isActive) { model.runAgain(item.request) }
          }
        }
      }
    }
  }
}

private struct HistoryRow: View {
  let item: AppModel.Activity
  let canRun: Bool
  let runAgain: () -> Void
  @State private var isOpen = false
  @State private var isUnderPointer = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        Text(item.request).font(Look.yours(17)).foregroundStyle(Look.ink).lineLimit(isOpen ? nil : 2)
        if !item.result.isEmpty {
          Text(item.result).font(Look.ours(13)).foregroundStyle(Look.quiet).lineSpacing(2)
            .lineLimit(isOpen ? nil : 2)
        }
      }
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      // The time gives way to the button in the same place.
      ZStack(alignment: .trailing) {
        Text(item.date, style: .time).font(Look.ours(12).monospacedDigit()).foregroundStyle(Look.quiet)
          .opacity(isUnderPointer ? 0 : 1)
        Button("Run again", action: runAgain).buttonStyle(WordButton()).disabled(!canRun)
          .opacity(isUnderPointer ? 1 : 0)
      }
    }
    .padding(.vertical, 13)
    .contentShape(Rectangle())
    .onHover { isUnderPointer = $0 }
    .onTapGesture { isOpen.toggle() }
    .contextMenu {
      Button("Run again", action: runAgain).disabled(!canRun)
      Button("Copy result") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.result, forType: .string)
      }.disabled(item.result.isEmpty)
    }
    .accessibilityElement(children: .combine)
    .accessibilityAction(named: "Run again") { if canRun { runAgain() } }
  }
}
