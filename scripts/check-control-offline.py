#!/usr/bin/env python3
"""Offline checks for the desktop control and accessibility roadmap.

Runs on Linux and macOS without Swift, AppKit, Accessibility, network access or live apps.
It statically verifies the safety invariants in the owned Swift files, checks that the
shared-file integration guide exists, and exercises a small Python mirror of the pure
geometry, grid, dwell, policy and command contracts. Real Swift behavior is covered by
Tests/OpenfallCoreTests/ControlTests.swift (registered by the integrator in main.swift).
"""

from __future__ import annotations

import math
import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent)

CORE_TYPES = "Sources/OpenfallCore/AgentTypes.swift"
CORE_POLICY = "Sources/OpenfallCore/AgentPolicy.swift"
CORE_APPROVALS = "Sources/OpenfallCore/Approvals.swift"
CORE_LOOP = "Sources/OpenfallCore/AgentLoop.swift"
WORLD = "Sources/Openfall/DesktopWorld.swift"
DESKTOP = "Sources/Openfall/Desktop.swift"
CONTROLLER = "Sources/Openfall/AgentController.swift"
OVERLAY = "Sources/Openfall/ControlOverlay.swift"
VIEWS = "Sources/Openfall/ControlViews.swift"
TESTS = "Tests/OpenfallCoreTests/ControlTests.swift"
DOCS = "docs/next-control.md"


def read(rel: str) -> str:
    path = ROOT / rel
    if not path.is_file():
        fail(f"Missing required file: {rel}")
    return path.read_text(encoding="utf-8")


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    sys.exit(1)


def require_tokens(rel: str, tokens: list[str], text: str | None = None) -> None:
    body = text if text is not None else read(rel)
    for token in tokens:
        if token not in body:
            fail(f"{rel}: missing required token: {token!r}")


def forbid_tokens(rel: str, tokens: list[str], text: str | None = None) -> None:
    body = text if text is not None else read(rel)
    for token in tokens:
        if token in body:
            fail(f"{rel}: forbidden token found: {token!r}")


def strip_comments_and_strings(source: str) -> str:
    """Removes Swift comments and string literals so token checks ignore prose and test JSON."""
    out: list[str] = []
    i = 0
    n = len(source)
    while i < n:
        ch = source[i]
        if ch == "/" and i + 1 < n and source[i + 1] == "/":
            i = source.find("\n", i)
            if i == -1:
                break
            out.append("\n")
            i += 1
            continue
        if ch == "/" and i + 1 < n and source[i + 1] == "*":
            depth = 1
            i += 2
            while i < n and depth:
                if source.startswith("/*", i):
                    depth += 1
                    i += 2
                elif source.startswith("*/", i):
                    depth -= 1
                    i += 2
                else:
                    i += 1
            continue
        if ch == "#":
            j = i
            while j < n and source[j] == "#":
                j += 1
            if j < n and source[j] == '"':
                hashes = j - i
                i = j + 1
                while i < n:
                    if source.startswith('"' + "#" * hashes, i):
                        i += 1 + hashes
                        break
                    i += 1
                continue
        if ch == '"':
            if source.startswith('"""', i):
                i += 3
                while i < n and not source.startswith('"""', i):
                    i += 1
                i += 3
                continue
            i += 1
            while i < n:
                if source[i] == "\\":
                    i += 2
                    continue
                if source[i] == '"':
                    i += 1
                    break
                if source[i] == "\n":
                    break
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def check_balanced_delimiters(rel: str) -> None:
    code = strip_comments_and_strings(read(rel))
    pairs = {")": "(", "]": "[", "}": "{"}
    stack: list[str] = []
    for ch in code:
        if ch in "([{":
            stack.append(ch)
        elif ch in ")]}":
            if not stack or stack.pop() != pairs[ch]:
                fail(f"{rel}: unbalanced delimiter {ch!r}")
    if stack:
        fail(f"{rel}: unclosed delimiters {''.join(stack)!r}")


def block_after(source: str, marker: str) -> str:
    start = source.index(marker)
    brace = source.index("{", start)
    depth = 0
    for i in range(brace, len(source)):
        if source[i] == "{":
            depth += 1
        elif source[i] == "}":
            depth -= 1
            if depth == 0:
                return source[brace + 1 : i]
    fail(f"Unclosed block after {marker!r}")


# ---------------------------------------------------------------------------
# Pure-spec mirrors (executed offline)
# ---------------------------------------------------------------------------


def cocoa_rect(rect: tuple[float, float, float, float], primary_height: float) -> tuple[float, float, float, float]:
    x, y, w, h = rect
    return (x, primary_height - (y + h), w, h)


def overlay_point(point: tuple[float, float], origin: tuple[float, float]) -> tuple[float, float]:
    return (point[0] - origin[0], point[1] - origin[1])


def rect_contains(rect: tuple[float, float, float, float], point: tuple[float, float]) -> bool:
    x, y, w, h = rect
    return x <= point[0] <= x + w and y <= point[1] <= y + h


def rect_union(a: tuple[float, float, float, float], b: tuple[float, float, float, float]) -> tuple[float, float, float, float]:
    left = min(a[0], b[0])
    top = min(a[1], b[1])
    right = max(a[0] + a[2], b[0] + b[2])
    bottom = max(a[1] + a[3], b[1] + b[3])
    return (left, top, right - left, bottom - top)


def grid_cells(rect: tuple[float, float, float, float], columns: int = 8, rows: int = 6) -> list[dict]:
    x, y, w, h = rect
    columns = max(1, min(columns, 12))
    rows = max(1, min(rows, 10))
    letters = "ABCDEFGHIJKL"
    cells = []
    for row in range(rows):
        top = y + h * row / rows
        bottom = y + h if row == rows - 1 else y + h * (row + 1) / rows
        for column in range(columns):
            left = x + w * column / columns
            right = x + w if column == columns - 1 else x + w * (column + 1) / columns
            cells.append({"label": f"{letters[column]}{row + 1}", "frame": (left, top, right - left, bottom - top)})
    return cells


def grid_cell_named(label: str, rect: tuple[float, float, float, float]) -> dict | None:
    wanted = "".join(c for c in label.upper() if c.isalnum())
    for cell in grid_cells(rect):
        if cell["label"] == wanted:
            return cell
    return None


def grid_valid_label(label: str) -> bool:
    text = "".join(c for c in label.upper() if c.isalnum())
    match = re.fullmatch(r"([A-L])(10|[1-9])", text)
    return match is not None


class Dwell:
    def __init__(self, duration: float = 1.2, tolerance: float = 14.0) -> None:
        self.duration = max(0.2, duration)
        self.tolerance = max(2.0, tolerance)
        self.reset()

    def reset(self) -> None:
        self.target = None
        self.anchor = None
        self.started = None
        self.progress = 0.0
        self.did_fire = False

    @property
    def hovering(self) -> bool:
        return self.started is not None

    def update(self, point: tuple[float, float], target: str | None, now: float, enabled: bool) -> str | None:
        if not enabled or not target:
            if self.started is None and self.target is None:
                return None
            self.reset()
            return "cancelled"
        if self.anchor is not None and self.started is not None and self.target == target:
            distance = math.hypot(point[0] - self.anchor[0], point[1] - self.anchor[1])
            if distance <= self.tolerance:
                elapsed = max(0.0, now - self.started)
                self.progress = min(1.0, elapsed / self.duration)
                if not self.did_fire and elapsed >= self.duration:
                    self.did_fire = True
                    self.progress = 1.0
                    return "fired"
                return None
            self.reset()
            self._start(target, point, now)
            return "cancelled"
        self.reset()
        self._start(target, point, now)
        return "started"

    def _start(self, target: str, point: tuple[float, float], now: float) -> None:
        self.target = target
        self.anchor = point
        self.started = now
        self.progress = 0.0
        self.did_fire = False


def voice_parse(raw: str) -> str | None:
    cleaned = " ".join(raw.lower().strip().strip(".!?,").split())
    exact = {
        "show numbers": "showNumbers",
        "show numbered elements": "showNumbers",
        "hide numbers": "hideNumbers",
        "hide grid": "hideGrid",
        "show grid": "showGrid",
        "pause": "pause",
        "resume": "resume",
        "stop": "stop",
        "undo": "undo",
        "undo last step": "undo",
        "take over mouse": "takeOverMouse",
        "hand back control": "handBackMouse",
        "explain pointer": "explainThis",
        "explain this": "explainThis",
        "scroll up": "scroll:up",
        "scroll down": "scroll:down",
        "scroll left": "scroll:left",
        "scroll right": "scroll:right",
        "next window": "nextWindow",
        "previous window": "previousWindow",
        "minimize window": "minimizeWindow",
        "zoom window": "zoomWindow",
        "maximize window": "zoomWindow",
    }
    if cleaned in exact:
        return exact[cleaned]
    parts = cleaned.split()
    if len(parts) == 2:
        verb, value = parts
        if verb in {"click", "press", "choose", "tap", "dwell"}:
            if value.isdigit() and 1 <= int(value) <= 99:
                return f"clickNumber:{int(value)}"
            if grid_valid_label(value):
                return f"clickGrid:{value.upper()}"
            return None
        if verb in {"explain", "describe"} and value.isdigit() and 1 <= int(value) <= 99:
            return f"explainNumber:{int(value)}"
    if len(parts) == 3:
        verb, middle, value = parts
        if verb in {"click", "press", "choose", "tap"} and middle in {"number", "element", "control"} and value.isdigit():
            if 1 <= int(value) <= 99:
                return f"clickNumber:{int(value)}"
        if verb in {"click", "press", "tap"} and middle in {"cell", "grid"} and grid_valid_label(value):
            return f"clickGrid:{value.upper()}"
        if verb in {"what", "explain"} and middle in {"is", "number"} and value.isdigit():
            if 1 <= int(value) <= 99:
                return f"explainNumber:{int(value)}"
    return None


def gesture_policy(
    gesture: str,
    *,
    screen_app: str = "Notes",
    target_app: str = "Notes",
    granted: tuple[str, ...] = ("Notes",),
    pointer: bool = False,
    everyday: bool = False,
    armed: bool = True,
    label: str = "Save",
    secure: bool = False,
    blocked_target: bool = False,
    on_target: bool = True,
    same_app_drag: bool = True,
) -> tuple[str, str]:
    blocked_apps = {"terminal", "system settings", "1password", "keychain access", "windwake", "openfall"}
    if screen_app.lower() in blocked_apps:
        return ("refuse", f"{screen_app} is off limits")
    if target_app.lower() in blocked_apps or blocked_target:
        return ("refuse", f"{target_app} is off limits")
    if not armed:
        return ("refuse", "pointer control is off")
    if not on_target:
        return ("refuse", "point is not on the target")
    if target_app not in granted:
        return ("confirm", "app not allowed yet")
    if secure:
        return ("refuse", "password fields are off limits")
    if gesture == "drag":
        if not same_app_drag:
            return ("refuse", "dragging between apps is off limits")
        return ("allow" if pointer and not everyday else "confirm", "drag asks by default")
    if not label.strip():
        return ("allow" if pointer and not everyday else "confirm", "unnamed control asks by default")
    return ("allow", "named control")


def check_pure_spec() -> None:
    # Paces get slower in the right direction.
    careful = (36, 120, 0.45)
    balanced = (12, 30, 0.70)
    fast = (4, 0, 0.95)
    assert careful[0] > balanced[0] > fast[0]
    assert careful[1] > balanced[1] > fast[1]
    assert fast[2] > balanced[2] > careful[2]

    # Coordinates: display top-left vs Cocoa bottom-left, including a display above the primary.
    assert cocoa_rect((-40, -900, 300, 200), 1080) == (-40, 1780, 300, 200)
    assert overlay_point((120, 40), (100, -200)) == (20, 240)
    left = (-1440, 0, 1440, 900)
    right = (0, 0, 1920, 1080)
    both = rect_union(left, right)
    assert both == (-1440, 0, 3360, 1080)

    # Grid: 8 by 6, labels, containment, last cell reaches the window edge, multi-monitor union.
    rect = (100, 200, 800, 600)
    cells = grid_cells(rect)
    assert len(cells) == 48
    assert cells[0]["label"] == "A1" and cells[-1]["label"] == "H6"
    assert cells[-1]["frame"][0] + cells[-1]["frame"][2] == rect[0] + rect[2]
    assert grid_cell_named(" b3 ", rect)["label"] == "B3"
    assert grid_cell_named("Z9", rect) is None
    wide = grid_cells(both)
    assert len(wide) == 48
    for cell in wide:
        x, y, w, h = cell["frame"]
        assert rect_contains(both, (x + w / 2, y + h / 2))
    assert grid_valid_label("H6") and not grid_valid_label("M1") and not grid_valid_label("A0")

    # Dwell clicking: fire once, stay disarmed while hovering, re-arm after leaving, cancel when off.
    dwell = Dwell(duration=1.0, tolerance=10)
    assert dwell.update((100, 100), "a", 0, True) == "started"
    assert dwell.update((103, 102), "a", 0.5, True) is None
    assert abs(dwell.progress - 0.5) < 1e-6
    assert dwell.update((100, 100), "a", 1.0, True) == "fired"
    assert dwell.update((100, 100), "a", 2.5, True) is None
    assert dwell.update((140, 100), "a", 2.6, True) == "cancelled"
    assert dwell.update((140, 100), "a", 2.7, True) is None
    assert abs(dwell.progress - 0.1) < 1e-6
    assert dwell.update((141, 100), "a", 3.7, True) == "fired"
    other = Dwell(duration=1.0, tolerance=10)
    assert other.update((100, 100), "b", 0, True) == "started"
    assert other.update((100, 100), "b", 0.4, False) == "cancelled"
    assert not other.hovering
    assert other.update((100, 100), None, 0.5, True) is None
    assert Dwell(duration=0.01, tolerance=5).duration == 0.2
    assert Dwell(duration=1.0, tolerance=-5).tolerance == 2.0

    # Voice Control style commands are strict and never produce shell or open-app commands.
    assert voice_parse("Show numbers") == "showNumbers"
    assert voice_parse("click 3") == "clickNumber:3"
    assert voice_parse("choose number 12") == "clickNumber:12"
    assert voice_parse("tap b3") == "clickGrid:B3"
    assert voice_parse("click cell c4") == "clickGrid:C4"
    assert voice_parse("explain 4") == "explainNumber:4"
    assert voice_parse("what is 4") == "explainNumber:4"
    assert voice_parse("explain pointer") == "explainThis"
    assert voice_parse("pause") == "pause"
    assert voice_parse("resume") == "resume"
    assert voice_parse("stop") == "stop"
    assert voice_parse("undo last step") == "undo"
    assert voice_parse("take over mouse") == "takeOverMouse"
    assert voice_parse("hand back control") == "handBackMouse"
    assert voice_parse("scroll left") == "scroll:left"
    assert voice_parse("next window") == "nextWindow"
    assert voice_parse("minimize window") == "minimizeWindow"
    assert voice_parse("maximize window") == "zoomWindow"
    for bad in ("click 0", "click 100", "click z9", "run rm -rf /", "open Terminal", ""):
        assert voice_parse(bad) is None, bad

    # Guarded gesture policy: explicit user-started pointer actions only, structural safety always.
    assert gesture_policy("click", armed=False)[0] == "refuse"
    assert gesture_policy("click", pointer=True)[0] == "allow"
    assert gesture_policy("click", on_target=False, pointer=True)[0] == "refuse"
    assert gesture_policy("click", secure=True, pointer=True)[0] == "refuse"
    assert gesture_policy("click", screen_app="Terminal", pointer=True)[0] == "refuse"
    assert gesture_policy("click", blocked_target=True, pointer=True)[0] == "refuse"
    assert gesture_policy("click", label="", pointer=False)[0] == "confirm"
    assert gesture_policy("click", label="", pointer=True)[0] == "allow"
    assert gesture_policy("drag", pointer=False)[0] == "confirm"
    assert gesture_policy("drag", pointer=True)[0] == "allow"
    assert gesture_policy("drag", same_app_drag=False, pointer=True)[0] == "refuse"
    assert gesture_policy("click", granted=(), pointer=True)[0] == "confirm"


# ---------------------------------------------------------------------------
# Swift safety and contract checks
# ---------------------------------------------------------------------------


def check_core() -> None:
    types = read(CORE_TYPES)
    require_tokens(
        CORE_TYPES,
        [
            "public struct ControlPoint",
            "public struct ControlRect",
            "public enum ControlGeometry",
            "public enum ControlPace: String, CaseIterable, Hashable, Sendable",
            "public struct PointerTarget",
            "public enum ControlGesture",
            "public struct ControlTarget",
            "public struct NumberedTarget",
            "public enum ControlNumbering",
            "public struct GridCell",
            "public enum ControlGrid",
            "public enum ElementExplainer",
            "public struct ControlHighlight",
            "public struct ControlAnnotation",
            "public struct DwellClickEngine",
            "public enum ControlWindowCommand",
            "public enum VoiceControlCommand",
            "public enum ControlOutcome",
            "public struct ControlStatus",
            "case done(String)",
            "case refused(String)",
            "password field, off limits",
        ],
        types,
    )
    for forbidden in ("CGWindow", "AXUIElement", "NSPasteboard", "Process(", "/bin/sh", "osascript"):
        forbid_tokens(CORE_TYPES, [forbidden], types)

    # The model must never receive raw coordinate, drag or shell steps.
    steps = block_after(types, "public enum AgentStep")
    for forbidden in ("clickAt", "coordinate", "drag", "shell", "point"):
        forbid_tokens(f"{CORE_TYPES} AgentStep", [forbidden], steps)
    prompt = block_after(read(CORE_LOOP), "public enum AgentPrompt")
    for forbidden in ('"drag"', '"clickAt"', '"coordinate"', '"shell"', "osascript", "/bin/sh"):
        forbid_tokens(f"{CORE_LOOP} AgentPrompt", [forbidden], prompt)

    policy = read(CORE_POLICY)
    require_tokens(
        CORE_POLICY,
        [
            "public static func judgeGesture(",
            "pointerArmed: Bool = false",
            "approvals.pointer",
            "Password fields are off limits.",
            "Dragging between apps is off limits.",
            "Guarded pointer control is off",
            "isBlocked(app: target.app)",
            "isBlocked(app: screen.app)",
        ],
        policy,
    )

    approvals = read(CORE_APPROVALS)
    require_tokens(
        CORE_APPROVALS,
        [
            "public var pointer: Bool",
            "pointer: Bool = false",
            "static let all = Approvals(everyday: true, serious: true, pointer: false)",
        ],
        approvals,
    )

    loop = read(CORE_LOOP)
    require_tokens(
        CORE_LOOP,
        [
            "public private(set) var isPaused = false",
            "public private(set) var pauseReason",
            "public private(set) var pendingSteering: [String] = []",
            "public private(set) var undoStack: [UndoEntry] = []",
            "public var canPause: Bool",
            "public var canResume: Bool",
            "public func pause(_ reason: String = \"Paused by the user.\") -> Bool",
            "public func resume() -> Bool",
            "public func steer(_ instruction: String) -> Bool",
            "public func undoLast() async -> UndoResult",
            "public enum UndoEntry: Equatable, Sendable",
            "public enum UndoResult: Equatable, Sendable",
            "case text(kind: ScreenControl.Kind, label: String, previous: String, typed: String)",
            "case scroll(direction: String)",
            "private func waitIfPaused(_ run: Int) async",
            "private func observeScreen(run: Int) async throws -> ScreenState",
            "private func applyControlNotes(",
            "private func recordUndo(_ entry: UndoEntry)",
            "USER STEERED: ",
            "Live user instruction: ",
            "Held back, because you steered: ",
            "USER UNDO: ",
        ],
        loop,
    )
    state_block = block_after(loop, "public enum State: Equatable, Sendable")
    cases = re.findall(r"case\s+(idle|thinking|acting|confirming|asking|finished|stopped)\b", state_block)
    for expected in ("idle", "thinking", "acting", "confirming", "asking", "finished", "stopped"):
        if expected not in cases:
            fail(f"{CORE_LOOP}: State is missing existing case {expected}")
    if loop.count("await waitIfPaused(run)") < 4:
        fail(f"{CORE_LOOP}: pause gate is missing checkpoints")
    if loop.count("applyControlNotes(goal: &goal") < 3:
        fail(f"{CORE_LOOP}: live steering is missing decision-point gates")
    require_tokens(
        CORE_LOOP,
        [
            "let gates = gateWaiters",
            "for waiter in gates { waiter.resume() }",
            "isPaused = false",
            "pendingSteering = []",
            "undoStack = []",
        ],
        loop,
    )
    # The undo record must never capture a secure field or its value.
    undo_block = block_after(loop, "public func undoLast() async -> UndoResult")
    require_tokens(f"{CORE_LOOP} undoLast", ["!$0.isSecure", "matches.count == 1", "control.value == typed"], undo_block)
    require_tokens(
        f"{CORE_LOOP} recordUndo site",
        ["control.acceptsText, !control.isSecure", "control.value.count <= 500"],
        loop,
    )


def check_world_and_controller() -> None:
    world = read(WORLD)
    require_tokens(
        WORLD,
        [
            "AXIsProcessTrusted()",
            "AXSecureTextField",
            "IsSecureEventInputEnabled()",
            "insufficient Accessibility context",
            "var pace: ControlPace = .balanced",
            "var backgroundPreferred = false",
            "var onHighlight: ((ControlHighlight?) -> Void)?",
            "var onCursor: ((ControlPoint?) -> Void)?",
            "private(set) var pointerTakenOver = false",
            "func takeOverPointer()",
            "func returnPointer()",
            "func controlSurvey(preferTaskApp: Bool = true) async -> ControlSurveyResult",
            "func pointerTarget(at point: ControlPoint) -> PointerTarget?",
            "func performSurveyClick(_ survey: ControlSurvey, target: ControlTarget) async throws -> String",
            "func performGuardedGesture(_ gesture: ControlGesture) async throws -> String",
            "func performWindowCommand(_ command: ControlWindowCommand, preferTaskApp: Bool = true)",
            "func performScrollCommand(_ direction: String, preferTaskApp: Bool = true) async throws -> String",
            "kAXMinimizedAttribute",
            "kAXZoomButtonAttribute",
            "kAXRaiseAction",
            "CGWarpMouseCursorPosition",
            "mouseType: .leftMouseDragged",
            "mouseType: .leftMouseUp",
            "defer {",
            "Never puts files or text on a pasteboard",
            "guard !pointerTakenOver",
            "Password fields are off limits.",
            "Dragging between apps is off limits.",
            "pointIsOnDisplay",
            "pace.keyDelay",
            "pace.scrollFraction",
            "focus(at:",
            "clearFocusSoon",
            "controlApp(preferTaskApp:",
            "frontmostExternalApp",
            "if !backgroundPreferred || wasInFront",
        ],
        world,
    )
    for forbidden in ("kCGWindowName", "NSPasteboard", "CGWindowListCreateImage", "import ScreenCaptureKit", "Process(", "/bin/sh", "osascript"):
        forbid_tokens(WORLD, [forbidden], world)

    desktop = read(DESKTOP)
    require_tokens(
        DESKTOP,
        [
            "activates: Bool = true",
            "config.activates = activates",
            "if activates { launched.unhide() }",
        ],
        desktop,
    )

    controller = read(CONTROLLER)
    require_tokens(
        CONTROLLER,
        [
            "func pause() -> Bool",
            "func resume() -> Bool",
            "func steer(_ instruction: String) -> Bool",
            "func takeOverPointer() -> Bool",
            "func returnControl() -> Bool",
            "func undoLast() async -> AgentLoop.UndoResult",
            "func retryLastTask() -> String?",
            "var controlStatus: ControlStatus",
            "func showNumbers() async -> ControlOutcome",
            "func hideNumbers() -> ControlOutcome",
            "func showGrid() async -> ControlOutcome",
            "func hideGrid() -> ControlOutcome",
            "func clickNumber(_ number: Int) async -> ControlOutcome",
            "func clickPoint(_ point: ControlPoint) async -> ControlOutcome",
            "func drag(from: ControlPoint, to: ControlPoint) async -> ControlOutcome",
            "func clickGrid(_ label: String) async -> ControlOutcome",
            "func explainNumber(_ number: Int) async -> ControlOutcome",
            "func explainPointer() -> ControlOutcome",
            "func handleVoiceControl(_ raw: String) async -> ControlOutcome",
            "var confirmPointerAction: ((String) async -> Bool)?",
            "NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast",
            "ControlAccessibility.announce",
            "world.takeOverPointer()",
            "world.returnPointer()",
            "AgentPolicy.judgeGesture(",
            "AgentPolicy.decide(",
            "world.performGuardedGesture(gesture)",
            "world.performSurveyClick(fresh, target: item.target)",
            "world.performScrollCommand(",
            "world.performWindowCommand(",
            "overlay.setPointerTakenOver",
            "overlay.setNumbered",
            "overlay.setGrid",
            "overlay.setDwell",
            "dwellTask",
            "DwellClickEngine()",
            "event.keyCode == 53",
            "capture.emergencyStop(reason: \"Stopped with Esc.\")",
            "loop.stop(\"Stopped with Esc.\")",
            "AXIsProcessTrusted()",
            "let paused = loop.pause(\"You have the mouse. Hand it back to continue.\")",
        ],
        controller,
    )
    for forbidden in ("NSPasteboard", "Process(", "/bin/sh", "osascript", "CGEvent(keyboardEventSource", "CGEvent(mouseEventSource"):
        forbid_tokens(CONTROLLER, [forbidden], controller)
    # Pointer takeover must pause before reporting success.
    take = block_after(controller, "func takeOverPointer() -> Bool")
    if take.index("loop.pause(") > take.index("pointerTakenOver = true"):
        fail(f"{CONTROLLER}: pointer takeover must pause the loop before succeeding")
    require_tokens(f"{CONTROLLER} takeOverPointer", ["pointerTakenOver = true", "world.takeOverPointer()", "overlay.setPointerTakenOver(true)"], take)
    back = block_after(controller, "func returnControl() -> Bool")
    require_tokens(f"{CONTROLLER} returnControl", ["pointerTakenOver = false", "world.returnPointer()", "overlay.setPointerTakenOver(false)", "_ = loop.resume()"], back)
    # Pointer dragging needs confirmation unless the user turned pointer questions off.
    require_tokens(
        f"{CONTROLLER} confirmPointerAction",
        ["confirmPointerAction, await confirm(reason)"],
        controller,
    )
    guard = block_after(controller, "func clickNumber(_ number: Int) async -> ControlOutcome")
    require_tokens(f"{CONTROLLER} clickNumber", ["AgentPolicy.decide(", "world.performSurveyClick("], guard)


def check_ui_and_tests() -> None:
    overlay = read(OVERLAY)
    require_tokens(
        OVERLAY,
        [
            "final class ControlOverlayPanel: NSPanel",
            "override var canBecomeKey: Bool { false }",
            "override var canBecomeMain: Bool { false }",
            "panel.ignoresMouseEvents = true",
            "panel.hasShadow = false",
            "panel.isOpaque = false",
            "panel.hidesOnDeactivate = false",
            ".canJoinAllSpaces",
            ".stationary",
            ".fullScreenAuxiliary",
            ".ignoresCycle",
            "panel.level = .statusBar",
            "panel.orderFrontRegardless()",
            ".allowsHitTesting(false)",
            ".accessibilityHidden(true)",
            "colorSchemeContrast",
            "highContrast",
            "unionFrame()",
            "didChangeScreenParametersNotification",
            "Windwake",
            "dwellProgress",
            "pointerTakenOver",
            "You have the mouse",
        ],
        overlay,
    )
    for forbidden in ("makeKeyAndOrderFront", "makeKey()", "CGEvent", "NSPasteboard", "import ScreenCaptureKit", "CGWindowList", "Process("):
        forbid_tokens(OVERLAY, [forbidden], overlay)

    views = read(VIEWS)
    require_tokens(
        VIEWS,
        [
            "enum ControlAccessibility",
            "NSAccessibility.post(",
            ".announcementRequested",
            "struct ControlCenterView: View",
            "struct ControlSettingsSection: View",
            "struct ControlAgentActions: View",
            ".accessibilityLabel",
            ".accessibilityHint",
            ".accessibilityValue",
            "colorSchemeContrast",
            "highContrastOverlay",
            "Guarded pointer control",
            "Dwell clicking",
            "Keep working in the background",
            "Pacing",
            "Show numbers",
            "Show grid",
            "Explain pointer",
            "Take over mouse",
            "Hand back mouse",
            "Undo",
            "steerText",
            "WordButton",
        ],
        views,
    )
    for forbidden in ("CGEvent", "NSPasteboard", "Process(", "import ScreenCaptureKit"):
        forbid_tokens(VIEWS, [forbidden], views)

    tests = read(TESTS)
    require_tokens(
        TESTS,
        [
            "import Foundation",
            "import OpenfallCore",
            "struct ControlTests",
            "final class ControlTestWorld: AgentWorld",
            "actor ControlTestBrain: AgentBrain",
            "func paceAndGeometry()",
            "func numberingAndExplanations()",
            "func dwellEngine()",
            "func voiceControlParsing()",
            "func guardedGesturePolicy()",
            "func pauseResumeHoldsStep() async throws",
            "func steeringWhilePausedRedecides() async throws",
            "func steeringDropsStaleBatch() async throws",
            "func steeringWhileConfirmingDoesNotApprove() async throws",
            "func stopWhilePausedReleasesGate() async throws",
            "func undoReversibleSteps() async throws",
            "func observationRecovery() async throws",
            "func newTaskClearsControlState() async throws",
            "func all() async throws",
            "await loop.undoLast()",
            "loop.pause()",
            "loop.steer(",
            "loop.resume()",
        ],
        tests,
    )
    forbid_tokens(TESTS, ["import AppKit", "DesktopWorld", "AXUIElement"])
    all_block = block_after(tests, "func all() async throws")
    for name in (
        "paceAndGeometry()",
        "numberingAndExplanations()",
        "dwellEngine()",
        "voiceControlParsing()",
        "guardedGesturePolicy()",
        "pauseResumeHoldsStep()",
        "steeringWhilePausedRedecides()",
        "steeringDropsStaleBatch()",
        "steeringWhileConfirmingDoesNotApprove()",
        "stopWhilePausedReleasesGate()",
        "undoReversibleSteps()",
        "observationRecovery()",
        "newTaskClearsControlState()",
    ):
        if name not in all_block:
            fail(f"{TESTS}: all() does not call {name}")

    main = read("Tests/OpenfallCoreTests/main.swift")
    if "ControlTests().all()" not in main:
        print("NOTE: Tests/OpenfallCoreTests/main.swift is reserved for the integrator; register try await ControlTests().all().")


def check_docs() -> None:
    docs = read(DOCS)
    for section in ("AppModel.swift", "Panel.swift", "SettingsPages.swift", "HomeWindow.swift", "QuickBar.swift", "AgentCard.swift", "main.swift"):
        if section not in docs:
            fail(f"{DOCS}: missing integration section for {section}")
    require_tokens(
        DOCS,
        [
            "ControlCenterView(agent: model.agent)",
            "ControlSettingsSection(agent: model.agent)",
            "ControlAgentActions(loop:",
            "try await ControlTests().all()",
            "python3 scripts/check-control-offline.py",
            "asksPointer",
            "agent.loop.pause()",
            "agent.takeOverPointer()",
            "agent.handleVoiceControl(",
            "agent.controlStatus",
        ],
        docs,
    )


def main() -> None:
    check_pure_spec()
    for rel in (CORE_TYPES, CORE_POLICY, CORE_APPROVALS, CORE_LOOP, WORLD, DESKTOP, CONTROLLER, OVERLAY, VIEWS, TESTS):
        check_balanced_delimiters(rel)
    check_core()
    check_world_and_controller()
    check_ui_and_tests()
    check_docs()
    print("PASS control offline checks (safety invariants, pure spec mirrors, UI wiring, docs integration)")


if __name__ == "__main__":
    main()
