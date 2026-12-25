#if DEBUG
  import AppKit
  import OpenfallCore
  @preconcurrency import ScreenCaptureKit

  @MainActor private final class DemoWorld: AgentWorld {
    var performed: [AgentStep] = []
    func resolveApp(_ name: String) -> String? { name }
    func observe() async throws -> ScreenState {
      ScreenState(
        app: "Mail", window: "Inbox",
        lines: [
          .control(ScreenControl(id: 1, kind: .area, label: "Message", value: "\(performed.count)")),
          .control(ScreenControl(id: 2, kind: .button, label: "Send")),
        ])
    }
    func perform(_ step: AgentStep, on screen: ScreenState) async throws { performed.append(step) }
  }
  private final class DemoBrain: AgentBrain, @unchecked Sendable {
    var turn = -1
    let replies = [
      #"{"do":"type","id":1,"text":"See you at noon"}"#, #"{"do":"click","id":2}"#,
      #"{"do":"click","id":2}"#, #"{"do":"ask","text":"Which calendar should I use, Work or Home?"}"#,
      #"{"do":"answer","text":"Sent the message to Sam.\n\nThe two configurations shown are:\n14-inch, M9, 24GB memory, 1TB storage: $1,799\n16-inch, M9 Pro, 36GB memory, 1TB storage: $2,699"}"#,
    ]
    func reply(system: String, user: String) async throws -> (String, tokens: Int) {
      turn += 1
      return (replies[turn], 1)
    }
  }

  /// `--check-agent-ui FOLDER`: the real buttons over a made-up task. No desktop, no network.
  @MainActor extension Panel {
    func checkAgentUI(_ folder: String) async {
      func fail(_ text: String) -> Never { print("FAIL agent UI:", text); exit(1) }
      func wait(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<80 where !condition() { try? await Task.sleep(for: .milliseconds(50)) }
        return condition()
      }
      func press(_ label: String) async {
        try? await Task.sleep(for: .milliseconds(450))
        guard Smoke.press(label) else { fail("could not press \(label)") }
      }
      var isConfirming: Bool { if case .confirming = agent.loop.state { true } else { false } }
      try? FileManager.default.createDirectory(
        atPath: folder, withIntermediateDirectories: true)
      let world = DemoWorld()
      agent = AgentController(loop: AgentLoop(world: world))
      goal = "Tell Sam I will be there at noon"
      agent.loop.start(goal: goal, granted: ["Mail"], brain: DemoBrain())

      guard await wait({ isConfirming }) else { fail("no question before Send") }
      if case .confirming(let step, let reason) = agent.loop.state {
        let details = ApprovalDetails.parse(step: step, reason: reason)
        guard !details.action.isEmpty, details.destination == "Send" else {
          fail("approval semantics missing destination: \(details)")
        }
        guard TaskPhase.from(loop: agent.loop).badgeText == "Needs approval" else {
          fail("approval phase mismatch")
        }
      }
      await capture(folder, "confirm")
      await press("Agent Decline")
      guard await wait({ agent.loop.log.last?.outcome == .declined && isConfirming }),
        world.performed.count == 1
      else { fail("Don't allow did not hold") }
      await press("Agent Allow")
      guard await wait({ if case .asking = agent.loop.state { true } else { false } }),
        world.performed.last == .click(2), world.performed.count == 2
      else { fail("Allow did not run the step once") }
      guard TaskPhase.from(loop: agent.loop).badgeText == "Needs input" else {
        fail("question phase mismatch")
      }
      await capture(folder, "ask")
      agent.loop.answer("Work")
      guard await wait({ if case .finished = agent.loop.state { true } else { false } }) else {
        fail("did not finish")
      }
      guard TaskPhase.from(loop: agent.loop).badgeText == "Completed" else {
        fail("completed phase mismatch")
      }
      await capture(folder, "done")
      await press("Agent Clear")
      guard await wait({ agent.loop.state == .idle }) else { fail("card was not cleared") }

      agent.loop.start(goal: goal, granted: ["Mail"], brain: DemoBrain())
      guard await wait({ isConfirming }) else { fail("second run did not ask") }
      let before = world.performed.count
      await press("Agent Stop")
      guard await wait({ if case .stopped = agent.loop.state { true } else { false } }) else {
        fail("Stop did nothing")
      }
      if case .stopped(let reason) = agent.loop.state {
        guard case .cancelled = TaskPhase.classifyStopped(reason) else {
          fail("user Stop misclassified: \(reason)")
        }
      }
      try? await Task.sleep(for: .milliseconds(300))
      guard world.performed.count == before else { fail("a step ran after Stop") }
      // Late approval reply after Stop must remain ignored (no stale approval).
      agent.loop.respond(true)
      try? await Task.sleep(for: .milliseconds(100))
      guard world.performed.count == before else { fail("stale approval ran after Stop") }
      await capture(folder, "stopped")
      print("PASS agent UI → approval semantics → decline → allow once → question → done → clear → stop → no stale approval")
      exit(0)
    }

    private func capture(_ folder: String, _ name: String) async {
      try? await Task.sleep(for: .milliseconds(500))
      guard let window = NSApp.windows.first(where: { $0.title.hasPrefix("Windwake") }),
        let content = try? await SCShareableContent.currentProcess,
        let shared = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) })
      else { return print("no capture of", name) }
      let config = SCStreamConfiguration()
      config.width = Int(window.frame.width * 2)
      config.height = Int(window.frame.height * 2)
      guard
        let image = try? await SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(desktopIndependentWindow: shared), configuration: config),
        let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
      else { return print("no capture of", name) }
      try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
  }
#endif
