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
    capturedAt: Date = Date(),
    taskID: UUID? = nil
  ) -> CapturedFrame {
    CapturedFrame(
      id: id,
      capturedAt: capturedAt,
      source: .still,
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

  func all() async throws {
    try defaultsAreSafeAccessibilityOnly()
    exclusionsBlockOwnAndSensitiveApps()
    targetTrackerAndFrontWindowMatcherBehaveSafely()
    changeDetectorAndBoundedBufferWorkLocally()
    uploadGateEnforcesConsentVisionExclusionsAndNoVideo()
    try catalogParserDetectsVisionOnlyFromExplicitMetadata()
    try requestBuildersEmitProviderSpecificMultimodalShapes()
    replayLayoutAndAdaptationPolicyBehaveSafely()
    try await agentLoopTearsDownAndKeepsActionPolicyWithVisualHook()
    try await agentLoopVisualConsentPreventsBypassLoopAndGoalPollution()
  }
}
