"""XDG Desktop Portal clients for Wayland input and global shortcuts.

Uses Gio (PyGObject) against `org.freedesktop.portal.Desktop` over the session
bus. Every session is user-mediated: the portal shows its own system dialog
before granting RemoteDesktop keyboard access or binding a global shortcut.
Sessions persist only in memory for the lifetime of this process.

All D-Bus signal subscriptions run on one private GLib main loop thread so
callbacks work under Qt's event loop and requests from different threads never
race on the process default main context. Callbacks (global shortcut
activation) are invoked on that portal thread; UI code must marshal them into
its own main thread.
"""

from __future__ import annotations

import threading
import time
from typing import Any, Callable, Optional

from ..core.types import Problem
from .keys import EVDEV_CHORDS, EVDEV_PAGE_DOWN, EVDEV_PAGE_UP

PORTAL_BUS_NAME = "org.freedesktop.portal.Desktop"
PORTAL_OBJECT_PATH = "/org/freedesktop/portal/desktop"
REQUEST_INTERFACE = "org.freedesktop.portal.Request"
REMOTE_DESKTOP_INTERFACE = "org.freedesktop.portal.RemoteDesktop"
GLOBAL_SHORTCUTS_INTERFACE = "org.freedesktop.portal.GlobalShortcuts"
SESSION_INTERFACE = "org.freedesktop.portal.Session"


class PortalError(Problem):
    def __init__(self, kind: str, message: str) -> None:
        super().__init__(message)
        self.kind = kind
        self.message = message


def _unpack_value(value: Any) -> Any:
    try:
        from gi.repository import GLib

        if isinstance(value, GLib.Variant):
            return value.unpack()
    except Exception:
        pass
    return value


class PortalClient:
    def __init__(
        self,
        connection: Any = None,
        bus_address: Optional[str] = None,
        bus_name: str = PORTAL_BUS_NAME,
        object_path: str = PORTAL_OBJECT_PATH,
    ) -> None:
        self.bus_name = bus_name
        self.object_path = object_path
        self._conn = connection
        self._bus_address = bus_address
        self._lock = threading.RLock()
        self._request_counter = 0
        self._remote_session: Optional[str] = None
        self._restore_token: Optional[str] = None
        self._global_session: Optional[str] = None
        self._global_subscription: Optional[int] = None
        self._global_activated: Optional[Callable[[], None]] = None
        self._global_session_handle_cb: Optional[Callable[[str], None]] = None
        self._introspection: dict[str, bool] = {}
        self._signal_context = None
        self._signal_loop = None
        self._signal_ready = threading.Event()
        self._signal_thread: Optional[threading.Thread] = None
        self._connect()
        self._start_signal_loop()

    # Connection and signal loop --------------------------------------------
    def _connect(self) -> None:
        from gi.repository import Gio

        if self._conn is not None:
            return
        try:
            if self._bus_address:
                flags = Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION
                self._conn = Gio.DBusConnection.new_for_address_sync(self._bus_address, flags, None, None)
            else:
                self._conn = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        except Exception as exc:
            raise PortalError("unavailable", f"The desktop portal bus is unavailable: {exc}") from exc

    def _start_signal_loop(self) -> None:
        from gi.repository import GLib

        self._signal_context = GLib.MainContext.new()
        self._signal_loop = GLib.MainLoop.new(self._signal_context, False)

        def run() -> None:
            self._signal_context.push_thread_default()
            self._signal_ready.set()
            try:
                self._signal_loop.run()
            finally:
                self._signal_context.pop_thread_default()

        self._signal_thread = threading.Thread(target=run, name="windwake-portal-signals", daemon=True)
        self._signal_thread.start()
        self._signal_ready.wait(2.0)

    @property
    def connection(self) -> Any:
        return self._conn

    def _run_on_loop(self, fn: Callable[[], Any], timeout: float = 5.0) -> Any:
        from gi.repository import GLib

        if self._signal_loop is None or not self._signal_ready.is_set():
            raise PortalError("unavailable", "The portal signal loop is not running.")
        holder: dict[str, Any] = {}
        done = threading.Event()

        def invoke(*_args):
            try:
                holder["value"] = fn()
            except BaseException as exc:  # propagate to caller
                holder["error"] = exc
            finally:
                done.set()
            return False

        source = GLib.idle_source_new()
        source.set_callback(invoke)
        source.attach(self._signal_context)
        self._signal_context.wakeup()
        if not done.wait(timeout):
            raise PortalError("timeout", "The desktop portal signal loop did not respond.")
        if "error" in holder:
            raise holder["error"]
        return holder.get("value")

    # Low-level calls --------------------------------------------------------
    def _call(self, interface: str, method: str, parameters: Any, reply_type: str, timeout_ms: int = 25000) -> Any:
        from gi.repository import Gio, GLib

        try:
            expected = GLib.VariantType.new(reply_type) if reply_type else None
            return self._conn.call_sync(
                self.bus_name,
                self.object_path,
                interface,
                method,
                parameters,
                expected,
                Gio.DBusCallFlags.NONE,
                timeout_ms,
                None,
            )
        except GLib.Error as exc:
            raise PortalError("dbus", f"The desktop portal call {method} failed: {exc.message}") from exc
        except Exception as exc:
            raise PortalError("dbus", f"The desktop portal call {method} failed: {exc}") from exc

    def has_portal(self) -> bool:
        from gi.repository import Gio, GLib

        try:
            reply = self._conn.call_sync(
                "org.freedesktop.DBus",
                "/org/freedesktop/DBus",
                "org.freedesktop.DBus",
                "NameHasOwner",
                GLib.Variant("(s)", (self.bus_name,)),
                GLib.VariantType.new("(b)"),
                Gio.DBusCallFlags.NONE,
                1500,
                None,
            )
            return bool(reply.unpack()[0])
        except Exception:
            return False

    def introspect_interface(self, interface: str) -> bool:
        if interface in self._introspection:
            return self._introspection[interface]
        from gi.repository import Gio

        try:
            reply = self._call("org.freedesktop.DBus.Introspectable", "Introspect", None, "(s)", timeout_ms=1500)
            xml = reply.unpack()[0]
            node = Gio.DBusNodeInfo.new_for_xml(xml)
            available = node.lookup_interface(interface) is not None
        except Exception:
            available = False
        self._introspection[interface] = available
        return available

    def _interface_property(self, interface: str, name: str) -> Any:
        from gi.repository import GLib

        try:
            reply = self._call(
                "org.freedesktop.DBus.Properties",
                "Get",
                GLib.Variant("(ss)", (interface, name)),
                "(v)",
                timeout_ms=1500,
            )
            return _unpack_value(reply.unpack()[0])
        except PortalError:
            return None

    # Portal request helper --------------------------------------------------
    def _request(self, interface: str, method: str, make_params: Callable[[str], Any], timeout: float = 150.0) -> dict:
        from gi.repository import Gio, GLib

        sender = self._conn.get_unique_name() or ":0.0"
        sender_token = sender.lstrip(":").replace(".", "_")
        with self._lock:
            self._request_counter += 1
            number = self._request_counter
        token = f"windwake{number}"
        request_path = f"/org/freedesktop/portal/desktop/request/{sender_token}/{token}"

        state: dict[str, Any] = {"response": None, "results": {}, "timed_out": False}
        response_event = threading.Event()
        subscriptions: list[int] = []

        def on_signal(connection, sender_name, object_path, interface_name, signal_name, parameters):
            if interface_name != REQUEST_INTERFACE or signal_name != "Response":
                return
            try:
                response, results = parameters.unpack()
            except Exception:
                response, results = 2, {}
            state["response"] = int(response)
            state["results"] = results if isinstance(results, dict) else {}
            response_event.set()

        def subscribe_primary() -> int:
            subscription = self._conn.signal_subscribe(
                self.bus_name,
                REQUEST_INTERFACE,
                "Response",
                request_path,
                None,
                Gio.DBusSignalFlags.NONE,
                on_signal,
            )
            subscriptions.append(subscription)
            return subscription

        try:
            self._run_on_loop(subscribe_primary)
            params = make_params(token)
            reply = self._call(interface, method, params, "(o)", timeout_ms=20000)
            returned_path = reply.unpack()[0]
            if returned_path != request_path:
                def subscribe_second() -> int:
                    subscription = self._conn.signal_subscribe(
                        self.bus_name,
                        REQUEST_INTERFACE,
                        "Response",
                        returned_path,
                        None,
                        Gio.DBusSignalFlags.NONE,
                        on_signal,
                    )
                    subscriptions.append(subscription)
                    return subscription

                self._run_on_loop(subscribe_second)
            if state["response"] is None and not response_event.wait(timeout):
                state["timed_out"] = True
        finally:
            def unsubscribe_all() -> None:
                for subscription in subscriptions:
                    try:
                        self._conn.signal_unsubscribe(subscription)
                    except Exception:
                        pass

            try:
                self._run_on_loop(unsubscribe_all, timeout=2.0)
            except PortalError:
                pass

        if state["timed_out"]:
            raise PortalError("timeout", "The desktop portal request timed out.")
        response = state["response"]
        if response == 1:
            raise PortalError("portal_cancelled", "The system portal request was cancelled or denied.")
        if response != 0:
            raise PortalError("portal_denied", "The system portal did not allow this request.")
        return state["results"]

    # Availability -----------------------------------------------------------
    def remote_desktop_info(self) -> dict[str, Any]:
        if not self.has_portal() or not self.introspect_interface(REMOTE_DESKTOP_INTERFACE):
            return {"available": False, "version": 0, "device_types": 0}
        version = self._interface_property(REMOTE_DESKTOP_INTERFACE, "version")
        devices = self._interface_property(REMOTE_DESKTOP_INTERFACE, "AvailableDeviceTypes")
        return {
            "available": True,
            "version": int(version) if isinstance(version, (int, float)) else 0,
            "device_types": int(devices) if isinstance(devices, (int, float)) else 0,
        }

    def global_shortcuts_available(self) -> bool:
        return self.has_portal() and self.introspect_interface(GLOBAL_SHORTCUTS_INTERFACE)

    # RemoteDesktop keyboard session ----------------------------------------
    def remote_session_active(self) -> bool:
        return self._remote_session is not None

    def ensure_remote_keyboard(self) -> str:
        with self._lock:
            if self._remote_session:
                return self._remote_session
            from gi.repository import GLib

            created = self._request(
                REMOTE_DESKTOP_INTERFACE,
                "CreateSession",
                lambda token: GLib.Variant("(a{sv})", ({"handle_token": GLib.Variant("s", token)},)),
            )
            session = _unpack_value(created.get("session_handle"))
            if not isinstance(session, str) or not session.startswith("/"):
                raise PortalError("portal_invalid", "The desktop portal did not return a session handle.")

            def select_params(token: str):
                options: dict[str, Any] = {
                    "handle_token": GLib.Variant("s", token),
                    "types": GLib.Variant("u", 1),  # KEYBOARD
                    "persist_mode": GLib.Variant("u", 1),  # while this app runs
                }
                if self._restore_token:
                    options["restore_token"] = GLib.Variant("s", self._restore_token)
                return GLib.Variant("(oa{sv})", (session, options))

            try:
                self._request(REMOTE_DESKTOP_INTERFACE, "SelectDevices", select_params)

                def start_params(token: str):
                    return GLib.Variant("(osa{sv})", (session, "", {"handle_token": GLib.Variant("s", token)}))

                started = self._request(REMOTE_DESKTOP_INTERFACE, "Start", start_params, timeout=180.0)
            except PortalError:
                self._close_session_path(session)
                raise
            restore = started.get("restore_token")
            if isinstance(restore, str) and restore:
                self._restore_token = restore
            devices = started.get("devices", 1)
            if isinstance(devices, int) and not (devices & 1):
                self._close_session_path(session)
                raise PortalError("portal_denied", "The desktop portal did not grant keyboard control.")
            self._remote_session = session
            return session

    def _close_session_path(self, session: str) -> None:
        try:
            from gi.repository import GLib

            self._conn.call_sync(
                self.bus_name,
                session,
                SESSION_INTERFACE,
                "Close",
                GLib.Variant("(a{sv})", ({},)),
                None,
                0,
                1500,
                None,
            )
        except Exception:
            pass

    def _notify_key(self, session: str, keycode: int, state: int) -> None:
        from gi.repository import GLib

        self._call(
            REMOTE_DESKTOP_INTERFACE,
            "NotifyKeyboardKeycode",
            GLib.Variant("(oa{sv}iu)", (session, {}, int(keycode), int(state))),
            "",
            timeout_ms=2500,
        )

    def press_evdev_chord(self, codes: tuple[int, ...]) -> None:
        with self._lock:
            try:
                session = self.ensure_remote_keyboard()
                for code in codes:
                    self._notify_key(session, code, 1)
                    time.sleep(0.015)
                for code in reversed(codes):
                    self._notify_key(session, code, 0)
                    time.sleep(0.015)
            except PortalError as exc:
                if exc.kind == "dbus":
                    # The session may have been revoked or the portal restarted.
                    self._remote_session = None
                raise

    def press_agent_key(self, key) -> None:
        self.press_evdev_chord(EVDEV_CHORDS[key])

    def scroll_evdev(self, direction: str) -> None:
        self.press_evdev_chord((EVDEV_PAGE_UP if direction == "up" else EVDEV_PAGE_DOWN,))

    def close_remote_keyboard(self) -> None:
        with self._lock:
            session = self._remote_session
            self._remote_session = None
        if session:
            self._close_session_path(session)

    # GlobalShortcuts --------------------------------------------------------
    def bind_global_shortcut(
        self,
        shortcut_id: str,
        description: str,
        preferred_trigger: str,
        on_activated: Callable[[], None],
        on_session: Optional[Callable[[str], None]] = None,
    ) -> dict[str, str]:
        """Ask the portal to bind a shortcut. Shows the system dialog on first use."""
        from gi.repository import Gio, GLib

        if not self.global_shortcuts_available():
            raise PortalError("unavailable", "Global shortcuts are not available in this desktop portal.")
        with self._lock:
            if self._global_session:
                raise PortalError("already_bound", "A global shortcut session is already bound.")
            created = self._request(
                GLOBAL_SHORTCUTS_INTERFACE,
                "CreateSession",
                lambda token: GLib.Variant("(a{sv})", ({"handle_token": GLib.Variant("s", token)},)),
            )
            session = _unpack_value(created.get("session_handle"))
            if not isinstance(session, str) or not session.startswith("/"):
                raise PortalError("portal_invalid", "The desktop portal did not return a shortcuts session.")

            def on_signal(connection, sender_name, object_path, interface_name, signal_name, parameters):
                if interface_name != GLOBAL_SHORTCUTS_INTERFACE or signal_name != "Activated":
                    return
                try:
                    args = parameters.unpack()
                except Exception:
                    return
                if len(args) < 2:
                    return
                signal_session, signal_id = args[0], args[1]
                callback = self._global_activated
                if signal_session == self._global_session and signal_id == shortcut_id and callback is not None:
                    try:
                        callback()
                    except Exception:
                        pass

            def subscribe() -> int:
                subscription = self._conn.signal_subscribe(
                    self.bus_name,
                    GLOBAL_SHORTCUTS_INTERFACE,
                    "Activated",
                    self.object_path,
                    None,
                    Gio.DBusSignalFlags.NONE,
                    on_signal,
                )
                self._global_subscription = subscription
                return subscription

            self._global_session = session
            self._global_activated = on_activated
            try:
                self._run_on_loop(subscribe)

                def bind_params(token: str):
                    shortcuts = [
                        (
                            shortcut_id,
                            {
                                "description": GLib.Variant("s", description),
                                "preferred_trigger": GLib.Variant("s", preferred_trigger),
                            },
                        )
                    ]
                    return GLib.Variant(
                        "(oa(sa{sv})sa{sv})",
                        (session, shortcuts, "", {"handle_token": GLib.Variant("s", token)}),
                    )

                results = self._request(GLOBAL_SHORTCUTS_INTERFACE, "BindShortcuts", bind_params, timeout=180.0)
            except PortalError:
                self._cleanup_global(session, keep_session=False)
                raise
            if on_session:
                on_session(session)
            triggers: dict[str, str] = {}
            raw = results.get("shortcuts") or []
            if isinstance(raw, list):
                for entry in raw:
                    if isinstance(entry, (list, tuple)) and len(entry) == 2:
                        sid, props = entry
                        if isinstance(props, dict):
                            trigger = _unpack_value(props.get("trigger_description", ""))
                            if isinstance(trigger, str):
                                triggers[str(sid)] = trigger
            return triggers

    def _cleanup_global(self, session: str, keep_session: bool = True) -> None:
        subscription = self._global_subscription
        self._global_subscription = None
        self._global_activated = None
        if not keep_session:
            self._global_session = None
        if subscription is not None:
            def unsubscribe() -> None:
                try:
                    self._conn.signal_unsubscribe(subscription)
                except Exception:
                    pass

            try:
                self._run_on_loop(unsubscribe, timeout=2.0)
            except PortalError:
                pass
        if not keep_session and session:
            self._close_session_path(session)

    def close_global_shortcuts(self) -> None:
        with self._lock:
            session = self._global_session
            self._global_session = None
        self._cleanup_global(session or "", keep_session=True)
        if session:
            self._close_session_path(session)

    def close(self) -> None:
        self.close_remote_keyboard()
        self.close_global_shortcuts()

    def shutdown(self) -> None:
        """Close sessions and stop the portal signal thread."""
        try:
            self.close()
        except Exception:
            pass
        try:
            if self._signal_loop is not None:
                self._signal_loop.quit()
        except Exception:
            pass
        if self._signal_thread is not None and self._signal_thread.is_alive():
            self._signal_thread.join(timeout=1.0)

    # Diagnostics ------------------------------------------------------------
    def summary(self) -> dict[str, Any]:
        remote = self.remote_desktop_info()
        return {
            "portal_available": self.has_portal(),
            "remote_desktop": remote,
            "global_shortcuts": self.global_shortcuts_available(),
        }
