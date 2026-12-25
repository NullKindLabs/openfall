import Foundation
import OpenfallCore
#if canImport(AppKit)
  import AppKit
#endif
#if canImport(ScreenCaptureKit)
  import ScreenCaptureKit
#endif

/// Coordinates observation mode, ScreenCaptureKit permissions, target selection, exclusions,
/// task-scoped live capture, optional local MP4 replay recording, consent preview, and teardown.
@MainActor @Observable final class ScreenCaptureController: VisualCaptureHook {
  private static let policyKey = "windwake.capture.policy.v1"

  var policy: CapturePolicy {
    didSet {
      guard policy != oldValue else { return }
      persistPolicy()
      if policy.mode == .accessibility {
        stateGeneration &+= 1
        consentGeneration &+= 1
        consentStore.revokeAll()
        clearPendingConsent(notifyDismissed: true)
        scheduleLiveSessionStop(reason: "Switched to Accessibility-only mode.", abortedForSensitivity: false)
        lastAuthorizedConsentGeneration = nil
        lastAuthorizedStateGeneration = nil
      } else if policy.mode == .screenshot && oldValue.mode.streamsLive {
        stateGeneration &+= 1
        scheduleLiveSessionStop(reason: "Switched to still Screenshot mode.", abortedForSensitivity: false)
        lastAuthorizedStateGeneration = nil
      } else if policy.target != oldValue.target {
        stateGeneration &+= 1
        consentGeneration &+= 1
        consentStore.revokeNonProviderConsent()
        clearPendingConsent(notifyDismissed: true)
        activeTarget = nil
        lastAuthorizedConsentGeneration = nil
        lastAuthorizedStateGeneration = nil
        if oldValue.mode.streamsLive {
          scheduleLiveSessionStop(reason: "Capture target changed.", abortedForSensitivity: false)
        }
      } else if policy.exclusions != oldValue.exclusions {
        stateGeneration &+= 1
        lastAuthorizedStateGeneration = nil
        if let frame = pendingPreviewFrame,
          policy.exclusions.isExcludedWindow(
            windowID: frame.targetWindowID,
            ownerName: frame.targetAppName,
            ownerBundleID: frame.targetBundleID
          )
        {
          clearPendingConsent(notifyDismissed: true)
        }
        scheduleLiveSessionStop(reason: "Capture exclusions changed.", abortedForSensitivity: false)
      } else if !policy.localReplayRecordingEnabled && oldValue.localReplayRecordingEnabled {
        stateGeneration &+= 1
        lastAuthorizedStateGeneration = nil
        scheduleLiveSessionStop(reason: "Local replay recording turned off.", abortedForSensitivity: false)
      }
      refreshConsentSummary()
      refreshStatus()
    }
  }

  private(set) var status: CaptureStatus = .accessibilityOnly
  private(set) var permissionGranted: Bool = false
  private(set) var availableDisplays: [CaptureDisplayOption] = []
  private(set) var availableApps: [CaptureAppOption] = []
  private(set) var availableWindows: [CaptureWindowOption] = []
  private(set) var pendingPreviewFrame: CapturedFrame?
  private(set) var pendingConsentReason: String?
  private(set) var pendingConsentSelection: ModelSelection?
  private(set) var pendingConsentTaskID: UUID?
  private(set) var pendingConsentRequestID: UUID?
  var showsConsentSheet = false
  private(set) var lastReplay: ScreenReplayRecord?
  private(set) var replays: [ScreenReplayRecord] = []
  private(set) var lastError: String?
  private(set) var consentSummary: String = "Remote visual upload off"
  var showsReplaySheet = false

  /// Privacy-center policy synced by `PrivacyController` (defaults are fail-closed even before sync).
  var privacyPolicy: PrivacyPolicy = .default {
    didSet {
      guard privacyPolicy != oldValue else { return }
      if privacyPolicy.capture != oldValue.capture {
        stateGeneration &+= 1
        consentGeneration &+= 1
        lastAuthorizedConsentGeneration = nil
        lastAuthorizedStateGeneration = nil
        clearPendingConsent(notifyDismissed: true)
        scheduleLiveSessionStop(reason: "Capture privacy settings changed.", abortedForSensitivity: false)
      }
      refreshStatus()
    }
  }

  @ObservationIgnored let consentStore = VisualConsentStore()
  @ObservationIgnored let replayStore: ScreenReplayStore
  @ObservationIgnored var currentSelection: () -> ModelSelection? = { nil }
  @ObservationIgnored var onStatusMessage: ((String) -> Void)?
  @ObservationIgnored var onConsentDismissed: ((UUID) -> Void)?
  @ObservationIgnored var onConsentResolved: ((UUID, Bool) -> Void)?
  @ObservationIgnored var onConsentSheetRequested: (() -> Void)?
  /// Platform power snapshot used for adaptive sampling and battery savings.
  @ObservationIgnored var powerStateProvider: () -> PowerState = { ScreenCaptureService.currentPowerState() }
  /// Called with redacted still frames for optional workspace screenshot history.
  @ObservationIgnored var onScreenshotRecorded: ((CapturedFrame, ScreenshotRedactionAttestation) -> Void)?
  /// Called when a local replay recording finishes.
  @ObservationIgnored var onReplayRecorded: ((ScreenReplayRecord) -> Void)?

  @ObservationIgnored private var activeTaskID: UUID?
  @ObservationIgnored private var activeTarget: ActiveCaptureTarget?
  @ObservationIgnored private var activeAllowedApps: Set<String> = []
  @ObservationIgnored private var declinedTaskIDs: Set<UUID> = []
  @ObservationIgnored private var stateGeneration: UInt64 = 0
  @ObservationIgnored private var consentGeneration: UInt64 = 0
  @ObservationIgnored private var pendingPreviewGeneration: UInt64?
  @ObservationIgnored private var lastAuthorizedConsentGeneration: UInt64?
  @ObservationIgnored private var lastAuthorizedStateGeneration: UInt64?
  @ObservationIgnored private var pendingStopTask: Task<Void, Never>?
  @ObservationIgnored private var pendingPreviewRedaction: ScreenshotRedactionAttestation?
  @ObservationIgnored private var terminateObserver: NSObjectProtocol?
  #if canImport(ScreenCaptureKit)
    @ObservationIgnored private var liveSession: LiveCaptureSession?
    @ObservationIgnored private var liveSessionID: UUID?
    @ObservationIgnored private let pickerBridge = ContentSharingPickerBridge()
  #endif

  init(replayStore: ScreenReplayStore = ScreenReplayStore()) {
    self.replayStore = replayStore
    self.policy = Self.loadPolicy()
    self.permissionGranted = ScreenCaptureService.preflightPermission()
    self.replays = replayStore.list()
    refreshConsentSummary()
    refreshStatus()
    #if canImport(AppKit)
      terminateObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification,
        object: nil,
        queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.emergencyStop(reason: "Windwake is quitting.") }
      }
    #endif
  }

  // MARK: Permissions & Targets

  func checkPermission() {
    let granted = ScreenCaptureService.preflightPermission()
    if granted != permissionGranted {
      permissionGranted = granted
      refreshStatus()
    }
  }

  func requestScreenRecordingPermission() {
    status = .requestingPermission
    let granted = ScreenCaptureService.requestPermission()
    permissionGranted = granted
    if !granted {
      lastError = "Screen Recording access was not granted. Accessibility mode remains available."
      status = .permissionDenied(lastError!)
      #if canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
          NSWorkspace.shared.open(url)
        }
      #endif
    } else {
      lastError = nil
      refreshStatus()
    }
  }

  func openScreenRecordingSettings() {
    #if canImport(AppKit)
      if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
        NSWorkspace.shared.open(url)
      }
    #endif
  }

  func refreshTargets() async {
    checkPermission()
    #if canImport(ScreenCaptureKit)
      guard permissionGranted else {
        status = .permissionDenied("Grant Screen Recording access to list capturable windows and displays.")
        return
      }
      do {
        let inventory = try await ScreenCaptureService.listTargets(
          exclusions: policy.exclusions, privacyPolicy: privacyPolicy)
        availableDisplays = inventory.displays
        availableApps = inventory.apps
        availableWindows = inventory.windows
        lastError = nil
        refreshStatus()
      } catch {
        lastError = error.localizedDescription
        status = .failed(error.localizedDescription)
      }
    #endif
  }

  func presentSystemPicker() {
    #if canImport(ScreenCaptureKit)
      guard policy.mode.usesScreenCapture else { return }
      pickerBridge.onPicked = { [weak self] in
        Task { @MainActor [weak self] in
          await self?.refreshTargets()
        }
      }
      pickerBridge.onCancelled = {}
      pickerBridge.onError = { [weak self] message in
        self?.lastError = message
        self?.status = .failed(message)
      }
      pickerBridge.present(exclusions: policy.exclusions)
    #endif
  }

  // MARK: Consent Management

  var canGrantOnceForPendingFrame: Bool {
    guard let frame = pendingPreviewFrame else { return false }
    guard let selection = pendingConsentSelection ?? currentSelection() else { return false }
    return isFrameEligibleForConsent(frame: frame, selection: selection, expectedTaskID: pendingConsentTaskID)
  }

  var canGrantForCurrentTask: Bool {
    guard let taskID = activeTaskID else { return false }
    guard let selection = pendingConsentSelection ?? currentSelection() else { return false }
    guard selection.model.isVerified && selection.model.capabilities.supportsImageInput else { return false }
    guard !ScreenCaptureService.isSecureInputActive() else { return false }
    if let frame = pendingPreviewFrame {
      return isFrameEligibleForConsent(frame: frame, selection: selection, expectedTaskID: taskID)
    }
    return true
  }

  @discardableResult
  func grantConsentOnceForPendingFrame() -> Bool {
    guard let frame = pendingPreviewFrame else { return false }
    guard let selection = pendingConsentSelection ?? currentSelection() else {
      lastError = "Select a vision-capable model before approving visual upload."
      clearPendingConsent(notifyDismissed: false)
      return false
    }
    let taskID = pendingConsentTaskID
    guard isFrameEligibleForConsent(frame: frame, selection: selection, expectedTaskID: taskID) else {
      lastError = "This preview is no longer eligible for upload. Capture a fresh preview if needed."
      clearPendingConsent(notifyDismissed: false)
      return false
    }
    consentStore.grantOnce(frame: frame, selection: selection, taskID: taskID)
    if let taskID { declinedTaskIDs.remove(taskID) }
    pendingConsentReason = nil
    pendingConsentRequestID = nil
    showsConsentSheet = false
    refreshConsentSummary()
    return true
  }

  @discardableResult
  func grantConsentForCurrentTask() -> Bool {
    guard let taskID = activeTaskID else {
      lastError = "Start a task with a vision-capable model before granting task-scoped visual consent."
      return false
    }
    guard let selection = pendingConsentSelection ?? currentSelection() else {
      lastError = "Select a provider and vision-capable model before granting task-scoped visual consent."
      return false
    }
    guard selection.model.isVerified && selection.model.capabilities.supportsImageInput else {
      lastError = "The selected model does not advertise verified image input in the catalog."
      return false
    }
    if let frame = pendingPreviewFrame,
      !isFrameEligibleForConsent(frame: frame, selection: selection, expectedTaskID: taskID)
    {
      lastError = "This preview is no longer eligible for task consent. Continue with Accessibility or capture a fresh preview."
      clearPendingConsent(notifyDismissed: false)
      return false
    }
    let scopeKey = pendingPreviewFrame?.targetScopeKey ?? activeTarget?.scopeKey ?? policy.target.scopeKey
    consentStore.grantForTask(taskID: taskID, selection: selection, targetScopeKey: scopeKey)
    declinedTaskIDs.remove(taskID)
    pendingConsentReason = nil
    pendingConsentRequestID = nil
    showsConsentSheet = false
    refreshConsentSummary()
    return true
  }

  func grantConsentForCurrentProviderModel() {
    guard let selection = currentSelection() else {
      lastError = "Select a provider and vision-capable model first."
      return
    }
    guard selection.model.isVerified && selection.model.capabilities.supportsImageInput else {
      lastError = "The selected model does not advertise verified image input in the catalog."
      return
    }
    consentStore.grantForProvider(selection: selection)
    let reqID = pendingConsentRequestID
    let pendingSelection = pendingConsentSelection
    if let reqID, let pendingSelection {
      if pendingSelection.account == selection.account && pendingSelection.modelID == selection.modelID {
        if let taskID = activeTaskID { declinedTaskIDs.remove(taskID) }
        pendingConsentReason = nil
        pendingConsentRequestID = nil
        showsConsentSheet = false
        refreshConsentSummary()
        onConsentResolved?(reqID, true)
        return
      }
      refreshConsentSummary()
      return
    }
    if let taskID = activeTaskID { declinedTaskIDs.remove(taskID) }
    pendingConsentReason = nil
    pendingConsentRequestID = nil
    showsConsentSheet = false
    refreshConsentSummary()
  }

  func dismissPendingPreview() {
    clearPendingConsent(notifyDismissed: true)
  }

  func revokeAllConsent() {
    consentGeneration &+= 1
    stateGeneration &+= 1
    lastAuthorizedConsentGeneration = nil
    lastAuthorizedStateGeneration = nil
    consentStore.revokeAll()
    clearPendingConsent(notifyDismissed: true)
    refreshConsentSummary()
  }

  func revokeConsent(for account: ProviderAccountRef) {
    consentGeneration &+= 1
    consentStore.revokeAccount(account)
    if pendingConsentSelection?.account == account {
      lastAuthorizedConsentGeneration = nil
      clearPendingConsent(notifyDismissed: true)
    }
    refreshConsentSummary()
  }

  func visualConsentDeclined(taskID: UUID) {
    declinedTaskIDs.insert(taskID)
    consentGeneration &+= 1
    lastAuthorizedConsentGeneration = nil
    if pendingConsentTaskID == taskID || activeTaskID == taskID {
      clearPendingConsent(notifyDismissed: false)
    }
    consentStore.revokeTask(taskID)
    refreshConsentSummary()
  }

  private func clearPendingConsent(notifyDismissed: Bool) {
    let reqID = pendingConsentRequestID
    pendingPreviewFrame = nil
    pendingConsentReason = nil
    pendingConsentSelection = nil
    pendingConsentTaskID = nil
    pendingConsentRequestID = nil
    pendingPreviewGeneration = nil
    pendingPreviewRedaction = nil
    showsConsentSheet = false
    if notifyDismissed, let reqID {
      onConsentDismissed?(reqID)
    }
  }

  private func isFrameEligibleForConsent(
    frame: CapturedFrame,
    selection: ModelSelection,
    expectedTaskID: UUID?
  ) -> Bool {
    guard policy.mode.usesScreenCapture else { return false }
    guard selection.model.isVerified && selection.model.capabilities.supportsImageInput else { return false }
    guard !frame.isSensitiveContext, !ScreenCaptureService.isSecureInputActive() else { return false }
    guard frame.targetApproved else { return false }
    guard frame.taskID == expectedTaskID else { return false }
    if let expectedTaskID, activeTaskID != expectedTaskID { return false }
    if expectedTaskID == nil, activeTaskID != nil { return false }
    let now = Date()
    guard frame.capturedAt <= now.addingTimeInterval(5),
      now.timeIntervalSince(frame.capturedAt) <= policy.maxFrameAgeSeconds
    else { return false }
    return !policy.exclusions.isExcludedWindow(
      windowID: frame.targetWindowID,
      ownerName: frame.targetAppName,
      ownerBundleID: frame.targetBundleID
    )
  }

  private func refreshConsentSummary() {
    consentSummary = consentStore.current()?.summary ?? "Remote visual upload off"
  }

  /// Private mode never records local replay video.
  private var effectiveCapturePolicy: CapturePolicy {
    var result = policy
    if privacyPolicy.privateMode {
      result.localReplayRecordingEnabled = false
    }
    return result
  }

  // MARK: Task Lifecycle & Capture

  func beginTask(
    taskID: UUID,
    targetAppName: String?,
    allowedApps: Set<String>
  ) {
    stateGeneration &+= 1
    consentGeneration &+= 1
    lastAuthorizedConsentGeneration = nil
    lastAuthorizedStateGeneration = nil
    consentStore.revokeNonProviderConsent()
    clearPendingConsent(notifyDismissed: true)
    scheduleLiveSessionStop(reason: "Replaced by a new task.", abortedForSensitivity: false)

    activeTaskID = taskID
    activeAllowedApps = allowedApps
    declinedTaskIDs = []
    if let targetAppName {
      let resolved = resolveRunningApp(named: targetAppName)
      activeTarget = ActiveCaptureTarget(
        appName: targetAppName,
        bundleID: resolved.bundleID,
        pid: resolved.pid,
        windowTitle: nil,
        windowID: nil,
        scopeKey: nil
      )
    } else {
      activeTarget = nil
    }
    lastError = nil
    refreshConsentSummary()
    checkPermission()

    let activePolicy = effectiveCapturePolicy
    guard activePolicy.mode.usesScreenCapture else {
      status = .accessibilityOnly
      onStatusMessage?("")
      return
    }
    guard permissionGranted else {
      status = .permissionDenied("Screen Recording off · Using Accessibility only")
      onStatusMessage?("Screen Recording off · Using Accessibility only")
      return
    }

    // Start task-scoped live stream only when Live/Adaptive streaming is enabled and target is allowed/explicit.
    if activePolicy.mode == .live || (activePolicy.mode == .adaptive && activePolicy.localReplayRecordingEnabled) {
      let gen = stateGeneration
      Task { [weak self] in
        await self?.startLiveStreamIfNeeded(taskID: taskID, generation: gen)
      }
    } else {
      refreshStatus()
    }
  }

  #if canImport(ScreenCaptureKit)
    private func startLiveStreamIfNeeded(
      taskID: UUID,
      generation: UInt64,
      preResolved: (filter: SCContentFilter, meta: ResolvedCaptureMetadata, width: Int, height: Int)? = nil
    ) async {
      await pendingStopTask?.value
      let activePolicy = effectiveCapturePolicy
      let performancePlan = PerformanceAdvisor.plan(
        policy: privacyPolicy.performance,
        power: powerStateProvider(),
        mode: activePolicy.mode,
        replayRequested: activePolicy.localReplayRecordingEnabled)
      guard activeTaskID == taskID,
        stateGeneration == generation,
        liveSession == nil,
        !Task.isCancelled,
        activePolicy.mode.usesScreenCapture,
        activePolicy.mode == .live || (activePolicy.mode == .adaptive && activePolicy.localReplayRecordingEnabled)
      else { return }

      guard !ScreenCaptureService.isSecureInputActive() else {
        status = .pausedSensitive(reason: "Secure input active")
        onStatusMessage?(status.label)
        return
      }

      guard performancePlan.allowLiveStream else {
        status = .pausedSensitive(reason: performancePlan.reason)
        onStatusMessage?(status.label)
        return
      }

      do {
        let resolved: (filter: SCContentFilter, meta: ResolvedCaptureMetadata, width: Int, height: Int)
        if let preResolved {
          resolved = preResolved
        } else {
          resolved = try await ScreenCaptureService.resolveFilter(
            selection: activePolicy.target,
            exclusions: activePolicy.exclusions,
            frontTaskAppName: activeTarget?.appName,
            frontTaskBundleID: activeTarget?.bundleID,
            frontTaskPID: activeTarget?.pid,
            frontTaskWindowTitle: activeTarget?.windowTitle,
            allowedTaskApps: activeAllowedApps,
            privacyPolicy: privacyPolicy
          )
        }

        guard activeTaskID == taskID,
          stateGeneration == generation,
          liveSession == nil,
          !Task.isCancelled,
          activePolicy.mode.usesScreenCapture,
          activePolicy.mode == .live || (activePolicy.mode == .adaptive && activePolicy.localReplayRecordingEnabled),
          !ScreenCaptureService.isSecureInputActive()
        else { return }

        guard !activePolicy.exclusions.isExcludedWindow(
          windowID: resolved.meta.targetWindowID,
          ownerName: resolved.meta.targetAppName,
          ownerBundleID: resolved.meta.targetBundleID
        ) else {
          status = .pausedSensitive(reason: "\(resolved.meta.targetAppName) is excluded")
          onStatusMessage?(status.label)
          return
        }

        guard resolved.meta.targetApproved else {
          status = .accessibilityOnly
          onStatusMessage?("")
          return
        }

        let instanceID = UUID()
        // Only the label crosses into onStats. SCContentFilter stays out of the callback.
        let targetLabel = resolved.meta.targetLabel
        var sessionPolicy = activePolicy
        sessionPolicy.localReplayRecordingEnabled =
          activePolicy.localReplayRecordingEnabled && performancePlan.allowReplayRecording
        let sessionRecordsReplay = sessionPolicy.localReplayRecordingEnabled
        let capturePrivacyAssessment = PrivacyPolicyEngine.captureAssessment(
          policy: privacyPolicy,
          appName: resolved.meta.targetAppName,
          bundleID: resolved.meta.targetBundleID,
          windowTitle: activeTarget?.windowTitle,
          observedText: nil)
        if case .pause(let reason) = capturePrivacyAssessment.decision {
          status = .pausedSensitive(reason: reason)
          onStatusMessage?(status.label)
          return
        }
        var sessionRedaction = capturePrivacyAssessment.redactionPlan
        if privacyPolicy.capture.redaction.redactWholeFrameForSensitiveContent
          && !privacyPolicy.capture.pauseOnSensitiveContent
        {
          sessionRedaction = ScreenshotRedactionPlan(
            regions: sessionRedaction.regions, redactWholeFrame: true)
        }
        let session = LiveCaptureSession(
          policy: sessionPolicy,
          meta: resolved.meta,
          taskID: taskID,
          replayStore: replayStore,
          sensitivityCheck: { ScreenCaptureService.isSecureInputActive() },
          onStats: { [weak self] stats in
            Task { @MainActor [weak self] in
              guard let self, self.activeTaskID == taskID, self.liveSessionID == instanceID else { return }
              self.status = .live(
                target: targetLabel,
                sampledFrames: stats.sampledFrames,
                droppedIdleFrames: stats.droppedIdleFrames,
                isRecording: stats.isRecording,
                recordingSeconds: stats.recordingSeconds
              )
              self.onStatusMessage?(self.status.label)
            }
          },
          onError: { [weak self] message in
            Task { @MainActor [weak self] in
              guard let self, self.activeTaskID == taskID, self.liveSessionID == instanceID else { return }
              self.liveSession = nil
              self.liveSessionID = nil
              self.lastError = message
              self.status = .failed(message)
              self.onStatusMessage?(message)
            }
          },
          onReplayFinished: { [weak self] record in
            Task { @MainActor [weak self] in
              guard let self else { return }
              if self.replayStore.videoURL(for: record) != nil {
                self.lastReplay = record
              }
              self.replays = self.replayStore.list()
              self.onReplayRecorded?(record)
            }
          },
          redactionPlan: sessionRedaction,
          performancePolicy: privacyPolicy.performance,
          powerProvider: powerStateProvider
        )
        liveSession = session
        liveSessionID = instanceID
        if activePolicy.target == .frontTaskWindow {
          activeTarget = ActiveCaptureTarget(
            appName: resolved.meta.targetAppName,
            bundleID: resolved.meta.targetBundleID,
            pid: resolved.meta.targetPID,
            windowTitle: activeTarget?.windowTitle,
            windowID: resolved.meta.targetWindowID,
            scopeKey: resolved.meta.targetScopeKey
          )
        }
        try session.configure(filter: resolved.filter, width: resolved.width, height: resolved.height)
        try await session.start()
        guard activeTaskID == taskID, stateGeneration == generation, liveSessionID == instanceID, !Task.isCancelled else {
          await session.stop(reason: "Task or target changed before live capture started.")
          if liveSessionID == instanceID {
            liveSession = nil
            liveSessionID = nil
          }
          return
        }
        status = .live(
          target: targetLabel,
          sampledFrames: 0,
          droppedIdleFrames: 0,
          isRecording: sessionRecordsReplay,
          recordingSeconds: 0
        )
        onStatusMessage?(status.label)
      } catch ScreenCaptureServiceError.targetExcluded(let name) {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        status = .pausedSensitive(reason: "\(name) is excluded")
        onStatusMessage?(status.label)
      } catch ScreenCaptureServiceError.permissionDenied {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        permissionGranted = false
        status = .permissionDenied("Screen Recording off · Using Accessibility only")
        onStatusMessage?(status.label)
      } catch is CancellationError {
        return
      } catch {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        liveSession = nil
        liveSessionID = nil
        lastError = error.localizedDescription
        status = .failed("Capture error · Using Accessibility fallback")
        onStatusMessage?(status.label)
      }
    }
  #endif

  func captureSinglePreview() async {
    checkPermission()
    guard policy.mode.usesScreenCapture else { return }
    #if canImport(ScreenCaptureKit)
      guard permissionGranted else {
        status = .permissionDenied("Grant Screen Recording access first.")
        return
      }
      let gen = stateGeneration
      let taskID = activeTaskID
      let policySnapshot = effectiveCapturePolicy
      let selectionSnapshot = currentSelection()
      let previewPrivacy = privacyPolicy
      let privacyAssessment = PrivacyPolicyEngine.captureAssessment(
        policy: previewPrivacy,
        appName: activeTarget?.appName ?? policySnapshot.target.displayLabel,
        bundleID: activeTarget?.bundleID,
        windowTitle: activeTarget?.windowTitle,
        observedText: nil)
      if case .pause(let reason) = privacyAssessment.decision {
        status = .pausedSensitive(reason: reason)
        onStatusMessage?(status.label)
        return
      }
      status = .capturingStill(target: policySnapshot.target.displayLabel)
      do {
        let result = try await ScreenCaptureService.captureStill(
          policy: policySnapshot,
          frontTaskAppName: activeTarget?.appName,
          frontTaskBundleID: activeTarget?.bundleID,
          frontTaskPID: activeTarget?.pid,
          frontTaskWindowTitle: activeTarget?.windowTitle,
          allowedTaskApps: activeAllowedApps,
          taskID: taskID,
          privacyPolicy: previewPrivacy,
          redactionPlan: privacyAssessment.redactionPlan
        )
        guard !Task.isCancelled,
          stateGeneration == gen,
          activeTaskID == taskID,
          effectiveCapturePolicy == policySnapshot,
          privacyPolicy == previewPrivacy,
          policySnapshot.mode.usesScreenCapture,
          !ScreenCaptureService.isSecureInputActive(),
          !policySnapshot.exclusions.isExcludedWindow(
            windowID: result.frame.targetWindowID,
            ownerName: result.frame.targetAppName,
            ownerBundleID: result.frame.targetBundleID
          )
        else {
          refreshStatus()
          return
        }
        pendingPreviewFrame = result.frame
        pendingConsentTaskID = taskID
        pendingConsentSelection = selectionSnapshot
        pendingConsentRequestID = nil
        pendingPreviewGeneration = gen
        pendingPreviewRedaction = privacyAssessment.redactionPlan.attestation
        pendingConsentReason = "Preview ready. Nothing is sent until you approve."
        showsConsentSheet = true
        lastError = nil
        if !previewPrivacy.privateMode {
          onScreenshotRecorded?(result.frame, privacyAssessment.redactionPlan.attestation)
        }
        refreshStatus()
      } catch is CancellationError {
        refreshStatus()
      } catch {
        guard stateGeneration == gen, activeTaskID == taskID else { return }
        lastError = error.localizedDescription
        status = .failed(error.localizedDescription)
      }
    #endif
  }

  func emergencyStop(reason: String = "Stopped by user.") {
    stateGeneration &+= 1
    consentGeneration &+= 1
    lastAuthorizedConsentGeneration = nil
    lastAuthorizedStateGeneration = nil
    let finishedTaskID = activeTaskID
    activeTaskID = nil
    activeTarget = nil
    activeAllowedApps = []
    declinedTaskIDs = []
    clearPendingConsent(notifyDismissed: true)
    if let finishedTaskID { consentStore.revokeTask(finishedTaskID) }
    consentStore.revokeNonProviderConsent()
    refreshConsentSummary()
    status = .stopping
    onStatusMessage?("Stopping capture…")
    #if canImport(ScreenCaptureKit)
      let session = liveSession
      liveSession = nil
      liveSessionID = nil
      let priorStop = pendingStopTask
      pendingStopTask = Task { [weak self] in
        await priorStop?.value
        if let session {
          await session.stop(reason: reason)
        }
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.replays = self.replayStore.list()
          self.refreshStatus()
          self.onStatusMessage?("")
        }
      }
    #else
      refreshStatus()
      onStatusMessage?("")
    #endif
  }

  func stopCapture(taskID: UUID? = nil, reason: String) async {
    if let taskID {
      consentStore.revokeTask(taskID)
      declinedTaskIDs.remove(taskID)
      if let activeTaskID, activeTaskID != taskID {
        refreshConsentSummary()
        return
      }
      if activeTaskID == nil {
        await pendingStopTask?.value
        refreshConsentSummary()
        return
      }
    }
    stateGeneration &+= 1
    consentGeneration &+= 1
    lastAuthorizedConsentGeneration = nil
    lastAuthorizedStateGeneration = nil
    let finishedTaskID = activeTaskID
    activeTaskID = nil
    activeTarget = nil
    activeAllowedApps = []
    declinedTaskIDs = []
    clearPendingConsent(notifyDismissed: true)
    if let finishedTaskID { consentStore.revokeTask(finishedTaskID) }
    consentStore.revokeNonProviderConsent()
    refreshConsentSummary()
    await stopLiveSession(reason: reason, abortedForSensitivity: false)
    replays = replayStore.list()
    refreshStatus()
    onStatusMessage?("")
  }

  private func scheduleLiveSessionStop(reason: String, abortedForSensitivity: Bool) {
    #if canImport(ScreenCaptureKit)
      let session = liveSession
      liveSession = nil
      liveSessionID = nil
      let priorStop = pendingStopTask
      pendingStopTask = Task { [weak self] in
        await priorStop?.value
        if let session {
          await session.stop(reason: reason, abortedForSensitivity: abortedForSensitivity)
        }
        await MainActor.run { [weak self] in
          guard let self else { return }
          self.replays = self.replayStore.list()
          self.refreshStatus()
        }
      }
    #endif
  }

  private func stopLiveSession(reason: String, abortedForSensitivity: Bool) async {
    #if canImport(ScreenCaptureKit)
      let session = liveSession
      liveSession = nil
      liveSessionID = nil
      let priorStop = pendingStopTask
      pendingStopTask = nil
      await priorStop?.value
      if let session {
        status = .stopping
        await session.stop(reason: reason, abortedForSensitivity: abortedForSensitivity)
      }
    #endif
  }

  // MARK: VisualCaptureHook (called by AgentLoop)

  func prepareVisualContext(
    for screen: ScreenState,
    goal: String,
    taskID: UUID,
    selection: ModelSelection?,
    allowedApps: Set<String>
  ) async -> VisualHookOutcome {
    guard policy.mode.usesScreenCapture else { return .none }
    guard activeTaskID == taskID, !Task.isCancelled else {
      return .noteOnly("Task is no longer active; skipping visual capture.")
    }
    checkPermission()
    activeAllowedApps = allowedApps
    let privacyCaptureSnapshot = privacyPolicy.capture

    let running = resolveRunningApp(named: screen.app)
    let hasSecureField = VisualAdaptationPolicy.hasSecureField(in: screen)
    var isSensitive = ScreenCaptureService.isSecureInputActive() || hasSecureField
    let privacyAssessment = PrivacyPolicyEngine.captureAssessment(
      policy: privacyPolicy,
      appName: screen.app,
      bundleID: running.bundleID,
      windowTitle: screen.window,
      observedText: screen.rendered)
    if case .pause(let privacyReason) = privacyAssessment.decision {
      stateGeneration &+= 1
      lastAuthorizedStateGeneration = nil
      clearPendingConsent(notifyDismissed: true)
      await stopLiveSession(reason: privacyReason, abortedForSensitivity: true)
      status = .pausedSensitive(reason: privacyReason)
      onStatusMessage?(status.label)
      return .noteOnly(privacyReason)
    }
    let initialBundleID = running.bundleID
    let initialPID = running.pid
    let policySnapshot = policy
    var resolvedBundleID = initialBundleID
    var resolvedPID = initialPID
    var resolvedWindowID: UInt32?
    var resolvedScopeKey: String?
    var isTargetExcluded = CaptureTargetTracker.isTargetExcluded(
      policy: policySnapshot,
      screenApp: screen.app,
      screenBundleID: initialBundleID,
      resolvedWindowID: nil
    )
    var isTargetAuthorized: Bool = {
      if policySnapshot.target == .frontTaskWindow {
        return CaptureTargetTracker.isAppAllowed(screen.app, allowedApps: allowedApps)
      }
      return true
    }()

    #if canImport(ScreenCaptureKit)
      var preResolved: (filter: SCContentFilter, meta: ResolvedCaptureMetadata, width: Int, height: Int)?
      if policySnapshot.target == .frontTaskWindow,
        permissionGranted,
        !isSensitive,
        !isTargetExcluded,
        isTargetAuthorized
      {
        do {
          let resolved = try await ScreenCaptureService.resolveFilter(
            selection: .frontTaskWindow,
            exclusions: policySnapshot.exclusions,
            frontTaskAppName: screen.app,
            frontTaskBundleID: initialBundleID,
            frontTaskPID: initialPID,
            frontTaskWindowTitle: screen.window,
            allowedTaskApps: allowedApps,
            privacyPolicy: privacyPolicy
          )
          guard activeTaskID == taskID, !Task.isCancelled, policy == policySnapshot else {
            return .noteOnly("Task or capture settings changed; skipping stale visual context.")
          }
          preResolved = resolved
          resolvedBundleID = resolved.meta.targetBundleID ?? initialBundleID
          resolvedPID = resolved.meta.targetPID ?? initialPID
          resolvedWindowID = resolved.meta.targetWindowID
          resolvedScopeKey = resolved.meta.targetScopeKey
          isTargetAuthorized = resolved.meta.targetApproved
            && CaptureTargetTracker.isAppAllowed(resolved.meta.targetAppName, allowedApps: allowedApps)
          isTargetExcluded = CaptureTargetTracker.isTargetExcluded(
            policy: policySnapshot,
            screenApp: resolved.meta.targetAppName,
            screenBundleID: resolvedBundleID,
            resolvedWindowID: resolvedWindowID
          )
        } catch ScreenCaptureServiceError.targetExcluded {
          guard activeTaskID == taskID, !Task.isCancelled else {
            return .noteOnly("Task is no longer active; skipping visual capture.")
          }
          isTargetExcluded = true
        } catch ScreenCaptureServiceError.targetNotFound {
          guard activeTaskID == taskID, !Task.isCancelled else {
            return .noteOnly("Task is no longer active; skipping visual capture.")
          }
          stateGeneration &+= 1
          consentGeneration &+= 1
          lastAuthorizedConsentGeneration = nil
          lastAuthorizedStateGeneration = nil
          clearPendingConsent(notifyDismissed: true)
          consentStore.revokeNonProviderConsent()
          await stopLiveSession(reason: "Front task window is no longer available.", abortedForSensitivity: false)
          activeTarget = nil
          refreshConsentSummary()
          refreshStatus()
          return .noteOnly("Could not match the front task window; continuing with Accessibility only.")
        } catch {
          guard activeTaskID == taskID, !Task.isCancelled else {
            return .noteOnly("Task is no longer active; skipping visual capture.")
          }
          lastError = error.localizedDescription
          return .noteOnly("Could not verify capture target; continuing with Accessibility only.")
        }
      }
    #endif

    isSensitive = isSensitive || ScreenCaptureService.isSecureInputActive()

    let currentTarget: ActiveCaptureTarget = {
      if policySnapshot.target == .frontTaskWindow {
        return ActiveCaptureTarget(
          appName: screen.app,
          bundleID: resolvedBundleID,
          pid: resolvedPID,
          windowTitle: screen.window,
          windowID: resolvedWindowID,
          scopeKey: resolvedScopeKey
        )
      }
      return activeTarget ?? ActiveCaptureTarget(
        appName: screen.app,
        bundleID: resolvedBundleID,
        pid: resolvedPID,
        windowTitle: screen.window,
        windowID: nil,
        scopeKey: policySnapshot.target.scopeKey
      )
    }()

    let targetChange = CaptureTargetTracker.evaluateChange(
      policyTarget: policySnapshot.target,
      previous: activeTarget,
      current: currentTarget
    )

    let liveSessionMismatch: Bool = {
      #if canImport(ScreenCaptureKit)
        guard let session = liveSession else { return false }
        if session.taskID != taskID { return true }
        switch policySnapshot.target {
        case .frontTaskWindow:
          if session.meta.targetWindowID != currentTarget.windowID { return true }
          if session.meta.targetPID != currentTarget.pid { return true }
          if session.meta.targetScopeKey != currentTarget.scopeKey { return true }
          if !CaptureTargetTracker.isAppAllowed(session.meta.targetAppName, allowedApps: allowedApps) {
            return true
          }
          return false
        case .window(let windowID, _, _, _):
          return session.meta.targetWindowID != windowID || session.meta.targetScopeKey != policySnapshot.target.scopeKey
        case .application:
          return session.meta.targetScopeKey != policySnapshot.target.scopeKey
        case .display(let displayID, _, _, _):
          return session.meta.targetDisplayID != displayID || session.meta.targetScopeKey != policySnapshot.target.scopeKey
        }
      #else
        return false
      #endif
    }()

    if isTargetExcluded || isSensitive {
      stateGeneration &+= 1
      lastAuthorizedStateGeneration = nil
      clearPendingConsent(notifyDismissed: true)
      await stopLiveSession(reason: "Sensitive or excluded target became active.", abortedForSensitivity: true)
      if policySnapshot.target == .frontTaskWindow {
        activeTarget = nil
      }
      let reason = isTargetExcluded
        ? "This app or window is excluded from screen capture."
        : hasSecureField
          ? "Password or secure field is visible; screen capture is paused."
          : "Secure input is active; screen capture is paused."
      status = .pausedSensitive(reason: reason)
      onStatusMessage?(status.label)
      return .noteOnly(reason)
    }

    if policySnapshot.target == .frontTaskWindow && !isTargetAuthorized {
      stateGeneration &+= 1
      consentGeneration &+= 1
      lastAuthorizedConsentGeneration = nil
      lastAuthorizedStateGeneration = nil
      clearPendingConsent(notifyDismissed: true)
      consentStore.revokeNonProviderConsent()
      await stopLiveSession(reason: "Active app is not authorized for this task.", abortedForSensitivity: false)
      activeTarget = nil
      refreshConsentSummary()
      refreshStatus()
      return .noteOnly("Current window is not authorized for visual capture; continuing with Accessibility only.")
    }

    if targetChange == .reboundRequired || liveSessionMismatch {
      stateGeneration &+= 1
      consentGeneration &+= 1
      lastAuthorizedConsentGeneration = nil
      lastAuthorizedStateGeneration = nil
      clearPendingConsent(notifyDismissed: true)
      consentStore.revokeNonProviderConsent()
      await stopLiveSession(reason: "Capture target changed.", abortedForSensitivity: false)
      if policySnapshot.target == .frontTaskWindow {
        activeTarget = currentTarget
      }
      refreshConsentSummary()
      refreshStatus()
    } else if targetChange == .windowContentChanged {
      stateGeneration &+= 1
      lastAuthorizedStateGeneration = nil
      clearPendingConsent(notifyDismissed: true)
      #if canImport(ScreenCaptureKit)
        liveSession?.clearBufferedFrames()
      #endif
      activeTarget = currentTarget
    } else if policySnapshot.target == .frontTaskWindow {
      activeTarget = currentTarget
    }

    if declinedTaskIDs.contains(taskID) {
      return .noteOnly("Visual upload declined for this task; continuing with Accessibility only.")
    }

    let gen = stateGeneration

    #if canImport(ScreenCaptureKit)
      if policySnapshot.target == .frontTaskWindow,
        liveSession == nil,
        isTargetAuthorized,
        permissionGranted,
        policySnapshot.mode == .live || (policySnapshot.mode == .adaptive && policySnapshot.localReplayRecordingEnabled)
      {
        await startLiveStreamIfNeeded(taskID: taskID, generation: gen, preResolved: preResolved)
        guard activeTaskID == taskID, stateGeneration == gen, !Task.isCancelled else {
          return .noteOnly("Task or target changed; skipping stale visual context.")
        }
      }
    #endif

    let planningScopeKey = currentTarget.scopeKey ?? policySnapshot.target.scopeKey
    let hasVision = selection.map { $0.model.isVerified && $0.model.capabilities.supportsImageInput } ?? false
    let hasConsent = consentStore.matchesForPlanning(
      selection: selection,
      taskID: taskID,
      targetScopeKey: planningScopeKey,
      pendingFrame: pendingPreviewFrame
    )
    let axInsufficient = VisualAdaptationPolicy.isAXInsufficient(screen)

    let plan = VisualAdaptationPolicy.decide(
      policy: policySnapshot,
      axIsInsufficient: axInsufficient,
      goalRequestsVisual: VisualAdaptationPolicy.goalSuggestsVisualContext(goal),
      hasScreenPermission: permissionGranted,
      isSensitiveContext: isSensitive,
      isTargetExcluded: isTargetExcluded,
      hasVisionModel: hasVision,
      hasRemoteConsent: hasConsent
    )

    switch plan {
    case .accessibilityOnly(let reason):
      return .noteOnly(reason)
    case .pauseSensitive(let reason):
      stateGeneration &+= 1
      lastAuthorizedStateGeneration = nil
      clearPendingConsent(notifyDismissed: true)
      await stopLiveSession(reason: reason, abortedForSensitivity: true)
      status = .pausedSensitive(reason: reason)
      onStatusMessage?(status.label)
      return .noteOnly(reason)
    case .askUser(let question, _):
      return .askUser(question)
    case .captureLocalOnly(_, let reason):
      #if canImport(ScreenCaptureKit)
        if permissionGranted,
          let captured = await captureBestFrame(
            taskID: taskID,
            expectedGeneration: gen,
            expectedTarget: currentTarget,
            allowedApps: allowedApps,
            redactionPlan: privacyAssessment.redactionPlan
          )
        {
          let frame = captured.frame
          _ = captured.redaction
          guard activeTaskID == taskID,
            stateGeneration == gen,
            !Task.isCancelled,
            policy == policySnapshot,
            !ScreenCaptureService.isSecureInputActive()
          else {
            return .noteOnly("Capture cancelled or target changed; discarded preview.")
          }
          if !hasVision {
            pendingPreviewFrame = frame
            pendingConsentTaskID = taskID
            pendingConsentSelection = selection
            pendingConsentRequestID = nil
            pendingPreviewGeneration = gen
            pendingPreviewRedaction = captured.redaction
            pendingConsentReason = reason
            return .noteOnly(reason)
          }
          let requestID = UUID()
          pendingPreviewFrame = frame
          pendingConsentTaskID = taskID
          pendingConsentSelection = selection
          pendingConsentRequestID = requestID
          pendingPreviewGeneration = gen
          pendingPreviewRedaction = captured.redaction
          pendingConsentReason = reason
          showsConsentSheet = true
          onConsentSheetRequested?()
          return .requestConsent(
            id: requestID,
            prompt: "Captured a local preview of \(frame.targetAppName). Approve sending this frame in Windwake, or decline to continue with Accessibility only."
          )
        }
      #endif
      return .noteOnly(reason)
    case .captureAndAttach(_, let reason):
      guard let selection else {
        return .noteOnly("No model selected for visual capture; continuing with Accessibility only.")
      }
      // If the user granted one-time consent for the exact previewed frame, send THAT frame
      // instead of capturing a newer unseen frame.
      let approvedPendingFrame: CapturedFrame? = {
        guard let pending = pendingPreviewFrame,
          pendingPreviewGeneration == gen,
          consentStore.matchesOnce(frame: pending, selection: selection, taskID: taskID),
          CaptureTargetTracker.isFrameMatchingTarget(
            frame: pending,
            policyTarget: policySnapshot.target,
            currentTarget: currentTarget,
            sessionPID: currentTarget.pid,
            taskID: taskID,
            allowedApps: allowedApps
          )
        else { return nil }
        return pending
      }()
      let frame: CapturedFrame?
      var frameRedaction: ScreenshotRedactionAttestation?
      if let approvedPendingFrame {
        frame = approvedPendingFrame
        frameRedaction = pendingPreviewRedaction
      } else {
        #if canImport(ScreenCaptureKit)
          if let captured = await captureBestFrame(
            taskID: taskID,
            expectedGeneration: gen,
            expectedTarget: currentTarget,
            allowedApps: allowedApps,
            redactionPlan: privacyAssessment.redactionPlan
          ) {
            frame = captured.frame
            frameRedaction = captured.redaction
          } else {
            frame = nil
          }
        #else
          frame = nil
        #endif
      }
      guard activeTaskID == taskID,
        stateGeneration == gen,
        !Task.isCancelled,
        policy == policySnapshot,
        privacyPolicy.capture == privacyCaptureSnapshot,
        !ScreenCaptureService.isSecureInputActive()
      else {
        return .noteOnly("Capture cancelled, revoked, or target changed before upload; continuing with Accessibility only.")
      }
      guard let frame else {
        return .noteOnly("No new visual frame was available; continuing with Accessibility only.")
      }
      let verdict = VisualUploadGate.authorize(
        frame: frame,
        policy: policySnapshot,
        selection: selection,
        consentStore: consentStore,
        activeTaskID: taskID,
        allowedTargetApps: allowedApps,
        privacyPolicy: privacyPolicy,
        targetWindowTitle: visible.window,
        observedText: visible.rendered,
        redaction: frameRedaction
      )
      refreshConsentSummary()
      switch verdict {
      case .success(let authorized):
        clearPendingConsent(notifyDismissed: false)
        lastAuthorizedConsentGeneration = consentGeneration
        lastAuthorizedStateGeneration = stateGeneration
        return .attached(authorized, note: reason)
      case .failure(let denial):
        if case .consentRequired(let message) = denial {
          let requestID = UUID()
          pendingPreviewFrame = frame
          pendingConsentTaskID = taskID
          pendingConsentSelection = selection
          pendingConsentRequestID = requestID
          pendingPreviewGeneration = gen
          pendingPreviewRedaction = frameRedaction
          pendingConsentReason = message
          showsConsentSheet = true
          onConsentSheetRequested?()
          return .requestConsent(
            id: requestID,
            prompt: "\(message) Approve in Windwake or decline to continue with Accessibility only."
          )
        }
        return .noteOnly(denial.localizedDescription)
      }
    }
  }

  func confirmUploadStillAllowed(
    frame: AuthorizedVisualFrame,
    screen: ScreenState,
    taskID: UUID,
    selection: ModelSelection,
    allowedApps: Set<String>
  ) -> Bool {
    guard activeTaskID == taskID,
      policy.mode.usesScreenCapture,
      !declinedTaskIDs.contains(taskID),
      !ScreenCaptureService.isSecureInputActive(),
      !VisualAdaptationPolicy.hasSecureField(in: screen),
      frame.taskID == taskID,
      frame.account == selection.account,
      frame.provider == selection.provider,
      frame.modelID == selection.modelID,
      lastAuthorizedConsentGeneration == consentGeneration,
      lastAuthorizedStateGeneration == stateGeneration
    else { return false }

    if privacyPolicy.excludePrivateBrowsing,
      PrivateBrowsingDetector.isPrivateBrowsingWindow(
        appName: screen.app, bundleID: nil, windowTitle: screen.window)
    {
      return false
    }
    if privacyPolicy.capture.pauseOnSensitiveContent,
      SensitiveContentDetector.containsSensitiveContent(screen.rendered)
    {
      return false
    }
    if privacyPolicy.capture.requireRedactionAttestation && !frame.redactionApplied {
      return false
    }

    if policy.target == .frontTaskWindow {
      guard CaptureTargetTracker.isAppAllowed(screen.app, allowedApps: allowedApps) else {
        return false
      }
      if let target = activeTarget,
        target.appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          != screen.app.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      {
        return false
      }
    }

    let running = resolveRunningApp(named: screen.app)
    if CaptureTargetTracker.isTargetExcluded(
      policy: policy,
      screenApp: screen.app,
      screenBundleID: running.bundleID,
      resolvedWindowID: activeTarget?.windowID
    ) {
      return false
    }

    // If task/provider consent is still stored, verify it still matches; for `.once` consent
    // the token was atomically consumed by `VisualUploadGate.authorize`, and `consentGeneration`
    // would have bumped if anything was revoked afterwards.
    if let currentConsent = consentStore.current(), currentConsent.isActive {
      if !consentStore.matchesTaskOrProvider(
        selection: selection,
        taskID: taskID,
        targetScopeKey: frame.targetScopeKey
      ) {
        return false
      }
    }
    return true
  }

  func endTask(taskID: UUID, reason: String) async {
    await stopCapture(taskID: taskID, reason: reason)
  }

  private func resolveRunningApp(named appName: String) -> (bundleID: String?, pid: pid_t?) {
    #if canImport(AppKit)
      let targetKey = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if let front = NSWorkspace.shared.frontmostApplication,
        let expectedBundle = Desktop.apps[appName]
      {
        if front.bundleIdentifier?.caseInsensitiveCompare(expectedBundle) == .orderedSame {
          return (front.bundleIdentifier, front.processIdentifier)
        }
      } else if let front = NSWorkspace.shared.frontmostApplication,
        let localized = front.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
        localized == targetKey
      {
        return (front.bundleIdentifier, front.processIdentifier)
      }
      if let app = Desktop.running(appName) {
        return (app.bundleIdentifier, app.processIdentifier)
      }
      return (Desktop.apps[appName], nil)
    #else
      return (nil, nil)
    #endif
  }

  #if canImport(ScreenCaptureKit)
    private func captureBestFrame(
      taskID: UUID,
      expectedGeneration: UInt64,
      expectedTarget: ActiveCaptureTarget,
      allowedApps: Set<String>,
      redactionPlan: ScreenshotRedactionPlan
    ) async -> (frame: CapturedFrame, redaction: ScreenshotRedactionAttestation)? {
      guard activeTaskID == taskID,
        stateGeneration == expectedGeneration,
        !Task.isCancelled,
        !ScreenCaptureService.isSecureInputActive()
      else { return nil }

      if let session = liveSession,
        session.taskID == taskID,
        let sampled = session.takeLatestFrame()
      {
        if CaptureTargetTracker.isFrameMatchingTarget(
          frame: sampled.frame,
          policyTarget: policy.target,
          currentTarget: expectedTarget,
          sessionPID: session.meta.targetPID,
          taskID: taskID,
          allowedApps: allowedApps
        ),
          !policy.exclusions.isExcludedWindow(
            windowID: sampled.frame.targetWindowID,
            ownerName: sampled.frame.targetAppName,
            ownerBundleID: sampled.frame.targetBundleID
          ),
          !ScreenCaptureService.isSecureInputActive()
        {
          return sampled
        }
      }

      let policySnapshot = policy
      status = .capturingStill(target: policySnapshot.target.displayLabel)
      onStatusMessage?(status.label)
      do {
        let result = try await ScreenCaptureService.captureStill(
          policy: policySnapshot,
          frontTaskAppName: expectedTarget.appName,
          frontTaskBundleID: expectedTarget.bundleID,
          frontTaskPID: expectedTarget.pid,
          frontTaskWindowTitle: expectedTarget.windowTitle,
          allowedTaskApps: allowedApps,
          taskID: taskID,
          privacyPolicy: privacyPolicy,
          redactionPlan: redactionPlan
        )
        guard activeTaskID == taskID,
          stateGeneration == expectedGeneration,
          !Task.isCancelled,
          policy == policySnapshot,
          !ScreenCaptureService.isSecureInputActive(),
          !policy.exclusions.isExcludedWindow(
            windowID: result.frame.targetWindowID,
            ownerName: result.frame.targetAppName,
            ownerBundleID: result.frame.targetBundleID
          ),
          CaptureTargetTracker.isFrameMatchingTarget(
            frame: result.frame,
            policyTarget: policySnapshot.target,
            currentTarget: expectedTarget,
            sessionPID: result.meta.targetPID,
            taskID: taskID,
            allowedApps: allowedApps
          )
        else {
          refreshStatus()
          return nil
        }
        let attestation = redactionPlan.attestation
        if !privacyPolicy.privateMode {
          onScreenshotRecorded?(result.frame, attestation)
        }
        refreshStatus()
        return (frame: result.frame, redaction: attestation)
      } catch is CancellationError {
        refreshStatus()
        return nil
      } catch {
        guard activeTaskID == taskID, stateGeneration == expectedGeneration else { return nil }
        lastError = error.localizedDescription
        status = .failed(error.localizedDescription)
        return nil
      }
    }
  #endif

  // MARK: Replay Storage

  func reloadReplays() {
    replays = replayStore.list()
  }

  func deleteReplay(_ record: ScreenReplayRecord) {
    replayStore.delete(record)
    if lastReplay?.id == record.id { lastReplay = nil }
    replays = replayStore.list()
  }

  func deleteAllReplays() {
    replayStore.deleteAll()
    lastReplay = nil
    replays = []
  }

  private func refreshStatus() {
    if policy.mode == .accessibility {
      status = .accessibilityOnly
      return
    }
    if !permissionGranted {
      status = .permissionDenied("Screen Recording access off · Using Accessibility fallback")
      return
    }
    #if canImport(ScreenCaptureKit)
      if liveSession != nil { return }
    #endif
    status = .armed(mode: policy.mode, target: policy.target.displayLabel)
  }

  // MARK: Policy Persistence (consent is never restored silently across launches)

  private static func loadPolicy() -> CapturePolicy {
    guard let data = UserDefaults.standard.data(forKey: policyKey),
      let decoded = try? JSONDecoder().decode(CapturePolicy.self, from: data)
    else {
      return .accessibilityDefault
    }
    return decoded
  }

  private func persistPolicy() {
    guard let data = try? JSONEncoder().encode(policy) else { return }
    UserDefaults.standard.set(data, forKey: Self.policyKey)
  }
}
