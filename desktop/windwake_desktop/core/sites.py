"""Read-only browser history matching, ported from `SiteBook.swift`.

History is read in place with SQLite `mode=ro&immutable=1`; nothing is copied
to disk, and query strings/fragments never reach a model.
"""

from __future__ import annotations

import functools
import math
import re
import sqlite3
import threading
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Optional, Sequence
from urllib.parse import urlsplit

from .policy import FILLERS as _POLICY_FILLERS, origin_of, url_acts, words as policy_words
from .types import Problem


@dataclass(frozen=True)
class KnownSite:
    url: str
    title: str
    visits: int
    browser: Optional[str] = None

    @property
    def origin(self) -> str:
        return origin_of(self.url)

    @property
    def address(self) -> str:
        parts = urlsplit(self.url)
        path = parts.path or ""
        return self.origin + path

    def as_policy_like(self) -> "PolicySite":
        return PolicySite(url=self.url, origin=self.origin)


@dataclass(frozen=True)
class PolicySite:
    url: str
    origin: str


@dataclass
class SiteMatch:
    best: Optional[KnownSite] = None
    close: list[KnownSite] = field(default_factory=list)
    is_whole: bool = False


def _clean_site(site: KnownSite) -> Optional[KnownSite]:
    try:
        parts = urlsplit(site.url)
    except ValueError:
        return None
    scheme = (parts.scheme or "").lower()
    host = (parts.hostname or "").lower()
    if scheme not in ("http", "https") or not host:
        return None
    if parts.username is not None or parts.password is not None:
        return None
    if "?" in site.url or parts.query:
        return None
    place = set(policy_words((parts.path or "") + " " + (parts.fragment or "")))
    if url_acts(site.url) or "search" in place:
        return None
    path = parts.path or "/"
    fragment = parts.fragment or ""
    origin = origin_of(site.url)
    url = origin + path
    if fragment.startswith("/"):
        url += "#" + fragment
    title = " ".join(site.title.split())
    return KnownSite(url=url, title=title, visits=site.visits, browser=site.browser)


_SAME_WORD = {"cicd": "ci", "cict": "ci", "cicity": "ci", "cacd": "ci"}


def site_words(text: str) -> list[str]:
    result: list[str] = []
    for word in policy_words(text):
        if word in ("cd", "d") and result and result[-1] == "ci":
            continue
        if word == "i" and result and result[-1] == "c":
            result[-1] = "ci"
            continue
        if word == "c" and result and result[-1] == "ci":
            continue
        result.append(_SAME_WORD.get(word, word))
    return result


SITE_FILLERS: frozenset[str] = frozenset(
    {
        "my",
        "the",
        "a",
        "an",
        "our",
        "to",
        "on",
        "in",
        "at",
        "of",
        "for",
        "me",
        "up",
        "and",
        "page",
        "site",
        "website",
        "web",
        "please",
        "tab",
        "link",
        "url",
        "port",
        "running",
        "is",
        "which",
        "that",
        "one",
        "now",
        "brave",
        "chrome",
        "safari",
        "browser",
        "again",
        "called",
        "with",
        "from",
    }
)

_LEAD_RE = re.compile(
    r"^(?:(?:please|can you|could you|would you|hey|okay|ok|i want to|i want you to)[\s,]+)*"
    r"(?:open|go|launch|show|take|visit|navigate|bring|pull|switch|load)"
    r"(?:\s+(?:me|up|to|on|into))*\s+(.+)$",
    re.IGNORECASE | re.DOTALL,
)
_END_RE = re.compile(r"[,;]\s|\.\s|\s(?:and|then|after|where|so)\s", re.IGNORECASE)


def subject_of(request: str) -> Optional[tuple[str, bool]]:
    text = request.strip()
    match = _LEAD_RE.match(text)
    if not match:
        return None
    rest = match.group(1)
    end = _END_RE.search(rest)
    if end is None:
        stripped = rest.strip()
        return (stripped, True) if stripped else None
    more = rest[end.end() :].strip()
    head = rest[: end.start()].strip()
    if not head:
        return None
    return (head, more == "")


class SiteBook:
    def __init__(self, sites: Sequence[KnownSite] = ()) -> None:
        pages: dict[str, tuple[KnownSite, int]] = {}
        for site in sites:
            clean = _clean_site(site)
            if clean is None:
                continue
            address = clean.address
            old = pages.get(address)
            if old is not None:
                top = old[0] if old[0].visits >= clean.visits else clean
                visits = old[1] + clean.visits
            else:
                top = clean
                visits = clean.visits
            pages[address] = (top, visits)

        self._entries: list[dict] = []
        counts: dict[str, int] = {}
        for top, visits in pages.values():
            site = KnownSite(url=top.url, title=top.title, visits=visits, browser=top.browser)
            parts = urlsplit(site.url)
            host = parts.hostname or ""
            host_words = set(site_words(host)) - {"www", "com", "org", "net", "io"}
            title_words = set(site_words(site.title))
            entry_words = title_words | host_words | set(site_words(parts.path or ""))
            if parts.port is not None:
                entry_words.add(str(parts.port))
            bare_host = host[4:] if host.startswith("www.") else host
            place = f"{bare_host}:{parts.port or 0}"
            entry = {
                "site": site,
                "words": entry_words,
                "title_words": title_words,
                "host_words": host_words,
                "place": place,
            }
            self._entries.append(entry)
            for word in entry_words:
                counts[word] = counts.get(word, 0) + 1
        self._vocabulary: list[tuple[str, int]] = list(counts.items())
        self._recent_request: Optional[str] = None
        self._recent_match: Optional[SiteMatch] = None
        self._lock = threading.Lock()

    def __len__(self) -> int:
        return len(self._entries)

    @property
    def count(self) -> int:
        return len(self._entries)

    @property
    def sites(self) -> list[KnownSite]:
        return [entry["site"] for entry in self._entries]

    def match(self, request: str) -> SiteMatch:
        with self._lock:
            if self._recent_request == request and self._recent_match is not None:
                return self._recent_match
        result = self._find(request)
        with self._lock:
            self._recent_request = request
            self._recent_match = result
        return result

    def _find(self, request: str) -> SiteMatch:
        subject = subject_of(request)
        if subject is None:
            return SiteMatch()
        subject_text, is_whole = subject
        wanted = list(set(site_words(subject_text)) - SITE_FILLERS)
        if not wanted or len(wanted) > 8 or not self._entries:
            return SiteMatch(is_whole=is_whole)

        total = float(len(self._entries))
        fits: list[dict[str, float]] = []
        weights: list[float] = []
        for word in wanted:
            fit: dict[str, float] = {}
            seen = 0
            for known, count in self._vocabulary:
                value = self.likeness(word, known)
                if value > 0:
                    fit[known] = value
                    seen += count
            fits.append(fit)
            weights.append(math.log(1 + total / max(1, seen)))
        weight_sum = sum(weights) or 1.0

        scored: list[tuple[dict, float]] = []
        for entry in self._entries:
            score = 0.0
            for index, fit in enumerate(fits):
                best = max((fit.get(word, 0.0) for word in entry["words"]), default=0.0)
                score += weights[index] * best
            if score <= 0:
                continue

            def share(word_set: set[str]) -> float:
                if not word_set:
                    return 0.0
                matched = sum(1 for word in word_set if any(word in fit for fit in fits))
                return matched / len(word_set)

            adjusted = score / weight_sum * (0.6 + 0.4 * max(share(entry["title_words"]), share(entry["host_words"])))
            scored.append((entry, adjusted))

        def compare(a: tuple[dict, float], b: tuple[dict, float]) -> int:
            if abs(a[1] - b[1]) > 0.05:
                return -1 if a[1] > b[1] else 1
            va, vb = a[0]["site"].visits, b[0]["site"].visits
            if va == vb:
                return 0
            return -1 if va > vb else 1

        best_by_place: dict[str, tuple[dict, float]] = {}
        for item in scored:
            place = item[0]["place"]
            old = best_by_place.get(place)
            if old is not None and compare(item, old) >= 0:
                continue
            best_by_place[place] = item
        ranked = sorted(best_by_place.values(), key=functools.cmp_to_key(compare))

        result = SiteMatch(is_whole=is_whole)
        result.close = [entry["site"] for entry, score in ranked[:5] if score >= 0.4]
        if not ranked:
            return result
        top_entry, top_score = ranked[0]
        top_site = top_entry["site"]
        if top_score < 0.6 or top_site.visits < 2:
            return result
        clear = all(
            score < top_score * 0.85 or entry["site"].visits * 3 <= top_site.visits
            for entry, score in ranked[1:]
        )
        if not clear:
            return result

        names_host = all(
            any(fit.get(host_word, 0.0) >= 0.8 for host_word in top_entry["host_words"])
            for fit in fits
        )
        alike = sum(
            1
            for entry, _ in scored
            if entry["place"] == top_entry["place"]
            and all(any(fit.get(word, 0.0) >= 0.8 for word in entry["title_words"]) for fit in fits)
        )
        if names_host or alike >= 4:
            host = urlsplit(top_site.url).hostname or ""
            root_url = top_site.origin + "/"
            result.best = KnownSite(
                url=root_url, title=host or top_site.title, visits=top_site.visits, browser=top_site.browser
            )
        else:
            result.best = top_site
        return result

    @staticmethod
    def likeness(a: str, b: str) -> float:
        if a == b:
            return 1.0
        plain = all(ord(ch) < 0x80 for ch in a) and all(ord(ch) < 0x80 for ch in b)
        if not plain:
            short = min(len(a), len(b))
            if short < 4:
                return 0.0
            if a.startswith(b) or b.startswith(a):
                return 0.85
            is_number = a.isdigit() and b.isdigit()
            if not (is_number or short >= 5) or abs(len(a) - len(b)) > 1:
                return 0.0
            return 0.8 if _one_edit_apart(a, b) else 0.0
        short = min(len(a), len(b))
        if short < 4:
            return 0.0
        head = 0
        while head < short and a[head] == b[head]:
            head += 1
        if head == short:
            return 0.85
        if abs(len(a) - len(b)) > 1:
            return 0.0
        tail = 0
        while tail < short and a[len(a) - 1 - tail] == b[len(b) - 1 - tail]:
            tail += 1
        if head + tail < max(len(a), len(b)) - 1:
            return 0.0
        is_digits = a.isdigit() and b.isdigit()
        return 0.8 if short >= 5 or is_digits else 0.0


def _one_edit_apart(a: str, b: str) -> bool:
    head = 0
    for x, y in zip(a, b):
        if x != y:
            break
        head += 1
    tail = 0
    for x, y in zip(reversed(a), reversed(b)):
        if x != y:
            break
        tail += 1
    return head + tail >= max(len(a), len(b)) - 1


# ---------------------------------------------------------------------------
# Read-only history file access

CHROMIUM_BROWSERS: tuple[tuple[str, str, str], ...] = (
    # (platform folder under browser data root, sqlite filename, browser label)
    ("google-chrome", "History", "chrome"),
    ("google-chrome-beta", "History", "chrome"),
    ("chromium", "History", "chromium"),
    ("BraveSoftware/Brave-Browser", "History", "brave"),
    ("microsoft-edge", "History", "edge"),
    ("vivaldi", "History", "vivaldi"),
    ("opera", "History", "opera"),
)
FIREFOX_BROWSERS: tuple[tuple[str, str, str], ...] = (
    ("firefox", "places.sqlite", "firefox"),
    ("zen", "places.sqlite", "zen"),
)


def read_history_files(candidates: Sequence[tuple[Path, str]]) -> list[KnownSite]:
    """Read (file, browser) pairs without writing, copying or locking the DB."""
    result: list[KnownSite] = []
    for path, browser in candidates:
        try:
            if not path.is_file():
                continue
            uri = path.resolve().as_uri() + "?mode=ro&immutable=1"
            connection = sqlite3.connect(uri, uri=True, timeout=0.2)
            try:
                names = {
                    row[0]
                    for row in connection.execute("select name from sqlite_master where type in ('table','view')")
                }
            finally:
                connection.close()
            if "urls" in names:
                query = (
                    "select url, title, visit_count from urls where hidden = 0 and url not like '%?%' "
                    "and length(url) < 500 order by last_visit_time desc limit 20000"
                )
            elif "moz_places" in names:
                query = (
                    "select url, title, visit_count from moz_places where hidden = 0 and visit_count > 0 "
                    "and url not like '%?%' and length(url) < 500 order by last_visit_date desc limit 20000"
                )
            else:
                continue
            connection = sqlite3.connect(uri, uri=True, timeout=0.2)
            try:
                for url, title, visits in connection.execute(query):
                    if not isinstance(url, str) or not url:
                        continue
                    try:
                        result.append(KnownSite(url=url, title=title or "", visits=int(visits or 0), browser=browser))
                    except (ValueError, TypeError):
                        continue
            finally:
                connection.close()
        except (sqlite3.Error, OSError, ValueError):
            continue
    return result
