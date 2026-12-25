"""Native platform adapters and capability checks."""

from __future__ import annotations

import sys
from typing import Any

from .base import Capability, DesktopAdapter


class UnsupportedAdapter:
    platform_key = "unsupported"
    display_name = "Unsupported platform"

    def __init__(self) -> None:
        self.on_status = None

    def installed_apps(self) -> list[str]:
        return []

    def refresh_installed_apps(self) -> None:
        return None

    def resolve_app(self, name: str):
        return None

    def history_candidates(self):
        return []

    def observe(self):
        from ..core.types import Problem

        raise Problem("Windwake desktop supports Windows 11 and Linux only.")

    def perform(self, step, screen):
        from ..core.types import Problem

        raise Problem("Windwake desktop supports Windows 11 and Linux only.")

    def launch_app(self, name: str) -> None:
        from ..core.types import Problem

        raise Problem("Windwake desktop supports Windows 11 and Linux only.")

    def open_url(self, url: str) -> None:
        from ..core.types import Problem

        raise Problem("Windwake desktop supports Windows 11 and Linux only.")

    def front_app_name(self):
        return None

    def capabilities(self) -> list[Capability]:
        return [
            Capability(
                id="control",
                title="Desktop observation & control",
                status="unavailable",
                detail="Windwake desktop supports Windows 11 and Linux only.",
            )
        ]

    def shutdown(self) -> None:
        return None


def create_adapter() -> Any:
    if sys.platform == "win32":
        from .windows import WindowsDesktopAdapter

        return WindowsDesktopAdapter()
    if sys.platform.startswith("linux"):
        from .linux import LinuxDesktopAdapter

        return LinuxDesktopAdapter()
    return UnsupportedAdapter()


def create_secret_store() -> Any:
    from .secrets import select_secret_store

    return select_secret_store()
