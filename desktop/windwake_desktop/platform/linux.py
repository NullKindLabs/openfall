"""Linux desktop adapter: AT-SPI observation/actions plus X11/Wayland input.

Observation is Accessibility-tree only (no screenshot or audio collection).
AT-SPI handles reading controls, pressing actions and editing text fields
directly. Keyboard events use X11 XTest on X11 sessions and the XDG
RemoteDesktop portal (user-approved) on Wayland; scrolling uses PageUp/
PageDown or X11 wheel events.
"""

from __future__ import annotations

import os
import subprocess
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Optional

from ..core.policy import apps_named, is_blocked, is_blocked_executable, resolve_app
from ..core.speech import sanitized_subprocess_env
from ..core.types import (
    AgentKey,
    AgentStep,
    ControlKind,
    Problem,
    ScreenControl,
    ScreenState,
    validate_url_text,
)
from ..core.intake import WebSearch
from .apps_linux import LinuxApp, LinuxAppCatalog, history_candidates
from .base import Capability, DesktopAdapter
from .linux_portals import PortalClient, PortalError
from .linux_x11 import X11Input

try:  # pragma: no cover - import branch depends on system PyGObject
    import gi

    gi.require_version("Atspi", "2.0")
    from gi.repository import Atspi  # type: ignore
except Exception:  # pragma: no cover
    Atspi = None  # type: ignore


class PermissionProblem(Problem):
    """A missing desktop permission/capability with a clear next step."""


BROWSER_NAMES = {
    "firefox",
    "firefox-esr",
    "firefox web browser",
    "google-chrome",
    "google chrome",
    "chromium",
    "chromium-browser",
    "brave",
    "brave-browser",
    "brave browser",
    "brave web browser",
    "microsoft-edge",
    "microsoft edge",
    "vivaldi",
    "vivaldi-stable",
    "opera",
    "epiphany",
    "gnome web",
    "zen",
}

_BLOCKED_APP_NAMES = {
    "gnome-shell",
    "xdg-desktop-portal-gtk",
    "xdg-desktop-portal-gnome",
    "ibus-extension-gtk3",
    "update-notifier",
    "apport-gtk",
    "gcr-prompter",
    "evolution-alarm-notify",
    "mutter-x11-frames",
    "gnome-keyring-daemon",
    "tracker-miner-fs",
}

_BUTTON_ROLES = {"button", "push button"}
_LINK_ROLES = {"link"}
_FIELD_ROLES = {"text", "entry", "spin button", "password text", "password_text"}
_AREA_ROLES = {"multiline text", "text area"}
_CHECKBOX_ROLES = {"check box", "toggle button"}
_RADIO_ROLES = {"radio button"}
_MENU_ROLES = {"menu item", "check menu item", "radio menu item", "combo box"}
_TAB_ROLES = {"page tab", "tab"}
_ITEM_ROLES = {"list item", "tree item"}
_TEXT_ROLES = {"label", "static", "text leaf", "heading", "caption", "footnote", "alert", "title bar"}
_SKIP_ROLES = {
    "menu bar",
    "scroll bar",
    "table column header",
    "column header",
    "redundant object",
    "separator",
    "tool tip",
    "image",
    "icon",
    "drawing area",
    "canvas",
    "animation",
}
_FRAME_ROLES = {"frame", "dialog", "window", "alert", "file chooser"}


@dataclass
class _ElementRef:
    accessible: Any
    kind: ControlKind
    label: str
    role_name: str
    pid: int
    is_secure: bool
    is_password_role: bool = False


@dataclass
class _LaunchRecord:
    pid: Optional[int]
    name: str
    entry: Optional[LinuxApp]
    time: float
    before_pids: frozenset[int] = frozenset()


def session_type() -> str:
    raw = (os.environ.get("XDG_SESSION_TYPE") or "").strip().lower()
    if raw in ("wayland", "x11"):
        return raw
    if os.environ.get("WAYLAND_DISPLAY"):
        return "wayland"
    if os.environ.get("DISPLAY"):
        return "x11"
    return "unknown"


def _safe_call(fn: Callable[[], Any], default: Any = None) -> Any:
    try:
        return fn()
    except Exception:
        return default


class LinuxDesktopAdapter(DesktopAdapter):
    def __init__(
        self,
        *,
        catalog: Optional[LinuxAppCatalog] = None,
        x11: Optional[X11Input] = None,
        portals: Optional[PortalClient] = None,
        portal_factory: Optional[Callable[[], PortalClient]] = None,
    ) -> None:
        self._catalog = catalog or LinuxAppCatalog()
        self._x11 = x11 if x11 is not None else X11Input()
        self._portal_factory = portal_factory
        self._portals: Optional[PortalClient] = portals
        self._portal_initialized = portals is not None
        self._own_pid = os.getpid()
        self._elements: dict[int, _ElementRef] = {}
        self._last_screen: Optional[ScreenState] = None
        self._target_pid: Optional[int] = None
        self._preferred_pid: Optional[int] = None
        self._launches: list[_LaunchRecord] = []
        self._lock = threading.RLock()
        self.on_status: Optional[Callable[[str], None]] = None
        self._atspi_failed_reason: Optional[str] = None

    # Basic info -------------------------------------------------------------
    @property
    def platform_key(self) -> str:
        return "linux"

    @property
    def display_name(self) -> str:
        return "Linux"

    @property
    def input_backend_name(self) -> str:
        session = session_type()
        portals = self._portal_safe()
        if session == "wayland" and portals is not None:
            info = portals.remote_desktop_info()
            if info.get("available") and (info.get("device_types", 7) & 1):
                return "Wayland RemoteDesktop portal (keyboard)"
        if session == "x11" and self._x11.available:
            return "X11 XTest"
        if self._x11.available and session != "wayland":
            return "X11 XTest"
        if session == "wayland" and self._x11.available:
            return "X11 XTest (XWayland fallback)"
        return "Unavailable"

    def _status(self, text: str) -> None:
        if self.on_status is not None:
            try:
                self.on_status(text)
            except Exception:
                pass

    def _portal_safe(self) -> Optional[PortalClient]:
        if self._portal_initialized:
            return self._portals
        self._portal_initialized = True
        try:
            if self._portal_factory is not None:
                self._portals = self._portal_factory()
            else:
                self._portals = PortalClient()
        except Exception:
            self._portals = None
        return self._portals

    # Apps and history -------------------------------------------------------
    def installed_apps(self) -> list[str]:
        return self._catalog.names

    def refresh_installed_apps(self) -> None:
        self._catalog.refresh()

    def resolve_app(self, name: str) -> Optional[str]:
        return self._catalog.resolve(name)

    def history_candidates(self) -> list[tuple[Path, str]]:
        return history_candidates()

    def front_app_name(self) -> Optional[str]:
        try:
            candidate = self._select_target()
        except Exception:
            return None
        return candidate["name"] if candidate else None

    # AT-SPI helpers ---------------------------------------------------------
    def _atspi_ready(self) -> bool:
        return Atspi is not None

    def _desktop_apps(self) -> list[Any]:
        if Atspi is None:
            raise PermissionProblem("AT-SPI is not available on this system. Install python3-gi and gir1.2-atspi-2.0.")
        try:
            desktop = Atspi.get_desktop(0)
        except Exception as exc:
            raise PermissionProblem(f"The Accessibility bus (AT-SPI) is not reachable: {exc}") from exc
        if desktop is None:
            raise PermissionProblem("The Accessibility bus (AT-SPI) is not reachable.")
        count = _safe_call(lambda: desktop.get_child_count(), 0)
        apps = []
        for index in range(count or 0):
            app = _safe_call(lambda i=index: desktop.get_child_at_index(i))
            if app is not None:
                apps.append(app)
        return apps

    def _app_pid(self, app: Any) -> Optional[int]:
        pid = _safe_call(lambda: app.get_process_id())
        return int(pid) if isinstance(pid, int) and pid > 0 else None

    def _app_name(self, app: Any, pid: Optional[int]) -> str:
        name = _safe_call(lambda: app.get_name()) or ""
        if pid:
            proc_name = self._proc_name(pid)
            if proc_name and (not name or name.lower() == "application"):
                name = proc_name
        return str(name).strip()

    @staticmethod
    def _proc_name(pid: int) -> str:
        try:
            return Path(f"/proc/{pid}/comm").read_text(encoding="utf-8", errors="replace").strip()
        except OSError:
            return ""

    @staticmethod
    def _proc_exe(pid: int) -> str:
        try:
            return os.readlink(f"/proc/{pid}/exe")
        except OSError:
            return ""

    def _app_blocked(self, app: Any, pid: Optional[int], name: str) -> bool:
        if is_blocked(name):
            return True
        if pid:
            exe = self._proc_exe(pid)
            if exe and is_blocked_executable(exe):
                return True
            comm = self._proc_name(pid)
            if comm and is_blocked_executable(comm):
                return True
        return False

    def _app_frames(self, app: Any) -> list[Any]:
        frames: list[Any] = []
        count = _safe_call(lambda: app.get_child_count(), 0) or 0
        for index in range(min(count, 40)):
            child = _safe_call(lambda i=index: app.get_child_at_index(i))
            if child is None:
                continue
            role = (_safe_call(lambda: child.get_role_name()) or "").lower()
            if role in _FRAME_ROLES:
                frames.append(child)
        if not frames:
            # Some toolkits wrap frames one level deeper.
            for index in range(min(count, 20)):
                child = _safe_call(lambda i=index: app.get_child_at_index(i))
                if child is None:
                    continue
                sub_count = _safe_call(lambda: child.get_child_count(), 0) or 0
                for sub_index in range(min(sub_count, 20)):
                    sub = _safe_call(lambda j=sub_index, c=child: c.get_child_at_index(j))
                    if sub is None:
                        continue
                    role = (_safe_call(lambda: sub.get_role_name()) or "").lower()
                    if role in _FRAME_ROLES:
                        frames.append(sub)
        return frames

    @staticmethod
    def _states(acc: Any):
        states = _safe_call(lambda: acc.get_state_set())
        return states

    @staticmethod
    def _has_state(acc: Any, name: str) -> bool:
        states = LinuxDesktopAdapter._states(acc)
        if states is None:
            return False
        try:
            state_type = getattr(Atspi.StateType, name.upper())
            return bool(states.contains(state_type))
        except Exception:
            return False

    @staticmethod
    def _frame_showing(frame: Any) -> bool:
        return _safe_call(lambda: frame.get_state_set().contains(Atspi.StateType.SHOWING), False) or _safe_call(
            lambda: frame.get_state_set().contains(Atspi.StateType.VISIBLE), False
        )

    @staticmethod
    def _frame_active(frame: Any) -> bool:
        return _safe_call(lambda: frame.get_state_set().contains(Atspi.StateType.ACTIVE), False)

    def _candidates(self, exclude_pid: Optional[int] = None) -> list[dict]:
        result = []
        for app in self._desktop_apps():
            pid = self._app_pid(app)
            if pid is None or pid == self._own_pid or pid == exclude_pid:
                continue
            name = self._app_name(app, pid)
            if name.lower() in _BLOCKED_APP_NAMES:
                continue
            frames = self._app_frames(app)
            visible = [f for f in frames if self._frame_showing(f)]
            if not visible:
                continue
            active = any(self._frame_active(f) for f in visible)
            title = ""
            for frame in visible:
                candidate_title = _safe_call(lambda f=frame: f.get_name()) or ""
                if candidate_title:
                    title = str(candidate_title)
                    break
            result.append(
                {
                    "pid": pid,
                    "app": app,
                    "name": name,
                    "frames": visible,
                    "active": active,
                    "title": title,
                    "blocked": self._app_blocked(app, pid, name),
                }
            )
        return result

    def _select_target(self, pid: Optional[int] = None) -> Optional[dict]:
        candidates = self._candidates()
        if not candidates:
            return None
        if pid is not None:
            for item in candidates:
                if item["pid"] == pid:
                    return item
            return None
        active = [c for c in candidates if c["active"]]
        if active:
            return active[0]
        if self._preferred_pid is not None:
            for item in candidates:
                if item["pid"] == self._preferred_pid:
                    return item
        # AT-SPI lists applications in creation order; the last visible app is the newest.
        return candidates[-1]

    @staticmethod
    def _window_extents(frame: Any) -> Optional[tuple[int, int, int, int]]:
        try:
            ext = frame.get_extents(Atspi.CoordType.SCREEN)
            if ext is not None and ext.width > 0 and ext.height > 0:
                return (int(ext.x), int(ext.y), int(ext.width), int(ext.height))
        except Exception:
            pass
        return None

    def _label_for(self, acc: Any, role_name: str) -> str:
        name = _safe_call(lambda: acc.get_name()) or ""
        desc = _safe_call(lambda: acc.get_description()) or ""
        label = str(name).strip() or str(desc).strip()
        if not label:
            attrs = _safe_call(lambda: acc.get_attributes()) or {}
            if isinstance(attrs, dict):
                for key in ("placeholder-text", "placeholder", "description"):
                    value = attrs.get(key)
                    if isinstance(value, str) and value.strip():
                        label = value.strip()
                        break
        return label[:200]

    @staticmethod
    def _read_text(acc: Any) -> str:
        try:
            # Pass an explicit end offset: GTK 4.14 clamps -1 to 0 instead of
            # the end of the text, which would make every field look empty.
            text = Atspi.Text.get_text(acc, 0, 500)
            if isinstance(text, str):
                return text[:500]
        except Exception:
            pass
        name = _safe_call(lambda: acc.get_name())
        return str(name)[:500] if isinstance(name, str) else ""

    def _collect_inner_label(self, acc: Any, depth: int = 0, budget: Optional[list[int]] = None) -> str:
        if budget is None:
            budget = [40]
        if depth > 8 or budget[0] <= 0:
            return ""
        pieces: list[str] = []
        count = _safe_call(lambda: acc.get_child_count(), 0) or 0
        for index in range(min(count, 40)):
            if budget[0] <= 0:
                break
            child = _safe_call(lambda i=index: acc.get_child_at_index(i))
            if child is None:
                continue
            budget[0] -= 1
            role = (_safe_call(lambda: child.get_role_name()) or "").lower()
            if role == "password text" or role == "password_text":
                continue
            label = self._label_for(child, role)
            if label:
                pieces.append(label)
            elif role not in _SKIP_ROLES:
                inner = self._collect_inner_label(child, depth + 1, budget)
                if inner:
                    pieces.append(inner)
        return " ".join(pieces)[:200]

    def _read_window(self, item: dict) -> tuple[ScreenState, dict[int, _ElementRef]]:
        app_name = item["name"]
        frame = item["frames"][0]
        window_title = str(_safe_call(lambda: frame.get_name()) or item.get("title") or "")
        browser = app_name.strip().lower() in BROWSER_NAMES or self._proc_name(item["pid"]).strip().lower() in BROWSER_NAMES
        bounds = self._window_extents(frame)
        pid = item["pid"]
        workspace: dict[str, Any] = {
            "lines": [],
            "elements": {},
            "visited": 0,
            "last_text": "",
            "in_view": None,
            "page_text": 0,
            "deadline": time.monotonic() + 3.0,
            "next_id": 1,
            "has_page": False,
            "total_text": 0,
        }

        def add_text(text: str, in_page: bool = False) -> None:
            trimmed = " ".join(str(text).split())
            if not trimmed or trimmed == workspace["last_text"]:
                return
            if workspace["total_text"] + len(trimmed) > 60000:
                return
            workspace["total_text"] += len(trimmed)
            workspace["last_text"] = trimmed
            workspace["lines"].append(trimmed)
            if in_page:
                workspace["page_text"] += len(trimmed)
                index = len(workspace["lines"]) - 1
                first, last = workspace["in_view"] or (index, index)
                workspace["in_view"] = (min(first, index), max(last, index))

        def intersects(ext: Any) -> bool:
            if bounds is None or ext is None:
                return True
            try:
                if ext.width <= 0 or ext.height <= 0:
                    return False
                ax, ay, aw, ah = int(ext.x), int(ext.y), int(ext.width), int(ext.height)
                bx, by, bw, bh = bounds
                return not (ax + aw <= bx or bx + bw <= ax or ay + ah <= by or by + bh <= ay)
            except Exception:
                return True

        def walk(acc: Any, depth: int, in_page: bool) -> str:
            if (
                workspace["visited"] >= 9000
                or depth >= 90
                or len(workspace["elements"]) >= 400
                or time.monotonic() > workspace["deadline"]
            ):
                return ""
            workspace["visited"] += 1
            role_name = (_safe_call(lambda: acc.get_role_name()) or "").lower()
            if role_name in _SKIP_ROLES:
                return ""
            is_page = in_page or role_name in ("document web", "web area", "html container")
            if role_name == "document web":
                workspace["has_page"] = True
            states = self._states(acc)
            is_secure_role = role_name in ("password text", "password_text")
            is_secure_state = False
            if states is not None:
                try:
                    is_secure_state = bool(states.contains(Atspi.StateType.PASSWORD))
                except Exception:
                    is_secure_state = False
            is_secure = is_secure_role or is_secure_state
            showing = self._has_state(acc, "showing") or self._has_state(acc, "visible")
            enabled = self._has_state(acc, "enabled") or self._has_state(acc, "sensitive") or states is None

            ext = _safe_call(lambda: acc.get_extents(Atspi.CoordType.SCREEN))
            inside = intersects(ext)
            has_size = False
            try:
                has_size = ext is not None and ext.width > 1 and ext.height > 1
            except Exception:
                has_size = False
            is_visible = showing and (inside or is_page)

            label = self._label_for(acc, role_name)

            # Secure fields: never read the value or descend into children.
            if is_secure:
                if enabled and (is_visible or is_page):
                    kind = ControlKind.FIELD
                    control_id = workspace["next_id"]
                    workspace["next_id"] += 1
                    control = ScreenControl(
                        id=control_id,
                        kind=kind,
                        label=label,
                        value="",
                        is_secure=True,
                        is_address_bar=False,
                        is_browser_ui=browser and not is_page,
                        is_search=False,
                    )
                    workspace["elements"][control_id] = _ElementRef(acc, kind, label, role_name, pid, True, True)
                    workspace["lines"].append(control)
                    workspace["last_text"] = label
                    if is_page:
                        index = len(workspace["lines"]) - 1
                        first, last = workspace["in_view"] or (index, index)
                        workspace["in_view"] = (min(first, index), max(last, index))
                return label

            kind: Optional[ControlKind] = None
            if role_name in _BUTTON_ROLES:
                kind = ControlKind.BUTTON
            elif role_name in _LINK_ROLES:
                kind = ControlKind.LINK
            elif role_name in _AREA_ROLES or (role_name in ("text", "entry") and self._has_state(acc, "multi_line")):
                kind = ControlKind.AREA
            elif role_name in _FIELD_ROLES:
                kind = ControlKind.FIELD
            elif role_name in _CHECKBOX_ROLES:
                kind = ControlKind.CHECKBOX
            elif role_name in _RADIO_ROLES:
                kind = ControlKind.RADIO
            elif role_name in _MENU_ROLES:
                kind = ControlKind.MENU
            elif role_name in _TAB_ROLES:
                kind = ControlKind.TAB
            elif role_name in _ITEM_ROLES:
                kind = ControlKind.ITEM

            if kind is not None:
                if not enabled:
                    return label
                child_count = _safe_call(lambda: acc.get_child_count(), 0) or 0
                if kind in (ControlKind.BUTTON, ControlKind.LINK, ControlKind.CHECKBOX, ControlKind.RADIO, ControlKind.TAB) and not label and child_count > 0:
                    label = self._collect_inner_label(acc) or label
                if not (is_visible or is_page or (is_page is False and has_size and inside)):
                    # Off-screen native controls are skipped.
                    if not is_page:
                        return label
                if not is_visible and not is_page:
                    return label
                control_id = workspace["next_id"]
                workspace["next_id"] += 1
                value = ""
                accepts_text = kind in (ControlKind.FIELD, ControlKind.AREA)
                if accepts_text:
                    value = self._read_text(acc)
                elif kind in (ControlKind.CHECKBOX, ControlKind.RADIO):
                    checked = self._has_state(acc, "checked")
                    mixed = self._has_state(acc, "indeterminate")
                    value = "mixed" if mixed else ("checked" if checked else "unchecked")
                is_browser_ui = browser and not is_page
                is_address_bar = bool(
                    is_browser_ui
                    and accepts_text
                    and any(word in label.lower() for word in ("address", "search", "url", "location", "go to"))
                )
                attrs = _safe_call(lambda: acc.get_attributes()) or {}
                attr_text = " ".join(f"{k}={v}" for k, v in attrs.items()).lower() if isinstance(attrs, dict) else ""
                is_search_role = "search" in role_name or "searchbox" in attr_text
                is_search = bool(is_page and accepts_text and is_search_role)
                control = ScreenControl(
                    id=control_id,
                    kind=kind,
                    label=label,
                    value=value,
                    is_secure=False,
                    is_address_bar=is_address_bar,
                    is_browser_ui=is_browser_ui,
                    is_search=is_search,
                )
                workspace["elements"][control_id] = _ElementRef(acc, kind, label, role_name, pid, False)
                workspace["lines"].append(control)
                workspace["last_text"] = label
                if is_page and is_visible:
                    index = len(workspace["lines"]) - 1
                    first, last = workspace["in_view"] or (index, index)
                    workspace["in_view"] = (min(first, index), max(last, index))
                return label

            if role_name in _TEXT_ROLES or role_name in ("paragraph", "section", "article", "list"):
                text = ""
                count_children = _safe_call(lambda: acc.get_child_count(), 0) or 0
                if role_name in _TEXT_ROLES or count_children == 0:
                    text = self._read_text(acc)
                if text and text.strip():
                    if is_visible or is_page:
                        add_text(text, in_page=is_page)
                    return text
                if count_children == 0 and label:
                    if is_visible or is_page:
                        add_text(label, in_page=is_page)
                    return label

            # Container or text role with children: depth-first reading order.
            child_count = _safe_call(lambda: acc.get_child_count(), 0) or 0
            inner_parts: list[str] = []
            any_child_line = False
            before_lines = len(workspace["lines"])
            for index in range(min(child_count, 500)):
                if workspace["visited"] >= 9000 or len(workspace["elements"]) >= 400 or time.monotonic() > workspace["deadline"]:
                    break
                child = _safe_call(lambda i=index: acc.get_child_at_index(i))
                if child is None:
                    continue
                inner = walk(child, depth + 1, is_page)
                if inner:
                    inner_parts.append(inner)
            any_child_line = len(workspace["lines"]) > before_lines
            if not any_child_line and not inner_parts and label and is_visible:
                add_text(label, in_page=is_page)
            if inner_parts:
                return " ".join(inner_parts)[:400]
            return label

        try:
            walk(frame, 0, False)
        except Exception as exc:
            # A dead/blocked AT-SPI object should not crash the task; report it as a problem.
            raise Problem(f"Could not read {app_name} through Accessibility: {exc}") from exc

        lines = workspace["lines"]
        if not lines and not workspace["elements"]:
            lines = [
                "(insufficient Accessibility context: no readable controls or text were exposed; do not guess visual details or coordinates — ask the user for guidance or stop)"
            ]
        in_view = workspace["in_view"]
        state = ScreenState(
            app=app_name,
            window=window_title,
            is_browser=browser,
            lines=tuple(lines),
            in_view=in_view,
        )
        return state, workspace["elements"]

    # Observation ------------------------------------------------------------
    def observe(self) -> ScreenState:
        if Atspi is None:
            raise PermissionProblem(
                "Accessibility (AT-SPI) is not available. Install python3-gi and gir1.2-atspi-2.0, and enable screen-reader accessibility."
            )
        self._status("Looking for the front window")
        item = self._select_target()
        if item is None:
            self._elements = {}
            self._last_screen = None
            self._target_pid = None
            self._status("")
            return ScreenState(
                app="Desktop",
                window="",
                lines=("(no app window is open for this task yet; open the app you need)",),
            )
        if item["blocked"]:
            self._elements = {}
            self._last_screen = None
            self._target_pid = None
            self._status(f"Blocked: {item['name']} is off limits")
            return ScreenState(app=item["name"], window="", lines=())
        browser = item["name"].strip().lower() in BROWSER_NAMES
        self._status(f"Reading {item['name']} page text and controls" if browser else f"Reading {item['name']} controls")
        state, elements = self._read_window(item)
        self._elements = elements
        self._last_screen = state
        self._target_pid = item["pid"]
        if not any(c["pid"] == item["pid"] and c["active"] for c in self._candidates()):
            # Keep the chosen pid only while it is still the preferred target.
            if self._preferred_pid is None:
                self._preferred_pid = item["pid"]
        self._status("")
        return state

    # Target verification ----------------------------------------------------
    def _resolve_target(self, control_id: Optional[int], screen: ScreenState) -> tuple[dict, _ElementRef, ScreenControl]:
        if control_id is None:
            raise Problem("That control is gone.")
        if self._last_screen is None or self._last_screen != screen:
            raise Problem("The app changed since the screen was read.")
        ref = self._elements.get(control_id)
        control = screen.control(control_id)
        if ref is None or control is None:
            raise Problem("That control is gone.")
        item = self._select_target(self._target_pid)
        if item is None:
            raise Problem("The app changed since the screen was read.")
        if item["blocked"]:
            raise Problem(f"{item['name']} is off limits to the agent.")
        if item["pid"] != ref.pid:
            raise Problem("That control changed since the screen was read.")
        acc = ref.accessible
        role_name = (_safe_call(lambda: acc.get_role_name()) or "").lower()
        if not role_name:
            raise Problem("That control is gone.")
        if role_name in ("password text", "password_text") or self._has_state(acc, "password") or ref.is_secure:
            raise Problem("Password fields are off limits.")
        # Recompute the mapped kind and compare it with what the model saw.
        kind = self._kind_for_role(role_name, acc)
        if kind != control.kind:
            raise Problem("That control changed since the screen was read.")
        if not (self._has_state(acc, "enabled") or self._has_state(acc, "sensitive")):
            raise Problem("That control is no longer available.")
        now_label = self._label_for(acc, role_name)
        if now_label and now_label != control.label:
            raise Problem("That control changed since the screen was read.")
        return item, ref, control

    def _kind_for_role(self, role_name: str, acc: Any) -> Optional[ControlKind]:
        if role_name in _AREA_ROLES or (role_name in ("text", "entry") and self._has_state(acc, "multi_line")):
            return ControlKind.AREA
        if role_name in _FIELD_ROLES:
            return ControlKind.FIELD
        if role_name in _BUTTON_ROLES:
            return ControlKind.BUTTON
        if role_name in _LINK_ROLES:
            return ControlKind.LINK
        if role_name in _CHECKBOX_ROLES:
            return ControlKind.CHECKBOX
        if role_name in _RADIO_ROLES:
            return ControlKind.RADIO
        if role_name in _MENU_ROLES:
            return ControlKind.MENU
        if role_name in _TAB_ROLES:
            return ControlKind.TAB
        if role_name in _ITEM_ROLES:
            return ControlKind.ITEM
        return None

    # Window activation and input -------------------------------------------
    def _acknowledge_preferred(self, pid: int) -> None:
        self._preferred_pid = pid

    def _ensure_active(self, pid: int, frame: Any) -> bool:
        if self._frame_active(frame):
            return True
        used_x11 = False
        if self._x11.available:
            used_x11 = self._x11.activate_pid(pid)
        if not used_x11:
            _safe_call(lambda: frame.grab_focus())
        for _ in range(12):
            if self._frame_active(frame):
                return True
            time.sleep(0.04)
        return False

    def _press_key_on_target(self, pid: int, frame: Any, key: AgentKey) -> None:
        session = session_type()
        portals = self._portal_safe()
        errors: list[str] = []
        if session == "wayland" and portals is not None and portals.remote_desktop_info().get("available"):
            if not self._ensure_active(pid, frame):
                raise PermissionProblem(
                    "Could not bring the target window to the front on Wayland. Click its window and try again."
                )
            try:
                portals.press_agent_key(key)
                return
            except PortalError as exc:
                errors.append(exc.message)
        if self._x11.available and self._x11.activate_pid(pid):
            time.sleep(0.05)
            try:
                self._x11.press_agent_key(key)
                return
            except Problem as exc:
                errors.append(str(exc))
        if not errors:
            raise PermissionProblem(
                "Key input is not available on this desktop session. On Wayland, approve the RemoteDesktop portal prompt; on X11, ensure libXtst is installed."
            )
        raise PermissionProblem("Could not send the key: " + "; ".join(errors))

    def _press_control(self, item: dict, ref: _ElementRef) -> None:
        acc = ref.accessible
        actions = _safe_call(lambda: acc.get_n_actions(), 0) or 0
        if actions:
            preferred = ("click", "press", "activate", "toggle", "jump", "open", "check", "uncheck", "select")
            chosen: Optional[int] = None
            for index in range(actions):
                name = _safe_call(lambda i=index: acc.get_action_name(i)) or ""
                if str(name).strip().lower() in preferred:
                    chosen = index
                    break
            if chosen is None:
                chosen = 0
            result = _safe_call(lambda: acc.do_action(chosen))
            if result:
                return
        # Pointer fallback only for real X11/XWayland windows where XTest can reach them and
        # we can prove focus moved to the target (never a blind Wayland click).
        if session_type() != "wayland" and self._x11.available:
            x11_window = self._x11.find_window_for_pid(item["pid"])
            if x11_window is not None and self._x11.activate_pid(item["pid"]):
                time.sleep(0.06)
                if self._x11.focused_window_pid() == item["pid"]:
                    center = self._x11_control_center(item["pid"], acc)
                    if center is not None:
                        self._x11.click_abs(center[0], center[1])
                        return
        raise Problem("That control has no Accessibility action and cannot be clicked on this desktop.")

    def _x11_control_center(self, pid: int, acc: Any) -> Optional[tuple[int, int]]:
        """Translate AT-SPI window-relative extents with the X11 window origin.

        GTK4's SCREEN extents can be all-zero in some compositors, while WINDOW
        extents are reliable once combined with the real X11 window origin.
        """
        bounds = self._x11.window_bounds(pid)
        if bounds is None:
            return None
        ox, oy, _w, _h = bounds
        try:
            ext = acc.get_extents(Atspi.CoordType.WINDOW)
            if ext is not None and ext.width > 0 and ext.height > 0:
                return (ox + int(ext.x + ext.width / 2), oy + int(ext.y + ext.height / 2))
        except Exception:
            pass
        return None

    def _type_into(self, item: dict, ref: _ElementRef, control: ScreenControl, text: str, submit: bool) -> None:
        acc = ref.accessible
        existing = self._read_text(acc) if not control.is_secure else ""
        if control.kind == ControlKind.FIELD:
            new_text = text
        else:
            if existing == text or not existing:
                new_text = text
            else:
                separator = "" if existing.endswith(("\n", " ")) else "\n"
                new_text = existing + separator + text
        if not (control.kind == ControlKind.FIELD and existing == text):
            try:
                ok = Atspi.EditableText.set_text_contents(acc, new_text)
            except Exception as exc:
                raise Problem("That field cannot be edited through Accessibility on this desktop.") from exc
            if ok is False:
                raise Problem("That field did not accept the text.")
            # Verify the field shows the new content (apps can reject or transform input).
            current = self._read_text(acc)
            if new_text.strip() and current.strip() != new_text.strip():
                preview = ScreenState.clean(current, 120)
                raise Problem(f"The field did not accept the text; it now has “{preview}”.")
        if submit:
            frame = item["frames"][0]
            if not self._ensure_active(item["pid"], frame):
                raise Problem(f"{item['name']} could not be brought to the front to press Return.")
            self._press_key_on_target(item["pid"], frame, AgentKey.ENTER)

    def _scroll_target(self, item: dict, direction: str) -> None:
        frame = item["frames"][0]
        if not self._ensure_active(item["pid"], frame):
            raise Problem(f"{item['name']} could not be brought to the front to scroll.")
        session = session_type()
        portals = self._portal_safe()
        if session == "wayland" and portals is not None and portals.remote_desktop_info().get("available"):
            try:
                portals.scroll_evdev(direction)
                return
            except PortalError as exc:
                if not self._x11.available:
                    raise PermissionProblem(exc.message) from exc
        if self._x11.available:
            bounds = self._x11.window_bounds(item["pid"])
            if bounds is None:
                raise Problem("Nothing to scroll.")
            x, y, w, h = bounds
            self._x11.scroll(int(x + w * 0.5), int(y + h * 0.5), direction)
            return
        raise PermissionProblem("Scrolling is not available on this desktop session.")

    # App launching / URLs ---------------------------------------------------
    def launch_app(self, name: str) -> None:
        resolved = self._catalog.resolve(name)
        if not resolved:
            raise Problem(f"No installed app is called “{name}”.")
        entry = self._catalog.get(resolved)
        if entry is None:
            raise Problem(f"{resolved} is unavailable.")
        if is_blocked(resolved) or is_blocked_executable(entry.argv[0]):
            raise Problem(f"{resolved} is off limits to the agent.")
        before_pids = {self._app_pid(a) for a in _safe_call(self._desktop_apps, []) or []}
        try:
            proc = subprocess.Popen(
                list(entry.argv),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                close_fds=True,
                start_new_session=True,
                env=sanitized_subprocess_env(),
            )
        except OSError as exc:
            raise Problem(f"Could not open {resolved}: {exc}") from exc
        record = _LaunchRecord(
            pid=proc.pid,
            name=resolved,
            entry=entry,
            time=time.monotonic(),
            before_pids=frozenset(pid for pid in before_pids if pid is not None),
        )
        self._launches.append(record)
        # Catch desktop files that exit immediately with an error.
        time.sleep(0.12)
        code = proc.poll()
        if code not in (None, 0):
            existing = self._find_app_for_entry(entry, resolved, before_pids, proc.pid)
            if not existing:
                raise Problem(f"{resolved} did not open.")
        self._status(f"Opening {resolved}")

    def _matches_entry(self, item: dict, entry: Optional[LinuxApp], name: str, launched_pid: Optional[int]) -> bool:
        if launched_pid is not None and item["pid"] == launched_pid:
            return True
        app_name = item["name"].strip().lower()
        target = name.strip().lower()
        if app_name == target or app_name in target or target in app_name and len(target) >= 4:
            return True
        if entry is not None:
            candidates = {entry.desktop_id.lower(), entry.desktop_id.lower().rsplit(".", 1)[-1]}
            if entry.startup_wm_class:
                candidates.add(entry.startup_wm_class.lower())
            if entry.argv:
                candidates.add(Path(entry.argv[0]).name.lower())
                candidates.add(Path(entry.argv[0]).stem.lower())
            if app_name in candidates:
                return True
            proc = self._proc_name(item["pid"]).lower()
            exe = Path(self._proc_exe(item["pid"]) or "").name.lower()
            if proc and proc in candidates:
                return True
            if exe and exe in candidates:
                return True
        return False

    def _find_app_for_entry(
        self, entry: Optional[LinuxApp], name: str, before_pids: set, launched_pid: Optional[int]
    ) -> Optional[dict]:
        candidates = _safe_call(self._candidates, []) or []
        for item in candidates:
            if self._matches_entry(item, entry, name, launched_pid):
                return item
        for item in candidates:
            if item["pid"] not in before_pids and item["pid"] != self._own_pid:
                # A newly created application window is the best remaining signal.
                if entry is None:
                    return item
        return None

    def _wait_for_launched_app(self, name: str, timeout: float = 5.0) -> Optional[dict]:
        resolved = self._catalog.resolve(name) or name
        entry = self._catalog.get(resolved)
        record = next((r for r in reversed(self._launches) if r.name == resolved), None)
        before_pids: set = set(record.before_pids) if record is not None else set()
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            item = self._find_app_for_entry(entry, resolved, before_pids, record.pid if record else None)
            if item is not None:
                return item
            time.sleep(0.12)
        return None

    def _foreground_for(self, name: str) -> Optional[dict]:
        item = self._wait_for_launched_app(name)
        if item is not None:
            self._preferred_pid = item["pid"]
            frame = item["frames"][0]
            self._ensure_active(item["pid"], frame)
        return item

    def open_url(self, url: str) -> None:
        valid = validate_url_text(url)
        launcher = shutil_which("xdg-open") or shutil_which("gio")
        if not launcher:
            raise Problem("No browser launcher (xdg-open) is available.")
        argv = [launcher, valid] if Path(launcher).name == "xdg-open" else [launcher, "open", valid]
        try:
            proc = subprocess.Popen(
                argv,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                close_fds=True,
                start_new_session=True,
                env=sanitized_subprocess_env(),
            )
        except OSError as exc:
            raise Problem(f"Could not open the web address: {exc}") from exc
        self._preferred_pid = None
        self._status("Opening the web address")
        # Wait briefly for an error exit; launchers often daemonize and return 0.
        time.sleep(0.25)
        code = proc.poll()
        if code not in (None, 0):
            raise Problem("Could not open the web address in a browser.")

    # Engine actions ---------------------------------------------------------
    def perform(self, step: AgentStep, screen: ScreenState) -> None:
        if step.kind == "open":
            name = step.app or ""
            self.launch_app(name)
            item = self._foreground_for(name)
            if item is None:
                # Some apps reuse an existing window or expose no AT-SPI app window yet.
                raise Problem(f"{name} did not open.")
            return
        if step.kind == "search":
            url = WebSearch.url_for(step.text or "")
            self.open_url(url)
            return
        if step.kind == "url":
            raw = step.url or ""
            valid = validate_url_text(raw)
            self.open_url(valid)
            return
        if step.kind == "wait":
            time.sleep(1.0)
            return
        if step.kind in ("answer", "ask"):
            return

        if self._target_pid is None or self._last_screen is None:
            raise Problem("No app window is open for this step.")
        item = self._select_target(self._target_pid)
        if item is None:
            raise Problem("The app changed since the screen was read.")
        if item["blocked"]:
            raise Problem(f"{item['name']} is off limits to the agent.")
        frame = item["frames"][0]

        if step.kind == "click":
            item, ref, control = self._resolve_target(step.control_id, screen)
            self._press_control(item, ref)
            time.sleep(0.2)
            self._status("")
            return
        if step.kind == "type":
            item, ref, control = self._resolve_target(step.control_id, screen)
            if not control.accepts_text:
                raise Problem(f"Control {step.control_id} does not accept text.")
            self._type_into(item, ref, control, step.text or "", bool(step.submit))
            self._status("")
            return
        if step.kind == "press":
            key = step.key
            if key is None:
                raise Problem("That key is not available.")
            self._press_key_on_target(item["pid"], frame, key)
            return
        if step.kind == "scroll":
            direction = step.direction or ""
            if direction not in ("up", "down"):
                raise Problem('Scroll "up" or "down".')
            self._scroll_target(item, direction)
            return
        raise Problem("That step cannot be performed.")

    # Capabilities -----------------------------------------------------------
    def _atspi_status(self) -> tuple[bool, bool, str]:
        """Return (import_ready, bus_ready, toolkit_enabled)."""
        if Atspi is None:
            return False, False, False
        try:
            desktop = Atspi.get_desktop(0)
            if desktop is None:
                return True, False, False
            _ = desktop.get_child_count()
            bus_ready = True
        except Exception:
            return True, False, False
        enabled = self._a11y_enabled_value()
        return True, bus_ready, bool(enabled)

    def _a11y_enabled_value(self) -> Optional[bool]:
        try:
            import gi

            gi.require_version("Gio", "2.0")
            from gi.repository import Gio, GLib

            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            reply = bus.call_sync(
                "org.a11y.Bus",
                "/org/a11y/bus",
                "org.freedesktop.DBus.Properties",
                "Get",
                GLib.Variant("(ss)", ("org.a11y.Status", "IsEnabled")),
                GLib.VariantType.new("(v)"),
                Gio.DBusCallFlags.NONE,
                500,
                None,
            )
            value = reply.unpack()[0]
            if isinstance(value, bool):
                return value
            try:
                return bool(value.unpack())
            except Exception:
                return None
        except Exception:
            return None

    # Global shortcut portal (Wayland only; explicit user action in Settings) --
    def global_shortcut_available(self) -> bool:
        if session_type() != "wayland":
            return False
        portals = self._portal_safe()
        if portals is None:
            return False
        try:
            return bool(portals.global_shortcuts_available())
        except Exception:
            return False

    def bind_global_shortcut(self, on_activated: Callable[[], None]) -> dict:
        if session_type() != "wayland":
            raise PermissionProblem("Global shortcut binding through portals is for Wayland sessions; X11 and Windows use native key grabs.")
        portals = self._portal_safe()
        if portals is None:
            raise PermissionProblem("The desktop portal is not available.")
        try:
            return portals.bind_global_shortcut(
                "toggle-bar", "Open the Windwake bar", "CTRL+ALT+SPACE", on_activated
            )
        except PortalError as exc:
            raise PermissionProblem(exc.message) from exc

    def close_global_shortcut(self) -> None:
        portals = self._portals
        if portals is not None:
            try:
                portals.close_global_shortcuts()
            except Exception:
                pass

    def capabilities(self) -> list[Capability]:
        caps: list[Capability] = []
        import_ready, bus_ready, enabled = self._atspi_status()
        session = session_type()
        if not import_ready:
            caps.append(
                Capability(
                    id="control",
                    title="Desktop observation & control",
                    status="unavailable",
                    backend="AT-SPI",
                    detail="PyGObject AT-SPI bindings are missing, so Windwake cannot read app controls on this system.",
                    remediation="Install python3-gi and gir1.2-atspi-2.0, then press Check again.",
                )
            )
        elif not bus_ready:
            caps.append(
                Capability(
                    id="control",
                    title="Desktop observation & control",
                    status="unavailable",
                    backend="AT-SPI",
                    detail="The Accessibility bus is not reachable in this session.",
                    remediation="Sign in to a desktop session with AT-SPI enabled (at-spi2-core) and press Check again.",
                )
            )
        elif not enabled:
            caps.append(
                Capability(
                    id="control",
                    title="Desktop observation & control",
                    status="limited",
                    backend="AT-SPI",
                    detail="AT-SPI is reachable, but toolkit accessibility is off for many apps. Apps may expose no controls until it is enabled.",
                    remediation="Turn on Settings → Accessibility → Screen Reader, or run: gsettings set org.gnome.desktop.interface toolkit-accessibility true",
                )
            )
        else:
            caps.append(
                Capability(
                    id="control",
                    title="Desktop observation & control",
                    status="ready",
                    backend="AT-SPI",
                    detail="Reads the front window's controls and text through AT-SPI and activates them through Accessibility actions. Accessibility-tree only: no screenshots or audio are collected.",
                )
            )

        portals = self._portal_safe()
        if session == "wayland":
            info = portals.remote_desktop_info() if portals is not None else {"available": False, "device_types": 0}
            if info.get("available") and (info.get("device_types", 7) & 1):
                caps.append(
                    Capability(
                        id="input",
                        title="Keyboard & scroll input",
                        status="ready",
                        backend="Wayland RemoteDesktop portal",
                        detail="Uses the XDG RemoteDesktop portal for Return, Tab, shortcuts and PageUp/PageDown. The system asks for approval on first use; Windwake cannot bypass a denial.",
                    )
                )
            elif self._x11.available:
                caps.append(
                    Capability(
                        id="input",
                        title="Keyboard & scroll input",
                        status="limited",
                        backend="X11 XTest (XWayland only)",
                        detail="The Wayland RemoteDesktop portal is unavailable, so key injection only works for XWayland apps, not native Wayland windows.",
                        remediation="Install a portal backend with RemoteDesktop support (xdg-desktop-portal-gnome) and sign in again.",
                    )
                )
            else:
                caps.append(
                    Capability(
                        id="input",
                        title="Keyboard & scroll input",
                        status="unavailable",
                        backend="None",
                        detail="Neither the Wayland RemoteDesktop portal nor X11 XTest is available. Accessibility actions and direct text editing still work; key presses do not.",
                        remediation="Install xdg-desktop-portal with a RemoteDesktop-capable backend.",
                    )
                )
        elif self._x11.available:
            caps.append(
                Capability(
                    id="input",
                    title="Keyboard & pointer input",
                    status="ready",
                    backend="X11 XTest",
                    detail="Injects keys, pointer clicks and scroll through XTest on the X11 display.",
                )
            )
        else:
            caps.append(
                Capability(
                    id="input",
                    title="Keyboard & pointer input",
                    status="unavailable",
                    backend="None",
                    detail="X11 XTest is unavailable (no DISPLAY or libXtst).",
                    remediation="Run inside a graphical X11 session and install libxtst6.",
                )
            )

        caps.append(
            Capability(
                id="observation",
                title="Screen observation scope",
                status="ready",
                backend="Accessibility tree only",
                detail="Windwake reads only the target window's accessibility tree while a task is running. Screenshot capture, continuous screen recording and background collection are not implemented on desktop.",
            )
        )

        hotkey_portal = portals.global_shortcuts_available() if (portals is not None and session == "wayland") else False
        if session == "wayland":
            caps.append(
                Capability(
                    id="hotkey",
                    title="Global hotkey",
                    status="needs_permission" if hotkey_portal else "limited",
                    backend="Wayland GlobalShortcuts portal" if hotkey_portal else "In-app shortcut only",
                    detail=(
                        "Ctrl+Alt+Space can be bound through the system GlobalShortcuts portal; binding asks for approval in Settings → General."
                        if hotkey_portal
                        else "This Wayland session cannot bind global hotkeys; Ctrl+Alt+Space works while a Windwake window is focused."
                    ),
                )
            )
        elif self._x11.available:
            caps.append(
                Capability(
                    id="hotkey",
                    title="Global hotkey",
                    status="ready",
                    backend="X11 key grab",
                    detail="Ctrl+Alt+Space works over other apps on this X11 display.",
                )
            )
        else:
            caps.append(
                Capability(
                    id="hotkey",
                    title="Global hotkey",
                    status="limited",
                    backend="In-app shortcut only",
                    detail="Ctrl+Alt+Space works while a Windwake window is focused.",
                )
            )
        return caps

    def shutdown(self) -> None:
        portals = self._portals
        if portals is not None:
            try:
                if hasattr(portals, "shutdown"):
                    portals.shutdown()
                else:
                    portals.close()
            except Exception:
                pass
        self._elements = {}
        self._last_screen = None


def shutil_which(name: str) -> Optional[str]:
    import shutil

    return shutil.which(name)
