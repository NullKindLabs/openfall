import OpenfallCore
import SwiftUI

enum SettingsPage: String, CaseIterable {
  case general = "General"
  case voice = "Voice"
  case ai = "AI"
  case permissions = "Permissions"
}

/// The standard settings window, ⌘,.
struct SettingsView: View {
  @Bindable var model: AppModel

  var body: some View {
    TabView(selection: $model.settingsPage) {
      Tab(SettingsPage.general.rawValue, systemImage: "gearshape", value: .general) { SettingsForm(model: model, page: .general) }
      Tab(SettingsPage.voice.rawValue, systemImage: "waveform", value: .voice) { SettingsForm(model: model, page: .voice) }
      Tab(SettingsPage.ai.rawValue, systemImage: "sparkle", value: .ai) { SettingsForm(model: model, page: .ai) }
      Tab(SettingsPage.permissions.rawValue, systemImage: "hand.raised", value: .permissions) { SettingsForm(model: model, page: .permissions) }
    }
    .frame(width: 560)
    .tint(Look.falls)
    .onAppear { model.checkPermissions() }
  }
}

struct SettingsForm: View {
  @Bindable var model: AppModel
  let page: SettingsPage
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    Form {
      switch page {
      case .general: general
      case .voice: voice
      case .ai: ai
      case .permissions: permissions
      }
    }
    .formStyle(.grouped)
    .fixedSize(horizontal: false, vertical: true)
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
          ? "Another app already uses ⌥Space."
          : "Works over any app. The bar stays until you dismiss it.",
        $bar.usesHotKey)
      toggle(
        "Find my sites in the browser history",
        "“Open my dashboard” is matched on this Mac. For longer tasks the closest page names and addresses go to your AI provider.",
        $visited.isUsed)
    }
    Section {
      LabeledContent {
        Button("Open") { openWindow(id: "steps") }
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
        "Keeps the microphone on while Windwake runs. Anything without the name is thrown away.",
        $bar.listensForName)
      toggle(
        "Wait longer before starting",
        bar.isPatient
          ? "Patient mode is on: Windwake waits longer before starting so you can finish or correct a thought."
          : "Windwake starts soon after you pause. Turn this on if it cuts you off.",
        $bar.isPatient)
    } footer: {
      Text("While the bar is listening, talk nearby that sounds like a request can start one. Partial words are shown only as a draft and are never run until you finish. Dismiss hides the bar without stopping a task; Stop halts the task.")
        .foregroundStyle(.secondary)
    }
    SpeechSettingsSection(service: model.speech)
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
              .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 170)
            if model.providers.hasSavedKey, model.providers.isKeySaved || model.providers.key.isEmpty {
              Button("Remove") { model.providers.forgetKey() }
            } else {
              Button("Save") { model.providers.saveKey() }.disabled(model.providers.key.isEmpty)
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
            .controlSize(.small)
          } label: {
            Text("Session access")
            Text("Cancels active OpenCode requests and removes the key from memory and Keychain.")
          }
        }
      } else {
        ChatGPTConnectionView(providers: model.providers)
      }
    } footer: {
      if model.providers.provider == .go {
        Text("Go is designed for coding workflows. Check your plan’s balance fallback setting.")
          .foregroundStyle(.secondary)
      } else if model.providers.provider == .console {
        Text("Console requests use paid credits.")
          .foregroundStyle(.secondary)
      }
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
          .disabled(model.providers.selectionSnapshot() == nil || model.providers.isTesting)
        }
      } label: {
        Text(model.providers.activeSourceLabel)
        Text(testStatusDetail)
      }
      LabeledContent("Tokens this session", value: model.tokens.formatted())
    }
  }

  private var providerSummary: String {
    switch model.providers.provider {
    case .go: "Uses your OpenCode Go plan."
    case .console: "Each request uses paid credits."
    case .chatGPT: "Optional ChatGPT plan usage via browser sign-in."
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
    } footer: {
      Text("Password fields, password managers, terminals and System Settings stay off limits either way.")
        .foregroundStyle(.secondary)
    }
    Section {
      LabeledContent {
        if model.canControl { Status(isGood: true, text: "Allowed") } else {
          Button("Allow…") { model.allowControl() }
        }
      } label: {
        Text("Accessibility")
        Text("Lets Windwake read and use your apps.")
      }
      LabeledContent {
        if model.microphone == .authorized { Status(isGood: true, text: "Allowed") } else {
          Button("Allow…") { model.allowMicrophone() }
        }
      } label: {
        Text("Microphone")
        Text("Used while the bar listens.")
      }
    }
    if model.capture.activeSessionID != nil {
      CaptureSettingsSection(
        capture: model.capture,
        providers: model.providers,
        activeSessionID: model.capture.activeSessionID,
        candidateSessionApps: model.capture.candidateVisualSessionApps,
        onGrantSession: { apps in
          model.capture.grantConsentForActiveSession(
            approvedApps: apps,
            sessionID: model.capture.activeSessionID,
            approveCurrentDisplay: {
              if case .display = model.capture.policy.target { return true }
              return false
            }()
          )
        },
        onRevokeSessionApp: { app in
          _ = model.capture.revokeSessionApp(app, sessionID: model.capture.activeSessionID)
        }
      )
    } else {
      CaptureSettingsSection(capture: model.capture, providers: model.providers)
    }
  }
}

private struct Status: View {
  let isGood: Bool
  let text: String
  var body: some View {
    Label(text, systemImage: isGood ? "checkmark" : "exclamationmark.triangle")
      .foregroundStyle(isGood ? Look.moss : Look.amber)
  }
}
