"""Linux .desktop application catalog and browser-history file discovery."""

from __future__ import annotations

import configparser
import os
import re
import shlex
import shutil
from dataclasses import dataclass, field
from pathlib import Path
from typing import Optional

from ..core.policy import is_blocked, is_blocked_executable, normalized_name, resolve_app, sanitized_app_name

_FIELD_CODE_RE = re.compile(r"%[fFuUdDnNickvm]")
_SKIP_CATEGORIES = {"terminalemulator"}


@dataclass(frozen=True)
class LinuxApp:
    name: str
    argv: tuple[str, ...]
    desktop_id: str
    categories: tuple[str, ...] = ()
    startup_wm_class: str = ""
    icon: str = ""


def _desktop_dirs() -> list[Path]:
    dirs: list[Path] = []
    home = Path.home()
    data_home = os.environ.get("XDG_DATA_HOME") or str(home / ".local" / "share")
    data_dirs = os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share"
    for raw in [data_home, *data_dirs.split(":")]:
        if raw:
            path = Path(raw) / "applications"
            if path not in dirs:
                dirs.append(path)
    for path in (
        home / ".local/share/flatpak/exports/share/applications",
        Path("/var/lib/flatpak/exports/share/applications"),
        Path("/var/lib/snapd/desktop/applications"),
        Path("/var/lib/flatpak/exports/share/applications"),
    ):
        if path not in dirs:
            dirs.append(path)
    return dirs


def _current_desktops() -> set[str]:
    raw = os.environ.get("XDG_CURRENT_DESKTOP", "")
    return {part.strip().lower() for part in raw.split(":") if part.strip()}


def _exec_argv(exec_line: str) -> Optional[list[str]]:
    try:
        tokens = shlex.split(exec_line, posix=True)
    except ValueError:
        return None
    if not tokens:
        return None
    # Drop leading `env VAR=value ...` wrappers.
    if tokens[0] in ("env", "/usr/bin/env"):
        tokens = tokens[1:]
        while tokens and "=" in tokens[0] and not tokens[0].startswith("-"):
            tokens = tokens[1:]
    if not tokens:
        return None
    cleaned: list[str] = []
    for token in tokens:
        value = _FIELD_CODE_RE.sub("", token).replace("%%", "%")
        if value == "":
            continue
        cleaned.append(value)
    if not cleaned:
        return None
    binary = cleaned[0]
    if binary.startswith("/"):
        if not Path(binary).is_file():
            return None
    else:
        found = shutil.which(binary)
        if not found:
            return None
        cleaned[0] = found
    if is_blocked_executable(cleaned[0]):
        return None
    return cleaned


def _parse_desktop_file(path: Path) -> Optional[LinuxApp]:
    try:
        raw = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    if "[Desktop Entry]" not in raw:
        return None
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.optionxform = str  # preserve key case for localized keys
    try:
        parser.read_string(raw)
    except configparser.Error:
        return None
    if not parser.has_section("Desktop Entry"):
        return None
    section = parser["Desktop Entry"]

    def flag(key: str) -> bool:
        return str(section.get(key, "false")).strip().lower() == "true"

    if flag("NoDisplay") or flag("Hidden"):
        return None
    if str(section.get("Type", "Application")).strip() != "Application":
        return None
    current = _current_desktops()
    only = {p.strip().lower() for p in str(section.get("OnlyShowIn", "")).split(";") if p.strip()}
    if only and current and not (only & current):
        return None
    not_show = {p.strip().lower() for p in str(section.get("NotShowIn", "")).split(";") if p.strip()}
    if not_show and current and (not_show & current):
        return None
    try_exec = str(section.get("TryExec", "")).strip()
    if try_exec and not (shutil.which(try_exec) or (Path(try_exec).is_absolute() and Path(try_exec).is_file())):
        return None
    name = str(section.get("Name", "")).strip()
    if not name or len(name) > 120:
        return None
    if not sanitized_app_name(name) or is_blocked(name):
        return None
    exec_line = str(section.get("Exec", "")).strip()
    if not exec_line:
        return None
    argv = _exec_argv(exec_line)
    if not argv:
        return None
    categories = tuple(
        part.strip().lower()
        for part in str(section.get("Categories", "")).split(";")
        if part.strip()
    )
    if set(categories) & _SKIP_CATEGORIES:
        return None
    lowered_id = path.stem.lower()
    if any(token in lowered_id for token in ("terminal", "org.gnome.settings", "org.gnome.tweaks")):
        return None
    return LinuxApp(
        name=name,
        argv=tuple(argv),
        desktop_id=path.stem,
        categories=categories,
        startup_wm_class=str(section.get("StartupWMClass", "")).strip(),
        icon=str(section.get("Icon", "")).strip(),
    )


@dataclass
class LinuxAppCatalog:
    entries: dict[str, LinuxApp] = field(default_factory=dict)
    scanned: bool = False

    def refresh(self) -> None:
        entries: dict[str, LinuxApp] = {}
        seen_keys: set[str] = set()
        for directory in _desktop_dirs():
            try:
                files = sorted(directory.glob("*.desktop"))
            except OSError:
                continue
            for path in files:
                app = _parse_desktop_file(path)
                if app is None:
                    continue
                key = normalized_name(app.name)
                if key in seen_keys:
                    continue
                seen_keys.add(key)
                entries[app.name] = app
        self.entries = entries
        self.scanned = True

    def ensure(self) -> None:
        if not self.scanned:
            self.refresh()

    @property
    def names(self) -> list[str]:
        self.ensure()
        return list(self.entries.keys())

    def resolve(self, name: str) -> Optional[str]:
        self.ensure()
        return resolve_app(name, list(self.entries.keys()))

    def get(self, name: str) -> Optional[LinuxApp]:
        self.ensure()
        return self.entries.get(name)


def history_candidates() -> list[tuple[Path, str]]:
    """Return (sqlite file, browser) pairs for read-only history lookup."""
    home = Path.home()
    result: list[tuple[Path, str]] = []
    config = Path(os.environ.get("XDG_CONFIG_HOME") or str(home / ".config"))
    chromium_roots = [
        (config / "google-chrome", "chrome"),
        (config / "google-chrome-beta", "chrome"),
        (config / "chromium", "chromium"),
        (config / "BraveSoftware" / "Brave-Browser", "brave"),
        (config / "microsoft-edge", "edge"),
        (config / "vivaldi", "vivaldi"),
        (config / "opera", "opera"),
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
    firefox_roots = [
        (home / ".mozilla" / "firefox", "firefox"),
        (home / ".zen", "zen"),
        (config / "zen", "zen"),
    ]
    for root, browser in firefox_roots:
        if not root.is_dir():
            continue
        try:
            children = sorted(root.iterdir())
        except OSError:
            children = []
        for child in children:
            if child.is_dir():
                candidate = child / "places.sqlite"
                if candidate.is_file():
                    result.append((candidate, browser))
    # De-duplicate while preserving order.
    seen: set[Path] = set()
    unique: list[tuple[Path, str]] = []
    for path, browser in result:
        try:
            resolved = path.resolve()
        except OSError:
            resolved = path
        if resolved in seen:
            continue
        seen.add(resolved)
        unique.append((path, browser))
    return unique
