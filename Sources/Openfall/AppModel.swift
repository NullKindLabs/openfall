import AVFoundation
import AppKit
import OpenfallCore
import SwiftUI

/// Compatibility alias while callers migrate to `OpenCodeKeyStore`.
enum KeyStore {
  static func load() -> String? { OpenCodeKeyStore.load() }
  static func save(_ key: String) -> Bool { OpenCodeKeyStore.save(key) }
  static func remove() { OpenCodeKeyStore.remove() }
}

/// What the window, the bar and the agent share for as long as Windwake runs.
@MainActor @Observable final class AppModel {
  /// One request of this session. Kept in memory only.
  struct Activity: Identifiable {
    enum Outcome { case running, done, failed, stopped }
    let id = UUID()
    let request: String
    let date = Date()
    var outcome: Outcome
    var result: String
    var origin: TaskOrigin = .unknown
    var performanceSummary: String? = nil
    var performanceDetail: String? = nil
  }

  let agent = AgentController()
  var capture: ScreenCaptureController { agent.capture }
  /// Real interactive session UUID (distinct from the active task ID), nil when idle/ended.
  var activeSessionID: UUID? { agent.activeSessionID }
  let speech = LocalSpeechService.shared
  let bar: QuickBar
  let visited = BrowserHistory()
  let providers = ProviderController()
  private(set) var activity: [Activity] = []
  /// Origin of the active or most recently started agent task, preserved after `AgentController` clears selection.
  private(set) var lastRunOrigin: TaskOrigin = .unknown
  /// Latest coherent session snapshot from `AgentLoop.onSessionChange`, stored observably so
  /// SwiftUI refreshes when observation-ignored inference stages change.
  private(set) var agentSessionSnapshot: AgentSessionSnapshot?
  /// Latest measured performance feedback from local commands or agent tasks.
  private(set) var lastPerformance: PerformanceFeedback?
  var settingsPage = SettingsPage.general
  @ObservationIgnored private var hasStarted = false
  @ObservationIgnored private var openSettingsHandler: (id: UUID, action: @MainActor () -> Void)?
  /// Bounded stable-ID ledger for local voice controls (stop/pause/resume/dismiss).
  @ObservationIgnored private var handledVoiceLocalIDs: Set<UUID> = []
  @ObservationIgnored private var handledVoiceLocalOrder: [UUID] = []

  var microphoneStatus: MicrophonePermissionState { .from(microphone) }

  var speechStatusSummary: SpeechStatusSummary {
    SpeechStatusSummary.from(
      readiness: .from(speech.readiness, selectedModelName: speech.selectedModel?.displayName),
      isRefreshing: speech.isRefreshing,
      micStatus: microphoneStatus
    )
  }

  /// What still keeps Windwake from working, the most important first.
  enum Missing: Identifiable {
    case key, control, speech, microphone
    var id: Self { self }
    var title: String {
      switch self {
      case .key: "AI provider"
      case .control: "Accessibility"
      case .speech: "Local speech"
      case .microphone: "Microphone"
      }
    }
    var detail: String {
      switch self {
      case .key:
        "Needed for longer tasks. Add an OpenCode key or connect ChatGPT. Opening apps and sites works without one."
      case .control: "Lets Windwake read and use your apps."
      case .speech:
        "On-device speech recognition isn’t ready yet. Set it up in Voice settings; typing works without it."
      case .microphone: "Used only while the bar listens."
      }
    }
    var button: String {
      switch self {
      case .key, .speech: "Set up"
      case .control, .microphone: "Allow"
      }
    }
  }
  var missing: [Missing] {
    var result: [Missing] = []
    if !providers.hasActiveCredential || providers.missingPreviousModelID != nil
      || providers.selectedModel == nil
    {
      result.append(.key)
    }
    if !canControl { result.append(.control) }
    if !speech.isReady { result.append(.speech) } else if microphone != .authorized { result.append(.microphone) }
    return result
  }
  private(set) var tokens = 0
  @ObservationIgnored private var countedTokens = 0

  var key: String {
    get { providers.key }
    set { providers.key = newValue }
  }
  var isKeySaved: Bool { providers.isKeySaved }
  var hasSavedKey: Bool { providers.hasSavedKey }
  var provider: Provider {
    get { providers.provider }
    set { providers.provider = newValue }
  }
  /// The result of the last connection test.
  var connection: (isGood: Bool, text: String)? { providers.connection }
  var isTesting: Bool { providers.isTesting }

  var approvals: Approvals {
    didSet {
      UserDefaults.standard.set(approvals.everyday, forKey: "asksEveryday")
      UserDefaults.standard.set(approvals.serious, forKey: "asksSerious")
    }
  }

  private(set) var canControl = AXIsProcessTrusted()
  private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)

  init() {
    bar = QuickBar(speech: speech)
    let defaults = UserDefaults.standard
    approvals = Approvals(
      everyday: defaults.bool(forKey: "asksEveryday"),
      serious: defaults.object(forKey: "asksSerious") as? Bool ?? true)
  }

  /// Registers SwiftUI's `openSettings` action while `HomeWindow` is mounted.
  func setOpenSettingsHandler(id: UUID, _ action: (@MainActor () -> Void)?) {
    if let action {
      openSettingsHandler = (id, action)
    } else if openSettingsHandler?.id == id {
      openSettingsHandler = nil
    }
  }

  /// Opens the Settings window on `page`, falling back to AppKit before `HomeWindow` appears.
  func openSettings(page: SettingsPage) {
    settingsPage = page
    NSApp.activate()
    if let openSettingsHandler {
      openSettingsHandler.action()
    } else {
      _ = NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }
  }

  /// Starts app-wide services, global shortcuts, and bar/settings hooks once.
  func start() {
    guard !hasStarted else { return }
    hasStarted = true
    providers.onTokensUsed = { [weak self] used in self?.tokens += used }
    providers.onDisconnectAccount = { [weak self] account in
      self?.capture.revokeConsent(for: account)
      self?.agent.stopIfUsing(account: account, reason: "Account disconnected.")
    }
    providers.onSelectionChange = { [weak self] selection in
      self?.agent.handleProviderSelectionChange(to: selection)
    }
    providers.start()
    capture.currentSelection = { [weak self] in self?.providers.activeSelection }
    capture.onConsentSheetRequested = { AppDelegate.show() }
    Task {
      await speech.refresh()
      bar.syncVoiceReadiness()
    }

    AppDelegate.toggleBar = { [bar] in bar.toggle() }
    AppDelegate.keepWindow()
    // Looks through the app folders once, which takes a moment, before anything asks for it.
    Task.detached(priority: .utility) { _ = InstalledApps.catalog }
    watchPermissions()
    visited.refresh()
    bar.task = agent.loop
    agent.loop.approvals = { [weak self] in self?.approvals ?? .all }
    agent.isListening = { [bar] in bar.isAnswering }
    agent.onChange = { [weak self] in self?.changed($0) }
    agent.onObservationStatus = { [weak self] status in
      self?.bar.observationStatus = status
    }
    bar.sites = { [visited] in visited.book }
    bar.onOpen = { [visited] in visited.refresh() }
    bar.isAgentActive = { [agent] in agent.loop.state.isActive }
    bar.answerAgent = { [agent] in agent.loop.answer($0) }
    bar.stopAgent = { [agent] in agent.stop("Stopped by voice.") }
    bar.endVisualSession = { [weak self] reason in
      self?.agent.endActiveVisualSession(reason: reason)
    }
    bar.stopCapture = { [weak self] reason in
      self?.capture.emergencyStop(reason: reason)
    }
    bar.cancelInFlightRequests = { _ in
      (Planner.defaultTransport as? EphemeralHTTPTransport)?.cancelAll()
    }
    bar.agentSessionSnapshot = { [weak self] in self?.agent.sessionSnapshot }
    bar.steerAgent = { [weak self] instruction in
      self?.submitRedirect(instruction, id: nil, source: .typed)
    }
    bar.steerAgentWithSource = { [weak self] instruction, id, source in
      self?.submitRedirect(
        instruction,
        id: id,
        source: source == .voice ? .voice : .typed,
        requireCompleteClause: source == .voice ? true : nil
      )
    }
    bar.safeClauseHandler = { [weak self] text, id in
      guard let self, self.bar.acceptsVoiceSafeClauses else { return false }
      guard !self.bar.isConfirming, !self.bar.isAsking, !self.bar.isVisualConsentPending else {
        return false
      }
      let decision = VoiceDirectiveIntent.resolve(
        text,
        id: id,
        source: .voice,
        pathway: .stableClause,
        host: self.voiceDirectiveHostState
      )
      let directive = decision.directiveText ?? text
      if self.agent.loop.state.isActive {
        switch decision.intent {
        case .local(let command):
          return self.performVoiceLocalCommand(command, id: id)
        case .appendClause:
          switch self.agent.appendClause(
            directive, id: id, source: .voice, requireCompleteClause: true)
          {
          case .accepted, .ignoredDuplicate:
            return true
          case .ignoredInactive:
            // Busy-state race: the task ended between the state check and append. A complete safe
            // local action may still dispatch early; other text stays for the final transcript.
            return self.bar.earlyDispatchSafeLocalAction(text: text, id: id)
          case .rejected:
            return false
          }
        case .correction:
          switch self.agent.correct(
            directive, id: id, source: .voice, requireCompleteClause: true)
          {
          case .accepted, .ignoredDuplicate:
            return true
          case .ignoredInactive:
            break
          case .rejected:
            return false
          }
        case .hold, .blocked:
          return false
        }
      }
      switch decision.intent {
      case .local(let command):
        return self.performVoiceLocalCommand(command, id: id)
      case .hold, .blocked:
        return false
      case .appendClause, .correction:
        return self.bar.earlyDispatchSafeLocalAction(text: text, id: id)
      }
    }
    bar.pendingConsentSummary = { [weak self] in
      guard let self else { return nil }
      let descriptor = self.capture.visualSharingDescriptor
      if descriptor.isPendingReview { return "Approval needed" }
      if descriptor.isSharingEnabled || descriptor.isCapturing || descriptor.isRecordingLocalReplay {
        return descriptor.shortLabel
      }
      return nil
    }
    bar.onPerformance = { [weak self] feedback in
      self?.applyPerformance(feedback)
    }
    agentSessionSnapshot = agent.sessionSnapshot
    agent.onSessionChange = { [weak self] snapshot in
      self?.agentSessionSnapshot = snapshot
      self?.bar.observeAgentSession(snapshot)
    }
    bar.onInstant = { [weak self] request, result in
      guard let self else { return }
      let performance = self.bar.performance
      let failed = performance?.outcomeLabel == "failed"
      self.record(
        request,
        failed ? .failed : .done,
        result,
        origin: .localCommand,
        performanceSummary: performance?.compactSummary,
        performanceDetail: performance?.detailLine
      )
    }
    bar.agentOrigin = { [weak self] in self?.lastRunOrigin ?? .unknown }
    bar.microphonePermissionOverride = { [weak self] in self?.microphoneStatus ?? .notDetermined }
    bar.aiSummary = { [weak self] in
      guard let self else { return "AI · Remote text" }
      return self.providers.hasActiveCredential
        ? self.providers.activeSourceLabel
        : "Local only · No AI provider"
    }
    bar.speechSummary = { [weak self] in
      self?.speechStatusSummary.footerLabel ?? "Speech · Checking…"
    }
    bar.openAISettings = { [weak self] in
      self?.openSettings(page: .ai)
    }
    bar.openSpeechSettings = { [weak self] in
      self?.openSettings(page: .voice)
    }
    bar.openAccessibilitySettings = { [weak self] in
      self?.allowControl()
    }
    bar.openMicrophoneSettings = { [weak self] in
      self?.allowMicrophone()
    }
    bar.openVisualConsent = { [weak self] in
      guard let self, self.capture.pendingPreviewFrame != nil else { return }
      self.capture.showsConsentSheet = true
      AppDelegate.show()
    }
    bar.onRetry = { [weak self] request in
      guard let self else { return }
      if !self.bar.isOpen, self.bar.panel != nil {
        self.bar.open(docked: false, listens: false)
        self.bar.typed(request)
        self.bar.submit()
      } else {
        self.runAgain(request)
      }
    }
    bar.startAgent = { [weak self] request, front in
      guard let self else { return "Windwake is closing." }
      guard let selection = providers.selectionSnapshot() else {
        return providers.startBlockerMessage() ?? "Configure an AI provider and model in Settings → AI."
      }
      let origin = TaskOrigin.remoteProvider(selection.provider.shortName)
      let problem = agent.start(
        goal: request, target: front ?? "Finder", selection: selection,
        credentialProvider: providers.credentialProvider(for: selection), fromBar: true,
        usesTarget: front != nil && BarRoute.meansFrontApp(request), sites: visited.book)
      if problem == nil {
        lastRunOrigin = origin
        record(request, .running, "", origin: origin)
      }
      return problem
    }
    bar.activate()
  }

  func record(
    _ request: String,
    _ outcome: Activity.Outcome,
    _ result: String,
    origin: TaskOrigin = .unknown,
    performanceSummary: String? = nil,
    performanceDetail: String? = nil
  ) {
    activity.insert(
      Activity(
        request: request,
        outcome: outcome,
        result: result,
        origin: origin,
        performanceSummary: performanceSummary,
        performanceDetail: performanceDetail
      ),
      at: 0
    )
    if activity.count > 50 { activity.removeLast() }
  }
  private func submitRedirect(
    _ instruction: String,
    id: UUID?,
    source: AgentInputSource,
    requireCompleteClause: Bool? = nil
  ) -> String? {
    if source == .voice {
      return submitVoiceDirective(
        instruction,
        id: id ?? UUID(),
        pathway: .finalTranscript
      )
    }
    let result: AgentCommandResult
    if let id {
      result = agent.correct(
        instruction, id: id, source: source, requireCompleteClause: requireCompleteClause)
    } else {
      result = agent.correct(
        instruction, source: source, requireCompleteClause: requireCompleteClause)
    }
    switch result {
    case .accepted:
      return nil
    case .ignoredDuplicate:
      return "That redirect was already sent."
    case .ignoredInactive:
      return "No task is running."
    case .rejected(let reason):
      return reason
    }
  }

  /// Routes a classified spoken final directive to local control, `appendClause`, or an explicit
  /// `correct`, preserving the caller's stable ID and the final transcript's original text.
  private func submitVoiceDirective(
    _ text: String,
    id: UUID,
    pathway: VoiceDirectivePathway
  ) -> String? {
    let decision = VoiceDirectiveIntent.resolve(
      text,
      id: id,
      source: .voice,
      pathway: pathway,
      host: voiceDirectiveHostState
    )
    let directive = decision.directiveText ?? text
    switch decision.intent {
    case .appendClause:
      switch agent.appendClause(
        directive, id: decision.id, source: .voice, requireCompleteClause: true)
      {
      case .accepted, .ignoredDuplicate:
        return nil
      case .ignoredInactive:
        return "No task is running."
      case .rejected(let reason):
        return reason
      }
    case .correction:
      switch agent.correct(
        directive, id: decision.id, source: .voice, requireCompleteClause: true)
      {
      case .accepted, .ignoredDuplicate:
        return nil
      case .ignoredInactive:
        return "No task is running."
      case .rejected(let reason):
        return reason
      }
    case .local(let command):
      return performVoiceLocalCommand(command, id: decision.id) ? nil : "No task is running."
    case .hold(let reason):
      return reason.message
    case .blocked(let reason):
      return reason.message
    }
  }

  /// Snapshot of prompt/session state used to hold spoken directives that must not bypass a
  /// pending approval, question, or visual-consent prompt.
  private var voiceDirectiveHostState: VoiceDirectiveHostState {
    let snapshot = agent.sessionSnapshot
    let visual = bar.isVisualConsentPending || snapshot.pendingVisualConsentID != nil
    return VoiceDirectiveHostState(
      isTaskActive: agent.loop.state.isActive || snapshot.phase.isActive,
      isPaused: agent.isPaused || snapshot.isPaused,
      isConfirming: bar.isConfirming || snapshot.pendingConfirmationID != nil,
      isAsking: snapshot.pendingQuestionID != nil || (bar.isAsking && !visual),
      isVisualConsentPending: visual
    )
  }

  /// Executes a local spoken control at most once per stable voice directive ID. Local controls
  /// never approve actions, answer questions, or resolve visual consent.
  @discardableResult
  private func performVoiceLocalCommand(_ command: VoiceLocalCommand, id: UUID) -> Bool {
    guard claimVoiceLocalCommand(id) else { return true }
    switch command {
    case .stop:
      guard agent.loop.state.isActive else { return true }
      stopActiveTask(reason: "Stopped by voice.")
    case .pause:
      guard agent.loop.state.isActive, !agent.isPaused else { return true }
      _ = agent.pause("Paused by voice.")
    case .resume:
      guard agent.loop.state.isActive, agent.isPaused else { return true }
      _ = agent.resume()
    case .dismiss:
      dismissOverlay()
    }
    return true
  }

  private func claimVoiceLocalCommand(_ id: UUID) -> Bool {
    guard handledVoiceLocalIDs.insert(id).inserted else { return false }
    handledVoiceLocalOrder.append(id)
    if handledVoiceLocalOrder.count > 512 {
      handledVoiceLocalIDs.remove(handledVoiceLocalOrder.removeFirst())
    }
    return true
  }
  func stopActiveTask(reason: String = "Stopped by user.") {
    bar.stopActiveTask(reason: reason)
  }
  func dismissOverlay() {
    bar.dismiss()
  }
  private func applyPerformance(_ feedback: PerformanceFeedback) {
    lastPerformance = feedback
    guard let index = activity.firstIndex(where: { $0.outcome == .running })
      ?? activity.indices.first
    else { return }
    activity[index].performanceSummary = feedback.compactSummary
    activity[index].performanceDetail = feedback.detailLine
  }
  func runAgain(_ request: String) {
    if !bar.isOpen { bar.open(docked: true, listens: false) }
    bar.typed(request)
    bar.submit()
  }
  func clearActivity() { activity.removeAll { $0.outcome != .running } }

  private func changed(_ state: AgentLoop.State) {
    bar.agentChanged(state)
    if !state.isActive {
      tokens += agent.loop.tokens - countedTokens
      countedTokens = agent.loop.tokens
    }
    if let perf = bar.performance { lastPerformance = perf }
    guard let index = activity.firstIndex(where: { $0.outcome == .running }) else { return }
    if let perf = bar.performance {
      activity[index].performanceSummary = perf.compactSummary
      activity[index].performanceDetail = perf.detailLine
    }
    switch state {
    case .finished(let text):
      activity[index].outcome = .done
      activity[index].result = text
      if activity[index].origin == .unknown { activity[index].origin = lastRunOrigin }
    case .stopped(let reason):
      let safe = FailureDiagnostics.sanitize(reason, maxLength: 260)
      activity[index].outcome = .stopped
      activity[index].result = safe
      if activity[index].origin == .unknown { activity[index].origin = lastRunOrigin }
    default: break
    }
  }

  // MARK: Provider Credentials & Connection

  func saveKey() { providers.saveKey() }
  /// Takes the OpenCode key out of the Keychain; it stays in use until Windwake quits.
  func forgetKey() { providers.forgetKey() }
  func testConnection() { providers.testConnection() }

  // MARK: Permissions

  /// The switches are in System Settings. macOS says when the one for Accessibility changes, a
  /// moment before it counts; the other is looked at when the user comes back.
  private func watchPermissions() {
    DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(300))
        self?.checkPermissions()
      }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.checkPermissions() } }
  }

  func checkPermissions() {
    // Setting a value again would redraw the window.
    let control = AXIsProcessTrusted()
    if control != canControl { canControl = control }
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    if status != microphone {
      microphone = status
      bar.syncVoiceReadiness()
    }
    capture.checkPermission()
  }
  func allowControl() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    openSettings("Privacy_Accessibility")
  }
  func allowMicrophone() {
    guard microphone == .notDetermined else { return openSettings("Privacy_Microphone") }
    Task {
      _ = await AVCaptureDevice.requestAccess(for: .audio)
      checkPermissions()
    }
  }
  private func openSettings(_ pane: String) {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
  }
}
