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
    enum Outcome { case running, done, stopped }
    let id = UUID()
    let request: String
    let date = Date()
    var outcome: Outcome
    var result: String
  }

  let agent = AgentController()
  var capture: ScreenCaptureController { agent.capture }
  let speech = LocalSpeechService.shared
  let voicePreferences = VoicePreferencesStore.shared
  let wakeAliases = WakeAliasStore.shared
  let microphones = MicrophoneCatalog.shared
  let bar: QuickBar
  let visited = BrowserHistory()
  let providers = ProviderController()
  let privacy = PrivacyController()
  let workspace = WorkspaceController()
  let memory = MemoryController()
  let systemBridges = WorkflowSystemBridges()
  private(set) var activity: [Activity] = []
  var settingsPage = SettingsPage.general
  @ObservationIgnored private var hasStarted = false
  @ObservationIgnored private var hasShutDown = false
  @ObservationIgnored private var automationStorage: WorkflowAutomationController?
  @ObservationIgnored private var terminationObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var openSettingsHandler: (id: UUID, action: @MainActor () -> Void)?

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
        "Needed for longer tasks. Add an OpenCode key, configure a cloud API key, or use a local model server. Opening apps and sites works without one."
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
      // `Approvals.pointer` opts out of pointer questions; "asksPointer" stores the positive UI choice.
      UserDefaults.standard.set(!approvals.pointer, forKey: "asksPointer")
    }
  }

  private(set) var canControl = AXIsProcessTrusted()
  private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)

  init() {
    bar = QuickBar(speech: speech)
    let defaults = UserDefaults.standard
    let asksPointer = defaults.object(forKey: "asksPointer") as? Bool ?? true
    approvals = Approvals(
      everyday: defaults.bool(forKey: "asksEveryday"),
      serious: defaults.object(forKey: "asksSerious") as? Bool ?? true,
      pointer: !asksPointer)
    agent.privacyPolicyProvider = { [weak self] in self?.privacy.policy ?? .default }
    bar.privacyPolicyProvider = { [weak self] in self?.privacy.policy ?? .default }
  }

  /// Shared automation controller; created on first use with real desktop closures.
  var automation: WorkflowAutomationController {
    if let existing = automationStorage { return existing }
    let controller = WorkflowAutomationController(
      store: WorkflowStore(file: AppModel.workflowFileURL),
      observe: { [weak self] in
        guard let self else { throw Problem("Windwake is closing.") }
        return try await self.agent.world.observe()
      },
      perform: { [weak self] step, screen in
        guard let self else { throw Problem("Windwake is closing.") }
        if case .refuse(let reason) = self.evaluatePrivacy(
          step, on: screen, granted: [], treatScrollAsMutation: true)
        {
          throw Problem(reason)
        }
        try await self.agent.world.perform(step, on: screen)
      },
      approvals: { [weak self] in self?.approvals ?? Approvals() },
      safetyCheck: { [weak self] context in
        guard let self else { return .refuse("Windwake is closing.") }
        if case .refuse(let reason) = self.evaluatePrivacy(
          context.step, on: context.screen, granted: context.granted,
          treatScrollAsMutation: true)
        {
          return .refuse(reason)
        }
        let verdict = AgentPolicy.decide(
          context.step, on: context.screen, goal: context.goal,
          granted: context.granted, known: [], approvals: context.approvals)
        if case .allow = verdict, case .open(let app) = context.step,
          !context.granted.contains(app), !context.approvals.everyday
        {
          return .confirm("Lets Windwake read \(app) and act in it for this task.")
        }
        return verdict
      },
      submitTask: nil
    )
    controller.onNotification = { [weak self] notification in
      self?.systemBridges.deliver(notification)
    }
    automationStorage = controller
    return controller
  }

  private static var workflowFileURL: URL {
    URL.applicationSupportDirectory
      .appendingPathComponent("Openfall")
      .appendingPathComponent("workflows.json")
  }

  /// Warms the local speech helper only when the user explicitly opted into listening.
  func prepareVoiceIfNeeded() {
    speech.refreshPowerState()
    guard bar.listensForName || bar.isListening else { return }
    Task { await speech.warmUpIfAppropriate() }
  }

  /// Local, interruptible spoken response via the shared system synthesizer.
  func speakResponse(_ text: String) {
    speech.refreshPowerState()
    let language = SpeechLanguageOption.resolve(speech.language).speechVoiceLanguage
    _ = SpokenResponse.shared.speak(text, language: language)
  }

  func stopSpeaking() {
    SpokenResponse.shared.stop()
  }

  /// Re-reads workflow definitions/replays and refreshes the privacy indicator.
  func refreshWorkspaceState() {
    workspace.workflows = (try? WorkflowStore(file: AppModel.workflowFileURL).load()) ?? []
    workspace.syncReplays(from: capture.replays)
    privacy.refreshIndicator(
      captureStatus: capture.status, isListening: bar.isAnswering,
      hasPendingApproval: agent.loop.state.isActive && !workspace.pendingApprovals.isEmpty,
      hasPendingVisualConsent: agent.loop.pendingVisualConsentID != nil)
  }

  /// Stops microphone, speech, capture, automation triggers, and the active loop on quit.
  func shutdown() {
    guard !hasShutDown else { return }
    hasShutDown = true
    if let terminationObserver {
      NotificationCenter.default.removeObserver(terminationObserver)
      self.terminationObserver = nil
    }
    bar.shutdown()
    stopSpeaking()
    agent.loop.stop("Windwake is quitting.")
    capture.emergencyStop(reason: "Windwake is quitting.")
    automationStorage?.shutdown()
    systemBridges.shutdown()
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
    providers.start()
    capture.currentSelection = { [weak self] in
      self?.providers.selectionSnapshot(for: .vision)
    }
    capture.onConsentSheetRequested = { AppDelegate.show() }
    Task { await speech.refresh() }

    // Workspace, privacy center, local memory, and capture history.
    memory.isPrivateModeProvider = { [weak self] in self?.privacy.isPrivateMode ?? false }
    memory.maximumAgeDaysProvider = {
      [weak self] in self?.privacy.policy.retention.maxMemoryAgeDays ?? 90
    }
    workspace.privacyProvider = { [weak self] in self?.privacy.policy ?? .default }
    workspace.memorySummaryProvider = {
      [weak self] in self?.memory.summaryForDiagnostics ?? .none
    }
    workspace.captureStatusProvider = {
      [weak self] in self?.capture.status ?? .accessibilityOnly
    }
    workspace.onRequestWipeMemory = { [weak self] in _ = self?.memory.wipe() }
    workspace.onLaunch = { [weak self] request in
      self?.launchWorkspaceTask(request) ?? "Windwake is closing."
    }
    workspace.onStop = { [weak self] _ in
      self?.agent.loop.stop("Stopped from workspace.")
      self?.capture.emergencyStop(reason: "Stopped from workspace.")
      self?.stopSpeaking()
    }
    workspace.onApprove = { [weak self] _, approved in
      self?.agent.loop.respond(approved)
    }
    workspace.onResolveVisualConsent = { [weak self] _, requestID, approved in
      _ = self?.agent.loop.resolveVisualConsent(id: requestID, approved: approved)
    }
    workspace.onRunWorkflow = { [weak self] workflow in
      guard let self else { return "Windwake is closing." }
      let automation = self.automation
      automation.load()
      let definition =
        automation.library.workflows.first(where: { $0.id == workflow.id })
        ?? automation.library.workflows.first(where: {
          $0.name == workflow.name && $0.target == workflow.target
        })
      guard let definition else {
        return "Save “\(workflow.name)” in Automations before running it."
      }
      guard definition.isRunnable else {
        return "“\(definition.name)” is disabled or awaiting import review in Automations."
      }
      self.bar.showMessage("Running “\(definition.name)”…")
      Task { @MainActor [weak self] in
        guard let self else { return }
        if let result = await self.automation.runWorkflow(id: definition.id) {
          self.record(
            workflow.name, result.succeeded ? .done : .stopped, result.summaryText)
          self.bar.showMessage(result.summaryText)
        } else {
          let status = self.automation.status
          self.record(workflow.name, .stopped, status)
          self.bar.showMessage(status)
        }
      }
      return nil
    }
    workspace.onDeleteReplay = { [weak self] id in
      guard let self, let record = self.capture.replays.first(where: { $0.id == id }) else {
        return
      }
      self.capture.deleteReplay(record)
    }
    workspace.onDeleteAllReplays = { [weak self] in self?.capture.deleteAllReplays() }

    privacy.memoryEnabledProvider = { [weak self] in self?.memory.isEnabled ?? false }
    privacy.onPolicyChanged = { [weak self] policy in
      guard let self else { return }
      self.capture.privacyPolicy = policy
      self.workspace.handlePrivateModeChanged(policy.privateMode)
      self.memory.handlePrivateModeChanged(policy.privateMode)
      self.privacy.refreshIndicator(
        captureStatus: self.capture.status, isListening: self.bar.isAnswering)
      self.refreshWorkspaceState()
    }
    privacy.onNetworkEntry = { [weak self] entry in self?.workspace.recordNetwork(entry) }
    privacy.onWipe = { [weak self] scope in self?.workspace.wipe(scope) }
    privacy.onEmergencyStop = { [weak self] in
      guard let self else { return }
      self.capture.emergencyStop(reason: "Emergency stop.")
      self.agent.loop.stop("Emergency stop.")
      self.stopSpeaking()
      self.bar.silence()
      self.automationStorage?.shutdown()
    }

    capture.onScreenshotRecorded = { [weak self] frame, attestation in
      guard let self else { return }
      self.workspace.recordScreenshot(frame, attestation: attestation)
      if let selection = self.capture.currentSelection() ?? self.providers.activeSelection {
        self.privacy.previewVisual(
          targetAppName: frame.targetAppName, width: frame.width, height: frame.height,
          byteCount: frame.imageData.count, provider: selection.provider.shortName,
          modelID: selection.modelID, redaction: attestation)
      }
    }
    capture.onReplayRecorded = { [weak self] record in
      self?.workspace.recordReplay(record)
    }

    agent.loop.privacyEvaluator = { [weak self] step, screen, granted in
      guard let self else { return .allow }
      return self.evaluatePrivacy(step, on: screen, granted: granted)
    }
    agent.privacyPolicyProvider = { [weak self] in self?.privacy.policy ?? .default }
    bar.privacyPolicyProvider = { [weak self] in self?.privacy.policy ?? .default }
    agent.loop.memoryContext = { [weak self] goal, taskID in
      guard let self, self.memory.canUseMemory else { return nil }
      return self.memory.promptContext(goal: goal, taskID: taskID)
    }
    agent.loop.onOutgoingRequest = { [weak self] system, user, hasVisual in
      guard let self, !hasVisual else { return }
      let selection = self.providers.activeSelection ?? self.providers.selectionSnapshot()
      let providerName = selection?.provider.shortName ?? self.providers.provider.shortName
      let modelID = selection?.modelID ?? self.providers.selectedModel?.id ?? "no model"
      self.privacy.previewText(
        user: user, system: system, provider: providerName, modelID: modelID)
    }
    agent.loop.requestEvaluator = { [weak self] estimatedTokens in
      guard let self else { return "Windwake is closing." }
      if let egress = self.providerEgressBlocker() { return egress }
      return self.providerBudgetBlocker(estimatedTokens: estimatedTokens)
    }
    agent.loop.onProviderUsage = { [weak self] usage in
      guard let self else { return }
      guard let selection = self.agent.activeSelection ?? self.providers.activeSelection else {
        return
      }
      self.providers.recordUsage(
        usage, model: selection.model, taskID: self.agent.loop.activeTaskID)
    }

    privacy.apply(to: capture)
    workspace.handlePrivateModeChanged(privacy.isPrivateMode)
    if !privacy.isPrivateMode { memory.refresh() }
    refreshWorkspaceState()
    systemBridges.activate { [weak self] in self?.automationStorage }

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
    bar.stopAgent = { [agent] in agent.loop.stop("Stopped by voice.") }
    let agentController = agent
    bar.isAgentPaused = { agentController.loop.isPaused || agentController.pointerTakenOver }
    bar.handleVoiceControl = { [weak self] raw in
      guard let self else { return }
      Task { @MainActor in
        let outcome = await self.agent.handleVoiceControl(raw)
        self.bar.showMessage(outcome.message)
      }
    }
    agent.onControlStatusChange = { [weak self] in
      guard let self else { return }
      self.bar.agentChanged(self.agent.loop.state)
    }
    agent.confirmPointerAction = { reason in
      await NextIntegration.confirmPointerAction(reason)
    }
    agent.confirmFileDrop = { [weak self] prompt in
      guard let self, !self.privacy.isReadOnly else { return false }
      return await NextIntegration.confirmFileDrop(prompt)
    }
    bar.onInstant = { [weak self] in self?.record($0, .done, $1) }
    bar.aiSummary = { [weak self] in
      guard let self else { return "AI · Remote text" }
      return self.providers.hasActiveCredential
        ? self.providers.activeSourceLabel
        : "Local only · No AI provider"
    }
    bar.speechSummary = { [weak self] in
      guard let speech = self?.speech else { return "Speech · Not set up" }
      if let selected = speech.selectedModel {
        return "Speech · \(selected.displayName)"
      }
      return speech.isReady ? "Speech · On-device" : "Speech · Not set up"
    }
    bar.openAISettings = { [weak self] in
      self?.openSettings(page: .ai)
    }
    bar.openSpeechSettings = { [weak self] in
      self?.openSettings(page: .voice)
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
      guard let selection = providers.selectionSnapshot(for: .reasoning) else {
        return providers.startBlockerMessage() ?? "Configure an AI provider and model in Settings → AI."
      }
      let problem = agent.start(
        goal: request, target: front ?? "Finder", selection: selection,
        credentialProvider: providers.credentialProvider(for: selection), fromBar: true,
        usesTarget: front != nil && BarRoute.meansFrontApp(request), sites: visited.book)
      if problem == nil { record(request, .running, "") }
      return problem
    }
    let existingStartAgent = bar.startAgent
    bar.startAgent = { [weak self] request, front in
      guard let self else { return "Windwake is closing." }
      if self.automation.resolveAlias(request) != nil {
        self.bar.showMessage("Running “\(request)”…")
        Task { @MainActor [weak self] in
          guard let self else { return }
          _ = self.bar.takeSpokenRequestFlag()
          if let result = await self.automation.runPhrase(request) {
            self.record(request, result.succeeded ? .done : .stopped, result.summaryText)
            self.bar.showMessage(result.summaryText)
          } else {
            let status = self.automation.status
            self.record(request, .stopped, status)
            self.bar.showMessage(status)
          }
        }
        return nil
      }
      return existingStartAgent?(request, front)
    }
    terminationObserver = NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.shutdown() }
    }
    bar.activate()
  }

  func record(_ request: String, _ outcome: Activity.Outcome, _ result: String) {
    activity.insert(Activity(request: request, outcome: outcome, result: result), at: 0)
    if activity.count > 50 { activity.removeLast() }
  }
  func runAgain(_ request: String) {
    if !bar.isOpen { bar.open(docked: true, listens: false) }
    bar.typed(request)
    bar.submit()
  }
  func clearActivity() { activity.removeAll { $0.outcome != .running } }

  /// Applies privacy policy, read-only mode, profiles, and private browsing to an agent step.
  private func evaluatePrivacy(
    _ step: AgentStep, on screen: ScreenState, granted: Set<String>,
    treatScrollAsMutation: Bool = false
  ) -> PrivacyStepVerdict {
    let policy = privacy.policy
    let verdict = PrivacyPolicyEngine.evaluate(
      step: step, on: screen, policy: policy, granted: granted,
      resolveBundleID: { Desktop.apps[$0] },
      treatScrollAsMutation: treatScrollAsMutation)
    if case .allow = verdict, case .open(let app) = step,
      let profile = policy.activeProfile,
      PrivacyPolicyEngine.permission(
        forApp: app, bundleID: Desktop.apps[app], in: profile) == .readOnly
    {
      return .refuse("\(ScreenState.clean(app, 60)) is read-only in the active permission profile.")
    }
    return verdict
  }

  /// Launches a workspace request (retry, resume, queued task, or direct run) in the agent loop.
  private func launchWorkspaceTask(_ request: TaskLaunchRequest) -> String? {
    guard let selection = providers.selectionSnapshot(for: .reasoning) else {
      return providers.startBlockerMessage()
        ?? "Configure an AI provider and model in Settings → AI."
    }
    let problem = agent.start(
      goal: request.goal, target: "Finder", selection: selection,
      credentialProvider: providers.credentialProvider(for: selection),
      fromBar: false, usesTarget: false, sites: visited.book)
    if problem == nil { record(request.goal, .running, "") }
    return problem
  }

  /// Blocks model egress when the current task selection is disallowed by the live egress mode.
  private func providerEgressBlocker() -> String? {
    guard let selection = agent.activeSelection else { return nil }
    switch providers.egressMode {
    case .localOnly:
      guard ProviderEndpointResolver.isLocalSelection(selection) else {
        return "Local-only mode is on; \(selection.provider.shortName) model requests are blocked."
      }
    case .hybrid:
      if !ProviderEndpointResolver.isLocalSelection(selection),
        !providers.cloudPermission.allows(taskID: agent.loop.activeTaskID)
      {
        return "Hybrid mode requires explicit cloud permission before sending this task to \(selection.provider.shortName)."
      }
    case .cloud:
      break
    }
    return nil
  }

  /// Preflight budget check matching ProviderBudgetLedger rules for the active immutable model.
  private func providerBudgetBlocker(estimatedTokens: Int) -> String? {
    guard let selection = agent.activeSelection ?? providers.activeSelection else { return nil }
    let snapshot = providers.budgetSnapshot(taskID: agent.loop.activeTaskID)
    let policy = snapshot.policy
    guard policy.hasAnyLimit else { return nil }
    let plannedTokens = max(0, estimatedTokens)
    if let limit = policy.maxTokensPerTask, snapshot.taskTokens + plannedTokens > limit {
      return "Token budget exceeded for this task (\(snapshot.taskTokens + plannedTokens) of \(limit))."
    }
    if let limit = policy.maxTokensPerDay, snapshot.dayTokens + plannedTokens > limit {
      return "Daily token budget exceeded (\(snapshot.dayTokens + plannedTokens) of \(limit))."
    }
    if let limit = policy.maxTokensPerMonth, snapshot.monthTokens + plannedTokens > limit {
      return "Monthly token budget exceeded (\(snapshot.monthTokens + plannedTokens) of \(limit))."
    }
    if policy.hasCostLimits {
      let pricing = selection.model.pricing
      if pricing == nil, !policy.allowUnknownCost {
        return "Cost budget requires known pricing for this model. Choose a priced model or allow unknown cost."
      }
      let plannedCost: Double?
      if let pricing {
        plannedCost = pricing.conservativeCostUSD(forTokens: plannedTokens)
      } else {
        plannedCost = policy.allowUnknownCost ? 0 : nil
      }
      guard let plannedCost else {
        return "Cost budget requires known pricing for this model. Choose a priced model or allow unknown cost."
      }
      if snapshot.hasUnknownCostUsage, !policy.allowUnknownCost {
        return "Cost budget cannot be verified because earlier usage on this period has unknown cost."
      }
      if let limit = policy.maxCostUSDPerTask,
        snapshot.taskCostUSD + plannedCost > limit + 0.000_000_1
      {
        return "Task cost budget exceeded ($\(Self.formatUSD(snapshot.taskCostUSD + plannedCost)) of $\(Self.formatUSD(limit)))."
      }
      if let limit = policy.maxCostUSDPerDay,
        snapshot.dayCostUSD + plannedCost > limit + 0.000_000_1
      {
        return "Daily cost budget exceeded ($\(Self.formatUSD(snapshot.dayCostUSD + plannedCost)) of $\(Self.formatUSD(limit)))."
      }
      if let limit = policy.maxCostUSDPerMonth,
        snapshot.monthCostUSD + plannedCost > limit + 0.000_000_1
      {
        return "Monthly cost budget exceeded ($\(Self.formatUSD(snapshot.monthCostUSD + plannedCost)) of $\(Self.formatUSD(limit)))."
      }
    }
    return nil
  }

  private static func formatUSD(_ value: Double) -> String {
    String(format: "%.4f", value)
  }

  private func changed(_ state: AgentLoop.State) {
    workspace.observeLoop(
      loop: agent.loop, state: state, selection: providers.activeSelection)
    workspace.updatePricing(from: providers.catalog?.models ?? [])
    privacy.refreshIndicator(
      captureStatus: capture.status, isListening: bar.isAnswering,
      hasPendingApproval: state != .idle && !workspace.pendingApprovals.isEmpty,
      hasPendingVisualConsent: agent.loop.pendingVisualConsentID != nil)
    bar.agentChanged(state)
    if !state.isActive {
      tokens += agent.loop.tokens - countedTokens
      countedTokens = agent.loop.tokens
    }
    if let index = activity.firstIndex(where: { $0.outcome == .running }) {
      switch state {
      case .finished(let text):
        activity[index].outcome = .done
        activity[index].result = text
        if bar.takeSpokenRequestFlag() { speakResponse(text) }
      case .stopped(let reason):
        activity[index].outcome = .stopped
        activity[index].result = reason
        _ = bar.takeSpokenRequestFlag()
      default: break
      }
    } else if case .finished(let text) = state, bar.takeSpokenRequestFlag() {
      speakResponse(text)
    } else if case .stopped = state {
      _ = bar.takeSpokenRequestFlag()
    }
    if !state.isActive, !workspace.queuedTasks.isEmpty, !privacy.isPrivateMode {
      _ = workspace.startNextQueued()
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
    if status != microphone { microphone = status }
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
