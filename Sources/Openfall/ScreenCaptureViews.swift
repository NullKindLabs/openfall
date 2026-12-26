import AppKit
import AVKit
import OpenfallCore
import SwiftUI

/// Lightweight observer bridging `VisualConsentStore` mutations into SwiftUI views immediately.
@MainActor @Observable private final class VisualConsentObserver {
  private(set) var record: VisualConsentRecord?
  private(set) var lastExpiration: VisualConsentExpirationReason?
  @ObservationIgnored private var store: VisualConsentStore?
  @ObservationIgnored private var token: UUID?

  func bind(to store: VisualConsentStore) {
    if self.store === store, token != nil {
      record = store.current()
      lastExpiration = store.lastExpirationReason()
      return
    }
    unbind()
    self.store = store
    self.record = store.current()
    self.lastExpiration = store.lastExpirationReason()
    self.token = store.addObserver { [weak self] newRecord, reason in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.record = newRecord
        self.lastExpiration = reason
      }
    }
  }

  func unbind() {
    if let store, let token {
      store.removeObserver(token)
    }
    token = nil
    store = nil
  }

  isolated deinit {
    unbind()
  }
}

/// Drop-in settings section for observation modes, Screen Recording access, targets, exclusions,
/// explicit remote visual consent (once, task, session, or persistent model opt-in), and optional
/// local-only video replay recording.
struct CaptureSettingsSection: View {
  @Bindable var capture: ScreenCaptureController
  @Bindable var providers: ProviderController
  var activeSessionID: UUID? = nil
  var candidateSessionApps: [VisualApprovedApp] = []
  var onGrantSession: ((_ approvedApps: [VisualApprovedApp]) -> Bool)? = nil
  var onRevokeSessionApp: ((VisualApprovedApp) -> Void)? = nil

  @State private var selectedTargetKind: CaptureTargetKind = .frontTaskWindow
  @State private var consentObserver = VisualConsentObserver()
  @State private var selectedSessionAppKeys: Set<String> = []
  @State private var sessionApprovalMessage: String?

  private var selectedModelSupportsVision: Bool {
    guard let model = providers.selectedModel else { return false }
    return model.isVerified && model.capabilities.supportsImageInput
  }

  private var sharingDescriptor: VisualSharingDescriptor {
    VisualSharingDescriptor.make(
      consent: consentObserver.record,
      status: capture.status,
      policy: capture.policy,
      hasPendingPrompt: capture.pendingConsentRequestID != nil
        || (capture.showsConsentSheet && capture.pendingPreviewFrame != nil),
      lastExpiration: consentObserver.lastExpiration
    )
  }

  private var resolvedActiveSessionID: UUID? {
    activeSessionID ?? capture.activeSessionID
  }

  private var eligibleSessionApps: [VisualApprovedApp] {
    if !candidateSessionApps.isEmpty {
      return candidateSessionApps.filter { !$0.isExcluded(by: capture.policy.exclusions) }
    }
    return capture.candidateVisualSessionApps.filter { !$0.isExcluded(by: capture.policy.exclusions) }
  }

  private var sessionTargetIsDisplay: Bool {
    if case .display = capture.policy.target { return true }
    return false
  }

  private var selectedSessionApps: [VisualApprovedApp] {
    eligibleSessionApps.filter { selectedSessionAppKeys.contains($0.normalizedAppName) }
  }

  private var canApproveSessionInSettings: Bool {
    guard resolvedActiveSessionID != nil,
      selectedModelSupportsVision,
      capture.policy.mode.usesScreenCapture
    else { return false }
    if sessionTargetIsDisplay { return true }
    return !selectedSessionApps.isEmpty
  }

  var body: some View {
    Section("Screen observation") {
      Picker(selection: $capture.policy.mode) {
        ForEach(ObservationMode.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      } label: {
        Text("Observation mode")
        Text(capture.policy.mode.summary)
      }

      if capture.policy.mode == .live {
        Text(VisualPrivacyCopy.liveModeNoImplicitUploadNote)
          .font(Look.ours(11.5))
          .foregroundStyle(.secondary)
      }

      if capture.policy.mode.usesScreenCapture {
        LabeledContent {
          HStack(spacing: 8) {
            if capture.permissionGranted {
              Label("Allowed", systemImage: "checkmark")
                .foregroundStyle(Look.moss)
            } else {
              Button("Allow…") { capture.requestScreenRecordingPermission() }
            }
            Button("Refresh") { capture.checkPermission() }
              .controlSize(.small)
          }
        } label: {
          Text("Screen Recording")
          Text("Used only in Screenshot, Live, or Adaptive mode. Audio is never captured.")
        }

        targetControls
        exclusionControls
        remoteConsentControls
        replayControls
        localVsSampledDisclosure
      } else {
        Text("Accessibility-only is active. No Screen Recording prompt is requested and no screenshots or video are captured.")
          .font(Look.ours(11.5))
          .foregroundStyle(.secondary)
      }

      if let error = capture.lastError, !error.isEmpty {
        Text(error)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
      }
    }
    .onAppear {
      selectedTargetKind = capture.policy.target.kind
      capture.checkPermission()
      consentObserver.bind(to: capture.consentStore)
    }
    .onDisappear {
      consentObserver.unbind()
    }
  }

  @ViewBuilder private var targetControls: some View {
    Picker(selection: $selectedTargetKind) {
      ForEach(CaptureTargetKind.allCases) { kind in
        Text(kind.title).tag(kind)
      }
    } label: {
      Text("Capture target")
      Text(capture.policy.target.displayLabel)
    }
    .onChange(of: selectedTargetKind) { _, kind in
      if kind == .frontTaskWindow {
        capture.policy.target = .frontTaskWindow
      } else if capture.permissionGranted {
        Task { await capture.refreshTargets() }
      }
    }

    if selectedTargetKind != .frontTaskWindow {
      HStack(spacing: 8) {
        Button("Refresh targets") {
          Task { await capture.refreshTargets() }
        }
        Button("System Picker…") { capture.presentSystemPicker() }
          .disabled(!capture.permissionGranted)
      }
      .controlSize(.small)
    }

    if selectedTargetKind == .window, !capture.availableWindows.isEmpty {
      Picker("Window", selection: Binding(
        get: {
          if case .window(let id, _, _, _) = capture.policy.target { return id }
          return capture.availableWindows.first?.windowID ?? 0
        },
        set: { id in
          guard let win = capture.availableWindows.first(where: { $0.windowID == id }) else { return }
          capture.policy.target = .window(
            windowID: win.windowID,
            appName: win.appName,
            bundleID: win.bundleID,
            title: win.title
          )
        }
      )) {
        ForEach(capture.availableWindows) { win in
          Text(win.label).tag(win.windowID)
        }
      }
    } else if selectedTargetKind == .application, !capture.availableApps.isEmpty {
      Picker("Application", selection: Binding(
        get: {
          if case .application(let bundleID, _) = capture.policy.target { return bundleID }
          return capture.availableApps.first?.bundleID ?? ""
        },
        set: { bundleID in
          guard let app = capture.availableApps.first(where: { $0.bundleID == bundleID }) else { return }
          capture.policy.target = .application(bundleID: app.bundleID, appName: app.appName)
        }
      )) {
        ForEach(capture.availableApps) { app in
          Text(app.appName).tag(app.bundleID)
        }
      }
    } else if selectedTargetKind == .display, !capture.availableDisplays.isEmpty {
      Picker("Display", selection: Binding(
        get: {
          if case .display(let id, _, _, _) = capture.policy.target { return id }
          return capture.availableDisplays.first?.id ?? 0
        },
        set: { id in
          guard let d = capture.availableDisplays.first(where: { $0.id == id }) else { return }
          capture.policy.target = .display(displayID: d.id, label: d.label, width: d.width, height: d.height)
        }
      )) {
        ForEach(capture.availableDisplays) { d in
          Text("\(d.label) (\(d.width)×\(d.height))").tag(d.id)
        }
      }
    }
  }

  @ViewBuilder private var exclusionControls: some View {
    DisclosureGroup("Exclusions (always excludes Windwake & sensitive apps)") {
      VStack(alignment: .leading, spacing: 6) {
        Text("Always excluded: Windwake, terminals, password managers, Keychain Access, System Settings, Script Editor, and Automator.")
          .font(Look.ours(11.5))
          .foregroundStyle(.secondary)
        if !capture.availableApps.isEmpty {
          ForEach(capture.availableApps) { app in
            Toggle(
              app.appName,
              isOn: Binding(
                get: { capture.policy.exclusions.userExcludedBundleIDs.contains(app.bundleID.lowercased()) },
                set: { _ in capture.policy.exclusions.toggleExcludedBundleID(app.bundleID) }
              )
            )
            .font(Look.ours(12))
          }
        } else {
          Text("Refresh targets after granting Screen Recording to exclude additional apps or windows.")
            .font(Look.ours(11))
            .foregroundStyle(.secondary)
        }
      }
      .padding(.vertical, 4)
    }
  }

  @ViewBuilder private var remoteConsentControls: some View {
    let descriptor = sharingDescriptor
    LabeledContent {
      HStack(spacing: 8) {
        if descriptor.canStopCapture && descriptor.canRevokeImmediately {
          Button("Stop & Revoke", role: .destructive) {
            capture.instantRevokeAllSharing(reason: "Sharing stopped and revoked from Settings.")
          }
          .controlSize(.small)
        } else {
          if descriptor.canStopCapture {
            Button("Stop", role: .destructive) { capture.emergencyStop() }
              .controlSize(.small)
          }
          if descriptor.canRevokeImmediately {
            Button("Revoke now", role: .destructive) { capture.revokeAllConsent() }
              .controlSize(.small)
          }
        }
      }
    } label: {
      Label(descriptor.shortLabel, systemImage: descriptor.symbol)
        .foregroundStyle(descriptor.isSharingEnabled ? Look.falls : Look.ink)
      Text(remoteConsentDescription)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(descriptor.accessibilityLabel)

    if let record = consentObserver.record, case .session(_, _, _, _, let binding, _) = record.scope,
      !binding.approvedApps.isEmpty
    {
      VStack(alignment: .leading, spacing: 4) {
        Text("Approved apps in active session")
          .font(Look.ours(11, .semibold))
          .foregroundStyle(.secondary)
        ForEach(record.approvedApps, id: \.self) { app in
          HStack(spacing: 8) {
            Label(app.appName, systemImage: "checkmark.circle")
              .font(Look.ours(11.5))
            Spacer()
            Button("Remove") {
              if let onRevokeSessionApp {
                onRevokeSessionApp(app)
              } else {
                _ = capture.revokeSessionApp(app, sessionID: record.sessionID)
              }
            }
            .controlSize(.mini)
            .accessibilityLabel("Revoke visual sharing for \(app.appName)")
          }
        }
      }
      .padding(.vertical, 2)
    }

    if selectedModelSupportsVision {
      HStack(spacing: 8) {
        Button("Allow across tasks for model…") { capture.grantConsentForCurrentProviderModel() }
          .controlSize(.small)
        Button("Preview still capture") {
          Task { await capture.captureSinglePreview() }
        }
        .controlSize(.small)
        .disabled(!capture.permissionGranted)
      }
      Text(VisualPrivacyCopy.providerScopeWarning)
        .font(Look.ours(11))
        .foregroundStyle(.secondary)
    } else {
      Text("Current AI model does not advertise verified image input. Capture stays local or falls back to Accessibility.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.amber)
    }

    sessionApprovalControls
  }

  @ViewBuilder private var sessionApprovalControls: some View {
    if let sessionID = resolvedActiveSessionID, capture.policy.mode.usesScreenCapture {
      VStack(alignment: .leading, spacing: 6) {
        Text("Session visual sharing")
          .font(Look.ours(11.5, .semibold))
          .foregroundStyle(Look.ink)
        if sessionTargetIsDisplay {
          Text("Selected display: \(capture.policy.target.displayLabel)")
            .font(Look.ours(11.5))
            .foregroundStyle(.secondary)
        } else if eligibleSessionApps.isEmpty {
          Text("No non-excluded apps are eligible for session sharing.")
            .font(Look.ours(11.5))
            .foregroundStyle(.secondary)
        } else {
          Text("Choose the apps that may share sampled still frames during this active session:")
            .font(Look.ours(11))
            .foregroundStyle(.secondary)
          ForEach(eligibleSessionApps, id: \.self) { app in
            Toggle(
              app.appName,
              isOn: Binding(
                get: { selectedSessionAppKeys.contains(app.normalizedAppName) },
                set: { enabled in
                  if enabled {
                    selectedSessionAppKeys.insert(app.normalizedAppName)
                  } else {
                    selectedSessionAppKeys.remove(app.normalizedAppName)
                  }
                }
              )
            )
            .font(Look.ours(12))
          }
        }
        if sessionTargetIsDisplay || !selectedSessionApps.isEmpty {
          Text(
            VisualPrivacyCopy.sessionScopeExplanation(
              approvedApps: selectedSessionApps,
              selection: providers.activeSelection,
              mode: capture.policy.mode,
              target: capture.policy.target
            )
          )
          .font(Look.ours(11))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        Button(
          sessionTargetIsDisplay
            ? "Allow selected display for this session"
            : "Allow checked apps for this session"
        ) {
          approveSessionInSettings(sessionID: sessionID)
        }
        .controlSize(.small)
        .disabled(!canApproveSessionInSettings || !capture.permissionGranted)
        if let sessionApprovalMessage {
          Text(sessionApprovalMessage)
            .font(Look.ours(11))
            .foregroundStyle(Look.amber)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Look.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
  }

  private func approveSessionInSettings(sessionID: UUID) {
    let apps = selectedSessionApps
    if let onGrantSession {
      let granted = onGrantSession(apps)
      if granted {
        selectedSessionAppKeys = []
        sessionApprovalMessage = nil
      } else {
        sessionApprovalMessage =
          capture.lastError
          ?? "Session visual sharing was not granted. Review the selected model and apps."
      }
      return
    }
    if capture.grantConsentForActiveSession(
      approvedApps: apps,
      sessionID: sessionID,
      approveCurrentDisplay: sessionTargetIsDisplay
    ) {
      selectedSessionAppKeys = []
      sessionApprovalMessage = nil
    } else {
      sessionApprovalMessage =
        capture.lastError
        ?? "Session visual sharing was not granted. Review the selected model and apps."
    }
  }

  private var remoteConsentDescription: String {
    let descriptor = sharingDescriptor
    return "\(descriptor.detail) \(descriptor.expirationSummary)"
  }

  @ViewBuilder private var replayControls: some View {
    Toggle(isOn: $capture.policy.localReplayRecordingEnabled) {
      Text("Record local video for replay")
      Text("\(VisualPrivacyCopy.localReplayDetail) Max \(capture.policy.maxRecordingDurationSeconds / 60) min.")
    }

    HStack(spacing: 8) {
      Button("View replays (\(capture.replays.count))") {
        capture.reloadReplays()
        capture.showsReplaySheet = true
      }
      .controlSize(.small)
      if !capture.replays.isEmpty {
        Button("Delete all", role: .destructive) {
          capture.deleteAllReplays()
        }
        .controlSize(.small)
      }
    }
  }

  @ViewBuilder private var localVsSampledDisclosure: some View {
    VStack(alignment: .leading, spacing: 4) {
      Label(VisualPrivacyCopy.localReplayVsSampledFramesTitle, systemImage: "info.circle")
        .font(Look.ours(11.5, .semibold))
        .foregroundStyle(Look.ink)
      Text(VisualPrivacyCopy.localReplayVsSampledFramesBody)
        .font(Look.ours(11))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

/// Visible capture and remote sharing indicator with instant Stop / Revoke actions.
/// Shows whenever capture runs, upload consent is active, or a consent review is pending.
/// Never relies on color alone; includes distinct symbols, text labels, and VoiceOver traits.
struct CaptureStatusPill: View {
  @Bindable var capture: ScreenCaptureController
  @State private var consentObserver = VisualConsentObserver()

  private var descriptor: VisualSharingDescriptor {
    VisualSharingDescriptor.make(
      consent: consentObserver.record,
      status: capture.status,
      policy: capture.policy,
      hasPendingPrompt: capture.pendingConsentRequestID != nil
        || (capture.showsConsentSheet && capture.pendingPreviewFrame != nil),
      lastExpiration: consentObserver.lastExpiration
    )
  }

  var body: some View {
    let info = descriptor
    if info.showsIndicator {
      HStack(spacing: 8) {
        Image(systemName: info.symbol)
          .font(Look.ours(11.5, .semibold))
          .foregroundStyle(tint(for: info))
        Text(info.label)
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.ink)
          .lineLimit(1)
          .truncationMode(.middle)
        if info.canStopCapture && info.canRevokeImmediately {
          Button("Stop & Revoke") {
            capture.instantRevokeAllSharing(reason: "Stopped and revoked from sharing indicator.")
          }
          .buttonStyle(.plain)
          .font(Look.ours(11, .semibold))
          .foregroundStyle(Look.danger)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(Look.danger.opacity(0.12), in: Capsule())
          .accessibilityLabel("Stop screen capture and revoke upload consent immediately")
        } else if info.canRevokeImmediately {
          Button("Revoke") {
            capture.revokeAllConsent()
          }
          .buttonStyle(.plain)
          .font(Look.ours(11, .semibold))
          .foregroundStyle(Look.danger)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(Look.danger.opacity(0.12), in: Capsule())
          .accessibilityLabel("Revoke visual upload consent immediately")
        } else if info.canStopCapture {
          Button("Stop") {
            capture.emergencyStop(reason: "Stopped from capture indicator.")
          }
          .buttonStyle(.plain)
          .font(Look.ours(11, .semibold))
          .foregroundStyle(Look.danger)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(Look.danger.opacity(0.12), in: Capsule())
          .accessibilityLabel("Stop screen capture immediately")
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(Look.surfaceStrong, in: Capsule())
      .overlay { Capsule().strokeBorder(tint(for: info).opacity(0.35), lineWidth: 0.9) }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(info.accessibilityLabel)
      .help(info.detail)
      .onAppear { consentObserver.bind(to: capture.consentStore) }
      .onDisappear { consentObserver.unbind() }
    } else {
      Color.clear
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .onAppear { consentObserver.bind(to: capture.consentStore) }
        .onDisappear { consentObserver.unbind() }
    }
  }

  private func tint(for info: VisualSharingDescriptor) -> Color {
    if info.isRecordingLocalReplay { return Look.danger }
    switch capture.status {
    case .pausedSensitive, .permissionDenied: return Look.amber
    case .failed: return Look.danger
    default:
      if info.isSharingEnabled || info.isCapturing { return Look.falls }
      if info.isPendingReview { return Look.amber }
      return Look.quiet
    }
  }
}

/// Explicit consent preview shown before any captured still frame leaves this Mac.
/// Supports one-shot, single-task, and (when wired) scoped active-session approval across
/// explicitly checked user-approved apps.
struct VisualConsentSheet: View {
  @Bindable var capture: ScreenCaptureController
  let selection: ModelSelection?
  var sessionApprovalApps: [VisualApprovedApp] = []
  var onGrantSession: ((_ approvedApps: [VisualApprovedApp]) -> Bool)? = nil
  let onDecision: (_ approved: Bool, _ requestID: UUID?) -> Void

  @State private var didResolve = false
  @State private var boundRequestID: UUID?
  @State private var selectedSessionAppKeys: Set<String> = []
  @State private var didInitializeSessionSelection = false

  private var effectiveSelection: ModelSelection? {
    capture.pendingConsentSelection ?? selection
  }

  private var availableSessionApps: [VisualApprovedApp] {
    var combined: [VisualApprovedApp] = []
    var seen = Set<String>()
    if let frame = capture.pendingPreviewFrame, !frame.targetScopeKey.hasPrefix("display:") {
      combined.append(
        VisualApprovedApp(appName: frame.targetAppName, bundleID: frame.targetBundleID)
      )
    }
    if sessionApprovalApps.isEmpty {
      combined.append(contentsOf: capture.candidateVisualSessionApps)
    } else {
      combined.append(contentsOf: sessionApprovalApps)
    }
    return combined.filter { app in
      guard !app.normalizedAppName.isEmpty, !app.isExcluded(by: capture.policy.exclusions) else {
        return false
      }
      return seen.insert(app.normalizedAppName).inserted
    }
  }

  private var chosenSessionApps: [VisualApprovedApp] {
    availableSessionApps.filter { selectedSessionAppKeys.contains($0.normalizedAppName) }
  }

  private var sessionTargetIsDisplay: Bool {
    if case .display = capture.policy.target { return true }
    return false
  }

  private var canGrantSession: Bool {
    guard onGrantSession != nil,
      capture.activeSessionID != nil,
      let effectiveSelection,
      effectiveSelection.model.isVerified,
      effectiveSelection.model.capabilities.supportsImageInput,
      capture.policy.mode.usesScreenCapture
    else { return false }
    if sessionTargetIsDisplay {
      return true
    }
    return !chosenSessionApps.isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Label("Send captured image?", systemImage: "viewfinder")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
        Spacer()
        Button("Close") {
          denyOnce()
        }
      }

      if let frame = capture.pendingPreviewFrame {
        if let nsImage = NSImage(data: frame.imageData) {
          Image(nsImage: nsImage)
            .resizable()
            .scaledToFit()
            .frame(maxHeight: 240)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Look.line, lineWidth: 0.8)
            }
            .accessibilityLabel("Preview of captured image from \(frame.targetAppName)")
        }

        VStack(alignment: .leading, spacing: 4) {
          Text("Target: \(frame.targetAppName) · \(frame.width)×\(frame.height) · \(frame.sizeLabel)")
            .font(Look.ours(12.5, .medium))
          if let effectiveSelection {
            Text("Destination: \(effectiveSelection.sourceLabel) · Mode: \(capture.policy.mode.title)")
              .font(Look.ours(12))
              .foregroundStyle(.secondary)
          }
          Text(VisualPrivacyCopy.sampledFramesDetail)
            .font(Look.ours(11.5))
            .foregroundStyle(.secondary)
        }
      }

      if capture.policy.mode == .live {
        Text(VisualPrivacyCopy.liveModeNoImplicitUploadNote)
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.amber)
      }

      if onGrantSession != nil, capture.activeSessionID != nil,
        (!availableSessionApps.isEmpty || sessionTargetIsDisplay)
      {
        VStack(alignment: .leading, spacing: 6) {
          Text(
            sessionTargetIsDisplay
              ? "Target for “Allow for this session”"
              : "Apps for “Allow for this session”"
          )
          .font(Look.ours(11.5, .semibold))
          .foregroundStyle(Look.ink)
          if sessionTargetIsDisplay {
            Text("Selected display: \(capture.policy.target.displayLabel)")
              .font(Look.ours(12))
          }
          ForEach(availableSessionApps, id: \.self) { app in
            Toggle(
              app.appName,
              isOn: Binding(
                get: { selectedSessionAppKeys.contains(app.normalizedAppName) },
                set: { enabled in
                  if enabled {
                    selectedSessionAppKeys.insert(app.normalizedAppName)
                  } else {
                    selectedSessionAppKeys.remove(app.normalizedAppName)
                  }
                }
              )
            )
            .font(Look.ours(12))
          }
          Text(
            VisualPrivacyCopy.sessionScopeExplanation(
              approvedApps: chosenSessionApps,
              selection: effectiveSelection,
              mode: capture.policy.mode,
              target: capture.policy.target
            )
          )
          .font(Look.ours(11))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }

      VStack(alignment: .leading, spacing: 3) {
        Text(VisualPrivacyCopy.localReplayVsSampledFramesTitle)
          .font(Look.ours(11, .semibold))
          .foregroundStyle(Look.ink)
        Text(VisualPrivacyCopy.localReplayVsSampledFramesBody + " " + VisualPrivacyCopy.expirationRulesSummary)
          .font(Look.ours(11))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let reason = capture.pendingConsentReason {
        Text(reason)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }

      HStack(spacing: 8) {
        Spacer()
        Button("Don’t send") {
          denyOnce()
        }
        .buttonStyle(WordButton())
        .keyboardShortcut(.cancelAction)
        if let onGrantSession {
          Button("Allow for this session") {
            let approvedApps = chosenSessionApps
            resolve {
              onGrantSession(approvedApps)
            }
          }
          .buttonStyle(WordButton())
          .disabled(!canGrantSession)
          .accessibilityHint("Approves sampled still frames for the checked apps during this active session only. Excluded apps stay blocked and sharing can be revoked immediately.")
        }
        Button("Allow for this task") {
          resolve {
            capture.grantConsentForCurrentTask()
          }
        }
        .buttonStyle(WordButton())
        .disabled(effectiveSelection == nil || !capture.canGrantForCurrentTask)
        Button("Send once") {
          resolve {
            capture.grantConsentOnceForPendingFrame()
          }
        }
        .buttonStyle(WordButton(isMain: true))
        .keyboardShortcut(.defaultAction)
        .disabled(effectiveSelection == nil || !capture.canGrantOnceForPendingFrame)
      }
    }
    .padding(20)
    .frame(width: 560)
    .background(Look.surface)
    .onAppear {
      if boundRequestID == nil {
        boundRequestID = capture.pendingConsentRequestID
      }
      initializeSessionSelectionIfNeeded()
    }
    .onChange(of: capture.pendingConsentRequestID) { _, newID in
      guard let newID, newID != boundRequestID else { return }
      boundRequestID = newID
      didResolve = false
      didInitializeSessionSelection = false
      selectedSessionAppKeys = []
      initializeSessionSelectionIfNeeded()
    }
    .onDisappear {
      denyOnce()
    }
  }

  private func initializeSessionSelectionIfNeeded() {
    guard !didInitializeSessionSelection else { return }
    didInitializeSessionSelection = true
    guard !sessionTargetIsDisplay,
      let frame = capture.pendingPreviewFrame,
      !frame.targetScopeKey.hasPrefix("display:")
    else {
      selectedSessionAppKeys = []
      return
    }
    let key = frame.targetAppName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    selectedSessionAppKeys = availableSessionApps.contains(where: { $0.normalizedAppName == key })
      ? [key]
      : []
  }

  private func resolve(_ grant: () -> Bool) {
    guard !didResolve else { return }
    let requestID = boundRequestID ?? capture.pendingConsentRequestID
    didResolve = true
    let approved = grant()
    onDecision(approved, requestID)
  }

  private func denyOnce() {
    guard !didResolve else { return }
    let requestID = boundRequestID ?? capture.pendingConsentRequestID
    didResolve = true
    capture.dismissPendingPreview()
    onDecision(false, requestID)
  }
}

/// Strictly local replay player for explicitly recorded MP4 sessions.
struct ScreenReplayView: View {
  @Bindable var capture: ScreenCaptureController
  @Environment(\.dismiss) private var dismiss

  @State private var selectedID: UUID?
  @State private var player: AVPlayer?

  private var selectedRecord: ScreenReplayRecord? {
    if let selectedID, let found = capture.replays.first(where: { $0.id == selectedID }) {
      return found
    }
    return capture.replays.first
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Local screen replays")
            .font(Look.ours(16, .semibold))
          Text("Stored privately on this Mac · No audio · Never uploaded (separate from consented sampled frames)")
            .font(Look.ours(11.5))
            .foregroundStyle(.secondary)
        }
        Spacer()
        if !capture.replays.isEmpty {
          Button("Delete all", role: .destructive) {
            player?.pause()
            player = nil
            capture.deleteAllReplays()
          }
          .controlSize(.small)
        }
        Button("Done") { dismiss() }
      }

      if capture.replays.isEmpty {
        ContentUnavailableView(
          "No local replays",
          systemImage: "film",
          description: Text("Enable “Record local video for replay” in Settings to save task replays on this Mac.")
        )
        .frame(maxWidth: .infinity, minHeight: 260)
      } else {
        HStack(alignment: .top, spacing: 14) {
          List(capture.replays, selection: $selectedID) { record in
            VStack(alignment: .leading, spacing: 2) {
              Text(record.targetLabel)
                .font(Look.ours(12.5, .medium))
                .lineLimit(1)
              Text("\(record.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(Int(record.durationSeconds))s · \(record.sizeLabel)")
                .font(Look.ours(11))
                .foregroundStyle(.secondary)
            }
            .tag(record.id)
          }
          .frame(width: 230, height: 320)

          VStack(alignment: .leading, spacing: 10) {
            if let player {
              VideoPlayer(player: player)
                .frame(height: 240)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Look.fill)
                .frame(height: 240)
                .overlay { Text("Select a recording").foregroundStyle(.secondary) }
            }

            if let record = selectedRecord {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text("\(record.mode.title) · \(record.sampledFrameCount) sampled · \(record.codec.uppercased())")
                    .font(Look.ours(11.5, .medium))
                  Text(record.stoppedReason)
                    .font(Look.ours(11))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reveal") {
                  if let url = capture.replayStore.videoURL(for: record) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                  }
                }
                .controlSize(.small)
                Button("Delete", role: .destructive) {
                  player?.pause()
                  player = nil
                  capture.deleteReplay(record)
                }
                .controlSize(.small)
              }
            }
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
    .padding(20)
    .frame(width: 720, height: 420)
    .onAppear {
      capture.reloadReplays()
      selectedID = capture.replays.first?.id
      loadSelectedPlayer()
    }
    .onChange(of: selectedID) { loadSelectedPlayer() }
    .onDisappear {
      player?.pause()
      player = nil
    }
  }

  private func loadSelectedPlayer() {
    player?.pause()
    guard let record = selectedRecord, let url = capture.replayStore.videoURL(for: record) else {
      player = nil
      return
    }
    player = AVPlayer(url: url)
  }
}
