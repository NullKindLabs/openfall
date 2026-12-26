#!/usr/bin/env python3
"""Validate Windwake GitHub Actions workflows and publishing guardrails.

Checks YAML syntax with PyYAML and enforces the CI contract:
  * PR CI runs on pull_request (plus manual test-only workflow_dispatch),
    never pull_request_target, tags, releases, main pushes or deployments.
  * Read-only permissions, no secrets, exact PR head SHA checkout.
  * Platform jobs (macOS Apple Silicon, Windows, Linux) run real checks/builds,
    upload staging artifacts only after success, and upload failure logs.
  * Final artifact delivery needs all three platform jobs and a passing
    aggregate gate, labels artifacts with platform/version/commit, and retains
    them long enough for owner testing.
  * Official release.yml keeps tag-only publishing (workflow_dispatch builds
    remain artifact-only and never publish).

Requires PyYAML (`pip install pyyaml`); run in CI and locally.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

try:
    import yaml
except ImportError as exc:  # pragma: no cover - exercised only without dependency
    print("error: PyYAML is required to validate workflow YAML (pip install pyyaml)", file=sys.stderr)
    raise SystemExit(2) from exc

ROOT = Path(__file__).resolve().parent.parent
CI_WORKFLOW = ROOT / ".github" / "workflows" / "ci.yml"
RELEASE_WORKFLOW = ROOT / ".github" / "workflows" / "release.yml"

FAILURES: list[str] = []
PASSES = 0


def check(condition: bool, message: str) -> None:
    global PASSES
    if condition:
        PASSES += 1
        print(f"PASS {message}")
    else:
        FAILURES.append(message)
        print(f"FAIL {message}", file=sys.stderr)


def fail(message: str) -> None:
    global FAILURES
    FAILURES.append(message)
    print(f"FAIL {message}", file=sys.stderr)


def load_workflow(path: Path) -> tuple[dict, str]:
    text = path.read_text(encoding="utf-8")
    try:
        data = yaml.safe_load(text)
    except yaml.YAMLError as exc:
        fail(f"{path.name} is not valid YAML: {exc}")
        return {}, text
    if not isinstance(data, dict):
        fail(f"{path.name} top-level YAML must be a mapping")
        return {}, text
    return data, text


def get_on(data: dict) -> object:
    # PyYAML (YAML 1.1) parses an unquoted `on` key as boolean True.
    if "on" in data:
        return data["on"]
    if True in data:
        return data[True]
    return None


def on_keys(on: object) -> set[str]:
    if isinstance(on, str):
        return {on}
    if isinstance(on, list):
        return {str(item) for item in on}
    if isinstance(on, dict):
        return {str(key) for key in on}
    return set()


def steps_of(job: dict) -> list[dict]:
    steps = job.get("steps")
    return [step for step in steps if isinstance(step, dict)] if isinstance(steps, list) else []


def step_text(step: dict) -> str:
    parts = [str(step.get("name", "")), str(step.get("run", "")), str(step.get("uses", ""))]
    with_block = step.get("with")
    if isinstance(with_block, dict):
        parts.extend(f"{k}={v}" for k, v in with_block.items())
    env_block = step.get("env")
    if isinstance(env_block, dict):
        parts.extend(f"{k}={v}" for k, v in env_block.items())
    return "\n".join(parts)


def job_text(job: dict) -> str:
    return "\n".join(step_text(step) for step in steps_of(job))


def find_step(steps: list[dict], needle: str) -> tuple[int, dict] | None:
    for index, step in enumerate(steps):
        if needle in step_text(step):
            return index, step
    return None


def check_permissions(data: dict, label: str) -> None:
    permissions = data.get("permissions")
    check(
        permissions == {"contents": "read"},
        f"{label}: top-level permissions are read-only contents: read (got {permissions!r})",
    )


def check_no_secret_or_publish_tokens(text: str, label: str) -> None:
    forbidden_patterns = {
        r"\bsecrets\s*\.": "secrets context",
        r"\bpull_request_target\b": "pull_request_target trigger",
        r"\bgithub\.token\b": "github.token",
        r"\bGH_TOKEN\b": "GH_TOKEN",
        r"\bgh\s+release\b": "gh release command",
        r"\bgh\s+pr\s+merge\b": "gh pr merge command",
        r"\bgit\s+push\b": "git push command",
        r"\bgit\s+tag\b": "git tag command",
        r"\bnpm\s+publish\b": "npm publish",
        r"\btwine\s+upload\b": "twine upload",
        r"\bwrangler\s+deploy\b": "wrangler deploy",
        r"\bworkflow_run\b": "workflow_run trigger",
    }
    for pattern, description in forbidden_patterns.items():
        if re.search(pattern, text):
            fail(f"{label}: forbidden token found ({description})")


def validate_ci() -> None:
    if not CI_WORKFLOW.is_file():
        fail("CI workflow .github/workflows/ci.yml is missing")
        return
    data, raw = load_workflow(CI_WORKFLOW)
    if not data:
        return

    triggers = on_keys(get_on(data))
    check(
        triggers == {"pull_request", "workflow_dispatch"},
        f"ci.yml triggers are pull_request and workflow_dispatch only (got {sorted(triggers)})",
    )
    check_permissions(data, "ci.yml")
    check_no_secret_or_publish_tokens(raw, "ci.yml")
    check("push:" not in raw, "ci.yml does not run on push (no main/tag updates)")

    jobs = data.get("jobs")
    if not isinstance(jobs, dict):
        fail("ci.yml jobs must be a mapping")
        return
    expected_jobs = {"meta", "macos", "windows", "linux", "deliver"}
    check(set(jobs) == expected_jobs, f"ci.yml has jobs {sorted(expected_jobs)} (got {sorted(jobs)})")
    if set(jobs) != expected_jobs:
        return

    for job_id, job in jobs.items():
        check(isinstance(job, dict), f"ci.yml job {job_id} is a mapping")
        if not isinstance(job, dict):
            continue
        job_permissions = job.get("permissions")
        check(
            job_permissions is None or job_permissions == {"contents": "read"},
            f"ci.yml job {job_id} has no write permissions",
        )
        check("environment" not in job, f"ci.yml job {job_id} does not use deployment environments")
        check(
            isinstance(job.get("timeout-minutes"), int) and job["timeout-minutes"] > 0,
            f"ci.yml job {job_id} sets a positive timeout-minutes",
        )

    meta = jobs["meta"]
    meta_text = job_text(meta)
    check("github.event.pull_request.head.sha" in meta_text, "meta job reads exact PR head SHA")
    check("github.event.pull_request.number" in meta_text, "meta job reads PR number")
    check("checkout_ref" in meta_text, "meta job exports checkout_ref")
    for output in ("commit", "version", "checkout_ref"):
        outputs = meta.get("outputs", {})
        check(
            isinstance(outputs, dict) and output in outputs,
            f"meta job exposes {output} output",
        )
    meta_run = "\n".join(
        str(step.get("run", "")) for step in steps_of(meta) if "run" in step
    )
    check('refs/pull/' in meta_run and '0.0.1-pr.' in meta_run, "meta job versions PR builds without tags")
    check('publish=false' not in meta_run, "meta job does not publish")

    job_runs_on = {
        "macos": r"^macos-26$",
        "windows": r"^windows-(latest|2025|2022)$",
        "linux": r"^ubuntu-(latest|24\.04|22\.04)$",
    }
    required_runs = {
        "macos": [
            "scripts/check-privacy.sh",
            "scripts/check-packaging-offline.sh",
            "scripts/check-capture-offline.sh",
            "scripts/check-voice-offline.sh",
            "scripts/check-readonly-offline.py",
            "swift run OpenfallChecks",
            "scripts/check-voice-session.sh",
            "scripts/build-speech-helper.sh",
            "scripts/build-app.sh",
            "scripts/build-dmg.sh",
            "hdiutil verify",
        ],
        "linux": [
            "scripts/check-privacy.sh",
            "scripts/check-packaging-offline.sh",
            "scripts/check-capture-offline.sh",
            "scripts/check-voice-offline.sh",
            "scripts/check-readonly-offline.py",
            "scripts/check-control-offline.py",
            "scripts/check-workflows-offline.py",
            "ci-test-artifacts.py selftest",
            "ci-check-workflows.py",
            "bash -n",
            "gir1.2-atspi-2.0",
            "libxcb-cursor0",
            "desktop/requirements-dev.txt",
            "dbus-run-session",
            "xvfb-run",
            "desktop/scripts/test.sh",
            "desktop/scripts/package-linux.sh",
            "desktop/scripts/verify-linux-package.sh",
        ],
        "windows": [
            "desktop/requirements-dev.txt",
            "desktop/requirements-windows.txt",
            "desktop/tests",
            "pytest",
            "package-windows.ps1",
            "check-ci-checksums.py",
        ],
    }
    ordered_markers = {
        "linux": [
            "desktop/requirements-dev.txt",
            "desktop/scripts/test.sh",
            "desktop/scripts/package-linux.sh",
            "desktop/scripts/verify-linux-package.sh",
        ],
        "windows": [
            "desktop/requirements-dev.txt",
            "desktop/tests",
            "package-windows.ps1",
            "check-ci-checksums.py",
        ],
        "macos": ["swift run OpenfallChecks", "scripts/build-app.sh", "scripts/build-dmg.sh"],
    }

    for platform in ("macos", "windows", "linux"):
        job = jobs[platform]
        check(
            isinstance(job, dict) and job.get("needs") == "meta",
            f"{platform} job needs meta",
        )
        runs_on = str(job.get("runs-on", ""))
        check(
            re.fullmatch(job_runs_on[platform], runs_on) is not None,
            f"{platform} job runs on supported label {runs_on!r}",
        )
        steps = steps_of(job)
        checkout = find_step(steps, "actions/checkout@")
        check(checkout is not None, f"{platform} job checks out the repository")
        if checkout is not None:
            _idx, checkout_step = checkout
            with_block = checkout_step.get("with", {})
            ref = str(with_block.get("ref", "")) if isinstance(with_block, dict) else ""
            check(
                ref.strip() == "${{ needs.meta.outputs.checkout_ref }}",
                f"{platform} job checks out exact PR head via meta checkout_ref (got {ref!r})",
            )
            check(
                str(with_block.get("persist-credentials", "")).lower() == "false",
                f"{platform} job checkout disables persisted credentials",
            )
        check(
            "ref: ${{ needs.meta.outputs.checkout_ref }}" in "\n".join(step_text(s) for s in steps)
            or any(
                isinstance(s.get("with"), dict)
                and str(s["with"].get("ref", "")).strip() == "${{ needs.meta.outputs.checkout_ref }}"
                for s in steps
            ),
            f"{platform} job uses exact checkout_ref",
        )
        text = job_text(job)
        for marker in required_runs[platform]:
            check(marker in text, f"{platform} job contains required command/step: {marker}")

        stage_step = None
        for index, step in enumerate(steps):
            run_text = str(step.get("run", ""))
            if (
                "ci-test-artifacts.py" in run_text
                and "stage" in run_text
                and "--platform" in run_text
                and platform in run_text
            ):
                stage_step = (index, step)
                break
        check(stage_step is not None, f"{platform} job stages its artifact with ci-test-artifacts.py")
        stage_index = stage_step[0] if stage_step is not None else -1
        if stage_step is not None:
            stage_text = step_text(stage_step[1])
            check(
                f'"--platform", "{platform}"' in stage_text
                or f"--platform {platform}" in stage_text,
                f"{platform} staging command explicitly targets platform {platform}",
            )
            for marker in ordered_markers[platform]:
                marker_index = next(
                    (
                        idx
                        for idx, step in enumerate(steps)
                        if marker in step_text(step)
                    ),
                    -1,
                )
                check(
                    0 <= marker_index < stage_index,
                    f"{platform} runs '{marker}' before staging its artifact",
                )

        staging_upload = None
        for index, step in enumerate(steps):
            if "actions/upload-artifact@" in step_text(step) and "staging-" in str(step.get("with", {}).get("name", "")):
                staging_upload = (index, step)
                break
        check(staging_upload is not None, f"{platform} job uploads a staging artifact")
        if staging_upload is not None:
            upload_index, step = staging_upload
            with_block = step.get("with", {}) if isinstance(step.get("with"), dict) else {}
            name = str(with_block.get("name", ""))
            check(
                f"staging-{platform}-" in name and "needs.meta.outputs.commit" in name,
                f"{platform} staging artifact is labeled with platform and commit ({name!r})",
            )
            check(
                str(with_block.get("path", "")).strip() == f".ci-artifacts/{platform}",
                f"{platform} staging upload points at .ci-artifacts/{platform}",
            )
            check(
                str(with_block.get("retention-days", "")).isdigit()
                and int(str(with_block.get("retention-days"))) >= 1,
                f"{platform} staging artifact retains for at least 1 day",
            )
            upload_if = str(step.get("if", "")).lower().strip()
            check(
                upload_if in ("", "success()", "${{ success() }}"),
                f"{platform} staging upload runs only on success (if={upload_if!r})",
            )
            check(
                stage_index >= 0 and upload_index > stage_index,
                f"{platform} staging upload happens after staging build",
            )

        failure_upload = None
        for index, step in enumerate(steps):
            with_block = step.get("with", {}) if isinstance(step.get("with"), dict) else {}
            name = str(with_block.get("name", ""))
            if "actions/upload-artifact@" in step_text(step) and "failure" in name:
                failure_upload = (index, step)
                break
        check(failure_upload is not None, f"{platform} job uploads failure logs")
        if failure_upload is not None:
            _index, step = failure_upload
            with_block = step.get("with", {}) if isinstance(step.get("with"), dict) else {}
            retention = str(with_block.get("retention-days", ""))
            check(
                "failure()" in str(step.get("if", "")),
                f"{platform} failure log upload runs on failure()",
            )
            check(
                "needs.meta.outputs.commit" in str(with_block.get("name", ""))
                and platform in str(with_block.get("name", "")),
                f"{platform} failure log artifact is labeled with platform and commit",
            )
            check(
                ".ci-logs" in str(with_block.get("path", "")),
                f"{platform} failure log upload collects .ci-logs",
            )
            check(
                str(with_block.get("include-hidden-files", "")).lower() == "true",
                f"{platform} failure log upload includes hidden .ci-logs files",
            )
            check(
                retention.isdigit() and 1 <= int(retention) <= 14,
                f"{platform} failure log retention is 1-14 days (got {retention!r})",
            )

    linux_text = job_text(jobs["linux"])
    check(
        "AT_SPI_BUS_ADDRESS=" not in linux_text and "WINDWAKE_TEST_REAL_LINUX=1" not in linux_text,
        "linux job leaves AT-SPI bus discovery intact (no stale bus address override or unused flag)",
    )
    check(
        "desktop/scripts/test.sh" in linux_text,
        "linux job runs the canonical desktop/scripts/test.sh test entry point",
    )

    deliver = jobs["deliver"]
    needs = deliver.get("needs")
    check(
        isinstance(needs, list) and set(needs) == {"meta", "macos", "windows", "linux"},
        f"deliver job needs meta + all three platforms (got {needs!r})",
    )
    deliver_if = " ".join(str(deliver.get("if", "")).split())
    check("always()" in deliver_if, "deliver job explicitly gates with always()")
    for dependency in ("meta", "macos", "windows", "linux"):
        check(
            f"needs.{dependency}.result == 'success'" in deliver_if,
            f"deliver job requires needs.{dependency}.result == 'success'",
        )
    dsteps = steps_of(deliver)
    dtext = job_text(deliver)
    check(
        any(
            "actions/checkout@" in step_text(step)
            and isinstance(step.get("with"), dict)
            and str(step["with"].get("ref", "")).strip() == "${{ needs.meta.outputs.checkout_ref }}"
            and str(step["with"].get("persist-credentials", "")).lower() == "false"
            for step in dsteps
        ),
        "deliver job checks out exact PR head for packaging scripts",
    )
    for platform in ("macos", "windows", "linux"):
        download_ok = any(
            "actions/download-artifact@" in step_text(step)
            and isinstance(step.get("with"), dict)
            and f"staging-{platform}-" in str(step["with"].get("name", ""))
            and "needs.meta.outputs.commit" in str(step["with"].get("name", ""))
            for step in dsteps
        )
        check(download_ok, f"deliver job downloads staging-{platform} for exact commit")

    finalize_step = find_step(dsteps, "ci-test-artifacts.py finalize")
    check(finalize_step is not None, "deliver job verifies/finalizes all platform artifacts")
    finalize_index = finalize_step[0] if finalize_step is not None else -1
    if finalize_step is not None:
        finalize_text = step_text(finalize_step[1])
        for expected in ("macos:arm64", "windows:x64", "linux:x64"):
            check(expected in finalize_text, f"finalize checks expected platform:arch {expected}")
        check("needs.meta.outputs.commit" in finalize_text, "finalize checks exact commit SHA")

    final_uploads: dict[str, tuple[int, dict]] = {}
    for index, step in enumerate(dsteps):
        if "actions/upload-artifact@" not in step_text(step):
            continue
        with_block = step.get("with", {}) if isinstance(step.get("with"), dict) else {}
        name = str(with_block.get("name", ""))
        if name.startswith("windwake-"):
            final_uploads[name] = (index, step)

    expected_upload_prefixes = {
        "macos": "windwake-macos-arm64-",
        "windows": "windwake-windows-x64-",
        "linux": "windwake-linux-x64-",
        "checksums": "windwake-checksums-",
    }
    for key, prefix in expected_upload_prefixes.items():
        matches = [items for name, items in final_uploads.items() if name.startswith(prefix)]
        check(len(matches) == 1, f"deliver uploads exactly one final {key} test artifact")
        if not matches:
            continue
        index, step = matches[0]
        with_block = step.get("with", {}) if isinstance(step.get("with"), dict) else {}
        name = str(with_block.get("name", ""))
        check(
            "needs.meta.outputs.commit" in name and "needs.meta.outputs.version" in name,
            f"final {key} artifact name includes version and full commit ({name!r})",
        )
        retention = str(with_block.get("retention-days", ""))
        check(
            retention.isdigit() and int(retention) >= 30,
            f"final {key} artifact retention is at least 30 days (got {retention!r})",
        )
        check(
            str(with_block.get("if-no-files-found", "")) == "error",
            f"final {key} upload fails if files are missing",
        )
        upload_if = str(step.get("if", "")).lower().strip()
        check(
            upload_if in ("", "success()", "${{ success() }}"),
            f"final {key} upload runs on success after checks (if={upload_if!r})",
        )
        check(
            finalize_index >= 0 and index > finalize_index,
            f"final {key} upload happens after finalize verification",
        )
        if key == "checksums":
            check(
                str(with_block.get("path", "")).strip() == "final/checksums",
                "checksums artifact upload points at final/checksums",
            )
        else:
            check(
                str(with_block.get("path", "")).strip() == f"final/{key}",
                f"final {key} artifact upload points at final/{key}",
            )

    summary_ok = any(
        "GITHUB_STEP_SUMMARY" in str(step.get("run", "")) for step in dsteps
    )
    check(summary_ok, "deliver job writes artifact retrieval summary to GITHUB_STEP_SUMMARY")
    check("SHA256SUMS.txt" in dtext, "deliver job prints checksums for retrieval")
    check("RETRIEVAL.txt" in dtext or "RETRIEVAL.txt" in raw, "ci.yml documents retrieval file/instructions")


def validate_release() -> None:
    if not RELEASE_WORKFLOW.is_file():
        fail("release workflow .github/workflows/release.yml is missing")
        return
    data, raw = load_workflow(RELEASE_WORKFLOW)
    if not data:
        return
    on = get_on(data)
    triggers = on_keys(on)
    check("push" in triggers, "release.yml keeps push trigger for tags")
    check("workflow_dispatch" in triggers, "release.yml keeps manual dispatch artifact build")
    check("pull_request" not in triggers, "release.yml is not triggered by pull_request")
    check("pull_request_target" not in raw, "release.yml does not use pull_request_target")
    if isinstance(on, dict):
        push = on.get("push")
        tags = push.get("tags") if isinstance(push, dict) else None
        check(tags == ["v*"], f"release.yml publishes from v* tags only (got {tags!r})")
    else:
        fail("release.yml triggers must be a mapping")
    check_permissions(data, "release.yml")
    jobs = data.get("jobs")
    if not isinstance(jobs, dict):
        fail("release.yml jobs must be a mapping")
        return
    meta = jobs.get("meta")
    publish = jobs.get("publish")
    check(isinstance(meta, dict) and isinstance(publish, dict), "release.yml keeps meta and publish jobs")
    if not isinstance(meta, dict) or not isinstance(publish, dict):
        return
    meta_run = "\n".join(str(step.get("run", "")) for step in steps_of(meta) if "run" in step)
    check(
        'if [ "$EVENT_NAME" = "push" ] && [ "$REF_TYPE" = "tag" ]' in meta_run
        and "publish=true" in meta_run
        and "publish=false" in meta_run,
        "release.yml only marks publish=true for tag push events",
    )
    publish_if = " ".join(str(publish.get("if", "")).split())
    check(
        "needs.meta.outputs.publish == 'true'" in publish_if,
        f"release.yml publish job is gated on tag-only publish output (got {publish_if!r})",
    )
    check(
        publish.get("permissions") == {"contents": "write"},
        "release.yml publish job has contents: write only for official releases",
    )
    publish_text = job_text(publish)
    check("gh release create" in publish_text, "release.yml tags create GitHub release in publish job")
    check("workflow_dispatch" not in publish_if, "release.yml manual dispatch never publishes")
    check("gh release create" not in job_text(meta), "release.yml meta job does not publish")
    # Ensure no other job can publish.
    for job_id, job in jobs.items():
        if job_id == "publish" or not isinstance(job, dict):
            continue
        if "gh release create" in job_text(job):
            fail(f"release.yml non-publish job {job_id} must not create releases")


def main() -> int:
    validate_ci()
    validate_release()
    if FAILURES:
        print(f"\n{len(FAILURES)} workflow guardrail check(s) failed", file=sys.stderr)
        return 1
    print(f"\nPASS workflow syntax and guardrail checks ({PASSES} assertions)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
