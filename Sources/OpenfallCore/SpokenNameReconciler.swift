import Foundation

/// A spoken name whose spelled letters are still arriving, or which ended before the
/// spelling was complete.
public struct SpokenNamePending: Equatable, Sendable {
  public let candidate: String
  public let spelled: String

  public init(candidate: String, spelled: String) {
    self.candidate = candidate
    self.spelled = spelled
  }
}

/// A spelling that cannot be applied without showing the user what was heard.
public struct SpokenNameReview: Equatable, Sendable {
  public enum Reason: Equatable, Sendable {
    /// The finished spelling disagrees with the spoken name before it.
    case spellingDoesNotMatchSpokenName
    /// An earlier spelling in the same buffer already confirmed the spoken name differently.
    case conflictsWithConfirmedSpelling
  }

  public let candidate: String
  public let spelled: String
  public let reason: Reason

  public init(candidate: String, spelled: String, reason: Reason) {
    self.candidate = candidate
    self.spelled = spelled
    self.reason = reason
  }
}

/// What the reconciler found in the current voice buffer.
public enum SpokenNameStatus: Equatable, Sendable {
  /// No relevant spelling was found.
  case none
  /// The spelling is unfinished; nothing was changed and more letters may follow.
  case incomplete(SpokenNamePending)
  /// An unambiguous spelling confirmed the spoken name and was removed from the buffer.
  case reconciled(name: String)
  /// Conflicting spelling was left in place for review; nothing was guessed.
  case reviewRequired(SpokenNameReview)
}

/// The reconciled voice buffer and the spelling decision made for it.
public struct SpokenNameOutcome: Equatable, Sendable {
  public let text: String
  public let status: SpokenNameStatus

  public init(text: String, status: SpokenNameStatus) {
    self.text = text
    self.status = status
  }

  public var requiresReview: Bool {
    if case .reviewRequired = status { return true }
    return false
  }
}

/// Reconciles a spoken name with a following spelled-out confirmation, for example
/// `"Search for Devansh. D-E-V-A-N-S-H. And then..."`.
///
/// This is a pure text helper: it never authorizes, approves, schedules, or executes anything.
/// Literal quotations, code spans, URLs, emails, and identifiers are left untouched, and an
/// unanchored or unrelated spelling is ignored.
///
/// Feed turns to a value-type reconciler when the voice buffer arrives in fragments:
///
/// ```swift
/// var reconciler = SpokenNameReconciler()
/// let first = reconciler.ingest("Search for Devansh. D-E-V")
/// // first.status == .incomplete(...)
/// let second = reconciler.ingest("A-N-S-H. And then...")
/// // second.text == "Search for Devansh. And then..."
/// // second.status == .reconciled(name: "Devansh")
/// ```
///
/// For a complete buffer, call `SpokenNameReconciler.reconcile(_:)` directly.
public struct SpokenNameReconciler: Sendable {
  private var rawText = ""

  public init() {}

  /// Clears all accumulated turns and pending spelling.
  public mutating func reset() {
    rawText = ""
  }

  /// Appends the next transcript turn or fragment and returns the reconciled accumulated buffer.
  public mutating func ingest(_ turn: String) -> SpokenNameOutcome {
    append(turn)
    return Self.evaluate(rawText)
  }

  /// Reconciles one complete voice buffer without keeping state.
  public static func reconcile(_ text: String) -> SpokenNameOutcome {
    evaluate(text)
  }

  private mutating func append(_ turn: String) {
    guard !turn.isEmpty else { return }
    if rawText.isEmpty {
      rawText = turn
      return
    }

    if case .incomplete = Self.evaluate(rawText).status, Self.startsWithSpellingChunk(turn) {
      // A turn can split in the middle of a spelling and add sentence punctuation at the
      // pause. Drop only that trailing punctuation/whitespace so the pieces merge cleanly.
      var base = rawText
      while let last = base.last,
        last.isWhitespace || Self.isHyphen(last) || ".,;:!?".contains(last)
      {
        base.removeLast()
      }
      var continuation = String(turn.drop(while: { $0.isWhitespace }))
      while let first = continuation.first, Self.isHyphen(first) || first == "," {
        continuation.removeFirst()
      }
      if base.isEmpty {
        rawText = continuation
      } else if continuation.isEmpty {
        rawText = base
      } else {
        rawText = base + " " + continuation
      }
      return
    }

    if rawText.last?.isWhitespace == true || turn.first?.isWhitespace == true
      || Self.attachesDirectly(turn.first) || (rawText.last.map(Self.isHyphen) ?? false)
    {
      rawText += turn
    } else {
      rawText += " " + turn
    }
  }

  private static func attachesDirectly(_ character: Character?) -> Bool {
    guard let character else { return false }
    return ".,!?;:-)".contains(character)
  }

  // MARK: - Evaluation

  private struct Candidate {
    let text: String
    let lower: String
  }

  private struct Chunk {
    let letters: String
    let end: Int
    let hadSeparator: Bool
  }

  private struct Run {
    let start: Int
    let end: Int
    let letters: String
    let chunkCount: Int
    let hadSeparator: Bool

    var isSingleStandaloneLetter: Bool {
      chunkCount == 1 && !hadSeparator && letters.count == 1
    }
  }

  private struct Removal {
    let range: Range<Int>
    let replacement: String
  }

  private static let connectorWords: Set<String> = [
    "spell", "spelled", "spelling", "as", "is", "it", "it's", "its", "i", "mean",
  ]

  private static let nonCandidateWords: Set<String> = [
    "a", "an", "the", "and", "or", "but", "then", "than", "so", "to", "of", "in", "on",
    "at", "by", "for", "from", "with", "about", "into", "onto", "over", "under", "as",
    "are", "was", "were", "be", "been", "being", "this", "that", "these", "those",
    "there", "here", "you", "we", "they", "he", "she", "me", "my", "your", "our",
    "their", "his", "her", "please", "just", "like", "name", "names", "word", "words",
    "letter", "letters", "initial", "initials", "first", "last", "middle", "type",
    "types", "typed", "typing", "write", "writes", "writing", "read", "say", "says",
    "saying", "speak", "repeat", "enter", "input", "put", "place", "copy", "dictate",
    "quote", "quoted", "literally", "literal", "exactly", "verbatim", "search", "find",
    "look", "lookup", "google", "open", "launch", "start", "go", "navigate", "visit",
    "show", "tell", "give", "let", "let's", "can", "could", "would", "will", "should",
    "do", "does", "did", "make", "get", "use", "using", "down", "out", "back", "up",
    "off", "also", "too", "only", "not", "no", "never", "avoid", "stop", "skip",
    "cancel", "disregard", "ignore", "without", "called", "named",
  ]

  private static let identifierCharacters: Set<Character> = [
    "_", "/", "\\", "@", ":", "=", "?", "&", "#", "%", "~", "|", "<", ">", "[", "]",
    "{", "}",
  ]

  private static let trimmedTokenPunctuation: Set<Character> = [
    ".", ",", "!", "?", ";", ":", "\"", "'", "“", "”", "‘", "’", "(", ")", "[", "]",
    "{", "}", "`",
  ]

  private static func evaluate(_ text: String) -> SpokenNameOutcome {
    guard !text.isEmpty else {
      return SpokenNameOutcome(text: text, status: .none)
    }

    let chars = Array(text)
    let protected = protectedRanges(chars)

    var removals: [Removal] = []
    var pending: SpokenNamePending?
    var review: SpokenNameReview?
    var confirmed: [String: String] = [:]
    var lastReconciled: String?
    var index = 0
    let count = chars.count

    while index < count {
      if let range = protectedRange(containing: index, in: protected) {
        index = range.upperBound
        continue
      }

      guard chars[index].isLetter, isSpellingStartBoundary(chars, at: index) else {
        index += 1
        continue
      }

      guard let candidate = candidateBefore(index, chars: chars, protected: protected) else {
        index += 1
        continue
      }

      guard let run = parseRun(chars, at: index, protected: protected, candidate: candidate)
      else {
        index += 1
        continue
      }

      let candidateLower = candidate.lower
      let lettersLower = run.letters.lowercased()
      let spelled = run.letters.uppercased()

      // A lone letter that does not even start the spoken name is ordinary prose ("I", "a").
      if run.isSingleStandaloneLetter, !candidateLower.hasPrefix(lettersLower) {
        index = max(run.end, index + 1)
        continue
      }

      let trailingHyphen = run.end < count && !isProtected(run.end, in: protected)
        && isHyphen(chars[run.end])

      if trailingHyphen {
        if candidateLower.hasPrefix(lettersLower) {
          pending = SpokenNamePending(candidate: candidate.text, spelled: spelled)
        } else {
          let reason: SpokenNameReview.Reason =
            confirmed[candidateLower] == nil
            ? .spellingDoesNotMatchSpokenName : .conflictsWithConfirmedSpelling
          if review == nil {
            review = SpokenNameReview(
              candidate: candidate.text, spelled: spelled, reason: reason)
          }
        }
        index = max(run.end, index + 1)
        continue
      }

      // Skip punctuation/whitespace after the run to see whether it ended the buffer.
      var tail = run.end
      while tail < count, !isProtected(tail, in: protected),
        ".,!?;:".contains(chars[tail])
      {
        tail += 1
      }
      while tail < count, chars[tail].isWhitespace {
        tail += 1
      }
      let reachesEnd = tail >= count

      if lettersLower == candidateLower {
        let name = confirmed[candidateLower] ?? candidate.text
        confirmed[candidateLower] = name
        lastReconciled = name
        removals.append(removal(for: run, chars: chars, protected: protected))
      } else if candidateLower.hasPrefix(lettersLower), reachesEnd {
        pending = SpokenNamePending(candidate: candidate.text, spelled: spelled)
      } else {
        let reason: SpokenNameReview.Reason =
          confirmed[candidateLower] == nil ? .spellingDoesNotMatchSpokenName
          : .conflictsWithConfirmedSpelling
        if review == nil {
          review = SpokenNameReview(
            candidate: candidate.text, spelled: spelled, reason: reason)
        }
      }

      index = max(run.end, index + 1)
    }

    let status: SpokenNameStatus
    if let review {
      status = .reviewRequired(review)
    } else if let lastReconciled {
      status = .reconciled(name: lastReconciled)
    } else if let pending {
      status = .incomplete(pending)
    } else {
      status = .none
    }

    guard !removals.isEmpty else {
      return SpokenNameOutcome(text: text, status: status)
    }

    var output = chars
    let sorted = removals.sorted { $0.range.lowerBound > $1.range.lowerBound }
    for removal in sorted {
      output.replaceSubrange(removal.range, with: Array(removal.replacement))
    }
    var reconciledText = String(output)
    if let last = removals.max(by: { $0.range.upperBound < $1.range.upperBound }),
      last.range.upperBound == count
    {
      while reconciledText.last?.isWhitespace == true {
        reconciledText.removeLast()
      }
    }
    return SpokenNameOutcome(text: reconciledText, status: status)
  }

  private static func removal(
    for run: Run, chars: [Character], protected: [Range<Int>]
  ) -> Removal {
    let count = chars.count
    var end = run.end
    var trailingPunctuation = ""
    while end < count, !isProtected(end, in: protected) {
      let c = chars[end]
      guard ".,!?;:".contains(c) else { break }
      trailingPunctuation.append(c)
      end += 1
    }
    while end < count, chars[end].isWhitespace {
      end += 1
    }
    let reachesEnd = end >= count
    var start = run.start
    var replacement = ""

    if reachesEnd {
      while start > 0, chars[start - 1].isWhitespace {
        start -= 1
      }
      let prefix = String(chars[0..<start]).trimmingCharacters(in: .whitespacesAndNewlines)
      let last = prefix.last
      let sentence = trailingPunctuation.first(where: { ".!?".contains($0) })
      if let last, ",;:".contains(last), start > 0, chars[start - 1] == last {
        start -= 1
        replacement = sentence.map(String.init) ?? ""
      } else if let sentence, last == nil || !".!?".contains(last!) {
        replacement = String(sentence)
      }
    }

    return Removal(range: start..<end, replacement: replacement)
  }

  // MARK: - Candidate lookup

  private static func candidateBefore(
    _ index: Int, chars: [Character], protected: [Range<Int>]
  ) -> Candidate? {
    var searchEnd = index
    var skipped = 0
    while skipped < 8 {
      guard let token = previousToken(before: searchEnd, chars: chars, protected: protected)
      else { return nil }
      let text = token.text
      let lower = text.lowercased()

      if isLetterSeparatedSpellingToken(text) {
        if text.count == 1 {
          guard let character = text.first, character.isUppercase else { return nil }
        }
        searchEnd = token.range.lowerBound
        skipped += 1
        continue
      }

      if connectorWords.contains(lower) {
        searchEnd = token.range.lowerBound
        skipped += 1
        continue
      }

      if lower.contains(where: { !$0.isLetter }) { return nil }
      guard text.count >= 2 else { return nil }
      if nonCandidateWords.contains(lower) { return nil }
      return Candidate(text: text, lower: lower)
    }
    return nil
  }

  private static func previousToken(
    before index: Int, chars: [Character], protected: [Range<Int>]
  ) -> (range: Range<Int>, text: String)? {
    var cursor = index
    while cursor > 0 {
      let position = cursor - 1
      if protectedRange(containing: position, in: protected) != nil { return nil }
      let character = chars[position]
      if character.isWhitespace || isPunctuationBeforeSpelling(character) {
        cursor -= 1
        continue
      }
      break
    }
    guard cursor > 0 else { return nil }
    let end = cursor
    var start = cursor
    while start > 0 {
      let position = start - 1
      if protectedRange(containing: position, in: protected) != nil { return nil }
      let character = chars[position]
      if character.isLetter || character.isNumber || character == "_" || isHyphen(character)
        || character == "'" || character == "’"
      {
        start -= 1
      } else {
        break
      }
    }
    guard start < end else { return nil }
    return (start..<end, String(chars[start..<end]))
  }

  private static func isPunctuationBeforeSpelling(_ character: Character) -> Bool {
    ".,;:!?()[]{}\"“”‘’".contains(character)
  }

  // MARK: - Spelling scanner

  private static func isSpellingStartBoundary(_ chars: [Character], at index: Int) -> Bool {
    guard index > 0 else { return true }
    let previous = chars[index - 1]
    if previous.isLetter || previous.isNumber || previous == "_" || previous == "'"
      || previous == "’"
    {
      return false
    }
    if isHyphen(previous) {
      if index >= 2 {
        let before = chars[index - 2]
        if before.isLetter || before.isNumber || before == "_" || before == "'"
          || before == "’"
        {
          return false
        }
      }
      return true
    }
    if previous == "." || previous == "/" || previous == "\\" || previous == "@" {
      return false
    }
    return true
  }

  private static func parseRun(
    _ chars: [Character], at start: Int, protected: [Range<Int>], candidate: Candidate
  ) -> Run? {
    guard let first = parseChunk(chars, at: start) else { return nil }
    var letters = first.letters
    var end = first.end
    var chunkCount = 1
    var hadSeparator = first.hadSeparator
    let count = chars.count

    while true {
      var cursor = end
      while cursor < count, chars[cursor] == " " || chars[cursor] == "\t" {
        cursor += 1
      }
      if cursor < count, chars[cursor] == "," {
        while cursor < count,
          chars[cursor] == "," || chars[cursor] == " " || chars[cursor] == "\t"
        {
          cursor += 1
        }
      }
      guard cursor > end, cursor < count, !isProtected(cursor, in: protected) else { break }
      guard let next = parseChunk(chars, at: cursor) else { break }

      // Once the full spoken name has already been spelled, a lone letter followed by a
      // normal multi-letter word is prose ("... D E V A N S H I think"), not more spelling.
      if !next.hadSeparator, next.letters.count == 1,
        letters.lowercased() == candidate.lower || letters.count >= candidate.lower.count,
        hasWordAfter(chars, from: next.end)
      {
        break
      }

      letters += next.letters
      end = next.end
      chunkCount += 1
      hadSeparator = hadSeparator || next.hadSeparator
    }

    // A spelling run cannot be embedded inside a larger identifier/word token.
    if end < count {
      let next = chars[end]
      if next.isLetter || next.isNumber || next == "_" || next == "'" || next == "’" {
        return nil
      }
    }
    return Run(
      start: start, end: end, letters: letters, chunkCount: chunkCount,
      hadSeparator: hadSeparator)
  }

  private static func parseChunk(_ chars: [Character], at start: Int) -> Chunk? {
    let count = chars.count
    guard start < count, chars[start].isLetter else { return nil }
    let firstNext = start + 1
    if firstNext < count, isTokenContinuation(chars[firstNext]) {
      return nil
    }

    var letters = String(chars[start])
    var cursor = firstNext
    var hadSeparator = false

    while cursor < count, isCompactSeparator(chars[cursor]) {
      let next = cursor + 1
      guard next < count, chars[next].isLetter else { break }
      let afterNext = next + 1
      if afterNext < count, isTokenContinuation(chars[afterNext]) { break }
      letters.append(chars[next])
      hadSeparator = true
      cursor = afterNext
    }

    return Chunk(letters: letters, end: cursor, hadSeparator: hadSeparator)
  }

  private static func hasWordAfter(_ chars: [Character], from index: Int) -> Bool {
    var cursor = index
    let count = chars.count
    while cursor < count, chars[cursor].isWhitespace { cursor += 1 }
    guard cursor < count, chars[cursor].isLetter else { return false }
    var length = 0
    while cursor < count, chars[cursor].isLetter {
      length += 1
      cursor += 1
    }
    return length > 1
  }

  private static func startsWithSpellingChunk(_ turn: String) -> Bool {
    let chars = Array(turn.drop(while: { $0.isWhitespace }))
    var start = 0
    while start < chars.count, isHyphen(chars[start]) || chars[start] == "," {
      start += 1
    }
    guard start < chars.count, let chunk = parseChunk(chars, at: start) else { return false }
    return chunk.end > start
  }

  // MARK: - Protected regions

  private static func protectedRanges(_ chars: [Character]) -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    let count = chars.count
    var index = 0

    while index < count {
      let character = chars[index]
      if character == "\"" {
        let end = closingIndex(of: "\"", after: index, chars: chars)
        ranges.append(index..<end)
        index = end
        continue
      }
      if character == "“" {
        let end = closingIndex(of: "”", after: index, chars: chars)
        ranges.append(index..<end)
        index = end
        continue
      }
      if character == "‘" {
        let end = closingIndex(of: "’", after: index, chars: chars)
        ranges.append(index..<end)
        index = end
        continue
      }
      if character == "'" {
        let previous = index > 0 ? chars[index - 1] : nil
        let isOpening =
          previous == nil || previous!.isWhitespace
          || "([{\"“—–-.,;:!?".contains(previous!)
        if isOpening {
          var cursor = index + 1
          var found = -1
          while cursor < count {
            if chars[cursor] == "'" {
              let after = cursor + 1
              if after >= count || !chars[after].isLetter {
                found = cursor
                break
              }
            }
            cursor += 1
          }
          if found >= 0 {
            ranges.append(index..<(found + 1))
            index = found + 1
          } else {
            ranges.append(index..<count)
            break
          }
          continue
        }
        index += 1
        continue
      }
      if character == "`" {
        if index + 2 < count, chars[index + 1] == "`", chars[index + 2] == "`" {
          var cursor = index + 3
          var found = -1
          while cursor + 2 < count {
            if chars[cursor] == "`", chars[cursor + 1] == "`", chars[cursor + 2] == "`" {
              found = cursor
              break
            }
            cursor += 1
          }
          if found >= 0 {
            ranges.append(index..<(found + 3))
            index = found + 3
          } else {
            ranges.append(index..<count)
            break
          }
          continue
        }
        let end = closingIndex(of: "`", after: index, chars: chars)
        ranges.append(index..<end)
        index = end
        continue
      }
      index += 1
    }

    // Protect identifier/URL tokens as a whole so spelling inside them is never touched.
    var tokenStart = 0
    while tokenStart < count {
      while tokenStart < count, chars[tokenStart].isWhitespace { tokenStart += 1 }
      if tokenStart >= count { break }
      var tokenEnd = tokenStart
      while tokenEnd < count, !chars[tokenEnd].isWhitespace { tokenEnd += 1 }
      let range = tokenStart..<tokenEnd
      if shouldProtectToken(chars, range: range) {
        ranges.append(range)
      }
      tokenStart = tokenEnd
    }

    ranges.sort { $0.lowerBound < $1.lowerBound }
    var merged: [Range<Int>] = []
    for range in ranges {
      if let last = merged.last, range.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        merged.append(range)
      }
    }
    return merged
  }

  private static func shouldProtectToken(_ chars: [Character], range: Range<Int>) -> Bool {
    var start = range.lowerBound
    var end = range.upperBound
    while start < end, trimmedTokenPunctuation.contains(chars[start]) { start += 1 }
    while end > start, trimmedTokenPunctuation.contains(chars[end - 1]) { end -= 1 }
    guard start < end else { return false }
    let core = Array(chars[start..<end])
    let text = String(core)

    if core.contains(where: { identifierCharacters.contains($0) || $0.isNumber }) {
      return true
    }
    if core.contains(".") { return !isLetterSeparatedSpellingToken(text) }
    if core.contains(where: isHyphen) { return !isLetterSeparatedSpellingToken(text) }
    return false
  }

  private static func isLetterSeparatedSpellingToken(_ text: String) -> Bool {
    let chars = Array(text)
    guard !chars.isEmpty else { return false }
    var index = 0
    if isHyphen(chars[0]) || chars[0] == "." {
      index = 1
    }
    guard index < chars.count, chars[index].isLetter else { return false }
    var expectLetter = true
    var letterCount = 0
    while index < chars.count {
      let character = chars[index]
      if expectLetter {
        guard character.isLetter else { return false }
        letterCount += 1
        expectLetter = false
      } else if isHyphen(character) || character == "." {
        if index == chars.count - 1 {
          return letterCount >= 1 && isHyphen(character)
        }
        expectLetter = true
      } else {
        return false
      }
      index += 1
    }
    return letterCount >= 1 && !expectLetter
  }

  private static func closingIndex(
    of close: Character, after opening: Int, chars: [Character]
  ) -> Int {
    var cursor = opening + 1
    while cursor < chars.count {
      if chars[cursor] == close { return cursor + 1 }
      cursor += 1
    }
    return chars.count
  }

  private static func protectedRange(
    containing index: Int, in ranges: [Range<Int>]
  ) -> Range<Int>? {
    for range in ranges {
      if index < range.lowerBound { return nil }
      if index < range.upperBound { return range }
    }
    return nil
  }

  private static func isProtected(_ index: Int, in ranges: [Range<Int>]) -> Bool {
    protectedRange(containing: index, in: ranges) != nil
  }

  // MARK: - Character helpers

  private static func isHyphen(_ character: Character) -> Bool {
    character == "-" || character == "–" || character == "—"
  }

  private static func isCompactSeparator(_ character: Character) -> Bool {
    isHyphen(character) || character == "."
  }

  private static func isTokenContinuation(_ character: Character) -> Bool {
    character.isLetter || character.isNumber || character == "_" || character == "'"
      || character == "’"
  }
}
