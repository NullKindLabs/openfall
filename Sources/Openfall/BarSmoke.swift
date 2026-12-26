#if DEBUG
  import AVFoundation
  import AppKit
  import OpenfallCore

  /// `--check-bar FOLDER`: FOLDER holds spoken WAV files. Real bar and local transcriber; the
  /// microphone, apps and network are not used.
  @MainActor enum BarSmoke {
    /// `--check-hotkey`: real key events over the browser. Needs Accessibility; no microphone.
    static func hotKey() async {
      guard await AgentSmoke.permitted() else { print("SKIP hotkey: no Accessibility"); exit(3) }
      let bar = QuickBar(isCheck: true)
      bar.usesHotKey = true
      guard bar.hotKeyWorks else { print("FAIL hotkey: ⌥Space is taken"); exit(1) }
      guard let brave = Desktop.running("Brave Browser") else { print("SKIP hotkey: Brave is closed"); exit(3) }
      DesktopWorld.bringForward(brave)
      // This app's own window opens at the same moment; wait until the browser really has the front.
      var steady = 0
      for _ in 0..<60 where steady < 10 {
        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == brave.processIdentifier
        steady = isFront ? steady + 1 : 0
        if !isFront { DesktopWorld.bringForward(brave) }
        try? await Task.sleep(for: .milliseconds(100))
      }
      func press(_ code: CGKeyCode, _ flags: CGEventFlags = [], text: String? = nil) async {
        for down in [true, false] {
          guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
          event.flags = flags
          if let text { event.keyboardSetUnicodeString(stringLength: text.utf16.count, unicodeString: Array(text.utf16)) }
          event.post(tap: .cghidEventTap)
        }
        try? await Task.sleep(for: .milliseconds(400))
      }
      func front() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == brave.processIdentifier
      }
      func note(_ when: String) {
        print(
          when, "front:", NSWorkspace.shared.frontmostApplication?.localizedName ?? "-", "active:",
          NSApp.isActive, "key:", NSApp.keyWindow?.title ?? "-", "responder:",
          NSApp.keyWindow?.firstResponder.map { String(describing: Swift.type(of: $0)) } ?? "-",
          "bar open:", bar.isOpen)
      }
      note("before")
      await press(49, .maskAlternate)
      note("opened")
      guard bar.isOpen, let panel = bar.panel else { print("FAIL hotkey: did not open"); exit(1) }
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
      let isVisible =
        list?.contains { $0[kCGWindowNumber as String] as? Int == panel.windowNumber } == true
      let isKey = panel.isKeyWindow
      let staysFront = front()
      // Never type unless the bar has the keyboard, or the text would land in the browser.
      guard isKey else { print("FAIL hotkey: no keyboard, visible \(isVisible)"); exit(1) }
      await press(0, text: "hi")
      note("typed")
      let typed = bar.text
      await press(53)
      let cleared = bar.isOpen && bar.text.isEmpty
      await press(53)
      let closed = cleared && !bar.isOpen
      let ok = isVisible && staysFront && typed == "hi" && closed && front()
      print(
        ok ? "PASS" : "FAIL",
        "hotkey: visible \(isVisible), browser stays in front \(staysFront), typed \(typed), closed \(closed)")
      guard ok else { exit(1) }

      // The window's close button hides it; the bar and the app go on.
      AppDelegate.keepWindow()
      AppDelegate.window?.standardWindowButton(.closeButton)?.performClick(nil)
      try? await Task.sleep(for: .milliseconds(300))
      let isHidden = AppDelegate.window?.isVisible == false
      print(isHidden ? "PASS" : "FAIL", "closing the window hides it")

      // One of the user's own sites, typed into the bar: opens at once and the bar stays.
      if let flag = CommandLine.arguments.firstIndex(of: "--site"),
        CommandLine.arguments.indices.contains(flag + 1)
      {
        let book = SiteBook(BrowserHistory.sites())
        bar.sites = { book }
        bar.startAgent = { _, _ in "went to the agent" }
        await press(49, .maskAlternate)
        bar.typed(CommandLine.arguments[flag + 1])
        let start = Date()
        bar.submit()
        while !bar.message.hasPrefix("Done"), Date().timeIntervalSince(start) < 10 {
          try? await Task.sleep(for: .milliseconds(10))
        }
        let time = Int(Date().timeIntervalSince(start) * 1000)
        try? await Task.sleep(for: .milliseconds(1500))
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        let isSeen = list?.contains { $0[kCGWindowNumber as String] as? Int == bar.panel?.windowNumber } == true
        let good = bar.isOpen && isSeen && bar.panel?.isKeyWindow == false && front() && bar.message.hasPrefix("Done")
        print(good ? "PASS" : "FAIL", "site: \(bar.message) \(time) ms, bar still there \(isSeen), browser in front \(front())")
        // A click elsewhere does not close it; the shortcut does.
        DesktopWorld.bringForward(brave)
        try? await Task.sleep(for: .milliseconds(500))
        let stayed = bar.isOpen
        await press(49, .maskAlternate)
        try? await Task.sleep(for: .milliseconds(700))
        print(stayed && !bar.isOpen ? "PASS" : "FAIL", "stays until ⌥Space, app alive with nothing on screen")
        exit(good && isHidden && stayed && !bar.isOpen ? 0 : 1)
      }
      exit(isHidden ? 0 : 1)
    }

    private static let readySpeechFixture = SpeechReadinessSnapshot.ready(
      installedCount: 1,
      activeModelID: "whisper-small-q5_1",
      modelDisplayName: "Whisper Small"
    )

    private static func checkVoiceReadinessStates(_ fail: (String) -> Never) {
      let probe = QuickBar(isCheck: true)
      func expect(_ ok: Bool, _ label: String) {
        if !ok { fail("readiness check: \(label) [msg='\(probe.message)' hint='\(probe.hint)']") }
      }
      func containsCI(_ haystack: String, _ needle: String) -> Bool {
        haystack.range(of: needle, options: .caseInsensitive) != nil
      }

      // Checking transition -> final no-model state refreshes stale message honesty.
      probe.setVoiceTestState(readiness: .noModelInstalled, isRefreshing: true, isCapturing: false)
      probe.open()
      expect(!probe.isListening && !probe.isActivelyListening && !probe.phase.isMicLive, "checking open must not listen")
      expect(probe.speechStatusSummary.footerLabel == "Speech · Checking…", "checking footer label")
      probe.listen()
      expect(probe.voiceUnavailableNotice && !probe.isListening, "checking listen records notice without listening")
      expect(probe.hintResolution.suggestedAction == nil, "checking has no premature voice settings action")
      expect(!containsCI(probe.hint, "listening"), "checking hint never claims listening")
      probe.setVoiceTestState(readiness: .noModelInstalled, isRefreshing: false, isCapturing: false)
      expect(probe.speechStatusSummary.footerLabel == "Speech · No model", "refreshed no-model footer label")
      expect(containsCI(probe.message, "no local speech model"), "checking->noModel refreshes bar.message")
      expect(probe.hintResolution.suggestedAction == .openVoiceSettings, "noModel offers voice settings")
      expect(!containsCI(probe.hint, "listening") && containsCI(probe.hint, "typing"), "noModel hint stays honest")
      probe.close()

      // Every unavailable readiness reason refuses listening honestly.
      let unavailableCases: [(SpeechReadinessSnapshot, String)] = [
        (.missingHelper("Helper missing."), "Speech · Helper missing"),
        (.missingWorker("Worker missing."), "Speech · Worker missing"),
        (.sandboxUnavailable("Isolation unavailable."), "Speech · Isolation unavailable"),
        (.selectedModelMissing("whisper-small-q5_1"), "Speech · Model missing"),
      ]
      for (snapshot, expectedFooter) in unavailableCases {
        probe.setVoiceTestState(readiness: snapshot, isRefreshing: false, isCapturing: false)
        probe.open()
        expect(!probe.isListening && !probe.isActivelyListening && !probe.phase.isMicLive, "\(expectedFooter) open")
        probe.listen()
        expect(!probe.isListening && probe.voiceUnavailableNotice, "\(expectedFooter) listen refused")
        expect(probe.speechStatusSummary.footerLabel == expectedFooter, "\(expectedFooter) footer")
        expect(!containsCI(probe.hint, "listening") && containsCI(probe.hint, "typing"), "\(expectedFooter) hint")
        probe.close()
      }

      // Blocked microphone permission while speech IS ready.
      for status in [MicrophonePermissionState.denied, .restricted] {
        probe.setVoiceTestState(readiness: readySpeechFixture, micPermission: status, isCapturing: false)
        probe.open()
        expect(!probe.isListening && !probe.isActivelyListening, "mic \(status) open must not listen")
        probe.listen()
        expect(!probe.isListening && probe.voiceUnavailableNotice, "mic \(status) listen refused")
        expect(probe.speechStatusSummary.footerLabel == "Speech · Mic blocked", "mic \(status) footer")
        expect(probe.hintResolution.suggestedAction == .openMicrophoneSettings, "mic \(status) action")
        expect(!containsCI(probe.hint, "listening"), "mic \(status) hint never claims listening")
        probe.close()
      }

      // Starting microphone never claims live listening prematurely (even when isCheck is true).
      probe.setVoiceTestState(
        readiness: readySpeechFixture,
        micPermission: .notDetermined,
        isCapturing: false,
        isStarting: true
      )
      probe.open()
      expect(probe.isStartingMicrophone && !probe.isActivelyListening && probe.phase == .startingMic, "starting mic pending perm")
      expect(containsCI(probe.hint, "permission") && !containsCI(probe.hint, "listening on this mac"), "starting mic perm hint")

      probe.setVoiceTestState(
        readiness: readySpeechFixture,
        micPermission: .authorized,
        isCapturing: false,
        isStarting: true
      )
      expect(probe.isStartingMicrophone && !probe.isActivelyListening && probe.phase == .startingMic, "starting mic engine")
      expect(containsCI(probe.hint, "starting microphone") && !containsCI(probe.hint, "listening on this mac"), "starting mic engine hint")

      // Live -> unavailable stops listening immediately; unavailable -> ready clears stale notice.
      probe.setVoiceTestState(
        readiness: readySpeechFixture,
        micPermission: .authorized,
        isCapturing: true,
        isStarting: false
      )
      expect(probe.isActivelyListening && probe.phase.isMicLive, "live ready fixture")
      probe.setVoiceTestState(readiness: .noModelInstalled, micPermission: .authorized, isCapturing: false)
      expect(!probe.isListening && !probe.isActivelyListening && !probe.phase.isMicLive, "live->unavailable stops listening")
      probe.listen()
      expect(probe.voiceUnavailableNotice && !probe.message.isEmpty, "unavailable notice set")
      probe.setVoiceTestState(
        readiness: readySpeechFixture,
        micPermission: .authorized,
        isCapturing: true,
        isStarting: false
      )
      expect(!probe.voiceUnavailableNotice && probe.message.isEmpty, "unavailable->ready clears stale notice")

      // Failed task stops listening cleanly and never leaves live listening active.
      probe.listen()
      probe.agentOrigin = { .remoteProvider("ChatGPT") }
      probe.agentChanged(.stopped("ChatGPT authorization was rejected. Reconnect your account."))
      expect(!probe.isListening && !probe.isActivelyListening, "failed task ends listening")
      probe.close()
    }

    static func run(_ folder: String) async {
      let directory = URL(fileURLWithPath: folder)
      let bar = QuickBar(isCheck: true)
      bar.setVoiceTestState(
        readiness: readySpeechFixture,
        isRefreshing: false,
        micPermission: .authorized,
        isCapturing: true,
        isStarting: false
      )
      var agentRequests: [String] = []
      var routes: [BarRoute] = []
      var isActive = false
      var stops = 0
      bar.startAgent = { request, _ in agentRequests.append(request); return nil }
      bar.isAgentActive = { isActive }
      bar.stopAgent = { stops += 1; isActive = false }
      bar.perform = { route, _ in routes.append(route) }

      func fail(_ text: String) -> Never { print("FAIL bar:", text, "·", bar.text, bar.message); exit(1) }
      checkVoiceReadinessStates(fail)
      func wait(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !condition() { try? await Task.sleep(for: .milliseconds(20)) }
        return condition()
      }
      /// Plays a file into the listener in real microphone-sized pieces, then a second of quiet.
      func say(_ name: String) async {
        guard let file = try? AVAudioFile(forReading: directory.appendingPathComponent(name + ".wav")),
          let buffer = AVAudioPCMBuffer(
            pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData
        else { fail("cannot read \(name)") }
        let hush = (0..<16_000).map { _ in Float.random(in: -0.0008...0.0008) }
        let samples =
          hush + Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))) + hush
        for start in stride(from: 0, to: samples.count, by: 682) {
          bar.mic.receive(Array(samples[start..<min(start + 682, samples.count)]))
        }
      }
      func picture(_ name: String) async {
        try? await Task.sleep(for: .milliseconds(150))
        guard let view = bar.panel?.contentView,
          let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try? bitmap.representation(using: .png, properties: [:])?
          .write(to: directory.appendingPathComponent(name + ".png"))
      }

      let selfApps: [(String, String, String)] = [
        ("/Applications/Windwake.app", "Other", "com.example.other"),
        ("/Applications/Other.app", "Windwake", "com.example.other"),
        ("/Applications/windwake.app", "other", "com.example.other"),
        ("/Applications/Openfall.app", "Other", "com.example.other"),
        ("/Applications/Other.app", "Openfall", "com.example.other"),
        ("/Applications/Other.app", "Other", "app.openfall.desktop"),
        ("/Applications/Other.app", "Other", "APP.OPENFALL.DESKTOP"),
      ]
      for (path, name, bundleID) in selfApps {
        guard InstalledApps.isOpenfall(url: URL(fileURLWithPath: path), name: name, bundleID: bundleID)
        else { fail("InstalledApps did not block \(path) / \(name) / \(bundleID)") }
      }
      guard !InstalledApps.isOpenfall(
        url: URL(fileURLWithPath: "/Applications/Notes.app"), name: "Notes",
        bundleID: "com.apple.Notes")
      else { fail("InstalledApps wrongly blocked Notes") }

      try? await Task.sleep(for: .milliseconds(900))
      bar.toggle()
      guard bar.isOpen, bar.isListening, bar.phase.isMicLive else { fail("did not open listening") }
      let firstPanel = bar.panel
      guard firstPanel != nil else { fail("floating panel missing on open") }
      await picture("listening")
      let spoken = Date()
      await say("brave")
      guard await wait(8, { !routes.isEmpty }), routes == [.open("Brave Browser")] else { fail("open Brave") }
      print("phrase end to start: \(Int(Date().timeIntervalSince(spoken) * 1000)) ms and the pause before it")
      // It stays, and listens for the next one without being opened again.
      guard await wait(2, { bar.message.hasPrefix("Done") }), bar.isOpen, bar.isListening, bar.text.isEmpty,
        bar.panel?.isKeyWindow == false
      else { fail("did not stay open after a request") }
      await picture("next")

      // "Open", a pause, "Brave": one request, and half of it never starts.
      await say("open")
      guard await wait(8, { bar.text.lowercased().hasPrefix("open") }) else { fail("open was not heard") }
      try? await Task.sleep(for: .milliseconds(3500))
      guard bar.isOpen, bar.isListening, !bar.isStarting, routes.count == 1, agentRequests.isEmpty else {
        fail("half a request started or listening ended")
      }
      await picture("unfinished")
      await say("name")
      guard await wait(8, { routes.count == 2 }), routes[1] == .open("Brave Browser") else {
        fail("the rest was not added: \(routes)")
      }
      // Words that follow at once are part of the request, and so is an "and …" after it has started.
      for isLate in [false, true] {
        _ = await wait(2, { bar.message.hasPrefix("Done") })
        agentRequests = []
        routes = []
        await say("brave")
        if isLate, await !wait(8, { !routes.isEmpty }) { fail("did not start") }
        await say("more")
        guard await wait(10, { !agentRequests.isEmpty }), routes.count == (isLate ? 1 : 0) else {
          fail("started too early or not at all, late \(isLate): \(routes)")
        }
        print("joined\(isLate ? " late" : ""):", agentRequests[0])
        guard agentRequests[0].lowercased().contains("brave"),
          agentRequests[0].lowercased().contains("weather")
        else { fail("lost words") }
      }
      agentRequests = []
      // Silence and a cough do not end listening.
      bar.mic.receive([Float](repeating: 0.0005, count: 48_000))
      bar.heard("Um")
      guard bar.isListening, !bar.isStarting, bar.isOpen else { fail("stopped listening") }
      routes = [.open("Brave Browser")]

      // A spoken task goes to the agent; Esc during the pause drops it, Esc again closes.
      await say("task")
      guard await wait(8, { bar.isStarting }) else { fail("task was not heard") }
      guard agentRequests.isEmpty else { fail("a task ran before the pause") }
      await picture("starting")
      guard bar.isStarting else { fail("no time left to call a task off") }
      bar.panel?.cancelOperation(nil)
      try? await Task.sleep(for: .milliseconds(1600))
      guard bar.isOpen, bar.isListening, bar.text.isEmpty, agentRequests.isEmpty else { fail("Esc did not cancel") }
      bar.panel?.cancelOperation(nil)
      guard !bar.isOpen, !bar.isListening else { fail("second Esc did not close") }

      // Typing takes over from voice.
      bar.toggle()
      await say("task")
      guard await wait(8, { bar.isStarting }) else { fail("task was not heard again") }
      bar.typed("write a poem in Notes")
      try? await Task.sleep(for: .milliseconds(1600))
      guard bar.isOpen, agentRequests.isEmpty, !bar.isListening else { fail("typing did not take over") }
      bar.submit()
      guard agentRequests == ["write a poem in Notes"], bar.isOpen, bar.isListening else { fail("Return did not run") }

      // The bar follows the task and is ready again after it; panel instance stays unique.
      isActive = true
      bar.agentChanged(.thinking)
      guard bar.message.hasPrefix("Working"), bar.panel === firstPanel else {
        fail("does not show the task or created duplicate panel")
      }
      await picture("working")
      isActive = false
      bar.agentChanged(.finished("ok"))
      guard bar.message.hasPrefix("Done"), bar.isOpen, bar.isListening else { fail("not ready after a task") }
      // Phase mapping and honest error classification.
      guard case .failed = TaskPhase.classifyStopped("No installed app is called \"Ghost\"."),
        case .cancelled = TaskPhase.classifyStopped("Stopped with Esc.")
      else { fail("stopped vs failed phase classification") }
      let typedApproval = ApprovalDetails.parse(
        step: "Type “Hello” in “Message” and press Return",
        reason: "Return may send this text.")
      guard typedApproval.action == "Type and press Return",
        typedApproval.destination == "Message",
        typedApproval.payload == "Hello"
      else { fail("approval parsing: \(typedApproval)") }
      // Silenced by hand, it stays silent through the next request.
      bar.silence()
      bar.typed("what is 10% of 50")
      bar.submit()
      guard bar.isOpen, !bar.isListening else { fail("microphone came back by itself") }
      bar.listen()
      // "Yes" is no request.
      bar.heard("yes")
      guard !bar.isStarting, !bar.message.isEmpty else { fail("a spoken yes was accepted") }
      bar.typed("what is 15% of 8500")
      bar.submit()
      guard bar.message == "15% of 8500 = 1275" else { fail("percentage") }
      await picture("result")
      bar.heard("Okay, close.")
      guard !bar.isOpen, !bar.isListening else { fail("did not close when told") }
      bar.open()
      bar.heard("Close Windwake")
      guard !bar.isOpen, !bar.isListening else { fail("did not close for Close Windwake") }
      bar.open()
      bar.heard("Close Openfall")
      guard !bar.isOpen, !bar.isListening else { fail("did not close for Close Openfall") }
      bar.heard("Hey Windwake, open Notes")
      guard !bar.isOpen else { fail("listened for Windwake although it is off") }
      bar.heard("Hey Openfall, open Notes")
      guard !bar.isOpen else { fail("listened for the name although it is off") }

      // The name, then "stop" during a task.
      bar.listensForName = true
      bar.heard("we should open Brave later")
      guard !bar.isOpen else { fail("opened without the name") }
      await say("wake")
      guard await wait(10, { routes.count == 2 }), routes[1] == .open("Notes") else { fail("wake: \(routes)") }
      bar.close()
      await say("wakehalf")
      guard await wait(10, { bar.isOpen && !bar.text.isEmpty }) else { fail("half after the name") }
      try? await Task.sleep(for: .milliseconds(1800))
      guard bar.isOpen, !bar.isStarting else { fail("half after the name started") }
      await say("name")
      guard await wait(10, { routes.count == 3 }), routes[2] == .open("Brave Browser") else {
        fail("words after the name were lost: \(routes)")
      }
      routes.removeLast()
      isActive = true
      bar.heard("open Notes")
      guard routes.count == 2, stops == 0 else { fail("acted during a task") }
      await say("stop")
      guard await wait(8, { stops == 1 }) else { fail("stop was not heard") }
      isActive = true
      bar.heard("Stop Windwake")
      guard stops == 2, !isActive, bar.isOpen else { fail("Stop Windwake did not stop task") }
      isActive = true
      bar.heard("Stop Openfall")
      guard stops == 3, !isActive, bar.isOpen else { fail("Stop Openfall did not stop task") }
      // A question takes a spoken answer; a silenced microphone stays off.
      if !bar.isOpen { bar.open() }
      await say("task")
      guard await wait(10, { agentRequests.count == 2 }) else { fail("task did not start") }
      isActive = true
      var answers: [String] = []
      bar.answerAgent = { answers.append($0); isActive = false; bar.agentChanged(.thinking) }
      bar.agentChanged(.asking("Which one?"))
      guard bar.isAnswering else { fail("not listening for the answer") }
      await say("name")
      guard await wait(8, { !answers.isEmpty }), !bar.isAnswering else { fail("answer was not heard") }
      print("answer:", answers[0])
      bar.agentChanged(.finished("ok"))
      bar.silence()
      bar.typed("write a poem")
      bar.submit()
      bar.agentChanged(.asking("Which one?"))
      guard !bar.isAnswering else { fail("microphone on after typing") }
      print("PASS bar → stays open → joins after a pause → voice opens app → Esc cancels → typing takes over → no spoken yes → name → stop")
      exit(0)
    }
  }
#endif
