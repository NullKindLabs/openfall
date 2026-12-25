"""Request intake, conservative command normalization and fixed web search URLs.

Ported from `CommandIntake.swift`, `CommandLanguage.swift` and `WebSearch.swift`.
Partial transcripts are display-only drafts; only a final transcript can become
a preview, and a spoken "yes" is never consent.
"""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass
from typing import Optional
from urllib.parse import quote

from .types import InputBlocked, Problem, has_bidi_or_control

MAX_INPUT_LENGTH = 1000
MAX_REMEMBERED_IDS = 128

STOP_PHRASES: frozenset[str] = frozenset(
    {
        "stop",
        "stop windwake",
        "stop wind wake",
        "stop openfall",
        "stop open fall",
        "windwake stop",
        "wind wake stop",
        "openfall stop",
        "open fall stop",
        "cancel",
        "never mind",
        "cancel that",
    }
)

APPROVAL_PHRASES: frozenset[str] = frozenset(
    {
        "yes",
        "approve",
        "approve and run once",
        "run remaining steps",
        "confirm",
        "send",
        "go ahead",
    }
)

CLOSE_PHRASES: frozenset[str] = frozenset(
    {
        "close",
        "close windwake",
        "close wind wake",
        "close openfall",
        "that's all",
        "thats all",
        "dismiss",
    }
)


@dataclass(frozen=True)
class InputDecision:
    kind: str  # ignore | draft | preview | stop | blocked
    text: Optional[str] = None
    reason: Optional[str] = None


def canonical_phrase(text: str) -> str:
    tokens: list[str] = []
    for raw in text.lower().split():
        token = raw
        while token and unicodedata.category(token[0])[0] in ("P", "S"):
            token = token[1:]
        while token and unicodedata.category(token[-1])[0] in ("P", "S"):
            token = token[:-1]
        if token:
            tokens.append(token)
    while tokens and tokens[0] == "please":
        tokens.pop(0)
    while tokens and tokens[-1] == "please":
        tokens.pop()
    return " ".join(tokens)


class CommandLanguage:
    """Conservative aliases for commands the local parser already supports."""

    NEGATION_WORDS: frozenset[str] = frozenset(
        {
            "no",
            "not",
            "never",
            "none",
            "nothing",
            "neither",
            "nor",
            "dont",
            "cannot",
            "cant",
            "wont",
            "wouldnt",
            "couldnt",
            "shouldnt",
            "didnt",
            "doesnt",
            "isnt",
            "arent",
            "wasnt",
            "werent",
            "aint",
            "mustnt",
            "neednt",
            "without",
            "stop",
            "avoid",
            "skip",
            "cancel",
            "except",
            "instead",
            "refuse",
            "disable",
            "prevent",
        }
    )
    APP_ALIASES: tuple[tuple[str, str], ...] = (
        ("safari", "Safari"),
        ("finder", "Finder"),
        ("notes", "Notes"),
        ("calculator", "Calculator"),
        ("textedit", "TextEdit"),
        ("text edit", "TextEdit"),
    )
    OPEN_VERBS = ("open", "launch", "start")
    POLITE_PREFIX = re.compile(r"^(?:please|could\s+you|can\s+you)(?:\s*,\s*|\s+)")
    POLITE_SUFFIX = re.compile(r"(?:\s*,\s*|\s+)please$")
    THEN = re.compile(r"(?i)(?:\s*,\s*)?(?:\band\s+)?\bthen\b(?:\s*,\s*)?")

    @classmethod
    def normalize(cls, text: str) -> str:
        original = text.strip()
        if not original or "\n" in original or "\r" in original:
            return original
        if cls._contains_protected_payload(original) or cls._is_negated(original):
            return original
        commands: list[str] = []
        for part in cls.THEN.split(original):
            command = cls._normalize_part(part)
            if command is None:
                return original
            commands.append(command)
        return " then ".join(commands)

    @classmethod
    def _contains_protected_payload(cls, text: str) -> bool:
        lower = text.lower()
        return "search" in lower or "click" in lower or "google" in lower

    @classmethod
    def _is_negated(cls, text: str) -> bool:
        folded = text.lower().replace("’", "'")
        words = re.split(r"[^\w']+", folded)
        return any(token in cls.NEGATION_WORDS or "n't" in token for token in words if token)

    @classmethod
    def _normalize_part(cls, raw: str) -> Optional[str]:
        trimmed = raw.strip()
        while trimmed and trimmed[-1] in ".!?":
            trimmed = trimmed[:-1].strip()
        if not trimmed:
            return None
        collapsed = " ".join(trimmed.split()).lower()
        phrase = collapsed
        while True:
            updated = cls.POLITE_PREFIX.sub("", phrase, count=1).strip()
            updated = cls.POLITE_SUFFIX.sub("", updated, count=1).strip()
            if updated == phrase:
                break
            phrase = updated
        if not phrase:
            return None
        return cls._command(phrase)

    @classmethod
    def _command(cls, phrase: str) -> Optional[str]:
        for verb in cls.OPEN_VERBS:
            prefix = verb + " "
            if phrase.startswith(prefix):
                target = phrase[len(prefix) :]
                for alias, name in cls.APP_ALIASES:
                    if alias == target:
                        return "open " + name
        mapping = {
            "new tab": "new tab",
            "open new tab": "new tab",
            "open a new tab": "new tab",
            "reload": "reload",
            "refresh": "reload",
            "reload page": "reload",
            "refresh page": "reload",
            "reload the page": "reload",
            "refresh the page": "reload",
            "reload this page": "reload",
            "refresh this page": "reload",
            "find": "find",
            "find on page": "find",
            "find in page": "find",
            "find on the page": "find",
            "find in the page": "find",
            "find on this page": "find",
            "find in this page": "find",
            "scroll up": "scroll up",
            "scroll up page": "scroll up",
            "scroll up the page": "scroll up",
            "scroll down": "scroll down",
            "scroll down page": "scroll down",
            "scroll down the page": "scroll down",
        }
        return mapping.get(phrase)


class WebSearch:
    @staticmethod
    def validate_query(raw: str) -> str:
        if has_bidi_or_control(raw):
            raise Problem("Search query contains unsupported characters.")
        query = raw.strip(" ")
        if not query:
            raise Problem("Enter a search query.")
        if len(query) > 256:
            raise Problem("Search query must be 256 characters or fewer.")
        return query

    @classmethod
    def url_for(cls, query: str) -> str:
        valid = cls.validate_query(query)
        encoded = quote(valid, safe="-._~")
        return "https://www.google.com/search?q=" + encoded


class CommandIntake:
    """Accepts raw transcript text; performs no I/O and no command execution."""

    def __init__(self) -> None:
        self._consumed: set[object] = set()
        self._order: list[object] = []
        self._active_draft: object | None = None

    def _consume(self, item_id: object) -> None:
        if item_id in self._consumed:
            return
        self._consumed.add(item_id)
        self._order.append(item_id)
        if len(self._order) > MAX_REMEMBERED_IDS:
            evicted = self._order.pop(0)
            self._consumed.discard(evicted)

    def receive(self, text: str, item_id: object, is_final: bool, busy: bool) -> InputDecision:
        if item_id in self._consumed:
            return InputDecision("ignore")
        if not is_final:
            if busy:
                return InputDecision("draft", text)
            if self._active_draft is not None and self._active_draft != item_id:
                self._consume(self._active_draft)
            self._active_draft = item_id
            return InputDecision("draft", text)

        if self._active_draft is not None:
            if self._active_draft != item_id:
                self._consume(self._active_draft)
            self._active_draft = None
        self._consume(item_id)

        trimmed = text.strip()
        if not trimmed:
            return InputDecision("ignore")
        if len(text) > MAX_INPUT_LENGTH:
            return InputDecision("blocked", reason="Text input must be 1000 characters or fewer.")
        for ch in text:
            code = ord(ch)
            if ch in "\n\r" or code < 0x20 or code == 0x7F or 0x80 <= code <= 0x9F or code in _BIDI_CODES:
                return InputDecision(
                    "blocked",
                    reason="Text input cannot contain line breaks, control characters, or bidirectional formatting.",
                )

        phrase = canonical_phrase(text)
        if phrase in STOP_PHRASES:
            return InputDecision("stop")
        if busy:
            return InputDecision("ignore")
        if phrase in APPROVAL_PHRASES:
            return InputDecision("blocked", reason="Approve actions directly in Windwake; voice approval is not accepted.")
        return InputDecision("preview", text=CommandLanguage.normalize(text))


_BIDI_CODES = {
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


def validate_typed_request(text: str) -> str:
    """Validate a typed request before it becomes a goal or local command."""
    trimmed = text.strip()
    if not trimmed:
        raise InputBlocked("Enter a request.")
    if len(trimmed) > MAX_INPUT_LENGTH:
        raise InputBlocked("Text input must be 1000 characters or fewer.")
    if has_bidi_or_control(trimmed):
        raise InputBlocked("Text input cannot contain line breaks, control characters, or bidirectional formatting.")
    return trimmed


def validate_answer(text: str) -> str:
    trimmed = text.strip()
    if not trimmed:
        raise InputBlocked("Type an answer.")
    if len(trimmed) > 2000:
        raise InputBlocked("Keep the answer under 2000 characters.")
    if has_bidi_or_control(trimmed):
        raise InputBlocked("The answer contains unsupported control characters.")
    return trimmed
