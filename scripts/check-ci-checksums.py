#!/usr/bin/env python3
"""Verify a downloaded Windwake CI artifact directory against SHA256SUMS.txt.

Works on macOS, Linux and Windows with only the Python standard library.

Usage:
    python3 scripts/check-ci-checksums.py <artifact-directory>
    python3 scripts/check-ci-checksums.py <path-to-SHA256SUMS.txt>

For a platform artifact directory, SHA256SUMS.txt lists that platform's files.
For the combined checksums artifact plus extracted macos/, windows/, linux/
folders alongside SHA256SUMS.txt, it verifies every platform file.
"""

from __future__ import annotations

import hashlib
import re
import sys
from pathlib import Path, PurePosixPath

LINE_RE = re.compile(r"^([0-9a-fA-F]{64})  (.+)$")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def verify(directory: Path) -> list[str]:
    directory = directory.resolve()
    sums = directory / "SHA256SUMS.txt"
    if not sums.is_file():
        raise ValueError(f"missing SHA256SUMS.txt in {directory}")
    entries: list[tuple[str, str]] = []
    seen: set[str] = set()
    for raw in sums.read_text(encoding="utf-8").splitlines():
        if not raw.strip():
            continue
        match = LINE_RE.fullmatch(raw)
        if not match:
            raise ValueError(f"malformed checksum line: {raw!r}")
        expected_hex, rel_text = match.group(1).lower(), match.group(2)
        rel = PurePosixPath(rel_text)
        if rel.is_absolute() or any(part in ("", ".", "..") for part in rel.parts):
            raise ValueError(f"unsafe checksum path: {rel_text!r}")
        if "\\" in rel_text:
            raise ValueError(f"unsafe checksum path: {rel_text!r}")
        if rel_text in seen:
            raise ValueError(f"duplicate checksum entry: {rel_text}")
        seen.add(rel_text)
        target = directory.joinpath(*rel.parts)
        if target.is_symlink() or not target.is_file():
            raise ValueError(f"missing or non-regular artifact file: {rel_text}")
        actual = sha256_file(target)
        if actual != expected_hex:
            raise ValueError(
                f"SHA-256 mismatch for {rel_text}: expected {expected_hex}, got {actual}"
            )
        entries.append((rel_text, expected_hex))
    if not entries:
        raise ValueError("SHA256SUMS.txt contains no entries")
    return [name for name, _digest in entries]


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 1:
        print("usage: check-ci-checksums.py <artifact-directory | SHA256SUMS.txt>", file=sys.stderr)
        return 2
    target = Path(args[0])
    directory = target.parent if target.is_file() and target.name == "SHA256SUMS.txt" else target
    try:
        names = verify(directory)
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        print(f"FAIL checksum verification: {exc}", file=sys.stderr)
        return 1
    print(f"PASS verified {len(names)} file(s) in {directory}")
    for name in names:
        print(f"  OK {name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
