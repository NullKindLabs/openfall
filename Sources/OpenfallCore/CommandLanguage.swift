import Foundation

/// Conservative full-match aliases for commands the local parser already supports.
/// Unknown input, negations, protected payloads and ambiguous compounds are returned
/// trimmed and otherwise unchanged.
public enum CommandLanguage {
  public static func normalize(_ text: String) -> String {
    let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !original.isEmpty, !original.contains(where: { $0.isNewline }) else {
      return original
    }
    guard !containsProtectedPayload(original), !isNegated(original) else {
      return original
    }

    var commands: [String] = []
    for part in splitOnThen(original) {
      guard let command = normalizePart(part) else { return original }
      commands.append(command)
    }
    return commands.joined(separator: " then ")
  }

  private static let negationWords: Set<String> = [
    "no", "not", "never", "none", "nothing", "neither", "nor",
    "dont", "cannot", "cant", "wont", "wouldnt", "couldnt", "shouldnt",
    "didnt", "doesnt", "isnt", "arent", "wasnt", "werent", "aint",
    "mustnt", "neednt", "without", "stop", "avoid", "skip", "cancel",
    "except", "instead", "refuse", "disable", "prevent",
  ]

  private static let appAliases: [(alias: String, name: String)] = [
    ("safari", "Safari"),
    ("finder", "Finder"),
    ("notes", "Notes"),
    ("calculator", "Calculator"),
    ("textedit", "TextEdit"),
    ("text edit", "TextEdit"),
  ]

  private static let openVerbs = ["open", "launch", "start"]

  private static let politePrefixPattern =
    #"^(?:please|could\s+you|can\s+you)(?:\s*,\s*|\s+)"#
  private static let politeSuffixPattern = #"(?:\s*,\s*|\s+)please$"#
  private static let thenPattern = #"(?i)(?:\s*,\s*)?(?:\band\s+)?\bthen\b(?:\s*,\s*)?"#

  private static func normalizePart(_ raw: String) -> String? {
    let trimmed = stripTrailingSentencePunctuation(raw)
    guard !trimmed.isEmpty else { return nil }

    let collapsed =
      trimmed
      .split(whereSeparator: { $0.isWhitespace })
      .joined(separator: " ")
      .lowercased()
    let phrase = stripPoliteWrappers(collapsed)
    guard !phrase.isEmpty else { return nil }
    return command(for: phrase)
  }

  private static func stripTrailingSentencePunctuation(_ text: String) -> String {
    var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while let last = value.last, ".!?".contains(last) {
      value.removeLast()
      value = value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return value
  }

  private static func stripPoliteWrappers(_ input: String) -> String {
    var value = input
    while let match = value.range(of: politePrefixPattern, options: .regularExpression) {
      value = String(value[match.upperBound...]).trimmingCharacters(in: .whitespaces)
    }
    while let match = value.range(of: politeSuffixPattern, options: .regularExpression) {
      value = String(value[..<match.lowerBound]).trimmingCharacters(in: .whitespaces)
    }
    return value
  }

  private static func containsProtectedPayload(_ text: String) -> Bool {
    let lower = text.lowercased()
    return lower.contains("search") || lower.contains("click") || lower.contains("google")
  }

  private static func isNegated(_ text: String) -> Bool {
    let folded = text.lowercased().replacingOccurrences(of: "’", with: "'")
    let words = folded.split { !$0.isLetter && !$0.isNumber && $0 != "'" }
    return words.contains { word in
      let token = String(word)
      return negationWords.contains(token) || token.contains("n't")
    }
  }

  private static func splitOnThen(_ input: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: thenPattern) else { return [input] }
    let text = input as NSString
    let matches = regex.matches(in: input, range: NSRange(location: 0, length: text.length))
    guard !matches.isEmpty else { return [input] }

    var parts: [String] = []
    var start = 0
    for match in matches {
      let range = match.range
      parts.append(text.substring(with: NSRange(location: start, length: range.location - start)))
      start = range.location + range.length
    }
    parts.append(text.substring(from: start))
    return parts
  }

  private static func command(for phrase: String) -> String? {
    for verb in openVerbs where phrase.hasPrefix(verb + " ") {
      let target = String(phrase.dropFirst(verb.count + 1))
      if let app = appAliases.first(where: { $0.alias == target }) {
        return "open " + app.name
      }
    }

    switch phrase {
    case "new tab", "open new tab", "open a new tab":
      return "new tab"
    case "reload", "refresh",
      "reload page", "refresh page",
      "reload the page", "refresh the page",
      "reload this page", "refresh this page":
      return "reload"
    case "find", "find on page", "find in page",
      "find on the page", "find in the page",
      "find on this page", "find in this page":
      return "find"
    case "scroll up", "scroll up page", "scroll up the page":
      return "scroll up"
    case "scroll down", "scroll down page", "scroll down the page":
      return "scroll down"
    default:
      return nil
    }
  }
}
