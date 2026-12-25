import AppKit
import Observation
import OpenfallCore
import SwiftUI

/// Owns the agent for the window: permission, the floating card while it works, and Esc to stop.
/// Also owns desktop control state: pause/resume, live steering, intentional mouse takeover,
/// guarded pointer actions, numbered elements and the pointer grid.
@MainActor @Observable final class AgentController {
  @ObservationIgnored let world = DesktopWorld()
  @ObservationIgnored let capture = ScreenCaptureController()
  @ObservationIgnored let loop: AgentLoop
  @ObservationIgnored let overlay = ControlOverlayController()
  /// Live privacy policy consulted at every user-triggered control, voice, dwell and file boundary.
  /// Wired by `AppModel`; the default policy keeps standalone self-checks working.
  @ObservationIgnored var privacyPolicyProvider: () -> PrivacyPolicy = { .default }
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var fromBar = false
  /// Where the task was started, to come back to.
  @ObservationIgnored private weak var origin: NSWindow?
  /// Told about every change, after this controller.
  @ObservationIgnored var onChange: ((AgentLoop.State) -> Void)?
  /// Told about truthful observation status updates from `DesktopWorld.onStatus`.
  @ObservationIgnored var onObservationStatus: ((String) -> Void)?
  /// Told after pause, steering, takeover, numbers, grid or control settings change.
  @ObservationIgnored var onControlStatusChange: (() -> Void)?
  /// Ask the person to confirm a guarded pointer action (drag or unnamed spot). Defaults to
  /// declining, so nothing asks and nothing proceeds until a UI wires this up.
  @ObservationIgnored var confirmPointerAction: ((String) async -> Bool)?
  /// Ask the person to confirm an explicit file drop after showing exact paths, windows and
  /// operation. Defaults to declining; file drops never proceed without this returning true.
  @ObservationIgnored var confirmFileDrop: ((String) async -> Bool)?
  /// Live observation status emitted by `DesktopWorld.onStatus` (empty when idle).
  private(set) var observationStatus = ""
  /// True while a spoken answer is awaited.
  @ObservationIgnored var isListening: () -> Bool = { false }
  /// Currently active run's immutable model selection and account, for disconnect cancellation.
  @ObservationIgnored private(set) var activeSelection: ModelSelection?
  var activeAccount: ProviderAccountRef? { activeSelection?.account }

  // MARK: Control state (read by ControlCenterView and other workers)

  private(set) var pace: ControlPace = .balanced
  private(set) var backgroundPreferred = false
  private(set) var pointerControlEnabled = false
  private(set) var dwellEnabled = false
  private(set) var highContrastOverlay = false
  private(set) var numbersVisible = false
  private(set) var gridVisible = false
  private(set) var pointerTakenOver = false
  private(set) var numberedTargets: [NumberedTarget] = []
  private(set) var lastControlMessage = ""
  private(set) var lastExplanation = ""

  static let paceKey = "windwake.control.pace"
  static let backgroundKey = "windwake.control.background"
  static let pointerKey = "windwake.control.pointer"
  static let dwellKey = "windwake.control.dwell"
  static let highContrastKey = "windwake.control.highContrast"

  @ObservationIgnored private var survey: ControlSurvey?
  @ObservationIgnored private var gridRect: ControlRect?
  @ObservationIgnored private var dwellEngine = DwellClickEngine()
  @ObservationIgnored private var dwellTask: Task<Void, Never>?
  @ObservationIgnored private var dwellTarget: PointerTarget?
  @ObservationIgnored private var dwellTargetID: String?
  @ObservationIgnored private var dwellSamplePoint: ControlPoint?
  @ObservationIgnored private var dwellTargetCheckedAt: TimeInterval = 0
  @ObservationIgnored private var dwellTargetBlocked = false

  private struct LastRun {
    let goal: String
    let target: String
    let selection: ModelSelection
    let credentialProvider: @Sendable () async throws -> ProviderCredential
    let fromBar: Bool
    let usesTarget: Bool
    let sites: SiteBook
  }
  @ObservationIgnored private var lastRun: LastRun?

  init() {
    loop = AgentLoop(world: world)
    loop.captureHook = capture
    loop.onChange = { [weak self] in self?.changed($0) }
    capture.onConsentDismissed = { [weak self] requestID in
      _ = self?.loop.resolveVisualConsent(id: requestID, approved: false)
    }
    capture.onConsentResolved = { [weak self] requestID, approved in
      _ = self?.loop.resolveVisualConsent(id: requestID, approved: approved)
    }
    world.onStatus = { [weak self] status in
      guard let self, self.observationStatus != status else { return }
      self.observationStatus = status
      self.onObservationStatus?(status)
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [world, capture, overlay] _ in
      MainActor.assumeIsolated {
        capture.emergencyStop(reason: "Windwake is quitting.")
        world.restore()
        overlay.dismiss()
      }
    }
    installControlHooks()
    installMutationPrivacyGate()
    restoreControlSettings()
  }
  #if DEBUG
    init(loop: AgentLoop) {
      self.loop = loop
      installMutationPrivacyGate()
    }
  #endif

  private func installMutationPrivacyGate() {
    loop.mutationEvaluator = { [weak self] context, action in
      guard let self else { return .refuse("Windwake is closing.") }
      return self.privacyVerdict(for: context, observationOnly: false, action: action)
    }
  }

  func privacyVerdict(
    for context: PrivacyActionContext,
    observationOnly: Bool = false,
    action: String = "action"
  ) -> PrivacyStepVerdict {
    PrivacyPolicyEngine.evaluateDirectAction(
      action, context: context, policy: privacyPolicyProvider(), observationOnly: observationOnly)
  }

  private func privacyRefusal(
    for context: PrivacyActionContext,
    observationOnly: Bool = false,
    action: String = "action"
  ) -> String? {
    if case .refuse(let reason) = privacyVerdict(
      for: context, observationOnly: observationOnly, action: action)
    {
      return reason
    }
    return nil
  }

  private func actionContext(app: String, bundleID: String?) -> PrivacyActionContext {
    let matched = survey?.app == app ? survey : nil
    let live = world.currentActionContext(preferTaskApp: loop.state.isActive)
    let same = live?.app == app ? live : nil
    let resolvedBundle = bundleID ?? matched?.screen.bundleID ?? same?.bundleID
    return PrivacyActionContext(
      app: app,
      bundleID: resolvedBundle,
      windowTitle: same?.windowTitle ?? matched?.window,
      url: same?.url ?? matched?.screen.url,
      isBrowser: same?.isBrowser
        ?? matched?.screen.isBrowser
        ?? PrivateBrowsingDetector.isBrowser(appName: app, bundleID: resolvedBundle))
  }

  private func fileDropContext(_ window: ControlWindowIdentity) -> PrivacyActionContext {
    PrivacyActionContext(
      app: window.app,
      bundleID: window.bundleID,
      windowTitle: window.title,
      url: nil,
      isBrowser: PrivateBrowsingDetector.isBrowser(
        appName: window.app, bundleID: window.bundleID))
  }

  private func privacyRefusalForFileDrop(_ drop: ControlFileDrop) -> String? {
    if let reason = privacyRefusal(
      for: fileDropContext(drop.source.window), action: "file drop")
    {
      return reason
    }
    return privacyRefusal(
      for: fileDropContext(drop.destination.window), action: "file drop")
  }

  private func currentObservationRefusal(action: String) -> String? {
    guard let context = world.currentActionContext(preferTaskApp: loop.state.isActive) else {
      return nil
    }
    return privacyRefusal(for: context, observationOnly: true, action: action)
  }

  private func installControlHooks() {
    world.pace = pace
    world.backgroundPreferred = backgroundPreferred
    world.onHighlight = { [weak self] highlight in self?.overlay.setTarget(highlight) }
    world.onCursor = { [weak self] point in self?.overlay.setCursor(point) }
    loop.onControlChange = { [weak self] in
      guard let self else { return }
      self.onControlStatusChange?()
    }
  }

  private func restoreControlSettings() {
    let defaults = UserDefaults.standard
    pace = ControlPace.from(raw: defaults.string(forKey: Self.paceKey))
    backgroundPreferred = defaults.bool(forKey: Self.backgroundKey)
    pointerControlEnabled = defaults.bool(forKey: Self.pointerKey)
    dwellEnabled = defaults.bool(forKey: Self.dwellKey)
    highContrastOverlay = defaults.bool(forKey: Self.highContrastKey)
    if dwellEnabled { pointerControlEnabled = true }
    world.pace = pace
    world.backgroundPreferred = backgroundPreferred
    overlay.setHighContrast(highContrastActive)
    if dwellEnabled { startDwellSampling() }
  }

  private var highContrastActive: Bool {
    highContrastOverlay || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
  }

  @ObservationIgnored private(set) var panel: NSPanel?

  /// Starts the agent with an immutable `ModelSelection` and lazy credential provider.
  /// `fromBar` leaves the front app in front when the task ends; `usesTarget` lets the task read the
  /// target although the request does not name it.
  func start(
    goal: String, target: String, selection: ModelSelection,
    credentialProvider: @escaping @Sendable () async throws -> ProviderCredential,
    fromBar: Bool = false, usesTarget: Bool = false, sites: SiteBook = SiteBook()
  ) -> String? {
    guard AXIsProcessTrusted() else {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
      return
        "Turn on Windwake in System Settings → Privacy & Security → Accessibility, then press Run again."
    }
    guard !loop.state.isActive else { return "A task is running. Stop it first." }
    var named = AgentPolicy.appsNamed(in: goal, installed: Array(Desktop.apps.keys))
    if usesTarget, !AgentPolicy.isBlocked(app: target) { named.append(target) }
    self.fromBar = fromBar
    self.activeSelection = selection
    lastRun = LastRun(
      goal: goal, target: target, selection: selection, credentialProvider: credentialProvider,
      fromBar: fromBar, usesTarget: usesTarget, sites: sites)
    origin = NSApp.keyWindow
    resetControlForNewTask()
    let match = sites.match(goal)
    let namedBrowser = named.lazy.compactMap { Desktop.apps[$0] }.first(where: ScreenReader.isBrowser)
    let browser = namedBrowser ?? match.best?.browser
    world.begin(
      with: target, allowed: named.contains(target),
      tabs: goal.lowercased().contains(/\b(tabs?|bookmarks?)\b/),
      browser: browser.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) })
    loop.start(
      goal: goal, granted: named,
      brain: ProviderBrain(selection: selection, credentialProvider: credentialProvider),
      // Other sites only distract once the right one is open.
      sites: match.best.map { [$0] } ?? match.close, opening: match.best)
    capture.beginTask(
      taskID: loop.activeTaskID,
      targetAppName: usesTarget || named.contains(target) ? target : named.first,
      allowedApps: Set(named)
    )
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let isOwn = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == DesktopWorld.eventTag
      guard event.keyCode == 53, !isOwn else { return }
      Task { @MainActor in
        self?.capture.emergencyStop(reason: "Stopped with Esc.")
        self?.loop.stop("Stopped with Esc.")
      }
    }
    // A request from the bar is followed in the bar.
    if !fromBar { float() }
    return nil
  }

  /// Stops the active task and revokes visual consent for the disconnected account.
  func stopIfUsing(account: ProviderAccountRef, reason: String) {
    capture.revokeConsent(for: account)
    guard loop.state.isActive, activeAccount == account else { return }
    capture.emergencyStop(reason: reason)
    loop.stop(reason)
  }

  // MARK: Pause, live steering, mouse takeover and undo

  /// Pauses between steps. A provider request already in flight is allowed to return, then held.
  /// Returns false while waiting for the user or when nothing is working.
  @discardableResult func pause() -> Bool {
    guard !pointerTakenOver else {
      lastControlMessage = "You have the mouse. Hand it back or press Stop."
      notifyControlChange()
      return false
    }
    let didPause = loop.pause("Paused by the user.")
    if didPause {
      lastControlMessage = "Paused. Nothing new runs until you resume."
      announce("Windwake paused.")
    } else if loop.isPaused {
      lastControlMessage = "Already paused."
    } else {
      lastControlMessage = "Nothing is working right now. Pause applies between steps."
    }
    notifyControlChange()
    return didPause
  }

  @discardableResult func resume() -> Bool {
    guard !pointerTakenOver else {
      lastControlMessage = "Hand the mouse back to Windwake before resuming."
      notifyControlChange()
      return false
    }
    let didResume = loop.resume()
    if didResume {
      lastControlMessage = "Resumed."
      announce("Windwake resumed.")
    } else {
      lastControlMessage = "Windwake is not paused."
    }
    notifyControlChange()
    return didResume
  }

  /// Queues a live user instruction for the next safe decision point. Never approves anything.
  @discardableResult func steer(_ instruction: String) -> Bool {
    guard loop.steer(instruction) else {
      lastControlMessage = "Start a task before steering it."
      notifyControlChange()
      return false
    }
    let count = loop.pendingSteering.count
    lastControlMessage = count == 1
      ? "Instruction queued for the next step. It never approves a pending question."
      : "\(count) instructions queued for the next step."
    notifyControlChange()
    return true
  }

  /// Lets the person use the pointer themselves. Windwake pauses and hides its own cursor.
  @discardableResult func takeOverPointer() -> Bool {
    guard !pointerTakenOver else {
      lastControlMessage = "You already have the mouse."
      notifyControlChange()
      return false
    }
    guard loop.canPause else {
      if loop.state.isActive {
        lastControlMessage = "Windwake is waiting for your answer. Use Stop or answer first."
      } else {
        lastControlMessage = "Start a task before taking over the mouse."
      }
      notifyControlChange()
      return false
    }
    let paused = loop.pause("You have the mouse. Hand it back to continue.")
    guard paused else {
      lastControlMessage = "Windwake could not pause just now."
      notifyControlChange()
      return false
    }
    pointerTakenOver = true
    overlay.setCursor(nil)
    world.takeOverPointer()
    overlay.setPointerTakenOver(true)
    lastControlMessage = "You have the mouse. Windwake is paused."
    announce("You have the mouse. Windwake is paused.")
    notifyControlChange()
    return true
  }

  /// Hands the mouse back and resumes the paused task.
  @discardableResult func returnControl() -> Bool {
    guard pointerTakenOver else { return false }
    pointerTakenOver = false
    world.returnPointer()
    overlay.setPointerTakenOver(false)
    _ = loop.resume()
    lastControlMessage = "Mouse handed back. Windwake continues."
    announce("Mouse handed back. Windwake continues.")
    notifyControlChange()
    return true
  }

  /// Reverts the newest reversible step (typed text or scrolling) after checking the screen.
  @discardableResult func undoLast() async -> AgentLoop.UndoResult {
    let result = await loop.undoLast()
    switch result {
    case .undone(let message):
      lastControlMessage = message
      announce(message)
    case .nothingToUndo:
      lastControlMessage = "Nothing to undo."
    case .busy(let message), .refused(let message):
      lastControlMessage = message
      announce(message)
    }
    notifyControlChange()
    return result
  }

  /// Retries the most recent request after an error or stop, with fresh permissions checks.
  @discardableResult func retryLastTask() -> String? {
    guard let last = lastRun else { return "There is no task to retry." }
    guard !loop.state.isActive else { return "A task is running. Stop it first." }
    return start(
      goal: last.goal, target: last.target, selection: last.selection,
      credentialProvider: last.credentialProvider, fromBar: last.fromBar,
      usesTarget: last.usesTarget, sites: last.sites)
  }

  // MARK: Control settings

  func setPace(_ value: ControlPace) {
    pace = value
    world.pace = value
    UserDefaults.standard.set(value.rawValue, forKey: Self.paceKey)
    notifyControlChange()
  }

  func setBackgroundPreferred(_ on: Bool) {
    backgroundPreferred = on
    world.backgroundPreferred = on
    UserDefaults.standard.set(on, forKey: Self.backgroundKey)
    notifyControlChange()
  }

  func setPointerControlEnabled(_ on: Bool) {
    if !on, dwellEnabled { setDwellEnabled(false) }
    pointerControlEnabled = on
    UserDefaults.standard.set(on, forKey: Self.pointerKey)
    if !on {
      lastControlMessage = "Guarded pointer control is off. Numbered clicks still work."
    }
    notifyControlChange()
  }

  func setDwellEnabled(_ on: Bool) {
    if on, !pointerControlEnabled {
      pointerControlEnabled = true
      UserDefaults.standard.set(true, forKey: Self.pointerKey)
    }
    if !on {
      dwellEngine.reset()
      dwellTarget = nil
      dwellTargetID = nil
      dwellSamplePoint = nil
      dwellTargetBlocked = false
      overlay.setDwell(nil, progress: 0)
    }
    dwellEnabled = on
    UserDefaults.standard.set(on, forKey: Self.dwellKey)
    syncDwellSampling()
    lastControlMessage = on
      ? "Dwell clicking is on. Rest the pointer on a control; pause Windwake before using it."
      : "Dwell clicking is off."
    notifyControlChange()
  }

  func setHighContrastOverlay(_ on: Bool) {
    highContrastOverlay = on
    UserDefaults.standard.set(on, forKey: Self.highContrastKey)
    overlay.setHighContrast(on || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
    notifyControlChange()
  }

  var controlStatus: ControlStatus {
    let activity: ControlStatus.Activity
    if pointerTakenOver {
      activity = .mouseTakenOver
    } else if loop.isPaused {
      activity = .paused
    } else {
      switch loop.state {
      case .idle: activity = .idle
      case .thinking, .acting: activity = .working
      case .confirming, .asking: activity = .awaitingUser
      case .finished: activity = .finished
      case .stopped: activity = .stopped
      }
    }
    return ControlStatus(
      activity: activity, pauseReason: loop.pauseReason, pendingSteering: loop.pendingSteering.count,
      canUndo: loop.canUndo, pace: pace, backgroundPreferred: backgroundPreferred,
      pointerControlEnabled: pointerControlEnabled, dwellEnabled: dwellEnabled,
      numbersVisible: numbersVisible, gridVisible: gridVisible, pointerTakenOver: pointerTakenOver,
      message: lastControlMessage)
  }

  // MARK: Numbered elements, grid, explanations and Voice Control commands

  @discardableResult func showNumbers() async -> ControlOutcome {
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    if let reason = currentObservationRefusal(action: "numbers") {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    let result = await world.controlSurvey(preferTaskApp: loop.state.isActive)
    guard case .ready(let fresh) = result else {
      let outcome = surveyFailure(result)
      apply(outcome)
      return outcome
    }
    if let reason = privacyRefusal(
      for: PrivacyActionContext(screen: fresh.screen), observationOnly: true, action: "numbers")
    {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    survey = fresh
    numbersVisible = true
    gridVisible = false
    gridRect = nil
    numberedTargets = ControlNumbering.numbered(fresh.targets)
    overlay.setGrid([])
    overlay.setNumbered(numberedTargets)
    let outcome: ControlOutcome = numberedTargets.isEmpty
      ? .refused("No numbered controls were exposed in \(fresh.app).")
      : .done(
        "Showing \(numberedTargets.count) numbered controls in \(fresh.app). Choose a number to click it.")
    apply(outcome)
    return outcome
  }

  @discardableResult func hideNumbers() -> ControlOutcome {
    numbersVisible = false
    numberedTargets = []
    overlay.setNumbered([])
    let outcome = ControlOutcome.done("Numbers hidden.")
    apply(outcome)
    return outcome
  }

  @discardableResult func showGrid() async -> ControlOutcome {
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    if let reason = currentObservationRefusal(action: "grid") {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    let result = await world.controlSurvey(preferTaskApp: loop.state.isActive)
    guard case .ready(let fresh) = result else {
      let outcome = surveyFailure(result)
      apply(outcome)
      return outcome
    }
    if let reason = privacyRefusal(
      for: PrivacyActionContext(screen: fresh.screen), observationOnly: true, action: "grid")
    {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    survey = fresh
    let cells = ControlGrid.cells(in: fresh.windowFrame)
    gridRect = fresh.windowFrame
    gridVisible = true
    numbersVisible = false
    numberedTargets = []
    overlay.setNumbered([])
    overlay.setGrid(cells)
    let outcome = ControlOutcome.done(
      "Showing a \(ControlGrid.defaultColumns) by \(ControlGrid.defaultRows) grid in \(fresh.app). Choose a cell, like B3.")
    apply(outcome)
    return outcome
  }

  @discardableResult func hideGrid() -> ControlOutcome {
    gridVisible = false
    gridRect = nil
    overlay.setGrid([])
    let outcome = ControlOutcome.done("Grid hidden.")
    apply(outcome)
    return outcome
  }

  /// Clicks a numbered element through Accessibility after re-reading and re-verifying it.
  @discardableResult func clickNumber(_ number: Int) async -> ControlOutcome {
    guard (1...ControlNumbering.maxNumbers).contains(number) else {
      let outcome = ControlOutcome.refused("Numbers run from 1 to \(ControlNumbering.maxNumbers).")
      apply(outcome)
      return outcome
    }
    let result = await world.controlSurvey(preferTaskApp: loop.state.isActive)
    guard case .ready(let fresh) = result else {
      let outcome = surveyFailure(result)
      apply(outcome)
      return outcome
    }
    survey = fresh
    numberedTargets = ControlNumbering.numbered(fresh.targets)
    if numbersVisible { overlay.setNumbered(numberedTargets) }
    guard let item = numberedTargets.first(where: { $0.number == number }) else {
      let outcome = ControlOutcome.refused("Number \(number) is not shown on screen.")
      apply(outcome)
      return outcome
    }
    let context = PrivacyActionContext(screen: fresh.screen)
    if let reason = privacyRefusal(for: context, action: "numbered click") {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    let verdict = AgentPolicy.decide(
      .click(item.target.id), on: fresh.screen, goal: loop.goal, granted: [fresh.app],
      approvals: loop.approvals())
    switch verdict {
    case .refuse(let reason):
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    case .confirm(let reason):
      guard let confirm = confirmPointerAction, await confirm(reason) else {
        let outcome = ControlOutcome.refused(reason + " Not confirmed.")
        apply(outcome)
        return outcome
      }
      // Policy may have changed while the confirmation was open; use live window/site context too.
      let refreshed = actionContext(app: fresh.app, bundleID: fresh.screen.bundleID)
      if let refusal = privacyRefusal(for: refreshed, action: "numbered click") {
        let outcome = ControlOutcome.refused(refusal)
        apply(outcome)
        return outcome
      }
    case .allow:
      break
    }
    do {
      let message = try await world.performSurveyClick(fresh, target: item.target)
      let outcome = ControlOutcome.done(message)
      apply(outcome)
      return outcome
    } catch {
      let outcome = ControlOutcome.refused(error.localizedDescription)
      apply(outcome)
      return outcome
    }
  }

  /// Guarded coordinate click at a pointer location, for a person-started action (for example a
  /// click-through control surface). Requires guarded pointer control and a readable control.
  @discardableResult func clickPoint(_ point: ControlPoint) async -> ControlOutcome {
    guard pointerControlEnabled else {
      let outcome = ControlOutcome.refused(
        "Guarded pointer control is off. Turn it on before clicking a spot.")
      apply(outcome)
      return outcome
    }
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    guard let target = world.pointerTarget(at: point) else {
      let outcome = ControlOutcome.refused("Nothing readable is under that point.")
      apply(outcome)
      return outcome
    }
    let outcome = await performGesture(ControlGesture.click(at: point, target: target))
    apply(outcome)
    return outcome
  }

  /// Guarded in-app drag between two pointer locations. Both ends must be readable controls in
  /// the same app's front window; policy confirms unless pointer questions are off, and the world
  /// re-verifies everything before posting. Cross-app drags and blocked apps are always refused.
  @discardableResult func drag(from: ControlPoint, to: ControlPoint) async -> ControlOutcome {
    guard pointerControlEnabled else {
      let outcome = ControlOutcome.refused(
        "Guarded pointer control is off. Turn it on before dragging.")
      apply(outcome)
      return outcome
    }
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    guard let source = world.pointerTarget(at: from),
      let destination = world.pointerTarget(at: to)
    else {
      let outcome = ControlOutcome.refused("Both ends of a drag must be over readable controls.")
      apply(outcome)
      return outcome
    }
    let outcome = await performGesture(
      ControlGesture.drag(from: from, to: to, source: source, destination: destination))
    apply(outcome)
    return outcome
  }

  /// Explicit user-confirmed copy or move of one local file to a local folder. Both points must
  /// resolve to unique accessible controls in allowed Finder windows (the same or different
  /// windows); blocked/excluded/sensitive targets, untrusted paths, collisions and ambiguous
  /// windows are refused. Always asks via `confirmFileDrop`; stop or takeover cancels cleanly.
  @discardableResult
  func dropFile(
    _ sourceFile: URL, from sourcePoint: ControlPoint,
    to destinationFolder: URL, at destinationPoint: ControlPoint,
    operation: ControlFileDropOperation = .copy
  ) async -> ControlOutcome {
    guard pointerControlEnabled else {
      let outcome = ControlOutcome.refused(
        "Guarded pointer control is off. Turn it on before dropping files.")
      apply(outcome)
      return outcome
    }
    guard !pointerTakenOver else {
      let outcome = ControlOutcome.refused(
        "You have the mouse. Hand control back to Windwake first.")
      apply(outcome)
      return outcome
    }
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    guard !world.isSecureInputActive else {
      let outcome = ControlOutcome.refused(
        "Secure keyboard entry is on. File drops are unavailable.")
      apply(outcome)
      return outcome
    }
    let sourceReference = ControlFileReference(url: sourceFile)
    let destinationReference = ControlFileReference(url: destinationFolder)
    if let issue = ControlFilePolicy.pathIssue(
      source: sourceReference, destinationFolder: destinationReference)
    {
      let outcome = ControlOutcome.refused(issue)
      apply(outcome)
      return outcome
    }
    let active = loop.state.isActive
    let allowed: Set<String>? = active ? loop.grantedApps : nil
    let source: ControlFileDropTarget
    let destination: ControlFileDropTarget
    do {
      source = try world.fileDropTarget(at: sourcePoint, allowedApps: allowed)
      destination = try world.fileDropTarget(at: destinationPoint, allowedApps: allowed)
    } catch {
      let outcome = ControlOutcome.refused(error.localizedDescription)
      apply(outcome)
      return outcome
    }
    let drop = ControlFileDrop(
      sourceFile: sourceReference,
      destinationFolder: destinationReference,
      source: source, destination: destination, operation: operation)
    if let reason = privacyRefusalForFileDrop(drop) {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    let granted: Set<String>
    if active {
      granted = loop.grantedApps
    } else {
      granted = Set([source.window.app, destination.window.app])
    }
    switch AgentPolicy.judgeFileDrop(
      drop, granted: granted, pointerArmed: pointerControlEnabled)
    {
    case .refuse(let reason):
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    case .confirm(let prompt):
      guard let confirm = confirmFileDrop else {
        let outcome = ControlOutcome.refused(
          "File drops need explicit confirmation, and no confirmation prompt is wired. Nothing changed on disk.")
        apply(outcome)
        return outcome
      }
      let ticket = world.beginFileDrop()
      let approved = await confirm(prompt)
      guard approved else {
        world.cancelPendingFileDrop()
        let outcome = ControlOutcome.refused(
          "\(operation.label) file was not confirmed. Nothing changed on disk.")
        apply(outcome)
        return outcome
      }
      guard !pointerTakenOver, world.fileDropIsCurrent(ticket), !Task.isCancelled else {
        world.cancelPendingFileDrop()
        let outcome = ControlOutcome.refused(
          "File drop cancelled because the task stopped or you took over the mouse. Nothing changed on disk.")
        apply(outcome)
        return outcome
      }
      if let refusal = privacyRefusalForFileDrop(drop) {
        world.cancelPendingFileDrop()
        let outcome = ControlOutcome.refused(refusal)
        apply(outcome)
        return outcome
      }
      do {
        let message = try await world.performFileDrop(drop, ticket: ticket)
        world.cancelPendingFileDrop()
        let outcome = ControlOutcome.done(message)
        apply(outcome)
        return outcome
      } catch {
        world.cancelPendingFileDrop()
        let outcome = ControlOutcome.refused(error.localizedDescription)
        apply(outcome)
        return outcome
      }
    case .allow:
      // judgeFileDrop never allows without a confirmation step.
      let outcome = ControlOutcome.refused("File drops always need explicit confirmation.")
      apply(outcome)
      return outcome
    }
  }

  /// Clicks the center of a shown grid cell after verifying the control under it.
  @discardableResult func clickGrid(_ label: String) async -> ControlOutcome {
    guard gridVisible else {
      let outcome = ControlOutcome.refused("Show the grid first.")
      apply(outcome)
      return outcome
    }
    guard pointerControlEnabled else {
      let outcome = ControlOutcome.refused(
        "Guarded pointer control is off. Turn it on before clicking the grid.")
      apply(outcome)
      return outcome
    }
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    if case .ready(let fresh) = await world.controlSurvey(preferTaskApp: loop.state.isActive) {
      survey = fresh
      let cells = ControlGrid.cells(in: fresh.windowFrame)
      gridRect = fresh.windowFrame
      overlay.setGrid(cells)
    }
    guard let rect = gridRect, let cell = ControlGrid.cell(named: label, in: rect) else {
      let outcome = ControlOutcome.refused("That grid cell is not on screen.")
      apply(outcome)
      return outcome
    }
    let point = cell.center
    guard let target = world.pointerTarget(at: point) else {
      let outcome = ControlOutcome.refused("Nothing readable is under \(cell.label).")
      apply(outcome)
      return outcome
    }
    let outcome = await performGesture(ControlGesture.click(at: point, target: target))
    apply(outcome)
    return outcome
  }

  @discardableResult func explainNumber(_ number: Int) async -> ControlOutcome {
    if let reason = currentObservationRefusal(action: "explain") {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    let result = await world.controlSurvey(preferTaskApp: loop.state.isActive)
    guard case .ready(let fresh) = result else {
      let outcome = surveyFailure(result)
      apply(outcome)
      return outcome
    }
    if let reason = privacyRefusal(
      for: PrivacyActionContext(screen: fresh.screen), observationOnly: true, action: "explain")
    {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    survey = fresh
    numberedTargets = ControlNumbering.numbered(fresh.targets)
    if numbersVisible { overlay.setNumbered(numberedTargets) }
    guard let item = numberedTargets.first(where: { $0.number == number }) else {
      let outcome = ControlOutcome.refused("Number \(number) is not shown on screen.")
      apply(outcome)
      return outcome
    }
    let text = ElementExplainer.explain(
      item.target, number: item.number, secureInput: world.isSecureInputActive)
    lastExplanation = text
    if let frame = item.target.frame {
      overlay.annotate(
        ControlAnnotation(frame: frame, text: text, style: .action), duration: .seconds(4))
    }
    lastControlMessage = text
    announce(text)
    notifyControlChange()
    return .done(text)
  }

  /// Describes the element under the pointer in plain language, with one overlay callout.
  @discardableResult func explainPointer() -> ControlOutcome {
    guard AXIsProcessTrusted() else {
      let outcome = ControlOutcome.refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
      apply(outcome)
      return outcome
    }
    guard let point = Self.pointerLocation(), let target = world.pointerTarget(at: point) else {
      let outcome = ControlOutcome.refused("Point at a control or readable element and try again.")
      apply(outcome)
      return outcome
    }
    if let reason = privacyRefusal(
      for: actionContext(app: target.app, bundleID: target.bundleID), observationOnly: true,
      action: "explain")
    {
      let outcome = ControlOutcome.refused(reason)
      apply(outcome)
      return outcome
    }
    let text = ElementExplainer.explain(target, secureInput: world.isSecureInputActive)
    lastExplanation = text
    let frame =
      target.frame ?? ControlRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24)
    overlay.annotate(
      ControlAnnotation(frame: frame, text: text, style: .action), duration: .seconds(4))
    lastControlMessage = text
    announce(text)
    notifyControlChange()
    return .done(text)
  }

  /// Strict Voice Control style command dispatcher for the control layer.
  @discardableResult func handleVoiceControl(_ raw: String) async -> ControlOutcome {
    guard let command = VoiceControlCommand.parse(raw) else {
      let outcome = ControlOutcome.refused("That control command is not available.")
      apply(outcome)
      return outcome
    }
    let outcome: ControlOutcome
    switch command {
    case .showNumbers:
      return await showNumbers()
    case .hideNumbers:
      return hideNumbers()
    case .showGrid:
      return await showGrid()
    case .hideGrid:
      return hideGrid()
    case .clickNumber(let number):
      return await clickNumber(number)
    case .clickGrid(let label):
      return await clickGrid(label)
    case .pause:
      outcome = pause() ? .done("Paused.") : .refused(lastControlMessage)
    case .resume:
      outcome = resume() ? .done("Resumed.") : .refused(lastControlMessage)
    case .stop:
      if loop.state.isActive {
        loop.stop("Stopped by voice.")
        outcome = .done("Stopped.")
      } else {
        outcome = .refused("Nothing is running to stop.")
      }
    case .undo:
      let result = await undoLast()
      return controlOutcome(for: result)
    case .takeOverMouse:
      return takeOverPointer() ? .done("You have the mouse.") : .refused(lastControlMessage)
    case .handBackMouse:
      return returnControl() ? .done("Mouse handed back.") : .refused("Windwake already has the mouse.")
    case .scroll(let direction):
      guard let context = world.currentActionContext(preferTaskApp: loop.state.isActive) else {
        outcome = .refused("No app window is available for control.")
        break
      }
      if let reason = privacyRefusal(for: context, action: "scroll") {
        outcome = .refused(reason)
        break
      }
      do {
        outcome = .done(
          try await world.performScrollCommand(
            direction, preferTaskApp: loop.state.isActive))
      } catch {
        outcome = .refused(error.localizedDescription)
      }
    case .nextWindow:
      outcome = await windowCommand(.nextWindow)
    case .previousWindow:
      outcome = await windowCommand(.previousWindow)
    case .minimizeWindow:
      outcome = await windowCommand(.minimize)
    case .zoomWindow:
      outcome = await windowCommand(.zoom)
    case .explainNumber(let number):
      return await explainNumber(number)
    case .explainThis:
      return explainPointer()
    }
    apply(outcome)
    return outcome
  }

  // MARK: Control plumbing

  private func controlOutcome(for result: AgentLoop.UndoResult) -> ControlOutcome {
    switch result {
    case .undone(let message): return .done(message)
    case .nothingToUndo: return .refused("Nothing to undo.")
    case .busy(let message), .refused(let message): return .refused(message)
    }
  }

  private func surveyFailure(_ result: ControlSurveyResult) -> ControlOutcome {
    switch result {
    case .ready: .done("The app window is ready.")
    case .refused(let message), .unavailable(let message): .refused(message)
    }
  }

  private func performGesture(_ gesture: ControlGesture) async -> ControlOutcome {
    guard AXIsProcessTrusted() else {
      return .refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
    }
    let app: String
    let bundleID: String?
    switch gesture {
    case .click(_, let target):
      app = target?.app ?? ""
      bundleID = target?.bundleID
    case .dwell(_, let target):
      app = target.app
      bundleID = target.bundleID
    case .drag(_, _, let sourceTarget, _):
      app = sourceTarget.app
      bundleID = sourceTarget.bundleID
    }
    guard !app.isEmpty else { return .refused("Nothing readable is under that point.") }
    if loop.state.isActive, let taskApp = world.taskAppName, app != taskApp {
      return .refused("Finish or stop the task before controlling another app.")
    }
    guard !AgentPolicy.isBlocked(app: app) else {
      return .refused("\(app) is off limits to the agent.")
    }
    let context = actionContext(app: app, bundleID: bundleID)
    if let reason = privacyRefusal(for: context, action: "gesture") {
      return .refused(reason)
    }
    let window =
      survey?.app == app ? (survey?.window ?? "") : (context.windowTitle ?? "")
    let screen = ScreenState(
      app: app, window: window, isBrowser: context.isBrowser, lines: [],
      bundleID: context.bundleID, url: context.url)
    let verdict = AgentPolicy.judgeGesture(
      gesture, on: screen, goal: loop.goal, granted: [app], approvals: loop.approvals(),
      pointerArmed: pointerControlEnabled)
    switch verdict {
    case .refuse(let reason):
      return .refused(reason)
    case .confirm(let reason):
      guard let confirm = confirmPointerAction, await confirm(reason) else {
        return .refused(reason + " Not confirmed.")
      }
      // Live policy can change while the confirmation prompt is open.
      let refreshed = actionContext(app: app, bundleID: bundleID)
      if let refusal = privacyRefusal(for: refreshed, action: "gesture") {
        return .refused(refusal)
      }
    case .allow:
      break
    }
    do {
      return .done(try await world.performGuardedGesture(gesture))
    } catch {
      return .refused(error.localizedDescription)
    }
  }

  private func apply(_ outcome: ControlOutcome) {
    lastControlMessage = outcome.message
    switch outcome {
    case .done(let message): announce(message)
    case .refused(let message):
      if !message.isEmpty { announce(message) }
    }
    notifyControlChange()
  }

  private func windowCommand(_ command: ControlWindowCommand) async -> ControlOutcome {
    guard AXIsProcessTrusted() else {
      return .refused(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
    }
    guard let context = world.currentActionContext(preferTaskApp: loop.state.isActive) else {
      return .refused("No app window is available for control.")
    }
    if let reason = privacyRefusal(for: context, action: "window command") {
      return .refused(reason)
    }
    do {
      let message = try await world.performWindowCommand(
        command, preferTaskApp: loop.state.isActive)
      if let undo = world.consumeLastWindowUndo() {
        loop.recordWindowUndo(undo)
      }
      return .done(message)
    } catch {
      return .refused(error.localizedDescription)
    }
  }

  private func notifyControlChange() {
    onControlStatusChange?()
  }

  private func announce(_ text: String) {
    ControlAccessibility.announce(text)
  }

  private func resetControlForNewTask() {
    world.cancelPendingFileDrop()
    if pointerTakenOver {
      pointerTakenOver = false
      world.returnPointer()
    }
    numbersVisible = false
    gridVisible = false
    gridRect = nil
    numberedTargets = []
    survey = nil
    dwellEngine.reset()
    dwellTarget = nil
    dwellTargetID = nil
    dwellSamplePoint = nil
    dwellTargetBlocked = false
    overlay.clearTask()
    overlay.setHighContrast(highContrastActive)
    lastControlMessage = ""
    lastExplanation = ""
  }

  private func cleanupTransientControl() {
    world.cancelPendingFileDrop()
    if pointerTakenOver {
      pointerTakenOver = false
      world.returnPointer()
    }
    numbersVisible = false
    gridVisible = false
    gridRect = nil
    numberedTargets = []
    survey = nil
    dwellEngine.reset()
    dwellTarget = nil
    dwellTargetID = nil
    dwellSamplePoint = nil
    dwellTargetBlocked = false
    overlay.clearTask()
  }

  // MARK: Dwell clicking

  private func syncDwellSampling() {
    if dwellEnabled {
      if dwellTask == nil { startDwellSampling() }
    } else {
      stopDwellSampling()
    }
  }

  private func startDwellSampling() {
    stopDwellSampling()
    dwellTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(33))
        guard let self, self.dwellEnabled else { break }
        self.sampleDwell()
      }
    }
  }

  private func stopDwellSampling() {
    dwellTask?.cancel()
    dwellTask = nil
  }

  private func sampleDwell() {
    guard dwellEnabled, pointerControlEnabled, !pointerTakenOver, AXIsProcessTrusted(),
      !world.isSecureInputActive
    else {
      dwellEngine.reset()
      overlay.setDwell(nil, progress: 0)
      return
    }
    // Dwell works while Windwake is idle, paused, or after a task. Never while it is acting.
    if loop.state.isActive, !loop.isPaused {
      dwellEngine.reset()
      overlay.setDwell(nil, progress: 0)
      return
    }
    if privacyPolicyProvider().isReadOnly {
      dwellEngine.reset()
      overlay.setDwell(nil, progress: 0)
      return
    }
    guard let point = Self.pointerLocation() else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let moved = dwellSamplePoint.map { hypot(point.x - $0.x, point.y - $0.y) > 2 } ?? true
    if moved || now - dwellTargetCheckedAt > 0.25 {
      dwellSamplePoint = point
      dwellTargetCheckedAt = now
      let target = world.pointerTarget(at: point)
      dwellTarget = target
      dwellTargetID = target.map { "\($0.pid)|\($0.identityKey)" }
      if let target {
        dwellTargetBlocked = privacyRefusal(
          for: actionContext(app: target.app, bundleID: target.bundleID), action: "dwell") != nil
      } else {
        dwellTargetBlocked = false
      }
    }
    if dwellTargetBlocked {
      dwellEngine.reset()
      overlay.setDwell(nil, progress: 0)
      return
    }
    let event = dwellEngine.update(
      point: point, targetID: dwellTargetID, now: now, enabled: true)
    if event?.kind == .fired, let target = dwellTarget, let firedPoint = event?.point {
      // The engine keeps didFire set until the pointer leaves the hover, so it fires once.
      overlay.setDwell(nil, progress: 0)
      Task { [weak self] in await self?.dwellClick(at: firedPoint, target: target) }
    } else if dwellEngine.isHovering, !dwellEngine.didFire {
      overlay.setDwell(point, progress: dwellEngine.progress)
    } else {
      overlay.setDwell(nil, progress: 0)
    }
  }

  private func dwellClick(at point: ControlPoint, target: PointerTarget) async {
    guard dwellEnabled, pointerControlEnabled, !pointerTakenOver else { return }
    guard !loop.state.isActive || loop.isPaused else {
      lastControlMessage = "Pause Windwake before dwell clicking."
      notifyControlChange()
      return
    }
    let outcome = await performGesture(ControlGesture.dwell(at: point, target: target))
    apply(outcome)
  }

  private static func pointerLocation() -> ControlPoint? {
    guard let event = CGEvent(source: nil) else { return nil }
    let location = event.location
    let point = ControlPoint(x: Double(location.x), y: Double(location.y))
    return point.isFinite ? point : nil
  }

  // MARK: Window

  private func changed(_ state: AgentLoop.State) {
    if state == .idle {
      clearObservationStatus()
      cleanupTransientControl()
      closePanel()
    } else if !state.isActive {
      clearObservationStatus()
      cleanupTransientControl()
      finish()
    }
    onControlStatusChange?()
    onChange?(state)
  }

  private func clearObservationStatus() {
    guard !observationStatus.isEmpty else { return }
    observationStatus = ""
    onObservationStatus?("")
  }

  private func closePanel() {
    panel?.close()
    panel = nil
  }

  private func finish() {
    capture.emergencyStop(reason: "Task ended.")
    world.end()
    activeSelection = nil
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    // The bar shows the result, over the app the user is in.
    guard !fromBar else { return }
    closePanel()
    NSApp.activate()
    (origin ?? window)?.makeKeyAndOrderFront(nil)
  }

  private var window: NSWindow? {
    NSApp.windows.first { $0.title.hasPrefix("Windwake") }
  }

  /// The card in the corner of the screen, over every Space and full-screen app, so that questions
  /// and Stop are always in reach. It never takes the front from the app being worked in.
  private func float() {
    guard panel == nil, let area = (window?.screen ?? .main)?.visibleFrame else { return }
    let size = NSSize(width: 400, height: 80)
    let panel = KeyPanel(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    panel.title = "Agent"
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.becomesKeyOnlyIfNeeded = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    let corner = NSPoint(x: area.maxX - size.width - 16, y: area.maxY - 16)
    let host = NSHostingView(
      rootView: AgentCard(
        loop: loop,
        isListening: isListening,
        observationStatus: { [weak self] in self?.observationStatus ?? "" }
      )
      .frame(width: size.width)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak panel] height in
          // Grows downward from the corner.
          panel?.setFrame(
            NSRect(x: corner.x, y: corner.y - height, width: size.width, height: height),
            display: true)
        })
    host.sizingOptions = []
    panel.contentView = host
    panel.setFrame(
      NSRect(x: corner.x, y: corner.y - size.height, width: size.width, height: size.height),
      display: true)
    panel.orderFrontRegardless()
    self.panel = panel
  }
}
