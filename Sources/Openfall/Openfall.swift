import OpenfallCore
import SwiftUI

@main struct Openfall: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  @State private var model: AppModel
  @State private var appearance = AppearanceStore.shared

  /// Self-tests drive the step by step view in the main window.
  private static let isCheck = CommandLine.arguments.dropFirst().contains {
    $0.hasPrefix("--check") || $0.hasPrefix("--sample") || $0 == "--read-app" || $0 == "--find-sites"
  }

  init() {
    let model = AppModel()
    _model = State(wrappedValue: model)
    if !Self.isCheck {
      AppDelegate.onDidFinishLaunching = { model.start() }
    }
  }

  var body: some Scene {
    Window("Windwake", id: "main") {
      if Self.isCheck { Panel().onAppear { NSApp.activate() } } else {
        HomeWindow(model: model)
          .task {
            model.start()
            guard !AppDelegate.didRunHomeTask else { return }
            AppDelegate.didRunHomeTask = true
            NSApp.activate()
            #if DEBUG
              await HomeSmoke.runIfAsked(model)
            #endif
          }
      }
    }
    .windowResizability(Self.isCheck ? .contentSize : .contentMinSize)
    .defaultSize(width: 660, height: 640)
    .windowStyle(.hiddenTitleBar)
    .windowBackgroundDragBehavior(.enabled)
    .commands {
      // The window only hides, so that the bar goes on working.
      CommandGroup(replacing: .saveItem) {
        Button("Close") {
          if let panel = NSApp.keyWindow as? KeyPanel {
            panel.onClose?()
          } else {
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

    MenuBarExtra {
      MenuBarContents(model: model, appearance: appearance)
    } label: {
      MenuBarMark(phase: model.bar.phase)
    }
  }
}

private struct MenuBarMark: View {
  let phase: TaskPhase

  var body: some View {
    let indicator = MenuBarTemplateIcon.indicator(for: phase)
    Image(nsImage: MenuBarTemplateIcon.image(for: indicator))
      .accessibilityLabel("Windwake, \(phase.badgeText)")
      .accessibilityValue(phase.source.shortLabel)
  }
}

private struct MenuBarContents: View {
  @Bindable var model: AppModel
  @Bindable var appearance: AppearanceStore

  var body: some View {
    let phase = model.bar.phase
    Text("Windwake · \(phase.badgeText)")
    Divider()
    Button("Request bar  ⌥Space") { AppDelegate.toggleBar?() }
    Button("Show Windwake") { AppDelegate.show() }
    if model.agent.loop.isPaused {
      Button("Resume Windwake") { _ = model.agent.resume() }
    } else if model.agent.loop.canPause {
      Button("Pause Windwake") { _ = model.agent.pause() }
    }
    if model.agent.loop.canUndo {
      Button("Undo last step") {
        Task { _ = await model.agent.undoLast() }
      }
    }
    if model.agent.pointerTakenOver {
      Button("Hand back mouse") { _ = model.agent.returnControl() }
    }
    if model.agent.loop.state.isActive {
      Button("Stop task") { model.agent.loop.stop("Stopped from menu bar.") }
    }
    Menu("Appearance") {
      ForEach(AppearancePreference.allCases) { option in
        Button {
          appearance.current = option
        } label: {
          if appearance.current == option {
            Label(option.title, systemImage: "checkmark")
          } else {
            Text(option.title)
          }
        }
      }
    }
    SettingsLink { Text("Settings…") }
    Divider()
    Button("Quit Windwake") { NSApp.terminate(nil) }
  }
}

/// Keeps Windwake running for its bar and wake phrase while the window is hidden.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  static var toggleBar: (() -> Void)?
  static var onDidFinishLaunching: (@MainActor () -> Void)?
  static var didRunHomeTask = false
  static var window: NSWindow? {
    NSApp.windows.first { $0.title.hasPrefix("Windwake") }
  }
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

  func applicationWillFinishLaunching(_ notification: Notification) {
    AppearancePreference.applyStored(to: NSApp)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    let start = Self.onDidFinishLaunching
    Self.onDidFinishLaunching = nil
    start?()
  }

  @objc func hideWindow() { Self.hide() }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    Self.show()
    return false
  }
}
