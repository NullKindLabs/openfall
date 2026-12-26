import Foundation

/// Explicit egress posture for every request. Local-only mode can never route to a cloud provider.
public enum ProviderEgressMode: String, Codable, CaseIterable, Identifiable, Sendable {
  case localOnly = "local-only"
  case hybrid = "hybrid"
  case cloud = "cloud"

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .localOnly: "Local only"
    case .hybrid: "Hybrid (local preferred)"
    case .cloud: "Cloud allowed"
    }
  }

  public var summary: String {
    switch self {
    case .localOnly:
      "Only loopback servers on this Mac are used. Cloud providers are blocked and fallback can never leave the machine."
    case .hybrid:
      "Local models are preferred. Cloud targets require an explicit permission for the task, session, or persistently."
    case .cloud:
      "Configured cloud and local providers may be used."
    }
  }
}

/// Permission token required before hybrid mode may route a request to a cloud provider.
public enum ProviderCloudPermission: Equatable, Codable, Sendable {
  case none
  case task(UUID)
  case session
  case persistent

  public func allows(taskID: UUID?) -> Bool {
    switch self {
    case .none:
      return false
    case .task(let permitted):
      return taskID != nil && permitted == taskID
    case .session, .persistent:
      return true
    }
  }

  public var summary: String {
    switch self {
    case .none: "No cloud permission for hybrid mode"
    case .task: "Cloud allowed for one specific task"
    case .session: "Cloud allowed for this session"
    case .persistent: "Cloud allowed persistently in hybrid mode"
    }
  }
}

public enum ProviderTaskKind: String, Codable, CaseIterable, Identifiable, Sendable {
  case general
  case reasoning
  case vision

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .general: "General"
    case .reasoning: "Reasoning"
    case .vision: "Vision"
    }
  }
}

/// Non-secret route target persisted in preferences.
public struct ProviderRouteTarget: Equatable, Codable, Sendable {
  public let account: ProviderAccountRef
  public let model: ModelDescriptor

  public init(account: ProviderAccountRef, model: ModelDescriptor) {
    self.account = account
    self.model = model
  }

  public init(selection: ModelSelection) {
    self.account = selection.account
    self.model = selection.model
  }

  public var selection: ModelSelection {
    ModelSelection(account: account, model: model)
  }

  public var summary: String {
    let base = "\(account.provider.shortName) · \(model.displayName)"
    if model.provider != account.provider { return "\(base) (provider mismatch)" }
    return base
  }
}

/// Per-task-kind and per-task-tag routing table. A nil route means use the active selection.
public struct ProviderModelRoutes: Equatable, Codable, Sendable {
  public var general: ProviderRouteTarget?
  public var reasoning: ProviderRouteTarget?
  public var vision: ProviderRouteTarget?
  public var perTask: [String: ProviderRouteTarget]

  public init(
    general: ProviderRouteTarget? = nil,
    reasoning: ProviderRouteTarget? = nil,
    vision: ProviderRouteTarget? = nil,
    perTask: [String: ProviderRouteTarget] = [:]
  ) {
    self.general = general
    self.reasoning = reasoning
    self.vision = vision
    var normalized: [String: ProviderRouteTarget] = [:]
    for (key, value) in perTask {
      normalized[Self.normalizeTaskKey(key) ?? key] = value
    }
    self.perTask = normalized
  }

  private enum CodingKeys: String, CodingKey {
    case general, reasoning, vision, perTask
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let general = try c.decodeIfPresent(ProviderRouteTarget.self, forKey: .general)
    let reasoning = try c.decodeIfPresent(ProviderRouteTarget.self, forKey: .reasoning)
    let vision = try c.decodeIfPresent(ProviderRouteTarget.self, forKey: .vision)
    let perTask = try c.decodeIfPresent([String: ProviderRouteTarget].self, forKey: .perTask) ?? [:]
    self.init(general: general, reasoning: reasoning, vision: vision, perTask: perTask)
  }

  public static func normalizeTaskKey(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return trimmed.isEmpty ? nil : trimmed
  }

  public var isEmpty: Bool {
    general == nil && reasoning == nil && vision == nil && perTask.isEmpty
  }

  public var allTargets: [ProviderRouteTarget] {
    var targets: [ProviderRouteTarget] = []
    if let general { targets.append(general) }
    if let reasoning { targets.append(reasoning) }
    if let vision { targets.append(vision) }
    targets.append(contentsOf: perTask.values)
    return targets
  }

  public func target(for kind: ProviderTaskKind, taskKey: String? = nil) -> (target: ProviderRouteTarget, origin: ProviderRouteOrigin)? {
    if let key = Self.normalizeTaskKey(taskKey) {
      if let target = perTask[key] ?? perTask.first(where: { Self.normalizeTaskKey($0.key) == key })?.value {
        return (target, .explicitTaskRoute)
      }
    }
    switch kind {
    case .general:
      if let general { return (general, .taskRoute) }
    case .reasoning:
      if let reasoning { return (reasoning, .taskRoute) }
    case .vision:
      if let vision { return (vision, .taskRoute) }
    }
    return nil
  }

  public mutating func setTarget(_ target: ProviderRouteTarget?, for kind: ProviderTaskKind) {
    switch kind {
    case .general: general = target
    case .reasoning: reasoning = target
    case .vision: vision = target
    }
  }

  public mutating func setTaskTarget(_ target: ProviderRouteTarget?, taskKey: String) {
    guard let key = Self.normalizeTaskKey(taskKey) else { return }
    if let target {
      perTask[key] = target
    } else {
      perTask.removeValue(forKey: key)
    }
  }

  public func target(forTaskKey taskKey: String) -> ProviderRouteTarget? {
    guard let key = Self.normalizeTaskKey(taskKey) else { return nil }
    return perTask[key] ?? perTask.first(where: { Self.normalizeTaskKey($0.key) == key })?.value
  }
}

/// Fallback is never implicit: the user must authorize it and explicitly list every fallback target.
public struct ProviderFallbackPolicy: Equatable, Codable, Sendable {
  public var isAuthorized: Bool
  /// Hybrid mode requires an explicit opt-in before an authorized fallback may go from local to cloud.
  public var allowCloudFallbackInHybrid: Bool
  public var authorizedTargets: [ProviderRouteTarget]

  public init(
    isAuthorized: Bool = false,
    allowCloudFallbackInHybrid: Bool = false,
    authorizedTargets: [ProviderRouteTarget] = []
  ) {
    self.isAuthorized = isAuthorized
    self.allowCloudFallbackInHybrid = allowCloudFallbackInHybrid
    self.authorizedTargets = authorizedTargets
  }

  public static let none = ProviderFallbackPolicy()

  public var hasAuthorizedTargets: Bool { isAuthorized && !authorizedTargets.isEmpty }

  public mutating func authorize(_ target: ProviderRouteTarget) {
    if !authorizedTargets.contains(target) {
      authorizedTargets.append(target)
    }
  }

  public mutating func remove(_ target: ProviderRouteTarget) {
    authorizedTargets.removeAll { $0 == target }
  }
}

public enum ProviderFailureStage: Equatable, Sendable {
  case beforeDispatch
  case afterDispatch
}

/// Authorizes fallback only before any request may have reached the provider.
public enum ProviderFallbackGate {
  public static func canFallback(
    policy: ProviderFallbackPolicy,
    after stage: ProviderFailureStage
  ) -> Bool {
    guard policy.isAuthorized, !policy.authorizedTargets.isEmpty else { return false }
    switch stage {
    case .beforeDispatch: return true
    case .afterDispatch: return false
    }
  }
}

public enum ProviderRouteOrigin: String, Codable, Equatable, Sendable {
  case explicitTaskRoute
  case taskRoute
  case activeSelection
  case authorizedFallback
}

public struct ProviderRouteDecision: Equatable, Sendable {
  public let selection: ModelSelection
  public let origin: ProviderRouteOrigin
  public let usedFallback: Bool

  public init(selection: ModelSelection, origin: ProviderRouteOrigin, usedFallback: Bool) {
    self.selection = selection
    self.origin = origin
    self.usedFallback = usedFallback
  }
}

public enum ProviderRoutingError: LocalizedError, Equatable, Sendable {
  case noSelection(ProviderTaskKind)
  case egressBlocked(Provider, ProviderEgressMode)
  case cloudPermissionRequired(Provider)
  case fallbackCloudNotAuthorized(Provider)
  case visionCapabilityRequired(Provider, String)
  case chatUnsupported(Provider, String)
  case invalidEndpoint(Provider, String)
  case selectionUnavailable(Provider, String)
  case providerMismatch(String)
  case budgetExceeded(String)

  public var errorDescription: String? {
    switch self {
    case .noSelection(let kind):
      "No model is available for \(kind.title.lowercased()) tasks. Configure a provider and model in Settings → AI."
    case .egressBlocked(let provider, let mode):
      "\(provider.shortName) is blocked in \(mode.title.lowercased()) mode. Only loopback local providers may run."
    case .cloudPermissionRequired(let provider):
      "Hybrid mode requires explicit permission before sending this task to \(provider.shortName)."
    case .fallbackCloudNotAuthorized(let provider):
      "Cloud fallback to \(provider.shortName) is not authorized in hybrid mode."
    case .visionCapabilityRequired(let provider, let modelID):
      "Model “\(modelID)” on \(provider.shortName) is not a verified vision-capable model."
    case .chatUnsupported(let provider, let modelID):
      "Model “\(modelID)” on \(provider.shortName) does not support chat."
    case .invalidEndpoint(let provider, let reason):
      "\(provider.shortName) endpoint is invalid: \(reason)"
    case .selectionUnavailable(let provider, let modelID):
      "\(provider.shortName) · \(modelID) is not configured or has no credential."
    case .providerMismatch(let reason):
      "Route target is invalid: \(reason)"
    case .budgetExceeded(let reason):
      reason
    }
  }
}

/// Deterministic, auditable model router. No fallback occurs unless explicitly authorized and listed.
public enum ProviderRouter {
  public static func select(
    activeSelection: ModelSelection?,
    taskKind: ProviderTaskKind,
    taskKey: String? = nil,
    routes: ProviderModelRoutes = ProviderModelRoutes(),
    fallbackPolicy: ProviderFallbackPolicy = .none,
    egressMode: ProviderEgressMode,
    cloudPermission: ProviderCloudPermission = .none,
    taskID: UUID? = nil,
    isAvailable: @Sendable (ModelSelection) -> Bool = { _ in true },
    budgetAllows: @Sendable (ModelSelection) -> String? = { _ in nil }
  ) -> Result<ProviderRouteDecision, ProviderRoutingError> {
    func evaluate(
      _ target: ProviderRouteTarget,
      origin: ProviderRouteOrigin,
      isFallback: Bool
    ) -> Result<ProviderRouteDecision, ProviderRoutingError> {
      let selection = target.selection
      guard target.account.provider == target.model.provider else {
        return .failure(.providerMismatch("account provider and model provider differ"))
      }
      do {
        _ = try ProviderEndpointResolver.baseURL(for: target.account)
      } catch {
        return .failure(.invalidEndpoint(target.account.provider, error.localizedDescription))
      }
      let isLocal = ProviderEndpointResolver.isLocalAccount(target.account)
      switch egressMode {
      case .localOnly:
        guard isLocal else {
          return .failure(.egressBlocked(target.account.provider, egressMode))
        }
      case .hybrid:
        if !isLocal {
          if isFallback && !fallbackPolicy.allowCloudFallbackInHybrid {
            return .failure(.fallbackCloudNotAuthorized(target.account.provider))
          }
          guard cloudPermission.allows(taskID: taskID) else {
            return .failure(.cloudPermissionRequired(target.account.provider))
          }
        }
      case .cloud:
        break
      }
      guard selection.model.capabilities.supportsChat else {
        return .failure(.chatUnsupported(target.account.provider, selection.modelID))
      }
      if taskKind == .vision {
        guard selection.model.isVerified,
          selection.model.capabilities.supportsImageInput
        else {
          return .failure(
            .visionCapabilityRequired(target.account.provider, selection.modelID))
        }
      }
      guard isAvailable(selection) else {
        return .failure(.selectionUnavailable(target.account.provider, selection.modelID))
      }
      if let blocker = budgetAllows(selection) {
        return .failure(.budgetExceeded(blocker))
      }
      return .success(
        ProviderRouteDecision(selection: selection, origin: origin, usedFallback: isFallback))
    }

    func attemptFallback(
      after primaryError: ProviderRoutingError
    ) -> Result<ProviderRouteDecision, ProviderRoutingError> {
      guard fallbackPolicy.isAuthorized, !fallbackPolicy.authorizedTargets.isEmpty else {
        return .failure(primaryError)
      }
      var lastError = primaryError
      for target in fallbackPolicy.authorizedTargets {
        switch evaluate(target, origin: .authorizedFallback, isFallback: true) {
        case .success(let decision):
          return .success(decision)
        case .failure(let error):
          lastError = error
        }
      }
      return .failure(lastError)
    }

    if let routed = routes.target(for: taskKind, taskKey: taskKey) {
      switch evaluate(routed.target, origin: routed.origin, isFallback: false) {
      case .success(let decision): return .success(decision)
      case .failure(let error): return attemptFallback(after: error)
      }
    }
    if let activeSelection {
      let target = ProviderRouteTarget(selection: activeSelection)
      switch evaluate(target, origin: .activeSelection, isFallback: false) {
      case .success(let decision): return .success(decision)
      case .failure(let error): return attemptFallback(after: error)
      }
    }
    return attemptFallback(after: .noSelection(taskKind))
  }
}
