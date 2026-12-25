import AppKit
import ApplicationServices

/// Hears when an app says that something on its screen changed, so that nothing has to wait a fixed
/// time to find out. Observes Accessibility notification metadata only (no pixel capture and no
/// content logging); the callback discards the element and payload. Apps that say nothing are still
/// read on a timer; see `DesktopWorld.observe`.
@MainActor final class ScreenChanges {
  let pid: pid_t
  /// Changes heard so far.
  private(set) var count = 0
  private var last = ContinuousClock.now
  private var observer: AXObserver?

  private static let names = [
    kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
    kAXWindowCreatedNotification, kAXFocusedUIElementChangedNotification,
    kAXValueChangedNotification, kAXTitleChangedNotification, kAXCreatedNotification,
    kAXUIElementDestroyedNotification, kAXLayoutChangedNotification,
    kAXSelectedRowsChangedNotification, kAXSelectedChildrenChangedNotification,
    kAXRowCountChangedNotification, "AXLoadComplete", "AXLayoutComplete", "AXExpandedChanged",
  ]

  init(pid: pid_t) {
    self.pid = pid
    var made: AXObserver?
    let heard: AXObserverCallback = { _, _, _, context in
      guard let context else { return }
      let changes = Unmanaged<ScreenChanges>.fromOpaque(context).takeUnretainedValue()
      // The source is on the main run loop.
      MainActor.assumeIsolated { changes.heard() }
    }
    guard AXObserverCreate(pid, heard, &made) == .success, let made else { return }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.25)
    let context = Unmanaged.passUnretained(self).toOpaque()
    for name in Self.names { AXObserverAddNotification(made, app, name as CFString, context) }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .commonModes)
    observer = made
  }

  isolated deinit { stop() }

  /// The callback holds no reference, so nothing may be heard after this object is gone.
  func stop() {
    guard let observer else { return }
    CFRunLoopSourceInvalidate(AXObserverGetRunLoopSource(observer))
    self.observer = nil
  }

  private func heard() {
    count += 1
    last = .now
  }

  /// Returns once nothing has changed for `rest`, or at `end` for a screen that never rests.
  func settle(for rest: Duration, until end: ContinuousClock.Instant) async throws {
    while true {
      let now = ContinuousClock.now
      let ready = min(last + rest, end)
      if now >= ready { return }
      try await Task.sleep(until: ready, clock: .continuous)
    }
  }

  /// Returns at the next change after `mark`, or at `end` when there is none.
  func change(after mark: Int, until end: ContinuousClock.Instant) async throws {
    while count == mark, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
  }
}
