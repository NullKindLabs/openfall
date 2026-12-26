import AppKit
import ApplicationServices
import Foundation
import Observation
import OpenfallCore
import SwiftUI

/// Visible Watch & Learn recorder controller for the app layer. It uses Accessibility to turn
/// clicks into semantic control actions and reads a non-secure text field's value only when focus
/// leaves it (or Stop is pressed). The value is handed to the core recorder, which replaces it
/// with an empty sensitive parameter and never stores the typed text. No key events are monitored.
@MainActor @Observable final class WorkflowRecorderController {
  private static let blockedBundleIDs: Set<String> = [
    "com.apple.terminal", "com.1password.1password", "com.apple.keychainaccess",
    "com.apple.systempreferences", "app.openfall.desktop", "com.apple.scripteditor2",
    "com.apple.automator", "com.apple.passwords",
  ]

  private struct ActiveField {
    let element: AXUIElement
    let label: String
    let kind: ScreenControl.Kind
    let initialValue: String
  }

  var availableApps: [String] = []
  var selectedApp = ""
  var consentAcknowledged = false
  private(set) var recording = false
  var showsVisibleIndicator: Bool { recording }
  private(set) var authorizedAppName: String?
  private(set) var recordedCount = 0
  private(set) var actionsSummary: [String] = []
  private(set) var parameterSummary: [String] = []
  private(set) var skippedSensitiveCount = 0
  private(set) var draft: RecordedDemonstration?
  var workflowName = ""
  var aliasText = ""
  var errorMessage = ""
  var statusMessage = "Choose the app you want to demonstrate, confirm consent, then start."

  @ObservationIgnored private var recorder = WorkflowRecorder()
  @ObservationIgnored private var consent: RecorderConsent?
  @ObservationIgnored private var mouseMonitor: Any?
  @ObservationIgnored private var indicatorPanel: NSPanel?
  @ObservationIgnored private var activeField: ActiveField?

  init() {
    refreshApps()
  }

  func refreshApps() {
    let ownNames: Set<String> = ["Windwake", "Openfall", ProcessInfo.processInfo.processName]
    var names = Set<String>()
    for app in NSWorkspace.shared.runningApplications {
      guard app.activationPolicy == .regular, let name = app.localizedName, !name.isEmpty,
        !ownNames.contains(name), !AgentPolicy.isBlocked(app: name)
      else { continue }
      let bundle = app.bundleIdentifier?.lowercased() ?? ""
      guard !Self.blockedBundleIDs.contains(bundle), !bundle.contains("terminal"),
        !bundle.contains("password")
      else { continue }
      names.insert(name)
    }
    availableApps = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    if !availableApps.contains(selectedApp) {
      selectedApp = availableApps.first ?? ""
    }
  }

  func setError(_ message: String) {
    errorMessage = message
  }

  func beginRecording() {
    errorMessage = ""
    guard consentAcknowledged else {
      errorMessage = "Confirm the recording consent before starting."
      return
    }
    guard !selectedApp.isEmpty else {
      errorMessage = "Choose a running app to demonstrate."
      return
    }
    guard !recording else { return }
    guard AXIsProcessTrusted() else {
      _ = AXIsProcessTrustedWithOptions(
        ["AXTrustedCheckOptionPrompt": true] as CFDictionary)
      errorMessage =
        "Turn on Accessibility for Windwake in System Settings, then try Watch & Learn again."
      return
    }
    let bundle = NSWorkspace.shared.runningApplications.first {
      $0.localizedName == selectedApp
    }?.bundleIdentifier
    do {
      let granted = try recorder.authorize(
        app: selectedApp, bundleIdentifier: bundle, now: Date())
      try recorder.start(consent: granted, now: Date())
      consent = granted
      authorizedAppName = selectedApp
      recording = true
      draft = nil
      actionsSummary = []
      parameterSummary = []
      recordedCount = 0
      skippedSensitiveCount = 0
      workflowName = ""
      aliasText = ""
      statusMessage =
        "Recording \(selectedApp) until you press Stop. Switch to \(selectedApp) and demonstrate."
      installMouseMonitor()
      showIndicatorPanel(appName: selectedApp)
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func stopRecording() {
    guard recording else { return }
    if let consent { finishActiveField(consent: consent) }
    removeMouseMonitor()
    hideIndicatorPanel()
    recording = false
    if draft != nil { return }
    if let finished = recorder.stop(now: Date()) {
      handleFinished(finished)
    } else {
      statusMessage = "Recording stopped."
    }
  }

  func cancelRecording() {
    if recording { recorder.cancel() }
    recorder.cancel()
    consent = nil
    consentAcknowledged = false
    recording = false
    activeField = nil
    draft = nil
    actionsSummary = []
    parameterSummary = []
    recordedCount = 0
    skippedSensitiveCount = 0
    removeMouseMonitor()
    hideIndicatorPanel()
    statusMessage = "Recording cancelled. Nothing was saved."
    errorMessage = ""
  }

  /// Called when the sheet disappears so no recording can continue without its visible UI.
  func teardown() {
    if recording {
      cancelRecording()
    } else {
      removeMouseMonitor()
      hideIndicatorPanel()
    }
  }

  func resetAfterReview() {
    cancelRecording()
    consentAcknowledged = false
    workflowName = ""
    aliasText = ""
    statusMessage = "Choose another app and consent again to record a new demonstration."
    refreshApps()
  }

  func buildWorkflow() -> WorkflowDefinition? {
    errorMessage = ""
    guard let draft else {
      errorMessage = "Stop a demonstration before saving."
      return nil
    }
    let name = workflowName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      errorMessage = "Enter a workflow name."
      return nil
    }
    let aliases = aliasText.split(separator: ",").map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }.filter { !$0.isEmpty }
    do {
      return try draft.makeWorkflow(name: name, voiceAliases: aliases)
    } catch {
      errorMessage = error.localizedDescription
      return nil
    }
  }

  private func handleFinished(_ finished: RecordedDemonstration) {
    recording = false
    draft = finished
    actionsSummary = finished.actions.map(\.summary)
    parameterSummary = finished.parameters.map {
      "{{\($0.key)}} — \($0.label) (required; no value stored)"
    }
    recordedCount = finished.actions.count
    skippedSensitiveCount = finished.skippedSensitiveEvents
    if workflowName.isEmpty {
      let base = "\(finished.app) demonstration"
      workflowName = String(base.prefix(60)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    removeMouseMonitor()
    hideIndicatorPanel()
    statusMessage =
      finished.actions.isEmpty
      ? "Nothing usable was recorded. Sensitive fields and other apps are skipped."
      : "Review the recorded semantic actions, name the workflow, then save it."
  }

  // MARK: Accessibility observation (no keyboard events)

  private func installMouseMonitor() {
    removeMouseMonitor()
    mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) {
      [weak self] event in
      let location = event.cgEvent?.location
      let x = Float(location?.x ?? 0)
      let y = Float(location?.y ?? 0)
      let hasLocation = location != nil
      let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
      Task { @MainActor in
        _ = self?.handleMouseUp(x: x, y: y, hasLocation: hasLocation, frontPid: pid)
      }
    }
  }

  private func removeMouseMonitor() {
    if let mouseMonitor {
      NSEvent.removeMonitor(mouseMonitor)
    }
    mouseMonitor = nil
  }

  private func handleMouseUp(x: Float, y: Float, hasLocation: Bool, frontPid: pid_t?) {
    guard recording, let consent else { return }
    guard let frontPid,
      let front = NSRunningApplication(processIdentifier: frontPid),
      matches(front, consent: consent)
    else { return }
    guard hasLocation else { return }
    let system = AXUIElementCreateSystemWide()
    var hit: AXUIElement?
    guard
      AXUIElementCopyElementAtPosition(system, x, y, &hit) == .success,
      let element = hit
    else { return }
    AXUIElementSetMessagingTimeout(element, 1.0)
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid == frontPid else { return }

    let role = ScreenReader.string(ScreenReader.attribute(element, kAXRoleAttribute))
    let subrole = ScreenReader.string(ScreenReader.attribute(element, kAXSubroleAttribute))
    let secure = ScreenReader.isSecure(role: role, subrole: subrole)
    let label = ScreenReader.label(
      title: ScreenReader.string(ScreenReader.attribute(element, kAXTitleAttribute)),
      detail: ScreenReader.string(ScreenReader.attribute(element, kAXDescriptionAttribute)),
      placeholder: ScreenReader.string(ScreenReader.attribute(element, kAXPlaceholderValueAttribute)))

    finishActiveField(consent: consent)
    if secure {
      recordSemantic(
        .textEntered(label: label.isEmpty ? "Password" : label, kind: .field, text: "", isSecure: true),
        app: consent.app)
      return
    }
    guard let kind = Self.kind(role: role) else { return }
    if kind == .field || kind == .area {
      if WorkflowValidation.isSensitiveControlLabel(label) {
        recordSemantic(
          .textEntered(label: label, kind: kind, text: "", isSecure: true), app: consent.app)
        return
      }
      // Read the existing value only for a non-secure, non-sensitive field. It is compared on
      // finish and passed to the core recorder, which stores a parameter placeholder instead.
      let existing = ScreenReader.string(ScreenReader.attribute(element, kAXValueAttribute))
      activeField = ActiveField(
        element: element, label: label.isEmpty ? "Field" : label, kind: kind, initialValue: existing)
      return
    }
    guard !label.isEmpty else { return }
    recordSemantic(.controlActivated(label: label, kind: kind), app: consent.app)
  }

  private func finishActiveField(consent: RecorderConsent) {
    guard let field = activeField else { return }
    activeField = nil
    if WorkflowValidation.isSensitiveControlLabel(field.label) { return }
    let current = ScreenReader.string(ScreenReader.attribute(field.element, kAXValueAttribute))
    guard !current.isEmpty, current != field.initialValue else { return }
    recordSemantic(
      .textEntered(label: field.label, kind: field.kind, text: current, isSecure: false),
      app: consent.app)
  }

  private func recordSemantic(_ kind: SemanticAXEvent.Kind, app: String) {
    let outcome = recorder.record(
      SemanticAXEvent(app: app, window: nil, kind: kind, occurredAt: Date()), now: Date())
    switch outcome {
    case .recorded:
      recordedCount = recorder.recordedActionCount
    case .ignored(let reason):
      statusMessage = reason
    case .autoStopped(let finished):
      handleFinished(finished)
    }
  }

  private func matches(_ app: NSRunningApplication, consent: RecorderConsent) -> Bool {
    if let expected = consent.bundleIdentifier, !expected.isEmpty,
      let actual = app.bundleIdentifier
    {
      return expected.caseInsensitiveCompare(actual) == .orderedSame
    }
    return app.localizedName?.caseInsensitiveCompare(consent.app) == .orderedSame
  }

  private static func kind(role: String) -> ScreenControl.Kind? {
    switch role {
    case "AXButton", "AXDisclosureTriangle": return .button
    case "AXLink": return .link
    case "AXTextField", "AXComboBox", "AXSearchField": return .field
    case "AXTextArea": return .area
    case "AXCheckBox", "AXSwitch": return .checkbox
    case "AXRadioButton": return .radio
    case "AXPopUpButton", "AXMenuButton", "AXMenuItem": return .menu
    case "AXTab": return .tab
    default: return nil
    }
  }

  // MARK: Always-visible recording panel

  private func showIndicatorPanel(appName: String) {
    hideIndicatorPanel()
    let panel = RecorderIndicatorPanel(
      contentRect: NSRect(x: 0, y: 0, width: 380, height: 52),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.title = "Watch & Learn recording"
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.contentView = NSHostingView(
      rootView: RecorderIndicatorView(
        appName: appName,
        onStop: { [weak self] in self?.stopRecording() }))
    if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
      panel.setFrame(
        NSRect(x: frame.midX - 190, y: frame.maxY - 74, width: 380, height: 52), display: true)
    }
    panel.orderFrontRegardless()
    indicatorPanel = panel
  }

  private func hideIndicatorPanel() {
    indicatorPanel?.orderOut(nil)
    indicatorPanel = nil
  }
}

private final class RecorderIndicatorPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
}

private struct RecorderIndicatorView: View {
  let appName: String
  let onStop: () -> Void
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    HStack(spacing: 10) {
      ZStack {
        Circle()
          .fill(Look.danger.opacity(0.22))
          .frame(width: 18, height: 18)
        Circle()
          .fill(Look.danger)
          .frame(width: 8, height: 8)
      }
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 1) {
        Text("Recording demonstration")
          .font(Look.ours(12, .semibold))
          .foregroundStyle(Look.ink)
          .lineLimit(1)
        Text(appName)
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }

      Spacer(minLength: 8)

      Button("Stop") { onStop() }
        .buttonStyle(RecorderStopButtonStyle())
        .accessibilityLabel("Stop recording")
        .accessibilityHint("Ends the visible Watch & Learn demonstration and opens review.")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
    .background(Look.surfaceStrong.opacity(colorScheme == .dark ? 0.94 : 0.97), in: shape)
    .overlay {
      shape.strokeBorder(Look.danger.opacity(0.55), lineWidth: 1.1)
    }
    .tint(Look.falls)
  }
}

private struct RecorderStopButtonStyle: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Look.ours(11.5, .semibold))
      .foregroundStyle(Look.onDanger)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 12)
      .frame(height: 26)
      .background(
        Look.danger.opacity(configuration.isPressed ? 0.85 : (isHovered ? 0.92 : 1.0)),
        in: Capsule())
      .opacity(isEnabled ? 1 : 0.4)
      .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.97 : 1))
      .onHover { isHovered = $0 }
      .contentShape(Capsule())
  }
}

/// Consent, visible status and review UI for Watch & Learn. Present as a sheet from the automation
/// window; `onSave` returns whether the automation controller accepted the validated workflow.
struct WorkflowRecorderView: View {
  @Environment(\.dismiss) private var dismiss
  @State private var controller = WorkflowRecorderController()
  let onSave: (WorkflowDefinition) -> Bool

  private var selectedAppBinding: Binding<String> {
    Binding(get: { controller.selectedApp }, set: { controller.selectedApp = $0 })
  }

  private var consentBinding: Binding<Bool> {
    Binding(
      get: { controller.consentAcknowledged },
      set: { controller.consentAcknowledged = $0 })
  }

  private var workflowNameBinding: Binding<String> {
    Binding(get: { controller.workflowName }, set: { controller.workflowName = $0 })
  }

  private var aliasTextBinding: Binding<String> {
    Binding(get: { controller.aliasText }, set: { controller.aliasText = $0 })
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Rectangle().fill(Look.line).frame(height: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let draft = controller.draft {
            review(draft)
          } else if controller.recording {
            recording
          } else {
            consent
          }

          if !controller.errorMessage.isEmpty {
            banner(controller.errorMessage, symbol: "exclamationmark.triangle.fill", tint: Look.danger)
              .accessibilityLabel("Recorder error: \(controller.errorMessage)")
          }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
      Rectangle().fill(Look.line).frame(height: 1)
      footer
    }
    .frame(minWidth: 520, idealWidth: 580, minHeight: 380, idealHeight: 460)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onDisappear { controller.teardown() }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "record.circle")
        .font(Look.ours(15, .semibold))
        .foregroundStyle(Look.danger)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text("Watch & Learn")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Text("Semantic Accessibility recording — no keystrokes, audio, or screenshots.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      if controller.recording {
        Label("Visible recording", systemImage: "eye")
          .font(Look.ours(11, .semibold))
          .foregroundStyle(Look.danger)
          .padding(.horizontal, 9)
          .padding(.vertical, 4)
          .background(Look.danger.opacity(0.11), in: Capsule())
          .overlay { Capsule().strokeBorder(Look.danger.opacity(0.32), lineWidth: 0.8) }
      }
      Button("Close") { dismiss() }
        .buttonStyle(WordButton())
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close Watch & Learn")
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Text(controller.statusMessage)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      if controller.recording {
        Button("Cancel") { controller.cancelRecording() }
          .buttonStyle(WordButton())
          .accessibilityHint("Discards this demonstration and stops recording.")
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 11)
    .background(Look.fill.opacity(0.42))
  }

  @ViewBuilder private var consent: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(
        "Windwake records semantic Accessibility actions only while the floating recording panel is visible. No keystrokes, screenshots, audio or clipboard contents are recorded."
      )
      .font(Look.ours(12.5))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)

      card("App to demonstrate") {
        HStack(spacing: 8) {
          Picker("App to demonstrate", selection: selectedAppBinding) {
            if controller.availableApps.isEmpty {
              Text("No eligible apps running").tag("")
            } else {
              ForEach(controller.availableApps, id: \.self) { Text($0).tag($0) }
            }
          }
          .disabled(controller.availableApps.isEmpty)
          .accessibilityLabel("App to demonstrate")
          Spacer(minLength: 6)
          Button("Refresh") { controller.refreshApps() }
            .buttonStyle(WordButton())
            .accessibilityLabel("Refresh running apps")
        }
        if controller.availableApps.isEmpty {
          Text("Open an app such as Safari or Notes, then press Refresh. Terminals, password managers, System Settings, and Windwake are excluded.")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.amber)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      card("What is recorded") {
        VStack(alignment: .leading, spacing: 7) {
          infoRow("Clicks on controls become semantic actions such as Click “Save”.", symbol: "cursorarrow.click")
          infoRow("Text typed into ordinary fields becomes a required parameter with no stored value.", symbol: "text.cursor")
          infoRow("Password fields, sensitive labels, password managers, terminals and System Settings are skipped.", symbol: "lock")
          infoRow("The floating recording panel stays visible across Spaces until Stop.", symbol: "eye")
        }
      }

      Toggle(
        "I consent to recording semantic actions in this app until I press Stop.",
        isOn: consentBinding
      )
      .font(Look.ours(12.5, .medium))
      .foregroundStyle(Look.ink)

      HStack(spacing: 8) {
        Spacer()
        Button("Start recording") { controller.beginRecording() }
          .buttonStyle(WordButton(isMain: true))
          .disabled(
            !controller.consentAcknowledged || controller.selectedApp.isEmpty
              || controller.availableApps.isEmpty)
          .accessibilityHint("Shows the floating recording panel and begins observing semantic actions in the selected app.")
      }
    }
  }

  @ViewBuilder private var recording: some View {
    card("Recording \(controller.authorizedAppName ?? "the selected app")") {
      VStack(alignment: .leading, spacing: 10) {
        AirflowProgressLine(height: 2.5)
        Text(
          "Switch to \(controller.authorizedAppName ?? "that app") and demonstrate. The floating recording panel stays on screen; press its Stop button or Stop below."
        )
        .font(Look.ours(12.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 10) {
          Label("Recorded actions: \(controller.recordedCount)", systemImage: "list.number")
            .font(Look.ours(12, .semibold).monospacedDigit())
            .foregroundStyle(Look.ink)
          Spacer(minLength: 8)
          Button("Cancel") { controller.cancelRecording() }
            .buttonStyle(WordButton())
          Button("Stop recording") { controller.stopRecording() }
            .buttonStyle(WordButton(isDestructive: true))
            .accessibilityLabel("Stop recording")
        }
      }
    }
  }

  @ViewBuilder private func review(_ draft: RecordedDemonstration) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("Review demonstration")
          .font(Look.ours(14.5, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        Text("\(draft.actions.count) actions · \(draft.parameters.count) inputs · \(draft.skippedSensitiveEvents) sensitive skipped")
          .font(Look.ours(11.5).monospacedDigit())
          .foregroundStyle(Look.quiet)
      }

      if draft.actions.isEmpty {
        card("No actions captured") {
          Text("Nothing usable was recorded. Sensitive fields are skipped and typed text is never stored.")
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
          HStack {
            Spacer()
            Button("Record another") { controller.resetAfterReview() }
              .buttonStyle(WordButton(isMain: true))
          }
        }
      } else {
        card("Recorded steps") {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(draft.actions.enumerated()), id: \.offset) { item in
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(item.offset + 1).")
                  .font(Look.mono(11, .semibold))
                  .foregroundStyle(Look.quiet)
                  .frame(width: 22, alignment: .trailing)
                Text(item.element.summary)
                  .font(Look.ours(12.5))
                  .foregroundStyle(Look.ink)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }

        if !draft.parameters.isEmpty {
          card("Parameters") {
            Text("Inputs are required parameters with no stored value. Edit the workflow to set defaults before replay.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
              .fixedSize(horizontal: false, vertical: true)
            ForEach(draft.parameters, id: \.key) { parameter in
              Text("{{\(parameter.key)}} · \(parameter.label)")
                .font(Look.mono(11.5))
                .foregroundStyle(Look.ink)
            }
          }
        }

        card("Save as workflow") {
          TextField("Workflow name", text: workflowNameBinding)
            .textFieldStyle(.plain)
            .font(Look.ours(13))
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Look.line, lineWidth: 0.85)
            }
            .accessibilityLabel("Workflow name")

          TextField("Voice aliases (comma separated, optional)", text: aliasTextBinding)
            .textFieldStyle(.plain)
            .font(Look.ours(12.5))
            .foregroundStyle(Look.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Look.line, lineWidth: 0.85)
            }
            .accessibilityLabel("Voice aliases")

          HStack(spacing: 8) {
            Spacer()
            Button("Record another") { controller.resetAfterReview() }
              .buttonStyle(WordButton())
            Button("Save workflow") {
              guard let workflow = controller.buildWorkflow() else { return }
              if onSave(workflow) {
                dismiss()
              } else {
                controller.setError("Could not save this workflow. Check the status in Automations.")
              }
            }
            .buttonStyle(WordButton(isMain: true))
            .disabled(controller.workflowName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
      }
    }
  }

  private func infoRow(_ text: String, symbol: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol)
        .font(Look.ours(11.5, .semibold))
        .foregroundStyle(Look.falls)
        .frame(width: 16)
        .padding(.top, 2)
        .accessibilityHidden(true)
      Text(text)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private func card<Content: View>(
    _ title: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title.uppercased())
        .font(Look.ours(11, .semibold))
        .foregroundStyle(Look.quiet)
        .accessibilityAddTraits(.isHeader)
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

  private func banner(_ text: String, symbol: String, tint: Color) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: symbol)
        .font(Look.ours(12, .semibold))
        .foregroundStyle(tint)
        .accessibilityHidden(true)
      Text(text)
        .font(Look.ours(12))
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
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
