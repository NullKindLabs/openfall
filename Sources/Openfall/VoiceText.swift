import Foundation

/// Shared lightweight tokenizing for voice language/follow-up logic. No regex literals so the
/// offline contracts stay simple and balanced across every supported macOS SDK.
struct VoiceToken: Equatable {
  let word: String
  let lower: String
  let range: Range<String.Index>
}

enum VoiceText {
  static func tokens(in text: String) -> [VoiceToken] {
    var result: [VoiceToken] = []
    var index = text.startIndex
    while index < text.endIndex {
      let character = text[index]
      if character.isLetter || character.isNumber {
        let start = index
        var word = String(character)
        index = text.index(after: index)
        while index < text.endIndex {
          let next = text[index]
          guard next.isLetter || next.isNumber else { break }
          word.append(next)
          index = text.index(after: index)
        }
        result.append(VoiceToken(word: word, lower: word.lowercased(), range: start..<index))
      } else {
        index = text.index(after: index)
      }
    }
    return result
  }

  static func words(in text: String) -> [String] {
    tokens(in: text).map(\.lower)
  }

  static func normalizedPhrase(_ text: String) -> String {
    words(in: text).joined(separator: " ")
  }

  static func collapsedWhitespace(_ text: String) -> String {
    text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
  }

  static func excerpt(_ text: String, limit: Int) -> String {
    let collapsed = collapsedWhitespace(text)
    guard collapsed.count > limit else { return collapsed }
    return String(collapsed.prefix(limit))
  }
}
