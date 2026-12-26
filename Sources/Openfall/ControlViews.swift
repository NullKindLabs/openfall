import AppKit
import OpenfallCore
import SwiftUI

/// VoiceOver announcements for control state changes that have no focus change of their own.
enum ControlAccessibility {
  @MainActor static func announce(_ text: String) {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    NSAccessibility.post(
      element: NSApplication.shared,
      notification: .announcementRequested,
      userInfo: [
        .announcement: clean,
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])
  }
}

/// Complete desktop-control surface: pause/resume, live steering, mouse takeover and return,
/// undo, paces, background work, numbered elements, pointer grid, dwell clicking and explanations.
///
/// Built for embedding in `Panel`, a popover or the settings window. Every control has an
/// accessible label and hint, never relies on color alone and thickens borders when Increase
/// Contrast is on. Buttons are ordinary focusable controls reachable with Tab and VoiceOver.
struct ControlCenterView: View {
  let agent: AgentController
  @Environment(\.colorSchemeContrast) private var contrast
  @State private var steerText = ""

  private var status: ControlStatus { agent.controlStatus }
  private var isHighContrast: Bool { contrast == .increased || agent.highContrastOverlay }
  private var strokeWidth: CGFloat { isHighContrast ? 1.6 : 1 }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      if agent.loop.isPaused || agent.pointerTakenOver { pausedBanner }
      if agent.loop.state.isActive { steerRow }
      if agent.loop.state.isActive || agent.pointerTakenOver { taskButtons }
      Divider().opacity(0.4)
      pointerSection
      Divider().opacity(0.4)
      pacingSection
      if !agent.lastControlMessage.isEmpty || !agent.lastExplanation.isEmpty { messageSection }
    }
    .padding(14)
    .background(
      Look.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 16, style: .continuous)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 16, style: .continuous)
        .strokeBorder(Look.surfaceStroke, lineWidth: strokeWidth)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Desktop control")
  }

  private var statusIcon: String {
    switch status.activity {
    case .idle: "circle"
    case .working: "arrow.trianglehead.2.clockwise"
    case .paused: "pause.circle.fill"
    case .awaitingUser: "hand.raised.fill"
    case .mouseTakenOver: "cursorarrow"
    case .finished: "checkmark.circle.fill"
    case .stopped: "stop.circle"
    }
  }

  private var statusColor: Color {
    switch status.activity {
    case .idle, .finished, .stopped: Look.quiet
    case .working: Look.falls
    case .paused, .awaitingUser, .mouseTakenOver: Look.amber
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Image(systemName: statusIcon)
        .font(Look.ours(13, .semibold))
        .foregroundStyle(statusColor)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text("Control")
          .font(Look.ours(13.5, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Text(status.badgeText)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .accessibilityLabel("Windwake is \(status.badgeText)")
      }
      Spacer(minLength: 0)
    }
  }

  private var pausedBanner: some View {
    var text = agent.loop.pauseReason.isEmpty ? "Paused. Nothing new runs until you resume." : agent.loop.pauseReason
    if agent.pointerTakenOver {
      text = "You have the mouse. Windwake is paused until you hand it back."
    }
    return HStack(alignment: .top, spacing: 7) {
      Image(systemName: agent.pointerTakenOver ? "cursorarrow" : "pause.circle.fill")
        .font(Look.ours(12, .semibold))
        .foregroundStyle(Look.amber)
        .accessibilityHidden(true)
      Text(text)
        .font(Look.ours(12))
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Look.amber.opacity(0.38), lineWidth: strokeWidth)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Paused. \(text)")
  }

  private var steerRow: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        TextField("Tell Windwake what to change…", text: $steerText)
          .textFieldStyle(.plain)
          .font(Look.ours(12.5))
          .foregroundStyle(Look.ink)
          .padding(.horizontal, 10)
          .frame(height: 30)
          .background(Look.fill, in: Capsule())
          .overlay { Capsule().strokeBorder(Look.line, lineWidth: strokeWidth) }
          .onSubmit(sendSteer)
          .accessibilityLabel("Live instruction")
          .accessibilityHint("Applies before the next step. It never approves a pending question.")
        Button("Steer", action: sendSteer)
          .buttonStyle(WordButton(isMain: true))
          .disabled(steerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .accessibilityHint("Queues this instruction for the next step.")
      }
      Text(steerFootnote)
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private var steerFootnote: String {
    var parts: [String] = []
    if status.pendingSteering == 1 {
      parts.append("1 instruction queued for the next step.")
    } else if status.pendingSteering > 1 {
      parts.append("\(status.pendingSteering) instructions queued for the next step.")
    }
    parts.append("Steering never approves a pending question.")
    if agent.loop.isPaused { parts.append("It applies after you resume.") }
    return parts.joined(separator: " ")
  }

  private var taskButtons: some View {
    HStack(spacing: 7) {
      if agent.pointerTakenOver {
        Button {
          _ = agent.returnControl()
        } label: {
          Label("Hand back mouse", systemImage: "cursorarrow.click.2")
        }
        .buttonStyle(WordButton(isMain: true))
        .accessibilityHint("Gives the pointer back and resumes the paused task.")
      } else if agent.loop.isPaused {
        Button {
          _ = agent.resume()
        } label: {
          Label("Resume", systemImage: "play.fill")
        }
        .buttonStyle(WordButton(isMain: true))
        .accessibilityHint("Continues from the same step.")
        stopButton
      } else {
        Button {
          _ = agent.pause()
        } label: {
          Label("Pause", systemImage: "pause.fill")
        }
        .buttonStyle(WordButton())
        .disabled(!agent.loop.canPause)
        .accessibilityHint("Pauses before the next step. Stop and Esc keep working.")
        .help("Pause before the next step")
        Button {
          _ = agent.takeOverPointer()
        } label: {
          Label("Take over mouse", systemImage: "cursorarrow")
        }
        .buttonStyle(WordButton())
        .disabled(!agent.loop.canPause)
        .accessibilityHint("Pauses Windwake and lets you use the mouse yourself.")
        .help("Take over the mouse")
        stopButton
      }
    }
  }

  private var stopButton: some View {
    Button("Stop") {
      agent.loop.stop("Stopped by user.")
    }
    .buttonStyle(WordButton(isDestructive: true))
    .accessibilityLabel("Stop task")
    .accessibilityHint("Ends the task immediately. Esc also stops it.")
  }

  private var pointerSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 7) {
        Text("Pointer & elements")
          .font(Look.ours(12, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        Button {
          Task { _ = await agent.undoLast() }
        } label: {
          Label("Undo", systemImage: "arrow.uturn.backward")
        }
        .buttonStyle(WordButton())
        .disabled(!agent.loop.canUndo)
        .accessibilityLabel(agent.loop.nextUndoSummary ?? "Undo last step")
        .accessibilityHint(
          "Reverts only a verified typed entry, scroll, checkbox toggle or supported window change. Other actions are never claimed as undoable.")
        .help(agent.loop.nextUndoSummary ?? "Nothing to undo yet")
      }
      LazyVGrid(
        columns: [GridItem(.adaptive(minimum: 120), spacing: 7, alignment: .leading)],
        alignment: .leading,
        spacing: 7
      ) {
        Button(agent.numbersVisible ? "Hide numbers" : "Show numbers") {
          if agent.numbersVisible {
            _ = agent.hideNumbers()
          } else {
            Task { _ = await agent.showNumbers() }
          }
        }
        .buttonStyle(WordButton(isMain: agent.numbersVisible))
        .accessibilityLabel(agent.numbersVisible ? "Hide numbered elements" : "Show numbered elements")
        .accessibilityHint("Numbers every exposed control in the front app like Voice Control.")
        Button(agent.gridVisible ? "Hide grid" : "Show grid") {
          if agent.gridVisible {
            _ = agent.hideGrid()
          } else {
            Task { _ = await agent.showGrid() }
          }
        }
        .buttonStyle(WordButton(isMain: agent.gridVisible))
        .disabled(!agent.gridVisible && !agent.pointerControlEnabled)
        .accessibilityLabel(agent.gridVisible ? "Hide pointer grid" : "Show pointer grid")
        .accessibilityHint("Overlays a lettered grid so a cell can be named to click.")
        Button {
          _ = agent.explainPointer()
        } label: {
          Label("Explain pointer", systemImage: "questionmark.circle")
        }
        .buttonStyle(WordButton())
        .accessibilityHint("Describes the element under the pointer in plain words.")
      }
      VStack(alignment: .leading, spacing: 5) {
        Toggle(
          "Guarded pointer control",
          isOn: Binding(
            get: { agent.pointerControlEnabled }, set: { agent.setPointerControlEnabled($0) }))
          .accessibilityHint(
            "Allows grid clicks, dwell clicks and drags only after Windwake verifies the app, window and control."
          )
        Toggle(
          "Dwell clicking",
          isOn: Binding(get: { agent.dwellEnabled }, set: { agent.setDwellEnabled($0) })
        )
        .accessibilityHint("Clicks a verified control when the pointer rests on it. Off by default.")
        Text(
          "Numbered clicks use Accessibility directly. Grid, dwell and drags verify the exact window and control; password fields, blocked apps and cross-app drags are refused."
        )
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
      }
      .toggleStyle(.switch)
      .controlSize(.small)
      .font(Look.ours(12))
      .foregroundStyle(Look.ink)
    }
  }

  private var pacingSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Pacing")
        .font(Look.ours(12, .semibold))
        .foregroundStyle(Look.ink)
        .accessibilityAddTraits(.isHeader)
      Picker(
        "Pacing",
        selection: Binding(get: { agent.pace }, set: { agent.setPace($0) })
      ) {
        ForEach(ControlPace.allCases, id: \.self) { pace in
          Text(pace.label).tag(pace)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .accessibilityLabel("Action pacing")
      .accessibilityValue(agent.pace.label)
      Text(agent.pace.detail)
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
      Toggle(
        "Keep working in the background",
        isOn: Binding(
          get: { agent.backgroundPreferred }, set: { agent.setBackgroundPreferred($0) })
      )
      .toggleStyle(.switch)
      .controlSize(.small)
      .font(Look.ours(12))
      .foregroundStyle(Look.ink)
      .accessibilityHint(
        "Uses Accessibility actions without raising the app where supported. Typing and keys still need focus."
      )
      Toggle(
        "High contrast overlay",
        isOn: Binding(
          get: { agent.highContrastOverlay }, set: { agent.setHighContrastOverlay($0) })
      )
      .toggleStyle(.switch)
      .controlSize(.small)
      .font(Look.ours(12))
      .foregroundStyle(Look.ink)
      .accessibilityHint("Draws thicker, higher-contrast cursor, numbers and grid markers.")
    }
  }

  private var messageSection: some View {
    VStack(alignment: .leading, spacing: 5) {
      if !agent.lastControlMessage.isEmpty {
        Text(agent.lastControlMessage)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.ink)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
          .accessibilityLabel("Control status: \(agent.lastControlMessage)")
      }
      if !agent.lastExplanation.isEmpty, agent.lastExplanation != agent.lastControlMessage {
        Text(agent.lastExplanation)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
          .accessibilityLabel("Explanation: \(agent.lastExplanation)")
      }
    }
    .padding(9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private func sendSteer() {
    let text = steerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    if agent.steer(text) { steerText = "" }
  }
}

/// SettingsForm section for desktop control preferences. Owned by this file; the integrator adds
/// `ControlSettingsSection(agent: model.agent)` to a page in `SettingsPages.swift`.
struct ControlSettingsSection: View {
  let agent: AgentController

  var body: some View {
    Section {
      Picker(
        "Pacing",
        selection: Binding(get: { agent.pace }, set: { agent.setPace($0) })
      ) {
        ForEach(ControlPace.allCases, id: \.self) { pace in
          Text(pace.label).tag(pace)
        }
      }
      .pickerStyle(.segmented)
      Toggle(
        "Keep working in the background",
        isOn: Binding(
          get: { agent.backgroundPreferred }, set: { agent.setBackgroundPreferred($0) })
      )
      Toggle(
        "Guarded pointer control",
        isOn: Binding(
          get: { agent.pointerControlEnabled }, set: { agent.setPointerControlEnabled($0) })
      )
      Toggle(
        "Dwell clicking",
        isOn: Binding(get: { agent.dwellEnabled }, set: { agent.setDwellEnabled($0) })
      )
      Toggle(
        "High contrast overlay",
        isOn: Binding(
          get: { agent.highContrastOverlay }, set: { agent.setHighContrastOverlay($0) })
      )
    } header: {
      Text("Desktop control")
    } footer: {
      Text(
        "Pacing only changes speed. Guarded pointer actions run only after Windwake verifies the app, front window and control. Password fields, blocked apps and cross-app drags are always refused."
      )
      .font(Look.ours(11.5))
      .foregroundStyle(Look.quiet)
    }
  }
}

/// Compact pause/resume and live-steer controls for `AgentCard`'s header. The integrator adds
/// `ControlAgentActions(loop: loop)` under the step list, or uses `ControlCenterView` in Panel.
struct ControlAgentActions: View {
  let loop: AgentLoop
  @State private var steerText = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        if loop.isPaused {
          Button {
            _ = loop.resume()
          } label: {
            Label("Resume", systemImage: "play.fill")
          }
          .buttonStyle(WordButton(isMain: true))
          .accessibilityHint("Continues the paused task.")
        } else {
          Button {
            _ = loop.pause()
          } label: {
            Label("Pause", systemImage: "pause.fill")
          }
          .buttonStyle(WordButton())
          .disabled(!loop.canPause)
          .accessibilityHint("Pauses before the next step. Stop and Esc keep working.")
        }
        TextField("Steer next step…", text: $steerText)
          .textFieldStyle(.plain)
          .font(Look.ours(12))
          .foregroundStyle(Look.ink)
          .padding(.horizontal, 9)
          .frame(minWidth: 0, maxWidth: .infinity)
          .frame(height: 28)
          .background(Look.fill, in: Capsule())
          .overlay { Capsule().strokeBorder(Look.line, lineWidth: 0.8) }
          .layoutPriority(1)
          .onSubmit(send)
          .accessibilityLabel("Live instruction")
          .accessibilityHint("Applies before the next step and never approves a pending question.")
        Button("Steer", action: send)
          .buttonStyle(WordButton())
          .disabled(steerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
  }

  private func send() {
    let text = steerText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, loop.steer(text) else { return }
    steerText = ""
  }
}
