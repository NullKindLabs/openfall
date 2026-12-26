import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Provider response text with normalized token accounting.
public struct ProviderInferenceResult: Equatable, Sendable {
  public let text: String
  public let usage: ProviderTokenUsage
  public let provider: Provider

  public init(text: String, usage: ProviderTokenUsage, provider: Provider) {
    self.text = text
    self.usage = usage
    self.provider = provider
  }

  public var tokens: Int { usage.totalTokens }
}

/// Strips a single surrounding Markdown code fence when the entire model response is fenced JSON.
/// The extracted text still goes through the same strict action/sequence validation.
public enum ProviderJSONExtractor {
  public static func normalizedContent(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("```") else { return trimmed }
    let lines = trimmed.components(separatedBy: .newlines)
    guard lines.count >= 3, lines[0].hasPrefix("```"), lines[lines.count - 1] == "```" else {
      return trimmed
    }
    let inner = lines.dropFirst().dropLast().joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard inner.hasPrefix("{"), inner.hasSuffix("}") else { return trimmed }
    return inner
  }
}

/// Request builder for OpenAI-compatible Chat Completions providers (OpenRouter, Groq, Mistral, DeepSeek,
/// custom endpoints, Ollama, LM Studio, llama.cpp, MLX, and local OpenAI-compatible servers).
public enum OpenAICompatibleRequestBuilder {
  public static func request(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    sessionID: UUID,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096
  ) throws -> URLRequest {
    guard selection.provider.api == .openAIChatCompletions,
      !selection.provider.isOpenCode,
      selection.model.transport == .chatCompletions
    else {
      throw Problem("Chat Completions requests require an OpenAI-compatible model selection.")
    }
    let url = try ProviderEndpointResolver.inferenceURL(for: selection)
    guard ProviderEndpointResolver.validateInferenceEndpoint(url, account: selection.account) else {
      throw CatalogError.untrustedEndpoint("Inference endpoint is outside the trusted provider origin.")
    }
    let token: String?
    if selection.provider.requiresAPIKey {
      token = try credential.bearerToken()
    } else {
      token = credential.optionalBearerToken
    }
    var req = URLRequest(url: url, timeoutInterval: 60)
    req.httpMethod = "POST"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token {
      req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    }
    req.httpBody = try body(
      model: selection.model,
      instructions: instructions,
      user: user,
      preferredReasoning: preferredReasoning,
      maxTokens: maxTokens
    )
    return req
  }

  public static func body(
    model: ModelDescriptor,
    instructions: String,
    user: String,
    preferredReasoning: String,
    maxTokens: Int
  ) throws -> Data {
    var payload: [String: Any] = [
      "model": model.id,
      "messages": [
        ["role": "system", "content": instructions],
        ["role": "user", "content": user],
      ],
    ]
    if let effort = model.capabilities.supportedReasoningEffort(preferred: preferredReasoning) {
      switch model.provider.reasoningStyle {
      case .openAIEffort:
        payload["reasoning_effort"] = effort
      case .openRouterObject:
        payload["reasoning"] = ["effort": effort]
      case .none:
        break
      }
    }
    let limit = model.capabilities.clampedTokenLimit(maxTokens)
    switch model.capabilities.tokenLimitParameter {
    case .maxCompletionTokens:
      payload["max_completion_tokens"] = limit
    case .maxTokens, .maxOutputTokens:
      payload["max_tokens"] = limit
    }
    return try JSONSerialization.data(withJSONObject: payload)
  }

  public static func parseResponse(data: Data, provider: Provider) throws -> ProviderInferenceResult {
    let raw: Any
    do {
      raw = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw Problem("The provider returned an unreadable response.")
    }
    guard let root = raw as? [String: Any] else {
      throw Problem("The provider returned an unexpected response shape.")
    }
    guard let choices = root["choices"] as? [[String: Any]],
      let first = choices.first,
      let message = first["message"] as? [String: Any]
    else {
      throw Problem("Empty response.")
    }
    if let refusal = message["refusal"] as? String, !refusal.isEmpty {
      throw Problem("The model refused this request. Nothing was executed.")
    }
    let text: String?
    if let string = message["content"] as? String {
      text = string
    } else if let parts = message["content"] as? [[String: Any]] {
      let joined = parts.compactMap { part -> String? in
        guard let type = part["type"] as? String else { return part["text"] as? String }
        guard type == "text" || type == "output_text" else { return nil }
        return part["text"] as? String
      }.joined()
      text = joined.isEmpty ? nil : joined
    } else {
      text = nil
    }
    guard let content = text else { throw Problem("Empty response.") }
    let usage = parseUsage(root["usage"])
    return ProviderInferenceResult(text: content, usage: usage, provider: provider)
  }

  static func parseUsage(_ raw: Any?) -> ProviderTokenUsage {
    guard let usage = raw as? [String: Any] else {
      return ProviderTokenUsage(totalTokens: 0)
    }
    let prompt = intValue(usage["prompt_tokens"] ?? usage["input_tokens"])
    let completion = intValue(usage["completion_tokens"] ?? usage["output_tokens"])
    let total = intValue(usage["total_tokens"])
    return ProviderTokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      totalTokens: total ?? ((prompt ?? 0) + (completion ?? 0))
    )
  }

  static func intValue(_ value: Any?) -> Int? {
    if let int = value as? Int { return max(0, int) }
    if let double = value as? Double, double.isFinite, double >= 0 {
      return Int(double)
    }
    if let number = value as? NSNumber {
      let double = number.doubleValue
      if double.isFinite, double >= 0 { return Int(double) }
    }
    return nil
  }
}

public enum OpenAICompatibleClient {
  public static func complete(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    sessionID: UUID,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> ProviderInferenceResult {
    let request = try OpenAICompatibleRequestBuilder.request(
      instructions: instructions,
      user: user,
      credential: credential,
      selection: selection,
      sessionID: sessionID,
      preferredReasoning: preferredReasoning,
      maxTokens: maxTokens
    )
    let secrets: [String] = credential.optionalBearerToken.map { [$0] } ?? []
    try Task.checkCancellation()
    let (data, http) = try await transport.data(for: request)
    try Task.checkCancellation()
    guard http.statusCode == 200 else {
      throw ProviderHTTPErrorClassifier.error(
        statusCode: http.statusCode,
        data: data,
        provider: selection.provider,
        modelID: selection.modelID,
        secrets: secrets
      )
    }
    return try OpenAICompatibleRequestBuilder.parseResponse(data: data, provider: selection.provider)
  }
}

 public enum AnthropicMessagesRequestBuilder {
  public static let apiVersion = "2023-06-01"

  public static func request(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096
  ) throws -> URLRequest {
    guard selection.provider == .anthropic, selection.model.transport == .chatCompletions else {
      throw Problem("Anthropic Messages requests require an Anthropic model selection.")
    }
    let url = try ProviderEndpointResolver.inferenceURL(for: selection)
    guard ProviderEndpointResolver.validateInferenceEndpoint(url, account: selection.account) else {
      throw CatalogError.untrustedEndpoint("Anthropic inference endpoint is outside the trusted origin.")
    }
    let token = try credential.bearerToken()
    var req = URLRequest(url: url, timeoutInterval: 60)
    req.httpMethod = "POST"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue(token, forHTTPHeaderField: "x-api-key")
    req.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")

    let limit = max(1, selection.model.capabilities.clampedTokenLimit(maxTokens))
    var payload: [String: Any] = [
      "model": selection.modelID,
      "max_tokens": limit,
      "system": instructions,
      "messages": [
        ["role": "user", "content": user]
      ],
    ]
    if let effort = selection.model.capabilities.supportedReasoningEffort(preferred: preferredReasoning) {
      let wanted: Int
      switch effort.lowercased() {
      case "low": wanted = 1024
      case "medium": wanted = 2048
      case "high": wanted = 4096
      case "max": wanted = 8192
      default: wanted = 0
      }
      let budget = min(wanted, limit - 1024)
      if budget >= 1024 {
        payload["thinking"] = ["type": "enabled", "budget_tokens": budget]
      }
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    return req
  }

  public static func parseResponse(
    data: Data,
    provider: Provider = .anthropic
  ) throws -> ProviderInferenceResult {
    let raw: Any
    do {
      raw = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw Problem("The provider returned an unreadable response.")
    }
    guard let root = raw as? [String: Any] else {
      throw Problem("The provider returned an unexpected response shape.")
    }
    if let stop = root["stop_reason"] as? String, stop == "refusal" {
      throw Problem("The model refused this request. Nothing was executed.")
    }
    guard let blocks = root["content"] as? [[String: Any]] else {
      throw Problem("Empty response.")
    }
    var chunks: [String] = []
    for block in blocks {
      if let type = block["type"] as? String, type != "text" { continue }
      if let text = block["text"] as? String {
        chunks.append(text)
      }
    }
    let text = chunks.joined()
    guard !text.isEmpty else { throw Problem("Empty response.") }
    let usage = root["usage"] as? [String: Any]
    let input = OpenAICompatibleRequestBuilder.intValue(usage?["input_tokens"])
    let output = OpenAICompatibleRequestBuilder.intValue(usage?["output_tokens"])
    let tokenUsage = ProviderTokenUsage(
      promptTokens: input,
      completionTokens: output,
      totalTokens: (input ?? 0) + (output ?? 0)
    )
    return ProviderInferenceResult(text: text, usage: tokenUsage, provider: provider)
  }
}

public enum AnthropicMessagesClient {
  public static func complete(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    sessionID: UUID,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> ProviderInferenceResult {
    let request = try AnthropicMessagesRequestBuilder.request(
      instructions: instructions,
      user: user,
      credential: credential,
      selection: selection,
      preferredReasoning: preferredReasoning,
      maxTokens: maxTokens
    )
    let token = try credential.bearerToken()
    try Task.checkCancellation()
    let (data, http) = try await transport.data(for: request)
    try Task.checkCancellation()
    guard http.statusCode == 200 else {
      throw ProviderHTTPErrorClassifier.error(
        statusCode: http.statusCode,
        data: data,
        provider: .anthropic,
        modelID: selection.modelID,
        secrets: [token]
      )
    }
    return try AnthropicMessagesRequestBuilder.parseResponse(data: data, provider: .anthropic)
  }
}

public enum GeminiRequestBuilder {
  public static func request(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096
  ) throws -> URLRequest {
    guard selection.provider == .gemini, selection.model.transport == .chatCompletions else {
      throw Problem("Gemini requests require a Gemini model selection.")
    }
    let url = try ProviderEndpointResolver.inferenceURL(for: selection)
    guard ProviderEndpointResolver.validateInferenceEndpoint(url, account: selection.account) else {
      throw CatalogError.untrustedEndpoint("Gemini endpoint is outside the trusted origin.")
    }
    let token = try credential.bearerToken()
    var req = URLRequest(url: url, timeoutInterval: 60)
    req.httpMethod = "POST"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue(token, forHTTPHeaderField: "x-goog-api-key")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")

    let limit = max(1, selection.model.capabilities.clampedTokenLimit(maxTokens))
    var generationConfig: [String: Any] = ["maxOutputTokens": limit]
    if let effort = selection.model.capabilities.supportedReasoningEffort(preferred: preferredReasoning) {
      let budget: Int
      switch effort.lowercased() {
      case "none": budget = 0
      case "minimal": budget = 512
      case "low": budget = 1024
      case "medium": budget = 4096
      case "high": budget = 8192
      case "max": budget = 16384
      default: budget = 0
      }
      generationConfig["thinkingConfig"] = ["thinkingBudget": budget]
    }
    let payload: [String: Any] = [
      "systemInstruction": ["parts": [["text": instructions]]],
      "contents": [
        ["role": "user", "parts": [["text": user]]]
      ],
      "generationConfig": generationConfig,
    ]
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    return req
  }

  public static func parseResponse(
    data: Data,
    provider: Provider = .gemini
  ) throws -> ProviderInferenceResult {
    let raw: Any
    do {
      raw = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw Problem("The provider returned an unreadable response.")
    }
    guard let root = raw as? [String: Any] else {
      throw Problem("The provider returned an unexpected response shape.")
    }
    if let feedback = root["promptFeedback"] as? [String: Any],
      let reason = feedback["blockReason"] as? String, !reason.isEmpty
    {
      throw Problem("The model refused this request (\(reason)). Nothing was executed.")
    }
    guard let candidates = root["candidates"] as? [[String: Any]],
      let first = candidates.first
    else {
      throw Problem("Empty response.")
    }
    if let finish = first["finishReason"] as? String {
      let blocking: Set<String> = [
        "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII",
      ]
      if blocking.contains(finish) {
        throw Problem("The model refused this request. Nothing was executed.")
      }
    }
    var chunks: [String] = []
    if let content = first["content"] as? [String: Any],
      let parts = content["parts"] as? [[String: Any]]
    {
      for part in parts {
        if part["thought"] as? Bool == true { continue }
        if let text = part["text"] as? String { chunks.append(text) }
      }
    }
    let text = chunks.joined()
    guard !text.isEmpty else { throw Problem("Empty response.") }
    let usageRaw = root["usageMetadata"] as? [String: Any]
    let prompt = OpenAICompatibleRequestBuilder.intValue(usageRaw?["promptTokenCount"])
    let completion = OpenAICompatibleRequestBuilder.intValue(usageRaw?["candidatesTokenCount"])
    let total = OpenAICompatibleRequestBuilder.intValue(usageRaw?["totalTokenCount"])
    let tokenUsage = ProviderTokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      totalTokens: total ?? ((prompt ?? 0) + (completion ?? 0))
    )
    return ProviderInferenceResult(text: text, usage: tokenUsage, provider: provider)
  }
}

public enum GeminiClient {
  public static func complete(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    sessionID: UUID,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> ProviderInferenceResult {
    let request = try GeminiRequestBuilder.request(
      instructions: instructions,
      user: user,
      credential: credential,
      selection: selection,
      preferredReasoning: preferredReasoning,
      maxTokens: maxTokens
    )
    let token = try credential.bearerToken()
    try Task.checkCancellation()
    let (data, http) = try await transport.data(for: request)
    try Task.checkCancellation()
    guard http.statusCode == 200 else {
      throw ProviderHTTPErrorClassifier.error(
        statusCode: http.statusCode,
        data: data,
        provider: .gemini,
        modelID: selection.modelID,
        secrets: [token]
      )
    }
    return try GeminiRequestBuilder.parseResponse(data: data, provider: .gemini)
  }
}
