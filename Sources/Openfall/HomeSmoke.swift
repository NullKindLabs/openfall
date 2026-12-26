#if DEBUG
  import AppKit
  import OpenfallCore
  @preconcurrency import ScreenCaptureKit
  import SwiftUI

  /// `--home-pictures FOLDER`: draws the window, the settings and the bar in every state to PNG
  /// files, light and dark, then quits. No microphone, apps or network.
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
      try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      AppDelegate.hide()
      for look in [NSAppearance.Name.darkAqua, .aqua] {
        NSApp.appearance = NSAppearance(named: look)
        let name = look == .aqua ? "light" : "dark"
        model.clearActivity()
        await draw(HomeWindow(model: model), CGSize(width: 660, height: 640), folder, "home-launch-\(name)")
        await draw(HomeWindow(model: model), CGSize(width: 660, height: 640), folder, "home-empty-\(name)")
        model.record("Open my CI dashboard", .done, "Opened")
        model.record("Find the opening hours of the city library", .stopped, "Stopped with Esc.")
        model.record("Open missing app", .stopped, "No installed app is called \"Ghost\".")
        model.record(
          "What is on this page about pricing?", .done,
          "Three plans are listed. The free plan has one project, Team costs 12 a month for each person, and prices for larger companies are on request.")
        model.record("Open Notes", .done, "Opened")
        await draw(HomeWindow(model: model), CGSize(width: 660, height: 640), folder, "home-\(name)")
        await draw(HomeWindow(model: model), CGSize(width: 480, height: 420), folder, "home-small-\(name)")
        for page in SettingsPage.allCases {
          await draw(
            SettingsForm(model: model, page: page).frame(width: 560), nil, folder,
            "settings-\(page.rawValue.lowercased())-\(name)")
        }
        await drawTask(folder, name)
      }
      // Assert icon template properties and semantic mappings.
      let templateIdle = MenuBarTemplateIcon.image(for: .none)
      let templateLive = MenuBarTemplateIcon.image(for: .micLive)
      guard templateIdle.isTemplate, templateLive.isTemplate,
        templateLive.size.width > templateIdle.size.width
      else { print("FAIL template icon metadata"); exit(1) }
      guard case .failed = TaskPhase.classifyStopped("The reply was not one valid JSON step."),
        case .cancelled = TaskPhase.classifyStopped("Stopped by user.")
      else { print("FAIL phase classification"); exit(1) }
      print("PASS pages drawn (dark + light) and icon/phase assertions passed")
      exit(0)
    }

    /// The real window server picture: glass and native controls do not draw themselves elsewhere.
    static func picture(_ window: NSWindow, _ folder: URL, _ name: String) async {
      guard let content = try? await SCShareableContent.currentProcess,
        let shared = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
      else { return print("no picture of", name) }
      let config = SCStreamConfiguration()
      config.width = Int(window.frame.width * 2)
      config.height = Int(window.frame.height * 2)
      config.showsCursor = false
      guard
        let image = try? await SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(desktopIndependentWindow: shared), configuration: config)
      else { return print("no picture of", name) }
      try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
        .write(to: folder.appendingPathComponent(name + ".png"))
    }

    private static func draw(_ page: some View, _ size: CGSize?, _ folder: URL, _ name: String) async {
      let view = NSHostingView(rootView: page)
      let size = size ?? view.fittingSize
      view.sizingOptions = []
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView],
        backing: .buffered, defer: false)
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.isReleasedWhenClosed = false
      window.contentView = view
      window.setContentSize(size)
      window.center()
      window.orderFrontRegardless()
      try? await Task.sleep(for: .milliseconds(500))
      await picture(window, folder, name)
      window.close()
    }

    /// A made-up Mac and model, to show a task in the bar in each of its states.
    @MainActor private final class DemoWorld: AgentWorld {
      var turn = 0
      func resolveApp(_ name: String) -> String? { name }
      func observe() async throws -> ScreenState {
        ScreenState(
          app: "Mail", window: "Inbox",
          lines: [
            .text("\(turn)"), .control(ScreenControl(id: 1, kind: .area, label: "Message")),
            .control(ScreenControl(id: 2, kind: .button, label: "Send")),
          ])
      }
      func perform(_ step: AgentStep, on screen: ScreenState) async throws {
        turn += 1
        try await Task.sleep(for: .milliseconds(1600))
      }
    }
    private final class DemoBrain: AgentBrain, @unchecked Sendable {
      var turn = -1
      let replies = [
        #"{"do":"type","id":1,"text":"Running ten minutes late"}"#, #"{"do":"click","id":2}"#,
        #"{"do":"ask","text":"Which Sam do you mean, Sam Lee or Sam Ortiz?"}"#,
        #"{"do":"answer","text":"The note to Sam Lee is written and waits in Drafts."}"#,
      ]
      func reply(system: String, user: String) async throws -> (String, tokens: Int) {
        turn += 1
        return (replies[min(turn, 3)], 1)
      }
    }
    private static func drawTask(_ folder: URL, _ name: String) async {
      let readySpeech = SpeechReadinessSnapshot.ready(
        installedCount: 1,
        activeModelID: "whisper-small-q5_1",
        modelDisplayName: "Whisper Small"
      )
      let loop = AgentLoop(world: DemoWorld())
      loop.approvals = { Approvals(everyday: true, serious: true) }
      let bar = QuickBar(isCheck: true)
      bar.setVoiceTestState(
        readiness: readySpeech,
        isRefreshing: false,
        micPermission: .authorized,
        isCapturing: true,
        isStarting: false
      )
      bar.openSpeechSettings = {}
      bar.openMicrophoneSettings = {}
      bar.task = loop
      bar.isAgentActive = { loop.state.isActive }
      loop.onChange = { bar.agentChanged($0) }
      func shot(_ what: String) async {
        try? await Task.sleep(for: .milliseconds(700))
        if let panel = bar.panel { await picture(panel, folder, "bar-\(what)-\(name)") }
      }
      func wait(_ isThere: (AgentLoop.State) -> Bool) async {
        for _ in 0..<200 where !isThere(loop.state) { try? await Task.sleep(for: .milliseconds(20)) }
      }
      func require(_ ok: Bool, _ detail: String) {
        if !ok {
          print("FAIL home smoke (\(name)): \(detail) [msg='\(bar.message)' hint='\(bar.hint)']")
          exit(1)
        }
      }
      func containsCI(_ haystack: String, _ needle: String) -> Bool {
        haystack.range(of: needle, options: .caseInsensitive) != nil
      }

      bar.open(listens: false)
      await shot("empty")
      bar.listen()
      require(
        bar.isListening && bar.isActivelyListening && bar.phase.isMicLive
          && bar.speechStatusSummary.footerLabel == "Speech · Whisper Small",
        "ready fixture should enter live listening"
      )
      await shot("listening")

      // Deterministic unavailable state (no model installed).
      bar.setVoiceTestState(
        readiness: .noModelInstalled,
        isRefreshing: false,
        micPermission: .authorized,
        isCapturing: false,
        isStarting: false
      )
      require(!bar.isListening && !bar.isActivelyListening && !bar.phase.isMicLive, "no model must stop listening")
      bar.listen()
      require(
        !bar.isListening && bar.voiceUnavailableNotice
          && bar.speechStatusSummary.footerLabel == "Speech · No model"
          && bar.hintResolution.suggestedAction == .openVoiceSettings
          && !containsCI(bar.hint, "listening")
          && containsCI(bar.hint, "typing"),
        "no model state must stay honest"
      )
      await shot("unavailable")

      // Deterministic mic-blocked state while speech IS ready.
      bar.setVoiceTestState(
        readiness: readySpeech,
        isRefreshing: false,
        micPermission: .denied,
        isCapturing: false,
        isStarting: false
      )
      bar.listen()
      require(
        !bar.isListening && bar.voiceUnavailableNotice
          && bar.speechStatusSummary.footerLabel == "Speech · Mic blocked"
          && bar.hintResolution.suggestedAction == .openMicrophoneSettings
          && !containsCI(bar.hint, "listening"),
        "blocked mic state must stay honest"
      )
      await shot("mic-blocked")

      // Starting microphone (permission prompt) must never claim live listening prematurely.
      bar.setVoiceTestState(
        readiness: readySpeech,
        isRefreshing: false,
        micPermission: .notDetermined,
        isCapturing: false,
        isStarting: true
      )
      bar.listen()
      require(
        bar.isStartingMicrophone && !bar.isActivelyListening && bar.phase == .startingMic
          && !containsCI(bar.hint, "listening on this mac"),
        "starting mic state must not claim live listening"
      )

      // Restore ready + capturing fixture for the rest of the task screenshots.
      bar.setVoiceTestState(
        readiness: readySpeech,
        isRefreshing: false,
        micPermission: .authorized,
        isCapturing: true,
        isStarting: false
      )
      bar.silence()
      bar.typed("Tell Sam I am running late")
      await shot("typed")
      loop.start(goal: "Tell Sam I am running late", granted: ["Mail"], brain: DemoBrain())
      bar.typed("")
      await wait { $0 == .acting }
      await shot("working")
      await wait { if case .confirming = $0 { true } else { false } }
      await shot("confirm")
      loop.respond(true)
      await wait { if case .asking = $0 { true } else { false } }
      await shot("question")
      loop.answer("Sam Lee")
      await wait { !$0.isActive }
      await shot("done")
      // Capture an honest error/failed state in the bar.
      bar.agentOrigin = { .localCommand }
      loop.start(goal: "Open Ghost", granted: ["Mail"], brain: ErrorDemoBrain())
      await wait { if case .stopped = $0 { true } else { false } }
      if case .failed = bar.phase {
      } else {
        require(false, "error state should classify as failed phase")
      }
      require(
        !bar.isActivelyListening && !containsCI(bar.hint, "listening")
          && containsCI(bar.hint, "retry"),
        "failed bar hint must offer retry and never claim listening"
      )
      await shot("error")
      bar.close()
    }

    private final class ErrorDemoBrain: AgentBrain, @unchecked Sendable {
      func reply(system: String, user: String) async throws -> (String, tokens: Int) {
        throw Problem("No installed app is called \"Ghost\".")
      }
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
