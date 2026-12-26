import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Accessibility bridge for contextual dictation and read-selection. Reads only the focused
/// element's metadata and (never for secure fields) its value/selection; never uploads anything.
@MainActor enum VoiceAccessibility {
  static func focusedElement() -> AXUIElement? {
    guard AXIsProcessTrusted() else { return nil }
    let system = AXUIElementCreateSystemWide()
    guard let value = attribute(system, kAXFocusedUIElementAttribute),
      CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return nil }
    return (value as! AXUIElement)
  }

  static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }

  /// Metadata for the focused field. Secure fields never have their value read.
  static func context(for element: AXUIElement) -> DictationFieldContext {
    let role = attribute(element, kAXRoleAttribute) as? String
    let subrole = attribute(element, kAXSubroleAttribute) as? String
    let title = attribute(element, kAXTitleAttribute) as? String
    let description = attribute(element, kAXDescriptionAttribute) as? String
    let help = attribute(element, kAXHelpAttribute) as? String
    let label = [title, description, help].compactMap { $0 }.first { !$0.isEmpty }
    let placeholder = attribute(element, "AXPlaceholderValue") as? String
    let secureRole = (role ?? "") == "AXSecureTextField" || (subrole ?? "") == "AXSecureTextField"
    let isSecure = secureRole || IsSecureEventInputEnabled()
    let appName = NSWorkspace.shared.frontmostApplication?.localizedName
    let existing: String? =
      isSecure ? nil : (attribute(element, kAXValueAttribute) as? String)
    let boundedExisting = existing.map { String($0.suffix(4000)) }
    return DictationFieldContext(
      role: role,
      subrole: subrole,
      label: label,
      placeholder: placeholder,
      isSecure: isSecure,
      appName: appName,
      existingText: boundedExisting
    )
  }

  static func dictationContext() -> DictationFieldContext? {
    guard let element = focusedElement() else { return nil }
    return context(for: element)
  }

  /// Selected text from a non-sensitive focused element, for "read selection".
  static func selectedText() -> String? {
    guard let element = focusedElement() else { return nil }
    let context = context(for: element)
    guard !context.isSecure else { return nil }
    if SensitiveFieldGuard.isSensitiveLabel(context.label ?? "")
      || SensitiveFieldGuard.isSensitiveLabel(context.placeholder ?? "")
    {
      return nil
    }
    if let appName = context.appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !appName.isEmpty, SensitiveFieldGuard.blockedApps.contains(appName)
    {
      return nil
    }
    guard let selected = attribute(element, kAXSelectedTextAttribute) as? String else { return nil }
    let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : selected
  }

  /// Inserts already-final, formatted dictation into the focused element after re-checking the
  /// sensitive-field guard. Never call this with provisional or uncertain text.
  @discardableResult
  static func insertDictation(_ text: String) -> Bool {
    guard let element = focusedElement() else { return false }
    let context = context(for: element)
    guard case .allow = SensitiveFieldGuard.evaluate(context) else { return false }
    let insertion = DictationFormatter.prepareInsertion(text, into: context.existingText)
    guard !insertion.isEmpty else { return false }
    let result = AXUIElementSetAttributeValue(
      element, kAXSelectedTextAttribute as CFString, insertion as CFTypeRef)
    return result == .success
  }
}
