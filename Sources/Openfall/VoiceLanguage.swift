import Foundation

/// User-facing spoken-language choice mapped to Afterquill/whisper-cli language codes.
/// Hinglish is code-switched Hindi + English; it uses the multilingual auto-detect path and
/// lets the local worker keep whichever script it heard (Devanagari or Latin).
enum SpeechLanguageOption: String, CaseIterable, Codable, Equatable, Sendable {
  case auto
  case english = "en"
  case hindi = "hi"
  case hinglish
  case bengali = "bn"
  case tamil = "ta"
  case telugu = "te"
  case marathi = "mr"
  case spanish = "es"
  case french = "fr"
  case german = "de"
  case japanese = "ja"
  case chinese = "zh"

  var whisperCode: String {
    switch self {
    case .hinglish: "auto"
    default: rawValue
    }
  }

  var displayName: String {
    switch self {
    case .auto: "Auto-detect"
    case .english: "English"
    case .hindi: "Hindi"
    case .hinglish: "Hinglish (Hindi + English)"
    case .bengali: "Bengali"
    case .tamil: "Tamil"
    case .telugu: "Telugu"
    case .marathi: "Marathi"
    case .spanish: "Spanish"
    case .french: "French"
    case .german: "German"
    case .japanese: "Japanese"
    case .chinese: "Chinese"
    }
  }

  var detail: String {
    switch self {
    case .auto: "Uses the multilingual model to detect the language on this Mac."
    case .hinglish:
      "Hindi-English code-switching. Uses multilingual auto-detect and normalizes common Hinglish command verbs locally; dictation keeps the words as heard."
    case .hindi: "Hindi, including Devanagari and common English loanwords."
    default: "Sent to the local Afterquill worker as \(whisperCode). Audio stays on this Mac."
    }
  }

  var isCodeSwitched: Bool { self == .hinglish }

  /// Best local system voice language for spoken responses, if one is known.
  var speechVoiceLanguage: String? {
    switch self {
    case .auto: nil
    case .english: "en-US"
    case .hindi: "hi-IN"
    case .hinglish: "hi-IN"
    case .bengali: "bn-IN"
    case .tamil: "ta-IN"
    case .telugu: "te-IN"
    case .marathi: "mr-IN"
    case .spanish: "es-ES"
    case .french: "fr-FR"
    case .german: "de-DE"
    case .japanese: "ja-JP"
    case .chinese: "zh-CN"
    }
  }

  static func resolve(_ raw: String) -> SpeechLanguageOption {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "_", with: "-")
    if trimmed.isEmpty || trimmed == "auto" { return .auto }
    if ["hinglish", "hi-en", "hien", "en-hi", "en-hinglish", "hindi-english", "english-hindi"]
      .contains(trimmed)
    {
      return .hinglish
    }
    if let exact = SpeechLanguageOption(rawValue: trimmed) { return exact }
    let base = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
    return SpeechLanguageOption(rawValue: base) ?? .auto
  }

  /// Language code that is safe to pass to `hewn transcribe --lang`. Known options map to their
  /// whisper code (Hinglish -> auto); safe unknown ISO-style codes pass through; everything else
  /// falls back to auto.
  static func whisperCode(for raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "_", with: "-")
    if ["hinglish", "hi-en", "hien", "en-hi", "en-hinglish", "hindi-english", "english-hindi"]
      .contains(trimmed)
    {
      return "auto"
    }
    if let exact = SpeechLanguageOption(rawValue: trimmed) { return exact.whisperCode }
    let base = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
    if let known = SpeechLanguageOption(rawValue: base) { return known.whisperCode }
    let candidate = trimmed
    guard !candidate.isEmpty, candidate.count <= 16, candidate != "auto",
      candidate.utf8.allSatisfy({
        ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45
      })
    else {
      return "auto"
    }
    return candidate
  }

  /// Persisted user setting. Keeps "hinglish" so the choice survives; other values normalize.
  static func normalizedSetting(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      .replacingOccurrences(of: "_", with: "-")
    if ["hinglish", "hi-en", "hien", "en-hi", "en-hinglish", "hindi-english", "english-hindi"]
      .contains(trimmed)
    {
      return SpeechLanguageOption.hinglish.rawValue
    }
    let resolved = resolve(trimmed)
    if resolved != .auto { return resolved.rawValue }
    let code = whisperCode(for: trimmed)
    return code
  }
}

enum SpeechScript: String, Equatable, Sendable {
  case latin
  case devanagari
  case mixed
  case other
}

/// Hinglish helpers. Command normalization is applied only to final command-mode transcripts,
/// never to dictation text and never to provisional transcripts.
enum Hinglish {
  static func script(of text: String) -> SpeechScript {
    var sawLatin = false
    var sawDevanagari = false
    var sawOther = false
    for scalar in text.unicodeScalars {
      if scalar.value >= 0x0900 && scalar.value <= 0x097F {
        sawDevanagari = true
      } else if (scalar.value >= 65 && scalar.value <= 90)
        || (scalar.value >= 97 && scalar.value <= 122)
      {
        sawLatin = true
      } else if CharacterSet.letters.contains(scalar) {
        sawOther = true
      }
    }
    if sawLatin && sawDevanagari { return .mixed }
    if sawDevanagari { return .devanagari }
    if sawLatin { return .latin }
    if sawOther { return .other }
    return .other
  }

  /// Common Hinglish/Hindi command phrasings, mapped locally so the deterministic router can
  /// understand them. Unknown or dictation text is returned untouched.
  static func normalizeCommand(_ text: String) -> String {
    let tokens = VoiceText.tokens(in: text)
    guard !tokens.isEmpty else { return text }
    let lowers = tokens.map(\.lower)
    for (phrase, translation) in leadingVerbs where lowers.count >= phrase.count {
      if Array(lowers.prefix(phrase.count)) == phrase {
        if lowers.count == phrase.count { return translation }
        let remainderStart = tokens[phrase.count].range.lowerBound
        let remainder = String(text[remainderStart...])
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? translation : "\(translation) \(remainder)"
      }
    }
    for (phrase, translation) in trailingVerbs where lowers.count >= phrase.count {
      if Array(lowers.suffix(phrase.count)) == phrase {
        if lowers.count == phrase.count { return translation }
        let remainderEnd = tokens[tokens.count - phrase.count].range.lowerBound
        let remainder = String(text[..<remainderEnd])
          .trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? translation : "\(translation) \(remainder)"
      }
    }
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static let leadingVerbs: [([String], String)] = [
    (["search", "karo"], "search for"),
    (["khol", "do"], "open"),
    (["kholo"], "open"),
    (["band", "karo"], "close"),
    (["dhoondo"], "search for"),
    (["dhundo"], "search for"),
    (["khojo"], "search for"),
    (["batao"], "tell me about"),
    (["bata", "do"], "tell me about"),
    (["sunao"], "read"),
    (["padho"], "read"),
    (["likho"], "write"),
    (["likh", "do"], "write"),
    (["chalao"], "play"),
    (["dikhao"], "show"),
    (["खोलो"], "open"),
    (["खोल", "दो"], "open"),
    (["बंद", "करो"], "close"),
    (["खोजो"], "search for"),
    (["ढूंढो"], "search for"),
    (["बताओ"], "tell me about"),
    (["सुनाओ"], "read"),
    (["पढ़ो"], "read"),
    (["लिखो"], "write"),
    (["चलाओ"], "play"),
    (["दिखाओ"], "show"),
  ]

  private static let trailingVerbs: [([String], String)] = [
    (["search", "karo"], "search for"),
    (["khol", "do"], "open"),
    (["kholo"], "open"),
    (["band", "karo"], "close"),
    (["dhoondo"], "search for"),
    (["dhundo"], "search for"),
    (["khojo"], "search for"),
    (["batao"], "tell me about"),
    (["bata", "do"], "tell me about"),
    (["sunao"], "read"),
    (["padho"], "read"),
    (["likho"], "write"),
    (["likh", "do"], "write"),
    (["chalao"], "play"),
    (["dikhao"], "show"),
    (["खोलो"], "open"),
    (["खोल", "दो"], "open"),
    (["बंद", "करो"], "close"),
    (["खोजो"], "search for"),
    (["ढूंढो"], "search for"),
    (["बताओ"], "tell me about"),
    (["सुनाओ"], "read"),
    (["पढ़ो"], "read"),
    (["लिखो"], "write"),
    (["चलाओ"], "play"),
    (["दिखाओ"], "show"),
  ]
}
