import Foundation

public enum WorkflowApprovalDecision: Equatable, Sendable {
  case approved
  case denied(reason: String?)
  case deferred(reason: String?)
}

public enum WorkflowIntervention: Equatable, Sendable {
  case targetNotFound(stepIndex: Int, action: String, app: String)
  case targetAmbiguous(stepIndex: Int, action: String, app: String, matches: Int)
  case targetNotUsable(stepIndex: Int, action: String, app: String, reason: String)
  case unexpectedApp(stepIndex: Int, action: String, expected: String, actual: String)
  case stepFailed(stepIndex: Int, action: String, reason: String)
  case missingParameter(key: String, label: String)
  case invalidParameter(key: String, label: String, reason: String)

  public var summary: String {
    switch self {
    case .targetNotFound(_, let action, let app):
      return "\(action) could not find its control in \(app)."
    case .targetAmbiguous(_, let action, let app, let matches):
      return "\(action) matched \(matches) controls in \(app); choose how to continue."
    case .targetNotUsable(_, let action, let app, let reason):
      return "\(action) cannot use its control in \(app): \(reason)"
    case .unexpectedApp(_, let action, let expected, let actual):
      return "\(action) expected \(expected), but \(actual) is in front."
    case .stepFailed(_, let action, let reason):
      return "\(action) failed: \(reason)"
    case .missingParameter(_, let label):
      return "\(label) is required before this workflow can run."
    case .invalidParameter(_, let label, let reason):
      return "\(label) is not valid: \(reason)"
    }
  }
}

public enum WorkflowInterventionResponse: Equatable, Sendable {
  case retry
  case skip
  case stop
  case provideValue(String)
  case cancel
}

public struct WorkflowSafetyContext: Sendable {
  public let step: AgentStep
  public let screen: ScreenState
  public let goal: String
  public let granted: Set<String>
  public let approvals: Approvals
  public let workflowID: UUID
  public let workflowName: String
  public let invocation: WorkflowInvocation
  public let stepIndex: Int
  public let actionSummary: String

  public init(
    step: AgentStep, screen: ScreenState, goal: String, granted: Set<String>, approvals: Approvals,
    workflowID: UUID, workflowName: String, invocation: WorkflowInvocation, stepIndex: Int,
    actionSummary: String
  ) {
    self.step = step
    self.screen = screen
    self.goal = goal
    self.granted = granted
    self.approvals = approvals
    self.workflowID = workflowID
    self.workflowName = workflowName
    self.invocation = invocation
    self.stepIndex = stepIndex
    self.actionSummary = actionSummary
  }
}

/// Default safety check: uses `AgentPolicy.decide` (the same policy as the agent) and keeps the
/// first-use app confirmation that `AgentLoop` performs when everyday popups are off.
public enum WorkflowSafety {
  public static func defaultCheck(_ context: WorkflowSafetyContext) -> AgentPolicy.Verdict {
    let verdict = AgentPolicy.decide(
      context.step, on: context.screen, goal: context.goal, granted: context.granted,
      known: [], approvals: context.approvals)
    switch verdict {
    case .refuse(_), .confirm(_):
      return verdict
    case .allow:
      if case .open(let app) = context.step, !context.granted.contains(app),
        !context.approvals.everyday
      {
        return .confirm("Lets Windwake read \(app) and act in it for this task.")
      }
      return .allow
    }
  }
}

public struct WorkflowApprovalRequest: Equatable, Sendable {
  public let runID: UUID
  public let workflowID: UUID
  public let workflowName: String
  public let stepIndex: Int
  public let action: String
  public let reason: String
  public let screenApp: String
  public let invocation: WorkflowInvocation
  public let isUnattended: Bool

  public init(
    runID: UUID, workflowID: UUID, workflowName: String, stepIndex: Int, action: String,
    reason: String, screenApp: String, invocation: WorkflowInvocation
  ) {
    self.runID = runID
    self.workflowID = workflowID
    self.workflowName = workflowName
    self.stepIndex = stepIndex
    self.action = action
    self.reason = reason
    self.screenApp = screenApp
    self.invocation = invocation
    self.isUnattended = invocation.source.isUnattended
  }
}

public enum WorkflowNotificationKind: String, Equatable, Sendable {
  case completed
  case stopped
  case failed
  case refused
  case needsApproval
  case declined
  case cancelled
  case invalid
}

public struct WorkflowNotification: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let workflowID: UUID?
  public let runID: UUID?
  public let kind: WorkflowNotificationKind
  public let title: String
  public let body: String
  public let createdAt: Date

  public init(
    id: UUID = UUID(), workflowID: UUID?, runID: UUID?, kind: WorkflowNotificationKind,
    title: String, body: String, createdAt: Date
  ) {
    self.id = id
    self.workflowID = workflowID
    self.runID = runID
    self.kind = kind
    self.title = title
    self.body = body
    self.createdAt = createdAt
  }
}

public struct WorkflowStepOutcome: Equatable, Sendable {
  public enum Status: Equatable, Sendable {
    case notRun
    case completed
    case skipped
    case failed(String)
    case refused(String)
    case needsApproval(String)
    case declined
  }

  public let index: Int
  public let action: String
  public var status: Status
  public var attempts: Int

  public init(index: Int, action: String, status: Status = .notRun, attempts: Int = 0) {
    self.index = index
    self.action = action
    self.status = status
    self.attempts = attempts
  }
}

public struct WorkflowRunResult: Identifiable, Equatable, Sendable {
  public enum Outcome: Equatable, Sendable {
    case completed
    case stopped(String)
    case failed(stepIndex: Int, reason: String)
    case refused(stepIndex: Int, reason: String)
    case needsApproval(stepIndex: Int, action: String, reason: String)
    case declined(stepIndex: Int, action: String)
    case cancelled
    case invalid(String)
  }

  public let id: UUID
  public let workflowID: UUID
  public let workflowName: String
  public let invocation: WorkflowInvocation
  public let startedAt: Date
  public let finishedAt: Date
  public let outcome: Outcome
  public let steps: [WorkflowStepOutcome]

  public var runID: UUID { id }
  public var succeeded: Bool { outcome == .completed }

  public var summaryText: String {
    switch outcome {
    case .completed: return "Completed."
    case .stopped(let reason): return reason
    case .failed(_, let reason): return "Failed: \(reason)"
    case .refused(_, let reason): return "Refused: \(reason)"
    case .needsApproval(_, let action, let reason): return "\(action) needs approval: \(reason)"
    case .declined(_, let action): return "\(action) was declined."
    case .cancelled: return "Cancelled."
    case .invalid(let reason): return "Invalid: \(reason)"
    }
  }

  public init(
    id: UUID, workflowID: UUID, workflowName: String, invocation: WorkflowInvocation,
    startedAt: Date, finishedAt: Date, outcome: Outcome, steps: [WorkflowStepOutcome]
  ) {
    self.id = id
    self.workflowID = workflowID
    self.workflowName = workflowName
    self.invocation = invocation
    self.startedAt = startedAt
    self.finishedAt = finishedAt
    self.outcome = outcome
    self.steps = steps
  }
}

/// Closures supplied by the app. The runtime never reaches into shared app singletons.
@MainActor public struct WorkflowRuntimeHooks {
  public var observe: @MainActor () async throws -> ScreenState
  public var perform: @MainActor (AgentStep, ScreenState) async throws -> Void
  public var approvals: @MainActor () -> Approvals
  public var safetyCheck: @MainActor (WorkflowSafetyContext) -> AgentPolicy.Verdict
  public var requestApproval: @MainActor (WorkflowApprovalRequest) async -> WorkflowApprovalDecision
  public var intervene: @MainActor (WorkflowIntervention) async -> WorkflowInterventionResponse
  public var notify: @MainActor (WorkflowNotification) async -> Void
  public var now: @MainActor () -> Date

  public init(
    observe: @escaping @MainActor () async throws -> ScreenState,
    perform: @escaping @MainActor (AgentStep, ScreenState) async throws -> Void,
    approvals: @escaping @MainActor () -> Approvals = { Approvals() },
    safetyCheck: @escaping @MainActor (WorkflowSafetyContext) -> AgentPolicy.Verdict = {
      WorkflowSafety.defaultCheck($0)
    },
    requestApproval: @escaping @MainActor (WorkflowApprovalRequest) async -> WorkflowApprovalDecision = {
      _ in .deferred(reason: "Approval is required before this step can run.")
    },
    intervene: @escaping @MainActor (WorkflowIntervention) async -> WorkflowInterventionResponse = {
      _ in .stop
    },
    notify: @escaping @MainActor (WorkflowNotification) async -> Void = { _ in },
    now: @escaping @MainActor () -> Date = { Date() }
  ) {
    self.observe = observe
    self.perform = perform
    self.approvals = approvals
    self.safetyCheck = safetyCheck
    self.requestApproval = requestApproval
    self.intervene = intervene
    self.notify = notify
    self.now = now
  }
}

/// Deterministic replay of a validated workflow. No model decides steps; every action is checked
/// by the safety closure and every confirmation goes to `requestApproval`, including unattended
/// runs. Missing targets and failed steps go to `intervene` for retry, skip or stop.
@MainActor public struct WorkflowRuntime {
  public let hooks: WorkflowRuntimeHooks

  public init(hooks: WorkflowRuntimeHooks) {
    self.hooks = hooks
  }

  public func run(
    _ definition: WorkflowDefinition,
    parameters: [String: String] = [:],
    invocation: WorkflowInvocation? = nil,
    runID: UUID = UUID()
  ) async -> WorkflowRunResult {
    let startedAt = hooks.now()
    let resolvedInvocation =
      invocation ?? WorkflowInvocation(source: .manual, occurredAt: startedAt, workflowID: definition.id)
    let workflow: WorkflowDefinition
    do {
      workflow = try definition.validated()
    } catch {
      return WorkflowRunResult(
        id: runID, workflowID: definition.id,
        workflowName: ScreenState.clean(definition.name, 60), invocation: resolvedInvocation,
        startedAt: startedAt, finishedAt: hooks.now(), outcome: .invalid(error.localizedDescription),
        steps: [])
    }
    let initialSteps = workflow.actions.enumerated().map { index, action in
      WorkflowStepOutcome(index: index, action: action.summary)
    }
    guard workflow.isRunnable else {
      return await conclude(
        workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
        outcome: .invalid("Workflow “\(workflow.name)” is disabled or awaiting review."),
        steps: initialSteps)
    }

    let allowedKeys = Set(workflow.parameters.map(\.key))
    if let unknown = parameters.keys.sorted().first(where: { !allowedKeys.contains($0) }) {
      return await conclude(
        workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
        outcome: .invalid("Unknown parameter “\(unknown)”."), steps: initialSteps)
    }

    var values: [String: String] = [:]
    var supplied = parameters
    parameterLoop: for parameter in workflow.parameters {
      var attempts = 0
      while true {
        attempts += 1
        if attempts > 8 {
          return await conclude(
            workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
            outcome: .invalid("Could not resolve parameter “\(parameter.label)”."),
            steps: initialSteps)
        }
        let candidate: String?
        if let provided = supplied[parameter.key] {
          candidate = provided
        } else if !parameter.defaultValue.isEmpty {
          candidate = parameter.defaultValue
        } else if !parameter.isRequired {
          candidate = ""
        } else {
          candidate = nil
        }
        if let candidate {
          do {
            values[parameter.key] = try parameter.validatedValue(candidate)
            continue parameterLoop
          } catch let problem as Problem {
            let response = await hooks.intervene(
              .invalidParameter(
                key: parameter.key, label: parameter.label, reason: problem.localizedDescription))
            switch response {
            case .provideValue(let value):
              supplied[parameter.key] = value
              continue
            case .skip:
              values[parameter.key] = ""
              continue parameterLoop
            case .retry:
              continue
            case .stop:
              return await conclude(
                workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
                outcome: .stopped("Stopped while asking for \(parameter.label)."),
                steps: initialSteps)
            case .cancel:
              return await conclude(
                workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
                outcome: .cancelled, steps: initialSteps)
            }
          } catch {
            return await conclude(
              workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
              outcome: .invalid(error.localizedDescription), steps: initialSteps)
          }
        } else {
          let response = await hooks.intervene(
            .missingParameter(key: parameter.key, label: parameter.label))
          switch response {
          case .provideValue(let value):
            supplied[parameter.key] = value
            continue
          case .skip:
            values[parameter.key] = ""
            continue parameterLoop
          case .retry:
            continue
          case .stop:
            return await conclude(
              workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
              outcome: .stopped("Stopped while asking for \(parameter.label)."),
              steps: initialSteps)
          case .cancel:
            return await conclude(
              workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
              outcome: .cancelled, steps: initialSteps)
          }
        }
      }
    }

    var steps = initialSteps
    var granted: Set<String> = [workflow.target]
    var expectedApp: String? = workflow.target
    var needsBrowserGrant = false
    var finalOutcome: WorkflowRunResult.Outcome = .completed
    var ended = false

    actionLoop: for (index, action) in workflow.actions.enumerated() {
      if Task.isCancelled {
        finalOutcome = .cancelled
        ended = true
        break actionLoop
      }
      var attempts = 0
      var stepFinished = false

      stepLoop: while !stepFinished {
        if Task.isCancelled {
          finalOutcome = .cancelled
          ended = true
          break actionLoop
        }
        attempts += 1
        steps[index].attempts = attempts
        if attempts > 4 {
          finalOutcome = .failed(
            stepIndex: index, reason: "Stopped after repeated attempts at \(action.summary).")
          ended = true
          break actionLoop
        }

        let rendered: WorkflowAction
        do {
          rendered = try renderAction(action, values: values)
        } catch {
          let reason = ScreenState.clean(error.localizedDescription, 160)
          steps[index].status = .failed(reason)
          finalOutcome = .failed(stepIndex: index, reason: reason)
          ended = true
          break actionLoop
        }

        let screen: ScreenState
        do {
          screen = try await hooks.observe()
        } catch is CancellationError {
          finalOutcome = .cancelled
          ended = true
          break actionLoop
        } catch {
          let reason = "Could not read the screen: " + ScreenState.clean(error.localizedDescription, 140)
          steps[index].status = .failed(reason)
          let response = await hooks.intervene(
            .stepFailed(stepIndex: index, action: action.summary, reason: reason))
          switch response {
          case .retry:
            continue stepLoop
          case .skip:
            steps[index].status = .skipped
            stepFinished = true
            break stepLoop
          case .cancel:
            finalOutcome = .cancelled
            ended = true
            break actionLoop
          case .stop, .provideValue(_):
            finalOutcome = .stopped("Stopped at step \(index + 1): \(reason)")
            ended = true
            break actionLoop
          }
        }

        if needsBrowserGrant {
          if screen.isBrowser { granted.insert(screen.app) }
          expectedApp = screen.app
          needsBrowserGrant = false
        }

        let prepared = prepareStep(
          rendered, on: screen, expectedApp: expectedApp, stepIndex: index, summary: action.summary)
        var step: AgentStep = .wait
        switch prepared {
        case .refused(let reason):
          steps[index].status = .refused(reason)
          finalOutcome = .refused(stepIndex: index, reason: reason)
          ended = true
          break actionLoop
        case .intervention(let intervention):
          let response = await hooks.intervene(intervention)
          switch response {
          case .retry:
            continue stepLoop
          case .skip:
            steps[index].status = .skipped
            stepFinished = true
            break stepLoop
          case .cancel:
            finalOutcome = .cancelled
            ended = true
            break actionLoop
          case .stop, .provideValue(_):
            let reason = ScreenState.clean(intervention.summary, 160)
            steps[index].status = .failed(reason)
            finalOutcome = .stopped("Stopped at step \(index + 1): \(reason)")
            ended = true
            break actionLoop
          }
        case .ready(let readyStep):
          step = readyStep
        }

        let context = WorkflowSafetyContext(
          step: step, screen: screen, goal: workflow.name, granted: granted,
          approvals: hooks.approvals(), workflowID: workflow.id, workflowName: workflow.name,
          invocation: resolvedInvocation, stepIndex: index, actionSummary: action.summary)
        switch hooks.safetyCheck(context) {
        case .allow:
          break
        case .refuse(let reason):
          let safeReason = ScreenState.clean(reason, 160)
          steps[index].status = .refused(safeReason)
          finalOutcome = .refused(stepIndex: index, reason: safeReason)
          ended = true
          break actionLoop
        case .confirm(let reason):
          let safeReason = ScreenState.clean(reason, 160)
          let request = WorkflowApprovalRequest(
            runID: runID, workflowID: workflow.id, workflowName: workflow.name, stepIndex: index,
            action: action.summary, reason: safeReason, screenApp: screen.app,
            invocation: resolvedInvocation)
          let decision = await hooks.requestApproval(request)
          switch decision {
          case .approved:
            // The policy, profile, read-only mode or site rules may have changed while the
            // approval sheet was open. Re-run the safety gate before any mutation.
            if case .refuse(let reason) = hooks.safetyCheck(context) {
              let safeReason = ScreenState.clean(reason, 160)
              steps[index].status = .refused(safeReason)
              finalOutcome = .refused(stepIndex: index, reason: safeReason)
              ended = true
              break actionLoop
            }
          case .denied(_):
            steps[index].status = .declined
            finalOutcome = .declined(stepIndex: index, action: action.summary)
            ended = true
            break actionLoop
          case .deferred(let why):
            let text = why.map { ScreenState.clean($0, 160) } ?? "Approval is required."
            steps[index].status = .needsApproval(text)
            finalOutcome = .needsApproval(
              stepIndex: index, action: action.summary, reason: text)
            ended = true
            break actionLoop
          }
        }

        if case .open(let app) = step, !granted.contains(app) {
          granted.insert(app)
        }
        do {
          try await hooks.perform(step, screen)
        } catch is CancellationError {
          finalOutcome = .cancelled
          ended = true
          break actionLoop
        } catch {
          let reason = ScreenState.clean(error.localizedDescription, 160)
          steps[index].status = .failed(reason)
          let response = await hooks.intervene(
            .stepFailed(stepIndex: index, action: action.summary, reason: reason))
          switch response {
          case .retry:
            continue stepLoop
          case .skip:
            steps[index].status = .skipped
            stepFinished = true
            break stepLoop
          case .cancel:
            finalOutcome = .cancelled
            ended = true
            break actionLoop
          case .stop, .provideValue(_):
            finalOutcome = .stopped("Stopped at step \(index + 1): \(reason)")
            ended = true
            break actionLoop
          }
        }

        if Task.isCancelled {
          finalOutcome = .cancelled
          ended = true
          break actionLoop
        }
        switch rendered {
        case .openApp(let app):
          expectedApp = app
        case .search(_), .openURL(_):
          needsBrowserGrant = true
          expectedApp = nil
        default:
          expectedApp = screen.app
        }
        steps[index].status = .completed
        stepFinished = true
      }
    }
    if !ended { finalOutcome = .completed }
    return await conclude(
      workflow: workflow, invocation: resolvedInvocation, runID: runID, startedAt: startedAt,
      outcome: finalOutcome, steps: steps)
  }

  /// Runs a quicklink: workflow references run that workflow; URL/app quicklinks become a one-step
  /// workflow so they still pass through the same safety checks and approvals.
  public func run(
    _ quicklink: Quicklink,
    in library: WorkflowLibrary,
    parameters: [String: String] = [:],
    invocation: WorkflowInvocation? = nil,
    runID: UUID = UUID()
  ) async -> WorkflowRunResult {
    let startedAt = hooks.now()
    let sourceInvocation =
      invocation
      ?? WorkflowInvocation(
        source: .quicklink(quicklink.id), occurredAt: startedAt, workflowID: quicklink.id)
    do {
      let clean = try quicklink.validated()
      guard clean.isRunnable else {
        return await conclude(
          workflow: WorkflowDefinition(
            id: clean.id, name: clean.name, target: "Safari", actions: [.scroll("down")],
            isEnabled: false, trust: .reviewedImport, createdAt: startedAt, updatedAt: startedAt),
          invocation: sourceInvocation, runID: runID, startedAt: startedAt,
          outcome: .invalid("Quicklink “\(clean.name)” is disabled or awaiting review."),
          steps: [])
      }
      switch clean.action {
      case .workflow(let id):
        guard let workflow = library.workflows.first(where: { $0.id == id }) else {
          return await conclude(
            workflow: WorkflowDefinition(
              id: clean.id, name: clean.name, target: "Safari", actions: [.scroll("down")],
              isEnabled: false, trust: .reviewedImport, createdAt: startedAt, updatedAt: startedAt),
            invocation: sourceInvocation, runID: runID, startedAt: startedAt,
            outcome: .invalid("Quicklink target workflow is missing."), steps: [])
        }
        return await run(
          workflow, parameters: parameters, invocation: sourceInvocation, runID: runID)
      case .url(let url):
        let workflow = WorkflowDefinition(
          id: clean.id, name: clean.name, target: "Safari", actions: [.openURL(url)],
          notifications: .onFailure, isEnabled: true, trust: clean.trust,
          createdAt: clean.createdAt, updatedAt: clean.updatedAt)
        return await run(
          workflow, parameters: parameters, invocation: sourceInvocation, runID: runID)
      case .openApp(let app):
        let workflow = WorkflowDefinition(
          id: clean.id, name: clean.name, target: app, actions: [.openApp(app)],
          notifications: .onFailure, isEnabled: true, trust: clean.trust,
          createdAt: clean.createdAt, updatedAt: clean.updatedAt)
        return await run(
          workflow, parameters: parameters, invocation: sourceInvocation, runID: runID)
      }
    } catch {
      return WorkflowRunResult(
        id: runID, workflowID: quicklink.id, workflowName: ScreenState.clean(quicklink.name, 60),
        invocation: sourceInvocation, startedAt: startedAt, finishedAt: hooks.now(),
        outcome: .invalid(error.localizedDescription), steps: [])
    }
  }

  private enum PreparedStep {
    case ready(AgentStep)
    case intervention(WorkflowIntervention)
    case refused(String)
  }

  private func renderAction(
    _ action: WorkflowAction, values: [String: String]
  ) throws -> WorkflowAction {
    switch action {
    case .openApp(let app):
      return .openApp(app)
    case .search(let template):
      let raw = try WorkflowTemplate.render(template, values: values)
      let query = try WebSearch.validatedQuery(raw)
      return .search(query)
    case .openURL(let url):
      return .openURL(url)
    case .shortcut(let name):
      guard WorkflowAction.supportedShortcutNames.contains(name) else {
        throw Problem("Unsupported shortcut.")
      }
      return .shortcut(name)
    case .scroll(let direction):
      guard ["up", "down"].contains(direction) else {
        throw Problem("Unsupported scroll direction.")
      }
      return .scroll(direction)
    case .click(let template, let kind):
      let raw = try WorkflowTemplate.render(template, values: values)
      let label = try WorkflowValidation.text(raw, max: 120, what: "Control label")
      return .click(label: label, kind: kind)
    case .type(let labelTemplate, let kind, let valueTemplate, let submit):
      let rawLabel = try WorkflowTemplate.render(labelTemplate, values: values)
      let label = try WorkflowValidation.text(rawLabel, max: 120, what: "Field label")
      guard !WorkflowValidation.isSensitiveControlLabel(label) else {
        throw Problem("Password fields are off limits.")
      }
      let value = try WorkflowTemplate.render(valueTemplate, values: values)
      guard !value.isEmpty else {
        throw Problem("Typed value is empty.")
      }
      guard !WorkflowValidation.hasUnsupportedCharacters(value) else {
        throw Problem("Typed value contains unsupported characters.")
      }
      guard value.count <= 2000 else {
        throw Problem("Typed value is too long.")
      }
      return .type(label: label, kind: kind, value: value, submit: submit)
    }
  }

  private func prepareStep(
    _ action: WorkflowAction, on screen: ScreenState, expectedApp: String?, stepIndex: Int,
    summary: String
  ) -> PreparedStep {
    switch action {
    case .openApp(let app):
      return .ready(.open(app))
    case .search(let query):
      return .ready(.search(query))
    case .openURL(let url):
      return .ready(.url(url))
    case .shortcut(let name):
      if let mismatch = appMismatch(
        screen: screen, expectedApp: expectedApp, stepIndex: stepIndex, summary: summary)
      {
        return .intervention(mismatch)
      }
      if AgentPolicy.isBlocked(app: screen.app) {
        return .refused("\(screen.app) is off limits to the agent.")
      }
      guard let key = Self.agentKey(for: name) else {
        return .refused("That shortcut is not available.")
      }
      return .ready(.press(key))
    case .scroll(let direction):
      if let mismatch = appMismatch(
        screen: screen, expectedApp: expectedApp, stepIndex: stepIndex, summary: summary)
      {
        return .intervention(mismatch)
      }
      if AgentPolicy.isBlocked(app: screen.app) {
        return .refused("\(screen.app) is off limits to the agent.")
      }
      return .ready(.scroll(direction))
    case .click(let label, let kind):
      if let mismatch = appMismatch(
        screen: screen, expectedApp: expectedApp, stepIndex: stepIndex, summary: summary)
      {
        return .intervention(mismatch)
      }
      if AgentPolicy.isBlocked(app: screen.app) {
        return .refused("\(screen.app) is off limits to the agent.")
      }
      switch resolveControl(
        label, kind: kind, on: screen, stepIndex: stepIndex, summary: summary)
      {
      case .failure(let intervention):
        return .intervention(intervention)
      case .success(let control):
        if control.isSecure {
          return .refused("Password fields are off limits.")
        }
        return .ready(.click(control.id))
      }
    case .type(let label, let kind, let value, let submit):
      if let mismatch = appMismatch(
        screen: screen, expectedApp: expectedApp, stepIndex: stepIndex, summary: summary)
      {
        return .intervention(mismatch)
      }
      if AgentPolicy.isBlocked(app: screen.app) {
        return .refused("\(screen.app) is off limits to the agent.")
      }
      guard !WorkflowValidation.isSensitiveControlLabel(label) else {
        return .refused("Password fields are off limits.")
      }
      switch resolveControl(
        label, kind: kind, on: screen, stepIndex: stepIndex, summary: summary)
      {
      case .failure(let intervention):
        return .intervention(intervention)
      case .success(let control):
        if control.isSecure || WorkflowValidation.isSensitiveControlLabel(control.label) {
          return .refused("Password fields are off limits.")
        }
        guard control.acceptsText else {
          return .intervention(
            .targetNotUsable(
              stepIndex: stepIndex, action: summary, app: screen.app,
              reason: "That control does not accept text."))
        }
        return .ready(.type(id: control.id, text: value, submit: submit))
      }
    }
  }

  private enum ControlResolution {
    case success(ScreenControl)
    case failure(WorkflowIntervention)
  }

  private func resolveControl(
    _ label: String, kind: ScreenControl.Kind?, on screen: ScreenState, stepIndex: Int,
    summary: String
  ) -> ControlResolution {
    let matches = screen.controls.filter { control in
      let sameLabel =
        control.label.trimmingCharacters(in: .whitespacesAndNewlines)
        .compare(label, options: [.caseInsensitive]) == .orderedSame
      return sameLabel && (kind == nil || control.kind == kind)
    }
    if matches.isEmpty {
      return .failure(
        .targetNotFound(stepIndex: stepIndex, action: summary, app: screen.app))
    }
    if matches.count > 1 {
      return .failure(
        .targetAmbiguous(
          stepIndex: stepIndex, action: summary, app: screen.app, matches: matches.count))
    }
    return .success(matches[0])
  }

  private func appMismatch(
    screen: ScreenState, expectedApp: String?, stepIndex: Int, summary: String
  ) -> WorkflowIntervention? {
    guard let expectedApp,
      screen.app.caseInsensitiveCompare(expectedApp) != .orderedSame
    else { return nil }
    return .unexpectedApp(
      stepIndex: stepIndex, action: summary, expected: expectedApp, actual: screen.app)
  }

  private static func agentKey(for shortcut: String) -> AgentKey? {
    switch shortcut {
    case "newTab": return .newTab
    case "find": return .find
    case "reload": return .reload
    case "back": return .back
    case "address": return .address
    case "new": return .new
    default: return nil
    }
  }

  private func conclude(
    workflow: WorkflowDefinition, invocation: WorkflowInvocation, runID: UUID, startedAt: Date,
    outcome: WorkflowRunResult.Outcome, steps: [WorkflowStepOutcome]
  ) async -> WorkflowRunResult {
    let result = WorkflowRunResult(
      id: runID, workflowID: workflow.id, workflowName: workflow.name, invocation: invocation,
      startedAt: startedAt, finishedAt: hooks.now(), outcome: outcome, steps: steps)
    await notifyIfNeeded(workflow: workflow, result: result)
    return result
  }

  private func notifyIfNeeded(workflow: WorkflowDefinition, result: WorkflowRunResult) async {
    let isSuccess = result.outcome == .completed
    let shouldNotify: Bool
    switch workflow.notifications {
    case .never: shouldNotify = false
    case .always: shouldNotify = true
    case .onFailure: shouldNotify = !isSuccess
    }
    guard shouldNotify else { return }
    let kind: WorkflowNotificationKind
    let detail: String
    switch result.outcome {
    case .completed:
      kind = .completed
      detail = "Completed."
    case .stopped(let reason):
      kind = .stopped
      detail = reason
    case .failed(_, let reason):
      kind = .failed
      detail = reason
    case .refused(_, let reason):
      kind = .refused
      detail = reason
    case .needsApproval(_, let action, let reason):
      kind = .needsApproval
      detail = "\(action) needs approval: \(reason)"
    case .declined(_, let action):
      kind = .declined
      detail = "\(action) was declined."
    case .cancelled:
      kind = .cancelled
      detail = "Cancelled."
    case .invalid(let reason):
      kind = .invalid
      detail = reason
    }
    let title = "Workflow “\(ScreenState.clean(workflow.name, 60))”"
    let body = ScreenState.clean(detail, 240)
    let notification = WorkflowNotification(
      workflowID: workflow.id, runID: result.id, kind: kind, title: title, body: body,
      createdAt: result.finishedAt)
    await hooks.notify(notification)
  }
}

public struct QueuedWorkflowRun: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let workflowID: UUID
  public let workflowName: String
  public let parameters: [String: String]
  public let invocation: WorkflowInvocation
  public let enqueuedAt: Date

  public init(
    id: UUID = UUID(), workflowID: UUID, workflowName: String,
    parameters: [String: String] = [:], invocation: WorkflowInvocation, enqueuedAt: Date
  ) {
    self.id = id
    self.workflowID = workflowID
    self.workflowName = workflowName
    self.parameters = parameters
    self.invocation = invocation
    self.enqueuedAt = enqueuedAt
  }

  public var isUnattended: Bool { invocation.source.isUnattended }
}

public enum WorkflowQueueStatus: Equatable, Sendable {
  case pending
  case running
  case awaitingApproval(stepIndex: Int, action: String, reason: String)
  case finished(WorkflowRunResult.Outcome)
}

public struct WorkflowQueueEntry: Identifiable, Equatable, Sendable {
  public var id: UUID { run.id }
  public let run: QueuedWorkflowRun
  public var status: WorkflowQueueStatus

  public init(run: QueuedWorkflowRun, status: WorkflowQueueStatus) {
    self.run = run
    self.status = status
  }
}

public enum WorkflowQueueAdmission: Equatable, Sendable {
  case enqueued(UUID)
  case duplicate(UUID)
  case full
}

/// In-memory FIFO queue. Sensitive parameters stay in memory only and are never persisted.
@MainActor public final class WorkflowRunQueue {
  public let maximumPending: Int
  public let deduplicatesWorkflows: Bool
  public private(set) var entries: [WorkflowQueueEntry] = []

  public init(maximumPending: Int = 25, deduplicatesWorkflows: Bool = true) {
    self.maximumPending = max(1, maximumPending)
    self.deduplicatesWorkflows = deduplicatesWorkflows
  }

  public var pendingCount: Int { entries.filter { $0.status == .pending }.count }

  public var activeCount: Int {
    entries.filter { entry in
      switch entry.status {
      case .pending, .running, .awaitingApproval(_, _, _): return true
      case .finished: return false
      }
    }.count
  }

  public var awaitingApprovalCount: Int {
    entries.filter { entry in
      if case .awaitingApproval(_, _, _) = entry.status { return true }
      return false
    }.count
  }

  @discardableResult
  public func enqueue(
    workflow: WorkflowDefinition,
    parameters: [String: String] = [:],
    invocation: WorkflowInvocation? = nil,
    now: Date = Date()
  ) throws -> WorkflowQueueAdmission {
    let clean = try workflow.validated()
    guard clean.isRunnable else {
      throw Problem("Workflow is disabled or awaiting review.")
    }
    let keys = Set(clean.parameters.map(\.key))
    if let unknown = parameters.keys.sorted().first(where: { !keys.contains($0) }) {
      throw Problem("Unknown parameter “\(unknown)”.")
    }
    if deduplicatesWorkflows {
      for entry in entries where entry.run.workflowID == clean.id {
        switch entry.status {
        case .pending, .running, .awaitingApproval(_, _, _):
          return .duplicate(entry.run.id)
        case .finished(_):
          break
        }
      }
    }
    guard activeCount < maximumPending else { return .full }
    let resolvedInvocation =
      invocation ?? WorkflowInvocation(source: .manual, occurredAt: now, workflowID: clean.id)
    let run = QueuedWorkflowRun(
      workflowID: clean.id, workflowName: clean.name, parameters: parameters,
      invocation: resolvedInvocation, enqueuedAt: now)
    entries.append(WorkflowQueueEntry(run: run, status: .pending))
    return .enqueued(run.id)
  }

  /// Runs pending items in FIFO order using the supplied executor closure. Items that need approval
  /// stay in the queue as `awaitingApproval` and are not run automatically.
  public func drain(
    using execute: @MainActor (QueuedWorkflowRun) async -> WorkflowRunResult
  ) async -> [WorkflowRunResult] {
    var results: [WorkflowRunResult] = []
    while let index = entries.firstIndex(where: { $0.status == .pending }) {
      entries[index].status = .running
      let run = entries[index].run
      let result = await execute(run)
      if let current = entries.firstIndex(where: { $0.run.id == run.id }) {
        switch result.outcome {
        case .needsApproval(let stepIndex, let action, let reason):
          entries[current].status = .awaitingApproval(
            stepIndex: stepIndex, action: action, reason: reason)
        default:
          entries[current].status = .finished(result.outcome)
        }
      }
      results.append(result)
    }
    // Keep recent history bounded without dropping active entries.
    while entries.count > 200, let finished = entries.firstIndex(where: {
      if case .finished(_) = $0.status { return true }
      return false
    }) {
      entries.remove(at: finished)
    }
    return results
  }

  @discardableResult
  public func remove(id: UUID) -> Bool {
    guard let index = entries.firstIndex(where: { $0.run.id == id }) else { return false }
    guard entries[index].status != .running else { return false }
    entries.remove(at: index)
    return true
  }

  public func clearFinished() {
    entries.removeAll {
      if case .finished(_) = $0.status { return true }
      return false
    }
  }

  public func entry(id: UUID) -> WorkflowQueueEntry? {
    entries.first { $0.run.id == id }
  }
}

/// Convenience coordinator wiring trigger evaluation, the in-memory queue and the runtime through
/// closures. `submitTask` lets an integrator hand queued runs to an existing task queue instead.
@MainActor public final class WorkflowAutomationCoordinator {
  public var library: WorkflowLibrary
  public let hooks: WorkflowRuntimeHooks
  public let queue: WorkflowRunQueue
  public private(set) var triggerEngine: WorkflowTriggerEngine
  public var submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)?

  public init(
    library: WorkflowLibrary,
    hooks: WorkflowRuntimeHooks,
    queue: WorkflowRunQueue? = nil,
    triggerEngine: WorkflowTriggerEngine = WorkflowTriggerEngine(),
    submitTask: (@MainActor (QueuedWorkflowRun) async -> WorkflowRunResult)? = nil
  ) {
    self.library = library
    self.hooks = hooks
    self.queue = queue ?? WorkflowRunQueue()
    self.triggerEngine = triggerEngine
    self.submitTask = submitTask
  }

  /// Evaluates an event and enqueues matching enabled, reviewed workflows.
  @discardableResult
  public func handle(
    _ event: WorkflowTriggerEvent, calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> [WorkflowInvocation] {
    let invocations = triggerEngine.ingest(event, library: library, calendar: calendar)
    var admitted: [WorkflowInvocation] = []
    for invocation in invocations {
      guard let workflowID = invocation.workflowID,
        let workflow = library.workflows.first(where: { $0.id == workflowID })
      else { continue }
      if let admission = try? queue.enqueue(
        workflow: workflow, invocation: invocation, now: event.occurredAt)
      {
        if case .enqueued(_) = admission { admitted.append(invocation) }
      }
    }
    return admitted
  }

  /// Drains the queue through `submitTask` when supplied, else through the built-in runtime.
  public func drain() async -> [WorkflowRunResult] {
    let runtime = WorkflowRuntime(hooks: hooks)
    let library = self.library
    let submitTask = self.submitTask
    return await queue.drain { run in
      if let submitTask {
        return await submitTask(run)
      }
      guard let workflow = library.workflows.first(where: { $0.id == run.workflowID }) else {
        return WorkflowRunResult(
          id: run.id, workflowID: run.workflowID, workflowName: run.workflowName,
          invocation: run.invocation, startedAt: run.enqueuedAt, finishedAt: hooks.now(),
          outcome: .invalid("Workflow was deleted before it ran."), steps: [])
      }
      return await runtime.run(
        workflow, parameters: run.parameters, invocation: run.invocation, runID: run.id)
    }
  }
}
