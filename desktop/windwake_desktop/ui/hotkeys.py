"""Ctrl+Alt+Space global hotkey: Win32 RegisterHotKey, X11 XGrabKey, Wayland portal bind."""

from __future__ import annotations

import ctypes
import os
import select
import sys
import threading
import time
from typing import Any, Callable, Optional

from PySide6.QtCore import QAbstractNativeEventFilter, QObject, Signal

HOTKEY_LABEL = "Ctrl+Alt+Space"


def _session_is_wayland() -> bool:
    return (os.environ.get("XDG_SESSION_TYPE") or "").strip().lower() == "wayland" or bool(os.environ.get("WAYLAND_DISPLAY"))


class _WindowsHotkey(QAbstractNativeEventFilter):
    HOTKEY_ID = 0x574B  # 'WK'
    WM_HOTKEY = 0x0312
    MOD_ALT = 0x0001
    MOD_CONTROL = 0x0002
    VK_SPACE = 0x20

    def __init__(self, callback: Callable[[], None]) -> None:
        super().__init__()
        self._callback = callback
        self._user32 = ctypes.WinDLL("user32", use_last_error=True)
        from ctypes import wintypes

        self._user32.RegisterHotKey.argtypes = [wintypes.HWND, ctypes.c_int, wintypes.UINT, wintypes.UINT]
        self._user32.RegisterHotKey.restype = wintypes.BOOL
        self._user32.UnregisterHotKey.argtypes = [wintypes.HWND, ctypes.c_int]
        self._user32.UnregisterHotKey.restype = wintypes.BOOL

    def register(self) -> bool:
        ok = self._user32.RegisterHotKey(None, self.HOTKEY_ID, self.MOD_CONTROL | self.MOD_ALT, self.VK_SPACE)
        return bool(ok)

    def unregister(self) -> None:
        try:
            self._user32.UnregisterHotKey(None, self.HOTKEY_ID)
        except Exception:
            pass

    def nativeEventFilter(self, eventType, message):  # noqa: N802
        try:
            if bytes(eventType) not in (b"windows_generic_MSG", b"windows_dispatcher_MSG"):
                return False, 0
            from ctypes import wintypes

            try:
                address = int(message)
            except Exception:
                address = ctypes.cast(message, ctypes.c_void_p).value
            if not address:
                return False, 0
            msg = ctypes.cast(address, ctypes.POINTER(wintypes.MSG)).contents
            if msg.message == self.WM_HOTKEY and int(msg.wParam) == self.HOTKEY_ID:
                self._callback()
                return True, 0
        except Exception:
            pass
        return False, 0


class _X11Hotkey(threading.Thread):
    """Passive XGrabKey on a dedicated Xlib connection with a wake pipe."""

    def __init__(self, callback: Callable[[], None]) -> None:
        super().__init__(name="windwake-x11-hotkey", daemon=True)
        self._callback = callback
        self._stop_read, self._stop_write = os.pipe()
        self.ready = threading.Event()
        self.ok = False
        self.error = ""
        self._x11 = None
        self._display = None
        self._keycode = 0
        self._root = 0
        self._grabs: list[int] = []
        self._lock = threading.Lock()

    def run(self) -> None:
        try:
            self._run()
        except Exception as exc:
            self.error = str(exc)
            self.ok = False
            self.ready.set()
        finally:
            try:
                os.close(self._stop_read)
            except OSError:
                pass
            try:
                os.close(self._stop_write)
            except OSError:
                pass

    def _run(self) -> None:
        try:
            x11 = ctypes.CDLL("libX11.so.6")
        except OSError:
            self.error = "libX11 is not available"
            self.ready.set()
            return
        self._x11 = x11
        x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        x11.XOpenDisplay.restype = ctypes.c_void_p
        x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
        x11.XStringToKeysym.argtypes = [ctypes.c_char_p]
        x11.XStringToKeysym.restype = ctypes.c_ulong
        x11.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
        x11.XKeysymToKeycode.restype = ctypes.c_uint
        x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
        x11.XDefaultRootWindow.restype = ctypes.c_ulong
        x11.XGrabKey.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_uint, ctypes.c_ulong, ctypes.c_int, ctypes.c_int, ctypes.c_int]
        x11.XUngrabKey.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_uint, ctypes.c_ulong]
        x11.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
        x11.XPending.argtypes = [ctypes.c_void_p]
        x11.XPending.restype = ctypes.c_int
        x11.XNextEvent.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        x11.XConnectionNumber.argtypes = [ctypes.c_void_p]
        x11.XConnectionNumber.restype = ctypes.c_int
        try:
            x11.XSetErrorHandler.argtypes = [ctypes.c_void_p]
            x11.XSetErrorHandler.restype = ctypes.c_void_p
        except AttributeError:
            pass

        errors: list[int] = []
        handler_type = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)

        def on_error(display, event):
            errors.append(1)
            return 0

        handler = handler_type(on_error)
        old_handler = None
        try:
            old_handler = x11.XSetErrorHandler(ctypes.cast(handler, ctypes.c_void_p))
        except Exception:
            old_handler = None

        display = x11.XOpenDisplay(None)
        if not display:
            if old_handler:
                x11.XSetErrorHandler(old_handler)
            self.error = "No X11 display"
            self.ready.set()
            return
        self._display = display
        try:
            keycode = int(x11.XKeysymToKeycode(display, x11.XStringToKeysym(b"space")))
            if not keycode:
                self.error = "No space keycode on this display"
                self.ready.set()
                return
            root = int(x11.XDefaultRootWindow(display))
            self._keycode = keycode
            self._root = root
            base_mods = 4 | 8  # ControlMask | Mod1Mask (Ctrl+Alt)
            mod_variants = (base_mods, base_mods | 2, base_mods | 16, base_mods | 18)  # include CapsLock / NumLock
            for mods in mod_variants:
                x11.XGrabKey(display, keycode, mods, root, 0, 1, 1)  # owner_events=False, GrabModeAsync
                self._grabs.append(mods)
            x11.XSync(display, 0)
            if errors:
                for mods in self._grabs:
                    x11.XUngrabKey(display, keycode, mods, root)
                x11.XSync(display, 0)
                self._grabs.clear()
                self.error = f"{HOTKEY_LABEL} is already in use on this X11 display"
                self.ready.set()
                return
            self.ok = True
            self.ready.set()
        finally:
            if old_handler:
                try:
                    x11.XSetErrorHandler(old_handler)
                except Exception:
                    pass

        class _XKeyEvent(ctypes.Structure):
            _fields_ = [
                ("type", ctypes.c_int),
                ("serial", ctypes.c_ulong),
                ("send_event", ctypes.c_int),
                ("display", ctypes.c_void_p),
                ("window", ctypes.c_ulong),
                ("root", ctypes.c_ulong),
                ("subwindow", ctypes.c_ulong),
                ("time", ctypes.c_ulong),
                ("x", ctypes.c_int),
                ("y", ctypes.c_int),
                ("x_root", ctypes.c_int),
                ("y_root", ctypes.c_int),
                ("state", ctypes.c_uint),
                ("keycode", ctypes.c_uint),
                ("same_screen", ctypes.c_int),
            ]

        event_buffer = (ctypes.c_ulong * 24)()
        x_fd = int(x11.XConnectionNumber(display))
        running = True
        while running:
            try:
                readable, _, _ = select.select([x_fd, self._stop_read], [], [], 0.25)
            except (OSError, ValueError):
                break
            if self._stop_read in readable:
                running = False
                break
            while x11.XPending(display) > 0:
                x11.XNextEvent(display, ctypes.byref(event_buffer))
                event = ctypes.cast(ctypes.byref(event_buffer), ctypes.POINTER(_XKeyEvent)).contents
                if event.type == 2 and int(event.keycode) == keycode:  # KeyPress
                    try:
                        self._callback()
                    except Exception:
                        pass
        self._cleanup_grabs()

    def _cleanup_grabs(self) -> None:
        with self._lock:
            if self._display and self._x11 and self._grabs:
                try:
                    for mods in self._grabs:
                        self._x11.XUngrabKey(self._display, self._keycode, mods, self._root)
                    self._x11.XSync(self._display, 0)
                except Exception:
                    pass
                self._grabs.clear()
            if self._display and self._x11:
                try:
                    self._x11.XCloseDisplay(self._display)
                except Exception:
                    pass
                self._display = None

    def stop(self) -> None:
        try:
            os.write(self._stop_write, b"x")
        except OSError:
            pass
        self.join(timeout=1.5)


class HotkeyManager(QObject):
    activated = Signal()
    statusChanged = Signal()

    def __init__(self, adapter: Any = None) -> None:
        super().__init__()
        self._adapter = adapter
        self._started = False
        self._windows_filter: Optional[_WindowsHotkey] = None
        self._x11_thread: Optional[_X11Hotkey] = None
        self._portal_bound = False
        self._portal_binding = False
        self._status = ""
        self._update_initial_status()

    def _is_windows(self) -> bool:
        return sys.platform == "win32"

    def _is_x11_linux(self) -> bool:
        return sys.platform.startswith("linux") and not _session_is_wayland() and bool(os.environ.get("DISPLAY"))

    def _is_wayland_linux(self) -> bool:
        return sys.platform.startswith("linux") and _session_is_wayland()

    def _update_initial_status(self) -> None:
        if self._is_wayland_linux():
            if self.portal_available():
                self._status = f"In-app shortcut only · {HOTKEY_LABEL}. Bind it globally with the system portal in Settings → General."
            else:
                self._status = f"In-app shortcut only · press {HOTKEY_LABEL} while a Windwake window is focused."
        else:
            self._status = f"In-app shortcut only · press {HOTKEY_LABEL} while a Windwake window is focused."

    def status_text(self) -> str:
        return self._status

    def portal_available(self) -> bool:
        if not self._is_wayland_linux() or self._adapter is None:
            return False
        try:
            method = getattr(self._adapter, "global_shortcut_available", None)
            return bool(method()) if callable(method) else False
        except Exception:
            return False

    def bind_portal(self) -> None:
        if self._portal_bound:
            return
        if not self.portal_available():
            raise RuntimeError("Global shortcuts are not available in this desktop session.")
        if self._portal_binding:
            return
        self._portal_binding = True
        self._status = "Waiting for system approval in the GlobalShortcuts portal…"
        self.statusChanged.emit()

        def on_activated() -> None:
            # Called on the portal signal thread; the Qt signal marshals safely.
            self.activated.emit()

        def work() -> None:
            try:
                triggers = self._adapter.bind_global_shortcut(on_activated)
                self._portal_bound = True
                trigger = ""
                if isinstance(triggers, dict):
                    trigger = triggers.get("toggle-bar", "")
                self._status = f"Global · Wayland GlobalShortcuts portal ({trigger or HOTKEY_LABEL})"
            except Exception as exc:
                self._status = f"In-app shortcut only · global binding was not granted ({exc})"
            finally:
                self._portal_binding = False
                self.statusChanged.emit()

        threading.Thread(target=work, name="windwake-bind-hotkey", daemon=True).start()

    def start(self) -> bool:
        if self._started:
            return True
        if self._is_windows():
            try:
                from PySide6.QtWidgets import QApplication

                app = QApplication.instance()
                if app is None:
                    return False
                event_filter = _WindowsHotkey(lambda: self.activated.emit())
                if not event_filter.register():
                    self._status = f"In-app shortcut only · {HOTKEY_LABEL} is in use by another app"
                    self.statusChanged.emit()
                    return False
                app.installNativeEventFilter(event_filter)
                self._windows_filter = event_filter
                self._started = True
                self._status = f"Global · Win32 RegisterHotKey ({HOTKEY_LABEL})"
                self.statusChanged.emit()
                return True
            except Exception as exc:
                self._status = f"In-app shortcut only · {exc}"
                self.statusChanged.emit()
                return False
        if self._is_x11_linux():
            thread = _X11Hotkey(lambda: self.activated.emit())
            thread.start()
            if not thread.ready.wait(2.0) or not thread.ok:
                thread.stop()
                self._status = f"In-app shortcut only · {thread.error or 'X11 key grab failed'}"
                self.statusChanged.emit()
                return False
            self._x11_thread = thread
            self._started = True
            self._status = f"Global · X11 key grab ({HOTKEY_LABEL})"
            self.statusChanged.emit()
            return True
        if self._is_wayland_linux():
            # Binding global shortcuts opens a system dialog, so only do it when the user asks.
            self._update_initial_status()
            self.statusChanged.emit()
            return False
        self._status = f"In-app shortcut only · press {HOTKEY_LABEL} while a Windwake window is focused."
        self.statusChanged.emit()
        return False

    def stop(self) -> None:
        if self._windows_filter is not None:
            try:
                from PySide6.QtWidgets import QApplication

                app = QApplication.instance()
                if app is not None:
                    app.removeNativeEventFilter(self._windows_filter)
            except Exception:
                pass
            self._windows_filter.unregister()
            self._windows_filter = None
        if self._x11_thread is not None:
            self._x11_thread.stop()
            self._x11_thread = None
        if self._portal_bound and self._adapter is not None:
            try:
                close = getattr(self._adapter, "close_global_shortcut", None)
                if callable(close):
                    close()
            except Exception:
                pass
            self._portal_bound = False
        self._started = False
        self._update_initial_status()
        self.statusChanged.emit()
