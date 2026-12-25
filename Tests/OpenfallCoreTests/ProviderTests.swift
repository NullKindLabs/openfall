import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenfallCore

struct ProviderTests {
  private let sampleContext = Context(
    goal: "Select the button to save my Swift source code edits",
    app: "TextEdit",
    buttons: ["Cancel", "Save"],
    history: []
  )

  func parsesTwoCatalogsAndFiltersDefensively() throws {
    let goModels = try ModelCatalogParser.parse(
      data: Data(ProviderFixtures.openCodeGoCatalogJSON.utf8), provider: .go)
    expect(goModels.map(\.id) == ["deepseek-v4.1-flash", "kimi-k3"])
    expect(goModels[0].displayName == "DeepSeek V4.1 Flash")
    expect(goModels[0].capabilities.supportsReasoning)
    expect(goModels[0].capabilities.reasoningEfforts == ["low", "medium", "high", "max"])
    expect(goModels[0].capabilities.maxOutputTokens == 8192)
    // Missing optional metadata on kimi-k3 must be tolerated without guessing reasoning.
    expect(goModels[1].displayName == "kimi-k3")
    expect(!goModels[1].capabilities.supportsReasoning)
    expect(goModels[1].capabilities.reasoningEfforts.isEmpty)
    expect(goModels[1].isVerified)
    expect(goModels[1].matches(search: "KIMI"))

    let consoleModels = try ModelCatalogParser.parse(
      data: Data(ProviderFixtures.openCodeConsoleCatalogJSON.utf8), provider: .console)
    expect(consoleModels.map(\.id) == ["gpt-6.3-astra", "claude-sonnet-5-5"])
    expect(consoleModels[0].displayName == "GPT 6.3 Astra")
    expect(consoleModels[0].capabilities.tokenLimitParameter == .maxCompletionTokens)
    expect(consoleModels[0].capabilities.maxOutputTokens == 1024)
    expect(consoleModels[0].capabilities.reasoningEfforts == ["low", "high"])
    expect(!consoleModels[1].capabilities.supportsReasoning)

    let chatGPTModels = try ModelCatalogParser.parse(
      data: Data(ProviderFixtures.chatGPTModelsJSON.utf8), provider: .chatGPT)
    // Preserves server order, filters visibility == "list", deduplicates by slug.
    expect(chatGPTModels.map(\.id) == ["gpt-6.1-sol", "gpt-6.2-mini"])
    expect(chatGPTModels[0].displayName == "GPT-6.1 Sol")
    expect(chatGPTModels[0].transport == .responses)
  }

  func rejectsMalformedAndEmptyCatalogs() {
    expect(throws: CatalogError.self) {
      _ = try ModelCatalogParser.parse(data: Data("not-json".utf8), provider: .go)
    }
    expect(throws: CatalogError.self) {
      _ = try ModelCatalogParser.parse(data: Data(#"{"unexpected":[]}"#.utf8), provider: .go)
    }
    do {
      _ = try ModelCatalogParser.parse(data: Data(#"{"data":[]}"#.utf8), provider: .go)
      fatalError("Expected noModels")
    } catch let error as CatalogError {
      expect(error == .noModels(.go))
    } catch {
      fatalError("Unexpected error: \(error)")
    }
    do {
      _ = try ModelCatalogParser.parse(
        data: Data(#"{"models":[{"slug":"x","visibility":"hide"}]}"#.utf8), provider: .chatGPT)
      fatalError("Expected noModels")
    } catch let error as CatalogError {
      expect(error == .noModels(.chatGPT))
    } catch {
      fatalError("Unexpected error: \(error)")
    }
  }

  func buildsPayloadsWithSelectedModelAndAdaptedOptions() throws {
    let consoleModels = try ModelCatalogParser.parse(
      data: Data(ProviderFixtures.openCodeConsoleCatalogJSON.utf8), provider: .console)
    let astra = consoleModels[0]
    let sonnet = consoleModels[1]
    let account = ProviderAccountRef.openCodeDefault(provider: .console)

    // Astra supports ["low", "high"] and uses max_completion_tokens clamped to 1024.
    let astraSel = ModelSelection(account: account, model: astra)
    let astraReq = try Planner.request(
      sampleContext, credential: .apiKey("oc_sk_1234567890"), selection: astraSel, sessionID: UUID())
    // Trusted provider URL is always used, ignoring any arbitrary URL from catalog metadata.
    expect(astraReq.url?.absoluteString == "https://opencode.ai/inference/openai/v1/chat/completions")
    let astraJSON = try require(
      try JSONSerialization.jsonObject(with: try require(astraReq.httpBody)) as? [String: Any])
    expect(astraJSON["model"] as? String == "gpt-6.3-astra")
    expect(astraJSON["reasoning_effort"] as? String == "high")
    expect(astraJSON["max_completion_tokens"] as? Int == 1024)
    expect(astraJSON["max_tokens"] == nil)

    // Sonnet does not advertise reasoning support -> reasoning_effort must be omitted.
    let sonnetSel = ModelSelection(account: account, model: sonnet)
    let sonnetReq = try Planner.suggestRequest(
      sampleContext, credential: .apiKey("oc_sk_1234567890"), selection: sonnetSel, sessionID: UUID())
    let sonnetJSON = try require(
      try JSONSerialization.jsonObject(with: try require(sonnetReq.httpBody)) as? [String: Any])
    expect(sonnetJSON["model"] as? String == "claude-sonnet-5-5")
    expect(sonnetJSON["reasoning_effort"] == nil)
    expect(sonnetJSON["max_tokens"] as? Int == 2048)

    // Manual custom ID preserves exact opaque ID, marks unverified, omits reasoning_effort.
    let custom = try ModelDescriptor.manual(id: "vendor/custom-model:2026-09", provider: .go)
    expect(custom.isCustom && !custom.isVerified)
    let customSel = ModelSelection(account: .openCodeDefault(provider: .go), model: custom)
    expect(customSel.sourceLabel.contains("unverified"))
    let customReq = try Planner.completionRequest(
      system: "sys", user: "usr", credential: .apiKey("oc_sk_1234567890"),
      selection: customSel, sessionID: UUID())
    let customJSON = try require(
      try JSONSerialization.jsonObject(with: try require(customReq.httpBody)) as? [String: Any])
    expect(customJSON["model"] as? String == "vendor/custom-model:2026-09")
    expect(customJSON["reasoning_effort"] == nil)
    expect(customJSON["max_tokens"] as? Int == 4096)

    // Invalid custom IDs are rejected.
    expect(throws: Problem.self) { _ = try ModelDescriptor.manual(id: "   ", provider: .go) }
    expect(throws: Problem.self) { _ = try ModelDescriptor.manual(id: "bad id", provider: .go) }
  }

  func trustsOnlyProviderEndpoints() {
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://opencode.ai/inference/go/v1/models")!, for: .go))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://opencode.ai/inference/v1/models")!, for: .go))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://evil.example/inference/go/v1/models")!, for: .go))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "http://opencode.ai/inference/go/v1/models")!, for: .go))
    expect(
      !TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://user:pass@api.openai.com/v1/models")!, for: .chatGPT))
    expect(
      TrustedEndpointPolicy.isTrusted(
        url: URL(string: "https://api.openai.com/v1/responses")!, for: .chatGPT))
    expect(TrustedEndpointPolicy.isLoopbackRedirectURI(URL(string: "http://127.0.0.1:54321/auth/callback")!))
    expect(TrustedEndpointPolicy.isLoopbackRedirectURI(URL(string: "http://localhost:54321/auth/callback")!))
    expect(!TrustedEndpointPolicy.isLoopbackRedirectURI(URL(string: "https://example.com/auth/callback")!))
    expect(!TrustedEndpointPolicy.isLoopbackRedirectURI(URL(string: "http://0.0.0.0:54321/auth/callback")!))
    expect(TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://127.0.0.1:54321/auth/callback")!))
    expect(!TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://localhost:54321/auth/callback")!))
    expect(!TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://[::1]:54321/auth/callback")!))
    expect(!TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://127.0.0.1/auth/callback")!))
    expect(!TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://127.0.0.1:54321/callback")!))
    expect(!TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://127.0.0.1:54321/auth/callback?x=1")!))
    expect(!TrustedEndpointPolicy.isSIWCRedirectURI(URL(string: "http://127.0.0.1:54321/auth/callback#frag")!))
    expect(ProviderClientIdentity.productName == "Windwake")
    expect(ProviderClientIdentity.userAgent == "Windwake/0.2")
  }

  func classifiesCatalogErrorsAndRedactsSecrets() {
    let secret = "oc_sk_SUPERSECRETVALUE123456"
    let bearer = "Bearer eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature1234"
    let redacted = SecretRedactor.redact(
      "Failed with \(secret) and \(bearer) id_token_hint=secret_hint&login_hint=a%40b.com&state=st1&nonce=n1",
      secrets: [secret])
    expect(!redacted.contains(secret))
    expect(!redacted.contains("signature1234"))
    expect(!redacted.contains("secret_hint"))
    expect(!redacted.contains("a%40b.com"))
    expect(ProviderCredential.apiKey(secret).description.contains("redacted"))
    expect(!ProviderCredential.apiKey(secret).description.contains(secret))

    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 401, data: Data(), provider: .go) == .unauthorized(.go))
    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 403,
        data: Data(#"{"error":{"message":"plan required"}}"#.utf8),
        provider: .go) == .planDenied(.go, "plan required"))
    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 429,
        data: Data(#"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"limit hit"}}"#.utf8),
        provider: .chatGPT) == .quotaExhausted(.chatGPT, "limit hit"))
    expect(
      ProviderHTTPErrorClassifier.classify(
        statusCode: 404,
        data: Data(#"{"error":{"code":"model_not_found"}}"#.utf8),
        provider: .console,
        modelID: "gone-model") == .unavailableModel("gone-model", .console))
  }

  func staleCatalogFetchCannotWinAndErrorsKeepCache() async throws {
    let account = ProviderAccountRef.openCodeDefault(provider: .go)
    let storage = InMemoryCatalogStorage()
    let transport = FakeHTTPTransport { _, index in
      if index == 0 {
        // Older slow fetch returning an outdated catalog.
        return .json(
          #"{"data":[{"id":"stale-model"}]}"#,
          delay: .milliseconds(120)
        )
      }
      // Newer fast fetch returning fresh catalog.
      return .json(ProviderFixtures.openCodeGoCatalogJSON)
    }
    let loader = ModelCatalogLoader(transport: transport, storage: storage, maxAge: 60)

    async let first = loader.load(account: account, credential: .apiKey("k1"), forceRefresh: true)
    try await Task.sleep(for: .milliseconds(15))
    async let second = loader.load(account: account, credential: .apiKey("k2"), forceRefresh: true)

    let (r1, r2) = await (first, second)
    expect(r1.wasSuperseded || r1.snapshot == nil)
    expect(r2.error == nil)
    expect(r2.snapshot?.models.map(\.id) == ["deepseek-v4.1-flash", "kimi-k3"])
    expect(storage.load(for: account)?.models.map(\.id) == ["deepseek-v4.1-flash", "kimi-k3"])

    // Refresh error preserves cached snapshot and marks result stale.
    let failingLoader = ModelCatalogLoader(
      transport: FakeHTTPTransport(responses: [.failure(URLError(.notConnectedToInternet))]),
      storage: storage,
      maxAge: 60
    )
    let offline = await failingLoader.load(
      account: account, credential: .apiKey("k2"), forceRefresh: true)
    expect(offline.snapshot?.models.map(\.id) == ["deepseek-v4.1-flash", "kimi-k3"])
    expect(offline.isStale())
    if case .offline = offline.error { } else { fatalError("Expected offline error") }
  }

  func missingModelDoesNotSilentlySwitch() throws {
    let account = ProviderAccountRef.openCodeDefault(provider: .go)
    let models = try ModelCatalogParser.parse(
      data: Data(ProviderFixtures.openCodeGoCatalogJSON.utf8), provider: .go)
    let snapshot = ModelCatalogSnapshot(account: account, models: models)

    let retained = ModelSelectionResolver.resolve(
      previousModelID: "kimi-k3", previousWasCustom: false, account: account, catalog: snapshot)
    if case .resolved(let selection) = retained {
      expect(selection.modelID == "kimi-k3")
    } else {
      fatalError("Expected retained model")
    }

    let removed = ModelSelectionResolver.resolve(
      previousModelID: "retired-model", previousWasCustom: false, account: account, catalog: snapshot)
    expect(removed == .missingFromCatalog(previousID: "retired-model", provider: .go))

    let customKept = ModelSelectionResolver.resolve(
      previousModelID: "my-private-model", previousWasCustom: true, account: account, catalog: snapshot)
    if case .resolved(let selection) = customKept {
      expect(selection.modelID == "my-private-model" && selection.model.isCustom)
    } else {
      fatalError("Expected custom model to stay")
    }
  }

  @MainActor
  func activeRunKeepsImmutableSelectionAndConnectionDistinguishesFormat() async throws {
    let account = ProviderAccountRef.openCodeDefault(provider: .console)
    let models = try ModelCatalogParser.parse(
      data: Data(ProviderFixtures.openCodeConsoleCatalogJSON.utf8), provider: .console)
    let selected = ModelSelection(account: account, model: models[1])

    // 1. Preview + Connection test: auth succeeds + format compatible.
    let okTransport = FakeHTTPTransport(responses: [
      .json(
        #"{"choices":[{"message":{"content":"{\"action\":\"click\",\"value\":\"Save\"}"}}],"usage":{"total_tokens":42}}"#
      ),
      .json(
        #"{"choices":[{"message":{"content":"{\"action\":\"click\",\"value\":\"Save\"}"}}],"usage":{"total_tokens":19}}"#
      ),
    ])
    let (suggestion, previewTokens) = try await ProviderInference.suggest(
      sampleContext, credential: .apiKey("oc_sk_key"), selection: selected,
      sessionID: UUID(), transport: okTransport)
    expect(suggestion == .single(.click("Save")) && previewTokens == 42)
    let okConn = try await ProviderInference.testConnection(
      credential: .apiKey("oc_sk_key"), selection: selected, transport: okTransport)
    expect(okConn.authenticated && okConn.formatCompatible && okConn.tokens == 19)

    // 2. Connection test: auth succeeds + format incompatible.
    let badFormatTransport = FakeHTTPTransport(responses: [
      .json(#"{"choices":[{"message":{"content":"Sure! I would click Save."}}],"usage":{"total_tokens":12}}"#)
    ])
    let badConn = try await ProviderInference.testConnection(
      credential: .apiKey("oc_sk_key"), selection: selected, transport: badFormatTransport)
    expect(badConn.authenticated && !badConn.formatCompatible)

    // 3. Invalid output executes zero actions in AgentLoop.
    let world = AgentTestWorld(app: "Notes")
    let invalidBrainTransport = FakeHTTPTransport(responses: [
      .json(#"{"choices":[{"message":{"content":"not-json"}}]}"#),
      .json(#"{"choices":[{"message":{"content":"not-json"}}]}"#),
      .json(#"{"choices":[{"message":{"content":"not-json"}}]}"#),
      .json(#"{"choices":[{"message":{"content":"not-json"}}]}"#),
    ])
    let brain = ProviderBrain(
      selection: selected,
      transport: invalidBrainTransport,
      credentialProvider: { .apiKey("oc_sk_key") }
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Check Notes", granted: ["Notes"], brain: brain)
    for _ in 0..<400 where loop.state.isActive {
      try await Task.sleep(for: .milliseconds(5))
    }
    if case .stopped = loop.state { } else { fatalError("Expected stopped after invalid output") }
    expect(world.performed.isEmpty)
    // Every request carried the immutable captured model ID.
    let sentRequests = await invalidBrainTransport.requests
    expect(sentRequests.count == 4)
    for req in sentRequests {
      let body = try require(
        try JSONSerialization.jsonObject(with: try require(req.httpBody)) as? [String: Any])
      expect(body["model"] as? String == "claude-sonnet-5-5")
      expect(body["reasoning_effort"] == nil)
    }
  }

  @MainActor
  func all() async throws {
    try parsesTwoCatalogsAndFiltersDefensively()
    rejectsMalformedAndEmptyCatalogs()
    try buildsPayloadsWithSelectedModelAndAdaptedOptions()
    trustsOnlyProviderEndpoints()
    classifiesCatalogErrorsAndRedactsSecrets()
    try await staleCatalogFetchCannotWinAndErrorsKeepCache()
    try missingModelDoesNotSilentlySwitch()
    try await activeRunKeepsImmutableSelectionAndConnectionDistinguishesFormat()
  }
}
