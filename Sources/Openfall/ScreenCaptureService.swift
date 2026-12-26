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
#if canImport(IOKit)
  import IOKit.ps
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

    static func listTargets(
      exclusions: CaptureExclusions,
      privacyPolicy: PrivacyPolicy = .default
    ) async throws -> ShareableInventory {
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
        if privacyPolicy.excludePrivateBrowsing,
          PrivateBrowsingDetector.isPrivateBrowsingWindow(
            appName: ownerName, bundleID: owner.bundleIdentifier, windowTitle: window.title)
        {
          return nil
        }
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
      allowedTaskApps: Set<String>,
      privacyPolicy: PrivacyPolicy = .default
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
        if privacyPolicy.excludePrivateBrowsing,
          PrivateBrowsingDetector.isPrivateBrowsingWindow(
            appName: appName, bundleID: bundleID, windowTitle: window.title)
        {
          throw ScreenCaptureServiceError.targetExcluded("Private browsing window")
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
        if privacyPolicy.excludePrivateBrowsing,
          PrivateBrowsingDetector.isPrivateBrowsingWindow(
            appName: resolvedName, bundleID: resolvedBundle, windowTitle: window.title)
        {
          throw ScreenCaptureServiceError.targetExcluded("Private browsing window")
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
        guard let display = content.displays.first else {
          throw ScreenCaptureServiceError.targetNotFound("display")
        }
        let excludedWindows = content.windows.filter { window in
          if exclusions.userExcludedWindowIDs.contains(window.windowID) { return true }
          if privacyPolicy.excludePrivateBrowsing {
            let owner = window.owningApplication
            return PrivateBrowsingDetector.isPrivateBrowsingWindow(
              appName: owner?.applicationName, bundleID: owner?.bundleIdentifier,
              windowTitle: window.title)
          }
          return false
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
          if exclusions.isExcludedWindow(
            windowID: window.windowID,
            ownerName: owner?.applicationName,
            ownerBundleID: owner?.bundleIdentifier
          ) { return true }
          if privacyPolicy.excludePrivateBrowsing,
            PrivateBrowsingDetector.isPrivateBrowsingWindow(
              appName: owner?.applicationName, bundleID: owner?.bundleIdentifier,
              windowTitle: window.title)
          {
            return true
          }
          return false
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
      recordingReplay: Bool,
      framesPerSecond: Int32? = nil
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
        let fps: Int32 = max(1, framesPerSecond ?? (recordingReplay ? 15 : 2))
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
      taskID: UUID?,
      privacyPolicy: PrivacyPolicy = .default,
      redactionPlan: ScreenshotRedactionPlan = ScreenshotRedactionPlan()
    ) async throws -> (frame: CapturedFrame, meta: ResolvedCaptureMetadata) {
      guard preflightPermission() else { throw ScreenCaptureServiceError.permissionDenied }
      guard !isSecureInputActive() else { throw ScreenCaptureServiceError.sensitiveInputActive }

      let resolved = try await resolveFilter(
        selection: policy.target,
        exclusions: policy.exclusions,
        frontTaskAppName: frontTaskAppName,
        frontTaskBundleID: frontTaskBundleID,
        frontTaskPID: frontTaskPID,
        frontTaskWindowTitle: frontTaskWindowTitle,
        allowedTaskApps: allowedTaskApps,
        privacyPolicy: privacyPolicy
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
      guard let encoded = encodeJPEG(
        image, maxDimension: policy.maxImageDimension, maxBytes: policy.maxImageBytes,
        redactionPlan: redactionPlan
      ) else {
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

    /// Applies opaque redaction rectangles (normalized top-left coordinates) before encoding.
    /// Fails closed (returns nil) instead of returning an unredacted image when redaction is
    /// requested and the bitmap context cannot be created.
    static func applyingRedaction(_ image: CGImage, plan: ScreenshotRedactionPlan) -> CGImage? {
      guard plan.hasWork else { return image }
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
      guard let context = CGContext(
        data: nil,
        width: image.width,
        height: image.height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ) else { return nil }
      let fullRect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
      if plan.redactWholeFrame {
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(fullRect)
        return context.makeImage()
      }
      context.draw(image, in: fullRect)
      context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
      for region in plan.regions where region.isValid {
        let width = CGFloat(region.width) * CGFloat(image.width)
        let height = CGFloat(region.height) * CGFloat(image.height)
        let x = CGFloat(region.x) * CGFloat(image.width)
        let y = (1 - CGFloat(region.y) - CGFloat(region.height)) * CGFloat(image.height)
        context.fill(CGRect(x: x, y: y, width: width, height: height))
      }
      return context.makeImage()
    }

    static func encodeJPEG(
      _ cgImage: CGImage,
      maxDimension: Int,
      maxBytes: Int,
      redactionPlan: ScreenshotRedactionPlan = ScreenshotRedactionPlan()
    ) -> (data: Data, width: Int, height: Int)? {
      let sized = resizeIfNeeded(cgImage, maxDimension: maxDimension) ?? cgImage
      guard let redacted = applyingRedaction(sized, plan: redactionPlan) else { return nil }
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
        CGImageDestinationAddImage(dest, redacted, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { continue }
        let data = buffer as Data
        if data.count <= maxBytes {
          return (data, redacted.width, redacted.height)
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

    fileprivate static func jpegFromPixelBuffer(
      _ pixelBuffer: CVPixelBuffer,
      maxDimension: Int,
      maxBytes: Int,
      redactionPlan: ScreenshotRedactionPlan = ScreenshotRedactionPlan()
    ) -> (data: Data, width: Int, height: Int)? {
      let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
      let context = CIContext(options: [.useSoftwareRenderer: false])
      guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return nil }
      return encodeJPEG(
        cgImage, maxDimension: maxDimension, maxBytes: maxBytes, redactionPlan: redactionPlan)
    }

    /// Current macOS power/thermal snapshot used for adaptive sampling and battery savings.
    static func currentPowerState() -> PowerState {
      let process = ProcessInfo.processInfo
      let thermal: PowerState.ThermalState
      switch process.thermalState {
      case .nominal: thermal = .nominal
      case .fair: thermal = .fair
      case .serious: thermal = .serious
      case .critical: thermal = .critical
      @unknown default: thermal = .serious
      }
      var batteryLevel: Double?
      var onBattery: Bool?
      #if canImport(IOKit)
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        {
          for source in sources {
            guard
              let rawDescription = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue()
            else { continue }
            let description = rawDescription as NSDictionary
            let typeKey = kIOPSTypeKey as String
            let batteryType = kIOPSInternalBatteryType as String
            guard (description[typeKey] as? String) == batteryType else { continue }
            let currentKey = kIOPSCurrentCapacityKey as String
            let maxKey = kIOPSMaxCapacityKey as String
            let stateKey = kIOPSPowerSourceStateKey as String
            let batteryValue = kIOPSBatteryPowerValue as String
            if let current = description[currentKey] as? Int,
              let maximum = description[maxKey] as? Int, maximum > 0
            {
              batteryLevel = min(max(Double(current) / Double(maximum), 0), 1)
              if let state = description[stateKey] as? String {
                onBattery = state == batteryValue
              }
              break
            }
          }
        }
      #endif
      return PowerState(
        batteryLevel: batteryLevel,
        isLowPowerMode: process.isLowPowerModeEnabled,
        thermalState: thermal,
        isOnBattery: onBattery)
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
      let isRecording: Bool
      let recordingSeconds: Int
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.openfall.desktop.capture", qos: .userInitiated)
    private let policy: CapturePolicy
    let meta: ResolvedCaptureMetadata
    let taskID: UUID
    private let replayStore: ScreenReplayStore
    private let sensitivityCheck: @Sendable () -> Bool
    private let onStats: @Sendable (Stats) -> Void
    private let onError: @Sendable (String) -> Void
    private let onReplayFinished: @Sendable (ScreenReplayRecord) -> Void
    private let redactionPlan: ScreenshotRedactionPlan
    private let performancePolicy: PerformancePolicy
    private let powerProvider: () -> PowerState

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var replaySessionID: UUID?
    private var replayVideoURL: URL?
    private var replayRelativePath: String?
    private var recordingStartedAt: Date?
    private var sampler: AdaptiveFrameSampler
    private var frameBuffer: BoundedFrameBuffer<CapturedFrame>
    private var frameEpoch: UInt64 = 0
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
      onError: @escaping @Sendable (String) -> Void,
      onReplayFinished: @escaping @Sendable (ScreenReplayRecord) -> Void,
      redactionPlan: ScreenshotRedactionPlan = ScreenshotRedactionPlan(),
      performancePolicy: PerformancePolicy = .default,
      powerProvider: @escaping () -> PowerState = { PowerState() }
    ) {
      self.policy = policy
      self.meta = meta
      self.taskID = taskID
      self.replayStore = replayStore
      self.sensitivityCheck = sensitivityCheck
      self.onStats = onStats
      self.onError = onError
      self.onReplayFinished = onReplayFinished
      self.redactionPlan = redactionPlan
      self.performancePolicy = performancePolicy
      self.powerProvider = powerProvider
      var sampling = performancePolicy.adaptiveSampling
      sampling.baseIntervalSeconds = min(max(policy.sampleIntervalSeconds, 0.25), 30.0)
      sampling.maximumIntervalSeconds = max(sampling.maximumIntervalSeconds, sampling.baseIntervalSeconds)
      self.sampler = AdaptiveFrameSampler(threshold: policy.changeThreshold, policy: sampling)
      self.frameBuffer = BoundedFrameBuffer(capacity: policy.maxBufferedFrames)
      super.init()
    }

    // Consume the non-Sendable filter on the caller's actor before suspending.
    @MainActor
    func configure(filter: SCContentFilter, width: Int, height: Int) throws {
      let replayRequested = policy.localReplayRecordingEnabled
      let plan = PerformanceAdvisor.plan(
        policy: performancePolicy, power: powerProvider(), mode: policy.mode,
        replayRequested: replayRequested)
      let recordVideo = replayRequested && plan.allowReplayRecording
      let targetFPS = recordVideo ? plan.recordingFramesPerSecond : plan.liveFramesPerSecond
      let config = ScreenCaptureService.makeStreamConfiguration(
        width: width,
        height: height,
        policy: policy,
        forLiveStream: true,
        recordingReplay: recordVideo,
        framesPerSecond: Int32(max(1, targetFPS))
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

      let startCheck = lock.withLock {
        (stopped: isStopped, recording: recordingOutput)
      }
      let stoppedDuringStart = startCheck.stopped
      let activeRec = startCheck.recording
      if stoppedDuringStart {
        if let activeRec { try? stream.removeRecordingOutput(activeRec) }
        try? stream.removeStreamOutput(self, type: .screen)
        try? await stream.stopCapture()
        throw CancellationError()
      }

      if lock.withLock({ recordingOutput != nil }) {
        startCapMonitor()
      }
      emitStats()
    }

    func clearBufferedFrames() {
      lock.lock()
      frameEpoch &+= 1
      frameBuffer.clear()
      sampler.reset()
      lock.unlock()
    }

    func takeLatestFrame() -> (frame: CapturedFrame, redaction: ScreenshotRedactionAttestation)? {
      lock.lock()
      defer { lock.unlock() }
      guard !isStopped, let frame = frameBuffer.takeLatest() else { return nil }
      return (frame, redactionPlan.attestation)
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
      let store = replayStore
      let task = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          guard let self, !Task.isCancelled else { break }
          let snapshot: (stopped: Bool, startedAt: Date?, videoURL: URL?) = self.lock.withLock {
            (
              stopped: self.isStopped, startedAt: self.recordingStartedAt,
              videoURL: self.replayVideoURL
            )
          }
          if snapshot.stopped { break }
          if self.sensitivityCheck() {
            if await self.stop(
              reason: "Stopped local recording because sensitive input became active.",
              abortedForSensitivity: true
            ) {
              self.onError("Local recording stopped because secure input became active.")
            }
            break
          }
          if let started = snapshot.startedAt, Int(Date().timeIntervalSince(started)) >= maxSeconds {
            await self.stop(reason: "Reached maximum recording duration (\(maxSeconds)s).")
            break
          }
          if let url = snapshot.videoURL, store.fileSize(at: url) >= maxBytes {
            await self.stop(reason: "Reached maximum recording file size.")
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
        details = (id, url, rel, startedAt, sampler.sampledCount)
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
        sampledFrames: sampler.sampledCount,
        droppedIdleFrames: sampler.skippedIdleCount,
        droppedCooldownFrames: sampler.skippedCooldownCount,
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
        Task { [weak self] in
          guard let self else { return }
          if await self.stop(
            reason: "Stopped capture because sensitive input became active.",
            abortedForSensitivity: true
          ) {
            self.onError("Screen capture stopped because secure input became active.")
          }
        }
        return
      }

      guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(
        sampleBuffer, createIfNecessary: false
      ) as? [[SCStreamFrameInfo: Any]],
        let attachments = attachmentsArray.first,
        let statusRaw = attachments[.status] as? Int,
        let status = SCFrameStatus(rawValue: statusRaw),
        status == .complete
      else { return }

      guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
      let signature = ScreenCaptureService.signatureFromPixelBuffer(pixelBuffer)
      let nowSeconds = ProcessInfo.processInfo.systemUptime

      lock.lock()
      guard !isStopped, frameEpoch == epoch else {
        lock.unlock()
        return
      }
      let eval = sampler.evaluate(
        signature: signature, at: nowSeconds, power: powerProvider())
      lock.unlock()
      guard eval.shouldSample else {
        emitStats()
        return
      }

      guard let encoded = ScreenCaptureService.jpegFromPixelBuffer(
        pixelBuffer,
        maxDimension: policy.maxImageDimension,
        maxBytes: policy.maxImageBytes,
        redactionPlan: redactionPlan
      ) else { return }

      if sensitivityCheck() {
        Task { [weak self] in
          guard let self else { return }
          if await self.stop(
            reason: "Stopped capture because sensitive input became active.",
            abortedForSensitivity: true
          ) {
            self.onError("Screen capture stopped because secure input became active.")
          }
        }
        return
      }

      let frame = CapturedFrame(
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
    static func currentPowerState() -> PowerState { PowerState() }
  }
#endif
