import SwiftUI

struct VoiceBar: View {
  let voice: VoiceSession
  let busy: Bool
  let onRecord: () -> Void
  let onFinish: () -> Void
  let onCancel: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isRecording: Bool { voice.isActive && voice.isRecording }
  private var isWorking: Bool { voice.isActive && !voice.isRecording }

  var body: some View {
    HStack(spacing: 6) {
      if isRecording {
        VoiceCircleButton(
          role: .finish,
          reduceMotion: reduceMotion,
          enabled: true,
          help: "Finish and transcribe",
          accessibilityLabel: "Finish recording",
          accessibilityHint: "Stops recording and transcribes locally.",
          action: onFinish
        )
        .transition(controlTransition)
        .testButton("Finish")

        VoiceCircleButton(
          role: .cancelCompact,
          reduceMotion: reduceMotion,
          enabled: true,
          help: "Cancel recording",
          accessibilityLabel: "Cancel recording",
          accessibilityHint: "Discards the recording.",
          action: onCancel
        )
        .transition(controlTransition)
        .testButton("Cancel voice")
      } else if isWorking {
        VoiceCircleButton(
          role: .cancelActive,
          reduceMotion: reduceMotion,
          enabled: true,
          help: "Cancel voice command",
          accessibilityLabel: "Cancel voice command",
          accessibilityHint: "Stops preparing or transcribing and discards the recording.",
          action: onCancel
        )
        .transition(controlTransition)
        .testButton("Cancel voice")
      } else {
        VoiceCircleButton(
          role: .record,
          reduceMotion: reduceMotion,
          enabled: !busy,
          help: busy ? "Finish the current action first" : "Record voice command",
          accessibilityLabel: "Record voice command",
          accessibilityHint: "Records up to 30 seconds for local transcription.",
          action: onRecord
        )
        .transition(controlTransition)
        .testButton("Record")
      }
    }
    .frame(height: 32, alignment: .leading)
    .animation(
      reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8),
      value: voice.isActive
    )
    .animation(
      reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8),
      value: voice.isRecording
    )
  }

  private var controlTransition: AnyTransition {
    reduceMotion ? .opacity : .scale(scale: 0.82).combined(with: .opacity)
  }
}

private struct VoiceCircleButton: View {
  enum Role: Equatable {
    case record
    case finish
    case cancelCompact
    case cancelActive
  }

  let role: Role
  let reduceMotion: Bool
  let enabled: Bool
  let help: String
  let accessibilityLabel: String
  let accessibilityHint: String
  let action: () -> Void

  @State private var isHovering = false
  @FocusState private var isFocused: Bool

  private var ink: Color { Color(red: 16.0 / 255.0, green: 17.0 / 255.0, blue: 19.0 / 255.0) }
  private var accent: Color { Color(red: 0.557, green: 0.580, blue: 1.0) }
  private var accentBright: Color { Color(red: 0.733, green: 0.757, blue: 1.0) }
  private var accentDeep: Color { Color(red: 0.424, green: 0.451, blue: 0.941) }

  private var hovered: Bool { isHovering && enabled }

  private var diameter: CGFloat {
    switch role {
    case .cancelCompact:
      return 24
    default:
      return 32
    }
  }

  private var iconName: String {
    switch role {
    case .record:
      return "mic.fill"
    case .finish:
      return "checkmark"
    case .cancelCompact, .cancelActive:
      return "xmark"
    }
  }

  private var iconSize: CGFloat {
    switch role {
    case .record:
      return 13.5
    case .finish:
      return 13
    case .cancelCompact:
      return 9.5
    case .cancelActive:
      return 12.5
    }
  }

  private var iconWeight: Font.Weight {
    switch role {
    case .record:
      return .semibold
    case .finish:
      return .bold
    case .cancelCompact:
      return .bold
    case .cancelActive:
      return .semibold
    }
  }

  private var iconColor: Color {
    switch role {
    case .record:
      return hovered ? .white : accentBright
    case .finish:
      return .white
    case .cancelCompact:
      return hovered ? .white : .white.opacity(0.66)
    case .cancelActive:
      return hovered ? .white : accentBright
    }
  }

  private var iconShadow: Color {
    switch role {
    case .record:
      return accent.opacity(hovered ? 0.7 : 0.3)
    case .finish:
      return Color.black.opacity(0.28)
    case .cancelCompact:
      return .clear
    case .cancelActive:
      return accent.opacity(hovered ? 0.65 : 0.15)
    }
  }

  private var focusRingColor: Color {
    switch role {
    case .finish:
      return .white.opacity(0.95)
    case .record, .cancelCompact, .cancelActive:
      return accentBright
    }
  }

  var body: some View {
    Button(action: action) {
      ZStack {
        background
        Image(systemName: iconName)
          .font(.system(size: iconSize, weight: iconWeight))
          .foregroundStyle(iconColor)
          .shadow(color: iconShadow, radius: 3)
      }
      .frame(width: diameter, height: diameter)
      .overlay {
        if role == .cancelActive {
          ActivityRing(color: accent, reduceMotion: reduceMotion)
        }
      }
      .background {
        if role == .finish {
          LivePulseRing(size: diameter, color: accentBright, reduceMotion: reduceMotion)
        }
      }
      .overlay {
        if isFocused {
          Circle()
            .stroke(focusRingColor, lineWidth: 2)
            .padding(-3)
            .shadow(color: focusRingColor.opacity(0.55), radius: 4)
        }
      }
      .opacity(enabled ? 1 : 0.42)
      .contentShape(Circle())
    }
    .buttonStyle(VoicePressStyle(isHovered: hovered, reduceMotion: reduceMotion))
    .onHover { isHovering = $0 }
    .focused($isFocused)
    .focusEffectDisabled()
    .disabled(!enabled)
    .help(help)
    .accessibilityLabel(Text(accessibilityLabel))
    .accessibilityHint(Text(accessibilityHint))
  }

  @ViewBuilder private var background: some View {
    switch role {
    case .record:
      ZStack {
        Circle().fill(ink)
        Circle().fill(
          LinearGradient(
            colors: [Color.white.opacity(hovered ? 0.15 : 0.09), Color.white.opacity(0.015)],
            startPoint: .top,
            endPoint: .bottom
          )
        )
        Circle().fill(accent.opacity(hovered ? 0.22 : 0))
        Circle().strokeBorder(
          LinearGradient(
            colors: [
              accent.opacity(hovered ? 1.0 : 0.66),
              accent.opacity(hovered ? 0.55 : 0.16),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          ),
          lineWidth: 1
        )
      }
      .shadow(color: Color.black.opacity(0.5), radius: 2.5, x: 0, y: 1.5)
      .shadow(color: accent.opacity(hovered ? 0.45 : 0.14), radius: hovered ? 9 : 4)
    case .finish:
      ZStack {
        Circle().fill(
          LinearGradient(
            colors: [accentBright, accent, accentDeep],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
          )
        )
        Circle().fill(
          LinearGradient(
            colors: [Color.white.opacity(hovered ? 0.3 : 0.2), Color.white.opacity(0)],
            startPoint: .top,
            endPoint: .center
          )
        )
        Circle().strokeBorder(Color.white.opacity(hovered ? 0.6 : 0.34), lineWidth: 0.75)
      }
      .shadow(color: accent.opacity(hovered ? 0.6 : 0.38), radius: hovered ? 11 : 7, x: 0, y: 2)
      .shadow(color: Color.black.opacity(0.35), radius: 2, x: 0, y: 1)
    case .cancelCompact:
      ZStack {
        Circle().fill(ink)
        Circle().fill(Color.white.opacity(hovered ? 0.12 : 0.06))
        Circle().fill(accent.opacity(hovered ? 0.1 : 0))
        Circle().strokeBorder(
          hovered ? accent.opacity(0.58) : Color.white.opacity(0.16),
          lineWidth: 1
        )
      }
      .shadow(color: Color.black.opacity(0.4), radius: 2, x: 0, y: 1)
    case .cancelActive:
      ZStack {
        Circle().fill(ink)
        Circle().fill(
          LinearGradient(
            colors: [
              Color.white.opacity(hovered ? 0.13 : 0.075),
              accent.opacity(hovered ? 0.18 : 0.07),
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )
        Circle().strokeBorder(
          hovered ? accent.opacity(0.78) : Color.white.opacity(0.18),
          lineWidth: 1
        )
      }
      .shadow(color: accent.opacity(hovered ? 0.38 : 0.14), radius: hovered ? 8 : 4, x: 0, y: 1)
      .shadow(color: Color.black.opacity(0.4), radius: 2, x: 0, y: 1)
    }
  }
}

private struct VoicePressStyle: ButtonStyle {
  let isHovered: Bool
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.92 : (isHovered ? 1.045 : 1))
      .opacity(configuration.isPressed ? 0.86 : 1)
      .animation(
        reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.72),
        value: configuration.isPressed
      )
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovered)
  }
}

private struct LivePulseRing: View {
  let size: CGFloat
  let color: Color
  let reduceMotion: Bool

  var body: some View {
    Group {
      if reduceMotion {
        Circle()
          .stroke(color.opacity(0.45), lineWidth: 1)
          .frame(width: size + 4, height: size + 4)
      } else {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
          ring(phase: phase(for: context.date.timeIntervalSinceReferenceDate))
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func phase(for time: Double) -> Double {
    let period = 1.7
    return time.truncatingRemainder(dividingBy: period) / period
  }

  private func ring(phase: Double) -> some View {
    let expansion = 2.0 + phase * 8.0
    return Circle()
      .stroke(color.opacity(0.55 * (1.0 - phase)), lineWidth: 1.4)
      .frame(width: size + expansion, height: size + expansion)
  }
}

private struct ActivityRing: View {
  let color: Color
  let reduceMotion: Bool

  var body: some View {
    Group {
      if reduceMotion {
        arc(angle: 0)
      } else {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
          arc(angle: angle(for: context.date.timeIntervalSinceReferenceDate))
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func angle(for time: Double) -> Double {
    let period = 1.2
    let phase = time.truncatingRemainder(dividingBy: period) / period
    return phase * 360.0
  }

  private func arc(angle: Double) -> some View {
    Circle()
      .trim(from: 0.06, to: 0.30)
      .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
      .rotationEffect(.degrees(angle - 90))
  }
}
