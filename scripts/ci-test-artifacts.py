#!/usr/bin/env python3
"""Stage and finalize versioned, checksummed Windwake test artifacts for CI.

Non-publishing by construction: this script only packages files and writes
metadata/checksums. It never uploads, tags, publishes or modifies git.

Subcommands:
    stage     Copy built deliverables into a staging directory with
              BUILD-INFO.txt and SHA256SUMS.txt.
    finalize  Verify per-platform staging directories from all platforms,
              reject mismatched commits/versions/tampered files, and assemble
              final per-platform directories plus a combined checksum manifest.
    selftest  Exercise stage/finalize behavior and tamper rejection offline.

`stage` is run on each platform after its tests/build pass. `finalize` is run
only by the gated delivery job after macOS, Windows and Linux all succeed.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import platform as _platform
import re
import shutil
import sys
import tempfile
from pathlib import Path

SCHEMA_STAGE = "windwake-test-artifact-v1"
SCHEMA_CHECKSUMS = "windwake-test-checksums-v1"
BUILD_INFO = "BUILD-INFO.txt"
SUMS = "SHA256SUMS.txt"
RETRIEVAL = "RETRIEVAL.txt"
PLATFORMS = ("macos", "windows", "linux")
ARCHES = ("arm64", "x64", "x86_64", "aarch64")
COMMIT_RE = re.compile(r"^[0-9a-f]{40}$")
VERSION_RE = re.compile(r"^[0-9][0-9A-Za-z.+~-]{0,79}$")
HASH_RE = re.compile(r"^([0-9a-f]{64})  ([^\r\n]+)$")
SAFE_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+~-]*$")


class ArtifactError(Exception):
    """A packaging/verification failure."""


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _safe_deliverable_name(name: str) -> str:
    if (
        not name
        or "/" in name
        or "\\" in name
        or name in (".", "..", BUILD_INFO, SUMS, RETRIEVAL)
        or not SAFE_NAME_RE.fullmatch(name)
    ):
        raise ArtifactError(f"unsafe or reserved deliverable filename: {name!r}")
    return name


def _validate_commit(commit: str) -> str:
    if not COMMIT_RE.fullmatch(commit):
        raise ArtifactError(f"commit must be a full lowercase 40-char SHA-1 (got {commit!r})")
    return commit


def _validate_version(version: str) -> str:
    if not VERSION_RE.fullmatch(version):
        raise ArtifactError(
            f"version must start with a digit and use only [0-9A-Za-z.+~-] (got {version!r})"
        )
    return version


def _write_metadata(path: Path, fields: dict[str, str]) -> None:
    lines = [f"{key}={value}" for key, value in fields.items()]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def _read_metadata(path: Path) -> dict[str, str]:
    if not path.is_file() or path.is_symlink():
        raise ArtifactError(f"missing or symlinked metadata file: {path}")
    data: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        if not raw.strip():
            continue
        if "=" not in raw:
            raise ArtifactError(f"malformed metadata line in {path.name}: {raw!r}")
        key, value = raw.split("=", 1)
        if not key or key in data:
            raise ArtifactError(f"duplicate/empty metadata key in {path.name}: {key!r}")
        data[key] = value
    return data


def _write_checksums(directory: Path, names: list[str]) -> None:
    lines = [f"{sha256_file(directory / name)}  {name}" for name in sorted(names)]
    (directory / SUMS).write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


def _parse_checksums(directory: Path) -> dict[str, str]:
    sums_path = directory / SUMS
    if not sums_path.is_file() or sums_path.is_symlink():
        raise ArtifactError(f"missing or symlinked {SUMS} in {directory}")
    entries: dict[str, str] = {}
    text = sums_path.read_text(encoding="utf-8")
    if not text.endswith("\n"):
        raise ArtifactError(f"{SUMS} must end with a newline")
    for line in text.splitlines():
        match = HASH_RE.fullmatch(line)
        if not match:
            raise ArtifactError(f"malformed checksum line: {line!r}")
        digest, name = match.group(1), match.group(2)
        _safe_deliverable_name(name)
        if name in entries:
            raise ArtifactError(f"duplicate checksum entry: {name}")
        entries[name] = digest
    if not entries:
        raise ArtifactError(f"{SUMS} has no entries")
    return entries


def _verify_directory(
    directory: Path, expected_commit: str, expected_version: str, expected_platform: str
) -> dict[str, str]:
    if not directory.is_dir() or directory.is_symlink():
        raise ArtifactError(f"missing or symlinked artifact directory: {directory}")

    for entry in sorted(directory.iterdir()):
        if entry.is_symlink():
            raise ArtifactError(f"symlinks are not allowed in test artifacts: {entry.name}")
        if not entry.is_file():
            raise ArtifactError(f"non-regular entry in test artifact directory: {entry.name}")

    info = _read_metadata(directory / BUILD_INFO)
    required = {
        "schema": SCHEMA_STAGE,
        "product": "Windwake",
        "channel": "test",
        "publish": "false",
    }
    for key, expected in required.items():
        if info.get(key) != expected:
            raise ArtifactError(
                f"{expected_platform}/{BUILD_INFO}: expected {key}={expected!r}, got {info.get(key)!r}"
            )
    if info.get("commit") != expected_commit:
        raise ArtifactError(
            f"{expected_platform}: commit mismatch (metadata {info.get('commit')!r}, expected {expected_commit!r})"
        )
    if info.get("version") != expected_version:
        raise ArtifactError(
            f"{expected_platform}: version mismatch (metadata {info.get('version')!r}, expected {expected_version!r})"
        )
    if info.get("platform") != expected_platform:
        raise ArtifactError(
            f"{expected_platform}: platform mismatch (metadata {info.get('platform')!r})"
        )

    entries = _parse_checksums(directory)
    deliverable_files = {
        entry.name
        for entry in directory.iterdir()
        if entry.name not in (BUILD_INFO, SUMS)
    }
    if deliverable_files != set(entries):
        missing = sorted(deliverable_files - set(entries))
        extra = sorted(set(entries) - deliverable_files)
        raise ArtifactError(
            f"{expected_platform}: checksum manifest mismatch (unlisted files={missing}, missing files={extra})"
        )

    for name in sorted(entries):
        path = directory / name
        if path.stat().st_size <= 0:
            raise ArtifactError(f"{expected_platform}: deliverable is empty: {name}")
        actual = sha256_file(path)
        if actual != entries[name]:
            raise ArtifactError(
                f"{expected_platform}: SHA-256 mismatch for {name} (expected {entries[name]}, got {actual})"
            )

    return {**info, "__checksums__": entries}  # type: ignore[dict-item]


def stage_artifacts(
    *,
    platform: str,
    arch: str,
    version: str,
    commit: str,
    out_dir: Path,
    files: list[Path],
    event: str = "pull_request",
    ref: str = "",
    repository: str = "",
    run_id: str = "",
    run_attempt: str = "",
    pr_number: str = "",
    input_version: str = "",
) -> dict[str, str]:
    if platform not in PLATFORMS:
        raise ArtifactError(f"unsupported platform: {platform!r}")
    if arch not in ARCHES:
        raise ArtifactError(f"unsupported arch: {arch!r}")
    _validate_version(version)
    _validate_commit(commit)
    if not files:
        raise ArtifactError("stage requires at least one deliverable file")

    out_dir = out_dir.resolve()
    if out_dir == Path(out_dir.anchor) or out_dir == Path.cwd().resolve():
        raise ArtifactError(f"refusing to use unsafe staging directory: {out_dir}")
    if out_dir.exists():
        if out_dir.is_symlink() or not out_dir.is_dir():
            raise ArtifactError(f"staging output exists and is not a directory: {out_dir}")
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=False)

    copied: list[str] = []
    for source in files:
        source = Path(source)
        if not source.is_file() or source.is_symlink():
            raise ArtifactError(f"missing or symlinked deliverable: {source}")
        if source.stat().st_size <= 0:
            raise ArtifactError(f"deliverable is empty: {source}")
        name = _safe_deliverable_name(source.name)
        if name in copied:
            raise ArtifactError(f"duplicate deliverable basename: {name}")
        target = out_dir / name
        if source.resolve() != target.resolve():
            shutil.copy2(source, target)
        copied.append(name)

    info = {
        "schema": SCHEMA_STAGE,
        "product": "Windwake",
        "channel": "test",
        "publish": "false",
        "platform": platform,
        "arch": arch,
        "version": version,
        "commit": commit,
        "short_commit": commit[:12],
        "event": event,
        "ref": ref,
        "repository": repository,
        "run_id": run_id,
        "run_attempt": run_attempt,
        "pr_number": pr_number,
        "input_version": input_version,
        "workflow": "CI",
        "packaging": "scripts/ci-test-artifacts.py",
        "packager_platform": _platform.platform(),
    }
    _write_metadata(out_dir / BUILD_INFO, {k: v for k, v in info.items() if v != ""})
    _write_checksums(out_dir, copied)
    # Self-verify the result before CI can upload it.
    _verify_directory(out_dir, commit, version, platform)
    return {"dir": str(out_dir), "files": ",".join(sorted(copied)), "checksums": str(out_dir / SUMS)}


def finalize_artifacts(
    *,
    staging_dir: Path,
    out_dir: Path,
    version: str,
    commit: str,
    expected: list[tuple[str, str]],
    event: str = "",
    ref: str = "",
    repository: str = "",
    run_id: str = "",
    run_attempt: str = "",
    pr_number: str = "",
    artifact_retention_days: int = 30,
) -> dict[str, object]:
    _validate_version(version)
    _validate_commit(commit)
    if not expected:
        raise ArtifactError("finalize requires expected platform:arch entries")
    seen: dict[str, str] = {}
    for platform, arch in expected:
        if platform not in PLATFORMS:
            raise ArtifactError(f"unsupported expected platform: {platform!r}")
        if arch not in ARCHES:
            raise ArtifactError(f"unsupported expected arch: {arch!r}")
        if platform in seen:
            raise ArtifactError(f"duplicate expected platform: {platform}")
        seen[platform] = arch
    if set(seen) != set(PLATFORMS):
        raise ArtifactError(
            f"finalize requires all three platforms; expected {sorted(seen)}"
        )

    staging_dir = staging_dir.resolve()
    out_dir = out_dir.resolve()
    if not staging_dir.is_dir():
        raise ArtifactError(f"staging directory is missing: {staging_dir}")
    if out_dir == Path(out_dir.anchor) or out_dir == staging_dir:
        raise ArtifactError(f"refusing to use unsafe finalize output: {out_dir}")
    if out_dir.exists():
        if out_dir.is_symlink() or not out_dir.is_dir():
            raise ArtifactError(f"finalize output exists and is not a directory: {out_dir}")
        shutil.rmtree(out_dir)
    out_dir.mkdir(parents=True, exist_ok=False)

    combined: list[str] = []
    deliverables: dict[str, tuple[str, str]] = {}
    metadata_by_platform: dict[str, dict[str, str]] = {}
    for platform in PLATFORMS:
        expected_arch = seen[platform]
        staged = staging_dir / platform
        info = _verify_directory(staged, commit, version, platform)
        if info.get("arch") != expected_arch:
            raise ArtifactError(
                f"{platform}: arch mismatch (metadata {info.get('arch')!r}, expected {expected_arch!r})"
            )
        target = out_dir / platform
        shutil.copytree(staged, target, symlinks=False)
        # Re-verify the copy, not just the staging input.
        copied_info = _verify_directory(target, commit, version, platform)
        entries = copied_info["__checksums__"]
        assert isinstance(entries, dict)
        for name in sorted(entries):
            if name in deliverables:
                raise ArtifactError(
                    f"duplicate deliverable filename across platforms: {name} "
                    f"({deliverables[name][0]} and {platform})"
                )
            deliverables[name] = (platform, entries[name])
            combined.append(f"{entries[name]}  {name}")
        metadata_by_platform[platform] = {
            "arch": expected_arch,
            "files": ",".join(sorted(entries)),
        }

    checksums_dir = out_dir / "checksums"
    checksums_dir.mkdir(parents=True, exist_ok=False)
    (checksums_dir / SUMS).write_text("\n".join(sorted(combined)) + "\n", encoding="utf-8", newline="\n")
    checksum_fields = {
        "schema": SCHEMA_CHECKSUMS,
        "product": "Windwake",
        "channel": "test",
        "publish": "false",
        "version": version,
        "commit": commit,
        "short_commit": commit[:12],
        "platforms": ",".join(PLATFORMS),
        "event": event,
        "ref": ref,
        "repository": repository,
        "run_id": run_id,
        "run_attempt": run_attempt,
        "pr_number": pr_number,
        "artifact_retention_days": str(artifact_retention_days),
        "workflow": "CI",
    }
    _write_metadata(checksums_dir / BUILD_INFO, {k: v for k, v in checksum_fields.items() if v != ""})

    lines = [
        "Windwake test artifacts (non-publishing)",
        "========================================",
        f"version: {version}",
        f"commit: {commit}",
        f"retention: {artifact_retention_days} days",
        "",
        "Download the artifacts from this workflow run's Artifacts section:",
    ]
    for platform in PLATFORMS:
        arch = seen[platform]
        lines.append(
            f"  - windwake-{platform}-{arch}-{version}-{commit}  ({platform} test artifact)"
        )
    lines.extend(
        [
            f"  - windwake-checksums-{version}-{commit}  (combined SHA256SUMS.txt)",
            "",
            "Verify a platform artifact after extracting it:",
            "  macOS/Linux:  shasum -a 256 -c SHA256SUMS.txt   (or sha256sum -c SHA256SUMS.txt)",
            "  Any platform: python scripts/check-ci-checksums.py <extracted-artifact-dir>",
            "  (script is in the repository at scripts/check-ci-checksums.py on this commit)",
            "",
            "To verify all platforms together, keep each extracted platform artifact in its",
            "own folder (so each platform keeps its own BUILD-INFO.txt/SHA256SUMS.txt),",
            "copy the deliverable files into one staging folder alongside this combined",
            "SHA256SUMS.txt, and run:",
            "  shasum -a 256 -c SHA256SUMS.txt   (macOS)",
            "  sha256sum -c SHA256SUMS.txt       (Linux/Git Bash on Windows)",
            "  python scripts/check-ci-checksums.py .",
            "",
            "These artifacts are test builds for the PR commit above. They are unsigned/",
            "development artifacts where applicable and are never published as releases.",
        ]
    )
    (checksums_dir / RETRIEVAL).write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")

    return {
        "out": str(out_dir),
        "platforms": sorted(metadata_by_platform),
        "checksums": str(checksums_dir / SUMS),
        "retrieval": str(checksums_dir / RETRIEVAL),
        "entries": len(combined),
    }


def _selftest() -> None:
    with tempfile.TemporaryDirectory(prefix="windwake-ci-artifacts-selftest-") as td:
        tmp = Path(td)
        commit = "a" * 40
        version = "0.0.1-pr.7.aaaaaaaaaaaa"
        staging = tmp / "staging"
        expected = [("macos", "arm64"), ("windows", "x64"), ("linux", "x64")]
        names = {
            "macos": "Windwake-0.0.1-pr.7.aaaaaaaaaaaa-arm64.dmg",
            "windows": "Windwake-0.0.1-pr.7.aaaaaaaaaaaa-windows-x64.zip",
            "linux": "Windwake-0.0.1-pr.7.aaaaaaaaaaaa-linux-x64.tar.gz",
        }
        for platform, _arch in expected:
            src = tmp / f"built-{platform}" / names[platform]
            src.parent.mkdir(parents=True)
            src.write_bytes(f"fake {platform} artifact\n".encode("utf-8"))
            stage_artifacts(
                platform=platform,
                arch=dict(expected)[platform],
                version=version,
                commit=commit,
                out_dir=staging / platform,
                files=[src],
                event="pull_request",
                ref=f"refs/pull/7/merge",
                repository="NullKindLabs/openfall",
                run_id="123",
                run_attempt="1",
                pr_number="7",
            )
            if not (staging / platform / SUMS).is_file():
                raise ArtifactError(f"selftest: {platform} checksums not written")
        out = tmp / "final"
        result = finalize_artifacts(
            staging_dir=staging,
            out_dir=out,
            version=version,
            commit=commit,
            expected=expected,
            event="pull_request",
            ref="refs/pull/7/merge",
            repository="NullKindLabs/openfall",
            run_id="123",
            run_attempt="1",
            pr_number="7",
        )
        if result["platforms"] != ["linux", "macos", "windows"] or result["entries"] != 3:
            raise ArtifactError(f"selftest: unexpected finalize result {result}")
        combined = (out / "checksums" / SUMS).read_text(encoding="utf-8").splitlines()
        if len(combined) != 3 or not any("  " + names["macos"] in line for line in combined):
            raise ArtifactError("selftest: combined checksums malformed")
        if not (out / "checksums" / RETRIEVAL).is_file():
            raise ArtifactError("selftest: retrieval instructions missing")
        # Combined manifest lists flat unique deliverable names; verify against extracted platform files.
        flat = tmp / "flat"
        flat.mkdir()
        for platform, name in names.items():
            shutil.copy2(staging / platform / name, flat / name)
        shutil.copy2(out / "checksums" / SUMS, flat / SUMS)
        import subprocess

        verified_proc = subprocess.run(
            [
                sys.executable,
                str(Path(__file__).resolve().with_name("check-ci-checksums.py")),
                str(flat),
            ],
            capture_output=True,
            text=True,
        )
        if verified_proc.returncode != 0:
            raise ArtifactError(
                f"selftest: combined checksum verifier failed: {verified_proc.stderr.strip()}"
            )
        flat_tamper = tmp / "flat-tamper"
        shutil.copytree(flat, flat_tamper)
        (flat_tamper / names["linux"]).write_bytes(b"tampered flat\n")
        tampered_proc = subprocess.run(
            [
                sys.executable,
                str(Path(__file__).resolve().with_name("check-ci-checksums.py")),
                str(flat_tamper),
            ],
            capture_output=True,
            text=True,
        )
        if tampered_proc.returncode == 0:
            raise ArtifactError("selftest: standalone checksum verifier accepted a tampered file")

        def expect_failure(label: str, func) -> None:
            try:
                func()
            except ArtifactError:
                return
            raise ArtifactError(f"selftest: expected failure but succeeded: {label}")

        expect_failure(
            "commit mismatch",
            lambda: finalize_artifacts(
                staging_dir=staging,
                out_dir=tmp / "bad-commit",
                version=version,
                commit="b" * 40,
                expected=expected,
            ),
        )
        expect_failure(
            "missing platform",
            lambda: finalize_artifacts(
                staging_dir=staging,
                out_dir=tmp / "bad-missing",
                version=version,
                commit=commit,
                expected=[("macos", "arm64"), ("windows", "x64")],
            ),
        )

        tampered = tmp / "tampered"
        shutil.copytree(staging, tampered)
        target = tampered / "linux" / names["linux"]
        target.write_bytes(b"tampered\n")
        expect_failure(
            "tampered deliverable",
            lambda: finalize_artifacts(
                staging_dir=tampered,
                out_dir=tmp / "bad-tampered",
                version=version,
                commit=commit,
                expected=expected,
            ),
        )

        unexpected = tmp / "unexpected"
        shutil.copytree(staging, unexpected)
        (unexpected / "windows" / "extra.exe").write_bytes(b"extra\n")
        expect_failure(
            "unlisted extra file",
            lambda: finalize_artifacts(
                staging_dir=unexpected,
                out_dir=tmp / "bad-extra",
                version=version,
                commit=commit,
                expected=expected,
            ),
        )

        traversal = tmp / "traversal"
        shutil.copytree(staging, traversal)
        sums = traversal / "macos" / SUMS
        sums.write_text(
            "0" * 64 + "  ../escape.bin\n", encoding="utf-8", newline="\n"
        )
        expect_failure(
            "path traversal checksum entry",
            lambda: finalize_artifacts(
                staging_dir=traversal,
                out_dir=tmp / "bad-traversal",
                version=version,
                commit=commit,
                expected=expected,
            ),
        )

        symlinked = tmp / "symlinked"
        shutil.copytree(staging, symlinked)
        (symlinked / "macos" / "link.dmg").symlink_to(names["macos"])
        expect_failure(
            "symlink file",
            lambda: finalize_artifacts(
                staging_dir=symlinked,
                out_dir=tmp / "bad-symlink",
                version=version,
                commit=commit,
                expected=expected,
            ),
        )

        reserved = tmp / "reserved-name"
        reserved.mkdir()
        source = reserved / SUMS
        source.write_bytes(b"not a valid deliverable name\n")
        expect_failure(
            "reserved deliverable name",
            lambda: stage_artifacts(
                platform="linux",
                arch="x64",
                version=version,
                commit=commit,
                out_dir=tmp / "bad-name",
                files=[source],
            ),
        )

    print("PASS ci test artifact stage/finalize checksum gating selftest")


def _parse_expected(values: list[str]) -> list[tuple[str, str]]:
    result: list[tuple[str, str]] = []
    for value in values:
        if ":" not in value:
            raise ArtifactError(f"expected platform:arch entry, got {value!r}")
        platform, arch = value.split(":", 1)
        result.append((platform, arch))
    return result


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    stage = sub.add_parser("stage", help="stage built deliverables with metadata and checksums")
    stage.add_argument("--platform", required=True, choices=PLATFORMS)
    stage.add_argument("--arch", required=True, choices=ARCHES)
    stage.add_argument("--version", required=True)
    stage.add_argument("--commit", required=True)
    stage.add_argument("--out", required=True, type=Path)
    stage.add_argument("--file", action="append", required=True, dest="files", type=Path)
    stage.add_argument("--event", default=os.environ.get("GITHUB_EVENT_NAME", "pull_request"))
    stage.add_argument(
        "--ref",
        default=os.environ.get("CI_EVENT_REF", os.environ.get("GITHUB_REF", "")),
    )
    stage.add_argument("--repository", default=os.environ.get("GITHUB_REPOSITORY", ""))
    stage.add_argument("--run-id", default=os.environ.get("GITHUB_RUN_ID", ""))
    stage.add_argument("--run-attempt", default=os.environ.get("GITHUB_RUN_ATTEMPT", ""))
    stage.add_argument("--pr-number", default=os.environ.get("CI_PR_NUMBER", ""))
    stage.add_argument("--input-version", default="")

    final = sub.add_parser("finalize", help="verify all platforms and assemble final artifacts")
    final.add_argument("--staging", required=True, type=Path)
    final.add_argument("--out", required=True, type=Path)
    final.add_argument("--version", required=True)
    final.add_argument("--commit", required=True)
    final.add_argument(
        "--expected",
        action="append",
        required=True,
        help="platform:arch (repeat for macos, windows, linux)",
    )
    final.add_argument("--event", default=os.environ.get("GITHUB_EVENT_NAME", "pull_request"))
    final.add_argument(
        "--ref",
        default=os.environ.get("CI_EVENT_REF", os.environ.get("GITHUB_REF", "")),
    )
    final.add_argument("--repository", default=os.environ.get("GITHUB_REPOSITORY", ""))
    final.add_argument("--run-id", default=os.environ.get("GITHUB_RUN_ID", ""))
    final.add_argument("--run-attempt", default=os.environ.get("GITHUB_RUN_ATTEMPT", ""))
    final.add_argument("--pr-number", default=os.environ.get("CI_PR_NUMBER", ""))
    final.add_argument("--retention-days", type=int, default=30)

    sub.add_parser("selftest", help="run offline stage/finalize verification")

    args = parser.parse_args(argv)
    try:
        if args.command == "stage":
            result = stage_artifacts(
                platform=args.platform,
                arch=args.arch,
                version=args.version,
                commit=args.commit,
                out_dir=args.out,
                files=args.files,
                event=args.event,
                ref=args.ref,
                repository=args.repository,
                run_id=args.run_id,
                run_attempt=args.run_attempt,
                pr_number=args.pr_number,
                input_version=args.input_version,
            )
            print(f"staged {args.platform}: {result['files']} -> {result['dir']}")
            print(f"checksums: {result['checksums']}")
            return 0
        if args.command == "finalize":
            if args.retention_days < 1:
                raise ArtifactError("--retention-days must be positive")
            result = finalize_artifacts(
                staging_dir=args.staging,
                out_dir=args.out,
                version=args.version,
                commit=args.commit,
                expected=_parse_expected(args.expected),
                event=args.event,
                ref=args.ref,
                repository=args.repository,
                run_id=args.run_id,
                run_attempt=args.run_attempt,
                pr_number=args.pr_number,
                artifact_retention_days=args.retention_days,
            )
            print(
                f"finalized {','.join(result['platforms'])} ({result['entries']} files) -> {result['out']}"
            )
            print(f"combined checksums: {result['checksums']}")
            return 0
        if args.command == "selftest":
            _selftest()
            return 0
    except ArtifactError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    parser.error("unknown command")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())
