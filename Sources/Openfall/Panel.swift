import Combine
import OpenfallCore
import SwiftUI

private enum Palette {
  static let background = Color(red: 16.0 / 255.0, green: 17.0 / 255.0, blue: 19.0 / 255.0)
  static let surface = Color(red: 24.0 / 255.0, green: 25.0 / 255.0, blue: 30.0 / 255.0)
  static let composerTop = Color(red: 29.0 / 255.0, green: 30.0 / 255.0, blue: 36.0 / 255.0)
  static let composerBottom = Color(red: 21.0 / 255.0, green: 22.0 / 255.0, blue: 27.0 / 255.0)
  static let border = Color.white.opacity(0.085)
  static let accent = Color(red: 0.37, green: 0.42, blue: 0.82)
  static let lavender = Color(red: 0.72, green: 0.75, blue: 1.0)
  static let textPrimary = Color.white.opacity(0.95)
  static let textSecondary = Color.white.opacity(0.56)
}

struct Panel: View {
  /// Set when it is a second window next to the home window; nil in the self-tests.
  var model: AppModel?
  @State var goal = ""
  @State var target = "Safari"
  @State private var localProviders = ProviderController(isTestHost: true)
  @State private var key = ""
  @State private var provider = Provider.go
  @State private var reviewSelection: ModelSelection?
  @State private var activeCloudAccount: ProviderAccountRef?
  @State private var sessionID = UUID()

  private var activeProviders: ProviderController { model?.providers ?? localProviders }
  @State private var showSettings = false
  @State private var loaded = false
  @State private var connection = ""
  @State var workflows: [SavedWorkflow] = []
  @State var workflowName = ""
  @State var showWorkflows = false
  @State private var pendingDelete: SavedWorkflow?
  @State private var intake = CommandIntake()
  @State private var cloudTask: Task<Void, Never>?
  @State private var cloudRequestID: UUID?
  @State var voice: VoiceSession
  @State private var voiceToken: UUID?
  @State private var lastVoiceRequest = false
  @State private var speakNextAnswer = false

  @State var history = [String]()
  @State private var buttons = [(String, AXUIElement)]()
  @State private var pid: pid_t?
  @State var context: Context?
  @State var action: Action?
  @State var sequence: SequencePlan?
  @State private var aiSource: String?
  @State private var offerAIPlan = false
  @State var busy = false
  @State private var batchRunning = false
  @State private var stopRequested = false
  @State var status = "Try “open Calculator” or “new tab”."
  @State private var percentage: Percentage?
  @State private var tokens = 0
  @State var agent = AgentController()
  @State private var agentTokens = 0
  @State var bar: QuickBar
  @State var visited = BrowserHistory()
  @State private var paletteHeight: CGFloat = 200
  @FocusState private var goalFocused: Bool

  init(model: AppModel? = nil) {
    self.model = model
    let session = VoiceSession(speech: model?.speech)
    VoicePreferencesStore.shared.apply(to: session, speech: model?.speech)
    session.selectionProvider = { VoiceAccessibility.selectedText() }
    _voice = State(initialValue: session)
    _bar = State(initialValue: QuickBar(speech: model?.speech))
  }

  private static let builtInApps: Set<String> = [
    "Safari", "Finder", "Notes", "Calculator", "TextEdit",
  ]

  private var installedApps: [String] { Array(Desktop.apps.keys) }

  private var paletteMaxHeight: CGFloat {
    max(360, (NSScreen.main?.visibleFrame.height ?? 932) - 24)
  }

  private var showsReset: Bool {
    !agentActive && (!goal.isEmpty || action != nil || context != nil || sequence != nil)
  }

  private var agentActive: Bool { agent.loop.state.isActive }

  /// True when the request is more than one instant local command, so the agent takes it.
  private var needsAgent: Bool {
    #if DEBUG
      let legacy = ["--check-cancel", "--check-ai-sequence", "--live-planner"]
      if CommandLine.arguments.contains(where: legacy.contains) { return false }
    #endif
    let input = goal.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !input.isEmpty, Percentage(input) == nil else { return false }
    let spoken = CommandLanguage.normalize(input)
    if localAction(spoken, installedApps: installedApps) != nil { return false }
    let plan = try? SequencePlan.parse(spoken, target: target, installedApps: installedApps)
    return plan.flatMap { $0 } == nil
  }

  private func runAgent() {
    guard !busy, !agentActive else { return }
    cancelVoice()
    let request = goal
    let spokenRequest = lastVoiceRequest
    reset()
    guard let selection = activeProviders.selectionSnapshot() else {
      showSettings = true
      status = activeProviders.startBlockerMessage() ?? "Choose an AI provider and model in Settings."
      return
    }
    showSettings = false
    speakNextAnswer = spokenRequest
    status =
      agent.start(
        goal: request, target: target, selection: selection,
        credentialProvider: activeProviders.credentialProvider(for: selection), sites: visited.book)
      ?? "Reads the apps you name through \(selection.sourceLabel). Esc stops it at any time."
    if agentActive { model?.record(request, .running, "") }
  }

  private var showsPreview: Bool {
    !agentActive && action == nil && sequence == nil && context == nil
  }

  private var header: some View {
    HStack(spacing: 8) {
      WindwakeIcon(size: 22)
      Text("Windwake")
        .font(.system(size: 14.5, weight: .semibold))
        .foregroundStyle(Palette.textPrimary)
        .tracking(0.15)
      Spacer(minLength: 8)
      Button {
        showSettings = false
        showWorkflows.toggle()
      } label: {
        headerIcon("square.stack.3d.up", active: showWorkflows)
      }
      .buttonStyle(.plain)
      .disabled(busy)
      .opacity(busy ? 0.42 : 1)
      .accessibilityLabel("Saved workflows")
      .help("Saved workflows")
      .popover(isPresented: $showWorkflows) { workflowsPopover }
      Button {
        if voice.isSpeakingResponse {
          voice.interruptSpeech()
        } else {
          _ = voice.readSelection()
        }
      } label: {
        headerIcon("speaker.wave.2", active: voice.isSpeakingResponse)
      }
      .buttonStyle(.plain)
      .disabled(busy)
      .opacity(busy ? 0.42 : 1)
      .accessibilityLabel(voice.isSpeakingResponse ? "Stop speaking" : "Read selection aloud")
      .help("Read the selected text aloud locally, or stop speaking")
      // With the home window, settings are there.
      if model == nil { Button {
        showWorkflows = false
        showSettings.toggle()
      } label: {
        headerIcon("gearshape", active: showSettings)
      }
      .buttonStyle(.plain)
      .disabled(busy)
      .opacity(busy ? 0.42 : 1)
      .accessibilityLabel("Settings")
      .help("Provider, tokens, mic model and Accessibility")
      .popover(isPresented: $showSettings) { settingsPopover } }
    }
    .padding(.leading, 54)
  }

  private func headerIcon(_ name: String, active: Bool) -> some View {
    Image(systemName: name)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(active ? Palette.lavender : Color.white.opacity(0.66))
      .frame(width: 26, height: 26)
      .background(
        active ? Palette.accent.opacity(0.22) : Color.white.opacity(0.052),
        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(
            active ? Palette.accent.opacity(0.55) : Palette.border, lineWidth: 0.75)
      }
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 11) {
      TextField(
        "What should Windwake do?",
        text: Binding(
          get: { goal },
          set: {
            guard $0 != goal else { return }
            goal = $0
            reset()
          }),
        prompt: Text("What should Windwake do?")
          .foregroundStyle(Color.white.opacity(0.32)),
        axis: .vertical
      )
      .textFieldStyle(.plain)
      .font(.system(size: 21, weight: .regular))
      .foregroundStyle(Palette.textPrimary)
      .lineLimit(1...4)
      .focused($goalFocused)
      .disabled(busy)
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 8) {
        targetSelector
        if showsReset { resetButton }
        Spacer(minLength: 8)
        VoiceBar(
          voice: voice,
          busy: busy,
          onRecord: { startVoice() },
          onFinish: { finishVoice() },
          onCancel: { cancelVoice() },
          onInterruptSpeech: { voice.interruptSpeech() })
        dictateButton
        if showsPreview { previewButton }
      }
    }
    .padding(.horizontal, 18)
    .padding(.top, 17)
    .padding(.bottom, 13)
    .background(
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .fill(
          LinearGradient(
            colors: [Palette.composerTop, Palette.composerBottom],
            startPoint: .top,
            endPoint: .bottom
          )
        )
    )
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(goalFocused ? Palette.accent.opacity(0.72) : Palette.border, lineWidth: 1)
    }
    .shadow(color: Color.black.opacity(0.28), radius: 12, x: 0, y: 5)
  }

  private var targetSelector: some View {
    Menu {
      ForEach(Desktop.apps.keys.sorted(), id: \.self) { name in
        Button {
          guard name != target else { return }
          target = name
          reset()
        } label: {
          if name == target {
            Label(name, systemImage: "checkmark")
          } else {
            Text(name)
          }
        }
      }
    } label: {
      HStack(spacing: 5) {
        Text(target)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 0)
        Image(systemName: "chevron.up.chevron.down")
          .font(.system(size: 7.5, weight: .bold))
          .foregroundStyle(Color.white.opacity(0.45))
      }
      .font(.system(size: 11.5, weight: .medium))
      .foregroundStyle(Color.white.opacity(0.86))
      .padding(.horizontal, 8)
      .frame(width: 124, height: 24, alignment: .leading)
      .background(
        Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(Palette.border, lineWidth: 0.75)
      }
      .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .disabled(busy)
    .opacity(busy ? 0.42 : 1)
    .accessibilityLabel("Target")
    .accessibilityValue(target)
    .help("Target app · \(target)")
  }

  private var dictateButton: some View {
    Button {
      startDictationInFocusedField()
    } label: {
      Image(systemName: "text.cursor")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.66))
        .frame(width: 26, height: 26)
        .background(
          Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Palette.border, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(busy || voice.isActive)
    .opacity(busy || voice.isActive ? 0.42 : 1)
    .accessibilityLabel("Dictate into focused field")
    .accessibilityHint("Inserts final, non-sensitive dictated text into the focused text field.")
    .help("Dictate into the focused non-sensitive text field")
    .testButton("Dictate")
  }

  private var resetButton: some View {
    Button {
      goal = ""
      reset()
    } label: {
      Image(systemName: "xmark")
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(Color.white.opacity(0.62))
        .frame(width: 24, height: 24)
        .background(
          Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Palette.border, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(busy)
    .opacity(busy ? 0.42 : 1)
    .accessibilityLabel("Reset")
    .help("Reset")
    .testButton("Reset")
  }

  private var previewButton: some View {
    Button {
      if needsAgent {
        runAgent()
      } else {
        cancelVoice()
        preview()
      }
    } label: {
      Label {
        Text(needsAgent ? "Run" : "Preview").font(.system(size: 12.5, weight: .semibold))
      } icon: {
        Image(systemName: "arrow.right").font(.system(size: 10, weight: .bold))
      }
      .accessibilityLabel(needsAgent ? "Run" : "Preview")
    }
    .buttonStyle(.borderedProminent)
    .tint(Palette.accent)
    .controlSize(.regular)
    .buttonBorderShape(.roundedRectangle(radius: 8))
    .fixedSize()
    .help(needsAgent ? "Run this request with the agent" : "Preview next step")
    .disabled(
      goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || busy
        || goal.count > 1000 || sequence != nil)
    .testButton("Preview next step")
  }

  private var workflowsPopover: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: "square.stack.3d.up")
          .font(.system(size: 10.5, weight: .semibold))
        Text("Saved workflows")
          .font(.system(size: 12, weight: .semibold))
        Spacer(minLength: 8)
        Text("\(workflows.count)")
          .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
          .foregroundStyle(Palette.textSecondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Color.white.opacity(0.055), in: Capsule())
      }
      .foregroundStyle(Palette.lavender)
      savedWorkflowsSection
        .disabled(busy)
    }
    .padding(12)
    .frame(width: 360, alignment: .leading)
    .background(Palette.surface)
    .preferredColorScheme(.dark)
  }

  private var panelProviderSummary: String {
    switch activeProviders.provider {
    case .go:
      "Go is designed for coding workflows. Check your plan’s balance fallback setting."
    case .console:
      "Console requests use paid credits."
    case .chatGPT:
      "Optional ChatGPT plan usage via Sign in with ChatGPT."
    case .openAI, .anthropic, .gemini, .openRouter, .groq, .mistral, .deepSeek:
      "\(activeProviders.provider.planLabel) via \(activeProviders.provider.shortName)."
    case .customEndpoint:
      "Self-hosted endpoint: HTTPS required, HTTP only on loopback."
    case .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      "Local loopback provider on this Mac; requests stay on the machine."
    }
  }

  private var settingsPopover: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        Image(systemName: "gearshape")
          .font(.system(size: 10.5, weight: .semibold))
        Text("Settings")
          .font(.system(size: 12, weight: .semibold))
        Spacer(minLength: 8)
        Text("\(tokens) reported tokens")
          .font(.system(size: 10.5, weight: .medium).monospacedDigit())
          .foregroundStyle(Palette.textSecondary)
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(Color.white.opacity(0.05), in: Capsule())
          .overlay { Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75) }
      }
      .foregroundStyle(Palette.lavender)
      VStack(alignment: .leading, spacing: 8) {
        Picker(
          "Provider",
          selection: Binding(
            get: { activeProviders.provider },
            set: { newProvider in
              activeProviders.provider = newProvider
              provider = newProvider
              reset()
              cancelCloudRequest()
              connection = ""
            })
        ) {
          ForEach(Provider.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.menu)
        .fixedSize()
        Text(panelProviderSummary)
          .font(.system(size: 11))
          .foregroundStyle(Palette.textSecondary)
          .fixedSize(horizontal: false, vertical: true)
        if activeProviders.provider.isOpenCode {
          SecureField(
            "OpenCode key · session only",
            text: Binding(
              get: { activeProviders.key },
              set: {
                activeProviders.key = $0
                key = $0
                connection = ""
              })
          )
          .textFieldStyle(.roundedBorder)
        } else if activeProviders.provider == .chatGPT {
          ChatGPTConnectionView(providers: activeProviders)
        } else {
          ProviderAccountInlineView(providers: activeProviders)
        }
        HStack(spacing: 8) {
          Text("Model")
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.72))
          Spacer(minLength: 8)
          ModelPickerPopoverButton(providers: activeProviders, isTaskRunning: agentActive)
        }
        HStack(spacing: 8) {
          Button(activeProviders.isTesting ? "Testing…" : "Test connection") {
            activeProviders.testConnection()
          }
          .disabled(activeProviders.selectionSnapshot() == nil || activeProviders.isTesting)
          Text(activeProviders.connection?.text ?? connection)
            .font(.system(size: 11))
            .foregroundStyle(Palette.textSecondary)
            .lineLimit(2)
        }
        Text("One synthetic TextEdit task. Checks auth and JSON format; may use allowance or credits.")
          .font(.system(size: 11))
          .foregroundStyle(Color.white.opacity(0.42))
          .fixedSize(horizontal: false, vertical: true)
      }
      .disabled(busy)
      Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
      VStack(alignment: .leading, spacing: 8) {
        SpeechModelPicker(service: model?.speech ?? .shared)
        Toggle(
          "⌥Space opens the request bar",
          isOn: Binding(get: { bar.usesHotKey }, set: { bar.usesHotKey = $0 }))
          .font(.system(size: 11.5, weight: .medium))
        if bar.usesHotKey, !bar.hotKeyWorks {
          Text("Another app already uses ⌥Space.")
            .font(.system(size: 11)).foregroundStyle(.orange)
        }
        Toggle(
          "Listen for “Hey Windwake”",
          isOn: Binding(
            get: { bar.listensForName },
            set: { newValue in
              bar.listensForName = newValue
              if newValue { model?.prepareVoiceIfNeeded() }
            }))
          .font(.system(size: 11.5, weight: .medium))
          .help("Keeps the microphone on while Windwake runs")
        Toggle(
          "Find my sites in the browser history",
          isOn: Binding(get: { visited.isUsed }, set: { visited.isUsed = $0 }))
          .font(.system(size: 11.5, weight: .medium))
          .help("Searched on this Mac. For a task, the few closest page names and addresses go to your AI provider")
        Text("Local transcription on this Mac · audio is never sent to an AI provider.")
          .font(.system(size: 11))
          .foregroundStyle(Color.white.opacity(0.42))
          .fixedSize(horizontal: false, vertical: true)
      }
      Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
      Button {
        NSWorkspace.shared.open(
          URL(
            string:
              "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
      } label: {
        HStack(spacing: 7) {
          Image(systemName: "hand.raised")
            .font(.system(size: 11, weight: .semibold))
          Text("Accessibility settings")
            .font(.system(size: 12, weight: .medium))
          Spacer(minLength: 0)
          Image(systemName: "arrow.up.forward")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.36))
        }
        .foregroundStyle(Color.white.opacity(0.86))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Accessibility settings")
      .help("Open macOS Accessibility settings")
    }
    .padding(13)
    .frame(width: 344, alignment: .leading)
    .background(Palette.surface)
    .preferredColorScheme(.dark)
  }

  /// Live privacy gate for legacy local actions that call `Desktop.perform` directly.
  private func privacyRefusal(for action: Action, target: String) -> String? {
    guard let policy = model?.privacy.policy else { return nil }
    switch action {
    case .search(let query):
      let url =
        (try? WebSearch.url(for: query))
        ?? URL(string: "https:" + "\u{2F}\u{2F}www.google.com/")!
      let bundle = Desktop.apps["Safari"]
      let verdict = PrivacyPolicyEngine.evaluateDirectAction(
        "search",
        context: PrivacyActionContext(
          app: "Safari", bundleID: bundle, url: url, isBrowser: true),
        policy: policy)
      if case .refuse(let reason) = verdict { return reason }
      return nil
    case .open(let name):
      let bundle = Desktop.apps[name]
      let verdict = PrivacyPolicyEngine.evaluateDirectAction(
        "open",
        context: PrivacyActionContext(
          app: name, bundleID: bundle,
          isBrowser: PrivateBrowsingDetector.isBrowser(appName: name, bundleID: bundle)),
        policy: policy)
      if case .refuse(let reason) = verdict { return reason }
      return nil
    case .click, .shortcut, .scroll:
      let bundle = Desktop.apps[target]
      let verdict = PrivacyPolicyEngine.evaluateDirectAction(
        "legacy action",
        context: PrivacyActionContext(
          app: target, bundleID: bundle,
          isBrowser: PrivateBrowsingDetector.isBrowser(appName: target, bundleID: bundle)),
        policy: policy)
      if case .refuse(let reason) = verdict { return reason }
      return nil
    case .done, .ask:
      return nil
    }
  }

  private func proposedActionCard(_ action: Action) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        HStack(spacing: 5) {
          Image(systemName: "bolt.fill")
            .font(.system(size: 10, weight: .semibold))
          Text("PROPOSED ACTION")
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.6)
        }
        .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 1.0))
        Spacer(minLength: 6)
        if let aiSource {
          HStack(spacing: 4) {
            Image(systemName: "sparkles").font(.system(size: 9, weight: .bold))
            Text(aiSource).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
          }
          .foregroundStyle(Color(red: 0.78, green: 0.8, blue: 1.0))
          .padding(.horizontal, 7)
          .padding(.vertical, 3)
          .background(
            Color(red: 0.3686, green: 0.4157, blue: 0.8235).opacity(0.16),
            in: Capsule()
          )
          .overlay { Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75) }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("AI source: " + aiSource)
        }
      }
      Text(action.description)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.95))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
      if case .search(let query) = action {
        searchReview(query)
      }
      if action.executable {
        HStack(spacing: 8) {
          Spacer(minLength: 0)
          Button {
            run {
              if let refusal = privacyRefusal(for: action, target: target) {
                status = "Refused: " + refusal
                return
              }
              if case .search = action {
                status = "Sending search to Google in Safari…"
                try await Desktop.perform(action, target: "Safari", pid: pid, expected: nil)
                self.action = nil
                context = nil
                target = "Safari"
                pid = Desktop.running(target)?.processIdentifier
                buttons = []
                status = "Google search sent in Safari. Review the results before the next step."
                return
              }
              status = "Running " + action.description + "…"
              let element: AXUIElement?
              if case .click(let label) = action {
                element = buttons.first { $0.0 == label }?.1
              } else {
                element = nil
              }
              try await Desktop.perform(action, target: target, pid: pid, expected: element)
              self.action = nil
              context = nil
              if case .open(let name) = action {
                target = name
                pid = Desktop.running(target)?.processIdentifier
                buttons = []
              }
              history.append(action.description)
              if case .open(let name) = action {
                status =
                  name == "Calculator"
                  ? "Calculator is open. Its window was verified."
                  : "Opened " + name
              } else {
                status =
                  action == .shortcut("newTab")
                  ? "Safari accepted the new page request. Check the Safari window."
                  : "Dispatched. Check the result before previewing another step."
              }
            }
          } label: {
            Label {
              Text("Approve and run once").font(.system(size: 12.5, weight: .semibold))
            } icon: {
              Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
            }
            .accessibilityLabel("Approve and run once")
          }
          .buttonStyle(.borderedProminent)
          .tint(Color(red: 0.3686, green: 0.4157, blue: 0.8235))
          .controlSize(.regular)
          .buttonBorderShape(.roundedRectangle(radius: 8))
          .disabled(busy)
          .testButton("Approve and run once")
        }
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      Color.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
    }
    .environment(\.colorScheme, .dark)
  }

  var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 14) {
        header
        composer
        if !voice.message.isEmpty {
          Text(voice.message)
            .font(.system(size: 12))
            .foregroundStyle(Palette.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Text(status)
          .font(.system(size: 12))
          .foregroundStyle(Palette.textSecondary)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 4)
          .frame(maxWidth: .infinity, alignment: .leading)
      AgentCard(loop: agent.loop, observationStatus: { agent.observationStatus })
      if agent.loop.state.isActive || agent.loop.isPaused || agent.loop.canUndo
        || agent.numbersVisible || agent.gridVisible || agent.pointerTakenOver
      {
        ControlCenterView(agent: agent)
          .padding(.horizontal, 4)
      }
      if offerAIPlan {
        HStack(spacing: 10) {
          Image(systemName: "sparkles")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 1.0))
            .frame(width: 28, height: 28)
            .background(
              Color(red: 0.3686, green: 0.4157, blue: 0.8235).opacity(0.18),
              in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
            }
          VStack(alignment: .leading, spacing: 1) {
            Text("Needs AI planning")
              .font(.system(size: 12.5, weight: .semibold))
              .foregroundStyle(Color.white.opacity(0.94))
            Text("Review the exact context first. Send stays a separate action.")
              .font(.system(size: 11))
              .foregroundStyle(Color.white.opacity(0.56))
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 8)
          Button {
            reviewContextForAI()
          } label: {
            Label {
              Text("Plan with AI").font(.system(size: 12, weight: .semibold))
            } icon: {
              Image(systemName: "sparkles").font(.system(size: 10.5, weight: .semibold))
            }
            .accessibilityLabel("Plan with AI")
          }
          .buttonStyle(.borderedProminent)
          .tint(Color(red: 0.3686, green: 0.4157, blue: 0.8235))
          .controlSize(.regular)
          .buttonBorderShape(.roundedRectangle(radius: 8))
          .disabled(busy)
          .testButton("Plan with AI")
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
        }
        .environment(\.colorScheme, .dark)
      }
      if let percentage {
        HStack(alignment: .center, spacing: 12) {
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
              Image(systemName: "equal.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color(red: 0.3686, green: 0.4157, blue: 0.8235))
              Text("RESULT")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 1.0))
            }
            Text(percentage.expression)
              .font(.system(size: 12))
              .foregroundStyle(Color.white.opacity(0.56))
              .lineLimit(1)
            Text(percentage.result)
              .font(.system(size: 26, weight: .semibold, design: .rounded))
              .foregroundStyle(Color.white.opacity(0.95))
              .textSelection(.enabled)
              .lineLimit(1)
              .minimumScaleFactor(0.6)
          }
          Spacer(minLength: 8)
          Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(percentage.result, forType: .string)
          } label: {
            Label {
              Text("Copy result").font(.system(size: 12, weight: .medium))
            } icon: {
              Image(systemName: "doc.on.doc").font(.system(size: 11, weight: .semibold))
            }
            .accessibilityLabel("Copy result")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .buttonBorderShape(.roundedRectangle(radius: 8))
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
        }
        .environment(\.colorScheme, .dark)
      }
      if let sequence {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 8) {
            HStack(spacing: 5) {
              Image(systemName: "list.number")
                .font(.system(size: 10, weight: .semibold))
              Text("SEQUENCE")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
            }
            .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 1.0))
            if let aiSource {
              HStack(spacing: 4) {
                Image(systemName: "sparkles").font(.system(size: 9, weight: .bold))
                Text(aiSource).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
              }
              .foregroundStyle(Color(red: 0.78, green: 0.8, blue: 1.0))
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(
                Color(red: 0.3686, green: 0.4157, blue: 0.8235).opacity(0.16),
                in: Capsule()
              )
              .overlay { Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75) }
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("AI source: " + aiSource)
            }
            Spacer(minLength: 6)
            Text("Step \(min(sequence.index + 1, sequence.steps.count)) of \(sequence.steps.count)")
              .font(.system(size: 10.5, weight: .medium).monospacedDigit())
              .foregroundStyle(Color.white.opacity(0.56))
              .lineLimit(1)
          }
          VStack(spacing: 4) {
            ForEach(sequence.steps.indices, id: \.self) { position in
              if position == sequence.index,
                case .search(let query) = sequence.steps[position]
              {
                VStack(alignment: .leading, spacing: 8) {
                  HStack(spacing: 8) {
                    Image(systemName: "circle.inset.filled")
                      .font(.system(size: 12.5, weight: .semibold))
                      .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 1.0))
                    Text(checklistSummary(sequence.steps[position]))
                      .font(.system(size: 13, weight: .semibold))
                      .foregroundStyle(Color.white.opacity(0.94))
                      .lineLimit(1)
                    Spacer(minLength: 8)
                    Text("Review")
                      .font(.system(size: 10.5, weight: .semibold))
                      .foregroundStyle(Color(red: 0.78, green: 0.8, blue: 1.0))
                      .padding(.horizontal, 6)
                      .padding(.vertical, 2)
                      .background(
                        Color(red: 0.3686, green: 0.4157, blue: 0.8235).opacity(0.18),
                        in: Capsule()
                      )
                  }
                  searchReview(query)
                  HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button {
                      approveSequenceStep()
                    } label: {
                      Label {
                        Text("Approve and run once").font(.system(size: 12.5, weight: .semibold))
                      } icon: {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                      }
                      .accessibilityLabel("Approve and run once")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.3686, green: 0.4157, blue: 0.8235))
                    .controlSize(.regular)
                    .buttonBorderShape(.roundedRectangle(radius: 8))
                    .disabled(busy)
                    .testButton("Approve and run once")
                  }
                }
                .padding(10)
                .background(
                  Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                  RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.75)
                }
              } else {
                HStack(spacing: 8) {
                  Image(
                    systemName:
                      position < sequence.index
                      ? "checkmark.circle.fill"
                      : position == sequence.index ? "circle.inset.filled" : "circle"
                  )
                  .font(.system(size: 12.5, weight: .semibold))
                  .foregroundStyle(
                    position < sequence.index
                      ? Color(red: 0.39, green: 0.8, blue: 0.58)
                      : position == sequence.index
                        ? Color(red: 0.72, green: 0.75, blue: 1.0)
                        : Color.white.opacity(0.42))
                  Text(checklistSummary(sequence.steps[position]))
                    .font(
                      .system(size: 13, weight: position == sequence.index ? .semibold : .regular)
                    )
                    .foregroundStyle(
                      position == sequence.index
                        ? Color.white.opacity(0.94) : Color.white.opacity(0.56)
                    )
                    .strikethrough(position < sequence.index, color: Color.white.opacity(0.3))
                    .lineLimit(1)
                  Spacer(minLength: 8)
                  if position < sequence.index {
                    Text("Done")
                      .font(.system(size: 11, weight: .medium))
                      .foregroundStyle(Color.white.opacity(0.48))
                  } else if position == sequence.index {
                    Button {
                      approveSequenceStep()
                    } label: {
                      Label {
                        Text("Approve and run once").font(.system(size: 12.5, weight: .semibold))
                      } icon: {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                      }
                      .accessibilityLabel("Approve and run once")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(red: 0.3686, green: 0.4157, blue: 0.8235))
                    .controlSize(.regular)
                    .buttonBorderShape(.roundedRectangle(radius: 8))
                    .disabled(busy)
                    .testButton("Approve and run once")
                  } else {
                    Text("Next")
                      .font(.system(size: 11, weight: .medium))
                      .foregroundStyle(Color.white.opacity(0.48))
                  }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, position == sequence.index ? 7 : 5)
                .background(
                  position == sequence.index ? Color.black.opacity(0.22) : Color.clear,
                  in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay {
                  if position == sequence.index {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                      .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.75)
                  }
                }
              }
            }
          }
          if canRunRemainingSteps(sequence) {
            Button {
              runRemainingSteps()
            } label: {
              Label {
                Text("Run remaining steps").font(.system(size: 12, weight: .medium))
              } icon: {
                Image(systemName: "forward.end.fill").font(.system(size: 10.5, weight: .semibold))
              }
              .accessibilityLabel("Run remaining steps")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .buttonBorderShape(.roundedRectangle(radius: 8))
            .disabled(busy)
            .testButton("Run remaining steps")
          } else if shouldExplainManualLaunches(sequence) {
            manualApprovalNote(
              "Run remaining steps supports Safari, Finder, Notes, Calculator and TextEdit only. Approve each remaining step separately."
            )
          }
          if sequence.index == 0 {
            Rectangle()
              .fill(Color.white.opacity(0.07))
              .frame(height: 1)
            if canSaveWorkflow(sequence) {
              workflowSaveControls(sequence)
            } else {
              manualApprovalNote(
                "Saving workflows supports Safari, Finder, Notes, Calculator and TextEdit only. This target or checklist uses an installed app; approve each step manually."
              )
            }
          }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
        }
        .environment(\.colorScheme, .dark)
      }
      if let context, action == nil, sequence == nil {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 8) {
            HStack(spacing: 5) {
              Image(systemName: "sparkles")
                .font(.system(size: 10, weight: .semibold))
              Text("AI REVIEW")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(0.6)
            }
            .foregroundStyle(Color(red: 0.72, green: 0.75, blue: 1.0))
            Spacer(minLength: 6)
            Text((reviewSelection ?? activeProviders.activeSelection)?.reviewLabel ?? "Choose a model")
              .font(.system(size: 10.5, weight: .medium))
              .foregroundStyle(Color.white.opacity(0.56))
              .lineLimit(1)
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(Color.white.opacity(0.05), in: Capsule())
              .overlay { Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75) }
          }
          ScrollView {
            Text(context.json)
              .font(.system(size: 11.5, design: .monospaced))
              .foregroundStyle(Color.white.opacity(0.88))
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(10)
          }
          .frame(height: 96)
          .background(
            Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 10, style: .continuous)
          )
          .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(Color.white.opacity(0.07), lineWidth: 0.75)
          }
          HStack(alignment: .center, spacing: 10) {
            Text("Send uses only this reviewed context and never runs a proposed step.")
              .font(.system(size: 11))
              .foregroundStyle(Color.white.opacity(0.56))
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
              sendToPlanner()
            } label: {
              Label {
                Text("Send to " + activeProviders.provider.shortName)
                  .font(.system(size: 12.5, weight: .semibold))
              } icon: {
                Image(systemName: "paperplane.fill").font(.system(size: 11, weight: .semibold))
              }
              .accessibilityLabel("Send to " + activeProviders.provider.shortName)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color(red: 0.3686, green: 0.4157, blue: 0.8235))
            .controlSize(.regular)
            .buttonBorderShape(.roundedRectangle(radius: 8))
            .disabled(activeProviders.selectionSnapshot() == nil || busy)
            .testButton("Send")
          }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.white.opacity(0.052), in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.white.opacity(0.085), lineWidth: 1)
        }
        .environment(\.colorScheme, .dark)
      }
      if let action {
        proposedActionCard(action)
      }
      if batchRunning {
        HStack(spacing: 8) {
          Button {
            stop()
          } label: {
            Label {
              Text("Stop").font(.system(size: 12, weight: .semibold))
            } icon: {
              Image(systemName: "stop.fill").font(.system(size: 10, weight: .bold))
            }
            .accessibilityLabel("Stop")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .buttonBorderShape(.roundedRectangle(radius: 8))
          .keyboardShortcut(.cancelAction)
          .testButton("Stop")
          .environment(\.colorScheme, .dark)
          Spacer(minLength: 0)
        }
      }
      if cloudTask != nil {
        HStack(spacing: 8) {
          Button {
            stop()
          } label: {
            Label {
              Text("Cancel").font(.system(size: 12, weight: .semibold))
            } icon: {
              Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .accessibilityLabel("Cancel")
          }
          .buttonStyle(.bordered)
          .controlSize(.small)
          .buttonBorderShape(.roundedRectangle(radius: 8))
          .keyboardShortcut(.cancelAction)
          .testButton("Cancel")
          .environment(\.colorScheme, .dark)
          Spacer(minLength: 0)
        }
      }
      if busy {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
            .tint(Color(red: 0.72, green: 0.75, blue: 1.0))
          Text("Working…")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.white.opacity(0.56))
          Spacer(minLength: 0)
        }
      }
      if !history.isEmpty {
        HStack(spacing: 6) {
          Image(systemName: "clock.arrow.circlepath")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.45))
          Text(history.suffix(4).joined(separator: " → "))
            .font(.system(size: 11))
            .foregroundStyle(Color.white.opacity(0.56))
            .lineLimit(2)
            .textSelection(.enabled)
          Spacer(minLength: 0)
        }
      }
      }
      .padding(.horizontal, 22)
      .padding(.top, 10)
      .padding(.bottom, 22)
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.height
      } action: { height in
        if abs(height - paletteHeight) > 0.5 { paletteHeight = height }
      }
    }
    .scrollBounceBehavior(.basedOnSize)
    .frame(height: min(max(paletteHeight, 1), paletteMaxHeight), alignment: .top)
    // Draw into the hidden title bar's 32pt safe area without growing the window.
    .padding(.top, -32)
    .frame(minWidth: 500, idealWidth: 610, maxWidth: 850, alignment: .topLeading)
    .containerBackground(Palette.background, for: .window)
    .preferredColorScheme(.dark)
    .tint(Palette.accent)
    .onChange(of: pendingDelete) {
      if pendingDelete != nil { showWorkflows = false }
    }
      .alert(
        "Delete saved workflow?",
        isPresented: Binding(
          get: { pendingDelete != nil },
          set: { if !$0 { pendingDelete = nil } }
        ),
        presenting: pendingDelete
      ) { item in
        Button("Delete", role: .destructive) {
          pendingDelete = nil
          deleteWorkflow(item)
        }
        Button("Cancel", role: .cancel) { pendingDelete = nil }
      } message: { item in
        Text("Delete “\(item.name)”? This cannot be undone.")
      }
      .onAppear {
        guard !loaded else { return }
        loaded = true
        if let model {
          agent = model.agent
          bar = model.bar
          visited = model.visited
        }
        agent.confirmPointerAction = { reason in
          await NextIntegration.confirmPointerAction(reason)
        }
        if model == nil {
          agent.confirmFileDrop = { prompt in
            await NextIntegration.confirmFileDrop(prompt)
          }
        }
        reloadWorkflows()
        if CommandLine.arguments.contains("--sample-calculator") {
          goal = "I need to calculate how much 15% of 8500 is. Open the appropriate application."
        }
        #if DEBUG
          if CommandLine.arguments.contains("--check-workflows") {
            Task { await checkWorkflows() }
          }
          if CommandLine.arguments.contains("--check-sequence") {
            goal = "open Safari then open Calculator"
            Task { await checkSequence() }
          }
          if CommandLine.arguments.contains("--check-percentage") {
            Task { await checkPercentage() }
          }
          if CommandLine.arguments.contains("--check-ai-sequence") {
            goal =
              "For my coding workspace please launch Safari followed by Calculator, in that order."
            Task { await checkAISequence() }
          }
          if CommandLine.arguments.contains("--check-batch") {
            goal = "open Safari then open Calculator"
            Task { await checkBatch() }
          }
          if CommandLine.arguments.contains("--check-search") {
            goal = "search for C++ & Swift"
            Task { await checkSearch() }
          }
          if CommandLine.arguments.contains("--check-search-plan") {
            goal = "open Safari then search for C++ & Swift then open Calculator"
            Task { await checkSearchPlan() }
          }
          if CommandLine.arguments.contains("--check-intake") {
            Task { await checkIntake() }
          }
          if CommandLine.arguments.contains("--check-cancel") {
            Task { await checkCancel() }
          }
          if let flag = CommandLine.arguments.firstIndex(of: "--find-sites"),
            CommandLine.arguments.indices.contains(flag + 1)
          {
            // What the user's own history gives for each request; nothing is opened.
            let start = Date()
            let book = SiteBook(BrowserHistory.sites())
            print("pages \(book.count), read in \(Int(Date().timeIntervalSince(start) * 1000)) ms")
            for request in CommandLine.arguments[flag + 1].components(separatedBy: "|") {
              let start = Date()
              let match = book.match(request)
              print(
                request, "->", match.best?.url.absoluteString ?? "none clear", "| close:",
                match.close.map(\.origin), "\(Int(Date().timeIntervalSince(start) * 1000)) ms")
            }
            exit(0)
          }
          if CommandLine.arguments.contains("--check-hotkey") {
            Task { await BarSmoke.hotKey() }
          }
          if let flag = CommandLine.arguments.firstIndex(of: "--check-bar"),
            CommandLine.arguments.indices.contains(flag + 1)
          {
            let folder = CommandLine.arguments[flag + 1]
            Task { await BarSmoke.run(folder) }
          }
          if let flag = CommandLine.arguments.firstIndex(of: "--check-agent-ui"),
            CommandLine.arguments.indices.contains(flag + 1)
          {
            let folder = CommandLine.arguments[flag + 1]
            Task { await checkAgentUI(folder) }
          }
          if CommandLine.arguments.contains("--check-agent") {
            Task { await AgentSmoke.run() }
          }
          if let flag = CommandLine.arguments.firstIndex(of: "--read-app"),
            CommandLine.arguments.indices.contains(flag + 1)
          {
            let name = CommandLine.arguments[flag + 1]
            Task { await AgentSmoke.read(name) }
          }
          if CommandLine.arguments.contains("--check-brave") {
            Task { await checkBrave() }
          }
          if let flagIndex = CommandLine.arguments.firstIndex(of: "--check-voice") {
            let arguments = CommandLine.arguments
            let path =
              arguments.indices.contains(flagIndex + 1) ? arguments[flagIndex + 1] : ""
            Task { await checkVoice(path) }
          }
        #endif
        if CommandLine.arguments.contains("--sample-tab") { goal = "new tab" }
        if let model {
          key = model.key
          provider = model.provider
        } else {
          localProviders.onTokensUsed = { used in tokens += used }
          localProviders.onDisconnectAccount = { account in
            agent.stopIfUsing(account: account, reason: "Account disconnected.")
            if activeCloudAccount == account || reviewSelection?.account == account {
              cancelCloudRequest()
            }
          }
          if CommandLine.arguments.contains("--key-stdin") {
            let loadedKey = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
              .trimmingCharacters(in: .whitespacesAndNewlines)
            FileHandle.standardInput.closeFile()
            localProviders.key = loadedKey
            key = loadedKey
            showSettings = loadedKey.isEmpty
            FileHandle.standardError.write(
              Data((loadedKey.isEmpty ? "Missing key\n" : "Session key loaded\n").utf8))
          } else {
            let envKey = ProcessInfo.processInfo.environment["OPENCODE_API_KEY"] ?? ""
            localProviders.key = envKey
            key = envKey
          }
          provider = localProviders.provider
        }
        #if DEBUG
          if let flag = CommandLine.arguments.firstIndex(of: "--check-screen"),
            CommandLine.arguments.indices.contains(flag + 1)
          {
            let task = CommandLine.arguments[flag + 1]
            Task { await checkScreen(task) }
          }
          if CommandLine.arguments.contains("--check-cancel") {
            localProviders.key = "fixture-only"
            key = "fixture-only"
          }
        #endif
      }
      .onDisappear {
        cancelVoice()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification))
      { _ in
        cancelVoice()
      }
      .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
        if let window = note.object as? NSWindow, window.title.hasPrefix("Windwake") {
          cancelVoice()
        }
      }
      .onChange(of: model?.key) {
        if let model {
          if key != model.key {
            key = model.key
            cancelCloudRequestIfOpenCodeAccountActive()
          }
        }
      }
      .onChange(of: model?.provider) {
        if let model {
          if provider != model.provider {
            provider = model.provider
            reviewSelection = nil
            cancelCloudRequest()
          }
        }
      }
      .onChange(of: activeProviders.activeAccount) {
        reviewSelection = nil
        if let activeCloudAccount, activeCloudAccount != activeProviders.activeAccount {
          cancelCloudRequest()
        }
      }
      .onChange(of: activeProviders.selectedModel) {
        if context != nil { reviewSelection = activeProviders.activeSelection }
      }
      .onChange(of: agentActive) {
        guard !agentActive else { return }
        tokens += agent.loop.tokens - agentTokens
        agentTokens = agent.loop.tokens
        status = "Ready"
      }
      .onChange(of: agent.loop.state) { _, state in
        if case .finished(let answer) = state {
          voice.recordAnswer(answer)
          if speakNextAnswer {
            speakNextAnswer = false
            _ = voice.speak(answer)
          }
        } else if case .stopped = state {
          speakNextAnswer = false
        }
      }
      .onChange(of: busy) {
        if busy, voiceToken != nil { cancelVoice() }
      }
      .onChange(of: goal) {
        if voiceToken != nil { cancelVoice() }
      }
  }
  #if DEBUG
    func checkPercentage() async {
      try? await Task.sleep(for: .milliseconds(800))
      guard
        goal == "I need to calculate how much 15% of 8500 is. Open the appropriate application.",
        Smoke.press("Preview next step")
      else {
        print("Preview failed")
        exit(1)
      }
      try? await Task.sleep(for: .milliseconds(500))
      let live = CommandLine.arguments.contains("--live-planner")
      if live {
        guard context?.buttons == [], history.isEmpty, provider == .go, Smoke.press("Send") else {
          print("Send failed")
          exit(1)
        }
        for _ in 0..<620 {
          try? await Task.sleep(for: .milliseconds(100))
          if !busy { break }
        }
        try? await Task.sleep(for: .milliseconds(500))
      }
      guard live ? tokens > 0 : percentage?.result == "1275" && context == nil,
        action == .open("Calculator"),
        Smoke.press("Approve and run once")
      else {
        print("Approval failed", status)
        exit(1)
      }
      for _ in 0..<60 {
        try? await Task.sleep(for: .milliseconds(100))
        if history == ["Open Calculator"], action == nil, live || percentage?.result == "1275",
          let app = Desktop.running("Calculator"), app.isActive,
          Desktop.hasWindow(app.processIdentifier)
        {
          print(
            live
              ? "PASS preview → Go → approve → Calculator visible (\(tokens) tokens)"
              : "PASS preview → 1275 → approve → Calculator visible → result retained")
          exit(0)
        }
      }
      let diagApp = Desktop.running("Calculator")
      print(
        "Execution diagnostics:",
        "history=\(history)",
        "action=\(String(describing: action))",
        "percentage=\(String(describing: percentage))",
        "running=\(diagApp != nil)",
        "active=\(diagApp?.isActive ?? false)",
        "window=\(diagApp.map { Desktop.hasWindow($0.processIdentifier) } ?? false)",
        "busy=\(busy)",
        "status=\(status)"
      )
      print("Execution failed", status)
      exit(1)
    }

    func checkSequence() async {
      try? await Task.sleep(for: .milliseconds(800))
      guard goal == "open Safari then open Calculator",
        sequence == nil, action == nil, history.isEmpty,
        Smoke.press("Preview next step")
      else {
        print("Sequence preview failed", status)
        exit(1)
      }
      try? await Task.sleep(for: .milliseconds(500))
      await verifySequenceApprovalsAndReset(
        pass: "PASS sequence → 2 separate approvals → no replay → Calculator visible → reset")
    }

    func checkAISequence() async {
      let syntheticGoal =
        "For my coding workspace please launch Safari followed by Calculator, in that order."
      try? await Task.sleep(for: .milliseconds(800))
      guard goal == syntheticGoal,
        sequence == nil, action == nil, history.isEmpty,
        provider == .go,
        Smoke.press("Preview next step")
      else {
        print("AI sequence preview failed", status)
        exit(1)
      }
      try? await Task.sleep(for: .milliseconds(500))
      let fixed = Context(
        goal: syntheticGoal, app: "Safari", buttons: [], history: [],
        installedApps: installedApps)
      guard context?.json == fixed.json,
        buttons.isEmpty,
        pid == nil,
        !key.isEmpty,
        Smoke.press("Send")
      else {
        print("AI sequence send press failed", status)
        exit(1)
      }
      for _ in 0..<900 {
        try? await Task.sleep(for: .milliseconds(100))
        if !busy { break }
      }
      try? await Task.sleep(for: .milliseconds(500))
      guard let proposed = sequence,
        proposed.steps == [.open("Safari"), .open("Calculator")],
        proposed.steps.count == 2,
        proposed.index == 0,
        proposed.current == .open("Safari"),
        action == nil,
        history.isEmpty,
        tokens > 0,
        context == nil,
        aiSource?.contains("OpenCode Go") == true
      else {
        print("AI sequence proposal failed", status)
        exit(1)
      }
      await verifySequenceApprovalsAndReset(
        pass: "PASS AI sequence → 2 separate approvals → no replay → Calculator visible → reset")
    }

    func verifySequenceApprovalsAndReset(pass: String) async {
      guard sequence?.steps == [.open("Safari"), .open("Calculator")],
        sequence?.index == 0,
        sequence?.current == .open("Safari"),
        action == nil,
        history.isEmpty,
        Smoke.press("Approve and run once")
      else {
        print("Sequence first approval failed", status)
        exit(1)
      }
      var firstDone = false
      for _ in 0..<120 {
        try? await Task.sleep(for: .milliseconds(100))
        if !busy, history == ["Open Safari"], sequence?.index == 1,
          sequence?.current == .open("Calculator")
        {
          firstDone = true
          break
        }
      }
      guard firstDone else {
        print("Sequence did not advance after first approval", status)
        exit(1)
      }
      try? await Task.sleep(for: .milliseconds(500))
      guard sequence?.steps.count == 2,
        sequence?.index == 1,
        sequence?.current == .open("Calculator"),
        history == ["Open Safari"],
        action == nil,
        Smoke.press("Approve and run once")
      else {
        print("Sequence second action ran too early or approval failed", status)
        exit(1)
      }
      for _ in 0..<120 {
        try? await Task.sleep(for: .milliseconds(100))
        if !busy, history == ["Open Safari", "Open Calculator"],
          sequence?.index == 2,
          sequence?.current == nil,
          action == nil,
          let app = Desktop.running("Calculator"),
          app.isActive,
          Desktop.hasWindow(app.processIdentifier)
        {
          guard Smoke.press("Reset") else {
            print("Sequence reset press failed")
            exit(1)
          }
          try? await Task.sleep(for: .milliseconds(500))
          guard goal.isEmpty, sequence == nil, action == nil, history.isEmpty,
            percentage == nil, context == nil, aiSource == nil, !offerAIPlan,
            status == "Ready"
          else {
            print("Sequence reset failed", status)
            exit(1)
          }
          print(pass)
          exit(0)
        }
      }
      print("Sequence execution failed", status)
      exit(1)
    }

    func checkSearch() async {
      let expectedGoal = "search for C++ & Swift"
      let expectedAction = Action.search("C++ & Swift")
      let expectedURL = URL(string: "https://www.google.com/search?q=C%2B%2B%20%26%20Swift")!

      guard
        await searchWait(120, interval: 50, until: {
          goal == expectedGoal && !busy && action == nil && sequence == nil
            && context == nil && history.isEmpty && target == "Safari" && tokens == 0
            && Desktop.testSearchURL == nil
            && Smoke.frames["Preview next step"] != nil
        })
      else {
        print("Search check failed before preview", status)
        exit(1)
      }
      guard Smoke.press("Preview next step") else {
        print("Search preview press failed")
        exit(1)
      }
      guard
        await searchWait(120, interval: 50, until: {
          !busy && action == expectedAction && sequence == nil && context == nil
            && history.isEmpty && target == "Safari" && tokens == 0
            && Desktop.testSearchURL == nil
            && Smoke.frames["Approve and run once"] != nil
            && status.contains("Safari")
        })
      else {
        print("Search preview failed", status)
        exit(1)
      }
      try? await Task.sleep(for: .milliseconds(150))
      let previewStatus = status
      guard action == expectedAction, Desktop.testSearchURL == nil, tokens == 0,
        history.isEmpty, !busy
      else {
        print("Search preview changed state before approval", status)
        exit(1)
      }
      guard Smoke.press("Approve and run once") else {
        print("Search approval press failed")
        exit(1)
      }
      guard
        await searchWait(160, interval: 100, until: {
          !busy && action == nil && target == "Safari"
            && Desktop.testSearchURL == expectedURL && history.isEmpty && tokens == 0
            && status != previewStatus && status.contains("Safari")
        })
      else {
        print("Search execution failed", status)
        exit(1)
      }
      try? await Task.sleep(for: .milliseconds(300))
      guard !busy, action == nil, sequence == nil, context == nil, target == "Safari",
        history.isEmpty, tokens == 0, Desktop.testSearchURL == expectedURL
      else {
        print("Search state changed after execution", status)
        exit(1)
      }
      print(
        "PASS search → preview only → approve → Google URL recorded → Safari target → history omits query → no model tokens"
      )
      exit(0)
    }

    private func searchWait(
      _ ticks: Int, interval: Int = 100, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }
  #endif
  func startVoice() {
    voice.interactionMode = .command
    voice.onDictation = nil
    voice.dictationContextProvider = nil
    voice.inputMode = VoicePreferencesStore.shared.inputMode
    voice.language = (model?.speech ?? .shared).language
    guard let handler = beginVoiceSession() else { return }
    voice.start(onFinal: handler)
  }
  func startDictationInFocusedField() {
    guard !busy, !voice.isActive else { return }
    invalidateStalePreview()
    voiceToken = nil
    voice.onUncertain = nil
    voice.onSelectOption = nil
    voice.interactionMode = .dictation
    voice.automaticPunctuation = true
    voice.inputMode = VoicePreferencesStore.shared.inputMode
    voice.dictationContextProvider = { VoiceAccessibility.dictationContext() }
    voice.onDictation = { [self] text, _ in
      let inserted = VoiceAccessibility.insertDictation(text)
      if inserted { voiceToken = nil }
      return inserted
    }
    voice.language = (model?.speech ?? .shared).language
    voice.start { _, _ in }
  }
  func finishVoice() {
    guard voice.isRecording else { return }
    voice.finish()
  }
  func cancelVoice() {
    guard voiceToken != nil || voice.isActive else { return }
    voiceToken = nil
    voice.cancel()
  }
  #if DEBUG
    func startVoiceTestFile(_ url: URL) -> Bool {
      guard let handler = beginVoiceSession() else { return false }
      voice.testFile(url, onFinal: handler)
      return true
    }
  #endif
  private func beginVoiceSession() -> (@MainActor (String, UUID) -> Void)? {
    guard !busy, !voice.isActive else { return nil }
    invalidateStalePreview()
    let token = UUID()
    voiceToken = token
    voice.onUncertain = { [self] transcript, id in
      guard voiceToken == token else { return }
      guard !busy else {
        cancelVoice()
        return
      }
      voiceToken = nil
      receiveInput(transcript.text, id: id, isFinal: false)
      status = "Uncertain transcript · review the draft before running."
    }
    return { [self] text, id in
      guard voiceToken == token else { return }
      guard !busy else {
        cancelVoice()
        return
      }
      voiceToken = nil
      receiveInput(text, id: id, isFinal: true)
      lastVoiceRequest = true
    }
  }
  func reset() {
    if voiceToken != nil { cancelVoice() }
    percentage = nil
    sessionID = UUID()
    workflowName = ""
    action = nil
    sequence = nil
    aiSource = nil
    offerAIPlan = false
    history = []
    context = nil
    reviewSelection = nil
    buttons = []
    pid = nil
    lastVoiceRequest = false
    speakNextAnswer = false
    status = "Ready"
  }
  private var workflowFileURL: URL {
    #if DEBUG
      if CommandLine.arguments.contains("--check-workflows") {
        return URL.temporaryDirectory
          .appendingPathComponent("OpenfallSmoke-\(ProcessInfo.processInfo.processIdentifier)")
          .appendingPathComponent("workflows.json")
      }
    #endif
    return URL.applicationSupportDirectory
      .appendingPathComponent("Openfall")
      .appendingPathComponent("workflows.json")
  }
  private var workflowStore: WorkflowStore {
    WorkflowStore(file: workflowFileURL)
  }
  func reloadWorkflows() {
    do {
      workflows = try workflowStore.load()
    } catch {
      status = error.localizedDescription
    }
  }
  func loadWorkflow(_ item: SavedWorkflow) {
    guard !busy else { return }
    let plan: SequencePlan
    do {
      plan = try validatedFreshPlan(from: item)
    } catch {
      status = error.localizedDescription
      return
    }
    goal = ""
    reset()
    target = item.target
    pid = Desktop.running(target)?.processIdentifier
    sequence = plan
    showWorkflows = false
    status =
      "Loaded saved workflow “\(item.name)”. "
      + (containsSearch(plan)
        ? "This checklist includes search text stored locally on this Mac. " : "")
      + sequenceStatus(
        for: plan.steps[0], index: 0, count: plan.steps.count,
        canBatch: canRunRemainingSteps(plan))
  }
  func deleteWorkflow(_ item: SavedWorkflow) {
    guard !busy else { return }
    do {
      try workflowStore.delete(id: item.id)
      reloadWorkflows()
      status = "Deleted saved workflow “\(item.name)”."
    } catch {
      status = error.localizedDescription
    }
  }
  private func saveWorkflow(_ plan: SequencePlan) {
    guard !busy, plan.index == 0 else { return }
    guard canSaveWorkflow(plan) else {
      status =
        "Saved workflows support Safari, Finder, Notes, Calculator and TextEdit only. Approve each step manually."
      return
    }
    let name = workflowName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      status = "Enter a workflow name before saving."
      return
    }
    do {
      try workflowStore.save(name: name, target: target, plan: plan)
      workflowName = ""
      reloadWorkflows()
      status = "Saved workflow “\(name)” locally. Nothing runs until you approve a step."
    } catch {
      status = error.localizedDescription
    }
  }
  private func validatedFreshPlan(from item: SavedWorkflow) throws -> SequencePlan {
    guard Self.builtInApps.contains(item.target) else {
      throw Problem("Saved workflow target is unavailable.")
    }
    let plan = item.plan
    guard plan.index == 0 else {
      throw Problem("Saved workflow checklist has already started.")
    }
    guard (2...5).contains(plan.steps.count) else {
      throw Problem("Saved workflow must have 2 to 5 steps.")
    }
    var simulatedTarget = item.target
    for action in plan.steps {
      switch action {
      case .open(let app):
        guard Self.builtInApps.contains(app) else {
          throw Problem("Saved workflow opens an unavailable app.")
        }
        simulatedTarget = app
      case .shortcut:
        guard simulatedTarget == "Safari" else {
          throw Problem("Shortcuts require Safari in a sequence.")
        }
      case .scroll:
        break
      case .search(let query):
        _ = try WebSearch.url(for: query)
        simulatedTarget = "Safari"
      case .click, .done, .ask:
        throw Problem("Only open, shortcut, scroll and search steps are supported in a sequence.")
      }
    }
    return plan
  }
  private func containsSearch(_ plan: SequencePlan) -> Bool {
    plan.steps.contains { isSearchStep($0) }
  }
  @ViewBuilder private func workflowSaveControls(_ plan: SequencePlan) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        HStack(spacing: 6) {
          Image(systemName: "bookmark")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.45))
          TextField("Workflow name", text: $workflowName)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(Color.white.opacity(0.94))
            .tint(Color(red: 0.72, green: 0.75, blue: 1.0))
            .disabled(busy)
            .accessibilityLabel("Workflow name")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
          Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color.white.opacity(0.085), lineWidth: 0.75)
        }
        Button {
          saveWorkflow(plan)
        } label: {
          Label {
            Text("Save workflow").font(.system(size: 12, weight: .semibold))
          } icon: {
            Image(systemName: "square.and.arrow.down")
              .font(.system(size: 10.5, weight: .semibold))
          }
          .accessibilityLabel("Save workflow")
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .disabled(busy || workflowName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .testButton("Save workflow")
      }
      if containsSearch(plan) {
        Text("This checklist includes search text. Saving stores that query locally on this Mac.")
          .font(.system(size: 11))
          .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.38))
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text("Saves this checklist locally on this Mac. Nothing runs until you approve a step.")
          .font(.system(size: 11))
          .foregroundStyle(Color.white.opacity(0.56))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
  private var savedWorkflowListHeight: CGFloat {
    let count = workflows.count
    guard count > 0 else { return 0 }
    var searchCount = 0
    for item in workflows where containsSearch(item.plan) { searchCount += 1 }
    let rows: CGFloat = CGFloat(count) * 48 + CGFloat(searchCount) * 32
    let gaps: CGFloat = CGFloat(max(count - 1, 0)) * 6
    return min(rows + gaps + 4, 200)
  }

  private func savedWorkflowRow(_ item: SavedWorkflow) -> some View {
    HStack(spacing: 8) {
      savedWorkflowDetails(item)
      Spacer(minLength: 8)
      savedWorkflowLoadButton(item)
      savedWorkflowDeleteButton(item)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(
      Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
    }
  }

  private func savedWorkflowDetails(_ item: SavedWorkflow) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(item.name)
        .font(.system(size: 12.5, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.94))
        .lineLimit(1)
      Text("\(item.plan.steps.count) steps · Target \(item.target)")
        .font(.system(size: 11))
        .foregroundStyle(Color.white.opacity(0.56))
        .lineLimit(1)
      if containsSearch(item.plan) {
        HStack(spacing: 4) {
          Image(systemName: "magnifyingglass")
            .font(.system(size: 9, weight: .semibold))
          Text("Includes search text stored locally.")
            .font(.system(size: 11))
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Color(red: 1.0, green: 0.72, blue: 0.38))
      }
    }
  }

  private func savedWorkflowLoadButton(_ item: SavedWorkflow) -> some View {
    Button {
      loadWorkflow(item)
    } label: {
      Label {
        Text("Load").font(.system(size: 11.5, weight: .semibold))
      } icon: {
        Image(systemName: "arrow.down.circle")
          .font(.system(size: 10.5, weight: .semibold))
      }
      .accessibilityLabel("Load " + item.name)
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .buttonBorderShape(.roundedRectangle(radius: 8))
    .disabled(busy)
  }

  private func savedWorkflowDeleteButton(_ item: SavedWorkflow) -> some View {
    Button(role: .destructive) {
      pendingDelete = item
    } label: {
      Label {
        Text("Delete").font(.system(size: 11.5, weight: .semibold))
      } icon: {
        Image(systemName: "trash")
          .font(.system(size: 10.5, weight: .semibold))
      }
      .accessibilityLabel("Delete " + item.name)
    }
    .buttonStyle(.bordered)
    .controlSize(.small)
    .buttonBorderShape(.roundedRectangle(radius: 8))
    .disabled(busy)
  }

  @ViewBuilder private var savedWorkflowsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      if workflows.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "bookmark")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.45))
          Text("No saved workflows.")
            .font(.system(size: 12.5))
            .foregroundStyle(Color.white.opacity(0.56))
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
          Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.75)
        }
      } else {
        ScrollView {
          VStack(spacing: 6) {
            ForEach(workflows, id: \.id) { item in
              savedWorkflowRow(item)
            }
          }
          .padding(.vertical, 1)
        }
        .frame(height: savedWorkflowListHeight)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .environment(\.colorScheme, .dark)
  }
  func reviewContextForAI() {
    if voiceToken != nil { cancelVoice() }
    guard !busy, sequence == nil, action == nil else { return }
    offerAIPlan = false
    pid = Desktop.running(target)?.processIdentifier
    buttons = []
    if let pid { buttons = Desktop.buttons(pid) }
    if activeProviders.selectionSnapshot() == nil { showSettings = true }
    reviewSelection = activeProviders.activeSelection
    context = Context(
      goal: goal, app: target, buttons: buttons.map { $0.0 }, history: Array(history.suffix(8)),
      installedApps: installedApps)
    status =
      activeProviders.selectionSnapshot() == nil
      ? (activeProviders.startBlockerMessage() ?? "Review the exact context. Configure a provider and model, then choose Send.")
      : "Review the exact context, then choose Send to plan with AI."
  }
  func applySuggestion(_ suggestion: Suggestion, selection: ModelSelection? = nil) {
    offerAIPlan = false
    context = nil
    let chosen = selection ?? reviewSelection ?? activeProviders.activeSelection
    let source = chosen?.provider.shortName ?? activeProviders.provider.shortName
    let badge = chosen?.sourceLabel ?? activeProviders.activeSourceLabel
    switch suggestion {
    case .single(let proposal):
      sequence = nil
      action = proposal
      aiSource = badge
      status =
        proposal.executable
        ? "\(source) proposed a step. Approve below to run it."
        : "\(source) response"
    case .sequence(let proposed):
      action = nil
      if proposed.steps.isEmpty {
        sequence = nil
        aiSource = nil
        status = "\(source) proposed no steps. Nothing was scheduled."
      } else {
        sequence = proposed
        aiSource = badge
        buttons = []
        pid = Desktop.running(target)?.processIdentifier
        if let current = proposed.current, case .search = current {
          status =
            "\(source) proposed \(proposed.steps.count) steps. Review the query and exact Google URL. Approval sends the search to Google in Safari."
        } else {
          status =
            canRunRemainingSteps(proposed)
            ? "\(source) proposed \(proposed.steps.count) steps. Approve each step individually, or choose Run remaining steps; nothing runs automatically."
            : "\(source) proposed \(proposed.steps.count) steps. Approve each step separately; nothing runs automatically."
        }
      }
    }
  }
  func preview() {
    handleIntake(
      intake.receive(goal, id: UUID(), isFinal: true, busy: busy), transcript: false)
  }
  func receiveInput(_ text: String, id: UUID, isFinal: Bool) {
    handleIntake(
      intake.receive(text, id: id, isFinal: isFinal, busy: busy), transcript: true)
  }
  private func handleIntake(_ decision: InputDecision, transcript: Bool) {
    switch decision {
    case .ignore:
      break
    case .draft(let raw):
      guard transcript, !busy else { return }
      goal = raw
      reset()
      invalidateStalePreview()
      status = "Draft updated · preview to check this command."
    case .preview(let normalized):
      if transcript {
        goal = normalized
        reset()
        // Spoken words may be misheard: the agent starts only from the Run button.
        if needsAgent {
          status = "Heard this request. Press Run to start it."
          return
        }
      }
      preview(normalized)
    case .blocked(let message):
      guard !busy else { return }
      if voiceToken != nil { cancelVoice() }
      invalidateStalePreview()
      status = "Blocked · " + message
    case .stop:
      stop()
    }
  }
  private func invalidateStalePreview() {
    percentage = nil
    action = nil
    sequence = nil
    context = nil
    reviewSelection = nil
    aiSource = nil
    offerAIPlan = false
    buttons = []
    pid = nil
    cancelCloudRequest()
  }
  private func sendToPlanner() {
    guard !busy, let reviewedContext = context else { return }
    guard let requestSelection = activeProviders.selectionSnapshot(for: .reasoning) else {
      showSettings = true
      status = activeProviders.startBlockerMessage() ?? "Choose a provider and model first."
      return
    }
    if voiceToken != nil { cancelVoice() }
    let requestID = UUID()
    let credProvider = activeProviders.credentialProvider(for: requestSelection)
    let requestSession = sessionID
    reviewSelection = requestSelection
    activeCloudAccount = requestSelection.account
    cloudRequestID = requestID
    busy = true
    cloudTask = Task {
      defer {
        if cloudRequestID == requestID {
          cloudRequestID = nil
          activeCloudAccount = nil
          cloudTask = nil
          busy = false
        }
      }
      do {
        let credential = try await credProvider()
        let result = try await ProviderInference.suggest(
          reviewedContext, credential: credential, selection: requestSelection,
          sessionID: requestSession)
        guard !Task.isCancelled, cloudRequestID == requestID else { return }
        tokens += result.1 ?? 0
        if let used = result.1, used > 0 {
          activeProviders.recordUsage(
            ProviderTokenUsage(totalTokens: used), model: requestSelection.model)
        }
        applySuggestion(result.0, selection: requestSelection)
      } catch {
        guard !Task.isCancelled, cloudRequestID == requestID else { return }
        if !(error is CancellationError) { status = SecretRedactor.redact(error.localizedDescription) }
      }
    }
  }

  private func cancelCloudRequestIfOpenCodeAccountActive() {
    guard cloudTask != nil, let account = activeCloudAccount else { return }
    guard account.provider.isOpenCode else { return }
    cancelCloudRequest()
  }

  @discardableResult
  private func cancelCloudRequest() -> Bool {
    guard let task = cloudTask else { return false }
    cloudTask = nil
    cloudRequestID = nil
    activeCloudAccount = nil
    context = nil
    task.cancel()
    busy = false
    return true
  }
  func stop() {
    if voiceToken != nil { cancelVoice() }
    if agentActive {
      agent.loop.stop()
      return
    }
    if batchRunning {
      stopRequested = true
      context = nil
      status = "Stopped · pausing the batch after the current step."
      return
    }
    if cloudTask != nil {
      cancelCloudRequest()
      context = nil
      status = "Stopped · canceled the cloud request. No step was approved; late results will be ignored."
      return
    }
    guard !busy else { return }
    reset()
    status = "Stopped · cleared the current task. Nothing ran."
  }
  func preview(_ input: String) {
    guard sequence == nil else { return }
    if activeProviders.selectionSnapshot() != nil { showSettings = false }
    aiSource = nil
    offerAIPlan = false
    #if DEBUG
      if CommandLine.arguments.contains("--check-percentage")
        && CommandLine.arguments.contains("--live-planner")
      {
        context = Context(
          goal: input, app: "Safari", buttons: [], history: [], installedApps: installedApps)
        return
      }
    #endif
    percentage = Percentage(input)
    if let percentage {
      sequence = nil
      action = percentage.openCalculator ? .open("Calculator") : nil
      context = nil
      buttons = []
      status =
        percentage.openCalculator
        ? "Calculated locally. Approve to open Calculator without changing its contents."
        : "Calculated locally · no network request"
      return
    }
    do {
      if let parsed = try SequencePlan.parse(
        input, target: target, installedApps: installedApps)
      {
        sequence = parsed
        action = nil
        context = nil
        buttons = []
        percentage = nil
        pid = Desktop.running(target)?.processIdentifier
        status = sequenceStatus(
          for: parsed.steps[0], index: 0, count: parsed.steps.count,
          canBatch: canRunRemainingSteps(parsed))
        return
      }
    } catch {
      sequence = nil
      action = nil
      context = nil
      buttons = []
      percentage = nil
      pid = nil
      offerAIPlan = true
      status =
        "This sequence can’t run locally. \(error.localizedDescription) Choose Plan with AI to review the context."
      return
    }
    sequence = nil
    action = localAction(input, installedApps: installedApps)
    context = nil
    #if DEBUG
      if CommandLine.arguments.contains("--check-ai-sequence") {
        buttons = []
        pid = nil
        offerAIPlan = false
        context = Context(
          goal: input, app: "Safari", buttons: [], history: [], installedApps: installedApps)
        status = "Review the fixed synthetic context, then choose Send."
        return
      }
    #endif
    pid = Desktop.running(target)?.processIdentifier
    buttons = []
    if action == nil || isClick {
      if let pid { buttons = Desktop.buttons(pid) }
    }
    if action == nil {
      if activeProviders.selectionSnapshot() == nil { showSettings = true }
      context = Context(
        goal: input, app: target, buttons: buttons.map { $0.0 }, history: Array(history.suffix(8)),
        installedApps: installedApps)
      if pid == nil {
        status = "Open " + target + " before using shortcuts. You can still plan with AI."
      } else if !AXIsProcessTrusted() {
        status =
          "Plan with AI to send the reviewed context. Opening apps does not need Accessibility."
      } else {
        status =
          buttons.isEmpty
          ? "No buttons found. You can still review the context and plan with AI."
          : "Check labels for private data before sending."
      }
    } else if case .search = action {
      status = "Review the query and destination URL. Approval sends it to Google in Safari."
    } else {
      status = "Local suggestion · no network request"
    }
  }
  func approveSequenceStep() {
    guard !busy, let plan = sequence, let step = plan.current else { return }
    run {
      let isSearch = isSearchStep(step)
      if let refusal = privacyRefusal(for: step, target: isSearch ? "Safari" : target) {
        status = "Refused: " + refusal
        return
      }
      status = isSearch ? "Sending search to Google in Safari…" : "Running " + step.description + "…"
      try await Desktop.perform(
        step, target: isSearch ? "Safari" : target, pid: pid, expected: nil)
      var next = plan
      try next.advance(after: step)
      if case .open(let name) = step { target = name }
      if isSearch { target = "Safari" }
      history.append(isSearch ? "Web search" : step.description)
      pid = Desktop.running(target)?.processIdentifier
      buttons = []
      sequence = next
      if let upcoming = next.current {
        let prefix = isSearch ? "Google search sent in Safari. " : ""
        status =
          prefix
          + sequenceStatus(
            for: upcoming, index: next.index, count: next.steps.count,
            canBatch: canRunRemainingSteps(next))
        NSApp.windows.first(where: { $0.title.hasPrefix("Windwake") })?.makeKeyAndOrderFront(nil)
        NSApp.activate()
      } else {
        status =
          isSearch
          ? "Google search sent in Safari. Sequence complete · all \(next.steps.count) steps approved."
          : "Sequence complete · all \(next.steps.count) steps approved."
      }
    }
  }
  func runRemainingSteps() {
    guard !busy, !batchRunning, let initial = sequence, canRunRemainingSteps(initial) else {
      return
    }
    if voiceToken != nil { cancelVoice() }
    busy = true
    batchRunning = true
    stopRequested = false
    Task {
      defer {
        batchRunning = false
        stopRequested = false
        busy = false
      }
      var plan = initial
      while !stopRequested, let step = plan.current {
        guard case .open = step else {
          status = "Only app launches can run in a batch. Approve this step individually."
          return
        }
        status = "Running " + step.description + "…"
        let previousTarget = target
        let previousPid = pid
        let previousButtons = buttons
        let previousHistory = history
        if let refusal = privacyRefusal(for: step, target: previousTarget) {
          status = "Refused: " + refusal
          sequence = plan
          return
        }
        do {
          try await Desktop.perform(step, target: previousTarget, pid: previousPid, expected: nil)
          var next = plan
          try next.recordLaunch(step)
          history.append(step.description)
          if case .open(let name) = step { target = name }
          pid = Desktop.running(target)?.processIdentifier
          buttons = []
          sequence = next
          plan = next
        } catch {
          sequence = plan
          target = previousTarget
          pid = previousPid
          buttons = previousButtons
          history = previousHistory
          status = error.localizedDescription
          return
        }
        guard let upcoming = plan.current else {
          status = "Sequence complete · all \(plan.steps.count) steps approved."
          return
        }
        if stopRequested {
          status =
            "Stopped · step \(plan.index + 1) of \(plan.steps.count): \(upcoming.description) is next."
          return
        }
        status =
          "Step \(plan.index + 1) of \(plan.steps.count): \(upcoming.description). Next launch in 2 seconds. Choose Stop to pause."
        NSApp.windows.first(where: { $0.title.hasPrefix("Windwake") })?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        for _ in 0..<40 {
          if stopRequested { break }
          try? await Task.sleep(for: .milliseconds(50))
        }
        if stopRequested {
          status =
            "Stopped · step \(plan.index + 1) of \(plan.steps.count): \(upcoming.description) is next."
          return
        }
      }
      if stopRequested, let current = sequence, let upcoming = current.current {
        status =
          "Stopped · step \(current.index + 1) of \(current.steps.count): \(upcoming.description) is next."
      }
    }
  }
  var isClick: Bool { if case .click = action { true } else { false } }
  @ViewBuilder func searchReview(_ query: String) -> some View {
    ScrollView([.horizontal, .vertical]) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Query").font(.caption.bold()).foregroundStyle(.secondary)
        Text(query)
          .textSelection(.enabled)
          .fixedSize(horizontal: true, vertical: false)
        Text("Google search URL").font(.caption.bold()).foregroundStyle(.secondary)
        if let url = try? WebSearch.url(for: query) {
          Text(url.absoluteString)
            .font(.system(.caption, design: .monospaced))
            .textSelection(.enabled)
            .fixedSize(horizontal: true, vertical: false)
        } else {
          Text("No valid Google search URL for this query.")
            .font(.caption).foregroundStyle(.red)
        }
      }.frame(maxWidth: .infinity, alignment: .leading)
    }.frame(height: 96).padding(8)
      .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    Text(
      "Warning: Approve and run once sends this query to Google in Safari. No search is sent before approval."
    ).font(.callout).fontWeight(.semibold).foregroundStyle(.orange).textSelection(.enabled)
  }
  func checklistSummary(_ action: Action) -> String {
    guard case .search(let query) = action else { return action.description }
    let compact = query.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    let limit = 36
    let preview = compact.count > limit ? String(compact.prefix(limit - 1)) + "…" : compact
    return "Search “" + preview + "”"
  }
  func canRunRemainingSteps(_ plan: SequencePlan) -> Bool {
    let remaining = plan.steps.dropFirst(plan.index)
    guard remaining.count >= 2, plan.canRunRemainingLaunches else { return false }
    return remaining.allSatisfy { action in
      guard case .open(let app) = action else { return false }
      return Self.builtInApps.contains(app)
    }
  }
  private func shouldExplainManualLaunches(_ plan: SequencePlan) -> Bool {
    let remaining = Array(plan.steps.dropFirst(plan.index))
    guard remaining.count >= 2 else { return false }
    var hasInstalledApp = false
    for action in remaining {
      guard case .open(let app) = action else { return false }
      if !Self.builtInApps.contains(app) { hasInstalledApp = true }
    }
    return hasInstalledApp
  }
  private func canSaveWorkflow(_ plan: SequencePlan) -> Bool {
    guard plan.index == 0, Self.builtInApps.contains(target) else { return false }
    return plan.steps.allSatisfy { action in
      if case .open(let app) = action { return Self.builtInApps.contains(app) }
      return true
    }
  }
  private func manualApprovalNote(_ message: String) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: "hand.raised")
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(Color.white.opacity(0.45))
        .padding(.top, 1)
      Text(message)
        .font(.system(size: 11))
        .foregroundStyle(Color.white.opacity(0.56))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  func isSearchStep(_ action: Action) -> Bool {
    if case .search = action { return true }
    return false
  }
  func sequenceStatus(
    for step: Action, index: Int, count: Int, canBatch: Bool
  ) -> String {
    let summary = checklistSummary(step)
    if case .search = step {
      return
        "Step \(index + 1) of \(count): \(summary). Review the query and exact Google URL. Approval sends the search to Google in Safari."
    }
    return canBatch
      ? "Step \(index + 1) of \(count): \(summary). Approve this step individually, or choose Run remaining steps to launch the rest."
      : "Step \(index + 1) of \(count): \(summary). Approve this step to continue."
  }
  func run(_ operation: @escaping @MainActor () async throws -> Void) {
    if voiceToken != nil { cancelVoice() }
    busy = true
    Task {
      defer { busy = false }
      do { try await operation() } catch { status = error.localizedDescription }
    }
  }
}

#if DEBUG
  import Foundation
  import OpenfallCore

  @MainActor extension Panel {
    func checkVoice(_ path: String) async {
      let url = URL(fileURLWithPath: path)
      let model =
        voice.selectedModelID ?? (self.model?.speech ?? .shared).selectedModelID
        ?? LocalSpeechService.defaultModelID
      guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else {
        voiceFail("missing synthesized audio file at '\(path)'")
      }
      guard
        await voiceWait(160, interval: 50, until: {
          goal.isEmpty && sequence == nil && action == nil && context == nil
            && history.isEmpty && target == "Safari" && !busy && !voice.isActive
            && percentage == nil && tokens == 0 && Desktop.testSearchURL == nil
            && Smoke.frames["Preview next step"] != nil
        })
      else { voiceFail("initial state was not ready") }
      try? await Task.sleep(for: .milliseconds(300))

      guard !busy, !voice.isActive, goal.isEmpty, sequence == nil, action == nil,
        context == nil, history.isEmpty, target == "Safari", tokens == 0,
        Desktop.testSearchURL == nil
      else { voiceFail("initial state changed before testFile") }

      guard startVoiceTestFile(url) else {
        voiceFail("testFile did not start")
      }
      var previewReady = false
      for _ in 0..<900 {
        if voiceToken == nil, !busy, goal == "open Calculator",
          action == .open("Calculator"), sequence == nil, context == nil,
          history.isEmpty, target == "Safari", percentage == nil, aiSource == nil,
          tokens == 0, Desktop.testSearchURL == nil,
          status == "Local suggestion · no network request"
        {
          previewReady = true
          break
        }
        if voiceToken != nil, !voice.isActive, !voice.message.isEmpty {
          voiceFail("testFile failed: \(voice.message)")
        }
        try? await Task.sleep(for: .milliseconds(100))
      }
      guard previewReady else {
        voiceFail(
          "testFile did not preview Open Calculator locally · goal: '\(goal)' · action: \(String(describing: action))"
        )
      }
      try? await Task.sleep(for: .milliseconds(500))

      guard goal == "open Calculator", action == .open("Calculator"),
        sequence == nil, context == nil, history.isEmpty, target == "Safari",
        percentage == nil, aiSource == nil, tokens == 0, !busy,
        Desktop.testSearchURL == nil
      else { voiceFail("voice preview changed or ran without approval") }

      print(
        "PASS voice (\(model)) → local transcript preview Open Calculator → no execution or network request"
      )
      exit(0)
    }

    private func voiceWait(
      _ ticks: Int, interval: Int = 100, until condition: @MainActor () -> Bool
    ) async -> Bool {
      for _ in 0..<ticks {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(interval))
      }
      return condition()
    }

    private func voiceFail(_ reason: String) -> Never {
      print("Voice check failed: \(reason) · status: \(status) · voice: \(voice.message)")
      exit(1)
    }
  }
#endif
