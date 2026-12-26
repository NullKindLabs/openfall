#!/usr/bin/env python3
"""Focused offline regression checks for read-only and app/site exclusion enforcement.

Runs on Linux/macOS without live apps, Accessibility, network access or UI. It performs static
boundary checks over the production Swift sources and, when the Swift toolchain is available,
compiles the real `OpenfallCore` sources with a small offline harness in a temporary directory.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent)

CORE_AGENT_TYPES = "Sources/OpenfallCore/AgentTypes.swift"
CORE_PRIVACY = "Sources/OpenfallCore/PrivacyCenter.swift"
CORE_LOOP = "Sources/OpenfallCore/AgentLoop.swift"
CORE_WORKFLOW_RUNTIME = "Sources/OpenfallCore/WorkflowRuntime.swift"
APP_CONTROLLER = "Sources/Openfall/AgentController.swift"
APP_MODEL = "Sources/Openfall/AppModel.swift"
APP_QUICKBAR = "Sources/Openfall/QuickBar.swift"
APP_PANEL = "Sources/Openfall/Panel.swift"
APP_DESKTOP_WORLD = "Sources/Openfall/DesktopWorld.swift"


def read(rel: str) -> str:
    path = ROOT / rel
    if not path.is_file():
        fail(f"Missing required file: {rel}")
    return path.read_text(encoding="utf-8")


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)
    sys.exit(1)


def require_all(rel: str, tokens: list[str]) -> None:
    body = read(rel)
    for token in tokens:
        if token not in body:
            fail(f"{rel}: missing required invariant token: {token!r}")


def require_order(rel: str, tokens: list[str]) -> None:
    body = read(rel)
    cursor = -1
    for token in tokens:
        index = body.find(token, cursor + 1)
        if index < 0:
            fail(f"{rel}: missing ordered invariant token: {token!r}")
        cursor = index


def static_checks() -> None:
    # Shared policy API and app/site exclusion fields.
    require_all(
        CORE_PRIVACY,
        [
            "public struct PrivacyActionContext",
            "public static func evaluateDirectAction(",
            "public static func evaluateSite(",
            "observationOnly: Bool = false",
            "policy.excludePrivateBrowsing",
            "permission(\n      forApp: context.app, bundleID: context.bundleID, in: profile)",
            "siteRulesRestrict(profile)",
            "resolveBundleID: ((String) -> String?)? = nil",
            "treatScrollAsMutation: Bool = false",
            "forApp: app, bundleID: resolvedBundle, in: profile",
        ],
    )
    require_all(
        CORE_AGENT_TYPES,
        [
            "public let bundleID: String?",
            "public let url: URL?",
            "bundleID: String? = nil, url: URL? = nil",
        ],
    )

    # Model steps recheck privacy after approvals; undo has its own execution-boundary gate.
    require_all(
        CORE_LOOP,
        [
            "public var mutationEvaluator:",
            "Refused by privacy policy after approval:",
            "privacyEvaluator(judged.0, screen, granted)",
            "mutationEvaluator(PrivacyActionContext(screen: screen), \"undo\")",
            "mutationEvaluator(context, \"undo\")",
            "bundleID: screen.bundleID, url: screen.url",
        ],
    )
    require_order(
        CORE_LOOP,
        [
            "await confirm(summary, reason)",
            "Refused by privacy policy after approval:",
            "state = .acting",
            "try await world.perform(step, on: screen)",
        ],
    )
    require_all(
        CORE_WORKFLOW_RUNTIME,
        [
            "case .approved:",
            "hooks.safetyCheck(context)",
            "safety gate before any mutation",
            "try await hooks.perform(step, screen)",
        ],
    )
    require_order(
        CORE_WORKFLOW_RUNTIME,
        [
            "let decision = await hooks.requestApproval(request)",
            "case .approved:",
            "hooks.safetyCheck(context)",
            "try await hooks.perform(step, screen)",
        ],
    )

    # Control Center gestures, voice commands, dwell, file drops and undo boundaries.
    require_all(
        APP_CONTROLLER,
        [
            "privacyPolicyProvider: () -> PrivacyPolicy",
            "installMutationPrivacyGate()",
            "PrivacyPolicyEngine.evaluateDirectAction(",
            "private func privacyRefusal(",
            "private func privacyRefusalForFileDrop(",
            "action: \"numbered click\"",
            "action: \"gesture\"",
            "action: \"file drop\"",
            "action: \"dwell\"",
            "action: \"scroll\"",
            "action: \"window command\"",
            "action: \"explain\"",
            "action: \"grid\"",
            "action: \"numbers\"",
            "observationOnly: true",
            "currentObservationRefusal(",
            "privacyPolicyProvider().isReadOnly",
        ],
    )
    # Numbered clicks and gestures must recheck live policy after confirmation before mutation.
    controller = read(APP_CONTROLLER)
    click_section = controller[controller.index("func clickNumber") : controller.index("func clickPoint")]
    if click_section.count('action: "numbered click"') < 2:
        fail("AgentController.clickNumber must gate before and after confirmation")
    if click_section.find('action: "numbered click"') > click_section.find(
        "world.performSurveyClick"
    ):
        fail("AgentController.clickNumber gate must precede performSurveyClick")
    gesture_section = controller[
        controller.index("private func performGesture") : controller.index("private func apply(")
    ]
    if gesture_section.count("privacyRefusal(for:") < 2:
        fail("AgentController.performGesture must gate before and after confirmation")
    if gesture_section.find("privacyRefusal(for: context") > gesture_section.find(
        "performGuardedGesture"
    ):
        fail("AgentController.performGesture privacy gate must precede performGuardedGesture")
    drop_section = controller[controller.index("func dropFile(") : controller.index("func clickGrid(")]
    if drop_section.count("privacyRefusalForFileDrop(drop)") < 2:
        fail("AgentController.dropFile must gate before and after confirmation")
    if drop_section.rfind("privacyRefusalForFileDrop(drop)") > drop_section.find(
        "performFileDrop"
    ):
        fail("AgentController.dropFile post-approval gate must precede performFileDrop")
    if "final class AgentController" in controller:
        pass

    # App wiring: live policy closure for controller/bar, strict workflow privacy at perform.
    require_all(
        APP_MODEL,
        [
            "agent.privacyPolicyProvider = { [weak self] in self?.privacy.policy ?? .default }",
            "bar.privacyPolicyProvider = { [weak self] in self?.privacy.policy ?? .default }",
            "treatScrollAsMutation: true",
            "resolveBundleID: { Desktop.apps[$0] }",
            "if case .refuse(let reason) = self.evaluatePrivacy(\n          step, on: screen, granted: [], treatScrollAsMutation: true)",
            "try await self.agent.world.perform(step, on: screen)",
        ],
    )
    require_order(
        APP_MODEL,
        [
            "if case .refuse(let reason) = self.evaluatePrivacy(\n          step, on: screen, granted: [], treatScrollAsMutation: true)",
            "try await self.agent.world.perform(step, on: screen)",
        ],
    )

    # Local actions in QuickBar and legacy Panel must consult the live policy.
    require_all(
        APP_QUICKBAR,
        [
            "privacyPolicyProvider: () -> PrivacyPolicy",
            "private func privacyRefusal(for route: BarRoute)",
            "private func browserPrivacyRefusal(for url: URL, policy: PrivacyPolicy)",
            "PrivacyPolicyEngine.evaluateDirectAction(",
            "PrivacyPolicyEngine.evaluateSite(",
            "if let refusal = self.privacyRefusal(for: route) { throw Problem(refusal) }",
        ],
    )
    panel = read(APP_PANEL)
    require_all(
        APP_PANEL,
        [
            "private func privacyRefusal(for action: Action, target: String)",
            "PrivacyPolicyEngine.evaluateDirectAction(",
            "if let refusal = privacyRefusal(for: action, target: target)",
            "if let refusal = privacyRefusal(for: step, target: isSearch ? \"Safari\" : target)",
            "if let refusal = privacyRefusal(for: step, target: previousTarget)",
        ],
    )
    if panel.count("privacyRefusal(for:") < 3:
        fail("Panel direct action paths are missing privacy gates")

    # Observation metadata feeds app/site exclusions; action contexts carry window/site info.
    require_all(
        APP_DESKTOP_WORLD,
        [
            "bundleID: String? = nil",
            "bundleID: bundleID, url: browser ? address : nil",
            "func currentActionContext(preferTaskApp: Bool = true) -> PrivacyActionContext?",
            "ScreenReader.webAreaAddress(of: window)",
            "bundleID: app.bundleIdentifier, url: read.state.url",
        ],
    )


HARNESS = r'''
import Foundation
import OpenfallCore

@MainActor
private var checks = 0

@MainActor
private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
  checks += 1
  if !condition() {
    FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8))
    exit(1)
  }
}

private func isRefused(_ verdict: PrivacyStepVerdict) -> Bool {
  if case .refuse = verdict { return true }
  return false
}

@MainActor
private final class HarnessWorld: AgentWorld, AgentWindowUndoWorld {
  var app = "Notes"
  var window = "Plan"
  var bundleID: String? = "com.apple.Notes"
  var url: URL?
  var body = "old"
  var performed: [AgentStep] = []
  var restored: [ControlWindowUndo] = []

  func resolveApp(_ name: String) -> String? {
    ["Notes", "Finder", "Safari"].contains(name) ? name : nil
  }

  func observe() async throws -> ScreenState {
    ScreenState(
      app: app, window: window, lines: [
        .control(ScreenControl(id: 1, kind: .field, label: "Note", value: body)),
        .control(ScreenControl(id: 2, kind: .button, label: "Save")),
        .control(ScreenControl(id: 3, kind: .checkbox, label: "Pin", value: "0")),
        .text("note body"),
      ], bundleID: bundleID, url: url)
  }

  func perform(_ step: AgentStep, on screen: ScreenState) async throws {
    performed.append(step)
    if case .type(let id, let text, _) = step, id == 1 { body = text }
  }

  func restoreWindowChange(_ change: ControlWindowUndo) async throws -> String {
    restored.append(change)
    return "Restored window."
  }
}

private actor HarnessBrain: AgentBrain {
  private let replies: [String]
  private var index = 0

  init(_ replies: [String]) { self.replies = replies }

  func reply(system: String, user: String) async throws -> (String, tokens: Int) {
    guard index < replies.count else { throw Problem("Harness brain ran out of replies.") }
    let reply = replies[index]
    index += 1
    return (reply, 1)
  }
}

@MainActor
private func waitForState(_ loop: AgentLoop, timeout: Duration = .seconds(4), _ matches: (AgentLoop.State) -> Bool) async throws {
  let clock = ContinuousClock()
  let end = clock.now.advanced(by: timeout)
  while !matches(loop.state) {
    if clock.now >= end { throw Problem("Timed out waiting for state; current: \(loop.state)") }
    try await Task.sleep(for: .milliseconds(5))
  }
}

private func policyWith(profile: PermissionProfile) -> PrivacyPolicy {
  PrivacyPolicy(profiles: [profile], activeProfileID: profile.id)
}

@MainActor
private func runPolicyChecks() throws {
  let notes = PrivacyActionContext(app: "Notes", bundleID: "com.apple.Notes")
  let finder = PrivacyActionContext(app: "Finder", bundleID: "com.apple.finder")

  // Global read-only refuses mutations but preserves safe observation.
  let readOnly = PrivacyPolicy(readOnlyMode: true)
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("click", context: notes, policy: readOnly)), "read-only must refuse control clicks")
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("file", context: finder, policy: readOnly)), "read-only must refuse file operations")
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("window", context: notes, policy: readOnly)), "read-only must refuse window commands")
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("undo", context: notes, policy: readOnly)), "read-only must refuse undo")
  check(isRefused(PrivacyPolicyEngine.evaluateSite(URL(string: "https://example.com/")!, policy: readOnly)), "read-only must refuse local site opens")
  check(PrivacyPolicyEngine.evaluateDirectAction("observe", context: notes, policy: readOnly, observationOnly: true) == .allow, "read-only must preserve observation")

  // App bundle-ID rules and app read-only/block rules.
  var bundleProfile = PermissionProfile(name: "Bundle rules")
  bundleProfile.appRules = [
    AppPermissionRule(pattern: "com.apple.notes", permission: .block),
    AppPermissionRule(pattern: "com.apple.finder", permission: .readOnly),
  ]
  let bundlePolicy = policyWith(profile: bundleProfile)
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("observe", context: notes, policy: bundlePolicy, observationOnly: true)), "blocked bundle app must refuse observation")
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("click", context: finder, policy: bundlePolicy)), "read-only bundle app must refuse mutation")
  check(PrivacyPolicyEngine.evaluateDirectAction("observe", context: finder, policy: bundlePolicy, observationOnly: true) == .allow, "read-only app still allows observation")

  let notesScreen = ScreenState(
    app: "Notes", window: "Plan",
    lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))],
    bundleID: "com.apple.Notes")
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .open("Notes"), on: notesScreen, policy: bundlePolicy, resolveBundleID: { $0 == "Notes" ? "com.apple.Notes" : nil })), "bundle-ID rule must block opening target app through resolver")
  let notesActionScreen = ScreenState(
    app: "Notes", window: "Plan",
    lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))],
    bundleID: "com.apple.Notes")
  var allowNotes = PermissionProfile(name: "Allow notes")
  allowNotes.appRules = [AppPermissionRule(pattern: "com.apple.notes", permission: .block)]
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .click(1), on: notesActionScreen, policy: policyWith(profile: allowNotes))), "bundle-ID app rule must gate screen actions")
  var readOnlyNotes = PermissionProfile(name: "Read-only notes")
  readOnlyNotes.appRules = [AppPermissionRule(pattern: "com.apple.notes", permission: .readOnly)]
  let readOnlyNotesPolicy = policyWith(profile: readOnlyNotes)
  check(PrivacyPolicyEngine.evaluate(step: .wait, on: notesActionScreen, policy: readOnlyNotesPolicy) == .allow, "read-only app allows observation")
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .click(1), on: notesActionScreen, policy: readOnlyNotesPolicy)), "read-only app blocks click")

  // Site rules apply to current browser pages and fail closed when unknown for mutations.
  var siteProfile = PermissionProfile(name: "Sites")
  siteProfile.siteRules = [
    SitePermissionRule(pattern: "blocked.example.com", permission: .block),
    SitePermissionRule(pattern: "readonly.example.com", permission: .readOnly),
  ]
  let sitePolicy = policyWith(profile: siteProfile)
  let readonlyPage = ScreenState(
    app: "Safari", window: "Docs", isBrowser: true,
    lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))],
    bundleID: "com.apple.Safari", url: URL(string: "https://readonly.example.com/page"))
  let blockedPage = ScreenState(
    app: "Safari", window: "Docs", isBrowser: true, lines: [.text("page")],
    bundleID: "com.apple.Safari", url: URL(string: "https://blocked.example.com/page"))
  let unknownPage = ScreenState(
    app: "Safari", window: "Docs", isBrowser: true,
    lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))],
    bundleID: "com.apple.Safari", url: nil)
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .click(1), on: readonlyPage, policy: sitePolicy)), "read-only site must block page clicks")
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .wait, on: blockedPage, policy: sitePolicy)), "blocked site must block observation")
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .click(1), on: unknownPage, policy: sitePolicy)), "unknown browser site must fail closed for mutations under site rules")
  check(PrivacyPolicyEngine.evaluate(step: .wait, on: unknownPage, policy: sitePolicy) == .allow, "observation remains available when site unknown")
  check(isRefused(PrivacyPolicyEngine.evaluateSite(URL(string: "https://blocked.example.com/")!, policy: sitePolicy)), "local command must enforce blocked site")
  check(isRefused(PrivacyPolicyEngine.evaluateSite(URL(string: "https://readonly.example.com/")!, policy: sitePolicy)), "local command must enforce read-only site")
  check(PrivacyPolicyEngine.evaluateSite(URL(string: "https://allowed.example.org/")!, policy: sitePolicy) == .allow, "allowed site passes")

  // Private browsing exclusion works with default/no profile and preserves hidden-screen identity.
  let privateScreen = ScreenState(
    app: "Google Chrome", window: "New Incognito Window", isBrowser: true,
    lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))],
    bundleID: "com.google.Chrome")
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .wait, on: privateScreen, policy: PrivacyPolicy())), "default private-browsing exclusion must apply without active profile")
  check(isRefused(PrivacyPolicyEngine.evaluateDirectAction("click", context: PrivacyActionContext(screen: privateScreen), policy: PrivacyPolicy())), "direct actions must respect private-browsing exclusion")

  // Model scroll stays observation-only; workflow/control strict replay treats scroll as mutation.
  check(PrivacyPolicyEngine.evaluate(step: .scroll("down"), on: notesScreen, policy: readOnly) == .allow, "model scroll remains observation")
  check(isRefused(PrivacyPolicyEngine.evaluate(step: .scroll("down"), on: notesScreen, policy: readOnly, treatScrollAsMutation: true)), "strict replay must block scroll in read-only")
}

@MainActor
private func runLoopChecks() async throws {
  // Approval-time policy change must be rechecked before the mutation.
  var policy = PrivacyPolicy()
  let world = HarnessWorld()
  let brain = HarnessBrain([
    "{\"do\":\"click\",\"id\":2}",
    "{\"do\":\"answer\",\"text\":\"Read-only stopped the click.\"}",
  ])
  let loop = AgentLoop(world: world)
  loop.approvals = { Approvals(everyday: true, serious: true, pointer: false) }
  loop.privacyEvaluator = { step, screen, granted in
    PrivacyPolicyEngine.evaluate(
      step: step, on: screen, policy: policy, granted: granted,
      resolveBundleID: { $0 == "Notes" ? "com.apple.Notes" : nil })
  }
  loop.mutationEvaluator = { context, _ in
    PrivacyPolicyEngine.evaluateDirectAction("mutation", context: context, policy: policy)
  }
  loop.start(goal: "Review the note", granted: ["Notes"], brain: brain)
  try await waitForState(loop) {
    if case .confirming = $0 { return true }
    return false
  }
  check(world.performed.isEmpty, "approval prompt must pause before clicking")
  policy.readOnlyMode = true
  loop.respond(true)
  try await waitForState(loop) {
    if case .finished = $0 { return true }
    if case .stopped = $0 { return true }
    return false
  }
  check(world.performed.isEmpty, "click must not run when read-only turns on during approval")

  // Undo is refused at the execution boundary in read-only and works again once allowed.
  var undoPolicy = PrivacyPolicy()
  let undoWorld = HarnessWorld()
  let undoBrain = HarnessBrain([
    "{\"do\":\"type\",\"id\":1,\"text\":\"new\",\"submit\":false}",
    "{\"do\":\"answer\",\"text\":\"Typed.\"}",
  ])
  let undoLoop = AgentLoop(world: undoWorld)
  undoLoop.approvals = { Approvals(everyday: false, serious: false, pointer: false) }
  undoLoop.privacyEvaluator = { step, screen, granted in
    PrivacyPolicyEngine.evaluate(
      step: step, on: screen, policy: undoPolicy, granted: granted,
      resolveBundleID: { $0 == "Notes" ? "com.apple.Notes" : nil })
  }
  undoLoop.mutationEvaluator = { context, _ in
    PrivacyPolicyEngine.evaluateDirectAction("undo", context: context, policy: undoPolicy)
  }
  undoLoop.start(goal: "Update the note", granted: ["Notes"], brain: undoBrain)
  try await waitForState(undoLoop) {
    if case .finished = $0 { return true }
    if case .stopped = $0 { return true }
    return false
  }
  check(undoWorld.performed == [.type(id: 1, text: "new", submit: false)], "initial type should run")
  check(undoLoop.canUndo, "type should be undoable")
  undoPolicy.readOnlyMode = true
  let refusedUndo = await undoLoop.undoLast()
  if case .refused = refusedUndo {
    check(true, "read-only undo refused")
  } else {
    check(false, "read-only undo must be refused, got \(refusedUndo)")
  }
  check(undoWorld.performed.count == 1, "refused undo must not mutate the field")
  check(undoLoop.canUndo, "refused undo should remain available")

  undoPolicy.readOnlyMode = false
  let allowedUndo = await undoLoop.undoLast()
  if case .undone = allowedUndo {
    check(true, "undo works once policy allows")
  } else {
    check(false, "undo should work once read-only is off, got \(allowedUndo)")
  }
  check(undoWorld.performed.count == 2, "allowed undo should restore the field")
  check(undoWorld.body == "old", "undo should restore previous field value")

  // Window undo obeys the same live mutation gate.
  var windowPolicy = PrivacyPolicy(readOnlyMode: true)
  let windowWorld = HarnessWorld()
  let windowLoop = AgentLoop(world: windowWorld)
  windowLoop.mutationEvaluator = { context, _ in
    PrivacyPolicyEngine.evaluateDirectAction("undo", context: context, policy: windowPolicy)
  }
  let snapshot = ControlWindowSnapshot(
    app: "Notes", bundleID: "com.apple.Notes", pid: 42, title: "Plan",
    frame: ControlRect(x: 10, y: 10, width: 400, height: 300))
  check(windowLoop.recordWindowUndo(.restoreMinimized(snapshot)), "window undo recorded")
  let windowUndo = await windowLoop.undoLast()
  if case .refused = windowUndo {
    check(true, "read-only window undo refused")
  } else {
    check(false, "read-only window undo must be refused, got \(windowUndo)")
  }
  check(windowWorld.restored.isEmpty, "refused window undo must not restore")
  windowPolicy.readOnlyMode = false
  let restoredUndo = await windowLoop.undoLast()
  if case .undone = restoredUndo {
    check(true, "window undo allowed once policy permits")
  } else {
    check(false, "window undo should work once read-only is off, got \(restoredUndo)")
  }
  check(windowWorld.restored.count == 1, "allowed window undo should run")
}

@MainActor
private func runWorkflowReplayChecks() async throws {
  let definition = try WorkflowDefinition(
    id: UUID(), name: "Replay gate", target: "Notes",
    actions: [.click(label: "Refresh", kind: .button)],
    notifications: .never, isEnabled: true, trust: .local
  ).validated()
  let screen = ScreenState(
    app: "Notes", window: "Plan",
    lines: [.control(ScreenControl(id: 1, kind: .button, label: "Refresh"))],
    bundleID: "com.apple.Notes")

  // Read-only turned on while approval is open must stop replay before perform.
  var policy = PrivacyPolicy()
  var performed: [AgentStep] = []
  let revokedHooks = WorkflowRuntimeHooks(
    observe: { screen },
    perform: { step, _ in performed.append(step) },
    approvals: { Approvals(everyday: true, serious: true, pointer: true) },
    safetyCheck: { context in
      if case .refuse(let reason) = PrivacyPolicyEngine.evaluate(
        step: context.step, on: context.screen, policy: policy, treatScrollAsMutation: true)
      {
        return .refuse(reason)
      }
      return .confirm("Approve workflow step.")
    },
    requestApproval: { _ in
      policy.readOnlyMode = true
      return .approved
    },
    intervene: { _ in .stop },
    notify: { _ in },
    now: { Date() }
  )
  let revoked = await WorkflowRuntime(hooks: revokedHooks).run(definition)
  check(performed.isEmpty, "workflow replay must not run after read-only turns on during approval")
  if case .refused(_, _) = revoked.outcome {
    check(true, "workflow outcome refused after policy change")
  } else {
    check(false, "expected refused workflow outcome, got \(revoked.outcome)")
  }

  // Without the policy change the approval still executes.
  let allowedPolicy = PrivacyPolicy()
  var allowedPerformed: [AgentStep] = []
  let allowedHooks = WorkflowRuntimeHooks(
    observe: { screen },
    perform: { step, _ in allowedPerformed.append(step) },
    approvals: { Approvals(everyday: true, serious: true, pointer: true) },
    safetyCheck: { context in
      if case .refuse(let reason) = PrivacyPolicyEngine.evaluate(
        step: context.step, on: context.screen, policy: allowedPolicy, treatScrollAsMutation: true)
      {
        return .refuse(reason)
      }
      return .confirm("Approve workflow step.")
    },
    requestApproval: { _ in .approved },
    intervene: { _ in .stop },
    notify: { _ in },
    now: { Date() }
  )
  let allowed = await WorkflowRuntime(hooks: allowedHooks).run(definition)
  check(allowed.outcome == .completed, "approved workflow should complete when policy allows")
  check(allowedPerformed == [.click(1)], "approved workflow should perform its action")
}

@main
struct ReadOnlyHarness {
  @MainActor
  static func main() async throws {
    try runPolicyChecks()
    try await runLoopChecks()
    try await runWorkflowReplayChecks()
    print("PASS read-only Swift harness (\(checks) assertions)")
  }
}
'''


def find_swift() -> str | None:
    env = os.environ.get("SWIFT_BIN")
    if env and Path(env).is_file():
        return env
    compiler = os.environ.get("SWIFTC")
    if compiler and Path(compiler).is_file():
        # SWIFTC names the compiler, but the harness drives SwiftPM with `swift build`.
        driver = Path(compiler).resolve().with_name("swift")
        if driver.is_file():
            return str(driver)
    return shutil.which("swift")


def package_macos_deployment_target() -> tuple[str, str]:
    """Mirror the repository Package.swift macOS deployment target in the temp package."""
    # The repository currently declares `platforms: [.macOS(.v26)]`; if that changes, the
    # generated manifest below follows it instead of drifting to SwiftPM's macOS 10.13 default.
    package_swift = read("Package.swift")
    platforms_match = re.search(r"platforms\s*:\s*(\[[^\]]*\])", package_swift)
    if not platforms_match:
        fail("Package.swift is missing a platforms declaration for the macOS harness")
    platforms = platforms_match.group(1)
    enum_match = re.search(r"\.macOS\(\s*\.v(\d+)(?:_(\d+))?\s*\)", platforms)
    if enum_match:
        major, minor = enum_match.groups()
        target = f"{major}.{minor or '0'}"
    else:
        string_match = re.search(r'\.macOS\(\s*"([^"]+)"\s*\)', platforms)
        if not string_match:
            fail("Package.swift platforms is missing a macOS deployment target")
        target = string_match.group(1)
    return target, platforms


def run_swift_harness() -> None:
    swift = find_swift()
    if swift is None:
        print("NOTE: Swift toolchain not found; ran static read-only boundary checks only.")
        return
    swift_dir = str(Path(swift).resolve().parent)
    core_src = ROOT / "Sources" / "OpenfallCore"
    if not core_src.is_dir():
        fail("Sources/OpenfallCore is missing; cannot compile harness")
    macos_target, package_platforms = package_macos_deployment_target()
    with tempfile.TemporaryDirectory(prefix="windwake-readonly-offline-") as tmp:
        base = Path(tmp)
        package = base / "Package.swift"
        package.write_text(
            f"""// swift-tools-version: 6.1
import PackageDescription

// Mirrors Package.swift platforms {package_platforms}. The string version form keeps this
// temporary harness buildable with the Swift 6.1 toolchain used for local validation.
let package = Package(
  name: "ReadOnlyOfflineChecks",
  platforms: [.macOS("{macos_target}")],
  targets: [
    .target(
      name: "OpenfallCore",
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
    .executableTarget(
      name: "ReadOnlyHarness",
      dependencies: ["OpenfallCore"],
      swiftSettings: [.swiftLanguageMode(.v6)]
    ),
  ]
)
""",
            encoding="utf-8",
        )
        target_core = base / "Sources" / "OpenfallCore"
        target_core.mkdir(parents=True)
        for source in sorted(core_src.glob("*.swift")):
            shutil.copy2(source, target_core / source.name)
        harness_dir = base / "Sources" / "ReadOnlyHarness"
        harness_dir.mkdir(parents=True)
        (harness_dir / "main.swift").write_text(HARNESS, encoding="utf-8")
        env = os.environ.copy()
        env["PATH"] = swift_dir + os.pathsep + env.get("PATH", "")
        # Optional local toolchain compatibility library directory (never required in CI).
        compat_env = os.environ.get("SWIFT_COMPAT_LIB_DIR", "").strip()
        if compat_env and Path(compat_env).is_dir():
            lib_var = "DYLD_FALLBACK_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"
            existing = env.get(lib_var, "")
            env[lib_var] = compat_env + (os.pathsep + existing if existing else "")
        build_cmd = [swift, "build", "--package-path", str(base)]
        if sys.platform.startswith("linux"):
            # Linux SwiftPM toolchains may need unresolved shared-library symbols at link time.
            build_cmd.extend(["-Xlinker", "--allow-shlib-undefined"])
        build = subprocess.run(
            build_cmd,
            env=env,
            capture_output=True,
            text=True,
        )
        if build.returncode != 0:
            sys.stderr.write(build.stdout)
            sys.stderr.write(build.stderr)
            fail("Swift read-only harness failed to build")
        bin_path = subprocess.run(
            [swift, "build", "--package-path", str(base), "--show-bin-path"],
            env=env,
            capture_output=True,
            text=True,
        )
        if bin_path.returncode != 0:
            sys.stderr.write(bin_path.stdout)
            sys.stderr.write(bin_path.stderr)
            fail("Swift read-only harness bin path is unavailable")
        bin_lines = [line.strip() for line in bin_path.stdout.splitlines() if line.strip()]
        if not bin_lines:
            fail("Swift read-only harness reported an empty bin path")
        bin_dir = Path(bin_lines[-1])
        binary = bin_dir / ("ReadOnlyHarness.exe" if os.name == "nt" else "ReadOnlyHarness")
        if not binary.is_file():
            fail(f"Swift read-only harness binary is missing: {binary}")
        result = subprocess.run(
            [str(binary)], env=env, capture_output=True, text=True, timeout=120
        )
        if result.returncode != 0:
            sys.stderr.write(result.stdout)
            sys.stderr.write(result.stderr)
            fail("Swift read-only harness failed")
        lines = [line for line in result.stdout.splitlines() if line.strip()]
        if not any(line.startswith("PASS read-only Swift harness") for line in lines):
            sys.stderr.write(result.stdout)
            sys.stderr.write(result.stderr)
            fail("Swift read-only harness did not report PASS")
        print(lines[-1])


if __name__ == "__main__":
    static_checks()
    print("PASS read-only static boundary checks")
    run_swift_harness()
    print("PASS read-only offline checks")
