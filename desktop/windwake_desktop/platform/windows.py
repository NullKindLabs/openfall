"""Windows 11 desktop adapter: UI Automation observation/control + Win32 input.

Observation and control use Microsoft UI Automation through the pure-Python
`uiautomation` package (comtypes). All UIA calls are serialized on one
dedicated STA thread so COM objects never cross apartments. Keyboard/mouse
fallback uses Win32 SendInput via uiautomation's helpers. No screenshots or
audio are collected; observation is Accessibility-tree only.
"""

from __future__ import annotations

import ctypes
import os
import queue
import re
import subprocess
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Optional

from ..core.policy import (
    apps_named,
    is_blocked,
    is_blocked_executable,
    resolve_app,
)
from ..core.types import (
    AgentKey,
    AgentStep,
    ControlKind,
    Problem,
    ScreenControl,
    ScreenLine,
    ScreenState,
    validate_url_text,
)
from ..core.intake import WebSearch
from .base import Capability, DesktopAdapter


class PermissionProblem(Problem):
    pass


BROWSER_EXES = {"chrome.exe", "msedge.exe", "brave.exe", "firefox.exe", "vivaldi.exe", "opera.exe", "zen.exe", "chromium.exe"}

_EXE_FRIENDLY = {
    "notepad.exe": "Notepad",
    "calc.exe": "Calculator",
    "calculatorapp.exe": "Calculator",
    "calculator.exe": "Calculator",
    "mspaint.exe": "Paint",
    "explorer.exe": "File Explorer",
    "firefox.exe": "Firefox",
    "chrome.exe": "Google Chrome",
    "msedge.exe": "Microsoft Edge",
    "brave.exe": "Brave Browser",
    "code.exe": "Visual Studio Code",
    "vivaldi.exe": "Vivaldi",
    "opera.exe": "Opera",
    "zen.exe": "Zen",
    "cmd.exe": "Command Prompt",
    "powershell.exe": "PowerShell",
    "pwsh.exe": "PowerShell",
    "windowsterminal.exe": "Windows Terminal",
    "systemsettings.exe": "System Settings",
    "regedit.exe": "Registry Editor",
    "1password.exe": "1Password",
    "bitwarden.exe": "Bitwarden",
    "keepassxc.exe": "KeePassXC",
}

_SHELL_CLASSES = {"Shell_TrayWnd", "Progman", "WorkerW", "Shell_SecondaryTrayWnd", "Windows.UI.Core.CoreWindow", "MultitaskingViewFrame", "ForegroundStaging"}
_SKIP_CONTROL_TYPES = {
    "MenuBarControl",
    "ScrollBarControl",
    "TitleBarControl",
    "ToolTipControl",
    "ThumbControl",
    "SeparatorControl",
    "ImageControl",
    "AppBarControl",
    "SemanticZoomControl",
}

_UIA_FIELD_TYPES = {"EditControl", "ComboBoxControl"}


@dataclass
class WindowsApp:
    name: str
    target: str
    args: str = ""
    working_dir: str = ""
    exe: str = ""
    source: str = ""


@dataclass
class WindowInfo:
    hwnd: int
    pid: int
    exe: str
    title: str
    class_name: str
    rect: tuple[int, int, int, int]
    name: str
    blocked: bool
    is_browser: bool


@dataclass
class _WinElementRef:
    control: Any
    kind: ControlKind
    label: str
    pid: int
    hwnd: int
    control_type: str
    is_password: bool = False


# --- Win32 helpers (ctypes only; safe from any thread) -----------------------

_user32 = None
_kernel32 = None
_dwmapi = None


def _win32():
    global _user32, _kernel32, _dwmapi
    if os.name != "nt":
        raise OSError("Win32 is only available on Windows")
    if _user32 is None:
        from ctypes import wintypes

        _user32 = ctypes.WinDLL("user32", use_last_error=True)
        _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        try:
            _dwmapi = ctypes.WinDLL("dwmapi", use_last_error=True)
        except OSError:
            _dwmapi = None
        _user32.EnumWindows.argtypes = [ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM), wintypes.LPARAM]
        _user32.EnumWindows.restype = wintypes.BOOL
        _user32.IsWindowVisible.argtypes = [wintypes.HWND]
        _user32.IsWindowVisible.restype = wintypes.BOOL
        _user32.IsWindow.argtypes = [wintypes.HWND]
        _user32.IsWindow.restype = wintypes.BOOL
        _user32.IsIconic.argtypes = [wintypes.HWND]
        _user32.IsIconic.restype = wintypes.BOOL
        _user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
        _user32.GetWindowTextLengthW.restype = ctypes.c_int
        _user32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        _user32.GetWindowTextW.restype = ctypes.c_int
        _user32.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        _user32.GetClassNameW.restype = ctypes.c_int
        _user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
        _user32.GetWindowThreadProcessId.restype = wintypes.DWORD
        _user32.GetForegroundWindow.restype = wintypes.HWND
        _user32.WindowFromPoint.argtypes = [wintypes.POINT]
        _user32.WindowFromPoint.restype = wintypes.HWND
        _user32.GetAncestor.argtypes = [wintypes.HWND, ctypes.c_uint]
        _user32.GetAncestor.restype = wintypes.HWND
        _user32.GetWindowLongW.argtypes = [wintypes.HWND, ctypes.c_int]
        _user32.GetWindowLongW.restype = ctypes.c_long
        _user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        _user32.GetWindowRect.restype = wintypes.BOOL
        _user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
        _user32.SetForegroundWindow.argtypes = [wintypes.HWND]
        _user32.SetForegroundWindow.restype = wintypes.BOOL
        _user32.BringWindowToTop.argtypes = [wintypes.HWND]
        _user32.BringWindowToTop.restype = wintypes.BOOL
        _user32.AttachThreadInput.argtypes = [wintypes.DWORD, wintypes.DWORD, wintypes.BOOL]
        _user32.AttachThreadInput.restype = wintypes.BOOL
        _user32.GetCurrentThreadId.restype = wintypes.DWORD
        _user32.IsWindowEnabled.argtypes = [wintypes.HWND]
        _user32.IsWindowEnabled.restype = wintypes.BOOL
        _kernel32.QueryFullProcessImageNameW.argtypes = [wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD)]
        _kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL
        _kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        _kernel32.OpenProcess.restype = wintypes.HANDLE
        _kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        _kernel32.CloseHandle.restype = wintypes.BOOL
        if _dwmapi is not None:
            _dwmapi.DwmGetWindowAttribute.argtypes = [wintypes.HWND, wintypes.DWORD, ctypes.c_void_p, wintypes.DWORD]
            _dwmapi.DwmGetWindowAttribute.restype = ctypes.c_long
    return _user32, _kernel32


def _window_title(hwnd: int) -> str:
    u, _ = _win32()
    from ctypes import wintypes

    length = u.GetWindowTextLengthW(hwnd)
    if length <= 0:
        return ""
    buffer = ctypes.create_unicode_buffer(length + 1)
    u.GetWindowTextW(hwnd, buffer, length + 1)
    return buffer.value


def _window_class(hwnd: int) -> str:
    u, _ = _win32()
    buffer = ctypes.create_unicode_buffer(256)
    u.GetClassNameW(hwnd, buffer, 256)
    return buffer.value


def _window_pid(hwnd: int) -> int:
    u, _ = _win32()
    from ctypes import wintypes

    pid = wintypes.DWORD(0)
    u.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    return int(pid.value)


def _window_rect(hwnd: int) -> Optional[tuple[int, int, int, int]]:
    u, _ = _win32()
    from ctypes import wintypes

    rect = wintypes.RECT()
    if not u.GetWindowRect(hwnd, ctypes.byref(rect)):
        return None
    width = int(rect.right - rect.left)
    height = int(rect.bottom - rect.top)
    if width <= 0 or height <= 0:
        return None
    return (int(rect.left), int(rect.top), width, height)


def _process_exe(pid: int) -> str:
    if not pid:
        return ""
    _, k = _win32()
    from ctypes import wintypes

    PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
    handle = k.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
    if not handle:
        return ""
    try:
        size = wintypes.DWORD(1024)
        buffer = ctypes.create_unicode_buffer(1024)
        if k.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size)):
            return buffer.value
        return ""
    finally:
        k.CloseHandle(handle)


def _is_cloaked(hwnd: int) -> bool:
    if _dwmapi is None:
        return False
    value = ctypes.c_int(0)
    try:
        hr = _dwmapi.DwmGetWindowAttribute(hwnd, 14, ctypes.byref(value), ctypes.sizeof(value))  # DWMWA_CLOAKED
        return hr == 0 and value.value != 0
    except Exception:
        return False


def _friendly_name(title: str, exe: str, class_name: str) -> str:
    base = os.path.basename(exe).lower()
    if class_name == "ApplicationFrameWindow" and title:
        return title.strip()
    if base in _EXE_FRIENDLY:
        return _EXE_FRIENDLY[base]
    if title and class_name in ("ApplicationFrameWindow",):
        return title.strip()
    stem = Path(base).stem if base else ""
    return stem.replace("_", " ").replace("-", " ").title() if stem else (title or "Unknown app")


def list_top_windows() -> list[WindowInfo]:
    u, _ = _win32()
    from ctypes import wintypes

    hwnds: list[int] = []

    @ctypes.WINFUNCTYPE(ctypes.c_bool, wintypes.HWND, wintypes.LPARAM)
    def callback(hwnd, _lparam):
        hwnds.append(int(hwnd))
        return True

    u.EnumWindows(callback, 0)
    result: list[WindowInfo] = []
    for hwnd in hwnds:
        if not u.IsWindowVisible(hwnd):
            continue
        title = _window_title(hwnd).strip()
        if not title:
            continue
        class_name = _window_class(hwnd)
        if class_name in _SHELL_CLASSES or _is_cloaked(hwnd):
            continue
        exstyle = u.GetWindowLongW(hwnd, -20)  # GWL_EXSTYLE
        if exstyle & 0x00000080:  # WS_EX_TOOLWINDOW
            continue
        rect = _window_rect(hwnd)
        if rect is None:
            continue
        pid = _window_pid(hwnd)
        if not pid:
            continue
        exe = _process_exe(pid)
        base = os.path.basename(exe).lower()
        name = _friendly_name(title, exe, class_name)
        blocked = is_blocked_executable(exe) or is_blocked(name) or is_blocked(base)
        result.append(
            WindowInfo(
                hwnd=hwnd,
                pid=pid,
                exe=exe,
                title=title,
                class_name=class_name,
                rect=rect,
                name=name,
                blocked=blocked,
                is_browser=base in BROWSER_EXES,
            )
        )
    return result


def _activate_window(hwnd: int) -> bool:
    u, _ = _win32()
    if u.GetForegroundWindow() == hwnd:
        return True
    if u.IsIconic(hwnd):
        u.ShowWindow(hwnd, 9)  # SW_RESTORE
    u.BringWindowToTop(hwnd)
    u.SetForegroundWindow(hwnd)
    if u.GetForegroundWindow() == hwnd:
        return True
    # Attach to the foreground thread queue so Windows allows the focus change.
    try:
        from ctypes import wintypes

        foreground = u.GetForegroundWindow()
        current_thread = u.GetCurrentThreadId()
        foreground_thread = u.GetWindowThreadProcessId(foreground, None) if foreground else 0
        target_thread = u.GetWindowThreadProcessId(hwnd, None)
        attached_fg = False
        attached_target = False
        if foreground_thread and foreground_thread != current_thread:
            attached_fg = bool(u.AttachThreadInput(current_thread, foreground_thread, True))
        if target_thread and target_thread != current_thread:
            attached_target = bool(u.AttachThreadInput(current_thread, target_thread, True))
        try:
            u.BringWindowToTop(hwnd)
            u.SetForegroundWindow(hwnd)
        finally:
            if attached_fg:
                u.AttachThreadInput(current_thread, foreground_thread, False)
            if attached_target:
                u.AttachThreadInput(current_thread, target_thread, False)
    except Exception:
        pass
    for _ in range(12):
        if u.GetForegroundWindow() == hwnd:
            return True
        time.sleep(0.03)
    return u.GetForegroundWindow() == hwnd


def _point_owner_pid(x: int, y: int) -> int:
    u, _ = _win32()
    from ctypes import wintypes

    hwnd = u.WindowFromPoint(wintypes.POINT(int(x), int(y)))
    if not hwnd:
        return 0
    root = u.GetAncestor(hwnd, 2)  # GA_ROOT
    return _window_pid(int(root or hwnd))


# --- UIA executor ------------------------------------------------------------


class _UiaExecutor:
    """Runs every UIA call on one STA thread and returns results synchronously."""

    def __init__(self) -> None:
        self._queue: "queue.Queue[tuple[Callable[..., Any], tuple, dict, queue.Queue]]" = queue.Queue()
        self._thread: Optional[threading.Thread] = None
        self._lock = threading.Lock()
        self._auto = None
        self._initializer = None
        self._import_error: Optional[str] = None
        self._ready = threading.Event()

    def _ensure_thread(self) -> bool:
        with self._lock:
            if self._thread is not None and self._thread.is_alive():
                return self._auto is not None
            self._thread = threading.Thread(target=self._run, name="windwake-uia", daemon=True)
            self._thread.start()
        return True

    def _run(self) -> None:
        try:
            import uiautomation as auto  # type: ignore

            self._initializer = auto.UIAutomationInitializerInThread()
            auto.SetGlobalSearchTimeout(0.35)
            self._auto = auto
        except Exception as exc:
            self._import_error = str(exc)
            self._auto = None
        self._ready.set()
        while True:
            fn, args, kwargs, reply = self._queue.get()
            try:
                reply.put((True, fn(self._auto, *args, **kwargs)))
            except BaseException as exc:  # propagate to the caller thread
                reply.put((False, exc))

    def submit(self, fn: Callable[..., Any], *args: Any, timeout: float = 30.0, **kwargs: Any) -> Any:
        if self._thread is None or not self._thread.is_alive():
            self._ready.clear()
            self._ensure_thread()
            self._ready.wait(timeout=15.0)
        if self._auto is None:
            raise PermissionProblem(
                "UI Automation is not available. Install the Windows requirements (pip install -r desktop/requirements-windows.txt): "
                + (self._import_error or "uiautomation could not start")
            )
        reply: "queue.Queue[tuple[bool, Any]]" = queue.Queue(maxsize=1)
        self._queue.put((fn, args, kwargs, reply))
        try:
            ok, value = reply.get(timeout=timeout)
        except queue.Empty as exc:
            raise Problem("UI Automation took too long to respond.") from exc
        if not ok:
            if isinstance(value, Problem):
                raise value
            raise Problem(f"UI Automation failed: {value}")
        return value


# --- Adapter -----------------------------------------------------------------


class WindowsDesktopAdapter(DesktopAdapter):
    def __init__(self) -> None:
        self._catalog: dict[str, WindowsApp] = {}
        self._catalog_loaded = False
        self._own_pid = os.getpid()
        self._elements: dict[int, _WinElementRef] = {}
        self._last_screen: Optional[ScreenState] = None
        self._target_hwnd: Optional[int] = None
        self._preferred_hwnd: Optional[int] = None
        self._launches: list[tuple[str, float, set[int]]] = []
        self._executor = _UiaExecutor()
        self._lock = threading.RLock()
        self.on_status: Optional[Callable[[str], None]] = None

    @property
    def platform_key(self) -> str:
        return "windows"

    @property
    def display_name(self) -> str:
        return "Windows 11"

    def _status(self, text: str) -> None:
        if self.on_status is not None:
            try:
                self.on_status(text)
            except Exception:
                pass

    # App catalog ------------------------------------------------------------
    def _start_menu_dirs(self) -> list[Path]:
        dirs: list[Path] = []
        appdata = os.environ.get("APPDATA")
        programdata = os.environ.get("PROGRAMDATA")
        if appdata:
            dirs.append(Path(appdata) / "Microsoft" / "Windows" / "Start Menu" / "Programs")
        if programdata:
            dirs.append(Path(programdata) / "Microsoft" / "Windows" / "Start Menu" / "Programs")
        return [d for d in dirs if d.is_dir()]

    def _scan_catalog(self) -> dict[str, WindowsApp]:
        entries: dict[str, WindowsApp] = {}
        builtins = [
            WindowsApp("Notepad", "notepad.exe", source="builtin"),
            WindowsApp("Calculator", "calc.exe", source="builtin"),
            WindowsApp("Paint", "mspaint.exe", source="builtin"),
            WindowsApp("File Explorer", "explorer.exe", source="builtin"),
        ]
        for app in builtins:
            entries[app.name.lower()] = app
        lnk_files: list[Path] = []
        for directory in self._start_menu_dirs():
            try:
                lnk_files.extend(sorted(directory.rglob("*.lnk"))[:800])
            except OSError:
                continue
        resolved: dict[str, WindowsApp] = {}
        if lnk_files:
            # Resolve .lnk targets on a short-lived COM-initialized thread.
            try:
                resolved = self._resolve_shortcuts(lnk_files)
            except Exception:
                resolved = {}
        for lnk in lnk_files:
            skip_words = ("uninstall", "readme", "help", "website", "license", "release notes", "documentation", "setup", "installer")
            name = lnk.stem.strip()
            if not name or len(name) > 80:
                continue
            if any(word in name.lower() for word in skip_words):
                continue
            if is_blocked(name):
                continue
            info = resolved.get(str(lnk), {})
            target = str(info.get("target", "") or "")
            args = str(info.get("args", "") or "")
            if target:
                base = os.path.basename(target).lower()
                if not base.endswith(".exe") or is_blocked_executable(base):
                    continue
                candidate = WindowsApp(name=name, target=target, args=args, working_dir=str(info.get("cwd", "") or ""), exe=base, source=str(lnk))
            else:
                # Shell shortcuts can still be launched directly; block by name only.
                candidate = WindowsApp(name=name, target=str(lnk), args="", working_dir="", exe="", source=str(lnk))
            key = name.lower()
            if key not in entries:
                entries[key] = candidate
        return entries

    def _resolve_shortcuts(self, files: list[Path]) -> dict[str, dict]:
        result: dict[str, dict] = {}
        error: list[BaseException] = []

        def work() -> None:
            try:
                import comtypes  # type: ignore
                import comtypes.client  # type: ignore

                comtypes.CoInitialize()
                try:
                    shell = comtypes.client.CreateObject("WScript.Shell")
                    for path in files:
                        try:
                            shortcut = shell.CreateShortcut(str(path))
                            result[str(path)] = {
                                "target": getattr(shortcut, "TargetPath", ""),
                                "args": getattr(shortcut, "Arguments", ""),
                                "cwd": getattr(shortcut, "WorkingDirectory", ""),
                            }
                        except Exception:
                            continue
                finally:
                    try:
                        comtypes.CoUninitialize()
                    except Exception:
                        pass
            except BaseException as exc:  # pragma: no cover - Windows COM setup
                error.append(exc)

        thread = threading.Thread(target=work, name="windwake-shortcut-scan", daemon=True)
        thread.start()
        thread.join(timeout=4.0)
        return result

    def installed_apps(self) -> list[str]:
        with self._lock:
            if not self._catalog_loaded:
                self._catalog = self._scan_catalog()
                self._catalog_loaded = True
            return [entry.name for entry in self._catalog.values()]

    def refresh_installed_apps(self) -> None:
        with self._lock:
            self._catalog = {}
            self._catalog_loaded = False
        self.installed_apps()

    def resolve_app(self, name: str) -> Optional[str]:
        with self._lock:
            names = self.installed_apps()
        return resolve_app(name, names)

    def _entry(self, name: str) -> Optional[WindowsApp]:
        resolved = self.resolve_app(name)
        if not resolved:
            return None
        return self._catalog.get(resolved.lower())

    def history_candidates(self) -> list[tuple[Path, str]]:
        local = Path(os.environ.get("LOCALAPPDATA") or (Path.home() / "AppData" / "Local"))
        roaming = Path(os.environ.get("APPDATA") or (Path.home() / "AppData" / "Roaming"))
        result: list[tuple[Path, str]] = []
        chromium_roots = [
            (local / "Google" / "Chrome" / "User Data", "chrome"),
            (local / "Google" / "Chrome Beta" / "User Data", "chrome"),
            (local / "Chromium" / "User Data", "chromium"),
            (local / "BraveSoftware" / "Brave-Browser" / "User Data", "brave"),
            (local / "Microsoft" / "Edge" / "User Data", "edge"),
            (local / "Vivaldi" / "User Data", "vivaldi"),
            (roaming / "Opera Software" / "Opera Stable", "opera"),
        ]
        for root, browser in chromium_roots:
            if not root.is_dir():
                continue
            direct = root / "History"
            if direct.is_file():
                result.append((direct, browser))
            try:
                children = sorted(root.iterdir())
            except OSError:
                children = []
            for child in children:
                if child.is_dir():
                    candidate = child / "History"
                    if candidate.is_file():
                        result.append((candidate, browser))
        for profiles, browser in (
            (roaming / "Mozilla" / "Firefox" / "Profiles", "firefox"),
            (roaming / "zen" / "Profiles", "zen"),
        ):
            if not profiles.is_dir():
                continue
            try:
                children = sorted(profiles.iterdir())
            except OSError:
                children = []
            for child in children:
                if child.is_dir():
                    candidate = child / "places.sqlite"
                    if candidate.is_file():
                        result.append((candidate, browser))
        return result

    # Window selection -------------------------------------------------------
    def _eligible_windows(self) -> list[WindowInfo]:
        return [w for w in list_top_windows() if w.pid != self._own_pid]

    def _select_window(self) -> Optional[WindowInfo]:
        windows = self._eligible_windows()
        if not windows:
            return None
        u, _ = _win32()
        foreground = int(u.GetForegroundWindow() or 0)
        for window in windows:
            if window.hwnd == foreground:
                return window
        if self._preferred_hwnd is not None:
            for window in windows:
                if window.hwnd == self._preferred_hwnd:
                    return window
        return windows[0]

    def front_app_name(self) -> Optional[str]:
        if os.name != "nt":
            return None
        try:
            window = self._select_window()
        except Exception:
            return None
        return window.name if window else None

    # Observation (runs on the UIA executor thread) -------------------------
    def _observe_uia(self, auto: Any) -> ScreenState:
        window = self._select_window()
        if window is None:
            self._elements = {}
            self._last_screen = None
            self._target_hwnd = None
            return ScreenState(app="Desktop", window="", lines=("(no app window is open for this task yet; open the app you need)",))
        if window.blocked:
            self._elements = {}
            self._last_screen = None
            self._target_hwnd = None
            self._status(f"Blocked: {window.name} is off limits")
            return ScreenState(app=window.name, window="", lines=())
        self._status(f"Reading {window.name} page text and controls" if window.is_browser else f"Reading {window.name} controls")
        try:
            root = auto.ControlFromHandle(window.hwnd)
        except Exception:
            root = None
        if root is None:
            self._elements = {}
            self._last_screen = None
            self._target_hwnd = None
            return ScreenState(app=window.name, window=window.title, lines=("(no window is open or exposed to Accessibility)",))
        lines: list[ScreenLine] = []
        elements: dict[int, _WinElementRef] = {}
        state = {
            "visited": 0,
            "last_text": "",
            "page_text": 0,
            "total_text": 0,
            "in_view": None,
            "next_id": 1,
            "deadline": time.monotonic() + 3.0,
            "has_page": False,
        }

        def add_text(text: str, in_page: bool) -> None:
            trimmed = " ".join(str(text).split())
            if not trimmed or trimmed == state["last_text"]:
                return
            if state["total_text"] + len(trimmed) > 60000:
                return
            state["total_text"] += len(trimmed)
            state["last_text"] = trimmed
            lines.append(trimmed)
            if in_page:
                state["page_text"] += len(trimmed)
                index = len(lines) - 1
                first, last = state["in_view"] or (index, index)
                state["in_view"] = (min(first, index), max(last, index))

        def prop(control: Any, name: str, default: Any = None) -> Any:
            try:
                return getattr(control, name)
            except Exception:
                return default

        def rect_of(control: Any) -> Optional[tuple[int, int, int, int]]:
            try:
                rect = control.BoundingRectangle
                if rect is None:
                    return None
                left, top, right, bottom = int(rect.left), int(rect.top), int(rect.right), int(rect.bottom)
                if right <= left or bottom <= top:
                    return None
                return (left, top, right, bottom)
            except Exception:
                return None

        def intersects(rect: Optional[tuple[int, int, int, int]]) -> bool:
            if rect is None:
                return True
            wx, wy, ww, wh = window.rect
            l, t, r, b = rect
            return not (r <= wx or wx + ww <= l or b <= wy or wy + wh <= t)

        def kind_for(control_type: int) -> Optional[ControlKind]:
            CT = auto.ControlType
            if control_type in (CT.ButtonControl, CT.SplitButtonControl):
                return ControlKind.BUTTON
            if control_type == CT.HyperlinkControl:
                return ControlKind.LINK
            if control_type == CT.EditControl:
                return ControlKind.FIELD
            if control_type == CT.ComboBoxControl:
                return ControlKind.MENU
            if control_type == CT.CheckBoxControl:
                return ControlKind.CHECKBOX
            if control_type == CT.RadioButtonControl:
                return ControlKind.RADIO
            if control_type == CT.MenuItemControl:
                return ControlKind.MENU
            if control_type == CT.TabItemControl:
                return ControlKind.TAB
            if control_type in (CT.ListItemControl, CT.DataItemControl, CT.TreeItemControl):
                return ControlKind.ITEM
            return None

        def value_of(control: Any, control_type: int) -> str:
            try:
                value_pattern = control.GetPattern(auto.PatternId.ValuePattern)
                if value_pattern is not None:
                    value = value_pattern.Value
                    if isinstance(value, str):
                        return value[:500]
            except Exception:
                pass
            if control_type in (auto.ControlType.CheckBoxControl,):
                try:
                    toggle = control.GetPattern(auto.PatternId.TogglePattern)
                    if toggle is not None:
                        raw = toggle.ToggleState
                        return "checked" if raw == 1 else ("mixed" if raw == 2 else "unchecked")
                except Exception:
                    pass
            if control_type == auto.ControlType.RadioButtonControl:
                try:
                    selection = control.GetPattern(auto.PatternId.SelectionItemPattern)
                    if selection is not None:
                        return "checked" if selection.IsSelected else "unchecked"
                except Exception:
                    pass
            return ""

        def read_text_node(control: Any) -> str:
            name = prop(control, "Name", "") or ""
            if isinstance(name, str) and name.strip():
                return name[:2000]
            try:
                text_pattern = control.GetPattern(auto.PatternId.TextPattern)
                if text_pattern is not None:
                    text = text_pattern.DocumentRange.GetText(2000)
                    if isinstance(text, str) and text.strip():
                        return text[:2000]
            except Exception:
                pass
            return ""

        def collect_inner_label(control: Any, depth: int = 0, budget: Optional[list[int]] = None) -> str:
            if budget is None:
                budget = [40]
            if depth > 8 or budget[0] <= 0:
                return ""
            pieces: list[str] = []
            try:
                child = control.GetFirstChildControl()
            except Exception:
                child = None
            while child is not None and budget[0] > 0:
                budget[0] -= 1
                try:
                    if not prop(child, "IsPassword", False):
                        name = prop(child, "Name", "") or ""
                        if isinstance(name, str) and name.strip():
                            pieces.append(name.strip())
                        else:
                            inner = collect_inner_label(child, depth + 1, budget)
                            if inner:
                                pieces.append(inner)
                    child = child.GetNextSiblingControl()
                except Exception:
                    break
            return " ".join(pieces)[:200]

        def walk(control: Any, depth: int, in_page: bool) -> str:
            if (
                state["visited"] >= 8000
                or depth >= 70
                or len(elements) >= 400
                or time.monotonic() > state["deadline"]
            ):
                return ""
            state["visited"] += 1
            control_type = prop(control, "ControlType", 0)
            type_name = prop(control, "ControlTypeName", "") or ""
            if type_name in _SKIP_CONTROL_TYPES:
                return ""
            class_name = prop(control, "ClassName", "") or ""
            name = prop(control, "Name", "") or ""
            automation_id = prop(control, "AutomationId", "") or ""
            is_page = in_page or control_type == auto.ControlType.DocumentControl
            is_password = bool(prop(control, "IsPassword", False))
            enabled = prop(control, "IsEnabled", True)
            if enabled is None:
                enabled = True
            is_control_element = bool(prop(control, "IsControlElement", True))
            is_content_element = bool(prop(control, "IsContentElement", True))
            offscreen = bool(prop(control, "IsOffscreen", False))
            rect = rect_of(control)
            inside = intersects(rect)
            visible = (not offscreen) and inside

            label = str(name).strip()[:200]

            if is_password:
                if enabled and (visible or is_page):
                    control_id = state["next_id"]
                    state["next_id"] += 1
                    elements[control_id] = _WinElementRef(
                        control=control,
                        kind=ControlKind.FIELD,
                        label=label,
                        pid=window.pid,
                        hwnd=window.hwnd,
                        control_type=type_name,
                        is_password=True,
                    )
                    lines.append(
                        ScreenControl(
                            id=control_id,
                            kind=ControlKind.FIELD,
                            label=label,
                            value="",
                            is_secure=True,
                            is_address_bar=False,
                            is_browser_ui=window.is_browser and not is_page,
                            is_search=False,
                        )
                    )
                    state["last_text"] = label
                    if is_page:
                        index = len(lines) - 1
                        first, last = state["in_view"] or (index, index)
                        state["in_view"] = (min(first, index), max(last, index))
                return label

            kind = kind_for(control_type)
            if kind is None and control_type == auto.ControlType.DocumentControl and not window.is_browser:
                # Document-style editors (for example Windows 11 Notepad) accept text through ValuePattern.
                try:
                    if control.GetPattern(auto.PatternId.ValuePattern) is not None:
                        kind = ControlKind.AREA
                except Exception:
                    kind = None

            if control_type == auto.ControlType.TextControl:
                if visible or is_page:
                    text = read_text_node(control)
                    if text:
                        add_text(text, is_page)
                return ""

            if kind is not None:
                if not enabled:
                    return label
                if kind in (ControlKind.BUTTON, ControlKind.LINK, ControlKind.CHECKBOX, ControlKind.RADIO, ControlKind.TAB) and not label:
                    try:
                        inner = collect_inner_label(control)
                    except Exception:
                        inner = ""
                    label = inner or label
                if not (visible or is_page):
                    return label
                control_id = state["next_id"]
                state["next_id"] += 1
                accepts_text = kind in (ControlKind.FIELD, ControlKind.AREA)
                value = value_of(control, control_type) if accepts_text or kind in (ControlKind.CHECKBOX, ControlKind.RADIO, ControlKind.MENU) else ""
                is_browser_ui = window.is_browser and not is_page
                lowered = (label + " " + str(automation_id)).lower()
                is_address_bar = bool(
                    is_browser_ui
                    and accepts_text
                    and any(word in lowered for word in ("address", "search", "url", "location", "omnibox"))
                )
                is_search = bool(is_page and accepts_text and ("search" in lowered or "searchbox" in str(class_name).lower()))
                elements[control_id] = _WinElementRef(
                    control=control,
                    kind=kind,
                    label=label,
                    pid=window.pid,
                    hwnd=window.hwnd,
                    control_type=type_name,
                )
                lines.append(
                    ScreenControl(
                        id=control_id,
                        kind=kind,
                        label=label,
                        value=value,
                        is_secure=False,
                        is_address_bar=is_address_bar,
                        is_browser_ui=is_browser_ui,
                        is_search=is_search,
                    )
                )
                state["last_text"] = label
                if is_page and visible:
                    index = len(lines) - 1
                    first, last = state["in_view"] or (index, index)
                    state["in_view"] = (min(first, index), max(last, index))
                return label

            # Container / other element: skip anonymous layout wrappers but keep walking children.
            if not is_control_element and not is_content_element and not label:
                child = None
                try:
                    child = control.GetFirstChildControl()
                except Exception:
                    child = None
                before = len(lines)
                parts: list[str] = []
                while child is not None:
                    if state["visited"] >= 8000 or len(elements) >= 400 or time.monotonic() > state["deadline"]:
                        break
                    try:
                        inner = walk(child, depth + 1, is_page)
                    except Exception:
                        inner = ""
                    if inner:
                        parts.append(inner)
                    try:
                        child = child.GetNextSiblingControl()
                    except Exception:
                        break
                return " ".join(parts)[:400]

            parts: list[str] = []
            try:
                child = control.GetFirstChildControl()
            except Exception:
                child = None
            before = len(lines)
            while child is not None:
                if state["visited"] >= 8000 or len(elements) >= 400 or time.monotonic() > state["deadline"]:
                    break
                try:
                    inner = walk(child, depth + 1, is_page)
                except Exception:
                    inner = ""
                if inner:
                    parts.append(inner)
                try:
                    child = child.GetNextSiblingControl()
                except Exception:
                    break
            if len(lines) == before and not parts:
                if label and visible:
                    add_text(label, is_page)
                if window.is_browser and control_type == auto.ControlType.DocumentControl:
                    state["has_page"] = True
            elif control_type == auto.ControlType.DocumentControl:
                state["has_page"] = True
            if label and not parts and visible and depth > 0 and label not in (window.title,):
                # A container described only by its accessible name (e.g. a status region).
                if not any(isinstance(line, ScreenControl) for line in lines[before:]):
                    add_text(label, is_page)
            return " ".join(parts)[:400]

        try:
            walk(root, 0, False)
        except Exception as exc:
            raise Problem(f"Could not read {window.name} through UI Automation: {exc}") from exc

        if not lines and not elements:
            lines = [
                "(insufficient Accessibility context: no readable controls or text were exposed; do not guess visual details or coordinates — ask the user for guidance or stop)"
            ]
        state_screen = ScreenState(
            app=window.name,
            window=window.title,
            is_browser=window.is_browser,
            lines=tuple(lines),
            in_view=state["in_view"],
        )
        self._elements = elements
        self._last_screen = state_screen
        self._target_hwnd = window.hwnd
        if self._preferred_hwnd is None and self._select_window_foreground() != window.hwnd:
            self._preferred_hwnd = window.hwnd
        self._status("")
        return state_screen

    def _select_window_foreground(self) -> int:
        try:
            u, _ = _win32()
            return int(u.GetForegroundWindow() or 0)
        except Exception:
            return 0

    def observe(self) -> ScreenState:
        if os.name != "nt":
            raise PermissionProblem("Windows UI Automation is only available on Windows.")
        return self._executor.submit(self._observe_uia)

    # Target verification and actions (executor thread) ---------------------
    def _active_window_info(self, hwnd: int) -> Optional[WindowInfo]:
        for window in list_top_windows():
            if window.hwnd == hwnd:
                return window
        return None

    def _resolve_target(self, auto: Any, control_id: Optional[int], screen: ScreenState) -> tuple[WindowInfo, _WinElementRef, ScreenControl]:
        if control_id is None:
            raise Problem("That control is gone.")
        if self._last_screen is None or self._last_screen != screen:
            raise Problem("The app changed since the screen was read.")
        ref = self._elements.get(control_id)
        control = screen.control(control_id)
        if ref is None or control is None:
            raise Problem("That control is gone.")
        window = self._active_window_info(ref.hwnd)
        if window is None:
            raise Problem("The app changed since the screen was read.")
        if window.blocked:
            raise Problem(f"{window.name} is off limits to the agent.")
        if window.pid != ref.pid:
            raise Problem("That control changed since the screen was read.")
        uia_control = ref.control
        try:
            type_name = uia_control.ControlTypeName or ""
            name = str(uia_control.Name or "").strip()[:200]
            enabled = uia_control.IsEnabled
            password = bool(uia_control.IsPassword)
            pid = int(uia_control.ProcessId)
        except Exception as exc:
            raise Problem("That control is gone.") from exc
        if password or ref.is_password:
            raise Problem("Password fields are off limits.")
        if pid != window.pid:
            raise Problem("That control changed since the screen was read.")
        mapped_kind = self._kind_for_type_name(auto, type_name)
        if mapped_kind is None and type_name == "DocumentControl" and control.kind == ControlKind.AREA:
            try:
                mapped_kind = ControlKind.AREA if uia_control.GetPattern(auto.PatternId.ValuePattern) is not None else None
            except Exception:
                mapped_kind = None
        if type_name in _SKIP_CONTROL_TYPES or mapped_kind != control.kind:
            raise Problem("That control changed since the screen was read.")
        if not enabled:
            raise Problem("That control is no longer available.")
        if name and name != control.label:
            raise Problem("That control changed since the screen was read.")
        return window, ref, control

    @staticmethod
    def _kind_for_type_name(auto: Any, type_name: str) -> Optional[ControlKind]:
        mapping = {
            "ButtonControl": ControlKind.BUTTON,
            "SplitButtonControl": ControlKind.BUTTON,
            "HyperlinkControl": ControlKind.LINK,
            "EditControl": ControlKind.FIELD,
            "ComboBoxControl": ControlKind.MENU,
            "CheckBoxControl": ControlKind.CHECKBOX,
            "RadioButtonControl": ControlKind.RADIO,
            "MenuItemControl": ControlKind.MENU,
            "TabItemControl": ControlKind.TAB,
            "ListItemControl": ControlKind.ITEM,
            "DataItemControl": ControlKind.ITEM,
            "TreeItemControl": ControlKind.ITEM,
        }
        return mapping.get(type_name)

    def _click_control(self, auto: Any, control: Any) -> bool:
        for pattern_id, method in (
            (auto.PatternId.InvokePattern, "Invoke"),
            (auto.PatternId.SelectionItemPattern, "Select"),
            (auto.PatternId.TogglePattern, "Toggle"),
            (auto.PatternId.ExpandCollapsePattern, "Expand"),
            (auto.PatternId.LegacyIAccessiblePattern, "DoDefaultAction"),
        ):
            try:
                pattern = control.GetPattern(pattern_id)
                if pattern is not None:
                    getattr(pattern, method)()
                    return True
            except Exception:
                continue
        return False

    def _set_focus(self, auto: Any, control: Any) -> bool:
        try:
            if control.SetFocus():
                time.sleep(0.05)
                focused = auto.GetFocusedControl()
                if focused is not None and auto.ControlsAreSame(focused, control):
                    return True
        except Exception:
            pass
        return False

    def _window_center(self, window: WindowInfo) -> tuple[int, int]:
        x, y, w, h = window.rect
        return (x + w // 2, y + h // 2)

    def _click_via_pointer(self, auto: Any, window: WindowInfo, control: Any) -> None:
        try:
            rect = control.BoundingRectangle
            x = int((rect.left + rect.right) / 2)
            y = int((rect.top + rect.bottom) / 2)
        except Exception as exc:
            raise Problem("That control cannot be clicked.") from exc
        width = max(0, rect.right - rect.left)
        height = max(0, rect.bottom - rect.top)
        if width <= 0 or height <= 0:
            raise Problem("That control cannot be clicked.")
        if _point_owner_pid(x, y) != window.pid:
            raise Problem("Another window covers that control.")
        auto.Click(x, y)

    def _send_enter(self, auto: Any) -> None:
        auto.SendKeys("{Enter}")

    def _send_chord(self, auto: Any, chord: str) -> None:
        auto.SendKeys(chord)

    _CHORDS = {
        AgentKey.ENTER: "{Enter}",
        AgentKey.ESCAPE: "{Esc}",
        AgentKey.TAB: "{Tab}",
        AgentKey.UP: "{Up}",
        AgentKey.DOWN: "{Down}",
        AgentKey.LEFT: "{Left}",
        AgentKey.RIGHT: "{Right}",
        AgentKey.NEW_TAB: "^t",
        AgentKey.CLOSE_TAB: "^w",
        AgentKey.FIND: "^f",
        AgentKey.RELOAD: "^r",
        AgentKey.BACK: "%{Left}",
        AgentKey.ADDRESS: "^l",
        AgentKey.NEW: "^n",
    }

    def _type_text_via_keys(self, text: str) -> None:
        import uiautomation as auto  # type: ignore

        for char in text:
            if char == "\n":
                auto.SendKeys("{Enter}")
            else:
                auto.SendUnicodeChar(char, True)
            time.sleep(0.004)

    def _perform_ui(self, auto: Any, step: AgentStep, screen: ScreenState) -> None:
        window = self._active_window_info(self._target_hwnd) if self._target_hwnd else None
        if window is None:
            raise Problem("The app changed since the screen was read.")
        if window.blocked:
            raise Problem(f"{window.name} is off limits to the agent.")

        if step.kind == "click":
            window, ref, _control = self._resolve_target(auto, step.control_id, screen)
            control = ref.control
            if self._click_control(auto, control):
                time.sleep(0.12)
                return
            if not _activate_window(window.hwnd):
                raise Problem(f"{window.name} could not be brought to the front.")
            self._click_via_pointer(auto, window, control)
            time.sleep(0.12)
            return

        if step.kind == "type":
            window, ref, control = self._resolve_target(auto, step.control_id, screen)
            uia_control = ref.control
            text = step.text or ""
            existing = ""
            try:
                value_pattern = uia_control.GetPattern(auto.PatternId.ValuePattern)
                if value_pattern is not None:
                    existing = str(value_pattern.Value or "")
            except Exception:
                value_pattern = None
                existing = ""
            if control.kind == ControlKind.FIELD:
                new_text = text
            else:
                if existing == text or not existing:
                    new_text = text
                else:
                    separator = "" if existing.endswith(("\n", " ")) else "\n"
                    new_text = existing + separator + text
            set_ok = False
            if value_pattern is not None and not (control.kind == ControlKind.FIELD and existing == text):
                try:
                    if not value_pattern.IsReadOnly:
                        value_pattern.SetValue(new_text)
                        set_ok = True
                except Exception:
                    set_ok = False
            if set_ok:
                # Verify by reading back when the pattern allows it.
                try:
                    current = str(value_pattern.Value or "")
                    if current != new_text:
                        set_ok = False
                except Exception:
                    pass
            if not set_ok and not (control.kind == ControlKind.FIELD and existing == text):
                # Keyboard fallback: focus the field, replace single-line text, type Unicode chars.
                if not _activate_window(window.hwnd):
                    raise Problem(f"{window.name} could not be brought to the front.")
                if not self._set_focus(auto, uia_control):
                    if self._click_control(auto, uia_control):
                        time.sleep(0.08)
                    else:
                        self._click_via_pointer(auto, window, uia_control)
                    if not self._set_focus(auto, uia_control):
                        raise Problem("The field did not take focus.")
                if existing:
                    auto.SendKeys("^a")
                self._type_text_via_keys(new_text)
                if value_pattern is not None:
                    time.sleep(0.05)
                    try:
                        current = str(value_pattern.Value or "")
                    except Exception:
                        current = new_text
                    if current != new_text:
                        raise Problem("The field did not accept the text.")
            if step.submit:
                if not _activate_window(window.hwnd):
                    raise Problem(f"{window.name} could not be brought to the front.")
                if not self._set_focus(auto, uia_control):
                    if self._click_control(auto, uia_control):
                        time.sleep(0.06)
                    else:
                        self._click_via_pointer(auto, window, uia_control)
                    if not self._set_focus(auto, uia_control):
                        raise Problem("The field did not take focus.")
                self._send_enter(auto)
            time.sleep(0.08)
            return

        if step.kind == "press":
            key = step.key
            if key is None or key not in self._CHORDS:
                raise Problem("That key is not available.")
            if not _activate_window(window.hwnd):
                raise Problem(f"{window.name} could not be brought to the front.")
            self._send_chord(auto, self._CHORDS[key])
            time.sleep(0.06)
            return

        if step.kind == "scroll":
            direction = step.direction or ""
            if direction not in ("up", "down"):
                raise Problem('Scroll "up" or "down".')
            if not _activate_window(window.hwnd):
                raise Problem(f"{window.name} could not be brought to the front.")
            x, y, w, h = window.rect
            candidates = [
                (x + w // 2, y + h // 2),
                (x + int(w * 0.35), y + int(h * 0.6)),
                (x + int(w * 0.65), y + int(h * 0.75)),
                (x + int(w * 0.25), y + int(h * 0.8)),
            ]
            point = next(((px, py) for px, py in candidates if _point_owner_pid(px, py) == window.pid), None)
            if point is None:
                raise Problem(f"Another window covers {window.name}.")
            auto.SetCursorPos(point[0], point[1])
            time.sleep(0.04)
            if direction == "up":
                auto.WheelUp(wheelTimes=6, interval=0.03)
            else:
                auto.WheelDown(wheelTimes=6, interval=0.03)
            time.sleep(0.06)
            return
        raise Problem("That step cannot be performed.")

    # App launching / URLs ---------------------------------------------------
    def launch_app(self, name: str) -> None:
        entry = self._entry(name)
        if entry is None:
            raise Problem(f"No installed app is called “{name}”.")
        if is_blocked(entry.name) or (entry.exe and is_blocked_executable(entry.exe)):
            raise Problem(f"{entry.name} is off limits to the agent.")
        before = {w.hwnd for w in list_top_windows()} if os.name == "nt" else set()
        try:
            result = ctypes.windll.shell32.ShellExecuteW(None, "open", entry.target, entry.args or None, entry.working_dir or None, 1)
        except Exception as exc:
            raise Problem(f"Could not open {entry.name}: {exc}") from exc
        if int(result) <= 32:
            raise Problem(f"{entry.name} did not open (ShellExecute error {int(result)}).")
        self._launches.append((entry.name, time.monotonic(), before))
        self._status(f"Opening {entry.name}")

    def open_url(self, url: str) -> None:
        valid = validate_url_text(url)
        try:
            result = ctypes.windll.shell32.ShellExecuteW(None, "open", valid, None, None, 1)
        except Exception as exc:
            raise Problem(f"Could not open the web address: {exc}") from exc
        if int(result) <= 32:
            raise Problem("Could not open the web address in the default browser.")
        self._preferred_hwnd = None
        self._status("Opening the web address")

    def _wait_for_launched(self, name: str, timeout: float = 5.0) -> Optional[WindowInfo]:
        entry = self._entry(name)
        record = next((r for r in reversed(self._launches) if r[0] == name), None)
        before = record[2] if record else set()
        exe_hint = entry.exe.lower() if entry and entry.exe else ""
        target_base = os.path.basename(entry.target).lower() if entry and entry.target else ""
        if not exe_hint and target_base.endswith(".exe"):
            exe_hint = target_base
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            windows = [w for w in list_top_windows() if w.pid != self._own_pid]
            new_windows: list[WindowInfo] = []
            for window in windows:
                base = os.path.basename(window.exe).lower()
                if exe_hint and base == exe_hint:
                    return window
                if window.hwnd not in before:
                    new_windows.append(window)
                if window.name.strip().lower() == name.strip().lower() and (window.hwnd in before or not exe_hint):
                    return window
            # Packaged apps may expose a different process name; one new window is the launched app.
            if len(new_windows) == 1 and time.monotonic() + 0.35 < deadline:
                return new_windows[0]
            time.sleep(0.12)
        return None

    # Engine perform ---------------------------------------------------------
    def perform(self, step: AgentStep, screen: ScreenState) -> None:
        if step.kind == "open":
            name = step.app or ""
            self.launch_app(name)
            window = self._wait_for_launched(name)
            if window is None:
                raise Problem(f"{name} did not open.")
            self._preferred_hwnd = window.hwnd
            _activate_window(window.hwnd)
            return
        if step.kind == "search":
            self.open_url(WebSearch.url_for(step.text or ""))
            return
        if step.kind == "url":
            valid = validate_url_text(step.url or "")
            self.open_url(valid)
            return
        if step.kind == "wait":
            time.sleep(1.0)
            return
        if step.kind in ("answer", "ask"):
            return
        if step.kind in ("click", "type", "press", "scroll"):
            self._executor.submit(self._perform_ui, step, screen)
            return
        raise Problem("That step cannot be performed.")

    # Capabilities -----------------------------------------------------------
    def _probe_uia(self, auto: Any) -> tuple[bool, str]:
        try:
            root = auto.GetRootControl()
            if root is None:
                return False, "UI Automation returned no root element."
            _ = root.ControlType
            return True, ""
        except Exception as exc:
            return False, str(exc)

    def capabilities(self) -> list[Capability]:
        caps: list[Capability] = []
        if os.name != "nt":
            return [
                Capability("control", "Desktop observation & control", "unavailable", "This adapter requires Windows 11.", backend="UI Automation")
            ]
        try:
            import importlib.util

            available = importlib.util.find_spec("uiautomation") is not None and importlib.util.find_spec("comtypes") is not None
        except Exception:
            available = False
        if not available:
            caps.append(
                Capability(
                    id="control",
                    title="Desktop observation & control",
                    status="unavailable",
                    backend="UI Automation",
                    detail="The Windows UI Automation packages are not installed.",
                    remediation="Install the desktop requirements: pip install -r desktop/requirements-windows.txt",
                )
            )
        else:
            try:
                ok, detail = self._executor.submit(self._probe_uia, timeout=10.0)
            except Exception as exc:
                ok, detail = False, str(exc)
            if ok:
                caps.append(
                    Capability(
                        id="control",
                        title="Desktop observation & control",
                        status="ready",
                        backend="Windows UI Automation",
                        detail="Reads controls and text of the selected window through UI Automation and invokes them with UIA patterns or verified pointer/keyboard input. Elevated apps cannot be controlled unless Windwake also runs elevated (Windows UIPI).",
                    )
                )
            else:
                caps.append(
                    Capability(
                        id="control",
                        title="Desktop observation & control",
                        status="unavailable",
                        backend="Windows UI Automation",
                        detail=f"UI Automation could not start: {detail}",
                        remediation="Run on an interactive Windows 11 desktop and ensure uiautomation/comtypes are installed.",
                    )
                )
        caps.append(
            Capability(
                id="input",
                title="Keyboard & pointer input",
                status="ready",
                backend="Win32 SendInput",
                detail="Sends verified key chords, text and mouse wheel events with Win32 SendInput. Windows UIPI blocks input to elevated windows from a non-elevated Windwake.",
            )
        )
        caps.append(
            Capability(
                id="observation",
                title="Screen observation scope",
                status="ready",
                backend="Accessibility tree only (UIA)",
                detail="Windwake reads only the target window's UI Automation tree while a task is running. Screenshot capture, continuous recording and background collection are not implemented on desktop.",
            )
        )
        caps.append(
            Capability(
                id="hotkey",
                title="Global hotkey",
                status="ready",
                backend="Win32 RegisterHotKey",
                detail="Ctrl+Alt+Space opens the compact bar over other apps through the Windows global hotkey.",
            )
        )
        return caps

    def shutdown(self) -> None:
        self._elements = {}
        self._last_screen = None
        self._target_hwnd = None
