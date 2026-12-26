"""Hard policy rules and human-approval decisions, enforced in code.

This is a direct port of the macOS `AgentPolicy` / `Approvals` rules. The model
never sees these rules as something it can override: every proposed step passes
through `decide()` immediately before it runs. There is no shell/exec/script
step in `AgentStep`, so no model output can become an arbitrary command.
"""

from __future__ import annotations

import ipaddress
import re
import string
from dataclasses import dataclass
from typing import Iterable, Optional, Sequence
from urllib.parse import urlsplit

from .types import AgentKey, AgentStep, ControlKind, Problem, ScreenControl, ScreenState

# macOS list preserved verbatim plus Windows 11 / Linux names and executables.
BLOCKED_APPS: frozenset[str] = frozenset(
    {
        # macOS / shared
        "terminal",
        "iterm",
        "iterm2",
        "warp",
        "ghostty",
        "kitty",
        "alacritty",
        "keychain access",
        "passwords",
        "password manager",
        "passwords and keys",
        "1password",
        "bitwarden",
        "lastpass",
        "dashlane",
        "keepassxc",
        "system settings",
        "openfall",
        "windwake",
        "script editor",
        "automator",
        # Windows 11
        "windows terminal",
        "command prompt",
        "cmd",
        "powershell",
        "windows powershell",
        "pwsh",
        "powershell ise",
        "registry editor",
        "settings",
        "control panel",
        "credential manager",
        "windows security",
        "task manager",
        "microsoft store",
        "keychain",
        "proton pass",
        "keeper",
        "nordpass",
        "roboform",
        "keepass",
        # Linux
        "gnome terminal",
        "kgx",
        "konsole",
        "xterm",
        "tilix",
        "terminator",
        "sakura",
        "qterminal",
        "lxterminal",
        "xfce4-terminal",
        "mate-terminal",
        "gnome settings",
        "gnome control center",
        "seahorse",
        "passwords and keys",
        "kwallet",
        "keepassxc",
    }
)

# Adapters also refuse when a process executable matches one of these, even if
# the visible application name looks harmless.
BLOCKED_EXECUTABLES: frozenset[str] = frozenset(
    {
        "terminal",
        "gnome-terminal",
        "gnome-terminal-server",
        "kgx",
        "konsole",
        "xterm",
        "alacritty",
        "kitty",
        "wezterm",
        "wezterm-gui",
        "tilix",
        "terminator",
        "qterminal",
        "lxterminal",
        "xfce4-terminal",
        "mate-terminal",
        "sakura",
        "cmd.exe",
        "powershell.exe",
        "pwsh.exe",
        "windowsterminal.exe",
        "openconsole.exe",
        "conhost.exe",
        "regedit.exe",
        "systemsettings.exe",
        "keepassxc",
        "keepass",
        "keepassx",
        "1password",
        "bitwarden",
        "lastpass",
        "seahorse",
        "kwalletmanager5",
        "windwake",
        "openfall",
        "osascript",
    }
)


def normalize_app_name(app: str) -> str:
    return " ".join(app.strip().lower().split())


def _strip_exe(name: str) -> str:
    lower = normalize_app_name(name)
    if lower.endswith(".exe"):
        lower = lower[:-4]
    return lower


def is_blocked(app: str) -> bool:
    """True when an app is off limits to the agent (read and control)."""
    if not app:
        return False
    lower = normalize_app_name(app)
    if lower in BLOCKED_APPS or _strip_exe(lower) in BLOCKED_APPS:
        return True
    # Match terminal emulator variants regardless of where "terminal" lands in
    # the visible name (for example "Xfce Terminal"), not only at the prefix.
    if any(token in lower for token in ("terminal", "windwake", "openfall")):
        return True
    # Adapter-friendly names such as "Terminal (GNOME)" or "Windwake desktop".
    for blocked in ("terminal", "windwake", "openfall", "powershell", "command prompt"):
        if lower == blocked or lower.startswith(blocked + " ") or lower.startswith(blocked + "("):
            return True
    return False


def is_blocked_executable(executable: str) -> bool:
    if not executable:
        return False
    base = executable.replace("\\", "/").rsplit("/", 1)[-1].lower()
    return base in BLOCKED_EXECUTABLES or _strip_exe(base) in BLOCKED_APPS


_WORD_RE = re.compile(r"[^\W_]+", re.UNICODE)


def words(text: str) -> list[str]:
    return [w.lower() for w in _WORD_RE.findall(text)]


RISKY_WORDS: frozenset[str] = frozenset(
    {
        "send",
        "submit",
        "post",
        "publish",
        "share",
        "reply",
        "tweet",
        "comment",
        "invite",
        "delete",
        "remove",
        "erase",
        "trash",
        "discard",
        "clear",
        "reset",
        "uninstall",
        "empty",
        "buy",
        "pay",
        "purchase",
        "order",
        "checkout",
        "subscribe",
        "donate",
        "book",
        "reserve",
        "confirm",
        "accept",
        "agree",
        "allow",
        "authorize",
        "approve",
        "grant",
        "install",
        "enable",
        "disable",
        "transfer",
        "merge",
        "deploy",
        "unsubscribe",
        "logout",
        "quit",
        "overwrite",
        "replace",
        "save",
        "download",
        "upload",
        "call",
        "join",
        "unfollow",
        "follow",
        "block",
        "login",
        "register",
        "continue",
        "ok",
        "yes",
        "run",
        "rerun",
        "trigger",
        "retry",
        "execute",
        "start",
        "restart",
        "stop",
        "kill",
        "rollback",
        "release",
        "schedule",
    }
)
RISKY_PHRASES: tuple[str, ...] = (
    "sign in",
    "sign up",
    "sign out",
    "log in",
    "log out",
    "place order",
)


def is_risky(label: str) -> bool:
    parts = words(label)
    joined = " " + " ".join(parts) + " "
    return any(p in RISKY_WORDS for p in parts) or any(f" {phrase} " in joined for phrase in RISKY_PHRASES)


FILLERS: frozenset[str] = frozenset(
    {
        "a",
        "an",
        "the",
        "of",
        "for",
        "in",
        "on",
        "to",
        "and",
        "or",
        "with",
        "vs",
        "is",
        "what",
        "how",
        "official",
        "site",
        "latest",
        "available",
    }
)


def comes_from_goal(text: str, goal: str) -> bool:
    """True when text leaving this computer comes from the user's request."""
    known = set(words(goal)) | FILLERS
    parts = words(text)
    return bool(parts) and all(p in known for p in parts)


def origin_of(url: str) -> str:
    parts = urlsplit(url)
    scheme = (parts.scheme or "").lower()
    host = (parts.hostname or "").lower()
    port = parts.port
    suffix = ""
    if port is not None and not ((scheme == "https" and port == 443) or (scheme == "http" and port == 80)):
        suffix = f":{port}"
    return f"{scheme}://{host}{suffix}"


def url_acts(url: str) -> bool:
    """True for an address that probably does something (logout, delete, ...)."""
    parts = urlsplit(url)
    place = words((parts.path or "") + " " + (parts.fragment or ""))
    return bool(
        set(place)
        & {
            "logout",
            "signout",
            "login",
            "signin",
            "auth",
            "oauth",
            "oauth2",
            "callback",
            "sso",
            "token",
            "delete",
            "remove",
            "unsubscribe",
            "confirm",
            "verify",
            "reset",
            "revoke",
            "cancel",
        }
    )


def url_has_query(url: str) -> bool:
    return "?" in url


def url_has_fragment(url: str) -> bool:
    return "#" in url


def is_private(host: str) -> bool:
    """A name or number that exists only on this computer or its own network."""
    host = host.strip().lower()
    if not host:
        return False
    if host == "localhost" or host.endswith(".local") or host.endswith(".localhost"):
        return True
    try:
        ip = ipaddress.ip_address(host)
        return bool(ip.is_private or ip.is_loopback or ip.is_link_local)
    except ValueError:
        pass
    parts = host.split(".")
    if len(parts) == 4:
        try:
            a, b = int(parts[0]), int(parts[1])
            if all(0 <= int(p) <= 255 for p in parts):
                return a == 10 or a == 127 or (a == 192 and b == 168) or (a == 172 and 16 <= b <= 31)
        except ValueError:
            pass
    return "." not in host and ":" not in host


# --- App name matching (ported from AppNames) --------------------------------

ALIAS_GROUPS: tuple[tuple[str, ...], ...] = (
    ("brave browser", "brave"),
    ("google chrome", "chrome"),
    ("microsoft edge", "edge"),
    ("visual studio code", "vs code", "vscode"),
    ("firefox web browser", "firefox"),
    ("gnome calculator", "calculator"),
    ("gnome files", "files", "nautilus"),
    ("file manager", "files"),
    ("text editor", "texteditor"),
    ("notepad", "notepad"),
)

_UNSAFE_CHARS = set('/\\~;|&`$<>:"*?{}=!#%^[],@')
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


def normalized_name(raw: str) -> str:
    return " ".join(raw.strip().split()).lower()


def is_safe_app_name(text: str) -> bool:
    if not text or text.startswith("-") or text.startswith("."):
        return False
    if "--" in text:
        return False
    for ch in text:
        code = ord(ch)
        if ch in _UNSAFE_CHARS or code in _BIDI or code < 0x20 or code == 0x7F or 0x80 <= code <= 0x9F:
            return False
    return True


def sanitized_app_name(raw: str) -> Optional[str]:
    trimmed = raw.strip()
    return trimmed if is_safe_app_name(trimmed) else None


def accepted_phrases(name: str) -> list[str]:
    key = normalized_name(name)
    if not key:
        return []
    phrases = [key]
    for group in ALIAS_GROUPS:
        if key in group:
            for alias in group:
                if alias not in phrases:
                    phrases.append(alias)
    return phrases


def _contains_whole_words(phrase: str, text: str) -> bool:
    if not phrase:
        return False
    start = 0
    while True:
        idx = text.find(phrase, start)
        if idx == -1:
            return False
        before = text[idx - 1] if idx > 0 else ""
        after = text[idx + len(phrase)] if idx + len(phrase) < len(text) else ""
        if not (before.isalnum() or before == "_") and not (after.isalnum() or after == "_"):
            return True
        start = idx + 1


def mentioned_apps(goal: str, installed_apps: Sequence[str], max_apps: int = 5) -> list[str]:
    normalized_goal = normalized_name(goal)
    if not normalized_goal:
        return []
    results: list[str] = []
    seen: set[str] = set()
    for raw in installed_apps:
        if len(results) >= max_apps:
            break
        app = sanitized_app_name(raw)
        if not app:
            continue
        key = normalized_name(app)
        if not key or key in seen or is_blocked(app):
            continue
        if any(_contains_whole_words(phrase, normalized_goal) for phrase in accepted_phrases(app)):
            seen.add(key)
            results.append(app)
    return results


def apps_named(in_goal: str, installed: Sequence[str]) -> list[str]:
    """Apps the user names as the place to work (filtered for blocked apps)."""
    return [app for app in mentioned_apps(in_goal, installed) if not is_blocked(app)]


def resolve_app(target: str, installed_apps: Sequence[str]) -> Optional[str]:
    """Resolve what the model called an app to one installed, safe app name."""
    key = normalized_name(target)
    if not key or not is_safe_app_name(key):
        return None
    if is_blocked(key):
        return None
    matches: list[str] = []
    seen: set[str] = set()
    for raw in installed_apps:
        app = sanitized_app_name(raw)
        if not app:
            continue
        app_key = normalized_name(app)
        if not app_key or app_key in seen:
            continue
        seen.add(app_key)
        if key in accepted_phrases(app):
            matches.append(app)
    if len(matches) == 1:
        return matches[0]
    return None


# --- Approvals ---------------------------------------------------------------


@dataclass(frozen=True)
class Approvals:
    everyday: bool = False
    serious: bool = True

    @classmethod
    def all(cls) -> "Approvals":
        return cls(everyday=True, serious=True)


@dataclass(frozen=True)
class KnownSiteLike:
    """Structural interface for sites; avoids a policy/sites import cycle."""

    url: str
    origin: str


def _known_urls(known: Iterable[object]) -> list[tuple[str, str]]:
    result = []
    for site in known:
        if isinstance(site, KnownSiteLike):
            result.append((site.url, site.origin))
        elif isinstance(site, dict):
            result.append((str(site.get("url", "")), str(site.get("origin", ""))))
        else:
            url = getattr(site, "url", None)
            origin = getattr(site, "origin", None)
            if isinstance(url, str) and isinstance(origin, str):
                result.append((url, origin))
    return result


class AgentPolicy:
    Verdict = tuple[str, str]  # ("allow" | "confirm" | "refuse", reason)

    PAYING = frozenset(
        {"buy", "pay", "payment", "purchase", "order", "checkout", "subscribe", "donate", "book", "reserve", "transfer"}
    )
    SENDING = (
        frozenset({"send", "submit", "post", "publish", "share", "reply", "tweet", "comment", "invite", "forward"}),
        frozenset(
            {
                "send",
                "submit",
                "post",
                "publish",
                "share",
                "reply",
                "respond",
                "tweet",
                "comment",
                "invite",
                "forward",
                "message",
                "text",
                "email",
                "mail",
                "tell",
                "ask",
            }
        ),
    )
    ACTIONS = (
        SENDING,
        (
            frozenset(
                {
                    "delete",
                    "remove",
                    "erase",
                    "trash",
                    "discard",
                    "uninstall",
                    "empty",
                    "overwrite",
                    "wipe",
                    "replace",
                }
            ),
            frozenset(
                {
                    "delete",
                    "remove",
                    "erase",
                    "trash",
                    "discard",
                    "uninstall",
                    "empty",
                    "overwrite",
                    "wipe",
                    "replace",
                    "clear",
                    "clean",
                }
            ),
        ),
        (frozenset({"reset"}), frozenset({"reset", "restore"})),
        (
            frozenset(
                {
                    "run",
                    "rerun",
                    "re-run",
                    "trigger",
                    "retry",
                    "execute",
                    "deploy",
                    "merge",
                    "rollback",
                    "release",
                    "start",
                    "restart",
                    "stop",
                    "kill",
                }
            ),
            frozenset(
                {
                    "run",
                    "rerun",
                    "trigger",
                    "retry",
                    "execute",
                    "deploy",
                    "merge",
                    "rollback",
                    "release",
                    "start",
                    "restart",
                    "stop",
                    "kill",
                    "launch",
                }
            ),
        ),
        (frozenset({"authorize", "approve", "grant", "install"}), frozenset({"authorize", "approve", "grant", "install", "allow", "update"})),
    )
    NOUNS = frozenset(
        {
            "post",
            "reply",
            "comment",
            "share",
            "run",
            "release",
            "merge",
            "start",
            "stop",
            "message",
            "text",
            "email",
            "mail",
            "tell",
            "ask",
            "update",
            "tweet",
            "trash",
            "empty",
            "clean",
            "clear",
            "forward",
            "trigger",
            "launch",
        }
    )
    COMPOSING = frozenset(
        {"write", "type", "enter", "fill", "draft", "compose", "create", "add", "translate", "rewrite", "answer", "put", "insert", "note"}
    )
    BEFORE = frozenset({"and", "then", "to", "please", "you", "just", "click", "press", "hit", "also", "now", "i"})

    @staticmethod
    def _goal_parts(goal: str) -> list[str]:
        folded = goal.lower().replace("’", "'")
        raw_parts = re.split(r"[^\w',.;:\n]+", folded)
        return [part for part in raw_parts if part]

    @classmethod
    def wants(cls, verbs: Iterable[str], goal: str) -> bool:
        verbs_set = set(verbs)
        parts = cls._goal_parts(goal)
        for index, part in enumerate(parts):
            word = part.strip(string.punctuation).strip("“”‘’")
            if word not in verbs_set:
                continue
            previous = parts[index - 1] if index > 0 else ""
            if previous in ("don't", "not", "never", "without", "dont"):
                continue
            if word in ("tell", "ask", "text", "email", "message") and index + 1 < len(parts):
                nxt = parts[index + 1].strip(string.punctuation).strip("“”‘’")
                if nxt in ("me", "us"):
                    continue
            is_start = previous == "" or previous[-1] in ",.;:"
            if word not in cls.NOUNS or is_start or previous in cls.BEFORE:
                return True
        return False

    @staticmethod
    def _is_message(control: ScreenControl) -> bool:
        return bool(set(words(control.label)) & {"message", "comment", "reply", "chat", "post", "email"})

    @staticmethod
    def _label_tokens(control: ScreenControl) -> list[str]:
        result = []
        for raw in control.label.lower().split():
            token = raw.strip(string.punctuation + "€£¥$")
            if token:
                result.append(token)
        return result

    @classmethod
    def serious_reason(cls, step: AgentStep, screen: ScreenState, goal: str) -> Optional[str]:
        if step.kind == "click":
            control = screen.control(step.control_id) if step.control_id is not None else None
            if control is None or control.accepts_text:
                return None
            label = cls._label_tokens(control)
            said = set(label[:3] if len(label) > 4 else label)
            if control.kind == ControlKind.LINK:
                if len(label) > 4:
                    return None
                if (said & cls.PAYING) and (said & {"now", "place", "confirm"}):
                    return "This may spend money."
            elif (said & cls.PAYING) and not (said & {"history", "details", "status", "number", "summary"}):
                return "This may spend money."
            for labels, requests in cls.ACTIONS:
                if said & labels:
                    if not cls.wants(requests, goal):
                        return "This may be hard to undo, and your request did not ask for it."
            return None
        if step.kind == "type":
            control = screen.control(step.control_id) if step.control_id is not None else None
            if control is None or control.is_browser_ui or control.is_address_bar:
                return None
            is_search = control.is_search or bool(set(words(control.label)) & {"search", "filter", "find"})
            is_own = comes_from_goal(step.text or "", goal)
            if cls.wants(cls.SENDING[1], goal) or (is_own and not (step.submit and cls._is_message(control))):
                return None
            if step.submit:
                return None if is_search else "Return may send this text, and your request did not ask for that."
            if screen.is_browser and not is_search and not cls.wants(cls.COMPOSING, goal):
                return "This text is not from your request, and the page can read it."
            return None
        if step.kind == "press" and step.key == AgentKey.ENTER:
            has_draft = any(
                c.accepts_text
                and not c.is_browser_ui
                and c.value != ""
                and (c.kind == ControlKind.AREA or cls._is_message(c))
                for c in screen.controls
            )
            return (
                "Return may send what is written here, and your request did not ask for that."
                if has_draft and not cls.wants(cls.SENDING[1], goal)
                else None
            )
        return None

    @classmethod
    def judge(
        cls,
        step: AgentStep,
        screen: ScreenState,
        goal: str,
        granted: set[str],
        known: Sequence[object] = (),
    ) -> tuple[str, str]:
        if step.kind in ("answer", "ask", "wait"):
            return ("allow", "")
        known_pairs = _known_urls(known)
        if step.kind == "open":
            app = step.app or ""
            return ("refuse", f"{app} is off limits to the agent.") if is_blocked(app) else ("allow", "")
        if step.kind == "search":
            query = step.text or ""
            if comes_from_goal(query, goal):
                return ("allow", "")
            return ("confirm", "This search uses words that are not in your request.")
        if step.kind == "url":
            raw = step.url or ""
            try:
                parts = urlsplit(raw)
            except ValueError:
                return ("refuse", "Only web addresses can be opened.")
            scheme = (parts.scheme or "").lower()
            host = (parts.hostname or "").lower()
            if scheme not in ("http", "https") or not host or parts.username is not None or parts.password is not None:
                return ("refuse", "Only web addresses can be opened.")
            origin = origin_of(raw)
            if any(url == raw for url, _ in known_pairs):
                return ("allow", "")
            if not url_has_query(raw) and not url_acts(raw) and any(o == origin for _, o in known_pairs):
                return ("allow", "")
            if scheme != "https" and not is_private(host):
                return ("refuse", "Only https web addresses can be opened, except on your own network.")
            bare = host[4:] if host.startswith("www.") else host
            is_plain = not url_has_query(raw) and not url_has_fragment(raw)
            site = bare.split(".")[0] if bare else bare
            asked = bare in goal.lower() or site in words(goal)
            if asked and is_plain:
                return ("allow", "")
            return ("confirm", "You did not name this address in your request.")

        # Everything below acts inside the front app.
        if is_blocked(screen.app):
            return ("refuse", f"{screen.app} is off limits to the agent.")
        if screen.app not in granted:
            return ("confirm", f"First action in {screen.app}.")
        if step.kind == "click":
            control = screen.control(step.control_id) if step.control_id is not None else None
            if control is None:
                return ("refuse", f"Control {step.control_id} is not on screen.")
            if control.is_secure:
                return ("refuse", "Password fields are off limits.")
            if control.accepts_text:
                return ("allow", "")
            if not control.label.strip():
                return ("confirm", "This control has no name.")
            if control.kind == ControlKind.LINK and len(words(control.label)) > 4:
                return ("allow", "")
            if is_risky(control.label):
                return ("confirm", "This may be hard to undo.")
            return ("allow", "")
        if step.kind == "type":
            control = screen.control(step.control_id) if step.control_id is not None else None
            if control is None:
                return ("refuse", f"Control {step.control_id} is not on screen.")
            if control.is_secure:
                return ("refuse", "Password fields are off limits.")
            if not control.accepts_text:
                return ("refuse", f"Control {step.control_id} does not accept text.")
            text = step.text or ""
            if ("\n" in text or "\r" in text) and control.kind == ControlKind.FIELD:
                return ("refuse", "A single-line field cannot take several lines.")
            if control.is_browser_ui and not control.is_address_bar:
                return ("allow", "")
            if step.submit:
                is_search = (
                    control.is_address_bar
                    or control.is_search
                    or bool(set(words(control.label)) & {"search", "filter", "find"})
                )
                if is_search and comes_from_goal(text, goal):
                    return ("allow", "")
                return ("confirm", "Return may send this text.")
            if screen.is_browser and not comes_from_goal(text, goal):
                return ("confirm", "This text is not from your request.")
            return ("allow", "")
        if step.kind == "press":
            if step.key == AgentKey.ENTER:
                return ("confirm", "Return may submit or send something.")
            if step.key == AgentKey.CLOSE_TAB:
                return ("confirm", "This closes a tab.")
            return ("allow", "")
        return ("allow", "")

    @classmethod
    def decide(
        cls,
        step: AgentStep,
        screen: ScreenState,
        goal: str,
        granted: set[str],
        known: Sequence[object] = (),
        approvals: Optional[Approvals] = None,
    ) -> tuple[str, str]:
        approvals = approvals or Approvals()
        if approvals.everyday:
            return cls.judge(step, screen, goal, granted, known)
        verdict = cls.judge(step, screen, goal, set(granted) | {screen.app}, known)
        if verdict[0] == "refuse":
            return verdict
        if step.kind == "url":
            raw = step.url or ""
            if any(url == raw for url, _ in _known_urls(known)):
                return ("allow", "")
            if url_has_query(raw) or url_acts(raw):
                return ("refuse", 'Open the plain address of the site and use its own controls, or use "search".')
            return ("allow", "")
        if step.kind in ("click", "type", "press", "scroll"):
            if screen.app not in granted:
                return ("refuse", f"{screen.app} is not part of this task yet. Open the app you need first.")
        if approvals.serious:
            reason = cls.serious_reason(step, screen, goal)
            if reason:
                return ("confirm", reason)
        return ("allow", "")
