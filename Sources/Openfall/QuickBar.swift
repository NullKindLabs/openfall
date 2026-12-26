import AppKit
import AVFoundation
import Carbon.HIToolbox
import OpenfallCore
import SwiftUI

/// The compact Windwake Airflow overlay that ⌥Space opens over any app, and the ear for the wake phrase.
/// Non-activating so it never steals frontmost focus merely to display progress; stays in sync with
/// `AgentLoop` so there is one state source and no duplicate bars.
@MainActor @Observable final class QuickBar {
  private(set) var text = ""
  private(set) var message = ""
  private(set) var isListening = false
  /// Off after the user silenced the microphone; on again for each opening.
  @ObservationIgnored private var wantsVoice = true
  /// A spoken request is shown for a moment before it starts, so that a mishearing can be stopped.
  private(set) var isStarting = false
  /// How long that grace moment is.
  private(set) var startDelay = Duration.zero
  private(set) var hotKeyWorks = false
  private(set) var lastRequest = ""
  let mic: MicListener

  var usesHotKey: Bool { didSet { save("quickBarHotKey", usesHotKey); updateHotKey() } }
  var listensForName: Bool { didSet { save("listenForName", listensForName); updateMic() } }
  /// Waits longer before a spoken request starts.
  var isPatient: Bool { didSet { save("waitsLonger", isPatient); updateMic() } }

  /// The task on show, if any.
  @ObservationIgnored var task: AgentLoop?
  /// Live observation status reported by `DesktopWorld.onStatus`.
  var observationStatus = ""

  /// Starts the agent for a request made over an app; returns why it cannot.
  @ObservationIgnored var startAgent: ((_ goal: String, _ front: String?) -> String?)?
  @ObservationIgnored var stopAgent: (() -> Void)?
  @ObservationIgnored var isAgentActive: (() -> Bool)?
  /// Integration hook (v0.0.5 steering): accepts a live redirect instruction while a task runs.
  /// Returns `nil` when accepted, or a user-facing error message if rejected (instruction stays queued).
  @ObservationIgnored var steerAgent: ((_ instruction: String) -> String?)?
  @ObservationIgnored var agentSessionSnapshot: (() -> AgentSessionSnapshot?)?
  /// Preferred steering hook carrying the pending instruction ID and typed/voice source for
  /// deduplication and complete-clause validation. Falls back to `steerAgent` when nil.
  @ObservationIgnored var steerAgentWithSource:
    ((_ instruction: String, _ id: UUID, _ source: PendingBusyInstruction.Source) -> String?)?
  /// Optional override advertising live steering availability; defaults to a wired steering hook.
  @ObservationIgnored var isSteeringSupported: (() -> Bool)?
  /// Integration hook (v0.0.5 voice): optional handlers for local pause/resume controls.
  @ObservationIgnored var pauseAgent: ((_ id: UUID) -> String?)?
  @ObservationIgnored var resumeAgent: ((_ id: UUID) -> String?)?
  /// Integration hook (v0.0.5 voice): optional handler for explicitly verified safe clauses.
  /// Returns `true` when executed. Partial drafts never invoke this handler.
  @ObservationIgnored var safeClauseHandler: ((_ text: String, _ id: UUID) -> Bool)?
  /// Integration hook (v0.0.5 transport/cancellation): cancels in-flight remote requests on Stop.
  /// Never called by `dismiss()`.
  @ObservationIgnored var cancelInFlightRequests: ((_ reason: String) -> Void)?
  /// Integration hook (v0.0.5 capture): halts active screen capture on Stop. Never called by `dismiss()`.
  @ObservationIgnored var stopCapture: ((_ reason: String) -> Void)?
  /// Integration hook (v0.0.5 consent): ends the real visual session on stop/close/terminal paths.
  @ObservationIgnored var endVisualSession: ((_ reason: String) -> Void)?
  /// Integration hook (v0.0.5 voice): forwards measured speech-to-text duration in milliseconds.
  @ObservationIgnored var onSpeechLatency: ((_ milliseconds: Int) -> Void)?
  /// Receives measured lifecycle performance snapshots on completion/stop.
  @ObservationIgnored var onPerformance: ((PerformanceFeedback) -> Void)?
  /// Integration hook (v0.0.5 consent): optional concise summary of pending visual/permission consent.
  @ObservationIgnored var pendingConsentSummary: () -> String? = { nil }
  /// The user's own sites, for requests such as "open my CI dashboard".
  @ObservationIgnored var sites: () -> SiteBook = { SiteBook() }
  /// A request that needed no task, and what came of it.
  @ObservationIgnored var onInstant: ((_ request: String, _ result: String) -> Void)?
  /// Called when the bar opens.
  @ObservationIgnored var onOpen: (() -> Void)?
  /// Optional integration hooks for Workstreams 3 & 5 (wired by `AppModel`).
  @ObservationIgnored var aiSummary: () -> String = { "AI · Remote text" }
  /// Optional override for the footer speech label; defaults to `speechStatusSummary.footerLabel`.
  @ObservationIgnored var speechSummary: (() -> String)?
  /// Supplies app-level microphone permission state (kept in sync with `AppModel.checkPermissions()`).
  @ObservationIgnored var microphonePermissionOverride: (() -> MicrophonePermissionState)?
  #if DEBUG
    /// Test-only readiness/capture hooks used by `BarSmoke` and `HomeSmoke`.
    @ObservationIgnored var speechReadinessOverride: (() -> SpeechReadinessSnapshot)?
    @ObservationIgnored var isSpeechRefreshingOverride: (() -> Bool)?
    @ObservationIgnored var micIsCapturingOverride: (() -> Bool)?
    @ObservationIgnored var micIsStartingOverride: (() -> Bool)?
  #endif
  /// Origin of the current or most recent agent run (captured before `AgentController` clears selection).
  @ObservationIgnored var agentOrigin: () -> TaskOrigin = { .unknown }
  @ObservationIgnored var openAISettings: (() -> Void)?
  @ObservationIgnored var openSpeechSettings: (() -> Void)?
  @ObservationIgnored var openAccessibilitySettings: (() -> Void)?
  @ObservationIgnored var openMicrophoneSettings: (() -> Void)?
  @ObservationIgnored var openVisualConsent: (() -> Void)?
  @ObservationIgnored var onRetry: ((String) -> Void)?
  /// Origin of the most recent local instant command completed directly in the bar.
  private(set) var lastLocalOutcomeOrigin: TaskOrigin = .localCommand
  /// True after the user explicitly tried voice while local speech or microphone access was unavailable.
  private(set) var voiceUnavailableNotice = false
  @ObservationIgnored private var lastUnavailableMessage = ""
  /// True when `message` is a provider start blocker that should offer Settings → AI.
  private(set) var messageNeedsAISettings = false
  /// Opens an app or address at once. Replaced in checks.
  @ObservationIgnored var perform: (BarRoute, NSRunningApplication?) async throws -> Void = QuickBar.run

  @ObservationIgnored private(set) var panel: NSPanel?
  @ObservationIgnored private var intake = CommandIntake()
  @ObservationIgnored private var countdown: Task<Void, Never>?
  @ObservationIgnored private var hotKey: EventHotKeyRef?
  @ObservationIgnored private var handler: EventHandlerRef?
  @ObservationIgnored private let isCheck: Bool
  /// The last request that opened something by voice. "And …" right after it belongs to it.
  @ObservationIgnored private var opened: (request: String, at: ContinuousClock.Instant)?
  /// True after the user dismissed the overlay while a task keeps running.
  private(set) var isDismissedWhileActive = false
  /// Interim transcript preview kept separate from committed typed text.
  private(set) var partialTranscript: PartialTranscriptState?
  /// Queued or failed-redirect instructions retained so busy submissions are never silently dropped.
  private(set) var pendingBusyInstructions: [PendingBusyInstruction] = []
  /// Active live redirect instruction sent via `steerAgent`.
  private(set) var activeRedirect: PendingBusyInstruction?
  /// Explicit feedback shown when an instruction is queued, blocked, or redirected.
  private(set) var busyNotice = ""
  /// Measured lifecycle performance for the current or most recent run.
  private(set) var performance: PerformanceFeedback?
  @ObservationIgnored private var runStartedAt: ContinuousClock.Instant?
  @ObservationIgnored private var pendingSTTMs: Int?
  @ObservationIgnored private var lastStartDelayMs: Int?
  @ObservationIgnored private var stopHooksHandledByCaller = false
  private struct HandledSafeClause {
    let id: UUID
    let text: String
    let appendedToAgent: Bool
  }
  private enum FinalTextDecision {
    case suppress(message: String?)
    case replace(String)
  }
  @ObservationIgnored private var handledSafeClauseIDs: Set<UUID> = []
  @ObservationIgnored private var handledSafeClauses: [HandledSafeClause] = []
  @ObservationIgnored private var activePartialUtteranceID: UUID?
  @ObservationIgnored private var pendingFinalTextDecision: FinalTextDecision?
  /// Finalized fragments from busy and idle speech accumulate in one bounded, deduplicated turn.
  @ObservationIgnored private var voiceTurnBuffer = VoiceTurnBuffer()
  /// Reconciles spoken names with spelled confirmations before a turn is routed.
  @ObservationIgnored private var spokenNameReconciler = SpokenNameReconciler()
  @ObservationIgnored private var pendingVoiceTurnID: UUID?
  @ObservationIgnored private var voiceDraftText: String?
  @ObservationIgnored private var pendingSpellingTurnText: String?
  @ObservationIgnored private var pendingSpellingTurnID: UUID?
  @ObservationIgnored private var pendingSpellingIsUncertain = false
  @ObservationIgnored private var pendingFinalUtteranceID: UUID?
  @ObservationIgnored private var pendingFinalOriginClauseID: UUID?
  @ObservationIgnored private var pendingFinalIsUncertain = false
  @ObservationIgnored private var pendingFinalEmittedClauseIDs: [UUID] = []
  /// Stable IDs of recent stable clauses and final turns (bounded) prevent duplicate deliveries
  /// from minting fresh IDs or re-running local controls.
  @ObservationIgnored private var stableClauseTextByID: [UUID: String] = [:]
  @ObservationIgnored private var stableClauseIDOrder: [UUID] = []
  @ObservationIgnored private var recentFinalTurnIDs: [String: (id: UUID, at: ContinuousClock.Instant)] = [:]
  @ObservationIgnored private var recentFinalTurnOrder: [String] = []
  @ObservationIgnored private var executedLocalVoiceIDs: Set<UUID> = []
  @ObservationIgnored private var executedLocalVoiceOrder: [UUID] = []
  /// Stable clause IDs already offered to the display/execution path (bounded).
  @ObservationIgnored private var seenStableClauseIDs: Set<UUID> = []
  @ObservationIgnored private var seenStableClauseOrder: [UUID] = []
  /// Safe clause IDs already claimed for handler execution (bounded, survives utterance resets).
  @ObservationIgnored private var claimedSafeClauseIDs: Set<UUID> = []
  @ObservationIgnored private var claimedSafeClauseOrder: [UUID] = []
  /// Early local-action dedup and the single early candidate for the current utterance.
  @ObservationIgnored private var earlyActionEvaluatedUtteranceID: UUID?
  @ObservationIgnored private var earlyCandidateClauseID: UUID?
  @ObservationIgnored private var earlyDispatchedClauseIDs: Set<UUID> = []
  @ObservationIgnored private var earlyDispatchedClauseOrder: [UUID] = []
  @ObservationIgnored private var earlyDispatchedActionKeys: Set<String> = []
  @ObservationIgnored private var earlyActionNoticeToken: UUID?
  /// Waiting for a spoken answer to the agent's question.
  var isAnswering: Bool {
    hasQuestion && isVoiceReady
      && (isOpen ? isActivelyListening : wasSpoken && listensForName && isEffectivelyCapturing)
  }
  private var hasQuestion = false
  @ObservationIgnored var answerAgent: ((String) -> Void)?
  @ObservationIgnored private var wasSpoken = false
  /// Opened by the wake phrase: that phrase is the start of the request and must be kept.
  @ObservationIgnored private var wasSummoned = false

  var currentSpeechReadiness: SpeechReadinessSnapshot {
    #if DEBUG
      if let speechReadinessOverride { return speechReadinessOverride() }
    #endif
    return mic.speechReadinessSnapshot
  }

  var currentMicPermission: MicrophonePermissionState {
    if let microphonePermissionOverride { return microphonePermissionOverride() }
    if isCheck { return .authorized }
    return .from(AVCaptureDevice.authorizationStatus(for: .audio))
  }

  var speechStatusSummary: SpeechStatusSummary {
    #if DEBUG
      let refreshing = isSpeechRefreshingOverride?() ?? mic.isSpeechRefreshing
    #else
      let refreshing = mic.isSpeechRefreshing
    #endif
    return SpeechStatusSummary.from(
      readiness: currentSpeechReadiness,
      isRefreshing: refreshing,
      micStatus: currentMicPermission
    )
  }

  var isVoiceReady: Bool { speechStatusSummary.isReady }

  private var isEffectivelyCapturing: Bool {
    #if DEBUG
      if let micIsCapturingOverride { return micIsCapturingOverride() }
    #endif
    return isCheck || mic.isCapturing
  }

  /// True only while permission request or `AVAudioEngine` startup is in progress (never live yet).
  var isStartingMicrophone: Bool {
    guard isOpen, isListening, isVoiceReady else { return false }
    #if DEBUG
      if let micIsStartingOverride { return micIsStartingOverride() && !isEffectivelyCapturing }
    #endif
    guard !isCheck else { return false }
    return mic.isStartingAudio && !mic.isCapturing
  }

  /// True only when speech is ready, microphone access isn't blocked, and audio is genuinely capturing
  /// (or in synthetic `--check-bar` mode with ready speech).
  var isActivelyListening: Bool {
    guard isOpen, isListening, isVoiceReady else { return false }
    return isEffectivelyCapturing
  }

  /// Foreground, intentionally opened voice input. Ambient wake-name listening and a dismissed
  /// overlay are deliberately excluded so stable clauses never execute in the background.
  var isIntentionalVoiceInput: Bool {
    isOpen && isListening && wantsVoice && isActivelyListening && !isDismissedWhileActive
  }

  /// Verified safe clauses may route only to an intentional foreground request, never while a
  /// countdown, confirmation, question, or visual-consent prompt owns the interaction.
  var acceptsVoiceSafeClauses: Bool {
    isIntentionalVoiceInput && !isStarting && !isConfirming && !isAsking
      && !isVisualConsentPending && !hasQuestion
  }

  /// A buffered final turn or pending spelled name must finish before stable clauses execute;
  /// otherwise a mid-turn stable fragment like "Devansh." would steer a task before the final turn.
  private var hasPendingVoiceTurnOrSpelling: Bool {
    !voiceTurnBuffer.isEmpty || pendingVoiceTurnID != nil
      || pendingSpellingTurnText != nil || pendingSpellingTurnID != nil
  }

  #if DEBUG
    /// Injects deterministic speech readiness and simulated microphone capture state in smoke tests.
    func setVoiceTestState(
      readiness: SpeechReadinessSnapshot? = nil,
      isRefreshing: Bool = false,
      micPermission: MicrophonePermissionState = .authorized,
      isCapturing: Bool = true,
      isStarting: Bool = false
    ) {
      speechReadinessOverride = readiness.map { snapshot in { snapshot } }
      isSpeechRefreshingOverride = { isRefreshing }
      microphonePermissionOverride = { micPermission }
      micIsCapturingOverride = { isCapturing }
      micIsStartingOverride = { isStarting }
      syncVoiceReadiness()
    }
  #endif

  var voiceAvailability: VoiceAvailability {
    let summary = speechStatusSummary
    if summary.effectiveReadiness == .checking { return .checking }
    if currentMicPermission.isBlocked { return .microphoneBlocked(currentMicPermission) }
    if !summary.isReady { return .speechUnavailable(summary.effectiveReadiness) }
    if isStartingMicrophone { return .startingMicrophone }
    return .ready
  }

  var currentAgentOrigin: TaskOrigin {
    guard let task, task.state != .idle else { return .unknown }
    return agentOrigin()
  }

  var isTaskActive: Bool {
    isAgentActive?() == true || task?.state.isActive == true
  }

  var isConfirming: Bool {
    if case .confirming = task?.state { return true }
    return false
  }

  var isAsking: Bool {
    if case .asking = task?.state { return true }
    return false
  }

  var isVisualConsentPending: Bool {
    task?.pendingVisualConsentID != nil
  }

  /// Live host/prompt state used to gate spoken directives on both stable and final paths.
  private var voiceDirectiveHostState: VoiceDirectiveHostState {
    let snapshot = agentSessionSnapshot?()
    let visual = isVisualConsentPending || snapshot?.pendingVisualConsentID != nil
    let confirming = isConfirming || snapshot?.pendingConfirmationID != nil
    let asking =
      snapshot?.pendingQuestionID != nil || (isAsking && !visual) || hasQuestion
    return VoiceDirectiveHostState(
      isTaskActive: isTaskActive || snapshot?.phase.isActive == true,
      isPaused: snapshot?.isPaused == true,
      isConfirming: confirming,
      isAsking: asking,
      isVisualConsentPending: visual
    )
  }

  var canSteer: Bool {
    guard steerAgent != nil || steerAgentWithSource != nil else { return false }
    return (isSteeringSupported?() ?? true) && isTaskActive && !isConfirming && !isAsking
  }

  var interaction: InteractionPresentation {
    let failedCategory: FailureCategory?
    let taskCompleted: Bool
    let taskCancelled: Bool
    switch phase {
    case .failed(let reason, let origin):
      failedCategory = FailureDiagnostics.classify(reason: reason, origin: origin).category
      taskCompleted = false
      taskCancelled = false
    case .completed:
      failedCategory = nil
      taskCompleted = true
      taskCancelled = false
    case .cancelled:
      failedCategory = nil
      taskCompleted = false
      taskCancelled = true
    default:
      failedCategory = nil
      taskCompleted = false
      taskCancelled = false
    }
    return InteractionPresentation.resolve(
      InteractionInput(
        hasActiveTask: isTaskActive,
        isConfirming: isConfirming,
        isAsking: isAsking,
        isVisualConsent: isVisualConsentPending,
        isActivelyListening: isActivelyListening,
        isStartingMicrophone: isStartingMicrophone,
        micPermission: currentMicPermission,
        isTranscribing: mic.isTranscribing,
        isStartingCountdown: isStarting,
        startDelayMs: lastStartDelayMs,
        isPatient: isPatient,
        hasDraft: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        canSteer: canSteer,
        activeRedirectText: activeRedirect?.text,
        pendingBusyCount: pendingBusyInstructions.count,
        origin: currentAgentOrigin,
        taskCompleted: taskCompleted,
        taskCancelled: taskCancelled,
        failedCategory: failedCategory,
        detail: observationStatus
      )
    )
  }

  /// Unified UI phase mapped from this bar and its attached `AgentLoop`.
  var phase: TaskPhase { TaskPhase.from(bar: self, loop: task) }

  init(isCheck: Bool = false, speech: LocalSpeechService? = nil) {
    self.isCheck = isCheck
    self.mic = MicListener(speech: speech)
    let defaults = UserDefaults.standard
    usesHotKey = isCheck ? false : defaults.object(forKey: "quickBarHotKey") as? Bool ?? true
    listensForName = isCheck ? false : defaults.bool(forKey: "listenForName")
    isPatient = isCheck ? false : defaults.bool(forKey: "waitsLonger")
    mic.onText = { [weak self] in self?.handleFinalTranscript($0) }
    mic.onPartialOutcome = { [weak self] outcome in self?.applyPartialOutcome(outcome) }
    mic.hasCommittedClause = { [weak self] in self?.handledSafeClauses.isEmpty == false }
    mic.onFinalOutcome = { [weak self] outcome in
      self?.applyFinalOutcome(outcome)
      // Final clauses are display-only (`.finalTranscript`); never execute them here.
      self?.applyStableClauses(outcome.stableClauses)
    }
    mic.onPartialDisplayCleared = { [weak self] _ in self?.clearPartialTranscript() }
    mic.onTranscript = { [weak self] transcript in
      guard let ms = transcript.totalElapsedMs ?? transcript.workerElapsedMs, ms > 0,
        ms <= UInt64(Int.max)
      else { return }
      self?.recordSpeechLatency(milliseconds: Int(ms))
    }
    mic.onNothing = { [weak self] in self?.heardNothing() }
    mic.onProblem = { [weak self] in
      guard let self else { return }
      self.message = FailureDiagnostics.sanitize($0)
      // One failed phrase is no reason to stop; a missing microphone or speech runtime is.
      if (!self.mic.isOn || !self.isVoiceReady), !self.isCheck {
        self.isListening = false
        self.wantsVoice = false
      }
      if !self.isVoiceReady {
        self.voiceUnavailableNotice = true
        self.lastUnavailableMessage = self.message
        self.isListening = false
        self.wantsVoice = false
      }
    }
  }

  private func save(_ key: String, _ value: Bool) {
    if !isCheck { UserDefaults.standard.set(value, forKey: key) }
  }

  /// Call once the window is there.
  func activate() {
    updateHotKey()
    updateMic()
  }

  // MARK: Shortcut

  private func updateHotKey() {
    if let hotKey { UnregisterEventHotKey(hotKey) }
    hotKey = nil
    hotKeyWorks = false
    guard usesHotKey else { return }
    if handler == nil {
      var kind = EventTypeSpec(
        eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      InstallEventHandler(
        GetApplicationEventTarget(),
        { _, _, context in
          guard let context else { return noErr }
          let bar = Unmanaged<QuickBar>.fromOpaque(context).takeUnretainedValue()
          MainActor.assumeIsolated { bar.toggle() }
          return noErr
        }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }
    let id = EventHotKeyID(signature: 0x4F50_464C, id: 1)
    hotKeyWorks =
      RegisterEventHotKey(
        UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKey) == noErr
  }

  // MARK: Opening

  /// Open as the floating bar, or inside the main window.
  private(set) var isOpen = false
  private(set) var isDocked = false
  /// The page of the main window that has the microphone and the field is on screen.
  @ObservationIgnored var isHomeShown = false

  func toggle() {
    if isOpen { return dismiss() }
    open(docked: isHomeShown && NSApp.isActive && AppDelegate.window?.isKeyWindow == true)
  }

  private func resetVoiceTurnState() {
    voiceTurnBuffer.reset()
    spokenNameReconciler.reset()
    pendingVoiceTurnID = nil
    pendingSpellingTurnText = nil
    pendingSpellingTurnID = nil
    pendingSpellingIsUncertain = false
    pendingFinalUtteranceID = nil
    pendingFinalOriginClauseID = nil
    pendingFinalIsUncertain = false
    pendingFinalEmittedClauseIDs.removeAll()
    voiceDraftText = nil
  }

  private func clearActiveVoiceTurn() {
    voiceTurnBuffer.stop()
    spokenNameReconciler.reset()
    pendingVoiceTurnID = nil
    pendingSpellingTurnText = nil
    pendingSpellingTurnID = nil
    pendingSpellingIsUncertain = false
    pendingFinalUtteranceID = nil
    pendingFinalOriginClauseID = nil
    pendingFinalIsUncertain = false
    pendingFinalEmittedClauseIDs.removeAll()
    clearVoiceDraft()
  }

  private func clearVoiceDraft() {
    if let draft = voiceDraftText, text == draft {
      text = ""
    }
    voiceDraftText = nil
  }

  private func setVoiceDraft(_ value: String) {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    if !text.isEmpty, text != voiceDraftText { return }
    text = trimmed
    voiceDraftText = trimmed
    wasSpoken = false
  }

  private func consumePendingFinalMetadata() -> (UUID?, UUID?, Bool) {
    let utteranceID = pendingFinalUtteranceID
    let originClauseID = pendingFinalOriginClauseID
    let uncertain = pendingFinalIsUncertain
    pendingFinalUtteranceID = nil
    pendingFinalOriginClauseID = nil
    pendingFinalIsUncertain = false
    pendingFinalEmittedClauseIDs.removeAll()
    return (utteranceID, originClauseID, uncertain)
  }

  private func resetVoiceUtteranceTracking() {
    handledSafeClauseIDs.removeAll()
    handledSafeClauses.removeAll()
    activePartialUtteranceID = nil
    pendingFinalTextDecision = nil
    earlyActionEvaluatedUtteranceID = nil
    earlyCandidateClauseID = nil
    earlyDispatchedActionKeys.removeAll()
    earlyActionNoticeToken = nil
    stableClauseTextByID.removeAll()
    stableClauseIDOrder.removeAll()
    resetVoiceTurnState()
  }

  /// `docked` uses the main window instead of the floating bar, for as long as it is in front.
  func open(docked: Bool = false, listens: Bool = true) {
    guard !isOpen else { return }
    let busy = isTaskActive
    isOpen = true
    isDocked = docked
    isDismissedWhileActive = false
    resetVoiceUtteranceTracking()
    text = ""
    message = busy ? workingMessage : ""
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    partialTranscript = nil
    if !busy { busyNotice = "" }
    wasSpoken = false
    wantsVoice = listens && isVoiceReady
    onOpen?()
    if docked {
      // Never allow a stale floating bar while docked in the main window.
      hidePanel()
    } else {
      show()
    }
    if listens, isVoiceReady { listen() }
  }

  /// Hides the overlay and stops foreground listening WITHOUT stopping an active task
  /// or discarding queued instructions.
  func dismiss() {
    pauseStart()
    isListening = false
    isOpen = false
    isDocked = false
    isDismissedWhileActive = isTaskActive
    partialTranscript = nil
    clearVoiceDraft()
    activeRedirect = nil
    busyNotice = ""
    resetVoiceUtteranceTracking()
    mic.forget()
    updateMic()
    if !isTaskActive {
      message = ""
      text = ""
      voiceUnavailableNotice = false
      lastUnavailableMessage = ""
      messageNeedsAISettings = false
      opened = nil
      endVisualSession?("Overlay dismissed.")
    }
    hidePanel()
  }

  /// Explicitly stops the active task and wired cancellation/capture hooks.
  /// Never hides the bar if it is currently open so the cancelled outcome stays visible.
  func stopActiveTask(reason: String = "Stopped by user.") {
    let previousNotice = busyNotice
    pauseStart()
    isDismissedWhileActive = false
    activeRedirect = nil
    partialTranscript = nil
    clearVoiceDraft()
    pendingFinalTextDecision = nil
    resetVoiceUtteranceTracking()
    busyNotice = ""
    if !previousNotice.isEmpty, message == previousNotice {
      message = ""
    }
    stopHooksHandledByCaller = true
    defer { stopHooksHandledByCaller = false }
    if let task, task.state.isActive {
      task.stop(reason)
    } else if isAgentActive?() == true {
      stopAgent?()
    }
    cancelInFlightRequests?(reason)
    endVisualSession?(reason)
    stopCapture?(reason)
    finalizePerformance(outcomeLabel: "cancelled", active: false)
  }

  /// Stops active listening, countdown, or clears draft text without dismissing the overlay.
  func stopListeningOrDraft() {
    if isStarting {
      drop("Start cancelled. Type or speak a request.")
      return
    }
    if isActivelyListening || isStartingMicrophone || mic.isTranscribing {
      silence()
      partialTranscript = nil
      message = "Stopped listening. Typing still works."
      return
    }
    if !text.isEmpty {
      drop("Draft cleared.")
    }
  }

  /// Ends listening too. When a task is running, dismisses the overlay while letting it continue.
  func close() {
    if isTaskActive {
      dismiss()
      return
    }
    pauseStart()
    isListening = false
    isOpen = false
    isDocked = false
    isDismissedWhileActive = false
    message = ""
    text = ""
    lastRequest = ""
    partialTranscript = nil
    clearVoiceDraft()
    resetVoiceUtteranceTracking()
    busyNotice = ""
    activeRedirect = nil
    pendingBusyInstructions.removeAll()
    performance = nil
    runStartedAt = nil
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    opened = nil
    mic.forget()
    updateMic()
    endVisualSession?("Session closed.")
    task?.clear()
    hidePanel()
  }

  private func hidePanel() {
    if let moves { NotificationCenter.default.removeObserver(moves) }
    moves = nil
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = nil
    let old = panel
    panel = nil
    old?.close()
  }

  /// Esc stops a running task. Without one it cancels a countdown/draft, then dismisses the bar.
  func escape() {
    if isTaskActive {
      stopActiveTask(reason: "Stopped with Esc.")
      return
    }
    guard isStarting || !text.isEmpty else { return dismiss() }
    drop("Cancelled. What next?")
  }

  private func drop(_ message: String) {
    pauseStart()
    clearActiveVoiceTurn()
    text = ""
    partialTranscript = nil
    lastStartDelayMs = nil
    self.message = message
    listenAgain()
  }

  /// Gives the keyboard back to the user's app while the bar stays in sight.
  private func releaseKeyboard() {
    if isDocked { return undock() }
    guard let panel, panel.isKeyWindow else { return }
    panel.orderOut(nil)
    panel.orderFrontRegardless()
  }

  /// The page with the request is out of reach: the floating bar takes over, so that listening is
  /// never out of sight. With nothing begun, the request just ends.
  func leaveWindow() {
    guard isDocked else { return }
    isActivelyListening || isStartingMicrophone || !text.isEmpty || isTaskActive
      || !pendingBusyInstructions.isEmpty
      ? undock() : dismiss()
  }

  func undock() {
    guard isDocked else { return }
    isDocked = false
    show(takesKeyboard: false)
  }

  func retryLast() {
    let req = task?.goal.isEmpty == false ? task!.goal : lastRequest
    guard !req.isEmpty else { return }
    if let onRetry {
      onRetry(req)
      return
    }
    if !isOpen { open(docked: false, listens: false) }
    typed(req)
    submit()
  }

  private var workingMessage: String {
    canSteer
      ? "Working… Type or speak to redirect, or Stop to halt."
      : "Working… Stop halts it; new requests stay queued."
  }

  // MARK: Place on screen

  /// The middle of the bar's lower edge. It grows upward from there, and is dragged by it.
  @ObservationIgnored private var anchor = NSPoint.zero
  @ObservationIgnored private var placing = 0
  @ObservationIgnored private var moves: (any NSObjectProtocol)?
  @ObservationIgnored private var screenObserver: (any NSObjectProtocol)?

  /// Something runs or was found, so the bar shows that.
  var showsTask: Bool { task.map { $0.state != .idle } ?? false }
  /// Typed input stays available while a task works (for steering or queueing), except when `AgentCard`
  /// already shows its own answer field.
  var takesRequest: Bool { isOpen && !isAsking }
  var width: CGFloat {
    if takesRequest || isTaskActive || !pendingBusyInstructions.isEmpty { return 548 }
    return task?.state.isAtWork == true ? 448 : 492
  }

  private func show(takesKeyboard: Bool = true) {
    if let panel {
      if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
      return
    }
    guard let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
    // Low on the screen where it covers little of the working window; persists where dragged.
    anchor = NSPoint(x: area.midX, y: area.minY + 28)
    if !isCheck, let saved = UserDefaults.standard.string(forKey: "barPlace").map(NSPointFromString),
      NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: 60, dy: 0).contains(saved) })
    {
      anchor = saved
    }
    let panel = KeyPanel(
      contentRect: NSRect(x: anchor.x - width / 2, y: anchor.y, width: width, height: 112),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.title = "Request"
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isMovableByWindowBackground = true
    panel.onCancel = { [weak self] in self?.escape() }
    panel.onClose = { [weak self] in self?.dismiss() }
    let host = NSHostingView(rootView: QuickBarView(bar: self))
    host.sizingOptions = []
    panel.contentView = host
    if let moves { NotificationCenter.default.removeObserver(moves) }
    moves = NotificationCenter.default.addObserver(
      forName: NSWindow.didMoveNotification, object: panel, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.moved() } }
    if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    screenObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.clampToAvailableScreen() } }
    self.panel = panel
    if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
  }

  /// Keeps the floating overlay reachable if an external display is disconnected or resized.
  private func clampToAvailableScreen() {
    guard let panel else { return }
    let screens = NSScreen.screens
    guard !screens.isEmpty else { return }
    let hasScreen = screens.contains { $0.visibleFrame.insetBy(dx: 40, dy: 0).contains(anchor) }
    if !hasScreen, let main = NSScreen.main ?? screens.first {
      anchor = NSPoint(x: main.visibleFrame.midX, y: main.visibleFrame.minY + 28)
    }
    fit(panel.frame.size)
  }

  /// Dragged by hand, not moved by `fit`.
  private func moved() {
    guard placing == 0, let frame = panel?.frame else { return }
    anchor = NSPoint(x: frame.midX, y: frame.minY)
    if !isCheck { UserDefaults.standard.set(NSStringFromPoint(anchor), forKey: "barPlace") }
  }

  /// Fits the panel to what it shows. Never larger than its content so clicks pass around it.
  func fit(_ size: CGSize) {
    guard let panel, size.height > 1, size.width > 1 else { return }
    var frame = NSRect(x: anchor.x - size.width / 2, y: anchor.y, width: size.width, height: size.height)
    if let area = (panel.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
      if task?.state.isAtWork == true { frame.origin.y = max(min(anchor.y, area.minY + 10), anchor.y - 16) }
      frame.origin.x = min(max(frame.minX, area.minX + 8), area.maxX - size.width - 8)
      frame.origin.y = max(area.minY, min(frame.minY, area.maxY - size.height - 8))
    }
    guard frame != panel.frame else { return }
    placing += 1
    guard panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      panel.setFrame(frame, display: true)
      placing -= 1
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.24
      context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.08, 0.4, 1)
      panel.animator().setFrame(frame, display: true)
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated { self?.placing -= 1 }
    }
  }

  // MARK: Voice

  /// Reconciles live listening state immediately after speech refresh or permission changes.
  func syncVoiceReadiness() {
    let summary = speechStatusSummary
    if !summary.isReady {
      if isListening {
        isListening = false
        wantsVoice = false
        mic.forget()
      }
      if voiceUnavailableNotice, !lastUnavailableMessage.isEmpty, message == lastUnavailableMessage {
        message = summary.unavailableMessage
        lastUnavailableMessage = summary.unavailableMessage
      }
    } else if voiceUnavailableNotice {
      voiceUnavailableNotice = false
      if !lastUnavailableMessage.isEmpty, message == lastUnavailableMessage {
        message = ""
      }
      lastUnavailableMessage = ""
    }
    updateMic()
  }

  private func updateMic() {
    let voiceReady = isVoiceReady
    if !voiceReady, isListening {
      isListening = false
    }
    let needed = voiceReady && (listensForName || isListening)
    // During a task every phrase stands alone, so that "stop" or redirects stay distinct.
    let isBusy = isTaskActive
    mic.joinsPhrases = isAnswering || (isListening && !isBusy)
    mic.configurePauses(
      profile: isPatient ? .patient : .balanced,
      isPatient: isPatient,
      pause: VoiceDispatchTiming.micPauseSeconds(
        isPatient: isPatient,
        isAnswering: isAnswering,
        isBusy: isBusy,
        isListening: isListening
      )
    )
    if needed, !mic.isOn, !isCheck { mic.start() }
    if !needed, mic.isOn { mic.stop() }
  }

  /// Listens until the bar closes, the microphone is switched off, or the user types.
  /// Refuses to claim listening or open the microphone when local speech or mic access isn't ready.
  func listen() {
    let summary = speechStatusSummary
    guard summary.isReady else {
      isListening = false
      wantsVoice = false
      voiceUnavailableNotice = true
      lastUnavailableMessage = summary.unavailableMessage
      messageNeedsAISettings = false
      message = summary.unavailableMessage
      updateMic()
      return
    }
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    isListening = true
    wantsVoice = true
    if !wasSummoned { mic.forget() }
    updateMic()
  }

  /// The microphone button.
  func silence() {
    wantsVoice = false
    voiceUnavailableNotice = false
    pauseStart()
    endListening()
  }

  private func endListening() {
    isListening = false
    clearActiveVoiceTurn()
    mic.forget()
    updateMic()
  }

  /// Ready for the next request.
  private func listenAgain() {
    clearActiveVoiceTurn()
    mic.forget()
    if isOpen, wantsVoice, isVoiceReady { isListening = true } else if !isVoiceReady { isListening = false }
    updateMic()
  }

  /// Shows how the task goes. Its question may be answered by voice.
  func agentChanged(_ state: AgentLoop.State) {
    let hadQuestion = hasQuestion
    hasQuestion = false
    switch state {
    case .idle:
      activeRedirect = nil
      busyNotice = ""
      isDismissedWhileActive = false
    case .thinking:
      message = workingMessage
    case .acting:
      recordFirstFeedbackIfNeeded()
      message = workingMessage
    case .confirming:
      recordFirstFeedbackIfNeeded()
      busyNotice = ""
      message = "Needs your approval"
      if isDismissedWhileActive {
        isOpen = true
        isDismissedWhileActive = false
        show(takesKeyboard: false)
      }
    case .asking(let question):
      recordFirstFeedbackIfNeeded()
      busyNotice = ""
      hasQuestion = (task?.pendingVisualConsentID == nil)
      message = question
      if isDismissedWhileActive {
        isOpen = true
        isDismissedWhileActive = false
        show(takesKeyboard: false)
      }
    case .finished:
      activeRedirect = nil
      busyNotice = ""
      isDismissedWhileActive = false
      if !isOpen { endVisualSession?("Task finished.") }
      finalizePerformance(outcomeLabel: "done", active: false)
      message = "Done. What next?"
    case .stopped(let reason):
      activeRedirect = nil
      busyNotice = ""
      isDismissedWhileActive = false
      let safe = FailureDiagnostics.sanitize(reason, maxLength: 260)
      endVisualSession?(safe)
      message = safe
      let classified = TaskPhase.classifyStopped(safe, origin: currentAgentOrigin)
      if case .failed = classified {
        finalizePerformance(outcomeLabel: "failed", active: false)
        // Never keep claiming "Listening on this Mac" immediately under a failed task.
        endListening()
      } else {
        if !stopHooksHandledByCaller {
          cancelInFlightRequests?(safe)
          stopCapture?(safe)
        }
        finalizePerformance(outcomeLabel: "cancelled", active: false)
      }
    }
    // Words said for one thing never count for the next.
    if !state.isActive { observationStatus = "" }
    if hasQuestion != hadQuestion || !state.isActive { mic.forget() }
    let ownsPrompt: Bool = {
      switch state {
      case .confirming, .asking: return true
      default: return false
      }
    }()
    if !state.isActive || ownsPrompt || hasQuestion != hadQuestion {
      clearActiveVoiceTurn()
    }
    updateMic()
    if state == .idle, !isOpen { hidePanel() }
  }

  private func heardNothing() {
    if isActivelyListening, !isStarting { message = "Didn’t catch that. Still listening, say it again" }
  }

  /// Displays interim speech separately from committed typed drafts.
  /// Never executes commands unless `safety == .safeClause` and `safeClauseHandler` is wired.
  func updatePartialTranscript(
    _ raw: String,
    id: UUID = UUID(),
    safety: VoiceClauseSafety = .partialOnly,
    allowExecution: Bool = true
  ) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      clearPartialTranscript(id: id)
      return
    }
    if isConfirming && BusyInstructionRouter.isApprovalPhrase(trimmed) {
      partialTranscript = PartialTranscriptState(
        id: id,
        text: FailureDiagnostics.sanitize(trimmed, maxLength: 160),
        isFinal: false,
        safety: .blockedApproval
      )
      busyNotice = "Use Allow once or Don’t allow above. Voice cannot approve actions."
      message = busyNotice
      return
    }
    // Never overwrite a user's manually typed draft.
    if !text.isEmpty && !wasSpoken { return }
    let resolvedSafety = safety == .safeClause && (isConfirming || isAsking || safeClauseHandler == nil)
      ? .partialOnly
      : safety
    let safeExecutionAllowed = resolvedSafety == .safeClause
      && allowExecution
      && !hasPendingVoiceTurnOrSpelling
      && !Self.isBareNameWithoutCommand(trimmed)
      && acceptsVoiceSafeClauses
      && !isVisualConsentPending
      && !hasQuestion
      && Self.isCompleteExplicitlySafeClause(trimmed)
    partialTranscript = PartialTranscriptState(
      id: id,
      text: FailureDiagnostics.sanitize(trimmed, maxLength: 240),
      isFinal: resolvedSafety == .finalTranscript,
      safety: resolvedSafety
    )
    if resolvedSafety == .safeClause, safeExecutionAllowed,
      claimSafeClauseExecution(id), let safeClauseHandler
    {
      if safeClauseHandler(trimmed, id) {
        handledSafeClauseIDs.insert(id)
        if !handledSafeClauses.contains(where: { $0.id == id }) {
          handledSafeClauses.append(HandledSafeClause(
            id: id, text: trimmed, appendedToAgent: !earlyDispatchedClauseIDs.contains(id)))
        }
        if message.isEmpty || message == "Running safe step…" {
          message = "Running safe step…"
        }
      }
    }
  }

  func clearPartialTranscript(id: UUID? = nil) {
    guard let current = partialTranscript else { return }
    if let id, current.id != id { return }
    partialTranscript = nil
  }

  /// Displays a bounded live partial transcript from `SpeechIncrementalTracker` as display-only.
  func applyPartialDisplay(_ display: SpeechPartialDisplay?) {
    guard let display else {
      clearPartialTranscript()
      return
    }
    updatePartialTranscript(display.text, id: display.utteranceID, safety: .partialOnly)
  }

  /// Routes stabilized safe clauses through the optional handler; other clauses stay display-only.
  /// Inactive foreground input may dispatch only the utterance's first complete safe local action.
  func applyStableClauses(_ clauses: [SpeechStableClause]) {
    for clause in clauses {
      rememberStableClause(clause)
      guard !handledSafeClauseIDs.contains(clause.id) else { continue }
      guard markStableClauseSeen(clause.id) else { continue }
      if !clause.isFinal, earlyActionEvaluatedUtteranceID != clause.utteranceID {
        earlyActionEvaluatedUtteranceID = clause.utteranceID
        earlyCandidateClauseID = clause.id
      }
      guard !clause.isRetracted, !clause.isCorrection else { continue }
      guard clause.isSafeToAct, case .safe = clause.safety else { continue }

      if clause.isFinal {
        // Final clauses stay display-only; the authoritative final transcript routes through heard.
        updatePartialTranscript(
          clause.text, id: clause.id, safety: .finalTranscript, allowExecution: false)
        continue
      }

      let decision = VoiceDirectiveIntent.resolve(
        clause.text,
        id: clause.id,
        source: .voice,
        pathway: .stableClause,
        host: voiceDirectiveHostState
      )

      switch decision.intent {
      case .local(let command):
        guard isIntentionalVoiceInput else { continue }
        if executeLocalVoiceControl(command, id: clause.id, text: clause.text) {
          handledSafeClauseIDs.insert(clause.id)
          if !handledSafeClauses.contains(where: { $0.id == clause.id }) {
            handledSafeClauses.append(HandledSafeClause(
              id: clause.id, text: clause.text, appendedToAgent: false))
          }
        }
      case .hold(let reason):
        updatePartialTranscript(
          clause.text, id: clause.id, safety: .partialOnly, allowExecution: false)
        message = reason.message
      case .blocked(let reason):
        updatePartialTranscript(
          clause.text, id: clause.id, safety: .partialOnly, allowExecution: false)
        message = reason.message
      case .appendClause:
        let pendingTurnOrSpelling = hasPendingVoiceTurnOrSpelling
        let bareName = Self.isBareNameWithoutCommand(clause.text)
        let displayOnly = pendingTurnOrSpelling || bareName
        if isTaskActive {
          updatePartialTranscript(
            clause.text, id: clause.id,
            safety: displayOnly ? .partialOnly : .safeClause,
            allowExecution: !displayOnly && acceptsVoiceSafeClauses)
        } else {
          let eligible = earlyCandidateClauseID == clause.id && acceptsVoiceSafeClauses
            && !displayOnly
            && Self.isCompleteExplicitlySafeClause(clause.text)
          updatePartialTranscript(
            clause.text, id: clause.id,
            safety: displayOnly ? .partialOnly : .safeClause,
            allowExecution: false)
          if eligible, earlyDispatchSafeLocalAction(text: clause.text, id: clause.id) {
            handledSafeClauseIDs.insert(clause.id)
            if !handledSafeClauses.contains(where: { $0.id == clause.id }) {
              handledSafeClauses.append(HandledSafeClause(
                id: clause.id, text: clause.text, appendedToAgent: false))
            }
            if message.isEmpty || message == "Running safe step…" {
              message = "Running safe step…"
            }
          }
        }
      case .correction:
        let pendingTurnOrSpelling = hasPendingVoiceTurnOrSpelling
        let bareName = Self.isBareNameWithoutCommand(clause.text)
        let displayOnly = pendingTurnOrSpelling || bareName
        if isTaskActive {
          updatePartialTranscript(
            clause.text, id: clause.id,
            safety: displayOnly ? .partialOnly : .safeClause,
            allowExecution: !displayOnly && acceptsVoiceSafeClauses)
        } else {
          updatePartialTranscript(
            clause.text, id: clause.id, safety: .partialOnly, allowExecution: false)
          message = "Review the correction before running. Earlier actions may have completed."
        }
      }
    }
  }

  /// Applies one ordering-safe partial outcome from `SpeechIncrementalTracker`.
  /// Provisional text is display-only; only explicitly safe, finalized stable clauses may execute.
  func applyPartialOutcome(_ outcome: SpeechPartialOutcome) {
    guard !outcome.ignoredStale else { return }
    if let utteranceID = outcome.display?.utteranceID
      ?? outcome.stableClauses.last?.utteranceID,
      utteranceID != activePartialUtteranceID
    {
      activePartialUtteranceID = utteranceID
      handledSafeClauseIDs.removeAll()
      handledSafeClauses.removeAll()
      pendingFinalTextDecision = nil
      earlyActionEvaluatedUtteranceID = nil
      earlyCandidateClauseID = nil
      earlyDispatchedActionKeys.removeAll()
    }
    if let display = outcome.display { applyPartialDisplay(display) }
    applyStableClauses(outcome.stableClauses)
  }

  /// Clears provisional display after a finalized utterance and prepares safe-clause dedup for the
  /// final transcript that `MicListener` emits immediately after this callback.
  func applyFinalOutcome(_ outcome: SpeechFinalOutcome) {
    clearPartialTranscript()
    pendingFinalTextDecision = nil
    let handled = handledSafeClauses
    let handledAny = !handled.isEmpty || !handledSafeClauseIDs.isEmpty
    handledSafeClauseIDs.removeAll()
    handledSafeClauses.removeAll()
    activePartialUtteranceID = nil
    earlyActionEvaluatedUtteranceID = nil
    earlyCandidateClauseID = nil
    earlyDispatchedActionKeys.removeAll()
    guard let final = outcome.final else {
      if handledAny, message == "Running safe step…" { message = workingMessage }
      return
    }
    pendingFinalUtteranceID = final.utteranceID
    pendingFinalIsUncertain = final.isUncertain
    pendingFinalEmittedClauseIDs = final.emittedClauseIDs
    pendingFinalOriginClauseID = originClauseID(
      for: final.text,
      emitted: final.emittedClauseIDs,
      finalClauses: outcome.stableClauses
    )
    if !handledAny {
      if final.isRetracted {
        pendingFinalTextDecision = .suppress(message: "Cancelled. What next?")
        return
      }
      if final.duplicateSuppressed, final.emittedClauseIDs.isEmpty,
        final.safety == .safe, !final.isCorrection, !final.isUncertain
      {
        pendingFinalTextDecision = .suppress(message: "That was already handled.")
        return
      }
      return
    }
    if final.isRetracted || final.isCorrection {
      // An appended directive can still be queued. Invalidate the plan before showing a revision.
      if isTaskActive && handled.contains(where: { $0.appendedToAgent }) {
        stopActiveTask(reason: "Voice instruction revised.")
      }
      pauseStart()
      text = final.isRetracted ? "" : final.text
      pendingFinalTextDecision = .suppress(message: final.isRetracted
        ? "Cancelled. Earlier actions may have completed."
        : "Review the correction before running. Earlier actions may have completed.")
      return
    }
    if final.isUncertain || final.safety != .safe {
      pauseStart()
      text = final.uncommittedTail.isEmpty ? final.text : final.uncommittedTail
      pendingFinalTextDecision = .suppress(message: "Check what I heard before running.")
      return
    }
    guard
      let remaining = Self.remainingTextAfterHandledClauses(
        final.text, fallbackTail: final.uncommittedTail, handled: handled)
    else {
      pauseStart()
      text = final.text
      pendingFinalTextDecision = .suppress(
        message: "Heard a revision. Check what I heard before running.")
      return
    }
    let tail = Self.strippingLeadingContinuationConnectors(remaining)
    if tail.isEmpty {
      pendingFinalTextDecision = .suppress(message: nil)
    } else if Self.requiresVoiceReview(tail) || !VoiceTail.isIndependent(tail) {
      pauseStart()
      text = tail
      pendingFinalTextDecision = .suppress(message: "Review the remaining words before running.")
    } else {
      pendingFinalTextDecision = .replace(tail)
    }
  }

  /// Receives only the finalized local speech transcript from `MicListener.onText`; `heard`
  /// applies any safe-clause dedup decision prepared by `applyFinalOutcome`.
  private func handleFinalTranscript(_ text: String) {
    heard(text)
  }

  private func markStableClauseSeen(_ id: UUID) -> Bool {
    guard !seenStableClauseIDs.contains(id) else { return false }
    seenStableClauseIDs.insert(id)
    seenStableClauseOrder.append(id)
    if seenStableClauseOrder.count > 512 {
      seenStableClauseIDs.remove(seenStableClauseOrder.removeFirst())
    }
    return true
  }

  private func rememberStableClause(_ clause: SpeechStableClause) {
    guard stableClauseTextByID[clause.id] == nil else { return }
    stableClauseTextByID[clause.id] = clause.text
    stableClauseIDOrder.append(clause.id)
    if stableClauseIDOrder.count > 64 {
      stableClauseTextByID.removeValue(forKey: stableClauseIDOrder.removeFirst())
    }
  }

  private func originClauseID(
    for finalText: String,
    emitted: [UUID],
    finalClauses: [SpeechStableClause]
  ) -> UUID? {
    let words = Self.normalizedVoiceWords(finalText)
    guard !words.isEmpty else { return nil }
    func matches(_ text: String) -> Bool {
      let clauseWords = Self.normalizedVoiceWords(text)
      guard !clauseWords.isEmpty, words.count >= clauseWords.count else { return false }
      return Array(words.prefix(clauseWords.count)) == clauseWords
    }
    for clause in finalClauses where matches(clause.text) {
      return clause.id
    }
    for id in emitted {
      if let text = stableClauseTextByID[id], matches(text) { return id }
    }
    for id in stableClauseIDOrder where emitted.contains(id) {
      if let text = stableClauseTextByID[id], matches(text) { return id }
    }
    return nil
  }

  private func claimSafeClauseExecution(_ id: UUID) -> Bool {
    guard !claimedSafeClauseIDs.contains(id) else { return false }
    claimedSafeClauseIDs.insert(id)
    claimedSafeClauseOrder.append(id)
    if claimedSafeClauseOrder.count > 512 {
      claimedSafeClauseIDs.remove(claimedSafeClauseOrder.removeFirst())
    }
    return true
  }

  private func claimEarlyDispatchedClause(_ id: UUID) -> Bool {
    guard !earlyDispatchedClauseIDs.contains(id) else { return false }
    earlyDispatchedClauseIDs.insert(id)
    earlyDispatchedClauseOrder.append(id)
    if earlyDispatchedClauseOrder.count > 512 {
      earlyDispatchedClauseIDs.remove(earlyDispatchedClauseOrder.removeFirst())
    }
    return true
  }

  private static let voiceBidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069,
  ]

  private static func requiresVoiceReview(_ text: String) -> Bool {
    switch SpeechClauseSafetyClassifier.classify(text, isUncertain: false, isFinal: true) {
    case .risky, .uncertain, .incomplete: return true
    default: return false
    }
  }

  /// Command verbs and explicit correction/question words that make a short spoken clause an
  /// actionable instruction instead of a bare name or dangling spelling fragment.
  private static let explicitVoiceCommandWords: Set<String> = [
    "actually", "add", "answer", "apply", "ask", "book", "browse", "buy", "call", "cancel",
    "change", "check", "choose", "click", "close", "compare", "compose", "compute", "continue",
    "copy", "correction", "create", "delete", "dismiss", "download", "drag", "edit", "email",
    "enable", "explain", "export", "fill", "find", "fix", "focus", "follow", "give", "go",
    "google", "hide", "how", "install", "instead", "keep", "launch", "list", "look", "make",
    "maximize", "mean", "meant", "message", "minimize", "move", "navigate", "new", "note",
    "open", "paste", "pause", "play", "post", "press", "print", "publish", "rather", "read",
    "reload", "remind", "remember", "remove", "rename", "repeat", "replace", "reply", "reset",
    "resume", "run", "save", "say", "schedule", "scratch", "scroll", "search", "select", "send",
    "set", "share", "show", "shut", "start", "stop", "submit", "summarize", "switch", "take",
    "tap", "tell", "translate", "turn", "type", "undo", "update", "upload", "use", "visit",
    "wait", "what", "when", "where", "who", "why", "write",
  ]

  /// True for a lone name or spelling fragment with no explicit command verb ("Devansh.",
  /// "D-E-V-A-N-S-H.", "Devansh Sharma"). Those wait for the final turn instead of steering.
  private static func isBareNameWithoutCommand(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let words = normalizedVoiceWords(trimmed)
    guard !words.isEmpty else { return false }
    if words.contains(where: { explicitVoiceCommandWords.contains($0) }) { return false }
    if words.contains(where: { word in word.contains(where: { $0.isNumber }) }) { return false }
    if words.count <= 2 { return true }
    if words.allSatisfy({ $0.count == 1 }) { return true }
    let letterTokens = trimmed.split {
      !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’"
    }
    if letterTokens.count <= 3,
      letterTokens.allSatisfy({ token in
        token.first.map { $0.isUppercase } ?? false
      })
    {
      return true
    }
    return false
  }

  /// Complete, explicitly safe text with no control characters, stop command, or approval phrase.
  private static func isCompleteExplicitlySafeClause(_ trimmed: String) -> Bool {
    guard !trimmed.isEmpty, trimmed.count <= 1000, !trimmed.contains(where: { $0.isNewline }),
      !BusyInstructionRouter.isStopPhrase(trimmed),
      !SpokenRequest.closesBar(trimmed),
      !BusyInstructionRouter.isApprovalPhrase(trimmed),
      SpokenRequest.judge(trimmed) == .complete
    else { return false }
    for scalar in trimmed.unicodeScalars {
      if CharacterSet.controlCharacters.contains(scalar)
        || voiceBidiControls.contains(scalar.value)
      {
        return false
      }
    }
    guard case .safe = SpeechClauseSafetyClassifier.classify(
      trimmed, isUncertain: false, isFinal: false)
    else { return false }
    return true
  }

  private static func normalizedVoiceWords(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
      .map(String.init)
  }

  private static func dropLeadingVoiceWords(_ count: Int, from text: String) -> String {
    guard count > 0 else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var remaining = count
    var index = text.startIndex
    var inWord = false
    while index < text.endIndex && remaining > 0 {
      let ch = text[index]
      let isWord = ch.isLetter || ch.isNumber || ch == "'" || ch == "’"
      if isWord {
        if !inWord { inWord = true }
      } else if inWord {
        inWord = false
        remaining -= 1
      }
      index = text.index(after: index)
    }
    if inWord && remaining == 1 { return "" }
    while index < text.endIndex && (text[index].isWhitespace || ",;:.!?".contains(text[index])) {
      index = text.index(after: index)
    }
    return String(text[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Removes clauses already handled from the final transcript so a later tail can route once.
  /// Returns nil when the final text no longer starts with the handled clause, which is safer to
  /// review than risk repeating a side effect.
  private static func stripHandledClausePrefix(
    _ text: String, handled: [HandledSafeClause]
  ) -> String? {
    var remaining = text.trimmingCharacters(in: .whitespacesAndNewlines)
    for clause in handled {
      let clauseWords = normalizedVoiceWords(clause.text)
      guard !clauseWords.isEmpty else { continue }
      let words = normalizedVoiceWords(remaining)
      guard words.count >= clauseWords.count,
        Array(words.prefix(clauseWords.count)) == clauseWords
      else { return nil }
      remaining = dropLeadingVoiceWords(clauseWords.count, from: remaining)
    }
    return remaining.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Removes clauses already handled from the final transcript so a later tail can route once.
  /// Returns nil when a revised final cannot be aligned with what already ran (safer to review).
  private static func remainingTextAfterHandledClauses(
    _ text: String, fallbackTail: String, handled: [HandledSafeClause]
  ) -> String? {
    if let stripped = stripHandledClausePrefix(text, handled: handled) {
      return stripped
    }
    let tail = fallbackTail.trimmingCharacters(in: .whitespacesAndNewlines)
    return tail.isEmpty ? nil : tail
  }

  private static func strippingLeadingContinuationConnectors(_ text: String) -> String {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let pattern = #"(?i)^(?:[\s,;:.!?]*(?:and|then|also|so|plus)\b[\s,;:.!?]*)+"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return value }
    let ns = value as NSString
    let fullRange = NSRange(location: 0, length: ns.length)
    if let match = regex.firstMatch(in: value, range: fullRange),
      let swiftRange = Range(match.range, in: value)
    {
      let stripped = value[swiftRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
      if !stripped.isEmpty { value = String(stripped) }
    }
    return value
  }

  private static func earlyActionKey(for route: BarRoute) -> String {
    switch route {
    case .open(let app): "open:\(app.lowercased())"
    case .result(let answer): "result:\(answer.lowercased())"
    case .search(let query): "search:\(query.lowercased())"
    case .site(let site): "site:\(site.url.absoluteString.lowercased())"
    case .agent: "agent"
    }
  }

  /// Complete explicitly safe text that routes to a reversible local action (never `.agent`).
  private func earlyLocalActionRoute(for trimmed: String) -> BarRoute? {
    guard Self.isCompleteExplicitlySafeClause(trimmed) else { return nil }
    let routed = route(trimmed)
    switch routed {
    case .open, .result, .search, .site: return routed
    case .agent: return nil
    }
  }

  /// Early first-action dispatch for a stable, complete, explicitly safe reversible local action.
  /// Only active intentional foreground input qualifies. The utterance, microphone, draft, and
  /// partial transcript are left untouched so remaining clauses and the final transcript still route.
  @discardableResult
  func earlyDispatchSafeLocalAction(text raw: String, id: UUID) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard acceptsVoiceSafeClauses, !isTaskActive, !isConfirming, !isAsking,
      !isVisualConsentPending, !hasQuestion
    else { return false }
    guard self.text.isEmpty || wasSpoken else { return false }
    guard claimEarlyDispatchedClause(id) else { return false }
    guard let route = earlyLocalActionRoute(for: trimmed) else { return false }
    let key = Self.earlyActionKey(for: route)
    guard !earlyDispatchedActionKeys.contains(key) else { return false }
    earlyDispatchedActionKeys.insert(key)
    runEarlyLocalAction(request: trimmed, route: route)
    return true
  }

  private func runEarlyLocalAction(request: String, route: BarRoute) {
    lastLocalOutcomeOrigin = .localCommand
    let started = ContinuousClock.now
    let routeLabel = Self.routeLabel(for: route, origin: currentAgentOrigin)
    let perf = PerformanceFeedback(
      routeLabel: routeLabel,
      isPatient: false,
      isActive: true,
      sttMs: pendingSTTMs,
      dispatchDelayMs: 0
    )
    let perfID = perf.requestID
    performance = perf
    runStartedAt = started
    let noticeToken = UUID()
    earlyActionNoticeToken = noticeToken
    switch route {
    case .result(let answer):
      let elapsed = Self.elapsedMilliseconds(since: started)
      performance?.firstFeedbackMs = elapsed
      finalizePerformance(outcomeLabel: "done", active: false, requestID: perfID)
      onInstant?(request, answer)
      message = answer
      earlyActionNoticeToken = nil
    case .open, .search, .site:
      message = "Opening…"
      let frontApp = NSWorkspace.shared.frontmostApplication
      let front = frontApp?.processIdentifier == ProcessInfo.processInfo.processIdentifier
        ? nil : frontApp
      Task { @MainActor [weak self] in
        do {
          guard let self else { return }
          try await self.perform(route, front)
          let elapsed = Self.elapsedMilliseconds(since: started)
          if self.performance?.requestID == perfID {
            self.performance?.firstFeedbackMs = elapsed
            self.finalizePerformance(outcomeLabel: "done", active: false, requestID: perfID)
          }
          if self.earlyActionNoticeToken == noticeToken {
            if self.isOpen, self.message == "Opening…" {
              self.message = "Done. What next?"
            }
            self.earlyActionNoticeToken = nil
          }
          self.onInstant?(request, "Opened")
        } catch {
          guard let self else { return }
          if self.performance?.requestID == perfID {
            self.finalizePerformance(outcomeLabel: "failed", active: false, requestID: perfID)
          }
          let safe = FailureDiagnostics.sanitize(error.localizedDescription)
          self.onInstant?(request, safe)
          if self.earlyActionNoticeToken == noticeToken {
            if self.isOpen, self.message == "Opening…" {
              self.message = safe
            }
            self.earlyActionNoticeToken = nil
          }
        }
      }
    case .agent:
      break
    }
  }

  /// Records measured speech-to-text latency for the upcoming or active request.
  func recordSpeechLatency(milliseconds: Int) {
    let clamped = max(0, milliseconds)
    pendingSTTMs = clamped
    onSpeechLatency?(clamped)
    if var perf = performance, perf.isActive {
      perf.sttMs = clamped
      performance = perf
    }
  }

  /// Updates live elapsed milliseconds on the active performance readout.
  func refreshPerformanceElapsed() {
    guard let started = runStartedAt, var perf = performance, perf.isActive else { return }
    perf.elapsedMs = Self.elapsedMilliseconds(since: started)
    perf.stepCount = task?.log.count ?? perf.stepCount
    perf.tokenCount = task?.tokens ?? perf.tokenCount
    performance = perf
  }

  /// Everything said since the request began, as text.
  func heard(_ rawSpoken: String) {
    let (finalUtteranceID, capturedOriginClauseID, finalIsUncertain) = consumePendingFinalMetadata()
    var originClauseID = capturedOriginClauseID
    var spoken = rawSpoken
    if let decision = pendingFinalTextDecision {
      pendingFinalTextDecision = nil
      switch decision {
      case .suppress(let notice):
        if let notice, !notice.isEmpty {
          message = notice
          if notice.hasPrefix("Cancelled") || notice.hasPrefix("Check what I heard")
            || notice.hasPrefix("Review") || notice.hasPrefix("Heard a revision")
          {
            clearActiveVoiceTurn()
          }
        } else if message == "Running safe step…" {
          message = workingMessage
        }
        return
      case .replace(let replacement):
        earlyActionNoticeToken = nil
        if replacement != spoken { originClauseID = nil }
        spoken = replacement
      }
    }
    clearPartialTranscript()
    let command = WakePhrase.command(in: spoken)
    if isOpen, SpokenRequest.closesBar(spoken, isAnswer: hasQuestion)
      || SpokenRequest.closesBar(command ?? "", isAnswer: hasQuestion)
    {
      return close()
    }
    if isTaskActive {
      let candidate = command ?? spoken
      let immediateIntent = VoiceDirectiveIntent.classify(candidate, isFinal: true)
      if case .local(.stop) = immediateIntent {
        let stopID: UUID
        if let pending = pendingVoiceTurnID ?? pendingSpellingTurnID {
          stopID = pending
        } else {
          stopID =
            originClauseID ?? finalUtteranceID ?? recentFinalTurnID(for: candidate) ?? UUID()
          rememberFinalTurnID(stopID, for: candidate)
        }
        let hadPending = !voiceTurnBuffer.isEmpty || pendingSpellingTurnText != nil
        clearVoiceDraft()
        _ = executeLocalVoiceControl(
          .stop, id: stopID, text: candidate, hadPendingTurn: hadPending)
        return
      }
      if isAnswering, isAnswer(spoken) {
        clearActiveVoiceTurn()
        answerAgent?(spoken)
        return
      }
      processFinalSpoken(
        candidate,
        utteranceID: finalUtteranceID,
        originClauseID: originClauseID,
        isUncertain: finalIsUncertain,
        busy: true
      )
      return
    }
    var words = spoken
    if isOpen {
      guard isListening else { return }
      if let command { words = command }
    } else {
      guard listensForName, let command else { return }
      words = command
      wasSummoned = !command.isEmpty
      open()
      wasSummoned = false
    }
    guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    processFinalSpoken(
      words,
      utteranceID: finalUtteranceID,
      originClauseID: originClauseID,
      isUncertain: finalIsUncertain,
      busy: false
    )
  }

  private static let recentFinalIDWindowSeconds: Double = 12

  private static func normalizedFinalKey(_ text: String) -> String {
    normalizedVoiceWords(text).joined(separator: " ")
  }

  private func recentFinalTurnID(for text: String) -> UUID? {
    let key = Self.normalizedFinalKey(text)
    guard !key.isEmpty, let entry = recentFinalTurnIDs[key] else { return nil }
    let elapsed = (ContinuousClock.now - entry.at) / .seconds(1)
    guard elapsed >= 0, elapsed <= Self.recentFinalIDWindowSeconds else { return nil }
    return entry.id
  }

  private func rememberFinalTurnID(_ id: UUID, for text: String) {
    let key = Self.normalizedFinalKey(text)
    guard !key.isEmpty else { return }
    recentFinalTurnIDs[key] = (id: id, at: ContinuousClock.now)
    if let index = recentFinalTurnOrder.firstIndex(of: key) {
      recentFinalTurnOrder.remove(at: index)
    }
    recentFinalTurnOrder.append(key)
    while recentFinalTurnOrder.count > 64 {
      let removed = recentFinalTurnOrder.removeFirst()
      recentFinalTurnIDs.removeValue(forKey: removed)
    }
  }

  private func reconcileVoiceNames(_ rawText: String) -> SpokenNameOutcome {
    spokenNameReconciler.reset()
    return spokenNameReconciler.ingest(rawText)
  }

  private static func mergePendingSpellingFragment(previous: String, next: String) -> String {
    let prior = previous.trimmingCharacters(in: .whitespacesAndNewlines)
    let incoming = next.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prior.isEmpty else { return incoming }
    guard !incoming.isEmpty else { return prior }
    let priorWords = normalizedVoiceWords(prior)
    let incomingWords = normalizedVoiceWords(incoming)
    guard !priorWords.isEmpty, !incomingWords.isEmpty else { return prior + " " + incoming }
    if incomingWords.starts(with: priorWords) { return incoming }
    let limit = min(priorWords.count, incomingWords.count)
    var overlap = 0
    for count in stride(from: limit, through: 1, by: -1) {
      if Array(priorWords.suffix(count)) == Array(incomingWords.prefix(count)) {
        if count >= 2 || (incomingWords.first?.count ?? 0) >= 4 {
          overlap = count
          break
        }
      }
    }
    guard overlap > 0 else { return prior + " " + incoming }
    var tail = dropLeadingVoiceWords(overlap, from: incoming)
    while let first = tail.first, first == "-" || first == "–" || first == "—" || first == "," {
      tail.removeFirst()
    }
    return tail.isEmpty ? prior : prior + " " + tail
  }

  private func executeLocalVoiceControl(
    _ command: VoiceLocalCommand,
    id: UUID,
    text: String,
    hadPendingTurn: Bool = false
  ) -> Bool {
    guard !executedLocalVoiceIDs.contains(id) else { return true }
    switch command {
    case .stop:
      if isTaskActive {
        clearVoiceDraft()
        stopActiveTask(reason: "Stopped by voice.")
      } else {
        clearActiveVoiceTurn()
        let notice =
          hadPendingTurn && SpokenRequest.isTakenBack(text)
          ? "Cancelled. What next?"
          : "Nothing is running. Press Esc or Dismiss to hide the bar."
        drop(notice)
      }
    case .dismiss:
      clearVoiceDraft()
      dismiss()
    case .pause, .resume:
      guard isTaskActive else {
        message = "Nothing is running."
        rememberExecutedLocalVoice(id)
        return true
      }
      let hook = command == .pause ? pauseAgent : resumeAgent
      let failure: String?
      if let hook {
        failure = hook(id)
      } else if let steerAgentWithSource {
        failure = steerAgentWithSource(command.rawValue, id, .voice)
      } else if let safeClauseHandler {
        failure = safeClauseHandler(command.rawValue, id)
          ? nil : "Local voice control is unavailable."
      } else {
        failure = "Local voice control is unavailable."
      }
      if let failure {
        message = FailureDiagnostics.sanitize(failure, maxLength: 180)
        return false
      }
      clearVoiceDraft()
      message = command == .pause ? "Paused." : "Resumed."
    }
    rememberExecutedLocalVoice(id)
    return true
  }

  private func rememberExecutedLocalVoice(_ id: UUID) {
    guard executedLocalVoiceIDs.insert(id).inserted else { return }
    executedLocalVoiceOrder.append(id)
    if executedLocalVoiceOrder.count > 256 {
      executedLocalVoiceIDs.remove(executedLocalVoiceOrder.removeFirst())
    }
  }

  private func processFinalSpoken(
    _ rawText: String,
    utteranceID: UUID?,
    originClauseID: UUID?,
    isUncertain: Bool,
    busy: Bool
  ) {
    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      if !busy { heardNothing() }
      return
    }
    if !busy {
      pauseStart()
      wasSpoken = false
    }

    // A standalone exact local command or take-back interrupts any pending draft/turn immediately.
    let directIntent = VoiceDirectiveIntent.classify(trimmed, isFinal: true)
    var directCommand: VoiceLocalCommand?
    if case .local(let command) = directIntent {
      directCommand = command
    } else if SpokenRequest.isTakenBack(trimmed) {
      directCommand = .stop
    }
    if let command = directCommand {
      let hadPending =
        !voiceTurnBuffer.isEmpty || pendingSpellingTurnText != nil || voiceDraftText != nil
      let localID: UUID
      if let pending = pendingVoiceTurnID ?? pendingSpellingTurnID {
        localID = pending
      } else {
        localID =
          originClauseID ?? utteranceID ?? recentFinalTurnID(for: trimmed) ?? UUID()
        rememberFinalTurnID(localID, for: trimmed)
      }
      clearActiveVoiceTurn()
      _ = executeLocalVoiceControl(
        command, id: localID, text: trimmed, hadPendingTurn: hadPending)
      return
    }

    let hadActiveBefore = !voiceTurnBuffer.isEmpty || pendingSpellingTurnText != nil
    var ingestText = trimmed
    var ingestUncertain = isUncertain
    let turnID: UUID
    if let pending = pendingSpellingTurnID ?? pendingVoiceTurnID {
      turnID = pending
    } else {
      turnID = originClauseID ?? utteranceID ?? recentFinalTurnID(for: trimmed) ?? UUID()
      rememberFinalTurnID(turnID, for: trimmed)
      pendingVoiceTurnID = turnID
    }

    if let pendingRaw = pendingSpellingTurnText {
      let combined = Self.mergePendingSpellingFragment(previous: pendingRaw, next: trimmed)
      let nameCheck = reconcileVoiceNames(combined)
      if case .incomplete = nameCheck.status {
        let promptDecision = VoiceDirectiveIntent.resolve(
          nameCheck.text,
          id: turnID,
          source: .voice,
          pathway: .finalTranscript,
          host: voiceDirectiveHostState
        )
        if case .hold(let reason) = promptDecision.intent,
          reason == .confirmationPending || reason == .questionPending
            || reason == .visualConsentPending
        {
          pendingSpellingTurnText = nil
          pendingSpellingTurnID = nil
          pendingSpellingIsUncertain = false
          pendingVoiceTurnID = nil
          clearVoiceDraft()
          message = reason.message
          return
        }
        pendingSpellingTurnText = combined
        pendingSpellingTurnID = turnID
        pendingSpellingIsUncertain = pendingSpellingIsUncertain || isUncertain
        pendingVoiceTurnID = nil
        setVoiceDraft(nameCheck.text)
        message = VoiceDirectiveHoldReason.incomplete.message
        return
      }
      ingestText = combined
      ingestUncertain = pendingSpellingIsUncertain || isUncertain
      pendingSpellingTurnText = nil
      pendingSpellingTurnID = nil
      pendingSpellingIsUncertain = false
      pendingVoiceTurnID = turnID
      voiceTurnBuffer = VoiceTurnBuffer()
    }

    let outcome = voiceTurnBuffer.ingestFinal(
      ingestText, isUncertain: ingestUncertain, busy: busy)

    switch outcome.action {
    case .none:
      pendingVoiceTurnID = nil
      if outcome.duplicateSuppressed {
        if !busy, isOpen { message = "That was already handled." }
      } else if !busy {
        heardNothing()
      }
    case .stopped:
      pendingVoiceTurnID = nil
      clearVoiceDraft()
      _ = executeLocalVoiceControl(
        .stop, id: turnID, text: trimmed, hadPendingTurn: hadActiveBefore)
    case .wait:
      guard let turn = outcome.turn else { return }
      let nameOutcome = reconcileVoiceNames(turn.text)
      let decision = VoiceDirectiveIntent.resolve(
        nameOutcome.text,
        id: turnID,
        source: .voice,
        pathway: .finalTranscript,
        host: voiceDirectiveHostState
      )
      switch decision.intent {
      case .local(let command):
        clearActiveVoiceTurn()
        _ = executeLocalVoiceControl(
          command, id: decision.id, text: nameOutcome.text, hadPendingTurn: true)
      case .blocked(let reason):
        clearActiveVoiceTurn()
        message = reason.message
      case .hold(let reason):
        let promptPending =
          reason == .confirmationPending || reason == .questionPending
          || reason == .visualConsentPending
        if promptPending {
          clearActiveVoiceTurn()
          setVoiceDraft(nameOutcome.text)
          message = reason.message
        } else {
          setVoiceDraft(nameOutcome.text)
          message =
            outcome.requiresReview || nameOutcome.requiresReview
            ? "Check what I heard before running."
            : reason.message
        }
      case .appendClause, .correction:
        setVoiceDraft(nameOutcome.text)
        message =
          outcome.requiresReview || nameOutcome.requiresReview
          ? "Check what I heard before running."
          : "Go on, I’m listening…"
      }
    case .dispatch, .review:
      let rawTurn = outcome.turn?.text ?? ingestText
      let nameOutcome = reconcileVoiceNames(rawTurn)
      if case .incomplete = nameOutcome.status {
        let promptDecision = VoiceDirectiveIntent.resolve(
          nameOutcome.text,
          id: turnID,
          source: .voice,
          pathway: .finalTranscript,
          host: voiceDirectiveHostState
        )
        if case .hold(let reason) = promptDecision.intent,
          reason == .confirmationPending || reason == .questionPending
            || reason == .visualConsentPending
        {
          pendingVoiceTurnID = nil
          pendingSpellingTurnID = nil
          pendingSpellingTurnText = nil
          pendingSpellingIsUncertain = false
          clearVoiceDraft()
          message = reason.message
          return
        }
        let spellingUncertain: Bool
        if case .uncertain = outcome.safety {
          spellingUncertain = true
        } else {
          spellingUncertain = false
        }
        pendingSpellingTurnText = rawTurn
        pendingSpellingTurnID = turnID
        pendingSpellingIsUncertain = ingestUncertain || spellingUncertain
        pendingVoiceTurnID = nil
        setVoiceDraft(nameOutcome.text)
        message = VoiceDirectiveHoldReason.incomplete.message
        return
      }
      let resolved = nameOutcome.text
      let reviewRequired =
        outcome.action == .review || outcome.requiresReview || nameOutcome.requiresReview
      let decision = VoiceDirectiveIntent.resolve(
        resolved,
        id: turnID,
        source: .voice,
        pathway: .finalTranscript,
        host: voiceDirectiveHostState
      )
      pendingVoiceTurnID = nil
      pendingSpellingTurnID = nil
      pendingSpellingTurnText = nil
      pendingSpellingIsUncertain = false

      switch decision.intent {
      case .local(let command):
        let hadPending = hadActiveBefore || voiceDraftText != nil
        clearVoiceDraft()
        _ = executeLocalVoiceControl(
          command, id: decision.id, text: resolved, hadPendingTurn: hadPending)
      case .blocked(let reason):
        clearVoiceDraft()
        message = reason.message
        if !busy { mic.forget() }
      case .hold(let reason):
        let promptPending =
          reason == .confirmationPending || reason == .questionPending
          || reason == .visualConsentPending
        if reason == .empty {
          clearVoiceDraft()
          message = reason.message
        } else if promptPending {
          clearVoiceDraft()
          message = reason.message
        } else {
          setVoiceDraft(nameOutcome.text)
          message = reviewRequired ? "Check what I heard before running." : reason.message
          if reviewRequired { mic.forget() }
        }
      case .appendClause, .correction:
        if reviewRequired {
          setVoiceDraft(nameOutcome.text)
          message = "Check what I heard before running."
          mic.forget()
          return
        }
        if Self.isBareNameWithoutCommand(resolved) {
          setVoiceDraft(nameOutcome.text)
          message = VoiceDirectiveHoldReason.ambiguous.message
          return
        }
        if busy {
          let disposition = submitBusyInstruction(
            resolved, source: .voice, id: decision.id)
          switch disposition {
          case .steered, .queued, .stopRequested:
            clearVoiceDraft()
          case .approvalBlocked(let reason):
            if Self.isHeldOrBlockedVoiceMessage(reason) {
              setVoiceDraft(resolved)
            }
          case .queueFull, .ignoredEmpty:
            break
          }
        } else {
          routeIdleFinalSpeech(
            resolved,
            id: decision.id,
            isContinuation: outcome.fragmentCount > 1 || voiceDraftText != nil
          )
        }
      }
    }
  }

  private func routeIdleFinalSpeech(
    _ resolved: String,
    id: UUID,
    isContinuation: Bool
  ) {
    var words = resolved
    pauseStart()
    if !isContinuation, let last = opened, last.at.duration(to: .now) < .seconds(8),
      let whole = SpokenRequest.joined(words, to: last.request)
    {
      words = whole
    }
    let hadRequest = !text.isEmpty && voiceDraftText == nil
    if hadRequest, SpokenRequest.isTakenBack(words) {
      clearVoiceDraft()
      return drop("Cancelled. What next?")
    }
    let state = SpokenRequest.judge(words)
    guard state != .nothing else {
      clearVoiceDraft()
      return heardNothing()
    }
    switch intake.receive(words, id: id, isFinal: true, busy: false) {
    case .stop:
      clearVoiceDraft()
      drop("Nothing is running. Press Esc or Dismiss to hide the bar.")
    case .blocked(let reason):
      clearVoiceDraft()
      message = reason
      mic.forget()
    case .preview, .draft:
      if Self.requiresVoiceReview(words) {
        // Risky/uncertain final speech is reviewed as a draft and never auto-started.
        text = words
        voiceDraftText = words
        message = "Check what I heard before running."
        mic.forget()
        return
      }
      text = words
      voiceDraftText = words
      message = state == .unfinished ? "Go on, I’m listening…" : ""
      if state != .unfinished {
        let routeMs = Self.durationMilliseconds(route(words).delay(isPatient: isPatient))
        let delayMs = VoiceDispatchTiming.startDelayMs(
          routeDelayMs: routeMs,
          isComplete: state == .complete,
          isPatient: isPatient
        )
        beginStart(after: .milliseconds(delayMs))
      }
    case .ignore:
      break
    }
  }

  /// Routes a typed or spoken instruction submitted while a task is running so nothing is dropped.
  @discardableResult
  func submitBusyInstruction(
    _ raw: String,
    source: PendingBusyInstruction.Source = .typed,
    id: UUID? = nil
  ) -> BusyInstructionDisposition {
    let disposition = BusyInstructionRouter.route(
      raw,
      source: source,
      isConfirming: isConfirming,
      canSteer: canSteer,
      currentQueueCount: pendingBusyInstructions.count,
      id: id ?? UUID()
    )
    switch disposition {
    case .ignoredEmpty:
      return .ignoredEmpty
    case .stopRequested:
      stopActiveTask(reason: source == .voice ? "Stopped by voice." : "Stopped by user.")
      return .stopRequested
    case .approvalBlocked(let reason):
      busyNotice = reason
      message = reason
      return .approvalBlocked(reason)
    case .steered(let item):
      let steer: (() -> String?)?
      if let steerAgentWithSource {
        steer = { steerAgentWithSource(item.text, item.id, source) }
      } else if let steerAgent {
        steer = { steerAgent(item.text) }
      } else {
        steer = nil
      }
      guard let steer else {
        return queueBusyInstruction(item, notice: "Live redirect unavailable — saved below: “\(item.previewText)”")
      }
      if let error = steer() {
        let safe = FailureDiagnostics.sanitize(error, maxLength: 180)
        if source == .voice, Self.isHeldOrBlockedVoiceMessage(safe) {
          busyNotice = safe
          message = safe
          return .approvalBlocked(safe)
        }
        var failed = item
        failed.status = .redirectFailed(safe)
        failed.reason = "Could not redirect live — kept here so nothing is lost."
        guard appendPendingInstruction(failed) else {
          let reason = "Couldn’t redirect live: \(FailureDiagnostics.sanitize(error, maxLength: 120)). Queue full (\(BusyInstructionRouter.maxQueued))."
          busyNotice = reason
          message = reason
          return .queueFull(reason)
        }
        busyNotice = "Couldn’t redirect live: \(FailureDiagnostics.sanitize(error, maxLength: 120)). Saved below."
        message = busyNotice
        return .queued(failed)
      }
      activeRedirect = item
      busyNotice = "Redirecting: “\(item.previewText)”"
      message = busyNotice
      if let snapshot = agentSessionSnapshot?(), snapshot.hasAppliedDirective(item.id) {
        markRedirectApplied(id: item.id)
      }
      return .steered(item)
    case .queued(let item):
      let notice = item.status == .awaitingConfirmation
        ? "Saved while approval is pending: “\(item.previewText)”"
        : "Saved while task runs: “\(item.previewText)”"
      return queueBusyInstruction(item, notice: notice)
    case .queueFull(let reason):
      busyNotice = reason
      message = reason
      return .queueFull(reason)
    }
  }

  private static func isHeldOrBlockedVoiceMessage(_ message: String) -> Bool {
    let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    if trimmed == VoiceDirectiveBlockReason.approval.message
      || trimmed == VoiceDirectiveBlockReason.unsafeInput.message
    {
      return true
    }
    return [
      "Didn’t catch a request. Still listening.",
      "Still listening — finish the instruction.",
      "Use Allow once or Don’t allow above. Voice cannot replace a pending approval.",
      "Answer the question above; voice will not replace a pending question.",
      "Visual sharing needs an explicit choice above. Voice cannot approve or bypass it.",
    ].contains(trimmed)
  }

  private func queueBusyInstruction(
    _ item: PendingBusyInstruction,
    notice: String
  ) -> BusyInstructionDisposition {
    guard appendPendingInstruction(item) else {
      let reason = "Queue full (\(BusyInstructionRouter.maxQueued)). Stop & run, edit, or discard a queued instruction first."
      busyNotice = reason
      message = reason
      return .queueFull(reason)
    }
    busyNotice = notice
    message = notice
    return .queued(item)
  }

  @discardableResult
  private func appendPendingInstruction(_ item: PendingBusyInstruction) -> Bool {
    guard pendingBusyInstructions.count < BusyInstructionRouter.maxQueued else { return false }
    pendingBusyInstructions.append(item)
    return true
  }

  /// Applies session snapshot updates so accepted redirects leave the pending state once drained.
  func observeAgentSession(_ snapshot: AgentSessionSnapshot) {
    guard let redirect = activeRedirect, redirect.status == .sendingRedirect,
      snapshot.hasAppliedDirective(redirect.id)
    else { return }
    markRedirectApplied(id: redirect.id)
  }

  func markRedirectApplied(id: UUID) {
    guard activeRedirect?.id == id else { return }
    activeRedirect = nil
    busyNotice = "Redirect applied."
    message = busyNotice
  }

  func markRedirectFailed(id: UUID, reason: String) {
    guard var current = activeRedirect, current.id == id else { return }
    let safe = FailureDiagnostics.sanitize(reason, maxLength: 180)
    current.status = .redirectFailed(safe)
    current.reason = "Redirect failed — kept here so nothing is lost."
    activeRedirect = nil
    if appendPendingInstruction(current) {
      busyNotice = "Redirect failed: \(safe). Saved below."
    } else {
      busyNotice = "Redirect failed: \(safe). Queue full (\(BusyInstructionRouter.maxQueued))."
    }
    message = busyNotice
  }

  /// Runs a saved queued instruction; if a task is still active, stops it first only after explicit click.
  func runPendingInstruction(id: UUID) {
    guard let index = pendingBusyInstructions.firstIndex(where: { $0.id == id }) else { return }
    let item = pendingBusyInstructions[index]
    if isTaskActive {
      stopActiveTask(reason: "Stopped to run queued instruction.")
      if isTaskActive {
        busyNotice = "Stopping current task… click Run now once it stops."
        message = busyNotice
        return
      }
    }
    pendingBusyInstructions.remove(at: index)
    busyNotice = ""
    if !isOpen { open(docked: isHomeShown && NSApp.isActive && AppDelegate.window?.isKeyWindow == true, listens: false) }
    typed(item.text)
    submit()
  }

  func editPendingInstruction(id: UUID) {
    guard let index = pendingBusyInstructions.firstIndex(where: { $0.id == id }) else { return }
    let item = pendingBusyInstructions.remove(at: index)
    if pendingBusyInstructions.isEmpty { busyNotice = "" }
    if !isOpen { open(docked: isHomeShown && NSApp.isActive && AppDelegate.window?.isKeyWindow == true, listens: false) }
    typed(item.text)
  }

  func discardPendingInstruction(id: UUID) {
    let previousNotice = busyNotice
    pendingBusyInstructions.removeAll { $0.id == id }
    if pendingBusyInstructions.isEmpty {
      busyNotice = ""
      if isTaskActive, message == previousNotice || message.isEmpty { message = workingMessage }
    }
  }

  /// "Yes", "the second one" or "Notes" answer a question, whatever they would be as a request.
  private func isAnswer(_ text: String) -> Bool {
    let sounds: Set<String> = ["um", "uh", "hmm", "hm", "mm", "ah", "oh", "er", "erm"]
    let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    return !words.isEmpty && !words.allSatisfy(sounds.contains)
  }

  private func pauseStart() {
    countdown?.cancel()
    countdown = nil
    isStarting = false
    lastStartDelayMs = nil
    earlyActionNoticeToken = nil
  }

  /// Commits a pending spoken countdown immediately without waiting out the grace timer.
  func runNow() {
    guard isStarting else { return }
    wasSpoken = true
    submit()
  }

  private func beginStart(after delay: Duration) {
    let delayMs = Self.durationMilliseconds(delay)
    startDelay = delay
    lastStartDelayMs = delayMs
    isStarting = true
    countdown = Task { [weak self] in
      if delay > .zero {
        try? await Task.sleep(for: delay)
      } else {
        await Task.yield()
      }
      while let self, !Task.isCancelled, self.mic.isSpeaking || self.mic.isTranscribing {
        try? await Task.sleep(for: .milliseconds(VoiceDispatchTiming.activeSpeechPollMs))
      }
      guard !Task.isCancelled else { return }
      self?.wasSpoken = true
      self?.submit()
    }
  }

  private var taskBannerKind: TaskBannerKind {
    guard showsTask, let task else { return .none }
    switch TaskPhase.from(loop: task, origin: currentAgentOrigin) {
    case .idle, .startingMic, .listening, .typing, .transcribing: return .none
    case .preparing, .acting: return .working
    case .needsApproval: return .confirming
    case .needsInput: return .asking
    case .completed: return .completed
    case .cancelled: return .cancelled
    case .failed(let reason, let origin):
      let category = FailureDiagnostics.classify(reason: reason, origin: origin).category
      return .failed(category)
    }
  }

  var hintResolution: QuickBarHintResolution {
    QuickBarHintResolver.resolve(
      QuickBarHintInput(
        message: message,
        isStarting: isStarting,
        isTranscribing: mic.isTranscribing,
        isSpeaking: mic.isSpeaking,
        isActivelyListening: isActivelyListening,
        isStartingAudio: isStartingMicrophone,
        hasText: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        taskKind: taskBannerKind,
        speechSummary: speechStatusSummary,
        micStatus: currentMicPermission,
        voiceUnavailableNotice: voiceUnavailableNotice,
        messageNeedsAISettings: messageNeedsAISettings,
        isPatient: isPatient,
        startDelayMs: lastStartDelayMs,
        canSteer: canSteer,
        isRedirecting: activeRedirect != nil,
        pendingBusyCount: pendingBusyInstructions.count
      )
    )
  }

  /// Honest status line under the request input.
  var hint: String { hintResolution.text }

  // MARK: Typing and starting

  /// Typing takes over from the microphone and from a request about to start.
  func typed(_ value: String) {
    guard value != text else { return }
    text = value
    message = isTaskActive ? workingMessage : ""
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    partialTranscript = nil
    resetVoiceUtteranceTracking()
    wasSpoken = false
    opened = nil
    pauseStart()
    if !value.isEmpty { if isListening { endListening() } } else { listenAgain() }
  }

  func submit() {
    let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let recordedDelayMs = wasSpoken ? lastStartDelayMs : 0
    let recordedSTTMs = wasSpoken ? pendingSTTMs : nil
    pauseStart()
    guard !request.isEmpty, isOpen else { return }
    guard request.count <= 1000 else {
      message = "Please use fewer than 1,000 characters."
      return
    }
    if isTaskActive {
      let disposition = submitBusyInstruction(request, source: wasSpoken ? .voice : .typed)
      switch disposition {
      case .steered, .queued, .stopRequested:
        text = ""
      case .approvalBlocked, .queueFull, .ignoredEmpty:
        break
      }
      wasSpoken = false
      return
    }
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    busyNotice = ""
    partialTranscript = nil
    pendingSTTMs = nil
    lastRequest = request
    let app = NSWorkspace.shared.frontmostApplication
    let front = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : app
    let route = route(request)
    let routeLabel = Self.routeLabel(for: route, origin: currentAgentOrigin)
    let started = ContinuousClock.now
    runStartedAt = started
    performance = PerformanceFeedback(
      routeLabel: routeLabel,
      isPatient: isPatient && wasSpoken,
      isActive: true,
      sttMs: recordedSTTMs,
      dispatchDelayMs: recordedDelayMs
    )
    opened = nil
    switch route {
    case .result(let answer):
      lastLocalOutcomeOrigin = .localCommand
      let elapsed = Self.elapsedMilliseconds(since: started)
      let perfID = performance?.requestID
      performance?.firstFeedbackMs = elapsed
      finalizePerformance(outcomeLabel: "done", active: false, requestID: perfID)
      onInstant?(request, answer)
      message = answer
      text = ""
      listenAgain()
    case .open, .search, .site:
      lastLocalOutcomeOrigin = .localCommand
      if wasSpoken { opened = (request, .now) }
      text = ""
      message = "Opening…"
      releaseKeyboard()
      listenAgain()
      let perfID = performance?.requestID
      Task {
        do {
          try await perform(route, front)
          let elapsed = Self.elapsedMilliseconds(since: started)
          if performance?.requestID == perfID { performance?.firstFeedbackMs = elapsed }
          finalizePerformance(outcomeLabel: "done", active: false, requestID: perfID)
          if message == "Opening…" { message = "Done. What next?" }
          onInstant?(request, "Opened")
        } catch {
          finalizePerformance(outcomeLabel: "failed", active: false, requestID: perfID)
          let safe = FailureDiagnostics.sanitize(error.localizedDescription)
          onInstant?(request, safe)
          message = safe
        }
      }
    case .agent:
      let name = front.flatMap { app in
        Desktop.apps.first { $0.value.caseInsensitiveCompare(app.bundleIdentifier ?? "") == .orderedSame }?
          .key
      }
      if let problem = startAgent?(request, name) {
        if problem.lowercased().contains("running") {
          // Race with an active task starting: keep the instruction instead of dropping it.
          let disposition = submitBusyInstruction(request, source: wasSpoken ? .voice : .typed)
          if case .queued = disposition { text = "" }
          return
        }
        finalizePerformance(outcomeLabel: "failed", active: false)
        let diag = FailureDiagnostics.classify(reason: problem, origin: .unknown)
        message = diag.safeSummary
        messageNeedsAISettings = diag.primaryActions.contains(.openAISettings)
        mic.forget()
      } else {
        if let short = agentOrigin().shortLabel {
          performance?.routeLabel = short
        }
        text = ""
        message = workingMessage
        releaseKeyboard()
        listenAgain()
      }
    }
  }

  private func recordFirstFeedbackIfNeeded() {
    guard let started = runStartedAt, var perf = performance, perf.firstFeedbackMs == nil else { return }
    perf.firstFeedbackMs = Self.elapsedMilliseconds(since: started)
    perf.stepCount = task?.log.count ?? perf.stepCount
    perf.tokenCount = task?.tokens ?? perf.tokenCount
    performance = perf
  }

  private func finalizePerformance(
    outcomeLabel: String,
    active: Bool,
    requestID: UUID? = nil
  ) {
    guard var perf = performance else { return }
    if let requestID, perf.requestID != requestID { return }
    guard perf.isActive || active else { return }
    if let started = runStartedAt {
      perf.elapsedMs = Self.elapsedMilliseconds(since: started)
    }
    if let task, task.state != .idle, task.goal == lastRequest, !lastRequest.isEmpty {
      if task.thinkTime > 0 { perf.modelWaitSeconds = task.thinkTime }
      if task.actTime > 0 { perf.actionSeconds = task.actTime }
      perf.stepCount = task.log.count
      perf.tokenCount = task.tokens
    }
    if let short = currentAgentOrigin.shortLabel, perf.routeLabel == "AI task" {
      perf.routeLabel = short
    }
    perf.outcomeLabel = outcomeLabel
    perf.isActive = active
    performance = perf
    if !active {
      runStartedAt = nil
      onPerformance?(perf)
    }
  }

  private static func routeLabel(for route: BarRoute, origin: TaskOrigin) -> String {
    switch route {
    case .result, .open: "Local"
    case .search: "Web search"
    case .site: "Site"
    case .agent: origin.shortLabel ?? "AI task"
    }
  }

  private static func durationMilliseconds(_ duration: Duration) -> Int {
    let seconds = duration / .seconds(1)
    return max(0, Int((seconds * 1000.0).rounded()))
  }

  private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
    durationMilliseconds(ContinuousClock.now - start)
  }

  private func route(_ request: String) -> BarRoute {
    BarRoute.route(request, installedApps: Array(Desktop.apps.keys), sites: sites())
  }

  private static func run(_ route: BarRoute, _ front: NSRunningApplication?) async throws {
    switch route {
    case .open(let name):
      try await Desktop.perform(.open(name), target: "", pid: nil, expected: nil)
    case .search(let query):
      let url = try WebSearch.url(for: query)
      let inFront = front.flatMap {
        ScreenReader.isBrowser($0.bundleIdentifier) ? $0.bundleURL : nil
      }
      guard let browser = inFront ?? NSWorkspace.shared.urlForApplication(toOpen: url) else {
        throw Problem("No browser is available.")
      }
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      let opened = try await NSWorkspace.shared.open(
        [url], withApplicationAt: browser, configuration: config)
      DesktopWorld.bringForward(opened)
    case .site(let site):
      let known = site.browser.flatMap {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
      }
      guard let browser = known ?? NSWorkspace.shared.urlForApplication(toOpen: site.url) else {
        throw Problem("No browser is available.")
      }
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      let opened = try await NSWorkspace.shared.open(
        [site.url], withApplicationAt: browser, configuration: config)
      DesktopWorld.bringForward(opened)
    case .agent, .result: break
    }
  }
}

/// A borderless panel that takes the keyboard without taking the front from the user's app.
final class KeyPanel: NSPanel {
  var onCancel: (() -> Void)?
  /// ⌘W. Without it the panel stays, because something still waits for the user there.
  var onClose: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override func cancelOperation(_ sender: Any?) { onCancel?() }
}

extension AgentLoop.State {
  /// Goes on by itself, without a question for the user.
  var isAtWork: Bool { self == .thinking || self == .acting }
}

// MARK: Compact Airflow Overlay View

private struct QuickBarView: View {
  let bar: QuickBar
  @Environment(\.colorScheme) private var colorScheme

  private var phase: TaskPhase { bar.phase }
  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 26, style: .continuous) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      overlayHeader
        .padding(.horizontal, 18)
        .padding(.top, 12)
        .padding(.bottom, phase.isMicLive && !bar.showsTask ? 0 : 8)

      if phase.isMicLive && !bar.showsTask {
        AirflowRibbon(isLive: true, level: bar.mic.level, height: 38, compact: true)
          .padding(.horizontal, 2)
      } else if phase.showsProgressLine && !bar.showsTask {
        let grace: Duration? = {
          if case .preparing(let g, _) = phase { return g }
          return nil
        }()
        AirflowProgressLine(grace: grace, height: 2.5)
          .padding(.horizontal, 18)
          .padding(.bottom, 10)
      }

      VStack(alignment: .leading, spacing: 12) {
        if let partial = bar.partialTranscript, partial.text != bar.text {
          PartialTranscriptStrip(partial: partial)
        }
        if bar.showsTask, let task = bar.task {
          AgentCard(
            loop: task,
            isCard: false,
            isListening: { bar.isAnswering },
            observationStatus: { bar.observationStatus },
            onRetry: { bar.retryLast() },
            onReviewVisualConsent: { bar.openVisualConsent?() },
            origin: { bar.currentAgentOrigin },
            speechStatusLabel: { bar.speechSummary?() ?? bar.speechStatusSummary.footerLabel },
            onOpenAISettings: bar.openAISettings,
            onOpenAccessibilitySettings: bar.openAccessibilitySettings)
          if bar.takesRequest || !bar.pendingBusyInstructions.isEmpty || bar.activeRedirect != nil {
            Rectangle().fill(Look.line).frame(height: 1)
          }
        }
        if !bar.pendingBusyInstructions.isEmpty || bar.activeRedirect != nil {
          PendingBusyInstructionsStrip(bar: bar)
        }
        if bar.takesRequest || !bar.showsTask { RequestLine(bar: bar) }
      }
      .padding(.horizontal, 18)
      .padding(.bottom, 13)

      overlayFooter
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(Look.fill.opacity(0.45))
        .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
    }
    .frame(width: bar.width)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { bar.fit($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    .background {
      shape.fill(Look.ground.opacity(colorScheme == .dark ? 0.88 : 0.86))
    }
    .glassEffect(.regular, in: shape)
    .overlay {
      shape.strokeBorder(
        LinearGradient(
          colors: [Look.surfaceHighlight, Look.surfaceStroke],
          startPoint: .top,
          endPoint: .bottom),
        lineWidth: 1)
    }
    .clipShape(shape)
    .tint(Look.falls)
  }

  private var overlayHeader: some View {
    let interaction = bar.interaction
    return HStack(spacing: 8) {
      WindwakeIcon(size: 19)
      Text("Windwake")
        .font(Look.ours(12.5, .semibold))
        .foregroundStyle(Look.ink)
        .tracking(-0.2)
      Spacer(minLength: 6)
      if bar.activeRedirect != nil {
        compactStatusPill("Redirecting", symbol: "arrow.triangle.branch", color: Look.falls)
      } else if !bar.pendingBusyInstructions.isEmpty {
        compactStatusPill(
          "\(bar.pendingBusyInstructions.count) queued",
          symbol: "tray.full",
          color: Look.amber
        )
      } else if let consent = bar.pendingConsentSummary(), !consent.isEmpty {
        compactStatusPill(
          FailureDiagnostics.sanitize(consent, maxLength: 28),
          symbol: "hand.raised",
          color: Look.amber
        )
        .help(consent)
        .accessibilityLabel("Visual sharing: \(consent)")
      }
      StateBadge(phase: phase, micLevel: bar.mic.level, showsSource: phase != .idle)
      if bar.isOpen {
        if let stopLabel = interaction.stopLabel, !bar.showsTask || !bar.isTaskActive {
          Button {
            if bar.isTaskActive {
              bar.stopActiveTask(reason: "Stopped by user.")
            } else {
              bar.stopListeningOrDraft()
            }
          } label: {
            Label(stopLabel, systemImage: bar.isTaskActive ? "stop.fill" : "mic.slash")
              .font(Look.ours(11, .semibold))
          }
          .buttonStyle(WordButton(isDestructive: bar.isTaskActive))
          .accessibilityLabel(stopLabel)
          .help(interaction.stopHelp ?? stopLabel)
        }
        Button { bar.dismiss() } label: { Image(systemName: "xmark") }
          .buttonStyle(SymbolButton())
          .accessibilityLabel(interaction.dismissLabel)
          .help(interaction.dismissHelp)
      }
    }
  }

  private func compactStatusPill(_ text: String, symbol: String, color: Color) -> some View {
    HStack(spacing: 4) {
      Image(systemName: symbol)
        .font(Look.ours(9.5, .semibold))
      Text(text)
        .font(Look.ours(10.5, .semibold))
        .lineLimit(1)
    }
    .foregroundStyle(color)
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(color.opacity(0.12), in: Capsule())
    .overlay { Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.75) }
  }

  private var overlayFooter: some View {
    let interaction = bar.interaction
    return HStack(spacing: 8) {
      if let openAI = bar.openAISettings {
        Button(action: openAI) {
          Label(bar.aiSummary(), systemImage: "sparkle")
            .font(Look.ours(11, .medium))
            .foregroundStyle(Look.quiet)
            .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help("Open AI provider and model settings")
      } else {
        Text(bar.aiSummary())
          .font(Look.ours(11, .medium))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }
      Text("·").foregroundStyle(Look.quiet.opacity(0.45))
      let speechState = bar.speechStatusSummary
      let speechText = bar.speechSummary?() ?? speechState.footerLabel
      let speechSymbol = speechState.isReady ? "waveform" : "waveform.slash"
      if let openSpeech = bar.openSpeechSettings {
        Button(action: openSpeech) {
          Label(speechText, systemImage: speechSymbol)
            .font(Look.ours(11, .medium))
            .foregroundStyle(speechState.isReady ? Look.ink : Look.quiet)
            .lineLimit(1)
        }
        .buttonStyle(.plain)
        .help(speechState.setupDetail)
      } else {
        Label(speechText, systemImage: speechSymbol)
          .font(Look.ours(11, .medium))
          .foregroundStyle(speechState.isReady ? Look.ink : Look.quiet)
          .lineLimit(1)
          .help(speechState.setupDetail)
      }
      Spacer(minLength: 6)
      if let perf = bar.performance {
        Text(perf.compactSummary)
          .font(Look.mono(10, .medium))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
          .help(perf.detailLine)
      }
      if bar.usesHotKey && bar.performance == nil {
        Text("⌥Space")
          .font(Look.mono(10.5, .medium))
          .foregroundStyle(Look.quiet)
      }
      if !interaction.shortcutHint.isEmpty {
        Text(interaction.shortcutHint)
          .font(Look.ours(10.5, .medium))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }
    }
  }
}

/// Interim transcript draft displayed separately from committed typed text.
struct PartialTranscriptStrip: View {
  let partial: PartialTranscriptState

  private var badgeColor: Color {
    switch partial.safety {
    case .partialOnly: Look.quiet
    case .safeClause: Look.moss
    case .finalTranscript: Look.falls
    case .blockedApproval: Look.amber
    }
  }

  var body: some View {
    HStack(spacing: 8) {
      Text(partial.displayBadge)
        .font(Look.ours(10, .semibold))
        .foregroundStyle(badgeColor)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(badgeColor.opacity(0.12), in: Capsule())
      Text(partial.text)
        .font(Look.yours(12.5, .regular))
        .italic()
        .foregroundStyle(Look.quiet)
        .lineLimit(1)
        .truncationMode(.head)
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(partial.displayBadge): \(partial.text)")
  }
}

/// Visible queue/redirect status for instructions submitted while a task is running.
struct PendingBusyInstructionsStrip: View {
  let bar: QuickBar

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let redirect = bar.activeRedirect {
        row(redirect, isRedirect: true)
      }
      ForEach(bar.pendingBusyInstructions) { item in
        row(item, isRedirect: false)
      }
    }
  }

  private func row(_ item: PendingBusyInstruction, isRedirect: Bool) -> some View {
    let badgeColor: Color = {
      switch item.status {
      case .sendingRedirect, .redirectApplied: Look.falls
      case .redirectFailed: Look.danger
      case .awaitingConfirmation: Look.amber
      case .queued: Look.amber
      }
    }()
    return HStack(spacing: 8) {
      Image(systemName: item.source == .voice ? "waveform" : "text.cursor")
        .font(Look.ours(10, .semibold))
        .foregroundStyle(badgeColor)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text(item.statusBadge)
            .font(Look.ours(10, .semibold))
            .foregroundStyle(badgeColor)
          Text(item.previewText)
            .font(Look.ours(12, .medium))
            .foregroundStyle(Look.ink)
            .lineLimit(1)
        }
        if !item.reason.isEmpty {
          Text(item.reason)
            .font(Look.ours(10.5))
            .foregroundStyle(Look.quiet)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 6)
      if !isRedirect {
        Button(bar.isTaskActive ? "Stop & run" : "Run now") {
          bar.runPendingInstruction(id: item.id)
        }
        .buttonStyle(WordButton(isMain: !bar.isTaskActive))
        Button("Edit") { bar.editPendingInstruction(id: item.id) }
          .buttonStyle(.plain)
          .font(Look.ours(11, .medium))
          .foregroundStyle(Look.falls)
        Button { bar.discardPendingInstruction(id: item.id) } label: {
          Image(systemName: "xmark")
            .font(Look.ours(9.5, .bold))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Look.quiet)
        .accessibilityLabel("Discard queued instruction")
        .help("Discard queued instruction")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(Look.fill.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(badgeColor.opacity(0.24), lineWidth: 0.75)
    }
  }
}

/// Where a request is spoken or typed, in your own type.
private struct RequestLine: View {
  let bar: QuickBar
  @FocusState private var isFocused: Bool

  var body: some View {
    let interaction = bar.interaction
    let hasDraft = !bar.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    return VStack(alignment: .leading, spacing: 6) {
      if interaction.allowsTypedInput {
        HStack(spacing: 10) {
          TextField(
            "", text: Binding(get: { bar.text }, set: { bar.typed($0) }),
            prompt: Text(interaction.typedPlaceholder).foregroundStyle(Look.quiet)
          )
          .textFieldStyle(.plain)
          .font(Look.yours(bar.isTaskActive ? 15 : 20))
          .foregroundStyle(Look.ink)
          .focused($isFocused)
          .onSubmit { bar.submit() }
          .onExitCommand { bar.escape() }
          .accessibilityLabel(bar.isTaskActive ? "Redirect or queue instruction" : "Request")
          if bar.isStarting {
            Button("Run now") { bar.runNow() }
              .buttonStyle(WordButton(isMain: true))
              .accessibilityLabel("Run now")
              .help("Run immediately without waiting")
            Button("Cancel") { bar.stopListeningOrDraft() }
              .buttonStyle(WordButton())
              .accessibilityLabel("Cancel start")
          } else if hasDraft {
            Button(interaction.typedSubmitTitle) { bar.submit() }
              .buttonStyle(WordButton(isMain: true))
              .accessibilityLabel(interaction.typedSubmitTitle)
              .help("\(interaction.typedSubmitTitle) (Return)")
          }
          MicButton(bar: bar, size: bar.isTaskActive ? 30 : 34) {
            bar.isActivelyListening || bar.isStartingMicrophone ? bar.silence() : bar.listen()
          }
        }
      }
      let resolution = bar.hintResolution
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(resolution.text)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .lineLimit(2)
          .help(resolution.text)
        Spacer(minLength: 4)
        if !bar.showsTask, let action = resolution.suggestedAction,
          let handler = recoveryHandler(for: action)
        {
          Button(action.title, action: handler)
            .buttonStyle(.plain)
            .font(Look.ours(11, .semibold))
            .foregroundStyle(Look.falls)
            .fixedSize()
        }
      }
    }
    .task {
      // Request focus only while the overlay actively owns the keyboard.
      for _ in 0..<20 where bar.takesRequest && interaction.allowsTypedInput
        && bar.panel?.isKeyWindow == true && !(bar.panel?.firstResponder is NSText)
      {
        isFocused = false
        await Task.yield()
        isFocused = true
        try? await Task.sleep(for: .milliseconds(25))
      }
    }
  }

  private func recoveryHandler(for action: RecoveryAction) -> (() -> Void)? {
    switch action {
    case .retry: { bar.retryLast() }
    case .openAISettings: bar.openAISettings
    case .openAccessibilitySettings: bar.openAccessibilitySettings
    case .openVoiceSettings: bar.openSpeechSettings
    case .openMicrophoneSettings: bar.openMicrophoneSettings
    }
  }
}
