import AppKit
import OpenfallCore
import SwiftUI

/// Owns the agent for the window: permission, the floating card while it works, and Esc to stop.
@MainActor final class AgentController {
  let world = DesktopWorld()
  let loop: AgentLoop
  private var monitor: Any?
  private var fromBar = false
  /// Where the task was started, to come back to.
  private weak var origin: NSWindow?
  /// Told about every change, after this controller.
  var onChange: ((AgentLoop.State) -> Void)?
  /// True while a spoken answer is awaited.
  var isListening: () -> Bool = { false }
  private(set) var panel: NSPanel?

  init() {
    loop = AgentLoop(world: world)
    loop.onChange = { [weak self] in self?.changed($0) }
    NotificationCenter.default.addObserver(
      forName: NSApplication.willTerminateNotification, object: nil, queue: .main
    ) { [world] _ in MainActor.assumeIsolated { world.restore() } }
  }
  #if DEBUG
    init(loop: AgentLoop) { self.loop = loop }
  #endif

  /// Returns why the agent cannot start, or nil once it runs.
  /// `fromBar` leaves the front app in front when the task ends; `usesTarget` lets the task read the
  /// target although the request does not name it.
  func start(
    goal: String, target: String, key: String, provider: Provider, fromBar: Bool = false,
    usesTarget: Bool = false, sites: SiteBook = SiteBook()
  ) -> String? {
    guard !key.isEmpty else { return "Add your OpenCode key in Settings to run this request." }
    guard AXIsProcessTrusted() else {
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
      return
        "Turn on Openfall in System Settings → Privacy & Security → Accessibility, then press Run again."
    }
    guard !loop.state.isActive else { return "A task is running. Stop it first." }
    var named = AgentPolicy.appsNamed(in: goal, installed: Array(Desktop.apps.keys))
    if usesTarget, !AgentPolicy.isBlocked(app: target) { named.append(target) }
    self.fromBar = fromBar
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
      brain: OpenCodeBrain(key: key, provider: provider), 
      // Other sites only distract once the right one is open.
      sites: match.best.map { [$0] } ?? match.close, opening: match.best)
    monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
      let isOwn = event.cgEvent?.getIntegerValueField(.eventSourceUserData) == DesktopWorld.eventTag
      guard event.keyCode == 53, !isOwn else { return }
      Task { @MainActor in self?.loop.stop("Stopped with Esc.") }
    }
    // A request from the bar is followed in the bar.
    if !fromBar { float() }
    return nil
  }

  private func changed(_ state: AgentLoop.State) {
    if state == .idle { closePanel() } else if !state.isActive { finish() }
    onChange?(state)
  }

  private func closePanel() {
    panel?.close()
    panel = nil
  }

  private func finish() {
    world.end()
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
    // The bar shows the result, over the app the user is in.
    guard !fromBar else { return }
    closePanel()
    NSApp.activate()
    (origin ?? window)?.makeKeyAndOrderFront(nil)
  }

  private var window: NSWindow? {
    NSApp.windows.first { $0.title.hasPrefix("Openfall") }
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
      rootView: AgentCard(loop: loop, isListening: isListening).frame(width: size.width)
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
