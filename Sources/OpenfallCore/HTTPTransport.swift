import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Secret credential kept separate from model selections, catalogs, logs, and UI state.
public enum ProviderCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  case apiKey(String)
  case oauthAccessToken(String)
  /// Local/custom OpenAI-compatible servers may be configured without any credential.
  case none

  public var description: String {
    switch self {
    case .apiKey: "ProviderCredential.apiKey(<redacted>)"
    case .oauthAccessToken: "ProviderCredential.oauthAccessToken(<redacted>)"
    case .none: "ProviderCredential.none"
    }
  }

  public var debugDescription: String { description }

  public func bearerToken() throws -> String {
    let raw: String
    switch self {
    case .apiKey(let value), .oauthAccessToken(let value): raw = value
    case .none: throw Problem(missingMessage)
    }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else {
      throw Problem(missingMessage)
    }
    return trimmed
  }

  /// Optional header token for local/custom servers that may or may not require a key.
  public var optionalBearerToken: String? {
    guard case .apiKey(let value) = self else {
      if case .oauthAccessToken(let value) = self {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        return trimmed
      }
      return nil
    }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
    return trimmed
  }

  private var missingMessage: String {
    switch self {
    case .apiKey: "Enter your OpenCode key."
    case .oauthAccessToken: "Sign in with ChatGPT to continue."
    case .none: "This provider does not need an API key."
    }
  }
}

/// Scrubs tokens, keys, OAuth secrets, and explicit values from diagnostics and errors.
public enum SecretRedactor {
  private static let patterns: [String] = [
    #"(?i)Bearer\s+[A-Za-z0-9\-._~+/]+=*"#,
    #"\boc_sk_[A-Za-z0-9\-_]{8,}\b"#,
    #"\bsk-[A-Za-z0-9\-_]{12,}\b"#,
    #"\beyJ[A-Za-z0-9\-_]{8,}\.[A-Za-z0-9\-_]{8,}\.[A-Za-z0-9\-_]{4,}\b"#,
    #"(?i)(access_token|refresh_token|id_token_hint|id_token|login_hint|code_verifier|authorization_code|code|client_secret|api_key|state|nonce)=([^&\s]+)"#,
    #"(?i)"(access_token|refresh_token|id_token|code_verifier|client_secret|api_key)"\s*:\s*"[^"]+""#,
  ]

  public static func redact(_ text: String, secrets: [String] = []) -> String {
    var result = text
    for secret in secrets {
      let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed.count >= 4 else { continue }
      result = result.replacingOccurrences(of: trimmed, with: "<redacted>")
    }
    for (index, pattern) in patterns.enumerated() {
      guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
      let range = NSRange(result.startIndex..., in: result)
      let replacement: String
      switch index {
      case 0: replacement = "Bearer <redacted>"
      case 4: replacement = "$1=<redacted>"
      case 5: replacement = "\"$1\":\"<redacted>\""
      default: replacement = "<redacted>"
      }
      result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: replacement)
    }
    return result
  }

  public static func sanitizedExcerpt(_ data: Data, maxLength: Int = 240, secrets: [String] = [])
    -> String
  {
    let text = String(decoding: data.prefix(2048), as: UTF8.self)
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let redacted = redact(text, secrets: secrets)
    if redacted.count <= maxLength { return redacted }
    return String(redacted.prefix(max(0, maxLength - 1))) + "…"
  }
}

/// Validates that credentials only ever go to trusted provider HTTPS origins.
public enum TrustedEndpointPolicy {
  public static let openCodeHost = "opencode.ai"
  public static let openAIAPIHost = "api.openai.com"
  public static let openAIAuthHost = "auth.openai.com"
  public static let anthropicHost = "api.anthropic.com"
  public static let geminiHost = "generativelanguage.googleapis.com"
  public static let openRouterHost = "openrouter.ai"
  public static let groqHost = "api.groq.com"
  public static let mistralHost = "api.mistral.ai"
  public static let deepSeekHost = "api.deepseek.com"

  public static func isTrustedOpenCodeURL(_ url: URL) -> Bool {
    guard isSafeHTTPS(url, host: openCodeHost) else { return false }
    return url.path.hasPrefix("/inference/")
  }

  public static func isTrustedOpenAIAPIURL(_ url: URL) -> Bool {
    guard isSafeHTTPS(url, host: openAIAPIHost) else { return false }
    return url.path.hasPrefix("/v1/")
  }

  public static func isTrustedOpenAIAuthURL(_ url: URL) -> Bool {
    guard isSafeHTTPS(url, host: openAIAuthHost) else { return false }
    return true
  }

  /// Loopback hosts allowed for local inference servers. No LAN, public DNS, or userinfo endpoints.
  public static func isLocalHost(_ host: String?) -> Bool {
    guard let host = host?.lowercased() else { return false }
    return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
  }

  /// Explicit loopback endpoint policy for Ollama, LM Studio, llama.cpp, MLX, and local OpenAI-compatible servers.
  /// Plain HTTP is permitted only on loopback because packets never leave the Mac.
  public static func isLoopbackEndpoint(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.user == nil, url.password == nil,
      url.query == nil, url.fragment == nil,
      isLocalHost(url.host),
      url.path.hasPrefix("/")
    else { return false }
    if let port = url.port, !(1...65535).contains(port) { return false }
    return true
  }

  /// User-configured custom endpoint policy: HTTPS on any host, or plain HTTP on loopback only.
  public static func isTrustedCustomEndpoint(_ url: URL) -> Bool {
    guard url.user == nil, url.password == nil, url.fragment == nil,
      let scheme = url.scheme?.lowercased()
    else { return false }
    if scheme == "http" { return isLoopbackEndpoint(url) }
    guard scheme == "https", let host = url.host, !host.isEmpty,
      url.path.hasPrefix("/")
    else { return false }
    if let port = url.port, !(1...65535).contains(port) { return false }
    return true
  }

  public static func isTrusted(url: URL, for provider: Provider) -> Bool {
    switch provider {
    case .go:
      guard isSafeHTTPS(url, host: openCodeHost) else { return false }
      return url.path.hasPrefix("/inference/go/")
    case .console:
      guard isSafeHTTPS(url, host: openCodeHost) else { return false }
      return url.path.hasPrefix("/inference/") && !url.path.hasPrefix("/inference/go/")
    case .chatGPT:
      return isTrustedOpenAIAPIURL(url)
    case .openAI:
      return isTrustedOpenAIAPIURL(url)
    case .anthropic:
      return isSafeHTTPS(url, host: anthropicHost, pathPrefix: "/v1/")
    case .gemini:
      return isSafeHTTPS(url, host: geminiHost, pathPrefix: "/v1beta/")
    case .openRouter:
      return isSafeHTTPS(url, host: openRouterHost, pathPrefix: "/api/v1/")
    case .groq:
      return isSafeHTTPS(url, host: groqHost, pathPrefix: "/openai/v1/")
    case .mistral:
      return isSafeHTTPS(url, host: mistralHost, pathPrefix: "/v1/")
    case .deepSeek:
      return isSafeHTTPS(url, host: deepSeekHost, pathPrefix: "/v1/")
    case .customEndpoint:
      return false
    case .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      return isLoopbackEndpoint(url)
    }
  }

  public static func isLoopbackRedirectURI(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "http",
      url.user == nil, url.password == nil,
      url.fragment == nil,
      let host = url.host?.lowercased(),
      host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    else { return false }
    if let port = url.port, !(1...65535).contains(port) { return false }
    return true
  }

  /// Strict SIWC OSS loopback callback policy: http://127.0.0.1:<port>/auth/callback (no localhost, query, or fragment).
  public static func isSIWCRedirectURI(_ url: URL, path: String = SIWCConfiguration.callbackPath)
    -> Bool
  {
    guard url.scheme?.lowercased() == "http",
      url.user == nil, url.password == nil,
      url.query == nil, url.fragment == nil,
      url.host == "127.0.0.1",
      let port = url.port, (1...65535).contains(port),
      url.path == path
    else { return false }
    return true
  }

  public static func isSameTrustedOrigin(_ target: URL, as origin: URL) -> Bool {
    guard target.user == nil, target.password == nil,
      origin.user == nil, origin.password == nil,
      let targetScheme = target.scheme?.lowercased(),
      let originScheme = origin.scheme?.lowercased(),
      targetScheme == originScheme,
      let targetHost = target.host?.lowercased(),
      let originHost = origin.host?.lowercased(),
      targetHost == originHost,
      (target.port ?? defaultPort(for: originScheme)) == (origin.port ?? defaultPort(for: originScheme))
    else { return false }
    if originScheme == "https" { return !originHost.isEmpty }
    if originScheme == "http" { return isLocalHost(originHost) && isLocalHost(targetHost) }
    return false
  }

  private static func defaultPort(for scheme: String) -> Int {
    scheme == "https" ? 443 : 80
  }

  private static func isSafeHTTPS(_ url: URL, host expectedHost: String) -> Bool {
    guard url.scheme?.lowercased() == "https",
      url.user == nil, url.password == nil,
      let host = url.host?.lowercased(),
      host == expectedHost
    else { return false }
    if let port = url.port, port != 443 { return false }
    return true
  }

  private static func isSafeHTTPS(_ url: URL, host expectedHost: String, pathPrefix: String) -> Bool {
    guard isSafeHTTPS(url, host: expectedHost) else { return false }
    return url.path.hasPrefix(pathPrefix)
  }
}

/// Abstracted HTTP transport shared by catalog discovery, inference, connection tests, and OAuth.
public protocol HTTPTransport: Sendable {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
  func streamLines(for request: URLRequest) async throws -> (
    HTTPURLResponse, AsyncThrowingStream<String, Error>
  )
  func head(url: URL, userAgent: String, timeout: TimeInterval) async
}

extension HTTPTransport {
  public func head(url: URL, userAgent: String, timeout: TimeInterval) async {}
}

/// Blocks cross-origin or untrusted redirects so credentials never leak to arbitrary hosts.
private final class TrustedRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let origin = task.originalRequest?.url,
      let target = request.url,
      TrustedEndpointPolicy.isSameTrustedOrigin(target, as: origin)
    else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}

/// One shared ephemeral URLSession: no cookies, no disk cache, no stored credentials, strict redirects.
public final class EphemeralHTTPTransport: HTTPTransport, @unchecked Sendable {
  private let session: URLSession
  private let redirectDelegate = TrustedRedirectDelegate()

  public init() {
    let settings = URLSessionConfiguration.ephemeral
    settings.httpShouldSetCookies = false
    settings.httpCookieAcceptPolicy = .never
    settings.urlCache = nil
    session = URLSession(configuration: settings, delegate: redirectDelegate, delegateQueue: nil)
  }

  public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response): (Data, URLResponse)
    do {
      (data, response) = try await session.data(for: request)
    } catch let error as URLError where error.code == .networkConnectionLost {
      // Only retry safe idempotent reads; callers decide whether to retry mutations.
      guard request.httpMethod?.uppercased() == "GET" || request.httpMethod?.uppercased() == "HEAD"
      else { throw error }
      (data, response) = try await session.data(for: request)
    }
    guard let http = response as? HTTPURLResponse else {
      throw Problem("Unexpected non-HTTP response.")
    }
    return (data, http)
  }

  public func streamLines(for request: URLRequest) async throws -> (
    HTTPURLResponse, AsyncThrowingStream<String, Error>
  ) {
    #if canImport(Darwin)
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw Problem("Unexpected non-HTTP response.")
      }
      let stream = AsyncThrowingStream<String, Error> { continuation in
        let task = Task {
          do {
            for try await line in bytes.lines {
              try Task.checkCancellation()
              continuation.yield(line)
            }
            continuation.finish()
          } catch {
            continuation.finish(throwing: error)
          }
        }
        continuation.onTermination = { @Sendable _ in task.cancel() }
      }
      return (http, stream)
    #else
      let (data, http) = try await data(for: request)
      let text = String(decoding: data, as: UTF8.self)
      let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(
        String.init)
      let stream = AsyncThrowingStream<String, Error> { continuation in
        for line in lines {
          if Task.isCancelled {
            continuation.finish(throwing: CancellationError())
            return
          }
          continuation.yield(line)
        }
        continuation.finish()
      }
      return (http, stream)
    #endif
  }

  public func head(url: URL, userAgent: String, timeout: TimeInterval) async {
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = "HEAD"
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    _ = try? await session.data(for: request)
  }
}
