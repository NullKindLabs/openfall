import SwiftUI

#if DEBUG

  /// Dispatch only to the debug app's own window. No system-wide mouse events.
  @MainActor enum Smoke {
    static var frames: [String: CGRect] = [:]
    static func press(_ label: String) -> Bool {
      guard let window = NSApp.windows.first(where: { $0.title.hasPrefix("Windwake") }),
        let view = window.contentView, let rect = frames[label]
      else { return false }
      let point = NSPoint(x: rect.midX, y: view.bounds.height - rect.midY)
      print(label, point, view.bounds)
      guard view.bounds.contains(point) else { return false }
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        guard
          let event = NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        else { return false }
        window.sendEvent(event)
      }
      return true
    }
  }
#endif

extension View {
  @ViewBuilder func testButton(_ label: String) -> some View {
    #if DEBUG
      self.onGeometryChange(for: CGRect.self) {
        $0.frame(in: .global)
      } action: {
        Smoke.frames[label] = $0
      }
    #else
      self
    #endif
  }
}
