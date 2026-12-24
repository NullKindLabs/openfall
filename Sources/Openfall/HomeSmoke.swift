#if DEBUG
  import AppKit
  import OpenfallCore
  import SwiftUI

  /// `--home-pictures FOLDER`: draws every page of the home window to PNG files, then quits.
  @MainActor enum HomeSmoke {
    static func runIfAsked(_ model: AppModel) async {
      if let flag = CommandLine.arguments.firstIndex(of: "--home-task"),
        CommandLine.arguments.indices.contains(flag + 1)
      {
        setvbuf(stdout, nil, _IOLBF, 0)
        // One value: macOS takes a second loose one for a file to open, and then shows no window.
        let parts = CommandLine.arguments[flag + 1].split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { print("FAIL give SITE|TASK"); exit(1) }
        await run(model, parts[0], parts[1])
      }
      guard let flag = CommandLine.arguments.firstIndex(of: "--home-pictures"),
        CommandLine.arguments.indices.contains(flag + 1)
      else { return }
      let folder = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
      for page in Page.allCases {
        for size in [CGSize(width: 940, height: 660), CGSize(width: 820, height: 580)] {
          let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .fullSizeContentView],
            backing: .buffered, defer: false)
          window.isReleasedWhenClosed = false
          let view = NSHostingView(rootView: HomeWindow(model: model, page: page))
          view.sizingOptions = []
          window.contentView = view
          window.setContentSize(size)
          window.orderFrontRegardless()
          try? await Task.sleep(for: .milliseconds(page == .home ? 2200 : 300))
          guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(1) }
          view.cacheDisplay(in: view.bounds, to: bitmap)
          try? bitmap.representation(using: .png, properties: [:])?
            .write(to: folder.appendingPathComponent("\(page.rawValue)-\(Int(size.width)).png"))
          window.close()
        }
      }
      print("PASS pages drawn")
      exit(0)
    }

    /// `--home-task "SITE|TASK" --key-stdin`: the real window, screen and model. SITE opens from the
    /// history; TASK runs with popups as they are set by default, and any popup is a failure.
    private static func run(_ model: AppModel, _ site: String, _ task: String) async {
      let bar = model.bar
      func check(_ ok: Bool, _ text: String) {
        print(ok ? "PASS" : "FAIL", text)
        if !ok { exit(1) }
      }
      func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
      }
      let kept = model.approvals
      model.approvals = Approvals()
      defer { model.approvals = kept }
      check(await wait(8) { model.visited.book.count > 0 }, "history read: \(model.visited.book.count)")
      AppDelegate.show()
      check(await wait(4) { AppDelegate.window?.isKeyWindow == true }, "window in front")
      bar.open(docked: true, listens: false)
      check(bar.isOpen && bar.isDocked && bar.panel == nil, "request inside the window")
      bar.typed(site)
      bar.submit()
      check(await wait(6) { model.activity.first?.request == site }, "site: \(model.activity.first?.result ?? "-")")
      check(!bar.isDocked && bar.panel?.isVisible == true, "bar floats over the browser")
      bar.close()
      AppDelegate.hide()
      try? await Task.sleep(for: .milliseconds(400))
      AppDelegate.show()
      check(await wait(4) { AppDelegate.window?.isVisible == true }, "window hides and comes back")
      AppDelegate.window?.miniaturize(nil)
      try? await Task.sleep(for: .milliseconds(900))
      AppDelegate.show()
      check(await wait(4) { AppDelegate.window?.isMiniaturized == false }, "window comes back from the Dock")
      check(await wait(4) { AppDelegate.window?.isKeyWindow == true }, "window in front again")

      // Leaving the page: a begun request floats on, an empty one ends, and ⌘W really closes.
      check(bar.isHomeShown, "home is shown")
      bar.open(docked: true, listens: false)
      check(await wait(2) { AppDelegate.window?.firstResponder is NSText }, "field has the keyboard")
      bar.leaveWindow()
      check(!bar.isOpen, "empty request ends")
      bar.open(docked: true, listens: false)
      bar.typed("open N")
      bar.leaveWindow()
      check(bar.isOpen && bar.text == "open N" && bar.panel?.isVisible == true, "begun request floats on")
      (bar.panel as? KeyPanel)?.onClose?()
      check(!bar.isOpen && bar.panel == nil && !bar.mic.isOn, "⌘W closes the bar and the microphone")

      bar.open(docked: true, listens: false)
      bar.typed(task)
      let start = Date()
      bar.submit()
      check(model.agent.loop.state.isActive, "task started: \(bar.message)")
      var popups: [String] = []
      while model.agent.loop.state.isActive, Date().timeIntervalSince(start) < 60 {
        if case .confirming(let step, let reason) = model.agent.loop.state {
          popups.append("\(step): \(reason)")
          model.agent.loop.respond(false)
        }
        try? await Task.sleep(for: .milliseconds(30))
      }
      for entry in model.agent.loop.log { print(" ·", entry.text, entry.outcome) }
      print(String(format: "%.1f s", Date().timeIntervalSince(start)), "result:", model.activity.first?.result.prefix(300) ?? "-")
      if let view = AppDelegate.window?.contentView,
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
      {
        AppDelegate.show()
        try? await Task.sleep(for: .milliseconds(1500))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?
          .write(to: FileManager.default.temporaryDirectory.appendingPathComponent("openfall-home.png"))
        print(FileManager.default.temporaryDirectory.path)
      }
      check(popups.isEmpty, "no popups \(popups)")
      check(model.activity.first?.outcome == .done && bar.isOpen, "done, in Activity, bar still open")
      exit(0)
    }
  }
#endif
