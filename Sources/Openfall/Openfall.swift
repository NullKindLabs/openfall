import OpenfallCore
import SwiftUI

@main struct Openfall: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  @State private var model = AppModel()

  /// Self-tests drive the step by step view in the main window.
  private static let isCheck = CommandLine.arguments.dropFirst().contains {
    $0.hasPrefix("--check") || $0.hasPrefix("--sample") || $0 == "--read-app" || $0 == "--find-sites"
  }

  var body: some Scene {
    Window("Openfall", id: "main") {
      if Self.isCheck { Panel().onAppear { NSApp.activate() } } else {
        HomeWindow(model: model)
          .task {
            guard AppDelegate.toggleBar == nil else { return }
            model.start()
            NSApp.activate()
            #if DEBUG
              await HomeSmoke.runIfAsked(model)
            #endif
          }
      }
    }
      .windowResizability(Self.isCheck ? .contentSize : .contentMinSize)
      .defaultSize(width: 640, height: 600)
      .windowStyle(.hiddenTitleBar)
      .windowBackgroundDragBehavior(.enabled)
      .commands {
        // The window only hides, so that the bar goes on working.
        CommandGroup(replacing: .saveItem) {
          Button("Close") {
            if let panel = NSApp.keyWindow as? KeyPanel { panel.onClose?() } else {
              NSApp.keyWindow === AppDelegate.window ? AppDelegate.hide() : NSApp.keyWindow?.close()
            }
          }
            .keyboardShortcut("w")
        }
      }
    Window("Step by step", id: "steps") { Panel(model: model) }
      .windowResizability(.contentSize)
      .windowStyle(.hiddenTitleBar)
      .windowBackgroundDragBehavior(.enabled)
      .defaultLaunchBehavior(.suppressed)
      .restorationBehavior(.disabled)
    Settings { SettingsView(model: model) }
    MenuBarExtra("Openfall", systemImage: "waveform") {
      Button("Request bar  ⌥Space") { AppDelegate.toggleBar?() }
      Button("Show window") { AppDelegate.show() }
      SettingsLink { Text("Settings…") }
      Divider()
      Button("Quit Openfall") { NSApp.terminate(nil) }
    }
  }
}

/// Keeps Openfall running for its bar and its name while the window is out of sight.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  static var toggleBar: (() -> Void)?
  static var window: NSWindow? { NSApp.windows.first { $0.title.hasPrefix("Openfall") } }
  static func hide() { window?.orderOut(nil) }
  static func show() {
    NSApp.activate()
    if window?.isMiniaturized == true { window?.deminiaturize(nil) }
    window?.makeKeyAndOrderFront(nil)
  }
  /// The close button hides too: closing would end the session with its key and running task.
  static func keepWindow() {
    let button = window?.standardWindowButton(.closeButton)
    button?.target = NSApp.delegate
    button?.action = #selector(hideWindow)
  }
  @objc func hideWindow() { Self.hide() }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    Self.show()
    return false
  }
}
