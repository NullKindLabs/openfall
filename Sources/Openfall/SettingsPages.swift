import OpenfallCore
import SwiftUI

struct SettingsRow: Identifiable {
  let icon: String
  let title: String
  var detail = ""
  /// Other words this row should be found by.
  var words = ""
  var isWarning = false
  var control: AnyView
  var id: String { title }

  init(
    _ icon: String, _ title: String, _ detail: String = "", words: String = "",
    isWarning: Bool = false, @ViewBuilder control: () -> some View
  ) {
    self.icon = icon
    self.title = title
    self.detail = detail
    self.words = words
    self.isWarning = isWarning
    self.control = AnyView(control())
  }
}

struct SettingsGroup: Identifiable {
  let title: String
  var rows: [SettingsRow]
  var note = ""
  var id: String { title + (rows.first?.title ?? "") }
}

/// Every setting, once, so that pages and search show the same rows.
@MainActor struct SettingsRows {
  @Bindable var model: AppModel

  func matching(_ search: String) -> [SettingsGroup] {
    let wanted = search.lowercased().split(separator: " ")
    return [Page.general, .voice, .provider, .permissions].flatMap { page in
      groups(page).compactMap { group in
        let rows = group.rows.filter { row in
          let text = [page.rawValue, group.title, row.title, row.detail, row.words]
            .joined(separator: " ").lowercased()
          return wanted.allSatisfy { text.contains($0) }
        }
        return rows.isEmpty ? nil : SettingsGroup(title: page.rawValue, rows: rows)
      }
    }
  }

  func groups(_ page: Page) -> [SettingsGroup] {
    switch page {
    case .home, .activity: []
    case .general: general
    case .voice: voice
    case .provider: provider
    case .permissions: permissions
    }
  }

  private func toggle(_ name: String, _ value: Binding<Bool>) -> some View {
    Toggle(name, isOn: value).toggleStyle(.switch).labelsHidden().controlSize(.small)
  }

  private var general: [SettingsGroup] {
    let bar = model.bar
    return [
      SettingsGroup(
        title: "Request bar",
        rows: [
          SettingsRow(
            "keyboard", "Open the bar with ⌥Space",
            bar.usesHotKey && !bar.hotKeyWorks
              ? "Another app already uses ⌥Space." : "Works over any app. It stays until you close it.",
            words: "shortcut hotkey option", isWarning: bar.usesHotKey && !bar.hotKeyWorks
          ) { toggle("Open the bar with ⌥Space", Binding { bar.usesHotKey } set: { bar.usesHotKey = $0 }) },
          SettingsRow(
            "globe", "Find my sites in the browser history",
            "“Open my dashboard” is matched on this Mac. For longer tasks the closest page names and addresses go to your provider.",
            words: "privacy brave chrome"
          ) {
            toggle(
              "Find my sites in the browser history",
              Binding { model.visited.isUsed } set: { model.visited.isUsed = $0 })
          },
        ]),
      SettingsGroup(
        title: "More",
        rows: [
          SettingsRow(
            "list.number", "Step by step",
            "Preview and approve single steps, and save them as workflows.", words: "workflows sequence"
          ) { StepsButton() }
        ]),
    ]
  }

  private var voice: [SettingsGroup] {
    let bar = model.bar
    return [
      SettingsGroup(
        title: "Listening",
        rows: [
          SettingsRow(
            "ear", "Listen for “Hey Openfall”",
            "Keeps the microphone on while Openfall runs. Anything without the name is thrown away.",
            words: "wake word"
          ) {
            toggle(
              "Listen for Hey Openfall", Binding { bar.listensForName } set: { bar.listensForName = $0 })
          },
          SettingsRow(
            "waveform", "Speech model",
            bar.usesParakeet ? "Fast. English only." : "Many languages. A little slower.",
            words: "whisper parakeet language"
          ) {
            Picker("Speech model", selection: Binding { bar.usesParakeet } set: { bar.usesParakeet = $0 }) {
              Text("Parakeet").tag(true)
              Text("Whisper Turbo").tag(false)
            }
            .labelsHidden().fixedSize()
          },
          SettingsRow(
            "square.and.arrow.down", "Hex",
            AppModel.hasTranscriber
              ? "Turns speech into text on this Mac. Audio never leaves it."
              : "Not found in Applications. Voice needs it; typing works without.",
            words: "transcription", isWarning: !AppModel.hasTranscriber
          ) { Status(isGood: AppModel.hasTranscriber, text: AppModel.hasTranscriber ? "Installed" : "Missing") },
        ],
        note: "While the bar is listening, talk nearby that sounds like a request can start one. The microphone button silences it.")
    ]
  }

  private var provider: [SettingsGroup] {
    [
      SettingsGroup(
        title: "Account",
        rows: [
          SettingsRow(
            "cpu", "Provider",
            model.provider == .go
              ? "Uses your OpenCode Go plan." : "Each request uses paid credits.",
            words: "opencode go console change ai"
          ) {
            Picker("Provider", selection: $model.provider) {
              ForEach(Provider.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().fixedSize()
          },
          SettingsRow(
            "key", "OpenCode key",
            model.key.isEmpty
              ? "Tasks need a key."
              : model.isKeySaved ? "Saved in your Keychain." : "In use until Openfall quits. Save keeps it in your Keychain.",
            words: "api token password", isWarning: model.key.isEmpty
          ) {
            HStack(spacing: 8) {
              SecureField("Paste key", text: $model.key)
                .textFieldStyle(.roundedBorder).frame(width: 170)
              if model.hasSavedKey, model.isKeySaved || model.key.isEmpty {
                Button("Remove") { model.forgetKey() }.buttonStyle(QuietButton())
              } else {
                Button("Save") { model.saveKey() }.buttonStyle(QuietButton()).disabled(model.key.isEmpty)
              }
            }
          },
          SettingsRow(
            "network", "Connection",
            model.connection?.text ?? "Sends one small made-up task.", words: "test",
            isWarning: model.connection?.isGood == false
          ) {
            HStack(spacing: 10) {
              if model.connection?.isGood == true { Status(isGood: true, text: "Works") }
              Button(model.isTesting ? "Testing…" : "Test") { model.testConnection() }
                .buttonStyle(QuietButton()).disabled(model.key.isEmpty || model.isTesting)
            }
          },
        ]),
      SettingsGroup(
        title: "Model",
        rows: [
          SettingsRow("sparkle", "DeepSeek V4.1 Flash", "Chooses each step of a task.") { EmptyView() },
          SettingsRow("number", "Tokens this session") {
            Text(model.tokens.formatted())
              .font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Skin.text)
          },
        ]),
    ]
  }

  private var permissions: [SettingsGroup] {
    let isAllowed = model.microphone == .authorized
    return [
      SettingsGroup(
        title: "Popups",
        rows: [
          SettingsRow(
            "macwindow.badge.plus", "Ask before each new app or site",
            "Off: Openfall uses the apps and pages your request needs without asking.",
            words: "popup popups allow approval confirm"
          ) { toggle("Ask before each new app or site", $model.approvals.everyday) },
          SettingsRow(
            "exclamationmark.shield", "Ask before something serious",
            "Before paying, and before sending, deleting or running something you did not ask for.",
            words: "popup popups allow approval confirm send delete buy"
          ) {
            toggle(
              "Ask before something serious",
              Binding { model.approvals.serious || model.approvals.everyday } set: {
                model.approvals.serious = $0
              })
              .disabled(model.approvals.everyday)
          },
        ],
        note: "Password fields, password managers, terminals and System Settings stay off limits either way."),
      SettingsGroup(
        title: "Access",
        rows: [
          SettingsRow(
            "accessibility", "Accessibility", "Lets Openfall read and use your apps.",
            words: "control screen", isWarning: !model.canControl
          ) {
            if model.canControl { Status(isGood: true, text: "Allowed") } else {
              Button("Allow…") { model.allowControl() }.buttonStyle(QuietButton())
            }
          },
          SettingsRow(
            "mic", "Microphone", "Used while the bar listens.", isWarning: model.microphone == .denied
          ) {
            if isAllowed { Status(isGood: true, text: "Allowed") } else {
              Button("Allow…") { model.allowMicrophone() }.buttonStyle(QuietButton())
            }
          },
        ]),
    ]
  }
}

private struct StepsButton: View {
  @Environment(\.openWindow) private var openWindow
  var body: some View {
    Button("Open") { openWindow(id: "steps") }.buttonStyle(QuietButton())
  }
}

private struct Status: View {
  let isGood: Bool
  let text: String
  var body: some View {
    HStack(spacing: 6) {
      Circle().fill(isGood ? Skin.good : Skin.warn).frame(width: 6, height: 6)
      Text(text).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Skin.quiet)
    }
  }
}

struct SettingsPage: View {
  let title: String
  let groups: [SettingsGroup]

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageTitle(text: title) {}
      if groups.isEmpty {
        Text("No setting matches.")
          .font(.system(size: 13)).foregroundStyle(Skin.quiet)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 24) {
            ForEach(groups) { group in
              VStack(alignment: .leading, spacing: 9) {
                Text(group.title)
                  .font(.system(size: 13, weight: .semibold)).foregroundStyle(Skin.quiet)
                  .padding(.leading, 14)
                VStack(spacing: 0) {
                  ForEach(group.rows) { row in
                    if row.id != group.rows.first?.id {
                      Rectangle().fill(Skin.line).frame(height: 1)
                    }
                    line(row)
                  }
                }
                .background(Skin.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                  RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Skin.line)
                }
                if !group.note.isEmpty {
                  Text(group.note)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.42))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                }
              }
            }
          }
          .padding(22)
          .frame(maxWidth: 760)
          .frame(maxWidth: .infinity)
        }
      }
    }
  }

  private func line(_ row: SettingsRow) -> some View {
    HStack(spacing: 14) {
      Image(systemName: row.icon)
        .font(.system(size: 14.5))
        .foregroundStyle(row.isWarning ? Skin.warn : Skin.quiet)
        .frame(width: 20)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(row.title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Skin.text)
        if !row.detail.isEmpty {
          Text(row.detail)
            .font(.system(size: 12)).foregroundStyle(row.isWarning ? Skin.warn : Skin.quiet)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 16)
      row.control
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 11)
    .frame(minHeight: 48)
  }
}
