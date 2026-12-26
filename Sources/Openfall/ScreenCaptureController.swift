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
        resetLiveStreamState()
        scheduleLiveSessionStop(reason: "Switched to Accessibility-only mode.", abortedForSensitivity: false)
        lastAuthorizedConsentGeneration = nil
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
      } else if policy.mode == .screenshot && oldValue.mode.streamsLive {
        stateGeneration &+= 1
        if pendingPreviewFrame?.source == .liveSample {
          clearPendingConsent(notifyDismissed: true)
        }
        resetLiveStreamState()
        scheduleLiveSessionStop(reason: "Switched to still Screenshot mode.", abortedForSensitivity: false)
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
      } else if policy.mode == .live && oldValue.mode != .live {
        stateGeneration &+= 1
        if pendingPreviewFrame?.source == .still {
          clearPendingConsent(notifyDismissed: true)
        }
        resetLiveStreamState()
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
        scheduleLiveSessionStop(reason: "Switched to Live capture mode.", abortedForSensitivity: false)
        restartLiveStreamIfTaskActive()
      } else if policy.mode == .adaptive && oldValue.mode == .live && !policy.effectiveLocalReplayRecordingEnabled {
        stateGeneration &+= 1
        resetLiveStreamState()
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
        scheduleLiveSessionStop(reason: "Switched to Adaptive mode.", abortedForSensitivity: false)
      } else if policy.target != oldValue.target {
        stateGeneration &+= 1
        consentGeneration &+= 1
        consentStore.revokeNonProviderConsent()
        clearPendingConsent(notifyDismissed: true)
        activeTarget = nil
        resetLiveStreamState()
        lastAuthorizedConsentGeneration = nil
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
        if oldValue.mode.streamsLive {
          scheduleLiveSessionStop(reason: "Capture target changed.", abortedForSensitivity: false)
        }
        restartLiveStreamIfTaskActive()
      } else if policy.exclusions != oldValue.exclusions {
        stateGeneration &+= 1
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
        resetLiveStreamState()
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
        restartLiveStreamIfTaskActive()
      } else if policy.requiresLiveStreamRestart(comparedTo: oldValue) {
        stateGeneration &+= 1
        lastAuthorizedStateGeneration = nil
        lastAuthorizedCapturedAt = nil
        resetLiveStreamState()
        let reason = policy.effectiveLocalReplayRecordingEnabled != oldValue.effectiveLocalReplayRecordingEnabled
          ? (policy.effectiveLocalReplayRecordingEnabled ? "Local replay recording turned on." : "Local replay recording turned off.")
          : "Capture stream settings changed."
        scheduleLiveSessionStop(reason: reason, abortedForSensitivity: false)
        restartLiveStreamIfTaskActive()
      }
      refreshConsentSummary()
      refreshStatus()
    }
  }

  private(set) var status: CaptureStatus = .accessibilityOnly
  private(set) var liveStreamState: LiveStreamState = .idle
  private(set) var droppedStaleFrames: Int = 0
  private(set) var droppedBufferFrames: Int = 0
  private(set) var lastLiveFrameAt: Date?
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

  @ObservationIgnored let consentStore = VisualConsentStore()
  @ObservationIgnored let replayStore: ScreenReplayStore
  @ObservationIgnored var currentSelection: () -> ModelSelection? = { nil }
  @ObservationIgnored var onStatusMessage: ((String) -> Void)?
  @ObservationIgnored var onConsentDismissed: ((UUID) -> Void)?
  @ObservationIgnored var onConsentResolved: ((UUID, Bool) -> Void)?
  @ObservationIgnored var onConsentSheetRequested: (() -> Void)?

  @ObservationIgnored private var activeTaskID: UUID?
  @ObservationIgnored private var activeTarget: ActiveCaptureTarget?
  @ObservationIgnored private var activeAllowedApps: Set<String> = []
  @ObservationIgnored private var declinedTaskIDs: Set<UUID> = []
  @ObservationIgnored private var stateGeneration: UInt64 = 0
  @ObservationIgnored private var consentGeneration: UInt64 = 0
  @ObservationIgnored private var pendingPreviewGeneration: UInt64?
  @ObservationIgnored private var lastAuthorizedConsentGeneration: UInt64?
  @ObservationIgnored private var lastAuthorizedStateGeneration: UInt64?
  @ObservationIgnored private var lastAuthorizedCapturedAt: Date?
  @ObservationIgnored private var lastLiveStreamFailureAt: Date?
  @ObservationIgnored private var pendingStopTask: Task<Void, Never>?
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
      if granted && liveStreamState.isUnavailable {
        resetLiveStreamState()
      } else if !granted && policy.mode.streamsLive && !liveStreamState.isPausedSensitive {
        liveStreamState = .unavailable(reason: "Screen Recording permission is off")
      }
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
        let inventory = try await ScreenCaptureService.listTargets(exclusions: policy.exclusions)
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
    lastAuthorizedCapturedAt = nil
    consentStore.revokeAll()
    clearPendingConsent(notifyDismissed: true)
    refreshConsentSummary()
  }

  func revokeConsent(for account: ProviderAccountRef) {
    consentGeneration &+= 1
    consentStore.revokeAccount(account)
    if pendingConsentSelection?.account == account {
      lastAuthorizedConsentGeneration = nil
      lastAuthorizedCapturedAt = nil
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
    lastAuthorizedCapturedAt = nil
    resetLiveStreamState()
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

    guard policy.mode.usesScreenCapture else {
      status = .accessibilityOnly
      onStatusMessage?("")
      return
    }
    guard permissionGranted else {
      liveStreamState = .unavailable(reason: "Screen Recording permission is off")
      status = .permissionDenied("Screen Recording off · Using Accessibility only")
      onStatusMessage?("Screen Recording off · Using Accessibility only")
      return
    }

    // Start task-scoped live stream only when Live/Adaptive streaming is enabled and target is allowed/explicit.
    if LiveObservationRouter.shouldStartContinuousStream(for: policy) {
      #if canImport(ScreenCaptureKit)
        // A front-task target is resolved on the first observation turn when no app was supplied.
        if policy.target == .frontTaskWindow && activeTarget == nil {
          refreshStatus()
          return
        }
        let warmingTarget = activeTarget?.appName ?? policy.target.displayLabel
        liveStreamState = .warming(target: warmingTarget, startedAt: Date(), reason: "Starting stream")
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: policy.mode,
          targetLabel: warmingTarget,
          isRecording: policy.effectiveLocalReplayRecordingEnabled,
          recordingSeconds: 0
        )
        onStatusMessage?(status.label)
        let gen = stateGeneration
        Task { [weak self] in
          await self?.startLiveStreamIfNeeded(taskID: taskID, generation: gen)
        }
      #else
        liveStreamState = .unavailable(reason: "ScreenCaptureKit is unavailable on this platform")
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: policy.mode,
          targetLabel: policy.target.displayLabel,
          isRecording: false,
          recordingSeconds: 0
        )
        onStatusMessage?(status.label)
      #endif
    } else {
      refreshStatus()
    }
  }

  private func resetLiveStreamState() {
    liveStreamState = .idle
    lastLiveStreamFailureAt = nil
    lastLiveFrameAt = nil
    droppedStaleFrames = 0
    droppedBufferFrames = 0
  }

  private func restartLiveStreamIfTaskActive() {
    guard let taskID = activeTaskID,
      permissionGranted,
      LiveObservationRouter.shouldStartContinuousStream(for: policy)
    else { return }
    #if canImport(ScreenCaptureKit)
      // Wait for the next observation turn to resolve an unbound front-task target instead
      // of failing the restart and entering retry backoff.
      if policy.target == .frontTaskWindow && activeTarget == nil {
        liveStreamState = .idle
        refreshStatus()
        return
      }
      let warmingTarget = activeTarget?.appName ?? policy.target.displayLabel
      liveStreamState = .warming(target: warmingTarget, startedAt: Date(), reason: "Restarting stream")
      status = LiveObservationRouter.captureStatus(
        for: liveStreamState,
        mode: policy.mode,
        targetLabel: warmingTarget,
        isRecording: policy.effectiveLocalReplayRecordingEnabled,
        recordingSeconds: 0
      )
      onStatusMessage?(status.label)
      let gen = stateGeneration
      Task { [weak self] in
        await self?.startLiveStreamIfNeeded(taskID: taskID, generation: gen)
      }
    #else
      liveStreamState = .unavailable(reason: "ScreenCaptureKit is unavailable on this platform")
      status = LiveObservationRouter.captureStatus(
        for: liveStreamState,
        mode: policy.mode,
        targetLabel: policy.target.displayLabel,
        isRecording: false,
        recordingSeconds: 0
      )
      onStatusMessage?(status.label)
    #endif
  }

  #if canImport(ScreenCaptureKit)
    private func startLiveStreamIfNeeded(
      taskID: UUID,
      generation: UInt64,
      preResolved: (filter: SCContentFilter, meta: ResolvedCaptureMetadata, width: Int, height: Int)? = nil
    ) async {
      await pendingStopTask?.value
      guard activeTaskID == taskID,
        stateGeneration == generation,
        liveSession == nil,
        !Task.isCancelled,
        policy.mode.usesScreenCapture,
        LiveObservationRouter.shouldStartContinuousStream(for: policy)
      else { return }

      guard !ScreenCaptureService.isSecureInputActive() else {
        liveStreamState = .pausedSensitive(reason: "Secure input active")
        status = .pausedSensitive(reason: "Secure input active")
        onStatusMessage?(status.label)
        return
      }

      do {
        let resolved: (filter: SCContentFilter, meta: ResolvedCaptureMetadata, width: Int, height: Int)
        if let preResolved {
          resolved = preResolved
        } else {
          resolved = try await ScreenCaptureService.resolveFilter(
            selection: policy.target,
            exclusions: policy.exclusions,
            frontTaskAppName: activeTarget?.appName,
            frontTaskBundleID: activeTarget?.bundleID,
            frontTaskPID: activeTarget?.pid,
            frontTaskWindowTitle: activeTarget?.windowTitle,
            allowedTaskApps: activeAllowedApps
          )
        }

        guard activeTaskID == taskID,
          stateGeneration == generation,
          liveSession == nil,
          !Task.isCancelled,
          policy.mode.usesScreenCapture,
          LiveObservationRouter.shouldStartContinuousStream(for: policy),
          !ScreenCaptureService.isSecureInputActive()
        else { return }

        guard !policy.exclusions.isExcludedWindow(
          windowID: resolved.meta.targetWindowID,
          ownerName: resolved.meta.targetAppName,
          ownerBundleID: resolved.meta.targetBundleID
        ) else {
          liveStreamState = .pausedSensitive(reason: "\(resolved.meta.targetAppName) is excluded")
          status = .pausedSensitive(reason: "\(resolved.meta.targetAppName) is excluded")
          onStatusMessage?(status.label)
          return
        }

        guard resolved.meta.targetApproved else {
          liveStreamState = .unavailable(reason: "Active target is not approved for this task")
          refreshStatus()
          return
        }

        let instanceID = UUID()
        // Only the label crosses into callbacks. SCContentFilter stays out of them.
        let targetLabel = resolved.meta.targetLabel
        let modeSnapshot = policy.mode
        let recordingSnapshot = policy.effectiveLocalReplayRecordingEnabled
        let session = LiveCaptureSession(
          policy: policy,
          meta: resolved.meta,
          taskID: taskID,
          replayStore: replayStore,
          sensitivityCheck: { ScreenCaptureService.isSecureInputActive() },
          onStats: { [weak self] stats in
            Task { @MainActor [weak self] in
              guard let self, self.activeTaskID == taskID, self.liveSessionID == instanceID else { return }
              self.droppedStaleFrames = stats.droppedStaleFrames
              self.droppedBufferFrames = stats.droppedBufferFrames
              if let sampledAt = stats.lastSampledAt {
                self.lastLiveFrameAt = sampledAt
              }
              if stats.hasFrameForCurrentEpoch && stats.sampledFrames > 0
                && !self.liveStreamState.isPausedSensitive
              {
                self.lastLiveStreamFailureAt = nil
                self.lastError = nil
                self.liveStreamState = .active(
                  target: targetLabel,
                  sampledFrames: stats.sampledFrames,
                  droppedIdleFrames: stats.droppedIdleFrames,
                  lastSampledAt: stats.lastSampledAt
                )
              } else if !self.liveStreamState.isSuspended && !self.liveStreamState.isPausedSensitive {
                let startedAt: Date
                if case .warming(_, let existing, _) = self.liveStreamState {
                  startedAt = existing
                } else {
                  startedAt = Date()
                }
                self.liveStreamState = .warming(
                  target: targetLabel,
                  startedAt: startedAt,
                  reason: "Waiting for first frame"
                )
              }
              self.status = LiveObservationRouter.captureStatus(
                for: self.liveStreamState,
                mode: modeSnapshot,
                targetLabel: targetLabel,
                isRecording: stats.isRecording,
                recordingSeconds: stats.recordingSeconds
              )
              self.onStatusMessage?(self.status.label)
            }
          },
          onEvent: { [weak self] event in
            Task { @MainActor [weak self] in
              guard let self, self.activeTaskID == taskID, self.liveSessionID == instanceID else { return }
              switch event {
              case .signalIdle, .signalBlank:
                break
              case .suspended(let reason):
                self.liveStreamState = .suspended(target: targetLabel, reason: reason)
                self.status = LiveObservationRouter.captureStatus(
                  for: self.liveStreamState,
                  mode: modeSnapshot,
                  targetLabel: targetLabel,
                  isRecording: recordingSnapshot,
                  recordingSeconds: 0
                )
                self.onStatusMessage?(self.status.label)
              case .sensitiveAbort(let reason):
                self.stateGeneration &+= 1
                self.lastAuthorizedStateGeneration = nil
                self.lastAuthorizedCapturedAt = nil
                self.clearPendingConsent(notifyDismissed: true)
                self.liveSession = nil
                self.liveSessionID = nil
                self.liveStreamState = .pausedSensitive(reason: reason)
                self.status = .pausedSensitive(reason: reason)
                self.onStatusMessage?(self.status.label)
              case .stopped(let reason):
                self.liveSession = nil
                self.liveSessionID = nil
                self.lastLiveStreamFailureAt = Date()
                self.lastError = reason
                self.liveStreamState = .unavailable(reason: reason)
                self.status = LiveObservationRouter.captureStatus(
                  for: self.liveStreamState,
                  mode: modeSnapshot,
                  targetLabel: targetLabel,
                  isRecording: false,
                  recordingSeconds: 0
                )
                self.onStatusMessage?(self.status.label)
              }
            }
          },
          onError: { [weak self] message in
            Task { @MainActor [weak self] in
              guard let self, self.activeTaskID == taskID, self.liveSessionID == instanceID else { return }
              self.liveSession = nil
              self.liveSessionID = nil
              self.lastError = message
              if self.liveStreamState.isPausedSensitive {
                self.status = .pausedSensitive(reason: message)
              } else {
                self.lastLiveStreamFailureAt = Date()
                self.liveStreamState = .unavailable(reason: message)
                self.status = LiveObservationRouter.captureStatus(
                  for: self.liveStreamState,
                  mode: modeSnapshot,
                  targetLabel: targetLabel,
                  isRecording: false,
                  recordingSeconds: 0
                )
              }
              self.onStatusMessage?(self.status.label)
            }
          },
          onReplayFinished: { [weak self] record in
            Task { @MainActor [weak self] in
              guard let self else { return }
              if self.replayStore.videoURL(for: record) != nil {
                self.lastReplay = record
              }
              self.replays = self.replayStore.list()
            }
          }
        )
        liveSession = session
        liveSessionID = instanceID
        if policy.target == .frontTaskWindow {
          activeTarget = ActiveCaptureTarget(
            appName: resolved.meta.targetAppName,
            bundleID: resolved.meta.targetBundleID,
            pid: resolved.meta.targetPID,
            windowTitle: activeTarget?.windowTitle,
            windowID: resolved.meta.targetWindowID,
            scopeKey: resolved.meta.targetScopeKey
          )
        }
        liveStreamState = .warming(target: targetLabel, startedAt: Date(), reason: "Connecting stream")
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: modeSnapshot,
          targetLabel: targetLabel,
          isRecording: recordingSnapshot,
          recordingSeconds: 0
        )
        onStatusMessage?(status.label)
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
        // Remain in `.warming` until the first `.complete` frame arrives for this epoch.
        if !liveStreamState.isActive && !liveStreamState.isSuspended && !liveStreamState.isPausedSensitive {
          let startedAt: Date
          if case .warming(_, let existing, _) = liveStreamState {
            startedAt = existing
          } else {
            startedAt = Date()
          }
          liveStreamState = .warming(target: targetLabel, startedAt: startedAt, reason: "Waiting for first frame")
          status = LiveObservationRouter.captureStatus(
            for: liveStreamState,
            mode: modeSnapshot,
            targetLabel: targetLabel,
            isRecording: recordingSnapshot,
            recordingSeconds: 0
          )
          onStatusMessage?(status.label)
        }
      } catch ScreenCaptureServiceError.targetExcluded(let name) {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        liveSession = nil
        liveSessionID = nil
        liveStreamState = .pausedSensitive(reason: "\(name) is excluded")
        status = .pausedSensitive(reason: "\(name) is excluded")
        onStatusMessage?(status.label)
      } catch ScreenCaptureServiceError.permissionDenied {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        permissionGranted = false
        liveSession = nil
        liveSessionID = nil
        liveStreamState = .unavailable(reason: "Screen Recording permission is off")
        status = .permissionDenied("Screen Recording off · Using Accessibility fallback")
        onStatusMessage?(status.label)
      } catch ScreenCaptureServiceError.targetNotFound(let label) {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        liveSession = nil
        liveSessionID = nil
        lastLiveStreamFailureAt = Date()
        let reason = "Target not found: \(label)"
        lastError = reason
        liveStreamState = .unavailable(reason: reason)
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: policy.mode,
          targetLabel: label,
          isRecording: false,
          recordingSeconds: 0
        )
        onStatusMessage?(status.label)
      } catch is CancellationError {
        return
      } catch {
        guard activeTaskID == taskID, stateGeneration == generation else { return }
        liveSession = nil
        liveSessionID = nil
        lastLiveStreamFailureAt = Date()
        lastError = error.localizedDescription
        liveStreamState = .unavailable(reason: error.localizedDescription)
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: policy.mode,
          targetLabel: policy.target.displayLabel,
          isRecording: false,
          recordingSeconds: 0
        )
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
      // Hard invariant: Live mode NEVER calls `captureStill`.
      if policy.mode == .live {
        guard !ScreenCaptureService.isSecureInputActive() else {
          liveStreamState = .pausedSensitive(reason: "Secure input active")
          status = .pausedSensitive(reason: "Secure input active")
          return
        }
        guard let taskID = activeTaskID,
          let session = liveSession,
          session.taskID == taskID,
          let sampled = session.takeLatestFreshFrame(maxAge: policy.maxFrameAgeSeconds),
          LiveObservationRouter.isFrameEligible(
            sampled,
            expectedSource: .liveSample,
            policy: policy,
            currentTarget: activeTarget ?? ActiveCaptureTarget(
              appName: policy.target.displayLabel,
              windowTitle: nil,
              windowID: nil,
              scopeKey: policy.target.scopeKey
            ),
            sessionPID: session.meta.targetPID,
            taskID: taskID,
            allowedApps: activeAllowedApps
          )
        else {
          let message = "Live mode never falls back to still capture. \(liveStreamState.summary). Switch to Screenshot mode for an on-demand still preview."
          lastError = message
          onStatusMessage?(message)
          return
        }
        pendingPreviewFrame = sampled
        pendingConsentTaskID = taskID
        pendingConsentSelection = currentSelection()
        pendingConsentRequestID = nil
        pendingPreviewGeneration = stateGeneration
        pendingConsentReason = "Live frame preview ready. Nothing is sent until you approve."
        showsConsentSheet = true
        lastError = nil
        return
      }
      let gen = stateGeneration
      let taskID = activeTaskID
      let policySnapshot = policy
      let selectionSnapshot = currentSelection()
      status = .capturingStill(target: policy.target.displayLabel)
      do {
        let result = try await ScreenCaptureService.captureStill(
          policy: policySnapshot,
          frontTaskAppName: activeTarget?.appName,
          frontTaskBundleID: activeTarget?.bundleID,
          frontTaskPID: activeTarget?.pid,
          frontTaskWindowTitle: activeTarget?.windowTitle,
          allowedTaskApps: activeAllowedApps,
          taskID: taskID
        )
        guard !Task.isCancelled,
          stateGeneration == gen,
          activeTaskID == taskID,
          policy == policySnapshot,
          policy.mode.allowsStillCapture,
          !ScreenCaptureService.isSecureInputActive(),
          !policy.exclusions.isExcludedWindow(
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
        pendingConsentReason = "Preview ready. Nothing is sent until you approve."
        showsConsentSheet = true
        lastError = nil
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
    lastAuthorizedCapturedAt = nil
    resetLiveStreamState()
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
    lastAuthorizedCapturedAt = nil
    resetLiveStreamState()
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

    let running = resolveRunningApp(named: screen.app)
    let hasSecureField = VisualAdaptationPolicy.hasSecureField(in: screen)
    var isSensitive = ScreenCaptureService.isSecureInputActive() || hasSecureField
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
            allowedTaskApps: allowedApps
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
      lastAuthorizedCapturedAt = nil
      lastLiveStreamFailureAt = nil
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
      liveStreamState = .pausedSensitive(reason: reason)
      status = .pausedSensitive(reason: reason)
      onStatusMessage?(status.label)
      return .noteOnly(reason)
    }

    if policySnapshot.target == .frontTaskWindow && !isTargetAuthorized {
      stateGeneration &+= 1
      consentGeneration &+= 1
      lastAuthorizedConsentGeneration = nil
      lastAuthorizedStateGeneration = nil
      lastAuthorizedCapturedAt = nil
      clearPendingConsent(notifyDismissed: true)
      consentStore.revokeNonProviderConsent()
      await stopLiveSession(reason: "Active app is not authorized for this task.", abortedForSensitivity: false)
      activeTarget = nil
      resetLiveStreamState()
      refreshConsentSummary()
      refreshStatus()
      return .noteOnly("Current window is not authorized for visual capture; continuing with Accessibility only.")
    }

    if targetChange == .reboundRequired || liveSessionMismatch {
      stateGeneration &+= 1
      consentGeneration &+= 1
      lastAuthorizedConsentGeneration = nil
      lastAuthorizedStateGeneration = nil
      lastAuthorizedCapturedAt = nil
      resetLiveStreamState()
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
      lastAuthorizedCapturedAt = nil
      clearPendingConsent(notifyDismissed: true)
      #if canImport(ScreenCaptureKit)
        if let session = liveSession {
          session.clearBufferedFrames()
          liveStreamState = .warming(
            target: session.meta.targetLabel,
            startedAt: Date(),
            reason: "Refreshing after window navigation"
          )
          status = LiveObservationRouter.captureStatus(
            for: liveStreamState,
            mode: policySnapshot.mode,
            targetLabel: session.meta.targetLabel,
            isRecording: policySnapshot.effectiveLocalReplayRecordingEnabled,
            recordingSeconds: 0
          )
          onStatusMessage?(status.label)
        }
      #endif
      activeTarget = currentTarget
    } else if policySnapshot.target == .frontTaskWindow {
      activeTarget = currentTarget
    }

    if declinedTaskIDs.contains(taskID) {
      return .noteOnly("Visual upload declined for this task; continuing with Accessibility only.")
    }

    let gen = stateGeneration

    if LiveObservationRouter.shouldStartContinuousStream(for: policySnapshot),
      isTargetAuthorized,
      permissionGranted
    {
      #if canImport(ScreenCaptureKit)
        if liveSession == nil,
          LiveObservationRouter.canRetryStart(lastFailureAt: lastLiveStreamFailureAt, policy: policySnapshot)
        {
          await startLiveStreamIfNeeded(taskID: taskID, generation: gen, preResolved: preResolved)
          guard activeTaskID == taskID, stateGeneration == gen, !Task.isCancelled else {
            return .noteOnly("Task or target changed; skipping stale visual context.")
          }
        }
      #else
        liveStreamState = .unavailable(reason: "ScreenCaptureKit is unavailable on this platform")
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: policySnapshot.mode,
          targetLabel: currentTarget.appName,
          isRecording: false,
          recordingSeconds: 0
        )
        onStatusMessage?(status.label)
      #endif
    }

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
      lastAuthorizedCapturedAt = nil
      clearPendingConsent(notifyDismissed: true)
      await stopLiveSession(reason: reason, abortedForSensitivity: true)
      liveStreamState = .pausedSensitive(reason: reason)
      status = .pausedSensitive(reason: reason)
      onStatusMessage?(status.label)
      return .noteOnly(reason)
    case .askUser(let question, _):
      return .askUser(question)
    case .captureLocalOnly(let preferredSource, let reason):
      #if canImport(ScreenCaptureKit)
        if permissionGranted {
          let acquired = await acquireFrame(
            preferredSource: preferredSource,
            taskID: taskID,
            expectedGeneration: gen,
            expectedTarget: currentTarget,
            allowedApps: allowedApps,
            policySnapshot: policySnapshot
          )
          guard let frame = acquired.frame else {
            return .noteOnly(acquired.fallbackReason ?? reason)
          }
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
            pendingConsentReason = reason
            return .noteOnly(reason)
          }
          let requestID = UUID()
          pendingPreviewFrame = frame
          pendingConsentTaskID = taskID
          pendingConsentSelection = selection
          pendingConsentRequestID = requestID
          pendingPreviewGeneration = gen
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
    case .captureAndAttach(let preferredSource, let reason):
      guard let selection else {
        return .noteOnly("No model selected for visual capture; continuing with Accessibility only.")
      }
      // If the user just approved the exact previewed frame (either one-time or task/provider
      // consent from the preview sheet), send THAT previewed frame instead of discarding it
      // or falling back to an unseen capture.
      let expectedSource: CaptureFrameSource? = {
        switch policySnapshot.mode {
        case .live: .liveSample
        case .screenshot: .still
        case .adaptive, .accessibility: nil
        }
      }()
      let approvedPendingFrame: CapturedFrame? = {
        guard let pending = pendingPreviewFrame,
          pendingPreviewGeneration == gen,
          consentStore.matchesOnce(frame: pending, selection: selection, taskID: taskID)
            || consentStore.matchesTaskOrProvider(
              selection: selection,
              taskID: taskID,
              targetScopeKey: pending.targetScopeKey
            ),
          LiveObservationRouter.isFrameEligible(
            pending,
            expectedSource: expectedSource,
            policy: policySnapshot,
            currentTarget: currentTarget,
            sessionPID: currentTarget.pid,
            taskID: taskID,
            allowedApps: allowedApps
          )
        else { return nil }
        return pending
      }()
      let frame: CapturedFrame?
      let fallbackReason: String?
      if let approvedPendingFrame {
        frame = approvedPendingFrame
        fallbackReason = nil
      } else {
        #if canImport(ScreenCaptureKit)
          let acquired = await acquireFrame(
            preferredSource: preferredSource,
            taskID: taskID,
            expectedGeneration: gen,
            expectedTarget: currentTarget,
            allowedApps: allowedApps,
            policySnapshot: policySnapshot
          )
          frame = acquired.frame
          fallbackReason = acquired.fallbackReason
        #else
          frame = nil
          fallbackReason = policySnapshot.mode == .live
            ? "Live stream is unavailable (ScreenCaptureKit is unavailable on this platform); continuing with Accessibility only."
            : "No visual frame was available; continuing with Accessibility only."
        #endif
      }
      guard activeTaskID == taskID,
        stateGeneration == gen,
        !Task.isCancelled,
        policy == policySnapshot,
        !ScreenCaptureService.isSecureInputActive()
      else {
        return .noteOnly("Capture cancelled, revoked, or target changed before upload; continuing with Accessibility only.")
      }
      guard let frame else {
        return .noteOnly(fallbackReason ?? "No new visual frame was available; continuing with Accessibility only.")
      }
      let verdict = VisualUploadGate.authorize(
        frame: frame,
        policy: policySnapshot,
        selection: selection,
        consentStore: consentStore,
        activeTaskID: taskID,
        allowedTargetApps: allowedApps
      )
      refreshConsentSummary()
      switch verdict {
      case .success(let authorized):
        clearPendingConsent(notifyDismissed: false)
        lastAuthorizedConsentGeneration = consentGeneration
        lastAuthorizedStateGeneration = stateGeneration
        lastAuthorizedCapturedAt = frame.capturedAt
        return .attached(authorized, note: reason)
      case .failure(let denial):
        if case .consentRequired(let message) = denial {
          let requestID = UUID()
          pendingPreviewFrame = frame
          pendingConsentTaskID = taskID
          pendingConsentSelection = selection
          pendingConsentRequestID = requestID
          pendingPreviewGeneration = gen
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

    if policy.mode == .live && frame.source != .liveSample {
      return false
    }
    if policy.mode == .screenshot && frame.source != .still {
      return false
    }
    if let capturedAt = lastAuthorizedCapturedAt {
      let now = Date()
      guard capturedAt <= now.addingTimeInterval(5),
        now.timeIntervalSince(capturedAt) <= policy.maxFrameAgeSeconds
      else { return false }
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
    private func acquireFrame(
      preferredSource: CaptureFrameSource,
      taskID: UUID,
      expectedGeneration: UInt64,
      expectedTarget: ActiveCaptureTarget,
      allowedApps: Set<String>,
      policySnapshot: CapturePolicy
    ) async -> (frame: CapturedFrame?, fallbackReason: String?) {
      guard activeTaskID == taskID,
        stateGeneration == expectedGeneration,
        !Task.isCancelled
      else {
        return (nil, "Task or target changed; skipping visual capture.")
      }

      let isSensitiveNow = ScreenCaptureService.isSecureInputActive()
      let isExcludedNow = CaptureTargetTracker.isTargetExcluded(
        policy: policySnapshot,
        screenApp: expectedTarget.appName,
        screenBundleID: expectedTarget.bundleID,
        resolvedWindowID: expectedTarget.windowID
      )

      let activeSession = liveSession.flatMap { $0.taskID == taskID ? $0 : nil }
      let bufferedFrame = policySnapshot.mode.allowsLiveStream
        ? activeSession?.takeLatestFreshFrame(maxAge: policySnapshot.maxFrameAgeSeconds)
        : nil

      let acquisition = LiveObservationRouter.decideAcquisition(
        policy: policySnapshot,
        preferredSource: preferredSource,
        liveStreamState: liveStreamState,
        bufferedLiveFrame: bufferedFrame,
        currentTarget: expectedTarget,
        sessionPID: activeSession?.meta.targetPID,
        taskID: taskID,
        allowedApps: allowedApps,
        isSensitiveContext: isSensitiveNow,
        isTargetExcluded: isExcludedNow
      )

      switch acquisition {
      case .useLiveFrame(let frame, _):
        return (frame, nil)

      case .fallbackToAccessibility(let reason):
        return (nil, reason)

      case .captureStill:
        // Defense in depth: Live mode can never reach `captureStill`.
        guard policySnapshot.mode.allowsStillCapture else {
          return (nil, "Live mode never falls back to still capture; continuing with Accessibility only.")
        }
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
            taskID: taskID
          )
          guard activeTaskID == taskID,
            stateGeneration == expectedGeneration,
            !Task.isCancelled,
            policy == policySnapshot,
            !ScreenCaptureService.isSecureInputActive(),
            LiveObservationRouter.isFrameEligible(
              result.frame,
              expectedSource: .still,
              policy: policySnapshot,
              currentTarget: expectedTarget,
              sessionPID: result.meta.targetPID,
              taskID: taskID,
              allowedApps: allowedApps
            )
          else {
            refreshStatus()
            return (nil, "Captured still frame became stale or mismatched; continuing with Accessibility only.")
          }
          refreshStatus()
          return (result.frame, nil)
        } catch is CancellationError {
          refreshStatus()
          return (nil, "Visual capture cancelled; continuing with Accessibility only.")
        } catch {
          guard activeTaskID == taskID, stateGeneration == expectedGeneration else {
            return (nil, "Task or target changed; skipping visual capture.")
          }
          lastError = error.localizedDescription
          status = .failed(error.localizedDescription)
          return (nil, "Still capture failed (\(error.localizedDescription)); continuing with Accessibility only.")
        }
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
      if liveSession != nil && liveStreamState.isActive { return }
    #endif
    if policy.mode == .live || (policy.mode == .adaptive && policy.effectiveLocalReplayRecordingEnabled) {
      switch liveStreamState {
      case .idle:
        break
      case .warming, .active, .suspended, .unavailable, .pausedSensitive:
        let targetLabel = activeTarget?.appName ?? policy.target.displayLabel
        status = LiveObservationRouter.captureStatus(
          for: liveStreamState,
          mode: policy.mode,
          targetLabel: targetLabel,
          isRecording: policy.effectiveLocalReplayRecordingEnabled,
          recordingSeconds: 0
        )
        return
      }
    }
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
