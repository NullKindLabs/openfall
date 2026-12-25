import Foundation

/// Decision returned at the text transcription boundary, before any action runs.
public enum InputDecision: Equatable, Sendable {
  case ignore
  case draft(String)
  case preview(String)
  case stop
  case blocked(String)
}

/// Accepts raw transcript text from a future speech-to-text source.
/// It performs no microphone access, I/O, or command execution.
public struct CommandIntake: Sendable {
  private static let maxInputLength = 1000
  private static let maxRememberedIDs = 128

  private static let stopPhrases: Set<String> = [
    "stop",
    "stop windwake",
    "stop wind wake",
    "stop openfall",
    "stop open fall",
    "windwake stop",
    "wind wake stop",
    "openfall stop",
    "open fall stop",
    "cancel",
    "never mind",
    "cancel that",
  ]

  private static let approvalPhrases: Set<String> = [
    "yes",
    "approve",
    "approve and run once",
    "run remaining steps",
    "confirm",
    "send",
    "go ahead",
  ]

  private static let bidiControls: Set<UInt32> = [
    0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067,
    0x2068, 0x2069,
  ]

  private var consumedIDs: Set<UUID> = []
  private var consumedOrder: [UUID] = []
  private var activeDraftID: UUID?

  public init() {}

  public mutating func receive(
    _ text: String, id: UUID, isFinal: Bool, busy: Bool
  ) -> InputDecision {
    // A terminal event has already claimed this id; drop repeats and late drafts.
    if consumedIDs.contains(id) {
      return .ignore
    }

    // Partial transcripts are display-only drafts and never trigger actions.
    guard isFinal else {
      // Busy drafts are ignored by the UI and do not replace the active draft.
      if busy {
        return .draft(text)
      }
      if let previous = activeDraftID, previous != id {
        consume(previous)
      }
      activeDraftID = id
      return .draft(text)
    }

    // A terminal event from another id invalidates the active draft.
    if let previous = activeDraftID {
      if previous != id {
        consume(previous)
      }
      activeDraftID = nil
    }

    consume(id)

    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return .ignore
    }

    if text.count > Self.maxInputLength {
      return .blocked("Text input must be 1000 characters or fewer.")
    }

    for scalar in text.unicodeScalars {
      if CharacterSet.newlines.contains(scalar)
        || CharacterSet.controlCharacters.contains(scalar)
        || Self.bidiControls.contains(scalar.value)
      {
        return .blocked(
          "Text input cannot contain line breaks, control characters, or bidirectional formatting.")
      }
    }

    let phrase = Self.canonicalPhrase(text)

    // Stop phrases work even while busy.
    if Self.stopPhrases.contains(phrase) {
      return .stop
    }

    if busy {
      return .ignore
    }

    // Voice approvals are never treated as consent.
    if Self.approvalPhrases.contains(phrase) {
      return .blocked("Approve actions directly in Windwake; voice approval is not accepted.")
    }

    return .preview(CommandLanguage.normalize(text))
  }

  private mutating func consume(_ id: UUID) {
    guard consumedIDs.insert(id).inserted else { return }
    consumedOrder.append(id)
    if consumedOrder.count > Self.maxRememberedIDs {
      let evicted = consumedOrder.removeFirst()
      consumedIDs.remove(evicted)
    }
  }

  /// Lowercases, collapses whitespace, drops edge "please" and edge punctuation.
  private static func canonicalPhrase(_ text: String) -> String {
    var tokens: [String] = []
    for rawToken in text.lowercased().split(whereSeparator: { $0.isWhitespace }) {
      var token = String(rawToken)
      while let first = token.first, first.isPunctuation || first.isSymbol {
        token.removeFirst()
      }
      while let last = token.last, last.isPunctuation || last.isSymbol {
        token.removeLast()
      }
      if !token.isEmpty {
        tokens.append(token)
      }
    }
    while tokens.first == "please" {
      tokens.removeFirst()
    }
    while tokens.last == "please" {
      tokens.removeLast()
    }
    return tokens.joined(separator: " ")
  }
}
