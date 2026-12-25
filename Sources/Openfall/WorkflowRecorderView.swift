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
      contentRect: NSRect(x: 0, y: 0, width: 360, height: 48),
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
        NSRect(x: frame.midX - 180, y: frame.maxY - 70, width: 360, height: 48), display: true)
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

  var body: some View {
    HStack(spacing: 10) {
      Circle()
        .fill(Color.red)
        .frame(width: 10, height: 10)
      VStack(alignment: .leading, spacing: 1) {
        Text("Recording demonstration")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(Color.white.opacity(0.95))
        Text(appName)
          .font(.system(size: 11))
          .foregroundStyle(Color.white.opacity(0.65))
          .lineLimit(1)
      }
      Spacer(minLength: 8)
      Button("Stop") { onStop() }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .controlSize(.small)
        .accessibilityLabel("Stop recording")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .fill(Color.black.opacity(0.88))
    )
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Color.red.opacity(0.55), lineWidth: 1)
    }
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
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Image(systemName: "record.circle")
            .foregroundStyle(.red)
          Text("Watch & Learn")
            .font(.title3.weight(.semibold))
          Spacer()
          if controller.recording {
            Label("Visible recording", systemImage: "eye")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.red)
          }
        }

        if let draft = controller.draft {
          review(draft)
        } else if controller.recording {
          recording
        } else {
          consent
        }

        if !controller.errorMessage.isEmpty {
          Text(controller.errorMessage)
            .font(.system(size: 12))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
        }
        Text(controller.statusMessage)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(20)
      .frame(minWidth: 540, alignment: .leading)
    }
    .frame(minHeight: 360)
    .onDisappear { controller.teardown() }
  }

  @ViewBuilder private var consent: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(
        "Windwake records semantic Accessibility actions only while the red recording panel is visible. No keystrokes, screenshots, audio or clipboard contents are recorded."
      )
      .font(.system(size: 12.5))
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)

      HStack {
        Picker("App to demonstrate", selection: selectedAppBinding) {
          ForEach(controller.availableApps, id: \.self) { Text($0).tag($0) }
        }
        Button("Refresh") { controller.refreshApps() }
      }
      .disabled(controller.availableApps.isEmpty)

      Toggle(
        "I consent to recording semantic actions in this app until I press Stop.",
        isOn: consentBinding)

      VStack(alignment: .leading, spacing: 4) {
        Label(
          "Clicks on controls become semantic actions such as Click “Save”.",
          systemImage: "cursorarrow.click")
        Label(
          "Text typed into ordinary fields becomes a required parameter with no stored value.",
          systemImage: "text.cursor")
        Label(
          "Password fields, sensitive labels, password managers, terminals and System Settings are skipped.",
          systemImage: "lock")
        Label(
          "The floating recording panel stays visible across Spaces until Stop.",
          systemImage: "eye")
      }
      .font(.system(size: 11.5))
      .foregroundStyle(.secondary)

      Button("Start recording") { controller.beginRecording() }
        .buttonStyle(.borderedProminent)
        .disabled(
          !controller.consentAcknowledged || controller.selectedApp.isEmpty
            || controller.availableApps.isEmpty)
    }
  }

  @ViewBuilder private var recording: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Recording \(controller.authorizedAppName ?? "the selected app")")
        .font(.system(size: 14, weight: .semibold))
      Text(
        "Switch to that app and demonstrate. The floating red panel is always on screen; press its Stop button or Stop below."
      )
      .font(.system(size: 12.5))
      .foregroundStyle(.secondary)
      Text("Recorded actions: \(controller.recordedCount)")
        .font(.system(size: 12))
      Button("Stop recording") { controller.stopRecording() }
        .buttonStyle(.borderedProminent)
        .tint(.red)
    }
  }

  @ViewBuilder private func review(_ draft: RecordedDemonstration) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Review demonstration")
        .font(.system(size: 14, weight: .semibold))
      Text(
        "\(draft.actions.count) actions · \(draft.parameters.count) inputs · \(draft.skippedSensitiveEvents) sensitive fields skipped"
      )
      .font(.system(size: 12))
      .foregroundStyle(.secondary)

      if draft.actions.isEmpty {
        Text("Nothing usable was recorded. Sensitive fields are skipped and typed text is never stored.")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      } else {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(draft.actions.enumerated()), id: \.offset) { item in
            Text("\(item.offset + 1). \(item.element.summary)")
              .font(.system(size: 12.5))
          }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

        if !draft.parameters.isEmpty {
          VStack(alignment: .leading, spacing: 3) {
            Text("Inputs are required parameters with no stored value. Edit the workflow to set defaults before replay.")
              .font(.system(size: 11.5))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            ForEach(draft.parameters, id: \.key) { parameter in
              Text("{{\(parameter.key)}} · \(parameter.label)")
                .font(.system(size: 11.5, design: .monospaced))
            }
          }
        }

        TextField("Workflow name", text: workflowNameBinding)
        TextField("Voice aliases (comma separated, optional)", text: aliasTextBinding)
        HStack {
          Button("Save workflow") {
            guard let workflow = controller.buildWorkflow() else { return }
            if onSave(workflow) {
              dismiss()
            } else {
              controller.setError("Could not save this workflow. Check the status in Automations.")
            }
          }
          .buttonStyle(.borderedProminent)
          Button("Record another") { controller.resetAfterReview() }
        }
      }
    }
  }
}
