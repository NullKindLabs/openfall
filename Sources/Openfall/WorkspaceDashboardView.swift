import AppKit
import OpenfallCore
import SwiftUI
import UniformTypeIdentifiers

private enum WorkspaceHistoryFilter: String, CaseIterable, Identifiable {
  case all = "All"
  case completed = "Completed"
  case failed = "Failed"
  case stopped = "Stopped"
  case favorites = "Favorites"

  var id: String { rawValue }
}

/// Accessible Airflow workspace dashboard: active tasks, pending approvals, queue, searchable
/// history, favorites, workflows, execution timelines, replay/screenshot history, retry/resume,
/// redacted diagnostics, usage cost, latency, privacy indicator and emergency stop.
struct WorkspaceDashboardView: View {
  @Bindable var workspace: WorkspaceController
  @Bindable var privacy: PrivacyController
  @Bindable var memory: MemoryController
  @Bindable var capture: ScreenCaptureController
  @Environment(\.dismiss) private var dismiss

  @State private var searchText = ""
  @State private var historyFilter: WorkspaceHistoryFilter = .all
  @State private var newTaskText = ""
  @State private var expandedTimelineIDs: Set<UUID> = []
  @State private var diagnosticsText = ""
  @State private var showsDiagnostics = false
  @State private var statusMessage = ""

  private var filteredHistory: [WorkspaceTask] {
    if historyFilter == .favorites {
      return workspace.search(
        text: searchText, favoritesOnly: true, sort: .newest, includeActive: false)
    }
    let statuses: Set<TaskStatus>
    switch historyFilter {
    case .all: statuses = []
    case .completed: statuses = [.completed]
    case .failed: statuses = [.failed]
    case .stopped: statuses = [.stopped, .cancelled]
    case .favorites: statuses = []
    }
    return workspace.search(
      text: searchText, statuses: statuses, sort: .newest, includeActive: false)
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Rectangle().fill(Look.line).frame(height: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          indicatorStrip
          metricsSection
          activeSection
          queueSection
          historySection
          workflowsSection
          mediaSection
          diagnosticsSection
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 18)
        .frame(maxWidth: 980, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .frame(minWidth: 680, idealWidth: 820, minHeight: 540, idealHeight: 680)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onAppear {
      privacy.refreshIndicator(captureStatus: capture.status, isListening: false)
      workspace.syncReplays(from: capture.replays)
    }
    .onChange(of: capture.status) { _, status in
      privacy.refreshIndicator(captureStatus: status)
    }
    .onChange(of: capture.replays) { _, replays in
      workspace.syncReplays(from: replays)
    }
    .sheet(isPresented: $showsDiagnostics) {
      diagnosticsSheet
    }
  }

  private var header: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Workspace")
          .font(Look.ours(18, .semibold))
          .foregroundStyle(Look.ink)
        Text("Tasks, approvals, history, media and performance — all local unless you approve remote work.")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
      }
      .accessibilityElement(children: .combine)
      Spacer(minLength: 8)
      CaptureStatusPill(capture: capture)
      Button("Done") { dismiss() }
        .buttonStyle(WordButton(isMain: true))
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close workspace dashboard")
    }
    .padding(.horizontal, 22)
    .padding(.vertical, 14)
  }

  private var indicatorStrip: some View {
    let indicator = privacy.indicator
    return HStack(alignment: .top, spacing: 12) {
      Image(systemName: indicator.symbol)
        .font(Look.ours(15, .semibold))
        .foregroundStyle(indicatorTint(indicator.level))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(indicator.title)
          .font(Look.ours(13.5, .semibold))
          .foregroundStyle(Look.ink)
        Text(indicator.detail)
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
        if indicator.isReadOnly || indicator.isPrivateMode || indicator.memoryEnabled {
          HStack(spacing: 6) {
            if indicator.isReadOnly { badge("Read-only", symbol: "lock.fill") }
            if indicator.isPrivateMode { badge("Private mode", symbol: "eye.slash") }
            if indicator.memoryEnabled { badge("Local memory on", symbol: "brain") }
          }
          .padding(.top, 2)
        }
      }
      Spacer(minLength: 10)
      VStack(alignment: .trailing, spacing: 8) {
        Button("Emergency stop") {
          privacy.emergencyStop()
          statusMessage = "Emergency stop requested: tasks, capture, and recordings are stopping."
        }
        .buttonStyle(WordButton(isDestructive: true))
        .accessibilityLabel("Emergency stop all capture and tasks")
        .accessibilityHint("Immediately stops active tasks, screen capture, and local recording.")
        Text("Stops tasks, capture, and local recording immediately.")
          .font(Look.ours(10.5))
          .foregroundStyle(Look.quiet)
          .multilineTextAlignment(.trailing)
      }
    }
    .padding(14)
    .background(Look.surface.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
    .accessibilityElement(children: .contain)
  }

  private var metricsSection: some View {
    let usage = workspace.usageSummary
    let latency = workspace.latencySummary
    return VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Usage & performance", symbol: "gauge.with.dots.needle.67percent")
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], spacing: 10) {
        metricCard("Requests", "\(usage.requestCount)", detail: "\(usage.totalTokens) tokens")
        metricCard(
          "Estimated cost",
          usage.costLabel,
          detail: usage.pricedRecordCount > 0
            ? "\(usage.pricedRecordCount) priced · \(usage.unpricedRecordCount) unpriced"
            : "No pricing table configured")
        metricCard(
          "Average latency",
          latency.count > 0 ? formatMs(latency.averageTotalMs) : "—",
          detail: latency.count > 0 ? "p95 \(formatMs(latency.p95TotalMs))" : "No completed tasks yet")
        metricCard(
          "Model / action",
          latency.count > 0 ? "\(formatMs(latency.averageModelMs)) / \(formatMs(latency.averageActionMs))" : "—",
          detail: latency.averageTokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "No token timing")
      }
    }
  }

  private var activeSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        sectionTitle("Active tasks & pending approvals", symbol: "bolt.circle")
        Spacer()
        Text("\(workspace.activeTasks.count) active · \(workspace.pendingApprovals.count) pending")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
      let active = workspace.activeTasks
      if active.isEmpty && workspace.pendingApprovals.isEmpty {
        emptyCard("Nothing is running right now.")
      } else {
        ForEach(active) { task in
          activeTaskCard(task)
        }
        let orphanApprovals = workspace.pendingApprovals.filter { approval in
          !active.contains(where: { $0.id == approval.taskID })
        }
        ForEach(orphanApprovals) { approval in
          approvalCard(approval)
        }
      }
    }
  }

  private func activeTaskCard(_ task: WorkspaceTask) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: task.status.symbol)
          .foregroundStyle(indicatorTint(task.status == .pendingApproval ? .attention : .active))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(task.title)
            .font(Look.ours(13.5, .semibold))
            .foregroundStyle(Look.ink)
          Text("\(task.status.title) · \(task.origin.title) · attempt \(task.attempt) · \(task.durationLabel) · \(task.tokenCount) tokens")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
        }
        Spacer(minLength: 8)
        Button(task.status == .pendingApproval ? "Decline & stop" : "Stop") {
          workspace.stopTask(taskID: task.id)
        }
        .buttonStyle(WordButton(isDestructive: true))
        .accessibilityLabel("Stop task \(task.title)")
      }
      if let approval = workspace.pendingApproval(for: task.id) {
        Divider().overlay(Look.line)
        approvalRow(approval)
      }
      timelineDisclosure(task)
    }
    .padding(14)
    .background(Look.surface.opacity(0.80), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("\(task.status.title): \(task.title)")
  }

  private func approvalCard(_ approval: PendingApproval) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      approvalRow(approval)
    }
    .padding(14)
    .background(Look.danger.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.amber.opacity(0.4), lineWidth: 0.9)
    }
  }

  private func approvalRow(_ approval: PendingApproval) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Image(systemName: "hand.raised.fill")
          .foregroundStyle(Look.amber)
          .accessibilityHidden(true)
        Text(approval.kind.title)
          .font(Look.ours(12.5, .semibold))
          .foregroundStyle(Look.ink)
      }
      Text(approval.summary)
        .font(Look.ours(13, .medium))
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
      Text(approval.reason)
        .font(Look.ours(12))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
      if approval.kind == .question {
        Text("Answer in the request bar; workspace approvals never accept typed consent.")
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
      } else if approval.kind == .visualConsent {
        HStack(spacing: 8) {
          Button("Allow screenshot upload") {
            _ = workspace.approvePending(approvalID: approval.id, approved: true)
          }
          .buttonStyle(WordButton(isMain: true))
          .accessibilityLabel("Allow screenshot upload for \(approval.summary)")
          Button("Decline") {
            _ = workspace.approvePending(approvalID: approval.id, approved: false)
          }
          .buttonStyle(WordButton(isDestructive: true))
        }
      } else {
        HStack(spacing: 8) {
          Button("Approve") {
            _ = workspace.approvePending(approvalID: approval.id, approved: true)
          }
          .buttonStyle(WordButton(isMain: true))
          .accessibilityLabel("Approve \(approval.summary)")
          Button("Decline") {
            _ = workspace.approvePending(approvalID: approval.id, approved: false)
          }
          .buttonStyle(WordButton(isDestructive: true))
          .accessibilityLabel("Decline \(approval.summary)")
        }
      }
    }
  }

  private var queueSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        sectionTitle("Queue", symbol: "list.bullet.rectangle")
        Spacer()
        if !workspace.queuedTasks.isEmpty {
          Button("Start next") {
            if let problem = workspace.startNextQueued() {
              statusMessage = problem
            }
          }
          .buttonStyle(WordButton(isMain: true))
          .accessibilityLabel("Start next queued task")
        }
      }
      HStack(spacing: 8) {
        TextField("Add a task to the queue", text: $newTaskText)
          .textFieldStyle(.roundedBorder)
          .font(Look.yours(13))
          .accessibilityLabel("New queued task")
          .onSubmit { addQueuedTask() }
        Button("Add") { addQueuedTask() }
          .buttonStyle(WordButton())
          .accessibilityLabel("Add task to queue")
        Button("Run now") {
          let goal = newTaskText
          if let problem = workspace.runNow(goal: goal) {
            statusMessage = problem
          } else {
            newTaskText = ""
          }
        }
        .buttonStyle(WordButton())
        .disabled(newTaskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        .accessibilityLabel("Run task now")
      }
      if workspace.queuedTasks.isEmpty {
        emptyCard("Queue is empty. Add tasks to run them one after another.")
      } else {
        ForEach(workspace.queuedTasks) { task in
          HStack(spacing: 10) {
            Image(systemName: "clock")
              .foregroundStyle(Look.quiet)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text(task.title)
                .font(Look.ours(12.5, .medium))
                .foregroundStyle(Look.ink)
              Text("Queued \(task.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(task.origin.title)")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
            }
            Spacer(minLength: 8)
            Button("Remove") { _ = workspace.cancelQueued(taskID: task.id) }
              .buttonStyle(WordButton(isDestructive: true))
              .accessibilityLabel("Remove \(task.title) from queue")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 9)
          .background(Look.surface.opacity(0.62), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
              .strokeBorder(Look.line, lineWidth: 0.8)
          }
        }
      }
      if !statusMessage.isEmpty {
        Text(statusMessage)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
    }
  }

  private var historySection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        sectionTitle("History & favorites", symbol: "clock.arrow.circlepath")
        Spacer()
        if !workspace.historyTasks.isEmpty {
          Button("Clear history") { workspace.clearHistory() }
            .buttonStyle(WordButton(isDestructive: true))
            .accessibilityLabel("Clear finished task history")
        }
      }
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(Look.quiet)
          .accessibilityHidden(true)
        TextField("Search tasks, results, actions, apps", text: $searchText)
          .textFieldStyle(.roundedBorder)
          .font(Look.ours(12.5))
          .accessibilityLabel("Search task history")
        Picker("Filter", selection: $historyFilter) {
          ForEach(WorkspaceHistoryFilter.allCases) { filter in
            Text(filter.rawValue).tag(filter)
          }
        }
        .labelsHidden()
        .frame(width: 130)
        .accessibilityLabel("History filter")
      }
      let results = filteredHistory
      if results.isEmpty {
        emptyCard(workspace.favoriteTasks.isEmpty
          ? "No matching tasks yet."
          : "No matching tasks. Star a task to keep it in favorites.")
      } else {
        ForEach(results) { task in
          historyRow(task)
        }
      }
    }
  }

  private func historyRow(_ task: WorkspaceTask) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: task.status.symbol)
          .foregroundStyle(statusTint(task.status))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(task.title)
            .font(Look.ours(13, .medium))
            .foregroundStyle(Look.ink)
            .lineLimit(2)
          Text("\(task.status.title) · \(task.origin.title) · \(task.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(task.durationLabel) · \(task.tokenCount) tokens")
            .font(Look.ours(11))
            .foregroundStyle(Look.quiet)
          if let result = task.resultSummary, !result.isEmpty {
            Text(result)
              .font(Look.ours(12))
              .foregroundStyle(Look.quiet)
              .lineLimit(3)
          }
          if let error = task.errorSummary, !error.isEmpty {
            Text(error)
              .font(Look.ours(12))
              .foregroundStyle(Look.danger)
              .lineLimit(2)
          }
        }
        Spacer(minLength: 8)
        Button {
          _ = workspace.toggleFavorite(taskID: task.id)
        } label: {
          Image(systemName: task.favorite ? "star.fill" : "star")
            .foregroundStyle(task.favorite ? Look.amber : Look.quiet)
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel(task.favorite ? "Remove \(task.title) from favorites" : "Add \(task.title) to favorites")
        .accessibilityValue(task.favorite ? "Favorite" : "Not favorite")
      }
      HStack(spacing: 8) {
        Button("Timeline") {
          if expandedTimelineIDs.contains(task.id) {
            expandedTimelineIDs.remove(task.id)
          } else {
            expandedTimelineIDs.insert(task.id)
          }
        }
        .buttonStyle(WordButton())
        .accessibilityLabel(expandedTimelineIDs.contains(task.id) ? "Hide timeline for \(task.title)" : "Show timeline for \(task.title)")
        Button("Retry") {
          if let problem = workspace.requestRetry(taskID: task.id) { statusMessage = problem }
        }
        .buttonStyle(WordButton())
        .accessibilityLabel("Retry \(task.title)")
        if task.canResume {
          Button("Resume") {
            if let problem = workspace.requestResume(taskID: task.id) { statusMessage = problem }
          }
          .buttonStyle(WordButton(isMain: true))
          .accessibilityLabel("Resume \(task.title)")
        }
        Spacer(minLength: 8)
        Button("Delete") { workspace.deleteTask(id: task.id) }
          .buttonStyle(WordButton(isDestructive: true))
          .accessibilityLabel("Delete \(task.title) from history")
      }
      if expandedTimelineIDs.contains(task.id) {
        timelineList(task)
      }
    }
    .padding(13)
    .background(Look.surface.opacity(0.70), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 13, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
  }

  private var workflowsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Workflows", symbol: "square.stack.3d.up")
      if workspace.workflows.isEmpty {
        emptyCard("No saved workflows. Save a checklist from the step-by-step window to see it here.")
      } else {
        ForEach(workspace.workflows) { workflow in
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              Text(workflow.name)
                .font(Look.ours(12.5, .medium))
                .foregroundStyle(Look.ink)
              Text("\(workflow.target) · \(workflow.plan.steps.count) step(s)")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
            }
            Spacer(minLength: 8)
            Button("Run workflow") {
              if let problem = workspace.runWorkflow(workflow) { statusMessage = problem }
            }
            .buttonStyle(WordButton())
            .accessibilityLabel("Run workflow \(workflow.name)")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 9)
          .background(Look.surface.opacity(0.62), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
              .strokeBorder(Look.line, lineWidth: 0.8)
          }
        }
      }
    }
  }

  private var mediaSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Replay & screenshot history", symbol: "film.stack")
      Text("Replay recordings and screenshot history are optional and local. Screenshots in history are metadata only unless you opt in to local redacted files.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
      if workspace.screenshots.isEmpty {
        emptyCard("No screenshot history yet.")
      } else {
        ForEach(workspace.screenshots) { entry in
          HStack(spacing: 10) {
            Image(systemName: "photo")
              .foregroundStyle(Look.quiet)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text(entry.targetAppName)
                .font(Look.ours(12.5, .medium))
                .foregroundStyle(Look.ink)
              Text("\(entry.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(entry.width)×\(entry.height) · \(entry.sizeLabel) · \(entry.redactionSummary)")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
            }
            Spacer(minLength: 8)
            Button("Delete") { workspace.deleteScreenshot(id: entry.id) }
              .buttonStyle(WordButton(isDestructive: true))
              .accessibilityLabel("Delete screenshot record from \(entry.targetAppName)")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Look.surface.opacity(0.62), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
              .strokeBorder(Look.line, lineWidth: 0.8)
          }
        }
      }
      if workspace.replays.isEmpty {
        emptyCard("No local replay history yet.")
      } else {
        ForEach(workspace.replays) { replay in
          HStack(spacing: 10) {
            Image(systemName: "film")
              .foregroundStyle(Look.quiet)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text(replay.targetLabel)
                .font(Look.ours(12.5, .medium))
                .foregroundStyle(Look.ink)
              Text("\(replay.endedAt.formatted(date: .abbreviated, time: .shortened)) · \(Int(replay.durationSeconds))s · \(replay.sizeLabel) · \(replay.mode.title) · \(replay.sampledFrameCount) sampled")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
              Text(replay.stoppedReason)
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
            }
            Spacer(minLength: 8)
            Button("Delete") { workspace.deleteReplay(id: replay.id) }
              .buttonStyle(WordButton(isDestructive: true))
              .accessibilityLabel("Delete local replay for \(replay.targetLabel)")
          }
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(Look.surface.opacity(0.62), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
              .strokeBorder(Look.line, lineWidth: 0.8)
          }
        }
        Button("Delete all replays") { workspace.deleteAllReplays() }
          .buttonStyle(WordButton(isDestructive: true))
          .accessibilityLabel("Delete all local replay recordings")
      }
    }
  }

  private var diagnosticsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      sectionTitle("Diagnostics", symbol: "doc.text.magnifyingglass")
      Text("Export a redacted JSON report with task summaries, timeline, usage, latency, network hosts, and media metadata. Credentials, raw prompts, hidden reasoning, and pixels are never included.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Button("Export redacted diagnostics") {
          diagnosticsText = workspace.exportDiagnostics()
          showsDiagnostics = true
        }
        .buttonStyle(WordButton())
        .accessibilityLabel("Export redacted diagnostics")
        Button("Copy last export") {
          let text = workspace.lastDiagnostics ?? workspace.exportDiagnostics()
          diagnosticsText = text
          copyToPasteboard(text)
          statusMessage = "Redacted diagnostics copied to the clipboard."
        }
        .buttonStyle(WordButton())
        .accessibilityLabel("Copy redacted diagnostics to clipboard")
      }
    }
  }

  private var diagnosticsSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Redacted diagnostics")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
        Spacer()
        Button("Copy") {
          copyToPasteboard(diagnosticsText)
        }
        .buttonStyle(WordButton())
        Button("Save…") { saveDiagnostics() }
          .buttonStyle(WordButton())
        Button("Close") { showsDiagnostics = false }
          .buttonStyle(WordButton(isMain: true))
          .keyboardShortcut(.cancelAction)
      }
      Text("Review before sharing. This export is already redacted and works offline.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
      ScrollView {
        Text(diagnosticsText)
          .font(Look.mono(11))
          .foregroundStyle(Look.ink)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
      }
      .background(Look.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
      .accessibilityLabel("Redacted diagnostics JSON")
    }
    .padding(20)
    .frame(minWidth: 540, idealWidth: 680, minHeight: 380, idealHeight: 480)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
  }

  // MARK: Helpers

  private func addQueuedTask() {
    let goal = newTaskText
    guard workspace.enqueue(goal: goal) != nil else { return }
    newTaskText = ""
  }

  private func sectionTitle(_ title: String, symbol: String) -> some View {
    Label(title, systemImage: symbol)
      .font(Look.ours(13, .semibold))
      .foregroundStyle(Look.ink)
      .accessibilityAddTraits(.isHeader)
  }

  private func metricCard(_ title: String, _ value: String, detail: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(Look.ours(11, .medium))
        .foregroundStyle(Look.quiet)
      Text(value)
        .font(Look.ours(16, .semibold))
        .foregroundStyle(Look.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
      Text(detail)
        .font(Look.ours(10.5))
        .foregroundStyle(Look.quiet)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(11)
    .background(Look.surface.opacity(0.70), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(title): \(value). \(detail)")
  }

  private func emptyCard(_ text: String) -> some View {
    Text(text)
      .font(Look.ours(12))
      .foregroundStyle(Look.quiet)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(12)
      .background(Look.surface.opacity(0.52), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.8)
      }
  }

  private func badge(_ text: String, symbol: String) -> some View {
    Label(text, systemImage: symbol)
      .font(Look.ours(10.5, .medium))
      .foregroundStyle(Look.ink)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(Look.fill, in: Capsule())
  }

  @ViewBuilder private func timelineDisclosure(_ task: WorkspaceTask) -> some View {
    DisclosureGroup("Timeline (\(task.timeline.count))") {
      timelineList(task)
        .padding(.top, 6)
    }
    .font(Look.ours(11.5, .medium))
    .foregroundStyle(Look.quiet)
  }

  private func timelineList(_ task: WorkspaceTask) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      if task.timeline.isEmpty {
        Text("No timeline events recorded.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(task.timeline) { event in
          HStack(alignment: .top, spacing: 8) {
            Text(event.timestamp.formatted(date: .omitted, time: .standard))
              .font(Look.mono(10.5))
              .foregroundStyle(Look.quiet)
              .frame(width: 74, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
              Text(event.kind.title)
                .font(Look.ours(11, .semibold))
                .foregroundStyle(Look.ink)
              Text(event.summary)
                .font(Look.ours(11.5))
                .foregroundStyle(Look.quiet)
                .fixedSize(horizontal: false, vertical: true)
              if let duration = event.durationMs {
                Text(formatMs(Double(duration)))
                  .font(Look.mono(10))
                  .foregroundStyle(Look.quiet)
              }
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel("\(event.kind.title) at \(event.timestamp.formatted(date: .omitted, time: .standard)): \(event.summary)")
        }
      }
    }
    .padding(10)
    .background(Look.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func indicatorTint(_ level: PrivacyIndicator.Level) -> Color {
    switch level {
    case .quiet: Look.quiet
    case .active: Look.falls
    case .attention: Look.amber
    case .danger: Look.danger
    }
  }

  private func statusTint(_ status: TaskStatus) -> Color {
    switch status {
    case .completed: Look.moss
    case .failed: Look.danger
    case .pendingApproval: Look.amber
    case .running: Look.falls
    case .queued, .paused, .stopped, .cancelled: Look.quiet
    }
  }

  private func formatMs(_ value: Double) -> String {
    if value >= 1000 { return String(format: "%.1f s", value / 1000) }
    return String(format: "%.0f ms", value)
  }

  private func copyToPasteboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  private func saveDiagnostics() {
    let panel = NSSavePanel()
    panel.title = "Save redacted diagnostics"
    panel.nameFieldStringValue = "windwake-diagnostics.json"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      try Data(diagnosticsText.utf8).write(to: url, options: [.atomic])
      statusMessage = "Saved redacted diagnostics to \(url.lastPathComponent)."
    } catch {
      statusMessage = "Could not save diagnostics: \(error.localizedDescription)"
    }
  }
}
