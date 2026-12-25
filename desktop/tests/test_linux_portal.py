import sys
import time

import pytest

from mock_portal import MockPortal
from windwake_desktop.platform.linux_portals import PortalClient, PortalError

pytestmark = pytest.mark.skipif(not sys.platform.startswith("linux"), reason="Linux portal tests")


def test_real_portal_introspection_is_truthful():
    try:
        client = PortalClient()
    except PortalError:
        pytest.skip("no session bus portal available")
    try:
        if not client.has_portal():
            pytest.skip("no XDG desktop portal on this session bus")
        summary = client.summary()
        assert isinstance(summary["portal_available"], bool)
        assert isinstance(summary["remote_desktop"]["available"], bool)
        assert isinstance(summary["global_shortcuts"], bool)
        # Introspection must not start a session or prompt the user.
        assert client.remote_session_active() is False
    finally:
        client.close()


def test_mock_portal_remote_desktop_handshake_and_key_injection():
    portal = MockPortal()
    portal.start()
    client = PortalClient(bus_address=portal.address)
    try:
        assert client.has_portal() is True
        assert client.remote_desktop_info() == {"available": True, "version": 2, "device_types": 7}
        assert client.global_shortcuts_available() is True
        # No session should be requested until the first key press.
        assert not any(name.startswith("RemoteDesktop.") for name, _ in portal.calls)
        client.press_evdev_chord((29, 20))  # Ctrl+T
        names = [name for name, _ in portal.calls]
        assert names[:3] == ["RemoteDesktop.CreateSession", "RemoteDesktop.SelectDevices", "RemoteDesktop.Start"]
        select = [value for name, value in portal.calls if name == "RemoteDesktop.SelectDevices"][0]
        assert select["options"]["types"] == 1
        assert select["options"]["persist_mode"] == 1
        start = [value for name, value in portal.calls if name == "RemoteDesktop.Start"][0]
        assert start["parent"] == ""
        # Chord pressed and released in reverse order.
        assert [event[1:] for event in portal.key_events] == [(29, 1), (20, 1), (20, 0), (29, 0)]
        assert all(event[0] == select["session"] for event in portal.key_events)
        # Second key reuses the session (no new CreateSession).
        portal.calls.clear()
        client.press_evdev_chord((28,))
        names = [name for name, _ in portal.calls]
        assert "RemoteDesktop.CreateSession" not in names
        assert [event[1:] for event in portal.key_events[-2:]] == [(28, 1), (28, 0)]
        client.close_remote_keyboard()
        assert select["session"] in portal.closed_sessions
        assert client.remote_session_active() is False
    finally:
        client.close()
        portal.stop()


def test_mock_portal_denies_remote_desktop_without_crashing():
    portal = MockPortal(start_response=1)
    portal.start()
    client = PortalClient(bus_address=portal.address)
    try:
        with pytest.raises(PortalError) as info:
            client.press_evdev_chord((28,))
        assert info.value.kind == "portal_cancelled"
        assert "cancelled or denied" in str(info.value)
        assert client.remote_session_active() is False
        # Session was cleaned up on denial.
        assert portal.closed_sessions
        # A later attempt can try again (the client does not cache the denial as a session).
        with pytest.raises(PortalError):
            client.press_evdev_chord((28,))
    finally:
        client.close()
        portal.stop()


def test_mock_portal_global_shortcut_bind_and_activation():
    portal = MockPortal()
    portal.start()
    client = PortalClient(bus_address=portal.address)
    activated = []
    try:
        triggers = client.bind_global_shortcut(
            "toggle-bar",
            "Open the Windwake bar",
            "CTRL+ALT+SPACE",
            lambda: activated.append(time.monotonic()),
        )
        assert triggers == {"toggle-bar": "CTRL+ALT+SPACE"}
        bind = [value for name, value in portal.calls if name == "GlobalShortcuts.BindShortcuts"][0]
        assert bind["shortcuts"][0][0] == "toggle-bar"
        assert bind["shortcuts"][0][1]["description"] == "Open the Windwake bar"
        session = bind["session"]
        portal.emit_activated(session, "toggle-bar")
        deadline = time.monotonic() + 2.0
        while not activated and time.monotonic() < deadline:
            time.sleep(0.02)
        assert len(activated) == 1
        # A shortcut activation for another session id is ignored.
        portal.emit_activated("/org/freedesktop/portal/desktop/session/other", "toggle-bar")
        time.sleep(0.15)
        assert len(activated) == 1
        client.close_global_shortcuts()
        assert session in portal.closed_sessions
    finally:
        client.close()
        portal.stop()


def test_mock_portal_global_shortcut_denied():
    portal = MockPortal(bind_response=1)
    portal.start()
    client = PortalClient(bus_address=portal.address)
    try:
        with pytest.raises(PortalError) as info:
            client.bind_global_shortcut("toggle-bar", "Open bar", "CTRL+ALT+SPACE", lambda: None)
        assert info.value.kind == "portal_cancelled"
        # Session cleaned up and not kept as bound.
        assert portal.closed_sessions
    finally:
        client.close()
        portal.stop()


def test_non_portal_bus_reports_unavailable():
    portal = MockPortal()
    portal.start()
    try:
        # A fresh private bus has no org.freedesktop.portal.Desktop owner.
        import subprocess

        daemon = subprocess.Popen(
            ["dbus-daemon", "--session", "--print-address=1", "--nofork", "--nopidfile"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        address = daemon.stdout.readline().strip()
        try:
            client = PortalClient(bus_address=address)
            assert client.has_portal() is False
            assert client.remote_desktop_info()["available"] is False
            assert client.global_shortcuts_available() is False
            with pytest.raises(PortalError):
                client.ensure_remote_keyboard()
        finally:
            daemon.terminate()
            daemon.wait(timeout=2)
    finally:
        portal.stop()
