"""Offline local commands and exact percentage arithmetic.

Ported from `Local.swift` and `Percentage.swift`. Only unambiguous requests
become local actions; anything else returns None and goes to the agent.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from decimal import Decimal, InvalidOperation
from typing import Optional, Sequence

from .intake import WebSearch
from .policy import resolve_app
from .types import Problem


@dataclass(frozen=True)
class LocalAction:
    kind: str  # open | search | click | scroll
    app: Optional[str] = None
    query: Optional[str] = None
    url: Optional[str] = None
    label: Optional[str] = None
    direction: Optional[str] = None


@dataclass(frozen=True)
class Percentage:
    expression: str
    result: str
    open_calculator: bool = False


_NUM = r"([+-]?(?:[0-9]{1,3}(?:,[0-9]{3}){1,4}|[0-9]{1,15})(?:\.[0-9]{1,6})?)"
_PERCENT_RE = re.compile(
    r"^(?:(?:i need to calculate how much|calculate|what is|how much is|find) )?"
    + _NUM
    + r" *(?:%|percent) of "
    + _NUM
    + r"(?: is)?[?.!]?(?:(?: | and |, )((?:please )?open (?:calculator|the appropriate (?:app|application)))[.!]?)?$"
)


def parse_percentage(input_text: str) -> Optional[Percentage]:
    text = " ".join(input_text.lower().split())
    if len(text) > 1000:
        return None
    match = _PERCENT_RE.match(text)
    if not match:
        return None
    try:
        rate = Decimal(match.group(1).replace(",", ""))
        amount = Decimal(match.group(2).replace(",", ""))
    except InvalidOperation:
        return None
    try:
        answer = (rate * amount) / Decimal(100)
    except InvalidOperation:
        return None
    expression = f"{_format_decimal(rate)}% of {_format_decimal(amount)}"
    result = _format_decimal(answer)
    return Percentage(expression=expression, result=result, open_calculator=match.group(3) is not None)


def _format_decimal(value: Decimal) -> str:
    normalized = value.normalize()
    if normalized == normalized.to_integral():
        return format(normalized.quantize(Decimal(1)), "f")
    text = format(normalized, "f")
    return text.rstrip("0").rstrip(".") if "." in text else text


_NEGATION_WORDS: frozenset[str] = frozenset(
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
_OPEN_VERBS = ("open", "launch", "start")
_POLITE_PREFIX = re.compile(r"^(?:please|kindly|could\s+you|can\s+you|would\s+you|will\s+you)(?:\s*,\s*|\s+)")
_POLITE_SUFFIX = re.compile(r"(?:\s*,\s*|\s+)please$")


def _contains_negation(phrase: str) -> bool:
    folded = phrase.replace("’", "'")
    tokens = [token for token in re.split(r"[^\w']+", folded) if token]
    return any(token in _NEGATION_WORDS or token.endswith("n't") for token in tokens)


def _normalized_open_phrase(text: str) -> Optional[str]:
    value = text.lower().strip()
    if not value:
        return None
    changed = True
    while changed:
        changed = False
        while value and value[-1] in ".!?":
            value = value[:-1].strip()
            changed = True
        updated = _POLITE_PREFIX.sub("", value, count=1).strip()
        if updated != value:
            value = updated
            changed = True
        updated = _POLITE_SUFFIX.sub("", value, count=1).strip()
        if updated != value:
            value = updated
            changed = True
    collapsed = " ".join(value.split())
    return collapsed or None


def local_open_app(text: str, installed_apps: Sequence[str]) -> Optional[str]:
    phrase = _normalized_open_phrase(text)
    if not phrase or _contains_negation(phrase):
        return None
    for verb in _OPEN_VERBS:
        prefix = verb + " "
        if phrase.startswith(prefix):
            target = phrase[len(prefix) :]
            return resolve_app(target, installed_apps)
    return None


def _match_search_command(words: Sequence[str], text: str) -> Optional[str]:
    index = 0
    length = len(text)
    n = len(words)
    for position, word in enumerate(words):
        if index >= length:
            return None
        segment = text[index : index + len(word)]
        if segment.lower() != word.lower():
            return None
        index += len(word)
        if index >= length or not text[index].isspace() or text[index] in "\n\r":
            return None
        while index < length and text[index].isspace():
            if text[index] in "\n\r":
                return None
            index += 1
        if position == n - 1:
            if index >= length:
                return None
            return text[index:]
        if index >= length:
            return None
    return None


def local_search_query(text: str) -> Optional[str]:
    for words in (("search", "the", "web", "for"), ("search", "for"), ("google",)):
        query = _match_search_command(words, text)
        if query is not None:
            return query
    return None


def _is_compound_click_label(label: str) -> bool:
    normalized = " ".join(label.lower().split())
    clauses = [normalized]
    for connector in (
        " and then ",
        " or then ",
        " then ",
        " and ",
        " or ",
        ";",
        "|",
        "&&",
        "&",
        "/",
        ",",
        ". ",
        "! ",
        "? ",
    ):
        clauses = [piece for clause in clauses for piece in clause.split(connector)]
    for clause in clauses[1:]:
        tokens = clause.split()
        if not tokens:
            continue
        first = tokens[0]
        if first in ("open", "click", "scroll", "find", "reload", "done", "ask"):
            return True
        if first == "new" and len(tokens) > 1 and tokens[1] == "tab":
            return True
    return False


def local_action(input_text: str, installed_apps: Sequence[str] = ()) -> Optional[LocalAction]:
    trimmed = input_text.strip()
    if not trimmed or "\n" in trimmed or "\r" in trimmed:
        return None

    raw_query = local_search_query(trimmed)
    if raw_query is not None:
        try:
            query = WebSearch.validate_query(raw_query)
        except Problem:
            return None
        return LocalAction(kind="search", query=query, url=WebSearch.url_for(query))

    normalized = " ".join(trimmed.lower().split())
    if normalized in ("new tab", "find", "reload"):
        return None
    if normalized in ("scroll up", "scroll down"):
        return LocalAction(kind="scroll", direction=normalized.split()[1])
    if normalized.startswith("click "):
        label = trimmed[6:].strip()
        if not label or _is_compound_click_label(label):
            return None
        return LocalAction(kind="click", label=label)

    app = local_open_app(trimmed, installed_apps)
    if app:
        return LocalAction(kind="open", app=app)
    return None
