import Foundation
import Observation
import OpenfallCore

/// Local store for custom wake phrases (multiple aliases). Built-in "Hey Windwake" and legacy
/// "Hey Openfall" matching stays in `WakePhrase`; these aliases are checked first.
@MainActor @Observable final class WakeAliasStore {
  static let shared = WakeAliasStore()
  static let defaultsKey = "windwake.speech.wakeAliases"

  private(set) var aliases: [WakePhraseAlias] = []
  private(set) var notice: String?

  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    load()
  }

  var enabledAliases: [String] {
    aliases.filter(\.isEnabled).map(\.phrase)
  }

  private func load() {
    guard let data = defaults.data(forKey: Self.defaultsKey),
      let decoded = try? JSONDecoder().decode([WakePhraseAlias].self, from: data)
    else {
      aliases = []
      return
    }
    var seen = Set<String>()
    var cleaned: [WakePhraseAlias] = []
    for alias in decoded {
      guard cleaned.count < WakePhraseRules.maxAliases,
        let normalized = WakePhraseRules.normalizedPhrase(alias.phrase),
        let key = Self.key(for: normalized), !seen.contains(key),
        !WakePhraseRules.isBuiltInAlias(normalized)
      else { continue }
      seen.insert(key)
      cleaned.append(
        WakePhraseAlias(id: alias.id, phrase: normalized, isEnabled: alias.isEnabled))
    }
    aliases = cleaned
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(aliases) else { return }
    defaults.set(data, forKey: Self.defaultsKey)
  }

  private static func key(for phrase: String) -> String? {
    guard let normalized = WakePhraseRules.normalizedPhrase(phrase) else { return nil }
    let words = normalized.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    guard !words.isEmpty else { return nil }
    // Normalize away an optional leading greeting so "computer" and "Hey computer" collide.
    let greetings: Set<String> = ["hey", "hi", "okay", "ok", "hello", "a"]
    let core = greetings.contains(words[0]) && words.count > 1 ? Array(words.dropFirst()) : words
    return core.joined(separator: " ")
  }

  @discardableResult
  func add(_ raw: String) -> Bool {
    guard let normalized = WakePhraseRules.normalizedPhrase(raw) else {
      notice = "Use 2–40 letters or numbers (up to 5 words); only spaces, hyphens, or apostrophes."
      return false
    }
    if WakePhraseRules.isBuiltInAlias(normalized) {
      notice = "Windwake and Openfall wake phrases are already built in."
      return false
    }
    guard let candidateKey = Self.key(for: normalized) else { return false }
    if aliases.contains(where: { Self.key(for: $0.phrase) == candidateKey }) {
      notice = "That wake phrase is already in the list."
      return false
    }
    guard aliases.count < WakePhraseRules.maxAliases else {
      notice = "You can add up to \(WakePhraseRules.maxAliases) wake phrases."
      return false
    }
    aliases.append(WakePhraseAlias(phrase: normalized))
    notice = nil
    persist()
    return true
  }

  func remove(id: UUID) {
    aliases.removeAll { $0.id == id }
    notice = nil
    persist()
  }

  func setEnabled(id: UUID, isEnabled: Bool) {
    guard let index = aliases.firstIndex(where: { $0.id == id }) else { return }
    aliases[index].isEnabled = isEnabled
    persist()
  }

  func removeAll() {
    aliases = []
    notice = nil
    persist()
  }

  /// Matches custom aliases first, then built-in wake phrases.
  func command(in text: String) -> String? {
    WakePhrase.command(in: text, customAliases: enabledAliases)
  }
}

/// Small persistent UI preferences shared by Voice settings and the voice controllers.
@MainActor @Observable final class VoicePreferencesStore {
  static let shared = VoicePreferencesStore()
  static let inputModeKey = "windwake.voice.inputMode"

  var inputMode: VoiceInputMode {
    didSet { save() }
  }

  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let raw = defaults.string(forKey: Self.inputModeKey),
      let mode = VoiceInputMode(rawValue: raw)
    {
      self.inputMode = mode
    } else {
      self.inputMode = .pushToTalk
    }
  }

  private func save() {
    defaults.set(inputMode.rawValue, forKey: Self.inputModeKey)
  }

  func apply(to voice: VoiceSession, speech: LocalSpeechService? = nil) {
    voice.inputMode = inputMode
    if let speech {
      voice.language = speech.language
    }
  }
}
