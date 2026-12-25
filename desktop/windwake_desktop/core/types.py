"""Portable data types shared by the engine, adapters and UI.

This module deliberately has no UI and no OS imports. It mirrors the macOS
`OpenfallCore.AgentTypes` behaviour closely enough that policy decisions and
prompt text stay familiar across platforms.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from enum import Enum
from typing import Iterable, Optional, Sequence, Union
from urllib.parse import urlsplit


class Problem(Exception):
    """A user-facing problem with a task step, observation or provider call."""


class Cancelled(Exception):
    """Raised inside the worker when a task has been stopped or replaced."""


class InputBlocked(Problem):
    """A request/transcript that cannot be accepted."""


class ControlKind(str, Enum):
    BUTTON = "button"
    LINK = "link"
    FIELD = "field"
    AREA = "area"
    CHECKBOX = "checkbox"
    RADIO = "radio"
    MENU = "menu"
    TAB = "tab"
    ITEM = "item"


@dataclass(frozen=True)
class ScreenControl:
    id: int
    kind: ControlKind
    label: str
    value: str = ""
    is_secure: bool = False
    is_address_bar: bool = False
    is_browser_ui: bool = False
    is_search: bool = False

    @property
    def accepts_text(self) -> bool:
        return self.kind in (ControlKind.FIELD, ControlKind.AREA)


ScreenLine = Union[ScreenControl, str]
_IN_VIEW = tuple[int, int]  # (start inclusive, end exclusive)


@dataclass(frozen=True)
class ScreenState:
    app: str
    window: str
    lines: tuple[ScreenLine, ...] = field(default_factory=tuple)
    is_browser: bool = False
    in_view: Optional[tuple[int, int]] = None

    MAX_CHARACTERS = 18_000

    @property
    def controls(self) -> list[ScreenControl]:
        return [line for line in self.lines if isinstance(line, ScreenControl)]

    def control(self, control_id: int) -> Optional[ScreenControl]:
        for line in self.lines:
            if isinstance(line, ScreenControl) and line.id == control_id:
                return line
        return None

    def has_same_controls(self, other: "ScreenState") -> bool:
        if self.app != other.app or self.window != other.window:
            return False
        mine, theirs = self.controls, other.controls
        if len(mine) != len(theirs):
            return False
        return all(
            a.id == b.id
            and a.kind == b.kind
            and a.label == b.label
            and a.is_secure == b.is_secure
            for a, b in zip(mine, theirs)
        )

    @property
    def rendered(self) -> str:
        """The screen as the model reads it. Secure field values never appear."""

        def write_page(lines: Sequence[ScreenLine]) -> tuple[str, bool, bool]:
            """Return (text, is_over, is_full)."""
            parts: list[str] = []
            state = {"count": 0, "over": False, "full": False}

            def add(row: str) -> bool:
                if state["full"]:
                    return False
                length = len(row)
                if state["count"] + length + 1 > self.MAX_CHARACTERS:
                    state["over"] = True
                if state["count"] + length > self.MAX_CHARACTERS:
                    parts.append("(more below, scroll to see it)\n")
                    state["full"] = True
                    return False
                parts.append(row)
                parts.append("\n")
                state["count"] += length + 1
                return True

            whole: Optional[str] = None
            whole_len = 0

            def flush() -> bool:
                nonlocal whole
                if whole is None:
                    return True
                pending, whole = whole, None
                return add("- " + ScreenState.clean(pending, 300))

            for line in lines:
                if isinstance(line, ScreenControl):
                    if not flush():
                        break
                    if not add(ScreenState._control_row(line)):
                        break
                else:
                    more = len(line)
                    if whole is not None and whole_len + more < 280:
                        whole = whole + " " + line
                        whole_len = len(whole)
                    else:
                        if not flush():
                            break
                        whole = line
                        whole_len = more
            else:
                flush()

            return "".join(parts), state["over"], state["full"]

        text, is_over, _ = write_page(self.lines)
        if is_over and self.in_view is not None:
            start, end = self.in_view
            if start > 0 and end <= len(self.lines):
                above = "(more above, scroll up to see it)"
                rest, _, _ = write_page(self.lines[start:])
                text = above + "\n" + rest
        return text if text else "(nothing readable)"

    @staticmethod
    def _control_row(control: ScreenControl) -> str:
        row = f'[{control.id}] {control.kind.value} "{ScreenState.clean(control.label, 100)}"'
        if control.is_address_bar:
            row += " (address bar)"
        if control.is_search:
            row += " (search field)"
        if control.is_secure:
            row += " (password, off limits)"
        elif control.value:
            row += f' = "{ScreenState.clean(control.value, 120)}"'
        return row

    @staticmethod
    def clean(text: str, limit: int) -> str:
        """One line without control characters, double quotes or runs of spaces."""
        if limit <= 0:
            return ""
        cleaned_chars: list[str] = []
        for ch in text:
            code = ord(ch)
            if code < 0x20 or code == 0x7F or ch == '"' or (0x80 <= code <= 0x9F):
                cleaned_chars.append(" ")
            else:
                cleaned_chars.append(ch)
        flat = " ".join("".join(cleaned_chars).split())
        if len(flat) > limit:
            return flat[: max(0, limit - 1)] + "…"
        return flat


class AgentKey(str, Enum):
    ENTER = "enter"
    ESCAPE = "escape"
    TAB = "tab"
    UP = "up"
    DOWN = "down"
    LEFT = "left"
    RIGHT = "right"
    NEW_TAB = "newTab"
    CLOSE_TAB = "closeTab"
    FIND = "find"
    RELOAD = "reload"
    BACK = "back"
    ADDRESS = "address"
    NEW = "new"

    @classmethod
    def from_value(cls, value: str) -> Optional["AgentKey"]:
        for key in cls:
            if key.value == value:
                return key
        return None


@dataclass(frozen=True)
class AgentStep:
    kind: str
    app: Optional[str] = None
    text: Optional[str] = None
    url: Optional[str] = None
    control_id: Optional[int] = None
    submit: bool = False
    key: Optional[AgentKey] = None
    direction: Optional[str] = None

    # Constructors -----------------------------------------------------------
    @classmethod
    def open(cls, app: str) -> "AgentStep":
        return cls(kind="open", app=app)

    @classmethod
    def search(cls, query: str) -> "AgentStep":
        return cls(kind="search", text=query)

    @classmethod
    def go_to(cls, url: str) -> "AgentStep":
        return cls(kind="url", url=url)

    @classmethod
    def click(cls, control_id: int) -> "AgentStep":
        return cls(kind="click", control_id=control_id)

    @classmethod
    def type_into(cls, control_id: int, text: str, submit: bool = False) -> "AgentStep":
        return cls(kind="type", control_id=control_id, text=text, submit=submit)

    @classmethod
    def press(cls, key: AgentKey) -> "AgentStep":
        return cls(kind="press", key=key)

    @classmethod
    def scroll(cls, direction: str) -> "AgentStep":
        return cls(kind="scroll", direction=direction)

    @classmethod
    def wait(cls) -> "AgentStep":
        return cls(kind="wait")

    @classmethod
    def answer(cls, text: str) -> "AgentStep":
        return cls(kind="answer", text=text)

    @classmethod
    def ask(cls, text: str) -> "AgentStep":
        return cls(kind="ask", text=text)

    @property
    def is_wait(self) -> bool:
        return self.kind == "wait"

    @property
    def can_follow(self) -> bool:
        """Acts on a control or the keyboard, so another may follow on the same look."""
        return self.kind in ("click", "type", "press")

    def summary(self, screen: ScreenState) -> str:
        def name(control_id: Optional[int]) -> str:
            if control_id is None:
                return "control ?"
            control = screen.control(control_id)
            if control is None:
                return f"control {control_id}"
            label = ScreenState.clean(control.label, 60)
            return f"“{label}”" if label else f"unlabeled {control.kind.value}"

        if self.kind == "open":
            return f"Open {self.app}"
        if self.kind == "search":
            return f"Search the web for “{self.text}”"
        if self.kind == "url":
            return f"Go to {self.url}"
        if self.kind == "click":
            return f"Click {name(self.control_id)}"
        if self.kind == "type":
            label = ScreenState.clean(self.text or "", 80)
            suffix = " and press Return" if self.submit else ""
            return f"Type “{label}” in {name(self.control_id)}{suffix}"
        if self.kind == "press":
            return f"Press {self.key.value if self.key else '?'}"
        if self.kind == "scroll":
            return f"Scroll {self.direction}"
        if self.kind == "wait":
            return "Wait for the screen"
        if self.kind in ("answer", "ask"):
            return self.text or ""
        return self.kind


def validate_url_text(text: str) -> str:
    """Validate an absolute http(s) URL and return it unchanged.

    Raises Problem for non-http(s), credential-bearing, whitespace/control or
    hostless addresses. Used before any URL reaches an OS opener.
    """
    if not isinstance(text, str):
        raise Problem("The address is not text.")
    if len(text) > 2048:
        raise Problem("The address is too long.")
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F for ch in text):
        raise Problem("The address contains control characters.")
    if any(ch.isspace() for ch in text):
        raise Problem("The address contains spaces.")
    try:
        parts = urlsplit(text)
    except ValueError as exc:
        raise Problem("That web address is not valid.") from exc
    if parts.scheme.lower() not in ("http", "https"):
        raise Problem("\"url\" needs a full https address.")
    if not parts.hostname:
        raise Problem("\"url\" needs a full https address.")
    try:
        _ = parts.port
    except ValueError as exc:
        raise Problem("That web address has an invalid port.") from exc
    if parts.username is not None or parts.password is not None:
        raise Problem("Web addresses cannot contain a user name or password.")
    # Reject non-ASCII hostnames (IDNA is left to the browser's own address bar).
    try:
        parts.hostname.encode("ascii")
    except UnicodeEncodeError as exc:
        raise Problem("Use a plain ASCII host name in web addresses.") from exc
    return text


def strip_code_fence(body: str) -> str:
    body = body.strip()
    if body.startswith("```"):
        start = body.find("{")
        end = body.rfind("}")
        if start != -1 and end > start:
            return body[start : end + 1]
    return body


_CONTROL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
_BIDI = {
    0x061C,
    0x200E,
    0x200F,
    0x202A,
    0x202B,
    0x202C,
    0x202D,
    0x202E,
    0x2066,
    0x2067,
    0x2068,
    0x2069,
}


def has_bidi_or_control(text: str, allow_newline: bool = False) -> bool:
    for ch in text:
        code = ord(ch)
        if code in _BIDI:
            return True
        if code == 0x0A or code == 0x0D:
            if not allow_newline:
                return True
            continue
        if (code < 0x20) or code == 0x7F or (0x80 <= code <= 0x9F):
            return True
    return False
