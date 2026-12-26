import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct ResponsesCompletion: Equatable, Sendable {
  public let text: String
  public let tokens: Int?
  public let usage: ProviderTokenUsage?

  public init(text: String, tokens: Int?, usage: ProviderTokenUsage? = nil) {
    self.text = text
    self.tokens = tokens
    self.usage = usage
  }
}

/// Builds OpenAI Responses API requests per SIWC open-source preview contract.
/// Explicitly omits Chat Completions fields and avoids system-role items inside `input`.
public enum ResponsesRequestBuilder {
  public static let endpoint = URL(string: "https://api.openai.com/v1/responses")!

  public static func request(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String? = nil,
    maxTokens: Int? = nil
  ) throws -> URLRequest {
    guard (selection.provider == .chatGPT || selection.provider == .openAI),
      selection.model.transport == .responses
    else {
      throw Problem("Responses API requires a ChatGPT or OpenAI API model selection.")
    }
    guard TrustedEndpointPolicy.isTrustedOpenAIAPIURL(endpoint) else {
      throw CatalogError.untrustedEndpoint("Responses endpoint is untrusted.")
    }
    let token = try credential.bearerToken()
    var req = URLRequest(url: endpoint, timeoutInterval: 60)
    req.httpMethod = "POST"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    var body: [String: Any] = [
      "model": selection.modelID,
      "instructions": instructions,
      "input": [
        [
          "role": "user",
          "content": user,
        ]
      ],
      "store": false,
      "stream": true,
    ]
    // Keep the SIWC ChatGPT request body unchanged; OpenAI API keys may opt into API reasoning/output params.
    if selection.provider == .openAI {
      if let effort = selection.model.capabilities.supportedReasoningEffort(
        preferred: preferredReasoning ?? "low")
      {
        body["reasoning"] = ["effort": effort]
      }
      if let maxTokens {
        body["max_output_tokens"] = selection.model.capabilities.clampedTokenLimit(maxTokens)
      }
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
  }
}

/// Incremental SSE parser for POST /v1/responses (`stream: true`).
/// Buffers text strictly until `response.completed`; never yields partial actions.
public struct ResponsesSSEParser: Sendable {
  private var currentEvent: String?
  private var dataLines: [String] = []
  private var deltaBuffer = ""
  private var doneText: String?
  private var sawRefusal = false
  private var completed: ResponsesCompletion?
  private let secrets: [String]
  private let provider: Provider

  public init(secrets: [String] = [], provider: Provider = .chatGPT) {
    self.secrets = secrets
    self.provider = provider
  }

  public mutating func feed(line rawLine: String) throws -> ResponsesCompletion? {
    if completed != nil { return completed }
    let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
    if line.isEmpty {
      return try dispatchEvent()
    }
    if line.hasPrefix(":") {
      return nil
    }
    if line.hasPrefix("event:") {
      currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
      return nil
    }
    if line.hasPrefix("data:") {
      var payload = String(line.dropFirst(5))
      if payload.hasPrefix(" ") { payload.removeFirst() }
      dataLines.append(payload)
      return nil
    }
    return nil
  }

  public mutating func finish() throws -> ResponsesCompletion {
    if let completed { return completed }
    if !dataLines.isEmpty {
      if let completed = try dispatchEvent() { return completed }
    }
    if sawRefusal {
      throw Problem("The model refused this request. Nothing was executed.")
    }
    throw Problem("Response stream ended before completion. Nothing was executed.")
  }

  private mutating func dispatchEvent() throws -> ResponsesCompletion? {
    let eventName = currentEvent
    let payload = dataLines.joined(separator: "\n")
    currentEvent = nil
    dataLines.removeAll(keepingCapacity: true)
    guard !payload.isEmpty, payload != "[DONE]" else { return nil }
    guard let data = payload.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else {
      throw Problem("Malformed response stream event. Nothing was executed.")
    }

    let type = (object["type"] as? String) ?? eventName ?? ""
    switch type {
    case "response.output_text.delta":
      if let delta = object["delta"] as? String {
        deltaBuffer += delta
      }
      return nil

    case "response.output_text.done":
      if let text = object["text"] as? String, doneText == nil {
        doneText = text
      }
      return nil

    case "response.refusal.delta", "response.refusal.done":
      sawRefusal = true
      throw Problem("The model refused this request. Nothing was executed.")

    case "response.incomplete":
      let responseObj = object["response"] as? [String: Any]
      let details = responseObj?["incomplete_details"] as? [String: Any]
      let reason = (details?["reason"] as? String) ?? "unknown reason"
      throw Problem("Response was incomplete (\(SecretRedactor.redact(reason, secrets: secrets))). Nothing was executed.")

    case "response.failed":
      let responseObj = object["response"] as? [String: Any]
      let errorObj = (responseObj?["error"] as? [String: Any]) ?? (object["error"] as? [String: Any])
      throw errorFromObject(errorObj, fallback: "Response failed. Nothing was executed.")

    case "error":
      let errorObj = (object["error"] as? [String: Any]) ?? object
      throw errorFromObject(errorObj, fallback: "Response stream error. Nothing was executed.")

    case "response.completed":
      guard let responseObj = object["response"] as? [String: Any] else {
        throw Problem("Incomplete response.completed payload. Nothing was executed.")
      }
      if let status = responseObj["status"] as? String, status != "completed" {
        throw Problem("Response ended with status “\(SecretRedactor.redact(status, secrets: secrets))”. Nothing was executed.")
      }
      if sawRefusal || containsRefusal(responseObj) {
        throw Problem("The model refused this request. Nothing was executed.")
      }
      let canonical = extractOutputText(from: responseObj)
      let text = !canonical.isEmpty ? canonical : (doneText ?? deltaBuffer)
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw Problem("Empty response.")
      }
      let usageObj = responseObj["usage"] as? [String: Any]
      let inputTokens = OpenAICompatibleRequestBuilder.intValue(
        usageObj?["input_tokens"] ?? usageObj?["prompt_tokens"])
      let outputTokens = OpenAICompatibleRequestBuilder.intValue(
        usageObj?["output_tokens"] ?? usageObj?["completion_tokens"])
      let reportedTotal = OpenAICompatibleRequestBuilder.intValue(usageObj?["total_tokens"])
      let usage: ProviderTokenUsage? = usageObj == nil
        ? nil
        : ProviderTokenUsage(
          promptTokens: inputTokens,
          completionTokens: outputTokens,
          totalTokens: reportedTotal ?? ((inputTokens ?? 0) + (outputTokens ?? 0))
        )
      let tokens = reportedTotal ?? usage?.totalTokens
      let result = ResponsesCompletion(text: text, tokens: tokens, usage: usage)
      completed = result
      return result

    default:
      return nil
    }
  }

  private func containsRefusal(_ responseObj: [String: Any]) -> Bool {
    guard let output = responseObj["output"] as? [[String: Any]] else { return false }
    for item in output {
      guard let content = item["content"] as? [[String: Any]] else { continue }
      for part in content {
        if (part["type"] as? String) == "refusal" { return true }
      }
    }
    return false
  }

  private func extractOutputText(from responseObj: [String: Any]) -> String {
    if let outputText = responseObj["output_text"] as? String, !outputText.isEmpty {
      return outputText
    }
    guard let output = responseObj["output"] as? [[String: Any]] else { return "" }
    var chunks: [String] = []
    for item in output {
      guard (item["type"] as? String) == "message" else { continue }
      guard let content = item["content"] as? [[String: Any]] else { continue }
      for part in content {
        if (part["type"] as? String) == "output_text", let text = part["text"] as? String {
          chunks.append(text)
        }
      }
    }
    return chunks.joined()
  }

  private func errorFromObject(_ errorObj: [String: Any]?, fallback: String) -> Error {
    let code = (errorObj?["code"] as? String ?? errorObj?["type"] as? String ?? "").lowercased()
    let message = (errorObj?["message"] as? String).map {
      SecretRedactor.redact($0, secrets: secrets)
    }
    if code == "subscription_sharing_usage_limit_exceeded"
      || code == "insufficient_quota"
      || code == "quota_exceeded"
      || code == "rate_limit_exceeded"
    {
      return CatalogError.quotaExhausted(provider, message)
    }
    if code == "model_not_found" {
      return CatalogError.unavailableModel("selected model", provider)
    }
    if let message, !message.isEmpty {
      return Problem(message)
    }
    return Problem(fallback)
  }
}

public enum ResponsesClient {
  /// Executes exactly one streaming Responses request; never retries after uncertain execution.
  public static func complete(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String? = nil,
    maxTokens: Int? = nil,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> ResponsesCompletion {
    let token = try credential.bearerToken()
    let request = try ResponsesRequestBuilder.request(
      instructions: instructions,
      user: user,
      credential: credential,
      selection: selection,
      preferredReasoning: preferredReasoning,
      maxTokens: maxTokens
    )
    let (http, lines) = try await transport.streamLines(for: request)
    guard http.statusCode == 200 else {
      var errorBody = Data()
      for try await line in lines {
        try Task.checkCancellation()
        errorBody.append(contentsOf: line.utf8)
        if errorBody.count > 8192 { break }
      }
      throw ProviderHTTPErrorClassifier.error(
        statusCode: http.statusCode,
        data: errorBody,
        provider: selection.provider,
        modelID: selection.modelID,
        secrets: [token]
      )
    }

    var parser = ResponsesSSEParser(secrets: [token], provider: selection.provider)
    for try await line in lines {
      try Task.checkCancellation()
      if let completed = try parser.feed(line: line) {
        return completed
      }
    }
    try Task.checkCancellation()
    return try parser.finish()
  }
}
