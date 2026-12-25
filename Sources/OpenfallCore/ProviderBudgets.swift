import Foundation

/// Token usage reported by a provider response or inferred from an explicit connection test.
public struct ProviderTokenUsage: Equatable, Codable, Sendable {
  public let promptTokens: Int?
  public let completionTokens: Int?
  public let totalTokens: Int

  public init(promptTokens: Int? = nil, completionTokens: Int? = nil, totalTokens: Int? = nil) {
    let prompt = promptTokens.map { max(0, $0) }
    let completion = completionTokens.map { max(0, $0) }
    self.promptTokens = prompt
    self.completionTokens = completion
    if let totalTokens {
      self.totalTokens = max(0, totalTokens)
    } else {
      self.totalTokens = (prompt ?? 0) + (completion ?? 0)
    }
  }

  public var isEmpty: Bool { totalTokens == 0 && (promptTokens ?? 0) == 0 && (completionTokens ?? 0) == 0 }
}

/// Catalog pricing in USD. Nil rates mean the provider did not advertise that price.
public struct ModelPricing: Equatable, Codable, Sendable {
  public let inputUSDPerMillionTokens: Double?
  public let outputUSDPerMillionTokens: Double?
  public let requestUSD: Double?

  public init(
    inputUSDPerMillionTokens: Double? = nil,
    outputUSDPerMillionTokens: Double? = nil,
    requestUSD: Double? = nil
  ) {
    self.inputUSDPerMillionTokens = Self.normalized(inputUSDPerMillionTokens)
    self.outputUSDPerMillionTokens = Self.normalized(outputUSDPerMillionTokens)
    self.requestUSD = Self.normalized(requestUSD)
  }

  private static func normalized(_ value: Double?) -> Double? {
    guard let value, value.isFinite, value >= 0 else { return nil }
    return value
  }

  public var hasAnyRate: Bool {
    inputUSDPerMillionTokens != nil || outputUSDPerMillionTokens != nil || requestUSD != nil
  }

  /// Returns nil when pricing cannot honestly cover the reported token split.
  public func costUSD(for usage: ProviderTokenUsage) -> Double? {
    let requestCost = requestUSD ?? 0
    let hasInput = inputUSDPerMillionTokens != nil
    let hasOutput = outputUSDPerMillionTokens != nil
    if let prompt = usage.promptTokens, let completion = usage.completionTokens {
      if (prompt > 0 && !hasInput) || (completion > 0 && !hasOutput) {
        return requestUSD == nil ? nil : requestCost
      }
      let inputCost = Double(prompt) / 1_000_000 * (inputUSDPerMillionTokens ?? 0)
      let outputCost = Double(completion) / 1_000_000 * (outputUSDPerMillionTokens ?? 0)
      return inputCost + outputCost + requestCost
    }
    // Only a total is available. Use the highest advertised token rate as a conservative estimate.
    let rates = [inputUSDPerMillionTokens, outputUSDPerMillionTokens].compactMap { $0 }
    guard let rate = rates.max() else {
      return requestUSD == nil ? nil : requestCost
    }
    return Double(usage.totalTokens) / 1_000_000 * rate + requestCost
  }

  /// Worst-case estimate for an unknown token split at a known token count.
  public func conservativeCostUSD(forTokens tokens: Int) -> Double? {
    guard tokens > 0 else { return requestUSD }
    let rates = [inputUSDPerMillionTokens, outputUSDPerMillionTokens].compactMap { $0 }
    guard let rate = rates.max() else { return requestUSD }
    return Double(tokens) / 1_000_000 * rate + (requestUSD ?? 0)
  }
}

/// User-configured cost and token caps. All caps are optional; nil means unlimited.
public struct ProviderBudgetPolicy: Equatable, Codable, Sendable {
  public var maxTokensPerTask: Int?
  public var maxTokensPerDay: Int?
  public var maxTokensPerMonth: Int?
  public var maxCostUSDPerTask: Double?
  public var maxCostUSDPerDay: Double?
  public var maxCostUSDPerMonth: Double?
  /// When false (default), cost limits fail closed if a model has no pricing metadata.
  public var allowUnknownCost: Bool

  public init(
    maxTokensPerTask: Int? = nil,
    maxTokensPerDay: Int? = nil,
    maxTokensPerMonth: Int? = nil,
    maxCostUSDPerTask: Double? = nil,
    maxCostUSDPerDay: Double? = nil,
    maxCostUSDPerMonth: Double? = nil,
    allowUnknownCost: Bool = false
  ) {
    self.maxTokensPerTask = maxTokensPerTask
    self.maxTokensPerDay = maxTokensPerDay
    self.maxTokensPerMonth = maxTokensPerMonth
    self.maxCostUSDPerTask = maxCostUSDPerTask
    self.maxCostUSDPerDay = maxCostUSDPerDay
    self.maxCostUSDPerMonth = maxCostUSDPerMonth
    self.allowUnknownCost = allowUnknownCost
  }

  public static let unlimited = ProviderBudgetPolicy()

  public var hasTokenLimits: Bool {
    maxTokensPerTask != nil || maxTokensPerDay != nil || maxTokensPerMonth != nil
  }

  public var hasCostLimits: Bool {
    maxCostUSDPerTask != nil || maxCostUSDPerDay != nil || maxCostUSDPerMonth != nil
  }

  public var hasAnyLimit: Bool { hasTokenLimits || hasCostLimits }
}

public struct ProviderBudgetSnapshot: Equatable, Sendable {
  public let policy: ProviderBudgetPolicy
  public let taskTokens: Int
  public let dayTokens: Int
  public let monthTokens: Int
  public let taskCostUSD: Double
  public let dayCostUSD: Double
  public let monthCostUSD: Double
  public let hasUnknownCostUsage: Bool

  public var remainingTaskTokens: Int? {
    guard let limit = policy.maxTokensPerTask else { return nil }
    return max(0, limit - taskTokens)
  }

  public var remainingDayTokens: Int? {
    guard let limit = policy.maxTokensPerDay else { return nil }
    return max(0, limit - dayTokens)
  }

  public var remainingMonthTokens: Int? {
    guard let limit = policy.maxTokensPerMonth else { return nil }
    return max(0, limit - monthTokens)
  }

  public var remainingTaskCostUSD: Double? {
    guard let limit = policy.maxCostUSDPerTask else { return nil }
    return max(0, limit - taskCostUSD)
  }

  public var remainingDayCostUSD: Double? {
    guard let limit = policy.maxCostUSDPerDay else { return nil }
    return max(0, limit - dayCostUSD)
  }

  public var remainingMonthCostUSD: Double? {
    guard let limit = policy.maxCostUSDPerMonth else { return nil }
    return max(0, limit - monthCostUSD)
  }
}

public enum ProviderBudgetDecision: Equatable, Sendable {
  case allowed
  case denied(String)

  public var isAllowed: Bool {
    if case .allowed = self { return true }
    return false
  }

  public var denialMessage: String? {
    if case .denied(let reason) = self { return reason }
    return nil
  }
}

/// Thread-safe in-memory usage ledger. Persist it separately if budgets must survive restarts.
public final class ProviderBudgetLedger: @unchecked Sendable {
  private struct Entry: Sendable {
    let timestamp: Date
    let taskID: UUID?
    let tokens: Int
    let costUSD: Double?
  }

  private let lock = NSLock()
  private let calendar: Calendar
  private var entries: [Entry] = []

  public init(calendar: Calendar = .current) {
    self.calendar = calendar
  }

  /// Records usage and returns the computed cost, or nil when pricing was unavailable.
  @discardableResult
  public func record(
    usage: ProviderTokenUsage,
    pricing: ModelPricing? = nil,
    taskID: UUID? = nil,
    at date: Date = Date()
  ) -> Double? {
    record(
      tokens: usage.totalTokens,
      costUSD: pricing?.costUSD(for: usage),
      taskID: taskID,
      at: date
    )
  }

  @discardableResult
  public func record(
    tokens: Int,
    costUSD: Double? = nil,
    taskID: UUID? = nil,
    at date: Date = Date()
  ) -> Double? {
    let safeTokens = max(0, tokens)
    let cost = costUSD.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    lock.lock()
    defer { lock.unlock() }
    entries.append(Entry(timestamp: date, taskID: taskID, tokens: safeTokens, costUSD: cost))
    pruneLocked(relativeTo: date)
    return cost
  }

  public func resetTask(_ taskID: UUID? = nil) {
    lock.lock()
    defer { lock.unlock() }
    if let taskID {
      entries.removeAll { $0.taskID == taskID }
    } else {
      entries.removeAll { $0.taskID != nil }
    }
  }

  public func resetAll() {
    lock.lock()
    defer { lock.unlock() }
    entries.removeAll()
  }

  public func snapshot(
    policy: ProviderBudgetPolicy,
    taskID: UUID? = nil,
    now: Date = Date()
  ) -> ProviderBudgetSnapshot {
    lock.lock()
    defer { lock.unlock() }
    var taskTokens = 0
    var dayTokens = 0
    var monthTokens = 0
    var taskCost = 0.0
    var dayCost = 0.0
    var monthCost = 0.0
    var unknownCost = false
    for entry in entries {
      let isTask = taskID != nil && entry.taskID == taskID
      let isDay = calendar.isDate(entry.timestamp, inSameDayAs: now)
      let isMonth = calendar.isDate(entry.timestamp, equalTo: now, toGranularity: .month)
      if isTask {
        taskTokens += entry.tokens
        if let cost = entry.costUSD {
          taskCost += cost
        } else if entry.tokens > 0 {
          unknownCost = true
        }
      }
      if isDay {
        dayTokens += entry.tokens
        if let cost = entry.costUSD {
          dayCost += cost
        } else if entry.tokens > 0 {
          unknownCost = true
        }
      }
      if isMonth {
        monthTokens += entry.tokens
        if let cost = entry.costUSD {
          monthCost += cost
        } else if entry.tokens > 0 {
          unknownCost = true
        }
      }
    }
    return ProviderBudgetSnapshot(
      policy: policy,
      taskTokens: taskTokens,
      dayTokens: dayTokens,
      monthTokens: monthTokens,
      taskCostUSD: taskCost,
      dayCostUSD: dayCost,
      monthCostUSD: monthCost,
      hasUnknownCostUsage: unknownCost
    )
  }

  /// Preflight check before dispatching a request. Never blocks token/price zero tests when no limits are set.
  public func check(
    policy: ProviderBudgetPolicy,
    pricing: ModelPricing? = nil,
    estimatedTokens: Int? = nil,
    estimatedCostUSD: Double? = nil,
    taskID: UUID? = nil,
    now: Date = Date()
  ) -> ProviderBudgetDecision {
    guard policy.hasAnyLimit else { return .allowed }
    let snapshot = snapshot(policy: policy, taskID: taskID, now: now)
    let plannedTokens = max(0, estimatedTokens ?? 0)
    if let limit = policy.maxTokensPerTask,
      snapshot.taskTokens + plannedTokens > limit
    {
      return .denied(
        "Token budget exceeded for this task (\(snapshot.taskTokens + plannedTokens) of \(limit)).")
    }
    if let limit = policy.maxTokensPerDay,
      snapshot.dayTokens + plannedTokens > limit
    {
      return .denied(
        "Daily token budget exceeded (\(snapshot.dayTokens + plannedTokens) of \(limit)).")
    }
    if let limit = policy.maxTokensPerMonth,
      snapshot.monthTokens + plannedTokens > limit
    {
      return .denied(
        "Monthly token budget exceeded (\(snapshot.monthTokens + plannedTokens) of \(limit)).")
    }
    if policy.hasCostLimits {
      if pricing == nil && !policy.allowUnknownCost {
        return .denied(
          "Cost budget requires known pricing for this model. Choose a priced model or allow unknown cost.")
      }
      let plannedCost: Double?
      if let estimatedCostUSD {
        plannedCost = max(0, estimatedCostUSD)
      } else if let pricing {
        if let estimatedTokens {
          plannedCost = pricing.conservativeCostUSD(forTokens: max(0, estimatedTokens))
        } else {
          plannedCost = pricing.hasAnyRate ? 0 : nil
        }
      } else {
        plannedCost = 0
      }
      guard let plannedCost else {
        return .denied(
          "Cost budget requires known pricing for this model. Choose a priced model or allow unknown cost.")
      }
      if snapshot.hasUnknownCostUsage && !policy.allowUnknownCost {
        return .denied(
          "Cost budget cannot be verified because earlier usage on this period has unknown cost.")
      }
      if let limit = policy.maxCostUSDPerTask,
        snapshot.taskCostUSD + plannedCost > limit + 0.000_000_1
      {
        return .denied(
          "Task cost budget exceeded ($\(Self.format(snapshot.taskCostUSD + plannedCost)) of $\(Self.format(limit))).")
      }
      if let limit = policy.maxCostUSDPerDay,
        snapshot.dayCostUSD + plannedCost > limit + 0.000_000_1
      {
        return .denied(
          "Daily cost budget exceeded ($\(Self.format(snapshot.dayCostUSD + plannedCost)) of $\(Self.format(limit))).")
      }
      if let limit = policy.maxCostUSDPerMonth,
        snapshot.monthCostUSD + plannedCost > limit + 0.000_000_1
      {
        return .denied(
          "Monthly cost budget exceeded ($\(Self.format(snapshot.monthCostUSD + plannedCost)) of $\(Self.format(limit))).")
      }
    }
    return .allowed
  }

  private func pruneLocked(relativeTo now: Date) {
    // Keep at least one month plus a small grace window for boundary checks.
    guard let monthStart = calendar.dateInterval(of: .month, for: now)?.start,
      let cutoff = calendar.date(byAdding: .day, value: -1, to: monthStart)
    else { return }
    entries.removeAll { $0.timestamp < cutoff }
  }

  private static func format(_ value: Double) -> String {
    String(format: "%.4f", value)
  }
}
