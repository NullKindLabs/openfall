import AppKit
import SwiftUI

/// Windwake · Airflow (A) visual system, harmonized with the Highwind Ice icon palette.
/// Dark appearance is preferred at launch; light appearance retains equal contrast and polish.
/// Airflow uses San Francisco (sans) throughout, matching `windwake.html`.
enum Look {
  // Airflow surfaces — Light values directly from `windwake.html`, Dark values in arctic midnight.
  static let groundTop = pair(0xFCFEFF, 0x071222)
  static let groundMid = pair(0xE5F3FF, 0x0E223F)
  static let groundBottom = pair(0xFAFDFF, 0x09182D)
  static let ground = pair(0xF1F8FF, 0x0A1A30)

  static let surface = pair(0xFFFFFF, 0x0F223A)
  static let surfaceStrong = pair(0xF8FCFF, 0x132944)
  static let surfaceStroke = pair(0x244669, 0xA6D4FF).opacity(0.16)
  static let surfaceHighlight = pair(0xFFFFFF, 0xC6E6FF).opacity(0.14)

  static let ink = pair(0x142C4A, 0xEEF6FF)
  static let quiet = pair(0x45607D, 0x9CBCE0)
  static let line = pair(0x244669, 0xA6D4FF).opacity(0.15)
  static let fill = pair(0x142C4A, 0x8CC8FF).opacity(0.08)

  /// Primary Airflow accent (Ice blue, listening and working).
  static let falls = pair(0x1E56C1, 0x67B9FF)
  /// Waiting for input or approval.
  static let amber = pair(0x8A4A00, 0xF5BE62)
  /// Completed.
  static let moss = pair(0x1D6542, 0x6FD5A4)
  /// Failed or error.
  static let danger = pair(0xA8221B, 0xFF8C87)
  /// Text/icon on top of `falls`.
  static let onFalls = pair(0xFFFFFF, 0x071529)
  /// Text/icon on top of `danger`.
  static let onDanger = pair(0xFFFFFF, 0x240706)

  static func ribbonStops(isDark: Bool) -> [Color] {
    if isDark {
      return [
        Color(red: 0x7A / 255, green: 0xE2 / 255, blue: 0xFF / 255), // #7AE2FF
        Color(red: 0x3B / 255, green: 0x8B / 255, blue: 0xFF / 255), // #3B8BFF
        Color(red: 0x6B / 255, green: 0x7B / 255, blue: 0xFF / 255), // #6B7BFF
        Color(red: 0x4A / 255, green: 0xDB / 255, blue: 0xF0 / 255), // #4ADBF0
      ]
    }
    // Exact stops from `windwake.html` Airflow ribbon.
    return [
      Color(red: 0x63 / 255, green: 0xCB / 255, blue: 0xFF / 255),   // #63CBFF
      Color(red: 0x21 / 255, green: 0x65 / 255, blue: 0xEF / 255),   // #2165EF
      Color(red: 0x37 / 255, green: 0x49 / 255, blue: 0xE1 / 255),   // #3749E1
      Color(red: 0x31 / 255, green: 0xC7 / 255, blue: 0xE9 / 255),   // #31C7E9
    ]
  }

  static func yours(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
    .system(size: size, weight: weight)
  }
  static func ours(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight)
  }
  static func mono(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font {
    .system(size: size, weight: weight, design: .monospaced)
  }

  private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
          green: CGFloat(hex >> 8 & 0xFF) / 255,
          blue: CGFloat(hex & 0xFF) / 255,
          alpha: 1)
      })
  }
}

/// Calm Airflow vertical gradient backdrop matching `windwake.html` (`.air .case`).
struct AirflowBackdrop: View {
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    LinearGradient(
      stops: [
        .init(color: Look.groundTop, location: 0.0),
        .init(color: Look.groundMid, location: 0.39),
        .init(color: Look.groundBottom, location: 0.85),
      ],
      startPoint: .top,
      endPoint: .bottom
    )
    .overlay {
      // Very restrained atmospheric sheen mirroring the Ice sky wash.
      RadialGradient(
        colors: [
          Look.falls.opacity(colorScheme == .dark ? 0.14 : 0.08),
          .clear,
        ],
        center: .top,
        startRadius: 10,
        endRadius: 420)
    }
    .ignoresSafeArea()
  }
}

/// A pill button that says what it does. `isMain` uses the primary Airflow Ice accent.
struct WordButton: ButtonStyle {
  var isMain = false
  var isDestructive = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    let fg: Color = isMain ? Look.onFalls : (isDestructive ? Look.danger : Look.ink)
    let bg: Color = isMain
      ? Look.falls
      : (isDestructive ? Look.danger.opacity(isHovered ? 0.16 : 0.10) : Look.fill.opacity(isHovered ? 1.6 : 1.0))
    let stroke: Color = isMain
      ? .clear
      : (isDestructive ? Look.danger.opacity(0.32) : Look.line)

    configuration.label
      .font(Look.ours(12.5, .medium))
      .foregroundStyle(fg)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 14)
      .frame(height: 30)
      .background(bg, in: Capsule())
      .overlay { Capsule().strokeBorder(stroke, lineWidth: 0.9) }
      .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.78 : 1)
      .scaleEffect(reduceMotion ? 1 : (configuration.isPressed ? 0.97 : 1))
      .onHover { isHovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: configuration.isPressed)
      .contentShape(Capsule())
  }
}

/// A compact round icon button with hover feedback.
struct SymbolButton: ButtonStyle {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Look.ours(11.5, .semibold))
      .foregroundStyle(isHovered ? Look.ink : Look.quiet)
      .frame(width: 28, height: 28)
      .background(
        Look.fill.opacity(configuration.isPressed ? 2.1 : (isHovered ? 1.5 : 1.0)),
        in: Circle())
      .overlay { Circle().strokeBorder(Look.line.opacity(isHovered ? 1.2 : 0.75), lineWidth: 0.75) }
      .opacity(isEnabled ? 1 : 0.4)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
      .contentShape(Circle())
  }
}

/// The microphone control. Isolated in its own view so mic amplitude redraws only this button.
/// Reflects real speech readiness, microphone permission, startup, and live capture honestly.
struct MicButton: View {
  let bar: QuickBar
  var size: CGFloat = 36
  let action: () -> Void

  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var isHovered = false

  private var isLive: Bool { bar.isActivelyListening }
  private var isStartingMic: Bool { bar.isStartingMicrophone }
  private var isUnavailable: Bool { !bar.isVoiceReady && !isStartingMic }
  private var summary: SpeechStatusSummary { bar.speechStatusSummary }

  private var iconName: String {
    if isLive { return "waveform" }
    if isStartingMic { return "mic" }
    if isUnavailable { return "mic.slash" }
    return "mic.fill"
  }

  private var foreground: Color {
    if isLive { return Look.onFalls }
    if isUnavailable { return isHovered ? Look.ink : Look.quiet }
    return Look.falls
  }

  private var backgroundFill: Color {
    if isLive { return Look.falls }
    if isUnavailable { return Look.fill.opacity(isHovered ? 1.6 : 1.0) }
    return Look.falls.opacity(isHovered ? 0.20 : 0.13)
  }

  private var strokeColor: Color {
    if isLive { return Color.white.opacity(0.28) }
    if isUnavailable { return Look.line }
    return Look.falls.opacity(0.28)
  }

  private var helpText: String {
    if isLive { return "Stop listening (microphone live)" }
    if isStartingMic { return "Starting microphone on this Mac…" }
    return summary.micTooltip
  }

  private var accessibilityLabelText: String {
    if isLive { return "Stop listening" }
    if isStartingMic { return "Starting microphone" }
    return summary.micAccessibilityLabel
  }

  private var accessibilityValueText: String {
    if isLive { return "Microphone live" }
    if isStartingMic { return "Starting" }
    return summary.micAccessibilityValue
  }

  private var accessibilityHintText: String {
    if isLive { return "Stops capturing audio on this Mac." }
    if isStartingMic { return "Waiting for microphone startup on this Mac." }
    return summary.micAccessibilityHint
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: iconName)
        .font(Look.ours(size * 0.40, .semibold))
        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
        .foregroundStyle(foreground)
        .frame(width: size, height: size)
        .background(backgroundFill, in: Circle())
        .overlay {
          Circle().strokeBorder(strokeColor, lineWidth: 0.9)
        }
        .background {
          if isLive && !reduceMotion {
            Circle()
              .fill(Look.falls.opacity(0.26))
              .scaleEffect(1 + CGFloat(min(1, max(0, bar.mic.level))) * 0.46)
              .animation(.easeOut(duration: 0.12), value: bar.mic.level)
          }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .accessibilityLabel(accessibilityLabelText)
    .accessibilityHint(accessibilityHintText)
    .accessibilityValue(accessibilityValueText)
    .help(helpText)
  }
}
