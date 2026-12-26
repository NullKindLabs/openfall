import Foundation

/// Production voice-routing helpers kept Foundation-only so offline UI checks compile and exercise
/// the same logic QuickBar uses at runtime (no mirrored test copies).
enum VoiceStableClausePolicy {
  enum Stage {
    case finalRequest
    case earlyPartial
  }

  static func shouldDefer(
    _ raw: String,
    stage: Stage,
    isTaskActive: Bool = false,
    hasPendingVoiceTurnOrSpelling: Bool
  ) -> Bool {
    switch stage {
    case .finalRequest:
      return false
    case .earlyPartial:
      // Speculative mid-speech clauses never steer an active task; the finalized buffered turn
      // routes once, after spoken-name/spelling reconciliation.
      if isTaskActive { return true }
      if hasPendingVoiceTurnOrSpelling { return true }
      return isLoneWordOrSpellingFragment(raw)
    }
  }

  static func isLoneWordOrSpellingFragment(_ raw: String) -> Bool {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    let words = trimmed.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
      .map(String.init)
    guard !words.isEmpty else { return false }
    if words.count == 1 { return true }
    return words.allSatisfy { $0.count == 1 }
  }
}

/// Merges a finalized continuation fragment onto a turn whose spoken name is still waiting for
/// its spelled confirmation. Handles a continuation chunk that starts with a separator ("-A-N-S-H").
enum VoiceSpellingFragmentMerge {
  static func merge(previous: String, next: String) -> String {
    let prior = previous.trimmingCharacters(in: .whitespacesAndNewlines)
    var incoming = next.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prior.isEmpty else { return incoming }
    guard !incoming.isEmpty else { return prior }
    incoming = strippingLeadingContinuationSeparators(incoming)
    guard !incoming.isEmpty else { return prior }
    let priorWords = normalizedWords(prior)
    let incomingWords = normalizedWords(incoming)
    guard !priorWords.isEmpty, !incomingWords.isEmpty else { return prior + " " + incoming }
    if incomingWords.starts(with: priorWords) { return incoming }
    let limit = min(priorWords.count, incomingWords.count)
    var overlap = 0
    for count in stride(from: limit, through: 1, by: -1) {
      if Array(priorWords.suffix(count)) == Array(incomingWords.prefix(count)) {
        if count >= 2 || (incomingWords.first?.count ?? 0) >= 4 {
          overlap = count
          break
        }
      }
    }
    guard overlap > 0 else { return prior + " " + incoming }
    var tail = dropLeadingWords(overlap, from: incoming)
    tail = strippingLeadingContinuationSeparators(tail)
    return tail.isEmpty ? prior : prior + " " + tail
  }

  static func strippingLeadingContinuationSeparators(_ text: String) -> String {
    var value = text
    while let first = value.first,
      first.isWhitespace || first == "-" || first == "–" || first == "—" || first == ","
    {
      value.removeFirst()
    }
    return value
  }

  private static func normalizedWords(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "’", with: "'")
      .split { !$0.isLetter && !$0.isNumber && $0 != "'" }
      .map(String.init)
  }

  private static func dropLeadingWords(_ count: Int, from text: String) -> String {
    guard count > 0 else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var remaining = count
    var index = text.startIndex
    var inWord = false
    while index < text.endIndex && remaining > 0 {
      let ch = text[index]
      let isWordChar = ch.isLetter || ch.isNumber || ch == "'" || ch == "’"
      if isWordChar {
        if !inWord { inWord = true }
      } else if inWord {
        inWord = false
        remaining -= 1
      }
      index = text.index(after: index)
    }
    if inWord && remaining == 1 { return "" }
    while index < text.endIndex && (text[index].isWhitespace || ",;".contains(text[index])) {
      index = text.index(after: index)
    }
    return String(text[index...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// True when submitting a draft should preserve its spoken origin (voice directive append/review
/// path) instead of being reclassified as typed correction input.
enum VoiceSubmissionOrigin {
  static func isSpoken(wasSpoken: Bool, voiceDraftText: String?) -> Bool {
    wasSpoken || voiceDraftText != nil
  }
}
