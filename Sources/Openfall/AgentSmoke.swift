#if DEBUG
  import AppKit
  import OpenfallCore

  /// Real screen, real keys, no model and no network: drives TextEdit through the loop.
  private final class ScriptedBrain: AgentBrain, @unchecked Sendable {
    var turn = 0
    var prompts: [String] = []
    func reply(system: String, user: String) async throws -> (String, tokens: Int) {
      turn += 1
      prompts.append(user)
      func id(_ pattern: String) -> String? {
        guard let range = user.range(of: #"\[\d+\] "# + pattern, options: .regularExpression) else {
          return nil
        }
        return String(user[range].dropFirst().prefix { $0 != "]" })
      }
      switch turn {
      case 1: return (#"{"do":"open","app":"TextEdit"}"#, 0)
      case 2: return (#"{"do":"press","key":"new"}"#, 0)
      case 3:
        guard let area = id("area") else { return (#"{"do":"wait"}"#, 0) }
        return (#"{"do":"type","id":\#(area),"text":"Windwake agent check"}"#, 0)
      default:
        return (
          user.contains("Windwake agent check")
            ? #"{"do":"answer","text":"typed and read back"}"# : #"{"do":"wait"}"#, 0)
      }
    }
  }

  @MainActor enum AgentSmoke {
    /// With `--wait-permission`, asks macOS once and waits up to half an hour for the switch.
    static func permitted() async -> Bool {
      guard !AXIsProcessTrusted(), CommandLine.arguments.contains("--wait-permission") else {
        return AXIsProcessTrusted()
      }
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
      for _ in 0..<1800 where !AXIsProcessTrusted() { try? await Task.sleep(for: .seconds(1)) }
      return AXIsProcessTrusted()
    }

    /// `--check-agent`: needs Accessibility for whatever launched this binary.
    static func run() async {
      guard await permitted() else {
        print("SKIP agent check: no Accessibility permission for this process")
        exit(3)
      }
      let world = DesktopWorld()
      let loop = AgentLoop(world: world)
      let brain = ScriptedBrain()
      world.begin(with: "Finder", allowed: false)
      loop.start(goal: "Write in TextEdit: Windwake agent check", granted: ["TextEdit"], brain: brain)
      for _ in 0..<400 where loop.state.isActive { try? await Task.sleep(for: .milliseconds(100)) }
      world.end()
      for entry in loop.log { print(" ·", entry.text, entry.outcome) }
      let ok = loop.state == .finished("typed and read back")
      print(ok ? "PASS agent → TextEdit opened, typed, read back" : "FAIL agent: \(loop.state)")
      if !ok { print(brain.prompts.last ?? "") }
      exit(ok ? 0 : 1)
    }

    /// `--read-app "Brave Browser"`: prints counts and timing only, never what is on screen.
    static func read(_ name: String) async {
      guard await permitted() else {
        print("SKIP read check: no Accessibility permission for this process")
        exit(3)
      }
      let world = DesktopWorld()
      world.begin(with: name, allowed: true)
      // Shape of the tree only: roles, child counts and frames, never text.
      if let app = Desktop.running(name) {
        let pid = app.processIdentifier
        print("active \(app.isActive), hidden \(app.isHidden)")
        if let window = ScreenReader.window(of: pid) {
          func shape(_ node: AXUIElement, _ depth: Int) {
            func get(_ key: String) -> CFTypeRef? { ScreenReader.attribute(node, key) }
            let children = get(kAXChildrenAttribute) as? [AXUIElement] ?? []
            let rect = ScreenReader.frame(get(kAXPositionAttribute), get(kAXSizeAttribute))
            print(
              String(repeating: " ", count: depth), ScreenReader.string(get(kAXRoleAttribute)),
              ScreenReader.string(get(kAXSubroleAttribute)), children.count,
              rect.map { "\($0)" } ?? "no frame")
            if depth < 3 { for child in children.prefix(4) { shape(child, depth + 1) } }
          }
          print("minimized", ScreenReader.attribute(window, kAXMinimizedAttribute) as? Bool ?? false)
          shape(window, 0)
        } else { print("no window") }
      }
      if CommandLine.arguments.contains("--cold"), let app = Desktop.running(name),
        let flag = ScreenReader.pageFlag(app)
      {
        AXUIElementSetAttributeValue(
          AXUIElementCreateApplication(app.processIdentifier), flag as CFString, kCFBooleanFalse)
        try? await Task.sleep(for: .seconds(2))
      }
      let start = Date()
      var state = try? await world.observe()
            print("first read: \(state?.controls.count ?? 0) controls, \(Int(Date().timeIntervalSince(start) * 1000)) ms")
      state = try? await world.observe()
      world.end()
      world.restore()
      if let state {
        var controls: [String: (Int, Int)] = [:]
        var texts: [String: Int] = [:]
        for line in state.lines {
          switch line {
          case .control(let c):
            let key = c.kind.rawValue
            controls[key, default: (0, 0)].0 += 1
            controls[key]!.1 += c.label.count + c.value.count
          case .text(let t): texts[t, default: 0] += 1
          }
        }
        print("controls (count, characters):", controls)
        print(
          "texts \(texts.values.reduce(0, +)), unique \(texts.count),",
          "under 4 characters \(texts.keys.filter { $0.count < 4 }.count),",
          "over 200 characters \(texts.keys.filter { $0.count > 200 }.count)")
      }
      print(
        "read \(name): \(state?.controls.count ?? 0) controls, \(state?.lines.count ?? 0) lines,",
        "\(state?.rendered.count ?? 0) characters, \(Int(Date().timeIntervalSince(start) * 1000)) ms")
      exit(0)
    }
  }
#endif
