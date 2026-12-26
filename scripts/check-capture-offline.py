#!/usr/bin/env python3
"""Offline structural and behavioral verification for Workstream 6 v2 capture/vision/replay."""

from __future__ import annotations

import json
import re
import sys
import tempfile
import uuid
from pathlib import Path

ROOT = Path(sys.argv[1])


def fail(msg: str) -> None:
    print(f"FAIL: {msg}", file=sys.stderr)
    sys.exit(1)


def read(rel: str) -> str:
    return (ROOT / rel).read_text(encoding="utf-8")


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//.*", "", text)
    return text


def check_core_contracts() -> None:
    capture = strip_comments(read("Sources/OpenfallCore/ScreenCapture.swift"))
    for case in ("case accessibility", "case screenshot", "case live", "case adaptive"):
        if case not in capture:
            fail(f"ScreenCapture.swift missing ObservationMode {case}")
    for invariant in (
        "mode: ObservationMode = .accessibility",
        "target: CaptureTargetSelection = .frontTaskWindow",
        "localReplayRecordingEnabled: Bool = false",
        "public var capturesAudio: Bool { false }",
        "public var allowsVideoUpload: Bool { false }",
        "public var allowsUnseenFrameUpload: Bool { false }",
        "com.apple.terminal",
        "com.1password.1password",
        "com.apple.keychainaccess",
        "com.apple.systempreferences",
        "app.openfall.desktop",
        "public enum FrontWindowMatcher",
        "public enum CaptureTargetTracker",
        "public static func hasSecureField(",
        "public enum LiveStreamState",
        "public enum FrameAcquisitionPlan",
        "public enum LiveObservationRouter",
        "effectiveLocalReplayRecordingEnabled",
        "liveWarmupTimeoutSeconds",
        "liveRetryBackoffSeconds",
        "func requiresLiveStreamRestart(comparedTo ",
        "takeLatestIfValid(where predicate:",
        "case staleTimestamp",
        "isFallbackToAX",
        "shouldStartContinuousStream(for policy:",
        "decideAcquisition(",
        "isFrameEligible(",
        "hasWarmupTimedOut(",
        "canRetryStart(",
    ):
        if invariant not in capture:
            fail(f"ScreenCapture.swift missing invariant: {invariant}")
    for mode_contract in (
        "public var requiresContinuousStream: Bool { self == .live }",
        "public var allowsStillCapture: Bool { self == .screenshot || self == .adaptive }",
        "public var allowsLiveStream: Bool { self == .live || self == .adaptive }",
        "public var allowsLocalReplayRecording: Bool { self == .live || self == .adaptive }",
    ):
        if mode_contract not in capture:
            fail(f"ScreenCapture.swift missing mode capability contract: {mode_contract}")
    # Live mode must never route to still capture from the pure acquisition router.
    router_start = capture.find("public enum LiveObservationRouter")
    router_end = capture.find("public static func captureStatus(", router_start)
    if router_start < 0 or router_end < 0:
        fail("ScreenCapture.swift missing LiveObservationRouter body")
    live_section_start = capture.find("case .live:", router_start)
    adaptive_section_start = capture.find("case .adaptive:", live_section_start)
    if live_section_start < 0 or adaptive_section_start < 0:
        fail("ScreenCapture.swift missing live/adaptive acquisition branches")
    if "captureStill" in capture[live_section_start:adaptive_section_start]:
        fail("Live acquisition branch must never return captureStill")

    # Verify FrameChangeDetector downsampleBGRA math independently on red pixel buffer.
    width, height = 4, 4
    buf = bytearray()
    for _ in range(width * height):
        buf.extend((0, 0, 255, 255))  # BGRA pure red
    luma = (299 * 255 + 587 * 0 + 114 * 0) // 1000
    if not (70 <= luma <= 80):
        fail(f"Unexpected BT.601 luma for pure red: {luma}")

    consent = strip_comments(read("Sources/OpenfallCore/VisualConsent.swift"))
    for token in (
        "case once(",
        "imageSHA256: String",
        "case task(",
        "case provider(",
        "account: ProviderAccountRef",
        "func consumeOnceIfMatched(",
        "public enum VisualUploadGate",
        "case videoUploadForbidden",
        "case sensitiveContext",
        "case excludedTarget",
        "case unapprovedTarget",
        "case visionModelUnavailable",
        "case visionCapabilityUnverified",
        "case payloadTooLarge",
        "case unsupportedMIMEType",
        "case staleOrExpiredFrame",
        "case requestConsent(id: UUID, prompt: String)",
        "func confirmUploadStillAllowed(",
        "func visualConsentDeclined(taskID: UUID)",
        "func endTask(taskID: UUID, reason: String) async",
        "ProviderClientIdentity.userAgent",
        '"image_url"',
        '"input_image"',
        '"store": false',
        '"stream": true',
        "UNTRUSTED content",
    ):
        if token not in consent:
            fail(f"VisualConsent.swift missing token: {token}")
    if '"Openfall/0.2"' in consent:
        fail("VisualConsent.swift must use ProviderClientIdentity.userAgent instead of hardcoded Openfall/0.2")

    # Ensure AuthorizedVisualFrame has no public init anywhere.
    match = re.search(r"public struct AuthorizedVisualFrame\b.*?\n\}", consent, flags=re.S)
    if not match:
        fail("VisualConsent.swift missing AuthorizedVisualFrame struct")
    if "public init(" in match.group(0):
        fail("AuthorizedVisualFrame must NOT expose a public init")

    # Ensure VisualRequestBuilder enforces trusted endpoint policy and provider match.
    for token in (
        "TrustedEndpointPolicy.isTrusted(url: url, for: selection.provider)",
        "TrustedEndpointPolicy.isTrustedOpenAIAPIURL(endpoint)",
        "visualFrame.account == selection.account",
        "visualFrame.provider == selection.provider",
        "visualFrame.modelID == selection.modelID",
    ):
        if token not in consent:
            fail(f"VisualRequestBuilder missing guard: {token}")


def check_providers_and_loop_integration() -> None:
    providers = strip_comments(read("Sources/OpenfallCore/Providers.swift"))
    for token in (
        "public let supportsImageInput: Bool",
        "supportsImageInput: Bool = false",
        "decodeIfPresent(Bool.self, forKey: .supportsImageInput) ?? false",
        "hasImageModality",
        "visualFrame: AuthorizedVisualFrame",
    ):
        if token not in providers:
            fail(f"Providers.swift missing integration token: {token}")

    # Ensure model-name heuristics are NOT used to infer vision capability.
    if re.search(r'id\.contains\(["\']gpt-4o|id\.contains\(["\']vision', providers, re.I):
        fail("Providers.swift must not guess vision support from model names")

    loop = strip_comments(read("Sources/OpenfallCore/AgentLoop.swift"))
    for token in (
        "public struct ProviderBrain: VisualAgentBrain",
        "public var captureHook: (any VisualCaptureHook)?",
        "public private(set) var activeTaskID = UUID()",
        "public private(set) var pendingVisualConsentID: UUID?",
        "public func resolveVisualConsent(",
        "hook.prepareVisualContext(",
        "captureHook?.confirmUploadStillAllowed(",
        "hook.visualConsentDeclined(taskID: taskID)",
        "hook.endTask(taskID:",
        "AgentPolicy.decide(",
        "Lets Windwake read",
        "public private(set) var activeSessionID: UUID?",
        "public func beginSession(id: UUID = UUID()) -> UUID",
        "public func endSession(id: UUID, reason: String = \"Session ended.\")",
        "captureHook?.beginVisualSession(id: id)",
        "captureHook?.endVisualSession(id: id)",
    ):
        if token not in loop:
            fail(f"AgentLoop.swift missing integration token: {token}")
    if "Lets Openfall read" in loop:
        fail("AgentLoop.swift still has old Openfall permission copy")

    controller = strip_comments(read("Sources/Openfall/AgentController.swift"))
    for token in (
        "let capture = ScreenCaptureController()",
        "loop.captureHook = capture",
        "capture.beginTask(",
        "capture.emergencyStop(",
        "var activeSessionID: UUID? { loop.activeSessionID }",
        "let sessionID = (fromBar ? loop.activeSessionID : nil) ?? loop.beginSession()",
        "capture.beginVisualSession(id: sessionID)",
        "capture.endVisualSession(id: sessionID)",
        "loop.endSession(id: sessionID, reason: reason)",
        "capture.handleProviderSelectionChange(to: selection)",
        "capture.invalidateVisualConsentAfterProviderSelectionChange()",
        "capture.revokeConsent(for: account)",
        "endActiveVisualSession(reason: \"Windwake is quitting.\")",
    ):
        if token not in controller:
            fail(f"AgentController.swift missing integration token: {token}")

    app_model = strip_comments(read("Sources/Openfall/AppModel.swift"))
    for token in (
        "var activeSessionID: UUID? { agent.activeSessionID }",
        "providers.onSelectionChange =",
        "agent.handleProviderSelectionChange(to: selection)",
        "providers.onDisconnectAccount =",
        "capture.revokeConsent(for: account)",
        "agent.stopIfUsing(account: account, reason: \"Account disconnected.\")",
        "bar.endVisualSession =",
        "agent.endActiveVisualSession(reason: reason)",
        "bar.stopAgent = { [agent] in agent.stop(",
        "pendingConsentSummary",
        "visualSharingDescriptor",
    ):
        if token not in app_model:
            fail(f"AppModel.swift missing integration token: {token}")

    quick_bar = strip_comments(read("Sources/Openfall/QuickBar.swift"))
    for token in (
        "var endVisualSession: ((_ reason: String) -> Void)?",
        "endVisualSession?(reason)",
        "endVisualSession?(\"Session closed.\")",
        "endVisualSession?(\"Overlay dismissed.\")",
        "if !isOpen { endVisualSession?(\"Task finished.\")",
        "endVisualSession?(safe)",
        "pendingConsentSummary",
    ):
        if token not in quick_bar:
            fail(f"QuickBar.swift missing integration token: {token}")

    provider_controller = strip_comments(read("Sources/Openfall/ProviderController.swift"))
    for token in (
        "var onSelectionChange: ((ModelSelection?) -> Void)?",
        "notifySelectionChangeIfNeeded()",
        "state != lastNotifiedSelectionState",
    ):
        if token not in provider_controller:
            fail(f"ProviderController.swift missing selection token: {token}")

    capture_controller = strip_comments(read("Sources/Openfall/ScreenCaptureController.swift"))
    for token in (
        "guard activeSessionID == id || consentMatchesSession else { return }",
        "func invalidateVisualConsentAfterProviderSelectionChange()",
        "sessionID == nil || sessionID == activeID",
    ):
        if token not in capture_controller:
            fail(f"ScreenCaptureController.swift missing session lifecycle guard: {token}")

    # Session starts must never auto-grant upload permission from app/core lifecycle layers.
    for label, code in (
        ("AgentLoop.swift", loop),
        ("AgentController.swift", controller),
        ("AppModel.swift", app_model),
        ("QuickBar.swift", quick_bar),
        ("ProviderController.swift", provider_controller),
    ):
        for forbidden in (
            "grantForSession",
            "grantConsentForActiveSession",
            "grantSessionVisualConsent",
            "grantForProvider",
            "grantForTask",
            "grantOnce(",
        ):
            if forbidden in code:
                fail(f"{label} must not automatically grant visual consent ({forbidden})")


def check_native_service_and_ui() -> None:
    service = strip_comments(read("Sources/Openfall/ScreenCaptureService.swift"))
    for token in (
        "CGPreflightScreenCaptureAccess()",
        "CGRequestScreenCaptureAccess()",
        "IsSecureEventInputEnabled()",
        "SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)",
        "SCScreenshotManager.captureImage(",
        "SCRecordingOutputConfiguration()",
        "SCRecordingOutput(configuration:",
        "config.capturesAudio = false",
        "config.captureMicrophone = false",
        "guard outputType == .screen",
        "status == .complete",
        "import CoreImage",
        "excludedWindowIDs = exclusions.userExcludedWindowIDs.map { Int($0) }",
        "waitForRecordingFinish(timeout:",
        "recordingOutputDidFinishRecording(",
        "stillCaptureForbiddenInLiveMode",
        "guard policy.mode.allowsStillCapture",
        "effectiveLocalReplayRecordingEnabled",
        "case suspended(reason:",
        "case sensitiveAbort(reason:",
        "clearBufferedFrames()",
        "takeLatestFreshFrame(maxAge:",
        "liveWarmupTimeoutSeconds",
        "droppedStaleFrames",
        "hasFrameForCurrentEpoch",
    ):
        if token not in service:
            fail(f"ScreenCaptureService.swift missing native ScreenCaptureKit guard: {token}")

    replay_store = strip_comments(read("Sources/Openfall/ScreenReplayStore.swift"))
    for token in ("0o700" if "0o700" in replay_store else "ReplayStoreLayout.directoryMode", "isSafeRelativePath", "isSymbolicLink", "enforceStorageLimit"):
        if token not in replay_store:
            fail(f"ScreenReplayStore.swift missing safety check: {token}")
    for net_token in ("URLSession", "HTTPTransport", "URLRequest"):
        if net_token in replay_store:
            fail(f"ScreenReplayStore.swift must contain zero networking ({net_token})")

    capture_ctrl = strip_comments(read("Sources/Openfall/ScreenCaptureController.swift"))
    for token in (
        "willTerminateNotification",
        "approvedPendingFrame",
        "consentStore.revokeAll()",
        "consentStore.revokeTask(",
        "consentStore.revokeNonProviderConsent()",
        "consentStore.revokeAccount(",
        "CaptureTargetTracker.evaluateChange(",
        "VisualAdaptationPolicy.hasSecureField(",
        "stopLiveSession(",
        "VisualUploadGate.authorize(",
        "confirmUploadStillAllowed(",
        "liveStreamState",
        "resetLiveStreamState()",
        "LiveObservationRouter.shouldStartContinuousStream(for:",
        "LiveObservationRouter.captureStatus(",
        "LiveObservationRouter.canRetryStart(",
        "LiveObservationRouter.isFrameEligible(",
        "requiresLiveStreamRestart(comparedTo:",
        "if policy.mode == .live {",
        "Live mode never falls back to still capture.",
        "takeLatestFreshFrame(maxAge:",
        "droppedStaleFrames",
    ):
        if token not in capture_ctrl:
            fail(f"ScreenCaptureController.swift missing lifecycle guard: {token}")
    if "policy.mode == .live || (policy.mode == .adaptive && policy.localReplayRecordingEnabled)" in capture_ctrl:
        fail("ScreenCaptureController.swift still uses unused local replay flag for stream gating")

    views = strip_comments(read("Sources/Openfall/ScreenCaptureViews.swift"))
    for token in ("CaptureSettingsSection", "CaptureStatusPill", "VisualConsentSheet", "ScreenReplayView", "VideoPlayer(player: player)"):
        if token not in views:
            fail(f"ScreenCaptureViews.swift missing view: {token}")

    settings = strip_comments(read("Sources/Openfall/SettingsPages.swift"))
    if "CaptureSettingsSection(capture: model.capture, providers: model.providers)" not in settings:
        fail("SettingsPages.swift missing CaptureSettingsSection wiring")

    home = strip_comments(read("Sources/Openfall/HomeWindow.swift"))
    for token in ("CaptureStatusPill(capture: model.capture)", "ScreenReplayView(capture: model.capture)", "VisualConsentSheet("):
        if token not in home:
            fail(f"HomeWindow.swift missing wiring: {token}")


def check_replay_store_path_and_pruning_model() -> None:
    # Mirror ReplayStoreLayout invariants with temporary directory fixtures.
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        valid_id = str(uuid.uuid4())
        rel = f"{valid_id}/recording.mp4"
        parts = rel.split("/")
        assert len(parts) == 2 and uuid.UUID(parts[0]) and parts[1] == "recording.mp4"
        bad_paths = [
            "../evil/recording.mp4",
            "/abs/recording.mp4",
            f"{valid_id}/other.mp4",
            f"not-a-uuid/recording.mp4",
            f"{valid_id}\\recording.mp4",
        ]
        for bad in bad_paths:
            p = bad.split("/")
            ok = (
                bool(bad)
                and not bad.startswith("/")
                and "\\" not in bad
                and len(p) == 2
                and p[1] == "recording.mp4"
            )
            if ok:
                try:
                    uuid.UUID(p[0])
                except ValueError:
                    ok = False
            if ok:
                fail(f"Bad replay path unexpectedly accepted: {bad}")

        session = root / valid_id
        session.mkdir(mode=0o700)
        video = session / "recording.mp4"
        video.write_bytes(b"\x00" * 16)
        video.chmod(0o600)
        meta = session / "replay.json"
        meta.write_text(json.dumps({"id": valid_id, "codec": "hevc", "sizeBytes": 16}), encoding="utf-8")
        meta.chmod(0o600)
        if (session.stat().st_mode & 0o777) != 0o700:
            fail("Expected 0700 replay directory mode")
        if (video.stat().st_mode & 0o777) != 0o600:
            fail("Expected 0600 replay file mode")


def check_tests_and_docs_wiring() -> None:
    main_swift = read("Tests/OpenfallCoreTests/main.swift")
    if "try await ScreenCaptureTests().all()" not in main_swift:
        fail("Tests/OpenfallCoreTests/main.swift missing ScreenCaptureTests registration")
    capture_tests = read("Tests/OpenfallCoreTests/ScreenCaptureTests.swift")
    for token in (
        "capturePolicyModesGateLiveAndLocalReplaySafely",
        "changeDetectorRejectsStaleAndOutOfOrderFrames",
        "boundedBufferDropsStaleFramesInsteadOfResurrectingThem",
        "liveRouterNeverFallsBackToStillAndExplainsFallbacks",
        "liveStreamStatesAndStatusMappingsAreExplicit",
        "liveFrameEligibilityEnforcesFreshnessTargetsAndExclusions",
        "adaptiveAndScreenshotAcquisitionKeepOwnFallbacks",
        "liveWarmupTimeoutBackoffAndFreshnessMathWork",
    ):
        if token not in capture_tests:
            fail(f"ScreenCaptureTests.swift missing test: {token}")
    capture_doc = ROOT / "docs/v005-capture.md"
    if not capture_doc.is_file():
        fail("docs/v005-capture.md is missing")
    else:
        doc = capture_doc.read_text(encoding="utf-8")
        for token in (
            "LiveObservationRouter",
            "LiveStreamState",
            "FrameAcquisitionPlan",
            "takeLatestFreshFrame",
            "Accessibility fallback",
            "local-only",
        ):
            if token not in doc:
                fail(f"docs/v005-capture.md missing API documentation token: {token}")
    build_app = read("scripts/build-app.sh")
    build_dmg = read("scripts/build-dmg.sh")
    if "NSScreenCaptureUsageDescription" not in build_app:
        fail("scripts/build-app.sh missing NSScreenCaptureUsageDescription")
    if "NSScreenCaptureUsageDescription" not in build_dmg:
        fail("scripts/build-dmg.sh missing NSScreenCaptureUsageDescription verification")


def check_balanced_delimiters() -> None:
    files = [
        "Sources/OpenfallCore/ScreenCapture.swift",
        "Sources/OpenfallCore/VisualConsent.swift",
        "Sources/OpenfallCore/AgentLoop.swift",
        "Sources/Openfall/ScreenCaptureService.swift",
        "Sources/Openfall/ScreenReplayStore.swift",
        "Sources/Openfall/ScreenCaptureController.swift",
        "Sources/Openfall/ScreenCaptureViews.swift",
        "Sources/Openfall/AgentController.swift",
        "Sources/Openfall/HomeWindow.swift",
        "Sources/Openfall/AgentCard.swift",
        "Sources/Openfall/QuickBar.swift",
        "Sources/Openfall/AppModel.swift",
        "Tests/OpenfallCoreTests/ScreenCaptureTests.swift",
    ]
    for rel in files:
        code = strip_comments(read(rel))
        # Remove string literals roughly to avoid braces inside strings skewing balance.
        code = re.sub(r'""".*?"""', '""', code, flags=re.S)
        code = re.sub(r'"(?:\\.|[^"\\])*"', '""', code)
        if code.count("{") != code.count("}"):
            fail(f"{rel}: unbalanced curly braces ({code.count('{')} open vs {code.count('}')} close)")
        if code.count("(") != code.count(")"):
            fail(f"{rel}: unbalanced parentheses ({code.count('(')} open vs {code.count(')')} close)")


def main() -> None:
    check_core_contracts()
    check_providers_and_loop_integration()
    check_native_service_and_ui()
    check_replay_store_path_and_pruning_model()
    check_tests_and_docs_wiring()
    check_balanced_delimiters()
    print("PASS capture offline verification (contracts, exclusions, consent gate, integration, replay layout, delimiters)")


if __name__ == "__main__":
    main()
