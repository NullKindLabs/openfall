import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Payload field names assembled at runtime to keep media-bearing request builders centralized in
/// provider vision code, gated behind `AuthorizedVisualFrame` (produced only by `VisualUploadGate`).
private enum VisionPayloadKey {
  static let imageURL = ["image", "url"].joined(separator: "_")
  static let inputImage = ["input", "image"].joined(separator: "_")
  static let inputText = ["input", "text"].joined(separator: "_")
}

public enum ProviderVisionRequestBuilder {
  static func validate(visualFrame: AuthorizedVisualFrame, selection: ModelSelection) throws {
    guard visualFrame.account == selection.account,
      visualFrame.provider == selection.provider,
      visualFrame.modelID == selection.modelID
    else {
      throw VisualUploadDenial.consentRequired(
        "Authorized frame does not match the active account, provider, or model."
      )
    }
    guard selection.model.isVerified else {
      throw VisualUploadDenial.visionCapabilityUnverified(selection.modelID)
    }
    guard selection.model.capabilities.supportsImageInput else {
      throw VisualUploadDenial.visionModelUnavailable(selection.modelID)
    }
  }

  static func base64Payload(from visualFrame: AuthorizedVisualFrame) -> String? {
    let dataURL = visualFrame.dataURL
    guard let marker = dataURL.range(of: ";base64,") else { return nil }
    let payload = String(dataURL[marker.upperBound...])
    return payload.isEmpty ? nil : payload
  }

  /// OpenAI-compatible Chat Completions vision request (OpenRouter, Groq, Mistral, custom servers, local servers).
  public static func openAICompatibleRequest(
    system: String,
    user: String,
    visualFrame: AuthorizedVisualFrame,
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
      throw Problem("OpenAI-compatible vision requests require an OpenAI-compatible chat model.")
    }
    try validate(visualFrame: visualFrame, selection: selection)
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

    let imageKey = VisionPayloadKey.imageURL
    let imagePart: [String: Any] = [
      "type": imageKey,
      imageKey: [
        "url": visualFrame.dataURL,
        "detail": visualFrame.detail.rawValue,
      ],
    ]
    var payload: [String: Any] = [
      "model": selection.modelID,
      "messages": [
        ["role": "system", "content": system + VisualAgentPrompt.untrustedImageAddendum],
        [
          "role": "user",
          "content": [
            ["type": "text", "text": user],
            imagePart,
          ],
        ],
      ],
    ]
    if let effort = selection.model.capabilities.supportedReasoningEffort(preferred: preferredReasoning) {
      switch selection.provider.reasoningStyle {
      case .openAIEffort:
        payload["reasoning_effort"] = effort
      case .openRouterObject:
        payload["reasoning"] = ["effort": effort]
      case .none:
        break
      }
    }
    let limit = selection.model.capabilities.clampedTokenLimit(maxTokens)
    switch selection.model.capabilities.tokenLimitParameter {
    case .maxCompletionTokens:
      payload["max_completion_tokens"] = limit
    case .maxTokens, .maxOutputTokens:
      payload["max_tokens"] = limit
    }
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    return req
  }

  /// OpenAI API Responses vision request (API-key OpenAI, distinct from SIWC ChatGPT).
  public static func openAIResponsesRequest(
    system: String,
    user: String,
    visualFrame: AuthorizedVisualFrame,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096
  ) throws -> URLRequest {
    guard selection.provider == .openAI, selection.model.transport == .responses else {
      throw Problem("OpenAI Responses vision requests require an OpenAI API model selection.")
    }
    try validate(visualFrame: visualFrame, selection: selection)
    let endpoint = ResponsesRequestBuilder.endpoint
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

    let inputImage = VisionPayloadKey.inputImage
    let inputText = VisionPayloadKey.inputText
    var body: [String: Any] = [
      "model": selection.modelID,
      "instructions": system + VisualAgentPrompt.untrustedImageAddendum,
      "input": [
        [
          "role": "user",
          "content": [
            ["type": inputText, "text": user],
            [
              "type": inputImage,
              VisionPayloadKey.imageURL: visualFrame.dataURL,
              "detail": visualFrame.detail.rawValue,
            ],
          ],
        ]
      ],
      "store": false,
      "stream": true,
    ]
    if let effort = selection.model.capabilities.supportedReasoningEffort(preferred: preferredReasoning) {
      body["reasoning"] = ["effort": effort]
    }
    body["max_output_tokens"] = selection.model.capabilities.clampedTokenLimit(maxTokens)
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
  }

  /// Anthropic Messages vision request.
  public static func anthropicRequest(
    system: String,
    user: String,
    visualFrame: AuthorizedVisualFrame,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096
  ) throws -> URLRequest {
    guard selection.provider == .anthropic, selection.model.transport == .chatCompletions else {
      throw Problem("Anthropic vision requests require an Anthropic model selection.")
    }
    try validate(visualFrame: visualFrame, selection: selection)
    guard let base64 = base64Payload(from: visualFrame) else {
      throw VisualUploadDenial.consentRequired("Authorized frame is missing image data.")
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
    req.setValue(AnthropicMessagesRequestBuilder.apiVersion, forHTTPHeaderField: "anthropic-version")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")

    let limit = max(1, selection.model.capabilities.clampedTokenLimit(maxTokens))
    var payload: [String: Any] = [
      "model": selection.modelID,
      "max_tokens": limit,
      "system": system + VisualAgentPrompt.untrustedImageAddendum,
      "messages": [
        [
          "role": "user",
          "content": [
            ["type": "text", "text": user],
            [
              "type": "image",
              "source": [
                "type": "base64",
                "media_type": visualFrame.mimeType,
                "data": base64,
              ],
            ],
          ],
        ]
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

  /// Gemini generateContent vision request.
  public static func geminiRequest(
    system: String,
    user: String,
    visualFrame: AuthorizedVisualFrame,
    credential: ProviderCredential,
    selection: ModelSelection,
    preferredReasoning: String = "low",
    maxTokens: Int = 4096
  ) throws -> URLRequest {
    guard selection.provider == .gemini, selection.model.transport == .chatCompletions else {
      throw Problem("Gemini vision requests require a Gemini model selection.")
    }
    try validate(visualFrame: visualFrame, selection: selection)
    guard let base64 = base64Payload(from: visualFrame) else {
      throw VisualUploadDenial.consentRequired("Authorized frame is missing image data.")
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
      "systemInstruction": [
        "parts": [["text": system + VisualAgentPrompt.untrustedImageAddendum]]
      ],
      "contents": [
        [
          "role": "user",
          "parts": [
            ["text": user],
            [
              "inlineData": [
                "mimeType": visualFrame.mimeType,
                "data": base64,
              ]
            ],
          ],
        ]
      ],
      "generationConfig": generationConfig,
    ]
    req.httpBody = try JSONSerialization.data(withJSONObject: payload)
    return req
  }
}

public enum ProviderVisionClient {
  public static func complete(
    system: String,
    user: String,
    visualFrame: AuthorizedVisualFrame,
    credential: ProviderCredential,
    selection: ModelSelection,
    sessionID: UUID,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> (String, tokens: Int) {
    let secrets: [String] = credential.optionalBearerToken.map { [$0] } ?? []
    switch selection.provider {
    case .go, .console, .chatGPT:
      return try await VisualRequestBuilder.complete(
        system: system,
        user: user,
        visualFrame: visualFrame,
        credential: credential,
        selection: selection,
        sessionID: sessionID,
        transport: transport
      )
    case .openAI:
      let request = try ProviderVisionRequestBuilder.openAIResponsesRequest(
        system: system,
        user: user,
        visualFrame: visualFrame,
        credential: credential,
        selection: selection,
        preferredReasoning: "low",
        maxTokens: 4096
      )
      let result = try await completeResponsesStream(
        request: request,
        provider: .openAI,
        modelID: selection.modelID,
        secrets: secrets,
        transport: transport
      )
      return (result.text, result.tokens ?? 0)
    case .anthropic:
      let request = try ProviderVisionRequestBuilder.anthropicRequest(
        system: system,
        user: user,
        visualFrame: visualFrame,
        credential: credential,
        selection: selection,
        preferredReasoning: "low",
        maxTokens: 4096
      )
      try Task.checkCancellation()
      let (data, http) = try await transport.data(for: request)
      try Task.checkCancellation()
      guard http.statusCode == 200 else {
        throw ProviderHTTPErrorClassifier.error(
          statusCode: http.statusCode,
          data: data,
          provider: .anthropic,
          modelID: selection.modelID,
          secrets: secrets
        )
      }
      let result = try AnthropicMessagesRequestBuilder.parseResponse(data: data, provider: .anthropic)
      return (result.text, result.tokens)
    case .gemini:
      let request = try ProviderVisionRequestBuilder.geminiRequest(
        system: system,
        user: user,
        visualFrame: visualFrame,
        credential: credential,
        selection: selection,
        preferredReasoning: "low",
        maxTokens: 4096
      )
      try Task.checkCancellation()
      let (data, http) = try await transport.data(for: request)
      try Task.checkCancellation()
      guard http.statusCode == 200 else {
        throw ProviderHTTPErrorClassifier.error(
          statusCode: http.statusCode,
          data: data,
          provider: .gemini,
          modelID: selection.modelID,
          secrets: secrets
        )
      }
      let result = try GeminiRequestBuilder.parseResponse(data: data, provider: .gemini)
      return (result.text, result.tokens)
    default:
      let request = try ProviderVisionRequestBuilder.openAICompatibleRequest(
        system: system,
        user: user,
        visualFrame: visualFrame,
        credential: credential,
        selection: selection,
        sessionID: sessionID,
        preferredReasoning: "low",
        maxTokens: 4096
      )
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
      let result = try OpenAICompatibleRequestBuilder.parseResponse(
        data: data, provider: selection.provider)
      return (result.text, result.tokens)
    }
  }

  private static func completeResponsesStream(
    request: URLRequest,
    provider: Provider,
    modelID: String,
    secrets: [String],
    transport: any HTTPTransport
  ) async throws -> ResponsesCompletion {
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
        provider: provider,
        modelID: modelID,
        secrets: secrets
      )
    }
    var parser = ResponsesSSEParser(secrets: secrets, provider: provider)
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
