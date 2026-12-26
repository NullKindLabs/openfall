#!/usr/bin/env python3
"""Linux-safe CI audit for v0.0.5 test-suite wiring and standalone swiftc source lists.

Fails if a new core/speech/status/UI regression suite is not wired into the
appropriate runner, if a standalone swiftc source list is missing required
production or test sources, or if .github/workflows/ci.yml stops running the
required offline checks or starts using privileged/secrets-bearing features.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
failures: list[str] = []
checks = 0


def check(condition: bool, label: str) -> None:
    global checks
    checks += 1
    if not condition:
        failures.append(label)


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def main() -> int:
    ci = read(".github/workflows/ci.yml")
    main_swift = read("Tests/OpenfallCoreTests/main.swift")
    voice_script = read("scripts/check-voice-session.sh")
    ui_script = read("scripts/check-v005-ui.sh")

    # 1. Core OpenfallChecks runner wires every `*Tests` type, including the
    #    v0.0.5 consent, capture, transport and agent suites.
    declared_tests: set[str] = set()
    for path in sorted((ROOT / "Tests/OpenfallCoreTests").glob("*.swift")):
        for name in re.findall(
            r"(?m)^\s*(?:final\s+)?(?:struct|class|actor)\s+([A-Za-z0-9_]*Tests)\b",
            path.read_text(encoding="utf-8"),
        ):
            declared_tests.add(name)
    check(bool(declared_tests), "found core test suites under Tests/OpenfallCoreTests")
    for name in sorted(declared_tests):
        check(
            re.search(rf"\b{re.escape(name)}\s*\(", main_swift) is not None,
            f"Tests/OpenfallCoreTests/main.swift registers {name}",
        )
    for suite in (
        "AgentTests",
        "TransportTests",
        "VisualConsentSessionTests",
        "ScreenCaptureTests",
        "PrivacyTests",
        "ProviderTests",
        "ChatGPTTests",
    ):
        check(suite in declared_tests, f"Tests/OpenfallCoreTests declares {suite}")
        check(
            re.search(rf"\b{re.escape(suite)}\s*\(", main_swift) is not None,
            f"Tests/OpenfallCoreTests/main.swift runs {suite}",
        )
    check(
        "try VisualConsentSessionTests().all()" in main_swift,
        "v0.0.5 VisualConsentSessionTests().all() is wired into OpenfallChecks",
    )

    # 2. Standalone swiftc source lists for voice suites in check-voice-session.sh.
    for path in sorted((ROOT / "Tests/SpeechTests").glob("*.swift")):
        check(
            path.name in voice_script,
            f"scripts/check-voice-session.sh compiles {path.relative_to(ROOT).as_posix()}",
        )
    for rel in (
        "Sources/OpenfallCore/SpeechSegmenter.swift",
        "Sources/Openfall/LocalSpeech.swift",
        "Sources/Openfall/SpeechModelDiscovery.swift",
        "Sources/Openfall/StatusPresentation.swift",
        "Sources/Openfall/VoiceSession.swift",
        "Tests/SpeechTests/VoiceIncrementalTestSupport.swift",
        "Tests/SpeechTests/VoiceIncrementalTests.swift",
        "Tests/SpeechTests/VoiceFallbackTests.swift",
        "Tests/SpeechTests/WindwakeSpeechTests.swift",
    ):
        check(rel in voice_script, f"check-voice-session.sh source list includes {rel}")
    check(
        re.search(r"swift_sources=\([\s\S]*?WindwakeSpeechTests\.swift", voice_script) is not None
        and "VoiceIncrementalTests.swift" in voice_script
        and "VoiceFallbackTests.swift" in voice_script
        and re.search(
            r"swift_sources\+=\([\s\S]*?StatusPresentation\.swift[\s\S]*?VoiceSession\.swift"
            r"[\s\S]*?SpeechSegmenter\.swift[\s\S]*?VoiceIncrementalTestSupport\.swift",
            voice_script,
        )
        is not None,
        "check-voice-session.sh keeps the Darwin voice closure complete",
    )
    check(
        re.search(
            r"swiftc[^\n]*-o \"\$incremental_bin\"[\s\S]*?SpeechSegmenter\.swift"
            r"[\s\S]*?VoiceIncrementalTestSupport\.swift[\s\S]*?VoiceIncrementalTests\.swift",
            voice_script,
        )
        is not None,
        "check-voice-session.sh incremental swiftc invocation includes segmenter, support and tests",
    )
    check(
        re.search(
            r"swiftc[^\n]*-o \"\$fallback_bin\"[\s\S]*?SpeechModelDiscovery\.swift"
            r"[\s\S]*?LocalSpeech\.swift[\s\S]*?VoiceFallbackTests\.swift",
            voice_script,
        )
        is not None,
        "check-voice-session.sh fallback swiftc invocation includes discovery, local speech and tests",
    )

    # 3. Standalone swiftc source lists for status/UI suites in check-v005-ui.sh.
    for directory in ("Tests/StatusTests", "Tests/UITests"):
        test_files = sorted((ROOT / directory).glob("*.swift"))
        check(bool(test_files), f"found Swift test files under {directory}")
        for path in test_files:
            check(
                path.name in ui_script,
                f"scripts/check-v005-ui.sh compiles {path.relative_to(ROOT).as_posix()}",
            )
    check(
        ui_script.count("Sources/Openfall/StatusPresentation.swift") >= 3,
        "check-v005-ui.sh compiles StatusPresentation.swift with each status/UI test binary",
    )
    for rel in (
        "Sources/Openfall/StatusPresentation.swift",
        "Sources/Openfall/AppModel.swift",
        "Sources/Openfall/QuickBar.swift",
        "Sources/Openfall/HomeWindow.swift",
        "Sources/Openfall/Panel.swift",
        "Sources/Openfall/SettingsPages.swift",
    ):
        check(rel in ui_script, f"check-v005-ui.sh parse sweep includes {rel}")

    # 4. Offline capture/consent regression runner exists and is invoked by CI.
    check((ROOT / "scripts/check-capture-offline.sh").is_file(), "check-capture-offline.sh exists")
    check((ROOT / "scripts/check-capture-offline.py").is_file(), "check-capture-offline.py exists")

    # 5. Workflow wiring: exact PR head, required checks, verification and upload.
    for trigger in ("pull_request:", "push:", "branches: [main]", "workflow_dispatch:"):
        check(trigger in ci, f"ci.yml preserves trigger {trigger!r}")
    check(ci.count("ref: ${{ github.event.pull_request.head.sha || github.sha }}") >= 2, (
        "ci.yml checks out the exact PR head SHA in both jobs"
    ))
    check(ci.count("git rev-parse HEAD") >= 3, (
        "ci.yml verifies the checked-out HEAD before checks and before packaging"
    ))
    check(ci.count("persist-credentials: false") >= 2, "ci.yml disables persisted checkout credentials")

    for command in (
        "./scripts/check-privacy.sh",
        "swift run OpenfallChecks",
        "./scripts/check-voice-session.sh",
        "./scripts/check-voice-offline.sh",
        "./scripts/check-capture-offline.sh",
        "./scripts/check-v005-ui.sh",
        "./scripts/check-packaging-offline.sh",
        "./scripts/check-speech-bundle-smoke.sh --self-test",
        "./scripts/check-speech-bundle-smoke.sh --bundle",
        "./scripts/build-app.sh",
        "./scripts/build-dmg.sh",
        "python3 scripts/ci/verify-build-artifacts.py",
        "python3 scripts/ci/verify-build-artifacts.py --self-test",
        "python3 scripts/ci/audit-v005-ci.py",
        "actions/upload-artifact@v4",
        "dist/Windwake-0.0.5-testing-arm64.dmg",
        "dist/SHA256SUMS.txt",
        "dist/BUILD-METADATA.json",
        "shasum -a 256 -c SHA256SUMS.txt",
        "hdiutil verify",
    ):
        check(command in ci, f"ci.yml runs/includes {command!r}")
    check("--require-parakeet" in ci, "ci.yml enforces --require-parakeet")
    check('--commit "$EXPECTED_SHA"' in ci, "ci.yml passes the expected commit to artifact verification")

    # 6. Security invariants for this unmerged testing PR workflow.
    check("pull_request_target" not in ci, "ci.yml does not use privileged pull_request_target")
    check("secrets." not in ci, "ci.yml does not reference repository secrets")
    check("contents: read" in ci, "ci.yml keeps read-only contents permission")
    check("contents: write" not in ci, "ci.yml has no contents write permission")
    check("id-token:" not in ci, "ci.yml does not request OIDC/id-token")
    check("environment:" not in ci, "ci.yml does not use deployment environments")
    check("gh release" not in ci and "release create" not in ci, "ci.yml never publishes a release")
    for forbidden_event in ("release:", "issues:", "issue_comment:", "repository_dispatch:"):
        check(forbidden_event not in ci, f"ci.yml does not run on privileged event {forbidden_event}")

    if failures:
        for failure in failures:
            print(f"FAIL {failure}", file=sys.stderr)
        print(f"FAIL v005 CI wiring/source audit ({len(failures)} failed)", file=sys.stderr)
        return 1
    print(
        f"PASS v005 CI wiring and standalone swiftc source lists "
        f"({checks} checks, {len(declared_tests)} core test suites)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
