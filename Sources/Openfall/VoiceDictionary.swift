import Foundation

enum PersonalDictionaryError: Error, Equatable {
  case tooManyEntries
  case invalidEncoding
}

struct PersonalDictionaryEntry: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  var spoken: String
  var replacement: String
  var isSnippet: Bool
  var isEnabled: Bool

  init(
    id: UUID = UUID(),
    spoken: String,
    replacement: String,
    isSnippet: Bool = false,
    isEnabled: Bool = true
  ) {
    self.id = id
    self.spoken = spoken
    self.replacement = replacement
    self.isSnippet = isSnippet
    self.isEnabled = isEnabled
  }
}

struct DictionaryApplication: Equatable, Sendable {
  let text: String
  let appliedEntryIDs: [UUID]

  var didChange: Bool { !appliedEntryIDs.isEmpty }
}

/// Local-only personal dictionary: corrections and spoken snippets are matched on the final
/// transcript (never on provisional text) and stored in Windwake's private speech data folder.
struct PersonalDictionary: Codable, Equatable, Sendable {
  static let maxEntries = 500
  static let maxSpokenCharacters = 60
  static let maxReplacementCharacters = 2000
  static let empty = PersonalDictionary(entries: [])

  var entries: [PersonalDictionaryEntry]

  init(entries: [PersonalDictionaryEntry] = []) {
    self.entries = entries
  }

  static func validatedSpoken(_ raw: String) -> String? {
    let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    guard !collapsed.isEmpty, collapsed.count <= maxSpokenCharacters else { return nil }
    guard collapsed.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
    return collapsed
  }

  static func validatedReplacement(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count <= maxReplacementCharacters else { return nil }
    return trimmed
  }

  /// Adds a new entry or updates an existing entry with the same spoken phrase (case-insensitive).
  /// Returns nil when the entry is invalid or the dictionary is full.
  @discardableResult
  mutating func upsert(
    spoken: String,
    replacement: String,
    isSnippet: Bool,
    isEnabled: Bool = true
  ) -> PersonalDictionaryEntry? {
    guard let normalizedSpoken = Self.validatedSpoken(spoken),
      let normalizedReplacement = Self.validatedReplacement(replacement)
    else { return nil }
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    if let index = entries.firstIndex(where: {
      $0.spoken.compare(normalizedSpoken, options: options) == .orderedSame
    }) {
      entries[index].spoken = normalizedSpoken
      entries[index].replacement = normalizedReplacement
      entries[index].isSnippet = isSnippet
      entries[index].isEnabled = isEnabled
      return entries[index]
    }
    guard entries.count < Self.maxEntries else { return nil }
    let entry = PersonalDictionaryEntry(
      spoken: normalizedSpoken,
      replacement: normalizedReplacement,
      isSnippet: isSnippet,
      isEnabled: isEnabled
    )
    entries.append(entry)
    return entry
  }

  mutating func remove(id: UUID) {
    entries.removeAll { $0.id == id }
  }

  mutating func setEnabled(id: UUID, isEnabled: Bool) {
    guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[index].isEnabled = isEnabled
  }

  /// Applies enabled corrections and snippet expansions in one left-to-right pass, preferring the
  /// longest spoken phrase at each position. Replacements are never re-scanned, so a snippet
  /// cannot recursively trigger another entry. Whole-word boundaries avoid corrupting substrings.
  func apply(to text: String) -> DictionaryApplication {
    let usable: [(entry: PersonalDictionaryEntry, spoken: String)] =
      entries
      .filter(\.isEnabled)
      .compactMap { entry -> (entry: PersonalDictionaryEntry, spoken: String)? in
        let spoken = entry.spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return nil }
        return (entry: entry, spoken: spoken)
      }
      .sorted { lhs, rhs in
        if lhs.spoken.count != rhs.spoken.count { return lhs.spoken.count > rhs.spoken.count }
        return lhs.entry.id.uuidString < rhs.entry.id.uuidString
      }
    guard !usable.isEmpty, !text.isEmpty else {
      return DictionaryApplication(text: text, appliedEntryIDs: [])
    }

    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let locale = Locale(identifier: "en_US_POSIX")
    var output = ""
    var applied: [UUID] = []
    var index = text.startIndex
    while index < text.endIndex {
      let previous = index > text.startIndex ? text[text.index(before: index)] : nil
      let atBoundary = previous.map { !($0.isLetter || $0.isNumber) } ?? true
      var matched = false
      if atBoundary {
        let searchRange = index..<text.endIndex
        for candidate in usable {
          guard
            let range = text.range(
              of: candidate.spoken, options: options, range: searchRange, locale: locale),
            range.lowerBound == index
          else { continue }
          let nextCharacter = range.upperBound < text.endIndex ? text[range.upperBound] : nil
          let endsAtBoundary = nextCharacter.map { !($0.isLetter || $0.isNumber) } ?? true
          guard endsAtBoundary else { continue }
          output += candidate.entry.replacement
          applied.append(candidate.entry.id)
          index = range.upperBound
          matched = true
          break
        }
      }
      if !matched {
        output.append(text[index])
        index = text.index(after: index)
      }
    }
    return DictionaryApplication(text: output, appliedEntryIDs: applied)
  }

  func encodedJSON() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(self)
  }

  static func decode(from data: Data) throws -> PersonalDictionary {
    guard data.count <= 2_000_000 else { throw PersonalDictionaryError.invalidEncoding }
    let decoded: PersonalDictionary
    do {
      decoded = try JSONDecoder().decode(PersonalDictionary.self, from: data)
    } catch {
      throw PersonalDictionaryError.invalidEncoding
    }
    guard decoded.entries.count <= maxEntries else { throw PersonalDictionaryError.tooManyEntries }
    var cleaned = PersonalDictionary(entries: [])
    for entry in decoded.entries {
      guard let spoken = validatedSpoken(entry.spoken),
        let replacement = validatedReplacement(entry.replacement)
      else { continue }
      cleaned.entries.append(
        PersonalDictionaryEntry(
          id: entry.id,
          spoken: spoken,
          replacement: replacement,
          isSnippet: entry.isSnippet,
          isEnabled: entry.isEnabled
        ))
    }
    return cleaned
  }
}
