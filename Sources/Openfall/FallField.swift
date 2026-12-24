import SwiftUI

/// Openfall's centrepiece: rings of light falling into a well. It drifts when idle, ripples with the
/// voice, and pulls harder while a task runs.
struct FallField: View {
  enum Mode { case idle, listening, working, attention }
  let mode: Mode
  /// Read while drawing only, so that sound redraws nothing else.
  let level: () -> Float
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var motion = Motion()
  @State private var isSeen = true
  @State private var isActive = true

  var body: some View {
    TimelineView(.animation(minimumInterval: mode == .idle ? 1.0 / 24 : 1.0 / 36,
      // At rest behind another app it is only decoration.
      paused: reduceMotion || !isSeen || (mode == .idle && !isActive))) { timeline in
      Canvas { context, size in
        motion.step(to: timeline.date, mode: mode, level: Double(level()), still: reduceMotion)
        draw(&context, size)
      }
    }
    // Nothing is drawn while no part of the window can be seen.
    .onReceive(
      NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
    ) { note in
      if let window = note.object as? NSWindow, window === AppDelegate.window {
        isSeen = window.occlusionState.contains(.visible)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      isActive = true
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
      isActive = false
    }
    .accessibilityHidden(true)
  }

  /// Speeds are eased, and places added up, so that no change of state makes the field jump.
  private final class Motion {
    var last: Date?
    var fall = 0.0
    var turn = 0.0
    var wave = 0.0
    var intro = 0.0
    var speed = 0.05
    var spin = 0.06
    var voice = 0.0
    var warmth = 0.0
    func step(to now: Date, mode: Mode, level: Double, still: Bool) {
      guard !still else {
        intro = 1
        return
      }
      let time = min(0.1, last.map { now.timeIntervalSince($0) } ?? 0)
      last = now
      let ease = 1 - exp(-time * 3.5)
      speed += ((mode == .working ? 0.24 : mode == .listening ? 0.075 : 0.045) - speed) * ease
      spin += ((mode == .working ? 0.5 : 0.07) - spin) * ease
      let heard = mode == .listening ? 0.12 + min(1, level * 1.3) : 0
      voice += (heard - voice) * (1 - exp(-time * (heard > voice ? 16 : 5)))
      warmth += ((mode == .attention ? 1 : 0) - warmth) * ease
      fall = (fall + time * speed).truncatingRemainder(dividingBy: 1)
      turn += time * spin
      wave += time * 7
      intro = min(1, intro + time / 1.7)
    }
  }

  private func draw(_ context: inout GraphicsContext, _ size: CGSize) {
    let rings = 30
    let dots = 48
    let open = 1 - pow(1 - motion.intro, 3)
    let radius = min(size.width * 0.47, size.height * 0.86) * (0.35 + 0.65 * open)
    let center = CGPoint(x: size.width / 2, y: size.height * 0.36)
    let depth = size.height * 0.5

    // The light at the bottom of the well.
    let glow = CGRect(
      x: center.x - radius * 0.42, y: center.y + depth * 0.62 - radius * 0.42, width: radius * 0.84,
      height: radius * 0.84)
    let light = Color(red: 0.42 + 0.5 * motion.warmth, green: 0.47 + 0.12 * motion.warmth, blue: 1 - 0.6 * motion.warmth)
    context.fill(
      Path(ellipseIn: glow),
      with: .radialGradient(
        Gradient(colors: [light.opacity((0.34 + motion.voice * 0.3) * open), .clear]),
        center: CGPoint(x: glow.midX, y: glow.midY), startRadius: 0, endRadius: glow.width / 2))

    for ring in 0..<rings {
      let place = (Double(ring) / Double(rings) + motion.fall).truncatingRemainder(dividingBy: 1)
      // 1 at the rim, 0 at the bottom.
      let out = 1 - place
      let r = radius * (0.05 + 0.95 * pow(out, 1.15))
      let sink = depth * pow(1 - out, 2.6)
      let twist = motion.turn * (1 + 1.6 * (1 - out)) + (1 - out) * 2.2
      let dot = 0.7 + 1.5 * out
      var path = Path()
      for index in 0..<dots {
        let angle = Double(index) / Double(dots) * 2 * .pi + twist
        let ripple =
          motion.voice * 26 * out * sin(out * 15 + motion.wave) * (0.65 + 0.35 * sin(angle * 3 + motion.wave * 0.4))
        let x = center.x + r * cos(angle)
        let y = center.y + r * sin(angle) * 0.36 + sink - ripple
        // A dash of no length with round ends is a dot, and far cheaper to draw than an ellipse.
        path.move(to: CGPoint(x: x, y: y))
        path.addLine(to: CGPoint(x: x + 0.01, y: y))
      }
      let fade = min(1, place * 7) * min(1, out * 9)
      let mix = pow(1 - out, 0.8)
      let color = Color(
        red: 0.93 - 0.45 * mix * (1 - motion.warmth), green: 0.94 - (0.4 - 0.12 * motion.warmth) * mix,
        blue: 1 - 0.55 * mix * motion.warmth)
      context.stroke(
        path, with: .color(color.opacity(fade * open * (0.24 + 0.6 * mix + motion.voice * 0.25))),
        style: StrokeStyle(lineWidth: dot, lineCap: .round))
    }
  }
}
