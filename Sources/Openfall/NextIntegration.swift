import AppKit
import OpenfallCore

/// Small shared glue for integration-only prompts that must work from any window.
@MainActor
enum NextIntegration {
  /// Asks the user before a guarded pointer drag or unnamed-spot click. Defaults to decline if
  /// the alert cannot be shown; policy and DesktopWorld re-verify everything after approval.
  static func confirmPointerAction(_ reason: String) async -> Bool {
    let alert = NSAlert()
    alert.messageText = "Allow this pointer action?"
    alert.informativeText =
      reason
      + "\nWindwake verifies the app, window, and control again before acting. Password fields, blocked apps, and cross-app drags are always refused."
    alert.alertStyle = .warning
    alert.addButton(withTitle: "Allow once")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn
  }

  /// Explicit confirmation for one local file copy or move. The controller's prompt is shown
  /// verbatim and the affirmative button names the exact operation. Declines by default.
  static func confirmFileDrop(_ prompt: String) async -> Bool {
    let operation = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased().hasPrefix("move") ? "Move" : "Copy"
    let alert = NSAlert()
    alert.messageText = operation == "Move" ? "Move this file?" : "Copy this file?"
    alert.informativeText = prompt
    alert.alertStyle = .warning
    alert.addButton(withTitle: operation == "Move" ? "Move file" : "Copy file")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate()
    return alert.runModal() == .alertFirstButtonReturn
  }

  /// Current pointer position in global display coordinates (top-left origin). Read-only.
  static func currentPointerPoint() -> ControlPoint? {
    guard let event = CGEvent(source: nil) else { return nil }
    let point = ControlPoint(x: Double(event.location.x), y: Double(event.location.y))
    return point.isFinite ? point : nil
  }
}
