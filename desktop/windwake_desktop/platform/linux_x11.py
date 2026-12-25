"""X11 input injection and window activation using Xlib + XTest via ctypes.

Used on X11 sessions and as a fallback for XWayland windows. No extra Python
package is required; only libX11 and libXtst.
"""

from __future__ import annotations

import ctypes
import ctypes.util
import os
import threading
import time
from typing import Optional

from ..core.types import AgentKey, Problem
from .keys import X11_CHORDS

SubstructureRedirectMask = 1 << 20
SubstructureNotifyMask = 1 << 19
ClientMessage = 33
RevertToParent = 2
CurrentTime = 0
XA_CARDINAL = 6
XA_WINDOW = 33


class _XClientMessageData(ctypes.Union):
    _fields_ = [("b", ctypes.c_char * 20), ("s", ctypes.c_short * 10), ("l", ctypes.c_long * 5)]


class _XClientMessageEvent(ctypes.Structure):
    _fields_ = [
        ("type", ctypes.c_int),
        ("serial", ctypes.c_ulong),
        ("send_event", ctypes.c_int),
        ("display", ctypes.c_void_p),
        ("window", ctypes.c_ulong),
        ("message_type", ctypes.c_ulong),
        ("format", ctypes.c_int),
        ("data", _XClientMessageData),
    ]


class _XEvent(ctypes.Union):
    _fields_ = [("type", ctypes.c_int), ("xclient", _XClientMessageEvent), ("pad", ctypes.c_long * 24)]


class X11Input:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._x11 = self._load("X11")
        self._xtst = self._load("Xtst")
        self._configure()

    @staticmethod
    def _load(name: str) -> Optional[ctypes.CDLL]:
        try:
            return ctypes.CDLL(f"lib{name}.so.6")
        except OSError:
            found = ctypes.util.find_library(name)
            if found:
                try:
                    return ctypes.CDLL(found)
                except OSError:
                    return None
            return None

    def _configure(self) -> None:
        x11, xtst = self._x11, self._xtst
        if x11 is None:
            return
        try:
            x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
            x11.XOpenDisplay.restype = ctypes.c_void_p
            x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
            x11.XDefaultScreen.argtypes = [ctypes.c_void_p]
            x11.XDefaultScreen.restype = ctypes.c_int
            x11.XRootWindow.argtypes = [ctypes.c_void_p, ctypes.c_int]
            x11.XRootWindow.restype = ctypes.c_ulong
            x11.XStringToKeysym.argtypes = [ctypes.c_char_p]
            x11.XStringToKeysym.restype = ctypes.c_ulong
            x11.XKeysymToKeycode.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
            x11.XKeysymToKeycode.restype = ctypes.c_uint
            x11.XFlush.argtypes = [ctypes.c_void_p]
            x11.XSync.argtypes = [ctypes.c_void_p, ctypes.c_int]
            x11.XQueryTree.argtypes = [
                ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong),
                ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)), ctypes.POINTER(ctypes.c_uint),
            ]
            x11.XQueryTree.restype = ctypes.c_int
            x11.XFree.argtypes = [ctypes.c_void_p]
            x11.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
            x11.XInternAtom.restype = ctypes.c_ulong
            x11.XGetWindowProperty.argtypes = [
                ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_long, ctypes.c_long, ctypes.c_int,
                ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_int),
                ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_void_p),
            ]
            x11.XGetWindowProperty.restype = ctypes.c_int
            x11.XSendEvent.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_long, ctypes.c_void_p]
            x11.XSendEvent.restype = ctypes.c_int
            x11.XSetInputFocus.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int, ctypes.c_ulong]
            x11.XRaiseWindow.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
            x11.XMapRaised.argtypes = [ctypes.c_void_p, ctypes.c_ulong]
            x11.XGetGeometry.argtypes = [
                ctypes.c_void_p, ctypes.c_ulong, ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_int),
                ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint),
                ctypes.POINTER(ctypes.c_uint), ctypes.POINTER(ctypes.c_uint),
            ]
            x11.XGetGeometry.restype = ctypes.c_int
            x11.XGetInputFocus.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ulong), ctypes.POINTER(ctypes.c_int)]
            x11.XTranslateCoordinates.argtypes = [
                ctypes.c_void_p, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_int, ctypes.c_int,
                ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_ulong),
            ]
            x11.XTranslateCoordinates.restype = ctypes.c_int
        except AttributeError:
            self._x11 = None
            return
        if xtst is not None:
            try:
                xtst.XTestQueryExtension.argtypes = [
                    ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int),
                    ctypes.POINTER(ctypes.c_int), ctypes.POINTER(ctypes.c_int),
                ]
                xtst.XTestQueryExtension.restype = ctypes.c_int
                xtst.XTestFakeMotionEvent.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_ulong]
                xtst.XTestFakeButtonEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
                xtst.XTestFakeKeyEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]
            except AttributeError:
                self._xtst = None
        self._checked = False
        self._xtest_ok = False

    def _check(self) -> bool:
        if self._checked:
            return self._xtest_ok
        self._checked = True
        if self._x11 is None or self._xtst is None:
            return False
        display = self._x11.XOpenDisplay(None)
        if not display:
            return False
        try:
            a, b, c, d = (ctypes.c_int() for _ in range(4))
            ok = bool(self._xtst.XTestQueryExtension(display, ctypes.byref(a), ctypes.byref(b), ctypes.byref(c), ctypes.byref(d)))
            self._xtest_ok = ok
            return ok
        finally:
            self._x11.XCloseDisplay(display)

    @property
    def available(self) -> bool:
        return self._check() and bool(os.environ.get("DISPLAY"))

    @property
    def description(self) -> str:
        if self.available:
            return "X11 XTest (libXtst)"
        return "X11 XTest unavailable (no DISPLAY or libXtst)"

    def _open(self):
        if self._x11 is None:
            return None
        display = self._x11.XOpenDisplay(None)
        return display or None

    # Window lookup / activation --------------------------------------------
    def _get_property_longs(self, display, window: int, name: str) -> Optional[list[int]]:
        x11 = self._x11
        atom = x11.XInternAtom(display, name.encode(), 0)
        if not atom:
            return None
        actual_type = ctypes.c_ulong()
        actual_format = ctypes.c_int()
        nitems = ctypes.c_ulong()
        bytes_after = ctypes.c_ulong()
        prop = ctypes.c_void_p()
        status = x11.XGetWindowProperty(
            display, window, atom, 0, 64, 0, 0, ctypes.byref(actual_type), ctypes.byref(actual_format),
            ctypes.byref(nitems), ctypes.byref(bytes_after), ctypes.byref(prop),
        )
        if status != 0 or not prop.value:
            return None
        try:
            if actual_format.value == 32:
                count = min(nitems.value, 64)
                arr = ctypes.cast(prop, ctypes.POINTER(ctypes.c_ulong))
                return [int(arr[i]) for i in range(count)]
        finally:
            x11.XFree(prop)
        return None

    def _geometry_area(self, display, window: int) -> int:
        root = ctypes.c_ulong()
        x = ctypes.c_int()
        y = ctypes.c_int()
        w = ctypes.c_uint()
        h = ctypes.c_uint()
        bw = ctypes.c_uint()
        depth = ctypes.c_uint()
        if not self._x11.XGetGeometry(display, window, ctypes.byref(root), ctypes.byref(x), ctypes.byref(y), ctypes.byref(w), ctypes.byref(h), ctypes.byref(bw), ctypes.byref(depth)):
            return 0
        return int(w.value) * int(h.value)

    def find_window_for_pid(self, pid: int) -> Optional[int]:
        display = self._open()
        if not display:
            return None
        x11 = self._x11
        try:
            root = x11.XRootWindow(display, x11.XDefaultScreen(display))
            best: Optional[tuple[int, int]] = None  # (area, window)
            stack = [root]
            visited = 0
            while stack and visited < 4000:
                parent = stack.pop()
                visited += 1
                root_ret = ctypes.c_ulong()
                parent_ret = ctypes.c_ulong()
                children = ctypes.POINTER(ctypes.c_ulong)()
                count = ctypes.c_uint()
                if not x11.XQueryTree(display, parent, ctypes.byref(root_ret), ctypes.byref(parent_ret), ctypes.byref(children), ctypes.byref(count)):
                    continue
                try:
                    for i in range(min(count.value, 500)):
                        child = int(children[i])
                        stack.append(child)
                        props = self._get_property_longs(display, child, "_NET_WM_PID")
                        if props and props[0] == pid:
                            area = self._geometry_area(display, child)
                            if best is None or area > best[0]:
                                best = (area, child)
                finally:
                    if children:
                        x11.XFree(children)
            return best[1] if best else None
        finally:
            x11.XCloseDisplay(display)

    def window_bounds(self, pid: int) -> Optional[tuple[int, int, int, int]]:
        """Absolute root coordinates and size of the app's largest top-level window."""
        display = self._open()
        if not display:
            return None
        x11 = self._x11
        try:
            window = self.find_window_for_pid(pid)
            if window is None:
                return None
            root = x11.XRootWindow(display, x11.XDefaultScreen(display))
            dest_x = ctypes.c_int()
            dest_y = ctypes.c_int()
            child = ctypes.c_ulong()
            if not x11.XTranslateCoordinates(
                display, window, root, 0, 0, ctypes.byref(dest_x), ctypes.byref(dest_y), ctypes.byref(child)
            ):
                return None
            root_ret = ctypes.c_ulong()
            gx = ctypes.c_int()
            gy = ctypes.c_int()
            w = ctypes.c_uint()
            h = ctypes.c_uint()
            bw = ctypes.c_uint()
            depth = ctypes.c_uint()
            if not x11.XGetGeometry(
                display, window, ctypes.byref(root_ret), ctypes.byref(gx), ctypes.byref(gy),
                ctypes.byref(w), ctypes.byref(h), ctypes.byref(bw), ctypes.byref(depth),
            ):
                return None
            if w.value <= 0 or h.value <= 0:
                return None
            return (int(dest_x.value), int(dest_y.value), int(w.value), int(h.value))
        finally:
            x11.XCloseDisplay(display)

    def activate_pid(self, pid: int) -> bool:
        display = self._open()
        if not display:
            return False
        x11 = self._x11
        try:
            window = self.find_window_for_pid(pid)
            if window is None:
                return False
            root = x11.XRootWindow(display, x11.XDefaultScreen(display))
            atom = x11.XInternAtom(display, b"_NET_ACTIVE_WINDOW", 0)
            event = _XEvent()
            ctypes.memset(ctypes.byref(event), 0, ctypes.sizeof(event))
            event.xclient.type = ClientMessage
            event.xclient.send_event = 1
            event.xclient.display = display
            event.xclient.window = window
            event.xclient.message_type = atom
            event.xclient.format = 32
            event.xclient.data.l[0] = 2  # pager / source indication
            event.xclient.data.l[1] = CurrentTime
            x11.XSendEvent(display, root, 0, SubstructureRedirectMask | SubstructureNotifyMask, ctypes.byref(event))
            x11.XRaiseWindow(display, window)
            x11.XMapRaised(display, window)
            x11.XSetInputFocus(display, window, RevertToParent, CurrentTime)
            x11.XSync(display, 0)
            return True
        finally:
            x11.XCloseDisplay(display)

    def focused_window_pid(self) -> Optional[int]:
        display = self._open()
        if not display:
            return None
        x11 = self._x11
        try:
            focus = ctypes.c_ulong()
            revert = ctypes.c_int()
            x11.XGetInputFocus(display, ctypes.byref(focus), ctypes.byref(revert))
            if not focus.value:
                return None
            # The focused client may be a child window; walk up to find _NET_WM_PID.
            stack = [int(focus.value)]
            visited = 0
            while stack and visited < 200:
                window = stack.pop()
                visited += 1
                props = self._get_property_longs(display, window, "_NET_WM_PID")
                if props:
                    return props[0]
                root_ret = ctypes.c_ulong()
                parent_ret = ctypes.c_ulong()
                children = ctypes.POINTER(ctypes.c_ulong)()
                count = ctypes.c_uint()
                if x11.XQueryTree(display, window, ctypes.byref(root_ret), ctypes.byref(parent_ret), ctypes.byref(children), ctypes.byref(count)):
                    if parent_ret.value and parent_ret.value != window:
                        stack.append(int(parent_ret.value))
                    if children:
                        x11.XFree(children)
                elif parent_ret.value and parent_ret.value != window:
                    stack.append(int(parent_ret.value))
            return None
        finally:
            x11.XCloseDisplay(display)

    # Input injection --------------------------------------------------------
    def _keycode(self, display, keysym_name: str) -> int:
        keysym = self._x11.XStringToKeysym(keysym_name.encode())
        if not keysym:
            raise Problem(f"Unknown key symbol: {keysym_name}")
        code = int(self._x11.XKeysymToKeycode(display, keysym))
        if not code:
            raise Problem(f"No keycode for: {keysym_name}")
        return code

    def press_chord(self, keysyms: tuple[str, ...]) -> None:
        if not self.available:
            raise Problem("X11 input is unavailable.")
        display = self._open()
        if not display:
            raise Problem("X11 display is unavailable.")
        try:
            with self._lock:
                codes = [self._keycode(display, name) for name in keysyms]
                for code in codes:
                    self._xtst.XTestFakeKeyEvent(display, code, 1, 0)
                    time.sleep(0.01)
                for code in reversed(codes):
                    self._xtst.XTestFakeKeyEvent(display, code, 0, 0)
                    time.sleep(0.01)
                self._x11.XSync(display, 0)
        finally:
            self._x11.XCloseDisplay(display)

    def press_agent_key(self, key: AgentKey) -> None:
        self.press_chord(X11_CHORDS[key])

    def move_abs(self, x: int, y: int) -> None:
        if not self.available:
            raise Problem("X11 input is unavailable.")
        display = self._open()
        if not display:
            raise Problem("X11 display is unavailable.")
        try:
            with self._lock:
                screen = self._x11.XDefaultScreen(display)
                self._xtst.XTestFakeMotionEvent(display, screen, int(x), int(y), 0)
                self._x11.XSync(display, 0)
        finally:
            self._x11.XCloseDisplay(display)

    def click_abs(self, x: int, y: int, button: int = 1) -> None:
        self.move_abs(x, y)
        time.sleep(0.03)
        display = self._open()
        if not display:
            raise Problem("X11 display is unavailable.")
        try:
            with self._lock:
                self._xtst.XTestFakeButtonEvent(display, button, 1, 0)
                time.sleep(0.02)
                self._xtst.XTestFakeButtonEvent(display, button, 0, 0)
                self._x11.XSync(display, 0)
        finally:
            self._x11.XCloseDisplay(display)

    def scroll(self, x: int, y: int, direction: str, notches: int = 5) -> None:
        self.move_abs(x, y)
        time.sleep(0.03)
        display = self._open()
        if not display:
            raise Problem("X11 display is unavailable.")
        button = 4 if direction == "up" else 5
        try:
            with self._lock:
                for _ in range(max(1, notches)):
                    self._xtst.XTestFakeButtonEvent(display, button, 1, 0)
                    self._xtst.XTestFakeButtonEvent(display, button, 0, 0)
                    self._x11.XSync(display, 0)
                    time.sleep(0.03)
        finally:
            self._x11.XCloseDisplay(display)
