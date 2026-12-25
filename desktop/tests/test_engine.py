import threading
import time

import pytest

from windwake_desktop.core.engine import AgentLoop, AgentPrompt, StepFormatProblem, TaskSnapshot
from windwake_desktop.core.policy import Approvals
from windwake_desktop.core.providers import ProviderBrain, ProviderSettings, ProviderManager, ResolvedModel, ModelCapabilities
from windwake_desktop.core.task_phase import PhaseKind
from windwake_desktop.core.types import (
    AgentKey,
    AgentStep,
    ControlKind,
    Problem,
    ScreenControl,
    ScreenState,
)
from wwtest_helpers import Collector, ScriptedBrain, ScriptedWorld, wait_state, wait_until


def calc_screen(*controls, app="Calculator", window="Calculator"):
    return ScreenState(app=app, window=window, lines=tuple(controls))


def test_basic_click_then_answer_and_prompt_shape():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"), "Display shows 0")
    world = ScriptedWorld([screen, ScreenState(app="Calculator", window="Calculator", lines=(ScreenControl(1, ControlKind.BUTTON, "1"), "Display shows 1"))])
    brain = ScriptedBrain(['{"do":"click","id":1}', '{"do":"answer","text":"Pressed 1."}'])
    collector = Collector()
    loop = AgentLoop(world, on_update=collector, approvals_provider=lambda: Approvals(everyday=False, serious=True))
    loop.add_listener(collector)
    loop.start("open Calculator and press 1", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "finished")
    assert snap.answer == "Pressed 1."
    assert snap.tokens == 6
    assert snap.phase.kind == PhaseKind.COMPLETED
    assert [entry.outcome for entry in snap.log] == ["done"]
    assert snap.log[0].text == "Click “1”"
    assert len(world.performed) == 1
    step, acted_screen = world.performed[0]
    assert step == AgentStep.click(1) and acted_screen == screen
    system, user = brain.prompts[0]
    assert "operate this computer" in system
    assert "GOAL: open Calculator and press 1" in user
    assert "SCREEN of Calculator" in user
    assert "Display shows 0" in user
    assert "(end of SCREEN)" in user
    assert "Reply with the next step as one JSON object." in user
    # Second prompt includes DONE SO FAR.
    assert "DONE SO FAR" in brain.prompts[1][1]
    assert "Click “1”" in brain.prompts[1][1]


def test_approval_allow_and_decline():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "Delete"), ScreenControl(2, ControlKind.BUTTON, "1"))
    world = ScriptedWorld([screen])
    brain = ScriptedBrain(['{"do":"click","id":1}', '{"do":"answer","text":"Deleted."}'])
    loop = AgentLoop(world, approvals_provider=lambda: Approvals(everyday=False, serious=True))
    loop.start("open Calculator", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "confirming")
    assert snap.approval is not None
    assert snap.approval.summary == "Click “Delete”"
    assert snap.approval.reason == "This may be hard to undo, and your request did not ask for it."
    assert snap.phase.kind == PhaseKind.NEEDS_APPROVAL
    assert snap.approval.details.action == "Click control" and snap.approval.details.destination == "Delete"
    loop.respond(False)
    snap = wait_state(loop, "finished")
    assert snap.answer == "Deleted."
    assert [e.outcome for e in snap.log] == ["declined"]
    assert world.performed == []
    assert "The user declined: Click “Delete”" in brain.prompts[1][1]

    # Approve path performs the click.
    world2 = ScriptedWorld([screen, calc_screen(ScreenControl(2, ControlKind.BUTTON, "1"), "Deleted")])
    brain2 = ScriptedBrain(['{"do":"click","id":1}', '{"do":"answer","text":"Deleted."}'])
    loop2 = AgentLoop(world2, approvals_provider=lambda: Approvals(everyday=False, serious=True))
    loop2.start("open Calculator", granted=["Calculator"], brain=brain2)
    wait_state(loop2, "confirming")
    loop2.respond(True)
    wait_state(loop2, "finished")
    assert len(world2.performed) == 1 and world2.performed[0][0] == AgentStep.click(1)


def test_ask_and_answer_updates_goal_and_prompt():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))
    world = ScriptedWorld([screen])
    brain = ScriptedBrain(
        [
            '{"do":"ask","text":"Which Sam do you mean?"}',
            '{"do":"answer","text":"Using Sam Lee."}',
        ]
    )
    loop = AgentLoop(world)
    loop.start("message Sam", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "asking")
    assert snap.question == "Which Sam do you mean?"
    assert snap.phase.kind == PhaseKind.NEEDS_INPUT
    loop.answer("Sam Lee")
    snap = wait_state(loop, "finished")
    assert snap.answer == "Using Sam Lee."
    assert 'User\'s answer to "Which Sam do you mean?": Sam Lee' in brain.prompts[1][1]
    assert "You asked: Which Sam do you mean?" in brain.prompts[1][1]


def test_batch_steps_and_control_change_invalidation():
    screen = calc_screen(ScreenControl(1, ControlKind.FIELD, "First"), ScreenControl(2, ControlKind.FIELD, "Second"), ScreenControl(3, ControlKind.BUTTON, "Go"))
    changed = calc_screen(ScreenControl(1, ControlKind.FIELD, "First"), ScreenControl(2, ControlKind.FIELD, "Second"), ScreenControl(3, ControlKind.BUTTON, "Go"), "Notice")
    world = ScriptedWorld([screen, changed])
    brain = ScriptedBrain(
        [
            '{"steps":[{"do":"type","id":1,"text":"Sam"},{"do":"type","id":2,"text":"Lee"},{"do":"click","id":3}]}',
            '{"do":"answer","text":"done"}',
        ]
    )
    loop = AgentLoop(world)
    loop.start("fill the form", granted=["Calculator"], brain=brain)
    wait_state(loop, "finished")
    # Controls are identical after first type, so all three batch steps run.
    assert [s.kind for s, _ in world.performed] == ["type", "type", "click"]

    # If controls change after the first step, remaining planned steps are dropped.
    world2 = ScriptedWorld([screen, calc_screen(ScreenControl(1, ControlKind.FIELD, "First", value="Sam"), ScreenControl(4, ControlKind.BUTTON, "Different"))])
    brain2 = ScriptedBrain(
        [
            '{"steps":[{"do":"type","id":1,"text":"Sam"},{"do":"type","id":2,"text":"Lee"}]}',
            '{"do":"answer","text":"stopped"}',
        ]
    )
    loop2 = AgentLoop(world2)
    loop2.start("fill the form", granted=["Calculator"], brain=brain2)
    wait_state(loop2, "finished")
    assert len(world2.performed) == 1
    assert "Not done, because the screen changed: 1 more planned" in brain2.prompts[1][1]

    # Non-followable steps end the batch before anything after them.
    steps, note = AgentPrompt.parse_all('{"steps":[{"do":"open","app":"Notes","note":"x"},{"do":"click","id":1}]}')
    assert len(steps) == 1 and steps[0].kind == "open" and note == "x"
    steps2, _ = AgentPrompt.parse_all('{"steps":[{"do":"click","id":1},{"do":"answer","text":"hi"}]}')
    assert len(steps2) == 1 and steps2[0] == AgentStep.click(1)


def test_strict_prompt_parsing():
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all("not json")
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"shell","command":"rm -rf /"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"click"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"click","id":true}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"type","id":1,"text":"a\\u0007b"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"url","text":"file:///etc/passwd"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"url","text":"javascript:alert(1)"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"press","key":"rm -rf"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"scroll","direction":"left"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"search","text":"a\\nb"}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"steps":[{"do":"wait"},{"do":"wait"},{"do":"wait"},{"do":"wait"},{"do":"wait"},{"do":"wait"}]}')
    with pytest.raises(StepFormatProblem):
        AgentPrompt.parse_all('{"do":"type","id":1,"text":"' + "x" * 4001 + '"}')
    step, note = AgentPrompt.parse_all('```json\n{"do":"type","id":2,"text":"hi","submit":true,"note":"remember"}\n```')
    assert step[0] == AgentStep.type_into(2, "hi", True)
    assert note == "remember"


def test_invalid_reply_retried_then_succeeds():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))
    world = ScriptedWorld([screen])
    brain = ScriptedBrain(["not json", '{"do":"answer","text":"ok"}'])
    loop = AgentLoop(world)
    loop.start("open Calculator", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "finished")
    assert snap.answer == "ok"
    assert "Invalid step:" in brain.prompts[1][1]


def test_repeated_step_guard_and_failures():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))
    world = ScriptedWorld([screen])
    brain = ScriptedBrain(
        ['{"do":"click","id":1}', '{"do":"click","id":1}', '{"do":"click","id":1}', '{"do":"answer","text":"ok"}']
    )
    loop = AgentLoop(world)
    loop.start("press 1", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "finished")
    assert len(world.performed) == 2
    assert "already tried twice here without effect" in brain.prompts[3][1]

    # max_failures reached => stopped with problem, classified as failed (not cancelled).
    world2 = ScriptedWorld([screen])
    brain2 = ScriptedBrain(["not json", "not json", "not json", "not json"])
    loop2 = AgentLoop(world2, max_failures=4)
    loop2.start("open Calculator", granted=["Calculator"], brain=brain2)
    snap = wait_state(loop2, "stopped")
    assert "not one valid JSON step" in snap.reason
    assert snap.phase.kind == PhaseKind.FAILED


def test_max_steps_stops_honestly():
    world = ScriptedWorld([calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))])
    brain = ScriptedBrain(['{"do":"wait"}'] * 10)
    loop = AgentLoop(world, max_steps=2)
    loop.start("wait forever", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "stopped", timeout=5.0)
    assert snap.reason == "Stopped after 2 steps without finishing."
    assert snap.phase.kind == PhaseKind.FAILED


def test_blocked_app_is_refused_and_never_opened():
    world = ScriptedWorld([calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))], apps=["Calculator", "Terminal"])
    brain = ScriptedBrain(['{"do":"open","app":"Terminal"}', '{"do":"answer","text":"Cannot."}'])
    loop = AgentLoop(world)
    loop.start("open terminal", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "finished")
    assert world.performed == []
    assert "off limits" in brain.prompts[1][1]
    assert snap.answer == "Cannot."


def test_ungranted_app_content_is_hidden_from_model():
    secret = calc_screen(ScreenControl(1, ControlKind.BUTTON, "Reveal secret"))
    secret = ScreenState(
        app="Password Manager",
        window="Vault",
        lines=(ScreenControl(1, ControlKind.BUTTON, "Export all"), "top secret value"),
    )
    world = ScriptedWorld([secret])
    brain = ScriptedBrain(['{"do":"answer","text":"I cannot see it."}'])
    loop = AgentLoop(world, approvals_provider=lambda: Approvals(everyday=False))
    loop.start("read this page", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "finished")
    prompt = brain.prompts[0][1]
    assert "SCREEN of Password Manager" in prompt
    assert "(hidden: this app is not part of the task; open the app you need)" in prompt
    assert "Export all" not in prompt and "top secret value" not in prompt
    # Even when "granted", blocked apps are hidden.
    brain2 = ScriptedBrain(['{"do":"answer","text":"No."}'])
    loop2 = AgentLoop(ScriptedWorld([secret]))
    loop2.start("read", granted=["Password Manager"], brain=brain2)
    wait_state(loop2, "finished")
    assert "Export all" not in brain2.prompts[0][1]


def test_pause_holds_before_action_and_resume_continues():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))
    world = ScriptedWorld([screen, calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"), "changed")])
    gate = threading.Event()
    started = threading.Event()

    def reply(cancel_event):
        started.set()
        gate.wait(2)
        return '{"do":"click","id":1}', 3

    brain = ScriptedBrain([
        lambda cancel_event: reply(cancel_event),
        '{"do":"answer","text":"done"}',
    ])
    loop = AgentLoop(world)
    loop.start("press 1", granted=["Calculator"], brain=brain)
    assert started.wait(2)
    assert loop.snapshot().can_pause is True
    assert loop.pause() is True
    assert loop.snapshot().paused is True
    assert loop.pause() is False  # already paused
    gate.set()
    # Worker has the reply but must hold before acting.
    time.sleep(0.25)
    assert world.performed == []
    snap = loop.snapshot()
    assert snap.paused is True and snap.state in ("thinking", "acting")
    assert loop.resume() is True
    snap = wait_state(loop, "finished")
    assert len(world.performed) == 1
    assert snap.paused is False


def test_pause_while_model_reply_in_flight_holds_before_finishing():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))
    world = ScriptedWorld([screen])
    gate = threading.Event()
    started = threading.Event()

    def slow_answer(cancel_event):
        started.set()
        gate.wait(2)
        return '{"do":"answer","text":"finished while paused"}', 3

    brain = ScriptedBrain([slow_answer])
    loop = AgentLoop(world)
    loop.start("open Calculator", granted=["Calculator"], brain=brain)
    assert started.wait(2)
    assert loop.pause() is True
    gate.set()
    time.sleep(0.25)
    snap = loop.snapshot()
    assert snap.paused is True and snap.state == "thinking" and snap.answer == ""
    assert loop.resume() is True
    snap = wait_state(loop, "finished")
    assert snap.answer == "finished while paused"


def test_stop_while_paused_and_while_confirming_and_while_brain_waits():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"), ScreenControl(2, ControlKind.BUTTON, "Delete"))
    # Stop while paused
    world = ScriptedWorld([screen])
    brain = ScriptedBrain(['{"do":"click","id":2}', '{"do":"answer","text":"never"}'])
    loop = AgentLoop(world)
    loop.start("open Calculator", granted=["Calculator"], brain=brain)
    wait_state(loop, "confirming")
    loop.stop("Stopped with Esc.")
    snap = wait_state(loop, "stopped")
    assert snap.reason == "Stopped with Esc." and snap.phase.kind == PhaseKind.CANCELLED
    assert snap.approval is None
    # respond after stop is ignored
    loop.respond(True)
    assert loop.snapshot().state == "stopped"
    assert world.performed == []

    # Stop while waiting for a slow provider cancels promptly.
    world2 = ScriptedWorld([screen])
    cancelled = threading.Event()

    def slow_reply(cancel_event):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            if cancel_event is not None and cancel_event.is_set():
                cancelled.set()
                raise Problem("Stopped.")
            time.sleep(0.01)
        return '{"do":"answer","text":"late"}', 1

    brain2 = ScriptedBrain([slow_reply])
    loop2 = AgentLoop(world2)
    loop2.start("open Calculator", granted=["Calculator"], brain=brain2)
    assert wait_until(lambda: brain2.calls == 1)
    loop2.stop("Stopped.")
    snap2 = wait_state(loop2, "stopped")
    assert cancelled.wait(1.0)
    assert snap2.reason == "Stopped."
    time.sleep(0.1)
    assert loop2.snapshot().state == "stopped"

    # Stop while paused: stop must win.
    world3 = ScriptedWorld([screen])
    started = threading.Event()
    release = threading.Event()

    def blocking_reply(cancel_event):
        started.set()
        release.wait(2)
        return '{"do":"click","id":1}', 1

    brain3 = ScriptedBrain([lambda ce: blocking_reply(ce)])
    loop3 = AgentLoop(world3)
    loop3.start("press 1", granted=["Calculator"], brain=brain3)
    assert started.wait(2)
    assert loop3.pause() is True
    release.set()
    time.sleep(0.15)
    assert world3.performed == []
    loop3.stop("Stopped.")
    wait_state(loop3, "stopped")
    time.sleep(0.1)
    assert world3.performed == []
    assert loop3.snapshot().paused is False


def test_open_step_resolves_app_and_switch():
    screen = calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))
    notes = ScreenState(app="Notes", window="Notes", lines=(ScreenControl(1, ControlKind.AREA, "Note"), "hello"))
    world = ScriptedWorld([screen, notes])

    def on_perform(step, acted, w):
        if step.kind == "open":
            w.screens = [screen, notes]

    world.on_perform = on_perform
    brain = ScriptedBrain(['{"do":"open","app":"notes"}', '{"do":"answer","text":"Opened notes."}'])
    loop = AgentLoop(world)
    loop.start("open Notes", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "finished")
    assert world.performed[0][0] == AgentStep.open("Notes")
    # Notes is now observed and granted after opening.
    assert "SCREEN of Notes" in brain.prompts[1][1] and "hello" in brain.prompts[1][1]

    # Unknown app is a clear problem.
    world2 = ScriptedWorld([screen])
    brain2 = ScriptedBrain(['{"do":"open","app":"Nonexistent"}'])
    loop2 = AgentLoop(world2)
    loop2.start("open it", granted=["Calculator"], brain=brain2)
    snap2 = wait_state(loop2, "stopped")
    assert 'No installed app is called "Nonexistent"' in snap2.reason


def test_opening_known_site_skips_first_model_step():
    site = type("S", (), {"url": "https://ci.example.com/team/jobs", "title": "CI Dashboard", "address": "https://ci.example.com/team/jobs", "origin": "https://ci.example.com"})()
    browser = ScreenState(app="Firefox", window="CI", is_browser=True, lines=("Build passed",))
    world = ScriptedWorld([browser])
    brain = ScriptedBrain(['{"do":"answer","text":"Build passed."}'])
    loop = AgentLoop(world)
    loop.start("open my CI dashboard and tell me the build", granted=[], brain=brain, sites=[site], opening=site)
    snap = wait_state(loop, "finished")
    assert world.performed[0][0] == AgentStep.go_to("https://ci.example.com/team/jobs")
    assert world.performed[0][1].app == "Desktop"
    assert snap.log[0].text == "Open CI Dashboard" and snap.log[0].outcome == "done"
    assert "SCREEN of Firefox" in brain.prompts[0][1] and "Build passed" in brain.prompts[0][1]
    assert "USER'S SITES" in brain.prompts[0][1] and "https://ci.example.com/team/jobs" in brain.prompts[0][1]
    assert "Opened \"my CI dashboard\"" in brain.prompts[0][1] or "Opened \"CI Dashboard\"" in brain.prompts[0][1]


def test_render_caps_and_password_redaction():
    controls = (ScreenControl(1, ControlKind.FIELD, "Password", value="hunter2", is_secure=True),)
    lines = controls + tuple(f"line {i} " + "x" * 60 for i in range(600)) + (ScreenControl(999, ControlKind.BUTTON, "Far button"),)
    screen = ScreenState(app="Firefox", window="Long", lines=lines)
    rendered = screen.rendered
    assert "hunter2" not in rendered
    assert "(password, off limits)" in rendered
    assert "(more above, scroll up to see it)" not in rendered
    assert "(more below, scroll to see it)" in rendered
    assert "Far button" not in rendered
    assert len(rendered) < 18_500
    scrolled = ScreenState(app="Firefox", window="Long", lines=lines, in_view=(100, 140))
    rendered_scrolled = scrolled.rendered
    assert "(more above, scroll up to see it)" in rendered_scrolled
    assert "(more below, scroll to see it)" in rendered_scrolled
    assert "hunter2" not in rendered_scrolled
    # Short page renders without markers; controls have values.
    short = ScreenState(app="Notes", window="Note", lines=(ScreenControl(1, ControlKind.FIELD, "Title", value="Hi"), "Body text"))
    assert '[1] field "Title" = "Hi"\n- Body text\n' == short.rendered
    empty = ScreenState(app="X", window="", lines=())
    assert empty.rendered == "(nothing readable)"
    # Cleaning removes quotes/control chars and truncates.
    assert ScreenState.clean('a "b"\n\tc', 100) == "a b c"
    assert ScreenState.clean("x" * 20, 5) == "xxxx…"
    # Same controls helper ignores text/value changes.
    a = ScreenState(app="A", window="W", lines=(ScreenControl(1, ControlKind.FIELD, "Name", value="a"), "x"))
    b = ScreenState(app="A", window="W", lines=(ScreenControl(1, ControlKind.FIELD, "Name", value="b"), "y"))
    assert a.has_same_controls(b)
    c = ScreenState(app="A", window="W", lines=(ScreenControl(1, ControlKind.BUTTON, "Name", value="b"), "y"))
    assert not a.has_same_controls(c)


def test_step_summary_formats():
    screen = calc_screen(ScreenControl(1, ControlKind.FIELD, "Search", value=""), ScreenControl(2, ControlKind.BUTTON, ""))
    assert AgentStep.open("Notes").summary(screen) == "Open Notes"
    assert AgentStep.search("cats").summary(screen) == "Search the web for “cats”"
    assert AgentStep.go_to("https://example.com").summary(screen) == "Go to https://example.com"
    assert AgentStep.click(1).summary(screen) == "Click “Search”"
    assert AgentStep.click(2).summary(screen) == "Click unlabeled button"
    assert AgentStep.click(99).summary(screen) == "Click control 99"
    assert AgentStep.type_into(1, "cats", True).summary(screen) == "Type “cats” in “Search” and press Return"
    assert AgentStep.press(AgentKey.NEW_TAB).summary(screen) == "Press newTab"
    assert AgentStep.scroll("down").summary(screen) == "Scroll down"
    assert AgentStep.wait().summary(screen) == "Wait for the screen"
    assert AgentStep.answer("all done").summary(screen) == "all done"


def test_provider_failure_message_stops_task():
    world = ScriptedWorld([calc_screen(ScreenControl(1, ControlKind.BUTTON, "1"))])
    brain = ScriptedBrain([Problem("The provider rejected the key.")])
    loop = AgentLoop(world)
    loop.start("open Calculator", granted=["Calculator"], brain=brain)
    snap = wait_state(loop, "stopped")
    assert snap.reason == "The provider rejected the key."
    assert snap.phase.kind == PhaseKind.FAILED
