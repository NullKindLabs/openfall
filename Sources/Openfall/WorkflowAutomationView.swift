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
  @State private var section: WorkflowAutomationSection = .workflows
  @State private var draft: WorkflowDraft?
  @State private var showRecorder = false
  @State private var includeTriggersInExport = false
  @State private var includeQuicklinksInExport = false
  @State private var interventionValue = ""

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if let loadError = controller.loadError {
        HStack(spacing: 8) {
          Image(systemName: "exclamationmark.triangle.fill")
          Text("Could not read workflows.json: \(loadError)")
          Spacer()
        }
        .font(.system(size: 12))
        .foregroundStyle(.orange)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1))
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
      Divider()
      footer
    }
    .frame(minWidth: 920, minHeight: 640)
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
    HStack(spacing: 10) {
      Image(systemName: "square.stack.3d.up")
      Text("Automations")
        .font(.headline)
      Picker("Section", selection: $section) {
        ForEach(WorkflowAutomationSection.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 460)
      Spacer()
      Button {
        showRecorder = true
      } label: {
        Label("Watch & Learn", systemImage: "record.circle")
      }
      Button {
        controller.chooseImportFile()
      } label: {
        Label("Import…", systemImage: "square.and.arrow.down")
      }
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
      }
      Toggle(
        "Triggers", isOn: Binding(
          get: { controller.triggersEnabled },
          set: { controller.setTriggersEnabled($0) })
      )
      .toggleStyle(.switch)
      .controlSize(.small)
      .help("Opt-in background triggers while Windwake runs. Calendar sources are wired by the host.")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private var footer: some View {
    HStack(spacing: 8) {
      Text(controller.status)
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .lineLimit(2)
      Spacer()
      if controller.queueEntries.contains(where: {
        if case .awaitingApproval(_, _, _) = $0.status { return true }
        return false
      }) {
        Label("Needs approval in Queue", systemImage: "hand.raised.fill")
          .font(.system(size: 11))
          .foregroundStyle(.orange)
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }

  private var workflowsPane: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Text("Saved workflows")
            .font(.system(size: 12, weight: .semibold))
          Spacer()
          Button {
            draft = WorkflowDraft(nil)
          } label: {
            Label("New", systemImage: "plus")
          }
          .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)

        ScrollView {
          VStack(spacing: 6) {
            ForEach(controller.library.workflows) { workflow in
              workflowRow(workflow)
            }
            if controller.library.workflows.isEmpty {
              Text("No workflows yet. Record one with Watch & Learn or create one manually.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          .padding(.horizontal, 10)
          .padding(.bottom, 8)
        }

        Divider()
        VStack(alignment: .leading, spacing: 4) {
          Text("Export privacy")
            .font(.system(size: 11, weight: .semibold))
          Text("Sensitive parameter defaults are always stripped. Triggers are excluded by default.")
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
      }
      .frame(width: 280)
      .background(Color.primary.opacity(0.03))
      Divider()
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
        VStack(spacing: 10) {
          Image(systemName: "square.stack.3d.up")
            .font(.system(size: 30))
            .foregroundStyle(.secondary)
          Text("Select a workflow or create a new one.")
            .foregroundStyle(.secondary)
          Button("Watch & Learn") { showRecorder = true }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  private func workflowRow(_ workflow: WorkflowDefinition) -> some View {
    let selected = draft?.id == workflow.id
    return HStack(alignment: .top, spacing: 6) {
      VStack(alignment: .leading, spacing: 2) {
        Text(workflow.name)
          .font(.system(size: 12.5, weight: .semibold))
          .lineLimit(1)
        Text("\(workflow.actions.count) actions · \(workflow.target)")
          .font(.system(size: 10.5))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        if workflow.trust == .untrustedImport {
          Text("Imported · needs review (disabled)")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.orange)
        } else if !workflow.isEnabled {
          Text("Disabled")
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 4)
      Button {
        draft = WorkflowDraft(workflow)
        controller.selectedWorkflowID = workflow.id
      } label: {
        Image(systemName: "pencil")
      }
      .buttonStyle(.borderless)
      .controlSize(.small)
      .accessibilityLabel("Edit \(workflow.name)")
    }
    .padding(8)
    .background(
      RoundedRectangle(cornerRadius: 8)
        .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
    )
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(selected ? Color.accentColor.opacity(0.5) : Color.clear)
    )
    .contentShape(Rectangle())
    .onTapGesture {
      draft = WorkflowDraft(workflow)
      controller.selectedWorkflowID = workflow.id
    }
  }

  private var queuePane: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Run queue")
          .font(.headline)
        Spacer()
        Button("Clear finished") { controller.clearFinishedQueue() }
          .controlSize(.small)
      }
      Text(
        "Triggered workflows are queued in order. Items needing approval stay paused here; they never run automatically, even when unattended."
      )
      .font(.system(size: 12))
      .foregroundStyle(.secondary)
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(controller.queueEntries) { entry in
            HStack(alignment: .top, spacing: 8) {
              VStack(alignment: .leading, spacing: 2) {
                Text(entry.run.workflowName)
                  .font(.system(size: 12.5, weight: .semibold))
                Text(queueStatusText(entry.status))
                  .font(.system(size: 11))
                  .foregroundStyle(.secondary)
                Text(entry.run.invocation.reason)
                  .font(.system(size: 10.5))
                  .foregroundStyle(.secondary)
              }
              Spacer()
              if case .running = entry.status {
                ProgressView().controlSize(.small)
              } else {
                Button("Remove") { controller.removeQueuedRun(id: entry.run.id) }
                  .controlSize(.small)
              }
            }
            .padding(8)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
          }
          if controller.queueEntries.isEmpty {
            Text("Queue is empty.")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding(16)
  }

  private func queueStatusText(_ status: WorkflowQueueStatus) -> String {
    switch status {
    case .pending: return "Waiting"
    case .running: return "Running"
    case .awaitingApproval(_, let action, let reason):
      return "Needs approval: \(action) — \(reason)"
    case .finished(let outcome):
      switch outcome {
      case .completed: return "Completed"
      case .stopped(let reason): return "Stopped: \(reason)"
      case .failed(_, let reason): return "Failed: \(reason)"
      case .refused(_, let reason): return "Refused: \(reason)"
      case .needsApproval(_, let action, _): return "Needs approval: \(action)"
      case .declined(_, let action): return "Declined: \(action)"
      case .cancelled: return "Cancelled"
      case .invalid(let reason): return "Invalid: \(reason)"
      }
    }
  }

  private var notificationsPane: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("Notifications")
          .font(.headline)
        Spacer()
        Button("Clear") { controller.clearNotifications() }
          .controlSize(.small)
      }
      Text(
        "In-app results for completed, refused, failed and approval-needed runs. Wire the controller's onNotification closure for system notifications."
      )
      .font(.system(size: 12))
      .foregroundStyle(.secondary)
      ScrollView {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(controller.notifications) { note in
            VStack(alignment: .leading, spacing: 2) {
              Text("\(note.title) · \(note.kind.rawValue)")
                .font(.system(size: 12.5, weight: .semibold))
              Text(note.body)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
          }
          if controller.notifications.isEmpty {
            Text("No notifications yet.")
              .font(.system(size: 12))
              .foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding(16)
  }

  private var importReviewSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Review imported workflows")
        .font(.headline)
      Text(
        "Everything below is untrusted until you review it. Adding keeps every imported workflow and quicklink disabled; enable each one explicitly afterward."
      )
      .font(.system(size: 12))
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        VStack(alignment: .leading, spacing: 4) {
          if let preview = controller.pendingImport {
            ForEach(Array(preview.reviewLines.enumerated()), id: \.offset) { item in
              Text(item.element)
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
      }
      .frame(minWidth: 560, minHeight: 180, maxHeight: 320)
      .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
      HStack {
        Spacer()
        Button("Cancel") { controller.cancelPendingImport() }
        Button("Add as untrusted (disabled)") { controller.confirmPendingImport() }
          .buttonStyle(.borderedProminent)
      }
    }
    .padding(20)
  }

  @ViewBuilder private var approvalSheet: some View {
    if let request = controller.pendingApproval {
      VStack(alignment: .leading, spacing: 12) {
        Text("Approval needed")
          .font(.headline)
        Text("\(request.workflowName) · step \(request.stepIndex + 1)")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
        Text(request.action)
          .font(.system(size: 14, weight: .semibold))
        Text(request.reason)
          .font(.system(size: 12.5))
          .fixedSize(horizontal: false, vertical: true)
        if request.isUnattended {
          Label("Triggered run (unattended). Nothing runs unless you approve.", systemImage: "clock")
            .font(.system(size: 11.5))
            .foregroundStyle(.orange)
        }
        HStack {
          Spacer()
          Button("Deny") { controller.resolveApproval(.denied(reason: "Denied by user.")) }
          Button("Defer") {
            controller.resolveApproval(.deferred(reason: "Deferred for later approval."))
          }
          Button("Approve once") { controller.resolveApproval(.approved) }
            .buttonStyle(.borderedProminent)
        }
      }
      .padding(20)
      .frame(minWidth: 440)
    }
  }

  @ViewBuilder private var interventionSheet: some View {
    if let intervention = controller.pendingIntervention {
      VStack(alignment: .leading, spacing: 12) {
        Text("Recovery needed")
          .font(.headline)
        Text(intervention.summary)
          .font(.system(size: 12.5))
          .fixedSize(horizontal: false, vertical: true)
        if case .missingParameter(let key, _) = intervention {
          TextField("Value for \(key)", text: $interventionValue)
          Button("Provide value") {
            let value = interventionValue
            interventionValue = ""
            controller.resolveIntervention(.provideValue(value))
          }
        } else if case .invalidParameter(let key, _, _) = intervention {
          TextField("Value for \(key)", text: $interventionValue)
          Button("Provide value") {
            let value = interventionValue
            interventionValue = ""
            controller.resolveIntervention(.provideValue(value))
          }
        }
        HStack {
          Spacer()
          Button("Cancel run") { controller.resolveIntervention(.cancel) }
          Button("Stop") { controller.resolveIntervention(.stop) }
          Button("Skip step") { controller.resolveIntervention(.skip) }
          Button("Retry") { controller.resolveIntervention(.retry) }
            .buttonStyle(.borderedProminent)
        }
      }
      .padding(20)
      .frame(minWidth: 460)
    }
  }
}

// MARK: - Workflow editor

private struct WorkflowEditorView: View {
  @Binding var draft: WorkflowDraft
  let onSave: (WorkflowDraft) -> String?
  let onReview: () -> Void
  let onExport: (WorkflowDefinition) -> Void
  @State private var errorMessage = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text("Workflow")
            .font(.headline)
          Spacer()
          if draft.originalTrust == .untrustedImport {
            Label("Imported · review required", systemImage: "exclamationmark.shield")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.orange)
          }
        }

        if draft.originalTrust == .untrustedImport {
          HStack {
            Text("Review this imported definition before enabling. It stays disabled while unreviewed.")
              .font(.system(size: 11.5))
              .foregroundStyle(.orange)
            Spacer()
            Button("Mark reviewed") { onReview() }
          }
          .padding(8)
          .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }

        GroupBox("Identity") {
          VStack(alignment: .leading, spacing: 8) {
            TextField("Workflow name", text: $draft.name)
            TextField("Target app", text: $draft.target)
            HStack {
              Toggle("Enabled", isOn: $draft.isEnabled)
                .disabled(draft.originalTrust == .untrustedImport)
              Spacer()
              Picker("Notify", selection: $draft.notifications) {
                Text("Always").tag(WorkflowNotificationPreference.always)
                Text("On failure").tag(WorkflowNotificationPreference.onFailure)
                Text("Never").tag(WorkflowNotificationPreference.never)
              }
              .frame(maxWidth: 240)
            }
            if draft.originalTrust == .untrustedImport {
              Text("Enable after reviewing; permissions and safety checks always apply.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
          }
        }

        GroupBox("Parameters") {
          VStack(alignment: .leading, spacing: 8) {
            if draft.parameters.isEmpty {
              Text("No parameters. Add one and reference it in an action as {{key}}.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            ForEach(draft.parameters.indices, id: \.self) { index in
              ParameterRow(parameter: $draft.parameters[index]) {
                draft.parameters.remove(at: index)
              }
            }
            Button("Add parameter") {
              let used = Set(draft.parameters.map(\.key))
              var index = draft.parameters.count + 1
              var key = "param\(index)"
              while used.contains(key) {
                index += 1
                key = "param\(index)"
              }
              draft.parameters.append(WorkflowParameter(key: key, label: "Parameter \(index)"))
            }
            .controlSize(.small)
          }
        }

        GroupBox("Actions") {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(draft.actions.indices, id: \.self) { index in
              ActionRow(action: $draft.actions[index]) {
                draft.actions.remove(at: index)
              }
            }
            Menu("Add action") {
              ForEach(WorkflowActionDraftKind.allCases) { kind in
                Button(kind.title) {
                  draft.actions.append(WorkflowActionDraft(kind: kind))
                }
              }
            }
            .controlSize(.small)
            if draft.actions.count >= WorkflowDefinition.maximumActions {
              Text("Action limit reached (\(WorkflowDefinition.maximumActions)).")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
            }
          }
        }

        GroupBox("Voice and triggers") {
          VStack(alignment: .leading, spacing: 8) {
            TextField("Voice aliases (comma separated)", text: $draft.voiceAliasesText)
            Text("Aliases match only when the whole phrase matches, case-insensitively. Reserved built-in commands are rejected.")
              .font(.system(size: 11))
              .foregroundStyle(.secondary)
            Divider()
            if draft.triggers.isEmpty {
              Text("No triggers. Add one only when you want this workflow to run without a manual request.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            ForEach(draft.triggers.indices, id: \.self) { index in
              TriggerRow(trigger: $draft.triggers[index]) {
                draft.triggers.remove(at: index)
              }
            }
            Menu("Add trigger") {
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
            }
            .controlSize(.small)
            Text("Calendar triggers need a host-wired calendar source. Clipboard triggers read only the change counter, never clipboard contents. Untrusted imports stay disabled.")
              .font(.system(size: 11))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        if !errorMessage.isEmpty {
          Text(errorMessage)
            .font(.system(size: 12))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }

        HStack {
          Button("Save workflow") {
            errorMessage = ""
            if let message = onSave(draft) {
              errorMessage = message
            }
          }
          .buttonStyle(.borderedProminent)
          Button("Validate") {
            do {
              let clean = try draft.buildWorkflow()
              errorMessage = "Valid · \(clean.actions.count) actions · \(clean.triggers.count) triggers"
            } catch {
              errorMessage = error.localizedDescription
            }
          }
          Spacer()
          if let built = try? draft.buildWorkflow() {
            Button("Export this workflow…") { onExport(built) }
          }
        }
      }
      .padding(16)
    }
  }

}

private struct ParameterRow: View {
  @Binding var parameter: WorkflowParameter
  let onRemove: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        TextField("key", text: $parameter.key)
          .frame(width: 120)
        TextField("Label", text: $parameter.label)
        Picker("Kind", selection: $parameter.kind) {
          ForEach(WorkflowParameterKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .labelsHidden()
        .frame(width: 90)
        Button(role: .destructive) { onRemove() } label: { Image(systemName: "trash") }
          .buttonStyle(.borderless)
      }
      HStack {
        TextField("Default value", text: $parameter.defaultValue)
          .disabled(parameter.isSensitive)
        Toggle("Required", isOn: $parameter.isRequired)
        Toggle("Sensitive (no default stored)", isOn: $parameter.isSensitive)
          .onChange(of: parameter.isSensitive) { _, sensitive in
            if sensitive { parameter.defaultValue = "" }
          }
      }
      if parameter.kind == .choice {
        TextField(
          "Choices (comma separated)",
          text: Binding(
            get: { parameter.choices.joined(separator: ", ") },
            set: { parameter.choices = parseCommaList($0) }))
      }
      HStack {
        Text("Max length")
        TextField(
          "Max length", value: $parameter.maxLength, format: .number
        )
        .frame(width: 80)
      }
    }
    .padding(8)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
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
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Picker("Action kind", selection: $action.kind) {
          ForEach(WorkflowActionDraftKind.allCases) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .frame(width: 180)
        Spacer()
        Button(role: .destructive) { onRemove() } label: { Image(systemName: "trash") }
          .buttonStyle(.borderless)
      }
      switch action.kind {
      case .openApp:
        TextField("App name", text: $action.text)
      case .search:
        TextField("Search query or {{parameter}}", text: $action.text)
      case .openURL:
        TextField("https://example.com", text: $action.text)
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
        TextField("Control label or {{parameter}}", text: $action.label)
        Picker("Control kind", selection: $action.controlKindRaw) {
          ForEach(Self.controlKinds.indices, id: \.self) { index in
            Text(Self.controlKinds[index].1).tag(Self.controlKinds[index].0)
          }
        }
      case .type:
        TextField("Field label or {{parameter}}", text: $action.label)
        Picker("Control kind", selection: $action.controlKindRaw) {
          ForEach(Self.controlKinds.indices, id: \.self) { index in
            Text(Self.controlKinds[index].1).tag(Self.controlKinds[index].0)
          }
        }
        TextField("Text or {{parameter}}", text: $action.value)
        Toggle("Press Return after typing", isOn: $action.submit)
      }
    }
    .padding(8)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct TriggerRow: View {
  @Binding var trigger: WorkflowTrigger
  let onRemove: () -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 6) {
        switch trigger {
        case .schedule(let schedule):
          scheduleEditor(schedule)
        case .appLaunch(let app):
          TextField(
            "App name", text: Binding(get: { app }, set: { trigger = .appLaunch(app: $0) }))
        case .fileFolder(let path, let changes):
          TextField(
            "Absolute or ~ path", text: Binding(get: { path }, set: { trigger = .fileFolder(path: $0, changes: changes) }))
          HStack {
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
            }
          }
        case .calendar(let event, let calendarID, let titleContains):
          Picker(
            "Event", selection: Binding(
              get: { event }, set: { trigger = .calendar(event: $0, calendarID: calendarID, titleContains: titleContains) })
          ) {
            ForEach(CalendarTriggerEvent.allCases, id: \.self) { Text($0.rawValue).tag($0) }
          }
          TextField(
            "Calendar identifier (optional)",
            text: Binding(
              get: { calendarID ?? "" },
              set: { trigger = .calendar(event: event, calendarID: $0.isEmpty ? nil : $0, titleContains: titleContains) }))
          TextField(
            "Title contains (optional)",
            text: Binding(
              get: { titleContains ?? "" },
              set: { trigger = .calendar(event: event, calendarID: calendarID, titleContains: $0.isEmpty ? nil : $0) }))
        case .clipboardChange(_):
          Label(
            "Clipboard changes — explicit opt-in. Only the change counter is observed; contents are never read.",
            systemImage: "doc.on.clipboard")
            .font(.system(size: 11.5))
        }
      }
      Spacer(minLength: 4)
      Button(role: .destructive) { onRemove() } label: { Image(systemName: "trash") }
        .buttonStyle(.borderless)
    }
    .padding(8)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder private func scheduleEditor(_ schedule: WorkflowSchedule) -> some View {
    switch schedule {
    case .once(let at):
      DatePicker(
        "Fire once",
        selection: Binding(get: { at }, set: { trigger = .schedule(.once($0)) }),
        displayedComponents: [.date, .hourAndMinute])
    case .daily(let hour, let minute, let timeZone):
      HStack {
        Text("Daily")
        TextField(
          "Hour", value: Binding(
            get: { hour }, set: { trigger = .schedule(.daily(hour: $0, minute: minute, timeZone: timeZone)) }),
          format: .number
        )
        .frame(width: 44)
        Text(":")
        TextField(
          "Minute", value: Binding(
            get: { minute }, set: { trigger = .schedule(.daily(hour: hour, minute: $0, timeZone: timeZone)) }),
          format: .number
        )
        .frame(width: 44)
        TextField(
          "Time zone (optional)",
          text: Binding(
            get: { timeZone ?? "" },
            set: { trigger = .schedule(.daily(hour: hour, minute: minute, timeZone: $0.isEmpty ? nil : $0)) }))
      }
    case .weekly(let weekdays, let hour, let minute, let timeZone):
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("Weekly")
          TextField(
            "Weekdays 1=Sun…7=Sat",
            text: Binding(
              get: { weekdays.map(String.init).joined(separator: ",") },
              set: { raw in
                let days = raw.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                  .filter { (1...7).contains($0) }
                trigger = .schedule(.weekly(weekdays: days, hour: hour, minute: minute, timeZone: timeZone))
              }))
        }
        HStack {
          Text("Time")
          TextField(
            "Hour", value: Binding(
              get: { hour }, set: { trigger = .schedule(.weekly(weekdays: weekdays, hour: $0, minute: minute, timeZone: timeZone)) }),
            format: .number
          )
          .frame(width: 44)
          Text(":")
          TextField(
            "Minute", value: Binding(
              get: { minute }, set: { trigger = .schedule(.weekly(weekdays: weekdays, hour: hour, minute: $0, timeZone: timeZone)) }),
            format: .number
          )
          .frame(width: 44)
          TextField(
            "Time zone (optional)",
            text: Binding(
              get: { timeZone ?? "" },
              set: { trigger = .schedule(.weekly(weekdays: weekdays, hour: hour, minute: minute, timeZone: $0.isEmpty ? nil : $0)) }))
        }
      }
    case .interval(let seconds):
      HStack {
        Text("Every")
        TextField(
          "Seconds", value: Binding(
            get: { seconds }, set: { trigger = .schedule(.interval(seconds: max(1, $0))) }),
          format: .number
        )
        .frame(width: 90)
        Text("seconds (60 s to 7 days)")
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
            .font(.headline)
          Spacer()
          Button("New quicklink") {
            errorMessage = ""
            draft = QuicklinkDraft(nil)
          }
        }
        Text(
          "A quicklink runs a workflow, opens a website, or launches an app from a custom voice phrase. Imported quicklinks stay disabled until reviewed and enabled."
        )
        .font(.system(size: 12))
        .foregroundStyle(.secondary)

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
          Text("No quicklinks yet.")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
      }
      .padding(16)
    }
  }

  private func quicklinkRow(_ quicklink: Quicklink) -> some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(quicklink.name)
          .font(.system(size: 12.5, weight: .semibold))
        Text("“\(quicklink.phrase)” · \(destination(quicklink.action))")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
        if quicklink.trust == .untrustedImport {
          Text("Imported · needs review (disabled)")
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.orange)
        }
      }
      Spacer()
      if quicklink.trust == .untrustedImport {
        Button("Review") { controller.reviewImportedQuicklink(id: quicklink.id) }
          .controlSize(.small)
      }
      Toggle(
        "Enabled",
        isOn: Binding(
          get: { quicklink.isEnabled },
          set: { controller.setQuicklinkEnabled(id: quicklink.id, enabled: $0) })
      )
      .labelsHidden()
      .toggleStyle(.switch)
      .controlSize(.small)
      .disabled(quicklink.trust == .untrustedImport)
      Button("Edit") {
        errorMessage = ""
        draft = QuicklinkDraft(quicklink)
      }
      .controlSize(.small)
      Button(role: .destructive) { controller.deleteQuicklink(id: quicklink.id) } label: {
        Image(systemName: "trash")
      }
      .buttonStyle(.borderless)
    }
    .padding(10)
    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
  }

  private func destination(_ action: QuicklinkAction) -> String {
    switch action {
    case .workflow: return "workflow"
    case .url(let url): return url.host ?? "website"
    case .openApp(let app): return "open \(app)"
    }
  }

  @ViewBuilder private func quicklinkEditor(_ draft: Binding<QuicklinkDraft>) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(draft.wrappedValue.name.isEmpty ? "New quicklink" : "Edit quicklink")
        .font(.system(size: 12, weight: .semibold))
      TextField("Name", text: draft.name)
      TextField("Voice phrase", text: draft.phrase)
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
        TextField("https://example.com", text: draft.urlText)
      default:
        TextField("App name", text: draft.appName)
      }
      HStack {
        Toggle("Enabled", isOn: draft.isEnabled)
          .disabled(draft.wrappedValue.trust == .untrustedImport)
        Spacer()
        Button("Cancel") { self.draft = nil }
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
        .buttonStyle(.borderedProminent)
      }
      if !errorMessage.isEmpty {
        Text(errorMessage)
          .font(.system(size: 11.5))
          .foregroundStyle(.red)
      }
    }
    .padding(10)
    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
  }
}
