import Foundation

/// Interprets only unambiguous, explicitly safe local commands.
public func localAction(_ input: String, installedApps: [String] = []) -> Action? {
  let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isNewline }) else {
    return nil
  }

  if let rawQuery = localSearchQuery(trimmed) {
    guard let query = try? WebSearch.validatedQuery(rawQuery) else { return nil }
    return .search(query)
  }

  let normalized =
    trimmed
    .split(whereSeparator: { $0.isWhitespace })
    .map { $0.lowercased() }
    .joined(separator: " ")

  switch normalized {
  case "open safari": return .open("Safari")
  case "open finder": return .open("Finder")
  case "open notes": return .open("Notes")
  case "open calculator": return .open("Calculator")
  case "open textedit": return .open("TextEdit")
  case "new tab": return .shortcut("newTab")
  case "find": return .shortcut("find")
  case "reload": return .shortcut("reload")
  case "scroll up": return .scroll("up")
  case "scroll down": return .scroll("down")
  default: break
  }

  if let separator = trimmed.firstIndex(where: { $0.isWhitespace }),
    trimmed[..<separator].lowercased() == "click"
  {
    let label = String(trimmed[trimmed.index(after: separator)...])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !label.isEmpty, !isCompoundClickLabel(label) else {
      return nil
    }

    return .click(label)
  }

  if let app = localOpenApp(trimmed, installedApps: installedApps) {
    return .open(app)
  }

  return nil
}

private func localSearchQuery(_ input: String) -> String? {
  let commands = [
    ["search", "the", "web", "for"],
    ["search", "for"],
    ["google"],
  ]
  for words in commands {
    if let query = matchSearchCommand(words, in: input) { return query }
  }
  return nil
}

private func matchSearchCommand(_ words: [String], in input: String) -> String? {
  var index = input.startIndex
  let end = input.endIndex
  for (position, word) in words.enumerated() {
    guard index < end,
      let match = input.range(
        of: word, options: [.caseInsensitive], range: index..<end),
      match.lowerBound == index
    else { return nil }
    index = match.upperBound
    guard index < end, input[index].isWhitespace, !input[index].isNewline else { return nil }
    while index < end, input[index].isWhitespace {
      if input[index].isNewline { return nil }
      index = input.index(after: index)
    }
    if position == words.count - 1 {
      guard index < end else { return nil }
      return String(input[index...])
    }
    guard index < end else { return nil }
  }
  return nil
}

private func isCompoundClickLabel(_ label: String) -> Bool {
  let normalized =
    label
    .lowercased()
    .split(whereSeparator: { $0.isWhitespace })
    .joined(separator: " ")

  var clauses = [normalized]
  let connectors = [
    " and then ", " or then ", " then ", " and ", " or ",
    ";", "|", "&&", "&", "/", ",", ". ", "! ", "? ",
  ]

  for connector in connectors {
    clauses = clauses.flatMap { clause in
      clause.components(separatedBy: connector)
    }
  }

  // The first clause is the label itself; later clauses must not begin another command.
  return clauses.dropFirst().contains { clause in
    let words = clause.split(whereSeparator: { $0.isWhitespace })
    guard let first = words.first?.lowercased() else { return false }
    switch first {
    case "open", "click", "scroll", "find", "reload", "done", "ask":
      return true
    case "new":
      return words.count > 1 && words[1].lowercased() == "tab"
    default:
      return false
    }
  }
}

private let openCommandVerbs = ["open", "launch", "start"]
private let politePrefixPattern =
  #"^(?:please|kindly|could\s+you|can\s+you|would\s+you|will\s+you)(?:\s*,\s*|\s+)"#
private let politeSuffixPattern = #"(?:\s*,\s*|\s+)please$"#
private let negationWords: Set<String> = [
  "no", "not", "never", "none", "nothing", "neither", "nor",
  "dont", "cannot", "cant", "wont", "wouldnt", "couldnt", "shouldnt",
  "didnt", "doesnt", "isnt", "arent", "wasnt", "werent", "aint",
  "mustnt", "neednt", "without", "stop", "avoid", "skip", "cancel",
  "except", "instead", "refuse", "disable", "prevent",
]

private func localOpenApp(_ input: String, installedApps: [String]) -> String? {
  guard let phrase = normalizedOpenPhrase(input), !containsNegation(phrase) else {
    return nil
  }
  for verb in openCommandVerbs {
    let prefix = verb + " "
    guard phrase.hasPrefix(prefix) else { continue }
    let target = String(phrase.dropFirst(prefix.count))
    return AppNames.openTarget(target, installedApps: installedApps)
  }
  return nil
}

private func normalizedOpenPhrase(_ input: String) -> String? {
  var value = input.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
  guard !value.isEmpty else { return nil }

  var changed = true
  while changed {
    changed = false
    while let last = value.last, ".!?".contains(last) {
      value.removeLast()
      value = value.trimmingCharacters(in: .whitespacesAndNewlines)
      changed = true
    }
    if let match = value.range(of: politePrefixPattern, options: .regularExpression) {
      value = String(value[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
      changed = true
    }
    if let match = value.range(of: politeSuffixPattern, options: .regularExpression) {
      value = String(value[..<match.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
      changed = true
    }
  }

  let collapsed = value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
  return collapsed.isEmpty ? nil : collapsed
}

private func containsNegation(_ phrase: String) -> Bool {
  let folded = phrase.replacingOccurrences(of: "’", with: "'")
  let words = folded.split { !$0.isLetter && !$0.isNumber && $0 != "'" }
  return words.contains { rawWord in
    let word = String(rawWord)
    return negationWords.contains(word) || word.hasSuffix("n't")
  }
}
