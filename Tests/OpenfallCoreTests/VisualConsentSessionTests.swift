import Foundation
import OpenfallCore

/// Offline tests for v0.0.5 scoped session visual consent, prompt deduplication, truthful
/// sharing indicators/copy, expiration on session/account/provider/model/mode/target changes,
/// preserved one-shot/task/provider semantics, and extension access-control boundaries.
struct VisualConsentSessionTests {
  private final class ObserverLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(record: VisualConsentRecord?, reason: VisualConsentExpirationReason?)] = []

    func append(_ record: VisualConsentRecord?, _ reason: VisualConsentExpirationReason?) {
      lock.lock()
      entries.append((record, reason))
      lock.unlock()
    }

    var count: Int {
      lock.lock()
      defer { lock.unlock() }
      return entries.count
    }

    var last: (record: VisualConsentRecord?, reason: VisualConsentExpirationReason?)? {
      lock.lock()
      defer { lock.unlock() }
      return entries.last
    }
  }

  private func visionSelection(
    provider: Provider = .go,
    accountID: String? = nil,
    modelID: String = "vision-model",
    supportsImageInput: Bool = true,
    isVerified: Bool = true,
    isCustom: Bool = false
  ) -> ModelSelection {
    let caps = ModelCapabilities(
      supportsChat: true,
      supportsTextInput: true,
      supportsTextOutput: true,
      supportsImageInput: supportsImageInput,
      supportsReasoning: false,
      reasoningEfforts: [],
      tokenLimitParameter: provider.transport == .responses ? .maxOutputTokens : .maxTokens,
      isVerified: isVerified
    )
    let descriptor = ModelDescriptor(
      id: modelID,
      displayName: modelID,
      provider: provider,
      transport: provider.transport,
      capabilities: caps,
      isCustom: isCustom
    )
    let account: ProviderAccountRef
    if let accountID {
      account = ProviderAccountRef(provider: provider, accountID: accountID)
    } else {
      account = .openCodeDefault(provider: provider)
    }
    return ModelSelection(account: account, model: descriptor)
  }

  private func sampleFrame(
    id: UUID = UUID(),
    appName: String = "Brave Browser",
    bundleID: String? = "com.brave.Browser",
    windowID: UInt32? = 101,
    displayID: UInt32? = nil,
    scopeKey: String? = nil,
    source: CaptureFrameSource = .still,
    mimeType: String = "image/jpeg",
    bytePattern: UInt8 = 0xAB,
    bytes: Int = 256,
    width: Int = 640,
    height: Int = 480,
    isSensitive: Bool = false,
    targetApproved: Bool = true,
    capturedAt: Date = Date(),
    taskID: UUID? = nil
  ) -> CapturedFrame {
    let resolvedScope: String
    if let scopeKey {
      resolvedScope = scopeKey
    } else if let displayID {
      resolvedScope = "display:\(displayID)"
    } else {
      let suffix = (bundleID ?? appName).lowercased()
      resolvedScope = "window:\(windowID ?? 0):\(suffix)"
    }
    return CapturedFrame(
      id: id,
      capturedAt: capturedAt,
      source: source,
      targetAppName: appName,
      targetBundleID: bundleID,
      targetWindowID: windowID,
      targetDisplayID: displayID,
      targetScopeKey: resolvedScope,
      mimeType: mimeType,
      imageData: Data(repeating: bytePattern, count: bytes),
      width: width,
      height: height,
      detail: .auto,
      isSensitiveContext: isSensitive,
      targetApproved: targetApproved,
      taskID: taskID
    )
  }

  private let brave = VisualApprovedApp(appName: "Brave Browser", bundleID: "com.brave.Browser")
  private let notes = VisualApprovedApp(appName: "Notes", bundleID: "com.apple.Notes")
  private let slack = VisualApprovedApp(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap")
  private let onePassword = VisualApprovedApp(appName: "1Password", bundleID: "com.1password.1password")

  func approvedAppsAndBindingsNormalizeAndMatchStrictly() throws {
    let normalized = VisualApprovedApp(appName: "  Brave Browser ", bundleID: " COM.BRAVE.BROWSER ")
    expect(normalized.appName == "Brave Browser")
    expect(normalized.normalizedAppName == "brave browser")
    expect(normalized.bundleID == "com.brave.browser")
    expect(VisualApprovedApp(appName: "Slack", bundleID: "   ").bundleID == nil)

    expect(normalized.matches(appName: "brave browser", bundleID: "com.brave.Browser"))
    expect(!normalized.matches(appName: "Brave Browser", bundleID: nil))
    expect(!normalized.matches(appName: "Brave Browser", bundleID: "com.evil.spoof"))
    expect(!normalized.matches(appName: "Notes", bundleID: "com.brave.Browser"))
    expect(VisualApprovedApp(appName: "Notes").matches(appName: "notes", bundleID: "com.apple.Notes"))

    var exclusions = CaptureExclusions()
    exclusions.toggleExcludedBundleID("com.brave.Browser")
    expect(normalized.isExcluded(by: exclusions))
    expect(onePassword.isExcluded(by: CaptureExclusions()))
    expect(!notes.isExcluded(by: CaptureExclusions()))

    let data = try JSONEncoder().encode(normalized)
    let decoded = try JSONDecoder().decode(VisualApprovedApp.self, from: data)
    expect(decoded == normalized)
    // Tampered raw JSON without normalizedAppName still normalizes on decode.
    let raw = Data(#"{"appName":"  Brave Browser ","bundleID":"COM.BRAVE.BROWSER"}"#.utf8)
    let rawDecoded = try JSONDecoder().decode(VisualApprovedApp.self, from: raw)
    expect(rawDecoded.matches(appName: "Brave Browser", bundleID: "com.brave.browser"))

    // Front-window session bindings allow switching only among explicitly approved apps.
    let binding = VisualSessionTargetBinding(
      policyTargetScopeKey: CaptureTargetSelection.frontTaskWindow.scopeKey,
      approvedApps: [brave, notes],
      approvedDisplayScopeKeys: ["display:7"] // ignored: not a display scope target
    )
    expect(binding.allowsFrontTaskWindowSwitching)
    expect(binding.approvedDisplayScopeKeys.isEmpty)
    expect(!binding.allowsDisplayScope("display:7"))
    expect(binding.matches(appName: "Brave Browser", bundleID: "com.brave.Browser", targetScopeKey: "window:101:com.brave.browser"))
    expect(binding.matches(appName: "Notes", bundleID: "com.apple.Notes", targetScopeKey: "window:202:com.apple.notes"))
    expect(!binding.matches(appName: "Notes", bundleID: "com.evil.notes", targetScopeKey: "window:202:com.evil.notes"))
    expect(!binding.matches(appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", targetScopeKey: "window:303:com.tinyspeck.slackmacgap"))
    expect(!binding.matches(appName: "Brave Browser", bundleID: nil, targetScopeKey: "window:101:com.brave.browser"))
    expect(binding.sortedAppNames == ["Brave Browser", "Notes"])

    // Fixed targets stay pinned; display requires the exact approved display scope.
    let fixed = VisualSessionTargetBinding(
      policyTargetScopeKey: "window:555:com.apple.notes",
      approvedApps: [notes]
    )
    expect(!fixed.allowsFrontTaskWindowSwitching)
    expect(fixed.matches(appName: "Notes", bundleID: "com.apple.Notes", targetScopeKey: "window:555:com.apple.notes"))
    expect(!fixed.matches(appName: "Notes", bundleID: "com.apple.Notes", targetScopeKey: "window:101:com.apple.notes"))

    let display = VisualSessionTargetBinding(
      policyTargetScopeKey: "display:7",
      approvedApps: [],
      approvedDisplayScopeKeys: ["display:7", "display:8", "window:1"]
    )
    expect(display.approvedDisplayScopeKeys == ["display:7"])
    expect(display.allowsDisplayScope("display:7"))
    expect(!display.allowsDisplayScope("display:8"))
    expect(display.matches(appName: "Display", bundleID: nil, targetScopeKey: "display:7"))

    let fixedData = try JSONEncoder().encode(binding)
    let fixedDecoded = try JSONDecoder().decode(VisualSessionTargetBinding.self, from: fixedData)
    expect(fixedDecoded == binding)
    expect(fixedDecoded.matches(appName: "Notes", bundleID: "com.apple.Notes", targetScopeKey: "window:202:com.apple.notes"))
  }

  func sessionGrantValidatesModeVisionAppsExclusionsAndTargets() {
    let sessionID = UUID()
    let store = VisualConsentStore()
    let selection = visionSelection()
    let screenshot = CapturePolicy(mode: .screenshot)
    let live = CapturePolicy(mode: .live)

    // Accessibility mode and non-vision/unverified models always fail closed.
    if case .rejected(.accessibilityMode) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: .accessibilityDefault, approvedApps: [brave]
    ) {} else { fatalError("Expected accessibility rejection") }

    let textOnly = visionSelection(modelID: "text-only", supportsImageInput: false)
    if case .rejected(.visionModelUnavailable("text-only")) = store.grantForSession(
      sessionID: sessionID, selection: textOnly, policy: screenshot, approvedApps: [brave]
    ) {} else { fatalError("Expected vision model rejection") }

    let unverified = visionSelection(modelID: "custom-v", isVerified: false, isCustom: true)
    if case .rejected(.visionCapabilityUnverified("custom-v")) = store.grantForSession(
      sessionID: sessionID, selection: unverified, policy: screenshot, approvedApps: [brave]
    ) {} else { fatalError("Expected unverified vision rejection") }

    // Empty and excluded-only sets are rejected.
    if case .rejected(.consentRequired) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: screenshot, approvedApps: []
    ) {} else { fatalError("Expected consentRequired for empty apps") }

    if case .rejected(.excludedTarget) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: screenshot, approvedApps: [onePassword]
    ) {} else { fatalError("Expected excludedTarget for excluded app") }

    expect(store.current() == nil)

    // Mixed list accepts only non-excluded apps and reports excluded ones.
    let observer = ObserverLog()
    let token = store.addObserver { record, reason in observer.append(record, reason) }
    let mixed = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: screenshot,
      approvedApps: [brave, onePassword, notes, brave]
    )
    guard case .granted(let record, let accepted, let rejected) = mixed else {
      fatalError("Expected mixed grant")
    }
    expect(Set(accepted) == Set([brave, notes]))
    expect(rejected == [onePassword])
    expect(record.sessionID == sessionID)
    expect(record.authorizedMode == .screenshot)
    expect(record.destinationLabel?.contains("OpenCode Go") == true)
    expect(record.destinationLabel?.contains("vision-model") == true)
    expect(record.approvedApps.contains(brave) && record.approvedApps.contains(notes))
    expect(!record.approvedApps.contains(onePassword))
    expect(record.summary.contains("Session sharing"))
    expect(observer.count == 1 && observer.last?.record == record && observer.last?.reason == nil)
    expect(store.revision() == 1)
    store.removeObserver(token)

    // Fixed application/window grants authorize only the pinned target app.
    let appPolicy = CapturePolicy(
      mode: .screenshot,
      target: .application(bundleID: "com.apple.Notes", appName: "Notes")
    )
    if case .rejected(.unapprovedTarget("Notes")) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: appPolicy, approvedApps: [brave]
    ) {} else { fatalError("Expected unapprovedTarget for fixed app") }
    guard case .granted(let fixedAppRecord, let fixedAccepted, _) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: appPolicy, approvedApps: [brave, notes]
    ) else { fatalError("Expected fixed app grant") }
    expect(fixedAccepted == [notes])
    expect(fixedAppRecord.approvedApps == [notes])

    let windowTarget = CaptureTargetSelection.window(
      windowID: 555, appName: "Notes", bundleID: "com.apple.Notes", title: "Draft"
    )
    let windowPolicy = CapturePolicy(mode: .screenshot, target: windowTarget)
    if case .rejected(.unapprovedTarget("Notes")) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: windowPolicy, approvedApps: [brave]
    ) {} else { fatalError("Expected unapprovedTarget for fixed window") }
    guard case .granted(let fixedWindowRecord, _, _) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: windowPolicy, approvedApps: [notes]
    ) else { fatalError("Expected fixed window grant") }
    expect(fixedWindowRecord.sessionTargetBinding?.policyTargetScopeKey == windowTarget.scopeKey)
    expect(store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: windowPolicy,
      appName: "Notes",
      bundleID: "com.apple.Notes",
      targetScopeKey: windowTarget.scopeKey,
      source: .still
    ))

    // Display scope requires explicit matching approval.
    let displayTarget = CaptureTargetSelection.display(displayID: 7, label: "Main", width: 100, height: 100)
    let displayPolicy = CapturePolicy(mode: .screenshot, target: displayTarget)
    if case .rejected(.consentRequired) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: displayPolicy, approvedApps: []
    ) {} else { fatalError("Expected display consentRequired") }
    if case .rejected(.consentRequired) = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: displayPolicy,
      approvedApps: [],
      approvedDisplayScopeKeys: ["display:8"]
    ) {} else { fatalError("Expected mismatched display rejection") }
    guard case .granted(let displayRecord, _, _) = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: displayPolicy,
      approvedApps: [],
      approvedDisplayScopeKeys: ["display:7"]
    ) else { fatalError("Expected display grant") }
    expect(displayRecord.approvedDisplayScopeKeys == ["display:7"])
    expect(displayRecord.approvedAppsLabelForTest == "Selected display")
    expect(displayRecord.summary.contains("selected display"))
    expect(store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: displayPolicy,
      appName: "Display",
      bundleID: nil,
      targetScopeKey: "display:7",
      source: .still
    ))
    expect(!store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: displayPolicy,
      appName: "Display",
      bundleID: nil,
      targetScopeKey: "display:8",
      source: .still
    ))
    expect(!store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: CapturePolicy(mode: .screenshot),
      appName: "Display",
      bundleID: nil,
      targetScopeKey: "display:7",
      source: .still
    ))

    // Live session consent is bound to Live mode and never upgrades from a still grant.
    guard case .granted(let liveRecord, _, _) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: live, approvedApps: [brave]
    ) else { fatalError("Expected live grant") }
    expect(liveRecord.authorizedMode == .live)
    expect(store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: live,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      targetScopeKey: "window:101:com.brave.browser",
      source: .liveSample
    ))
    expect(!store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: live,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      targetScopeKey: "window:101:com.brave.browser",
      source: .still
    ))
  }

  func uploadGateEnforcesScopedSessionTargetsExclusionsAndSensitivity() {
    let store = VisualConsentStore()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let sessionID = UUID()
    let taskID = UUID()
    let allowed: Set<String> = ["Brave Browser", "Notes", "Slack"]

    _ = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      approvedApps: [brave]
    )

    let braveFrame = sampleFrame(taskID: taskID)
    if case .success(let authorized) = VisualUploadGate.authorize(
      frame: braveFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {
      expect(authorized.targetAppName == "Brave Browser")
      expect(authorized.description.contains("<image-redacted>"))
    } else { fatalError("Expected approved Brave session upload") }

    let notesFrame = sampleFrame(
      appName: "Notes", bundleID: "com.apple.Notes", windowID: 202,
      scopeKey: "window:202:com.apple.notes", taskID: taskID
    )
    if case .failure(.unapprovedTarget("Notes")) = VisualUploadGate.authorize(
      frame: notesFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected unapproved Notes frame") }

    // Explicitly adding an app to the session permits it without another prompt.
    guard case .granted = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: [notes]
    ) else { fatalError("Expected session expansion") }
    if case .success = VisualUploadGate.authorize(
      frame: notesFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected approved Notes session upload") }

    // Unapproved, excluded, and sensitive frames stay blocked.
    let slackFrame = sampleFrame(
      appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", windowID: 303,
      scopeKey: "window:303:com.tinyspeck.slackmacgap", taskID: taskID
    )
    if case .failure(.unapprovedTarget("Slack")) = VisualUploadGate.authorize(
      frame: slackFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected unapproved Slack frame") }

    let excludedFrame = sampleFrame(
      appName: "1Password", bundleID: "com.1password.1password", windowID: 404,
      scopeKey: "window:404:com.1password.1password", taskID: taskID
    )
    if case .failure(.excludedTarget("1Password")) = VisualUploadGate.authorize(
      frame: excludedFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed.union(["1Password"]),
      activeSessionID: sessionID
    ) {} else { fatalError("Expected excluded frame with session grant") }

    let sensitiveFrame = sampleFrame(isSensitive: true, taskID: taskID)
    if case .failure(.sensitiveContext) = VisualUploadGate.authorize(
      frame: sensitiveFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected sensitive frame blocked even with session grant") }

    // Video is still forbidden under a session grant.
    let videoFrame = sampleFrame(mimeType: "video/mp4", taskID: taskID)
    if case .failure(.videoUploadForbidden) = VisualUploadGate.authorize(
      frame: videoFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected video upload forbidden with session grant") }

    // Live samples cannot ride a Screenshot-mode session grant (and vice versa).
    let liveSampleFrame = sampleFrame(source: .liveSample, taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: liveSampleFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected Live sample rejected by Screenshot session") }
    expect(store.current() != nil)

    // Wrong active session expires the grant permanently.
    let wrongSession = UUID()
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: braveFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: wrongSession
    ) {} else { fatalError("Expected wrong session rejection") }
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .sessionEnded)

    // Fixed target validation happens before session binding and rejects mismatched scope keys.
    let windowTarget = CaptureTargetSelection.window(
      windowID: 555, appName: "Notes", bundleID: "com.apple.Notes", title: "Draft"
    )
    let fixedPolicy = CapturePolicy(mode: .screenshot, target: windowTarget)
    _ = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: fixedPolicy,
      approvedApps: [notes]
    )
    let wrongScopeFrame = sampleFrame(
      appName: "Notes", bundleID: "com.apple.Notes", windowID: 101,
      scopeKey: "window:101:com.apple.notes", taskID: taskID
    )
    if case .failure(.unapprovedTarget("Notes")) = VisualUploadGate.authorize(
      frame: wrongScopeFrame,
      policy: fixedPolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: ["Notes"],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected fixed target scope rejection") }
    expect(store.current() != nil)
    let fixedFrame = sampleFrame(
      appName: "Notes", bundleID: "com.apple.Notes", windowID: 555,
      scopeKey: "window:555:com.apple.Notes", taskID: taskID
    )
    if case .success = VisualUploadGate.authorize(
      frame: fixedFrame,
      policy: fixedPolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: ["Notes"],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected fixed target session success") }

    // Display validation also rejects mismatch before authorization.
    let displayPolicy = CapturePolicy(
      mode: .screenshot,
      target: .display(displayID: 7, label: "Main", width: 100, height: 100)
    )
    _ = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: displayPolicy,
      approvedApps: [],
      approvedDisplayScopeKeys: ["display:7"]
    )
    let displayFrame = sampleFrame(
      appName: "Display", bundleID: nil, windowID: nil, displayID: 7,
      scopeKey: "display:7", taskID: taskID
    )
    if case .success = VisualUploadGate.authorize(
      frame: displayFrame,
      policy: displayPolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: [],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected approved display session success") }
    let wrongDisplayFrame = sampleFrame(
      appName: "Display", bundleID: nil, windowID: nil, displayID: 8,
      scopeKey: "display:7", taskID: taskID
    )
    if case .failure(.unapprovedTarget("Display")) = VisualUploadGate.authorize(
      frame: wrongDisplayFrame,
      policy: displayPolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: [],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected mismatched display ID rejection") }
    if case .failure(.unapprovedTarget("Display")) = VisualUploadGate.authorize(
      frame: displayFrame,
      policy: policy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: [],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected front-window policy to reject display frame") }

    // Live grant is bound to liveSample only.
    let livePolicy = CapturePolicy(mode: .live)
    _ = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: livePolicy, approvedApps: [brave]
    )
    if case .success = VisualUploadGate.authorize(
      frame: liveSampleFrame,
      policy: livePolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected live session sample success") }
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: sampleFrame(source: .still, taskID: taskID),
      policy: livePolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: taskID,
      allowedTargetApps: allowed,
      activeSessionID: sessionID
    ) {} else { fatalError("Expected still frame rejected by Live session") }
    expect(store.current() != nil)

    // Adaptive session permits both still and live sampled frames.
    let adaptivePolicy = CapturePolicy(mode: .adaptive)
    _ = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: adaptivePolicy, approvedApps: [brave]
    )
    for source in [CaptureFrameSource.still, .liveSample] {
      if case .success = VisualUploadGate.authorize(
        frame: sampleFrame(source: source, taskID: taskID),
        policy: adaptivePolicy,
        selection: selection,
        consentStore: store,
        activeTaskID: taskID,
        allowedTargetApps: allowed,
        activeSessionID: sessionID
      ) {} else { fatalError("Expected adaptive session success for \(source.rawValue)") }
    }
  }

  func sessionConsentExpiresOnSelectionModeTargetAndExclusionChanges() {
    let sessionID = UUID()
    let store = VisualConsentStore()
    let selection = visionSelection()
    let basePolicy = CapturePolicy(mode: .screenshot)
    let otherModel = visionSelection(modelID: "vision-other")
    let otherAccount = visionSelection(accountID: "acct-other")
    let otherProvider = visionSelection(provider: .chatGPT, modelID: "vision-gpt")

    func grant(_ policy: CapturePolicy = basePolicy, apps: [VisualApprovedApp]? = nil) {
      _ = store.grantForSession(
        sessionID: sessionID,
        selection: selection,
        policy: policy,
        approvedApps: apps ?? [brave, notes]
      )
    }

    // Same selection does not expire.
    grant()
    expect(!store.expireIfSelectionChanged(to: selection))
    expect(store.current() != nil)

    // Model change expires permanently with truthful reason.
    expect(store.expireIfSelectionChanged(to: otherModel))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .modelChanged)

    // Account change.
    grant()
    expect(store.expireIfSelectionChanged(to: otherAccount))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .accountChanged)

    // Provider change.
    grant()
    expect(store.expireIfSelectionChanged(to: otherProvider))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .providerChanged)

    // Cleared selection.
    grant()
    expect(store.expireIfSelectionChanged(to: nil))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .selectionCleared)

    // Explicit provider opt-in also expires by default, but can be preserved with opt-out.
    store.grantForProvider(selection: selection)
    expect(!store.expireIfSelectionChanged(to: otherModel, includeProvider: false))
    expect(store.current() != nil)
    expect(store.expireIfSelectionChanged(to: otherModel))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .modelChanged)
    store.grantForProvider(selection: selection)
    expect(store.expireIfSelectionChanged(to: nil))
    expect(store.lastExpirationReason() == .selectionCleared)

    // Policy mode change expires session/task/once and preserves explicit provider opt-in.
    grant()
    expect(store.expireIfPolicyChanged(to: CapturePolicy(mode: .live)))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .modeChanged)

    let otherTargetPolicy = CapturePolicy(
      mode: .screenshot,
      target: .application(bundleID: "com.apple.Notes", appName: "Notes")
    )
    grant()
    expect(store.expireIfPolicyChanged(to: otherTargetPolicy))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .targetChanged)

    // Adding exclusions prunes approved apps; removing all expires the grant.
    var excludedPolicy = basePolicy
    excludedPolicy.exclusions.toggleExcludedBundleID("com.brave.Browser")
    grant()
    expect(store.expireIfPolicyChanged(to: excludedPolicy))
    expect(store.current()?.approvedApps == [notes])
    expect(store.lastExpirationReason() == nil)
    excludedPolicy.exclusions.toggleExcludedBundleID("com.apple.Notes")
    expect(store.expireIfPolicyChanged(to: excludedPolicy))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .lastApprovedAppRemoved)

    // Accessibility always expires all consent including explicit provider opt-in.
    store.grantForProvider(selection: selection)
    expect(store.expireIfPolicyChanged(to: .accessibilityDefault))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .accessibilityMode)

    // Dedicated mode/target change helpers preserve explicit provider opt-in.
    grant()
    expect(store.expireForModeChange())
    expect(store.lastExpirationReason() == .modeChanged)
    store.grantForProvider(selection: selection)
    expect(!store.expireForModeChange())
    expect(store.current() != nil)
    expect(!store.expireForTargetChange())
    expect(store.current() != nil)
    store.grantForTask(taskID: UUID(), selection: selection, targetScopeKey: "window:101:com.brave.browser")
    expect(store.expireForTargetChange())
    expect(store.lastExpirationReason() == .targetChanged)
    store.grantOnce(frame: sampleFrame(taskID: UUID()), selection: selection, taskID: nil)
    expect(store.expireForModeChange())
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .modeChanged)
  }

  func sessionRevocationAndTaskProviderPreservationAreExact() {
    let sessionID = UUID()
    let otherSession = UUID()
    let taskID = UUID()
    let otherTask = UUID()
    let store = VisualConsentStore()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let frame = sampleFrame(taskID: taskID)

    func grant() {
      _ = store.grantForSession(
        sessionID: sessionID, selection: selection, policy: policy, approvedApps: [brave, notes]
      )
    }

    // Session ID mismatch does not revoke; matching ID does.
    grant()
    expect(!store.revokeSession(otherSession))
    expect(store.current() != nil)
    expect(store.revokeSession(sessionID))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .sessionEnded)

    // Non-nil session revoke never clears once/task consent (pattern precedence regression).
    store.grantOnce(frame: frame, selection: selection, taskID: taskID)
    expect(!store.revokeSession(otherSession))
    expect(store.matchesOnce(frame: frame, selection: selection, taskID: taskID))
    expect(store.matchesOnce(frame: frame, selection: selection, taskID: taskID))

    // Nil revoke clears session/once/task but preserves provider opt-in.
    store.grantForProvider(selection: selection)
    store.grantOnce(frame: frame, selection: selection, taskID: taskID)
    expect(store.revokeSession(nil, reason: .revokedByUser))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .revokedByUser)
    store.grantForProvider(selection: selection)
    expect(!store.revokeSession(nil))
    expect(store.current() != nil) // provider opt-in preserved
    store.grantOnce(frame: frame, selection: selection, taskID: taskID)
    expect(store.revokeSession(nil))
    expect(store.current() == nil)
    store.revokeAll(reason: .revokedByUser)
    expect(store.current() == nil)

    // Task boundary revokes only matching task/once and preserves session/provider semantics.
    grant()
    store.revokeTask(taskID)
    expect(store.current() != nil)
    expect(store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      targetScopeKey: frame.targetScopeKey,
      source: .still
    ))
    store.grantForTask(taskID: taskID, selection: selection, targetScopeKey: frame.targetScopeKey)
    store.revokeTask(otherTask)
    expect(store.matchesTaskOrProvider(selection: selection, taskID: taskID, targetScopeKey: frame.targetScopeKey))
    store.revokeTaskScopedConsent()
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .taskEnded)
    store.grantForProvider(selection: selection)
    store.revokeTaskScopedConsent()
    expect(store.current() != nil)
    store.revokeNonProviderConsent()
    expect(store.current() != nil)
    store.revokeAccount(selection.account)
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .accountDisconnected)

    // Removing one app keeps the session; removing the last expires with observer notification.
    let observer = ObserverLog()
    let token = store.addObserver { record, reason in observer.append(record, reason) }
    grant()
    expect(store.revokeAppFromSession(appName: "Brave Browser", bundleID: "com.brave.Browser", sessionID: sessionID))
    expect(store.current()?.approvedApps == [notes])
    expect(store.revokeAppFromSession(appName: "Brave Browser", bundleID: "com.brave.Browser", sessionID: sessionID) == false)
    expect(store.revokeAppFromSession(appName: "Notes", bundleID: "com.apple.Notes", sessionID: sessionID))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .lastApprovedAppRemoved)
    expect(observer.last?.reason == .lastApprovedAppRemoved)
    store.removeObserver(token)

    // Removing by unpinned app name removes all bundle variants; wrong session does nothing.
    grant()
    expect(!store.revokeAppFromSession(appName: "Notes", bundleID: "com.apple.Notes", sessionID: otherSession))
    expect(store.revokeAppFromSession(appName: "Brave Browser", bundleID: nil, sessionID: sessionID))
    expect(store.current()?.approvedApps == [notes])

    // Account disconnect only revokes consent bound to that account.
    store.grantForProvider(selection: visionSelection(provider: .chatGPT, accountID: "acct-2"))
    store.revokeAccount(selection.account)
    expect(store.current() != nil)
    store.revokeAccount(visionSelection(provider: .chatGPT, accountID: "acct-2").account)
    expect(store.current() == nil)
  }

  func approveAppsInSessionNeverWidensFixedTargetsOrWeakensBundlePins() {
    let sessionID = UUID()
    let store = VisualConsentStore()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let frame = sampleFrame(taskID: UUID())

    _ = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: policy, approvedApps: [brave]
    )

    // Excluded app is rejected; remaining app expands only in front-window mode.
    if case .rejected(.excludedTarget) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: [onePassword]
    ) {} else { fatalError("Expected excluded expansion rejection") }
    if case .rejected(.consentRequired) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: []
    ) {} else { fatalError("Expected empty expansion rejection") }

    // Unpinned candidate cannot weaken pinned Brave bundle; pinned replacement upgrades old unpinned.
    guard case .granted(let pinnedRecord, _, _) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: [VisualApprovedApp(appName: "Brave Browser")]
    ) else { fatalError("Expected redundant pinned avoidance") }
    expect(pinnedRecord.approvedApps == [brave])

    guard case .granted(let expanded, let accepted, _) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: [notes]
    ) else { fatalError("Expected Notes expansion") }
    expect(accepted == [notes])
    expect(expanded.approvedApps.contains(notes) && expanded.approvedApps.contains(brave))

    // Unpinned entry can be added when absent, then strengthened by adding pinned bundle.
    guard case .granted = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: [VisualApprovedApp(appName: "Slack")]
    ) else { fatalError("Expected unpinned Slack expansion") }
    guard case .granted(let strengthened, _, _) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      additionalApps: [slack]
    ) else { fatalError("Expected pinned Slack strengthening") }
    let slackEntries = strengthened.approvedApps.filter { $0.normalizedAppName == "slack" }
    expect(slackEntries.count == 1)
    expect(slackEntries.first?.bundleID == "com.tinyspeck.slackmacgap")

    // Wrong session, selection, mode, or target never expands or creates consent.
    let otherSession = UUID()
    if case .rejected(.consentRequired) = store.approveAppsInSession(
      sessionID: otherSession, selection: selection, policy: policy, additionalApps: [notes]
    ) {} else { fatalError("Expected session mismatch rejection") }
    if case .rejected(.consentRequired) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: visionSelection(modelID: "other"),
      policy: policy,
      additionalApps: [notes]
    ) {} else { fatalError("Expected selection mismatch rejection") }
    if case .rejected(.consentRequired) = store.approveAppsInSession(
      sessionID: sessionID, selection: selection, policy: CapturePolicy(mode: .live), additionalApps: [notes]
    ) {} else { fatalError("Expected mode mismatch rejection") }
    if case .rejected(.consentRequired) = store.approveAppsInSession(
      sessionID: sessionID,
      selection: selection,
      policy: CapturePolicy(mode: .screenshot, target: .application(bundleID: "com.apple.Notes", appName: "Notes")),
      additionalApps: [notes]
    ) {} else { fatalError("Expected target mismatch rejection") }

    // Fixed-target session cannot be expanded at all.
    let fixedPolicy = CapturePolicy(
      mode: .screenshot,
      target: .application(bundleID: "com.apple.Notes", appName: "Notes")
    )
    _ = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: fixedPolicy, approvedApps: [notes]
    )
    if case .rejected(.consentRequired) = store.approveAppsInSession(
      sessionID: sessionID, selection: selection, policy: fixedPolicy, additionalApps: [brave]
    ) {} else { fatalError("Expected fixed-target expansion rejection") }
    expect(store.current()?.approvedApps == [notes])

    // Gate allows fixed target once and rejects after its pinned app is revoked.
    let fixedFrame = sampleFrame(
      appName: "Notes", bundleID: "com.apple.Notes", windowID: 101,
      scopeKey: "app:com.apple.notes", taskID: frame.taskID
    )
    if case .success = VisualUploadGate.authorize(
      frame: fixedFrame,
      policy: fixedPolicy,
      selection: selection,
      consentStore: store,
      activeTaskID: frame.taskID,
      allowedTargetApps: ["Notes"],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected fixed app session upload") }
    expect(store.revokeAppFromSession(appName: "Notes", bundleID: "com.apple.Notes", sessionID: sessionID))
    expect(store.current() == nil)
  }

  func uploadGatePreservesOneShotTaskAndProviderSemantics() {
    let store = VisualConsentStore()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let taskID = UUID()
    let frame = sampleFrame(taskID: taskID)
    let allowed: Set<String> = ["Brave Browser"]

    // One-shot binds exact frame, task, model, target, and digest; non-consuming rejections keep it.
    store.grantOnce(frame: frame, selection: selection, taskID: taskID)
    let otherModel = visionSelection(modelID: "vision-other")
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: otherModel, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected once model rejection") }
    expect(store.current() != nil)
    let mutated = sampleFrame(id: frame.id, bytePattern: 0xCD, taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: mutated, policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected mutated once rejection") }
    expect(store.current() != nil)
    let otherScope = sampleFrame(windowID: 202, scopeKey: "window:202:com.brave.browser", taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: otherScope, policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected target-scope once rejection") }
    if case .success = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected exact once success") }
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .onceConsumed)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected once consumed rejection") }

    // Task consent authorizes repeated frames for that task/target/destination only.
    store.grantForTask(taskID: taskID, selection: selection, targetScopeKey: frame.targetScopeKey)
    let secondFrame = sampleFrame(bytePattern: 0x11, taskID: taskID)
    for candidate in [frame, secondFrame] {
      if case .success = VisualUploadGate.authorize(
        frame: candidate, policy: policy, selection: selection, consentStore: store,
        activeTaskID: taskID, allowedTargetApps: allowed
      ) {} else { fatalError("Expected task consent success") }
    }
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: otherScope, policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected task target mismatch rejection") }
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: otherModel, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected task model rejection") }
    let otherTask = UUID()
    let otherTaskFrame = sampleFrame(taskID: otherTask)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: otherTaskFrame, policy: policy, selection: selection, consentStore: store,
      activeTaskID: otherTask, allowedTargetApps: allowed
    ) {} else { fatalError("Expected task ID mismatch rejection") }

    // Provider opt-in authorizes across tasks but never bypasses sensitive/exclusion/target checks.
    store.grantForProvider(selection: selection)
    if case .success = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected provider opt-in success") }
    if case .failure(.sensitiveContext) = VisualUploadGate.authorize(
      frame: sampleFrame(isSensitive: true, taskID: taskID), policy: policy, selection: selection,
      consentStore: store, activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected provider sensitive rejection") }
    if case .failure(.excludedTarget) = VisualUploadGate.authorize(
      frame: sampleFrame(appName: "Terminal", bundleID: "com.apple.Terminal", taskID: taskID),
      policy: policy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: ["Terminal"]
    ) {} else { fatalError("Expected provider exclusion rejection") }
    let pinnedPolicy = CapturePolicy(
      mode: .screenshot,
      target: .application(bundleID: "com.apple.Notes", appName: "Notes")
    )
    if case .failure(.unapprovedTarget("Notes")) = VisualUploadGate.authorize(
      frame: sampleFrame(appName: "Notes", bundleID: "com.apple.Notes", taskID: taskID),
      policy: pinnedPolicy, selection: selection, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: ["Notes"]
    ) {} else { fatalError("Expected provider target validation") }
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: otherModel, consentStore: store,
      activeTaskID: taskID, allowedTargetApps: allowed
    ) {} else { fatalError("Expected provider model rejection") }
  }

  func promptTrackerDeduplicatesScopeAndHonorsDeclinesAndLive() {
    let store = VisualConsentStore()
    let tracker = VisualConsentPromptTracker()
    let selection = visionSelection()
    let screenshot = CapturePolicy(mode: .screenshot)
    let sessionID = UUID()
    let taskID = UUID()

    func evaluate(
      _ tracker: VisualConsentPromptTracker,
      _ store: VisualConsentStore,
      model: ModelSelection? = nil,
      policy: CapturePolicy = screenshot,
      session: UUID? = nil,
      task: UUID? = nil,
      appName: String = "Brave Browser",
      bundleID: String? = "com.brave.Browser",
      scopeKey: String = "window:101:com.brave.browser",
      source: CaptureFrameSource = .still,
      isSensitive: Bool = false,
      targetApproved: Bool = true,
      allowedApps: Set<String> = ["Brave Browser", "Notes"],
      candidates: [VisualApprovedApp] = [],
      explicit: Bool = false
    ) -> VisualConsentPreparationDecision {
      tracker.evaluate(
        selection: model ?? selection,
        policy: policy,
        consentStore: store,
        sessionID: session,
        taskID: task,
        appName: appName,
        bundleID: bundleID,
        windowID: 101,
        frameScopeKey: scopeKey,
        source: source,
        isSensitiveContext: isSensitive,
        targetApproved: targetApproved,
        allowedTargetApps: allowedApps,
        candidateSessionApps: candidates,
        pendingFrame: nil,
        isExplicitUserAction: explicit
      )
    }

    // First request prompts once, identical scope dedupes, including window title/ID updates.
    guard case .promptRequired(let firstID, let prompt, let suggested, let liveFlag) = tracker.evaluate(
      selection: selection,
      policy: screenshot,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 101,
      frameScopeKey: "window:101:com.brave.browser",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: ["Brave Browser"],
      candidateSessionApps: [notes, onePassword]
    ) else { fatalError("Expected first prompt") }
    expect(!liveFlag)
    expect(prompt.contains("this frame, task, or session"))
    expect(prompt.contains("Replay video always stays local"))
    expect(suggested.contains(brave) && suggested.contains(notes))
    expect(!suggested.contains(onePassword))
    expect(tracker.pendingRequestID == firstID)
    if case .alreadyPending(let pendingID) = tracker.evaluate(
      selection: selection,
      policy: screenshot,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 202,
      frameScopeKey: "window:202:com.brave.browser",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: ["Brave Browser", "Notes"],
      candidateSessionApps: []
    ) {
      expect(pendingID == firstID)
    } else { fatalError("Expected pending dedupe across window updates") }
    expect(!tracker.resolve(requestID: UUID(), approved: true))
    expect(tracker.pendingRequestID == firstID)
    expect(tracker.resolve(requestID: firstID, approved: true))
    expect(tracker.pendingRequestID == nil)

    // Active session covers all explicitly approved apps with no repeat prompt.
    guard case .granted = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: screenshot, approvedApps: [brave, notes]
    ) else { fatalError("Expected session grant") }
    for (app, bundle, scope) in [
      ("Brave Browser", "com.brave.Browser", "window:101:com.brave.browser"),
      ("Notes", "com.apple.Notes", "window:202:com.apple.notes"),
    ] {
      guard case .alreadyAuthorized = tracker.evaluate(
        selection: selection,
        policy: screenshot,
        consentStore: store,
        sessionID: sessionID,
        taskID: UUID(),
        appName: app,
        bundleID: bundle,
        windowID: 101,
        frameScopeKey: scope,
        source: .still,
        isSensitiveContext: false,
        targetApproved: true,
        allowedTargetApps: ["Brave Browser", "Notes"],
        candidateSessionApps: []
      ) else { fatalError("Expected session authorization for \(app)") }
    }

    // Decline suppresses automatic repeat prompts for that scope until explicit action.
    let declineStore = VisualConsentStore()
    let declineTracker = VisualConsentPromptTracker()
    guard case .promptRequired(let declineID, _, _, _) = evaluate(
      declineTracker, declineStore, session: sessionID, task: taskID
    ) else { fatalError("Expected decline prompt") }
    expect(declineTracker.resolve(requestID: declineID, approved: false))
    guard case .declined(let declineReason) = evaluate(
      declineTracker, declineStore, session: sessionID, task: taskID
    ) else { fatalError("Expected declined suppression") }
    expect(declineReason.contains("declined"))
    expect(declineTracker.pendingRequestID == nil)
    guard case .promptRequired(let explicitID, _, _, _) = evaluate(
      declineTracker, declineStore, session: sessionID, task: taskID, explicit: true
    ) else { fatalError("Expected explicit re-prompt") }
    expect(explicitID != declineID)

    // Reset scoped to a task preserves unrelated task/session state; resetAll cancels pending.
    let taskTracker = VisualConsentPromptTracker()
    guard case .promptRequired = evaluate(
      taskTracker, VisualConsentStore(), session: nil, task: taskID, scopeKey: "window:101:com.brave.browser"
    ) else { fatalError("Expected task prompt") }
    let taskPending = taskTracker.pendingRequestID
    taskTracker.resetForTaskEnd(UUID())
    expect(taskTracker.pendingRequestID == taskPending)
    taskTracker.resetForTaskEnd(taskID)
    expect(taskTracker.pendingRequestID == nil)
    expect(taskTracker.resolve(requestID: taskPending ?? UUID(), approved: true) == false)

    // Live mode never auto-uploads; first prompt is explicit and declines suppress re-prompts.
    let liveStore = VisualConsentStore()
    let liveTracker = VisualConsentPromptTracker()
    let livePolicy = CapturePolicy(mode: .live)
    guard case .promptRequired(let liveID, let livePrompt, _, let liveFlag) = liveTracker.evaluate(
      selection: selection,
      policy: livePolicy,
      consentStore: liveStore,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 101,
      frameScopeKey: "window:101:com.brave.browser",
      source: .liveSample,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: ["Brave Browser"],
      candidateSessionApps: [],
      pendingFrame: nil,
      isExplicitUserAction: false
    ) else { fatalError("Expected Live consent prompt") }
    expect(liveFlag)
    expect(livePrompt.contains("NOT uploaded automatically"))
    expect(livePrompt.contains("keep Live local only"))
    expect(liveStore.current() == nil)
    expect(liveTracker.resolve(requestID: liveID, approved: false))
    if case .declined(let liveDeclined) = liveTracker.evaluate(
      selection: selection,
      policy: livePolicy,
      consentStore: liveStore,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 101,
      frameScopeKey: "window:101:com.brave.browser",
      source: .liveSample,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: ["Brave Browser"],
      candidateSessionApps: [],
      pendingFrame: nil,
      isExplicitUserAction: false
    ) {
      expect(liveDeclined.contains("Live mode never uploads automatically"))
    } else { fatalError("Expected Live automatic re-prompt suppression") }
    guard case .promptRequired = liveTracker.evaluate(
      selection: selection,
      policy: livePolicy,
      consentStore: liveStore,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 101,
      frameScopeKey: "window:101:com.brave.browser",
      source: .liveSample,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: ["Brave Browser"],
      candidateSessionApps: [],
      pendingFrame: nil,
      isExplicitUserAction: true
    ) else { fatalError("Expected explicit Live prompt") }

    // Sensitive/excluded/unapproved/invalid selections and targets fail closed without prompting.
    let blockedStore = VisualConsentStore()
    let blockedTracker = VisualConsentPromptTracker()
    if case .blocked(.sensitiveContext) = blockedTracker.evaluate(
      selection: selection, policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Brave Browser",
      bundleID: "com.brave.Browser", windowID: 101,
      frameScopeKey: "window:101:com.brave.browser", source: .still,
      isSensitiveContext: true, targetApproved: true, allowedTargetApps: ["Brave Browser"]
    ) {} else { fatalError("Expected sensitive block") }
    if case .blocked(.excludedTarget("1Password")) = blockedTracker.evaluate(
      selection: selection, policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "1Password",
      bundleID: "com.1password.1password", windowID: 404,
      frameScopeKey: "window:404:com.1password.1password", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["1Password"]
    ) {} else { fatalError("Expected excluded block") }
    if case .blocked(.unapprovedTarget("Brave Browser")) = blockedTracker.evaluate(
      selection: selection, policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Brave Browser",
      bundleID: "com.brave.Browser", windowID: 101,
      frameScopeKey: "window:101:com.brave.browser", source: .still,
      isSensitiveContext: false, targetApproved: false, allowedTargetApps: ["Brave Browser"]
    ) {} else { fatalError("Expected unapproved target block") }
    if case .blocked(.unapprovedTarget("Notes")) = blockedTracker.evaluate(
      selection: selection, policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Notes",
      bundleID: "com.apple.Notes", windowID: 202,
      frameScopeKey: "window:202:com.apple.notes", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["Brave Browser"]
    ) {} else { fatalError("Expected allowed-apps block") }
    if case .blocked(.consentRequired) = blockedTracker.evaluate(
      selection: nil, policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Brave Browser",
      bundleID: "com.brave.Browser", windowID: 101,
      frameScopeKey: "window:101:com.brave.browser", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["Brave Browser"]
    ) {} else { fatalError("Expected nil selection block") }
    if case .blocked(.visionModelUnavailable("text-only")) = blockedTracker.evaluate(
      selection: visionSelection(modelID: "text-only", supportsImageInput: false),
      policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Brave Browser",
      bundleID: "com.brave.Browser", windowID: 101,
      frameScopeKey: "window:101:com.brave.browser", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["Brave Browser"]
    ) {} else { fatalError("Expected non-vision block") }
    if case .blocked(.accessibilityMode) = blockedTracker.evaluate(
      selection: selection, policy: .accessibilityDefault, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Brave Browser",
      bundleID: "com.brave.Browser", windowID: 101,
      frameScopeKey: "window:101:com.brave.browser", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["Brave Browser"]
    ) {} else { fatalError("Expected accessibility block") }
    // Display frames require displayed target approval and matching display policy.
    let displayPolicy = CapturePolicy(
      mode: .screenshot,
      target: .display(displayID: 7, label: "Main", width: 100, height: 100)
    )
    if case .blocked(.unapprovedTarget("Display")) = blockedTracker.evaluate(
      selection: selection, policy: displayPolicy, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Display",
      bundleID: nil, windowID: nil, frameScopeKey: "display:7", source: .still,
      isSensitiveContext: false, targetApproved: false, allowedTargetApps: []
    ) {} else { fatalError("Expected display target approval block") }
    if case .blocked(.unapprovedTarget("Display")) = blockedTracker.evaluate(
      selection: selection, policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Display",
      bundleID: nil, windowID: nil, frameScopeKey: "display:7", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: []
    ) {} else { fatalError("Expected display under window policy block") }
    if case .blocked(.unapprovedTarget("Notes")) = blockedTracker.evaluate(
      selection: selection, policy: CapturePolicy(
        mode: .screenshot,
        target: .window(windowID: 555, appName: "Notes", bundleID: "com.apple.Notes", title: "Draft")
      ), consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Notes",
      bundleID: "com.apple.Notes", windowID: 202,
      frameScopeKey: "window:202:com.apple.notes", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["Notes"]
    ) {} else { fatalError("Expected fixed target mismatch block") }
    expect(blockedTracker.pendingRequestID == nil)
    expect(blockedStore.current() == nil)

    // Selection change during evaluation expires existing session consent before prompting.
    _ = blockedStore.grantForSession(
      sessionID: sessionID, selection: selection, policy: screenshot, approvedApps: [brave]
    )
    guard case .promptRequired = blockedTracker.evaluate(
      selection: visionSelection(modelID: "vision-other"),
      policy: screenshot, consentStore: blockedStore,
      sessionID: sessionID, taskID: taskID, appName: "Brave Browser",
      bundleID: "com.brave.Browser", windowID: 101,
      frameScopeKey: "window:101:com.brave.browser", source: .still,
      isSensitiveContext: false, targetApproved: true, allowedTargetApps: ["Brave Browser"]
    ) else { fatalError("Expected prompt after model change") }
    expect(blockedStore.current() == nil)
    expect(blockedStore.lastExpirationReason() == .modelChanged)
  }

  func promptDeduplicationAndSwitchingApprovedVsUnapprovedApps() {
    let store = VisualConsentStore()
    let tracker = VisualConsentPromptTracker()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let sessionID = UUID()
    let taskID = UUID()
    let allowed: Set<String> = ["Brave Browser", "Notes", "Slack"]

    // One prompt per scope; title/window updates of the same approved app dedupe while pending.
    guard case .promptRequired(let requestID, _, let suggested, _) = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 101,
      frameScopeKey: "window:101:com.brave.browser",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed,
      candidateSessionApps: [notes]
    ) else { fatalError("Expected initial session prompt") }
    expect(suggested.contains(brave) && suggested.contains(notes))
    if case .alreadyPending(let pendingID) = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 999,
      frameScopeKey: "window:999:com.brave.browser",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed
    ) {
      expect(pendingID == requestID)
    } else { fatalError("Expected pending window-title update dedupe") }
    if case .alreadyPending(let pendingID) = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Notes",
      bundleID: "com.apple.Notes",
      windowID: 202,
      frameScopeKey: "window:202:com.apple.notes",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed
    ) {
      expect(pendingID == requestID)
    } else { fatalError("Expected only one pending prompt at a time") }
    expect(tracker.resolve(requestID: requestID, approved: false))
    if case .declined = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 111,
      frameScopeKey: "window:111:com.brave.browser",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed
    ) {} else { fatalError("Expected automatic re-prompt suppression after decline") }
    guard case .promptRequired(let explicitID, _, _, _) = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: taskID,
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      windowID: 101,
      frameScopeKey: "window:101:com.brave.browser",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed,
      isExplicitUserAction: true
    ) else { fatalError("Expected explicit retry prompt") }
    expect(tracker.resolve(requestID: explicitID, approved: true))

    // Explicitly approving Brave + Notes allows switching between them with no further prompt.
    guard case .granted = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      approvedApps: [brave, notes]
    ) else { fatalError("Expected scoped session grant") }
    for (appName, bundleID, scopeKey) in [
      ("Brave Browser", "com.brave.Browser", "window:101:com.brave.browser"),
      ("Notes", "com.apple.Notes", "window:202:com.apple.notes"),
    ] {
      if case .alreadyAuthorized = tracker.evaluate(
        selection: selection,
        policy: policy,
        consentStore: store,
        sessionID: sessionID,
        taskID: UUID(),
        appName: appName,
        bundleID: bundleID,
        windowID: 303,
        frameScopeKey: scopeKey,
        source: .still,
        isSensitiveContext: false,
        targetApproved: true,
        allowedTargetApps: allowed
      ) {} else { fatalError("Expected approved app \(appName) to stay authorized") }
    }

    // Switching to an unapproved (but task-allowed) app never auto-authorizes and can be declined
    // without weakening the existing approved-app session grant.
    guard case .promptRequired(let slackRequestID, _, _, _) = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: UUID(),
      appName: "Slack",
      bundleID: "com.tinyspeck.slackmacgap",
      windowID: 404,
      frameScopeKey: "window:404:com.tinyspeck.slackmacgap",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed
    ) else { fatalError("Expected explicit prompt for unapproved app") }
    expect(tracker.resolve(requestID: slackRequestID, approved: false))
    if case .declined = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: UUID(),
      appName: "Slack",
      bundleID: "com.tinyspeck.slackmacgap",
      windowID: 404,
      frameScopeKey: "window:404:com.tinyspeck.slackmacgap",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed
    ) {} else { fatalError("Expected Slack decline to suppress repeat prompt") }
    guard case .alreadyAuthorized = tracker.evaluate(
      selection: selection,
      policy: policy,
      consentStore: store,
      sessionID: sessionID,
      taskID: UUID(),
      appName: "Notes",
      bundleID: "com.apple.Notes",
      windowID: 202,
      frameScopeKey: "window:202:com.apple.notes",
      source: .still,
      isSensitiveContext: false,
      targetApproved: true,
      allowedTargetApps: allowed
    ) else { fatalError("Expected approved Notes approval preserved after Slack decline") }
  }

  func revokeBetweenPlanningAndUploadFailsClosed() {
    let store = VisualConsentStore()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let sessionID = UUID()
    let taskID = UUID()
    let frame = sampleFrame(taskID: taskID)
    let allowed: Set<String> = ["Brave Browser"]

    func planningAllowed(pending: CapturedFrame? = nil) -> Bool {
      store.matchesForSessionPlanning(
        selection: selection,
        taskID: taskID,
        sessionID: sessionID,
        policy: policy,
        appName: "Brave Browser",
        bundleID: "com.brave.Browser",
        targetScopeKey: frame.targetScopeKey,
        source: .still,
        pendingFrame: pending
      )
    }

    func uploadGateDenied(_ uploadFrame: CapturedFrame = frame) -> Bool {
      if case .failure(.consentRequired) = VisualUploadGate.authorize(
        frame: uploadFrame,
        policy: policy,
        selection: selection,
        consentStore: store,
        activeTaskID: taskID,
        allowedTargetApps: allowed,
        activeSessionID: sessionID
      ) {
        return true
      }
      return false
    }

    // Session consent is revoked between planning and upload.
    guard case .granted = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      approvedApps: [brave]
    ) else { fatalError("Expected session grant") }
    expect(planningAllowed())
    expect(store.revokeSession(sessionID, reason: .revokedByUser))
    expect(!planningAllowed())
    expect(uploadGateDenied())

    // Task consent is revoked between planning and upload.
    store.grantForTask(taskID: taskID, selection: selection, targetScopeKey: frame.targetScopeKey)
    expect(planningAllowed())
    store.revokeTask(taskID)
    expect(!planningAllowed())
    expect(uploadGateDenied())

    // One-shot consent revoked before upload is not consumed and cannot authorize.
    let onceFrame = sampleFrame(bytePattern: 0xCD, taskID: taskID)
    store.grantOnce(frame: onceFrame, selection: selection, taskID: taskID)
    expect(planningAllowed(pending: onceFrame))
    store.revokeAll(reason: .revokedByUser)
    expect(!planningAllowed(pending: onceFrame))
    expect(uploadGateDenied(onceFrame))
    expect(store.current() == nil)

    // Provider opt-in revoked before upload also fails closed.
    store.grantForProvider(selection: selection)
    expect(planningAllowed())
    store.revokeAll(reason: .revokedByUser)
    expect(!planningAllowed())
    expect(uploadGateDenied())

    // Account revocation between planning and upload clears bound consent and denies upload.
    guard case .granted = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      approvedApps: [brave]
    ) else { fatalError("Expected session grant") }
    expect(planningAllowed())
    store.revokeAccount(selection.account)
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .accountDisconnected)
    expect(!planningAllowed())
    expect(uploadGateDenied())
  }

  func switchingApprovedAndUnapprovedAppsStaysScopedAcrossTasks() {
    let store = VisualConsentStore()
    let selection = visionSelection()
    let sessionID = UUID()
    let policy = CapturePolicy(mode: .screenshot)
    let allowed: Set<String> = ["Brave Browser", "Notes", "Slack"]
    guard case .granted = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      approvedApps: [brave, notes]
    ) else { fatalError("Expected session grant") }

    let task1 = UUID()
    let task2 = UUID()
    let task3 = UUID()
    let braveFrame = sampleFrame(
      appName: "Brave Browser", bundleID: "com.brave.Browser", windowID: 101,
      scopeKey: "window:101:com.brave.browser", taskID: task1
    )
    let notesFrame = sampleFrame(
      appName: "Notes", bundleID: "com.apple.Notes", windowID: 202,
      scopeKey: "window:202:com.apple.notes", taskID: task2
    )
    let braveAgain = sampleFrame(
      appName: "Brave Browser", bundleID: "com.brave.Browser", windowID: 101,
      scopeKey: "window:101:com.brave.browser", taskID: task3
    )
    let slackFrame = sampleFrame(
      appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", windowID: 303,
      scopeKey: "window:303:com.tinyspeck.slackmacgap", taskID: task1
    )

    func authorize(_ frame: CapturedFrame, taskID: UUID) -> Result<AuthorizedVisualFrame, VisualUploadDenial> {
      VisualUploadGate.authorize(
        frame: frame,
        policy: policy,
        selection: selection,
        consentStore: store,
        activeTaskID: taskID,
        allowedTargetApps: allowed,
        activeSessionID: sessionID
      )
    }

    // Approved Brave then legitimately switch to approved Notes and back across task IDs.
    if case .success = authorize(braveFrame, taskID: task1) {} else {
      fatalError("Expected approved Brave session frame")
    }
    expect(store.matchesSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      appName: "Notes",
      bundleID: "com.apple.Notes",
      targetScopeKey: notesFrame.targetScopeKey,
      source: .still
    ))
    if case .success = authorize(notesFrame, taskID: task2) {} else {
      fatalError("Expected approved Notes session frame across task boundary")
    }
    if case .success = authorize(braveAgain, taskID: task3) {} else {
      fatalError("Expected approved Brave frame after switching back")
    }

    // Unapproved Slack is blocked by gate even though it is task-allowed, without losing approvals.
    if case .failure(.unapprovedTarget("Slack")) = authorize(slackFrame, taskID: task1) {} else {
      fatalError("Expected unapproved Slack rejection")
    }
    expect(store.current()?.approvedApps == [brave, notes])

    // Removing one approved app preserves the narrower remaining approval.
    expect(store.revokeAppFromSession(
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      sessionID: sessionID
    ))
    expect(store.current()?.approvedApps == [notes])
    if case .success = authorize(notesFrame, taskID: task2) {} else {
      fatalError("Expected Notes approval preserved after removing Brave")
    }
    if case .failure(.unapprovedTarget("Brave Browser")) = authorize(braveAgain, taskID: task3) {} else {
      fatalError("Expected removed Brave app to be rejected")
    }

    // Removing the last approved app expires the session; previously approved Notes is denied.
    expect(store.revokeAppFromSession(
      appName: "Notes",
      bundleID: "com.apple.Notes",
      sessionID: sessionID
    ))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .lastApprovedAppRemoved)
    if case .failure(.consentRequired) = authorize(notesFrame, taskID: task2) {} else {
      fatalError("Expected expired session rejection")
    }
  }

  func sessionLifecycleWiringIsBoundedExplicitAndAppWide() throws {
    // Behavior: session consent survives task boundaries, but end/revoke retires it permanently
    // and a new session never inherits stale task/session authorization.
    let store = VisualConsentStore()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let sessionID = UUID()
    let allowed: Set<String> = ["Brave Browser", "Notes"]
    let task1 = UUID()
    let task2 = UUID()
    let braveFrame = sampleFrame(
      appName: "Brave Browser", bundleID: "com.brave.Browser", taskID: task1
    )
    let notesFrame = sampleFrame(
      appName: "Notes", bundleID: "com.apple.Notes", windowID: 202, taskID: task2
    )
    func authorize(
      _ frame: CapturedFrame,
      taskID: UUID,
      session: UUID? = sessionID
    ) -> Result<AuthorizedVisualFrame, VisualUploadDenial> {
      VisualUploadGate.authorize(
        frame: frame,
        policy: policy,
        selection: selection,
        consentStore: store,
        activeTaskID: taskID,
        allowedTargetApps: allowed,
        activeSessionID: session
      )
    }
    guard case .granted = store.grantForSession(
      sessionID: sessionID,
      selection: selection,
      policy: policy,
      approvedApps: [brave, notes]
    ) else { fatalError("Expected session grant") }
    if case .success = authorize(braveFrame, taskID: task1) {} else {
      fatalError("Expected session consent on first task")
    }
    store.revokeTaskScopedConsent()
    store.revokeTask(task1)
    if case .success = authorize(notesFrame, taskID: task2) {} else {
      fatalError("Expected session consent to survive task boundary")
    }
    store.revokeSession(sessionID, reason: .sessionEnded)
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .sessionEnded)
    if case .failure(.consentRequired) = authorize(notesFrame, taskID: task2) {} else {
      fatalError("Expected ended session to deny upload")
    }
    let nextSession = UUID()
    if case .failure(.consentRequired) = authorize(braveFrame, taskID: task1, session: nextSession) {} else {
      fatalError("Expected new session to require fresh explicit consent")
    }

    guard case .granted = store.grantForSession(
      sessionID: nextSession,
      selection: selection,
      policy: policy,
      approvedApps: [brave]
    ) else { fatalError("Expected new session grant") }
    store.revokeAll(reason: .revokedByUser)
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .revokedByUser)
    if case .failure(.consentRequired) = authorize(braveFrame, taskID: task1, session: nextSession) {} else {
      fatalError("Expected revoke-all to deny upload")
    }

    // Explicit provider opt-in is separate and still expires on selection change.
    store.grantForProvider(selection: selection)
    expect(store.matchesTaskOrProvider(
      selection: selection, taskID: task2, targetScopeKey: notesFrame.targetScopeKey
    ))
    expect(store.expireIfSelectionChanged(to: visionSelection(modelID: "other-model")))
    expect(store.current() == nil)
    expect(store.lastExpirationReason() == .modelChanged)

    // Static integration contract: real interactive session lifecycle in app/core layers.
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    func source(_ relativePath: String) -> String? {
      try? String(contentsOf: root.appendingPathComponent(relativePath), encoding: .utf8)
    }
    guard
      let loop = source("Sources/OpenfallCore/AgentLoop.swift"),
      let coreConsent = source("Sources/OpenfallCore/VisualConsent.swift"),
      let controller = source("Sources/Openfall/AgentController.swift"),
      let appModel = source("Sources/Openfall/AppModel.swift"),
      let quickBar = source("Sources/Openfall/QuickBar.swift"),
      let providers = source("Sources/Openfall/ProviderController.swift"),
      let capture = source("Sources/Openfall/ScreenCaptureController.swift"),
      let captureExtension = source(
        "Sources/Openfall/ScreenCaptureController+SessionConsent.swift"
      )
    else { return }

    for token in [
      "public private(set) var activeSessionID: UUID?",
      "public func beginSession(id: UUID = UUID()) -> UUID",
      "public func endSession(reason: String = \"Session ended.\")",
      "public func endSession(id: UUID, reason: String = \"Session ended.\")",
      "guard activeSessionID == id else { return }",
      "captureHook?.beginVisualSession(id: id)",
      "captureHook?.endVisualSession(id: id)",
      "activeSessionIsExplicit",
      "sessionID: activeSessionID",
    ] {
      expect(loop.contains(token))
    }
    for forbidden in ["VisualConsentStore", "grantForSession", "grantForProvider", "grantOnce("] {
      expect(!loop.contains(forbidden))
    }
    for token in [
      "func beginVisualSession(id: UUID)",
      "func endVisualSession(id: UUID)",
      "public func beginVisualSession(id: UUID) {}",
      "public func endVisualSession(id: UUID) {}",
    ] {
      expect(coreConsent.contains(token))
    }

    // Capture task boundaries must never start/end the visual session (not per task).
    let beginTaskStart = try require(capture.range(of: "func beginTask(")?.lowerBound)
    let beginTaskEnd = try require(
      capture.range(of: "private func resetLiveStreamState()", range: beginTaskStart..<capture.endIndex)?.lowerBound
    )
    let beginTaskBlock = String(capture[beginTaskStart..<beginTaskEnd])
    expect(!beginTaskBlock.contains("beginVisualSession"))
    expect(!beginTaskBlock.contains("endVisualSession"))
    let endTaskStart = try require(capture.range(of: "func endTask(taskID:")?.lowerBound)
    let endTaskEnd = try require(
      capture.range(of: "private func resolveRunningApp(", range: endTaskStart..<capture.endIndex)?.lowerBound
    )
    let endTaskBlock = String(capture[endTaskStart..<endTaskEnd])
    expect(!endTaskBlock.contains("beginVisualSession"))
    expect(!endTaskBlock.contains("endVisualSession"))

    for token in [
      "if activeSessionID == id {",
      "guard activeSessionID == id || consentMatchesSession else { return }",
      "guard let activeID = activeSessionID, sessionID == nil || sessionID == activeID else",
      "func invalidateVisualConsentAfterProviderSelectionChange()",
    ] {
      expect(capture.contains(token))
    }
    expect(captureExtension.contains("func handleProviderSelectionChange(to selection: ModelSelection?) -> Bool"))

    for token in [
      "var activeSessionID: UUID? { loop.activeSessionID }",
      "let sessionID = (fromBar ? loop.activeSessionID : nil) ?? loop.beginSession()",
      "capture.beginVisualSession(id: sessionID)",
      "capture.endVisualSession(id: sessionID)",
      "loop.endSession(id: sessionID, reason: reason)",
      "capture.handleProviderSelectionChange(to: selection)",
      "capture.invalidateVisualConsentAfterProviderSelectionChange()",
      "capture.revokeConsent(for: account)",
      "endActiveVisualSession(reason: \"Windwake is quitting.\")",
      "endActiveVisualSession(reason: \"Task ended.\")",
      "endActiveVisualSession(reason: reason)",
      "capture.beginTask(",
    ] {
      expect(controller.contains(token))
    }
    let startStart = try require(controller.range(of: "func start(")?.lowerBound)
    let startEnd = try require(
      controller.range(of: "/// Appends a complete follow-up clause", range: startStart..<controller.endIndex)?.lowerBound
    )
    let startBlock = String(controller[startStart..<startEnd])
    expect(startBlock.contains("loop.beginSession()"))
    expect(startBlock.contains("capture.beginVisualSession(id: sessionID)"))
    expect(startBlock.contains("capture.beginTask("))
    let beginSessionOffset = try require(
      startBlock.range(of: "capture.beginVisualSession(id: sessionID)")?.lowerBound
    )
    let beginTaskOffset = try require(startBlock.range(of: "capture.beginTask(")?.lowerBound)
    expect(beginSessionOffset < beginTaskOffset)
    let stopIfUsingStart = try require(controller.range(of: "func stopIfUsing(")?.lowerBound)
    let stopIfUsingEnd = try require(
      controller.range(of: "private func changed(", range: stopIfUsingStart..<controller.endIndex)?.lowerBound
    )
    let stopIfUsingBlock = String(controller[stopIfUsingStart..<stopIfUsingEnd])
    expect(stopIfUsingBlock.contains("capture.revokeConsent(for: account)"))
    expect(stopIfUsingBlock.contains("endActiveVisualSession(reason: reason)"))
    expect(stopIfUsingBlock.contains("loop.stop(reason)"))
    let finishStart = try require(controller.range(of: "private func finish()")?.lowerBound)
    let finishEnd = try require(
      controller.range(of: "private var window:", range: finishStart..<controller.endIndex)?.lowerBound
    )
    let finishBlock = String(controller[finishStart..<finishEnd])
    expect(finishBlock.contains("endActiveVisualSession(reason: \"Task ended.\")"))
    expect(finishBlock.contains("capture.emergencyStop("))

    for token in [
      "var activeSessionID: UUID? { agent.activeSessionID }",
      "providers.onSelectionChange =",
      "agent.handleProviderSelectionChange(to: selection)",
      "bar.endVisualSession =",
      "agent.endActiveVisualSession(reason: reason)",
      "providers.onDisconnectAccount =",
      "capture.revokeConsent(for: account)",
      "agent.stopIfUsing(account: account, reason: \"Account disconnected.\")",
      "bar.stopAgent = { [agent] in agent.stop(",
      "visualSharingDescriptor",
      "pendingConsentSummary",
    ] {
      expect(appModel.contains(token))
    }

    for token in [
      "var endVisualSession: ((_ reason: String) -> Void)?",
      "endVisualSession?(reason)",
      "stopCapture?(reason)",
      "endVisualSession?(\"Session closed.\")",
      "task?.clear()",
      "endVisualSession?(\"Overlay dismissed.\")",
      "if !isOpen { endVisualSession?(\"Task finished.\")",
      "endVisualSession?(safe)",
      "pendingConsentSummary",
      "hand.raised",
    ] {
      expect(quickBar.contains(token))
    }

    expect(providers.contains("var onSelectionChange: ((ModelSelection?) -> Void)?"))
    expect(providers.contains("state != lastNotifiedSelectionState"))
    expect(providers.components(separatedBy: "notifySelectionChangeIfNeeded()").count >= 8)

    for text in [controller, appModel, quickBar, loop, providers] {
      for forbidden in [
        "grantForSession", "grantConsentForActiveSession", "grantSessionVisualConsent",
        "grantForProvider", "grantForTask", "grantOnce(",
      ] {
        expect(!text.contains(forbidden))
      }
    }
  }

  func controllerViewsAndLifecycleWiringMatchContract() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let controllerURL = root.appendingPathComponent("Sources/Openfall/ScreenCaptureController.swift")
    let extensionURL = root.appendingPathComponent("Sources/Openfall/ScreenCaptureController+SessionConsent.swift")
    let viewsURL = root.appendingPathComponent("Sources/Openfall/ScreenCaptureViews.swift")
    let homeURL = root.appendingPathComponent("Sources/Openfall/HomeWindow.swift")
    let settingsURL = root.appendingPathComponent("Sources/Openfall/SettingsPages.swift")
    guard FileManager.default.fileExists(atPath: controllerURL.path),
      FileManager.default.fileExists(atPath: extensionURL.path),
      FileManager.default.fileExists(atPath: viewsURL.path),
      FileManager.default.fileExists(atPath: homeURL.path),
      FileManager.default.fileExists(atPath: settingsURL.path)
    else { return }

    let controller = try String(contentsOf: controllerURL, encoding: .utf8)
    let extensionSource = try String(contentsOf: extensionURL, encoding: .utf8)
    let views = try String(contentsOf: viewsURL, encoding: .utf8)
    let home = try String(contentsOf: homeURL, encoding: .utf8)
    let settings = try String(contentsOf: settingsURL, encoding: .utf8)

    // Section 4.1-4.3 state and lifecycle/grant/revoke methods.
    for token in [
      "private(set) var activeSessionID: UUID?",
      "let visualConsentPromptTracker = VisualConsentPromptTracker()",
      "private var lastAuthorizedConsumedOnce = false",
      "private var lastAuthorizedOnceFrameID: UUID?",
      "func beginVisualSession(id: UUID)",
      "func endVisualSession(id: UUID)",
      "func grantConsentForActiveSession(",
      "func revokeSessionApp(",
      "var candidateVisualSessionApps: [VisualApprovedApp]",
      "visualConsentPromptTracker.evaluate(",
      "handleCapturePolicyChange(from: previous, to: policy)",
      "matchesForSessionPlanning(",
      "activeSessionID: activeSessionID",
      "case .alreadyPending:",
      "case .declined(let declinedReason):",
      "visualConsentPromptTracker.resetForTaskEnd(",
    ] {
      expect(controller.contains(token))
    }

    // Policy changes use the transition hook, expire task/session, and never default-wipe Accessibility.
    let policyStart = try require(controller.range(of: "var policy: CapturePolicy {")?.lowerBound)
    let policyEnd = try require(
      controller.range(of: "private(set) var status: CaptureStatus", range: policyStart..<controller.endIndex)?.lowerBound
    )
    let policyBlock = String(controller[policyStart..<policyEnd])
    expect(policyBlock.contains("handleCapturePolicyChange(from: previous, to: policy)"))
    expect(policyBlock.contains("revokeAll(reason: .accessibilityMode)"))
    expect(policyBlock.contains("lastAuthorizedConsumedOnce = false"))
    expect(!policyBlock.contains("revokeNonProviderConsent"))
    expect(!policyBlock.contains("consentStore.revokeAll()"))

    // Task/stop boundaries and target/rebind paths preserve `.session`/`.provider`.
    let beginStart = try require(controller.range(of: "func beginTask(")?.lowerBound)
    let beginEnd = try require(
      controller.range(of: "private func resetLiveStreamState()", range: beginStart..<controller.endIndex)?.lowerBound
    )
    let beginBlock = String(controller[beginStart..<beginEnd])
    expect(beginBlock.contains("revokeTaskScopedConsent()"))
    expect(!beginBlock.contains("revokeNonProviderConsent"))
    for (startMarker, endMarker) in [
      ("func emergencyStop(", "func stopCapture("),
      ("func stopCapture(", "private func scheduleLiveSessionStop("),
      ("func prepareVisualContext(", "func confirmUploadStillAllowed("),
    ] {
      let start = try require(controller.range(of: startMarker)?.lowerBound)
      let end = try require(
        controller.range(of: endMarker, range: start..<controller.endIndex)?.lowerBound
      )
      let block = String(controller[start..<end])
      expect(block.contains("revokeTaskScopedConsent()"))
      expect(!block.contains("revokeNonProviderConsent"))
    }

    // Critical confirmUploadStillAllowed fail-closed revalidation (nil/revoked/expired/session/once/scope).
    let confirmStart = try require(controller.range(of: "func confirmUploadStillAllowed(")?.lowerBound)
    let confirmEnd = try require(
      controller.range(of: "func endTask(taskID: UUID, reason: String) async", range: confirmStart..<controller.endIndex)?.lowerBound
    )
    let confirm = String(controller[confirmStart..<confirmEnd])
    expect(confirm.contains("guard consentStore.matchesSession("))
    expect(confirm.contains("sessionID: activeSessionID"))
    expect(confirm.contains("guard consentStore.matchesTaskOrProvider("))
    expect(confirm.contains("guard lastAuthorizedConsumedOnce,"))
    expect(confirm.contains("lastAuthorizedOnceFrameID == frame.frameID"))
    expect(confirm.contains("consentStore.lastExpirationReason() == .onceConsumed"))
    expect(confirm.contains("frame.source == .still || frame.source == .liveSample"))
    expect(confirm.contains("frame.authorizedAt"))
    expect(confirm.contains("guard let capturedAt = lastAuthorizedCapturedAt"))
    expect(confirm.contains("guard frame.targetScopeKey == policy.target.scopeKey"))
    expect(!confirm.contains("if let currentConsent = consentStore.current(), currentConsent.isActive"))
    if let onceStart = confirm.range(of: "case .once:")?.lowerBound,
      let noneStart = confirm.range(of: "case .none:", range: onceStart..<confirm.endIndex)?.lowerBound
    {
      expect(confirm[onceStart..<noneStart].contains("return false"))
    } else {
      fatalError("confirmUploadStillAllowed missing active .once fail-closed branch")
    }
    expect(!confirm.contains("if let capturedAt = lastAuthorizedCapturedAt"))

    // Extension remains access-control safe and never touches private controller state.
    let extensionCode = extensionSource
      .split(separator: "\n", omittingEmptySubsequences: false)
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
      .joined(separator: "\n")
    for forbidden in [
      "activeSessionID =", "visualConsentPromptTracker", "lastAuthorizedConsumedOnce",
      "lastAuthorizedOnceFrameID", "clearPendingConsent", "consentGeneration",
      "stateGeneration", "activeTaskID =", "pendingPreviewFrame =",
      "pendingConsentSelection =", "pendingConsentTaskID =", "pendingConsentRequestID =",
      "pendingPreviewGeneration =", "lastAuthorized",
    ] {
      expect(!extensionCode.contains(forbidden))
    }

    // Views expose live session status/approval/revoke and HomeWindow/Settings pass session wiring.
    expect(views.contains("resolvedActiveSessionID"))
    expect(views.contains("grantConsentForActiveSession("))
    expect(views.contains("revokeSessionApp("))
    expect(views.contains("candidateVisualSessionApps"))
    expect(views.contains("VisualPrivacyCopy.localReplayVsSampledFramesBody"))
    expect(views.contains("Stop & Revoke"))
    expect(home.contains("if model.capture.shouldShowSharingIndicator"))
    expect(home.contains("sessionApprovalApps: model.capture.candidateVisualSessionApps"))
    expect(home.contains("onGrantSession:"))
    expect(home.contains("grantConsentForActiveSession("))
    expect(settings.contains("activeSessionID: model.capture.activeSessionID"))
    expect(settings.contains("grantConsentForActiveSession("))
    expect(settings.contains("revokeSessionApp("))
  }

  func sharingDescriptorAndPrivacyCopyShowTruthfulState() {
    let sessionID = UUID()
    let store = VisualConsentStore()
    let selection = visionSelection()
    let screenshot = CapturePolicy(mode: .screenshot)
    _ = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: screenshot, approvedApps: [brave, notes]
    )
    guard let record = store.current() else { fatalError("Expected session record") }

    let armed = VisualSharingDescriptor.make(
      consent: record,
      status: .armed(mode: .screenshot, target: "Front task window"),
      policy: screenshot
    )
    expect(armed.showsIndicator)
    expect(armed.isSharingEnabled)
    expect(armed.canRevokeImmediately)
    expect(armed.isPendingReview == false)
    expect(armed.scopeKind == .session)
    expect(armed.approvedAppsLabel?.contains("Brave Browser") == true)
    expect(armed.approvedAppsLabel?.contains("Notes") == true)
    expect(armed.label.lowercased().contains("session"))
    expect(armed.label.contains("Brave Browser"))
    expect(armed.destinationLabel?.contains("OpenCode Go") == true)
    expect(armed.detail.contains("Local replay video is never uploaded"))
    expect(armed.accessibilityLabel.contains("Revoke available immediately"))
    expect(armed.symbol != CaptureStatus.armed(mode: .screenshot, target: "x").symbol)

    let recording = VisualSharingDescriptor.make(
      consent: record,
      status: .live(target: "Brave Browser", sampledFrames: 3, droppedIdleFrames: 1, isRecording: true, recordingSeconds: 12),
      policy: CapturePolicy(mode: .live)
    )
    expect(recording.isRecordingLocalReplay)
    expect(recording.label.contains("Local MP4"))
    expect(recording.label.contains("Sharing"))
    expect(recording.detail.contains("Local replay video is never uploaded"))
    expect(recording.accessibilityLabel.contains("Stop available immediately"))

    let localOnly = VisualSharingDescriptor.make(
      consent: nil,
      status: .live(target: "Brave Browser", sampledFrames: 2, droppedIdleFrames: 1, isRecording: true, recordingSeconds: 8),
      policy: CapturePolicy(mode: .live)
    )
    expect(localOnly.showsIndicator)
    expect(!localOnly.isSharingEnabled)
    expect(!localOnly.canRevokeImmediately)
    expect(localOnly.canStopCapture)
    expect(localOnly.label.contains("Upload off"))
    expect(localOnly.label.contains("Local MP4"))
    expect(localOnly.detail.contains("Live mode never uploads frames automatically"))

    let dismissed = VisualSharingDescriptor.make(
      consent: nil,
      status: .accessibilityOnly,
      policy: .accessibilityDefault
    )
    expect(!dismissed.showsIndicator)
    expect(!dismissed.isSharingEnabled)
    expect(!dismissed.canRevokeImmediately)
    expect(!dismissed.canStopCapture)

    let pending = VisualSharingDescriptor.make(
      consent: nil,
      status: .capturingStill(target: "Brave Browser"),
      policy: screenshot,
      hasPendingPrompt: true
    )
    expect(pending.showsIndicator)
    expect(pending.isPendingReview)
    expect(!pending.isSharingEnabled)
    expect(pending.label.contains("Upload off"))
    expect(pending.detail.contains("Nothing is sent until you explicitly approve"))

    let paused = VisualSharingDescriptor.make(
      consent: record,
      status: .pausedSensitive(reason: "Secure input is active."),
      policy: screenshot
    )
    expect(paused.isSharingEnabled)
    expect(paused.canRevokeImmediately)
    expect(paused.symbol == "pause.circle.fill")
    expect(paused.label.contains("Paused"))

    // Privacy copy clearly separates strictly local replay video from consented sampled frames.
    expect(VisualPrivacyCopy.localReplayVsSampledFramesTitle.contains("Local replay video vs sampled frames"))
    let body = VisualPrivacyCopy.localReplayVsSampledFramesBody
    expect(body.contains("Local replay video"))
    expect(body.contains("never uploaded"))
    expect(body.contains("Sampled still frames"))
    expect(body.contains("in-memory"))
    expect(body.contains("explicitly approve"))
    expect(VisualPrivacyCopy.localReplayDetail.contains("strictly on this Mac"))
    expect(VisualPrivacyCopy.localReplayDetail.contains("Never uploaded"))
    expect(VisualPrivacyCopy.sampledFramesDetail.contains("explicit consent"))
    expect(VisualPrivacyCopy.liveModeNoImplicitUploadNote.contains("never uploads frames automatically"))
    expect(VisualPrivacyCopy.liveModeNoImplicitUploadNote.contains("does not grant upload permission"))
    expect(VisualPrivacyCopy.alwaysBlockedExplanation.contains("Keychain Access"))
    expect(VisualPrivacyCopy.expirationRulesSummary.contains("session ends"))
    let explanation = VisualPrivacyCopy.sessionScopeExplanation(
      approvedApps: [brave, notes],
      selection: selection,
      mode: .screenshot,
      target: .frontTaskWindow
    )
    expect(explanation.contains("Brave Browser") && explanation.contains("Notes"))
    expect(explanation.contains("OpenCode Go") && explanation.contains("vision-model"))
    expect(explanation.contains("without repeat prompts"))
    expect(explanation.contains("Local replay video stays on this Mac and is never uploaded"))
    expect(explanation.contains("revoke immediately"))
  }

  func sessionRecordCodableRoundTripsAndAuthorizes() throws {
    let sessionID = UUID()
    let taskID = UUID()
    let selection = visionSelection()
    let policy = CapturePolicy(mode: .screenshot)
    let store = VisualConsentStore()
    guard case .granted(let record, _, _) = store.grantForSession(
      sessionID: sessionID, selection: selection, policy: policy, approvedApps: [brave, notes]
    ) else { fatalError("Expected grant") }
    let encoded = try JSONEncoder().encode(record)
    let decoded = try JSONDecoder().decode(VisualConsentRecord.self, from: encoded)
    expect(decoded == record)
    expect(decoded.isSessionScoped)
    expect(decoded.sessionID == sessionID)
    expect(decoded.authorizedMode == .screenshot)
    expect(decoded.approvedAppNames.contains("Brave Browser") && decoded.approvedAppNames.contains("Notes"))

    let restored = VisualConsentStore(initial: decoded)
    let frame = sampleFrame(taskID: taskID)
    if case .success = VisualUploadGate.authorize(
      frame: frame,
      policy: policy,
      selection: selection,
      consentStore: restored,
      activeTaskID: taskID,
      allowedTargetApps: ["Brave Browser", "Notes"],
      activeSessionID: sessionID
    ) {} else { fatalError("Expected decoded session record to authorize") }
    expect(restored.current() != nil)
  }

  func accessControlAcrossExtensionBoundariesIsPreserved() throws {
    let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let extensionURL = root.appendingPathComponent("Sources/Openfall/ScreenCaptureController+SessionConsent.swift")
    let controllerURL = root.appendingPathComponent("Sources/Openfall/ScreenCaptureController.swift")
    let coreURL = root.appendingPathComponent("Sources/OpenfallCore/VisualConsent.swift")
    guard FileManager.default.fileExists(atPath: extensionURL.path),
      FileManager.default.fileExists(atPath: controllerURL.path),
      FileManager.default.fileExists(atPath: coreURL.path)
    else { return }

    let extensionSource = try String(contentsOf: extensionURL, encoding: .utf8)
    let controllerSource = try String(contentsOf: controllerURL, encoding: .utf8)
    let coreSource = try String(contentsOf: coreURL, encoding: .utf8)

    // Extension lives in the app module and consumes only internal OpenfallCore/app APIs.
    expect(extensionSource.contains("import OpenfallCore"))
    expect(!extensionSource.contains("@testable"))
    // Private controller state cannot be touched by an extension in another file.
    let extensionCode = extensionSource
      .split(separator: "\n", omittingEmptySubsequences: false)
      .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
      .joined(separator: "\n")
    for forbidden in [
      "clearPendingConsent", "consentGeneration", "stateGeneration", "activeTaskID =",
      "pendingPreviewFrame =", "pendingConsentSelection =", "pendingConsentTaskID =",
      "pendingConsentRequestID =", "pendingPreviewGeneration =", "lastAuthorized",
    ] {
      expect(!extensionCode.contains(forbidden))
    }
    // Required controller members stay at least internal so the extension can read/use them.
    for required in [
      "let consentStore = VisualConsentStore()",
      "private(set) var status: CaptureStatus",
      "var policy: CapturePolicy",
      "private(set) var pendingPreviewFrame: CapturedFrame?",
      "private(set) var pendingConsentSelection: ModelSelection?",
      "private(set) var pendingConsentRequestID: UUID?",
      "var showsConsentSheet = false",
      "private(set) var availableApps: [CaptureAppOption]",
      "var currentSelection: () -> ModelSelection?",
      "func dismissPendingPreview()",
      "func revokeAllConsent()",
      "func emergencyStop(",
      "func captureSinglePreview()",
    ] {
      expect(controllerSource.contains(required))
    }
    // AuthorizedVisualFrame remains an internal-init capability token minted only by the gate.
    guard let structStart = coreSource.range(of: "public struct AuthorizedVisualFrame"),
      let structEnd = coreSource.range(of: "\n}", range: structStart.upperBound..<coreSource.endIndex)
    else { fatalError("Missing AuthorizedVisualFrame declaration") }
    let declaration = String(coreSource[structStart.lowerBound..<structEnd.upperBound])
    expect(!declaration.contains("public init("))
    expect(declaration.contains("init(\n    frame: CapturedFrame,"))
  }

  func all() throws {
    try approvedAppsAndBindingsNormalizeAndMatchStrictly()
    sessionGrantValidatesModeVisionAppsExclusionsAndTargets()
    uploadGateEnforcesScopedSessionTargetsExclusionsAndSensitivity()
    sessionConsentExpiresOnSelectionModeTargetAndExclusionChanges()
    sessionRevocationAndTaskProviderPreservationAreExact()
    approveAppsInSessionNeverWidensFixedTargetsOrWeakensBundlePins()
    uploadGatePreservesOneShotTaskAndProviderSemantics()
    promptTrackerDeduplicatesScopeAndHonorsDeclinesAndLive()
    promptDeduplicationAndSwitchingApprovedVsUnapprovedApps()
    revokeBetweenPlanningAndUploadFailsClosed()
    switchingApprovedAndUnapprovedAppsStaysScopedAcrossTasks()
    try controllerViewsAndLifecycleWiringMatchContract()
    sharingDescriptorAndPrivacyCopyShowTruthfulState()
    try sessionRecordCodableRoundTripsAndAuthorizes()
    try accessControlAcrossExtensionBoundariesIsPreserved()
    try sessionLifecycleWiringIsBoundedExplicitAndAppWide()
  }
}

private extension VisualConsentRecord {
  var approvedAppsLabelForTest: String? {
    guard case .session(_, _, _, _, let binding, _) = scope else { return nil }
    if binding.approvedDisplayScopeKeys.isEmpty == false && binding.approvedApps.isEmpty {
      return "Selected display"
    }
    return binding.sortedAppNames.joined(separator: ", ")
  }
}
