import AppKit
import OpenfallCore
import SwiftUI

/// Owns the agent for the window: permission, the floating card while it works, and Esc to stop.
@MainActor @Observable final class AgentController {
  @ObservationIgnored let world = DesktopWorld()
  @ObservationIgnored let capture = ScreenCaptureController()
  @ObservationIgnored let loop: AgentLoop
  @ObservationIgnored private var monitor: Any?
  @ObservationIgnored private var fromBar = false
  /// Where the task was started, to come back to.
  @ObservationIgnored private weak var origin: NSWindow?
  /// Told about every change, after this controller.
  @ObservationIgnored var onChange: ((AgentLoop.State) -> Void)?
  /// Told about truthful observation status updates from `DesktopWorld.onStatus`.
  @ObservationIgnored var onObservationStatus: ((String) -> Void)?
  /// Live observation status emitted by `DesktopWorld.onStatus` (empty when idle).
  private(set) var observationStatus = ""
  /// True while a spoken answer is awaited.
  @ObservationIgnored var isListening: () -> Bool = { false }
  /// Currently active run's immutable model selection and account, for disconnect cancellation.
  @ObservationIgnored private(set) var activeSelection: ModelSelection?
  var activeAccount: ProviderAccountRef? { activeSelection?.account }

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
    ) { [world, capture] _ in
      MainActor.assumeIsolated {
        capture.emergencyStop(reason: "Windwake is quitting.")
        world.restore()
      }
    }
  }
  #if DEBUG
    init(loop: AgentLoop) { self.loop = loop }
  #endif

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
    origin = NSApp.keyWindow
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

  private func changed(_ state: AgentLoop.State) {
    if state == .idle {
      clearObservationStatus()
      closePanel()
    } else if !state.isActive {
      clearObservationStatus()
      finish()
    }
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
