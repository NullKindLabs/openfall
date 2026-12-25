"""Private D-Bus mock of org.freedesktop.portal.Desktop for offline portal tests."""

from __future__ import annotations

import subprocess
import threading
import time
from typing import Any, Optional

PORTAL_XML = """
<node>
  <interface name="org.freedesktop.portal.RemoteDesktop">
    <method name="CreateSession">
      <arg type="a{sv}" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <method name="SelectDevices">
      <arg type="o" direction="in"/>
      <arg type="a{sv}" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <method name="Start">
      <arg type="o" direction="in"/>
      <arg type="s" direction="in"/>
      <arg type="a{sv}" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <method name="NotifyKeyboardKeycode">
      <arg type="o" direction="in"/>
      <arg type="a{sv}" direction="in"/>
      <arg type="i" direction="in"/>
      <arg type="u" direction="in"/>
    </method>
    <property name="version" type="u" access="read"/>
    <property name="AvailableDeviceTypes" type="u" access="read"/>
  </interface>
  <interface name="org.freedesktop.portal.GlobalShortcuts">
    <method name="CreateSession">
      <arg type="a{sv}" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <method name="BindShortcuts">
      <arg type="o" direction="in"/>
      <arg type="a(sa{sv})" direction="in"/>
      <arg type="s" direction="in"/>
      <arg type="a{sv}" direction="in"/>
      <arg type="o" direction="out"/>
    </method>
    <signal name="Activated">
      <arg type="o"/>
      <arg type="s"/>
      <arg type="t"/>
      <arg type="a{sv}"/>
    </signal>
    <property name="version" type="u" access="read"/>
  </interface>
  <interface name="org.freedesktop.portal.Session">
    <method name="Close">
      <arg type="a{sv}" direction="in"/>
    </method>
  </interface>
  <interface name="org.freedesktop.portal.Request">
    <signal name="Response">
      <arg type="u"/>
      <arg type="a{sv}"/>
    </signal>
  </interface>
</node>
"""


class MockPortal:
    def __init__(self, start_response: int = 0, bind_response: int = 0, bind_trigger: str = "CTRL+ALT+SPACE"):
        self.start_response = start_response
        self.bind_response = bind_response
        self.bind_trigger = bind_trigger
        self.calls: list[tuple[str, Any]] = []
        self.key_events: list[tuple[str, int, int]] = []
        self.closed_sessions: list[str] = []
        self._lock = threading.Lock()
        self._daemon: Optional[subprocess.Popen] = None
        self.address = ""
        self._loop = None
        self._thread = None
        self._conn = None
        self._ready = threading.Event()
        self._error: Optional[BaseException] = None
        self._session_counter = 0

    def start(self) -> None:
        self._daemon = subprocess.Popen(
            ["dbus-daemon", "--session", "--print-address=1", "--nofork", "--nopidfile"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        assert self._daemon.stdout is not None
        self.address = self._daemon.stdout.readline().strip()
        if not self.address:
            raise RuntimeError("dbus-daemon did not print an address")
        self._thread = threading.Thread(target=self._run, name="mock-portal", daemon=True)
        self._thread.start()
        if not self._ready.wait(5):
            raise RuntimeError("mock portal did not start")
        if self._error:
            raise self._error

    def _run(self) -> None:
        try:
            from gi.repository import Gio, GLib

            context = GLib.MainContext.new()
            context.push_thread_default()
            flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
            conn = Gio.DBusConnection.new_for_address_sync(self.address, flags, None, None)
            self._conn = conn
            reply = conn.call_sync(
                "org.freedesktop.DBus",
                "/org/freedesktop/DBus",
                "org.freedesktop.DBus",
                "RequestName",
                GLib.Variant("(su)", ("org.freedesktop.portal.Desktop", 0x4)),
                GLib.VariantType.new("(u)"),
                Gio.DBusCallFlags.NONE,
                2000,
                None,
            )
            node = Gio.DBusNodeInfo.new_for_xml(PORTAL_XML)
            self._node = node
            ifaces = {iface.name: iface for iface in node.interfaces}
            self._handlers = []
            self._handlers.append(
                conn.register_object(
                    "/org/freedesktop/portal/desktop",
                    ifaces["org.freedesktop.portal.RemoteDesktop"],
                    self._on_remote_call,
                    self._on_property_get,
                    None,
                )
            )
            self._handlers.append(
                conn.register_object(
                    "/org/freedesktop/portal/desktop",
                    ifaces["org.freedesktop.portal.GlobalShortcuts"],
                    self._on_global_call,
                    self._on_property_get,
                    None,
                )
            )
            for session_path in (
                "/org/freedesktop/portal/desktop/session/mock/s1",
                "/org/freedesktop/portal/desktop/session/mock/s2",
            ):
                self._handlers.append(
                    conn.register_object(session_path, ifaces["org.freedesktop.portal.Session"], self._on_session_call, None, None)
                )
            self._loop = GLib.MainLoop.new(context, False)
            self._ready.set()
            self._loop.run()
            context.pop_thread_default()
        except BaseException as exc:
            self._error = exc
            self._ready.set()

    def stop(self) -> None:
        try:
            if self._loop is not None:
                self._loop.quit()
        except Exception:
            pass
        if self._daemon is not None:
            self._daemon.terminate()
            try:
                self._daemon.wait(timeout=2)
            except Exception:
                self._daemon.kill()
        if self._daemon is not None and self._daemon.stdout is not None:
            try:
                self._daemon.stdout.close()
            except Exception:
                pass

    # Helpers ---------------------------------------------------------------
    def _record(self, name: str, value: Any = None) -> None:
        with self._lock:
            self.calls.append((name, value))

    def _token(self, options: dict) -> str:
        token = options.get("handle_token", "mock")
        if hasattr(token, "unpack"):
            token = token.unpack()
        return str(token)

    def _sender_token(self, sender: str) -> str:
        return (sender or ":0.0").lstrip(":").replace(".", "_")

    def _schedule_response(self, sender: str, token: str, response: int, results: dict) -> None:
        from gi.repository import GLib

        path = f"/org/freedesktop/portal/desktop/request/{self._sender_token(sender)}/{token}"
        try:
            self._conn.emit_signal(
                None,
                path,
                "org.freedesktop.portal.Request",
                "Response",
                GLib.Variant("(ua{sv})", (response, results)),
            )
        except Exception:
            pass

    def _new_session(self) -> str:
        with self._lock:
            self._session_counter += 1
            number = self._session_counter
        return f"/org/freedesktop/portal/desktop/session/mock/s{number}"

    # RemoteDesktop ---------------------------------------------------------
    def _on_remote_call(self, connection, sender, object_path, interface_name, method_name, parameters, invocation):
        from gi.repository import GLib

        if method_name == "CreateSession":
            (options,) = parameters.unpack()
            options = options or {}
            token = self._token(options)
            session = self._new_session()
            self._record("RemoteDesktop.CreateSession", {"options": options, "session": session})
            invocation.return_value(GLib.Variant("(o)", (f"/org/freedesktop/portal/desktop/request/{self._sender_token(sender)}/{token}",)))
            self._schedule_response(sender, token, 0, {"session_handle": GLib.Variant("s", session)})
            return
        if method_name == "SelectDevices":
            session, options = parameters.unpack()
            options = options or {}
            token = self._token(options)
            self._record("RemoteDesktop.SelectDevices", {"session": session, "options": options})
            invocation.return_value(GLib.Variant("(o)", (f"/org/freedesktop/portal/desktop/request/{self._sender_token(sender)}/{token}",)))
            self._schedule_response(sender, token, 0, {})
            return
        if method_name == "Start":
            session, parent, options = parameters.unpack()
            options = options or {}
            token = self._token(options)
            self._record("RemoteDesktop.Start", {"session": session, "parent": parent, "options": options})
            invocation.return_value(GLib.Variant("(o)", (f"/org/freedesktop/portal/desktop/request/{self._sender_token(sender)}/{token}",)))
            if self.start_response == 0:
                self._schedule_response(
                    sender,
                    token,
                    0,
                    {"devices": GLib.Variant("u", 1), "restore_token": GLib.Variant("s", "mock-restore")},
                )
            else:
                self._schedule_response(sender, token, self.start_response, {})
            return
        if method_name == "NotifyKeyboardKeycode":
            session, options, keycode, state = parameters.unpack()
            self.key_events.append((session, int(keycode), int(state)))
            self._record("RemoteDesktop.NotifyKeyboardKeycode", (session, int(keycode), int(state)))
            invocation.return_value(None)
            return
        invocation.return_value(None)

    # GlobalShortcuts -------------------------------------------------------
    def _on_global_call(self, connection, sender, object_path, interface_name, method_name, parameters, invocation):
        from gi.repository import GLib

        if method_name == "CreateSession":
            (options,) = parameters.unpack()
            options = options or {}
            token = self._token(options)
            session = self._new_session()
            self._record("GlobalShortcuts.CreateSession", {"options": options, "session": session})
            invocation.return_value(GLib.Variant("(o)", (f"/org/freedesktop/portal/desktop/request/{self._sender_token(sender)}/{token}",)))
            self._schedule_response(sender, token, 0, {"session_handle": GLib.Variant("s", session)})
            return
        if method_name == "BindShortcuts":
            session, shortcuts, parent, options = parameters.unpack()
            options = options or {}
            token = self._token(options)
            self._record("GlobalShortcuts.BindShortcuts", {"session": session, "shortcuts": shortcuts, "parent": parent})
            invocation.return_value(GLib.Variant("(o)", (f"/org/freedesktop/portal/desktop/request/{self._sender_token(sender)}/{token}",)))
            if self.bind_response == 0:
                entries = []
                for shortcut_id, props in shortcuts:
                    entries.append((shortcut_id, {"trigger_description": GLib.Variant("s", self.bind_trigger)}))
                self._schedule_response(
                    sender, token, 0, {"shortcuts": GLib.Variant("a(sa{sv})", entries)}
                )
            else:
                self._schedule_response(sender, token, self.bind_response, {})
            return
        invocation.return_value(None)

    def emit_activated(self, session: str, shortcut_id: str = "toggle-bar") -> None:
        from gi.repository import GLib

        self._conn.emit_signal(
            None,
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.GlobalShortcuts",
            "Activated",
            GLib.Variant("(osta{sv})", (session, shortcut_id, 0, {})),
        )

    def _on_session_call(self, connection, sender, object_path, interface_name, method_name, parameters, invocation):
        if method_name == "Close":
            self.closed_sessions.append(object_path)
        invocation.return_value(None)

    def _on_property_get(self, connection, sender, object_path, interface_name, property_name):
        from gi.repository import GLib

        if property_name == "version":
            return GLib.Variant("u", 2 if "RemoteDesktop" in interface_name else 1)
        if property_name == "AvailableDeviceTypes":
            return GLib.Variant("u", 7)
        return None
