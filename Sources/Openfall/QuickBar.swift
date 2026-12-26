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
    return .from(mic.speech.readiness, selectedModelName: mic.speech.selectedModel?.displayName)
  }

  var currentMicPermission: MicrophonePermissionState {
    if let microphonePermissionOverride { return microphonePermissionOverride() }
    if isCheck { return .authorized }
    return .from(AVCaptureDevice.authorizationStatus(for: .audio))
  }

  var speechStatusSummary: SpeechStatusSummary {
    #if DEBUG
      let refreshing = isSpeechRefreshingOverride?() ?? mic.speech.isRefreshing
    #else
      let refreshing = mic.speech.isRefreshing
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

  /// Unified UI phase mapped from this bar and its attached `AgentLoop`.
  var phase: TaskPhase { TaskPhase.from(bar: self, loop: task) }

  init(isCheck: Bool = false, speech: LocalSpeechService? = nil) {
    self.isCheck = isCheck
    self.mic = MicListener(speech: speech)
    let defaults = UserDefaults.standard
    usesHotKey = isCheck ? false : defaults.object(forKey: "quickBarHotKey") as? Bool ?? true
    listensForName = isCheck ? false : defaults.bool(forKey: "listenForName")
    isPatient = isCheck ? false : defaults.bool(forKey: "waitsLonger")
    mic.onText = { [weak self] in self?.heard($0) }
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
    if isOpen { return close() }
    open(docked: isHomeShown && NSApp.isActive && AppDelegate.window?.isKeyWindow == true)
  }

  /// `docked` uses the main window instead of the floating bar, for as long as it is in front.
  func open(docked: Bool = false, listens: Bool = true) {
    guard !isOpen else { return }
    isOpen = true
    isDocked = docked
    text = ""
    message = ""
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    wasSpoken = false
    wantsVoice = listens && isVoiceReady
    onOpen?()
    if docked {
      // Never allow a stale floating bar while docked in the main window.
      hidePanel()
    } else {
      show()
    }
    if isAgentActive?() == true { message = Self.working }
    if listens, isVoiceReady { listen() }
  }

  /// Ends listening too. A running task goes on, and stays in sight with its Stop and its questions.
  func close() {
    pauseStart()
    isListening = false
    isOpen = false
    isDocked = false
    message = ""
    text = ""
    lastRequest = ""
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    opened = nil
    mic.forget()
    updateMic()
    if isAgentActive?() == true, task != nil { return show(takesKeyboard: false) }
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

  /// Esc stops a running task. Without one it drops the request, then closes the bar.
  func escape() {
    if isAgentActive?() == true {
      if let task { task.stop("Stopped with Esc.") } else { stopAgent?() }
      return
    }
    guard isStarting || !text.isEmpty else { return close() }
    drop("Cancelled. What next?")
  }

  private func drop(_ message: String) {
    pauseStart()
    text = ""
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
    isActivelyListening || isStartingMicrophone || !text.isEmpty || isAgentActive?() == true
      ? undock() : close()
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

  private static let working = "Working… Say “stop” to stop it"

  // MARK: Place on screen

  /// The middle of the bar's lower edge. It grows upward from there, and is dragged by it.
  @ObservationIgnored private var anchor = NSPoint.zero
  @ObservationIgnored private var placing = 0
  @ObservationIgnored private var moves: (any NSObjectProtocol)?
  @ObservationIgnored private var screenObserver: (any NSObjectProtocol)?

  /// Something runs or was found, so the bar shows that.
  var showsTask: Bool { task.map { $0.state != .idle } ?? false }
  /// There is a line to type or speak into. While a task runs, there is nothing to add to it.
  var takesRequest: Bool { isOpen && !(showsTask && task?.state.isActive == true) }
  var width: CGFloat { takesRequest ? 548 : task?.state.isAtWork == true ? 430 : 492 }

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
    panel.onClose = { [weak self] in self?.close() }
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
    // During a task every phrase stands alone, so that "stop" is heard after other talk.
    let isBusy = isAgentActive?() == true
    mic.joinsPhrases = isAnswering || (isListening && !isBusy)
    mic.pause = isPatient || isAnswering ? 0.8 : isBusy ? 0.5 : isListening ? 0.35 : 0.8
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
    mic.forget()
    updateMic()
  }

  /// Ready for the next request.
  private func listenAgain() {
    mic.forget()
    if isOpen, wantsVoice, isVoiceReady { isListening = true } else if !isVoiceReady { isListening = false }
    updateMic()
  }

  /// Shows how the task goes. Its question may be answered by voice.
  func agentChanged(_ state: AgentLoop.State) {
    let hadQuestion = hasQuestion
    hasQuestion = false
    switch state {
    case .idle: break
    case .thinking, .acting: message = Self.working
    case .confirming: message = "Needs your approval"
    case .asking(let question):
      hasQuestion = (task?.pendingVisualConsentID == nil)
      message = question
    case .finished: message = "Done. What next?"
    case .stopped(let reason):
      let safe = FailureDiagnostics.sanitize(reason, maxLength: 260)
      message = safe
      if case .failed = TaskPhase.classifyStopped(safe, origin: currentAgentOrigin) {
        // Never keep claiming "Listening on this Mac" immediately under a failed task.
        endListening()
      }
    }
    // Words said for one thing never count for the next.
    if !state.isActive { observationStatus = "" }
    if hasQuestion != hadQuestion || !state.isActive { mic.forget() }
    updateMic()
    if state == .idle, !isOpen { hidePanel() }
  }

  private func heardNothing() {
    if isActivelyListening, !isStarting { message = "Didn’t catch that. Still listening, say it again" }
  }

  /// Everything said since the request began, as text.
  func heard(_ spoken: String) {
    let command = WakePhrase.command(in: spoken)
    if isOpen, SpokenRequest.closesBar(spoken, isAnswer: hasQuestion)
      || SpokenRequest.closesBar(command ?? "", isAnswer: hasQuestion)
    {
      return close()
    }
    if isAgentActive?() == true {
      if intake.receive(command ?? spoken, id: UUID(), isFinal: true, busy: true) == .stop {
        stopAgent?()
      } else if isAnswering, isAnswer(spoken) {
        answerAgent?(spoken)
      }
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
    let hadRequest = !text.isEmpty
    pauseStart()
    if hadRequest, SpokenRequest.isTakenBack(words) { return drop("Cancelled. What next?") }
    guard !words.isEmpty else { return }
    if !hadRequest, let last = opened, last.at.duration(to: .now) < .seconds(8),
      let whole = SpokenRequest.joined(words, to: last.request)
    {
      words = whole
    }
    let state = SpokenRequest.judge(words)
    guard state != .nothing else { return heardNothing() }
    switch intake.receive(words, id: UUID(), isFinal: true, busy: false) {
    case .stop: drop("Nothing is running. Say “close” to close me")
    case .blocked(let reason):
      message = reason
      mic.forget()
    case .preview, .draft:
      text = words
      message = state == .unfinished ? "Go on, I’m listening…" : ""
      if state != .unfinished {
        let delay = route(words).delay(isPatient: isPatient)
        beginStart(after: state == .complete ? delay : .milliseconds(isPatient ? 3000 : 2200))
      }
    case .ignore: break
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
  }

  private func beginStart(after delay: Duration) {
    startDelay = delay
    isStarting = true
    countdown = Task { [weak self] in
      try? await Task.sleep(for: delay)
      while let self, !Task.isCancelled, self.mic.isSpeaking || self.mic.isTranscribing {
        try? await Task.sleep(for: .milliseconds(20))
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
        messageNeedsAISettings: messageNeedsAISettings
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
    message = ""
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    wasSpoken = false
    opened = nil
    pauseStart()
    if !value.isEmpty { if isListening { endListening() } } else { listenAgain() }
  }

  func submit() {
    let request = text.trimmingCharacters(in: .whitespacesAndNewlines)
    pauseStart()
    guard !request.isEmpty, isOpen else { return }
    guard request.count <= 1000 else {
      message = "Please use fewer than 1,000 characters."
      return
    }
    if isAgentActive?() == true {
      message = "A task is running. Stop it first."
      return
    }
    voiceUnavailableNotice = false
    lastUnavailableMessage = ""
    messageNeedsAISettings = false
    lastRequest = request
    let app = NSWorkspace.shared.frontmostApplication
    let front = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : app
    let route = route(request)
    opened = nil
    switch route {
    case .result(let answer):
      lastLocalOutcomeOrigin = .localCommand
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
      Task {
        do {
          try await perform(route, front)
          if message == "Opening…" { message = "Done. What next?" }
          onInstant?(request, "Opened")
        } catch {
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
        let diag = FailureDiagnostics.classify(reason: problem, origin: .unknown)
        message = diag.safeSummary
        messageNeedsAISettings = diag.primaryActions.contains(.openAISettings)
        mic.forget()
      } else {
        text = ""
        message = Self.working
        releaseKeyboard()
        listenAgain()
      }
    }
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

      VStack(alignment: .leading, spacing: 14) {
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
          if bar.takesRequest { Rectangle().fill(Look.line).frame(height: 1) }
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
    HStack(spacing: 8) {
      WindwakeIcon(size: 19)
      Text("Windwake")
        .font(Look.ours(12.5, .semibold))
        .foregroundStyle(Look.ink)
        .tracking(-0.2)
      Spacer(minLength: 8)
      StateBadge(phase: phase, micLevel: bar.mic.level, showsSource: phase != .idle)
      if bar.isOpen {
        Button { bar.close() } label: { Image(systemName: "xmark") }
          .buttonStyle(SymbolButton())
          .accessibilityLabel("Close overlay")
          .help("Close (⌥Space)")
      }
    }
  }

  private var overlayFooter: some View {
    HStack(spacing: 10) {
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
      if bar.usesHotKey {
        Text("⌥Space")
          .font(Look.mono(10.5, .medium))
          .foregroundStyle(Look.quiet)
      }
      if phase.isActive || !bar.text.isEmpty {
        Text("Esc to stop")
          .font(Look.ours(11, .medium))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }
    }
  }
}

/// Where a request is spoken or typed, in your own type.
private struct RequestLine: View {
  let bar: QuickBar
  @FocusState private var isFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        TextField(
          "", text: Binding(get: { bar.text }, set: { bar.typed($0) }),
          prompt: Text("What should I do?").foregroundStyle(Look.quiet)
        )
        .textFieldStyle(.plain)
        .font(Look.yours(20))
        .foregroundStyle(Look.ink)
        .focused($isFocused)
        .onSubmit { bar.submit() }
        .onExitCommand { bar.escape() }
        .accessibilityLabel("Request")
        if !bar.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          Button("Run") { bar.submit() }
            .buttonStyle(WordButton(isMain: true))
            .accessibilityLabel("Run request")
            .help("Run request (Return)")
        }
        MicButton(bar: bar, size: 34) { bar.isActivelyListening || bar.isStartingMicrophone ? bar.silence() : bar.listen() }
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
      for _ in 0..<20 where bar.takesRequest && bar.panel?.isKeyWindow == true
        && !(bar.panel?.firstResponder is NSText)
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
