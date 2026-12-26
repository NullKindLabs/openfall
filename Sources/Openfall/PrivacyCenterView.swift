import Foundation
import OpenfallCore
import SwiftUI

/// Privacy center settings: profiles, read-only/private modes, capture privacy, screenshot
/// redaction, outgoing data preview, network activity, retention/wipe, adaptive sampling and
/// battery savings, indicators, and emergency controls. Uses plain controls with labels/hints.
struct PrivacyCenterView: View {
  @Bindable var privacy: PrivacyController
  @Bindable var capture: ScreenCaptureController
  @Bindable var workspace: WorkspaceController
  var showsHeader = false
  @Environment(\.dismiss) private var dismiss

  @State private var newProfileName = ""
  @State private var selectedProfileEditorID: UUID?

  var body: some View {
    VStack(spacing: 0) {
      if showsHeader {
        HStack(spacing: 10) {
          Image(systemName: privacy.indicator.symbol)
            .font(Look.ours(15, .semibold))
            .foregroundStyle(tint(privacy.indicator.level))
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("Privacy Center")
              .font(Look.ours(16, .semibold))
              .foregroundStyle(Look.ink)
              .accessibilityAddTraits(.isHeader)
            Text("Profiles, read-only & private modes, redaction, network log, and local data wipe.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
              .lineLimit(1)
          }
          Spacer(minLength: 8)
          Button("Done") { dismiss() }
            .buttonStyle(WordButton(isMain: true))
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close Privacy Center")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        Rectangle().fill(Look.line).frame(height: 1)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          indicatorCard
          modesCard
          profilesCard
          capturePrivacyCard
          redactionCard
          performanceCard
          outgoingPreviewCard
          networkCard
          retentionCard
          wipeCard
        }
        .padding(18)
        .frame(maxWidth: 760, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onAppear {
      privacy.refreshIndicator(captureStatus: capture.status)
      if selectedProfileEditorID == nil { selectedProfileEditorID = privacy.policy.activeProfileID }
    }
    .onChange(of: capture.status) { _, status in
      privacy.refreshIndicator(captureStatus: status)
    }
  }

  // MARK: Computed helpers

  private func boolBinding(_ keyPath: WritableKeyPath<PrivacyPolicy, Bool>) -> Binding<Bool> {
    Binding(
      get: { privacy.policy[keyPath: keyPath] },
      set: { value in privacy.updatePolicy { $0[keyPath: keyPath] = value } })
  }

  private func doubleBinding(_ keyPath: WritableKeyPath<PrivacyPolicy, Double>) -> Binding<Double> {
    Binding(
      get: { privacy.policy[keyPath: keyPath] },
      set: { value in privacy.updatePolicy { $0[keyPath: keyPath] = value } })
  }

  private func intBinding(_ keyPath: WritableKeyPath<PrivacyPolicy, Int>) -> Binding<Int> {
    Binding(
      get: { privacy.policy[keyPath: keyPath] },
      set: { value in privacy.updatePolicy { $0[keyPath: keyPath] = value } })
  }

  // MARK: Cards

  private var indicatorCard: some View {
    let indicator = privacy.indicator
    return card("Privacy indicator", symbol: "shield.lefthalf.filled") {
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: indicator.symbol)
          .foregroundStyle(tint(indicator.level))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(indicator.title)
            .font(Look.ours(13, .semibold))
            .foregroundStyle(Look.ink)
          Text(indicator.detail)
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
          Text("Capture: \(capture.status.label)")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        Button("Emergency stop") {
          capture.emergencyStop(reason: "Emergency stop from Privacy Center.")
          privacy.emergencyStop()
        }
        .buttonStyle(WordButton(isDestructive: true))
        .accessibilityLabel("Emergency stop tasks, screen capture, and recording")
        .accessibilityHint("Stops active tasks, capture, and local replay recording immediately.")
      }
    }
  }

  private var modesCard: some View {
    card("Modes", symbol: "lock.shield") {
      Toggle(
        isOn: Binding(
          get: { privacy.isReadOnly },
          set: { privacy.setReadOnly($0) })
      ) {
        Text("Read-only mode")
        Text("Observe and answer only. Refuse clicks, typing, key presses, navigation, and app opens.")
      }
      .accessibilityLabel("Read-only mode")
      .accessibilityValue(privacy.isReadOnly ? "On" : "Off")

      Toggle(
        isOn: Binding(
          get: { privacy.isPrivateMode },
          set: { privacy.setPrivateMode($0) })
      ) {
        Text("Private mode")
        Text("Disables local memory use, hides workspace history from view, and prevents replay/screenshot persistence.")
      }
      .accessibilityLabel("Private mode")
      .accessibilityValue(privacy.isPrivateMode ? "On" : "Off")
    }
  }

  private var profilesCard: some View {
    card("App & site permission profiles", symbol: "person.crop.rectangle.stack") {
      Picker(
        "Active profile",
        selection: Binding(
          get: { privacy.policy.activeProfileID?.uuidString ?? "none" },
          set: { raw in
            let id = UUID(uuidString: raw)
            privacy.setActiveProfile(id: id)
            selectedProfileEditorID = id
          })
      ) {
        Text("No profile (default)").tag("none")
        ForEach(privacy.policy.profiles) { profile in
          Text(profile.name).tag(profile.id.uuidString)
        }
      }
      .accessibilityLabel("Active permission profile")

      HStack(spacing: 8) {
        TextField("New profile name", text: $newProfileName)
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("New profile name")
        Button("Add profile") {
          let profile = privacy.addProfile(name: newProfileName)
          newProfileName = ""
          selectedProfileEditorID = profile.id
        }
        .buttonStyle(WordButton())
        .accessibilityLabel("Add permission profile")
      }

      if privacy.policy.profiles.isEmpty {
        Text("No profiles yet. The default allows normal app/site access subject to hard-blocked sensitive apps.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      } else {
        Picker(
          "Edit profile",
          selection: Binding(
            get: { selectedProfileEditorID ?? privacy.policy.profiles.first?.id ?? UUID() },
            set: { selectedProfileEditorID = $0 })
        ) {
          ForEach(privacy.policy.profiles) { profile in
            Text(profile.name).tag(profile.id)
          }
        }
        .accessibilityLabel("Profile to edit")
        if let id = selectedProfileEditorID ?? privacy.policy.profiles.first?.id {
          ProfileEditor(privacy: privacy, profileID: id)
        }
      }
    }
  }

  private var capturePrivacyCard: some View {
    card("Screen capture privacy", symbol: "viewfinder") {
      Toggle(isOn: boolBinding(\.capture.excludePrivateBrowsing)) {
        Text("Exclude private browsing windows")
        Text("Private/incognito windows are hidden from capture, observation, and visual upload.")
      }
      .accessibilityLabel("Exclude private browsing windows")

      Toggle(isOn: boolBinding(\.capture.pauseOnSensitiveContent)) {
        Text("Pause capture on sensitive content")
        Text("Detected passwords, tokens, private keys, payment cards, SSNs, or emails pause capture.")
      }
      .accessibilityLabel("Pause capture on sensitive content")

      Toggle(isOn: boolBinding(\.capture.requireRedactionAttestation)) {
        Text("Require redaction attestation before upload")
        Text("Fails closed if a captured frame has no verified redaction pass.")
      }
      .accessibilityLabel("Require redaction attestation before upload")

      Toggle(isOn: boolBinding(\.capture.storeScreenshotFiles)) {
        Text("Store local redacted screenshot files")
        Text("Off by default. When enabled, only redacted stills are stored privately for screenshot history.")
      }
      .accessibilityLabel("Store local redacted screenshot files")

      if privacy.isPrivateMode {
        Text("Private mode is on: replay recording and screenshot files are disabled until private mode is turned off.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
      }
    }
  }

  private var redactionCard: some View {
    card("Screenshot redaction", symbol: "rectangle.dashed") {
      Toggle(
        isOn: Binding(
          get: { privacy.policy.capture.redaction.redactWholeFrameForSensitiveContent },
          set: { value in
            privacy.updatePolicy {
              $0.capture.redaction.redactWholeFrameForSensitiveContent = value
            }
          })
      ) {
        Text("Redact whole frame when sensitive content is detected")
        Text("Fallback when pause-on-sensitive is off. Normal regions below are always applied to stills and live frames.")
      }
      .accessibilityLabel("Redact whole frame for sensitive content")

      Text("Redaction regions (normalized top-left coordinates, 0–1)")
        .font(Look.ours(12, .medium))
        .foregroundStyle(Look.ink)

      if privacy.policy.capture.redaction.regions.isEmpty {
        Text("No regions configured. Add one to black out a menu bar, notification corner, or account panel.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(Array(privacy.policy.capture.redaction.regions.enumerated()), id: \.offset) { index, region in
          HStack(spacing: 8) {
            Text("#\(index + 1)  x \(String(format: "%.2f", region.x)) · y \(String(format: "%.2f", region.y)) · w \(String(format: "%.2f", region.width)) · h \(String(format: "%.2f", region.height))")
              .font(Look.mono(11))
              .foregroundStyle(Look.ink)
            Spacer(minLength: 8)
            Button("Remove") {
              privacy.updatePolicy { $0.capture.redaction.regions.remove(at: index) }
            }
            .buttonStyle(WordButton(isDestructive: true))
            .accessibilityLabel("Remove redaction region \(index + 1)")
          }
        }
      }

      RedactionRegionEditor(privacy: privacy)
    }
  }

  private var performanceCard: some View {
    card("Adaptive sampling & battery savings", symbol: "leaf") {
      Toggle(isOn: boolBinding(\.performance.adaptiveSampling.isEnabled)) {
        Text("Adaptive frame sampling")
        Text("Stretches sampling interval while the screen is idle; snaps back on meaningful change.")
      }
      .accessibilityLabel("Adaptive frame sampling")

      Toggle(isOn: boolBinding(\.performance.batterySaverEnabled)) {
        Text("Battery saver")
        Text("Slower sampling, lower frame rates, and replay pausing on low battery, Low Power Mode, or thermal pressure.")
      }
      .accessibilityLabel("Battery saver")

      Toggle(isOn: boolBinding(\.performance.pauseReplayInBatterySaver)) {
        Text("Pause local replay in battery saver")
        Text("Local replay recording does not start while battery saver is active.")
      }
      .accessibilityLabel("Pause local replay in battery saver")

      Toggle(isOn: boolBinding(\.performance.pauseLiveCaptureInLowPowerMode)) {
        Text("Pause live capture in Low Power Mode")
        Text("Falls back to Accessibility observation while Low Power Mode is on.")
      }
      .accessibilityLabel("Pause live capture in Low Power Mode")

      HStack(spacing: 10) {
        labeledDoubleField("Base interval (s)", value: doubleBinding(\.performance.adaptiveSampling.baseIntervalSeconds))
        labeledDoubleField("Idle maximum (s)", value: doubleBinding(\.performance.adaptiveSampling.maximumIntervalSeconds))
        labeledDoubleField("Idle backoff ×", value: doubleBinding(\.performance.adaptiveSampling.idleBackoffMultiplier))
      }
      HStack(spacing: 10) {
        labeledDoubleField("Low battery threshold", value: doubleBinding(\.performance.adaptiveSampling.lowBatteryThreshold))
        labeledDoubleField("Critical pause battery", value: doubleBinding(\.performance.pauseLiveCaptureBelowBattery))
        labeledIntField("Live FPS", value: intBinding(\.performance.liveFramesPerSecond))
      }
      HStack(spacing: 10) {
        labeledIntField("Recording FPS", value: intBinding(\.performance.recordingFramesPerSecond))
        labeledIntField("Saver recording FPS", value: intBinding(\.performance.batterySaverRecordingFramesPerSecond))
        labeledIntField("Saver live FPS", value: intBinding(\.performance.batterySaverLiveFramesPerSecond))
      }
    }
  }

  private var outgoingPreviewCard: some View {
    card("Outgoing data preview", symbol: "paperplane") {
      if let preview = privacy.outgoingPreview {
        VStack(alignment: .leading, spacing: 6) {
          Text("\(preview.kind.rawValue.capitalized) → \(preview.destination)")
            .font(Look.ours(12.5, .semibold))
            .foregroundStyle(Look.ink)
          Text("\(preview.characterCount) chars · \(preview.byteCount ?? 0) bytes · \(preview.estimatedTokens.map { "~\($0) tokens" } ?? "image/no text") · \(preview.includesImage ? "includes image" : "text only") · \(preview.containsRedactions ? "redactions applied" : "no redaction patterns matched")")
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
          Text(preview.redactedPreview)
            .font(Look.mono(11))
            .foregroundStyle(Look.ink)
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          if !preview.includedSections.isEmpty {
            Text("Includes: \(preview.includedSections.joined(separator: " · "))")
              .font(Look.ours(11))
              .foregroundStyle(Look.quiet)
          }
          if !preview.excludedSections.isEmpty {
            Text("Excluded: \(preview.excludedSections.joined(separator: " · "))")
              .font(Look.ours(11))
              .foregroundStyle(Look.quiet)
          }
          ForEach(preview.warnings, id: \.self) { warning in
            Text(warning)
              .font(Look.ours(11))
              .foregroundStyle(Look.amber)
          }
          Button("Clear preview") { privacy.clearOutgoingPreview() }
            .buttonStyle(WordButton())
            .accessibilityLabel("Clear outgoing data preview")
        }
      } else {
        Text("No outgoing payload preview yet. Previews are built before model requests, searches, and visual uploads; secrets are redacted.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
    }
  }

  private var networkCard: some View {
    card("Network activity", symbol: "antenna.radiowaves.left.and.right") {
      if workspace.networkActivity.isEmpty {
        Text("No recorded outbound network activity in this workspace.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(workspace.networkActivity) { entry in
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: "arrow.up.right.circle")
              .foregroundStyle(Look.falls)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text("\(entry.method) \(entry.host)")
                .font(Look.mono(11.5))
                .foregroundStyle(Look.ink)
              Text("\(entry.purpose.title) · \(entry.timestamp.formatted(date: .omitted, time: .standard))\(entry.statusCode.map { " · HTTP \($0)" } ?? "")")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
              if !entry.outcome.isEmpty {
                Text(entry.outcome)
                  .font(Look.ours(11))
                  .foregroundStyle(Look.quiet)
              }
            }
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel("\(entry.method) \(entry.host). \(entry.purpose.title). \(entry.outcome)")
        }
        Button("Clear network activity") { workspace.wipe(.networkActivity) }
          .buttonStyle(WordButton(isDestructive: true))
          .accessibilityLabel("Clear network activity log")
      }
      Text("Only host, method, purpose, byte counts, and redacted outcome are logged. URLs with queries, headers, bodies, and credentials are never stored.")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
    }
  }

  private var retentionCard: some View {
    card("Retention", symbol: "hourglass") {
      HStack(spacing: 10) {
        labeledIntField("Max history tasks", value: intBinding(\.retention.maxHistoryTasks))
        labeledIntField("Max task age (days)", value: intBinding(\.retention.maxTaskAgeDays))
        labeledIntField("Timeline events / task", value: intBinding(\.retention.maxTimelineEventsPerTask))
      }
      HStack(spacing: 10) {
        labeledIntField("Max screenshot entries", value: intBinding(\.retention.maxScreenshotHistory))
        labeledIntField("Screenshot age (days)", value: intBinding(\.retention.maxScreenshotAgeDays))
        labeledIntField("Max replay entries", value: intBinding(\.retention.maxReplayHistory))
      }
      HStack(spacing: 10) {
        labeledIntField("Replay age (days)", value: intBinding(\.retention.maxReplayAgeDays))
        labeledIntField("Max network entries", value: intBinding(\.retention.maxNetworkEntries))
        labeledIntField("Max memory age (days)", value: intBinding(\.retention.maxMemoryAgeDays))
      }
      Text("Retention is applied whenever workspace, media, network, or memory records are saved or pruned.")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
    }
  }

  private var wipeCard: some View {
    card("Wipe local data", symbol: "trash") {
      Text("Deleted data cannot be recovered. Active tasks are stopped only by Emergency stop, not by wiping history.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], spacing: 8) {
        wipeButton("Wipe history", scope: .history, destructive: true)
        wipeButton("Wipe timelines", scope: .timeline, destructive: false)
        wipeButton("Wipe screenshots", scope: .screenshots, destructive: true)
        wipeButton("Wipe replays", scope: .replays, destructive: true)
        wipeButton("Wipe memory", scope: .memory, destructive: true)
        wipeButton("Wipe network log", scope: .networkActivity, destructive: false)
        wipeButton("Wipe usage", scope: .usage, destructive: false)
        wipeButton("Wipe performance", scope: .performance, destructive: false)
        wipeButton("Wipe diagnostics", scope: .diagnostics, destructive: false)
        wipeButton("Wipe everything", scope: .everything, destructive: true)
      }
      if let summary = privacy.lastWipeSummary {
        Text(summary)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.moss)
          .accessibilityLabel(summary)
      }
    }
  }

  private func wipeButton(_ title: String, scope: WipeScope, destructive: Bool) -> some View {
    Button(title) { privacy.requestWipe(scope) }
      .buttonStyle(WordButton(isDestructive: destructive))
      .accessibilityLabel(title)
  }

  // MARK: Reusable layout

  @ViewBuilder private func card<Content: View>(
    _ title: String, symbol: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(title, systemImage: symbol)
        .font(Look.ours(13.5, .semibold))
        .foregroundStyle(Look.ink)
        .accessibilityAddTraits(.isHeader)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(Look.surface.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
  }

  private func labeledIntField(_ title: String, value: Binding<Int>) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(Look.ours(11, .medium))
        .foregroundStyle(Look.quiet)
      TextField(title, value: value, format: .number)
        .textFieldStyle(.roundedBorder)
        .font(Look.ours(12))
        .accessibilityLabel(title)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func labeledDoubleField(_ title: String, value: Binding<Double>) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title)
        .font(Look.ours(11, .medium))
        .foregroundStyle(Look.quiet)
      TextField(title, value: value, format: .number)
        .textFieldStyle(.roundedBorder)
        .font(Look.ours(12))
        .accessibilityLabel(title)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func tint(_ level: PrivacyIndicator.Level) -> Color {
    switch level {
    case .quiet: Look.quiet
    case .active: Look.falls
    case .attention: Look.amber
    case .danger: Look.danger
    }
  }
}

/// Inline editor for normalized redaction rectangles.
private struct RedactionRegionEditor: View {
  @Bindable var privacy: PrivacyController
  @State private var x = "0"
  @State private var y = "0"
  @State private var width = "0.25"
  @State private var height = "0.25"
  @State private var errorText = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Add redaction region")
        .font(Look.ours(11.5, .medium))
        .foregroundStyle(Look.ink)
      HStack(spacing: 6) {
        coordinateField("X", text: $x)
        coordinateField("Y", text: $y)
        coordinateField("W", text: $width)
        coordinateField("H", text: $height)
        Button("Add region") { add() }
          .buttonStyle(WordButton())
          .accessibilityLabel("Add redaction region")
      }
      if !errorText.isEmpty {
        Text(errorText)
          .font(Look.ours(11))
          .foregroundStyle(Look.danger)
      }
    }
  }

  private func coordinateField(_ label: String, text: Binding<String>) -> some View {
    TextField(label, text: text)
      .textFieldStyle(.roundedBorder)
      .font(Look.mono(11))
      .frame(width: 58)
      .accessibilityLabel("\(label) normalized coordinate")
  }

  private func add() {
    guard let xv = Double(x), let yv = Double(y), let wv = Double(width), let hv = Double(height),
      (0...1).contains(xv), (0...1).contains(yv), wv > 0, hv > 0, xv + wv <= 1.0001, yv + hv <= 1.0001
    else {
      errorText = "Enter normalized values from 0 to 1 with x + w ≤ 1 and y + h ≤ 1."
      return
    }
    let region = NormalizedRedactionRegion(x: xv, y: yv, width: wv, height: hv)
    guard region.isValid else {
      errorText = "Region is empty after clamping."
      return
    }
    privacy.updatePolicy { $0.capture.redaction.regions.append(region) }
    errorText = ""
  }
}

/// Editor for one permission profile: defaults, readOnly/private exclusions, app and site rules.
private struct ProfileEditor: View {
  @Bindable var privacy: PrivacyController
  let profileID: UUID

  @State private var newAppPattern = ""
  @State private var newAppPermission: PermissionLevel = .block
  @State private var newSitePattern = ""
  @State private var newSitePermission: PermissionLevel = .block

  private var profile: PermissionProfile? {
    privacy.policy.profiles.first { $0.id == profileID }
  }

  var body: some View {
    if let profile {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          TextField(
            "Profile name",
            text: Binding(
              get: { profile.name },
              set: { name in
                var updated = profile
                updated.name = String(name.prefix(40))
                privacy.updateProfile(updated)
              })
          )
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("Profile name")
          Button("Delete profile") { privacy.deleteProfile(id: profileID) }
            .buttonStyle(WordButton(isDestructive: true))
            .accessibilityLabel("Delete profile \(profile.name)")
        }
        Toggle(
          isOn: Binding(
            get: { profile.readOnly },
            set: { value in
              var updated = profile
              updated.readOnly = value
              privacy.updateProfile(updated)
            })
        ) {
          Text("Profile is read-only")
        }
        Toggle(
          isOn: Binding(
            get: { profile.excludePrivateBrowsing },
            set: { value in
              var updated = profile
              updated.excludePrivateBrowsing = value
              privacy.updateProfile(updated)
            })
        ) {
          Text("Exclude private browsing")
        }
        HStack(spacing: 10) {
          Picker(
            "Default apps",
            selection: Binding(
              get: { profile.defaultAppPermission },
              set: { value in
                var updated = profile
                updated.defaultAppPermission = value
                privacy.updateProfile(updated)
              })
          ) {
            ForEach(PermissionLevel.allCases, id: \.self) { level in
              Text(level.title).tag(level)
            }
          }
          Picker(
            "Default sites",
            selection: Binding(
              get: { profile.defaultSitePermission },
              set: { value in
                var updated = profile
                updated.defaultSitePermission = value
                privacy.updateProfile(updated)
              })
          ) {
            ForEach(PermissionLevel.allCases, id: \.self) { level in
              Text(level.title).tag(level)
            }
          }
        }
        Group {
          Text("App rules")
            .font(Look.ours(12, .semibold))
            .foregroundStyle(Look.ink)
          if profile.appRules.isEmpty {
            Text("No app overrides.")
              .font(Look.ours(11))
              .foregroundStyle(Look.quiet)
          } else {
            ForEach(profile.appRules) { rule in
              HStack(spacing: 8) {
                Text("\(rule.pattern) · \(rule.permission.title)")
                  .font(Look.mono(11))
                  .foregroundStyle(Look.ink)
                Spacer(minLength: 8)
                Button("Remove") { privacy.removeAppRule(profileID: profileID, ruleID: rule.id) }
                  .buttonStyle(WordButton(isDestructive: true))
                  .accessibilityLabel("Remove app rule \(rule.pattern)")
              }
            }
          }
          HStack(spacing: 6) {
            TextField("App name or bundle ID (* wildcard)", text: $newAppPattern)
              .textFieldStyle(.roundedBorder)
              .accessibilityLabel("New app rule pattern")
            Picker("Permission", selection: $newAppPermission) {
              ForEach(PermissionLevel.allCases, id: \.self) { level in
                Text(level.title).tag(level)
              }
            }
            .labelsHidden()
            .frame(width: 100)
            .accessibilityLabel("New app rule permission")
            Button("Add app rule") {
              privacy.addAppRule(profileID: profileID, pattern: newAppPattern, permission: newAppPermission)
              newAppPattern = ""
            }
            .buttonStyle(WordButton())
            .disabled(newAppPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Add app rule")
          }
        }
        Group {
          Text("Site rules")
            .font(Look.ours(12, .semibold))
            .foregroundStyle(Look.ink)
          if profile.siteRules.isEmpty {
            Text("No site overrides.")
              .font(Look.ours(11))
              .foregroundStyle(Look.quiet)
          } else {
            ForEach(profile.siteRules) { rule in
              HStack(spacing: 8) {
                Text("\(rule.pattern) · \(rule.permission.title)")
                  .font(Look.mono(11))
                  .foregroundStyle(Look.ink)
                Spacer(minLength: 8)
                Button("Remove") { privacy.removeSiteRule(profileID: profileID, ruleID: rule.id) }
                  .buttonStyle(WordButton(isDestructive: true))
                  .accessibilityLabel("Remove site rule \(rule.pattern)")
              }
            }
          }
          HStack(spacing: 6) {
            TextField("Host or *.example.com", text: $newSitePattern)
              .textFieldStyle(.roundedBorder)
              .accessibilityLabel("New site rule host pattern")
            Picker("Permission", selection: $newSitePermission) {
              ForEach(PermissionLevel.allCases, id: \.self) { level in
                Text(level.title).tag(level)
              }
            }
            .labelsHidden()
            .frame(width: 100)
            .accessibilityLabel("New site rule permission")
            Button("Add site rule") {
              privacy.addSiteRule(profileID: profileID, pattern: newSitePattern, permission: newSitePermission)
              newSitePattern = ""
            }
            .buttonStyle(WordButton())
            .disabled(newSitePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Add site rule")
          }
        }
      }
      .padding(10)
      .background(Look.fill.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    } else {
      Text("Select a profile to edit.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }
}
