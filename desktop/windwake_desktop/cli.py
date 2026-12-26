"""Command-line entry points and offline diagnostics."""

from __future__ import annotations

import argparse
import dataclasses
import json
import os
import platform
import sys
from pathlib import Path

from . import __version__


def _json_print(payload) -> None:
    print(json.dumps(payload, indent=2, sort_keys=True, ensure_ascii=False))


def self_check() -> int:
    from .core.speech import SpeechService
    from .core.storage import app_data_dir
    from .platform import create_adapter, create_secret_store

    adapter = create_adapter()
    secret_store = create_secret_store()
    speech = SpeechService()
    try:
        payload = {
            "version": __version__,
            "platform": {
                "system": platform.system(),
                "release": platform.release(),
                "machine": platform.machine(),
                "python": platform.python_version(),
                "adapter": getattr(adapter, "platform_key", "unknown"),
            },
            "session": {
                "type": os.environ.get("XDG_SESSION_TYPE", ""),
                "wayland": bool(os.environ.get("WAYLAND_DISPLAY")),
                "x11": bool(os.environ.get("DISPLAY")),
            },
            "data_dir": str(app_data_dir()),
            "capabilities": [dataclasses.asdict(cap) for cap in adapter.capabilities()],
            "speech": speech.status(),
            "keyring": {
                "available": bool(getattr(secret_store, "available", False)),
                "backend": getattr(secret_store, "backend_name", "unknown"),
            },
            "hotkey": {"label": "Ctrl+Alt+Space"},
        }
        front = getattr(adapter, "front_app_name", None)
        if callable(front):
            try:
                payload["front_app"] = front()
            except Exception:
                payload["front_app"] = None
        _json_print(payload)
        return 0
    finally:
        try:
            adapter.shutdown()
        except Exception:
            pass


def list_apps() -> int:
    from .platform import create_adapter

    adapter = create_adapter()
    try:
        names = adapter.installed_apps()
        candidates = []
        history = getattr(adapter, "history_candidates", None)
        if callable(history):
            try:
                candidates = [{"browser": browser, "file": str(path)} for path, browser in history()]
            except Exception:
                candidates = []
        _json_print({"apps": names, "history_files": candidates})
        return 0
    finally:
        try:
            adapter.shutdown()
        except Exception:
            pass


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="windwake", description="Windwake desktop for Windows 11 and Linux")
    parser.add_argument("--version", action="store_true", help="print the version and exit")
    parser.add_argument("--self-check", action="store_true", help="print capability and runtime diagnostics as JSON (offline)")
    parser.add_argument("--list-apps", action="store_true", help="print installed launchable apps and history files as JSON (offline)")
    parser.add_argument("--no-hotkey", action="store_true", help="do not register the global hotkey for this run")
    args = parser.parse_args(argv)

    if args.version:
        print(f"Windwake desktop {__version__}")
        return 0
    if args.self_check:
        return self_check()
    if args.list_apps:
        return list_apps()
    if args.no_hotkey:
        os.environ["WINDWAKE_DISABLE_HOTKEY"] = "1"
    from .ui.app import run

    return run([sys.argv[0]])


if __name__ == "__main__":
    raise SystemExit(main())
