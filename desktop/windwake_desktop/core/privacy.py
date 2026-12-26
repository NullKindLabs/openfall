"""Secret redaction and privacy-safe diagnostics.

Provider keys and OAuth-style tokens must never appear in errors, prefs files,
logs or snapshots. Mirrors `SecretRedactor` from the macOS core.
"""

from __future__ import annotations

import re
from typing import Iterable, Optional

_PATTERNS: tuple[re.Pattern[str], ...] = (
    re.compile(r"(?i)Bearer\s+[A-Za-z0-9\-._~+/]+=*"),
    re.compile(r"\boc_sk_[A-Za-z0-9\-_]{8,}\b"),
    re.compile(r"\bsk-[A-Za-z0-9\-_]{12,}\b"),
    re.compile(r"\beyJ[A-Za-z0-9\-_]{8,}\.[A-Za-z0-9\-_]{8,}\.[A-Za-z0-9\-_]{4,}\b"),
    re.compile(
        r"(?i)(access_token|refresh_token|id_token_hint|id_token|login_hint|code_verifier|"
        r"authorization_code|code|client_secret|api_key|state|nonce)=([^&\s]+)"
    ),
    re.compile(r'(?i)"(access_token|refresh_token|id_token|code_verifier|client_secret|api_key)"\s*:\s*"[^"]+"'),
    # Common standalone key shapes beyond the macOS list.
    re.compile(r"\b(?:sk-proj-|sk-ant-|gsk_|xai-|AIza)[A-Za-z0-9\-_]{8,}\b"),
)


def redact(text: str, secrets: Iterable[str] = ()) -> str:
    result = text
    for secret in secrets:
        trimmed = (secret or "").strip()
        if len(trimmed) >= 4:
            result = result.replace(trimmed, "<redacted>")
    for index, pattern in enumerate(_PATTERNS):
        if index == 0:
            result = pattern.sub("Bearer <redacted>", result)
        elif index == 4:
            result = pattern.sub(lambda m: f"{m.group(1)}=<redacted>", result)
        elif index == 5:
            result = pattern.sub(lambda m: f'"{m.group(1)}":"<redacted>"', result)
        else:
            result = pattern.sub("<redacted>", result)
    return result


def sanitized_excerpt(data: bytes | str, max_length: int = 240, secrets: Iterable[str] = ()) -> str:
    text = data.decode("utf-8", errors="replace") if isinstance(data, (bytes, bytearray)) else str(data)
    text = text[:2048].replace("\r", " ").replace("\n", " ").strip()
    cleaned = redact(text, secrets)
    if len(cleaned) <= max_length:
        return cleaned
    return cleaned[: max(0, max_length - 1)] + "…"


class SecretValue:
    """Holds a credential without exposing it in repr/str/log output."""

    __slots__ = ("_value",)

    def __init__(self, value: str) -> None:
        self._value = value or ""

    def reveal(self) -> str:
        return self._value

    def is_empty(self) -> bool:
        return not self._value.strip()

    def __bool__(self) -> bool:
        return bool(self._value.strip())

    def __repr__(self) -> str:
        return "SecretValue(<redacted>)"

    __str__ = __repr__
