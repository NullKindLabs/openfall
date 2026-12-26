#!/usr/bin/env python3
"""Verify a Windwake testing DMG and write reproducible build metadata.

Runs offline with the Python standard library. On macOS it also runs
`hdiutil verify`; on Linux (for local validation and self-tests) that step is
reported as skipped. This helper never publishes a release and never reads
secrets: it only verifies local build outputs and writes
`BUILD-METADATA.json` beside the DMG and `SHA256SUMS.txt`.
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERSION_RE = re.compile(r"^[0-9][0-9A-Za-z.+~-]*$")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")


class VerificationError(RuntimeError):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def normalize_version(raw: str) -> str:
    version = raw[1:] if raw.startswith("v") else raw
    if not VERSION_RE.fullmatch(version):
        raise VerificationError(f"invalid build version: {raw!r}")
    return version


def normalize_commit(raw: str) -> str:
    commit = raw.strip().lower()
    if not COMMIT_RE.fullmatch(commit):
        raise VerificationError(f"expected a full 40-character lowercase git commit, got {raw!r}")
    return commit


def check_repo_head(repo_root: Path, expected_commit: str) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(repo_root), "rev-parse", "HEAD"],
            check=True,
            capture_output=True,
            text=True,
        )
    except (OSError, subprocess.CalledProcessError) as error:
        raise VerificationError(f"could not read git HEAD from {repo_root}: {error}") from error
    actual = result.stdout.strip()
    if actual != expected_commit:
        raise VerificationError(
            f"checked-out HEAD {actual} does not match expected commit {expected_commit}"
        )
    return actual


def load_event_metadata(event_path: str | None, event_name: str, expected_commit: str) -> dict:
    metadata = {
        "event": event_name,
        "pullRequest": None,
        "baseRef": None,
        "headRef": None,
        "headRepository": None,
    }
    if not event_path or not Path(event_path).is_file():
        if event_name == "pull_request":
            raise VerificationError("pull_request event metadata is missing GITHUB_EVENT_PATH")
        return metadata

    try:
        event = json.loads(Path(event_path).read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise VerificationError(f"could not parse GitHub event payload: {error}") from error
    if not isinstance(event, dict):
        raise VerificationError("GitHub event payload is not a JSON object")

    pull_request = event.get("pull_request")
    if not isinstance(pull_request, dict):
        if event_name == "pull_request":
            raise VerificationError("pull_request event payload has no pull_request object")
        return metadata

    head = pull_request.get("head")
    head = head if isinstance(head, dict) else {}
    base = pull_request.get("base")
    base = base if isinstance(base, dict) else {}
    head_repo = head.get("repo")
    head_repo = head_repo if isinstance(head_repo, dict) else {}
    head_sha = head.get("sha")
    if event_name == "pull_request":
        if not isinstance(head_sha, str) or not COMMIT_RE.fullmatch(head_sha.lower()):
            raise VerificationError("pull_request event payload is missing pull_request.head.sha")
        if head_sha.lower() != expected_commit:
            raise VerificationError(
                f"PR head {head_sha} does not match expected commit {expected_commit}"
            )

    number = pull_request.get("number")
    metadata.update(
        {
            "pullRequest": number if isinstance(number, int) else None,
            "baseRef": base.get("ref") if isinstance(base.get("ref"), str) else None,
            "headRef": head.get("ref") if isinstance(head.get("ref"), str) else None,
            "headRepository": (
                head_repo.get("full_name")
                if isinstance(head_repo.get("full_name"), str)
                else None
            ),
        }
    )
    return metadata


def verify_dist(
    dist: Path,
    raw_version: str,
    raw_commit: str,
    head_commit: str,
    event_metadata: dict,
    *,
    run_hdiutil: bool,
    env: dict[str, str] | None = None,
) -> tuple[Path, dict]:
    version = normalize_version(raw_version)
    commit = normalize_commit(raw_commit)
    if head_commit != commit:
        raise VerificationError(
            f"checked-out HEAD {head_commit} does not match expected commit {commit}"
        )

    if not dist.is_dir() or dist.is_symlink():
        raise VerificationError(f"dist directory is missing or is a symlink: {dist}")

    dmg_name = f"Windwake-{version}-arm64.dmg"
    dmg_path = dist / dmg_name
    sums_path = dist / "SHA256SUMS.txt"
    metadata_path = dist / "BUILD-METADATA.json"

    for label, path in (("DMG", dmg_path), ("SHA256SUMS.txt", sums_path)):
        if path.is_symlink():
            raise VerificationError(f"{label} must not be a symlink: {path}")
        if not path.is_file():
            raise VerificationError(f"missing {label}: {path}")

    unexpected_dmgs = sorted(
        path.name
        for path in dist.glob("Windwake-*.dmg")
        if path.name != dmg_name
    )
    if unexpected_dmgs:
        raise VerificationError(
            f"unexpected extra Windwake DMG files in dist: {', '.join(unexpected_dmgs)}"
        )

    dmg_size = dmg_path.stat().st_size
    if dmg_size <= 0:
        raise VerificationError(f"DMG is empty: {dmg_path}")

    try:
        sums_text = sums_path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        raise VerificationError(f"could not read SHA256SUMS.txt: {error}") from error
    sums_lines = sums_text.splitlines()
    if len(sums_lines) != 1:
        raise VerificationError(
            f"SHA256SUMS.txt must contain exactly one line (found {len(sums_lines)})"
        )

    actual_digest = sha256_file(dmg_path)
    expected_line = f"{actual_digest}  {dmg_name}"
    if sums_lines[0] != expected_line:
        raise VerificationError(
            "SHA256SUMS.txt does not exactly match the DMG digest and filename "
            f"(expected {expected_line!r}, got {sums_lines[0]!r})"
        )

    shasum = shutil.which("shasum")
    sha256sum = shutil.which("sha256sum")
    if shasum:
        check_command = [shasum, "-a", "256", "-c", "SHA256SUMS.txt"]
    elif sha256sum:
        check_command = [sha256sum, "-c", "SHA256SUMS.txt"]
    else:
        raise VerificationError("neither shasum nor sha256sum is available for checksum verification")
    checksum_result = subprocess.run(
        check_command,
        cwd=dist,
        capture_output=True,
        text=True,
    )
    if checksum_result.returncode != 0:
        raise VerificationError(
            "checksum verification command failed: "
            f"{checksum_result.stdout.strip()} {checksum_result.stderr.strip()}".strip()
        )

    if run_hdiutil:
        if platform.system() != "Darwin":
            raise VerificationError("hdiutil verification can only run on macOS")
        hdiutil = shutil.which("hdiutil") or "/usr/bin/hdiutil"
        hdi_result = subprocess.run(
            [hdiutil, "verify", str(dmg_path)],
            capture_output=True,
            text=True,
        )
        if hdi_result.returncode != 0:
            raise VerificationError(
                "hdiutil verify failed: "
                f"{hdi_result.stdout.strip()} {hdi_result.stderr.strip()}".strip()
            )
    else:
        print(f"note: skipping hdiutil verify on {platform.system()} (macOS-only)")

    source_env = env if env is not None else os.environ
    event_name = event_metadata.get("event") or source_env.get("GITHUB_EVENT_NAME") or "local"
    run_id = source_env.get("GITHUB_RUN_ID") or None
    repository = source_env.get("GITHUB_REPOSITORY") or None
    server_url = source_env.get("GITHUB_SERVER_URL") or "https://github.com"
    run_url = (
        f"{server_url}/{repository}/actions/runs/{run_id}"
        if run_id and repository
        else None
    )
    generated_at = (
        datetime.datetime.now(datetime.timezone.utc)
        .strftime("%Y-%m-%dT%H:%M:%SZ")
    )
    metadata = {
        "schemaVersion": 1,
        "product": "Windwake",
        "purpose": "v0.0.5 unmerged testing PR build (not a release)",
        "version": version,
        "commit": commit,
        "commitShort": commit[:12],
        "checkedOutCommit": head_commit,
        "event": event_name,
        "ref": source_env.get("GITHUB_REF") or None,
        "workflow": source_env.get("GITHUB_WORKFLOW") or None,
        "repository": repository,
        "runId": run_id,
        "runAttempt": source_env.get("GITHUB_RUN_ATTEMPT") or None,
        "runUrl": run_url,
        "pullRequest": event_metadata.get("pullRequest"),
        "baseRef": event_metadata.get("baseRef"),
        "headRef": event_metadata.get("headRef"),
        "headRepository": event_metadata.get("headRepository"),
        "runner": {
            "os": platform.system().lower(),
            "arch": platform.machine(),
        },
        "artifact": {
            "dmg": dmg_name,
            "dmgSha256": actual_digest,
            "dmgSizeBytes": dmg_size,
            "sha256sums": "SHA256SUMS.txt",
            "sha256sumsLine": expected_line,
        },
        "signing": {
            "notarized": False,
            "release": False,
        },
        "generatedAt": generated_at,
    }

    temporary_path = dist / f".BUILD-METADATA.json.{os.getpid()}.tmp"
    try:
        with temporary_path.open("w", encoding="utf-8") as handle:
            json.dump(metadata, handle, indent=2, sort_keys=True)
            handle.write("\n")
        os.chmod(temporary_path, 0o644)
        os.replace(temporary_path, metadata_path)
    finally:
        if temporary_path.exists():
            temporary_path.unlink()

    try:
        written = json.loads(metadata_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise VerificationError(f"wrote unreadable build metadata: {error}") from error
    if written.get("commit") != commit:
        raise VerificationError("written build metadata does not record the expected commit")
    if written.get("artifact", {}).get("dmgSha256") != actual_digest:
        raise VerificationError("written build metadata does not record the verified DMG digest")
    if written.get("version") != version:
        raise VerificationError("written build metadata does not record the expected version")

    return metadata_path, metadata


def write_fixture(dist: Path, version: str, payload: bytes = b"fake-dmg-payload") -> Path:
    dist.mkdir(parents=True, exist_ok=True)
    dmg_name = f"Windwake-{version}-arm64.dmg"
    dmg_path = dist / dmg_name
    dmg_path.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (dist / "SHA256SUMS.txt").write_text(f"{digest}  {dmg_name}\n", encoding="utf-8")
    return dmg_path


def expect_failure(label: str, function) -> None:
    try:
        function()
    except VerificationError:
        print(f"PASS self-test rejects {label}")
        return
    raise VerificationError(f"self-test failed to reject {label}")


def self_test() -> None:
    with tempfile.TemporaryDirectory(prefix="windwake-ci-artifacts.") as temporary:
        root = Path(temporary)
        version = "0.0.5-testing"
        commit = "0123456789abcdef0123456789abcdef01234567"
        env = {
            "GITHUB_EVENT_NAME": "pull_request",
            "GITHUB_REF": "refs/pull/42/merge",
            "GITHUB_WORKFLOW": "CI",
            "GITHUB_REPOSITORY": "NullKindLabs/openfall",
            "GITHUB_RUN_ID": "123456789",
            "GITHUB_RUN_ATTEMPT": "1",
            "GITHUB_SERVER_URL": "https://github.com",
        }
        event_path = root / "event.json"
        event_path.write_text(
            json.dumps(
                {
                    "pull_request": {
                        "number": 42,
                        "base": {"ref": "main"},
                        "head": {
                            "ref": "feat/v005-realtime",
                            "sha": commit,
                            "repo": {"full_name": "NullKindLabs/openfall"},
                        },
                    }
                }
            ),
            encoding="utf-8",
        )
        event_metadata = load_event_metadata(str(event_path), "pull_request", commit)

        good = root / "good"
        write_fixture(good, version)
        metadata_path, metadata = verify_dist(
            good,
            version,
            commit,
            commit,
            event_metadata,
            run_hdiutil=False,
            env=env,
        )
        if not metadata_path.is_file():
            raise VerificationError("self-test did not write BUILD-METADATA.json")
        if metadata["commit"] != commit or metadata["artifact"]["dmgSizeBytes"] <= 0:
            raise VerificationError("self-test metadata is incomplete")
        if metadata["pullRequest"] != 42 or metadata["baseRef"] != "main":
            raise VerificationError("self-test metadata lost PR details")
        if metadata_path.parent != good:
            raise VerificationError("self-test wrote metadata outside dist")
        print("PASS self-test writes verified BUILD-METADATA.json with commit and DMG digest")

        wrong_sums = root / "wrong-sums"
        write_fixture(wrong_sums, version)
        (wrong_sums / "SHA256SUMS.txt").write_text(
            f"{'0' * 64}  Windwake-{version}-arm64.dmg\n", encoding="utf-8"
        )
        expect_failure(
            "mismatched SHA256SUMS.txt",
            lambda: verify_dist(
                wrong_sums, version, commit, commit, event_metadata,
                run_hdiutil=False, env=env,
            ),
        )

        missing_sums = root / "missing-sums"
        write_fixture(missing_sums, version)
        (missing_sums / "SHA256SUMS.txt").unlink()
        expect_failure(
            "missing SHA256SUMS.txt",
            lambda: verify_dist(
                missing_sums, version, commit, commit, event_metadata,
                run_hdiutil=False, env=env,
            ),
        )

        multi_line = root / "multi-line"
        write_fixture(multi_line, version)
        sums = (multi_line / "SHA256SUMS.txt").read_text(encoding="utf-8")
        (multi_line / "SHA256SUMS.txt").write_text(sums + sums, encoding="utf-8")
        expect_failure(
            "multi-line SHA256SUMS.txt",
            lambda: verify_dist(
                multi_line, version, commit, commit, event_metadata,
                run_hdiutil=False, env=env,
            ),
        )

        stale = root / "stale"
        write_fixture(stale, version)
        (stale / "Windwake-0.0.4-old-arm64.dmg").write_bytes(b"old")
        expect_failure(
            "unexpected extra DMG in dist",
            lambda: verify_dist(
                stale, version, commit, commit, event_metadata,
                run_hdiutil=False, env=env,
            ),
        )

        symlink_dist = root / "symlink-dist"
        symlink_dist.mkdir()
        real_dmg = root / "real.dmg"
        real_dmg.write_bytes(b"fake-dmg-payload")
        (symlink_dist / f"Windwake-{version}-arm64.dmg").symlink_to(real_dmg)
        (symlink_dist / "SHA256SUMS.txt").write_text(
            f"{hashlib.sha256(b'fake-dmg-payload').hexdigest()}  "
            f"Windwake-{version}-arm64.dmg\n",
            encoding="utf-8",
        )
        expect_failure(
            "symlinked DMG",
            lambda: verify_dist(
                symlink_dist, version, commit, commit, event_metadata,
                run_hdiutil=False, env=env,
            ),
        )

        expect_failure(
            "checkout commit mismatch",
            lambda: verify_dist(
                good, version, commit, "f" * 40, event_metadata,
                run_hdiutil=False, env=env,
            ),
        )

        mismatched_event_path = root / "mismatched-event.json"
        mismatched_event_path.write_text(
            json.dumps({"pull_request": {"number": 42, "head": {"sha": "f" * 40}}}),
            encoding="utf-8",
        )
        expect_failure(
            "PR head mismatch in event payload",
            lambda: load_event_metadata(str(mismatched_event_path), "pull_request", commit),
        )

        print("PASS verify-build-artifacts self-test")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="run isolated helper self-tests")
    parser.add_argument("--dist", help="directory containing the DMG and SHA256SUMS.txt")
    parser.add_argument("--version", help="build version used in the DMG filename")
    parser.add_argument("--commit", help="expected full 40-character git commit SHA")
    parser.add_argument(
        "--repo-root",
        default=str(ROOT),
        help="checkout root whose git HEAD must equal --commit",
    )
    args = parser.parse_args(argv)

    try:
        if args.self_test:
            self_test()
            return 0
        if not args.dist or not args.version or not args.commit:
            parser.error("--dist, --version and --commit are required unless --self-test is used")
        commit = normalize_commit(args.commit)
        head = check_repo_head(Path(args.repo_root), commit)
        event_name = os.environ.get("GITHUB_EVENT_NAME") or "local"
        event_metadata = load_event_metadata(
            os.environ.get("GITHUB_EVENT_PATH"),
            event_name,
            commit,
        )
        metadata_path, metadata = verify_dist(
            Path(args.dist).resolve(),
            args.version,
            commit,
            head,
            event_metadata,
            run_hdiutil=platform.system() == "Darwin",
            env=os.environ,
        )
    except VerificationError as error:
        print(f"FAIL {error}", file=sys.stderr)
        return 1

    artifact = metadata["artifact"]
    print(
        f"PASS verified {artifact['dmg']} "
        f"(sha256={artifact['dmgSha256']}, bytes={artifact['dmgSizeBytes']}, commit={metadata['commit']})"
    )
    print(f"PASS wrote build metadata to {metadata_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
