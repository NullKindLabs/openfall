import SwiftUI

/// Compact voice control strip used by the step-by-step `Panel`.
/// Styled in the Windwake Airflow Ice palette with full light/dark and Reduce Motion support.
struct VoiceBar: View {
  let voice: VoiceSession
  let busy: Bool
  let onRecord: () -> Void
  let onFinish: () -> Void
  let onCancel: () -> Void
  /// Optional override; by default the bar calls `voice.interruptSpeech()` directly.
  var onInterruptSpeech: (() -> Void)? = nil

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isRecording: Bool { voice.isActive && voice.isRecording }
  private var isWorking: Bool { voice.isActive && !voice.isRecording }

  var body: some View {
    HStack(spacing: 6) {
      if voice.isSpeakingResponse {
        VoiceCircleButton(
          role: .interrupt,
          reduceMotion: reduceMotion,
          enabled: true,
          help: "Interrupt spoken response",
          accessibilityLabel: "Stop speaking",
          accessibilityHint: "Stops the local spoken response immediately.",
          action: onInterruptSpeech ?? { voice.interruptSpeech() }
        )
        .transition(controlTransition)
        .testButton("Interrupt speech")
      } else if isRecording {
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
          accessibilityHint: "Records up to 30 seconds for local transcription. In push-to-talk mode hold the key; in hands-free mode pause to finish.",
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
    .animation(
      reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.8),
      value: voice.isSpeakingResponse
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
    case interrupt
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

  private var hovered: Bool { isHovering && enabled }

  private var diameter: CGFloat {
    role == .cancelCompact ? 24 : 32
  }

  private var iconName: String {
    switch role {
    case .record: "mic.fill"
    case .finish: "checkmark"
    case .cancelCompact, .cancelActive: "xmark"
    case .interrupt: "speaker.slash.fill"
    }
  }

  private var iconSize: CGFloat {
    switch role {
    case .record: 13.5
    case .finish: 13
    case .cancelCompact: 9.5
    case .cancelActive: 12.5
    case .interrupt: 12.5
    }
  }

  private var iconWeight: Font.Weight {
    switch role {
    case .record: .semibold
    case .finish, .cancelCompact: .bold
    case .cancelActive: .semibold
    case .interrupt: .semibold
    }
  }

  private var iconColor: Color {
    switch role {
    case .record: hovered ? Look.ink : Look.falls
    case .finish: Look.onFalls
    case .cancelCompact: hovered ? Look.ink : Look.quiet
    case .cancelActive: hovered ? Look.ink : Look.falls
    case .interrupt: hovered ? Look.ink : Look.falls
    }
  }

  var body: some View {
    Button(action: action) {
      ZStack {
        background
        Image(systemName: iconName)
          .font(Look.ours(iconSize, iconWeight))
          .foregroundStyle(iconColor)
      }
      .frame(width: diameter, height: diameter)
      .overlay {
        if role == .cancelActive {
          ActivityRing(color: Look.falls, reduceMotion: reduceMotion)
        }
      }
      .background {
        if role == .finish {
          LivePulseRing(size: diameter, color: Look.falls, reduceMotion: reduceMotion)
        }
      }
      .overlay {
        if isFocused {
          Circle()
            .stroke(Look.falls, lineWidth: 2)
            .padding(-3)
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
      Circle()
        .fill(Look.falls.opacity(hovered ? 0.22 : 0.12))
        .overlay {
          Circle().strokeBorder(Look.falls.opacity(hovered ? 0.72 : 0.36), lineWidth: 1)
        }
    case .finish:
      Circle()
        .fill(Look.falls)
        .overlay {
          Circle().strokeBorder(Color.white.opacity(hovered ? 0.55 : 0.28), lineWidth: 0.75)
        }
        .shadow(color: Look.falls.opacity(hovered ? 0.45 : 0.28), radius: hovered ? 9 : 6, x: 0, y: 2)
    case .cancelCompact, .cancelActive:
      Circle()
        .fill(Look.fill.opacity(hovered ? 1.8 : 1.0))
        .overlay {
          Circle().strokeBorder(hovered ? Look.falls.opacity(0.55) : Look.line, lineWidth: 1)
        }
    case .interrupt:
      Circle()
        .fill(Look.falls.opacity(hovered ? 0.22 : 0.12))
        .overlay {
          Circle().strokeBorder(Look.falls.opacity(hovered ? 0.72 : 0.36), lineWidth: 1)
        }
    }
  }
}

private struct VoicePressStyle: ButtonStyle {
  let isHovered: Bool
  let reduceMotion: Bool

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.92 : (isHovered ? 1.045 : 1)))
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
          .stroke(color.opacity(0.45), lineWidth: 1.2)
          .frame(width: size + 5, height: size + 5)
      } else {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
          let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.7) / 1.7
          let expansion = 2.0 + phase * 8.0
          Circle()
            .stroke(color.opacity(0.52 * (1.0 - phase)), lineWidth: 1.4)
            .frame(width: size + expansion, height: size + expansion)
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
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
          let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
          arc(angle: phase * 360.0)
        }
      }
    }
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func arc(angle: Double) -> some View {
    Circle()
      .trim(from: 0.06, to: 0.30)
      .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
      .rotationEffect(.degrees(angle - 90))
  }
}
