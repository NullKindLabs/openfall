import Foundation

/// Selectable desktop observation mode. Accessibility stays the default until explicitly changed.
public enum ObservationMode: String, CaseIterable, Codable, Identifiable, Sendable {
  case accessibility
  case screenshot
  case live
  case adaptive

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .accessibility: "Accessibility"
    case .screenshot: "Screenshot"
    case .live: "Live"
    case .adaptive: "Adaptive"
    }
  }

  public var shortLabel: String {
    switch self {
    case .accessibility: "AX only"
    case .screenshot: "Still"
    case .live: "Live"
    case .adaptive: "Adaptive"
    }
  }

  public var summary: String {
    switch self {
    case .accessibility:
      "Reads window controls and text only. No Screen Recording prompt or pixel capture."
    case .screenshot:
      "Takes on-demand still captures of your selected target. No live stream or video recording. Uploads only with explicit consent to a vision model."
    case .live:
      "Continuous task-scoped ScreenCaptureKit stream with local change detection and bounded fresh sampling. Never falls back to still capture; uses Accessibility while warming or unavailable. Audio is always off."
    case .adaptive:
      "Uses Accessibility first and adds still capture only when controls are missing or visual context is needed (or live samples when local replay recording is enabled). Audio is always off."
    }
  }

  public var usesScreenCapture: Bool { self != .accessibility }
  public var streamsLive: Bool { self == .live || self == .adaptive }
  /// True only for Live mode, which runs a continuous task-scoped stream with zero still fallback.
  public var requiresContinuousStream: Bool { self == .live }
  /// False for Accessibility and Live modes; Live never falls back to `captureStill`.
  public var allowsStillCapture: Bool { self == .screenshot || self == .adaptive }
  /// True for modes that may host a ScreenCaptureKit `SCStream`.
  public var allowsLiveStream: Bool { self == .live || self == .adaptive }
  /// True only for modes that host a live stream capable of attaching local-only `SCRecordingOutput`.
  public var allowsLocalReplayRecording: Bool { self == .live || self == .adaptive }
}

public enum CaptureTargetKind: String, CaseIterable, Codable, Identifiable, Sendable {
  case frontTaskWindow
  case window
  case application
  case display

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .frontTaskWindow: "Front task window"
    case .window: "Selected window"
    case .application: "Selected app"
    case .display: "Selected display"
    }
  }
}

/// User-selected capture scope. Sensitive/blocked apps are always refused regardless of selection.
public enum CaptureTargetSelection: Equatable, Codable, Sendable {
  case frontTaskWindow
  case window(windowID: UInt32, appName: String, bundleID: String?, title: String?)
  case application(bundleID: String, appName: String)
  case display(displayID: UInt32, label: String, width: Int, height: Int)

  public var kind: CaptureTargetKind {
    switch self {
    case .frontTaskWindow: .frontTaskWindow
    case .window: .window
    case .application: .application
    case .display: .display
    }
  }

  public var displayLabel: String {
    switch self {
    case .frontTaskWindow:
      return "Front task window"
    case .window(_, let appName, _, let title):
      if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return "\(appName) — \(ScreenState.clean(title, 60))"
      }
      return "\(appName) window"
    case .application(_, let appName):
      return "\(appName) app"
    case .display(_, let label, let width, let height):
      if width > 0, height > 0 { return "\(label) (\(width)×\(height))" }
      return label
    }
  }

  /// Stable scope identifier used to invalidate task consent when the user switches targets.
  public var scopeKey: String {
    switch self {
    case .frontTaskWindow: "front-task-window"
    case .window(let id, let appName, let bundleID, _):
      "window:\(id):\(bundleID ?? appName.lowercased())"
    case .application(let bundleID, _):
      "app:\(bundleID.lowercased())"
    case .display(let id, _, _, _):
      "display:\(id)"
    }
  }
}

/// Hard-coded and user-configurable exclusions applied to capture enumeration, filters, and upload gates.
public struct CaptureExclusions: Equatable, Codable, Sendable {
  public static let ownBundleIDs: Set<String> = [
    "app.openfall.desktop",
  ]

  public static let alwaysBlockedAppNames: Set<String> = AgentPolicy.blockedApps.union([
    "windwake",
  ])

  public static let alwaysBlockedBundleIDs: Set<String> = [
    "app.openfall.desktop",
    "com.apple.terminal",
    "com.googlecode.iterm2",
    "dev.warp.warp-stable",
    "dev.warp.warp-preview",
    "com.mitchellh.ghostty",
    "net.kovidgoyal.kitty",
    "org.alacritty",
    "io.alacritty",
    "com.apple.keychainaccess",
    "com.apple.passwords",
    "com.1password.1password",
    "com.agilebits.onepassword7",
    "com.bitwarden.desktop",
    "com.lastpass.lastpass",
    "com.dashlane.dashlanephonefinal",
    "org.keepassxc.keepassxc",
    "com.apple.systempreferences",
    "com.apple.scripteditor2",
    "com.apple.automator",
  ]

  public var userExcludedBundleIDs: Set<String>
  public var userExcludedAppNames: Set<String>
  public var userExcludedWindowIDs: Set<UInt32>

  public init(
    userExcludedBundleIDs: Set<String> = [],
    userExcludedAppNames: Set<String> = [],
    userExcludedWindowIDs: Set<UInt32> = []
  ) {
    self.userExcludedBundleIDs = Set(userExcludedBundleIDs.map { Self.normalize($0) }.filter { !$0.isEmpty })
    self.userExcludedAppNames = Set(userExcludedAppNames.map { Self.normalize($0) }.filter { !$0.isEmpty })
    self.userExcludedWindowIDs = userExcludedWindowIDs
  }

  public var effectiveBlockedBundleIDs: Set<String> {
    Self.alwaysBlockedBundleIDs.union(userExcludedBundleIDs.map(Self.normalize))
  }

  public var effectiveBlockedAppNames: Set<String> {
    Self.alwaysBlockedAppNames.union(userExcludedAppNames.map(Self.normalize))
  }

  public var userExclusionCount: Int {
    userExcludedBundleIDs.count + userExcludedAppNames.count + userExcludedWindowIDs.count
  }

  public func isOwnApp(bundleID: String?, name: String?) -> Bool {
    if let bundleID = bundleID.map(Self.normalize), Self.ownBundleIDs.contains(bundleID) {
      return true
    }
    if let name = name.map(Self.normalize), name == "windwake" || name == "openfall" {
      return true
    }
    return false
  }

  public func isAlwaysBlocked(name: String?, bundleID: String?) -> Bool {
    if let bundleID = bundleID.map(Self.normalize), Self.alwaysBlockedBundleIDs.contains(bundleID) {
      return true
    }
    if let name = name.map(Self.normalize), Self.alwaysBlockedAppNames.contains(name) {
      return true
    }
    return false
  }

  public func isExcludedApplication(name: String?, bundleID: String?) -> Bool {
    if isOwnApp(bundleID: bundleID, name: name) { return true }
    if isAlwaysBlocked(name: name, bundleID: bundleID) { return true }
    if let bundleID = bundleID.map(Self.normalize), userExcludedBundleIDs.contains(bundleID) {
      return true
    }
    if let name = name.map(Self.normalize), userExcludedAppNames.contains(name) {
      return true
    }
    return false
  }

  public func isExcludedWindow(windowID: UInt32?, ownerName: String?, ownerBundleID: String?) -> Bool {
    if let windowID, userExcludedWindowIDs.contains(windowID) { return true }
    return isExcludedApplication(name: ownerName, bundleID: ownerBundleID)
  }

  public mutating func toggleExcludedBundleID(_ bundleID: String) {
    let normalized = Self.normalize(bundleID)
    guard !normalized.isEmpty, !Self.alwaysBlockedBundleIDs.contains(normalized) else { return }
    if userExcludedBundleIDs.contains(normalized) {
      userExcludedBundleIDs.remove(normalized)
    } else {
      userExcludedBundleIDs.insert(normalized)
    }
  }

  public mutating func toggleExcludedWindowID(_ windowID: UInt32) {
    if userExcludedWindowIDs.contains(windowID) {
      userExcludedWindowIDs.remove(windowID)
    } else {
      userExcludedWindowIDs.insert(windowID)
    }
  }

  private static func normalize(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

public enum VisualImageDetail: String, CaseIterable, Codable, Identifiable, Sendable {
  case low
  case auto
  case high

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .low: "Low (fewer tokens)"
    case .auto: "Auto"
    case .high: "High (more detail)"
    }
  }
}

/// Persisted capture policy. Defaults are strictly Accessibility-only, no audio, no persistence.
public struct CapturePolicy: Equatable, Codable, Sendable {
  public var mode: ObservationMode
  public var target: CaptureTargetSelection
  public var exclusions: CaptureExclusions
  /// Explicitly enables local-only MP4 replay recording. Off by default.
  public var localReplayRecordingEnabled: Bool
  public var maxRecordingDurationSeconds: Int
  public var maxRecordingBytes: UInt64
  public var maxReplayStorageBytes: UInt64
  public var sampleIntervalSeconds: Double
  public var changeThreshold: Double
  public var maxBufferedFrames: Int
  public var maxImageDimension: Int
  public var maxImageBytes: Int
  public var imageDetail: VisualImageDetail
  public var maxFrameAgeSeconds: TimeInterval
  /// Seconds a newly started live stream may stay warming without a complete frame before falling back to AX.
  public var liveWarmupTimeoutSeconds: TimeInterval
  /// Minimum seconds between live stream restart attempts after a failure.
  public var liveRetryBackoffSeconds: TimeInterval

  /// Hard-locked off: screen capture never captures system audio or microphone audio.
  public var capturesAudio: Bool { false }
  /// Hard-locked off: recorded replay video files are strictly local and never uploaded.
  public var allowsVideoUpload: Bool { false }
  /// Hard-locked off: unseen frames cannot be uploaded without explicit authorization.
  public var allowsUnseenFrameUpload: Bool { false }
  /// Local MP4 recording only runs in stream-capable modes when explicitly opted in.
  public var effectiveLocalReplayRecordingEnabled: Bool {
    localReplayRecordingEnabled && mode.allowsLocalReplayRecording
  }

  public static let accessibilityDefault = CapturePolicy()

  public init(
    mode: ObservationMode = .accessibility,
    target: CaptureTargetSelection = .frontTaskWindow,
    exclusions: CaptureExclusions = CaptureExclusions(),
    localReplayRecordingEnabled: Bool = false,
    maxRecordingDurationSeconds: Int = 900,
    maxRecordingBytes: UInt64 = 512 * 1024 * 1024,
    maxReplayStorageBytes: UInt64 = 2 * 1024 * 1024 * 1024,
    sampleIntervalSeconds: Double = 1.5,
    changeThreshold: Double = 0.04,
    maxBufferedFrames: Int = 2,
    maxImageDimension: Int = 1280,
    maxImageBytes: Int = 1_500_000,
    imageDetail: VisualImageDetail = .auto,
    maxFrameAgeSeconds: TimeInterval = 30,
    liveWarmupTimeoutSeconds: TimeInterval = 5.0,
    liveRetryBackoffSeconds: TimeInterval = 3.0
  ) {
    self.mode = mode
    self.target = target
    self.exclusions = exclusions
    self.localReplayRecordingEnabled = localReplayRecordingEnabled
    self.maxRecordingDurationSeconds = min(max(maxRecordingDurationSeconds, 10), 3600)
    self.maxRecordingBytes = min(max(maxRecordingBytes, 1_048_576), 2 * 1024 * 1024 * 1024)
    self.maxReplayStorageBytes = min(max(maxReplayStorageBytes, 10 * 1024 * 1024), 10 * 1024 * 1024 * 1024)
    self.sampleIntervalSeconds = min(max(sampleIntervalSeconds, 0.5), 30.0)
    self.changeThreshold = min(max(changeThreshold, 0.005), 0.5)
    self.maxBufferedFrames = min(max(maxBufferedFrames, 1), 4)
    self.maxImageDimension = min(max(maxImageDimension, 320), 2048)
    self.maxImageBytes = min(max(maxImageBytes, 64_000), 5_000_000)
    self.imageDetail = imageDetail
    self.maxFrameAgeSeconds = min(max(maxFrameAgeSeconds, 5), 120)
    self.liveWarmupTimeoutSeconds = min(max(liveWarmupTimeoutSeconds, 1.0), 30.0)
    self.liveRetryBackoffSeconds = min(max(liveRetryBackoffSeconds, 0.5), 60.0)
  }

  /// True when a change from `previous` requires stopping and rebuilding an active live stream session.
  public func requiresLiveStreamRestart(comparedTo previous: CapturePolicy) -> Bool {
    mode != previous.mode
      || target != previous.target
      || exclusions != previous.exclusions
      || effectiveLocalReplayRecordingEnabled != previous.effectiveLocalReplayRecordingEnabled
      || maxRecordingDurationSeconds != previous.maxRecordingDurationSeconds
      || maxRecordingBytes != previous.maxRecordingBytes
      || sampleIntervalSeconds != previous.sampleIntervalSeconds
      || changeThreshold != previous.changeThreshold
      || maxBufferedFrames != previous.maxBufferedFrames
      || maxImageDimension != previous.maxImageDimension
      || maxImageBytes != previous.maxImageBytes
      || imageDetail != previous.imageDetail
      || liveWarmupTimeoutSeconds != previous.liveWarmupTimeoutSeconds
  }

  private enum CodingKeys: String, CodingKey {
    case mode, target, exclusions, localReplayRecordingEnabled
    case maxRecordingDurationSeconds, maxRecordingBytes, maxReplayStorageBytes
    case sampleIntervalSeconds, changeThreshold, maxBufferedFrames
    case maxImageDimension, maxImageBytes, imageDetail, maxFrameAgeSeconds
    case liveWarmupTimeoutSeconds, liveRetryBackoffSeconds
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      mode: try c.decodeIfPresent(ObservationMode.self, forKey: .mode) ?? .accessibility,
      target: try c.decodeIfPresent(CaptureTargetSelection.self, forKey: .target) ?? .frontTaskWindow,
      exclusions: try c.decodeIfPresent(CaptureExclusions.self, forKey: .exclusions) ?? CaptureExclusions(),
      localReplayRecordingEnabled: try c.decodeIfPresent(Bool.self, forKey: .localReplayRecordingEnabled) ?? false,
      maxRecordingDurationSeconds: try c.decodeIfPresent(Int.self, forKey: .maxRecordingDurationSeconds) ?? 900,
      maxRecordingBytes: try c.decodeIfPresent(UInt64.self, forKey: .maxRecordingBytes) ?? 512 * 1024 * 1024,
      maxReplayStorageBytes: try c.decodeIfPresent(UInt64.self, forKey: .maxReplayStorageBytes) ?? 2 * 1024 * 1024 * 1024,
      sampleIntervalSeconds: try c.decodeIfPresent(Double.self, forKey: .sampleIntervalSeconds) ?? 1.5,
      changeThreshold: try c.decodeIfPresent(Double.self, forKey: .changeThreshold) ?? 0.04,
      maxBufferedFrames: try c.decodeIfPresent(Int.self, forKey: .maxBufferedFrames) ?? 2,
      maxImageDimension: try c.decodeIfPresent(Int.self, forKey: .maxImageDimension) ?? 1280,
      maxImageBytes: try c.decodeIfPresent(Int.self, forKey: .maxImageBytes) ?? 1_500_000,
      imageDetail: try c.decodeIfPresent(VisualImageDetail.self, forKey: .imageDetail) ?? .auto,
      maxFrameAgeSeconds: try c.decodeIfPresent(TimeInterval.self, forKey: .maxFrameAgeSeconds) ?? 30,
      liveWarmupTimeoutSeconds: try c.decodeIfPresent(TimeInterval.self, forKey: .liveWarmupTimeoutSeconds) ?? 5.0,
      liveRetryBackoffSeconds: try c.decodeIfPresent(TimeInterval.self, forKey: .liveRetryBackoffSeconds) ?? 3.0
    )
  }
}

/// Truthful live capture status shown across UI surfaces and VoiceOver.
public enum CaptureStatus: Equatable, Sendable {
  case accessibilityOnly
  case armed(mode: ObservationMode, target: String)
  case requestingPermission
  case capturingStill(target: String)
  case live(target: String, sampledFrames: Int, droppedIdleFrames: Int, isRecording: Bool, recordingSeconds: Int)
  case pausedSensitive(reason: String)
  case stopping
  case permissionDenied(String)
  case failed(String)

  public var isCapturing: Bool {
    switch self {
    case .capturingStill, .live, .requestingPermission, .stopping: true
    default: false
    }
  }

  public var isRecording: Bool {
    if case .live(_, _, _, let isRecording, _) = self { return isRecording }
    return false
  }

  public var showsPill: Bool {
    switch self {
    case .accessibilityOnly, .armed: false
    case .requestingPermission, .capturingStill, .live, .pausedSensitive, .stopping, .permissionDenied, .failed: true
    }
  }

  public var shortLabel: String {
    switch self {
    case .accessibilityOnly: "AX only"
    case .armed(let mode, _): "\(mode.shortLabel) ready"
    case .requestingPermission: "Requesting access"
    case .capturingStill: "Still capture"
    case .live(_, _, _, let isRecording, _): isRecording ? "Live + Recording" : "Live capture"
    case .pausedSensitive: "Capture paused"
    case .stopping: "Stopping capture"
    case .permissionDenied: "Screen access off"
    case .failed: "Capture error"
    }
  }

  public var label: String {
    switch self {
    case .accessibilityOnly:
      "Accessibility only · No screen capture"
    case .armed(let mode, let target):
      "\(mode.title) ready · \(target) · Audio off"
    case .requestingPermission:
      "Waiting for Screen Recording permission"
    case .capturingStill(let target):
      "Capturing still frame · \(target) · Audio off"
    case .live(let target, let sampled, _, let isRecording, let seconds):
      if isRecording {
        "Live capture + Local recording (\(seconds)s) · \(target) · Audio off"
      } else {
        "Live capture · \(target) · \(sampled) sampled · Audio off"
      }
    case .pausedSensitive(let reason):
      "Capture paused · \(reason)"
    case .stopping:
      "Stopping screen capture…"
    case .permissionDenied(let reason):
      reason
    case .failed(let reason):
      reason
    }
  }

  public var symbol: String {
    switch self {
    case .accessibilityOnly: "accessibility"
    case .armed: "viewfinder"
    case .requestingPermission: "lock.shield"
    case .capturingStill: "camera.viewfinder"
    case .live(_, _, _, let isRecording, _): isRecording ? "record.circle.fill" : "dot.radiowaves.left.and.right"
    case .pausedSensitive: "pause.circle.fill"
    case .stopping: "stop.circle"
    case .permissionDenied: "eye.slash"
    case .failed: "exclamationmark.triangle.fill"
    }
  }
}

/// Compact downscaled grayscale signature used purely locally for change detection.
public struct VisualFrameSignature: Equatable, Sendable {
  public let width: Int
  public let height: Int
  public let luma: [UInt8]

  public init?(width: Int, height: Int, luma: [UInt8]) {
    guard width > 0, height > 0, width <= 64, height <= 64, luma.count == width * height else {
      return nil
    }
    self.width = width
    self.height = height
    self.luma = luma
  }

  /// Normalized mean absolute luma difference in `[0, 1]`. Returns `1.0` if dimensions differ.
  public func difference(from other: VisualFrameSignature) -> Double {
    guard width == other.width, height == other.height, !luma.isEmpty else { return 1.0 }
    var sum = 0
    for i in luma.indices {
      sum += abs(Int(luma[i]) - Int(other.luma[i]))
    }
    return Double(sum) / (Double(luma.count) * 255.0)
  }
}

public enum SampleDecision: Equatable, Sendable {
  case initialFrame
  case significantChange
  case unchanged
  case cooldownActive
  case invalidSignature
  case staleTimestamp
}

/// Bounded local change detector: skips idle frames and respects minimum sampling interval.
public struct FrameChangeDetector: Sendable {
  public let threshold: Double
  public let minimumIntervalSeconds: TimeInterval

  public private(set) var lastSampledSignature: VisualFrameSignature?
  public private(set) var lastSampledAt: TimeInterval?
  public private(set) var lastEvaluatedAt: TimeInterval?
  public private(set) var lastDelta: Double = 0
  public private(set) var sampledCount = 0
  public private(set) var skippedIdleCount = 0
  public private(set) var skippedCooldownCount = 0
  public private(set) var skippedStaleCount = 0

  public init(threshold: Double = 0.04, minimumIntervalSeconds: TimeInterval = 1.5) {
    self.threshold = min(max(threshold, 0.005), 0.5)
    self.minimumIntervalSeconds = min(max(minimumIntervalSeconds, 0.2), 60.0)
  }

  public mutating func reset() {
    lastSampledSignature = nil
    lastSampledAt = nil
    lastEvaluatedAt = nil
    lastDelta = 0
    sampledCount = 0
    skippedIdleCount = 0
    skippedCooldownCount = 0
    skippedStaleCount = 0
  }

  public mutating func evaluate(
    signature: VisualFrameSignature?,
    at timestamp: TimeInterval
  ) -> (shouldSample: Bool, decision: SampleDecision, delta: Double) {
    guard let signature else {
      return (false, .invalidSignature, 0)
    }
    guard let previous = lastSampledSignature, let lastTime = lastSampledAt else {
      lastSampledSignature = signature
      lastSampledAt = timestamp
      lastEvaluatedAt = timestamp
      lastDelta = 1.0
      sampledCount += 1
      return (true, .initialFrame, 1.0)
    }
    if timestamp < lastTime || (lastEvaluatedAt.map { timestamp < $0 } ?? false) {
      skippedStaleCount += 1
      return (false, .staleTimestamp, 0)
    }
    lastEvaluatedAt = timestamp
    if timestamp - lastTime < minimumIntervalSeconds {
      skippedCooldownCount += 1
      return (false, .cooldownActive, 0)
    }
    let delta = signature.difference(from: previous)
    lastDelta = delta
    if delta >= threshold {
      lastSampledSignature = signature
      lastSampledAt = timestamp
      sampledCount += 1
      return (true, .significantChange, delta)
    }
    skippedIdleCount += 1
    return (false, .unchanged, delta)
  }

  /// Pure Swift BGRA → compact grayscale grid downsampler (zero CoreGraphics dependency).
  public static func downsampleBGRA(
    _ bytes: UnsafeBufferPointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    gridWidth: Int = 16,
    gridHeight: Int = 16
  ) -> VisualFrameSignature? {
    guard width > 0, height > 0, bytesPerRow >= width * 4,
      gridWidth > 0, gridHeight > 0, gridWidth <= 64, gridHeight <= 64,
      bytes.count >= bytesPerRow * (height - 1) + width * 4
    else { return nil }

    var out = [UInt8]()
    out.reserveCapacity(gridWidth * gridHeight)
    for gy in 0..<gridHeight {
      let sy = min(height - 1, (gy * height) / gridHeight + max(0, height / (gridHeight * 2)))
      let rowOffset = sy * bytesPerRow
      for gx in 0..<gridWidth {
        let sx = min(width - 1, (gx * width) / gridWidth + max(0, width / (gridWidth * 2)))
        let px = rowOffset + sx * 4
        let b = Int(bytes[px])
        let g = Int(bytes[px + 1])
        let r = Int(bytes[px + 2])
        // Integer BT.601 luma approximation.
        let luma = (299 * r + 587 * g + 114 * b) / 1000
        out.append(UInt8(min(255, max(0, luma))))
      }
    }
    return VisualFrameSignature(width: gridWidth, height: gridHeight, luma: out)
  }
}

/// Ephemeral bounded FIFO buffer holding at most `capacity` recent frames in memory.
public struct BoundedFrameBuffer<Frame: Sendable>: Sendable {
  public let capacity: Int
  private var items: [Frame] = []
  public private(set) var droppedCount = 0
  public private(set) var droppedStaleCount = 0

  public init(capacity: Int = 2) {
    self.capacity = min(max(capacity, 1), 4)
  }

  public var count: Int { items.count }
  public var isEmpty: Bool { items.isEmpty }
  public var latest: Frame? { items.last }

  public mutating func append(_ frame: Frame) {
    if items.count >= capacity {
      items.removeFirst(items.count - capacity + 1)
      droppedCount += 1
    }
    items.append(frame)
  }

  public mutating func takeLatest() -> Frame? {
    guard let last = items.last else { return nil }
    items.removeAll(keepingCapacity: false)
    return last
  }

  /// Takes the newest buffered frame only if it satisfies `predicate`; otherwise clears the buffer
  /// and increments `droppedStaleCount` so outdated or mismatched frames are never resurrected.
  public mutating func takeLatestIfValid(where predicate: (Frame) -> Bool) -> Frame? {
    guard let last = items.last else { return nil }
    let discarded = items.count
    items.removeAll(keepingCapacity: false)
    guard predicate(last) else {
      droppedStaleCount += discarded
      return nil
    }
    return last
  }

  public mutating func drainAll() -> [Frame] {
    let drained = items
    items.removeAll(keepingCapacity: false)
    return drained
  }

  public mutating func clear() {
    items.removeAll(keepingCapacity: false)
  }
}

public enum CaptureFrameSource: String, Codable, Sendable {
  case still
  case liveSample
}

/// Ephemeral in-memory captured frame. Raw image bytes are redacted from logs/descriptions.
public struct CapturedFrame: Identifiable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  public let id: UUID
  public let capturedAt: Date
  public let source: CaptureFrameSource
  public let targetAppName: String
  public let targetBundleID: String?
  public let targetWindowID: UInt32?
  public let targetDisplayID: UInt32?
  public let targetScopeKey: String
  public let mimeType: String
  public let imageData: Data
  public let width: Int
  public let height: Int
  public let detail: VisualImageDetail
  public let isSensitiveContext: Bool
  public let targetApproved: Bool
  public let changeDelta: Double?
  public let taskID: UUID?

  public init(
    id: UUID = UUID(),
    capturedAt: Date = Date(),
    source: CaptureFrameSource,
    targetAppName: String,
    targetBundleID: String? = nil,
    targetWindowID: UInt32? = nil,
    targetDisplayID: UInt32? = nil,
    targetScopeKey: String,
    mimeType: String,
    imageData: Data,
    width: Int,
    height: Int,
    detail: VisualImageDetail = .auto,
    isSensitiveContext: Bool = false,
    targetApproved: Bool = false,
    changeDelta: Double? = nil,
    taskID: UUID? = nil
  ) {
    self.id = id
    self.capturedAt = capturedAt
    self.source = source
    self.targetAppName = targetAppName
    self.targetBundleID = targetBundleID
    self.targetWindowID = targetWindowID
    self.targetDisplayID = targetDisplayID
    self.targetScopeKey = targetScopeKey
    self.mimeType = mimeType
    self.imageData = imageData
    self.width = width
    self.height = height
    self.detail = detail
    self.isSensitiveContext = isSensitiveContext
    self.targetApproved = targetApproved
    self.changeDelta = changeDelta
    self.taskID = taskID
  }

  public var byteCount: Int { imageData.count }

  public var sizeLabel: String {
    if imageData.count >= 1_000_000 {
      return String(format: "%.1f MB", Double(imageData.count) / 1_000_000.0)
    }
    return "\(max(1, imageData.count / 1024)) KB"
  }

  public var dataURL: String {
    "data:\(mimeType);base64,\(imageData.base64EncodedString())"
  }

  public var description: String {
    "CapturedFrame(id: \(id.uuidString), source: \(source.rawValue), target: \(targetAppName), \(width)x\(height), \(mimeType), \(imageData.count)B, <image-redacted>)"
  }

  public var debugDescription: String { description }
}

/// Non-secret metadata for an optional, explicitly enabled local-only video replay file.
public struct ScreenReplayRecord: Identifiable, Codable, Equatable, Sendable {
  public let id: UUID
  public let startedAt: Date
  public let endedAt: Date
  public let durationSeconds: Double
  public let relativePath: String
  public let sizeBytes: UInt64
  public let codec: String
  public let targetLabel: String
  public let targetAppName: String
  public let mode: ObservationMode
  public let sampledFrameCount: Int
  public let stoppedReason: String
  public let exclusionsCount: Int
  public let wasAbortedForSensitivity: Bool

  public init(
    id: UUID = UUID(),
    startedAt: Date,
    endedAt: Date,
    durationSeconds: Double,
    relativePath: String,
    sizeBytes: UInt64,
    codec: String,
    targetLabel: String,
    targetAppName: String,
    mode: ObservationMode,
    sampledFrameCount: Int,
    stoppedReason: String,
    exclusionsCount: Int,
    wasAbortedForSensitivity: Bool = false
  ) {
    self.id = id
    self.startedAt = startedAt
    self.endedAt = endedAt
    self.durationSeconds = max(0, durationSeconds)
    self.relativePath = relativePath
    self.sizeBytes = sizeBytes
    self.codec = codec
    self.targetLabel = ScreenState.clean(targetLabel, 120)
    self.targetAppName = ScreenState.clean(targetAppName, 80)
    self.mode = mode
    self.sampledFrameCount = max(0, sampledFrameCount)
    self.stoppedReason = ScreenState.clean(stoppedReason, 160)
    self.exclusionsCount = max(0, exclusionsCount)
    self.wasAbortedForSensitivity = wasAbortedForSensitivity
  }

  public var sizeLabel: String {
    if sizeBytes >= 1_000_000 {
      return String(format: "%.1f MB", Double(sizeBytes) / 1_000_000.0)
    }
    return "\(max(1, sizeBytes / 1024)) KB"
  }
}

/// Validates private replay paths and plans oldest-first retention pruning without I/O.
public enum ReplayStoreLayout {
  public static let directoryMode: Int = 0o700
  public static let fileMode: Int = 0o600
  public static let videoFileName = "recording.mp4"
  public static let metadataFileName = "replay.json"

  public static func relativeVideoPath(for id: UUID) -> String {
    "\(id.uuidString)/\(videoFileName)"
  }

  public static func isSafeRelativePath(_ path: String) -> Bool {
    guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2 else { return false }
    guard UUID(uuidString: String(parts[0])) != nil else { return false }
    return parts[1] == videoFileName
  }

  /// Returns IDs of oldest recordings to delete so total retained size stays within `maxBytes`.
  public static func recordsToPrune(
    records: [ScreenReplayRecord],
    maxBytes: UInt64
  ) -> [UUID] {
    var total = records.reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
    guard total > maxBytes else { return [] }
    let sortedOldestFirst = records.sorted { $0.startedAt < $1.startedAt }
    var pruned: [UUID] = []
    for record in sortedOldestFirst {
      guard total > maxBytes else { break }
      pruned.append(record.id)
      total = total >= record.sizeBytes ? total - record.sizeBytes : 0
    }
    return pruned
  }
}

/// Decision produced by `VisualAdaptationPolicy` before capturing or sending a frame.
public enum ObservationPlan: Equatable, Sendable {
  case accessibilityOnly(reason: String)
  case captureAndAttach(source: CaptureFrameSource, reason: String)
  case captureLocalOnly(source: CaptureFrameSource, reason: String)
  case askUser(question: String, fallbackToAX: Bool)
  case pauseSensitive(reason: String)
}

/// Metadata for an on-screen window evaluated by `FrontWindowMatcher` (zero ScreenCaptureKit dependency).
public struct CaptureWindowDescriptor: Equatable, Sendable {
  public let windowID: UInt32
  public let ownerPID: Int32
  public let ownerName: String
  public let ownerBundleID: String?
  public let title: String?
  public let windowLayer: Int
  public let isOnScreen: Bool
  public let width: Double
  public let height: Double

  public init(
    windowID: UInt32,
    ownerPID: Int32,
    ownerName: String,
    ownerBundleID: String? = nil,
    title: String? = nil,
    windowLayer: Int = 0,
    isOnScreen: Bool = true,
    width: Double = 800,
    height: Double = 600
  ) {
    self.windowID = windowID
    self.ownerPID = ownerPID
    self.ownerName = ownerName
    self.ownerBundleID = ownerBundleID
    self.title = title
    self.windowLayer = windowLayer
    self.isOnScreen = isOnScreen
    self.width = width
    self.height = height
  }
}

public enum FrontWindowMatchResult: Equatable, Sendable {
  case matched(CaptureWindowDescriptor)
  case excluded(String)
  case notFound
}

/// Fail-closed matcher for `.frontTaskWindow`: binds to the exact PID when known,
/// prefers the matching window title, and never silently skips an excluded front window
/// to capture a different window of the same app.
public enum FrontWindowMatcher {
  public static func match(
    in windows: [CaptureWindowDescriptor],
    ownPID: Int32,
    targetPID: Int32?,
    targetBundleID: String?,
    targetAppName: String?,
    targetWindowTitle: String? = nil,
    exclusions: CaptureExclusions
  ) -> FrontWindowMatchResult {
    if exclusions.isExcludedApplication(name: targetAppName, bundleID: targetBundleID) {
      return .excluded(targetAppName ?? targetBundleID ?? "Target app")
    }

    let eligible = windows.filter { window in
      window.windowLayer == 0
        && window.isOnScreen
        && window.width >= 40
        && window.height >= 40
        && window.ownerPID != ownPID
    }

    let normalizedBundle = normalize(targetBundleID)
    let normalizedName = normalize(targetAppName)
    let ownerMatches = eligible.filter { window in
      if let targetPID {
        return window.ownerPID == targetPID
      }
      if !normalizedBundle.isEmpty {
        return normalize(window.ownerBundleID) == normalizedBundle
      }
      if !normalizedName.isEmpty {
        return normalize(window.ownerName) == normalizedName
      }
      return false
    }

    guard !ownerMatches.isEmpty else { return .notFound }

    let normalizedTitle = normalize(targetWindowTitle)
    let chosen: CaptureWindowDescriptor
    if !normalizedTitle.isEmpty {
      if let titleMatch = ownerMatches.first(where: { normalize($0.title) == normalizedTitle }) {
        chosen = titleMatch
      } else if ownerMatches.count == 1 {
        chosen = ownerMatches[0]
      } else {
        return .notFound
      }
    } else {
      chosen = ownerMatches[0]
    }

    if exclusions.isExcludedWindow(
      windowID: chosen.windowID,
      ownerName: chosen.ownerName,
      ownerBundleID: chosen.ownerBundleID
    ) {
      return .excluded(chosen.ownerName.isEmpty ? (targetAppName ?? "Window") : chosen.ownerName)
    }

    return .matched(chosen)
  }

  private static func normalize(_ value: String?) -> String {
    value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
  }
}

/// Snapshot of the currently bound capture target for change detection and session fencing.
public struct ActiveCaptureTarget: Equatable, Sendable {
  public let appName: String
  public let bundleID: String?
  public let pid: Int32?
  public let windowTitle: String?
  public let windowID: UInt32?
  public let scopeKey: String?

  public init(
    appName: String,
    bundleID: String? = nil,
    pid: Int32? = nil,
    windowTitle: String? = nil,
    windowID: UInt32? = nil,
    scopeKey: String? = nil
  ) {
    self.appName = appName
    self.bundleID = bundleID
    self.pid = pid
    self.windowTitle = windowTitle
    self.windowID = windowID
    self.scopeKey = scopeKey
  }
}

public enum CaptureTargetChange: Equatable, Sendable {
  case unchanged
  /// Same app, bundle ID, PID, and window ID, but window title changed (e.g., tab/document navigation).
  case windowContentChanged
  /// App, bundle ID, PID, window ID, scope key, or unindexed window title changed; stop and rebind.
  case reboundRequired
}

/// Pure transition rules ensuring `.frontTaskWindow` tracks app, PID, and same-app window changes
/// while explicit user-selected fixed targets stay pinned.
public enum CaptureTargetTracker {
  public static func isAppAllowed(_ appName: String, allowedApps: Set<String>) -> Bool {
    guard !allowedApps.isEmpty else { return false }
    let key = normalize(appName)
    guard !key.isEmpty else { return false }
    return allowedApps.contains { normalize($0) == key }
  }

  public static func isTargetExcluded(
    policy: CapturePolicy,
    screenApp: String,
    screenBundleID: String?,
    resolvedWindowID: UInt32?
  ) -> Bool {
    switch policy.target {
    case .frontTaskWindow:
      return policy.exclusions.isExcludedWindow(
        windowID: resolvedWindowID,
        ownerName: screenApp,
        ownerBundleID: screenBundleID
      )
    case .window(let windowID, let appName, let bundleID, _):
      return policy.exclusions.isExcludedWindow(
        windowID: windowID,
        ownerName: appName,
        ownerBundleID: bundleID
      ) || policy.exclusions.isOwnApp(bundleID: screenBundleID, name: screenApp)
        || policy.exclusions.isAlwaysBlocked(name: screenApp, bundleID: screenBundleID)
    case .application(let bundleID, let appName):
      return policy.exclusions.isExcludedApplication(name: appName, bundleID: bundleID)
        || policy.exclusions.isOwnApp(bundleID: screenBundleID, name: screenApp)
        || policy.exclusions.isAlwaysBlocked(name: screenApp, bundleID: screenBundleID)
    case .display:
      return policy.exclusions.isExcludedApplication(name: screenApp, bundleID: screenBundleID)
    }
  }

  public static func evaluateChange(
    policyTarget: CaptureTargetSelection,
    previous: ActiveCaptureTarget?,
    current: ActiveCaptureTarget
  ) -> CaptureTargetChange {
    guard policyTarget == .frontTaskWindow else { return .unchanged }
    guard let previous else { return .unchanged }

    if normalize(previous.appName) != normalize(current.appName) { return .reboundRequired }
    if normalize(previous.bundleID) != normalize(current.bundleID) { return .reboundRequired }
    if previous.pid != current.pid { return .reboundRequired }
    if previous.windowID != current.windowID { return .reboundRequired }
    if previous.scopeKey != current.scopeKey { return .reboundRequired }

    if normalize(previous.windowTitle) != normalize(current.windowTitle) {
      if current.windowID != nil && previous.windowID == current.windowID {
        return .windowContentChanged
      }
      return .reboundRequired
    }
    return .unchanged
  }

  public static func isFrameMatchingTarget(
    frame: CapturedFrame,
    policyTarget: CaptureTargetSelection,
    currentTarget: ActiveCaptureTarget?,
    sessionPID: Int32?,
    taskID: UUID,
    allowedApps: Set<String>
  ) -> Bool {
    guard frame.taskID == taskID, !frame.isSensitiveContext else { return false }
    switch policyTarget {
    case .frontTaskWindow:
      guard let currentTarget else { return false }
      guard frame.targetApproved, isAppAllowed(frame.targetAppName, allowedApps: allowedApps) else {
        return false
      }
      guard normalize(frame.targetAppName) == normalize(currentTarget.appName) else { return false }
      if let expectedBundle = currentTarget.bundleID, !normalize(expectedBundle).isEmpty {
        guard normalize(frame.targetBundleID) == normalize(expectedBundle) else { return false }
      }
      if let expectedPID = currentTarget.pid {
        guard sessionPID == nil || sessionPID == expectedPID else { return false }
      }
      if let expectedWindowID = currentTarget.windowID {
        guard frame.targetWindowID == expectedWindowID else { return false }
      }
      if let expectedScopeKey = currentTarget.scopeKey {
        guard frame.targetScopeKey == expectedScopeKey else { return false }
      }
      return true
    case .window(let windowID, _, _, _):
      return frame.targetWindowID == windowID && frame.targetScopeKey == policyTarget.scopeKey
    case .application:
      return frame.targetScopeKey == policyTarget.scopeKey
    case .display(let displayID, _, _, _):
      return frame.targetDisplayID == displayID && frame.targetScopeKey == policyTarget.scopeKey
    }
  }

  private static func normalize(_ value: String?) -> String {
    value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
  }
}

/// Pure policy deciding when to stay AX-only, capture locally, attach remotely, pause, or ask.
public enum VisualAdaptationPolicy {
  public static func hasSecureField(in screen: ScreenState) -> Bool {
    screen.controls.contains(where: \.isSecure)
  }

  public static func isAXInsufficient(_ screen: ScreenState) -> Bool {
    if !screen.controls.isEmpty { return false }
    let text = screen.rendered.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty || text == "(nothing readable)" { return true }
    if text.contains("insufficient Accessibility context") { return true }
    if text.contains("no window is open or exposed to Accessibility") { return true }
    return false
  }

  public static func goalSuggestsVisualContext(_ goal: String) -> Bool {
    let lower = goal.lowercased()
    let markers = [
      "look at", "screenshot", "what's on screen", "whats on screen", "see this",
      "this image", "this chart", "this graph", "this diagram", "this canvas",
      "visual", "color", "colour", "icon", "layout", "inspect the screen",
    ]
    return markers.contains { lower.contains($0) }
  }

  public static func decide(
    policy: CapturePolicy,
    axIsInsufficient: Bool,
    goalRequestsVisual: Bool,
    hasScreenPermission: Bool,
    isSensitiveContext: Bool,
    isTargetExcluded: Bool,
    hasVisionModel: Bool,
    hasRemoteConsent: Bool
  ) -> ObservationPlan {
    if policy.mode == .accessibility {
      return .accessibilityOnly(reason: "Accessibility mode is active.")
    }
    if isTargetExcluded {
      return .pauseSensitive(reason: "This app or window is excluded from screen capture.")
    }
    if isSensitiveContext {
      return .pauseSensitive(reason: "Secure input is active; screen capture is paused.")
    }

    let wantsVisual: Bool
    let preferredSource: CaptureFrameSource
    switch policy.mode {
    case .accessibility:
      return .accessibilityOnly(reason: "Accessibility mode is active.")
    case .screenshot:
      wantsVisual = true
      preferredSource = .still
    case .live:
      wantsVisual = true
      preferredSource = .liveSample
    case .adaptive:
      wantsVisual = axIsInsufficient || goalRequestsVisual
      preferredSource = axIsInsufficient ? .still : .liveSample
    }

    guard wantsVisual else {
      return .accessibilityOnly(reason: "Adaptive mode kept Accessibility because controls are readable.")
    }

    guard hasScreenPermission else {
      if axIsInsufficient {
        return .askUser(
          question: "This window exposes no readable controls, and Screen Recording access is off. Grant Screen Recording in Settings or tell me what to do.",
          fallbackToAX: true
        )
      }
      return .accessibilityOnly(reason: "Screen Recording permission is not granted; falling back to Accessibility.")
    }

    guard hasVisionModel else {
      if policy.localReplayRecordingEnabled && policy.mode.streamsLive {
        return .captureLocalOnly(
          source: preferredSource,
          reason: "Selected model does not advertise vision support; keeping capture local only."
        )
      }
      if axIsInsufficient {
        return .askUser(
          question: "This window has no readable Accessibility controls and the selected model does not support images. Choose a vision-capable model in Settings or tell me how to proceed.",
          fallbackToAX: true
        )
      }
      return .accessibilityOnly(reason: "Selected model does not support image input; falling back to Accessibility.")
    }

    guard hasRemoteConsent else {
      return .captureLocalOnly(
        source: preferredSource,
        reason: "Remote visual consent is required before sending any captured frame."
      )
    }

    return .captureAndAttach(source: preferredSource, reason: "Authorized \(policy.mode.title.lowercased()) capture.")
  }
}

/// Truthful sub-state of the continuous live capture stream.
/// Mapped onto existing `CaptureStatus` cases so UI views stay source-compatible.
public enum LiveStreamState: Equatable, Sendable {
  case idle
  case warming(target: String, startedAt: Date, reason: String)
  case active(target: String, sampledFrames: Int, droppedIdleFrames: Int, lastSampledAt: Date?)
  case suspended(target: String, reason: String)
  case unavailable(reason: String)
  case pausedSensitive(reason: String)

  public var isWarming: Bool {
    if case .warming = self { return true }
    return false
  }

  public var isActive: Bool {
    if case .active = self { return true }
    return false
  }

  public var isSuspended: Bool {
    if case .suspended = self { return true }
    return false
  }

  public var isUnavailable: Bool {
    if case .unavailable = self { return true }
    return false
  }

  public var isPausedSensitive: Bool {
    if case .pausedSensitive = self { return true }
    return false
  }

  public var isFallbackToAX: Bool {
    switch self {
    case .warming, .suspended, .unavailable, .pausedSensitive: true
    case .idle, .active: false
    }
  }

  public var summary: String {
    switch self {
    case .idle:
      "Live stream idle"
    case .warming(let target, _, let reason):
      "Live stream warming up for \(target) (\(reason); using Accessibility fallback)"
    case .active(let target, let sampledFrames, _, _):
      "Live stream active for \(target) (\(sampledFrames) sampled)"
    case .suspended(let target, let reason):
      "Live stream suspended for \(target) (\(reason); using Accessibility fallback)"
    case .unavailable(let reason):
      "Live stream unavailable (\(reason); using Accessibility fallback)"
    case .pausedSensitive(let reason):
      reason
    }
  }
}

/// Frame acquisition plan separating Live, Adaptive, Screenshot, and Accessibility fallback paths.
public enum FrameAcquisitionPlan: Equatable, Sendable {
  case useLiveFrame(CapturedFrame, note: String)
  case captureStill(note: String)
  case fallbackToAccessibility(reason: String)
}

/// Pure router enforcing:
/// - Live NEVER falls back to `captureStill` (explicit warming/unavailable -> AX fallback).
/// - Screenshot strictly uses on-demand still capture (never live samples or streams).
/// - Adaptive stays distinct (AX-first; reuses fresh live samples when available, still capture when AX is insufficient or no stream is running).
/// - Every live sample is checked for source, freshness, sensitivity, exclusions, and allowed target match.
public enum LiveObservationRouter {
  public static func shouldStartContinuousStream(for policy: CapturePolicy) -> Bool {
    policy.mode == .live || (policy.mode == .adaptive && policy.effectiveLocalReplayRecordingEnabled)
  }

  public static func isFresh(
    _ frame: CapturedFrame,
    maxAge: TimeInterval,
    now: Date = Date()
  ) -> Bool {
    frame.capturedAt <= now.addingTimeInterval(5)
      && now.timeIntervalSince(frame.capturedAt) <= maxAge
  }

  public static func hasWarmupTimedOut(
    state: LiveStreamState,
    timeoutSeconds: TimeInterval,
    now: Date = Date()
  ) -> Bool {
    guard case .warming(_, let startedAt, _) = state else { return false }
    return now.timeIntervalSince(startedAt) >= timeoutSeconds
  }

  public static func canRetryStart(
    lastFailureAt: Date?,
    policy: CapturePolicy,
    now: Date = Date()
  ) -> Bool {
    guard let lastFailureAt else { return true }
    return now.timeIntervalSince(lastFailureAt) >= policy.liveRetryBackoffSeconds
  }

  public static func isFrameEligible(
    _ frame: CapturedFrame,
    expectedSource: CaptureFrameSource?,
    policy: CapturePolicy,
    currentTarget: ActiveCaptureTarget?,
    sessionPID: Int32?,
    taskID: UUID,
    allowedApps: Set<String>,
    now: Date = Date()
  ) -> Bool {
    if let expectedSource, frame.source != expectedSource { return false }
    guard frame.targetApproved else { return false }
    guard isFresh(frame, maxAge: policy.maxFrameAgeSeconds, now: now) else { return false }
    guard !frame.isSensitiveContext else { return false }
    guard !policy.exclusions.isExcludedWindow(
      windowID: frame.targetWindowID,
      ownerName: frame.targetAppName,
      ownerBundleID: frame.targetBundleID
    ) else { return false }
    return CaptureTargetTracker.isFrameMatchingTarget(
      frame: frame,
      policyTarget: policy.target,
      currentTarget: currentTarget,
      sessionPID: sessionPID,
      taskID: taskID,
      allowedApps: allowedApps
    )
  }

  public static func decideAcquisition(
    policy: CapturePolicy,
    preferredSource: CaptureFrameSource,
    liveStreamState: LiveStreamState,
    bufferedLiveFrame: CapturedFrame?,
    currentTarget: ActiveCaptureTarget?,
    sessionPID: Int32?,
    taskID: UUID,
    allowedApps: Set<String>,
    isSensitiveContext: Bool,
    isTargetExcluded: Bool,
    now: Date = Date()
  ) -> FrameAcquisitionPlan {
    if policy.mode == .accessibility {
      return .fallbackToAccessibility(reason: "Accessibility mode is active.")
    }
    if isTargetExcluded {
      return .fallbackToAccessibility(reason: "This app or window is excluded from screen capture.")
    }
    if isSensitiveContext {
      return .fallbackToAccessibility(reason: "Secure input is active; screen capture is paused.")
    }

    switch policy.mode {
    case .accessibility:
      return .fallbackToAccessibility(reason: "Accessibility mode is active.")

    case .screenshot:
      // Screenshot is strictly on-demand still capture; never consumes a live stream sample.
      return .captureStill(note: "On-demand still capture.")

    case .live:
      // Hard invariant: Live mode NEVER falls back to `captureStill`.
      if let frame = bufferedLiveFrame,
        isFrameEligible(
          frame,
          expectedSource: .liveSample,
          policy: policy,
          currentTarget: currentTarget,
          sessionPID: sessionPID,
          taskID: taskID,
          allowedApps: allowedApps,
          now: now
        )
      {
        return .useLiveFrame(frame, note: "Fresh live stream sample.")
      }
      switch liveStreamState {
      case .warming(let target, _, let reason):
        return .fallbackToAccessibility(
          reason: "Live stream is warming up for \(target) (\(reason)); continuing with Accessibility only."
        )
      case .suspended(let target, let reason):
        return .fallbackToAccessibility(
          reason: "Live stream is suspended for \(target) (\(reason)); continuing with Accessibility only."
        )
      case .unavailable(let reason):
        return .fallbackToAccessibility(
          reason: "Live stream is unavailable (\(reason)); continuing with Accessibility only."
        )
      case .pausedSensitive(let reason):
        return .fallbackToAccessibility(reason: reason)
      case .active(let target, _, _, _):
        return .fallbackToAccessibility(
          reason: "Live stream is active for \(target) with no new changed frame; continuing with Accessibility only."
        )
      case .idle:
        return .fallbackToAccessibility(
          reason: "Live stream is not ready yet; continuing with Accessibility only."
        )
      }

    case .adaptive:
      if let frame = bufferedLiveFrame,
        isFrameEligible(
          frame,
          expectedSource: .liveSample,
          policy: policy,
          currentTarget: currentTarget,
          sessionPID: sessionPID,
          taskID: taskID,
          allowedApps: allowedApps,
          now: now
        )
      {
        return .useLiveFrame(frame, note: "Fresh adaptive live stream sample.")
      }
      if preferredSource == .still {
        return .captureStill(
          note: "Adaptive still capture because Accessibility controls are insufficient."
        )
      }
      if policy.effectiveLocalReplayRecordingEnabled {
        if case .pausedSensitive(let reason) = liveStreamState {
          return .fallbackToAccessibility(reason: reason)
        }
        // Adaptive remains still-capable: live replay streaming is an enhancement, not a
        // replacement for on-demand still capture when no fresh live sample is available.
        return .captureStill(
          note: "Adaptive on-demand still capture while live replay has no fresh changed frame."
        )
      }
      return .captureStill(
        note: "Adaptive on-demand still capture because visual context was requested."
      )
    }
  }

  /// Maps `LiveStreamState` onto existing `CaptureStatus` cases without breaking exhaustive UI switches.
  public static func captureStatus(
    for state: LiveStreamState,
    mode: ObservationMode,
    targetLabel: String,
    isRecording: Bool,
    recordingSeconds: Int
  ) -> CaptureStatus {
    if mode == .accessibility {
      return .accessibilityOnly
    }
    switch state {
    case .idle:
      return .armed(mode: mode, target: targetLabel)
    case .warming(let target, _, _):
      return .live(
        target: "\(target) (warming… · Accessibility fallback)",
        sampledFrames: 0,
        droppedIdleFrames: 0,
        isRecording: isRecording,
        recordingSeconds: recordingSeconds
      )
    case .active(let target, let sampledFrames, let droppedIdleFrames, _):
      return .live(
        target: target,
        sampledFrames: sampledFrames,
        droppedIdleFrames: droppedIdleFrames,
        isRecording: isRecording,
        recordingSeconds: recordingSeconds
      )
    case .suspended(let target, let reason):
      return .pausedSensitive(
        reason: "Live stream suspended · \(target) · \(reason) · Using Accessibility fallback"
      )
    case .unavailable(let reason):
      return .failed("Live unavailable · \(reason) · Using Accessibility fallback")
    case .pausedSensitive(let reason):
      return .pausedSensitive(reason: reason)
    }
  }
}
