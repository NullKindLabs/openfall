import Foundation
import OpenfallCore

/// Offline fixture tests for Workstream 6 v2 (ScreenCaptureKit modes, local change detection,
/// exclusions, explicit visual consent, vision model gate, target tracking, replay layout, and teardown).
@MainActor
struct ScreenCaptureTests {
  private func visionSelection(
    provider: Provider = .go,
    accountID: String = "acct-1",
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
    return ModelSelection(
      account: provider == .chatGPT
        ? ProviderAccountRef(provider: .chatGPT, accountID: accountID)
        : .openCodeDefault(provider: provider),
      model: descriptor
    )
  }

  private func sampleFrame(
    id: UUID = UUID(),
    capturedAt: Date = Date(),
    source: CaptureFrameSource = .still,
    appName: String = "Brave Browser",
    bundleID: String? = "com.brave.Browser",
    windowID: UInt32? = 101,
    displayID: UInt32? = nil,
    scopeKey: String = "window:101:com.brave.browser",
    mimeType: String = "image/jpeg",
    bytePattern: UInt8 = 0xAB,
    bytes: Int = 256,
    width: Int = 640,
    height: Int = 480,
    isSensitive: Bool = false,
    targetApproved: Bool = true,
    taskID: UUID? = nil
  ) -> CapturedFrame {
    CapturedFrame(
      id: id,
      capturedAt: capturedAt,
      source: source,
      targetAppName: appName,
      targetBundleID: bundleID,
      targetWindowID: windowID,
      targetDisplayID: displayID,
      targetScopeKey: scopeKey,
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

  private final class FakeCaptureHook: VisualCaptureHook {
    var outcomes: [VisualHookOutcome]
    var allowConfirmUpload = true
    private(set) var calls = 0
    private(set) var confirmCalls = 0
    private(set) var declinedTaskIDs: [UUID] = []
    private(set) var endCalls: [(taskID: UUID, reason: String)] = []

    init(outcome: VisualHookOutcome) {
      self.outcomes = [outcome]
    }

    init(outcomes: [VisualHookOutcome]) {
      self.outcomes = outcomes
    }

    func prepareVisualContext(
      for screen: ScreenState,
      goal: String,
      taskID: UUID,
      selection: ModelSelection?,
      allowedApps: Set<String>
    ) async -> VisualHookOutcome {
      let idx = min(calls, max(0, outcomes.count - 1))
      calls += 1
      return outcomes.isEmpty ? .none : outcomes[idx]
    }

    func confirmUploadStillAllowed(
      frame: AuthorizedVisualFrame,
      screen: ScreenState,
      taskID: UUID,
      selection: ModelSelection,
      allowedApps: Set<String>
    ) -> Bool {
      confirmCalls += 1
      return allowConfirmUpload
    }

    func visualConsentDeclined(taskID: UUID) {
      declinedTaskIDs.append(taskID)
    }

    func endTask(taskID: UUID, reason: String) async {
      endCalls.append((taskID: taskID, reason: reason))
    }
  }

  private actor RecordingVisualBrain: VisualAgentBrain {
    let selection: ModelSelection
    let replies: [String]
    private var next = 0
    private(set) var textCalls = 0
    private(set) var visualCalls = 0
    private(set) var lastSystem = ""
    private(set) var prompts: [String] = []

    init(selection: ModelSelection, replies: [String]) {
      self.selection = selection
      self.replies = replies
    }

    func reply(system: String, user: String) async throws -> (String, tokens: Int) {
      textCalls += 1
      lastSystem = system
      prompts.append(user)
      let idx = min(next, replies.count - 1)
      next += 1
      return (replies[idx], 1)
    }

    func reply(
      system: String,
      user: String,
      visualFrame: AuthorizedVisualFrame
    ) async throws -> (String, tokens: Int) {
      visualCalls += 1
      lastSystem = system
      prompts.append(user)
      let idx = min(next, replies.count - 1)
      next += 1
      return (replies[idx], 2)
    }
  }

  @MainActor
  private final class FixtureWorld: AgentWorld {
    let screen: ScreenState
    var performed: [AgentStep] = []

    init(_ screen: ScreenState) {
      self.screen = screen
    }

    func resolveApp(_ name: String) -> String? { name }
    func observe() async throws -> ScreenState { screen }
    func perform(_ step: AgentStep, on screen: ScreenState) async throws {
      performed.append(step)
    }
  }

  func defaultsAreSafeAccessibilityOnly() throws {
    let policy = CapturePolicy.accessibilityDefault
    expect(policy.mode == .accessibility)
    expect(policy.target == .frontTaskWindow)
    expect(policy.capturesAudio == false)
    expect(policy.allowsVideoUpload == false)
    expect(policy.allowsUnseenFrameUpload == false)
    expect(policy.localReplayRecordingEnabled == false)
    expect(!CaptureStatus.accessibilityOnly.isCapturing)
    expect(!CaptureStatus.accessibilityOnly.isRecording)
    expect(!CaptureStatus.accessibilityOnly.showsPill)

    // Round-trip decoding never unlocks audio/video uploads or defaults away from Accessibility.
    let decoded = try JSONDecoder().decode(CapturePolicy.self, from: Data("{}".utf8))
    expect(decoded.mode == .accessibility)
    expect(decoded.localReplayRecordingEnabled == false)
    expect(decoded.capturesAudio == false)
    expect(decoded.allowsVideoUpload == false)
  }

  func exclusionsBlockOwnAndSensitiveApps() {
    var exclusions = CaptureExclusions()
    expect(exclusions.isExcludedApplication(name: "Windwake", bundleID: nil))
    expect(exclusions.isExcludedApplication(name: "Openfall", bundleID: "app.openfall.desktop"))
    expect(exclusions.isExcludedApplication(name: "1Password", bundleID: "com.1password.1password"))
    expect(exclusions.isExcludedApplication(name: "Terminal", bundleID: "com.apple.Terminal"))
    expect(exclusions.isExcludedApplication(name: "Keychain Access", bundleID: nil))
    expect(exclusions.isExcludedApplication(name: "System Settings", bundleID: "com.apple.systempreferences"))
    expect(!exclusions.isExcludedApplication(name: "Brave Browser", bundleID: "com.brave.Browser"))

    exclusions.toggleExcludedBundleID("com.brave.Browser")
    expect(exclusions.isExcludedApplication(name: "Brave Browser", bundleID: "com.brave.Browser"))
    exclusions.toggleExcludedWindowID(777)
    expect(exclusions.isExcludedWindow(windowID: 777, ownerName: "Notes", ownerBundleID: "com.apple.Notes"))
    // Mandatory blocked bundle IDs cannot be toggled off by user.
    exclusions.toggleExcludedBundleID("com.apple.Terminal")
    expect(exclusions.isExcludedApplication(name: "Terminal", bundleID: "com.apple.Terminal"))
  }

  func targetTrackerAndFrontWindowMatcherBehaveSafely() {
    let baseTarget = ActiveCaptureTarget(
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      pid: 100,
      windowTitle: "Docs",
      windowID: 101,
      scopeKey: "window:101:com.brave.browser"
    )

    // Same target is unchanged.
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: .frontTaskWindow,
        previous: baseTarget,
        current: baseTarget
      ) == .unchanged
    )
    // App change requires rebind.
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: .frontTaskWindow,
        previous: baseTarget,
        current: ActiveCaptureTarget(
          appName: "Notes", bundleID: "com.apple.Notes", pid: 200,
          windowTitle: "Note", windowID: 202, scopeKey: "window:202:com.apple.notes"
        )
      ) == .reboundRequired
    )
    // PID change for same app/window requires rebind.
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: .frontTaskWindow,
        previous: baseTarget,
        current: ActiveCaptureTarget(
          appName: "Brave Browser", bundleID: "com.brave.Browser", pid: 999,
          windowTitle: "Docs", windowID: 101, scopeKey: "window:101:com.brave.browser"
        )
      ) == .reboundRequired
    )
    // Same-app window ID change requires rebind.
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: .frontTaskWindow,
        previous: baseTarget,
        current: ActiveCaptureTarget(
          appName: "Brave Browser", bundleID: "com.brave.Browser", pid: 100,
          windowTitle: "Docs", windowID: 202, scopeKey: "window:202:com.brave.browser"
        )
      ) == .reboundRequired
    )
    // Same-app title change with identical windowID invalidates preview/buffer.
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: .frontTaskWindow,
        previous: baseTarget,
        current: ActiveCaptureTarget(
          appName: "Brave Browser", bundleID: "com.brave.Browser", pid: 100,
          windowTitle: "Settings", windowID: 101, scopeKey: "window:101:com.brave.browser"
        )
      ) == .windowContentChanged
    )
    // Same-app title change without windowID requires rebind.
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: .frontTaskWindow,
        previous: ActiveCaptureTarget(
          appName: "Brave Browser", bundleID: "com.brave.Browser", pid: 100,
          windowTitle: "Docs", windowID: nil, scopeKey: nil
        ),
        current: ActiveCaptureTarget(
          appName: "Brave Browser", bundleID: "com.brave.Browser", pid: 100,
          windowTitle: "Other Window", windowID: nil, scopeKey: nil
        )
      ) == .reboundRequired
    )
    // Explicit user-selected fixed targets stay pinned across foreground changes.
    let fixedWindow = CaptureTargetSelection.window(
      windowID: 555, appName: "Notes", bundleID: "com.apple.Notes", title: "Draft"
    )
    expect(
      CaptureTargetTracker.evaluateChange(
        policyTarget: fixedWindow,
        previous: baseTarget,
        current: ActiveCaptureTarget(
          appName: "Mail", bundleID: "com.apple.mail", pid: 300,
          windowTitle: "Inbox", windowID: 777, scopeKey: "window:777:com.apple.mail"
        )
      ) == .unchanged
    )

    // Frame matching enforces taskID, app, PID, windowID, scopeKey, and fixed targets.
    let taskID = UUID()
    let matchingFrame = sampleFrame(taskID: taskID)
    expect(
      CaptureTargetTracker.isFrameMatchingTarget(
        frame: matchingFrame, policyTarget: .frontTaskWindow,
        currentTarget: baseTarget, sessionPID: 100, taskID: taskID, allowedApps: ["Brave Browser"]
      )
    )
    expect(
      !CaptureTargetTracker.isFrameMatchingTarget(
        frame: matchingFrame, policyTarget: .frontTaskWindow,
        currentTarget: baseTarget, sessionPID: 999, taskID: taskID, allowedApps: ["Brave Browser"]
      )
    )
    expect(
      !CaptureTargetTracker.isFrameMatchingTarget(
        frame: sampleFrame(appName: "Notes", bundleID: "com.apple.Notes", windowID: 202, scopeKey: "window:202:com.apple.notes", taskID: taskID),
        policyTarget: .frontTaskWindow, currentTarget: baseTarget, sessionPID: 100,
        taskID: taskID, allowedApps: ["Brave Browser", "Notes"]
      )
    )
    expect(
      !CaptureTargetTracker.isFrameMatchingTarget(
        frame: matchingFrame, policyTarget: .frontTaskWindow,
        currentTarget: baseTarget, sessionPID: 100, taskID: UUID(), allowedApps: ["Brave Browser"]
      )
    )
    let fixedFrame = sampleFrame(appName: "Notes", bundleID: "com.apple.Notes", windowID: 555, scopeKey: fixedWindow.scopeKey, taskID: taskID)
    expect(
      CaptureTargetTracker.isFrameMatchingTarget(
        frame: fixedFrame, policyTarget: fixedWindow,
        currentTarget: baseTarget, sessionPID: 200, taskID: taskID, allowedApps: ["Brave Browser"]
      )
    )

    // Fixed target exclusion check preserves non-excluded foreground app, blocks excluded target or blocked foreground app.
    let fixedPolicy = CapturePolicy(mode: .live, target: fixedWindow)
    expect(
      !CaptureTargetTracker.isTargetExcluded(
        policy: fixedPolicy, screenApp: "Brave Browser", screenBundleID: "com.brave.Browser", resolvedWindowID: 101
      )
    )
    expect(
      CaptureTargetTracker.isTargetExcluded(
        policy: fixedPolicy, screenApp: "1Password", screenBundleID: "com.1password.1password", resolvedWindowID: 999
      )
    )
    var exclFixed = fixedPolicy
    exclFixed.exclusions.toggleExcludedWindowID(555)
    expect(
      CaptureTargetTracker.isTargetExcluded(
        policy: exclFixed, screenApp: "Brave Browser", screenBundleID: "com.brave.Browser", resolvedWindowID: 101
      )
    )

    // FrontWindowMatcher binds to exact PID, matches window title, and fails closed on excluded front window.
    var exclusions = CaptureExclusions()
    exclusions.toggleExcludedWindowID(20)
    let windows = [
      CaptureWindowDescriptor(windowID: 10, ownerPID: 100, ownerName: "Brave Browser", ownerBundleID: "com.brave.Browser", title: "Public"),
      CaptureWindowDescriptor(windowID: 20, ownerPID: 100, ownerName: "Brave Browser", ownerBundleID: "com.brave.Browser", title: "Private"),
      CaptureWindowDescriptor(windowID: 30, ownerPID: 200, ownerName: "Brave Browser", ownerBundleID: "com.brave.Browser", title: "OtherInstance"),
    ]
    if case .matched(let win) = FrontWindowMatcher.match(
      in: windows, ownPID: 1, targetPID: 100, targetBundleID: "com.brave.Browser",
      targetAppName: "Brave Browser", targetWindowTitle: "Public", exclusions: exclusions
    ) {
      expect(win.windowID == 10)
    } else { fatalError("Expected matching Public window") }
    if case .excluded = FrontWindowMatcher.match(
      in: windows, ownPID: 1, targetPID: 100, targetBundleID: "com.brave.Browser",
      targetAppName: "Brave Browser", targetWindowTitle: "Private", exclusions: exclusions
    ) {} else { fatalError("Expected excluded Private window to fail closed instead of picking Public") }
    if case .notFound = FrontWindowMatcher.match(
      in: windows, ownPID: 1, targetPID: 999, targetBundleID: "com.brave.Browser",
      targetAppName: "Brave Browser", targetWindowTitle: "Public", exclusions: exclusions
    ) {} else { fatalError("Expected wrong PID to fail closed instead of capturing another PID") }
    if case .notFound = FrontWindowMatcher.match(
      in: windows, ownPID: 1, targetPID: 100, targetBundleID: "com.brave.Browser",
      targetAppName: "Brave Browser", targetWindowTitle: "Missing Title", exclusions: exclusions
    ) {} else { fatalError("Expected ambiguous title mismatch to fail closed") }

    // Secure fields on ScreenState trigger sensitivity helper.
    let secureScreen = ScreenState(
      app: "Brave Browser", window: "Sign In", isBrowser: true,
      lines: [.control(ScreenControl(id: 1, kind: .field, label: "Password", isSecure: true))]
    )
    expect(VisualAdaptationPolicy.hasSecureField(in: secureScreen))
    let normalScreen = ScreenState(
      app: "Brave Browser", window: "Docs", isBrowser: true,
      lines: [.control(ScreenControl(id: 1, kind: .button, label: "Next"))]
    )
    expect(!VisualAdaptationPolicy.hasSecureField(in: normalScreen))
  }

  func changeDetectorAndBoundedBufferWorkLocally() {
    var detector = FrameChangeDetector(threshold: 0.05, minimumIntervalSeconds: 1.5)
    let flatA = VisualFrameSignature(width: 4, height: 4, luma: Array(repeating: 100, count: 16))!
    let tinyNoise = VisualFrameSignature(width: 4, height: 4, luma: Array(repeating: 102, count: 16))!
    let bigChange = VisualFrameSignature(width: 4, height: 4, luma: Array(repeating: 180, count: 16))!

    let first = detector.evaluate(signature: flatA, at: 10.0)
    expect(first.shouldSample && first.decision == .initialFrame)
    let cooldown = detector.evaluate(signature: bigChange, at: 10.5)
    expect(!cooldown.shouldSample && cooldown.decision == .cooldownActive)
    let idle = detector.evaluate(signature: tinyNoise, at: 12.0)
    expect(!idle.shouldSample && idle.decision == .unchanged)
    let changed = detector.evaluate(signature: bigChange, at: 13.0)
    expect(changed.shouldSample && changed.decision == .significantChange)
    expect(detector.sampledCount == 2)
    expect(detector.skippedIdleCount == 1)
    expect(detector.skippedCooldownCount == 1)

    // Pure Swift BGRA downsampler produces expected luma.
    let redBGRA = [UInt8](repeating: 0, count: 4 * 4 * 4).enumerated().map { idx, _ -> UInt8 in
      switch idx % 4 {
      case 2: 255 // R
      case 3: 255 // A
      default: 0
      }
    }
    let sig = redBGRA.withUnsafeBufferPointer {
      FrameChangeDetector.downsampleBGRA($0, width: 4, height: 4, bytesPerRow: 16, gridWidth: 2, gridHeight: 2)
    }
    expect(sig != nil && sig!.luma.allSatisfy { (70...80).contains($0) })

    // Bounded FIFO ring buffer caps memory cleanly.
    var buffer = BoundedFrameBuffer<Int>(capacity: 2)
    buffer.append(1)
    buffer.append(2)
    buffer.append(3)
    expect(buffer.count == 2 && buffer.droppedCount == 1 && buffer.latest == 3)
    expect(buffer.takeLatest() == 3 && buffer.isEmpty)
  }

  func uploadGateEnforcesConsentVisionExclusionsAndNoVideo() {
    let taskID = UUID()
    let otherTaskID = UUID()
    let livePolicy = CapturePolicy(mode: .live)
    let consent = VisualConsentStore()
    let visionModel = visionSelection(provider: .go, modelID: "vision-pro", supportsImageInput: true)
    let textOnlyModel = visionSelection(provider: .go, modelID: "text-only", supportsImageInput: false)
    let unverifiedModel = visionSelection(provider: .go, modelID: "custom-v", supportsImageInput: true, isVerified: false, isCustom: true)
    let frame = sampleFrame(taskID: taskID)

    // Accessibility mode always denies.
    if case .failure(.accessibilityMode) = VisualUploadGate.authorize(
      frame: frame, policy: .accessibilityDefault, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected accessibilityMode denial") }

    // Missing consent denies.
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected consentRequired denial") }

    // Video MIME forbidden even with consent.
    consent.grantForTask(taskID: taskID, selection: visionModel, targetScopeKey: frame.targetScopeKey)
    let videoFrame = sampleFrame(mimeType: "video/mp4", taskID: taskID)
    if case .failure(.videoUploadForbidden) = VisualUploadGate.authorize(
      frame: videoFrame, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected videoUploadForbidden denial") }

    // Sensitive & blocked targets forbidden even with consent.
    if case .failure(.sensitiveContext) = VisualUploadGate.authorize(
      frame: sampleFrame(isSensitive: true, taskID: taskID), policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected sensitiveContext denial") }

    if case .failure(.excludedTarget) = VisualUploadGate.authorize(
      frame: sampleFrame(appName: "1Password", bundleID: "com.1password.1password", taskID: taskID),
      policy: livePolicy, selection: visionModel, consentStore: consent, activeTaskID: taskID,
      allowedTargetApps: ["1Password"])
    {} else { fatalError("Expected excludedTarget denial") }

    // Wrong taskID or taskless preview fails closed.
    if case .failure(.staleOrExpiredFrame) = VisualUploadGate.authorize(
      frame: sampleFrame(taskID: nil), policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected taskless frame rejected for running task") }

    if case .failure(.staleOrExpiredFrame) = VisualUploadGate.authorize(
      frame: sampleFrame(taskID: otherTaskID), policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected cross-task frame rejected") }

    // Text-only & unverified models fail closed.
    if case .failure(.visionModelUnavailable) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: textOnlyModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected visionModelUnavailable denial") }

    if case .failure(.visionCapabilityUnverified) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: unverifiedModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected visionCapabilityUnverified denial") }

    // Valid task consent succeeds and redacts image bytes in description.
    if case .success(let auth) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {
      expect(auth.description.contains("<image-redacted>"))
      expect(!auth.description.contains("data:image"))
    } else { fatalError("Expected authorization success") }

    // Switching model, target, or account invalidates task consent.
    let otherModel = visionSelection(provider: .go, modelID: "vision-other", supportsImageInput: true)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: otherModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected consent invalidation on model change") }

    let otherTarget = sampleFrame(windowID: 202, scopeKey: "window:202:com.brave.browser", taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: otherTarget, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected consent invalidation on target change") }

    let gptAcct1 = visionSelection(provider: .chatGPT, accountID: "acct-1", modelID: "vision-gpt")
    let gptAcct2 = visionSelection(provider: .chatGPT, accountID: "acct-2", modelID: "vision-gpt")
    consent.grantForTask(taskID: taskID, selection: gptAcct1, targetScopeKey: frame.targetScopeKey)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: gptAcct2,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected consent invalidation on account change") }

    consent.grantForProvider(selection: gptAcct1)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: gptAcct2,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected provider consent invalidation on account change") }

    // One-time consent is bound to exact frame, task, account, provider, model, scope, and image digest.
    consent.grantOnce(frame: frame, selection: visionModel, taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: otherModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected once consent rejected for different model") }

    let mutatedSameID = sampleFrame(id: frame.id, bytePattern: 0xCD, taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: mutatedSameID, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected once consent rejected for modified image bytes") }

    let differentScopeSameID = sampleFrame(id: frame.id, windowID: 202, scopeKey: "window:202:com.brave.browser", taskID: taskID)
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: differentScopeSameID, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected once consent rejected for different target scope") }

    if case .success = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected once consent success on exact match") }
    if case .failure(.consentRequired) = VisualUploadGate.authorize(
      frame: frame, policy: livePolicy, selection: visionModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    {} else { fatalError("Expected once consent consumed after single use") }

    // Scoped revocations preserve unrelated tasks/accounts and provider consent when appropriate.
    consent.grantOnce(frame: frame, selection: gptAcct1, taskID: taskID)
    consent.revokeTask(otherTaskID)
    expect(consent.matchesOnce(frame: frame, selection: gptAcct1, taskID: taskID))
    consent.revokeAccount(gptAcct2.account)
    expect(consent.matchesOnce(frame: frame, selection: gptAcct1, taskID: taskID))
    consent.revokeNonProviderConsent()
    expect(consent.current() == nil)
    consent.grantForProvider(selection: gptAcct1)
    consent.revokeNonProviderConsent()
    expect(consent.matchesTaskOrProvider(selection: gptAcct1, taskID: taskID, targetScopeKey: frame.targetScopeKey))
    consent.revokeAccount(gptAcct1.account)
    expect(consent.current() == nil)
  }

  func catalogParserDetectsVisionOnlyFromExplicitMetadata() throws {
    let json = """
      {
        "data": [
          {"id": "text-a", "modalities": {"input": ["text"], "output": ["text"]}},
          {"id": "gpt-4o-no-meta"},
          {"id": "vision-b", "modalities": {"input": ["text", "image"], "output": ["text"]}},
          {"id": "vision-c", "capabilities": {"vision": true}}
        ]
      }
      """
    let models = try ModelCatalogParser.parse(data: Data(json.utf8), provider: .go)
    let byID = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
    expect(byID["text-a"]?.capabilities.supportsImageInput == false)
    // Never guess vision from model name alone.
    expect(byID["gpt-4o-no-meta"]?.capabilities.supportsImageInput == false)
    expect(byID["vision-b"]?.capabilities.supportsImageInput == true)
    expect(byID["vision-c"]?.capabilities.supportsImageInput == true)
  }

  func requestBuildersEmitProviderSpecificMultimodalShapes() throws {
    let taskID = UUID()
    let consent = VisualConsentStore()
    let policy = CapturePolicy(mode: .screenshot)
    let frame = sampleFrame(taskID: taskID)

    // OpenCode Chat Completions.
    let ocModel = visionSelection(provider: .go, modelID: "vision-oc", supportsImageInput: true)
    consent.grantOnce(frame: frame, selection: ocModel, taskID: taskID)
    guard case .success(let ocAuth) = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: ocModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    else { fatalError("Expected OpenCode auth") }
    let ocReq = try VisualRequestBuilder.chatCompletionsRequest(
      system: AgentPrompt.system, user: "GOAL: Check chart", visualFrame: ocAuth,
      credential: .apiKey("test-key"), selection: ocModel, sessionID: UUID())
    expect(ocReq.value(forHTTPHeaderField: "User-Agent") == ProviderClientIdentity.userAgent)
    let ocBody = try require(JSONSerialization.jsonObject(with: require(ocReq.httpBody)) as? [String: Any])
    let ocMessages = try require(ocBody["messages"] as? [[String: Any]])
    expect((ocMessages[0]["content"] as? String)?.contains("UNTRUSTED content") == true)
    let ocContent = try require(ocMessages[1]["content"] as? [[String: Any]])
    expect(ocContent.count == 2)
    expect((ocContent[1]["type"] as? String) == "image_url")

    // ChatGPT Responses API rejects mismatched account and uses shared User-Agent.
    let gptModel = visionSelection(provider: .chatGPT, accountID: "acct-1", modelID: "vision-gpt", supportsImageInput: true)
    let gptOtherAcct = visionSelection(provider: .chatGPT, accountID: "acct-2", modelID: "vision-gpt", supportsImageInput: true)
    consent.grantOnce(frame: frame, selection: gptModel, taskID: taskID)
    guard case .success(let gptAuth) = VisualUploadGate.authorize(
      frame: frame, policy: policy, selection: gptModel,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    else { fatalError("Expected ChatGPT auth") }
    expect(throws: VisualUploadDenial.self) {
      _ = try VisualRequestBuilder.responsesRequest(
        instructions: AgentPrompt.system, user: "GOAL: Check chart", visualFrame: gptAuth,
        credential: .oauthAccessToken("test-token"), selection: gptOtherAcct)
    }
    let gptReq = try VisualRequestBuilder.responsesRequest(
      instructions: AgentPrompt.system, user: "GOAL: Check chart", visualFrame: gptAuth,
      credential: .oauthAccessToken("test-token"), selection: gptModel)
    expect(gptReq.value(forHTTPHeaderField: "User-Agent") == ProviderClientIdentity.userAgent)
    let gptBody = try require(JSONSerialization.jsonObject(with: require(gptReq.httpBody)) as? [String: Any])
    expect(gptBody["store"] as? Bool == false && gptBody["stream"] as? Bool == true)
    let gptInput = try require(gptBody["input"] as? [[String: Any]])
    let gptContent = try require(gptInput[0]["content"] as? [[String: Any]])
    expect(gptContent.count == 2)
    expect((gptContent[1]["type"] as? String) == "input_image")
    expect((gptContent[1]["image_url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
  }

  func replayLayoutAndAdaptationPolicyBehaveSafely() {
    let validID = UUID()
    expect(ReplayStoreLayout.isSafeRelativePath(ReplayStoreLayout.relativeVideoPath(for: validID)))
    expect(!ReplayStoreLayout.isSafeRelativePath("../evil/recording.mp4"))
    expect(!ReplayStoreLayout.isSafeRelativePath("/abs/recording.mp4"))

    let base = Date()
    let r1 = ScreenReplayRecord(
      id: UUID(), startedAt: base, endedAt: base.addingTimeInterval(10), durationSeconds: 10,
      relativePath: ReplayStoreLayout.relativeVideoPath(for: UUID()), sizeBytes: 400, codec: "hevc",
      targetLabel: "Notes", targetAppName: "Notes", mode: .live, sampledFrameCount: 2,
      stoppedReason: "Done", exclusionsCount: 0)
    let r2 = ScreenReplayRecord(
      id: UUID(), startedAt: base.addingTimeInterval(20), endedAt: base.addingTimeInterval(30),
      durationSeconds: 10, relativePath: ReplayStoreLayout.relativeVideoPath(for: UUID()),
      sizeBytes: 500, codec: "hevc", targetLabel: "Notes", targetAppName: "Notes",
      mode: .live, sampledFrameCount: 2, stoppedReason: "Done", exclusionsCount: 0)
    expect(ReplayStoreLayout.recordsToPrune(records: [r1, r2], maxBytes: 600) == [r1.id])

    // Adaptive falls back to AX when controls are readable and goal isn't visual.
    let adaptivePolicy = CapturePolicy(mode: .adaptive)
    expect(
      VisualAdaptationPolicy.decide(
        policy: adaptivePolicy, axIsInsufficient: false, goalRequestsVisual: false,
        hasScreenPermission: true, isSensitiveContext: false, isTargetExcluded: false,
        hasVisionModel: true, hasRemoteConsent: true)
        == .accessibilityOnly(reason: "Adaptive mode kept Accessibility because controls are readable."))
    // Denied permission on canvas asks user with AX fallback.
    if case .askUser(_, let fallback) = VisualAdaptationPolicy.decide(
      policy: adaptivePolicy, axIsInsufficient: true, goalRequestsVisual: false,
      hasScreenPermission: false, isSensitiveContext: false, isTargetExcluded: false,
      hasVisionModel: true, hasRemoteConsent: true)
    {
      expect(fallback == true)
    } else { fatalError("Expected askUser when canvas + permission denied") }
  }

  func agentLoopTearsDownAndKeepsActionPolicyWithVisualHook() async throws {
    let model = visionSelection(provider: .go, modelID: "vision-pro", supportsImageInput: true)
    let consent = VisualConsentStore()
    let screen = ScreenState(
      app: "Brave Browser", window: "Canvas", isBrowser: true,
      lines: [
        .control(ScreenControl(id: 1, kind: .field, label: "Password", value: "secret", isSecure: true))
      ])
    let world = FixtureWorld(screen)
    let brain = RecordingVisualBrain(
      selection: model,
      replies: [
        #"{"do":"type","id":1,"text":"guess","submit":true}"#,
        #"{"do":"answer","text":"Stopped safely."}"#,
      ])
    let hook = FakeCaptureHook(outcome: .none)
    let loop = AgentLoop(world: world)
    loop.captureHook = hook
    loop.approvals = { Approvals(everyday: false, serious: false) }
    loop.start(goal: "Check the canvas", granted: ["Brave Browser"], brain: brain)
    let taskID = loop.activeTaskID
    let frame = sampleFrame(appName: "Brave Browser", taskID: taskID)
    consent.grantOnce(frame: frame, selection: model, taskID: taskID)
    guard case .success(let auth) = VisualUploadGate.authorize(
      frame: frame, policy: CapturePolicy(mode: .screenshot), selection: model,
      consentStore: consent, activeTaskID: taskID, allowedTargetApps: ["Brave Browser"])
    else { fatalError("Expected authorized frame") }
    hook.outcomes = [.attached(auth, note: "Authorized still capture.")]
    for _ in 0..<200 {
      if !loop.state.isActive { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    expect(world.performed.isEmpty)
    expect(loop.state == .finished("Stopped safely."))
    expect(await brain.visualCalls == 2)
    expect(hook.confirmCalls == 2)
    expect(hook.endCalls.contains { $0.taskID == taskID })
  }

  func agentLoopVisualConsentPreventsBypassLoopAndGoalPollution() async throws {
    let model = visionSelection(provider: .go, modelID: "vision-pro", supportsImageInput: true)
    let screen = ScreenState(
      app: "Brave Browser", window: "Chart", isBrowser: true,
      lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))]
    )

    // 1. Decline resolves once, continues AX-only without re-prompting, and does not pollute goal.
    let declineReqID = UUID()
    let declineWorld = FixtureWorld(screen)
    let declineBrain = RecordingVisualBrain(
      selection: model,
      replies: [
        #"{"do":"wait"}"#,
        #"{"do":"answer","text":"Continued AX-only."}"#,
      ]
    )
    let declineHook = FakeCaptureHook(outcomes: [
      .requestConsent(id: declineReqID, prompt: "Approve sending preview?"),
      .requestConsent(id: UUID(), prompt: "Should not re-prompt"),
    ])
    let declineLoop = AgentLoop(world: declineWorld)
    declineLoop.captureHook = declineHook
    declineLoop.start(goal: "Summarize the chart", granted: ["Brave Browser"], brain: declineBrain)
    for _ in 0..<200 {
      if declineLoop.pendingVisualConsentID != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    expect(declineLoop.pendingVisualConsentID == declineReqID)
    // Wrong request ID and plain typed replies cannot resolve or bypass consent.
    expect(!declineLoop.resolveVisualConsent(id: UUID(), approved: true))
    declineLoop.answer("approved")
    declineLoop.answer("send once")
    declineLoop.answer("allow")
    expect(declineLoop.pendingVisualConsentID == declineReqID)
    // Denying once resolves pending request; second call returns false.
    expect(declineLoop.resolveVisualConsent(id: declineReqID, approved: false))
    expect(!declineLoop.resolveVisualConsent(id: declineReqID, approved: true))
    for _ in 0..<200 {
      if !declineLoop.state.isActive { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    expect(declineLoop.state == .finished("Continued AX-only."))
    expect(await declineBrain.visualCalls == 0)
    expect(await declineBrain.textCalls == 2)
    expect(declineHook.declinedTaskIDs == [declineLoop.activeTaskID])
    for prompt in await declineBrain.prompts {
      expect(!prompt.contains("Approve sending preview?"))
      expect(!prompt.contains("User's answer"))
      expect(!prompt.contains("approved"))
    }

    // 2. Approval retries once and attaches authorized frame; still fails closed if confirmUploadStillAllowed is false.
    let approveReqID = UUID()
    let consent = VisualConsentStore()
    let approveWorld = FixtureWorld(screen)
    let approveBrain = RecordingVisualBrain(
      selection: model,
      replies: [#"{"do":"answer","text":"Saw frame."}"#]
    )
    let approveHook = FakeCaptureHook(outcome: .none)
    let approveLoop = AgentLoop(world: approveWorld)
    approveLoop.captureHook = approveHook
    approveLoop.start(goal: "Check chart", granted: ["Brave Browser"], brain: approveBrain)
    let approveTaskID = approveLoop.activeTaskID
    let frame = sampleFrame(appName: "Brave Browser", taskID: approveTaskID)
    consent.grantOnce(frame: frame, selection: model, taskID: approveTaskID)
    guard case .success(let auth) = VisualUploadGate.authorize(
      frame: frame, policy: CapturePolicy(mode: .screenshot), selection: model,
      consentStore: consent, activeTaskID: approveTaskID, allowedTargetApps: ["Brave Browser"])
    else { fatalError("Expected auth") }
    approveHook.outcomes = [
      .requestConsent(id: approveReqID, prompt: "Approve sending chart?"),
      .attached(auth, note: "Approved preview."),
    ]
    for _ in 0..<200 {
      if approveLoop.pendingVisualConsentID != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    expect(approveLoop.resolveVisualConsent(id: approveReqID, approved: true))
    for _ in 0..<200 {
      if !approveLoop.state.isActive { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    expect(approveLoop.state == .finished("Saw frame."))
    expect(await approveBrain.visualCalls == 1)
    expect(approveHook.calls == 2)
    for prompt in await approveBrain.prompts {
      expect(!prompt.contains("Approve sending chart?"))
    }

    // 3. Pre-upload revocation drops image and sends text-only turn.
    let revokedWorld = FixtureWorld(screen)
    let revokedBrain = RecordingVisualBrain(
      selection: model,
      replies: [#"{"do":"answer","text":"Fallback text."}"#]
    )
    let revokedHook = FakeCaptureHook(outcome: .attached(auth, note: "Should be revoked"))
    revokedHook.allowConfirmUpload = false
    let revokedLoop = AgentLoop(world: revokedWorld)
    revokedLoop.captureHook = revokedHook
    revokedLoop.start(goal: "Check chart", granted: ["Brave Browser"], brain: revokedBrain)
    for _ in 0..<200 {
      if !revokedLoop.state.isActive { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    expect(revokedLoop.state == .finished("Fallback text."))
    expect(await revokedBrain.visualCalls == 0)
    expect(await revokedBrain.textCalls == 1)

    // 4. Legacy .askUser from hook cannot bypass consent via plain text "approved" and does not re-prompt.
    let legacyWorld = FixtureWorld(screen)
    let legacyBrain = RecordingVisualBrain(
      selection: model,
      replies: [#"{"do":"wait"}"#, #"{"do":"answer","text":"Done AX-only."}"#]
    )
    let legacyHook = FakeCaptureHook(outcomes: [
      .askUser("Approve sending preview?"),
      .askUser("Should not re-prompt"),
    ])
    let legacyLoop = AgentLoop(world: legacyWorld)
    legacyLoop.captureHook = legacyHook
    legacyLoop.start(goal: "Read chart", granted: ["Brave Browser"], brain: legacyBrain)
    for _ in 0..<200 {
      if case .asking = legacyLoop.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    legacyLoop.answer("approved")
    for _ in 0..<200 {
      if !legacyLoop.state.isActive { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    expect(legacyLoop.state == .finished("Done AX-only."))
    expect(await legacyBrain.visualCalls == 0)
    expect(await legacyBrain.textCalls == 2)
    for prompt in await legacyBrain.prompts {
      expect(!prompt.contains("Approve sending preview?"))
      expect(!prompt.contains("User's answer"))
    }
  }

  func capturePolicyModesGateLiveAndLocalReplaySafely() throws {
    expect(!ObservationMode.accessibility.usesScreenCapture)
    expect(ObservationMode.screenshot.usesScreenCapture)
    expect(ObservationMode.live.usesScreenCapture)
    expect(ObservationMode.adaptive.usesScreenCapture)
    expect(!ObservationMode.screenshot.streamsLive)
    expect(ObservationMode.live.streamsLive)
    expect(ObservationMode.adaptive.streamsLive)
    expect(!ObservationMode.accessibility.streamsLive)

    expect(ObservationMode.live.requiresContinuousStream)
    expect(!ObservationMode.adaptive.requiresContinuousStream)
    expect(!ObservationMode.screenshot.requiresContinuousStream)
    expect(!ObservationMode.accessibility.requiresContinuousStream)

    expect(ObservationMode.screenshot.allowsStillCapture)
    expect(ObservationMode.adaptive.allowsStillCapture)
    expect(!ObservationMode.live.allowsStillCapture)
    expect(!ObservationMode.accessibility.allowsStillCapture)

    expect(ObservationMode.live.allowsLiveStream)
    expect(ObservationMode.adaptive.allowsLiveStream)
    expect(!ObservationMode.screenshot.allowsLiveStream)
    expect(!ObservationMode.accessibility.allowsLiveStream)

    expect(ObservationMode.live.allowsLocalReplayRecording)
    expect(ObservationMode.adaptive.allowsLocalReplayRecording)
    expect(!ObservationMode.screenshot.allowsLocalReplayRecording)
    expect(!ObservationMode.accessibility.allowsLocalReplayRecording)

    let decoded = try JSONDecoder().decode(CapturePolicy.self, from: Data("{}".utf8))
    expect(decoded.liveWarmupTimeoutSeconds == 5.0)
    expect(decoded.liveRetryBackoffSeconds == 3.0)
    expect(decoded.capturesAudio == false)
    expect(decoded.allowsVideoUpload == false)
    expect(decoded.allowsUnseenFrameUpload == false)

    let custom = CapturePolicy(
      mode: .live,
      localReplayRecordingEnabled: true,
      liveWarmupTimeoutSeconds: 7.5,
      liveRetryBackoffSeconds: 4.25
    )
    let roundTrip = try JSONDecoder().decode(CapturePolicy.self, from: JSONEncoder().encode(custom))
    expect(roundTrip == custom)
    expect(roundTrip.effectiveLocalReplayRecordingEnabled)
    expect(roundTrip.capturesAudio == false)
    expect(roundTrip.allowsVideoUpload == false)
    expect(roundTrip.allowsUnseenFrameUpload == false)

    let clamped = CapturePolicy(
      mode: .live,
      liveWarmupTimeoutSeconds: 0,
      liveRetryBackoffSeconds: 99
    )
    expect(clamped.liveWarmupTimeoutSeconds == 1.0)
    expect(clamped.liveRetryBackoffSeconds == 60.0)
    expect(CapturePolicy(mode: .accessibility, localReplayRecordingEnabled: true).effectiveLocalReplayRecordingEnabled == false)
    expect(CapturePolicy(mode: .screenshot, localReplayRecordingEnabled: true).effectiveLocalReplayRecordingEnabled == false)
    expect(CapturePolicy(mode: .live, localReplayRecordingEnabled: true).effectiveLocalReplayRecordingEnabled)
    expect(CapturePolicy(mode: .adaptive, localReplayRecordingEnabled: true).effectiveLocalReplayRecordingEnabled)
    expect(CapturePolicy(mode: .live, localReplayRecordingEnabled: false).effectiveLocalReplayRecordingEnabled == false)

    expect(LiveObservationRouter.shouldStartContinuousStream(for: CapturePolicy(mode: .live)))
    expect(
      LiveObservationRouter.shouldStartContinuousStream(
        for: CapturePolicy(mode: .live, localReplayRecordingEnabled: false)
      )
    )
    expect(!LiveObservationRouter.shouldStartContinuousStream(for: CapturePolicy(mode: .adaptive)))
    expect(
      LiveObservationRouter.shouldStartContinuousStream(
        for: CapturePolicy(mode: .adaptive, localReplayRecordingEnabled: true)
      )
    )
    expect(
      !LiveObservationRouter.shouldStartContinuousStream(
        for: CapturePolicy(mode: .screenshot, localReplayRecordingEnabled: true)
      )
    )
    expect(
      !LiveObservationRouter.shouldStartContinuousStream(
        for: CapturePolicy(mode: .accessibility, localReplayRecordingEnabled: true)
      )
    )

    let base = CapturePolicy(mode: .live)
    expect(!base.requiresLiveStreamRestart(comparedTo: base))
    var changed = base
    changed.mode = .adaptive
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.target = .application(bundleID: "com.apple.Notes", appName: "Notes")
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.exclusions.toggleExcludedWindowID(404)
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.localReplayRecordingEnabled = true
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.sampleIntervalSeconds = 2.0
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.changeThreshold = 0.1
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.maxBufferedFrames = 4
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.maxImageDimension = 1024
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.imageDetail = .high
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.liveWarmupTimeoutSeconds = 12
    expect(changed.requiresLiveStreamRestart(comparedTo: base))
    changed = base
    changed.maxFrameAgeSeconds = 60
    changed.liveRetryBackoffSeconds = 10
    expect(!changed.requiresLiveStreamRestart(comparedTo: base))
  }

  func changeDetectorRejectsStaleAndOutOfOrderFrames() {
    var detector = FrameChangeDetector(threshold: 0.05, minimumIntervalSeconds: 1.5)
    let flatA = VisualFrameSignature(width: 4, height: 4, luma: Array(repeating: 100, count: 16))!
    let flatB = VisualFrameSignature(width: 4, height: 4, luma: Array(repeating: 180, count: 16))!

    let initial = detector.evaluate(signature: flatA, at: 10.0)
    expect(initial.shouldSample && initial.decision == .initialFrame)
    expect(detector.lastEvaluatedAt == 10.0 && detector.lastDelta == 1.0)

    let stale = detector.evaluate(signature: flatB, at: 9.5)
    expect(!stale.shouldSample && stale.decision == .staleTimestamp && stale.delta == 0)
    expect(detector.skippedStaleCount == 1)
    expect(detector.lastSampledAt == 10.0 && detector.lastSampledSignature == flatA)

    let cooldown = detector.evaluate(signature: flatB, at: 10.5)
    expect(!cooldown.shouldSample && cooldown.decision == .cooldownActive)
    expect(detector.lastEvaluatedAt == 10.5)

    let backwards = detector.evaluate(signature: flatB, at: 10.25)
    expect(!backwards.shouldSample && backwards.decision == .staleTimestamp)
    expect(detector.skippedStaleCount == 2)
    expect(detector.lastEvaluatedAt == 10.5)

    let changed = detector.evaluate(signature: flatB, at: 12.0)
    expect(changed.shouldSample && changed.decision == .significantChange)
    expect(changed.delta > 0.3 && detector.lastDelta == changed.delta)
    expect(detector.sampledCount == 2)

    let tiny = VisualFrameSignature(width: 4, height: 4, luma: Array(repeating: 181, count: 16))!
    let idle = detector.evaluate(signature: tiny, at: 13.6)
    expect(!idle.shouldSample && idle.decision == .unchanged)
    expect(detector.skippedIdleCount == 1)
    expect(detector.lastDelta > 0 && detector.lastDelta < 0.05)

    let invalid = detector.evaluate(signature: nil, at: 15.0)
    expect(!invalid.shouldSample && invalid.decision == .invalidSignature)

    detector.reset()
    expect(detector.lastSampledSignature == nil && detector.lastSampledAt == nil)
    expect(detector.lastEvaluatedAt == nil && detector.lastDelta == 0)
    expect(detector.sampledCount == 0 && detector.skippedIdleCount == 0)
    expect(detector.skippedCooldownCount == 0 && detector.skippedStaleCount == 0)
  }

  func boundedBufferDropsStaleFramesInsteadOfResurrectingThem() {
    let now = Date()
    let taskID = UUID()
    let fresh = sampleFrame(capturedAt: now, source: .liveSample, taskID: taskID)
    let stale = sampleFrame(capturedAt: now.addingTimeInterval(-120), source: .liveSample, taskID: taskID)

    var buffer = BoundedFrameBuffer<CapturedFrame>(capacity: 2)
    buffer.append(stale)
    buffer.append(fresh)
    let taken = buffer.takeLatestIfValid {
      LiveObservationRouter.isFresh($0, maxAge: 30, now: now)
    }
    expect(taken == fresh)
    expect(buffer.isEmpty)
    expect(buffer.droppedStaleCount == 0)

    buffer.append(stale)
    expect(
      buffer.takeLatestIfValid {
        LiveObservationRouter.isFresh($0, maxAge: 30, now: now)
      } == nil
    )
    expect(buffer.isEmpty && buffer.droppedStaleCount == 1)

    buffer.append(stale)
    buffer.append(stale)
    expect(buffer.takeLatestIfValid { _ in false } == nil)
    expect(buffer.droppedStaleCount == 3)

    var small = BoundedFrameBuffer<Int>(capacity: 1)
    small.append(1)
    small.append(2)
    expect(small.count == 1 && small.latest == 2 && small.droppedCount == 1)
  }

  private func targetSnapshot() -> ActiveCaptureTarget {
    ActiveCaptureTarget(
      appName: "Brave Browser",
      bundleID: "com.brave.Browser",
      pid: 100,
      windowTitle: "Docs",
      windowID: 101,
      scopeKey: "window:101:com.brave.browser"
    )
  }

  func liveRouterNeverFallsBackToStillAndExplainsFallbacks() {
    let taskID = UUID()
    let now = Date()
    let policy = CapturePolicy(mode: .live)
    let target = targetSnapshot()
    let liveFrame = sampleFrame(capturedAt: now, source: .liveSample, taskID: taskID)
    let stillFrame = sampleFrame(capturedAt: now, source: .still, taskID: taskID)

    let states: [LiveStreamState] = [
      .idle,
      .warming(target: "Brave Browser", startedAt: now, reason: "Connecting"),
      .active(target: "Brave Browser", sampledFrames: 2, droppedIdleFrames: 5, lastSampledAt: now),
      .suspended(target: "Brave Browser", reason: "Occluded"),
      .unavailable(reason: "Permission off"),
      .pausedSensitive(reason: "Secure input active"),
    ]
    for state in states {
      let plan = LiveObservationRouter.decideAcquisition(
        policy: policy,
        preferredSource: .still,
        liveStreamState: state,
        bufferedLiveFrame: nil,
        currentTarget: target,
        sessionPID: 100,
        taskID: taskID,
        allowedApps: ["Brave Browser"],
        isSensitiveContext: false,
        isTargetExcluded: false,
        now: now
      )
      switch plan {
      case .fallbackToAccessibility(let reason):
        if state.isPausedSensitive {
          expect(reason == "Secure input active")
        } else {
          expect(reason.contains("Accessibility"))
        }
      case .captureStill:
        fatalError("Live mode must never fall back to still screenshot capture")
      case .useLiveFrame:
        fatalError("No live frame was buffered")
      }
    }

    let usePlan = LiveObservationRouter.decideAcquisition(
      policy: policy,
      preferredSource: .liveSample,
      liveStreamState: .active(
        target: "Brave Browser", sampledFrames: 1, droppedIdleFrames: 0, lastSampledAt: now
      ),
      bufferedLiveFrame: liveFrame,
      currentTarget: target,
      sessionPID: 100,
      taskID: taskID,
      allowedApps: ["Brave Browser"],
      isSensitiveContext: false,
      isTargetExcluded: false,
      now: now
    )
    if case .useLiveFrame(let frame, let note) = usePlan {
      expect(frame == liveFrame)
      expect(!note.isEmpty)
    } else {
      fatalError("Expected eligible live frame to be used")
    }

    let wrongSourcePlan = LiveObservationRouter.decideAcquisition(
      policy: policy,
      preferredSource: .liveSample,
      liveStreamState: .active(
        target: "Brave Browser", sampledFrames: 1, droppedIdleFrames: 0, lastSampledAt: now
      ),
      bufferedLiveFrame: stillFrame,
      currentTarget: target,
      sessionPID: 100,
      taskID: taskID,
      allowedApps: ["Brave Browser"],
      isSensitiveContext: false,
      isTargetExcluded: false,
      now: now
    )
    if case .fallbackToAccessibility = wrongSourcePlan {
      // Expected: Live rejects a still frame and never captures a replacement still.
    } else {
      fatalError("Live must ignore still frames and fall back to Accessibility")
    }

    let sensitivePlan = LiveObservationRouter.decideAcquisition(
      policy: policy,
      preferredSource: .liveSample,
      liveStreamState: .active(
        target: "Brave Browser", sampledFrames: 1, droppedIdleFrames: 0, lastSampledAt: now
      ),
      bufferedLiveFrame: liveFrame,
      currentTarget: target,
      sessionPID: 100,
      taskID: taskID,
      allowedApps: ["Brave Browser"],
      isSensitiveContext: true,
      isTargetExcluded: false,
      now: now
    )
    if case .fallbackToAccessibility(let reason) = sensitivePlan {
      expect(reason.contains("Secure input"))
    } else {
      fatalError("Sensitive context must block live frames")
    }

    let excludedPlan = LiveObservationRouter.decideAcquisition(
      policy: policy,
      preferredSource: .liveSample,
      liveStreamState: .active(
        target: "Brave Browser", sampledFrames: 1, droppedIdleFrames: 0, lastSampledAt: now
      ),
      bufferedLiveFrame: liveFrame,
      currentTarget: target,
      sessionPID: 100,
      taskID: taskID,
      allowedApps: ["Brave Browser"],
      isSensitiveContext: false,
      isTargetExcluded: true,
      now: now
    )
    if case .fallbackToAccessibility(let reason) = excludedPlan {
      expect(reason.contains("excluded"))
    } else {
      fatalError("Excluded target must block live frames")
    }
  }

  func liveStreamStatesAndStatusMappingsAreExplicit() {
    let now = Date()
    let idle = LiveStreamState.idle
    let warming = LiveStreamState.warming(
      target: "Brave Browser", startedAt: now, reason: "Connecting"
    )
    let active = LiveStreamState.active(
      target: "Brave Browser", sampledFrames: 3, droppedIdleFrames: 7, lastSampledAt: now
    )
    let suspended = LiveStreamState.suspended(target: "Brave Browser", reason: "Occluded")
    let unavailable = LiveStreamState.unavailable(reason: "Permission off")
    let paused = LiveStreamState.pausedSensitive(reason: "Secure input active")

    expect(!idle.isWarming && !idle.isActive && !idle.isFallbackToAX)
    expect(warming.isWarming && warming.isFallbackToAX && !warming.isActive)
    expect(active.isActive && !active.isFallbackToAX)
    expect(suspended.isSuspended && suspended.isFallbackToAX)
    expect(unavailable.isUnavailable && unavailable.isFallbackToAX)
    expect(paused.isPausedSensitive && paused.isFallbackToAX)

    expect(warming.summary.contains("warming"))
    expect(warming.summary.contains("Accessibility fallback"))
    expect(active.summary.contains("3 sampled"))
    expect(suspended.summary.contains("suspended"))
    expect(suspended.summary.contains("Accessibility fallback"))
    expect(unavailable.summary.contains("unavailable"))
    expect(unavailable.summary.contains("Accessibility fallback"))
    expect(paused.summary == "Secure input active")

    expect(
      LiveObservationRouter.captureStatus(
        for: idle, mode: .accessibility, targetLabel: "Brave Browser",
        isRecording: false, recordingSeconds: 0
      ) == .accessibilityOnly
    )
    if case .armed(let mode, let target) = LiveObservationRouter.captureStatus(
      for: idle, mode: .live, targetLabel: "Brave Browser", isRecording: false, recordingSeconds: 0
    ) {
      expect(mode == .live && target == "Brave Browser")
    } else {
      fatalError("Idle live state should map to armed")
    }
    if case .live(let target, let sampled, let skipped, let recording, let seconds) =
      LiveObservationRouter.captureStatus(
        for: warming, mode: .live, targetLabel: "Brave Browser",
        isRecording: false, recordingSeconds: 0
      )
    {
      expect(target.contains("warming"))
      expect(target.contains("Accessibility fallback"))
      expect(sampled == 0 && skipped == 0 && !recording && seconds == 0)
    } else {
      fatalError("Warming should map to live status with explicit warming/fallback text")
    }
    if case .live(let target, let sampled, let skipped, let recording, let seconds) =
      LiveObservationRouter.captureStatus(
        for: active, mode: .live, targetLabel: "Brave Browser",
        isRecording: true, recordingSeconds: 12
      )
    {
      expect(target == "Brave Browser")
      expect(sampled == 3 && skipped == 7 && recording && seconds == 12)
    } else {
      fatalError("Active state should map to live status")
    }
    if case .pausedSensitive(let reason) = LiveObservationRouter.captureStatus(
      for: suspended, mode: .live, targetLabel: "Brave Browser",
      isRecording: false, recordingSeconds: 0
    ) {
      expect(reason.contains("suspended") && reason.contains("Accessibility fallback"))
    } else {
      fatalError("Suspended state should map to paused status with AX fallback")
    }
    if case .failed(let reason) = LiveObservationRouter.captureStatus(
      for: unavailable, mode: .live, targetLabel: "Brave Browser",
      isRecording: false, recordingSeconds: 0
    ) {
      expect(reason.contains("Live unavailable") && reason.contains("Accessibility fallback"))
    } else {
      fatalError("Unavailable state should map to failed status with AX fallback")
    }
    expect(
      LiveObservationRouter.captureStatus(
        for: paused, mode: .live, targetLabel: "Brave Browser",
        isRecording: false, recordingSeconds: 0
      ) == .pausedSensitive(reason: "Secure input active")
    )
  }

  func liveFrameEligibilityEnforcesFreshnessTargetsAndExclusions() {
    let taskID = UUID()
    let now = Date()
    let policy = CapturePolicy(mode: .live)
    let target = targetSnapshot()
    let allowed: Set<String> = ["Brave Browser", "Notes"]
    let valid = sampleFrame(capturedAt: now, source: .liveSample, taskID: taskID)

    func eligible(
      _ frame: CapturedFrame,
      policy: CapturePolicy = policy,
      currentTarget: ActiveCaptureTarget? = target,
      sessionPID: Int32? = 100,
      taskID expectedTaskID: UUID? = nil,
      allowedApps: Set<String> = allowed,
      expectedSource: CaptureFrameSource? = .liveSample,
      at date: Date = now
    ) -> Bool {
      LiveObservationRouter.isFrameEligible(
        frame,
        expectedSource: expectedSource,
        policy: policy,
        currentTarget: currentTarget,
        sessionPID: sessionPID,
        taskID: expectedTaskID ?? taskID,
        allowedApps: allowedApps,
        now: date
      )
    }

    expect(eligible(valid))
    expect(!eligible(sampleFrame(capturedAt: now.addingTimeInterval(-31), source: .liveSample, taskID: taskID)))
    expect(!eligible(sampleFrame(capturedAt: now.addingTimeInterval(6), source: .liveSample, taskID: taskID)))
    expect(eligible(sampleFrame(capturedAt: now.addingTimeInterval(4), source: .liveSample, taskID: taskID)))
    expect(!eligible(sampleFrame(capturedAt: now, source: .still, taskID: taskID)))
    expect(eligible(sampleFrame(capturedAt: now, source: .liveSample, taskID: taskID), expectedSource: nil))
    expect(!eligible(sampleFrame(capturedAt: now, source: .liveSample, isSensitive: true, taskID: taskID)))
    expect(!eligible(sampleFrame(capturedAt: now, source: .liveSample, targetApproved: false, taskID: taskID)))
    expect(!eligible(sampleFrame(capturedAt: now, source: .liveSample, taskID: UUID())))
    expect(!eligible(sampleFrame(capturedAt: now, source: .liveSample, taskID: nil)))
    expect(!eligible(valid, allowedApps: ["Notes"]))
    expect(!eligible(valid, sessionPID: 101))
    expect(
      !eligible(
        sampleFrame(
          capturedAt: now, source: .liveSample, windowID: 202,
          scopeKey: "window:202:com.brave.browser", taskID: taskID
        )
      )
    )
    expect(
      !eligible(
        sampleFrame(
          capturedAt: now, source: .liveSample, appName: "Notes",
          bundleID: "com.apple.Notes", windowID: 202, scopeKey: "window:202:com.apple.notes",
          taskID: taskID
        )
      )
    )

    var excludedWindowPolicy = policy
    excludedWindowPolicy.exclusions.toggleExcludedWindowID(101)
    expect(!eligible(valid, policy: excludedWindowPolicy))

    var excludedAppPolicy = policy
    excludedAppPolicy.exclusions.toggleExcludedBundleID("com.brave.Browser")
    expect(!eligible(valid, policy: excludedAppPolicy))

    // Permitted target transitions accept only frames matching the new bound target.
    let nextTarget = ActiveCaptureTarget(
      appName: "Notes",
      bundleID: "com.apple.Notes",
      pid: 200,
      windowTitle: "Draft",
      windowID: 202,
      scopeKey: "window:202:com.apple.notes"
    )
    let newFrame = sampleFrame(
      capturedAt: now, source: .liveSample, appName: "Notes", bundleID: "com.apple.Notes",
      windowID: 202, scopeKey: "window:202:com.apple.notes", taskID: taskID
    )
    expect(!eligible(valid, currentTarget: nextTarget, sessionPID: 200))
    expect(eligible(newFrame, currentTarget: nextTarget, sessionPID: 200))

    // Explicit fixed-window targets bind by window ID and scope even across foreground changes.
    let fixedWindow = CaptureTargetSelection.window(
      windowID: 555, appName: "Notes", bundleID: "com.apple.Notes", title: "Draft"
    )
    let fixedPolicy = CapturePolicy(mode: .live, target: fixedWindow)
    let fixedFrame = sampleFrame(
      capturedAt: now, source: .liveSample, appName: "Notes", bundleID: "com.apple.Notes",
      windowID: 555, scopeKey: fixedWindow.scopeKey, taskID: taskID
    )
    expect(
      LiveObservationRouter.isFrameEligible(
        fixedFrame,
        expectedSource: .liveSample,
        policy: fixedPolicy,
        currentTarget: nil,
        sessionPID: 200,
        taskID: taskID,
        allowedApps: [],
        now: now
      )
    )
    expect(
      !LiveObservationRouter.isFrameEligible(
        valid,
        expectedSource: .liveSample,
        policy: fixedPolicy,
        currentTarget: nil,
        sessionPID: 200,
        taskID: taskID,
        allowedApps: [],
        now: now
      )
    )
  }

  func adaptiveAndScreenshotAcquisitionKeepOwnFallbacks() {
    let taskID = UUID()
    let now = Date()
    let target = targetSnapshot()
    let liveFrame = sampleFrame(capturedAt: now, source: .liveSample, taskID: taskID)
    let activeState = LiveStreamState.active(
      target: "Brave Browser", sampledFrames: 1, droppedIdleFrames: 0, lastSampledAt: now
    )
    let warmingState = LiveStreamState.warming(
      target: "Brave Browser", startedAt: now, reason: "Connecting"
    )

    func plan(
      policy: CapturePolicy,
      preferredSource: CaptureFrameSource,
      state: LiveStreamState,
      frame: CapturedFrame? = nil
    ) -> FrameAcquisitionPlan {
      LiveObservationRouter.decideAcquisition(
        policy: policy,
        preferredSource: preferredSource,
        liveStreamState: state,
        bufferedLiveFrame: frame,
        currentTarget: target,
        sessionPID: 100,
        taskID: taskID,
        allowedApps: ["Brave Browser"],
        isSensitiveContext: false,
        isTargetExcluded: false,
        now: now
      )
    }

    let screenshotPolicy = CapturePolicy(mode: .screenshot, localReplayRecordingEnabled: true)
    expect(!LiveObservationRouter.shouldStartContinuousStream(for: screenshotPolicy))
    if case .captureStill(let note) = plan(
      policy: screenshotPolicy,
      preferredSource: .liveSample,
      state: activeState,
      frame: liveFrame
    ) {
      expect(!note.isEmpty)
    } else {
      fatalError("Screenshot mode must always request on-demand still capture")
    }

    let adaptivePolicy = CapturePolicy(mode: .adaptive)
    expect(!LiveObservationRouter.shouldStartContinuousStream(for: adaptivePolicy))
    if case .captureStill(_) = plan(
      policy: adaptivePolicy, preferredSource: .still, state: .idle
    ) {} else {
      fatalError("Adaptive AX-insufficient path must still capture on demand")
    }
    if case .captureStill(_) = plan(
      policy: adaptivePolicy, preferredSource: .liveSample, state: .idle
    ) {} else {
      fatalError("Adaptive without a live stream must still capture on demand")
    }

    let adaptiveReplay = CapturePolicy(mode: .adaptive, localReplayRecordingEnabled: true)
    expect(LiveObservationRouter.shouldStartContinuousStream(for: adaptiveReplay))
    if case .useLiveFrame(let frame, let note) = plan(
      policy: adaptiveReplay,
      preferredSource: .liveSample,
      state: activeState,
      frame: liveFrame
    ) {
      expect(frame == liveFrame && !note.isEmpty)
    } else {
      fatalError("Adaptive replay should reuse eligible fresh live samples")
    }
    if case .captureStill(_) = plan(
      policy: adaptiveReplay,
      preferredSource: .still,
      state: warmingState
    ) {} else {
      fatalError("Adaptive still capture must remain available while live replay is warming")
    }
    if case .captureStill(_) = plan(
      policy: adaptiveReplay,
      preferredSource: .liveSample,
      state: warmingState
    ) {} else {
      fatalError("Adaptive must retain its on-demand still fallback while live replay is warming")
    }
    if case .fallbackToAccessibility(let reason) = plan(
      policy: adaptiveReplay,
      preferredSource: .liveSample,
      state: .pausedSensitive(reason: "Secure input active")
    ) {
      expect(reason.contains("Secure input"))
    } else {
      fatalError("Sensitive pause must always fall back to Accessibility")
    }

    if case .fallbackToAccessibility(let reason) = plan(
      policy: CapturePolicy(mode: .accessibility), preferredSource: .still, state: .idle
    ) {
      expect(reason.contains("Accessibility"))
    } else {
      fatalError("Accessibility mode must never capture")
    }
  }

  func liveWarmupTimeoutBackoffAndFreshnessMathWork() {
    let now = Date()
    let livePolicy = CapturePolicy(mode: .live)
    expect(LiveObservationRouter.canRetryStart(lastFailureAt: nil, policy: livePolicy, now: now))
    expect(
      !LiveObservationRouter.canRetryStart(
        lastFailureAt: now, policy: livePolicy, now: now.addingTimeInterval(2.9)
      )
    )
    expect(
      LiveObservationRouter.canRetryStart(
        lastFailureAt: now, policy: livePolicy, now: now.addingTimeInterval(3.0)
      )
    )
    expect(
      !LiveObservationRouter.canRetryStart(
        lastFailureAt: now.addingTimeInterval(10), policy: livePolicy, now: now
      )
    )

    let warming = LiveStreamState.warming(
      target: "Brave Browser", startedAt: now, reason: "Connecting"
    )
    expect(
      !LiveObservationRouter.hasWarmupTimedOut(
        state: warming, timeoutSeconds: 5, now: now.addingTimeInterval(4.9)
      )
    )
    expect(
      LiveObservationRouter.hasWarmupTimedOut(
        state: warming, timeoutSeconds: 5, now: now.addingTimeInterval(5.0)
      )
    )
    expect(
      !LiveObservationRouter.hasWarmupTimedOut(
        state: .active(
          target: "Brave Browser", sampledFrames: 1, droppedIdleFrames: 0, lastSampledAt: now
        ),
        timeoutSeconds: 5,
        now: now.addingTimeInterval(100)
      )
    )

    let taskID = UUID()
    let fresh = sampleFrame(capturedAt: now, source: .liveSample, taskID: taskID)
    expect(LiveObservationRouter.isFresh(fresh, maxAge: 30, now: now))
    expect(LiveObservationRouter.isFresh(fresh, maxAge: 30, now: now.addingTimeInterval(30)))
    expect(!LiveObservationRouter.isFresh(fresh, maxAge: 30, now: now.addingTimeInterval(30.1)))
    expect(
      !LiveObservationRouter.isFresh(fresh, maxAge: 30, now: now.addingTimeInterval(-5.1))
    )
  }

  func all() async throws {
    try defaultsAreSafeAccessibilityOnly()
    exclusionsBlockOwnAndSensitiveApps()
    targetTrackerAndFrontWindowMatcherBehaveSafely()
    changeDetectorAndBoundedBufferWorkLocally()
    uploadGateEnforcesConsentVisionExclusionsAndNoVideo()
    try catalogParserDetectsVisionOnlyFromExplicitMetadata()
    try requestBuildersEmitProviderSpecificMultimodalShapes()
    replayLayoutAndAdaptationPolicyBehaveSafely()
    try capturePolicyModesGateLiveAndLocalReplaySafely()
    changeDetectorRejectsStaleAndOutOfOrderFrames()
    boundedBufferDropsStaleFramesInsteadOfResurrectingThem()
    liveRouterNeverFallsBackToStillAndExplainsFallbacks()
    liveStreamStatesAndStatusMappingsAreExplicit()
    liveFrameEligibilityEnforcesFreshnessTargetsAndExclusions()
    adaptiveAndScreenshotAcquisitionKeepOwnFallbacks()
    liveWarmupTimeoutBackoffAndFreshnessMathWork()
    try await agentLoopTearsDownAndKeepsActionPolicyWithVisualHook()
    try await agentLoopVisualConsentPreventsBypassLoopAndGoalPollution()
  }
}
