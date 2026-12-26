"""Presentation state mapped from the agent loop and speech service.

Ported from the macOS `TaskPhase.swift` so labels, colours, sources and
approval parsing stay consistent across platforms. No invented percentages.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Optional
from urllib.parse import urlsplit


class ActivitySource(str, Enum):
    IDLE = "idle"
    MICROPHONE_LIVE = "microphone_live"
    LOCAL_PROCESSING = "local_processing"
    REMOTE_REQUEST = "remote_request"
    WAITING_FOR_USER = "waiting_for_user"

    @property
    def label(self) -> str:
        return {
            ActivitySource.IDLE: "Ready · Local commands available",
            ActivitySource.MICROPHONE_LIVE: "Microphone live · On this computer",
            ActivitySource.LOCAL_PROCESSING: "Local processing · On this computer",
            ActivitySource.REMOTE_REQUEST: "Remote request · AI provider",
            ActivitySource.WAITING_FOR_USER: "Waiting for you",
        }[self]

    @property
    def short_label(self) -> str:
        return {
            ActivitySource.IDLE: "Local ready",
            ActivitySource.MICROPHONE_LIVE: "Mic live",
            ActivitySource.LOCAL_PROCESSING: "On this computer",
            ActivitySource.REMOTE_REQUEST: "Remote AI",
            ActivitySource.WAITING_FOR_USER: "Waiting",
        }[self]


@dataclass(frozen=True)
class ApprovalDetails:
    raw_step: str
    action: str
    destination: Optional[str]
    payload: Optional[str]
    reason: str

    @staticmethod
    def parse(step: str, reason: str) -> "ApprovalDetails":
        trimmed = step.strip()
        clean_reason = reason.strip()

        def unquote(value: str) -> str:
            result = value.strip()
            if len(result) >= 2 and result[0] in ("“", '"') and result[-1] in ("”", '"'):
                result = result[1:-1]
            return result

        if trimmed.startswith("Open "):
            app = trimmed[5:]
            return ApprovalDetails(trimmed, "Open app", app or None, None, clean_reason)

        if trimmed.startswith("Go to "):
            addr = trimmed[6:]
            try:
                host = urlsplit(addr).hostname
            except ValueError:
                host = None
            return ApprovalDetails(trimmed, "Open web address", host or addr, addr if host else None, clean_reason)

        if trimmed.startswith("Search the web for "):
            query = unquote(trimmed[len("Search the web for ") :])
            return ApprovalDetails(trimmed, "Web search", "Default browser", query or None, clean_reason)

        if trimmed.startswith("Click "):
            target = unquote(trimmed[6:])
            return ApprovalDetails(trimmed, "Click control", target or None, None, clean_reason)

        if trimmed.startswith("Type "):
            submits = trimmed.endswith(" and press Return")
            body = trimmed[: -len(" and press Return")] if submits else trimmed
            after_type = body[5:]
            sep = after_type.rfind("” in ")
            if sep != -1:
                typed = unquote(after_type[:sep] + "”")
                target = unquote(after_type[sep + len("” in ") :])
                return ApprovalDetails(
                    trimmed,
                    "Type and press Return" if submits else "Type text",
                    target or None,
                    typed or None,
                    clean_reason,
                )
            return ApprovalDetails(
                trimmed,
                "Type and press Return" if submits else "Type text",
                None,
                unquote(after_type) or None,
                clean_reason,
            )

        if trimmed.startswith("Press "):
            key = trimmed[6:]
            return ApprovalDetails(trimmed, "Press key", None, key or None, clean_reason)

        if trimmed.startswith("Scroll "):
            direction = trimmed[7:]
            return ApprovalDetails(trimmed, "Scroll", None, direction or None, clean_reason)

        return ApprovalDetails(trimmed, trimmed, None, None, clean_reason)


class PhaseKind(str, Enum):
    IDLE = "idle"
    LISTENING = "listening"
    TYPING = "typing"
    TRANSCRIBING = "transcribing"
    PREPARING = "preparing"
    ACTING = "acting"
    NEEDS_APPROVAL = "needs_approval"
    NEEDS_INPUT = "needs_input"
    COMPLETED = "completed"
    CANCELLED = "cancelled"
    FAILED = "failed"


_CANCEL_MARKERS = (
    "stopped with esc",
    "stopped by voice",
    "stopped.",
    "stopped by user",
    "cancelled",
    "canceled",
    "replaced by a new task",
    "test does not answer",
    "stopped by pause",  # not used to stop, kept explicit for clarity
)


def classify_stopped(reason: str) -> "TaskPhase":
    lower = reason.strip().lower()
    if not lower or any(lower.startswith(marker) or lower == marker for marker in _CANCEL_MARKERS):
        return TaskPhase.cancelled(reason or "Stopped.")
    return TaskPhase.failed(reason)


@dataclass(frozen=True)
class TaskPhase:
    kind: PhaseKind
    detail: Optional[str] = None
    target: Optional[str] = None
    approval: Optional[ApprovalDetails] = None
    grace: Optional[float] = None

    # Constructors -----------------------------------------------------------
    @classmethod
    def idle(cls) -> "TaskPhase":
        return cls(PhaseKind.IDLE)

    @classmethod
    def listening(cls) -> "TaskPhase":
        return cls(PhaseKind.LISTENING)

    @classmethod
    def typing(cls) -> "TaskPhase":
        return cls(PhaseKind.TYPING)

    @classmethod
    def transcribing(cls) -> "TaskPhase":
        return cls(PhaseKind.TRANSCRIBING)

    @classmethod
    def preparing(cls, grace: Optional[float] = None) -> "TaskPhase":
        return cls(PhaseKind.PREPARING, grace=grace)

    @classmethod
    def acting(cls, target: Optional[str] = None, detail: Optional[str] = None) -> "TaskPhase":
        return cls(PhaseKind.ACTING, detail=detail, target=target)

    @classmethod
    def needs_approval(cls, approval: ApprovalDetails) -> "TaskPhase":
        return cls(PhaseKind.NEEDS_APPROVAL, approval=approval)

    @classmethod
    def needs_input(cls, question: str) -> "TaskPhase":
        return cls(PhaseKind.NEEDS_INPUT, detail=question)

    @classmethod
    def completed(cls, answer: str) -> "TaskPhase":
        return cls(PhaseKind.COMPLETED, detail=answer)

    @classmethod
    def cancelled(cls, reason: str) -> "TaskPhase":
        return cls(PhaseKind.CANCELLED, detail=reason)

    @classmethod
    def failed(cls, reason: str) -> "TaskPhase":
        return cls(PhaseKind.FAILED, detail=reason)

    # Presentation -----------------------------------------------------------
    @property
    def badge_text(self) -> str:
        return {
            PhaseKind.IDLE: "Ready",
            PhaseKind.LISTENING: "Listening",
            PhaseKind.TYPING: "Drafting",
            PhaseKind.TRANSCRIBING: "Transcribing",
            PhaseKind.PREPARING: "Preparing",
            PhaseKind.ACTING: "Working",
            PhaseKind.NEEDS_APPROVAL: "Needs approval",
            PhaseKind.NEEDS_INPUT: "Needs input",
            PhaseKind.COMPLETED: "Completed",
            PhaseKind.CANCELLED: "Cancelled",
            PhaseKind.FAILED: "Failed",
        }[self.kind]

    @property
    def symbol(self) -> str:
        return {
            PhaseKind.IDLE: "dot",
            PhaseKind.LISTENING: "wave",
            PhaseKind.TYPING: "cursor",
            PhaseKind.TRANSCRIBING: "wave-search",
            PhaseKind.PREPARING: "ellipsis",
            PhaseKind.ACTING: "cycle",
            PhaseKind.NEEDS_APPROVAL: "hand",
            PhaseKind.NEEDS_INPUT: "question",
            PhaseKind.COMPLETED: "check",
            PhaseKind.CANCELLED: "stop",
            PhaseKind.FAILED: "warning",
        }[self.kind]

    @property
    def source(self) -> ActivitySource:
        if self.kind in (PhaseKind.IDLE, PhaseKind.TYPING):
            return ActivitySource.IDLE
        if self.kind == PhaseKind.LISTENING:
            return ActivitySource.MICROPHONE_LIVE
        if self.kind == PhaseKind.TRANSCRIBING:
            return ActivitySource.LOCAL_PROCESSING
        if self.kind == PhaseKind.PREPARING:
            return ActivitySource.LOCAL_PROCESSING if self.grace else ActivitySource.REMOTE_REQUEST
        if self.kind == PhaseKind.ACTING:
            return ActivitySource.REMOTE_REQUEST
        if self.kind in (PhaseKind.NEEDS_APPROVAL, PhaseKind.NEEDS_INPUT):
            return ActivitySource.WAITING_FOR_USER
        return ActivitySource.IDLE

    @property
    def is_active(self) -> bool:
        return self.kind in (
            PhaseKind.LISTENING,
            PhaseKind.TRANSCRIBING,
            PhaseKind.PREPARING,
            PhaseKind.ACTING,
            PhaseKind.NEEDS_APPROVAL,
            PhaseKind.NEEDS_INPUT,
        )

    @property
    def shows_progress_line(self) -> bool:
        return self.kind in (PhaseKind.TRANSCRIBING, PhaseKind.PREPARING, PhaseKind.ACTING)

    @property
    def is_mic_live(self) -> bool:
        return self.kind == PhaseKind.LISTENING

    @property
    def tint(self) -> str:
        """Theme token name; the UI maps tokens to light/dark colours."""
        return {
            PhaseKind.IDLE: "quiet",
            PhaseKind.TYPING: "quiet",
            PhaseKind.CANCELLED: "quiet",
            PhaseKind.LISTENING: "falls",
            PhaseKind.TRANSCRIBING: "falls",
            PhaseKind.PREPARING: "falls",
            PhaseKind.ACTING: "falls",
            PhaseKind.NEEDS_APPROVAL: "amber",
            PhaseKind.NEEDS_INPUT: "amber",
            PhaseKind.COMPLETED: "moss",
            PhaseKind.FAILED: "danger",
        }[self.kind]
