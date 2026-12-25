import Foundation

// MARK: - Read aloud

struct ReadAloudRequest: Equatable, Sendable {
  let text: String
  let wasTruncated: Bool
  let characterCount: Int
}

/// Normalizes and bounds text read aloud by Windwake's local system speech synthesizer.
enum ReadAloudPolicy {
  static let maxCharacters = 2400

  static func prepare(_ raw: String) -> ReadAloudRequest? {
    let collapsed = VoiceText.collapsedWhitespace(raw)
    guard !collapsed.isEmpty else { return nil }
    let count = collapsed.count
    if count <= maxCharacters {
      return ReadAloudRequest(text: collapsed, wasTruncated: false, characterCount: count)
    }
    let prefix = String(collapsed.prefix(maxCharacters))
    let cut: String
    if let lastSpace = prefix.lastIndex(of: " "),
      prefix.distance(from: prefix.startIndex, to: lastSpace) > maxCharacters / 2
    {
      cut = String(prefix[..<lastSpace])
    } else {
      cut = prefix
    }
    return ReadAloudRequest(text: cut, wasTruncated: true, characterCount: count)
  }
}

// MARK: - Follow-ups

enum ReadTarget: Equatable, Sendable {
  case selection
  case lastAnswer
  case option(Int)
  case literal(String)
}

struct FollowUpContext: Equatable, Sendable {
  var lastRequest: String?
  var lastAnswer: String?
  var lastOptions: [String]
  var lastSelection: String?

  init(
    lastRequest: String? = nil,
    lastAnswer: String? = nil,
    lastOptions: [String] = [],
    lastSelection: String? = nil
  ) {
    self.lastRequest = lastRequest
    self.lastAnswer = lastAnswer
    self.lastOptions = lastOptions
    self.lastSelection = lastSelection
  }
}

enum FollowUpResolution: Equatable, Sendable {
  case request(String)
  case repeatLast(String)
  case read(ReadTarget)
  case selectOption(index: Int, text: String?)
  case none
}

/// Deterministic rules for natural follow-ups: repeats, option choices, read-aloud requests,
/// ellipsis such as "what about Calendar?" after "open Notes", and anaphora such as
/// "summarize that" using the previous answer.
enum FollowUpResolver {
  private static let readAnswerPhrases: Set<String> = [
    "read that", "read it", "read this", "read that out loud", "read it out loud",
    "read this out loud", "read aloud", "read back", "read the answer",
    "read your answer", "read the response", "say that", "say it",
  ]
  private static let readSelectionPhrases: Set<String> = [
    "read selection", "read the selection", "read selected text", "read the selected text",
    "read what is selected", "read what i selected", "read this selection",
    "read out the selection", "read what i have selected",
  ]
  private static let repeatPhrases: Set<String> = [
    "again", "do that again", "do it again", "repeat that", "repeat that again",
    "repeat last", "repeat the last one", "say that again", "once more", "one more time",
  ]
  private static let ordinals: [String: Int] = [
    "first": 1, "1": 1, "one": 1,
    "second": 2, "2": 2, "two": 2,
    "third": 3, "3": 3, "three": 3,
    "fourth": 4, "4": 4, "four": 4,
    "fifth": 5, "5": 5, "five": 5,
    "sixth": 6, "6": 6, "six": 6,
    "seventh": 7, "7": 7, "seven": 7,
    "eighth": 8, "8": 8, "eight": 8,
    "ninth": 9, "9": 9, "nine": 9,
    "tenth": 10, "10": 10, "ten": 10,
    "last": -1,
  ]
  private static let selectionLeads: Set<String> = [
    "choose", "pick", "select", "take", "use", "give", "i", "want", "go", "with",
  ]
  private static let contextLeads: [[String]] = [
    ["what", "about"], ["how", "about"],
  ]
  private static let singleContextLeads: Set<String> = ["and", "also", "then"]
  private static let commandPrefixes: [String] = [
    "search the web for", "search for", "look up", "look for", "open up", "open",
    "launch", "start", "play", "summarize", "summarise", "read", "show me", "show",
    "find", "tell me about", "tell me", "what is", "what s", "who is", "how do i",
    "write", "create", "make",
  ]
  private static let anaphoraVerbs: Set<String> = [
    "summarize", "summarise", "explain", "translate", "rewrite", "simplify",
    "describe", "write", "save", "email", "shorten",
  ]
  private static let references: Set<String> = ["that", "it", "this", "those", "them"]

  static func resolve(_ text: String, context: FollowUpContext) -> FollowUpResolution {
    let tokens = VoiceText.words(in: text)
    guard !tokens.isEmpty else { return .none }
    let phrase = tokens.joined(separator: " ")

    if readSelectionPhrases.contains(phrase) {
      return .read(.selection)
    }
    if readAnswerPhrases.contains(phrase) {
      return .read(.lastAnswer)
    }
    if tokens.first == "read", let index = optionIndex(in: Array(tokens.dropFirst())) {
      return .read(.option(index))
    }
    if repeatPhrases.contains(phrase), let last = context.lastRequest, !last.isEmpty {
      return .repeatLast(last)
    }
    if let index = selectionIndex(in: tokens), !context.lastOptions.isEmpty {
      let optionText =
        index >= 1 && index <= context.lastOptions.count ? context.lastOptions[index - 1] : nil
      return .selectOption(index: index, text: optionText)
    }
    if let lead = contextLeads.first(where: { tokens.starts(with: $0) }) {
      let remainder = tokens.dropFirst(lead.count).joined(separator: " ")
      return .request(composeContextual(remainder, lastRequest: context.lastRequest))
    }
    if let first = tokens.first, singleContextLeads.contains(first), tokens.count > 1 {
      let remainder = tokens.dropFirst().joined(separator: " ")
      return .request(composeContextual(remainder, lastRequest: context.lastRequest))
    }

    let excerpt = VoiceText.excerpt(
      context.lastAnswer ?? context.lastRequest ?? "", limit: 600)
    let shorterPhrases: Set<String> = [
      "shorter", "make it shorter", "make that shorter", "shorten that", "shorten it",
      "shorten this",
    ]
    if shorterPhrases.contains(phrase) {
      guard !excerpt.isEmpty else { return .none }
      return .request("shorten this: \(excerpt)")
    }
    if phrase == "longer" || phrase == "make it longer" || phrase == "make that longer"
    {
      guard !excerpt.isEmpty else { return .none }
      return .request("make this longer: \(excerpt)")
    }
    if let verb = tokens.first, anaphoraVerbs.contains(verb),
      let referenceIndex = tokens.indices.first(where: { references.contains(tokens[$0]) }),
      referenceIndex > 0, !excerpt.isEmpty
    {
      var tail = Array(tokens.dropFirst())
      if let localIndex = tail.firstIndex(where: { references.contains($0) }) {
        tail.remove(at: localIndex)
      }
      let rest = tail.joined(separator: " ")
      let rewritten = rest.isEmpty ? "\(verb): \(excerpt)" : "\(verb) \(rest): \(excerpt)"
      return .request(rewritten)
    }
    return .none
  }

  private static func optionIndex(in tokens: [String]) -> Int? {
    var words = tokens
    if words.first == "the" { words.removeFirst() }
    guard !words.isEmpty else { return nil }
    if words.count == 1, let value = ordinals[words[0]] { return value }
    if words.count == 2 {
      if let value = ordinals[words[0]], ["one", "option", "result", "item", "choice"].contains(words[1])
      {
        return value
      }
      if ["option", "number", "result", "item", "choice"].contains(words[0]),
        let value = ordinals[words[1]]
      {
        return value
      }
    }
    return nil
  }

  private static func selectionIndex(in tokens: [String]) -> Int? {
    var words = tokens
    while let first = words.first, selectionLeads.contains(first) || first == "the" {
      words.removeFirst()
      if words.isEmpty { return nil }
    }
    return optionIndex(in: words)
  }

  private static func composeContextual(_ remainder: String, lastRequest: String?) -> String {
    guard !remainder.isEmpty else { return "" }
    guard let lastRequest, !lastRequest.isEmpty else { return remainder }
    let lower = lastRequest.lowercased()
    for prefix in commandPrefixes {
      if lower.hasPrefix(prefix + " ") || lower == prefix {
        let cleaned = prefix.hasSuffix(" s") ? "what's" : prefix
        return "\(cleaned) \(remainder)"
      }
    }
    return remainder
  }
}

// MARK: - Sensitive fields & dictation

struct DictationFieldContext: Equatable, Sendable {
  var role: String?
  var subrole: String?
  var label: String?
  var placeholder: String?
  var isSecure: Bool
  var appName: String?
  var existingText: String?

  init(
    role: String? = nil,
    subrole: String? = nil,
    label: String? = nil,
    placeholder: String? = nil,
    isSecure: Bool = false,
    appName: String? = nil,
    existingText: String? = nil
  ) {
    self.role = role
    self.subrole = subrole
    self.label = label
    self.placeholder = placeholder
    self.isSecure = isSecure
    self.appName = appName
    self.existingText = existingText
  }
}

enum DictationDecision: Equatable, Sendable {
  case allow
  case deny(String)

  var isAllowed: Bool {
    if case .allow = self { return true }
    return false
  }

  var message: String? {
    if case .deny(let reason) = self { return reason }
    return nil
  }
}

/// Refuses dictation into secure, password-like, payment-like, or restricted fields.
/// Pure rules; VoiceAccessibility supplies the focused-element metadata on macOS.
enum SensitiveFieldGuard {
  static let blockedApps: Set<String> = [
    "terminal", "iterm", "iterm2", "warp", "ghostty", "kitty", "alacritty", "keychain access",
    "passwords", "1password", "bitwarden", "lastpass", "dashlane", "keepassxc", "system settings",
    "openfall", "windwake", "script editor", "automator",
  ]

  static let sensitiveTokenSequences: [[String]] = [
    ["password"], ["passwords"], ["passwd"], ["passcode"], ["pass", "phrase"], ["passphrase"],
    ["pin"], ["pincode"], ["pin", "code"], ["otp"], ["one", "time", "code"],
    ["one", "time", "password"], ["verification", "code"], ["security", "code"],
    ["auth", "code"], ["2fa"], ["mfa"], ["cvv"], ["cvc"], ["cvv2"],
    ["card", "number"], ["credit", "card"], ["debit", "card"], ["card", "details"],
    ["expiry", "date"], ["expiration", "date"], ["ssn"], ["social", "security"],
    ["iban"], ["routing", "number"], ["account", "number"], ["bank", "account"],
    ["api", "key"], ["secret", "key"], ["private", "key"], ["access", "token"],
    ["auth", "token"], ["recovery", "phrase"], ["seed", "phrase"], ["mnemonic"],
    ["security", "answer"], ["security", "question"], ["maiden", "name"],
    ["date", "of", "birth"], ["new", "password"], ["current", "password"],
    ["confirm", "password"], ["repeat", "password"],
  ]

  static func words(from text: String) -> [String] {
    var expanded = ""
    var previous: Character?
    for character in text {
      if let previous, previous.isLowercase, character.isUppercase {
        expanded.append(" ")
      }
      expanded.append(character)
      previous = character
    }
    return expanded.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  static func isSensitiveLabel(_ text: String) -> Bool {
    let tokens = words(from: text)
    guard !tokens.isEmpty else { return false }
    for sequence in sensitiveTokenSequences where sequence.count <= tokens.count {
      if tokens.count >= sequence.count {
        for start in 0...(tokens.count - sequence.count) {
          if Array(tokens[start..<start + sequence.count]) == sequence { return true }
        }
      }
    }
    return false
  }

  static func isTextEntryRole(role: String?, subrole: String?) -> Bool {
    if let subrole = subrole?.lowercased(), subrole.contains("secure") { return false }
    guard let role = role?.lowercased(), !role.isEmpty else { return true }
    let textRoles = [
      "text", "textfield", "textarea", "combobox", "search", "searchfield", "editable",
      "contenteditable",
    ]
    return textRoles.contains { role.contains($0) }
  }

  static func evaluate(_ context: DictationFieldContext?) -> DictationDecision {
    guard let context else {
      return .deny("Focus a text field before dictating.")
    }
    let subrole = context.subrole?.lowercased() ?? ""
    let role = context.role?.lowercased() ?? ""
    if context.isSecure || subrole.contains("secure") || role.contains("secure") {
      return .deny("Dictation is off for password and secure fields.")
    }
    if let appName = context.appName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      !appName.isEmpty, blockedApps.contains(appName)
    {
      return .deny("Dictation is off in password managers, terminals, and restricted apps.")
    }
    if !isTextEntryRole(role: context.role, subrole: context.subrole) {
      return .deny("Focus a text field before dictating.")
    }
    let label = context.label ?? ""
    let placeholder = context.placeholder ?? ""
    if isSensitiveLabel(label) || isSensitiveLabel(placeholder) {
      return .deny("Dictation is off for passwords, codes, and payment fields.")
    }
    return .allow
  }
}

enum DictationFormatter {
  static let maxInsertionCharacters = 2000

  private static let punctuation: [String: String] = [
    "period": ".", "fullstop": ".", "comma": ",", "colon": ":", "semicolon": ";",
    "hyphen": "-", "dash": "-", "ellipsis": "…", "apostrophe": "'", "slash": "/",
    "underscore": "_", "equals": "=", "percent": "%", "star": "*", "hash": "#",
    "hashtag": "#",
  ]
  private static let twoWordPunctuation: [String: String] = [
    "full stop": ".", "question mark": "?", "exclamation mark": "!", "exclamation point": "!",
    "open quote": "\"", "close quote": "\"", "open quotes": "\"", "close quotes": "\"",
    "open parenthesis": "(", "close parenthesis": ")", "open paren": "(", "close paren": ")",
    "at sign": "@",
  ]
  private static let openingSymbols: Set<String> = ["(", "\"", "@", "#", "_"]
  private static let closingAfterWord: Set<String> = [".", ",", "?", "!", ":", ";", "…", "-"]

  /// Turns spoken punctuation commands ("comma", "period", "new paragraph", "open quote") into
  /// punctuation while leaving ordinary words alone. Cap is enforced on the final insertion.
  static func applySpokenPunctuation(_ text: String) -> String {
    let rawTokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard !rawTokens.isEmpty else { return "" }
    var output = ""
    var needsSpaceBeforeNext = false
    var index = 0

    func appendWord(_ word: String) {
      if !output.isEmpty && needsSpaceBeforeNext { output.append(" ") }
      output += word
      needsSpaceBeforeNext = true
    }
    func appendJoined(_ symbol: String) {
      while output.last == " " { output.removeLast() }
      output += symbol
      needsSpaceBeforeNext = closingAfterWord.contains(symbol) || symbol == ")" || symbol == "}"
    }
    func appendOpening(_ symbol: String) {
      if !output.isEmpty && needsSpaceBeforeNext { output.append(" ") }
      output += symbol
      needsSpaceBeforeNext = false
    }
    func appendNewline(_ count: Int) {
      while output.last == " " || output.last == "\n" { output.removeLast() }
      output += String(repeating: "\n", count: count)
      needsSpaceBeforeNext = false
    }

    while index < rawTokens.count {
      let raw = rawTokens[index]
      let lower = raw.lowercased()
      if index + 1 < rawTokens.count {
        let pair = "\(lower) \(rawTokens[index + 1].lowercased())"
        if pair == "new line" {
          appendNewline(1)
          index += 2
          continue
        }
        if pair == "new paragraph" {
          appendNewline(2)
          index += 2
          continue
        }
        if let symbol = twoWordPunctuation[pair] {
          if pair.hasPrefix("open ") {
            appendOpening(symbol)
          } else if pair.hasPrefix("close ") {
            appendJoined(symbol)
          } else if openingSymbols.contains(symbol) {
            appendOpening(symbol)
          } else {
            appendJoined(symbol)
          }
          index += 2
          continue
        }
      }
      if let symbol = punctuation[lower] {
        if openingSymbols.contains(symbol) {
          appendOpening(symbol)
        } else {
          appendJoined(symbol)
        }
      } else {
        appendWord(raw)
      }
      index += 1
    }
    return output
  }

  static func format(_ text: String) -> String {
    let formatted = applySpokenPunctuation(text)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard formatted.count <= maxInsertionCharacters else {
      return String(formatted.prefix(maxInsertionCharacters))
    }
    return formatted
  }

  static func trimmed(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count <= maxInsertionCharacters else {
      return String(trimmed.prefix(maxInsertionCharacters))
    }
    return trimmed
  }

  /// Adds a leading space when the focused field already has text and the dictated insertion does
  /// not start with whitespace or closing punctuation. The caller computes `existingText` with any
  /// current selection already removed.
  static func prepareInsertion(_ dictated: String, into existingText: String? = nil) -> String {
    let insertion = format(dictated)
    guard !insertion.isEmpty else { return "" }
    guard let existing = existingText, !existing.isEmpty else { return insertion }
    guard let last = existing.last else { return insertion }
    if last.isWhitespace { return insertion }
    if let first = insertion.first, ". , ? ! : ; … ) ] }".contains(first) { return insertion }
    return " " + insertion
  }
}

enum DictationPolicy {
  /// Provisional/partial transcripts are display-only and are never inserted into fields.
  static let allowsProvisionalInsertion = false
  /// Explicit activation is required before any microphone capture starts.
  static let requiresExplicitActivation = true
}
