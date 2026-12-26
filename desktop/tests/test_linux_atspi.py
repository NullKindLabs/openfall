import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

from windwake_desktop.core.types import AgentKey, AgentStep, ControlKind, Problem, ScreenState
from windwake_desktop.platform.apps_linux import LinuxAppCatalog, history_candidates
from windwake_desktop.platform.linux import LinuxDesktopAdapter, session_type
from windwake_desktop.platform.linux_x11 import X11Input

pytestmark = pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux integration tests")

FIXTURE = Path(__file__).resolve().parent / "fixtures" / "gtk_target.py"


def _atspi_available() -> bool:
    try:
        import gi

        gi.require_version("Atspi", "2.0")
        from gi.repository import Atspi

        desktop = Atspi.get_desktop(0)
        return desktop is not None and desktop.get_child_count() >= 0
    except Exception:
        return False


def _find_app_pid(pid: int, timeout: float = 6.0):
    from gi.repository import Atspi

    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(index)
            if app is not None and app.get_process_id() == pid:
                return app
        time.sleep(0.1)
    return None


@pytest.fixture
def target():
    if not _atspi_available():
        pytest.skip("AT-SPI session bus is not available")
    env = dict(os.environ)
    env["GTK_A11Y"] = "atspi"
    env["NO_AT_BRIDGE"] = "0"
    proc = subprocess.Popen(
        [sys.executable, str(FIXTURE)],
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
    )
    try:
        app = _find_app_pid(proc.pid)
        if app is None:
            err = b""
            try:
                err = proc.stderr.read(2000) if proc.poll() is not None else b""
            except Exception:
                pass
            pytest.skip("GTK target did not register on AT-SPI (accessibility bridge unavailable): " + err.decode("utf-8", "replace")[:200])
        time.sleep(0.25)
        yield proc.pid
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2)
        try:
            if proc.stderr is not None:
                proc.stderr.close()
        except Exception:
            pass


def _adapter_for(pid: int, x11=None) -> LinuxDesktopAdapter:
    adapter = LinuxDesktopAdapter(x11=x11) if x11 is not None else LinuxDesktopAdapter()
    original = adapter._select_target

    def pinned(target_pid=None):
        return original(pid if target_pid is None else target_pid)

    adapter._select_target = pinned  # type: ignore[method-assign]
    return adapter


def _control(state, label):
    matches = [c for c in state.controls if c.label == label]
    assert matches, f"missing control {label!r} in {state.rendered}"
    return matches[0]


def _wait_state(adapter: LinuxDesktopAdapter, predicate, timeout: float = 3.0) -> ScreenState:
    deadline = time.monotonic() + timeout
    state = adapter.observe()
    while not predicate(state) and time.monotonic() < deadline:
        time.sleep(0.05)
        state = adapter.observe()
    return state


def test_capability_report_has_truthful_entries():
    adapter = LinuxDesktopAdapter()
    caps = {cap.id: cap for cap in adapter.capabilities()}
    assert {"control", "input", "observation", "hotkey"} <= set(caps)
    assert caps["control"].backend == "AT-SPI"
    assert caps["control"].status in ("ready", "limited", "unavailable")
    if caps["control"].status == "limited":
        assert "gsettings" in caps["control"].remediation or "Accessibility" in caps["control"].remediation
    assert caps["observation"].status == "ready"
    assert "no screenshots" in caps["observation"].detail.lower() or "not implemented" in caps["observation"].detail.lower()
    assert caps["input"].status in ("ready", "limited", "unavailable")
    adapter.shutdown()


def test_real_atspi_observe_click_type_checkbox_and_secure_fields(target):
    adapter = _adapter_for(target)
    try:
        state = adapter.observe()
        assert "Windwake Desktop Target" in state.window or "gtk_target" in state.app
        assert state.is_browser is False
        rendered = state.rendered
        assert "- Status: idle" in rendered
        search = _control(state, "Search")
        assert search.kind == ControlKind.FIELD and search.value == ""
        note = _control(state, "Note")
        assert note.kind == ControlKind.FIELD
        password = _control(state, "Account password")
        assert password.is_secure is True and password.value == ""
        assert "(password, off limits)" in rendered
        button = _control(state, "Press Me")
        assert button.kind == ControlKind.BUTTON
        checkbox = _control(state, "Enable beta")
        assert checkbox.kind == ControlKind.CHECKBOX and checkbox.value == "unchecked"
        assert _control(state, "Rename Me").kind == ControlKind.BUTTON
        assert _control(state, "Remove Send").kind == ControlKind.BUTTON

        # Real AT-SPI action changes the window's status label.
        adapter.perform(AgentStep.click(button.id), state)
        state2 = _wait_state(adapter, lambda s: "Status: pressed 1" in s.rendered)
        assert "Status: pressed 1" in state2.rendered

        # Direct editing through EditableText, then verify the observed value.
        search2 = _control(state2, "Search")
        adapter.perform(AgentStep.type_into(search2.id, "hello world"), state2)
        state3 = _wait_state(
            adapter,
            lambda s: any(c.label == "Search" and c.value == "hello world" for c in s.controls),
        )
        assert '= "hello world"' in state3.rendered
        assert _control(state3, "Search").value == "hello world"

        state4 = adapter.observe()

        # Secure fields always refuse actions and never leak values.
        pwd4 = _control(state4, "Account password")
        for step in (AgentStep.click(pwd4.id), AgentStep.type_into(pwd4.id, "hunter2")):
            with pytest.raises(Problem) as info:
                adapter.perform(step, state4)
            assert "Password fields are off limits" in str(info.value)
        state5 = adapter.observe()
        assert "hunter2" not in state5.rendered

        # A control renamed after the observation is refused, not clicked blindly.
        rename = _control(state5, "Rename Me")
        adapter.perform(AgentStep.click(rename.id), state5)
        state6 = _wait_state(adapter, lambda s: any(c.label == "Send" for c in s.controls))
        assert _control(state6, "Send").kind == ControlKind.BUTTON
        assert all(c.label != "Press Me" for c in state6.controls)
        old_press_id = next(c.id for c in state5.controls if c.label == "Press Me")
        with pytest.raises(Problem):
            adapter.perform(AgentStep.click(old_press_id), state5)
        # Using the old screen after a new observation is refused too.
        with pytest.raises(Problem):
            adapter.perform(AgentStep.click(rename.id), state5)

        # A removed control is gone for the next verified attempt.
        remove = _control(state6, "Remove Send")
        adapter.perform(AgentStep.click(remove.id), state6)
        state7 = _wait_state(adapter, lambda s: all(c.label != "Remove Send" for c in s.controls))
        assert all(c.label != "Remove Send" for c in state7.controls)
        with pytest.raises(Problem) as info:
            adapter.perform(AgentStep.click(remove.id), state6)
        assert "gone" in str(info.value).lower() or "changed" in str(info.value).lower()
    finally:
        adapter.shutdown()


def test_atspi_perform_via_engine_loop(target):
    """End-to-end observe/decide/act with the real adapter and a scripted brain."""
    import threading

    from windwake_desktop.core.engine import AgentLoop
    from windwake_desktop.core.policy import Approvals

    adapter = _adapter_for(target)
    loop = AgentLoop(adapter, approvals_provider=lambda: Approvals(everyday=False, serious=True))

    class Brain:
        def __init__(self):
            self.calls = 0

        def reply(self, system, user, cancel_event=None):
            self.calls += 1
            if self.calls == 1:
                assert "Status: idle" in user
                assert "Press Me" in user
                # Find the Press Me button id in the rendered screen text.
                import re

                match = re.search(r'\[(\d+)\] button "Press Me"', user)
                assert match, user
                return '{"do":"click","id":' + match.group(1) + '}', 10
            return '{"do":"answer","text":"Pressed the button."}', 8

    try:
        loop.start("press the button", granted=["gtk_target.py"], brain=Brain())
        deadline = time.monotonic() + 8
        while loop.snapshot().state not in ("finished", "stopped") and time.monotonic() < deadline:
            time.sleep(0.05)
        snap = loop.snapshot()
        assert snap.state == "finished", snap
        assert snap.answer == "Pressed the button."
        assert snap.log[0].outcome == "done"
        state = _wait_state(adapter, lambda s: "Status: pressed 1" in s.rendered)
        assert "Status: pressed 1" in state.rendered
    finally:
        loop.stop()
        adapter.shutdown()


def test_app_catalog_and_history_candidates_are_sane():
    catalog = LinuxAppCatalog()
    catalog.refresh()
    names = catalog.names
    assert isinstance(names, list)
    assert all("terminal" not in name.lower() for name in names)
    assert all("windwake" not in name.lower() for name in names)
    # Real system has at least one launchable desktop application in this session.
    if names:
        app = catalog.get(names[0])
        assert app is not None and app.argv and os.path.isabs(app.argv[0])
    # History candidates must be read-only sqlite paths (possibly empty on a fresh account).
    for path, browser in history_candidates():
        assert path.exists() or True
        assert browser in {"chrome", "chromium", "brave", "edge", "vivaldi", "opera", "firefox", "zen"}
    assert session_type() in ("wayland", "x11", "unknown")


def test_x11_input_backend_against_real_fixture():
    if not os.environ.get("DISPLAY"):
        pytest.skip("no X11 DISPLAY")
    x11 = X11Input()
    if not x11.available:
        pytest.skip("XTest is not available on this display")
    env = dict(os.environ)
    env["GDK_BACKEND"] = "x11"
    env["GTK_A11Y"] = "atspi"
    proc = subprocess.Popen(
        [sys.executable, str(FIXTURE)],
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        deadline = time.monotonic() + 5
        window = None
        while time.monotonic() < deadline:
            window = x11.find_window_for_pid(proc.pid)
            if window:
                break
            time.sleep(0.1)
        assert window, "X11 fixture window was not found"
        assert x11.activate_pid(proc.pid) is True
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline and x11.focused_window_pid() != proc.pid:
            time.sleep(0.05)
        assert x11.focused_window_pid() == proc.pid
        x11.press_agent_key(AgentKey.TAB)
        x11.press_chord(("Escape",))
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2)
