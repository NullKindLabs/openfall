import OpenfallCore
import SwiftUI

enum Skin {
  static let sidebar = Color(red: 0.027, green: 0.029, blue: 0.036)
  static let page = Color(red: 0.063, green: 0.066, blue: 0.078)
  static let card = Color(red: 0.088, green: 0.092, blue: 0.108)
  static let line = Color.white.opacity(0.075)
  static let accent = Color(red: 0.42, green: 0.47, blue: 0.95)
  static let light = Color(red: 0.74, green: 0.78, blue: 1)
  static let text = Color.white.opacity(0.94)
  static let quiet = Color.white.opacity(0.58)
  static let good = Color(red: 0.42, green: 0.83, blue: 0.62)
  static let warn = Color(red: 0.98, green: 0.72, blue: 0.4)
}

enum Page: String, CaseIterable, Identifiable {
  case home = "Home"
  case activity = "Activity"
  case general = "General"
  case voice = "Voice"
  case provider = "Provider"
  case permissions = "Permissions"
  var id: Self { self }
  var icon: String {
    switch self {
    case .home: "circle.hexagongrid"
    case .activity: "clock.arrow.circlepath"
    case .general: "slider.horizontal.3"
    case .voice: "waveform"
    case .provider: "cpu"
    case .permissions: "hand.raised"
    }
  }
}

struct HomeWindow: View {
  @Bindable var model: AppModel
  @State var page = Page.home
  @State private var search = ""
  @FocusState private var isSearching: Bool

  private var isFiltering: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

  var body: some View {
    HStack(spacing: 0) {
      sidebar
      Group {
        if isFiltering {
          SettingsPage(title: "Results", groups: SettingsRows(model: model).matching(search))
        } else {
          switch page {
          case .home: HomePage(model: model) { page = $0 }
          case .activity: ActivityPage(model: model)
          case .general, .voice, .provider, .permissions:
            SettingsPage(title: page.rawValue, groups: SettingsRows(model: model).groups(page))
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Skin.page)
      .clipShape(UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, style: .continuous))
      .overlay(alignment: .leading) {
        UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 12, style: .continuous)
          .strokeBorder(Skin.line)
      }
    }
    .ignoresSafeArea()
    .frame(minWidth: 820, minHeight: 580)
    .background(Skin.sidebar.ignoresSafeArea())
    .containerBackground(Skin.sidebar, for: .window)
    .preferredColorScheme(.dark)
    .tint(Skin.accent)
    .task {
      // The switches live in System Settings, which does not tell anyone when they change.
      while !Task.isCancelled {
        model.checkPermissions()
        try? await Task.sleep(for: .seconds(2))
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
      guard note.object as? NSWindow === AppDelegate.window, model.bar.isDocked else { return }
      model.bar.leaveWindow()
    }
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(Skin.quiet).accessibilityHidden(true)
        TextField("Search settings", text: $search)
          .textFieldStyle(.plain)
          .focused($isSearching)
          .onExitCommand {
            search = ""
            isSearching = false
          }
        Text("⌘K").font(.system(size: 11, weight: .medium)).foregroundStyle(Skin.quiet)
      }
      .font(.system(size: 13))
      .padding(.horizontal, 10)
      .frame(height: 32)
      .background(Skin.card, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Skin.line) }
      .background {
        Button("") { isSearching = true }.keyboardShortcut("k").opacity(0).accessibilityHidden(true)
      }
      .padding(.bottom, 7)

      ForEach(Page.allCases) { item in
        let isCurrent = page == item && !isFiltering
        Button {
          search = ""
          isSearching = false
          page = item
        } label: {
          HStack(spacing: 10) {
            Image(systemName: item.icon)
              .font(.system(size: 13.5))
              .foregroundStyle(isCurrent ? Skin.light : Skin.quiet)
              .frame(width: 18)
            Text(item.rawValue)
              .font(.system(size: 13.5, weight: .medium))
              .foregroundStyle(isCurrent ? Skin.text : .white.opacity(0.72))
            Spacer(minLength: 0)
            if needsCare(item) { Circle().fill(Skin.warn).frame(width: 6, height: 6) }
          }
          .padding(.horizontal, 10)
          .frame(height: 33)
          .background(
            isCurrent ? Color.white.opacity(0.1) : .clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(needsCare(item) ? "\(item.rawValue), needs setup" : item.rawValue)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
      }
      Spacer()
      Text("Openfall \(Self.version)")
        .font(.system(size: 11.5)).foregroundStyle(.white.opacity(0.4))
        .padding(.horizontal, 10)
    }
    .padding(.horizontal, 10)
    .padding(.top, 46)
    .padding(.bottom, 14)
    .frame(width: 204)
  }

  static var version: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
  }

  private func needsCare(_ page: Page) -> Bool {
    switch page {
    case .provider: model.key.isEmpty
    case .permissions: !model.canControl
    case .voice: !AppModel.hasTranscriber
    default: false
    }
  }
}

// MARK: - Home

private struct HomePage: View {
  let model: AppModel
  let go: (Page) -> Void

  @FocusState private var isTyping: Bool
  private var bar: QuickBar { model.bar }
  private var state: AgentLoop.State { model.agent.loop.state }

  private var mode: FallField.Mode {
    switch state {
    case .confirming, .asking: .attention
    case .thinking, .acting: .working
    default: bar.isOpen && bar.isListening ? .listening : .idle
    }
  }

  private var headline: String {
    if bar.isOpen, !bar.text.isEmpty { return bar.text }
    switch state {
    case .thinking, .acting: return "Working on it"
    case .confirming: return "Needs your OK"
    case .asking: return "One question"
    default:
      if bar.isOpen, bar.isListening { return "I’m listening" }
      if case .finished = state { return "What next?" }
      return "What should I do?"
    }
  }

  private var hint: String {
    if bar.isOpen, bar.isListening || !bar.message.hasPrefix("Done") { return bar.hint }
    return "Click the microphone, or press ⌥Space anywhere"
  }

  /// What still keeps Openfall from working, the most important first.
  private var missing: (text: String, button: String, page: Page)? {
    if model.key.isEmpty { return ("Add your OpenCode key to run tasks", "Add key", .provider) }
    if !model.canControl {
      return ("Let Openfall read and use your apps", "Allow", .permissions)
    }
    if !AppModel.hasTranscriber { return ("Voice needs the Hex app", "Details", .voice) }
    return nil
  }

  var body: some View {
    ZStack {
      FallField(mode: mode, level: { [mic = bar.mic] in mic.level })
        .padding(.bottom, 150)
      VStack(spacing: 0) {
        if let missing {
          HStack(spacing: 12) {
            Circle().fill(Skin.warn).frame(width: 7, height: 7)
            Text(missing.text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Skin.text)
            Button(missing.button) { go(missing.page) }.buttonStyle(QuietButton())
          }
          .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
          .background(Skin.card, in: Capsule())
          .overlay { Capsule().strokeBorder(Skin.line) }
          .padding(.top, 18)
        }
        Spacer(minLength: 0)
        if state != .idle {
          ScrollView {
            AgentCard(loop: model.agent.loop, isListening: { bar.isAnswering })
          }
          .scrollBounceBehavior(.basedOnSize)
          .defaultScrollAnchor(.bottom)
          .frame(maxWidth: 470, maxHeight: 230)
          .fixedSize(horizontal: false, vertical: true)
          .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
          .padding(.bottom, 16)
        }
        Text(headline)
          .font(.system(size: 25, weight: .semibold))
          .tracking(-0.4)
          .foregroundStyle(Skin.text)
          .multilineTextAlignment(.center)
          .lineLimit(2)
          .contentTransition(.opacity)
        Text(hint)
          .font(.system(size: 12.5))
          .foregroundStyle(Skin.quiet)
          .multilineTextAlignment(.center)
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: 480)
          .help(hint)
          .padding(.top, 6)
          .padding(.bottom, 18)
        microphone
        field.padding(.top, 18)
      }
      .padding(.horizontal, 28)
      .padding(.bottom, 24)
      .animation(.easeOut(duration: 0.2), value: headline)
    }
    .onAppear { bar.isHomeShown = true }
    .onDisappear {
      bar.isHomeShown = false
      bar.leaveWindow()
    }
    .onChange(of: bar.isDocked) { if bar.isDocked { isTyping = true } }
  }

  private var microphone: some View {
    let isOn = bar.isOpen && bar.isListening
    return Button {
      if !bar.isOpen { bar.open(docked: true) } else if isOn { bar.silence() } else { bar.listen() }
    } label: {
      Image(systemName: isOn ? "waveform" : "mic.fill")
        .font(.system(size: 23, weight: .medium))
        .contentTransition(.symbolEffect(.replace))
        .foregroundStyle(isOn ? .white : Color(red: 0.07, green: 0.075, blue: 0.1))
        .frame(width: 66, height: 66)
        .background(Circle().fill(isOn ? Skin.accent : .white.opacity(0.95)))
        .background { if isOn { Pulse(mic: bar.mic) } }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isOn ? "Stop listening" : "Listen")
    .help(isOn ? "Stop listening" : "Listen")
  }

  private var field: some View {
    HStack(spacing: 10) {
      TextField(
        "", text: Binding(
          get: { bar.isOpen ? bar.text : "" },
          set: { value in
            if !bar.isOpen {
              guard !value.isEmpty else { return }
              bar.open(docked: true, listens: false)
            }
            bar.typed(value)
          }), prompt: Text("or type a request").foregroundStyle(.white.opacity(0.36))
      )
      .textFieldStyle(.plain)
      .font(.system(size: 13.5))
      .foregroundStyle(Skin.text)
      .focused($isTyping)
      .onSubmit { bar.submit() }
      .onExitCommand { bar.escape() }
      .accessibilityLabel("Request")
      Button { bar.submit() } label: {
        Image(systemName: "arrow.up")
          .font(.system(size: 11, weight: .bold))
          .foregroundStyle(.white)
          .frame(width: 24, height: 24)
          .background(Circle().fill(Skin.accent))
      }
      .buttonStyle(.plain)
      .opacity(bar.isOpen && !bar.text.isEmpty ? 1 : 0)
      .disabled(!bar.isOpen || bar.text.isEmpty)
      .accessibilityHidden(!bar.isOpen || bar.text.isEmpty)
      .accessibilityLabel("Run")
    }
    .padding(.leading, 16)
    .padding(.trailing, 7)
    .frame(width: 400, height: 38)
    .background(Skin.card.opacity(0.92), in: Capsule())
    .overlay { Capsule().strokeBorder(Skin.line) }
  }
}

/// The ring around the microphone that follows the voice.
private struct Pulse: View {
  let mic: MicListener
  var body: some View {
    Circle().fill(Skin.accent.opacity(0.32))
      .scaleEffect(1.08 + CGFloat(min(1, mic.level)) * 0.6)
      .animation(.easeOut(duration: 0.12), value: mic.level)
  }
}

// MARK: - Activity

private struct ActivityPage: View {
  let model: AppModel
  @State private var open: UUID?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageTitle(text: "Activity") {
        if !model.activity.isEmpty {
          Button("Clear") { model.clearActivity() }.buttonStyle(QuietButton())
        }
      }
      if model.activity.isEmpty {
        VStack(spacing: 6) {
          Text("Nothing yet").font(.system(size: 15, weight: .semibold)).foregroundStyle(Skin.text)
          Text("Requests of this session show up here. They are gone when Openfall quits.")
            .font(.system(size: 12.5)).foregroundStyle(Skin.quiet)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(model.activity) { item in
              if item.id != model.activity.first?.id { Rectangle().fill(Skin.line).frame(height: 1) }
              row(item)
            }
          }
          .background(Skin.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .overlay { RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Skin.line) }
          .padding(22)
        }
      }
    }
  }

  private func row(_ item: AppModel.Activity) -> some View {
    Button { open = open == item.id ? nil : item.id } label: {
      HStack(alignment: .top, spacing: 13) {
        Group {
          switch item.outcome {
          case .running: ProgressView().controlSize(.small)
          case .done: Image(systemName: "checkmark").foregroundStyle(Skin.good)
          case .stopped: Image(systemName: "stop.fill").foregroundStyle(Skin.quiet)
          }
        }
        .font(.system(size: 11, weight: .bold))
        .frame(width: 18, height: 18)
        VStack(alignment: .leading, spacing: 4) {
          Text(item.request).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Skin.text)
          if !item.result.isEmpty {
            Text(item.result)
              .font(.system(size: 12.5)).foregroundStyle(Skin.quiet)
              .lineLimit(open == item.id ? nil : 2)
              .textSelection(.enabled)
          }
        }
        .multilineTextAlignment(.leading)
        Spacer(minLength: 12)
        Text(item.date, style: .time)
          .font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
      }
      .padding(14)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

// MARK: - Parts

struct PageTitle<Trailing: View>: View {
  let text: String
  @ViewBuilder var trailing: Trailing
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(text).font(.system(size: 20, weight: .semibold)).tracking(-0.3).foregroundStyle(Skin.text)
        Spacer()
        trailing
      }
      .padding(.horizontal, 24)
      .frame(height: 60)
      Rectangle().fill(Skin.line).frame(height: 1)
    }
  }
}

struct QuietButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 12.5, weight: .medium))
      .foregroundStyle(Skin.text)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 11)
      .frame(height: 27)
      .background(
        .white.opacity(configuration.isPressed ? 0.17 : 0.09),
        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
  }
}
