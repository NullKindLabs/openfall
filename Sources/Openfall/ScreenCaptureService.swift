import Foundation
import OpenfallCore

#if canImport(ScreenCaptureKit)
  import AppKit
  import AVFoundation
  import Carbon.HIToolbox
  import CoreGraphics
  import CoreImage
  import CoreMedia
  import CoreVideo
  import ImageIO
  import ScreenCaptureKit
  import UniformTypeIdentifiers
#endif

struct CaptureDisplayOption: Identifiable, Equatable, Sendable {
  let id: UInt32
  let label: String
  let width: Int
  let height: Int
}

struct CaptureAppOption: Identifiable, Equatable, Sendable {
  let bundleID: String
  let appName: String
  let pid: pid_t
  var id: String { bundleID }
}

struct CaptureWindowOption: Identifiable, Equatable, Sendable {
  let windowID: UInt32
  let appName: String
  let bundleID: String?
  let title: String
  let width: Int
  let height: Int
  var id: UInt32 { windowID }

  var label: String {
    let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return cleanTitle.isEmpty ? "\(appName) window" : "\(appName) — \(ScreenState.clean(cleanTitle, 56))"
  }
}

struct ShareableInventory: Sendable {
  let displays: [CaptureDisplayOption]
  let apps: [CaptureAppOption]
  let windows: [CaptureWindowOption]
}

struct ResolvedCaptureMetadata: Sendable {
  let targetAppName: String
  let targetBundleID: String?
  let targetPID: pid_t?
  let targetWindowID: UInt32?
  let targetDisplayID: UInt32?
  let targetScopeKey: String
  let targetLabel: String
  let targetApproved: Bool
  let exclusionsCount: Int
}

enum ScreenCaptureServiceError: LocalizedError, Sendable {
  case unavailable
  case permissionDenied
  case sensitiveInputActive
  case stillCaptureForbiddenInLiveMode
  case targetExcluded(String)
  case targetNotFound(String)
  case encodingFailed
  case captureFailed(String)

  var errorDescription: String? {
    switch self {
    case .unavailable:
      "ScreenCaptureKit is unavailable on this platform."
    case .permissionDenied:
      "Screen Recording access is off. Enable Windwake in System Settings → Privacy & Security → Screen & System Audio Recording."
    case .sensitiveInputActive:
      "Secure input is active; screen capture is paused."
    case .stillCaptureForbiddenInLiveMode:
      "Live mode never falls back to still capture; using Accessibility fallback instead."
    case .targetExcluded(let name):
      "\(name) is excluded from screen capture."
    case .targetNotFound(let label):
      "Could not find capture target: \(label)."
    case .encodingFailed:
      "Could not encode captured frame."
    case .captureFailed(let message):
      message
    }
  }
}

#if canImport(ScreenCaptureKit)
  /// Native macOS ScreenCaptureKit helper for permissions, enumeration, filtering, and still capture.
  enum ScreenCaptureService {
    /// Non-prompting check; never triggers a Screen Recording permission dialog.
    static func preflightPermission() -> Bool {
      CGPreflightScreenCaptureAccess()
    }

    /// Prompts macOS Screen Recording permission only when explicitly initiated by the user.
    static func requestPermission() -> Bool {
      CGRequestScreenCaptureAccess()
    }

    static func isSecureInputActive() -> Bool {
      IsSecureEventInputEnabled()
    }

    static func listTargets(exclusions: CaptureExclusions) async throws -> ShareableInventory {
      guard preflightPermission() else { throw ScreenCaptureServiceError.permissionDenied }
      let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
      let ownPID = ProcessInfo.processInfo.processIdentifier

      let displays = content.displays.enumerated().map { index, display in
        CaptureDisplayOption(
          id: display.displayID,
          label: index == 0 ? "Main display" : "Display \(index + 1)",
          width: display.width,
          height: display.height
        )
      }

      var seenBundleIDs = Set<String>()
      let apps = content.applications.compactMap { app -> CaptureAppOption? in
        guard app.processID != ownPID else { return nil }
        let bundleID = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty, seenBundleIDs.insert(bundleID.lowercased()).inserted else {
          return nil
        }
        let name = app.applicationName.isEmpty ? bundleID : app.applicationName
        guard !exclusions.isOwnApp(bundleID: bundleID, name: name),
          !exclusions.isAlwaysBlocked(name: name, bundleID: bundleID)
        else { return nil }
        return CaptureAppOption(bundleID: bundleID, appName: name, pid: app.processID)
      }.sorted { $0.appName.localizedCaseInsensitiveCompare($1.appName) == .orderedAscending }

      let windows = content.windows.compactMap { window -> CaptureWindowOption? in
        guard let owner = window.owningApplication, owner.processID != ownPID else { return nil }
        guard window.windowLayer == 0, window.isOnScreen else { return nil }
        guard window.frame.width >= 60, window.frame.height >= 40 else { return nil }
        let ownerName = owner.applicationName.isEmpty ? owner.bundleIdentifier : owner.applicationName
        guard !exclusions.isOwnApp(bundleID: owner.bundleIdentifier, name: ownerName),
          !exclusions.isAlwaysBlocked(name: ownerName, bundleID: owner.bundleIdentifier)
        else { return nil }
        return CaptureWindowOption(
          windowID: window.windowID,
          appName: ownerName,
          bundleID: owner.bundleIdentifier.isEmpty ? nil : owner.bundleIdentifier,
          title: window.title ?? "",
          width: Int(window.frame.width),
          height: Int(window.frame.height)
        )
      }

      return ShareableInventory(displays: displays, apps: apps, windows: windows)
    }

    static func resolveFilter(
      selection: CaptureTargetSelection,
      exclusions: CaptureExclusions,
      frontTaskAppName: String?,
      frontTaskBundleID: String?,
      frontTaskPID: pid_t?,
      frontTaskWindowTitle: String? = nil,
      allowedTaskApps: Set<String>
    ) async throws -> (filter: SCContentFilter, meta: ResolvedCaptureMetadata, width: Int, height: Int) {
      let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
      let ownPID = ProcessInfo.processInfo.processIdentifier

      func isAllowed(_ name: String) -> Bool {
        CaptureTargetTracker.isAppAllowed(name, allowedApps: allowedTaskApps)
      }

      switch selection {
      case .frontTaskWindow:
        let descriptors = content.windows.compactMap { window -> CaptureWindowDescriptor? in
          guard let owner = window.owningApplication else { return nil }
          return CaptureWindowDescriptor(
            windowID: window.windowID,
            ownerPID: owner.processID,
            ownerName: owner.applicationName,
            ownerBundleID: owner.bundleIdentifier.isEmpty ? nil : owner.bundleIdentifier,
            title: window.title,
            windowLayer: window.windowLayer,
            isOnScreen: window.isOnScreen,
            width: window.frame.width,
            height: window.frame.height
          )
        }
        let match = FrontWindowMatcher.match(
          in: descriptors,
          ownPID: ownPID,
          targetPID: frontTaskPID,
          targetBundleID: frontTaskBundleID,
          targetAppName: frontTaskAppName,
          targetWindowTitle: frontTaskWindowTitle,
          exclusions: exclusions
        )
        let matchedDescriptor: CaptureWindowDescriptor
        switch match {
        case .matched(let desc):
          matchedDescriptor = desc
        case .excluded(let name):
          throw ScreenCaptureServiceError.targetExcluded(name)
        case .notFound:
          throw ScreenCaptureServiceError.targetNotFound(frontTaskAppName ?? "front task window")
        }
        guard let window = content.windows.first(where: { $0.windowID == matchedDescriptor.windowID }),
          let owner = window.owningApplication,
          owner.processID != ownPID
        else {
          throw ScreenCaptureServiceError.targetNotFound(frontTaskAppName ?? "front task window")
        }
        let appName = owner.applicationName.isEmpty ? (frontTaskAppName ?? "Unknown app") : owner.applicationName
        let bundleID = owner.bundleIdentifier.isEmpty ? frontTaskBundleID : owner.bundleIdentifier
        guard !exclusions.isExcludedWindow(windowID: window.windowID, ownerName: appName, ownerBundleID: bundleID) else {
          throw ScreenCaptureServiceError.targetExcluded(appName)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let meta = ResolvedCaptureMetadata(
          targetAppName: appName,
          targetBundleID: bundleID,
          targetPID: owner.processID,
          targetWindowID: window.windowID,
          targetDisplayID: nil,
          targetScopeKey: CaptureTargetSelection.window(
            windowID: window.windowID, appName: appName, bundleID: bundleID, title: window.title
          ).scopeKey,
          targetLabel: "\(appName) window",
          targetApproved: isAllowed(appName),
          exclusionsCount: exclusions.userExclusionCount
        )
        return (filter, meta, max(1, Int(window.frame.width)), max(1, Int(window.frame.height)))

      case .window(let windowID, let appName, let bundleID, _):
        guard !exclusions.isExcludedWindow(windowID: windowID, ownerName: appName, ownerBundleID: bundleID) else {
          throw ScreenCaptureServiceError.targetExcluded(appName)
        }
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
          throw ScreenCaptureServiceError.targetNotFound(selection.displayLabel)
        }
        let owner = window.owningApplication
        if owner?.processID == ownPID {
          throw ScreenCaptureServiceError.targetExcluded("Windwake")
        }
        let resolvedName = owner?.applicationName ?? appName
        let resolvedBundle = owner?.bundleIdentifier ?? bundleID
        guard !exclusions.isExcludedWindow(windowID: window.windowID, ownerName: resolvedName, ownerBundleID: resolvedBundle) else {
          throw ScreenCaptureServiceError.targetExcluded(resolvedName)
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let meta = ResolvedCaptureMetadata(
          targetAppName: resolvedName,
          targetBundleID: resolvedBundle,
          targetPID: owner?.processID,
          targetWindowID: window.windowID,
          targetDisplayID: nil,
          targetScopeKey: selection.scopeKey,
          targetLabel: selection.displayLabel,
          targetApproved: true,
          exclusionsCount: exclusions.userExclusionCount
        )
        return (filter, meta, max(1, Int(window.frame.width)), max(1, Int(window.frame.height)))

      case .application(let bundleID, let appName):
        guard !exclusions.isExcludedApplication(name: appName, bundleID: bundleID) else {
          throw ScreenCaptureServiceError.targetExcluded(appName)
        }
        guard let app = content.applications.first(where: {
          $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame
        }), app.processID != ownPID else {
          throw ScreenCaptureServiceError.targetNotFound(appName)
        }
        let appWindows = content.windows.filter {
          $0.owningApplication?.processID == app.processID
            && $0.windowLayer == 0
            && $0.isOnScreen
            && $0.frame.width >= 40
            && $0.frame.height >= 40
            && !exclusions.userExcludedWindowIDs.contains($0.windowID)
        }
        let largestAppWindow = appWindows.max {
          ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height)
        }
        let chosenDisplay: SCDisplay? = {
          guard let winFrame = largestAppWindow?.frame else { return content.displays.first }
          return content.displays.max { lhs, rhs in
            let li = lhs.frame.intersection(winFrame)
            let ri = rhs.frame.intersection(winFrame)
            let la = li.isNull ? 0 : li.width * li.height
            let ra = ri.isNull ? 0 : ri.width * ri.height
            return la < ra
          } ?? content.displays.first
        }()
        guard let display = chosenDisplay else {
          throw ScreenCaptureServiceError.targetNotFound("display")
        }
        let excludedWindows = content.windows.filter {
          exclusions.userExcludedWindowIDs.contains($0.windowID)
        }
        let filter = SCContentFilter(
          display: display,
          including: [app],
          exceptingWindows: excludedWindows
        )
        let meta = ResolvedCaptureMetadata(
          targetAppName: app.applicationName.isEmpty ? appName : app.applicationName,
          targetBundleID: app.bundleIdentifier,
          targetPID: app.processID,
          targetWindowID: nil,
          targetDisplayID: display.displayID,
          targetScopeKey: selection.scopeKey,
          targetLabel: "\(app.applicationName.isEmpty ? appName : app.applicationName) app",
          targetApproved: true,
          exclusionsCount: exclusions.userExclusionCount
        )
        return (filter, meta, display.width, display.height)

      case .display(let displayID, let label, _, _):
        guard let display = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
          throw ScreenCaptureServiceError.targetNotFound(label)
        }
        // Exclude own app, always-blocked apps, user-excluded apps, and user-excluded window IDs.
        let excludedWindows = content.windows.filter { window in
          let owner = window.owningApplication
          if owner?.processID == ownPID { return true }
          return exclusions.isExcludedWindow(
            windowID: window.windowID,
            ownerName: owner?.applicationName,
            ownerBundleID: owner?.bundleIdentifier
          )
        }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        let meta = ResolvedCaptureMetadata(
          targetAppName: "Display",
          targetBundleID: nil,
          targetPID: nil,
          targetWindowID: nil,
          targetDisplayID: display.displayID,
          targetScopeKey: selection.scopeKey,
          targetLabel: "\(label) (exclusions applied)",
          targetApproved: true,
          exclusionsCount: exclusions.userExclusionCount
        )
        return (filter, meta, display.width, display.height)
      }
    }

    static func scaledDimensions(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
      let safeW = max(1, width)
      let safeH = max(1, height)
      let longest = max(safeW, safeH)
      guard longest > maxDimension else {
        // Ensure even dimensions for video encoders.
        return (max(2, safeW - (safeW % 2)), max(2, safeH - (safeH % 2)))
      }
      let scale = Double(maxDimension) / Double(longest)
      let w = max(2, Int((Double(safeW) * scale).rounded()) & ~1)
      let h = max(2, Int((Double(safeH) * scale).rounded()) & ~1)
      return (w, h)
    }

    static func makeStreamConfiguration(
      width: Int,
      height: Int,
      policy: CapturePolicy,
      forLiveStream: Bool,
      recordingReplay: Bool
    ) -> SCStreamConfiguration {
      let scaled = scaledDimensions(width: width, height: height, maxDimension: policy.maxImageDimension)
      let config = SCStreamConfiguration()
      config.width = scaled.width
      config.height = scaled.height
      config.pixelFormat = kCVPixelFormatType_32BGRA
      config.showsCursor = recordingReplay
      // Hard-locked off: no system audio and no microphone capture.
      config.capturesAudio = false
      config.captureMicrophone = false
      config.scalesToFit = true
      config.queueDepth = forLiveStream ? 3 : 1
      if forLiveStream {
        let fps: Int32 = recordingReplay ? 15 : 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: fps)
      }
      return config
    }

    static func captureStill(
      policy: CapturePolicy,
      frontTaskAppName: String?,
      frontTaskBundleID: String?,
      frontTaskPID: pid_t?,
      frontTaskWindowTitle: String? = nil,
      allowedTaskApps: Set<String>,
      taskID: UUID?
    ) async throws -> (frame: CapturedFrame, meta: ResolvedCaptureMetadata) {
      // Hard invariant: Live mode NEVER falls back to still capture.
      guard policy.mode.allowsStillCapture else {
        throw ScreenCaptureServiceError.stillCaptureForbiddenInLiveMode
      }
      guard preflightPermission() else { throw ScreenCaptureServiceError.permissionDenied }
      guard !isSecureInputActive() else { throw ScreenCaptureServiceError.sensitiveInputActive }

      let resolved = try await resolveFilter(
        selection: policy.target,
        exclusions: policy.exclusions,
        frontTaskAppName: frontTaskAppName,
        frontTaskBundleID: frontTaskBundleID,
        frontTaskPID: frontTaskPID,
        frontTaskWindowTitle: frontTaskWindowTitle,
        allowedTaskApps: allowedTaskApps
      )
      try Task.checkCancellation()
      guard !isSecureInputActive() else { throw ScreenCaptureServiceError.sensitiveInputActive }
      let config = makeStreamConfiguration(
        width: resolved.width,
        height: resolved.height,
        policy: policy,
        forLiveStream: false,
        recordingReplay: false
      )
      let image = try await SCScreenshotManager.captureImage(
        contentFilter: resolved.filter,
        configuration: config
      )
      try Task.checkCancellation()
      guard !isSecureInputActive() else { throw ScreenCaptureServiceError.sensitiveInputActive }
      guard let encoded = encodeJPEG(image, maxDimension: policy.maxImageDimension, maxBytes: policy.maxImageBytes) else {
        throw ScreenCaptureServiceError.encodingFailed
      }
      let frame = CapturedFrame(
        source: .still,
        targetAppName: resolved.meta.targetAppName,
        targetBundleID: resolved.meta.targetBundleID,
        targetWindowID: resolved.meta.targetWindowID,
        targetDisplayID: resolved.meta.targetDisplayID,
        targetScopeKey: resolved.meta.targetScopeKey,
        mimeType: "image/jpeg",
        imageData: encoded.data,
        width: encoded.width,
        height: encoded.height,
        detail: policy.imageDetail,
        isSensitiveContext: false,
        targetApproved: resolved.meta.targetApproved,
        changeDelta: nil,
        taskID: taskID
      )
      return (frame, resolved.meta)
    }

    static func encodeJPEG(
      _ cgImage: CGImage,
      maxDimension: Int,
      maxBytes: Int
    ) -> (data: Data, width: Int, height: Int)? {
      let sized = resizeIfNeeded(cgImage, maxDimension: maxDimension) ?? cgImage
      let qualities: [CGFloat] = [0.78, 0.62, 0.46, 0.32]
      for quality in qualities {
        let buffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
          buffer,
          UTType.jpeg.identifier as CFString,
          1,
          nil
        ) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, sized, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { continue }
        let data = buffer as Data
        if data.count <= maxBytes {
          return (data, sized.width, sized.height)
        }
      }
      return nil
    }

    private static func resizeIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage? {
      let longest = max(image.width, image.height)
      guard longest > maxDimension else { return image }
      let scaled = scaledDimensions(width: image.width, height: image.height, maxDimension: maxDimension)
      guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
        let ctx = CGContext(
          data: nil,
          width: scaled.width,
          height: scaled.height,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
      else { return nil }
      ctx.interpolationQuality = .high
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: scaled.width, height: scaled.height))
      return ctx.makeImage()
    }

    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    fileprivate static func jpegFromPixelBuffer(
      _ pixelBuffer: CVPixelBuffer,
      maxDimension: Int,
      maxBytes: Int
    ) -> (data: Data, width: Int, height: Int)? {
      let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
      guard let cgImage = sharedCIContext.createCGImage(ciImage, from: ciImage.extent) else { return nil }
      return encodeJPEG(cgImage, maxDimension: maxDimension, maxBytes: maxBytes)
    }

    fileprivate static func signatureFromPixelBuffer(_ pixelBuffer: CVPixelBuffer) -> VisualFrameSignature? {
      let flags = CVPixelBufferLockFlags.readOnly
      guard CVPixelBufferLockBaseAddress(pixelBuffer, flags) == kCVReturnSuccess else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, flags) }
      guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
      let width = CVPixelBufferGetWidth(pixelBuffer)
      let height = CVPixelBufferGetHeight(pixelBuffer)
      let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
      let totalBytes = bytesPerRow * height
      let buffer = UnsafeBufferPointer(
        start: base.assumingMemoryBound(to: UInt8.self),
        count: totalBytes
      )
      return FrameChangeDetector.downsampleBGRA(
        buffer,
        width: width,
        height: height,
        bytesPerRow: bytesPerRow
      )
    }
  }

  /// Task-scoped ScreenCaptureKit live stream with bounded local change detection and optional local MP4 replay.
  final class LiveCaptureSession: NSObject, SCStreamOutput, SCStreamDelegate, SCRecordingOutputDelegate, @unchecked Sendable {
    struct Stats: Sendable {
      let sampledFrames: Int
      let droppedIdleFrames: Int
      let droppedCooldownFrames: Int
      let droppedBufferFrames: Int
      let droppedStaleFrames: Int
      let hasFrameForCurrentEpoch: Bool
      let lastSampledAt: Date?
      let isRecording: Bool
      let recordingSeconds: Int
    }

    enum StreamEvent: Sendable {
      case signalIdle
      case signalBlank
      case suspended(reason: String)
      case sensitiveAbort(reason: String)
      case stopped(reason: String)
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.openfall.desktop.capture", qos: .userInitiated)
    private let policy: CapturePolicy
    let meta: ResolvedCaptureMetadata
    let taskID: UUID
    private let replayStore: ScreenReplayStore
    private let sensitivityCheck: @Sendable () -> Bool
    private let onStats: @Sendable (Stats) -> Void
    private let onEvent: @Sendable (StreamEvent) -> Void
    private let onError: @Sendable (String) -> Void
    private let onReplayFinished: @Sendable (ScreenReplayRecord) -> Void

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var replaySessionID: UUID?
    private var replayVideoURL: URL?
    private var replayRelativePath: String?
    private var recordingStartedAt: Date?
    private var streamStartedAt: Date?
    private var detector: FrameChangeDetector
    private var frameBuffer: BoundedFrameBuffer<CapturedFrame>
    private var frameEpoch: UInt64 = 0
    private var totalSampledFrames = 0
    private var totalSkippedIdleFrames = 0
    private var totalSkippedCooldownFrames = 0
    private var didEverDeliverCompleteFrame = false
    private var hasFrameForCurrentEpoch = false
    private var lastSampledAt: Date?
    private var isStopped = false
    private var wasAbortedForSensitivity = false
    private var lastStopReason = "Task ended"
    private var capMonitorTask: Task<Void, Never>?
    private var recordingFinishWaiter: CheckedContinuation<Void, Never>?
    private var recordingDidFinish = false

    init(
      policy: CapturePolicy,
      meta: ResolvedCaptureMetadata,
      taskID: UUID,
      replayStore: ScreenReplayStore,
      sensitivityCheck: @escaping @Sendable () -> Bool,
      onStats: @escaping @Sendable (Stats) -> Void,
      onEvent: @escaping @Sendable (StreamEvent) -> Void = { _ in },
      onError: @escaping @Sendable (String) -> Void,
      onReplayFinished: @escaping @Sendable (ScreenReplayRecord) -> Void
    ) {
      self.policy = policy
      self.meta = meta
      self.taskID = taskID
      self.replayStore = replayStore
      self.sensitivityCheck = sensitivityCheck
      self.onStats = onStats
      self.onEvent = onEvent
      self.onError = onError
      self.onReplayFinished = onReplayFinished
      self.detector = FrameChangeDetector(
        threshold: policy.changeThreshold,
        minimumIntervalSeconds: policy.sampleIntervalSeconds
      )
      self.frameBuffer = BoundedFrameBuffer(capacity: policy.maxBufferedFrames)
      super.init()
    }

    // Consume the non-Sendable filter on the caller's actor before suspending.
    @MainActor
    func configure(filter: SCContentFilter, width: Int, height: Int) throws {
      let recordVideo = policy.effectiveLocalReplayRecordingEnabled
      let config = ScreenCaptureService.makeStreamConfiguration(
        width: width,
        height: height,
        policy: policy,
        forLiveStream: true,
        recordingReplay: recordVideo
      )
      let stream = SCStream(filter: filter, configuration: config, delegate: self)
      try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)

      if recordVideo {
        let sessionID = UUID()
        let output = try replayStore.prepareSessionOutput(id: sessionID)
        let recConfig = SCRecordingOutputConfiguration()
        recConfig.outputURL = output.videoURL
        recConfig.outputFileType = .mp4
        recConfig.videoCodecType = .hevc
        let recording = SCRecordingOutput(configuration: recConfig, delegate: self)
        do {
          try stream.addRecordingOutput(recording)
        } catch {
          replayStore.removeEmptySessionDirectory(id: sessionID)
          throw error
        }
        lock.withLock {
          self.recordingOutput = recording
          self.replaySessionID = sessionID
          self.replayVideoURL = output.videoURL
          self.replayRelativePath = output.relativePath
          self.recordingStartedAt = Date()
        }
      }

      let startState: (stopped: Bool, replayID: UUID?) = lock.withLock {
        () -> (stopped: Bool, replayID: UUID?) in
        if isStopped {
          let recID = replaySessionID
          replaySessionID = nil
          replayVideoURL = nil
          replayRelativePath = nil
          recordingStartedAt = nil
          recordingOutput = nil
          return (stopped: true, replayID: recID)
        }
        self.stream = stream
        return (stopped: false, replayID: nil)
      }
      if startState.stopped {
        if let recID = startState.replayID {
          replayStore.removeEmptySessionDirectory(id: recID)
        }
        throw CancellationError()
      }
    }

    func start() async throws {
      guard let stream = lock.withLock({ isStopped ? nil : self.stream }) else {
        throw CancellationError()
      }
      do {
        try await stream.startCapture()
      } catch {
        await stop(reason: "Failed to start capture: \(error.localizedDescription)")
        throw error
      }

      let startCheck = lock.withLock { () -> (stopped: Bool, recording: SCRecordingOutput?) in
        if !isStopped {
          streamStartedAt = Date()
        }
        return (stopped: isStopped, recording: recordingOutput)
      }
      let stoppedDuringStart = startCheck.stopped
      let activeRec = startCheck.recording
      if stoppedDuringStart {
        if let activeRec { try? stream.removeRecordingOutput(activeRec) }
        try? stream.removeStreamOutput(self, type: .screen)
        try? await stream.stopCapture()
        throw CancellationError()
      }

      // Always run the lightweight monitor while live so sensitivity aborts and warmup timeouts
      // fire promptly even when local replay recording is off and the screen is static.
      startCapMonitor()
      emitStats()
    }

    func clearBufferedFrames() {
      lock.lock()
      frameEpoch &+= 1
      frameBuffer.clear()
      detector.reset()
      hasFrameForCurrentEpoch = false
      lock.unlock()
    }

    func takeLatestFrame() -> CapturedFrame? {
      lock.lock()
      defer { lock.unlock() }
      guard !isStopped else { return nil }
      return frameBuffer.takeLatest()
    }

    func takeLatestFreshFrame(maxAge: TimeInterval, now: Date = Date()) -> CapturedFrame? {
      lock.lock()
      defer { lock.unlock() }
      guard !isStopped else { return nil }
      return frameBuffer.takeLatestIfValid { frame in
        frame.source == .liveSample && LiveObservationRouter.isFresh(frame, maxAge: maxAge, now: now)
      }
    }

    @discardableResult
    func stop(reason: String, abortedForSensitivity: Bool = false) async -> Bool {
      let stopState = lock.withLock {
        () -> (
          stream: SCStream?, recording: SCRecordingOutput?, monitor: Task<Void, Never>?
        )? in
        guard !isStopped else { return nil }
        isStopped = true
        frameEpoch &+= 1
        lastStopReason = reason
        wasAbortedForSensitivity = abortedForSensitivity
        let activeStream = stream
        let activeRecording = recordingOutput
        stream = nil
        recordingOutput = nil
        frameBuffer.clear()
        let monitor = capMonitorTask
        capMonitorTask = nil
        return (
          stream: activeStream, recording: activeRecording, monitor: monitor
        )
      }
      guard let stopState else { return false }

      stopState.monitor?.cancel()

      if let activeStream = stopState.stream {
        if let activeRecording = stopState.recording {
          try? activeStream.removeRecordingOutput(activeRecording)
        }
        try? activeStream.removeStreamOutput(self, type: .screen)
        try? await activeStream.stopCapture()
        if stopState.recording != nil {
          await waitForRecordingFinish(timeout: .seconds(3))
        }
      }
      finalizeReplayIfNeeded(reason: reason, abortedForSensitivity: abortedForSensitivity)
      return true
    }

    private func waitForRecordingFinish(timeout: Duration) async {
      let alreadyDone = lock.withLock { recordingDidFinish }
      if alreadyDone { return }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let shouldWait: Bool = lock.withLock {
          if recordingDidFinish { return false }
          recordingFinishWaiter = continuation
          return true
        }
        if !shouldWait {
          continuation.resume()
          return
        }
        Task { [weak self] in
          try? await Task.sleep(for: timeout)
          self?.resumeRecordingWaiter()
        }
      }
    }

    private func resumeRecordingWaiter() {
      lock.lock()
      recordingDidFinish = true
      let waiter = recordingFinishWaiter
      recordingFinishWaiter = nil
      lock.unlock()
      waiter?.resume()
    }

    private func startCapMonitor() {
      let maxSeconds = policy.maxRecordingDurationSeconds
      let maxBytes = policy.maxRecordingBytes
      let warmupTimeout = policy.liveWarmupTimeoutSeconds
      let store = replayStore
      let task = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard let self, !Task.isCancelled else { break }
          let snapshot: (
            stopped: Bool,
            startedAt: Date?,
            videoURL: URL?,
            streamStartedAt: Date?,
            didDeliverFrame: Bool
          ) = self.lock.withLock {
            (
              stopped: self.isStopped,
              startedAt: self.recordingStartedAt,
              videoURL: self.replayVideoURL,
              streamStartedAt: self.streamStartedAt,
              didDeliverFrame: self.didEverDeliverCompleteFrame
            )
          }
          if snapshot.stopped { break }
          if self.sensitivityCheck() {
            let reason = "Secure input became active; capture paused."
            if await self.stop(reason: reason, abortedForSensitivity: true) {
              self.onEvent(.sensitiveAbort(reason: reason))
              self.onError(reason)
            }
            break
          }
          if !snapshot.didDeliverFrame,
            let streamStarted = snapshot.streamStartedAt,
            Date().timeIntervalSince(streamStarted) >= warmupTimeout
          {
            let reason = "Stream produced no frames within \(Int(warmupTimeout.rounded()))s"
            if await self.stop(reason: reason) {
              self.onEvent(.stopped(reason: reason))
              self.onError(reason)
            }
            break
          }
          if let started = snapshot.startedAt, Int(Date().timeIntervalSince(started)) >= maxSeconds {
            let reason = "Reached maximum recording duration (\(maxSeconds)s)."
            if await self.stop(reason: reason) {
              self.onEvent(.stopped(reason: reason))
            }
            break
          }
          if let url = snapshot.videoURL, store.fileSize(at: url) >= maxBytes {
            let reason = "Reached maximum recording file size."
            if await self.stop(reason: reason) {
              self.onEvent(.stopped(reason: reason))
            }
            break
          }
          self.emitStats()
        }
      }
      lock.lock()
      capMonitorTask = task
      lock.unlock()
    }

    private func finalizeReplayIfNeeded(reason: String, abortedForSensitivity: Bool) {
      let details: (id: UUID, url: URL, rel: String, startedAt: Date, sampled: Int)?
      lock.lock()
      if let id = replaySessionID, let url = replayVideoURL, let rel = replayRelativePath,
        let startedAt = recordingStartedAt
      {
        details = (id, url, rel, startedAt, totalSampledFrames)
        replaySessionID = nil
        replayVideoURL = nil
        replayRelativePath = nil
        recordingStartedAt = nil
      } else {
        details = nil
      }
      lock.unlock()

      guard let details else { return }
      let bytes = replayStore.fileSize(at: details.url)
      guard bytes > 0 else {
        replayStore.removeEmptySessionDirectory(id: details.id)
        return
      }
      let endedAt = Date()
      let record = ScreenReplayRecord(
        id: details.id,
        startedAt: details.startedAt,
        endedAt: endedAt,
        durationSeconds: endedAt.timeIntervalSince(details.startedAt),
        relativePath: details.rel,
        sizeBytes: bytes,
        codec: "hevc",
        targetLabel: meta.targetLabel,
        targetAppName: meta.targetAppName,
        mode: policy.mode,
        sampledFrameCount: details.sampled,
        stoppedReason: reason,
        exclusionsCount: meta.exclusionsCount,
        wasAbortedForSensitivity: abortedForSensitivity
      )
      try? replayStore.saveMetadata(record)
      replayStore.enforceStorageLimit(maxBytes: policy.maxReplayStorageBytes)
      onReplayFinished(record)
    }

    private func emitStats() {
      lock.lock()
      guard !isStopped else {
        lock.unlock()
        return
      }
      let seconds = recordingStartedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
      let stats = Stats(
        sampledFrames: totalSampledFrames,
        droppedIdleFrames: totalSkippedIdleFrames,
        droppedCooldownFrames: totalSkippedCooldownFrames,
        droppedBufferFrames: frameBuffer.droppedCount,
        droppedStaleFrames: frameBuffer.droppedStaleCount,
        hasFrameForCurrentEpoch: hasFrameForCurrentEpoch,
        lastSampledAt: lastSampledAt,
        isRecording: recordingOutput != nil,
        recordingSeconds: seconds
      )
      lock.unlock()
      onStats(stats)
    }

    // MARK: SCStreamOutput

    func stream(
      _ stream: SCStream,
      didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
      of outputType: SCStreamOutputType
    ) {
      // Hard guard: never process audio or microphone buffers.
      guard outputType == .screen, sampleBuffer.isValid else { return }
      lock.lock()
      if isStopped {
        lock.unlock()
        return
      }
      let epoch = frameEpoch
      lock.unlock()

      if sensitivityCheck() {
        let reason = "Secure input became active; capture paused."
        Task { [weak self] in
          guard let self else { return }
          if await self.stop(reason: reason, abortedForSensitivity: true) {
            self.onEvent(.sensitiveAbort(reason: reason))
            self.onError(reason)
          }
        }
        return
      }

      guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
        sampleBuffer, createIfNecessary: false
      ) as? [[SCStreamFrameInfo: Any]],
        let attachments = attachmentsArray.first,
        let statusRaw = attachments[.status] as? Int,
        let status = SCFrameStatus(rawValue: statusRaw)
      else { return }

      guard status == .complete else {
        switch status {
        case .idle:
          onEvent(.signalIdle)
        case .blank, .started:
          // Blank/started surfaces cannot reuse a previously sampled frame; require a fresh complete frame.
          clearBufferedFrames()
          onEvent(.signalBlank)
        case .suspended:
          // Suspended windows must not replay old buffered pixels when they return.
          clearBufferedFrames()
          onEvent(.suspended(reason: "Target window is suspended or occluded"))
        case .stopped:
          let reason = "Stream stopped by macOS"
          Task { [weak self] in
            guard let self else { return }
            if await self.stop(reason: reason) {
              self.onEvent(.stopped(reason: reason))
              self.onError(reason)
            }
          }
        case .complete:
          break
        @unknown default:
          break
        }
        return
      }

      guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
      let signature = ScreenCaptureService.signatureFromPixelBuffer(pixelBuffer)
      let nowSeconds = ProcessInfo.processInfo.systemUptime

      lock.lock()
      guard !isStopped, frameEpoch == epoch else {
        lock.unlock()
        return
      }
      didEverDeliverCompleteFrame = true
      let eval = detector.evaluate(signature: signature, at: nowSeconds)
      switch eval.decision {
      case .unchanged:
        totalSkippedIdleFrames += 1
      case .cooldownActive:
        totalSkippedCooldownFrames += 1
      default:
        break
      }
      lock.unlock()
      guard eval.shouldSample else {
        emitStats()
        return
      }

      guard let encoded = ScreenCaptureService.jpegFromPixelBuffer(
        pixelBuffer,
        maxDimension: policy.maxImageDimension,
        maxBytes: policy.maxImageBytes
      ) else { return }

      if sensitivityCheck() {
        let reason = "Secure input became active; capture paused."
        Task { [weak self] in
          guard let self else { return }
          if await self.stop(reason: reason, abortedForSensitivity: true) {
            self.onEvent(.sensitiveAbort(reason: reason))
            self.onError(reason)
          }
        }
        return
      }

      let capturedAt = Date()
      let frame = CapturedFrame(
        capturedAt: capturedAt,
        source: .liveSample,
        targetAppName: meta.targetAppName,
        targetBundleID: meta.targetBundleID,
        targetWindowID: meta.targetWindowID,
        targetDisplayID: meta.targetDisplayID,
        targetScopeKey: meta.targetScopeKey,
        mimeType: "image/jpeg",
        imageData: encoded.data,
        width: encoded.width,
        height: encoded.height,
        detail: policy.imageDetail,
        isSensitiveContext: false,
        targetApproved: meta.targetApproved,
        changeDelta: eval.delta,
        taskID: taskID
      )
      lock.lock()
      if !isStopped, frameEpoch == epoch {
        totalSampledFrames += 1
        hasFrameForCurrentEpoch = true
        lastSampledAt = capturedAt
        frameBuffer.append(frame)
      }
      lock.unlock()
      emitStats()
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
      let message = error.localizedDescription
      Task { [weak self] in
        guard let self else { return }
        if await self.stop(reason: "Stream stopped: \(message)") {
          self.onEvent(.stopped(reason: message))
          self.onError("Screen capture stopped: \(message)")
        }
      }
    }

    // MARK: SCRecordingOutputDelegate

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
      emitStats()
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
      lock.lock()
      self.recordingOutput = nil
      let reason = lastStopReason
      let aborted = wasAbortedForSensitivity
      lock.unlock()
      resumeRecordingWaiter()
      finalizeReplayIfNeeded(reason: reason, abortedForSensitivity: aborted)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
      lock.lock()
      self.recordingOutput = nil
      lock.unlock()
      resumeRecordingWaiter()
      let message = error.localizedDescription
      Task { [weak self] in
        guard let self else { return }
        if await self.stop(reason: "Recording failed: \(message)") {
          self.onError("Local video recording failed: \(message)")
        }
      }
    }
  }

  /// Optional macOS system picker bridge applying Windwake's mandatory exclusions.
  @MainActor final class ContentSharingPickerBridge: NSObject, SCContentSharingPickerObserver {
    var onPicked: (() -> Void)?
    var onCancelled: (() -> Void)?
    var onError: ((String) -> Void)?

    func present(exclusions: CaptureExclusions) {
      let picker = SCContentSharingPicker.shared
      var config = SCContentSharingPickerConfiguration()
      config.allowedPickerModes = [.singleWindow, .singleApplication, .singleDisplay]
      config.excludedBundleIDs = Array(exclusions.effectiveBlockedBundleIDs)
      config.excludedWindowIDs = exclusions.userExcludedWindowIDs.map { Int($0) }
      picker.defaultConfiguration = config
      picker.add(self)
      picker.isActive = true
      picker.present()
    }

    func detach() {
      let picker = SCContentSharingPicker.shared
      picker.remove(self)
      picker.isActive = false
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith _: SCContentFilter, for stream: SCStream?) {
      Task { @MainActor [weak self] in
        self?.detach()
        self?.onPicked?()
      }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
      Task { @MainActor [weak self] in
        self?.detach()
        self?.onCancelled?()
      }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: any Error) {
      let message = error.localizedDescription
      Task { @MainActor [weak self] in
        self?.detach()
        self?.onError?(message)
      }
    }
  }
#else
  /// Non-macOS stub keeping offline builds clear; ScreenCaptureKit is macOS-only.
  enum ScreenCaptureService {
    static func preflightPermission() -> Bool { false }
    static func requestPermission() -> Bool { false }
    static func isSecureInputActive() -> Bool { false }
  }
#endif
