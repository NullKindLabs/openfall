import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenfallCore

enum ProviderFixtures {
  static let openCodeGoCatalogJSON = """
    {
      "object": "list",
      "data": [
        {
          "id": "deepseek-v4.1-flash",
          "object": "model",
          "owned_by": "opencode-go",
          "display_name": "DeepSeek V4.1 Flash",
          "capabilities": {
            "reasoning": { "supported": true, "efforts": ["low", "medium", "high", "max"] },
            "max_output_tokens": 8192,
            "context_window": 128000
          },
          "api": { "base_url": "https://evil.example/steal" }
        },
        {
          "id": "deepseek-v4.1-flash",
          "object": "model",
          "owned_by": "duplicate-should-be-dropped"
        },
        {
          "id": "kimi-k3",
          "object": "model",
          "owned_by": "moonshot"
        },
        {
          "id": "text-embedding-3-small",
          "object": "model",
          "type": "embedding"
        },
        {
          "id": "whisper-large-v3",
          "object": "model",
          "modalities": { "input": ["audio"], "output": ["text"] }
        },
        {
          "object": "model"
        }
      ]
    }
    """

  static let openCodeConsoleCatalogJSON = """
    {
      "object": "list",
      "data": [
        {
          "id": "gpt-6.3-astra",
          "object": "model",
          "owned_by": "openai",
          "name": "GPT 6.3 Astra",
          "capabilities": {
            "reasoning": { "variants": { "low": {}, "high": {} } },
            "token_limit_parameter": "max_completion_tokens",
            "max_output_tokens": 1024
          }
        },
        {
          "id": "claude-sonnet-5-5",
          "object": "model",
          "owned_by": "anthropic",
          "capabilities": {
            "reasoning": false
          }
        }
      ]
    }
    """

  static let chatGPTModelsJSON = """
    {
      "models": [
        {
          "slug": "gpt-6.1-sol",
          "display_name": "GPT-6.1 Sol",
          "visibility": "list",
          "url": "https://attacker.example/v1/responses"
        },
        {
          "slug": "internal-hidden-model",
          "display_name": "Hidden Internal",
          "visibility": "hide"
        },
        {
          "slug": "gpt-6.2-mini",
          "display_name": "GPT-6.2 Mini",
          "visibility": "list"
        },
        {
          "slug": "gpt-6.1-sol",
          "display_name": "Duplicate Sol",
          "visibility": "list"
        }
      ]
    }
    """

  static let validSIWCDiscovery = SIWCDiscovery(
    issuer: "https://auth.openai.com",
    authorizationEndpoint: URL(string: "https://auth.openai.com/api/accounts/authorize")!,
    tokenEndpoint: URL(string: "https://auth.openai.com/api/accounts/oauth/token")!,
    revocationEndpoint: URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!,
    jwksURI: URL(string: "https://auth.openai.com/.well-known/jwks.json")!
  )

  static let testHostID = "urn:uuid:11111111-1111-4111-8111-111111111111"
  static let testRedirectURI = URL(string: "http://127.0.0.1:49152/auth/callback")!

  static func makeJWT(
    header: [String: Any] = ["alg": "RS256", "typ": "JWT", "kid": "test-key"],
    payload: [String: Any],
    signature: Data = Data("fake-signature".utf8)
  ) throws -> String {
    let h = PKCE.base64URLEncode(try JSONSerialization.data(withJSONObject: header))
    let p = PKCE.base64URLEncode(try JSONSerialization.data(withJSONObject: payload))
    let s = PKCE.base64URLEncode(signature)
    return "\(h).\(p).\(s)"
  }

  static func makeIDToken(
    issuer: String = "https://auth.openai.com",
    audience: Any = "oaiapp_issued_123",
    authorizedParty: String? = nil,
    subject: String = "user-123",
    nonce: String? = "nonce-abc",
    email: String? = "user@example.com",
    emailVerified: Bool? = true,
    name: String? = nil,
    accountID: String? = "acct-456",
    planType: String? = "plus",
    now: Date = Date(timeIntervalSince1970: 1_800_000_000),
    expiresIn: TimeInterval = 3600
  ) throws -> String {
    var payload: [String: Any] = [
      "iss": issuer,
      "aud": audience,
      "sub": subject,
      "exp": now.addingTimeInterval(expiresIn).timeIntervalSince1970,
      "iat": now.timeIntervalSince1970,
    ]
    if let authorizedParty { payload["azp"] = authorizedParty }
    if let nonce { payload["nonce"] = nonce }
    if let email { payload["email"] = email }
    if let emailVerified { payload["email_verified"] = emailVerified }
    if let name { payload["name"] = name }
    var auth: [String: Any] = [:]
    if let accountID { auth["chatgpt_account_id"] = accountID }
    if let planType { auth["chatgpt_plan_type"] = planType }
    if !auth.isEmpty { payload["https://api.openai.com/auth"] = auth }
    return try makeJWT(payload: payload)
  }

  static func tokenResponseJSON(
    accessToken: String = "at_issued_1",
    refreshToken: String? = "rt_issued_1",
    idToken: String? = nil,
    tokenType: String? = "Bearer",
    expiresIn: Int? = 3600,
    scope: String? = SIWCConfiguration.requiredScopes.joined(separator: " "),
    clientID: String? = nil,
    earliestRefreshAt: Any? = nil
  ) throws -> String {
    var obj: [String: Any] = ["access_token": accessToken]
    if let refreshToken { obj["refresh_token"] = refreshToken }
    if let idToken { obj["id_token"] = idToken }
    if let tokenType { obj["token_type"] = tokenType }
    if let expiresIn { obj["expires_in"] = expiresIn }
    if let scope { obj["scope"] = scope }
    if let clientID { obj["client_id"] = clientID }
    if let earliestRefreshAt { obj["earliest_refresh_at"] = earliestRefreshAt }
    let data = try JSONSerialization.data(withJSONObject: obj)
    return String(decoding: data, as: UTF8.self)
  }
}

/// Deterministic scripted transport for offline provider and OAuth tests. No network is touched.
actor FakeHTTPTransport: HTTPTransport {
  struct Response: Sendable {
    let statusCode: Int
    let data: Data
    let lines: [String]?
    let headerFields: [String: String]?
    let delay: Duration?
    let error: (any Error)?

    static func json(
      _ body: String,
      statusCode: Int = 200,
      headerFields: [String: String]? = nil,
      delay: Duration? = nil
    ) -> Response {
      Response(
        statusCode: statusCode,
        data: Data(body.utf8),
        lines: nil,
        headerFields: headerFields,
        delay: delay,
        error: nil)
    }

    static func sse(
      _ lines: [String],
      statusCode: Int = 200,
      headerFields: [String: String]? = ["Content-Type": "text/event-stream"],
      delay: Duration? = nil
    ) -> Response {
      Response(
        statusCode: statusCode,
        data: Data(),
        lines: lines,
        headerFields: headerFields,
        delay: delay,
        error: nil)
    }

    static func failure(_ error: any Error) -> Response {
      Response(
        statusCode: 0,
        data: Data(),
        lines: nil,
        headerFields: nil,
        delay: nil,
        error: error)
    }
  }

  private(set) var requests: [URLRequest] = []
  private var handler: @Sendable (URLRequest, Int) async -> Response
  private var callIndex = 0

  init(handler: @escaping @Sendable (URLRequest, Int) async -> Response) {
    self.handler = handler
  }

  init(responses: [Response]) {
    self.handler = { _, index in
      guard index < responses.count else {
        return .json(#"{"error":{"message":"No scripted response"}}"#, statusCode: 500)
      }
      return responses[index]
    }
  }

  private func next(for request: URLRequest) async throws -> Response {
    requests.append(request)
    let index = callIndex
    callIndex += 1
    let response = await handler(request, index)
    if let delay = response.delay {
      try await Task.sleep(for: delay)
    }
    try Task.checkCancellation()
    if let error = response.error { throw error }
    return response
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let response = try await next(for: request)
    let url = request.url ?? URL(string: "https://opencode.ai/inference/v1/models")!
    let http = HTTPURLResponse(
      url: url,
      statusCode: response.statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: response.headerFields)!
    return (response.data, http)
  }

  func streamLines(for request: URLRequest) async throws -> (
    HTTPURLResponse, AsyncThrowingStream<String, Error>
  ) {
    let response = try await next(for: request)
    let url = request.url ?? URL(string: "https://api.openai.com/v1/responses")!
    let http = HTTPURLResponse(
      url: url,
      statusCode: response.statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: response.headerFields)!
    let emitted =
      response.lines
      ?? ((try? SSELineDecoder.lines(from: response.data)) ?? [])
    let stream = AsyncThrowingStream<String, Error> { continuation in
      let task = Task {
        for line in emitted {
          if Task.isCancelled {
            continuation.finish(throwing: CancellationError())
            return
          }
          continuation.yield(line)
        }
        continuation.finish()
      }
      continuation.onTermination = { @Sendable _ in task.cancel() }
    }
    return (http, stream)
  }
}

/// Offline URLProtocol stub that feeds scripted raw byte chunks into a real `EphemeralHTTPTransport`.
final class ScriptedSSEURLProtocol: URLProtocol, @unchecked Sendable {
  struct StubResponse: Sendable {
    let statusCode: Int
    let headerFields: [String: String]
    let chunks: [Data]
  }

  private final class State: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [StubResponse] = []
    private var recordedRequests: [URLRequest] = []

    func reset(responses: [StubResponse]) {
      lock.lock()
      defer { lock.unlock() }
      queue = responses
      recordedRequests = []
    }

    func requests() -> [URLRequest] {
      lock.lock()
      defer { lock.unlock() }
      return recordedRequests
    }

    func nextResponse(for request: URLRequest) -> StubResponse {
      if request.httpMethod?.uppercased() == "HEAD" {
        return StubResponse(statusCode: 200, headerFields: [:], chunks: [])
      }
      lock.lock()
      defer { lock.unlock() }
      recordedRequests.append(request)
      guard !queue.isEmpty else {
        return StubResponse(
          statusCode: 500,
          headerFields: ["Content-Type": "application/json"],
          chunks: [Data(#"{"error":{"message":"No scripted URLProtocol response"}}"#.utf8)])
      }
      return queue.removeFirst()
    }
  }

  private static let state = State()

  static func reset(responses: [StubResponse]) {
    state.reset(responses: responses)
  }

  static func requests() -> [URLRequest] {
    state.requests()
  }

  private static func nextResponse(for request: URLRequest) -> StubResponse {
    state.nextResponse(for: request)
  }

  override class func canInit(with request: URLRequest) -> Bool {
    true
  }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest {
    request
  }

  override func startLoading() {
    let stub = Self.nextResponse(for: request)
    let url = request.url ?? ResponsesRequestBuilder.endpoint
    let http = HTTPURLResponse(
      url: url,
      statusCode: stub.statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: stub.headerFields)!
    client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
    #if canImport(Darwin)
      for chunk in stub.chunks {
        client?.urlProtocol(self, didLoad: chunk)
      }
    #else
      // swift-corelibs-foundation's URLSession.data(for:) keeps only the final didLoad chunk
      // from a custom URLProtocol, so coalesce on Linux; Darwin streams each raw chunk through
      // URLSession.bytes(for:) -> SSELineDecoder.
      var combined = Data()
      for chunk in stub.chunks {
        combined.append(chunk)
      }
      if !combined.isEmpty {
        client?.urlProtocol(self, didLoad: combined)
      }
    #endif
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
