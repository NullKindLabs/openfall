import Foundation
import OpenfallCore

/// The fast versions must give exactly what the plain ones gave: the model reads this text, and a
/// request opens the page it matches.
struct SpeedTests {
  /// How the screen was written before, line by line and in full.
  private enum Plain {
    static func rendered(_ screen: ScreenState) -> String {
      let all = rows(screen.lines)
      if all.reduce(0, { $0 + $1.count + 1 }) > 18_000, let inView = screen.inView,
        inView.lowerBound > 0, inView.upperBound <= screen.lines.count
      {
        return capped(
          ["(more above, scroll up to see it)"] + rows(Array(screen.lines[inView.lowerBound...])))
      }
      return capped(all)
    }
    static func rows(_ lines: [ScreenLine]) -> [String] {
      joined(lines).map { line in
        switch line {
        case .text(let text): return "- " + clean(text, 300)
        case .control(let control):
          var text = "[\(control.id)] \(control.kind.rawValue) \"\(clean(control.label, 100))\""
          if control.isAddressBar { text += " (address bar)" }
          if control.isSearch { text += " (search field)" }
          if control.isSecure {
            text += " (password, off limits)"
          } else if !control.value.isEmpty {
            text += " = \"\(clean(control.value, 120))\""
          }
          return text
        }
      }
    }
    static func capped(_ rows: [String]) -> String {
      var output = ""
      for row in rows {
        if output.count + row.count > 18_000 {
          output += "(more below, scroll to see it)\n"
          break
        }
        output += row + "\n"
      }
      return output.isEmpty ? "(nothing readable)" : output
    }
    static func joined(_ lines: [ScreenLine]) -> [ScreenLine] {
      var result: [ScreenLine] = []
      for line in lines {
        if case .text(let next) = line, case .text(let previous)? = result.last,
          previous.count + next.count < 280
        {
          result[result.count - 1] = .text(previous + " " + next)
        } else {
          result.append(line)
        }
      }
      return result
    }
    static func clean(_ text: String, _ limit: Int) -> String {
      let flat = text.unicodeScalars
        .map { CharacterSet.controlCharacters.contains($0) || $0 == "\"" ? " " : String($0) }
        .joined()
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
    }
    static func likeness(_ a: String, _ b: String) -> Double {
      if a == b { return 1 }
      let short = min(a.count, b.count)
      guard short >= 4 else { return 0 }
      if a.hasPrefix(b) || b.hasPrefix(a) { return 0.85 }
      let isNumber = a.allSatisfy(\.isNumber) && b.allSatisfy(\.isNumber)
      guard isNumber || short >= 5, abs(a.count - b.count) <= 1 else { return 0 }
      let head = zip(a, b).prefix { $0 == $1 }.count
      let tail = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
      return head + tail >= max(a.count, b.count) - 1 ? 0.8 : 0
    }
  }

  /// The same numbers on every run, so that a failure can be found again.
  private struct Dice: RandomNumberGenerator {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    mutating func next() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
  }

  func writesTheSameScreen() {
    var dice = Dice()
    let plain = [
      "alpha", "be\"ta", "gamma  delta", "x\ty", "line\nbreak", "win\r\ndows", "\u{7F}", "", " ", "a",
      "supercalifragilistic", "14:32", "-", "[7]",
    ]
    let rich =
      plain + [
        "Ünï", "—", "東京", "👩‍👩‍👧", "e\u{301}", "\u{200B}", "\u{202E}abc", "\u{A0}", "\u{301}", "🇩🇪", "\u{2028}",
      ]
    for round in 0..<1500 {
      let words = round % 3 == 0 ? rich : plain
      func text(_ most: Int) -> String {
        (0..<Int.random(in: 0...most, using: &dice)).map { _ in words.randomElement(using: &dice)! }
          .joined(separator: Bool.random(using: &dice) ? " " : "")
      }
      let count = Int.random(in: 0...(round % 10 == 0 ? 1200 : 60), using: &dice)
      let lines: [ScreenLine] = (0..<count).map { index in
        guard Int.random(in: 0..<4, using: &dice) == 0 else { return .text(text(40)) }
        return .control(
          ScreenControl(
            id: index, kind: [.button, .field, .link, .area].randomElement(using: &dice)!,
            label: text(30), value: Bool.random(using: &dice) ? text(40) : "",
            isSecure: Int.random(in: 0..<9, using: &dice) == 0,
            isAddressBar: Int.random(in: 0..<9, using: &dice) == 0,
            isSearch: Int.random(in: 0..<9, using: &dice) == 0))
      }
      let first = count > 1 ? Int.random(in: 0..<count, using: &dice) : 0
      let screen = ScreenState(
        app: "App", window: "", lines: lines, inView: count > 1 ? first..<count : nil)
      if screen.rendered != Plain.rendered(screen) { print("   differs in round", round) }
      expect(screen.rendered == Plain.rendered(screen))
    }
  }

  func likensTheSameWords() {
    var dice = Dice()
    let letters = Array("abc12é")
    for _ in 0..<60_000 {
      func word() -> String {
        String((0..<Int.random(in: 1...7, using: &dice)).map { _ in letters.randomElement(using: &dice)! })
      }
      let (a, b) = (word(), word())
      expect(SiteBook.likeness(a, b) == Plain.likeness(a, b))
    }
  }

  func readsSeveralSteps() throws {
    let form = try AgentPrompt.parseAll(
      #"{"steps":[{"do":"type","id":3,"text":"Sam"},{"do":"press","key":"tab","note":"a"},{"do":"click","id":9}]}"#)
    expect(form.steps == [.type(id: 3, text: "Sam", submit: false), .press(.tab), .click(9)])
    expect(form.note == "a")
    // Anything that needs a new look ends the list; alone or in front it is still one step.
    let mixed = try AgentPrompt.parseAll(
      #"{"steps":[{"do":"click","id":1},{"do":"answer","text":"done"},{"do":"click","id":2}]}"#)
    expect(mixed.steps == [.click(1)])
    let first = try AgentPrompt.parseAll(
      #"{"steps":[{"do":"open","app":"Notes"},{"do":"click","id":2}]}"#)
    expect(first.steps == [.open("Notes")])
    for bad in [
      #"{"steps":[]}"#, #"{"steps":[{"do":"launch"}]}"#, #"{"steps":[{"do":"click"}]}"#,
      #"{"steps":[\#(Array(repeating: #"{"do":"click","id":1}"#, count: 6).joined(separator: ","))]}"#,
    ] { expect(throws: Problem.self) { _ = try AgentPrompt.parseAll(bad) } }
  }

  /// Answers with a list first, then ends.
  private final class FormBrain: AgentBrain, @unchecked Sendable {
    let list: String
    var prompts: [String] = []
    init(_ list: String) { self.list = list }
    func reply(system: String, user: String) async throws -> (String, tokens: Int) {
      prompts.append(user)
      return (prompts.count == 1 ? list : #"{"do":"answer","text":"done"}"#, 1)
    }
  }
  @MainActor private final class FormWorld: AgentWorld {
    var steps: [AgentStep] = []
    var values = ["", ""]
    var button = "Next"
    /// After this many steps the page looks different.
    let changesAfter: Int
    init(button: String = "Next", changesAfter: Int = .max) {
      self.button = button
      self.changesAfter = changesAfter
    }
    func resolveApp(_ name: String) -> String? { name }
    func observe() async throws -> ScreenState {
      var lines: [ScreenLine] = [
        .control(ScreenControl(id: 1, kind: .field, label: "First name", value: values[0])),
        .control(ScreenControl(id: 2, kind: .field, label: "Last name", value: values[1])),
        .control(ScreenControl(id: 3, kind: .button, label: button)),
      ]
      if steps.count >= changesAfter {
        lines.insert(.control(ScreenControl(id: 4, kind: .button, label: "Delete account")), at: 0)
      }
      return ScreenState(app: "Forms", window: "Sign up", lines: lines)
    }
    func perform(_ step: AgentStep, on screen: ScreenState) async throws {
      steps.append(step)
      if case .type(let id, let text, _) = step { values[id - 1] = text }
    }
  }
  private static let form =
    #"{"steps":[{"do":"type","id":1,"text":"Sam"},{"do":"type","id":2,"text":"Lee"},{"do":"click","id":3}]}"#

  @MainActor private func finish(_ loop: AgentLoop, asks: Bool = false) async throws {
    for _ in 0..<400 {
      if asks, case .confirming = loop.state { return }
      if !loop.state.isActive { return }
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  @MainActor func fillsAFormInOneTurn() async throws {
    let (world, brain) = (FormWorld(), FormBrain(Self.form))
    let loop = AgentLoop(world: world)
    loop.start(goal: "in Forms enter Sam Lee", granted: ["Forms"], brain: brain)
    try await finish(loop)
    expect(loop.state == .finished("done"))
    expect(world.steps.count == 3 && world.values == ["Sam", "Lee"])
    // Three steps, and one question for them.
    expect(brain.prompts.count == 2 && loop.log.count == 3)
  }

  @MainActor func dropsThePlanWhenTheScreenChanges() async throws {
    let (world, brain) = (FormWorld(changesAfter: 1), FormBrain(Self.form))
    let loop = AgentLoop(world: world)
    loop.start(goal: "in Forms enter Sam Lee", granted: ["Forms"], brain: brain)
    try await finish(loop)
    expect(world.steps == [.type(id: 1, text: "Sam", submit: false)])
    expect(brain.prompts.last?.contains("Not done, because the screen changed: 2 more planned") == true)
  }

  /// A later step of a list is asked about like a single one, and "no" drops what follows.
  @MainActor func checksEveryPlannedStep() async throws {
    for allows in [true, false] {
      let (world, brain) = (FormWorld(button: "Send"), FormBrain(Self.form))
      let loop = AgentLoop(world: world)
      loop.approvals = { Approvals() }
      loop.start(goal: "in Forms enter Sam Lee", granted: ["Forms"], brain: brain)
      try await finish(loop, asks: true)
      guard case .confirming = loop.state else { return expect(false) }
      expect(world.steps.count == 2)
      loop.respond(allows)
      try await finish(loop)
      expect(loop.state == .finished("done"))
      expect(world.steps.count == (allows ? 3 : 2))
    }
  }

  func startsHarmlessRequestsAtOnce() {
    let apps = ["Notes", "Brave Browser"]
    func delay(_ text: String, patient: Bool = false) -> Duration {
      BarRoute.route(text, installedApps: apps).delay(isPatient: patient)
    }
    expect(delay("Open Notes") == .zero)
    expect(delay("search for Swift actors") > .zero)
    // What acts by itself always leaves time to call it off.
    expect(delay("delete this email") >= .milliseconds(600))
    expect(delay("Open Notes", patient: true) == .milliseconds(1300))

    expect(SpokenRequest.joined("And write a poem.", to: "Open Notes.") == "Open Notes and write a poem.")
    expect(SpokenRequest.joined("then search for tea", to: "Open Brave") == "Open Brave then search for tea")
    for other in ["Open Mail", "and", "Andes weather", "", "what is new"] {
      expect(SpokenRequest.joined(other, to: "Open Notes.") == nil)
    }
  }

  @MainActor func all() async throws {
    startsHarmlessRequestsAtOnce()
    writesTheSameScreen()
    likensTheSameWords()
    try readsSeveralSteps()
    try await fillsAFormInOneTurn()
    try await dropsThePlanWhenTheScreenChanges()
    try await checksEveryPlannedStep()
  }
}
