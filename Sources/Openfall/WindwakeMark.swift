import AppKit
import SwiftUI

/// Exact Ice palette constants for Windwake Highwind (#3) from `windwake-blue.html`.
enum HighwindPalette {
  static let skyTop = Color(red: 0xE5 / 255, green: 0xFA / 255, blue: 0xFF / 255)      // #E5FAFF
  static let skyMid = Color(red: 0x94 / 255, green: 0xD9 / 255, blue: 0xFF / 255)      // #94D9FF
  static let skyBottom = Color(red: 0x5E / 255, green: 0xAA / 255, blue: 0xFF / 255)   // #5EAAFF
  static let sun = Color(red: 0x13 / 255, green: 0x48 / 255, blue: 0xB1 / 255)         // #1348B1
  static let wake = Color(red: 0x16 / 255, green: 0x63 / 255, blue: 0xCA / 255)        // #1663CA
  static let rim = Color.white.opacity(0x55 / 255.0)                                    // #FFFFFF55
}

/// Shared geometry for Highwind (#3), matching `scripts/generate-icon.swift` and
/// `assets/windwake/icon*.svg` with identical cubic Bézier segments.
enum HighwindGeometry {
  /// Sun/crescent in the canonical 100×100 coordinate space.
  static func sunPath(yShift: CGFloat = 0) -> CGPath {
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 23.0, y: 52.0 + yShift))
    path.addCurve(
      to: CGPoint(x: 32.5250, y: 26.5961 + yShift),
      control1: CGPoint(x: 21.9458, y: 42.4981 + yShift),
      control2: CGPoint(x: 25.4836, y: 33.0627 + yShift))
    path.addCurve(
      to: CGPoint(x: 58.6462, y: 19.2638 + yShift),
      control1: CGPoint(x: 39.5664, y: 20.1295 + yShift),
      control2: CGPoint(x: 49.2682, y: 17.4062 + yShift))
    path.addCurve(
      to: CGPoint(x: 80.0, y: 36.0 + yShift),
      control1: CGPoint(x: 68.0242, y: 21.1214 + yShift),
      control2: CGPoint(x: 75.9554, y: 27.3375 + yShift))
    path.addCurve(
      to: CGPoint(x: 23.0, y: 52.0 + yShift),
      control1: CGPoint(x: 57.0, y: 26.0 + yShift),
      control2: CGPoint(x: 39.0, y: 54.0 + yShift))
    path.closeSubpath()
    return path
  }

  /// Two swept-back wind/wake strokes in the canonical 100×100 coordinate space.
  static func wakePath(opticalMenu: Bool = false) -> CGPath {
    let path = CGMutablePath()
    if opticalMenu {
      path.move(to: CGPoint(x: 10.0, y: 55.8))
      path.addCurve(
        to: CGPoint(x: 90.0, y: 48.6),
        control1: CGPoint(x: 43.0, y: 70.8),
        control2: CGPoint(x: 61.0, y: 22.0))
      path.addCurve(
        to: CGPoint(x: 10.0, y: 55.8),
        control1: CGPoint(x: 65.0, y: 40.0),
        control2: CGPoint(x: 45.0, y: 88.2))
      path.closeSubpath()

      path.move(to: CGPoint(x: 25.5, y: 71.8))
      path.addCurve(
        to: CGPoint(x: 84.5, y: 55.6),
        control1: CGPoint(x: 50.0, y: 81.2),
        control2: CGPoint(x: 65.5, y: 49.0))
      path.addCurve(
        to: CGPoint(x: 25.5, y: 71.8),
        control1: CGPoint(x: 66.5, y: 60.2),
        control2: CGPoint(x: 55.8, y: 92.0))
      path.closeSubpath()
    } else {
      path.move(to: CGPoint(x: 10.0, y: 55.0))
      path.addCurve(
        to: CGPoint(x: 90.0, y: 48.0),
        control1: CGPoint(x: 43.0, y: 70.0),
        control2: CGPoint(x: 61.0, y: 21.0))
      path.addCurve(
        to: CGPoint(x: 10.0, y: 55.0),
        control1: CGPoint(x: 65.0, y: 39.0),
        control2: CGPoint(x: 45.0, y: 88.0))
      path.closeSubpath()

      path.move(to: CGPoint(x: 26.0, y: 71.0))
      path.addCurve(
        to: CGPoint(x: 84.0, y: 55.0),
        control1: CGPoint(x: 50.0, y: 80.0),
        control2: CGPoint(x: 65.0, y: 48.0))
      path.addCurve(
        to: CGPoint(x: 26.0, y: 71.0),
        control1: CGPoint(x: 66.0, y: 59.0),
        control2: CGPoint(x: 56.0, y: 91.0))
      path.closeSubpath()
    }
    return path
  }
}

/// Highwind (#3) Ice badge for headers, compact overlay, and About surfaces.
struct WindwakeIcon: View {
  var size: CGFloat = 26
  var monochrome = false

  var body: some View {
    Canvas { context, canvasSize in
      let side = min(canvasSize.width, canvasSize.height)
      let rect = CGRect(
        x: (canvasSize.width - side) / 2,
        y: (canvasSize.height - side) / 2,
        width: side,
        height: side)
      let isSmall = side <= 24

      if !monochrome {
        let inset = side * 0.02
        let bodyRect = rect.insetBy(dx: inset, dy: inset)
        let shape = Path(roundedRect: bodyRect, cornerRadius: side * 0.23, style: .continuous)
        let gradient = Gradient(stops: [
          .init(color: HighwindPalette.skyTop, location: 0.0),
          .init(color: HighwindPalette.skyMid, location: 0.54),
          .init(color: HighwindPalette.skyBottom, location: 1.0),
        ])
        context.fill(
          shape,
          with: .linearGradient(
            gradient,
            startPoint: CGPoint(x: bodyRect.minX + bodyRect.width * 0.30, y: bodyRect.minY),
            endPoint: CGPoint(x: bodyRect.minX + bodyRect.width * 0.65, y: bodyRect.maxY)))
        context.stroke(shape, with: .color(HighwindPalette.rim), lineWidth: max(0.75, side * 0.015))
      }

      var mark = context
      if monochrome {
        let s = side / 82.0
        mark.translateBy(x: rect.minX, y: rect.minY)
        mark.scaleBy(x: s, y: s)
        mark.translateBy(x: -9.0, y: -9.0)
        mark.translateBy(x: 50.0, y: 50.0)
        mark.scaleBy(x: 0.955, y: 0.955)
        mark.translateBy(x: -50.0, y: -49.0)
        mark.fill(Path(HighwindGeometry.sunPath(yShift: -1.0)), with: .foreground)
        mark.fill(Path(HighwindGeometry.wakePath(opticalMenu: true)), with: .foreground)
      } else {
        let s = side / 100.0
        mark.translateBy(x: rect.minX, y: rect.minY)
        mark.scaleBy(x: s, y: s)
        if isSmall {
          mark.translateBy(x: 50.0, y: 50.0)
          mark.scaleBy(x: 1.03, y: 1.03)
          mark.translateBy(x: -50.0, y: -50.0)
        }
        mark.fill(Path(HighwindGeometry.sunPath(yShift: isSmall ? -0.9 : 0)), with: .color(HighwindPalette.sun))
        mark.fill(Path(HighwindGeometry.wakePath(opticalMenu: isSmall)), with: .color(HighwindPalette.wake))
      }
    }
    .frame(width: size, height: size)
    .shadow(
      color: monochrome ? .clear : Color(red: 0x03 / 255, green: 0x1E / 255, blue: 0x53 / 255).opacity(0.26),
      radius: size * 0.14,
      x: 0,
      y: size * 0.06)
    .accessibilityHidden(true)
  }
}

/// Monochrome template `NSImage` for `MenuBarExtra`, with non-color state glyphs so
/// recording, processing, and approval states remain legible without color cues.
@MainActor enum MenuBarTemplateIcon {
  enum Indicator: Equatable, Sendable {
    case none
    case micLive   // solid dot
    case working   // hollow ring
    case attention // rounded square badge
  }

  private static var cache: [Indicator: NSImage] = [:]

  static func indicator(for phase: TaskPhase) -> Indicator {
    switch phase {
    case .listening: .micLive
    case .startingMic, .transcribing, .preparing, .authorizing, .awaitingProvider, .acting: .working
    case .paused(_, let waitingForUser): waitingForUser ? .attention : .working
    case .needsApproval, .needsInput: .attention
    case .idle, .typing, .completed, .cancelled, .failed: .none
    }
  }

  static func image(for indicator: Indicator) -> NSImage {
    if let cached = cache[indicator] { return cached }
    let width: CGFloat = indicator == .none ? 18 : 23
    let height: CGFloat = 18
    let img = NSImage(size: NSSize(width: width, height: height), flipped: true) { _ in
      guard let cg = NSGraphicsContext.current?.cgContext else { return false }
      cg.setAllowsAntialiasing(true)
      cg.setShouldAntialias(true)
      cg.setFillColor(NSColor.black.cgColor)
      cg.setStrokeColor(NSColor.black.cgColor)

      cg.saveGState()
      let s: CGFloat = 18.0 / 82.0
      cg.scaleBy(x: s, y: s)
      cg.translateBy(x: -9.0, y: -9.0)
      cg.translateBy(x: 50.0, y: 50.0)
      cg.scaleBy(x: 0.955, y: 0.955)
      cg.translateBy(x: -50.0, y: -49.0)
      cg.addPath(HighwindGeometry.sunPath(yShift: -1.0))
      cg.fillPath()
      cg.addPath(HighwindGeometry.wakePath(opticalMenu: true))
      cg.fillPath()
      cg.restoreGState()

      switch indicator {
      case .none:
        break
      case .micLive:
        cg.fillEllipse(in: CGRect(x: 18.2, y: 1.8, width: 3.8, height: 3.8))
      case .working:
        cg.setLineWidth(1.2)
        cg.strokeEllipse(in: CGRect(x: 18.3, y: 1.9, width: 3.6, height: 3.6))
      case .attention:
        let rect = CGRect(x: 18.2, y: 1.8, width: 3.8, height: 3.8)
        cg.addPath(CGPath(roundedRect: rect, cornerWidth: 0.9, cornerHeight: 0.9, transform: nil))
        cg.fillPath()
      }
      return true
    }
    img.isTemplate = true
    img.accessibilityDescription = "Windwake"
    cache[indicator] = img
    return img
  }
}

/// Appearance preference: Dark Airflow is preferred on first launch while retaining full Light & System support.
enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
  case dark
  case light
  case system

  var id: Self { self }
  static let storageKey = "windwakeAppearance"

  var title: String {
    switch self {
    case .dark: "Dark"
    case .light: "Light"
    case .system: "System"
    }
  }

  var symbol: String {
    switch self {
    case .dark: "moon.fill"
    case .light: "sun.max.fill"
    case .system: "circle.lefthalf.filled"
    }
  }

  var nsAppearance: NSAppearance? {
    switch self {
    case .dark: NSAppearance(named: .darkAqua)
    case .light: NSAppearance(named: .aqua)
    case .system: nil
    }
  }

  static func stored() -> AppearancePreference {
    let raw = UserDefaults.standard.string(forKey: storageKey)
    return raw.flatMap(AppearancePreference.init) ?? .dark
  }

  /// Called once at app launch so later `NSApp.appearance` overrides (e.g. `HomeSmoke`) keep working.
  @MainActor static func applyStored(to app: NSApplication) {
    app.appearance = stored().nsAppearance
  }
}

@MainActor @Observable final class AppearanceStore {
  static let shared = AppearanceStore()
  var current: AppearancePreference {
    didSet {
      UserDefaults.standard.set(current.rawValue, forKey: AppearancePreference.storageKey)
      NSApp.appearance = current.nsAppearance
    }
  }

  private init() {
    current = AppearancePreference.stored()
  }

  func cycle() {
    switch current {
    case .dark: current = .light
    case .light: current = .system
    case .system: current = .dark
    }
  }
}
