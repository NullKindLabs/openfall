import Foundation

/// Resolves installed app names for local open commands and reviewed AI context.
public enum AppNames {
  static let builtinNames = ["Safari", "Finder", "Notes", "Calculator", "TextEdit"]
  private static let builtinKeys: Set<String> = [
    "safari", "finder", "notes", "calculator", "textedit",
  ]
  private static let aliasGroups: [[String]] = [
    ["brave browser", "brave"],
    ["google chrome", "chrome"],
    ["visual studio code", "vs code"],
  ]
  private static let unsafeCharacters: Set<Character> = [
    "/", "\\", "~", ";", "|", "&", "`", "$", "<", ">", ":", "\"", "*", "?", "{", "}",
    "=", "!", "#", "%", "^", "[", "]", ",", "@",
  ]
  private static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067,
    0x2068, 0x2069,
  ]
  private static let maxMentioned = 5

  /// Installed apps explicitly mentioned by whole words or reviewed aliases.
  public static func mentioned(in goal: String, installedApps: [String]) -> [String] {
    let normalizedGoal = normalizedName(goal)
    guard !normalizedGoal.isEmpty else { return [] }

    var results: [String] = []
    var seen: Set<String> = []
    for raw in installedApps {
      guard results.count < maxMentioned else { break }
      guard let app = sanitizedAppName(raw) else { continue }
      let key = normalizedName(app)
      guard !key.isEmpty, !builtinKeys.contains(key), !seen.contains(key) else { continue }
      let phrases = acceptedPhrases(for: app)
      guard phrases.contains(where: { containsWholeWords($0, in: normalizedGoal) }) else {
        continue
      }
      seen.insert(key)
      results.append(app)
    }
    return results
  }

  static func openTarget(_ target: String, installedApps: [String]) -> String? {
    let key = normalizedName(target)
    guard !key.isEmpty, isSafeName(key) else { return nil }

    if let builtin = builtinNames.first(where: { normalizedName($0) == key }) {
      return builtin
    }

    var matches: [String] = []
    var seen: Set<String> = []
    for raw in installedApps {
      guard let app = sanitizedAppName(raw) else { continue }
      let appKey = normalizedName(app)
      guard !appKey.isEmpty, !builtinKeys.contains(appKey), !seen.contains(appKey) else {
        continue
      }
      seen.insert(appKey)
      guard acceptedPhrases(for: app).contains(key) else { continue }
      matches.append(app)
    }
    guard matches.count == 1 else { return nil }
    return matches[0]
  }

  static func normalizedName(_ raw: String) -> String {
    raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .split(whereSeparator: { $0.isWhitespace })
      .joined(separator: " ")
      .lowercased()
  }

  private static func acceptedPhrases(for name: String) -> [String] {
    let key = normalizedName(name)
    guard !key.isEmpty else { return [] }
    var phrases = [key]
    if let group = aliasGroups.first(where: { $0.contains(key) }) {
      for alias in group where !phrases.contains(alias) {
        phrases.append(alias)
      }
    }
    return phrases
  }

  private static func sanitizedAppName(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard isSafeName(trimmed) else { return nil }
    return trimmed
  }

  private static func isSafeName(_ text: String) -> Bool {
    guard !text.isEmpty, !text.hasPrefix("-"), !text.hasPrefix(".") else { return false }
    for scalar in text.unicodeScalars {
      if CharacterSet.newlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
        || bidiControls.contains(scalar.value)
      {
        return false
      }
    }
    if text.contains(where: { unsafeCharacters.contains($0) }) { return false }
    if text.contains("--") { return false }
    return true
  }

  private static func containsWholeWords(_ phrase: String, in text: String) -> Bool {
    guard !phrase.isEmpty else { return false }
    var start = text.startIndex
    while start < text.endIndex {
      guard let range = text.range(of: phrase, options: [], range: start..<text.endIndex) else {
        return false
      }
      let beforeIsWord: Bool
      if range.lowerBound == text.startIndex {
        beforeIsWord = false
      } else {
        beforeIsWord = isWordCharacter(text[text.index(before: range.lowerBound)])
      }
      let afterIsWord: Bool
      if range.upperBound == text.endIndex {
        afterIsWord = false
      } else {
        afterIsWord = isWordCharacter(text[range.upperBound])
      }
      if !beforeIsWord && !afterIsWord { return true }
      start = text.index(after: range.lowerBound)
    }
    return false
  }

  private static func isWordCharacter(_ character: Character) -> Bool {
    character.isLetter || character.isNumber || character == "_"
  }
}
