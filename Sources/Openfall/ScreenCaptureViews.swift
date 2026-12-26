import AppKit
import AVKit
import OpenfallCore
import SwiftUI

/// Drop-in settings section for observation modes, Screen Recording access, targets, exclusions,
/// explicit remote visual consent, and optional local-only video replay recording.
struct CaptureSettingsSection: View {
  @Bindable var capture: ScreenCaptureController
  @Bindable var providers: ProviderController

  @State private var selectedTargetKind: CaptureTargetKind = .frontTaskWindow

  private var selectedModelSupportsVision: Bool {
    guard let model = providers.selectedModel else { return false }
    return model.isVerified && model.capabilities.supportsImageInput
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
        capturePrivacyControls
      } else {
        Text("Accessibility-only is active. No Screen Recording prompt is requested and no screenshots or video are captured.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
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
          .foregroundStyle(Look.quiet)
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
            .foregroundStyle(Look.quiet)
        }
      }
      .padding(.vertical, 4)
    }
  }

  @ViewBuilder private var remoteConsentControls: some View {
    LabeledContent {
      HStack(spacing: 8) {
        if capture.status.isCapturing {
          Button("Stop", role: .destructive) { capture.emergencyStop() }
            .controlSize(.small)
        }
        Button("Revoke consent") { capture.revokeAllConsent() }
          .controlSize(.small)
      }
    } label: {
      Text("Remote visual upload")
      Text(remoteConsentDescription)
    }

    if selectedModelSupportsVision {
      HStack(spacing: 8) {
        Button("Allow for current model…") { capture.grantConsentForCurrentProviderModel() }
          .controlSize(.small)
        Button("Preview still capture") {
          Task { await capture.captureSinglePreview() }
        }
        .controlSize(.small)
        .disabled(!capture.permissionGranted)
      }
    } else {
      Text("Current AI model does not advertise image input. Capture stays local or falls back to Accessibility.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.amber)
    }
  }

  private var remoteConsentDescription: String {
    "\(capture.consentSummary). Unseen frames and replay video are never uploaded automatically."
  }

  @ViewBuilder private var replayControls: some View {
    Toggle(isOn: $capture.policy.localReplayRecordingEnabled) {
      Text("Record local video for replay")
      Text("Off by default. Writes MP4 strictly on this Mac with no audio (max \(capture.policy.maxRecordingDurationSeconds / 60) min). Never uploaded.")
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

  @ViewBuilder private var capturePrivacyControls: some View {
    DisclosureGroup("Privacy, redaction & battery savings") {
      VStack(alignment: .leading, spacing: 7) {
        Toggle(
          isOn: Binding(
            get: { capture.privacyPolicy.capture.excludePrivateBrowsing },
            set: { capture.privacyPolicy.capture.excludePrivateBrowsing = $0 })
        ) {
          Text("Exclude private browsing windows")
          Text("Private/incognito windows are never captured, observed, or uploaded.")
        }
        .font(Look.ours(12))
        Toggle(
          isOn: Binding(
            get: { capture.privacyPolicy.capture.pauseOnSensitiveContent },
            set: { capture.privacyPolicy.capture.pauseOnSensitiveContent = $0 })
        ) {
          Text("Pause capture on sensitive content")
          Text("Detected passwords, tokens, payment cards, or private keys pause screen capture.")
        }
        .font(Look.ours(12))
        Toggle(
          isOn: Binding(
            get: { capture.privacyPolicy.capture.requireRedactionAttestation },
            set: { capture.privacyPolicy.capture.requireRedactionAttestation = $0 })
        ) {
          Text("Require redaction attestation before upload")
          Text("Fails closed if a frame has no verified redaction pass.")
        }
        .font(Look.ours(12))
        Toggle(
          isOn: Binding(
            get: { capture.privacyPolicy.performance.adaptiveSampling.isEnabled },
            set: { capture.privacyPolicy.performance.adaptiveSampling.isEnabled = $0 })
        ) {
          Text("Adaptive frame sampling")
          Text("Backs off while idle and speeds up only when the screen changes.")
        }
        .font(Look.ours(12))
        Toggle(
          isOn: Binding(
            get: { capture.privacyPolicy.performance.batterySaverEnabled },
            set: { capture.privacyPolicy.performance.batterySaverEnabled = $0 })
        ) {
          Text("Battery savings")
          Text("Slower sampling and lower frame rates on Low Power Mode, low battery, or thermal pressure.")
        }
        .font(Look.ours(12))
        Toggle(
          isOn: Binding(
            get: { capture.privacyPolicy.performance.pauseReplayInBatterySaver },
            set: { capture.privacyPolicy.performance.pauseReplayInBatterySaver = $0 })
        ) {
          Text("Pause replay in battery saver")
          Text("Keeps local recordings off while battery saver is active.")
        }
        .font(Look.ours(12))
        if capture.privacyPolicy.privateMode {
          Text("Private mode is on: replay recording and screenshot history files are disabled.")
            .font(Look.ours(11))
            .foregroundStyle(Look.amber)
        }
        Text("Full permission profiles, redaction regions, outgoing data preview, network log, retention, and wipe are in Privacy settings.")
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
      }
      .padding(.vertical, 4)
    }
  }
}

/// Visible capture/recording indicator with an immediate Stop button.
/// Never relies on color alone; includes distinct symbols, text labels, and VoiceOver traits.
struct CaptureStatusPill: View {
  @Bindable var capture: ScreenCaptureController

  var body: some View {
    if capture.status.showsPill {
      HStack(spacing: 8) {
        Image(systemName: capture.status.symbol)
          .font(Look.ours(11.5, .semibold))
          .foregroundStyle(tint)
        Text(capture.status.label)
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.ink)
          .lineLimit(1)
          .truncationMode(.middle)
        if capture.status.isCapturing || capture.status.isRecording {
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
      .overlay { Capsule().strokeBorder(tint.opacity(0.35), lineWidth: 0.9) }
      .accessibilityElement(children: .combine)
      .accessibilityLabel(capture.status.label)
    }
  }

  private var tint: Color {
    switch capture.status {
    case .live(_, _, _, let isRecording, _): isRecording ? Look.danger : Look.falls
    case .capturingStill, .requestingPermission, .stopping: Look.falls
    case .pausedSensitive, .permissionDenied: Look.amber
    case .failed: Look.danger
    case .accessibilityOnly, .armed: Look.quiet
    }
  }
}

/// Explicit consent preview shown before any captured still frame leaves this Mac.
struct VisualConsentSheet: View {
  @Bindable var capture: ScreenCaptureController
  let selection: ModelSelection?
  let onDecision: (_ approved: Bool, _ requestID: UUID?) -> Void

  @State private var didResolve = false
  @State private var boundRequestID: UUID?

  private var effectiveSelection: ModelSelection? {
    capture.pendingConsentSelection ?? selection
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
        .buttonStyle(WordButton())
      }

      if let frame = capture.pendingPreviewFrame {
        if let nsImage = NSImage(data: frame.imageData) {
          Image(nsImage: nsImage)
            .resizable()
            .scaledToFit()
            .frame(maxHeight: 280)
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
            .foregroundStyle(Look.ink)
          if let effectiveSelection {
            Text("Destination: \(effectiveSelection.sourceLabel)")
              .font(Look.ours(12))
              .foregroundStyle(Look.quiet)
          }
          Text("Audio is never captured. Only this still frame is sent; replay videos stay local.")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
        }
      }

      if let reason = capture.pendingConsentReason {
        Text(reason)
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
      }

      HStack(spacing: 10) {
        Spacer()
        Button("Don’t send") {
          denyOnce()
        }
        .buttonStyle(WordButton())
        .keyboardShortcut(.cancelAction)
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
    .frame(minWidth: 460, idealWidth: 520)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onAppear {
      if boundRequestID == nil {
        boundRequestID = capture.pendingConsentRequestID
      }
    }
    .onDisappear {
      denyOnce()
    }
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
            .foregroundStyle(Look.ink)
          Text("Stored privately on this Mac · No audio · Never uploaded")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
        }
        Spacer()
        if !capture.replays.isEmpty {
          Button("Delete all", role: .destructive) {
            player?.pause()
            player = nil
            capture.deleteAllReplays()
          }
          .buttonStyle(WordButton(isDestructive: true))
        }
        Button("Done") { dismiss() }
          .buttonStyle(WordButton(isMain: true))
          .keyboardShortcut(.cancelAction)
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
                .foregroundStyle(Look.ink)
                .lineLimit(1)
              Text("\(record.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(Int(record.durationSeconds))s · \(record.sizeLabel)")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
            }
            .tag(record.id)
          }
          .scrollContentBackground(.hidden)
          .background(Look.surface.opacity(0.68), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
              .strokeBorder(Look.line, lineWidth: 0.85)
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
                .overlay { Text("Select a recording").foregroundStyle(Look.quiet) }
            }

            if let record = selectedRecord {
              HStack {
                VStack(alignment: .leading, spacing: 2) {
                  Text("\(record.mode.title) · \(record.sampledFrameCount) sampled · \(record.codec.uppercased())")
                    .font(Look.ours(11.5, .medium))
                    .foregroundStyle(Look.ink)
                  Text(record.stoppedReason)
                    .font(Look.ours(11))
                    .foregroundStyle(Look.quiet)
                }
                Spacer()
                Button("Reveal") {
                  if let url = capture.replayStore.videoURL(for: record) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                  }
                }
                .buttonStyle(WordButton())
                Button("Delete", role: .destructive) {
                  player?.pause()
                  player = nil
                  capture.deleteReplay(record)
                }
                .buttonStyle(WordButton(isDestructive: true))
              }
            }
          }
          .frame(maxWidth: .infinity)
        }
      }
    }
    .padding(20)
    .frame(minWidth: 640, idealWidth: 720, minHeight: 400, idealHeight: 440)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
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
