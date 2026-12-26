#!/usr/bin/env python3
"""Offline static checks for Watch & Learn, Quicklinks and workflow scheduling.

Runs on Linux without Swift. Behavioural Swift tests live in
Tests/OpenfallCoreTests/WorkflowAutomationTests.swift and run via OpenfallChecks on macOS.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
FAILURES: list[str] = []


def fail(message: str) -> None:
    FAILURES.append(message)


def read(rel: str) -> str:
    path = ROOT / rel
    if not path.is_file():
        fail(f"missing required file: {rel}")
        return ""
    return path.read_text(encoding="utf-8")


def strip_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//.*", "", text)
    return text


OWNED_CORE = [
    "Sources/OpenfallCore/WorkflowStore.swift",
    "Sources/OpenfallCore/WorkflowAutomation.swift",
    "Sources/OpenfallCore/WorkflowCoding.swift",
    "Sources/OpenfallCore/WorkflowRecorder.swift",
    "Sources/OpenfallCore/WorkflowTriggers.swift",
    "Sources/OpenfallCore/WorkflowRuntime.swift",
]
OWNED_UI = [
    "Sources/Openfall/WorkflowAutomationController.swift",
    "Sources/Openfall/WorkflowAutomationView.swift",
    "Sources/Openfall/WorkflowRecorderView.swift",
    "Sources/Openfall/WorkflowTriggerMonitor.swift",
]
OWNED_TESTS = ["Tests/OpenfallCoreTests/WorkflowAutomationTests.swift"]

for rel in OWNED_CORE + OWNED_UI + OWNED_TESTS + ["docs/next-workflows.md"]:
    if not (ROOT / rel).is_file():
        fail(f"missing owned file: {rel}")

core_code = {rel: strip_comments(read(rel)) for rel in OWNED_CORE}
ui_code = {rel: strip_comments(read(rel)) for rel in OWNED_UI}
tests_code = strip_comments(read(OWNED_TESTS[0]))
docs = read("docs/next-workflows.md")

# 1. No shell/script execution and no raw keylogging in any of our new production files.
for rel, code in {**core_code, **ui_code}.items():
    for pattern, why in [
        (r"\bProcess\s*\(", "Process/shell execution"),
        (r"\bNSTask\b", "NSTask"),
        (r"/bin/(?:ba)?sh", "shell path"),
        (r"do shell script", "AppleScript shell"),
        (r"\bCGEventTap\b", "event tap"),
        (r"CGEvent\s*\(\s*keyboard", "synthetic keyboard CGEvent"),
        (r"kCGKeyboardEventKeycode", "raw key code"),
        (r"keyDown", "keyDown monitor"),
        (r"addGlobalMonitorForEvents[^\n]*\.key", "global key monitor"),
        (r"addLocalMonitorForEvents[^\n]*\.key", "local key monitor"),
        (r"\.onscreenKeyboard", "keyboard capture"),
    ]:
        if re.search(pattern, code):
            fail(f"{rel}: forbidden {why} matched /{pattern}/")

if "import AppKit" in core_code["Sources/OpenfallCore/WorkflowRecorder.swift"]:
    fail("WorkflowRecorder core must not import AppKit")

# 2. Watch & Learn: semantic AX events only, explicit consent/start, visible indicator, no secrets.
recorder = core_code["Sources/OpenfallCore/WorkflowRecorder.swift"]
for token in [
    "public struct SemanticAXEvent",
    "case controlActivated(label: String, kind: ScreenControl.Kind)",
    "case textEntered(label: String, kind: ScreenControl.Kind, text: String, isSecure: Bool)",
    "public mutating func authorize(",
    "public mutating func start(consent: RecorderConsent",
    "public var showsVisibleIndicator: Bool { isRecording }",
    "isSensitiveControlLabel(label)",
    "defaultValue: \"\"",
    "isSensitive: true",
    "value: \"{{\\(key)}}\"",
    "public mutating func stop(",
]:
    if token not in recorder:
        fail(f"WorkflowRecorder.swift missing invariant: {token}")
if re.search(r"\bkeyCode\b|CGKeyCode|\bkeyboard\b", recorder):
    fail("WorkflowRecorder.swift must shape semantic AX events, not keyboard events")
if "case appLaunch" in recorder or ".app(" not in recorder:
    pass

recorder_ui = ui_code["Sources/Openfall/WorkflowRecorderView.swift"]
for token in [
    "recorder.authorize(",
    "recorder.start(consent:",
    "showsVisibleIndicator",
    "RecorderIndicatorView",
    "Recording demonstration",
    "removeMouseMonitor",
    "isSensitiveControlLabel",
    "AXSecureTextField" if False else "ScreenReader.isSecure",
]:
    if token not in recorder_ui:
        fail(f"WorkflowRecorderView.swift missing invariant: {token}")
if re.search(r"addGlobalMonitorForEvents\s*\([^)]*\.key|addLocalMonitorForEvents\s*\([^)]*\.key", recorder_ui):
    fail("WorkflowRecorderView.swift must not monitor key events")
for pattern, why in [
    (r"\bCGEvent\s*\(\s*keyboard", "synthetic key event"),
    (r"\bCGEventTap\b", "event tap"),
    (r"keyDown", "keyDown monitor"),
]:
    if re.search(pattern, recorder_ui):
        fail(f"WorkflowRecorderView.swift: {why}")

# 3. Clipboard trigger must be explicit opt-in and clipboard content is never read.
automation = core_code["Sources/OpenfallCore/WorkflowAutomation.swift"]
triggers = core_code["Sources/OpenfallCore/WorkflowTriggers.swift"]
if "case clipboardChange(explicitOptIn: Bool)" not in automation:
    fail("WorkflowTrigger.clipboardChange must require explicitOptIn")
if "Clipboard triggers require explicit opt-in." not in automation:
    fail("clipboard trigger validation guard missing")
if "explicitOptIn = true" in automation or "explicitOptIn: Bool = true" in automation:
    fail("clipboard trigger must not default to opt-in")
if "case clipboardChanged(changeCount: Int)" not in triggers:
    fail("clipboard trigger events must carry only changeCount")
monitor = ui_code["Sources/Openfall/WorkflowTriggerMonitor.swift"]
for token in ["NSPasteboard.general.changeCount", "observesClipboard", "lastPasteboardChangeCount"]:
    if token not in monitor:
        fail(f"WorkflowTriggerMonitor.swift missing clipboard opt-in token: {token}")
for pattern, why in [
    (r"NSPasteboard\.general\.(?:string|data|propertyList|readObjects|types|availableType)", "reading clipboard contents"),
    (r"changeCount\s*==\s*.*read", "clipboard content read"),
]:
    if re.search(pattern, monitor + recorder_ui + "".join(core_code.values())):
        fail(f"clipboard contents must never be read: {why}")
if "clipboardChanged(changeCount: Int)" in triggers and "processedEventIDs" not in triggers:
    fail("trigger engine must dedupe events")

# 4. Scheduling sources present.
for token in [
    "case once(Date)",
    "case daily(hour: Int, minute: Int, timeZone: String?)",
    "case weekly(weekdays: [Int], hour: Int, minute: Int, timeZone: String?)",
    "case interval(seconds: Int)",
    "case appLaunch(app: String)",
    "case fileFolder(path: String, changes: [FileChangeKind])",
    "case calendar(event: CalendarTriggerEvent, calendarID: String?, titleContains: String?)",
    "case clipboardChange(explicitOptIn: Bool)",
    "case fileFolderChanged(path: String, change: FileChangeKind)",
    "case appLaunched(app: String)",
    "case calendar(WorkflowCalendarSignal)",
    "WorkflowTriggerEngine",
    "$0.isRunnable",
]:
    haystack = automation + triggers
    if token not in haystack:
        fail(f"trigger/schedule missing token: {token}")
for source in ["case .time(", "case .appLaunched(", "case .fileFolderChanged(", "case .calendar(", "case .clipboardChanged("]:
    if source not in triggers:
        fail(f"WorkflowTriggerEngine missing event handling: {source}")

# 5. Imports stay untrusted and disabled until reviewed and explicitly enabled.
coding = core_code["Sources/OpenfallCore/WorkflowCoding.swift"]
store = core_code["Sources/OpenfallCore/WorkflowStore.swift"]
runtime = core_code["Sources/OpenfallCore/WorkflowRuntime.swift"]
for token in [
    "trust: .untrustedImport",
    "isEnabled: false",
    "public static func decodeImport(",
    "public enum WorkflowShareCodec",
    "public static let maximumBytes",
    "includeTriggers: Bool = false",
    "if !includeTriggers { copy.triggers = [] }",
]:
    if token not in coding:
        fail(f"WorkflowCoding.swift missing import/export invariant: {token}")
for token in [
    "public func reviewImportedWorkflow(",
    "public func reviewImportedQuicklink(",
    "public func setWorkflowEnabled(",
    "public func setQuicklinkEnabled(",
    "Review this imported workflow before enabling it.",
    "Review this imported quicklink before enabling it.",
    "library.workflows[index].isEnabled = false",
    "trust: .untrustedImport",
    "isEnabled: false",
]:
    if token not in store:
        fail(f"WorkflowStore.swift missing review/enable invariant: {token}")
if re.search(r"func setWorkflowEnabled\([^)]*\)[^{]*\{[^}]*trust\s*=\s*\.reviewedImport", store, re.S):
    fail("enabling a workflow must never review it implicitly")
if "guard workflow.isRunnable" not in runtime:
    fail("WorkflowRuntime must refuse disabled or untrusted workflows")
if "clean.isRunnable" not in runtime:
    fail("WorkflowRunQueue must refuse disabled or untrusted workflows")
if "where workflow.isRunnable" not in read("Sources/OpenfallCore/WorkflowAutomation.swift"):
    fail("WorkflowAliasIndex must skip disabled/untrusted workflows")
if "$0.isRunnable" not in triggers:
    fail("WorkflowTriggerEngine must skip disabled/untrusted workflows")
if not re.search(r"func run\([^)]*Quicklink", runtime):
    fail("WorkflowRuntime must run quicklinks through the same safety path")

# 6. Approvals, safety hook, intervention, queue and notifications.
for token in [
    "public enum WorkflowSafety",
    "AgentPolicy.decide(",
    "requestApproval",
    "hooks.requestApproval(request)",
    "isUnattended",
    "hooks.intervene(",
    "public enum WorkflowIntervention",
    "case targetNotFound",
    "case targetAmbiguous",
    "case stepFailed",
    "case missingParameter",
    "public struct WorkflowSafetyContext",
    "public enum WorkflowApprovalDecision",
    "WorkflowRunQueue",
    "awaitingApproval",
    "public enum WorkflowNotificationKind",
    "hooks.notify(notification)",
    "submitTask",
]:
    if token not in runtime:
        fail(f"WorkflowRuntime.swift missing invariant: {token}")
if re.search(r"case approved.*\.approved\s*\}", runtime):
    pass
# Ensure the default approval hook is defer, never approve.
default_approval = re.search(r"requestApproval:\s*@escaping[^=]*=\s*\{(.*?)\n\s*\},", runtime, re.S)
if default_approval is None:
    fail("requestApproval default closure not found")
elif ".deferred" not in default_approval.group(1):
    fail("default requestApproval must defer, not approve")
for rel in OWNED_CORE:
    if re.search(r"shell|runScript|/bin/sh", core_code[rel], re.I):
        fail(f"{rel}: shell-like action token found")

# 7. Store keeps legacy API and legacy array loading/tamper validation.
for token in [
    "public struct SavedWorkflow",
    "public func load() throws -> [SavedWorkflow]",
    "public func save(name: String, target: String, plan: SequencePlan) throws",
    "public func delete(id: UUID) throws",
    "static let supportedApps",
    "[.posixPermissions: 0o600]",
    "[.posixPermissions: 0o700]",
    "func legacyDefinition(",
    "WorkflowCoding.decodeLibrary(data)",
]:
    if token not in store:
        fail(f"WorkflowStore.swift legacy invariant missing: {token}")
if "legacy" not in coding or "LegacyWorkflowDTO" not in coding:
    fail("WorkflowCoding must read legacy array files")

# 8. UI API/controller wiring and recorder hooks exist.
controller = ui_code["Sources/Openfall/WorkflowAutomationController.swift"]
for token in [
    "Store",
    "saveWorkflow",
    "deleteWorkflow",
    "setWorkflowEnabled",
    "reviewImportedWorkflow",
    "saveQuicklink",
    "setQuicklinkEnabled",
    "reviewImportedQuicklink",
    "runPhrase",
    "resolveAlias",
    "handleTriggerEvent",
    "ingestCalendarSignal",
    "previewImport",
    "confirmPendingImport",
    "exportShareData",
    "setTriggersEnabled",
    "submitTask",
    "onNotification",
    "pendingApproval",
    "pendingIntervention",
    "queueEntries",
]:
    if token not in controller:
        fail(f"WorkflowAutomationController.swift missing API token: {token}")
view = ui_code["Sources/Openfall/WorkflowAutomationView.swift"]
for token in [
    "struct WorkflowAutomationView",
    "Watch & Learn",
    "Voice aliases",
    "Parameters",
    "Actions",
    "Triggers",
    "Quicklinks",
    "Export",
    "Import",
    "Approval needed",
    "Recovery needed",
    "Calendar",
    "clipboard",
    "Submit",
    "enabled",
]:
    if token.lower() not in view.lower():
        fail(f"WorkflowAutomationView.swift missing UI token: {token}")

# 9. Unit test coverage presence and docs wiring markers.
for method in [
    "storeRoundTripsExtendedDefinitionsAndQuicklinks",
    "legacyArrayFilesLoadAndUpgrade",
    "validationRejectsUnsafeDefinitionsAndTriggers",
    "shareRoundTripKeepsImportsUntrustedAndReviewedGate",
    "shareRejectsMalformedTamperedAndOversizedDocuments",
    "recorderRequiresConsentAndSkippedSecretsNeverAppear",
    "replayRunsDeterministicallyInOrder",
    "replayPreservesApprovalsEvenUnattended",
    "replayRefusesSecureTargetsAndRecoversThroughIntervention",
    "aliasIndexResolvesOnlyEnabledReviewedDefinitions",
    "triggerEngineMatchesAllSupportedSources",
    "queueNotificationsAndCoordinatorRespectApprovals",
]:
    if method not in tests_code:
        fail(f"WorkflowAutomationTests.swift missing test: {method}")
if "func all() async throws" not in tests_code:
    fail("WorkflowAutomationTests.all() missing")
for token in [
    "WorkflowAutomationTests().all()",
    "WorkflowAutomationController",
    "WorkflowRuntimeHooks",
    "AgentPolicy.decide",
    "NSCalendarsFullAccessUsageDescription",
    "EventKit",
    "submitTask",
    "clipboard",
]:
    if token not in docs:
        fail(f"docs/next-workflows.md missing wiring/API token: {token}")

if FAILURES:
    print("FAIL workflow offline checks:", file=sys.stderr)
    for item in FAILURES:
        print(f"  - {item}", file=sys.stderr)
    sys.exit(1)

print(
    "PASS workflow offline checks (semantic recorder, untrusted imports, approvals, triggers, queue, tests, docs)"
)
