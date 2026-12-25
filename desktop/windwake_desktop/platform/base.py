"""Platform adapter interfaces and capability reporting."""

from __future__ import annotations

from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Optional, Protocol

from ..core.types import AgentStep, ScreenState


@dataclass(frozen=True)
class Capability:
    id: str
    title: str
    status: str  # ready | limited | needs_permission | unavailable
    detail: str
    backend: str = ""
    remediation: str = ""

    @property
    def is_ready(self) -> bool:
        return self.status == "ready"

    @property
    def is_available(self) -> bool:
        return self.status in ("ready", "limited")


class DesktopAdapter(Protocol):
    on_status: Optional[Callable[[str], None]]

    @property
    def platform_key(self) -> str: ...

    @property
    def display_name(self) -> str: ...

    def installed_apps(self) -> list[str]: ...

    def refresh_installed_apps(self) -> None: ...

    def resolve_app(self, name: str) -> Optional[str]: ...

    def history_candidates(self) -> list[tuple[Path, str]]: ...

    def observe(self) -> ScreenState: ...

    def perform(self, step: AgentStep, screen: ScreenState) -> None: ...

    def launch_app(self, name: str) -> None: ...

    def open_url(self, url: str) -> None: ...

    def capabilities(self) -> list[Capability]: ...

    def shutdown(self) -> None: ...
