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
        "Listen for “Hey Openfall”",
        "Keeps the microphone on while Openfall runs. Anything without the name is thrown away.",
        $bar.listensForName)
      toggle(
        "Wait longer before starting",
        "Openfall starts soon after you stop talking. Turn this on if it cuts you off.", $bar.isPatient)
    } footer: {
      Text("While the bar is listening, talk nearby that sounds like a request can start one. The microphone button silences it.")
        .foregroundStyle(.secondary)
    }
    Section {
      Picker(selection: $bar.usesParakeet) {
        Text("Parakeet").tag(true)
        Text("Whisper Turbo").tag(false)
      } label: {
        Text("Speech model")
        Text(bar.usesParakeet ? "Fast. English only." : "Many languages. A little slower.")
      }
      LabeledContent {
        Status(isGood: AppModel.hasTranscriber, text: AppModel.hasTranscriber ? "Installed" : "Missing")
      } label: {
        Text("Hex")
        Text(
          AppModel.hasTranscriber
            ? "Turns speech into text on this Mac. Audio never leaves it."
            : "Not found in Applications. Voice needs it; typing works without.")
      }
    }
  }

  @ViewBuilder private var ai: some View {
    Section {
      Picker(selection: $model.provider) {
        ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      } label: {
        Text("Provider")
        Text(model.provider == .go ? "Uses your OpenCode Go plan." : "Each request uses paid credits.")
      }
      LabeledContent {
        HStack(spacing: 8) {
          SecureField("OpenCode key", text: $model.key, prompt: Text("Paste key"))
            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 170)
          if model.hasSavedKey, model.isKeySaved || model.key.isEmpty {
            Button("Remove") { model.forgetKey() }
          } else {
            Button("Save") { model.saveKey() }.disabled(model.key.isEmpty)
          }
        }
      } label: {
        Text("OpenCode key")
        Text(
          model.key.isEmpty
            ? "Tasks need a key."
            : model.isKeySaved
              ? "Saved in your Keychain." : "In use until Openfall quits. Save keeps it in your Keychain.")
      }
      LabeledContent {
        HStack(spacing: 10) {
          if model.connection?.isGood == true { Status(isGood: true, text: "Works") }
          Button(model.isTesting ? "Testing…" : "Test") { model.testConnection() }
            .disabled(model.key.isEmpty || model.isTesting)
        }
      } label: {
        Text("Connection")
        Text(model.connection?.text ?? "Sends one small made-up task.")
      }
    }
    Section {
      LabeledContent("Model", value: "DeepSeek V4.1 Flash")
      LabeledContent("Tokens this session", value: model.tokens.formatted())
    }
  }

  @ViewBuilder private var permissions: some View {
    Section {
      toggle(
        "Ask before each new app or site",
        "When off, Openfall uses the apps and pages your request needs without asking.",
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
        Text("Lets Openfall read and use your apps.")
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
