#if DEBUG
  import AppKit
  import OpenfallCore

  /// `--check-screen TASK --key-stdin`: runs one task on the real screen with the real model,
  /// through the Run button. Declines every question except opening an apple.com address.
  @MainActor extension Panel {
    func checkScreen(_ task: String) async {
      func say(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
      say("waiting for Accessibility")
      for _ in 0..<1800 where !AXIsProcessTrusted() { try? await Task.sleep(for: .seconds(1)) }
      guard AXIsProcessTrusted() else { say("SKIP no Accessibility"); exit(3) }
      goal = task
      visited.refresh()
      for _ in 0..<100 where visited.book.count == 0 { try? await Task.sleep(for: .milliseconds(100)) }
      say("known pages: \(visited.book.count)")
      try? await Task.sleep(for: .milliseconds(900))
      let start = Date()
      guard Smoke.press("Preview next step") else { say("FAIL could not press Run"); exit(1) }
      try? await Task.sleep(for: .milliseconds(200))
      if !agent.loop.state.isActive { say("FAIL did not start: \(status)"); exit(1) }
      let number = agent.panel?.windowNumber ?? 0
      var looks = 0
      var seen = 0
      while agent.loop.state.isActive, Date().timeIntervalSince(start) < 120 {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.brave.Browser" {
          looks += 1
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
          let windows = list as? [[String: Any]] ?? []
          if looks == 60, let folder = ProcessInfo.processInfo.arguments.last, folder.hasPrefix("/"),
            let view = agent.panel?.contentView,
            let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
          {
            // Only the card itself, never the screen behind it.
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?
              .write(to: URL(fileURLWithPath: folder))
          }
          if windows.contains(where: { $0[kCGWindowNumber as String] as? Int == number }) { seen += 1 }
        }
        if case .confirming(let step, let reason) = agent.loop.state {
          let host = step.hasPrefix("Go to ") ? URL(string: String(step.dropFirst(6)))?.host() : nil
          let approved = host == "apple.com" || host?.hasSuffix(".apple.com") == true
          say("asked: \(step) / \(reason) -> \(approved ? "allowed" : "declined")")
          agent.loop.respond(approved)
        }
        if case .asking(let text) = agent.loop.state {
          say("question: \(text)")
          agent.loop.stop("Test does not answer questions.")
        }
        try? await Task.sleep(for: .milliseconds(50))
      }
      say(String(format: "%.1f s, %d tokens", Date().timeIntervalSince(start), agent.loop.tokens))
      say(String(format: "model %.1f s, Mac %.1f s", agent.loop.thinkTime, agent.loop.actTime))
      say(agent.loop.timings.joined(separator: " · "))
      say("card on screen while Brave was in front: \(seen) of \(looks) looks")
      for entry in agent.loop.log { say("· \(entry.text) [\(entry.outcome)]") }
      var finished = false
      if case .finished = agent.loop.state { finished = true }
      say("\(finished ? "FINISHED" : "NOT FINISHED") \(agent.loop.state)")
      agent.loop.stop()
      exit(finished ? 0 : 1)
    }
  }
#endif
