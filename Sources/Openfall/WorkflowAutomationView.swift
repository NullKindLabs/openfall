import OpenfallCore
import SwiftUI

// MARK: - Drafts used by the editors

private enum WorkflowActionDraftKind: String, CaseIterable, Identifiable, Hashable {
  case openApp, search, openURL, shortcut, scroll, click, type
  var id: String { rawValue }
  var title: String {
    switch self {
    case .openApp: return "Open app"
    case .search: return "Search the web"
    case .openURL: return "Open web address"
    case .shortcut: return "Shortcut"
    case .scroll: return "Scroll"
    case .click: return "Click control"
    case .type: return "Type in field"
    }
  }
}

private struct WorkflowActionDraft: Identifiable, Equatable {
  let id = UUID()
  var kind: WorkflowActionDraftKind
  var text: String
  var label: String
  var controlKindRaw: String
  var value: String
  var submit: Bool

  init(kind: WorkflowActionDraftKind) {
    self.kind = kind
    text = kind == .openApp ? "Safari" : kind == .search ? "" : kind == .shortcut ? "reload" : kind == .scroll ? "down" : ""
    label = ""
    controlKindRaw = ""
    value = ""
    submit = false
  }

  init(_ action: WorkflowAction) {
    switch action {
    case .openApp(let app):
      kind = .openApp
      text = app
      label = ""
      controlKindRaw = ""
      value = ""
      submit = false
    case .search(let query):
      kind = .search
      text = query
      label = ""
      controlKindRaw = ""
      value = ""
      submit = false
    case .openURL(let url):
      kind = .openURL
      text = url.absoluteString
      label = ""
      controlKindRaw = ""
      value = ""
      submit = false
    case .shortcut(let name):
      kind = .shortcut
      text = name
      label = ""
      controlKindRaw = ""
      value = ""
      submit = false
    case .scroll(let direction):
      kind = .scroll
      text = direction
      label = ""
      controlKindRaw = ""
      value = ""
      submit = false
    case .click(let labelValue, let controlKind):
      kind = .click
      text = ""
      label = labelValue
      controlKindRaw = controlKind?.rawValue ?? ""
      value = ""
      submit = false
    case .type(let labelValue, let controlKind, let valueValue, let submitValue):
      kind = .type
      text = ""
      label = labelValue
      controlKindRaw = controlKind?.rawValue ?? ""
      value = valueValue
      submit = submitValue
    }
  }

  static func controlKind(from raw: String) -> ScreenControl.Kind? {
    switch raw {
    case "button": return .button
    case "link": return .link
    case "field": return .field
    case "area": return .area
    case "checkbox": return .checkbox
    case "radio": return .radio
    case "menu": return .menu
    case "tab": return .tab
    case "item": return .item
    default: return nil
    }
  }

  func action() throws -> WorkflowAction {
    let fieldKind = Self.controlKind(from: controlKindRaw)
    switch kind {
    case .openApp:
      return .openApp(text)
    case .search:
      return .search(text)
    case .openURL:
      guard let url = URL(string: text) else {
        throw Problem("Enter a valid web address.")
      }
      return .openURL(url)
    case .shortcut:
      return .shortcut(text)
    case .scroll:
      return .scroll(text)
    case .click:
      return .click(label: label, kind: fieldKind)
    case .type:
      return .type(label: label, kind: fieldKind, value: value, submit: submit)
    }
  }
}

private struct WorkflowDraft: Equatable {
  var id: UUID
  var createdAt: Date
  var originalTrust: WorkflowTrust
  var name: String
  var target: String
  var actions: [WorkflowActionDraft]
  var parameters: [WorkflowParameter]
  var voiceAliasesText: String
  var triggers: [WorkflowTrigger]
  var notifications: WorkflowNotificationPreference
  var isEnabled: Bool

  init(_ workflow: WorkflowDefinition?) {
    if let workflow {
      id = workflow.id
      createdAt = workflow.createdAt
      originalTrust = workflow.trust
      name = workflow.name
      target = workflow.target
      actions = workflow.actions.map(WorkflowActionDraft.init)
      parameters = workflow.parameters
      voiceAliasesText = workflow.voiceAliases.joined(separator: ", ")
      triggers = workflow.triggers
      notifications = workflow.notifications
      isEnabled = workflow.isEnabled
    } else {
      id = UUID()
      createdAt = Date()
      originalTrust = .local
      name = ""
      target = "Safari"
      actions = [WorkflowActionDraft(kind: .openApp)]
      parameters = []
      voiceAliasesText = ""
      triggers = []
      notifications = .onFailure
      isEnabled = true
    }
  }

  func buildWorkflow(now: Date = Date()) throws -> WorkflowDefinition {
    let builtActions = try actions.map { try $0.action() }
    let aliases = voiceAliasesText.split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    return try WorkflowDefinition(
      id: id, name: name, target: target, actions: builtActions, parameters: parameters,
      voiceAliases: aliases, triggers: triggers, notifications: notifications,
      isEnabled: isEnabled, trust: originalTrust, createdAt: createdAt, updatedAt: now
    ).validated()
  }
}

private func parseCommaList(_ text: String) -> [String] {
  text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { !$0.isEmpty }
}

// MARK: - Local Airflow helpers

private struct AutomationCard<Content: View>: View {
  let title: String?
  let symbol: String?
  @ViewBuilder let content: () -> Content

  init(_ title: String? = nil, symbol: String? = nil, @ViewBuilder content: @escaping () -> Content) {
    self.title = title
    self.symbol = symbol
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let title {
        Group {
          if let symbol {
            Label(title.uppercased(), systemImage: symbol)
          } else {
            Text(title.uppercased())
          }
        }
        .font(Look.ours(11, .semibold))
        .foregroundStyle(Look.quiet)
        .accessibilityAddTraits(.isHeader)
      }
      content()
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.surface.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
  }
}

private struct AutomationBanner: View {
  let text: String
  let symbol: String
  let tint: Color

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol)
        .font(Look.ours(12, .semibold))
        .foregroundStyle(tint)
        .padding(.top, 1)
        .accessibilityHidden(true)
      Text(text)
        .font(Look.ours(12))
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(tint.opacity(0.32), lineWidth: 0.85)
    }
  }
}

private struct AutomationPillBadge: View {
  let text: String
  let symbol: String
  let tint: Color

  var body: some View {
    Label(text, systemImage: symbol)
      .font(Look.ours(10.5, .semibold))
      .foregroundStyle(tint)
      .padding(.horizontal, 8)
      .padding(.vertical, 3)
      .background(tint.opacity(0.12), in: Capsule())
      .overlay {
        Capsule().strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
      }
  }
}

private struct AutomationTextField: View {
  let placeholder: String
  @Binding var text: String
  var mono = false
  var accessibilityLabel: String? = nil

  var body: some View {
    TextField(placeholder, text: $text)
      .textFieldStyle(.plain)
      .font(mono ? Look.mono(12, .regular) : Look.ours(12.5))
      .foregroundStyle(Look.ink)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
      .accessibilityLabel(accessibilityLabel ?? placeholder)
  }
}

private struct AutomationNumberField: View {
  let placeholder: String
  @Binding var value: Int
  var width: CGFloat? = nil

  var body: some View {
    TextField(placeholder, value: $value, format: .number)
      .textFieldStyle(.plain)
      .font(Look.mono(12, .regular))
      .foregroundStyle(Look.ink)
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .frame(width: width)
      .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
      .accessibilityLabel(placeholder)
  }
}

private func automationHairline() -> some View {
  Rectangle().fill(Look.line).frame(height: 1)
}

// MARK: - Main view

enum WorkflowAutomationSection: String, CaseIterable, Identifiable, Hashable {
  case workflows = "Workflows"
  case quicklinks = "Quicklinks"
  case queue = "Queue"
  case notifications = "Notifications"
  var id: String { rawValue }
}

struct WorkflowAutomationView: View {
  @Bindable var controller: WorkflowAutomationController
  @Environment(\.dismiss) private var dismiss
  @State private var section: WorkflowAutomationSection = .workflows
  @State private var draft: WorkflowDraft?
  @State private var showRecorder = false
  @State private var includeTriggersInExport = false
  @State private var includeQuicklinksInExport = false
  @State private var interventionValue = ""

  private var needsQueueApproval: Bool {
    controller.queueEntries.contains {
      if case .awaitingApproval(_, _, _) = $0.status { return true }
      return false
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      automationHairline()
      if let loadError = controller.loadError {
        AutomationBanner(
          text: "Could not read workflows.json: \(loadError)",
          symbol: "exclamationmark.triangle.fill",
          tint: Look.amber
        )
        .padding(.horizontal, 18)
        .padding(.top, 10)
      }
      Group {
        switch section {
        case .workflows:
          workflowsPane
        case .quicklinks:
          QuicklinksPane(controller: controller)
        case .queue:
          queuePane
        case .notifications:
          notificationsPane
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      automationHairline()
      footer
    }
    .frame(minWidth: 740, idealWidth: 920, minHeight: 560, idealHeight: 660)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onAppear { controller.setInteractive(true) }
    .onDisappear { controller.setInteractive(false) }
    .sheet(isPresented: $showRecorder) {
      WorkflowRecorderView { workflow in
        controller.saveWorkflow(workflow)
      }
    }
    .sheet(
      isPresented: Binding(
        get: { controller.showImportReview && controller.pendingImport != nil },
        set: { presented in if !presented { controller.cancelPendingImport() } })
    ) {
      importReviewSheet
    }
    .sheet(
      isPresented: Binding(
        get: { controller.pendingApproval != nil },
        set: { _ in })
    ) {
      approvalSheet.interactiveDismissDisabled()
    }
    .sheet(
      isPresented: Binding(
        get: { controller.pendingIntervention != nil },
        set: { _ in })
    ) {
      interventionSheet.interactiveDismissDisabled()
    }
  }

  private var header: some View {
    VStack(spacing: 10) {
      HStack(spacing: 10) {
        Image(systemName: "square.stack.3d.up")
          .font(Look.ours(15, .semibold))
          .foregroundStyle(Look.falls)
          .accessibilityHidden(true)
        Text("Automations")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 8)
        Button {
          showRecorder = true
        } label: {
          Label("Watch & Learn", systemImage: "record.circle")
        }
        .buttonStyle(WordButton())
        .accessibilityHint("Records semantic Accessibility actions in one app after explicit consent.")

        Button {
          controller.chooseImportFile()
        } label: {
          Label("Import…", systemImage: "square.and.arrow.down")
        }
        .buttonStyle(WordButton())

        Menu {
          Toggle("Include triggers (paths and schedules)", isOn: $includeTriggersInExport)
          Toggle("Include quicklinks", isOn: $includeQuicklinksInExport)
          Divider()
          Button("Export all workflows…") {
            controller.exportShareToFile(
              includeQuicklinks: includeQuicklinksInExport,
              includeTriggers: includeTriggersInExport)
          }
        } label: {
          Label("Export…", systemImage: "square.and.arrow.up")
            .font(Look.ours(12.5, .medium))
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Look.fill, in: Capsule())
            .overlay { Capsule().strokeBorder(Look.line, lineWidth: 0.9) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Export workflows")

        Button("Done") { dismiss() }
          .buttonStyle(WordButton(isMain: true))
          .keyboardShortcut(.cancelAction)
          .accessibilityLabel("Close automations")
      }

      HStack(spacing: 12) {
        Picker("Section", selection: $section) {
          ForEach(WorkflowAutomationSection.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 440)
        .accessibilityLabel("Automation section")

        Spacer(minLength: 8)

        Toggle(
          "Triggers",
          isOn: Binding(
            get: { controller.triggersEnabled },
            set: { controller.setTriggersEnabled($0) })
        )
        .toggleStyle(.switch)
        .controlSize(.small)
        .font(Look.ours(12, .medium))
        .foregroundStyle(Look.ink)
        .help("Opt-in background triggers while Windwake runs. Calendar sources are wired by the host.")
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 12)
  }

  private var footer: some View {
    HStack(spacing: 8) {
      Text(controller.status)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .lineLimit(2)
      Spacer(minLength: 8)
      if needsQueueApproval {
        AutomationPillBadge(
          text: "Needs approval in Queue",
          symbol: "hand.raised.fill",
          tint: Look.amber
        )
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 9)
    .background(Look.fill.opacity(0.42))
  }

  private var workflowsPane: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Saved workflows")
            .font(Look.ours(12, .semibold))
            .foregroundStyle(Look.quiet)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          Button {
            draft = WorkflowDraft(nil)
          } label: {
            Label("New", systemImage: "plus")
          }
          .buttonStyle(WordButton())
          .accessibilityLabel("Create new workflow")
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)

        ScrollView {
          VStack(spacing: 6) {
            ForEach(controller.library.workflows) { workflow in
              workflowRow(workflow)
            }
            if controller.library.workflows.isEmpty {
              VStack(alignment: .leading, spacing: 6) {
                Text("No workflows yet")
                  .font(Look.ours(12.5, .semibold))
                  .foregroundStyle(Look.ink)
                Text("Record one with Watch & Learn or create one manually.")
                  .font(Look.ours(11.5))
                  .foregroundStyle(Look.quiet)
                  .fixedSize(horizontal: false, vertical: true)
              }
              .padding(12)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Look.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
              .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                  .strokeBorder(Look.line, lineWidth: 0.8)
              }
            }
          }
          .padding(.horizontal, 12)
          .padding(.bottom, 10)
        }
        .scrollBounceBehavior(.basedOnSize)

        automationHairline()
        VStack(alignment: .leading, spacing: 3) {
          Text("Export privacy")
            .font(Look.ours(11, .semibold))
            .foregroundStyle(Look.ink)
          Text("Sensitive parameter defaults are always stripped. Triggers are excluded by default.")
            .font(Look.ours(10.5))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
      }
      .frame(width: 268)
      .background(Look.surface.opacity(0.45))

      Rectangle().fill(Look.line).frame(width: 1)

      if draft != nil {
        WorkflowEditorView(
          draft: Binding<WorkflowDraft>(
            get: { draft ?? WorkflowDraft(nil) },
            set: { draft = $0 }),
          onSave: { candidate in
            do {
              let clean = try candidate.buildWorkflow()
              if controller.saveWorkflow(clean) {
                draft = WorkflowDraft(clean)
                return nil
              }
              return controller.status
            } catch {
              return error.localizedDescription
            }
          },
          onReview: {
            guard let id = draft?.id else { return }
            controller.reviewImportedWorkflow(id: id)
            if let updated = controller.library.workflows.first(where: { $0.id == id }) {
              draft = WorkflowDraft(updated)
            }
          },
          onExport: { workflow in
            controller.exportShareToFile(
              workflowIDs: [workflow.id],
              includeQuicklinks: includeQuicklinksInExport,
              includeTriggers: includeTriggersInExport)
          })
      } else {
        VStack(spacing: 12) {
          Image(systemName: "square.stack.3d.up")
            .font(Look.ours(30, .light))
            .foregroundStyle(Look.quiet)
            .accessibilityHidden(true)
          Text("Select a workflow or create a new one.")
            .font(Look.ours(13.5, .medium))
            .foregroundStyle(Look.ink)
          Text("Workflows keep approvals and safety checks on every run.")
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
          HStack(spacing: 8) {
            Button("New workflow") { draft = WorkflowDraft(nil) }
              .buttonStyle(WordButton(isMain: true))
            Button("Watch & Learn") { showRecorder = true }
              .buttonStyle(WordButton())
          }
          .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func workflowRow(_ workflow: WorkflowDefinition) -> some View {
    let selected = draft?.id == workflow.id
    return Button {
      draft = WorkflowDraft(workflow)
      controller.selectedWorkflowID = workflow.id
    } label: {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 3) {
          Text(workflow.name)
            .font(Look.ours(12.5, .semibold))
            .foregroundStyle(Look.ink)
            .lineLimit(1)
          Text("\(workflow.actions.count) actions · \(workflow.target)")
            .font(Look.ours(11))
            .foregroundStyle(Look.quiet)
            .lineLimit(1)
          if workflow.trust == .untrustedImport {
            AutomationPillBadge(
              text: "Imported · needs review",
              symbol: "exclamationmark.shield",
              tint: Look.amber
            )
            .padding(.top, 2)
          } else if !workflow.isEnabled {
            Text("Disabled")
              .font(Look.ours(10.5, .medium))
              .foregroundStyle(Look.quiet)
          }
        }
        Spacer(minLength: 4)
        Image(systemName: "pencil")
          .font(Look.ours(11, .semibold))
          .foregroundStyle(selected ? Look.falls : Look.quiet)
          .padding(.top, 2)
          .accessibilityHidden(true)
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        selected ? Look.falls.opacity(0.14) : Look.surface.opacity(0.72),
        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .strokeBorder(selected ? Look.falls.opacity(0.48) : Look.line, lineWidth: selected ? 1.0 : 0.8)
      }
      .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Edit \(workflow.name)")
    .accessibilityAddTraits(selected ? .isSelected : [])
    .accessibilityValue(
      workflow.trust == .untrustedImport
        ? "Imported, needs review, disabled"
        : (workflow.isEnabled ? "Enabled" : "Disabled"))
  }

  private var queuePane: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Run queue")
          .font(Look.ours(15, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button("Clear finished") { controller.clearFinishedQueue() }
          .buttonStyle(WordButton())
          .disabled(controller.queueEntries.isEmpty)
      }
      Text(
        "Triggered workflows are queued in order. Items needing approval stay paused here; they never run automatically, even when unattended."
      )
      .font(Look.ours(12))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)

      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(controller.queueEntries) { entry in
            let meta = queueStatusMeta(entry.status)
            HStack(alignment: .top, spacing: 10) {
              VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                  Text(entry.run.workflowName)
                    .font(Look.ours(13, .semibold))
                    .foregroundStyle(Look.ink)
                  AutomationPillBadge(text: meta.badge, symbol: meta.symbol, tint: meta.tint)
                }
                Text(meta.detail)
                  .font(Look.ours(11.5))
                  .foregroundStyle(Look.quiet)
                  .fixedSize(horizontal: false, vertical: true)
                Text(entry.run.invocation.reason)
                  .font(Look.ours(11))
                  .foregroundStyle(Look.quiet)
                  .fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 8)
              if case .running = entry.status {
                ProgressView().controlSize(.small)
              } else {
                Button("Remove") { controller.removeQueuedRun(id: entry.run.id) }
                  .buttonStyle(WordButton(isDestructive: true))
                  .accessibilityLabel("Remove \(entry.run.workflowName) from queue")
              }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Look.line, lineWidth: 0.85)
            }
          }
          if controller.queueEntries.isEmpty {
            AutomationCard {
              Text("Queue is empty.")
                .font(Look.ours(12.5))
                .foregroundStyle(Look.quiet)
            }
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .padding(18)
  }

  private func queueStatusMeta(_ status: WorkflowQueueStatus) -> (badge: String, symbol: String, tint: Color, detail: String) {
    switch status {
    case .pending:
      return ("Waiting", "clock", Look.quiet, "Waiting in queue")
    case .running:
      return ("Running", "arrow.trianglehead.2.clockwise", Look.falls, "Executing steps in order")
    case .awaitingApproval(_, let action, let reason):
      return ("Needs approval", "hand.raised.fill", Look.amber, "\(action) — \(reason)")
    case .finished(let outcome):
      switch outcome {
      case .completed:
        return ("Completed", "checkmark.circle.fill", Look.moss, "Finished")
      case .stopped(let reason):
        return ("Stopped", "stop.circle", Look.quiet, reason)
      case .failed(_, let reason):
        return ("Failed", "exclamationmark.triangle.fill", Look.danger, reason)
      case .refused(_, let reason):
        return ("Refused", "hand.raised.slash", Look.danger, reason)
      case .needsApproval(_, let action, _):
        return ("Needs approval", "hand.raised.fill", Look.amber, action)
      case .declined(_, let action):
        return ("Declined", "minus.circle", Look.quiet, action)
      case .cancelled:
        return ("Cancelled", "stop.circle", Look.quiet, "Cancelled")
      case .invalid(let reason):
        return ("Invalid", "exclamationmark.triangle.fill", Look.danger, reason)
      }
    }
  }

  private var notificationsPane: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Notifications")
          .font(Look.ours(15, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Button("Clear") { controller.clearNotifications() }
          .buttonStyle(WordButton())
          .disabled(controller.notifications.isEmpty)
      }
      Text(
        "In-app results for completed, refused, failed and approval-needed runs. Wire the controller's onNotification closure for system notifications."
      )
      .font(Look.ours(12))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)

      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(controller.notifications) { note in
            let tint = notificationTint(note.kind)
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 8) {
                Text(note.title)
                  .font(Look.ours(13, .semibold))
                  .foregroundStyle(Look.ink)
                AutomationPillBadge(text: note.kind.rawValue, symbol: notificationSymbol(note.kind), tint: tint)
              }
              Text(note.body)
                .font(Look.ours(12))
                .foregroundStyle(Look.quiet)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Look.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Look.line, lineWidth: 0.85)
            }
          }
          if controller.notifications.isEmpty {
            AutomationCard {
              Text("No notifications yet.")
                .font(Look.ours(12.5))
                .foregroundStyle(Look.quiet)
            }
          }
        }
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .padding(18)
  }

  private func notificationTint(_ kind: WorkflowNotificationKind) -> Color {
    switch kind {
    case .completed: Look.moss
    case .needsApproval: Look.amber
    case .failed, .refused, .invalid: Look.danger
    case .stopped, .declined, .cancelled: Look.quiet
    }
  }

  private func notificationSymbol(_ kind: WorkflowNotificationKind) -> String {
    switch kind {
    case .completed: "checkmark.circle.fill"
    case .needsApproval: "hand.raised.fill"
    case .failed, .invalid: "exclamationmark.triangle.fill"
    case .refused: "hand.raised.slash"
    case .stopped, .cancelled: "stop.circle"
    case .declined: "minus.circle"
    }
  }

  private var importReviewSheet: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 8) {
        Image(systemName: "square.and.arrow.down")
          .font(Look.ours(15, .semibold))
          .foregroundStyle(Look.amber)
          .accessibilityHidden(true)
        Text("Review imported workflows")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
      }
      Text(
        "Everything below is untrusted until you review it. Adding keeps every imported workflow and quicklink disabled; enable each one explicitly afterward."
      )
      .font(Look.ours(12))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          if let preview = controller.pendingImport {
            ForEach(Array(preview.reviewLines.enumerated()), id: \.offset) { item in
              Text(item.element)
                .font(Look.mono(11.5, .regular))
                .foregroundStyle(Look.ink)
                .textSelection(.enabled)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
      }
      .frame(minWidth: 500, idealWidth: 580, minHeight: 180, maxHeight: 340)
      .background(Look.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
      HStack(spacing: 8) {
        Spacer()
        Button("Cancel") { controller.cancelPendingImport() }
          .buttonStyle(WordButton())
          .keyboardShortcut(.cancelAction)
        Button("Add as untrusted (disabled)") { controller.confirmPendingImport() }
          .buttonStyle(WordButton(isMain: true))
      }
    }
    .padding(20)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
  }

  @ViewBuilder private var approvalSheet: some View {
    if let request = controller.pendingApproval {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          Image(systemName: "hand.raised.fill")
            .font(Look.ours(15, .semibold))
            .foregroundStyle(Look.amber)
            .accessibilityHidden(true)
          Text("Approval needed")
            .font(Look.ours(16, .semibold))
            .foregroundStyle(Look.ink)
            .accessibilityAddTraits(.isHeader)
        }
        Text("\(request.workflowName) · step \(request.stepIndex + 1)")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
        VStack(alignment: .leading, spacing: 6) {
          Text(request.action)
            .font(Look.ours(14, .semibold))
            .foregroundStyle(Look.ink)
            .fixedSize(horizontal: false, vertical: true)
          Text(request.reason)
            .font(Look.ours(12.5))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Look.amber.opacity(0.32), lineWidth: 0.9)
        }
        if request.isUnattended {
          AutomationBanner(
            text: "Triggered run (unattended). Nothing runs unless you approve.",
            symbol: "clock",
            tint: Look.amber
          )
        }
        HStack(spacing: 8) {
          Spacer()
          Button("Deny") { controller.resolveApproval(.denied(reason: "Denied by user.")) }
            .buttonStyle(WordButton(isDestructive: true))
          Button("Defer") {
            controller.resolveApproval(.deferred(reason: "Deferred for later approval."))
          }
          .buttonStyle(WordButton())
          Button("Approve once") { controller.resolveApproval(.approved) }
            .buttonStyle(WordButton(isMain: true))
        }
      }
      .padding(20)
      .frame(minWidth: 440, idealWidth: 480)
      .background { AirflowBackdrop() }
      .tint(Look.falls)
    }
  }

  @ViewBuilder private var interventionSheet: some View {
    if let intervention = controller.pendingIntervention {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 8) {
          Image(systemName: "wrench.and.screwdriver")
            .font(Look.ours(15, .semibold))
            .foregroundStyle(Look.amber)
            .accessibilityHidden(true)
          Text("Recovery needed")
            .font(Look.ours(16, .semibold))
            .foregroundStyle(Look.ink)
            .accessibilityAddTraits(.isHeader)
        }
        Text(intervention.summary)
          .font(Look.ours(12.5))
          .foregroundStyle(Look.ink)
          .fixedSize(horizontal: false, vertical: true)
        if case .missingParameter(let key, _) = intervention {
          HStack(spacing: 8) {
            AutomationTextField(placeholder: "Value for \(key)", text: $interventionValue)
            Button("Provide value") {
              let value = interventionValue
              interventionValue = ""
              controller.resolveIntervention(.provideValue(value))
            }
            .buttonStyle(WordButton(isMain: true))
          }
        } else if case .invalidParameter(let key, _, _) = intervention {
          HStack(spacing: 8) {
            AutomationTextField(placeholder: "Value for \(key)", text: $interventionValue)
            Button("Provide value") {
              let value = interventionValue
              interventionValue = ""
              controller.resolveIntervention(.provideValue(value))
            }
            .buttonStyle(WordButton(isMain: true))
          }
        }
        HStack(spacing: 8) {
          Spacer()
          Button("Cancel run") { controller.resolveIntervention(.cancel) }
            .buttonStyle(WordButton(isDestructive: true))
          Button("Stop") { controller.resolveIntervention(.stop) }
            .buttonStyle(WordButton())
          Button("Skip step") { controller.resolveIntervention(.skip) }
            .buttonStyle(WordButton())
          Button("Retry") { controller.resolveIntervention(.retry) }
            .buttonStyle(WordButton(isMain: true))
        }
      }
      .padding(20)
      .frame(minWidth: 460, idealWidth: 520)
      .background { AirflowBackdrop() }
      .tint(Look.falls)
    }
  }
}

// MARK: - Workflow editor

private struct WorkflowEditorView: View {
  @Binding var draft: WorkflowDraft
  let onSave: (WorkflowDraft) -> String?
  let onReview: () -> Void
  let onExport: (WorkflowDefinition) -> Void
  @State private var feedbackMessage = ""
  @State private var feedbackIsValid = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .center, spacing: 8) {
          Text("Workflow")
            .font(Look.ours(16, .semibold))
            .foregroundStyle(Look.ink)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          if draft.originalTrust == .untrustedImport {
            AutomationPillBadge(
              text: "Imported · review required",
              symbol: "exclamationmark.shield",
              tint: Look.amber
            )
          }
        }

        if draft.originalTrust == .untrustedImport {
          HStack(spacing: 10) {
            AutomationBanner(
              text: "Review this imported definition before enabling. It stays disabled while unreviewed.",
              symbol: "exclamationmark.shield",
              tint: Look.amber
            )
            Button("Mark reviewed") { onReview() }
              .buttonStyle(WordButton(isMain: true))
          }
        }

        AutomationCard("Identity", symbol: "tag") {
          AutomationTextField(placeholder: "Workflow name", text: $draft.name)
          AutomationTextField(placeholder: "Target app", text: $draft.target)
          HStack(spacing: 12) {
            Toggle("Enabled", isOn: $draft.isEnabled)
              .toggleStyle(.switch)
              .controlSize(.small)
              .font(Look.ours(12.5, .medium))
              .foregroundStyle(Look.ink)
              .disabled(draft.originalTrust == .untrustedImport)
            Spacer()
            Picker("Notify", selection: $draft.notifications) {
              Text("Always").tag(WorkflowNotificationPreference.always)
              Text("On failure").tag(WorkflowNotificationPreference.onFailure)
              Text("Never").tag(WorkflowNotificationPreference.never)
            }
            .font(Look.ours(12))
            .frame(maxWidth: 230)
          }
          if draft.originalTrust == .untrustedImport {
            Text("Enable after reviewing; permissions and safety checks always apply.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
          }
        }

        AutomationCard("Parameters", symbol: "slider.horizontal.3") {
          if draft.parameters.isEmpty {
            Text("No parameters. Add one and reference it in an action as {{key}}.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
          }
          ForEach(draft.parameters.indices, id: \.self) { index in
            ParameterRow(parameter: $draft.parameters[index]) {
              draft.parameters.remove(at: index)
            }
          }
          Button {
            let used = Set(draft.parameters.map(\.key))
            var index = draft.parameters.count + 1
            var key = "param\(index)"
            while used.contains(key) {
              index += 1
              key = "param\(index)"
            }
            draft.parameters.append(WorkflowParameter(key: key, label: "Parameter \(index)"))
          } label: {
            Label("Add parameter", systemImage: "plus")
          }
          .buttonStyle(WordButton())
        }

        AutomationCard("Actions", symbol: "list.bullet") {
          ForEach(draft.actions.indices, id: \.self) { index in
            ActionRow(action: $draft.actions[index]) {
              draft.actions.remove(at: index)
            }
          }
          Menu {
            ForEach(WorkflowActionDraftKind.allCases) { kind in
              Button(kind.title) {
                draft.actions.append(WorkflowActionDraft(kind: kind))
              }
            }
          } label: {
            Label("Add action", systemImage: "plus")
              .font(Look.ours(12.5, .medium))
              .foregroundStyle(Look.ink)
              .padding(.horizontal, 12)
              .frame(height: 30)
              .background(Look.fill, in: Capsule())
              .overlay { Capsule().strokeBorder(Look.line, lineWidth: 0.9) }
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          if draft.actions.count >= WorkflowDefinition.maximumActions {
            AutomationBanner(
              text: "Action limit reached (\(WorkflowDefinition.maximumActions)).",
              symbol: "exclamationmark.triangle.fill",
              tint: Look.amber
            )
          }
        }

        AutomationCard("Voice and triggers", symbol: "waveform") {
          AutomationTextField(placeholder: "Voice aliases (comma separated)", text: $draft.voiceAliasesText)
          Text("Aliases match only when the whole phrase matches, case-insensitively. Reserved built-in commands are rejected.")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
          automationHairline()
          if draft.triggers.isEmpty {
            Text("No triggers. Add one only when you want this workflow to run without a manual request.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
          }
          ForEach(draft.triggers.indices, id: \.self) { index in
            TriggerRow(trigger: $draft.triggers[index]) {
              draft.triggers.remove(at: index)
            }
          }
          Menu {
            Button("Daily schedule") {
              draft.triggers.append(.schedule(.daily(hour: 9, minute: 0, timeZone: nil)))
            }
            Button("Weekly schedule") {
              draft.triggers.append(.schedule(.weekly(weekdays: [2], hour: 9, minute: 0, timeZone: nil)))
            }
            Button("Interval") {
              draft.triggers.append(.schedule(.interval(seconds: 3600)))
            }
            Button("Once") {
              draft.triggers.append(.schedule(.once(Date().addingTimeInterval(3600))))
            }
            Divider()
            Button("When an app launches") {
              draft.triggers.append(.appLaunch(app: "Safari"))
            }
            Button("When a file or folder changes") {
              draft.triggers.append(
                .fileFolder(path: "~/Documents", changes: [.modified]))
            }
            Button("When a calendar event starts") {
              draft.triggers.append(
                .calendar(event: .starts, calendarID: nil, titleContains: nil))
            }
            Button("When the clipboard changes (explicit opt-in)") {
              draft.triggers.append(.clipboardChange(explicitOptIn: true))
            }
          } label: {
            Label("Add trigger", systemImage: "plus")
              .font(Look.ours(12.5, .medium))
              .foregroundStyle(Look.ink)
              .padding(.horizontal, 12)
              .frame(height: 30)
              .background(Look.fill, in: Capsule())
              .overlay { Capsule().strokeBorder(Look.line, lineWidth: 0.9) }
          }
          .menuStyle(.borderlessButton)
          .fixedSize()
          Text("Calendar triggers need a host-wired calendar source. Clipboard triggers read only the change counter, never clipboard contents. Untrusted imports stay disabled.")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
        }

        if !feedbackMessage.isEmpty {
          AutomationBanner(
            text: feedbackMessage,
            symbol: feedbackIsValid ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
            tint: feedbackIsValid ? Look.moss : Look.danger
          )
        }

        HStack(spacing: 8) {
          Button("Save workflow") {
            feedbackMessage = ""
            feedbackIsValid = false
            if let message = onSave(draft) {
              feedbackMessage = message
            }
          }
          .buttonStyle(WordButton(isMain: true))
          Button("Validate") {
            do {
              let clean = try draft.buildWorkflow()
              feedbackIsValid = true
              feedbackMessage = "Valid · \(clean.actions.count) actions · \(clean.triggers.count) triggers"
            } catch {
              feedbackIsValid = false
              feedbackMessage = error.localizedDescription
            }
          }
          .buttonStyle(WordButton())
          Spacer()
          if let built = try? draft.buildWorkflow() {
            Button("Export this workflow…") { onExport(built) }
              .buttonStyle(WordButton())
          }
        }
      }
      .padding(18)
    }
    .scrollBounceBehavior(.basedOnSize)
  }
}

private struct ParameterRow: View {
  @Binding var parameter: WorkflowParameter
  let onRemove: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        AutomationTextField(placeholder: "key", text: $parameter.key, mono: true)
          .frame(width: 112)
        AutomationTextField(placeholder: "Label", text: $parameter.label)
        Picker("Kind", selection: $parameter.kind) {
          ForEach(WorkflowParameterKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .frame(width: 92)
        Button { onRemove() } label: {
          Image(systemName: "trash").foregroundStyle(Look.danger)
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Remove parameter \(parameter.key)")
      }
      HStack(spacing: 10) {
        AutomationTextField(placeholder: "Default value", text: $parameter.defaultValue)
          .disabled(parameter.isSensitive)
          .opacity(parameter.isSensitive ? 0.5 : 1)
        Toggle("Required", isOn: $parameter.isRequired)
          .toggleStyle(.switch)
          .controlSize(.small)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.ink)
        Toggle("Sensitive (no default stored)", isOn: $parameter.isSensitive)
          .toggleStyle(.switch)
          .controlSize(.small)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.ink)
          .onChange(of: parameter.isSensitive) { _, sensitive in
            if sensitive { parameter.defaultValue = "" }
          }
      }
      if parameter.kind == .choice {
        AutomationTextField(
          placeholder: "Choices (comma separated)",
          text: Binding(
            get: { parameter.choices.joined(separator: ", ") },
            set: { parameter.choices = parseCommaList($0) }))
      }
      HStack(spacing: 8) {
        Text("Max length")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
        AutomationNumberField(placeholder: "Max length", value: $parameter.maxLength, width: 84)
      }
    }
    .padding(10)
    .background(Look.fill.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
  }
}

private struct ActionRow: View {
  @Binding var action: WorkflowActionDraft
  let onRemove: () -> Void

  private static let controlKinds: [(String, String)] = [
    ("", "Any control"), ("button", "Button"), ("link", "Link"), ("field", "Text field"),
    ("area", "Text area"), ("checkbox", "Checkbox"), ("radio", "Radio"), ("menu", "Menu"),
    ("tab", "Tab"), ("item", "Item"),
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Picker("Action kind", selection: $action.kind) {
          ForEach(WorkflowActionDraftKind.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .frame(width: 185)
        Spacer()
        Button { onRemove() } label: {
          Image(systemName: "trash").foregroundStyle(Look.danger)
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Remove \(action.kind.title) action")
      }
      switch action.kind {
      case .openApp:
        AutomationTextField(placeholder: "App name", text: $action.text)
      case .search:
        AutomationTextField(placeholder: "Search query or {{parameter}}", text: $action.text)
      case .openURL:
        AutomationTextField(placeholder: "https://example.com", text: $action.text, mono: true)
      case .shortcut:
        Picker("Shortcut", selection: $action.text) {
          ForEach(Array(WorkflowAction.supportedShortcutNames).sorted(), id: \.self) {
            Text($0).tag($0)
          }
        }
      case .scroll:
        Picker("Direction", selection: $action.text) {
          Text("down").tag("down")
          Text("up").tag("up")
        }
      case .click:
        AutomationTextField(placeholder: "Control label or {{parameter}}", text: $action.label)
        Picker("Control kind", selection: $action.controlKindRaw) {
          ForEach(Self.controlKinds.indices, id: \.self) { index in
            Text(Self.controlKinds[index].1).tag(Self.controlKinds[index].0)
          }
        }
      case .type:
        AutomationTextField(placeholder: "Field label or {{parameter}}", text: $action.label)
        Picker("Control kind", selection: $action.controlKindRaw) {
          ForEach(Self.controlKinds.indices, id: \.self) { index in
            Text(Self.controlKinds[index].1).tag(Self.controlKinds[index].0)
          }
        }
        AutomationTextField(placeholder: "Text or {{parameter}}", text: $action.value)
        Toggle("Press Return after typing", isOn: $action.submit)
          .toggleStyle(.switch)
          .controlSize(.small)
          .font(Look.ours(12))
          .foregroundStyle(Look.ink)
      }
    }
    .padding(10)
    .background(Look.fill.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
  }
}

private struct TriggerRow: View {
  @Binding var trigger: WorkflowTrigger
  let onRemove: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 8) {
        switch trigger {
        case .schedule(let schedule):
          scheduleEditor(schedule)
        case .appLaunch(let app):
          AutomationTextField(
            placeholder: "App name",
            text: Binding(get: { app }, set: { trigger = .appLaunch(app: $0) }))
        case .fileFolder(let path, let changes):
          AutomationTextField(
            placeholder: "Absolute or ~ path",
            text: Binding(get: { path }, set: { trigger = .fileFolder(path: $0, changes: changes) }),
            mono: true)
          HStack(spacing: 10) {
            ForEach(FileChangeKind.allCases, id: \.self) { kind in
              Toggle(
                kind.rawValue,
                isOn: Binding(
                  get: { changes.contains(kind) },
                  set: { on in
                    var next = changes
                    if on {
                      if !next.contains(kind) { next.append(kind) }
                    } else {
                      next.removeAll { $0 == kind }
                    }
                    trigger = .fileFolder(path: path, changes: next)
                  }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(Look.ours(11.5))
                .foregroundStyle(Look.ink)
            }
          }
        case .calendar(let event, let calendarID, let titleContains):
          Picker(
            "Event", selection: Binding(
              get: { event }, set: { trigger = .calendar(event: $0, calendarID: calendarID, titleContains: titleContains) })
          ) {
            ForEach(CalendarTriggerEvent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          AutomationTextField(
            placeholder: "Calendar identifier (optional)",
            text: Binding(
              get: { calendarID ?? "" },
              set: { trigger = .calendar(event: event, calendarID: $0.isEmpty ? nil : $0, titleContains: titleContains) }))
          AutomationTextField(
            placeholder: "Title contains (optional)",
            text: Binding(
              get: { titleContains ?? "" },
              set: { trigger = .calendar(event: event, calendarID: calendarID, titleContains: $0.isEmpty ? nil : $0) }))
        case .clipboardChange(_):
          Label(
            "Clipboard changes — explicit opt-in. Only the change counter is observed; contents are never read.",
            systemImage: "doc.on.clipboard")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 4)
      Button { onRemove() } label: {
        Image(systemName: "trash").foregroundStyle(Look.danger)
      }
      .buttonStyle(SymbolButton())
      .accessibilityLabel("Remove trigger")
    }
    .padding(10)
    .background(Look.fill.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
  }

  @ViewBuilder private func scheduleEditor(_ schedule: WorkflowSchedule) -> some View {
    switch schedule {
    case .once(let at):
      DatePicker(
        "Fire once",
        selection: Binding(get: { at }, set: { trigger = .schedule(.once($0)) }),
        displayedComponents: [.date, .hourAndMinute])
        .font(Look.ours(12))
        .foregroundStyle(Look.ink)
    case .daily(let hour, let minute, let timeZone):
      HStack(spacing: 6) {
        Text("Daily")
          .font(Look.ours(12, .medium))
          .foregroundStyle(Look.ink)
        AutomationNumberField(
          placeholder: "Hour",
          value: Binding(
            get: { hour }, set: { trigger = .schedule(.daily(hour: $0, minute: minute, timeZone: timeZone)) }),
          width: 48)
        Text(":").foregroundStyle(Look.quiet)
        AutomationNumberField(
          placeholder: "Minute",
          value: Binding(
            get: { minute }, set: { trigger = .schedule(.daily(hour: hour, minute: $0, timeZone: timeZone)) }),
          width: 48)
        AutomationTextField(
          placeholder: "Time zone (optional)",
          text: Binding(
            get: { timeZone ?? "" },
            set: { trigger = .schedule(.daily(hour: hour, minute: minute, timeZone: $0.isEmpty ? nil : $0)) }))
      }
    case .weekly(let weekdays, let hour, let minute, let timeZone):
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text("Weekly")
            .font(Look.ours(12, .medium))
            .foregroundStyle(Look.ink)
          AutomationTextField(
            placeholder: "Weekdays 1=Sun…7=Sat",
            text: Binding(
              get: { weekdays.map(String.init).joined(separator: ",") },
              set: { raw in
                let days = raw.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                  .filter { (1...7).contains($0) }
                trigger = .schedule(.weekly(weekdays: days, hour: hour, minute: minute, timeZone: timeZone))
              }),
            mono: true)
        }
        HStack(spacing: 6) {
          Text("Time")
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
          AutomationNumberField(
            placeholder: "Hour",
            value: Binding(
              get: { hour }, set: { trigger = .schedule(.weekly(weekdays: weekdays, hour: $0, minute: minute, timeZone: timeZone)) }),
            width: 48)
          Text(":").foregroundStyle(Look.quiet)
          AutomationNumberField(
            placeholder: "Minute",
            value: Binding(
              get: { minute }, set: { trigger = .schedule(.weekly(weekdays: weekdays, hour: hour, minute: $0, timeZone: timeZone)) }),
            width: 48)
          AutomationTextField(
            placeholder: "Time zone (optional)",
            text: Binding(
              get: { timeZone ?? "" },
              set: { trigger = .schedule(.weekly(weekdays: weekdays, hour: hour, minute: minute, timeZone: $0.isEmpty ? nil : $0)) }))
        }
      }
    case .interval(let seconds):
      HStack(spacing: 8) {
        Text("Every")
          .font(Look.ours(12))
          .foregroundStyle(Look.ink)
        AutomationNumberField(
          placeholder: "Seconds",
          value: Binding(
            get: { seconds }, set: { trigger = .schedule(.interval(seconds: max(1, $0))) }),
          width: 92)
        Text("seconds (60 s to 7 days)")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
    }
  }
}

// MARK: - Quicklinks

private struct QuicklinkDraft: Identifiable, Equatable {
  var id: UUID
  var createdAt: Date
  var trust: WorkflowTrust
  var name: String
  var phrase: String
  var kind: String
  var workflowID: UUID?
  var urlText: String
  var appName: String
  var isEnabled: Bool

  init(_ quicklink: Quicklink?) {
    if let quicklink {
      id = quicklink.id
      createdAt = quicklink.createdAt
      trust = quicklink.trust
      name = quicklink.name
      phrase = quicklink.phrase
      isEnabled = quicklink.isEnabled
      switch quicklink.action {
      case .workflow(let id):
        kind = "workflow"
        workflowID = id
        urlText = ""
        appName = ""
      case .url(let url):
        kind = "url"
        workflowID = nil
        urlText = url.absoluteString
        appName = ""
      case .openApp(let app):
        kind = "openApp"
        workflowID = nil
        urlText = ""
        appName = app
      }
    } else {
      id = UUID()
      createdAt = Date()
      trust = .local
      name = ""
      phrase = ""
      kind = "workflow"
      workflowID = nil
      urlText = ""
      appName = ""
      isEnabled = true
    }
  }

  func build(now: Date = Date()) throws -> Quicklink {
    let action: QuicklinkAction
    switch kind {
    case "workflow":
      guard let workflowID else { throw Problem("Choose a workflow for this quicklink.") }
      action = .workflow(workflowID)
    case "url":
      guard let url = URL(string: urlText) else { throw Problem("Enter a valid web address.") }
      action = .url(url)
    case "openApp":
      action = .openApp(appName)
    default:
      throw Problem("Choose a quicklink action.")
    }
    return try Quicklink(
      id: id, name: name, phrase: phrase, action: action, isEnabled: isEnabled, trust: trust,
      createdAt: createdAt, updatedAt: now
    ).validated()
  }
}

private struct QuicklinksPane: View {
  @Bindable var controller: WorkflowAutomationController
  @State private var draft: QuicklinkDraft?
  @State private var errorMessage = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Quicklinks")
            .font(Look.ours(15, .semibold))
            .foregroundStyle(Look.ink)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          Button {
            errorMessage = ""
            draft = QuicklinkDraft(nil)
          } label: {
            Label("New quicklink", systemImage: "plus")
          }
          .buttonStyle(WordButton(isMain: controller.library.quicklinks.isEmpty && draft == nil))
        }
        Text(
          "A quicklink runs a workflow, opens a website, or launches an app from a custom voice phrase. Imported quicklinks stay disabled until reviewed and enabled."
        )
        .font(Look.ours(12))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)

        if draft != nil {
          quicklinkEditor(
            Binding<QuicklinkDraft>(
              get: { draft ?? QuicklinkDraft(nil) },
              set: { draft = $0 }))
        }

        ForEach(controller.library.quicklinks) { quicklink in
          quicklinkRow(quicklink)
        }
        if controller.library.quicklinks.isEmpty, draft == nil {
          AutomationCard {
            Text("No quicklinks yet.")
              .font(Look.ours(12.5))
              .foregroundStyle(Look.quiet)
          }
        }
      }
      .padding(18)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func quicklinkRow(_ quicklink: Quicklink) -> some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text(quicklink.name)
          .font(Look.ours(13, .semibold))
          .foregroundStyle(Look.ink)
        Text("“\(quicklink.phrase)” · \(destination(quicklink.action))")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
        if quicklink.trust == .untrustedImport {
          AutomationPillBadge(
            text: "Imported · needs review (disabled)",
            symbol: "exclamationmark.shield",
            tint: Look.amber
          )
          .padding(.top, 2)
        }
      }
      Spacer(minLength: 8)
      if quicklink.trust == .untrustedImport {
        Button("Review") { controller.reviewImportedQuicklink(id: quicklink.id) }
          .buttonStyle(WordButton(isMain: true))
      }
      Toggle(
        "Enable quicklink \(quicklink.name)",
        isOn: Binding(
          get: { quicklink.isEnabled },
          set: { controller.setQuicklinkEnabled(id: quicklink.id, enabled: $0) })
      )
      .labelsHidden()
      .toggleStyle(.switch)
      .controlSize(.small)
      .disabled(quicklink.trust == .untrustedImport)
      .accessibilityLabel("Enable quicklink \(quicklink.name)")
      Button("Edit") {
        errorMessage = ""
        draft = QuicklinkDraft(quicklink)
      }
      .buttonStyle(WordButton())
      Button { controller.deleteQuicklink(id: quicklink.id) } label: {
        Image(systemName: "trash").foregroundStyle(Look.danger)
      }
      .buttonStyle(SymbolButton())
      .accessibilityLabel("Delete quicklink \(quicklink.name)")
    }
    .padding(12)
    .background(Look.surface.opacity(0.76), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
  }

  private func destination(_ action: QuicklinkAction) -> String {
    switch action {
    case .workflow: return "workflow"
    case .url(let url): return url.host ?? "website"
    case .openApp(let app): return "open \(app)"
    }
  }

  @ViewBuilder private func quicklinkEditor(_ draft: Binding<QuicklinkDraft>) -> some View {
    AutomationCard(draft.wrappedValue.name.isEmpty ? "New quicklink" : "Edit quicklink", symbol: "link") {
      AutomationTextField(placeholder: "Name", text: draft.name)
      AutomationTextField(placeholder: "Voice phrase", text: draft.phrase)
      Picker("Action", selection: draft.kind) {
        Text("Run a workflow").tag("workflow")
        Text("Open a website").tag("url")
        Text("Launch an app").tag("openApp")
      }
      switch draft.wrappedValue.kind {
      case "workflow":
        Picker("Workflow", selection: draft.workflowID) {
          Text("Choose…").tag(nil as UUID?)
          ForEach(controller.library.workflows) { workflow in
            Text(workflow.name).tag(Optional(workflow.id))
          }
        }
      case "url":
        AutomationTextField(placeholder: "https://example.com", text: draft.urlText, mono: true)
      default:
        AutomationTextField(placeholder: "App name", text: draft.appName)
      }
      HStack(spacing: 8) {
        Toggle("Enabled", isOn: draft.isEnabled)
          .toggleStyle(.switch)
          .controlSize(.small)
          .font(Look.ours(12))
          .foregroundStyle(Look.ink)
          .disabled(draft.wrappedValue.trust == .untrustedImport)
        Spacer()
        Button("Cancel") { self.draft = nil }
          .buttonStyle(WordButton())
        Button("Save quicklink") {
          do {
            let quicklink = try draft.wrappedValue.build()
            if controller.saveQuicklink(quicklink) {
              self.draft = nil
            } else {
              errorMessage = controller.status
            }
          } catch {
            errorMessage = error.localizedDescription
          }
        }
        .buttonStyle(WordButton(isMain: true))
      }
      if !errorMessage.isEmpty {
        AutomationBanner(
          text: errorMessage,
          symbol: "exclamationmark.triangle.fill",
          tint: Look.danger
        )
      }
    }
  }
}
