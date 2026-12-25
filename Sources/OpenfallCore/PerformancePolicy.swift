import Foundation

/// Power/thermal snapshot used by adaptive frame sampling and battery-saver decisions.
/// Values are supplied by the platform layer (or tests); no secrets or identifiers.
public struct PowerState: Equatable, Codable, Sendable {
  public enum ThermalState: String, Codable, Comparable, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    private var rank: Int {
      switch self {
      case .nominal: 0
      case .fair: 1
      case .serious: 2
      case .critical: 3
      }
    }

    public static func < (lhs: ThermalState, rhs: ThermalState) -> Bool {
      lhs.rank < rhs.rank
    }
  }

  /// Battery charge in `0...1`, or nil when unknown (desktop Mac, fixture, or unavailable).
  public var batteryLevel: Double?
  public var isLowPowerMode: Bool
  public var thermalState: ThermalState
  public var isOnBattery: Bool?

  public init(
    batteryLevel: Double? = nil,
    isLowPowerMode: Bool = false,
    thermalState: ThermalState = .nominal,
    isOnBattery: Bool? = nil
  ) {
    if let batteryLevel {
      self.batteryLevel = min(max(batteryLevel, 0), 1)
    } else {
      self.batteryLevel = nil
    }
    self.isLowPowerMode = isLowPowerMode
    self.thermalState = thermalState
    self.isOnBattery = isOnBattery
  }

  private enum CodingKeys: String, CodingKey {
    case batteryLevel, isLowPowerMode, thermalState, isOnBattery
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      batteryLevel: try c.decodeIfPresent(Double.self, forKey: .batteryLevel),
      isLowPowerMode: try c.decodeIfPresent(Bool.self, forKey: .isLowPowerMode) ?? false,
      thermalState: try c.decodeIfPresent(ThermalState.self, forKey: .thermalState) ?? .nominal,
      isOnBattery: try c.decodeIfPresent(Bool.self, forKey: .isOnBattery)
    )
  }
}

/// Adaptive backoff/sampling policy. Defaults preserve manual capture intervals on AC power and
/// stretch intervals during idle periods, low power mode, low battery, or thermal pressure.
public struct AdaptiveSamplingPolicy: Equatable, Codable, Sendable {
  public var isEnabled: Bool
  public var baseIntervalSeconds: Double
  public var idleBackoffMultiplier: Double
  public var maximumIntervalSeconds: Double
  public var batterySaverEnabled: Bool
  public var batterySaverIntervalMultiplier: Double
  public var lowPowerModeMultiplier: Double
  public var thermalThrottleMultiplier: Double
  public var lowBatteryThreshold: Double
  public var criticalBatteryThreshold: Double

  public static let `default` = AdaptiveSamplingPolicy()

  public init(
    isEnabled: Bool = true,
    baseIntervalSeconds: Double = 1.5,
    idleBackoffMultiplier: Double = 1.5,
    maximumIntervalSeconds: Double = 20.0,
    batterySaverEnabled: Bool = true,
    batterySaverIntervalMultiplier: Double = 2.0,
    lowPowerModeMultiplier: Double = 2.0,
    thermalThrottleMultiplier: Double = 2.0,
    lowBatteryThreshold: Double = 0.20,
    criticalBatteryThreshold: Double = 0.08
  ) {
    self.isEnabled = isEnabled
    self.baseIntervalSeconds = min(max(baseIntervalSeconds, 0.25), 30.0)
    self.idleBackoffMultiplier = min(max(idleBackoffMultiplier, 1.0), 4.0)
    self.maximumIntervalSeconds = min(max(maximumIntervalSeconds, self.baseIntervalSeconds), 120.0)
    self.batterySaverEnabled = batterySaverEnabled
    self.batterySaverIntervalMultiplier = min(max(batterySaverIntervalMultiplier, 1.0), 8.0)
    self.lowPowerModeMultiplier = min(max(lowPowerModeMultiplier, 1.0), 8.0)
    self.thermalThrottleMultiplier = min(max(thermalThrottleMultiplier, 1.0), 8.0)
    self.lowBatteryThreshold = min(max(lowBatteryThreshold, 0.0), 1.0)
    self.criticalBatteryThreshold = min(max(criticalBatteryThreshold, 0.0), self.lowBatteryThreshold)
  }

  private enum CodingKeys: String, CodingKey {
    case isEnabled, baseIntervalSeconds, idleBackoffMultiplier, maximumIntervalSeconds
    case batterySaverEnabled, batterySaverIntervalMultiplier, lowPowerModeMultiplier
    case thermalThrottleMultiplier, lowBatteryThreshold, criticalBatteryThreshold
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
      baseIntervalSeconds: try c.decodeIfPresent(Double.self, forKey: .baseIntervalSeconds) ?? 1.5,
      idleBackoffMultiplier: try c.decodeIfPresent(Double.self, forKey: .idleBackoffMultiplier) ?? 1.5,
      maximumIntervalSeconds: try c.decodeIfPresent(Double.self, forKey: .maximumIntervalSeconds) ?? 20.0,
      batterySaverEnabled: try c.decodeIfPresent(Bool.self, forKey: .batterySaverEnabled) ?? true,
      batterySaverIntervalMultiplier: try c.decodeIfPresent(Double.self, forKey: .batterySaverIntervalMultiplier) ?? 2.0,
      lowPowerModeMultiplier: try c.decodeIfPresent(Double.self, forKey: .lowPowerModeMultiplier) ?? 2.0,
      thermalThrottleMultiplier: try c.decodeIfPresent(Double.self, forKey: .thermalThrottleMultiplier) ?? 2.0,
      lowBatteryThreshold: try c.decodeIfPresent(Double.self, forKey: .lowBatteryThreshold) ?? 0.20,
      criticalBatteryThreshold: try c.decodeIfPresent(Double.self, forKey: .criticalBatteryThreshold) ?? 0.08
    )
  }

  public func batterySaverActive(for power: PowerState) -> Bool {
    guard batterySaverEnabled else { return false }
    if power.isLowPowerMode { return true }
    if power.thermalState >= .serious { return true }
    if let level = power.batteryLevel, level <= lowBatteryThreshold { return true }
    return false
  }

  /// Computes the effective minimum sampling interval for the current idle streak and power state.
  public func effectiveInterval(
    idleStreak: Int,
    power: PowerState = PowerState()
  ) -> (interval: Double, batterySaverActive: Bool, reason: String) {
    let base = min(max(baseIntervalSeconds, 0.25), 60.0)
    guard isEnabled else {
      return (base, false, "Adaptive sampling off")
    }
    let streak = min(max(idleStreak, 0), 30)
    var interval = min(base * pow(idleBackoffMultiplier, Double(streak)), maximumIntervalSeconds)
    var reasons: [String] = []
    if streak > 0 { reasons.append("idle backoff ×\(String(format: "%.1f", pow(idleBackoffMultiplier, Double(streak))))") }
    let saver = batterySaverActive(for: power)
    if saver {
      interval = min(interval * batterySaverIntervalMultiplier, max(maximumIntervalSeconds, base * batterySaverIntervalMultiplier))
      reasons.append("battery saver")
      if power.isLowPowerMode {
        interval = min(interval * lowPowerModeMultiplier, max(maximumIntervalSeconds, base * lowPowerModeMultiplier * batterySaverIntervalMultiplier))
        reasons.append("Low Power Mode")
      }
      if power.thermalState >= .serious {
        interval = min(interval * thermalThrottleMultiplier, max(maximumIntervalSeconds, base * thermalThrottleMultiplier * batterySaverIntervalMultiplier))
        reasons.append("thermal \(power.thermalState.rawValue)")
      }
    }
    interval = min(max(interval, base), max(maximumIntervalSeconds, base * batterySaverIntervalMultiplier * lowPowerModeMultiplier))
    return (interval, saver, reasons.isEmpty ? "Active sampling" : reasons.joined(separator: ", "))
  }
}

/// Outcome of evaluating one candidate frame against the adaptive sampler.
public struct SamplingDecision: Equatable, Sendable {
  public let shouldSample: Bool
  public let decision: SampleDecision
  public let delta: Double
  public let effectiveIntervalSeconds: Double
  public let batterySaverActive: Bool
  public let reason: String

  public init(
    shouldSample: Bool,
    decision: SampleDecision,
    delta: Double,
    effectiveIntervalSeconds: Double,
    batterySaverActive: Bool,
    reason: String
  ) {
    self.shouldSample = shouldSample
    self.decision = decision
    self.delta = delta
    self.effectiveIntervalSeconds = effectiveIntervalSeconds
    self.batterySaverActive = batterySaverActive
    self.reason = reason
  }
}

/// Local-only adaptive change sampler. Same fail-closed semantics as `FrameChangeDetector`:
/// invalid signatures never trigger capture, unchanged frames are skipped, and cooldowns are
/// stretched by idle backoff and battery/thermal savers.
public struct AdaptiveFrameSampler: Sendable {
  public let threshold: Double
  public let policy: AdaptiveSamplingPolicy
  public private(set) var lastSampledSignature: VisualFrameSignature?
  public private(set) var lastSampledAt: TimeInterval?
  public private(set) var sampledCount = 0
  public private(set) var skippedIdleCount = 0
  public private(set) var skippedCooldownCount = 0
  public private(set) var idleStreak = 0
  public private(set) var lastDecision: SamplingDecision?

  public init(threshold: Double = 0.04, policy: AdaptiveSamplingPolicy = .default) {
    self.threshold = min(max(threshold, 0.005), 0.5)
    self.policy = policy
  }

  public mutating func reset() {
    lastSampledSignature = nil
    lastSampledAt = nil
    sampledCount = 0
    skippedIdleCount = 0
    skippedCooldownCount = 0
    idleStreak = 0
    lastDecision = nil
  }

  public mutating func evaluate(
    signature: VisualFrameSignature?,
    at timestamp: TimeInterval,
    power: PowerState = PowerState()
  ) -> SamplingDecision {
    let timing = policy.effectiveInterval(idleStreak: idleStreak, power: power)
    guard let signature else {
      let decision = SamplingDecision(
        shouldSample: false, decision: .invalidSignature, delta: 0,
        effectiveIntervalSeconds: timing.interval, batterySaverActive: timing.batterySaverActive,
        reason: "Invalid frame signature")
      lastDecision = decision
      return decision
    }
    guard let previous = lastSampledSignature, let lastTime = lastSampledAt else {
      lastSampledSignature = signature
      lastSampledAt = timestamp
      sampledCount += 1
      idleStreak = 0
      let decision = SamplingDecision(
        shouldSample: true, decision: .initialFrame, delta: 1,
        effectiveIntervalSeconds: timing.interval, batterySaverActive: timing.batterySaverActive,
        reason: "Initial frame")
      lastDecision = decision
      return decision
    }
    if timestamp - lastTime < timing.interval {
      skippedCooldownCount += 1
      let decision = SamplingDecision(
        shouldSample: false, decision: .cooldownActive, delta: 0,
        effectiveIntervalSeconds: timing.interval, batterySaverActive: timing.batterySaverActive,
        reason: timing.reason)
      lastDecision = decision
      return decision
    }
    let delta = signature.difference(from: previous)
    if delta >= threshold {
      lastSampledSignature = signature
      lastSampledAt = timestamp
      sampledCount += 1
      idleStreak = 0
      let decision = SamplingDecision(
        shouldSample: true, decision: .significantChange, delta: delta,
        effectiveIntervalSeconds: timing.interval, batterySaverActive: timing.batterySaverActive,
        reason: timing.batterySaverActive ? "Change detected (\(timing.reason))" : "Change detected")
      lastDecision = decision
      return decision
    }
    skippedIdleCount += 1
    idleStreak = min(idleStreak + 1, 30)
    let nextTiming = policy.effectiveInterval(idleStreak: idleStreak, power: power)
    let decision = SamplingDecision(
      shouldSample: false, decision: .unchanged, delta: delta,
      effectiveIntervalSeconds: nextTiming.interval, batterySaverActive: nextTiming.batterySaverActive,
      reason: nextTiming.reason)
    lastDecision = decision
    return decision
  }
}

/// Battery-saving and frame-rate policy layered over capture modes.
public struct PerformancePolicy: Equatable, Codable, Sendable {
  public var adaptiveSampling: AdaptiveSamplingPolicy
  public var batterySaverEnabled: Bool
  public var pauseReplayInBatterySaver: Bool
  public var pauseLiveCaptureInLowPowerMode: Bool
  /// Live capture is suspended when battery is at or below this fraction. Set 0 to only warn.
  public var pauseLiveCaptureBelowBattery: Double
  public var liveFramesPerSecond: Int
  public var batterySaverLiveFramesPerSecond: Int
  public var recordingFramesPerSecond: Int
  public var batterySaverRecordingFramesPerSecond: Int

  public static let `default` = PerformancePolicy()

  public init(
    adaptiveSampling: AdaptiveSamplingPolicy = .default,
    batterySaverEnabled: Bool = true,
    pauseReplayInBatterySaver: Bool = true,
    pauseLiveCaptureInLowPowerMode: Bool = false,
    pauseLiveCaptureBelowBattery: Double = 0.10,
    liveFramesPerSecond: Int = 2,
    batterySaverLiveFramesPerSecond: Int = 1,
    recordingFramesPerSecond: Int = 15,
    batterySaverRecordingFramesPerSecond: Int = 5
  ) {
    self.adaptiveSampling = adaptiveSampling
    self.batterySaverEnabled = batterySaverEnabled
    self.pauseReplayInBatterySaver = pauseReplayInBatterySaver
    self.pauseLiveCaptureInLowPowerMode = pauseLiveCaptureInLowPowerMode
    self.pauseLiveCaptureBelowBattery = min(max(pauseLiveCaptureBelowBattery, 0.0), 0.5)
    self.liveFramesPerSecond = min(max(liveFramesPerSecond, 1), 10)
    self.batterySaverLiveFramesPerSecond = min(max(batterySaverLiveFramesPerSecond, 1), self.liveFramesPerSecond)
    self.recordingFramesPerSecond = min(max(recordingFramesPerSecond, 5), 30)
    self.batterySaverRecordingFramesPerSecond = min(max(batterySaverRecordingFramesPerSecond, 2), self.recordingFramesPerSecond)
  }

  private enum CodingKeys: String, CodingKey {
    case adaptiveSampling, batterySaverEnabled, pauseReplayInBatterySaver
    case pauseLiveCaptureInLowPowerMode, pauseLiveCaptureBelowBattery
    case liveFramesPerSecond, batterySaverLiveFramesPerSecond
    case recordingFramesPerSecond, batterySaverRecordingFramesPerSecond
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      adaptiveSampling: try c.decodeIfPresent(AdaptiveSamplingPolicy.self, forKey: .adaptiveSampling) ?? .default,
      batterySaverEnabled: try c.decodeIfPresent(Bool.self, forKey: .batterySaverEnabled) ?? true,
      pauseReplayInBatterySaver: try c.decodeIfPresent(Bool.self, forKey: .pauseReplayInBatterySaver) ?? true,
      pauseLiveCaptureInLowPowerMode: try c.decodeIfPresent(Bool.self, forKey: .pauseLiveCaptureInLowPowerMode) ?? false,
      pauseLiveCaptureBelowBattery: try c.decodeIfPresent(Double.self, forKey: .pauseLiveCaptureBelowBattery) ?? 0.10,
      liveFramesPerSecond: try c.decodeIfPresent(Int.self, forKey: .liveFramesPerSecond) ?? 2,
      batterySaverLiveFramesPerSecond: try c.decodeIfPresent(Int.self, forKey: .batterySaverLiveFramesPerSecond) ?? 1,
      recordingFramesPerSecond: try c.decodeIfPresent(Int.self, forKey: .recordingFramesPerSecond) ?? 15,
      batterySaverRecordingFramesPerSecond: try c.decodeIfPresent(Int.self, forKey: .batterySaverRecordingFramesPerSecond) ?? 5
    )
  }
}

/// Decision returned by `PerformanceAdvisor` before a stream/recording starts.
public struct PerformancePlan: Equatable, Sendable {
  public let allowLiveStream: Bool
  public let allowReplayRecording: Bool
  public let batterySaverActive: Bool
  public let liveFramesPerSecond: Int
  public let recordingFramesPerSecond: Int
  public let effectiveSamplingIntervalSeconds: Double
  public let reason: String

  public init(
    allowLiveStream: Bool,
    allowReplayRecording: Bool,
    batterySaverActive: Bool,
    liveFramesPerSecond: Int,
    recordingFramesPerSecond: Int,
    effectiveSamplingIntervalSeconds: Double,
    reason: String
  ) {
    self.allowLiveStream = allowLiveStream
    self.allowReplayRecording = allowReplayRecording
    self.batterySaverActive = batterySaverActive
    self.liveFramesPerSecond = liveFramesPerSecond
    self.recordingFramesPerSecond = recordingFramesPerSecond
    self.effectiveSamplingIntervalSeconds = effectiveSamplingIntervalSeconds
    self.reason = reason
  }
}

public enum PerformanceAdvisor {
  public static func plan(
    policy: PerformancePolicy,
    power: PowerState,
    mode: ObservationMode,
    replayRequested: Bool
  ) -> PerformancePlan {
    let saver = policy.batterySaverEnabled && policy.adaptiveSampling.batterySaverActive(for: power)
    let criticalBattery: Bool = {
      guard let level = power.batteryLevel, policy.pauseLiveCaptureBelowBattery > 0 else { return false }
      return level <= policy.pauseLiveCaptureBelowBattery
    }()
    var suspensionReasons: [String] = []
    if criticalBattery { suspensionReasons.append("battery critically low") }
    if saver && policy.pauseLiveCaptureInLowPowerMode && power.isLowPowerMode {
      suspensionReasons.append("Low Power Mode")
    }
    if saver && power.thermalState == .critical {
      suspensionReasons.append("thermal critical")
    }
    let liveAllowed = suspensionReasons.isEmpty
    let replayAllowed = replayRequested && liveAllowed && !(saver && policy.pauseReplayInBatterySaver)
    let liveFPS = saver ? policy.batterySaverLiveFramesPerSecond : policy.liveFramesPerSecond
    let recordingFPS = saver ? policy.batterySaverRecordingFramesPerSecond : policy.recordingFramesPerSecond
    let interval = policy.adaptiveSampling.effectiveInterval(idleStreak: 0, power: power).interval
    var reasons: [String] = []
    if let suspension = suspensionReasons.first {
      reasons.append("Live capture paused (\(suspension)); falling back to Accessibility.")
    } else if saver {
      reasons.append("Battery saver active")
      if policy.pauseReplayInBatterySaver && replayRequested {
        reasons.append("local replay paused to save power")
      }
    } else if !power.isLowPowerMode {
      reasons.append("Normal power")
    }
    if mode == .screenshot && !mode.streamsLive {
      reasons.append("Still Screenshot mode; no live stream")
    }
    return PerformancePlan(
      allowLiveStream: liveAllowed,
      allowReplayRecording: replayAllowed,
      batterySaverActive: saver,
      liveFramesPerSecond: liveFPS,
      recordingFramesPerSecond: recordingFPS,
      effectiveSamplingIntervalSeconds: interval,
      reason: reasons.joined(separator: "; ")
    )
  }
}
