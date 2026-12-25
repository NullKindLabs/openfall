import AppKit
import Carbon.HIToolbox
import OpenfallCore
import SwiftUI

/// The bar that ⌥Space opens over any app, and the ear for "Hey Openfall". Once open it stays, and
/// keeps listening from one request to the next, until it is told to close or closed by hand. A task
/// shows in the same place: how it goes, what it asks and what it found.
@MainActor @Observable final class QuickBar {
  private(set) var text = ""
  private(set) var message = ""
  private(set) var isListening = false
  /// Off after the user silenced the microphone; on again for each opening.
  @ObservationIgnored private var wantsVoice = true
  /// A spoken request is shown for a moment before it starts, so that a mishearing can be stopped.
  private(set) var isStarting = false
  /// How long that moment is.
  private(set) var startDelay = Duration.zero
  private(set) var hotKeyWorks = false
  let mic = MicListener()

  /// Hex's Parakeet model hears English only, but best; Whisper knows more languages.
  var usesParakeet: Bool { didSet { save("usesParakeet", usesParakeet); mic.useParakeet = usesParakeet } }
  var usesHotKey: Bool { didSet { save("quickBarHotKey", usesHotKey); updateHotKey() } }
  var listensForName: Bool { didSet { save("listenForName", listensForName); updateMic() } }
  /// Waits longer before a spoken request starts, for people who like to think while they talk.
  var isPatient: Bool { didSet { save("waitsLonger", isPatient); updateMic() } }

  /// The task on show, if any.
  @ObservationIgnored var task: AgentLoop?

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
  var isAnswering: Bool { hasQuestion && (isOpen ? isListening : wasSpoken && listensForName) }
  private var hasQuestion = false
  @ObservationIgnored var answerAgent: ((String) -> Void)?
  @ObservationIgnored private var wasSpoken = false
  /// Opened by "Hey Openfall, …": that phrase is the start of the request and must be kept.
  @ObservationIgnored private var wasSummoned = false

  init(isCheck: Bool = false) {
    self.isCheck = isCheck
    let defaults = UserDefaults.standard
    usesHotKey = isCheck ? false : defaults.object(forKey: "quickBarHotKey") as? Bool ?? true
    listensForName = isCheck ? false : defaults.bool(forKey: "listenForName")
    isPatient = isCheck ? false : defaults.bool(forKey: "waitsLonger")
    usesParakeet = isCheck ? true : defaults.object(forKey: "usesParakeet") as? Bool ?? true
    mic.useParakeet = usesParakeet
    mic.onText = { [weak self] in self?.heard($0) }
    mic.onNothing = { [weak self] in self?.heardNothing() }
    mic.onProblem = { [weak self] in
      guard let self else { return }
      self.message = $0
      // One failed phrase is no reason to stop; a missing microphone is.
      if !self.mic.isOn, !self.isCheck {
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
    wasSpoken = false
    wantsVoice = listens
    onOpen?()
    if !docked { show() }
    if isAgentActive?() == true { message = Self.working }
    if listens { listen() }
  }

  /// Ends listening too. A running task goes on, and stays in sight with its Stop and its questions.
  func close() {
    pauseStart()
    isListening = false
    isOpen = false
    isDocked = false
    message = ""
    text = ""
    opened = nil
    mic.forget()
    updateMic()
    if isAgentActive?() == true, task != nil { return show(takesKeyboard: false) }
    task?.clear()
    hidePanel()
  }

  private func hidePanel() {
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
    isListening || !text.isEmpty || isAgentActive?() == true ? undock() : close()
  }

  func undock() {
    guard isDocked else { return }
    isDocked = false
    show(takesKeyboard: false)
  }

  private static let working = "Working… Say “stop” to stop it"

  // MARK: Place on screen

  /// The middle of the bar's lower edge. It grows upward from there, and is dragged by it.
  @ObservationIgnored private var anchor = NSPoint.zero
  @ObservationIgnored private var placing = 0
  @ObservationIgnored private var moves: (any NSObjectProtocol)?

  /// Something runs or was found, so the bar shows that.
  var showsTask: Bool { task.map { $0.state != .idle } ?? false }
  /// There is a line to type or speak into. While a task runs, there is nothing to add to it.
  var takesRequest: Bool { isOpen && !(showsTask && task?.state.isActive == true) }
  var width: CGFloat { takesRequest ? 560 : task?.state.isAtWork == true ? 420 : 480 }

  private func show(takesKeyboard: Bool = true) {
    if let panel {
      if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
      return
    }
    guard let area = NSScreen.main?.visibleFrame else { return }
    // Low on the screen, where it covers little of the page; it stays where it is dragged to.
    anchor = NSPoint(x: area.midX, y: area.minY + 28)
    if !isCheck, let saved = UserDefaults.standard.string(forKey: "barPlace").map(NSPointFromString),
      NSScreen.screens.contains(where: { $0.visibleFrame.insetBy(dx: 60, dy: 0).contains(saved) })
    {
      anchor = saved
    }
    let panel = KeyPanel(
      contentRect: NSRect(x: anchor.x - width / 2, y: anchor.y, width: width, height: 88),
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
    self.panel = panel
    if takesKeyboard { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
  }

  /// Dragged by hand, not moved by `fit`.
  private func moved() {
    guard placing == 0, let frame = panel?.frame else { return }
    anchor = NSPoint(x: frame.midX, y: frame.minY)
    if !isCheck { UserDefaults.standard.set(NSStringFromPoint(anchor), forKey: "barPlace") }
  }

  /// Fits the panel to what it shows. It is never larger than that: an app is not clicked through
  /// a window that lies over it, not even through a clear part. When a task begins, the bar falls
  /// a little and settles into its small size.
  func fit(_ size: CGSize) {
    guard let panel, size.height > 1, size.width > 1 else { return }
    var frame = NSRect(x: anchor.x - size.width / 2, y: anchor.y, width: size.width, height: size.height)
    if let area = (panel.screen ?? .main)?.visibleFrame {
      if task?.state.isAtWork == true { frame.origin.y = max(min(anchor.y, area.minY + 10), anchor.y - 18) }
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
      context.duration = 0.26
      context.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.1, 0.4, 1)
      panel.animator().setFrame(frame, display: true)
    } completionHandler: { [weak self] in
      MainActor.assumeIsolated { self?.placing -= 1 }
    }
  }

  // MARK: Voice

  private func updateMic() {
    let needed = listensForName || isListening
    // During a task every phrase stands alone, so that "stop" is heard after other talk.
    let isBusy = isAgentActive?() == true
    mic.joinsPhrases = isAnswering || (isListening && !isBusy)
    // Words said after a short pause join the request, so there is no need to wait for them. An
    // answer or the name is taken as it is and must be whole.
    mic.pause = isPatient || isAnswering ? 0.8 : isBusy ? 0.5 : isListening ? 0.35 : 0.8
    if needed, !mic.isOn, !isCheck { mic.start() }
    if !needed, mic.isOn { mic.stop() }
  }

  /// Listens until the bar closes, the microphone is switched off, or the user types.
  func listen() {
    isListening = true
    wantsVoice = true
    if !wasSummoned { mic.forget() }
    updateMic()
  }

  /// The microphone button.
  func silence() {
    wantsVoice = false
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
    if isOpen, wantsVoice { isListening = true }
    updateMic()
  }

  /// Shows how the task goes. Its question may be answered by voice.
  func agentChanged(_ state: AgentLoop.State) {
    let hadQuestion = hasQuestion
    hasQuestion = false
    switch state {
    case .idle: break
    case .thinking, .acting: message = Self.working
    case .confirming: message = "Needs your OK"
    case .asking(let question):
      hasQuestion = true
      message = question
    case .finished: message = "Done. What next?"
    case .stopped(let reason): message = reason
    }
    // Words said for one thing never count for the next.
    if hasQuestion != hadQuestion || !state.isActive { mic.forget() }
    updateMic()
    if state == .idle, !isOpen { hidePanel() }
  }

  private func heardNothing() {
    if isListening, !isStarting { message = "Didn’t catch that. Still listening, say it again" }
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
      // Speaking on holds the start; the words that follow replace this countdown.
      while let self, !Task.isCancelled, self.mic.isSpeaking || self.mic.isTranscribing {
        try? await Task.sleep(for: .milliseconds(20))
      }
      guard !Task.isCancelled else { return }
      self?.wasSpoken = true
      self?.submit()
    }
  }

  /// The line under the request.
  var hint: String {
    if !message.isEmpty, !mic.isSpeaking { return message }
    if isStarting, !mic.isSpeaking { return "Starting. Keep talking to add more, or press Esc" }
    if mic.isTranscribing, !mic.isSpeaking { return "One moment…" }
    if isListening { return "Listening. Speak or type, and say “close” when you are done" }
    return text.isEmpty ? "Type what you want done, or click the microphone" : "Press Return to run it"
  }

  // MARK: Typing and starting

  /// Typing takes over from the microphone and from a request about to start.
  func typed(_ value: String) {
    guard value != text else { return }
    text = value
    message = ""
    wasSpoken = false
    opened = nil
    pauseStart()
    // An emptied field gives the microphone its turn again.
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
    let app = NSWorkspace.shared.frontmostApplication
    let front = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : app
    let route = route(request)
    opened = nil
    switch route {
    case .result(let answer):
      onInstant?(request, answer)
      message = answer
      text = ""
      listenAgain()
    case .open, .search, .site:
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
          onInstant?(request, error.localizedDescription)
          message = error.localizedDescription
        }
      }
    case .agent:
      let name = front.flatMap { app in
        Desktop.apps.first { $0.value.caseInsensitiveCompare(app.bundleIdentifier ?? "") == .orderedSame }?
          .key
      }
      if let problem = startAgent?(request, name) {
        message = problem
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

private struct QuickBarView: View {
  let bar: QuickBar

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if bar.showsTask, let task = bar.task {
        AgentCard(loop: task, isCard: false, isListening: { bar.isAnswering })
        if bar.takesRequest { Rectangle().fill(Look.line).frame(height: 1) }
      }
      if bar.takesRequest || !bar.showsTask { RequestLine(bar: bar) }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 16)
    .frame(width: bar.width)
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGSize.self) { $0.size } action: { bar.fit($0) }
    // The panel grows and shrinks around what it shows, held at the lower edge.
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    .background(Look.ground.opacity(0.82), in: shape)
    .glassEffect(.regular, in: shape)
    .clipShape(shape)
    .tint(Look.falls)
  }

  private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 26, style: .continuous) }
}

/// Where a request is spoken or typed, in your own type.
private struct RequestLine: View {
  let bar: QuickBar
  @FocusState private var isFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 10) {
        TextField(
          "", text: Binding(get: { bar.text }, set: { bar.typed($0) }),
          prompt: Text("What should I do?").foregroundStyle(Look.quiet)
        )
        .textFieldStyle(.plain)
        .font(Look.yours(22))
        .foregroundStyle(Look.ink)
        .focused($isFocused)
        .onSubmit { bar.submit() }
        .onExitCommand { bar.escape() }
        .accessibilityLabel("Request")
        MicButton(bar: bar) { bar.isListening ? bar.silence() : bar.listen() }
        Button { bar.close() } label: { Image(systemName: "xmark") }
          .buttonStyle(SymbolButton())
          .accessibilityLabel("Close")
          .help("Close (⌥Space)")
      }
      Text(bar.hint)
        .font(Look.ours(12))
        .foregroundStyle(Look.quiet)
        .lineLimit(1)
        .help(bar.hint)
        .overlay(alignment: .bottomLeading) {
          if bar.isStarting, bar.startDelay > .zero { Countdown(time: bar.startDelay).offset(y: 6) }
        }
    }
    .task {
      // Focus asked for before the panel has the keyboard is lost.
      for _ in 0..<20 where !(bar.panel?.firstResponder is NSText) {
        isFocused = false
        await Task.yield()
        isFocused = true
        try? await Task.sleep(for: .milliseconds(25))
      }
    }
  }
}

/// A line that fills while a request can still be called off.
private struct Countdown: View {
  let time: Duration
  @State private var isFull = false
  var body: some View {
    Capsule().fill(Look.falls)
      .frame(width: 120, height: 2)
      .scaleEffect(x: isFull ? 1 : 0, anchor: .leading)
      .onAppear { withAnimation(.linear(duration: time / .seconds(1))) { isFull = true } }
      .accessibilityHidden(true)
  }
}
