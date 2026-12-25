import AppKit
import SwiftUI

/// How Openfall looks. Your words are set in New York, Openfall's in San Francisco, so that it is
/// always plain what you said and what it says. Color stands for a state and nothing else.
enum Look {
  static let ground = pair(0xE9EEF1, 0x232B34)
  static let ink = pair(0x1B2430, 0xEDF1F4)
  static let quiet = ink.opacity(0.7)
  static let line = ink.opacity(0.13)
  static let fill = ink.opacity(0.07)
  /// Listening and working.
  static let falls = pair(0x1A6B7B, 0x6FC3D3)
  /// Something waits for you.
  static let amber = pair(0x8A5200, 0xF0B45A)
  /// Done.
  static let moss = pair(0x2F6B42, 0x7CC492)
  /// On top of `falls`.
  static let onFalls = pair(0xFFFFFF, 0x12202A)

  static func yours(_ size: CGFloat) -> Font { .system(size: size, design: .serif) }
  static func ours(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight)
  }

  private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(
          srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
          blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
      })
  }
}

/// A button that says what it does. `isMain` is the one most people want.
struct WordButton: ButtonStyle {
  var isMain = false
  @Environment(\.isEnabled) private var isEnabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Look.ours(12.5, .medium))
      .foregroundStyle(isMain ? Look.onFalls : Look.ink)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 12)
      .frame(height: 28)
      .background(isMain ? Look.falls : Look.fill, in: Capsule())
      .opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
      .contentShape(Capsule())
  }
}

/// A small round button with a symbol only.
struct SymbolButton: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(Look.ours(11, .semibold))
      .foregroundStyle(Look.quiet)
      .frame(width: 28, height: 28)
      .background(Look.fill.opacity(configuration.isPressed ? 2 : 1), in: Circle())
      .contentShape(Circle())
  }
}

/// The microphone. A view of its own, so that sound redraws this and nothing around it.
struct MicButton: View {
  let bar: QuickBar
  var size: CGFloat = 34
  let action: () -> Void
  private var isOn: Bool { bar.isOpen && bar.isListening }

  var body: some View {
    Button(action: action) {
      Image(systemName: isOn ? "waveform" : "mic")
        .font(Look.ours(size * 0.42, .medium))
        .contentTransition(.symbolEffect(.replace))
        .foregroundStyle(isOn ? Look.onFalls : Look.falls)
        .frame(width: size, height: size)
        .background(isOn ? Look.falls : Look.falls.opacity(0.13), in: Circle())
        .background {
          if isOn {
            Circle().fill(Look.falls.opacity(0.28))
              .scaleEffect(1 + CGFloat(min(1, bar.mic.level)) * 0.5)
              .animation(.easeOut(duration: 0.12), value: bar.mic.level)
          }
        }
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isOn ? "Stop listening" : "Listen")
    .help(isOn ? "Stop listening" : "Listen")
  }
}
