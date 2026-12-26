import Foundation
import OpenfallCore

actor ControlTestBrain: AgentBrain {
  private let replies: [String]
  private let delay: Duration?
  private(set) var prompts: [String] = []
  private(set) var calls = 0

  init(_ replies: [String], delay: Duration? = nil) {
    self.replies = replies
    self.delay = delay
  }

  func reply(system: String, user: String) async throws -> (String, tokens: Int) {
    prompts.append(user)
    let index = calls
    calls += 1
    if let delay { try? await Task.sleep(for: delay) }
    guard index < replies.count else { throw Problem("Control test brain ran out of replies.") }
    return (replies[index], 1)
  }
}

/// Small simulated desktop; nothing real is touched.
@MainActor final class ControlTestWorld: AgentWorld, AgentWindowUndoWorld {
  var app = "Notes"
  var window = "Notes"
  var body = "draft"
  var checkbox = "0"
  var duplicatePinCheckbox = false
  var scrolls = 0
  var performed: [AgentStep] = []
  var restoredWindowChanges: [ControlWindowUndo] = []
  var failWindowUndo = false
  var observeFailures = 0
  var holdFirstPerform = false

  func resolveApp(_ name: String) -> String? {
    ["Notes", "Mail"].contains(name) ? name : nil
  }

  func observe() async throws -> ScreenState {
    if observeFailures > 0 {
      observeFailures -= 1
      throw Problem("Temporary read failure.")
    }
    var lines: [ScreenLine] = [
      .control(ScreenControl(id: 1, kind: .area, label: "Note body", value: body)),
      .control(ScreenControl(id: 2, kind: .field, label: "Search")),
      .control(ScreenControl(id: 3, kind: .checkbox, label: "Pin note", value: checkbox)),
      .control(ScreenControl(id: 4, kind: .button, label: "Delete")),
    ]
    if duplicatePinCheckbox {
      lines.append(.control(ScreenControl(id: 5, kind: .checkbox, label: "Pin note", value: "0")))
    }
    lines.append(.text("Scroll \(scrolls)"))
    return ScreenState(app: app, window: window, lines: lines)
  }

  func perform(_ step: AgentStep, on screen: ScreenState) async throws {
    performed.append(step)
    switch step {
    case .open(let name):
      app = name
    case .type(let id, let text, _):
      if id == 1 { body = text }
    case .click(let id):
      if id == 3 { checkbox = checkbox == "1" ? "0" : "1" }
    case .scroll(let direction):
      scrolls += direction == "down" ? 1 : -1
    default:
      break
    }
    if holdFirstPerform, performed.count == 1 {
      holdFirstPerform = false
      try await Task.sleep(for: .milliseconds(140))
    }
  }

  func restoreWindowChange(_ change: ControlWindowUndo) async throws -> String {
    if failWindowUndo { throw Problem("Window restore failed.") }
    restoredWindowChanges.append(change)
    switch change {
    case .restoreMinimized(let window):
      return "Restored \(window.displayName)."
    case .switchBack(_, let to):
      return "Switched back to \(to.displayName)."
    case .restoreFrame(let window, _):
      return "Restored \(window.displayName) to its previous size."
    }
  }
}

@MainActor
struct ControlTests {
  private func isConfirm(_ verdict: AgentPolicy.Verdict) -> Bool {
    if case .confirm = verdict { return true }
    return false
  }

  private func isRefuse(_ verdict: AgentPolicy.Verdict) -> Bool {
    if case .refuse = verdict { return true }
    return false
  }

  private func isAllow(_ verdict: AgentPolicy.Verdict) -> Bool {
    verdict == .allow
  }

  private func wait(
    _ what: String, deadline: Duration = .seconds(5),
    _ condition: @escaping @MainActor () async -> Bool
  ) async throws {
    let clock = ContinuousClock()
    let end = clock.now.advanced(by: deadline)
    while !(await condition()) {
      if clock.now >= end { throw Problem("Timed out waiting for \(what).") }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  private func waitFinished(_ loop: AgentLoop) async throws {
    let clock = ContinuousClock()
    let end = clock.now.advanced(by: .seconds(6))
    while true {
      switch loop.state {
      case .finished:
        return
      case .stopped(let reason):
        throw Problem("Stopped early: \(reason)")
      default:
        if clock.now >= end {
          throw Problem("Timed out waiting for the task to finish: \(loop.state)")
        }
        try await Task.sleep(for: .milliseconds(2))
      }
    }
  }

  private func waitStopped(_ loop: AgentLoop) async throws {
    let clock = ContinuousClock()
    let end = clock.now.advanced(by: .seconds(6))
    while true {
      if case .stopped = loop.state { return }
      if case .finished = loop.state { return }
      if clock.now >= end { throw Problem("Timed out waiting for the task to stop.") }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  func paceAndGeometry() {
    expect(ControlPace.from(raw: nil) == .balanced)
    expect(ControlPace.from(raw: "careful") == .careful)
    expect(ControlPace.from(raw: "warp") == .balanced)
    expect(ControlPace.careful.keyDelayMilliseconds > ControlPace.balanced.keyDelayMilliseconds)
    expect(ControlPace.balanced.keyDelayMilliseconds > ControlPace.fast.keyDelayMilliseconds)
    expect(ControlPace.careful.postClickMilliseconds > ControlPace.fast.postClickMilliseconds)
    expect(ControlPace.fast.scrollFraction > ControlPace.careful.scrollFraction)
    expect(ControlPace.careful.keyDelay == .milliseconds(36))
    expect(ControlPace.fast.postClickDelay == .zero)

    let rect = ControlRect(x: 100, y: 200, width: 800, height: 600)
    expect(rect.center == ControlPoint(x: 500, y: 500))
    expect(rect.contains(ControlPoint(x: 100, y: 200)))
    expect(!rect.contains(ControlPoint(x: 99, y: 200)))
    expect(!ControlRect(x: 0, y: 0, width: 0, height: 10).isUsable)
    expect(rect.insetBy(10) == ControlRect(x: 110, y: 210, width: 780, height: 580))
    expect(ControlRect(x: 0, y: 0, width: 10, height: 10).union(
      ControlRect(x: 20, y: 30, width: 10, height: 10)) == ControlRect(x: 0, y: 0, width: 30, height: 40))

    expect(
      ControlGeometry.cocoaPoint(
        fromDisplay: ControlPoint(x: 50, y: 30), primaryHeight: 1080)
        == ControlPoint(x: 50, y: 1050))
    let above = ControlGeometry.cocoaRect(
      fromDisplay: ControlRect(x: -40, y: -900, width: 300, height: 200), primaryHeight: 1080)
    expect(above == ControlRect(x: -40, y: 1780, width: 300, height: 200))
    let overlay = ControlGeometry.overlayPoint(
      fromDisplay: ControlPoint(x: 120, y: 40), overlayDisplayOrigin: ControlPoint(x: 100, y: -200))
    expect(overlay == ControlPoint(x: 20, y: 240))
    let overlayRect = ControlGeometry.overlayRect(
      fromDisplay: ControlRect(x: 120, y: 40, width: 50, height: 20),
      overlayDisplayOrigin: ControlPoint(x: 100, y: -200))
    expect(overlayRect == ControlRect(x: 20, y: 240, width: 50, height: 20))

    let cells = ControlGrid.cells(in: rect)
    expect(cells.count == 48)
    expect(cells.first?.label == "A1")
    expect(cells.last?.label == "H6")
    expect(cells.last?.frame.maxX == rect.maxX)
    expect(ControlGrid.cell(named: " b3 ", in: rect)?.label == "B3")
    expect(ControlGrid.cell(named: "Z9", in: rect) == nil)
    if let b3 = ControlGrid.cell(named: "B3", in: rect) {
      expect(ControlGrid.cell(at: b3.center, in: rect)?.label == "B3")
    } else {
      expect(false)
    }
    expect(ControlGrid.cell(at: ControlPoint(x: 0, y: 0), in: rect) == nil)
    expect(ControlGrid.cells(in: ControlRect(x: 0, y: 0, width: 0, height: 0)).isEmpty)
    expect(ControlGrid.isValidLabel("H6"))
    expect(!ControlGrid.isValidLabel("M1"))
    expect(!ControlGrid.isValidLabel("A0"))

    // Multi-monitor: a grid spans a window that straddles or lives on another display.
    let left = ControlRect(x: -1440, y: 0, width: 1440, height: 900)
    let right = ControlRect(x: 0, y: 0, width: 1920, height: 1080)
    let both = left.union(right)
    expect(both == ControlRect(x: -1440, y: 0, width: 3360, height: 1080))
    let wide = ControlGrid.cells(in: both, columns: 8, rows: 6)
    expect(wide.count == 48)
    expect(wide.allSatisfy { both.contains($0.center) })
    expect(wide.map(\.label) == ControlGrid.cells(in: both).map(\.label))
    expect(ControlGrid.cell(at: ControlPoint(x: -1430, y: 10), in: both)?.label == "A1")
  }

  func numberingAndExplanations() {
    let targets = [
      ControlTarget(
        id: 1, kind: .field, label: "Search",
        frame: ControlRect(x: 0, y: 0, width: 200, height: 30)),
      ControlTarget(
        id: 2, kind: .button, label: "",
        frame: ControlRect(x: 0, y: 40, width: 80, height: 30)),
      ControlTarget(id: 3, kind: .button, label: "No frame", frame: nil),
      ControlTarget(
        id: 4, kind: .button, label: "Off", isEnabled: false,
        frame: ControlRect(x: 0, y: 80, width: 80, height: 30)),
      ControlTarget(
        id: 5, kind: .field, label: "Password", isSecure: true,
        frame: ControlRect(x: 0, y: 120, width: 200, height: 30)),
    ]
    let numbered = ControlNumbering.numbered(targets)
    expect(numbered.map(\.number) == [1, 2, 3])
    expect(numbered.map(\.target.id) == [1, 2, 5])
    expect(numbered[0].spokenLabel == "1. Text field “Search”")
    expect(numbered[2].spokenLabel == "3. Text field “Password”")

    expect(
      ElementExplainer.explain(targets[0], number: 1)
        == "1. text field “Search”: typing puts text into this field.")
    expect(
      ElementExplainer.explain(targets[1], number: 2)
        == "2. button with no name: presses this button.")
    expect(
      ElementExplainer.explain(targets[3], number: 4)
        == "4. button “Off”: unavailable right now.")
    let secure = ElementExplainer.explain(targets[4], number: 3)
    expect(secure.contains("password field, off limits"))
    expect(!secure.contains("s3cr3t"))
    let secureInput = ElementExplainer.explain(targets[0], number: 1, secureInput: true)
    expect(secureInput.contains("secure keyboard entry is on"))

    let link = PointerTarget(
      app: "Brave Browser", bundleID: "com.brave.browser", pid: 42, role: "AXLink",
      label: "Example result", isSecure: false, isText: false,
      frame: ControlRect(x: 10, y: 20, width: 100, height: 20), isBlockedApp: false)
    expect(
      ElementExplainer.explain(link)
        == "link “Example result” in Brave Browser: opens this link.")
    let blocked = PointerTarget(
      app: "Terminal", bundleID: nil, pid: 43, role: "AXTextArea", label: "", isSecure: false,
      isText: true, frame: nil, isBlockedApp: true)
    expect(ElementExplainer.explain(blocked).contains("Terminal is off limits"))
    let secretPointer = PointerTarget(
      app: "Brave Browser", bundleID: nil, pid: 42, role: "AXSecureTextField", label: "Password",
      isSecure: true, isText: true, frame: nil, isBlockedApp: false)
    expect(ElementExplainer.explain(secretPointer).contains("password field, off limits"))
    expect(ElementExplainer.kindWords("AXPopUpButton") == "Menu")
    expect(ElementExplainer.kindWords(.checkbox) == "Checkbox")

    // Only the first 99 usable, enabled controls are numbered.
    let many = (1...120).map { index in
      ControlTarget(
        id: index, kind: .button, label: "Button \(index)",
        frame: ControlRect(x: 0, y: Double(index), width: 40, height: 20))
    }
    let capped = ControlNumbering.numbered(many)
    expect(capped.count == 99)
    expect(capped.last?.number == 99)
    expect(capped.last?.target.id == 99)
  }

  func dwellEngine() {
    var engine = DwellClickEngine()
    let config = DwellClickEngine.Configuration(duration: 1.0, movementTolerance: 10)
    let point = ControlPoint(x: 100, y: 100)

    let start = engine.update(
      point: point, targetID: "a", now: 0, enabled: true, configuration: config)
    expect(start?.kind == .started)
    expect(engine.isHovering)
    let half = engine.update(
      point: ControlPoint(x: 103, y: 102), targetID: "a", now: 0.5, enabled: true,
      configuration: config)
    expect(half == nil)
    expect(abs(engine.progress - 0.5) < 0.001)
    let fired = engine.update(
      point: point, targetID: "a", now: 1.0, enabled: true, configuration: config)
    expect(fired?.kind == .fired)
    expect(engine.didFire)
    expect(engine.progress == 1)
    let again = engine.update(
      point: point, targetID: "a", now: 2.5, enabled: true, configuration: config)
    expect(again == nil)

    // Leaving the movement tolerance cancels and restarts the timer at the new spot.
    let moved = engine.update(
      point: ControlPoint(x: 140, y: 100), targetID: "a", now: 2.6, enabled: true,
      configuration: config)
    expect(moved?.kind == .cancelled)
    expect(!engine.didFire)
    expect(engine.progress == 0)
    let restarted = engine.update(
      point: ControlPoint(x: 140, y: 100), targetID: "a", now: 2.7, enabled: true,
      configuration: config)
    expect(restarted == nil)
    expect(abs(engine.progress - 0.1) < 0.001)
    let firedAgain = engine.update(
      point: ControlPoint(x: 141, y: 100), targetID: "a", now: 3.7, enabled: true,
      configuration: config)
    expect(firedAgain?.kind == .fired)

    // Disabling or removing the target cancels an active hover.
    var second = DwellClickEngine()
    _ = second.update(
      point: point, targetID: "b", now: 0, enabled: true, configuration: config)
    let disabled = second.update(
      point: point, targetID: "b", now: 0.4, enabled: false, configuration: config)
    expect(disabled?.kind == .cancelled)
    expect(!second.isHovering)
    expect(
      second.update(point: point, targetID: nil, now: 0.5, enabled: true, configuration: config)
        == nil)
    _ = second.update(
      point: point, targetID: "b", now: 1.0, enabled: true, configuration: config)
    let idle = second.update(
      point: point, targetID: nil, now: 1.1, enabled: true, configuration: config)
    expect(idle?.kind == .cancelled)

    // A different target starts fresh instead of inheriting progress.
    var third = DwellClickEngine()
    _ = third.update(point: point, targetID: "b", now: 0, enabled: true, configuration: config)
    _ = third.update(
      point: point, targetID: "b", now: 0.8, enabled: true, configuration: config)
    let changed = third.update(
      point: point, targetID: "c", now: 1.0, enabled: true, configuration: config)
    expect(changed?.kind == .started)
    expect(third.targetID == "c")
    expect(third.progress == 0)
    expect(DwellClickEngine.Configuration(duration: 0.01, movementTolerance: 0).duration == 0.2)
    expect(DwellClickEngine.Configuration(duration: 1, movementTolerance: -5).movementTolerance == 2)
  }

  func voiceControlParsing() {
    expect(VoiceControlCommand.parse("Show numbers") == .showNumbers)
    expect(VoiceControlCommand.parse("show numbered elements.") == .showNumbers)
    expect(VoiceControlCommand.parse("hide grid") == .hideGrid)
    expect(VoiceControlCommand.parse("click 3") == .clickNumber(3))
    expect(VoiceControlCommand.parse("choose number 12") == .clickNumber(12))
    expect(VoiceControlCommand.parse("tap b3") == .clickGrid("B3"))
    expect(VoiceControlCommand.parse("click cell c4") == .clickGrid("C4"))
    expect(VoiceControlCommand.parse("pause") == .pause)
    expect(VoiceControlCommand.parse("resume") == .resume)
    expect(VoiceControlCommand.parse("stop") == .stop)
    expect(VoiceControlCommand.parse("undo last step") == .undo)
    expect(VoiceControlCommand.parse("take over mouse") == .takeOverMouse)
    expect(VoiceControlCommand.parse("hand back control") == .handBackMouse)
    expect(VoiceControlCommand.parse("explain 4") == .explainNumber(4))
    expect(VoiceControlCommand.parse("what is 4") == .explainNumber(4))
    expect(VoiceControlCommand.parse("explain pointer") == .explainThis)
    expect(VoiceControlCommand.parse("scroll left") == .scroll("left"))
    expect(VoiceControlCommand.parse("next window") == .nextWindow)
    expect(VoiceControlCommand.parse("previous window") == .previousWindow)
    expect(VoiceControlCommand.parse("minimize window") == .minimizeWindow)
    expect(VoiceControlCommand.parse("maximize window") == .zoomWindow)
    expect(VoiceControlCommand.parse("click 0") == nil)
    expect(VoiceControlCommand.parse("click 100") == nil)
    expect(VoiceControlCommand.parse("click z9") == nil)
    expect(VoiceControlCommand.parse("run rm -rf /") == nil)
    expect(VoiceControlCommand.parse("open Terminal") == nil)
    expect(VoiceControlCommand.parse("") == nil)
  }

  func guardedGesturePolicy() {
    let screen = ScreenState(
      app: "Notes", window: "Notes",
      lines: [
        .control(ScreenControl(id: 1, kind: .button, label: "Save")), .text("Note"),
      ])
    let frame = ControlRect(x: 10, y: 10, width: 100, height: 30)
    let at = frame.center
    let save = PointerTarget(
      app: "Notes", bundleID: "com.apple.Notes", pid: 77, role: "AXButton", label: "Save",
      isSecure: false, isText: false, frame: frame, isBlockedApp: false)

    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .click(at: at, target: save), on: screen, goal: "Click Save", granted: ["Notes"],
          approvals: Approvals(pointer: true), pointerArmed: false)))
    expect(
      isAllow(
        AgentPolicy.judgeGesture(
          .click(at: at, target: save), on: screen, goal: "Click Save", granted: ["Notes"],
          approvals: Approvals(), pointerArmed: true)))
    expect(
      isAllow(
        AgentPolicy.judgeGesture(
          .dwell(at: at, target: save), on: screen, goal: "Click Save", granted: ["Notes"],
          approvals: Approvals(), pointerArmed: true)))
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .click(at: ControlPoint(x: 300, y: 300), target: save), on: screen, goal: "Click Save",
          granted: ["Notes"], approvals: Approvals(pointer: true), pointerArmed: true)))
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .click(at: ControlPoint(x: .nan, y: 10), target: save), on: screen, goal: "Click Save",
          granted: ["Notes"], approvals: Approvals(pointer: true), pointerArmed: true)))

    let secure = PointerTarget(
      app: "Notes", bundleID: nil, pid: 77, role: "AXTextField", label: "Password",
      isSecure: true, isText: true, frame: frame, isBlockedApp: false)
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .dwell(at: at, target: secure), on: screen, goal: "Click", granted: ["Notes"],
          approvals: Approvals(pointer: true), pointerArmed: true)))
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .click(at: at, target: nil), on: screen, goal: "Click", granted: ["Notes"],
          approvals: Approvals(pointer: true), pointerArmed: false)))
    expect(
      isConfirm(
        AgentPolicy.judgeGesture(
          .click(at: at, target: nil), on: screen, goal: "Click", granted: ["Notes"],
          approvals: Approvals(), pointerArmed: true)))

    // Blocked apps are refused even when armed and pointer questions are off.
    let terminal = ScreenState(app: "Terminal", window: "Terminal", lines: [])
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .click(at: at, target: save), on: terminal, goal: "Click Save", granted: ["Notes"],
          approvals: Approvals(pointer: true), pointerArmed: true)))
    let blocked = PointerTarget(
      app: "Terminal", bundleID: nil, pid: 78, role: "AXButton", label: "Run", isSecure: false,
      isText: false, frame: frame, isBlockedApp: true)
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .click(at: at, target: blocked), on: screen, goal: "Click",
          granted: ["Terminal", "Notes"], approvals: Approvals(pointer: true), pointerArmed: true)))

    // Unnamed controls and drags ask unless pointer questions are off.
    let unnamed = PointerTarget(
      app: "Notes", bundleID: nil, pid: 77, role: "AXGroup", label: "", isSecure: false,
      isText: false, frame: frame, isBlockedApp: false)
    expect(
      isConfirm(
        AgentPolicy.judgeGesture(
          .click(at: at, target: unnamed), on: screen, goal: "Click", granted: ["Notes"],
          approvals: Approvals(), pointerArmed: true)))
    expect(
      isAllow(
        AgentPolicy.judgeGesture(
          .click(at: at, target: unnamed), on: screen, goal: "Click", granted: ["Notes"],
          approvals: Approvals(pointer: true), pointerArmed: true)))
    let trashFrame = ControlRect(x: 200, y: 10, width: 80, height: 30)
    let trash = PointerTarget(
      app: "Notes", bundleID: "com.apple.Notes", pid: 77, role: "AXButton", label: "Trash",
      isSecure: false, isText: false, frame: trashFrame, isBlockedApp: false)
    expect(
      isConfirm(
        AgentPolicy.judgeGesture(
          .drag(from: at, to: trashFrame.center, source: save, destination: trash), on: screen,
          goal: "Drag", granted: ["Notes"], approvals: Approvals(), pointerArmed: true)))
    expect(
      isAllow(
        AgentPolicy.judgeGesture(
          .drag(from: at, to: trashFrame.center, source: save, destination: trash), on: screen,
          goal: "Drag", granted: ["Notes"], approvals: Approvals(pointer: true), pointerArmed: true)))
    let mail = PointerTarget(
      app: "Mail", bundleID: "com.apple.mail", pid: 79, role: "AXButton", label: "Inbox",
      isSecure: false, isText: false, frame: trashFrame, isBlockedApp: false)
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .drag(from: at, to: trashFrame.center, source: save, destination: mail), on: screen,
          goal: "Drag", granted: ["Notes", "Mail"], approvals: Approvals(pointer: true),
          pointerArmed: true)))
    expect(
      isConfirm(
        AgentPolicy.judgeGesture(
          .click(at: at, target: save), on: screen, goal: "Click Save", granted: [],
          approvals: Approvals(pointer: true), pointerArmed: true)))
    expect(
      isRefuse(
        AgentPolicy.judgeGesture(
          .drag(from: at, to: trashFrame.center, source: save, destination: trash), on: screen,
          goal: "Drag", granted: ["Notes"], approvals: Approvals(pointer: true), pointerArmed: false)))

    // Approvals stay compatible with existing initializers.
    expect(!Approvals().everyday)
    expect(Approvals().serious)
    expect(!Approvals().pointer)
    expect(Approvals.all.everyday && Approvals.all.serious && !Approvals.all.pointer)
    expect(Approvals(everyday: true, serious: true) == Approvals.all)
  }

  func pauseResumeHoldsStep() async throws {
    let world = ControlTestWorld()
    let brain = ControlTestBrain(
      [
        #"{"do":"open","app":"Mail"}"#,
        #"{"do":"answer","text":"All done."}"#,
      ], delay: .milliseconds(120))
    let loop = AgentLoop(world: world)
    loop.start(goal: "Open Mail", granted: ["Mail"], brain: brain)
    try await wait("brain started") { await brain.calls == 1 }
    expect(loop.pause())
    expect(loop.isPaused)
    expect(!loop.pause())
    expect(loop.state == .thinking)
    try await Task.sleep(for: .milliseconds(220))
    // The provider reply returned, but the action is held until resume.
    let calls = await brain.calls
    expect(calls == 1)
    expect(world.performed.isEmpty)
    expect(loop.isPaused)
    expect(loop.resume())
    expect(!loop.isPaused)
    try await waitFinished(loop)
    expect(loop.state == .finished("All done."))
    expect(world.performed == [.open("Mail")])
    let prompts = await brain.prompts
    expect(prompts.count == 2)
    expect(!prompts[1].contains("USER STEERED"))
    expect(loop.pendingSteering.isEmpty)
  }

  func steeringWhilePausedRedecides() async throws {
    let world = ControlTestWorld()
    let brain = ControlTestBrain(
      [
        #"{"do":"open","app":"Mail"}"#,
        #"{"do":"open","app":"Notes"}"#,
        #"{"do":"answer","text":"Kept in Notes."}"#,
      ], delay: .milliseconds(120))
    let loop = AgentLoop(world: world)
    loop.start(goal: "Open Mail", granted: ["Mail", "Notes"], brain: brain)
    try await wait("brain started") { await brain.calls == 1 }
    expect(loop.pause())
    try await Task.sleep(for: .milliseconds(220))
    expect(world.performed.isEmpty)
    // Steering applies before the held step, so the model decides again.
    expect(loop.steer("Actually keep it in Notes."))
    expect(loop.pendingSteering.count == 1)
    expect(loop.resume())
    try await waitFinished(loop)
    expect(loop.state == .finished("Kept in Notes."))
    expect(world.performed == [.open("Notes")])
    let prompts = await brain.prompts
    expect(prompts.count == 3)
    expect(prompts[1].contains("Live user instruction: Actually keep it in Notes."))
    expect(prompts[1].contains("USER STEERED: Actually keep it in Notes."))
    expect(loop.pendingSteering.isEmpty)
  }

  func steeringDropsStaleBatch() async throws {
    let world = ControlTestWorld()
    world.holdFirstPerform = true
    let brain = ControlTestBrain([
      #"{"steps":[{"do":"type","id":1,"text":"updated"},{"do":"press","key":"tab"}]}"#,
      #"{"do":"answer","text":"Stopped after steering."}"#,
    ])
    let loop = AgentLoop(world: world)
    loop.start(goal: "Update the note", granted: ["Notes"], brain: brain)
    try await wait("first step running") { world.performed.count == 1 }
    expect(loop.steer("Do not press Tab."))
    try await waitFinished(loop)
    expect(world.performed == [.type(id: 1, text: "updated", submit: false)])
    let prompts = await brain.prompts
    expect(prompts.count == 2)
    expect(prompts[1].contains("Do not press Tab."))
    expect(loop.pendingSteering.isEmpty)
  }

  func steeringWhileConfirmingDoesNotApprove() async throws {
    let world = ControlTestWorld()
    let brain = ControlTestBrain([
      #"{"do":"click","id":4}"#,
      #"{"do":"answer","text":"Left it alone."}"#,
    ])
    let loop = AgentLoop(world: world)
    loop.start(goal: "Remove the note", granted: ["Notes"], brain: brain)
    try await wait("confirming delete click") {
      if case .confirming = loop.state { return true }
      return false
    }
    expect(loop.steer("Never mind the note."))
    expect(loop.pendingSteering.count == 1)
    guard case .confirming = loop.state else { return expect(false) }
    loop.respond(true)
    try await waitFinished(loop)
    // Steering applied before the approved step ran, so the click was held back.
    expect(world.performed.isEmpty)
    expect(loop.state == .finished("Left it alone."))
    let prompts = await brain.prompts
    expect(prompts.count == 2)
    expect(prompts[1].contains("Never mind the note."))
    expect(prompts[1].contains("Held back, because you steered: Click “Delete”"))
  }

  func stopWhilePausedReleasesGate() async throws {
    let world = ControlTestWorld()
    let brain = ControlTestBrain(
      [#"{"do":"open","app":"Mail"}"#], delay: .milliseconds(80))
    let loop = AgentLoop(world: world)
    loop.start(goal: "Open Mail", granted: ["Mail"], brain: brain)
    try await wait("brain started") { await brain.calls == 1 }
    expect(loop.pause())
    try await Task.sleep(for: .milliseconds(160))
    expect(loop.state == .thinking)
    expect(world.performed.isEmpty)
    loop.stop("Stopped while paused")
    expect(loop.state == .stopped("Stopped while paused"))
    expect(!loop.isPaused)
    expect(!loop.resume())
    loop.steer("Ignored after stop.")
    try await Task.sleep(for: .milliseconds(60))
    expect(world.performed.isEmpty)
    expect(loop.state == .stopped("Stopped while paused"))
    expect(loop.pendingSteering.isEmpty)
  }

  func undoReversibleSteps() async throws {
    let world = ControlTestWorld()
    let brain = ControlTestBrain([
      #"{"do":"type","id":1,"text":"updated"}"#,
      #"{"do":"answer","text":"Updated."}"#,
    ])
    let loop = AgentLoop(world: world)
    loop.start(goal: "Update the note", granted: ["Notes"], brain: brain)
    try await waitFinished(loop)
    expect(world.body == "updated")
    expect(loop.canUndo)
    expect(loop.undoStack.count == 1)
    expect(loop.nextUndoSummary == "Undo typing in “Note body”")
    let result = await loop.undoLast()
    expect(result == .undone("Restored “Note body” to its previous text."))
    expect(world.body == "draft")
    expect(!loop.canUndo)
    expect(world.performed.last == .type(id: 1, text: "draft", submit: false))
    let empty = await loop.undoLast()
    expect(empty == .nothingToUndo)

    // Refuses when the field changed after Windwake typed into it.
    let secondWorld = ControlTestWorld()
    let secondBrain = ControlTestBrain([
      #"{"do":"type","id":1,"text":"updated"}"#,
      #"{"do":"answer","text":"Updated."}"#,
    ])
    let secondLoop = AgentLoop(world: secondWorld)
    secondLoop.start(goal: "Update the note", granted: ["Notes"], brain: secondBrain)
    try await waitFinished(secondLoop)
    secondWorld.body = "changed by hand"
    let refused = await secondLoop.undoLast()
    expect(refused == .refused("The text in that field changed since Windwake typed it."))
    expect(secondLoop.canUndo)

    // Scrolls undo in the opposite direction.
    let scrollWorld = ControlTestWorld()
    let scrollBrain = ControlTestBrain([
      #"{"do":"scroll","direction":"down"}"#,
      #"{"do":"answer","text":"Scrolled."}"#,
    ])
    let scrollLoop = AgentLoop(world: scrollWorld)
    scrollLoop.start(goal: "Scroll the note", granted: ["Notes"], brain: scrollBrain)
    try await waitFinished(scrollLoop)
    expect(scrollWorld.scrolls == 1)
    let undoneScroll = await scrollLoop.undoLast()
    expect(undoneScroll == .undone("Scrolled up to undo."))
    expect(scrollWorld.scrolls == 0)
  }

  func observationRecovery() async throws {
    let world = ControlTestWorld()
    world.observeFailures = 1
    let brain = ControlTestBrain([#"{"do":"answer","text":"Recovered."}"#])
    let loop = AgentLoop(world: world)
    loop.start(goal: "Recover a read", granted: ["Notes"], brain: brain)
    try await waitFinished(loop)
    expect(loop.state == .finished("Recovered."))

    let failedWorld = ControlTestWorld()
    failedWorld.observeFailures = 5
    let failedBrain = ControlTestBrain([#"{"do":"answer","text":"Never."}"#])
    let failedLoop = AgentLoop(world: failedWorld)
    failedLoop.start(goal: "Fail reading", granted: ["Notes"], brain: failedBrain)
    try await waitStopped(failedLoop)
    expect(failedLoop.state == .stopped("Temporary read failure."))
    expect(failedWorld.performed.isEmpty)
  }

  func newTaskClearsControlState() async throws {
    let world = ControlTestWorld()
    let firstBrain = ControlTestBrain([
      #"{"do":"type","id":1,"text":"updated"}"#,
      #"{"do":"answer","text":"First done."}"#,
    ])
    let secondBrain = ControlTestBrain([#"{"do":"answer","text":"Second done."}"#])
    let loop = AgentLoop(world: world)
    loop.start(goal: "First task", granted: ["Notes"], brain: firstBrain)
    try await waitFinished(loop)
    expect(loop.canUndo)
    loop.start(goal: "Second task", granted: ["Notes"], brain: secondBrain)
    try await waitFinished(loop)
    expect(loop.state == .finished("Second done."))
    expect(!loop.canUndo)
    expect(loop.pendingSteering.isEmpty)
    expect(!loop.isPaused)
    loop.clear()
    expect(loop.state == .idle)
    expect(!loop.canUndo)
  }

  func fileDropPolicy() {
    let sourceFrame = ControlRect(x: 40, y: 40, width: 120, height: 24)
    let destinationFrame = ControlRect(x: 430, y: 70, width: 140, height: 24)
    let sourceWindow = ControlWindowIdentity(
      app: "Finder", bundleID: "com.apple.finder", pid: 91, title: "Desktop",
      frame: ControlRect(x: 0, y: 0, width: 400, height: 400))
    let destinationWindow = ControlWindowIdentity(
      app: "Finder", bundleID: "com.apple.finder", pid: 91, title: "Archive",
      frame: ControlRect(x: 410, y: 0, width: 400, height: 400))

    func endpoint(
      frame: ControlRect, role: String, label: String, window: ControlWindowIdentity,
      app: String = "Finder", pid: Int32 = 91, secure: Bool = false, text: Bool = false,
      blocked: Bool = false, matches: Int = 1
    ) -> ControlFileDropTarget {
      let pointer = PointerTarget(
        app: app, bundleID: window.bundleID, pid: pid, role: role, label: label,
        isSecure: secure, isText: text, frame: frame, isBlockedApp: blocked)
      return ControlFileDropTarget(
        point: frame.center, target: pointer, window: window, matchCount: matches)
    }

    let sourceTarget = endpoint(
      frame: sourceFrame, role: "AXImage", label: "report.txt", window: sourceWindow)
    let destinationTarget = endpoint(
      frame: destinationFrame, role: "AXImage", label: "Archive", window: destinationWindow)

    func makeDrop(
      _ source: ControlFileDropTarget, _ destination: ControlFileDropTarget,
      sourceFile: String = "/Users/tester/Desktop/report.txt",
      destinationFolder: String = "/Users/tester/Documents/Archive",
      operation: ControlFileDropOperation = .move
    ) -> ControlFileDrop {
      ControlFileDrop(
        sourceFile: ControlFileReference(url: URL(fileURLWithPath: sourceFile)),
        destinationFolder: ControlFileReference(url: URL(fileURLWithPath: destinationFolder)),
        source: source, destination: destination, operation: operation)
    }
    func judge(
      _ drop: ControlFileDrop, granted: Set<String> = ["Finder"], armed: Bool = true
    ) -> AgentPolicy.Verdict {
      AgentPolicy.judgeFileDrop(
        drop, granted: granted, pointerArmed: armed, home: "/Users/tester")
    }
    func reason(_ verdict: AgentPolicy.Verdict) -> String {
      if case .refuse(let text) = verdict { return text }
      return ""
    }

    // A valid move across two allowed Finder windows is always confirmed with explicit paths.
    let valid = makeDrop(sourceTarget, destinationTarget)
    let validVerdict = judge(valid)
    expect(isConfirm(validVerdict))
    if case .confirm(let prompt) = validVerdict {
      expect(prompt.contains("Move “report.txt”"))
      expect(prompt.contains("/Users/tester/Desktop/report.txt"))
      expect(prompt.contains("/Users/tester/Documents/Archive"))
      expect(prompt.contains("This changes files on disk."))
    } else {
      expect(false)
    }
    let copyVerdict = judge(
      makeDrop(sourceTarget, destinationTarget, operation: .copy))
    expect(isConfirm(copyVerdict))
    if case .confirm(let prompt) = copyVerdict {
      expect(prompt.contains("Copy “report.txt”"))
    } else {
      expect(false)
    }

    // Armed pointer control, allowed apps and explicit unique targets are required.
    expect(isRefuse(judge(valid, armed: false)))
    expect(isRefuse(judge(valid, granted: [])))
    expect(
      reason(judge(makeDrop(sourceTarget, destinationTarget, destinationFolder: "/tmp/report")))
        .contains("trusted"))
    expect(
      isRefuse(judge(makeDrop(
        sourceTarget, destinationTarget,
        sourceFile: "/Users/tester/Desktop/.ssh/id_rsa"))))
    expect(
      isRefuse(judge(makeDrop(
        sourceTarget, destinationTarget,
        sourceFile: "/Users/tester/Desktop/private.pem"))))
    expect(
      isRefuse(judge(makeDrop(sourceTarget, destinationTarget,
        destinationFolder: "/Users/tester/Library/Archive"))))
    expect(
      isRefuse(judge(makeDrop(
        sourceTarget, destinationTarget,
        sourceFile: "/Users/tester/Documents/Archive/report.txt"))))
    expect(
      reason(judge(makeDrop(sourceTarget, destinationTarget,
        sourceFile: "/Users/tester/Documents/Archive/report.txt")))
        .contains("already in that folder"))

    // Ambiguous, sensitive, text/secure, wrong-role and mismatched targets are refused.
    let ambiguousSource = endpoint(
      frame: sourceFrame, role: "AXImage", label: "report.txt", window: sourceWindow, matches: 2)
    expect(isRefuse(judge(makeDrop(ambiguousSource, destinationTarget))))
    expect(reason(judge(makeDrop(ambiguousSource, destinationTarget))).contains("ambiguous"))
    let secureSource = endpoint(
      frame: sourceFrame, role: "AXSecureTextField", label: "report.txt", window: sourceWindow,
      secure: true, text: true)
    expect(isRefuse(judge(makeDrop(secureSource, destinationTarget))))
    let textSource = endpoint(
      frame: sourceFrame, role: "AXTextField", label: "report.txt", window: sourceWindow,
      text: true)
    expect(isRefuse(judge(makeDrop(textSource, destinationTarget))))
    let wrongRoleSource = endpoint(
      frame: sourceFrame, role: "AXButton", label: "report.txt", window: sourceWindow)
    expect(isRefuse(judge(makeDrop(wrongRoleSource, destinationTarget))))
    let wrongRoleDestination = endpoint(
      frame: destinationFrame, role: "AXButton", label: "Archive", window: destinationWindow)
    expect(isRefuse(judge(makeDrop(sourceTarget, wrongRoleDestination))))
    let wrongLabelSource = endpoint(
      frame: sourceFrame, role: "AXImage", label: "other.txt", window: sourceWindow)
    expect(isRefuse(judge(makeDrop(wrongLabelSource, destinationTarget))))
    let wrongLabelDestination = endpoint(
      frame: destinationFrame, role: "AXImage", label: "Other", window: destinationWindow)
    expect(isRefuse(judge(makeDrop(sourceTarget, wrongLabelDestination))))
    let sensitiveWindow = ControlWindowIdentity(
      app: "Finder", bundleID: "com.apple.finder", pid: 91, title: "Passwords",
      frame: destinationWindow.frame)
    let sensitiveDestination = endpoint(
      frame: destinationFrame, role: "AXImage", label: "Archive", window: sensitiveWindow)
    expect(isRefuse(judge(makeDrop(sourceTarget, sensitiveDestination))))
    expect(reason(judge(makeDrop(sourceTarget, sensitiveDestination))).contains("sensitive"))

    // Only allowed Finder windows may participate; blocked and excluded apps are refused.
    let terminalWindow = ControlWindowIdentity(
      app: "Terminal", bundleID: "com.apple.Terminal", pid: 92, title: "Desktop",
      frame: sourceWindow.frame, isBlockedApp: true)
    let terminalTarget = endpoint(
      frame: sourceFrame, role: "AXImage", label: "report.txt", window: terminalWindow,
      app: "Terminal", pid: 92, blocked: true)
    expect(isRefuse(judge(makeDrop(terminalTarget, destinationTarget))))
    let mailWindow = ControlWindowIdentity(
      app: "Mail", bundleID: "com.apple.mail", pid: 93, title: "Inbox",
      frame: sourceWindow.frame)
    let mailTarget = endpoint(
      frame: sourceFrame, role: "AXImage", label: "report.txt", window: mailWindow,
      app: "Mail", pid: 93)
    expect(isRefuse(judge(makeDrop(mailTarget, destinationTarget), granted: ["Mail", "Finder"])))
    expect(reason(judge(makeDrop(mailTarget, destinationTarget))).contains("Finder"))

    // Choosing the same point for source and destination is not a drop.
    let sameDestination = endpoint(
      frame: sourceFrame, role: "AXImage", label: "report.txt", window: sourceWindow)
    expect(isRefuse(judge(makeDrop(
      sourceTarget, sameDestination,
      destinationFolder: "/Users/tester/Documents/report.txt"))))

    // Pure path and cancellation helpers.
    expect(ControlFilePolicy.normalizedPath("../report.txt") == nil)
    expect(ControlFilePolicy.normalizedPath("relative/report.txt") == nil)
    expect(ControlFilePolicy.normalizedPath("/Users/tester/Desktop/../secret") == nil)
    expect(
      ControlFilePolicy.isTrustedPath(
        "/Users/tester/Documents/report.txt", home: "/Users/tester"))
    expect(
      !ControlFilePolicy.isTrustedPath(
        "/Users/tester/Library/report.txt", home: "/Users/tester"))
    expect(
      !ControlFilePolicy.isTrustedPath(
        "/Users/tester/Desktop/.ssh/id_rsa", home: "/Users/tester"))
    var gate = ControlFileDropGate()
    let first = gate.begin()
    expect(gate.isCurrent(first))
    gate.cancel()
    expect(!gate.isCurrent(first))
    let second = gate.begin()
    expect(gate.isCurrent(second))
    let third = gate.begin()
    expect(gate.isCurrent(third))
    expect(!gate.isCurrent(second))
    expect(ControlFilePolicy.isSensitiveText("Password manager"))
    expect(!ControlFilePolicy.isSensitiveText("Project archive"))
  }

  func checkboxAndWindowUndo() async throws {
    let world = ControlTestWorld()
    let brain = ControlTestBrain([
      #"{"do":"click","id":3}"#,
      #"{"do":"answer","text":"Pinned."}"#,
    ])
    let loop = AgentLoop(world: world)
    loop.start(goal: "Pin the note", granted: ["Notes"], brain: brain)
    try await waitFinished(loop)
    expect(world.checkbox == "1")
    expect(loop.canUndo)
    expect(loop.nextUndoSummary == "Undo checkbox “Pin note”")
    let undone = await loop.undoLast()
    expect(undone == .undone("Restored “Pin note” to off."))
    expect(world.checkbox == "0")
    expect(!loop.canUndo)
    expect(world.performed == [.click(3), .click(3)])

    // A checkbox changed again by hand is refused rather than toggled blindly.
    let changedWorld = ControlTestWorld()
    let changedBrain = ControlTestBrain([
      #"{"do":"click","id":3}"#,
      #"{"do":"answer","text":"Pinned."}"#,
    ])
    let changedLoop = AgentLoop(world: changedWorld)
    changedLoop.start(goal: "Pin the note", granted: ["Notes"], brain: changedBrain)
    try await waitFinished(changedLoop)
    changedWorld.checkbox = "0"
    let refused = await changedLoop.undoLast()
    expect(refused == .refused("The checkbox changed since Windwake toggled it."))
    expect(changedLoop.canUndo)

    // Duplicate checkbox labels are ambiguous, so no undo is claimed.
    let ambiguousWorld = ControlTestWorld()
    ambiguousWorld.duplicatePinCheckbox = true
    let ambiguousBrain = ControlTestBrain([
      #"{"do":"click","id":3}"#,
      #"{"do":"answer","text":"Pinned."}"#,
    ])
    let ambiguousLoop = AgentLoop(world: ambiguousWorld)
    ambiguousLoop.start(goal: "Pin the note", granted: ["Notes"], brain: ambiguousBrain)
    try await waitFinished(ambiguousLoop)
    expect(ambiguousWorld.checkbox == "1")
    expect(!ambiguousLoop.canUndo)

    let before = ScreenControl(id: 3, kind: .checkbox, label: "Pin note", value: "0")
    let after = ScreenState(
      app: "Notes", window: "Notes",
      lines: [.control(ScreenControl(id: 3, kind: .checkbox, label: "Pin note", value: "1"))])
    let change = ControlUndoRules.checkboxChange(before: before, after: after)
    expect(change?.previous == .off && change?.current == .on)
    let secureBox = ScreenControl(
      id: 3, kind: .checkbox, label: "Pin note", value: "0", isSecure: true)
    expect(ControlUndoRules.checkboxChange(before: secureBox, after: after) == nil)
    expect(ControlUndoRules.checkboxMatches(label: "Pin note", state: .on, in: after)?.id == 3)
    expect(ControlUndoRules.checkboxMatches(label: "Pin note", state: .off, in: after) == nil)

    // Supported window state changes are recorded only when usable, and refusal keeps the entry.
    let snapshot = ControlWindowSnapshot(
      app: "Notes", bundleID: nil, pid: 77, title: "Notes",
      frame: ControlRect(x: 10, y: 20, width: 500, height: 400))
    let windowWorld = ControlTestWorld()
    let windowLoop = AgentLoop(world: windowWorld)
    let windowChange = ControlWindowUndo.restoreMinimized(snapshot)
    expect(windowLoop.recordWindowUndo(windowChange))
    expect(windowLoop.canUndo)
    expect(windowLoop.nextUndoSummary == "Undo minimizing “Notes” in Notes")
    let restored = await windowLoop.undoLast()
    expect(restored == .undone("Restored “Notes” in Notes."))
    expect(windowWorld.restoredWindowChanges == [windowChange])
    expect(!windowLoop.canUndo)
    expect(!windowLoop.recordWindowUndo(.switchBack(from: snapshot, to: snapshot)))

    let failWorld = ControlTestWorld()
    failWorld.failWindowUndo = true
    let failLoop = AgentLoop(world: failWorld)
    let resized = ControlWindowSnapshot(
      app: "Notes", bundleID: nil, pid: 77, title: "Notes",
      frame: ControlRect(x: 10, y: 20, width: 600, height: 400))
    let frameChange = ControlWindowUndo.restoreFrame(
      resized, previous: ControlRect(x: 10, y: 20, width: 500, height: 400))
    expect(failLoop.recordWindowUndo(frameChange))
    let failed = await failLoop.undoLast()
    expect(failed == .refused("Window restore failed."))
    expect(failLoop.canUndo)
    expect(frameChange.summary == "Undo resizing “Notes” in Notes")
  }

  func all() async throws {
    paceAndGeometry()
    numberingAndExplanations()
    dwellEngine()
    voiceControlParsing()
    guardedGesturePolicy()
    fileDropPolicy()
    try await pauseResumeHoldsStep()
    try await steeringWhilePausedRedecides()
    try await steeringDropsStaleBatch()
    try await steeringWhileConfirmingDoesNotApprove()
    try await stopWhilePausedReleasesGate()
    try await undoReversibleSteps()
    try await checkboxAndWindowUndo()
    try await observationRecovery()
    try await newTaskClearsControlState()
  }
}
