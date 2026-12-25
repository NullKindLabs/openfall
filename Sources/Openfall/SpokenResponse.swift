import AVFoundation
import Foundation

/// Local-only, interruptible spoken responses using the system speech synthesizer.
/// Never sends text or audio over the network. Every new `speak` or `stop` interrupts the current
/// utterance immediately, and `VoiceFeedbackGuard` tells microphone listeners to ignore input
/// while speaking and during the short echo tail afterwards.
@MainActor final class SpokenResponse: NSObject, AVSpeechSynthesizerDelegate {
  /// One local synthesizer for the app so any new response or interrupt stops the previous one.
  static let shared = SpokenResponse()

  private let synthesizer = AVSpeechSynthesizer()
  private(set) var isSpeaking = false
  private(set) var currentText = ""
  /// BCP-47 language for the next utterance, e.g. "en-US" or "hi-IN".
  var languageCode = "en-US"
  var rate: Float = 0.5
  var onSpeakingChanged: (@MainActor (Bool) -> Void)?
  var onFinished: (@MainActor (String) -> Void)?

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  /// Speaks `text`, interrupting any current response. Returns false for empty text.
  @discardableResult
  func speak(_ text: String, language: String? = nil) -> Bool {
    guard let request = ReadAloudPolicy.prepare(text) else { return false }
    if isSpeaking || synthesizer.isSpeaking {
      stop()
    }
    let utterance = AVSpeechUtterance(string: request.text)
    let requestedLanguage = language ?? languageCode
    utterance.voice = AVSpeechSynthesisVoice(language: Self.resolveVoiceLanguage(requestedLanguage))
    utterance.rate = min(
      AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
    utterance.volume = 1
    currentText = request.text
    isSpeaking = true
    VoiceFeedbackGuard.shared.responseStarted()
    onSpeakingChanged?(true)
    synthesizer.speak(utterance)
    return true
  }

  /// Reads a selected text fragment with the same bounds and interruption behavior as `speak`.
  @discardableResult
  func readSelection(_ selectedText: String?) -> Bool {
    guard let selectedText, let request = ReadAloudPolicy.prepare(selectedText) else {
      return false
    }
    return speak(request.text)
  }

  /// Stops immediately (barge-in). Safe to call when nothing is speaking.
  func stop() {
    guard isSpeaking || synthesizer.isSpeaking else { return }
    synthesizer.stopSpeaking(at: .immediate)
    finishCurrent()
  }

  func interrupt() {
    stop()
  }

  private func finishCurrent() {
    guard isSpeaking else { return }
    let spoken = currentText
    isSpeaking = false
    currentText = ""
    VoiceFeedbackGuard.shared.responseEnded()
    onSpeakingChanged?(false)
    onFinished?(spoken)
  }

  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance
  ) {
    let spoken = utterance.speechString
    Task { @MainActor [weak self] in
      guard let self, self.isSpeaking, self.currentText == spoken else { return }
      self.finishCurrent()
    }
  }

  private static func resolveVoiceLanguage(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, AVSpeechSynthesisVoice(language: trimmed) != nil {
      return trimmed
    }
    let option = SpeechLanguageOption.resolve(trimmed)
    if let preferred = option.speechVoiceLanguage,
      AVSpeechSynthesisVoice(language: preferred) != nil
    {
      return preferred
    }
    return option.speechVoiceLanguage ?? "en-US"
  }
}
