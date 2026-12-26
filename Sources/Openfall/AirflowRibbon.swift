import SwiftUI

/// Multi-strand Windwake Airflow (A) ribbon derived from `windwake.html`.
/// Mic level modulates the strands ONLY while `isLive` is true; Reduce Motion keeps
/// a crisp static ribbon with no animation timer.
struct AirflowRibbon: View {
  let isLive: Bool
  let level: Float
  var height: CGFloat = 112
  var compact = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme

  private static let strandCount = 56

  var body: some View {
    Group {
      if isLive && !reduceMotion {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
          ribbonCanvas(
            phase: context.date.timeIntervalSinceReferenceDate,
            energy: energy(live: true))
        }
      } else {
        ribbonCanvas(
          phase: 0,
          energy: isLive ? 0.72 : (compact ? 0.28 : 0.42))
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: height)
    .accessibilityHidden(true)
  }

  private func energy(live: Bool) -> Double {
    guard live else { return 0.36 }
    let clamped = min(1.0, max(0.0, Double(level)))
    // Gentle baseline breath when mic is open, rising cleanly with voice amplitude.
    return 0.46 + clamped * 0.68
  }

  private func ribbonCanvas(phase: Double, energy: Double) -> some View {
    let stops = Look.ribbonStops(isDark: colorScheme == .dark)
    let strokeGradient = Gradient(stops: [
      .init(color: stops[0], location: 0.0),
      .init(color: stops[1], location: 0.36),
      .init(color: stops[2], location: 0.61),
      .init(color: stops[3], location: 1.0),
    ])
    let baseOpacity = colorScheme == .dark ? (isLive ? 0.56 : 0.30) : (isLive ? 0.54 : 0.34)
    let lineWidth: CGFloat = compact ? 0.85 : 0.95

    return Canvas { context, size in
      guard size.width > 1, size.height > 1 else { return }
      let sx = size.width / 560.0
      let sy = size.height / 124.0
      let shading = GraphicsContext.Shading.linearGradient(
        strokeGradient,
        startPoint: .zero,
        endPoint: CGPoint(x: size.width, y: 0))

      let driftA = sin(phase * 2.1) * 5.0
      let driftB = cos(phase * 1.55) * 4.5
      let yScale = energy

      for index in 0..<Self.strandCount {
        let k = Double(index) / Double(Self.strandCount - 1)
        let wave = sin(phase * 2.6 + k * 2.4) * (isLive ? 6.0 * energy : 0.0)
        var path = Path()
        let p0 = CGPoint(x: -10.0 * sx, y: (67.0 + 12.0 * k) * sy)
        let c1 = CGPoint(x: 85.0 * sx, y: (68.0 - 56.0 * k * yScale + driftA + wave) * sy)
        let c2 = CGPoint(x: 132.0 * sx, y: (67.0 + 72.0 * k * yScale - driftB) * sy)
        let p1 = CGPoint(x: 203.0 * sx, y: (63.0 - 23.0 * k * yScale + wave * 0.4) * sy)
        let c3 = CGPoint(x: 265.0 * sx, y: (62.0 - 113.0 * (1.0 - k) * yScale - driftA) * sy)
        let c4 = CGPoint(x: 282.0 * sx, y: (65.0 + 103.0 * k * yScale + driftB) * sy)
        let p2 = CGPoint(x: 347.0 * sx, y: (60.0 - 20.0 * k * yScale - wave * 0.35) * sy)
        let c5 = CGPoint(x: 421.0 * sx, y: (55.0 - 62.0 * k * yScale + driftB * 0.7) * sy)
        let c6 = CGPoint(x: 452.0 * sx, y: (60.0 + 72.0 * (1.0 - k) * yScale - driftA * 0.7) * sy)
        let p3 = CGPoint(x: 570.0 * sx, y: (54.0 + 16.0 * k) * sy)

        path.move(to: p0)
        path.addCurve(to: p1, control1: c1, control2: c2)
        path.addCurve(to: p2, control1: c3, control2: c4)
        path.addCurve(to: p3, control1: c5, control2: c6)

        let alpha = baseOpacity * (0.45 + 0.55 * sin(k * .pi))
        context.opacity = alpha
        context.stroke(path, with: shading, lineWidth: lineWidth)
      }
    }
  }
}

/// Compact progress line shown while transcribing, preparing, or acting.
/// Uses an indeterminate sweep unless an honest grace-period `grace` Duration is supplied;
/// never invents completion percentages.
struct AirflowProgressLine: View {
  var grace: Duration?
  var height: CGFloat = 3

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var colorScheme
  @State private var filled = false

  var body: some View {
    GeometryReader { proxy in
      let width = max(proxy.size.width, 1)
      let stops = Look.ribbonStops(isDark: colorScheme == .dark)
      let beamGradient = LinearGradient(colors: [stops[0], stops[1], stops[3]], startPoint: .leading, endPoint: .trailing)

      ZStack(alignment: .leading) {
        Capsule().fill(Look.line)
        if let grace, grace > .zero {
          Capsule()
            .fill(beamGradient)
            .frame(width: width)
            .scaleEffect(x: filled ? 1 : 0, anchor: .leading)
            .onAppear {
              let seconds = max(0.1, grace / .seconds(1))
              if reduceMotion {
                filled = true
              } else {
                withAnimation(.linear(duration: seconds)) { filled = true }
              }
            }
        } else if reduceMotion {
          Capsule()
            .fill(beamGradient.opacity(0.8))
            .frame(width: width * 0.42)
            .offset(x: width * 0.29)
        } else {
          TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let period = 1.65
            let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
            let segWidth = max(48, width * 0.34)
            let x = -segWidth + (width + segWidth) * CGFloat(0.5 - 0.5 * cos(t * .pi))
            Capsule()
              .fill(beamGradient)
              .frame(width: segWidth)
              .offset(x: x)
          }
        }
      }
      .clipShape(Capsule())
    }
    .frame(height: height)
    .accessibilityHidden(true)
  }
}

/// Six-bar live waveform badge matching `windwake.html` `.wavebadge`.
struct AirflowWaveBadge: View {
  let isLive: Bool
  let level: Float
  var height: CGFloat = 14

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private static let restRatios: [CGFloat] = [0.34, 0.72, 1.0, 0.46, 0.78, 0.30]

  var body: some View {
    Group {
      if isLive && !reduceMotion {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { context in
          bars(time: context.date.timeIntervalSinceReferenceDate, active: true)
        }
      } else {
        bars(time: 0, active: false)
      }
    }
    .frame(height: height)
    .accessibilityHidden(true)
  }

  private func bars(time: Double, active: Bool) -> some View {
    let energy = isLive ? max(0.38, min(1.0, Double(level) * 1.45 + 0.38)) : 0.48
    return HStack(spacing: 2.2) {
      ForEach(0..<Self.restRatios.count, id: \.self) { idx in
        let wobble = active ? 0.62 + 0.38 * abs(sin(time * 5.2 + Double(idx) * 0.85)) : 1.0
        let h = max(3, height * Self.restRatios[idx] * CGFloat(energy * wobble))
        Capsule()
          .fill(.primary)
          .frame(width: 2.2, height: h)
      }
    }
  }
}

/// Status pill combining shape/icon/wavebadge + text label + honest source context.
/// Never relies on color alone to convey state.
struct StateBadge: View {
  let phase: TaskPhase
  var micLevel: Float = 0
  var showsSource = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 6) {
      indicator
      Text(phase.badgeText)
        .font(Look.ours(11.5, .semibold))
        .lineLimit(1)
      if showsSource, phase != .idle, phase.source.displaysInBadge {
        Text("·")
          .opacity(0.45)
        Text(phase.source.shortLabel)
          .font(Look.ours(11, .medium))
          .opacity(0.86)
          .lineLimit(1)
      }
    }
    .foregroundStyle(phase.tintColor())
    .padding(.horizontal, 9)
    .padding(.vertical, 4)
    .background(phase.tintColor().opacity(0.11), in: Capsule())
    .overlay { Capsule().strokeBorder(phase.tintColor().opacity(0.24), lineWidth: 0.75) }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: phase.badgeText)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(phase.badgeAccessibilityLabel)
  }

  @ViewBuilder private var indicator: some View {
    switch phase {
    case .listening:
      AirflowWaveBadge(isLive: true, level: micLevel, height: 12)
    case .idle:
      Circle()
        .fill(Look.quiet.opacity(0.65))
        .frame(width: 6, height: 6)
    case .startingMic, .typing:
      Image(systemName: phase.symbol)
        .font(Look.ours(10.5, .semibold))
    case .transcribing, .preparing, .authorizing, .awaitingProvider, .acting:
      if reduceMotion {
        Image(systemName: phase.symbol)
          .font(Look.ours(10.5, .semibold))
      } else {
        Circle()
          .fill(phase.tintColor())
          .frame(width: 6.5, height: 6.5)
          .background {
            Circle()
              .fill(phase.tintColor().opacity(0.22))
              .frame(width: 13, height: 13)
          }
      }
    case .paused, .needsApproval, .needsInput, .completed, .cancelled, .failed:
      Image(systemName: phase.symbol)
        .font(Look.ours(10.5, .semibold))
    }
  }
}
