#!/usr/bin/env python3
"""Run a CI command while streaming combined output to a durable log file.

Used by the GitHub Actions workflows so failed checks/builds leave a log artifact
even when the Actions job log is inconvenient to download. Works on Linux,
macOS and Windows without third-party dependencies.

Usage:
    python3 scripts/ci-run-logged.py <log-name> -- <command> [args...]

The log is written to `$CI_LOG_DIR/<log-name>.log` (default `.ci-logs`).
"""

from __future__ import annotations

import argparse
import datetime as _dt
import os
import platform
import re
import shlex
import subprocess
import sys
from pathlib import Path

_NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")


def _write_stdout(data: bytes) -> None:
    stream = getattr(sys.stdout, "buffer", None)
    if stream is not None:
        stream.write(data)
        stream.flush()
    else:
        sys.stdout.write(data.decode("utf-8", errors="replace"))
        sys.stdout.flush()


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="log file basename without .log")
    parser.add_argument("command", nargs=argparse.REMAINDER, help="command after --")
    args = parser.parse_args(argv)

    command = list(args.command)
    if command and command[0] == "--":
        command = command[1:]
    if not command:
        parser.error("missing command; usage: ci-run-logged.py <log-name> -- <command> [args...]")
    if not _NAME_RE.fullmatch(args.name):
        parser.error("log name must match [A-Za-z0-9._-]+")

    log_dir = Path(os.environ.get("CI_LOG_DIR", ".ci-logs"))
    log_dir.mkdir(parents=True, exist_ok=True)
    log_path = log_dir / f"{args.name}.log"

    now = _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    rendered = " ".join(shlex.quote(part) for part in command)
    header = (
        f"[ci-run-logged] started={now} platform={platform.platform()} "
        f"python={platform.python_version()} cwd={Path.cwd()}\n"
        f"[ci-run-logged] command={rendered}\n"
    )

    with log_path.open("wb") as log_file:
        log_file.write(header.encode("utf-8"))
        log_file.flush()
        try:
            proc = subprocess.Popen(
                command,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                bufsize=0,
            )
        except OSError as exc:
            message = f"[ci-run-logged] failed to start command: {exc}\n"
            sys.stderr.write(message)
            log_file.write(message.encode("utf-8"))
            log_file.flush()
            return 127

        assert proc.stdout is not None
        while True:
            chunk = proc.stdout.read(8192)
            if not chunk:
                break
            _write_stdout(chunk)
            log_file.write(chunk)
            log_file.flush()

        returncode = proc.wait()
        footer = f"\n[ci-run-logged] {args.name} exited {returncode}; log={log_path}\n"
        _write_stdout(footer.encode("utf-8"))
        log_file.write(footer.encode("utf-8"))
        log_file.flush()

    return returncode


if __name__ == "__main__":
    raise SystemExit(main())
