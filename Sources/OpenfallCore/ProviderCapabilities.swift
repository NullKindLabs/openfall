import Foundation

/// Optional built-in hints for well-known model families whose provider catalog offers no capability metadata.
/// Unknown families always stay unverified; nothing is inferred from arbitrary model names.
public struct ProviderCapabilityHint: Equatable, Sendable {
  public let supportsImageInput: Bool?
  public let supportsReasoning: Bool?
  public let reasoningEfforts: [String]?

  public init(
    supportsImageInput: Bool? = nil,
    supportsReasoning: Bool? = nil,
    reasoningEfforts: [String]? = nil
  ) {
    self.supportsImageInput = supportsImageInput
    self.supportsReasoning = supportsReasoning
    self.reasoningEfforts = reasoningEfforts
  }
}

public enum ProviderCapabilityHints {
  public static func hint(provider: Provider, modelID: String) -> ProviderCapabilityHint? {
    let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !id.isEmpty else { return nil }
    switch provider {
    case .go, .console, .chatGPT, .openRouter, .customEndpoint,
      .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      return nil

    case .openAI:
      let visionPrefixes = ["gpt-4o", "gpt-4.1", "gpt-5", "chatgpt-4o"]
      let reasoningPrefixes = ["o1", "o3", "o4", "gpt-5"]
      let vision = visionPrefixes.contains { id.hasPrefix($0) }
      let reasoning = reasoningPrefixes.contains { id.hasPrefix($0) }
      guard vision || reasoning else { return nil }
      return ProviderCapabilityHint(
        supportsImageInput: vision ? true : nil,
        supportsReasoning: reasoning ? true : nil,
        reasoningEfforts: reasoning ? ["low", "medium", "high"] : nil
      )

    case .anthropic:
      let legacy = id.contains("claude-1") || id.contains("claude-2") || id.contains("claude-instant")
      let modern = id.contains("claude-") && !legacy
      guard modern else { return nil }
      let reasoningFamilies = [
        "claude-3-7", "claude-3.7", "claude-sonnet-4", "claude-opus-4", "claude-haiku-4",
        "claude-4", "claude-sonnet-5", "claude-opus-5", "claude-haiku-5", "claude-5",
      ]
      let reasoning = reasoningFamilies.contains { id.contains($0) }
      return ProviderCapabilityHint(
        supportsImageInput: true,
        supportsReasoning: reasoning ? true : nil,
        reasoningEfforts: reasoning ? ["low", "medium", "high"] : nil
      )

    case .gemini:
      let known = id.hasPrefix("gemini-1.5") || id.hasPrefix("gemini-2") || id.hasPrefix("gemini-3")
      guard known else { return nil }
      let reasoning =
        id.hasPrefix("gemini-2.5") || id.contains("gemini-2.0-flash-thinking")
        || id.hasPrefix("gemini-3")
      return ProviderCapabilityHint(
        supportsImageInput: true,
        supportsReasoning: reasoning ? true : nil,
        reasoningEfforts: reasoning ? ["low", "medium", "high"] : nil
      )

    case .deepSeek:
      let reasoning = id.hasPrefix("deepseek-reasoner") || id.contains("reasoner")
      guard reasoning else { return nil }
      return ProviderCapabilityHint(
        supportsImageInput: nil,
        supportsReasoning: true,
        reasoningEfforts: ["low", "medium", "high"]
      )

    case .mistral:
      guard id.contains("pixtral") else { return nil }
      return ProviderCapabilityHint(supportsImageInput: true)

    case .groq:
      let vision = id.contains("llama-4-scout") || id.contains("llama-4-maverick")
      let reasoning = id.contains("gpt-oss")
      guard vision || reasoning else { return nil }
      return ProviderCapabilityHint(
        supportsImageInput: vision ? true : nil,
        supportsReasoning: reasoning ? true : nil,
        reasoningEfforts: reasoning ? ["low", "medium", "high"] : nil
      )
    }
  }
}
