"""Local preferences and non-secret catalog cache.

Secrets are never written here: provider keys live in the OS keyring (or only
in memory for the session). Writes are atomic and private (0600 files, 0700
directories) on POSIX; Windows inherits per-user ACLs from %APPDATA%.
"""

from __future__ import annotations

import json
import os
import sys
import tempfile
import threading
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Optional

from .providers import CatalogSnapshot, ProviderSettings

APPEARANCES = ("dark", "light", "system")


def app_data_dir() -> Path:
    override = os.environ.get("WINDWAKE_HOME", "").strip()
    if override:
        return Path(override).expanduser()
    if sys.platform == "win32":
        base = os.environ.get("APPDATA") or str(Path.home() / "AppData" / "Roaming")
        return Path(base) / "Windwake"
    base = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")
    return Path(base) / "Windwake"


def _atomic_write_json(path: Path, payload: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(path.parent, 0o700)
    except OSError:
        pass
    text = json.dumps(payload, indent=2, sort_keys=True) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=str(path.parent))
    try:
        try:
            os.fchmod(fd, 0o600)
        except (OSError, AttributeError):
            pass
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
            handle.flush()
            try:
                os.fsync(handle.fileno())
            except OSError:
                pass
        os.replace(tmp_name, path)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    try:
        os.chmod(path, 0o600)
    except OSError:
        pass


def _read_json(path: Path) -> Any:
    try:
        with path.open("r", encoding="utf-8") as handle:
            return json.load(handle)
    except (OSError, ValueError):
        return None


@dataclass
class Preferences:
    appearance: str = "dark"
    reduce_motion: bool = False
    provider: ProviderSettings = field(default_factory=ProviderSettings)
    approvals_everyday: bool = False
    approvals_serious: bool = True
    uses_browser_history: bool = True
    hotkey_enabled: bool = True
    remote_notice_ack: bool = False
    speech_engine: str = ""
    speech_model: str = ""
    speech_language: str = "auto"

    def to_dict(self) -> dict[str, Any]:
        return {
            "version": 1,
            "appearance": self.appearance,
            "reduce_motion": self.reduce_motion,
            "provider": self.provider.to_dict(),
            "approvals_everyday": self.approvals_everyday,
            "approvals_serious": self.approvals_serious,
            "uses_browser_history": self.uses_browser_history,
            "hotkey_enabled": self.hotkey_enabled,
            "remote_notice_ack": self.remote_notice_ack,
            "speech_engine": self.speech_engine,
            "speech_model": self.speech_model,
            "speech_language": self.speech_language,
        }

    @classmethod
    def from_dict(cls, raw: Any) -> "Preferences":
        if not isinstance(raw, dict):
            return cls()
        defaults = cls()

        def boolean(key: str, fallback: bool) -> bool:
            value = raw.get(key)
            return value if isinstance(value, bool) else fallback

        appearance = raw.get("appearance")
        if appearance not in APPEARANCES:
            appearance = defaults.appearance
        speech_language = raw.get("speech_language")
        if not isinstance(speech_language, str) or not speech_language.strip() or len(speech_language) > 20:
            speech_language = defaults.speech_language
        engine = raw.get("speech_engine")
        model = raw.get("speech_model")
        return cls(
            appearance=appearance,
            reduce_motion=boolean("reduce_motion", defaults.reduce_motion),
            provider=ProviderSettings.from_dict(raw.get("provider")),
            approvals_everyday=boolean("approvals_everyday", defaults.approvals_everyday),
            approvals_serious=boolean("approvals_serious", defaults.approvals_serious),
            uses_browser_history=boolean("uses_browser_history", defaults.uses_browser_history),
            hotkey_enabled=boolean("hotkey_enabled", defaults.hotkey_enabled),
            remote_notice_ack=boolean("remote_notice_ack", defaults.remote_notice_ack),
            speech_engine=engine[:1000] if isinstance(engine, str) else "",
            speech_model=model[:1000] if isinstance(model, str) else "",
            speech_language=speech_language.strip(),
        )


class PreferencesStore:
    def __init__(self, path: Optional[Path] = None) -> None:
        self.path = path or (app_data_dir() / "prefs.json")
        self._lock = threading.Lock()

    def load(self) -> Preferences:
        with self._lock:
            raw = _read_json(self.path)
        return Preferences.from_dict(raw)

    def save(self, prefs: Preferences) -> None:
        with self._lock:
            _atomic_write_json(self.path, prefs.to_dict())


class CatalogCache:
    """Stores fetched model catalogs (non-secret) per provider."""

    def __init__(self, path: Optional[Path] = None) -> None:
        self.path = path or (app_data_dir() / "catalogs.json")
        self._lock = threading.Lock()

    def _read_all(self) -> dict[str, Any]:
        raw = _read_json(self.path)
        if isinstance(raw, dict) and isinstance(raw.get("catalogs"), dict):
            return raw["catalogs"]
        return {}

    def load(self, provider_id: str) -> Optional[CatalogSnapshot]:
        with self._lock:
            entry = self._read_all().get(provider_id)
        snapshot = CatalogSnapshot.from_dict(entry)
        if snapshot is None or snapshot.provider_id != provider_id:
            return None
        snapshot.is_from_cache = True
        return snapshot

    def save(self, snapshot: CatalogSnapshot) -> None:
        with self._lock:
            existing = self._read_all()
            existing[snapshot.provider_id] = snapshot.to_dict()
            _atomic_write_json(self.path, {"version": 1, "catalogs": existing, "saved_at": time.time()})


class MemorySecretStore:
    """Session-memory key store used in tests or when no OS keyring exists."""

    available = True
    backend_name = "Memory (session only)"

    def __init__(self) -> None:
        self._items: dict[str, str] = {}
        self._lock = threading.Lock()

    def load(self, provider_id: str) -> Optional[str]:
        with self._lock:
            return self._items.get(provider_id)

    def save(self, provider_id: str, secret: str) -> None:
        with self._lock:
            self._items[provider_id] = secret

    def delete(self, provider_id: str) -> None:
        with self._lock:
            self._items.pop(provider_id, None)
