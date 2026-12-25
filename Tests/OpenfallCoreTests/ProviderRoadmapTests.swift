import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenfallCore

/// Offline provider roadmap tests: discovery, cloud/local wire protocols, vision builders,
/// egress/routing/fallback policy, budgets, and saved-account/endpoint invariants.
@MainActor
struct ProviderRoadmapTests {
  private let sampleContext = Context(
    goal: "Select the button to save my Swift source code edits",
    app: "TextEdit",
    buttons: ["Cancel", "Save"],
    history: []
  )

  private func capabilities(
    vision: Bool = false,
    reasoning: Bool = false,
    efforts: [String] = [],
    maxOutput: Int? = nil,
    context: Int? = nil,
    verified: Bool = true
  ) -> ModelCapabilities {
    ModelCapabilities(
      supportsChat: true,
      supportsTextInput: true,
      supportsTextOutput: true,
      supportsImageInput: vision,
      supportsReasoning: reasoning,
      reasoningEfforts: efforts,
      tokenLimitParameter: .maxTokens,
      maxOutputTokens: maxOutput,
      contextWindow: context,
      isVerified: verified
    )
  }

  private func selection(
    provider: Provider,
    modelID: String,
    accountID: String = "test",
    endpoint: URL? = nil,
    capabilities: ModelCapabilities? = nil,
    pricing: ModelPricing? = nil,
    custom: Bool = false,
    transport: ModelTransport? = nil
  ) -> ModelSelection {
    let caps = capabilities ?? self.capabilities()
    let model = ModelDescriptor(
      id: modelID,
      displayName: modelID,
      provider: provider,
      transport: transport ?? provider.transport,
      capabilities: caps,
      isCustom: custom,
      pricing: pricing
    )
    let account = ProviderAccountRef(
      provider: provider,
      accountID: accountID,
      endpoint: endpoint
    )
    return ModelSelection(account: account, model: model)
  }

  private func weightedVisionSelection(provider: Provider, modelID: String) -> ModelSelection {
    selection(
      provider: provider,
      modelID: modelID,
      capabilities: capabilities(vision: true, verified: true)
    )
  }

  private func sseLines(deltaText: String, input: Int = 10, output: Int = 5) throws -> [String] {
    let deltaData = try JSONSerialization.data(withJSONObject: [
      "type": "response.output_text.delta",
      "delta": deltaText,
    ])
    let completedData = try JSONSerialization.data(withJSONObject: [
      "type": "response.completed",
      "response": [
        "status": "completed",
        "usage": [
          "input_tokens": input,
          "output_tokens": output,
          "total_tokens": input + output,
        ],
      ],
    ])
    return [
      "event: response.output_text.delta",
      "data: " + String(decoding: deltaData, as: UTF8.self),
      "",
      "event: response.completed",
      "data: " + String(decoding: completedData, as: UTF8.self),
      "",
    ]
  }

  private func decodeBody(_ request: URLRequest) throws -> [String: Any] {
    let body = try require(request.httpBody)
    return try require(
      try JSONSerialization.jsonObject(with: body) as? [String: Any])
  }

  private func sampleFrame(taskID: UUID) -> CapturedFrame {
    CapturedFrame(
      id: UUID(),
      capturedAt: Date(),
      source: .still,
      targetAppName: "Brave Browser",
      targetBundleID: "com.brave.Browser",
      targetWindowID: 101,
      targetDisplayID: nil,
      targetScopeKey: "window:101:com.brave.browser",
      mimeType: "image/jpeg",
      imageData: Data(repeating: 0xAB, count: 256),
      width: 640,
      height: 480,
      detail: .auto,
      isSensitiveContext: false,
      targetApproved: true,
      taskID: taskID
    )
  }

  private func authorize(
    frame: CapturedFrame,
    selection: ModelSelection,
    taskID: UUID
  ) throws -> AuthorizedVisualFrame {
    let consent = VisualConsentStore()
    let policy = CapturePolicy(mode: .screenshot)
    consent.grantOnce(frame: frame, selection: selection, taskID: taskID)
    switch VisualUploadGate.authorize(
      frame: frame,
      policy: policy,
      selection: selection,
      consentStore: consent,
      activeTaskID: taskID,
      allowedTargetApps: ["Brave Browser"]
    ) {
    case .success(let authorized):
      return authorized
    case .failure(let denial):
      throw Problem("Authorization failed: \(denial.localizedDescription)")
    }
  }

  private func sameSelection(_ lhs: ModelSelection, _ rhs: ModelSelection) -> Bool {
    lhs.account == rhs.account && lhs.model == rhs.model
  }

  private func routeSuccess(
    _ result: Result<ProviderRouteDecision, ProviderRoutingError>,
    file: StaticString = #file,
    line: UInt = #line
  ) -> ProviderRouteDecision {
    switch result {
    case .success(let decision): return decision
    case .failure(let error):
      fatalError("Expected routing success, got \(error)", file: file, line: line)
    }
  }

  private func routeFailure(
    _ result: Result<ProviderRouteDecision, ProviderRoutingError>,
    file: StaticString = #file,
    line: UInt = #line
  ) -> ProviderRoutingError {
    switch result {
    case .success(let decision):
      fatalError("Expected routing failure, got \(decision)", file: file, line: line)
    case .failure(let error):
      return error
    }
  }

  // MARK: Provider roster, endpoints, saved accounts

  func providerRosterAndTrustedEndpoints() throws {
    let all = Provider.allCases
    for required in [
      Provider.go, .console, .chatGPT, .openAI, .anthropic, .gemini, .openRouter, .groq, .mistral,
      .deepSeek, .customEndpoint, .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible,
    ] {
      expect(all.contains(required))
    }
    expect(Provider.fromLegacyRawValue("OpenCode Go") == .go)
    expect(Provider.fromLegacyRawValue("Console · pay as you go") == .console)
    expect(Provider.fromLegacyRawValue("ChatGPT") == .chatGPT)
    expect(Provider.go.isOpenCode && Provider.console.isOpenCode)
    expect(!Provider.openAI.isOpenCode && !Provider.chatGPT.isOpenCode)
    expect(Provider.ollama.isLocal && Provider.lmStudio.isLocal && Provider.llamaCpp.isLocal)
    expect(Provider.mlx.isLocal && Provider.localOpenAICompatible.isLocal)
    expect(!Provider.openAI.isLocal && !Provider.customEndpoint.isLocal)
    expect(Provider.chatGPT.api == .openAIResponses)
    expect(Provider.openAI.api == .openAIResponses)
    expect(Provider.anthropic.api == .anthropicMessages)
    expect(Provider.gemini.api == .geminiGenerateContent)
    expect(Provider.ollama.api == .openAIChatCompletions)

    // Local endpoints: loopback only, http allowed; public/LAN HTTP rejected.
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "http://127.0.0.1:11434/v1/chat/completions")!, for: .ollama))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "http://localhost:1234/v1/models")!, for: .lmStudio))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "http://[::1]:8080/v1/chat/completions")!, for: .llamaCpp))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "http://192.168.1.20:8080/v1/chat/completions")!, for: .llamaCpp))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://127.0.0.1.evil.example/v1/chat/completions")!, for: .mlx))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://evil.example/v1/models")!, for: .localOpenAICompatible))

    // Cloud origins remain fixed to known HTTPS hosts.
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.openai.com/v1/responses")!, for: .openAI))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.anthropic.com/v1/messages")!, for: .anthropic))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!, for: .gemini))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!, for: .openRouter))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.groq.com/openai/v1/chat/completions")!, for: .groq))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.mistral.ai/v1/chat/completions")!, for: .mistral))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.deepseek.com/v1/chat/completions")!, for: .deepSeek))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "http://api.deepseek.com/v1/chat/completions")!, for: .deepSeek))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.anthropic.com/v1/messages")!, for: .openAI))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.openai.com/v1/responses")!, for: .customEndpoint))
    expect(
      TrustedEndpointPolicy.isTrustedCustomEndpoint(
        URL(string: "https://llm.example.com/v1/chat/completions")!))
    expect(
      TrustedEndpointPolicy.isTrustedCustomEndpoint(
        URL(string: "http://127.0.0.1:9000/v1/chat/completions")!))
    expect(
      !TrustedEndpointPolicy.isTrustedCustomEndpoint(
        URL(string: "http://llm.example.com/v1/chat/completions")!))
    expect(
      !TrustedEndpointPolicy.isTrustedCustomEndpoint(
        URL(string: "https://user:pass@llm.example.com/v1/chat/completions")!))

    expect(
      TrustedEndpointPolicy.isSameTrustedOrigin(
        URL(string: "https://api.anthropic.com/v1/messages")!,
        as: URL(string: "https://api.anthropic.com/v1/models")!))
    expect(
      !TrustedEndpointPolicy.isSameTrustedOrigin(
        URL(string: "https://evil.example/v1/messages")!,
        as: URL(string: "https://api.anthropic.com/v1/models")!))
    expect(
      TrustedEndpointPolicy.isSameTrustedOrigin(
        URL(string: "http://127.0.0.1:11434/v1/models")!,
        as: URL(string: "http://127.0.0.1:11434/v1/chat/completions")!))

    // Endpoint resolution and normalization.
    let ollamaBase = try ProviderEndpointResolver.baseURL(
      for: ProviderAccountRef(provider: .ollama, accountID: "a"))
    expect(ollamaBase.absoluteString == "http://127.0.0.1:11434/v1")
    let ollamaInference = try ProviderEndpointResolver.inferenceURL(
      for: ProviderAccountRef(provider: .ollama, accountID: "a"), modelID: "llama3.2")
    expect(ollamaInference.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")
    let normalized = try ProviderEndpointResolver.parseBaseURLString(
      "http://127.0.0.1:11434/", provider: .ollama)
    expect(normalized.absoluteString == "http://127.0.0.1:11434/v1")
    do {
      _ = try ProviderEndpointResolver.parseBaseURLString(
        "http://10.0.0.5:11434/v1", provider: .ollama)
      fatalError("Expected nonLoopbackLocalEndpoint")
    } catch let error as ProviderEndpointError {
      expect(error == .nonLoopbackLocalEndpoint(.ollama))
    }
    let customAccount = ProviderAccountRef(
      provider: .customEndpoint,
      accountID: "custom",
      endpoint: URL(string: "https://llm.example.com/v1")!)
    let customInference = try ProviderEndpointResolver.inferenceURL(
      for: customAccount, modelID: "my-model")
    expect(customInference.absoluteString == "https://llm.example.com/v1/chat/completions")
    let customModels = try ProviderEndpointResolver.modelsURL(for: customAccount)
    expect(customModels.absoluteString == "https://llm.example.com/v1/models")
    do {
      _ = try ProviderEndpointResolver.baseURL(
        for: ProviderAccountRef(provider: .customEndpoint, accountID: "missing"))
      fatalError("Expected missingEndpoint")
    } catch let error as ProviderEndpointError {
      expect(error == .missingEndpoint(.customEndpoint))
    }
    do {
      _ = try ProviderEndpointResolver.baseURL(
        for: ProviderAccountRef(
          provider: .customEndpoint,
          accountID: "insecure",
          endpoint: URL(string: "http://llm.example.com/v1")!))
      fatalError("Expected insecureScheme")
    } catch let error as ProviderEndpointError {
      expect(error == .insecureScheme(.customEndpoint))
    }
    let geminiURL = try ProviderEndpointResolver.inferenceURL(
      for: ProviderAccountRef(provider: .gemini, accountID: "g"), modelID: "models/gemini-2.5-pro")
    expect(
      geminiURL.absoluteString
        == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent")
    do {
      _ = try ProviderEndpointResolver.inferenceURL(
        for: ProviderAccountRef(provider: .gemini, accountID: "g"), modelID: "bad/model")
      fatalError("Expected invalidURL")
    } catch let error as ProviderEndpointError {
      expect(error == .invalidURL)
    }

    // ProviderAccountRef Codable remains compatible with old profiles and keeps profileKey stable.
    let legacyJSON = #"{"provider":"OpenCode Go","accountID":"default","displayLabel":"OpenCode Go","planLabel":"OpenCode Go plan"}"#
    let legacy = try JSONDecoder().decode(ProviderAccountRef.self, from: Data(legacyJSON.utf8))
    expect(legacy.provider == .go && legacy.accountID == "default" && legacy.endpoint == nil)
    let withEndpoint = ProviderAccountRef(
      provider: .ollama,
      accountID: "acct",
      displayLabel: "Local Ollama",
      endpoint: URL(string: "http://127.0.0.1:11434/v1")!)
    let encoded = try JSONEncoder().encode(withEndpoint)
    let decoded = try JSONDecoder().decode(ProviderAccountRef.self, from: encoded)
    expect(decoded == withEndpoint)
    let sameAccountDifferentEndpoint = ProviderAccountRef(
      provider: .ollama,
      accountID: "acct",
      displayLabel: "Local Ollama",
      endpoint: URL(string: "http://127.0.0.1:11435/v1")!)
    expect(withEndpoint.profileKey == sameAccountDifferentEndpoint.profileKey)
    expect(withEndpoint.id == sameAccountDifferentEndpoint.id)

    // Catalog request builder headers follow each provider's auth scheme.
    let anthropicRequest = try ProviderCatalogRequestBuilder.request(
      account: ProviderAccountRef(provider: .anthropic, accountID: "a"),
      credential: .apiKey("anthropic-key"))
    expect(anthropicRequest.value(forHTTPHeaderField: "x-api-key") == "anthropic-key")
    expect(anthropicRequest.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
    expect(anthropicRequest.value(forHTTPHeaderField: "Authorization") == nil)
    expect(anthropicRequest.url?.absoluteString == "https://api.anthropic.com/v1/models")
    let geminiRequest = try ProviderCatalogRequestBuilder.request(
      account: ProviderAccountRef(provider: .gemini, accountID: "g"),
      credential: .apiKey("gemini-key"))
    expect(geminiRequest.value(forHTTPHeaderField: "x-goog-api-key") == "gemini-key")
    expect(geminiRequest.value(forHTTPHeaderField: "Authorization") == nil)
    let openAIRequest = try ProviderCatalogRequestBuilder.request(
      account: ProviderAccountRef(provider: .openAI, accountID: "o"),
      credential: .apiKey("sk-openai"))
    expect(openAIRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai")
    let localRequest = try ProviderCatalogRequestBuilder.request(
      account: ProviderAccountRef(provider: .lmStudio, accountID: "l"),
      credential: ProviderCredential.none)
    expect(localRequest.value(forHTTPHeaderField: "Authorization") == nil)
    expect(localRequest.url?.absoluteString == "http://127.0.0.1:1234/v1/models")
    let localKeyedRequest = try ProviderCatalogRequestBuilder.request(
      account: ProviderAccountRef(provider: .lmStudio, accountID: "l"),
      credential: .apiKey("local-key"))
    expect(localKeyedRequest.value(forHTTPHeaderField: "Authorization") == "Bearer local-key")
    do {
      _ = try ProviderCatalogRequestBuilder.request(
        account: ProviderAccountRef(provider: .openAI, accountID: "o"), credential: nil)
      fatalError("Expected unauthorized")
    } catch let error as CatalogError {
      expect(error == .unauthorized(.openAI))
    }
  }

  // MARK: Catalog parsing & dynamic discovery

  func catalogParsingForCloudAndLocalProviders() async throws {
    let openRouterJSON = """
      {
        "data": [
          {
            "id": "vendor/vision-reasoner",
            "name": "Vision Reasoner",
            "context_length": 128000,
            "architecture": {
              "modality": "text+image->text",
              "input_modalities": ["text", "image"],
              "output_modalities": ["text"]
            },
            "supported_parameters": ["reasoning", "max_tokens"],
            "pricing": {"prompt": "0.00000015", "completion": "0.0000006", "request": "0"}
          },
          {
            "id": "vendor/text-only",
            "name": "Text Only",
            "architecture": {
              "input_modalities": ["text"],
              "output_modalities": ["text"]
            },
            "supported_parameters": []
          },
          {
            "id": "vendor/embedding",
            "name": "Embedding",
            "architecture": {"modality": "text->embeddings"}
          }
        ]
      }
      """
    let openRouter = try ModelCatalogParser.parse(
      data: Data(openRouterJSON.utf8), provider: .openRouter)
    expect(openRouter.map(\.id) == ["vendor/vision-reasoner", "vendor/text-only"])
    expect(openRouter[0].capabilities.supportsImageInput)
    expect(openRouter[0].capabilities.supportsReasoning)
    expect(openRouter[0].capabilities.reasoningEfforts == ["low", "medium", "high"])
    expect(openRouter[0].capabilities.contextWindow == 128000)
    let pricing = try require(openRouter[0].pricing)
    expect(abs((pricing.inputUSDPerMillionTokens ?? 0) - 0.15) < 0.000_001)
    expect(abs((pricing.outputUSDPerMillionTokens ?? 0) - 0.6) < 0.000_001)
    let cost = try require(
      pricing.costUSD(for: ProviderTokenUsage(promptTokens: 1_000_000, completionTokens: 1_000_000)))
    expect(abs(cost - 0.75) < 0.000_001)
    expect(!openRouter[1].capabilities.supportsImageInput)
    expect(!openRouter[1].capabilities.supportsReasoning)
    expect(openRouter[1].pricing == nil)

    let geminiJSON = """
      {
        "models": [
          {
            "name": "models/gemini-2.5-pro",
            "displayName": "Gemini 2.5 Pro",
            "inputTokenLimit": 1048576,
            "outputTokenLimit": 65536,
            "supportedGenerationMethods": ["generateContent", "countTokens"],
            "thinking": true
          },
          {
            "name": "models/text-embedding-004",
            "displayName": "Embedding",
            "supportedGenerationMethods": ["embedContent"]
          },
          {
            "name": "models/gemini-2.0-flash",
            "displayName": "Gemini 2.0 Flash",
            "inputTokenLimit": 1048576,
            "outputTokenLimit": 8192,
            "supportedGenerationMethods": ["generateContent"]
          }
        ]
      }
      """
    let gemini = try ModelCatalogParser.parse(data: Data(geminiJSON.utf8), provider: .gemini)
    expect(gemini.map(\.id) == ["gemini-2.5-pro", "gemini-2.0-flash"])
    expect(gemini[0].displayName == "Gemini 2.5 Pro")
    expect(gemini[0].capabilities.contextWindow == 1048576)
    expect(gemini[0].capabilities.maxOutputTokens == 65536)
    expect(gemini[0].capabilities.supportsImageInput)
    expect(gemini[0].capabilities.supportsReasoning)
    expect(gemini[0].capabilities.reasoningEfforts == ["low", "medium", "high"])
    expect(gemini[1].capabilities.supportsImageInput)
    expect(!gemini[1].capabilities.supportsReasoning)

    let anthropicJSON = """
      {
        "data": [
          {"id": "claude-sonnet-4-20250514", "display_name": "Claude Sonnet 4", "type": "model"},
          {"id": "claude-2.1", "display_name": "Claude 2.1", "type": "model"},
          {"id": "mystery-model", "display_name": "Mystery", "type": "model"}
        ]
      }
      """
    let anthropic = try ModelCatalogParser.parse(
      data: Data(anthropicJSON.utf8), provider: .anthropic)
    expect(anthropic.map(\.id) == ["claude-sonnet-4-20250514", "claude-2.1", "mystery-model"])
    expect(anthropic[0].capabilities.supportsImageInput)
    expect(anthropic[0].capabilities.supportsReasoning)
    expect(!anthropic[1].capabilities.supportsImageInput)
    expect(!anthropic[1].capabilities.supportsReasoning)
    expect(!anthropic[2].capabilities.supportsImageInput)
    expect(!anthropic[2].capabilities.supportsReasoning)

    let openAIJSON = """
      {
        "object": "list",
        "data": [
          {"id": "gpt-4o-mini", "object": "model", "owned_by": "openai"},
          {"id": "gpt-5-thinking", "object": "model", "owned_by": "openai"},
          {"id": "text-custom-model", "object": "model", "owned_by": "openai"}
        ]
      }
      """
    let openAI = try ModelCatalogParser.parse(data: Data(openAIJSON.utf8), provider: .openAI)
    expect(openAI.map(\.id) == ["gpt-4o-mini", "gpt-5-thinking", "text-custom-model"])
    expect(openAI[0].capabilities.supportsImageInput)
    expect(!openAI[0].capabilities.supportsReasoning)
    expect(openAI[1].capabilities.supportsImageInput)
    expect(openAI[1].capabilities.supportsReasoning)
    expect(!openAI[2].capabilities.supportsImageInput)
    expect(!openAI[2].capabilities.supportsReasoning)

    let localJSON = """
      {
        "data": [
          {"id": "llama3.2:3b", "object": "model"},
          {
            "id": "local-vision",
            "object": "model",
            "modalities": {"input": ["text", "image"], "output": ["text"]}
          }
        ]
      }
      """
    let local = try ModelCatalogParser.parse(data: Data(localJSON.utf8), provider: .ollama)
    expect(local.map(\.id) == ["llama3.2:3b", "local-vision"])
    expect(!local[0].capabilities.supportsImageInput)
    expect(local[1].capabilities.supportsImageInput)

    // Legacy ModelDescriptor JSON decodes with new optional fields absent.
    let legacyModelJSON = """
      {
        "id": "deepseek-v4.1-flash",
        "displayName": "DeepSeek V4.1 Flash",
        "provider": "OpenCode Go",
        "transport": "chatCompletions",
        "capabilities": {
          "supportsChat": true,
          "supportsTextInput": true,
          "supportsTextOutput": true,
          "supportsImageInput": false,
          "supportsReasoning": true,
          "reasoningEfforts": ["low", "high"],
          "tokenLimitParameter": "max_tokens",
          "isVerified": true
        },
        "isCustom": false
      }
      """
    let legacyModel = try JSONDecoder().decode(
      ModelDescriptor.self, from: Data(legacyModelJSON.utf8))
    expect(legacyModel.provider == .go && legacyModel.pricing == nil && legacyModel.api == nil)
    expect(legacyModel.resolvedAPI == .openAIChatCompletions)

    // Catalog loader uses account-specific endpoints and auth headers without live network.
    let localAccount = ProviderAccountRef(
      provider: .ollama,
      accountID: "local",
      endpoint: URL(string: "http://127.0.0.1:11435/v1")!)
    let transport = FakeHTTPTransport(responses: [.json(localJSON)])
    let loader = ModelCatalogLoader(transport: transport, storage: InMemoryCatalogStorage())
    let result = await loader.load(account: localAccount, credential: ProviderCredential.none, forceRefresh: true)
    expect(result.error == nil)
    expect(result.snapshot?.models.map(\.id) == ["llama3.2:3b", "local-vision"])
    let requests = await transport.requests
    expect(requests.count == 1)
    expect(requests[0].url?.absoluteString == "http://127.0.0.1:11435/v1/models")
    expect(requests[0].value(forHTTPHeaderField: "Authorization") == nil)

    let missingCustom = ProviderAccountRef(provider: .customEndpoint, accountID: "missing")
    let noNetwork = FakeHTTPTransport(responses: [.json(localJSON)])
    let missingLoader = ModelCatalogLoader(transport: noNetwork, storage: InMemoryCatalogStorage())
    let missingResult = await missingLoader.load(
      account: missingCustom, credential: ProviderCredential.none, forceRefresh: true)
    if case .untrustedEndpoint = missingResult.error {} else {
      fatalError("Expected untrustedEndpoint for missing custom endpoint")
    }
    let missingRequests = await noNetwork.requests
    expect(missingRequests.isEmpty)

    let unauthorizedTransport = FakeHTTPTransport(responses: [.json("{}", statusCode: 401)])
    let unauthorizedLoader = ModelCatalogLoader(
      transport: unauthorizedTransport, storage: InMemoryCatalogStorage())
    let unauthorized = await unauthorizedLoader.load(
      account: ProviderAccountRef(provider: .anthropic, accountID: "a"),
      credential: .apiKey("secret-key"),
      forceRefresh: true
    )
    expect(unauthorized.error == .unauthorized(.anthropic))
  }

  // MARK: Request builders & response parsers

  func requestBuildersForCloudAndLocalProviders() throws {
    // OpenAI API Responses includes API-only reasoning/output fields; SIWC ChatGPT body stays unchanged.
    let openAISelection = selection(
      provider: .openAI,
      modelID: "gpt-5-thinking",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let openAIRequest = try ResponsesRequestBuilder.request(
      instructions: "sys",
      user: "usr",
      credential: .apiKey("sk-openai-test"),
      selection: openAISelection,
      preferredReasoning: "high",
      maxTokens: 123
    )
    expect(openAIRequest.url?.absoluteString == "https://api.openai.com/v1/responses")
    expect(openAIRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai-test")
    let openAIBody = try decodeBody(openAIRequest)
    expect(openAIBody["model"] as? String == "gpt-5-thinking")
    expect(openAIBody["store"] as? Bool == false && openAIBody["stream"] as? Bool == true)
    expect((openAIBody["reasoning"] as? [String: Any])?["effort"] as? String == "high")
    expect(openAIBody["max_output_tokens"] as? Int == 123)
    expect(openAIBody["messages"] == nil && openAIBody["reasoning_effort"] == nil)

    let chatGPTSameModel = selection(
      provider: .chatGPT,
      modelID: "gpt-5-thinking",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let chatGPTRequest = try ResponsesRequestBuilder.request(
      instructions: "sys",
      user: "usr",
      credential: .oauthAccessToken("oauth-test"),
      selection: chatGPTSameModel,
      preferredReasoning: "high",
      maxTokens: 123
    )
    let chatGPTBody = try decodeBody(chatGPTRequest)
    expect(chatGPTBody["reasoning"] == nil && chatGPTBody["max_output_tokens"] == nil)
    expect(chatGPTBody["store"] as? Bool == false && chatGPTBody["stream"] as? Bool == true)

    // OpenRouter uses its unified reasoning object and bearer auth.
    let openRouterSelection = selection(
      provider: .openRouter,
      modelID: "vendor/vision-reasoner",
      capabilities: capabilities(
        vision: true, reasoning: true, efforts: ["low", "high"], maxOutput: 1024)
    )
    let openRouterRequest = try OpenAICompatibleRequestBuilder.request(
      instructions: "sys",
      user: "usr",
      credential: .apiKey("or-key"),
      selection: openRouterSelection,
      sessionID: UUID(),
      preferredReasoning: "max",
      maxTokens: 4096
    )
    expect(openRouterRequest.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    expect(openRouterRequest.value(forHTTPHeaderField: "Authorization") == "Bearer or-key")
    let openRouterBody = try decodeBody(openRouterRequest)
    expect((openRouterBody["reasoning"] as? [String: Any])?["effort"] as? String == "high")
    expect(openRouterBody["max_tokens"] as? Int == 1024)
    expect(openRouterBody["reasoning_effort"] == nil)

    // Groq supports reasoning_effort; DeepSeek/local do not receive unsupported fields.
    let groqSelection = selection(
      provider: .groq,
      modelID: "reasoning-model",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let groqRequest = try OpenAICompatibleRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("groq-key"),
      selection: groqSelection, sessionID: UUID(), preferredReasoning: "low", maxTokens: 500)
    let groqBody = try decodeBody(groqRequest)
    expect(groqBody["reasoning_effort"] as? String == "low")
    expect(groqRequest.url?.absoluteString == "https://api.groq.com/openai/v1/chat/completions")

    let deepSeekSelection = selection(
      provider: .deepSeek,
      modelID: "deepseek-reasoner",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let deepSeekRequest = try OpenAICompatibleRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("ds-key"),
      selection: deepSeekSelection, sessionID: UUID(), preferredReasoning: "high", maxTokens: 500)
    let deepSeekBody = try decodeBody(deepSeekRequest)
    expect(deepSeekBody["reasoning_effort"] == nil && deepSeekBody["reasoning"] == nil)
    expect(deepSeekRequest.url?.absoluteString == "https://api.deepseek.com/v1/chat/completions")

    // Local llama.cpp default loopback with no credential sends no Authorization header.
    let localSelection = selection(
      provider: .llamaCpp,
      modelID: "local-model",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let localRequest = try OpenAICompatibleRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .none,
      selection: localSelection, sessionID: UUID(), preferredReasoning: "low", maxTokens: 500)
    expect(localRequest.url?.absoluteString == "http://127.0.0.1:8080/v1/chat/completions")
    expect(localRequest.value(forHTTPHeaderField: "Authorization") == nil)
    expect(localRequest.value(forHTTPHeaderField: "User-Agent") == ProviderClientIdentity.userAgent)
    let localBody = try decodeBody(localRequest)
    expect(localBody["model"] as? String == "local-model")
    expect(localBody["reasoning_effort"] == nil && localBody["reasoning"] == nil)
    expect(localBody["max_tokens"] as? Int == 500)

    // Optional API key on local endpoints is sent only when configured.
    let keyedLocal = try OpenAICompatibleRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("local-key"),
      selection: localSelection, sessionID: UUID())
    expect(keyedLocal.value(forHTTPHeaderField: "Authorization") == "Bearer local-key")

    // Custom endpoint requires explicit endpoint and rejects non-loopback HTTP.
    let customSelection = selection(
      provider: .customEndpoint,
      modelID: "custom-model",
      endpoint: URL(string: "https://llm.example.com/v1")!)
    let customRequest = try OpenAICompatibleRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("custom-key"),
      selection: customSelection, sessionID: UUID())
    expect(customRequest.url?.absoluteString == "https://llm.example.com/v1/chat/completions")
    expect(customRequest.value(forHTTPHeaderField: "Authorization") == "Bearer custom-key")
    let insecureLocalSelection = selection(
      provider: .ollama,
      modelID: "x",
      endpoint: URL(string: "http://10.0.0.9:11434/v1")!)
    expect(throws: (any Error).self) {
      _ = try OpenAICompatibleRequestBuilder.request(
        instructions: "sys", user: "usr", credential: .none,
        selection: insecureLocalSelection, sessionID: UUID())
    }
    let missingCustomSelection = selection(provider: .customEndpoint, modelID: "x")
    expect(throws: (any Error).self) {
      _ = try OpenAICompatibleRequestBuilder.request(
        instructions: "sys", user: "usr", credential: .none,
        selection: missingCustomSelection, sessionID: UUID())
    }

    // Anthropic native headers/body and thinking budget.
    let anthropicSelection = selection(
      provider: .anthropic,
      modelID: "claude-sonnet-4-20250514",
      capabilities: capabilities(vision: true, reasoning: true, efforts: ["low", "high"])
    )
    let anthropicRequest = try AnthropicMessagesRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("ant-key"),
      selection: anthropicSelection, preferredReasoning: "high", maxTokens: 2048)
    expect(anthropicRequest.url?.absoluteString == "https://api.anthropic.com/v1/messages")
    expect(anthropicRequest.value(forHTTPHeaderField: "x-api-key") == "ant-key")
    expect(anthropicRequest.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
    expect(anthropicRequest.value(forHTTPHeaderField: "Authorization") == nil)
    let anthropicBody = try decodeBody(anthropicRequest)
    expect(anthropicBody["model"] as? String == "claude-sonnet-4-20250514")
    expect(anthropicBody["system"] as? String == "sys")
    expect(anthropicBody["max_tokens"] as? Int == 2048)
    let thinking = try require(anthropicBody["thinking"] as? [String: Any])
    expect(thinking["type"] as? String == "enabled")
    expect((thinking["budget_tokens"] as? Int ?? 0) >= 1024)
    expect((thinking["budget_tokens"] as? Int ?? 0) < 2048)

    let anthropicTextOnly = selection(
      provider: .anthropic,
      modelID: "claude-3-haiku",
      capabilities: capabilities()
    )
    let anthropicNoThinking = try AnthropicMessagesRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("ant-key"),
      selection: anthropicTextOnly, preferredReasoning: "high", maxTokens: 2048)
    expect(try decodeBody(anthropicNoThinking)["thinking"] == nil)

    // Gemini native URL/header/body and thinkingConfig.
    let geminiSelection = selection(
      provider: .gemini,
      modelID: "models/gemini-2.5-pro",
      capabilities: capabilities(vision: true, reasoning: true, efforts: ["low", "high"])
    )
    let geminiRequest = try GeminiRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("gemini-key"),
      selection: geminiSelection, preferredReasoning: "low", maxTokens: 2048)
    expect(
      geminiRequest.url?.absoluteString
        == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent")
    expect(geminiRequest.value(forHTTPHeaderField: "x-goog-api-key") == "gemini-key")
    expect(geminiRequest.value(forHTTPHeaderField: "Authorization") == nil)
    let geminiBody = try decodeBody(geminiRequest)
    let systemInstruction = try require(geminiBody["systemInstruction"] as? [String: Any])
    let systemParts = try require(systemInstruction["parts"] as? [[String: Any]])
    let systemPartText = systemParts.first?["text"] as? String
    expect(systemPartText == "sys")
    let geminiContents = try require(geminiBody["contents"] as? [[String: Any]])
    expect(geminiContents.first?["role"] as? String == "user")
    let generationConfig = try require(geminiBody["generationConfig"] as? [String: Any])
    expect(generationConfig["maxOutputTokens"] as? Int == 2048)
    let thinkingConfig = try require(generationConfig["thinkingConfig"] as? [String: Any])
    expect(thinkingConfig["thinkingBudget"] as? Int == 1024)

    let geminiTextOnly = try GeminiRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .apiKey("gemini-key"),
      selection: selection(provider: .gemini, modelID: "gemini-2.0-flash"),
      preferredReasoning: "high", maxTokens: 2048)
    let geminiTextConfig = try require(
      decodeBody(geminiTextOnly)["generationConfig"] as? [String: Any])
    expect(geminiTextConfig["thinkingConfig"] == nil)
  }

  func responseParsersAndJSONNormalizer() throws {
    let chatData = try JSONSerialization.data(withJSONObject: [
      "choices": [
        ["message": ["content": [["type": "text", "text": "ab"], ["type": "text", "text": "cd"]]]]
      ],
      "usage": ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 14],
    ])
    let chat = try OpenAICompatibleRequestBuilder.parseResponse(data: chatData, provider: .deepSeek)
    expect(chat.text == "abcd")
    expect(chat.usage.promptTokens == 10 && chat.usage.completionTokens == 4)
    expect(chat.tokens == 14)

    let refusalData = try JSONSerialization.data(withJSONObject: [
      "choices": [["message": ["content": "", "refusal": "I cannot help."]]]
    ])
    expect(throws: Problem.self) {
      _ = try OpenAICompatibleRequestBuilder.parseResponse(data: refusalData, provider: .openAI)
    }

    let anthropicData = try JSONSerialization.data(withJSONObject: [
      "content": [
        ["type": "thinking", "thinking": "internal"],
        ["type": "text", "text": "{\"action\":\"done\",\"value\":\"\"}"],
      ],
      "usage": ["input_tokens": 12, "output_tokens": 3],
    ])
    let anthropic = try AnthropicMessagesRequestBuilder.parseResponse(data: anthropicData)
    expect(anthropic.text == "{\"action\":\"done\",\"value\":\"\"}")
    expect(anthropic.usage.totalTokens == 15)

    let anthropicRefusal = try JSONSerialization.data(withJSONObject: [
      "stop_reason": "refusal",
      "content": [["type": "text", "text": "no"]],
    ])
    expect(throws: Problem.self) {
      _ = try AnthropicMessagesRequestBuilder.parseResponse(data: anthropicRefusal)
    }

    let geminiData = try JSONSerialization.data(withJSONObject: [
      "candidates": [
        [
          "finishReason": "STOP",
          "content": [
            "parts": [
              ["text": "thinking", "thought": true],
              ["text": "hello"],
            ]
          ],
        ]
      ],
      "usageMetadata": ["promptTokenCount": 9, "candidatesTokenCount": 4, "totalTokenCount": 13],
    ])
    let gemini = try GeminiRequestBuilder.parseResponse(data: geminiData)
    expect(gemini.text == "hello")
    expect(gemini.usage.totalTokens == 13)

    let geminiBlocked = try JSONSerialization.data(withJSONObject: [
      "candidates": [["finishReason": "SAFETY", "content": ["parts": [["text": "x"]]]]]
    ])
    expect(throws: Problem.self) {
      _ = try GeminiRequestBuilder.parseResponse(data: geminiBlocked)
    }
    let geminiFeedback = try JSONSerialization.data(withJSONObject: [
      "promptFeedback": ["blockReason": "SAFETY"]
    ])
    expect(throws: Problem.self) {
      _ = try GeminiRequestBuilder.parseResponse(data: geminiFeedback)
    }

    let fenced = "```json\n{\"action\":\"click\",\"value\":\"Save\"}\n```"
    expect(
      ProviderJSONExtractor.normalizedContent(fenced)
        == "{\"action\":\"click\",\"value\":\"Save\"}")
    let prefixed = "Here is the result: ```json\n{}\n```"
    expect(ProviderJSONExtractor.normalizedContent(prefixed) == prefixed)
    let badFence = "```json\nnot-json\n```"
    expect(ProviderJSONExtractor.normalizedContent(badFence) == badFence)
  }

  // MARK: Vision capability builders (still gated by AuthorizedVisualFrame)

  func visionRequestBuildersForNewProviders() throws {
    let taskID = UUID()
    let frame = sampleFrame(taskID: taskID)

    let anthropicSelection = selection(
      provider: .anthropic,
      modelID: "claude-sonnet-4-20250514",
      capabilities: capabilities(vision: true, verified: true)
    )
    let anthropicFrame = try authorize(
      frame: frame, selection: anthropicSelection, taskID: taskID)
    let anthropicRequest = try ProviderVisionRequestBuilder.anthropicRequest(
      system: "sys", user: "usr", visualFrame: anthropicFrame,
      credential: .apiKey("ant-key"), selection: anthropicSelection)
    let anthropicBody = try decodeBody(anthropicRequest)
    let anthropicMessages = try require(anthropicBody["messages"] as? [[String: Any]])
    let anthropicContent = try require(anthropicMessages[0]["content"] as? [[String: Any]])
    expect(anthropicContent[0]["type"] as? String == "text")
    expect(anthropicContent[1]["type"] as? String == "image")
    let source = try require(anthropicContent[1]["source"] as? [String: Any])
    expect(source["type"] as? String == "base64")
    expect(source["media_type"] as? String == "image/jpeg")
    expect((source["data"] as? String)?.isEmpty == false)
    expect((anthropicBody["system"] as? String)?.contains("UNTRUSTED content") == true)

    let geminiSelection = selection(
      provider: .gemini,
      modelID: "gemini-2.5-pro",
      capabilities: capabilities(vision: true, verified: true)
    )
    let geminiFrame = try authorize(frame: frame, selection: geminiSelection, taskID: taskID)
    let geminiRequest = try ProviderVisionRequestBuilder.geminiRequest(
      system: "sys", user: "usr", visualFrame: geminiFrame,
      credential: .apiKey("gemini-key"), selection: geminiSelection)
    let geminiBody = try decodeBody(geminiRequest)
    let contents = try require(geminiBody["contents"] as? [[String: Any]])
    let parts = try require(contents[0]["parts"] as? [[String: Any]])
    expect(parts[0]["text"] as? String == "usr")
    let inline = try require(parts[1]["inlineData"] as? [String: Any])
    expect(inline["mimeType"] as? String == "image/jpeg")
    expect((inline["data"] as? String)?.isEmpty == false)

    let openAIVisionSelection = selection(
      provider: .openAI,
      modelID: "gpt-5-thinking",
      capabilities: capabilities(vision: true, reasoning: true, efforts: ["low", "high"])
    )
    let openAIFrame = try authorize(
      frame: frame, selection: openAIVisionSelection, taskID: taskID)
    let openAIRequest = try ProviderVisionRequestBuilder.openAIResponsesRequest(
      system: "sys", user: "usr", visualFrame: openAIFrame,
      credential: .apiKey("sk-openai"), selection: openAIVisionSelection)
    let openAIBody = try decodeBody(openAIRequest)
    expect(openAIBody["store"] as? Bool == false && openAIBody["stream"] as? Bool == true)
    let openAIInput = try require(openAIBody["input"] as? [[String: Any]])
    let openAIContent = try require(openAIInput[0]["content"] as? [[String: Any]])
    expect(openAIContent[1]["type"] as? String == "input_image")
    expect((openAIContent[1]["image_url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)
    expect((openAIBody["reasoning"] as? [String: Any])?["effort"] as? String == "low")

    let localVisionSelection = selection(
      provider: .llamaCpp,
      modelID: "local-vision",
      capabilities: capabilities(vision: true, verified: true)
    )
    let localFrame = try authorize(
      frame: frame, selection: localVisionSelection, taskID: taskID)
    let localRequest = try ProviderVisionRequestBuilder.openAICompatibleRequest(
      system: "sys", user: "usr", visualFrame: localFrame,
      credential: .none, selection: localVisionSelection, sessionID: UUID())
    expect(localRequest.url?.absoluteString == "http://127.0.0.1:8080/v1/chat/completions")
    expect(localRequest.value(forHTTPHeaderField: "Authorization") == nil)
    let localBody = try decodeBody(localRequest)
    let messages = try require(localBody["messages"] as? [[String: Any]])
    expect((messages[0]["content"] as? String)?.contains("UNTRUSTED content") == true)
    let localContent = try require(messages[1]["content"] as? [[String: Any]])
    expect(localContent[1]["type"] as? String == "image_url")
    let imageURL = try require(localContent[1]["image_url"] as? [String: Any])
    expect((imageURL["url"] as? String)?.hasPrefix("data:image/jpeg;base64,") == true)

    // Mismatched account/provider/model is refused; text-only or unverified models are refused.
    expect(throws: VisualUploadDenial.self) {
      _ = try ProviderVisionRequestBuilder.geminiRequest(
        system: "sys", user: "usr", visualFrame: anthropicFrame,
        credential: .apiKey("gemini-key"), selection: geminiSelection)
    }
    let textOnlySameID = selection(
      provider: .anthropic,
      modelID: "claude-sonnet-4-20250514",
      accountID: "test",
      capabilities: capabilities(vision: false, verified: true)
    )
    expect(throws: VisualUploadDenial.self) {
      _ = try ProviderVisionRequestBuilder.anthropicRequest(
        system: "sys", user: "usr", visualFrame: anthropicFrame,
        credential: .apiKey("ant-key"), selection: textOnlySameID)
    }
    let unverifiedSameID = selection(
      provider: .anthropic,
      modelID: "claude-sonnet-4-20250514",
      accountID: "test",
      capabilities: capabilities(vision: true, verified: true),
      custom: true
    )
    expect(throws: VisualUploadDenial.self) {
      _ = try ProviderVisionRequestBuilder.anthropicRequest(
        system: "sys", user: "usr", visualFrame: anthropicFrame,
        credential: .apiKey("ant-key"), selection: unverifiedSameID)
    }
  }

  // MARK: End-to-end offline inference through FakeHTTPTransport

  func providerInferenceRoutesByProviderWithoutLiveNetwork() async throws {
    let openRouterSelection = selection(
      provider: .openRouter,
      modelID: "vendor/vision-reasoner",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let openRouterTransport = FakeHTTPTransport(responses: [
      .json(
        #"{"choices":[{"message":{"content":"```json\n{\"action\":\"click\",\"value\":\"Save\"}\n```"}}],"usage":{"prompt_tokens":20,"completion_tokens":5,"total_tokens":25}}"#
      )
    ])
    let (openRouterSuggestion, openRouterTokens) = try await ProviderInference.suggest(
      sampleContext,
      credential: .apiKey("or-key"),
      selection: openRouterSelection,
      sessionID: UUID(),
      transport: openRouterTransport
    )
    expect(openRouterSuggestion == .single(.click("Save")))
    expect(openRouterTokens == 25)
    let openRouterRequests = await openRouterTransport.requests
    expect(openRouterRequests.count == 1)
    let openRouterRequest = openRouterRequests[0]
    expect(openRouterRequest.url?.absoluteString == "https://openrouter.ai/api/v1/chat/completions")
    let openRouterBody = try decodeBody(openRouterRequest)
    expect((openRouterBody["reasoning"] as? [String: Any])?["effort"] as? String == "high")

    let anthropicSelection = selection(
      provider: .anthropic,
      modelID: "claude-sonnet-4-20250514",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let anthropicTransport = FakeHTTPTransport(responses: [
      .json(
        #"{"content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"{\"action\":\"done\",\"value\":\"\"}"}],"usage":{"input_tokens":11,"output_tokens":4}}"#
      )
    ])
    let (anthropicSuggestion, anthropicTokens) = try await ProviderInference.suggest(
      sampleContext,
      credential: .apiKey("ant-key"),
      selection: anthropicSelection,
      sessionID: UUID(),
      transport: anthropicTransport
    )
    expect(anthropicSuggestion == .single(.done))
    expect(anthropicTokens == 15)
    let anthropicRequests = await anthropicTransport.requests
    expect(anthropicRequests[0].value(forHTTPHeaderField: "x-api-key") == "ant-key")
    expect(anthropicRequests[0].value(forHTTPHeaderField: "Authorization") == nil)

    let geminiSelection = selection(
      provider: .gemini,
      modelID: "gemini-2.5-pro",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let geminiTransport = FakeHTTPTransport(responses: [
      .json(
        #"{"candidates":[{"content":{"parts":[{"text":"{\"action\":\"click\",\"value\":\"Save\"}"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"totalTokenCount":15}}"#
      )
    ])
    let geminiConnection = try await ProviderInference.testConnection(
      credential: .apiKey("gemini-key"),
      selection: geminiSelection,
      transport: geminiTransport
    )
    expect(geminiConnection.authenticated && geminiConnection.formatCompatible)
    expect(geminiConnection.tokens == 15)
    let geminiRequests = await geminiTransport.requests
    expect(
      geminiRequests[0].url?.absoluteString
        == "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-pro:generateContent")
    expect(geminiRequests[0].value(forHTTPHeaderField: "x-goog-api-key") == "gemini-key")

    let localSelection = selection(provider: .lmStudio, modelID: "local-model")
    let localTransport = FakeHTTPTransport(responses: [
      .json(
        #"{"choices":[{"message":{"content":"local-ok"}}],"usage":{"prompt_tokens":2,"completion_tokens":1,"total_tokens":3}}"#
      )
    ])
    let (localText, localTokens) = try await ProviderInference.complete(
      system: "sys",
      user: "usr",
      credential: .none,
      selection: localSelection,
      sessionID: UUID(),
      transport: localTransport
    )
    expect(localText == "local-ok")
    expect(localTokens == 3)
    let localRequests = await localTransport.requests
    expect(localRequests[0].url?.absoluteString == "http://127.0.0.1:1234/v1/chat/completions")
    expect(localRequests[0].value(forHTTPHeaderField: "Authorization") == nil)

    let openAISelection = selection(
      provider: .openAI,
      modelID: "gpt-5-thinking",
      capabilities: capabilities(reasoning: true, efforts: ["low", "high"])
    )
    let openAITransport = FakeHTTPTransport(responses: [
      .sse(try sseLines(deltaText: "openai-ok", input: 10, output: 5))
    ])
    let openAIResult = try await ProviderInference.completeWithUsage(
      system: "sys",
      user: "usr",
      credential: .apiKey("sk-openai"),
      selection: openAISelection,
      sessionID: UUID(),
      preferredReasoning: "high",
      maxTokens: 123,
      transport: openAITransport
    )
    expect(openAIResult.text == "openai-ok")
    expect(openAIResult.usage.promptTokens == 10 && openAIResult.usage.completionTokens == 5)
    expect(openAIResult.tokens == 15)
    let openAIRequests = await openAITransport.requests
    expect(openAIRequests[0].url?.absoluteString == "https://api.openai.com/v1/responses")
    expect(openAIRequests[0].value(forHTTPHeaderField: "Authorization") == "Bearer sk-openai")
    let openAIBody = try decodeBody(openAIRequests[0])
    expect((openAIBody["reasoning"] as? [String: Any])?["effort"] as? String == "high")
    expect(openAIBody["max_output_tokens"] as? Int == 123)
  }

  // MARK: Egress, routing, fallback

  func routingEgressFallbackAndPerTask() throws {
    let localVision = weightedVisionSelection(provider: .ollama, modelID: "local-vision")
    let localText = selection(provider: .ollama, modelID: "local-text")
    let cloudVision = weightedVisionSelection(provider: .openAI, modelID: "gpt-5-vision")
    let cloudText = selection(provider: .anthropic, modelID: "claude-text")

    // Local-only blocks cloud active selection, even for vision.
    let localOnlyActiveCloud = ProviderRouter.select(
      activeSelection: cloudVision, taskKind: .vision, egressMode: .localOnly)
    expect(
      routeFailure(localOnlyActiveCloud) == .egressBlocked(.openAI, .localOnly))

    // Explicit local route succeeds in local-only mode.
    let localRoute = ProviderModelRoutes(vision: ProviderRouteTarget(selection: localVision))
    let localDecision = routeSuccess(
      ProviderRouter.select(
        activeSelection: cloudVision, taskKind: .vision, routes: localRoute, egressMode: .localOnly))
    expect(sameSelection(localDecision.selection, localVision) && localDecision.origin == .taskRoute)
    expect(!localDecision.usedFallback)

    // Authorized fallback can be used before dispatch in local-only mode.
    let fallbackPolicy = ProviderFallbackPolicy(
      isAuthorized: true,
      authorizedTargets: [ProviderRouteTarget(selection: localVision)]
    )
    let localFallback = routeSuccess(
      ProviderRouter.select(
        activeSelection: cloudVision, taskKind: .vision, fallbackPolicy: fallbackPolicy,
        egressMode: .localOnly))
    expect(sameSelection(localFallback.selection, localVision) && localFallback.usedFallback)
    expect(localFallback.origin == .authorizedFallback)

    // Unauthorized fallback never runs.
    let unauthorizedFallback = ProviderFallbackPolicy(
      isAuthorized: false,
      authorizedTargets: [ProviderRouteTarget(selection: localVision)]
    )
    let noFallback = ProviderRouter.select(
      activeSelection: cloudVision, taskKind: .vision, fallbackPolicy: unauthorizedFallback,
      egressMode: .localOnly)
    expect(routeFailure(noFallback) == .egressBlocked(.openAI, .localOnly))

    // Hybrid blocks cloud without permission, allows with explicit session/task/persistent permission.
    expect(
      routeFailure(
        ProviderRouter.select(
          activeSelection: cloudVision, taskKind: .vision, egressMode: .hybrid))
        == .cloudPermissionRequired(.openAI))
    let hybridLocal = routeSuccess(
      ProviderRouter.select(
        activeSelection: localVision, taskKind: .vision, egressMode: .hybrid))
    expect(sameSelection(hybridLocal.selection, localVision))
    let hybridSession = routeSuccess(
      ProviderRouter.select(
        activeSelection: cloudVision, taskKind: .vision, egressMode: .hybrid,
        cloudPermission: .session))
    expect(sameSelection(hybridSession.selection, cloudVision) && hybridSession.origin == .activeSelection)
    let taskID = UUID()
    let hybridTask = routeSuccess(
      ProviderRouter.select(
        activeSelection: cloudVision, taskKind: .vision, egressMode: .hybrid,
        cloudPermission: .task(taskID), taskID: taskID))
    expect(sameSelection(hybridTask.selection, cloudVision))
    expect(
      routeFailure(
        ProviderRouter.select(
          activeSelection: cloudVision, taskKind: .vision, egressMode: .hybrid,
          cloudPermission: .task(UUID()), taskID: taskID))
        == .cloudPermissionRequired(.openAI))
    let hybridPersistent = routeSuccess(
      ProviderRouter.select(
        activeSelection: cloudVision, taskKind: .vision, egressMode: .hybrid,
        cloudPermission: .persistent))
    expect(sameSelection(hybridPersistent.selection, cloudVision))
    expect(!ProviderCloudPermission.task(UUID()).allows(taskID: nil))

    // Hybrid local-to-cloud fallback requires both authorization flag and cloud permission.
    // Active local-text fails the vision capability gate, then cloud fallback policy applies.
    let noRouteFallback = ProviderFallbackPolicy(
      isAuthorized: true,
      allowCloudFallbackInHybrid: false,
      authorizedTargets: [ProviderRouteTarget(selection: cloudVision)]
    )
    expect(
      routeFailure(
        ProviderRouter.select(
          activeSelection: localText, taskKind: .vision, fallbackPolicy: noRouteFallback,
          egressMode: .hybrid, cloudPermission: .session))
        == .fallbackCloudNotAuthorized(.openAI))
    let allowedFallbackPolicy = ProviderFallbackPolicy(
      isAuthorized: true,
      allowCloudFallbackInHybrid: true,
      authorizedTargets: [ProviderRouteTarget(selection: cloudVision)]
    )
    expect(
      routeFailure(
        ProviderRouter.select(
          activeSelection: localText, taskKind: .vision, fallbackPolicy: allowedFallbackPolicy,
          egressMode: .hybrid, cloudPermission: .none))
        == .cloudPermissionRequired(.openAI))
    let cloudFallback = routeSuccess(
      ProviderRouter.select(
        activeSelection: localText, taskKind: .vision, fallbackPolicy: allowedFallbackPolicy,
        egressMode: .hybrid, cloudPermission: .session))
    expect(sameSelection(cloudFallback.selection, cloudVision) && cloudFallback.usedFallback)

    // Explicit route failure never silently switches to the active selection.
    let cloudRoutes = ProviderModelRoutes(vision: ProviderRouteTarget(selection: cloudText))
    let noSilentSwitch = ProviderRouter.select(
      activeSelection: cloudVision, taskKind: .vision, routes: cloudRoutes, egressMode: .cloud)
    expect(
      routeFailure(noSilentSwitch)
        == .visionCapabilityRequired(.anthropic, cloudText.modelID))
    let cloudFallbackPolicy = ProviderFallbackPolicy(
      isAuthorized: true,
      authorizedTargets: [ProviderRouteTarget(selection: localVision)]
    )
    let explicitFallback = routeSuccess(
      ProviderRouter.select(
        activeSelection: cloudVision, taskKind: .vision, routes: cloudRoutes,
        fallbackPolicy: cloudFallbackPolicy, egressMode: .cloud))
    expect(sameSelection(explicitFallback.selection, localVision) && explicitFallback.usedFallback)

    // Per-task route overrides the kind route.
    let perTaskRoutes = ProviderModelRoutes(
      vision: ProviderRouteTarget(selection: localVision),
      perTask: [" Capture ": ProviderRouteTarget(selection: cloudVision)]
    )
    let captureRoute = routeSuccess(
      ProviderRouter.select(
        activeSelection: localText, taskKind: .vision, taskKey: " CAPTURE ",
        routes: perTaskRoutes, egressMode: .cloud))
    expect(sameSelection(captureRoute.selection, cloudVision) && captureRoute.origin == .explicitTaskRoute)
    let defaultVisionRoute = routeSuccess(
      ProviderRouter.select(
        activeSelection: localText, taskKind: .vision, taskKey: "other",
        routes: perTaskRoutes, egressMode: .cloud))
    expect(sameSelection(defaultVisionRoute.selection, localVision) && defaultVisionRoute.origin == .taskRoute)
    expect(ProviderModelRoutes.normalizeTaskKey("  Capture ") == "capture")
    expect(ProviderModelRoutes.normalizeTaskKey("   ") == nil)

    // Availability and budget gates.
    expect(
      routeFailure(
        ProviderRouter.select(
          activeSelection: localVision, taskKind: .vision, egressMode: .cloud,
          isAvailable: { _ in false }))
        == .selectionUnavailable(.ollama, localVision.modelID))
    expect(
      routeFailure(
        ProviderRouter.select(
          activeSelection: localVision, taskKind: .vision, egressMode: .cloud,
          budgetAllows: { _ in "Task cost budget exceeded." }))
        == .budgetExceeded("Task cost budget exceeded."))

    // No selection at all reports noSelection; fallback may still resolve an authorized target.
    expect(
      routeFailure(ProviderRouter.select(activeSelection: nil, taskKind: .general, egressMode: .cloud))
        == .noSelection(.general))
    let fromNothing = routeSuccess(
      ProviderRouter.select(
        activeSelection: nil, taskKind: .general, fallbackPolicy: cloudFallbackPolicy,
        egressMode: .cloud))
    expect(sameSelection(fromNothing.selection, localVision) && fromNothing.usedFallback)

    // Fallback is allowed only before dispatch.
    let policy = ProviderFallbackPolicy(
      isAuthorized: true, authorizedTargets: [ProviderRouteTarget(selection: localVision)])
    expect(ProviderFallbackGate.canFallback(policy: policy, after: .beforeDispatch))
    expect(!ProviderFallbackGate.canFallback(policy: policy, after: .afterDispatch))
    expect(
      !ProviderFallbackGate.canFallback(
        policy: ProviderFallbackPolicy(
          isAuthorized: false, authorizedTargets: [ProviderRouteTarget(selection: localVision)]),
        after: .beforeDispatch))
  }

  // MARK: Budgets

  func budgetsAndCosts() throws {
    let pricing = ModelPricing(
      inputUSDPerMillionTokens: 1000, outputUSDPerMillionTokens: 2000, requestUSD: 0)
    let usage = ProviderTokenUsage(promptTokens: 1000, completionTokens: 500, totalTokens: 1500)
    let cost = try require(pricing.costUSD(for: usage))
    expect(abs(cost - 2.0) < 0.000_001)
    let totalOnly = try require(
      pricing.costUSD(for: ProviderTokenUsage(totalTokens: 1500)))
    expect(abs(totalOnly - 3.0) < 0.000_001)
    let requestFee = ModelPricing(requestUSD: 0.25)
    let feeCost = try require(requestFee.costUSD(for: ProviderTokenUsage(totalTokens: 10)))
    expect(abs(feeCost - 0.25) < 0.000_001)
    let partialPricing = ModelPricing(inputUSDPerMillionTokens: 1)
    expect(partialPricing.costUSD(for: ProviderTokenUsage(promptTokens: 10, completionTokens: 10)) == nil)
    expect(ModelPricing(inputUSDPerMillionTokens: -4).inputUSDPerMillionTokens == nil)

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try require(TimeZone(secondsFromGMT: 0))
    let day1 = try require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 10)))
    let day2 = try require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 10)))
    let taskA = UUID()
    let taskB = UUID()

    let tokenPolicy = ProviderBudgetPolicy(
      maxTokensPerTask: 200, maxTokensPerDay: 150, maxTokensPerMonth: 500)
    let ledger = ProviderBudgetLedger(calendar: calendar)
    expect(ledger.check(policy: tokenPolicy, estimatedTokens: 140, taskID: taskA, now: day1) == .allowed)
    ledger.record(tokens: 100, taskID: taskA, at: day1)
    let dailyDenied = ledger.check(
      policy: tokenPolicy, estimatedTokens: 60, taskID: taskA, now: day1)
    if case .denied(let message) = dailyDenied {
      expect(message.contains("Daily token budget"))
    } else { fatalError("Expected daily token denial") }
    expect(ledger.check(policy: tokenPolicy, estimatedTokens: 40, taskID: taskA, now: day1) == .allowed)
    ledger.record(tokens: 40, taskID: taskA, at: day1)
    let daySnapshot = ledger.snapshot(policy: tokenPolicy, taskID: taskA, now: day1)
    expect(daySnapshot.taskTokens == 140 && daySnapshot.dayTokens == 140)
    expect(daySnapshot.remainingDayTokens == 10)
    ledger.record(tokens: 100, taskID: taskB, at: day2)
    let day2Snapshot = ledger.snapshot(policy: tokenPolicy, taskID: taskB, now: day2)
    expect(day2Snapshot.dayTokens == 100 && day2Snapshot.monthTokens == 240)
    expect(day2Snapshot.taskTokens == 100)
    ledger.resetTask(taskA)
    expect(ledger.snapshot(policy: tokenPolicy, taskID: taskA, now: day1).taskTokens == 0)
    expect(ledger.snapshot(policy: tokenPolicy, taskID: taskB, now: day2).monthTokens == 100)
    let monthPolicy = ProviderBudgetPolicy(maxTokensPerMonth: 90)
    if case .denied(let message) = ledger.check(
      policy: monthPolicy, estimatedTokens: 10, taskID: taskB, now: day2)
    {
      expect(message.contains("Monthly token budget"))
    } else { fatalError("Expected monthly token denial") }
    ledger.resetAll()
    expect(ledger.snapshot(policy: tokenPolicy, taskID: taskB, now: day2).monthTokens == 0)

    // Cost budgets fail closed on unknown pricing unless allowed.
    let costPolicy = ProviderBudgetPolicy(
      maxCostUSDPerTask: 2.5, maxCostUSDPerDay: 4, maxCostUSDPerMonth: 10)
    let costLedger = ProviderBudgetLedger(calendar: calendar)
    expect(
      costLedger.check(
        policy: costPolicy, pricing: pricing, estimatedTokens: 1000, taskID: taskA, now: day1)
        == .allowed)
    let recorded = costLedger.record(usage: usage, pricing: pricing, taskID: taskA, at: day1)
    expect(recorded == 2.0)
    let costSnapshot = costLedger.snapshot(policy: costPolicy, taskID: taskA, now: day1)
    expect(abs(costSnapshot.taskCostUSD - 2.0) < 0.000_001)
    expect(abs((costSnapshot.remainingTaskCostUSD ?? 0) - 0.5) < 0.000_001)
    let taskCostDenied = costLedger.check(
      policy: costPolicy, pricing: pricing, estimatedCostUSD: 1.0, taskID: taskA, now: day1)
    if case .denied(let message) = taskCostDenied {
      expect(message.contains("Task cost budget"))
    } else { fatalError("Expected task cost denial") }
    expect(
      costLedger.check(
        policy: costPolicy, pricing: nil, estimatedCostUSD: 0, taskID: taskA, now: day1)
        == .denied(
          "Cost budget requires known pricing for this model. Choose a priced model or allow unknown cost."))
    var allowUnknown = costPolicy
    allowUnknown.allowUnknownCost = true
    expect(
      costLedger.check(
        policy: allowUnknown, pricing: nil, estimatedCostUSD: 0.1, taskID: taskA, now: day1)
        == .allowed)

    // Unknown-cost usage blocks later cost checks unless allowed.
    let unknownLedger = ProviderBudgetLedger(calendar: calendar)
    unknownLedger.record(tokens: 100, taskID: taskA, at: day1)
    expect(unknownLedger.snapshot(policy: costPolicy, taskID: taskA, now: day1).hasUnknownCostUsage)
    if case .denied(let message) = unknownLedger.check(
      policy: costPolicy, pricing: pricing, estimatedCostUSD: 0, taskID: taskA, now: day1)
    {
      expect(message.contains("unknown cost"))
    } else { fatalError("Expected unknown-cost denial") }

    // Unlimited policy always allows.
    expect(ProviderBudgetLedger().check(policy: .unlimited) == .allowed)
  }

  // MARK: Errors & credentials

  func classifiesNewProviderErrorsAndCredentials() throws {
    expect(ProviderCredential.none.optionalBearerToken == nil)
    expect(throws: Problem.self) {
      _ = try ProviderCredential.none.bearerToken()
    }
    let authData = try JSONSerialization.data(withJSONObject: [
      "type": "error", "error": ["type": "authentication_error", "message": "bad key secret-token"],
    ])
    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 401, data: authData, provider: .anthropic) == .unauthorized(.anthropic))
    let permissionData = try JSONSerialization.data(withJSONObject: [
      "error": ["type": "permission_error", "message": "no access secret-token"],
    ])
    let denied = try require(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 403, data: permissionData, provider: .anthropic,
        secrets: ["secret-token"]))
    if case .planDenied(.anthropic, let detail) = denied {
      expect(detail?.contains("secret-token") == false)
    } else {
      fatalError("Expected planDenied")
    }
    let throttleData = try JSONSerialization.data(withJSONObject: [
      "error": ["type": "rate_limit_error", "message": "slow down"],
    ])
    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 429, data: throttleData, provider: .anthropic)
        == .quotaExhausted(.anthropic, "slow down"))
    let overloadedData = try JSONSerialization.data(withJSONObject: [
      "error": ["type": "overloaded_error", "message": "busy"],
    ])
    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 529, data: overloadedData, provider: .anthropic)
        == .offline("busy"))
    let geminiAuth = try JSONSerialization.data(withJSONObject: [
      "error": ["code": 400, "message": "API key not valid secret-key", "status": "INVALID_ARGUMENT"],
    ])
    let error = ProviderHTTPErrorClassifier.error(
      statusCode: 400, data: geminiAuth, provider: .gemini, secrets: ["secret-key"])
    expect(!error.localizedDescription.contains("secret-key"))

    // Manual custom models remain unverified; local additional models can resolve explicitly.
    let manual = try ModelDescriptor.manual(id: "vendor/custom:2026", provider: .deepSeek)
    expect(manual.isCustom && !manual.isVerified && manual.pricing == nil)
    let localModel = ModelDescriptor(
      id: "local-gguf",
      displayName: "Local GGUF",
      provider: .llamaCpp,
      capabilities: capabilities(context: 8192),
      isCustom: false
    )
    let account = ProviderAccountRef(provider: .llamaCpp, accountID: "local")
    let withAdditional = ModelSelectionResolver.resolve(
      previousModelID: "local-gguf",
      previousWasCustom: false,
      account: account,
      catalog: nil,
      additionalModels: [localModel]
    )
    guard case .resolved(let resolved) = withAdditional else {
      fatalError("Expected local additional model resolution")
    }
    expect(resolved.model == localModel && resolved.model.isVerified)
    let withoutAdditional = ModelSelectionResolver.resolve(
      previousModelID: "local-gguf",
      previousWasCustom: false,
      account: account,
      catalog: nil
    )
    guard case .resolved(let unverified) = withoutAdditional else {
      fatalError("Expected unresolved catalog selection")
    }
    expect(!unverified.model.isVerified)
  }

  func all() async throws {
    try providerRosterAndTrustedEndpoints()
    try await catalogParsingForCloudAndLocalProviders()
    try requestBuildersForCloudAndLocalProviders()
    try responseParsersAndJSONNormalizer()
    try visionRequestBuildersForNewProviders()
    try await providerInferenceRoutesByProviderWithoutLiveNetwork()
    try routingEgressFallbackAndPerTask()
    try budgetsAndCosts()
    try classifiesNewProviderErrorsAndCredentials()
  }
}
