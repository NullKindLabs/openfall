"""Windows 11 adapter tests.

Non-Windows runs only exercise import/guard behavior; real UI Automation tests
run on Windows CI. Set WINDWAKE_TEST_REAL_WINDOWS=1 on an interactive Windows
11 desktop to require launching Notepad/Calculator through UI Automation.
"""

import os
import sys
import time

import pytest

from windwake_desktop.core.types import AgentKey, AgentStep, Problem

WINDOWS = sys.platform == "win32"
REAL = WINDOWS and os.environ.get("WINDWAKE_TEST_REAL_WINDOWS") == "1"


def test_windows_adapter_imports_and_guards_on_non_windows():
    from windwake_desktop.platform import windows

    adapter = windows.WindowsDesktopAdapter()
    if WINDOWS:
        caps = {c.id: c for c in adapter.capabilities()}
        assert {"control", "input", "observation", "hotkey"} <= set(caps)
        assert caps["observation"].status == "ready"
        assert "background collection" in caps["observation"].detail.lower() or "not implemented" in caps["observation"].detail.lower()
        adapter.shutdown()
        return
    caps = adapter.capabilities()
    assert len(caps) == 1 and caps[0].id == "control" and caps[0].status == "unavailable"
    with pytest.raises(Exception):
        adapter.observe()
    assert adapter.front_app_name() is None
    adapter.shutdown()


@pytest.mark.skipif(not WINDOWS, reason="Windows-only UI Automation tests")
def test_windows_friendly_names_and_chords_cover_agent_keys():
    from windwake_desktop.platform import windows

    assert windows._friendly_name("Untitled - Notepad", r"C:\Windows\System32\notepad.exe", "Notepad") == "Notepad"
    assert windows._friendly_name("Calculator", r"C:\Windows\System32\ApplicationFrameHost.exe", "ApplicationFrameWindow") == "Calculator"
    assert windows._friendly_name("Settings", r"C:\Windows\ImmersiveControlPanel\SystemSettings.exe", "ApplicationFrameWindow") == "Settings"
    assert windows._friendly_name("Command Prompt", r"C:\Windows\System32\cmd.exe", "ConsoleWindowClass") == "Command Prompt"
    assert windows._friendly_name("Mystery", r"C:\Apps\mystery-tool.exe", "SomeClass") == "Mystery Tool"
    for key in AgentKey:
        assert key in windows.WindowsDesktopAdapter._CHORDS


@pytest.mark.skipif(not WINDOWS, reason="Windows-only UI Automation tests")
def test_windows_catalog_excludes_blocked_apps_and_has_builtins():
    from windwake_desktop.platform import windows

    adapter = windows.WindowsDesktopAdapter()
    try:
        names = adapter.installed_apps()
        lowered = {name.lower() for name in names}
        for expected in ("notepad", "calculator"):
            assert expected in lowered
        for blocked in ("terminal", "windows terminal", "command prompt", "powershell", "settings", "registry editor", "1password", "keepassxc"):
            assert blocked not in lowered
        assert adapter.resolve_app("terminal") is None
        assert adapter.resolve_app("notepad") == "Notepad"
    finally:
        adapter.shutdown()


@pytest.mark.skipif(not WINDOWS, reason="Windows-only UI Automation tests")
def test_windows_uia_roundtrip_when_interactive():
    """Best-effort real UIA roundtrip; requires an interactive desktop session."""
    from windwake_desktop.platform import windows

    adapter = windows.WindowsDesktopAdapter()
    try:
        caps = {c.id: c for c in adapter.capabilities()}
        if caps["control"].status != "ready":
            pytest.skip("UI Automation is not available in this Windows session: " + caps["control"].detail)
        if not REAL:
            pytest.skip("set WINDWAKE_TEST_REAL_WINDOWS=1 to launch real windows")
        # Open Calculator through the adapter, read its controls, then close it.
        adapter.perform(AgentStep.open("Calculator"), windows.ScreenState(app="Desktop", window="", lines=()))
        target = adapter._target_hwnd
        assert target, "Calculator window was not found"
        time.sleep(0.5)
        state = adapter.observe()
        assert "calculator" in state.app.lower()
        rendered = state.rendered
        assert len(rendered) > 5
        # Close the Calculator window we opened.
        try:
            import ctypes

            ctypes.windll.user32.PostMessageW(ctypes.c_void_p(target), 0x0010, 0, 0)
        except Exception:
            pass
        # Open Notepad and verify Text/Edit/Document area is recognized as something readable.
        adapter.perform(AgentStep.open("Notepad"), windows.ScreenState(app="Desktop", window="", lines=()))
        target2 = adapter._target_hwnd
        assert target2
        time.sleep(0.6)
        state2 = adapter.observe()
        assert "notepad" in state2.app.lower()
        assert state2.rendered
        try:
            import ctypes

            ctypes.windll.user32.PostMessageW(ctypes.c_void_p(target2), 0x0010, 0, 0)
        except Exception:
            pass
    finally:
        adapter.shutdown()
