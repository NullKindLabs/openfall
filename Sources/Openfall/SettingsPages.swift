import OpenfallCore
import SwiftUI

enum SettingsPage: String, CaseIterable {
  case general = "General"
  case voice = "Voice"
  case ai = "AI"
  case control = "Control"
  case privacy = "Privacy"
  case memory = "Memory"
  case permissions = "Permissions"
}

/// The standard settings window, ⌘,.
/// All seven tabs share the Windwake Airflow backdrop and Ice accent, and resize cleanly
/// without clipping tall forms.
struct SettingsView: View {
  @Bindable var model: AppModel

  var body: some View {
    TabView(selection: $model.settingsPage) {
      Tab(SettingsPage.general.rawValue, systemImage: "gearshape", value: .general) {
        SettingsForm(model: model, page: .general)
      }
      Tab(SettingsPage.voice.rawValue, systemImage: "waveform", value: .voice) {
        SettingsForm(model: model, page: .voice)
      }
      Tab(SettingsPage.ai.rawValue, systemImage: "sparkle", value: .ai) {
        SettingsForm(model: model, page: .ai)
      }
      Tab(SettingsPage.control.rawValue, systemImage: "cursorarrow.rays", value: .control) {
        SettingsForm(model: model, page: .control)
      }
      Tab(SettingsPage.privacy.rawValue, systemImage: "hand.raised", value: .privacy) {
        SettingsForm(model: model, page: .privacy)
      }
      Tab(SettingsPage.memory.rawValue, systemImage: "brain", value: .memory) {
        SettingsForm(model: model, page: .memory)
      }
      Tab(SettingsPage.permissions.rawValue, systemImage: "lock.shield", value: .permissions) {
        SettingsForm(model: model, page: .permissions)
      }
    }
    .frame(
      minWidth: 680, idealWidth: 740, maxWidth: 960,
      minHeight: 560, idealHeight: 680, maxHeight: 920
    )
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onAppear {
      model.checkPermissions()
      model.refreshWorkspaceState()
      model.privacy.refreshIndicator(
        captureStatus: model.capture.status, isListening: model.bar.isAnswering)
    }
  }
}

struct SettingsForm: View {
  @Bindable var model: AppModel
  let page: SettingsPage
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Group {
      switch page {
      case .privacy:
        PrivacyCenterView(privacy: model.privacy, capture: model.capture, workspace: model.workspace)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .memory:
        MemorySettingsView(memory: model.memory, privacy: model.privacy)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      case .general, .voice, .ai, .control, .permissions:
        Form {
          switch page {
          case .general: general
          case .voice: voice
          case .ai: ai
          case .control: control
          case .permissions: permissions
          case .privacy, .memory: EmptyView()
          }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AirflowBackdrop() }
      }
    }
    .tint(Look.falls)
  }

  private func toggle(_ title: String, _ detail: String, _ value: Binding<Bool>) -> some View {
    Toggle(isOn: value) {
      Text(title)
      Text(detail)
    }
  }

  @ViewBuilder private var general: some View {
    @Bindable var bar = model.bar
    @Bindable var visited = model.visited
    Section {
      toggle(
        "Open the bar with ⌥Space",
        bar.usesHotKey && !bar.hotKeyWorks
          ? "Another app already uses ⌥Space." : "Works over any app. The bar stays until you close it.",
        $bar.usesHotKey)
      toggle(
        "Find my sites in the browser history",
        "“Open my dashboard” is matched on this Mac. For longer tasks the closest page names and addresses go to your AI provider.",
        $visited.isUsed)
    }
    Section {
      LabeledContent {
        Button("Open") { openWindow(id: "steps") }
          .buttonStyle(WordButton())
      } label: {
        Text("Step by step")
        Text("Preview and approve single steps, and save them as workflows.")
      }
    }
  }

  @ViewBuilder private var voice: some View {
    @Bindable var bar = model.bar
    Section {
      toggle(
        "Listen for “Hey Windwake”",
        "Keeps the microphone on while Windwake runs. Custom wake phrases and the built-in name are matched locally.",
        $bar.listensForName)
      toggle(
        "Wait longer before starting",
        "Windwake starts soon after you stop talking. Turn this on if it cuts you off.", $bar.isPatient)
    } footer: {
      Text("While the bar is listening, talk nearby that sounds like a request can start one. The microphone button silences it.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
    SpeechSettingsSection(service: model.speech)
      .onChange(of: bar.listensForName) { _, isOn in
        if isOn { model.prepareVoiceIfNeeded() }
      }
  }

  @ViewBuilder private var ai: some View {
    @Bindable var providers = model.providers
    Section {
      Picker(selection: $providers.provider) {
        ForEach(Provider.allCases) { Text($0.rawValue).tag($0) }
      } label: {
        Text("Provider")
        Text(providerSummary)
      }
      if model.providers.provider.isOpenCode {
        LabeledContent {
          HStack(spacing: 8) {
            SecureField("OpenCode key", text: $providers.key, prompt: Text("Paste key"))
              .labelsHidden()
              .textFieldStyle(.roundedBorder)
              .frame(minWidth: 160, maxWidth: 220)
            if model.providers.hasSavedKey, model.providers.isKeySaved || model.providers.key.isEmpty {
              Button("Remove") { model.providers.forgetKey() }
                .buttonStyle(WordButton(isDestructive: true))
            } else {
              Button("Save") { model.providers.saveKey() }
                .buttonStyle(WordButton(isMain: true))
                .disabled(model.providers.key.isEmpty)
            }
          }
        } label: {
          Text("OpenCode key")
          Text(
            model.providers.key.isEmpty
              ? "Tasks need a key. Opening apps and sites works without one."
              : model.providers.isKeySaved
                ? "Saved in your Keychain."
                : "In use until Windwake quits. Save keeps it in your Keychain.")
        }
        if !model.providers.key.isEmpty {
          LabeledContent {
            Button("Clear session key", role: .destructive) {
              model.providers.clearOpenCodeSessionKey()
            }
            .buttonStyle(WordButton(isDestructive: true))
          } label: {
            Text("Session access")
            Text("Cancels active OpenCode requests and removes the key from memory and Keychain.")
          }
        }
      } else if model.providers.provider == .chatGPT {
        ChatGPTConnectionView(providers: model.providers)
      } else {
        ProviderAccountFields(providers: model.providers)
      }
    } footer: {
      Text(providerFooter)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }

    Section("Model") {
      ModelPickerView(
        providers: model.providers,
        isTaskRunning: model.agent.loop.state.isActive
      )
    }

    Section("Connection test") {
      LabeledContent {
        HStack(spacing: 10) {
          if let conn = model.providers.connection {
            Status(isGood: conn.isGood, text: conn.isGood ? "Ready" : "Needs attention")
          }
          Button(model.providers.isTesting ? "Testing…" : "Test") {
            model.providers.testConnection()
          }
          .buttonStyle(WordButton(isMain: model.providers.connection == nil))
          .disabled(model.providers.selectionSnapshot() == nil || model.providers.isTesting)
        }
      } label: {
        Text(model.providers.activeSourceLabel)
        Text(testStatusDetail)
          .fixedSize(horizontal: false, vertical: true)
      }
      LabeledContent("Tokens this session", value: model.tokens.formatted())
    }

    ProviderEgressRoutingView(providers: model.providers)
    ProviderBudgetView(providers: model.providers)
    ProviderFallbackView(providers: model.providers)
    ProviderLocalModelsView(providers: model.providers)
  }

  private var providerSummary: String {
    switch model.providers.provider {
    case .go: "Uses your OpenCode Go plan."
    case .console: "Each request uses paid credits."
    case .chatGPT: "Optional ChatGPT plan usage via browser sign-in."
    case .openAI, .anthropic, .gemini, .openRouter, .groq, .mistral, .deepSeek:
      "\(model.providers.provider.planLabel) for \(model.providers.provider.shortName)."
    case .customEndpoint:
      "Self-hosted OpenAI-compatible endpoint. HTTPS required; loopback may use HTTP."
    case .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      "Local loopback provider on this Mac. Requests do not leave the machine."
    }
  }

  private var providerFooter: String {
    switch model.providers.provider {
    case .go:
      "Go is designed for coding workflows. Check your plan’s balance fallback setting."
    case .console:
      "Console requests use paid credits."
    case .chatGPT:
      "Optional ChatGPT plan usage via browser sign-in."
    case .openAI, .anthropic, .gemini, .openRouter, .groq, .mistral, .deepSeek:
      "Requests go directly to \(model.providers.provider.shortName) using the selected account and key."
    case .customEndpoint:
      "Only explicitly configured HTTPS endpoints are allowed; plain HTTP is limited to loopback."
    case .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      "Only 127.0.0.1, localhost, or [::1] endpoints are allowed for local providers."
    }
  }

  private var testStatusDetail: String {
    if let result = model.providers.testResult {
      if let detail = result.detail, !detail.isEmpty {
        return "\(result.summary). \(detail)"
      }
      return result.summary
    }
    if let conn = model.providers.connection { return conn.text }
    return "Sends one small made-up TextEdit task to check auth and action JSON format. May use plan allowance or credits."
  }

  @ViewBuilder private var control: some View {
    ControlSettingsSection(agent: model.agent)
  }

  @ViewBuilder private var permissions: some View {
    Section {
      toggle(
        "Ask before each new app or site",
        "When off, Windwake uses the apps and pages your request needs without asking.",
        $model.approvals.everyday)
      toggle(
        "Ask before something serious",
        "Before paying, and before sending, deleting or running something you did not ask for.",
        Binding { model.approvals.serious || model.approvals.everyday } set: { model.approvals.serious = $0 })
        .disabled(model.approvals.everyday)
      toggle(
        "Ask before guarded pointer drags and unnamed spots",
        "Grid clicks, dwell clicks and drags still verify the app, window and control first. Password fields and blocked apps are always refused.",
        Binding(
          get: { model.approvals.everyday || !model.approvals.pointer },
          set: { model.approvals.pointer = !$0 }))
        .disabled(model.approvals.everyday)
    } footer: {
      Text("Password fields, password managers, terminals and System Settings stay off limits either way.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
    Section {
      Toggle(
        "Allow calendar event triggers",
        isOn: Binding(
          get: { model.systemBridges.calendarOptIn },
          set: { model.systemBridges.calendarOptIn = $0 }))
        .accessibilityLabel("Allow calendar event triggers")
        .accessibilityHint("Requests calendar access only when you turn this on.")
      Text(model.systemBridges.calendarStatus)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
      Toggle(
        "Show system notifications for automations",
        isOn: Binding(
          get: { model.systemBridges.notificationsOptIn },
          set: { model.systemBridges.notificationsOptIn = $0 }))
        .accessibilityLabel("Show system notifications for automations")
        .accessibilityHint("Requests notification permission only when you turn this on.")
      Text(model.systemBridges.notificationStatus)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    } header: {
      Text("Automations")
    } footer: {
      Text("Calendar access is off until you turn it on here; events are read only while Automations → Triggers is on and an enabled workflow uses a calendar trigger. Clipboard triggers stay opt-in per workflow and observe only the change counter. Approvals still apply to every sensitive unattended step.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
    Section {
      LabeledContent {
        if model.canControl { Status(isGood: true, text: "Allowed") } else {
          Button("Allow…") { model.allowControl() }
            .buttonStyle(WordButton(isMain: true))
        }
      } label: {
        Text("Accessibility")
        Text("Lets Windwake read and use your apps.")
      }
      LabeledContent {
        if model.microphone == .authorized { Status(isGood: true, text: "Allowed") } else {
          Button("Allow…") { model.allowMicrophone() }
            .buttonStyle(WordButton(isMain: true))
        }
      } label: {
        Text("Microphone")
        Text("Used while the bar listens.")
      }
    }
    CaptureSettingsSection(capture: model.capture, providers: model.providers)
  }
}

private struct Status: View {
  let isGood: Bool
  let text: String
  var body: some View {
    Label(text, systemImage: isGood ? "checkmark" : "exclamationmark.triangle")
      .font(Look.ours(12, .medium))
      .foregroundStyle(isGood ? Look.moss : Look.amber)
  }
}
