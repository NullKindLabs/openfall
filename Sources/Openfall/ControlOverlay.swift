import AppKit
import Observation
import OpenfallCore
import SwiftUI

/// Observable state for the click-through control overlay. Coordinates are display coordinates
/// relative to the overlay's top-left corner (`ControlPoint - origin`).
@MainActor @Observable final class ControlOverlayModel {
  var origin = ControlPoint(x: 0, y: 0)
  var size = ControlPoint(x: 1, y: 1)
  var cursor: ControlPoint?
  var target: ControlHighlight?
  var annotations: [ControlAnnotation] = []
  var numbered: [NumberedTarget] = []
  var grid: [GridCell] = []
  var dwellPoint: ControlPoint?
  var dwellProgress: Double = 0
  var pointerTakenOver = false
  var highContrast = false
}

/// Borderless, click-through panel that never becomes key or main.
final class ControlOverlayPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// One overlay across every display. It draws Windwake's own cursor (distinct from the system
/// arrow), target highlights, action annotations, Voice Control style numbers and grid, and the
/// dwell progress ring. It ignores all mouse events, never becomes key, captures no pixels and
/// never posts events.
@MainActor final class ControlOverlayController {
  let model: ControlOverlayModel
  private let panel: ControlOverlayPanel
  private let host: NSHostingView<ControlOverlayCanvas>
  private var observer: NSObjectProtocol?
  private var isVisible = false

  init() {
    let frame = Self.unionFrame()
    let model = ControlOverlayModel()
    model.size = ControlPoint(
      x: max(Double(frame.width), 1), y: max(Double(frame.height), 1))
    let host = NSHostingView(rootView: ControlOverlayCanvas(model: model))
    let panel = ControlOverlayPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: true)
    host.frame = NSRect(origin: .zero, size: frame.size)
    host.autoresizingMask = [.width, .height]
    panel.contentView = host
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.isFloatingPanel = true
    panel.becomesKeyOnlyIfNeeded = true
    panel.isReleasedWhenClosed = false
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    panel.level = .statusBar
    panel.title = "Windwake Control Overlay"
    self.model = model
    self.host = host
    self.panel = panel
    applyFrame()
    observer = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.screensChanged() }
    }
  }

  /// Union of every screen in Cocoa coordinates (bottom-left origin).
  private static func unionFrame() -> NSRect {
    let screens = NSScreen.screens
    guard let first = screens.first else { return NSRect(x: 0, y: 0, width: 1, height: 1) }
    return screens.dropFirst().reduce(first.frame) { $0.union($1.frame) }
  }

  private static var primaryHeight: Double {
    let screens = NSScreen.screens
    let primary = screens.first(where: { $0.frame.origin == .zero }) ?? screens.first
    return Double(primary?.frame.height ?? 0)
  }

  private func applyFrame() {
    let frame = Self.unionFrame()
    panel.setFrame(frame, display: true)
    host.frame = NSRect(origin: .zero, size: frame.size)
    // Display coordinates have their origin at the primary display's top-left. The overlay's
    // top-left in display coordinates is (minX, primaryHeight - maxY).
    model.origin = ControlPoint(
      x: Double(frame.minX), y: Self.primaryHeight - Double(frame.maxY))
    model.size = ControlPoint(x: max(Double(frame.width), 1), y: max(Double(frame.height), 1))
  }

  private func screensChanged() {
    applyFrame()
    render()
  }

  private var hasContent: Bool {
    model.cursor != nil || model.target != nil || !model.annotations.isEmpty
      || !model.numbered.isEmpty || !model.grid.isEmpty || model.dwellPoint != nil
      || model.pointerTakenOver
  }

  private func render() {
    if hasContent {
      if !isVisible {
        applyFrame()
        panel.orderFrontRegardless()
        isVisible = true
      }
    } else if isVisible {
      panel.orderOut(nil)
      isVisible = false
    }
  }

  func setCursor(_ point: ControlPoint?) {
    model.cursor = point
    render()
  }

  func setTarget(_ highlight: ControlHighlight?) {
    model.target = highlight
    render()
  }

  func setPointerTakenOver(_ taken: Bool) {
    model.pointerTakenOver = taken
    render()
  }

  func setNumbered(_ targets: [NumberedTarget]) {
    model.numbered = targets
    render()
  }

  func setGrid(_ cells: [GridCell]) {
    model.grid = cells
    render()
  }

  func setDwell(_ point: ControlPoint?, progress: Double) {
    model.dwellPoint = point
    model.dwellProgress = min(1, max(0, progress))
    render()
  }

  func setHighContrast(_ on: Bool) {
    model.highContrast = on
  }

  func annotate(_ annotation: ControlAnnotation, duration: Duration = .seconds(2.6)) {
    model.annotations.append(annotation)
    render()
    let id = annotation.id
    Task { [weak self] in
      try? await Task.sleep(for: duration)
      self?.removeAnnotation(id)
    }
  }

  private func removeAnnotation(_ id: UUID) {
    model.annotations.removeAll { $0.id == id }
    render()
  }

  /// Clears highlights, numbers, grid and cursor when a task ends. Dwell is managed separately.
  func clearTask() {
    model.cursor = nil
    model.target = nil
    model.annotations = []
    model.numbered = []
    model.grid = []
    model.dwellPoint = nil
    model.dwellProgress = 0
    model.pointerTakenOver = false
    render()
  }

  func dismiss() {
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    panel.orderOut(nil)
    isVisible = false
  }
}

/// SwiftUI canvas drawn inside the overlay panel. Purely visual: hidden from Accessibility and
/// never hit-testable. Contrast follows both the explicit setting and the system Increase Contrast.
struct ControlOverlayCanvas: View {
  let model: ControlOverlayModel
  @Environment(\.colorSchemeContrast) private var contrast

  private var isHighContrast: Bool { model.highContrast || contrast == .increased }
  private var accent: Color {
    isHighContrast ? Color(red: 1, green: 0.86, blue: 0.16) : Color(red: 0.42, green: 0.76, blue: 1)
  }
  private var pillFill: Color { Color.black.opacity(isHighContrast ? 0.96 : 0.82) }
  private var pillInk: Color { .white }
  private var darkBadgeInk: Color { Color(red: 0.04, green: 0.1, blue: 0.18) }

  private func local(_ point: ControlPoint) -> CGPoint {
    CGPoint(x: CGFloat(point.x - model.origin.x), y: CGFloat(point.y - model.origin.y))
  }

  private func local(_ rect: ControlRect) -> CGRect {
    CGRect(
      x: CGFloat(rect.x - model.origin.x), y: CGFloat(rect.y - model.origin.y),
      width: CGFloat(max(rect.width, 1)), height: CGFloat(max(rect.height, 1)))
  }

  private func targetColor(_ style: ControlHighlight.Style) -> Color {
    switch style {
    case .target: accent
    case .action: Color(red: 0.42, green: 0.86, blue: 0.62)
    case .refusal: Color(red: 1, green: 0.45, blue: 0.4)
    }
  }

  private func pill(_ text: String, monospaced: Bool = false) -> some View {
    Text(text)
      .font(
        monospaced
          ? Font.system(size: 10.5, weight: .bold, design: .monospaced)
          : Font.system(size: 11.5, weight: .semibold)
      )
      .foregroundStyle(pillInk)
      .padding(.horizontal, 7)
      .padding(.vertical, 3)
      .background(pillFill, in: Capsule())
      .overlay {
        Capsule().strokeBorder(
          isHighContrast ? Color.white.opacity(0.85) : Color.white.opacity(0.25), lineWidth: 1)
      }
      .fixedSize()
  }

  private func badge(_ number: Int) -> some View {
    ZStack {
      Circle().fill(accent)
      Circle().strokeBorder(isHighContrast ? Color.black : Color.white.opacity(0.95), lineWidth: 1.5)
      Text("\(number)")
        .font(.system(size: 11, weight: .bold))
        .foregroundStyle(darkBadgeInk)
        .minimumScaleFactor(0.6)
        .lineLimit(1)
    }
    .frame(width: 22, height: 22)
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.clear
      gridLayer
      numberedLayer
      targetLayer
      annotationLayer
      cursorLayer
      dwellLayer
      takeoverLayer
    }
    .frame(width: CGFloat(model.size.x), height: CGFloat(model.size.y), alignment: .topLeading)
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .ignoresSafeArea()
  }

  @ViewBuilder private var targetLayer: some View {
    if let target = model.target {
      let rect = local(target.frame)
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(accent.opacity(0.16))
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Color.white.opacity(0.85), lineWidth: 5)
        }
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(targetColor(target.style), lineWidth: 2.5)
        }
        .overlay(alignment: .topLeading) {
          if !target.label.isEmpty {
            pill(target.label).offset(y: -26)
          }
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }
  }

  @ViewBuilder private var numberedLayer: some View {
    ForEach(model.numbered, id: \.number) { item in
      if let frame = item.target.frame {
        let rect = local(frame)
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .strokeBorder(accent.opacity(0.75), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
          .frame(width: rect.width, height: rect.height)
          .position(x: rect.midX, y: rect.midY)
        badge(item.number)
          .position(x: max(13, rect.minX + 12), y: max(13, rect.minY + 12))
      }
    }
  }

  @ViewBuilder private var gridLayer: some View {
    ForEach(model.grid, id: \.label) { cell in
      let rect = local(cell.frame)
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .fill(Color.black.opacity(0.12))
        .overlay {
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(Color.white.opacity(0.65), lineWidth: 2)
        }
        .overlay {
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .strokeBorder(accent.opacity(0.9), lineWidth: 1)
        }
        .overlay(alignment: .topLeading) {
          pill(cell.label, monospaced: true).padding(3)
        }
        .frame(width: rect.width, height: rect.height)
        .position(x: rect.midX, y: rect.midY)
    }
  }

  @ViewBuilder private var annotationLayer: some View {
    ForEach(model.annotations) { annotation in
      let rect = local(annotation.frame)
      Text(annotation.text)
        .font(.system(size: 11.5, weight: .semibold))
        .foregroundStyle(pillInk)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(pillFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(targetColor(annotation.style), lineWidth: 1.5)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 280)
        .position(
          x: min(max(rect.midX, 150), max(150, CGFloat(model.size.x) - 150)),
          y: max(26, rect.minY - 26))
    }
  }

  @ViewBuilder private var cursorLayer: some View {
    if let cursor = model.cursor {
      let point = local(cursor)
      ZStack {
        Circle().stroke(Color.white.opacity(0.9), lineWidth: 5).frame(width: 26, height: 26)
        Circle().stroke(accent, lineWidth: 2.5).frame(width: 26, height: 26)
        Circle().fill(accent).frame(width: 7, height: 7)
      }
      .position(x: point.x, y: point.y)
      pill("Windwake").offset(x: point.x + 18, y: point.y + 14)
    }
  }

  @ViewBuilder private var dwellLayer: some View {
    if let point = model.dwellPoint {
      let localPoint = local(point)
      let progress = CGFloat(min(1, max(0.001, model.dwellProgress)))
      ZStack {
        Circle().stroke(Color.white.opacity(0.75), lineWidth: 5).frame(width: 38, height: 38)
        Circle()
          .trim(from: 0, to: progress)
          .stroke(accent, style: StrokeStyle(lineWidth: 4, lineCap: .round))
          .rotationEffect(.degrees(-90))
          .frame(width: 38, height: 38)
      }
      .position(x: localPoint.x, y: localPoint.y)
    }
  }

  @ViewBuilder private var takeoverLayer: some View {
    if model.pointerTakenOver {
      pill("You have the mouse — hand back in Windwake to continue")
        .offset(x: max(16, (CGFloat(model.size.x) - 360) / 2), y: 16)
    }
  }
}
