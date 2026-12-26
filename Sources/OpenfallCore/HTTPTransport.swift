import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Secret credential kept separate from model selections, catalogs, logs, and UI state.
public enum ProviderCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
  case apiKey(String)
  case oauthAccessToken(String)

  public var description: String {
    switch self {
    case .apiKey: "ProviderCredential.apiKey(<redacted>)"
    case .oauthAccessToken: "ProviderCredential.oauthAccessToken(<redacted>)"
    }
  }

  public var debugDescription: String { description }

  public func bearerToken() throws -> String {
    let raw: String
    switch self {
    case .apiKey(let value), .oauthAccessToken(let value): raw = value
    }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else {
      throw Problem(missingMessage)
    }
    return trimmed
  }

  private var missingMessage: String {
    switch self {
    case .apiKey: "Enter your OpenCode key."
    case .oauthAccessToken: "Sign in with ChatGPT to continue."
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
    guard target.scheme?.lowercased() == "https",
      origin.scheme?.lowercased() == "https",
      target.user == nil, target.password == nil,
      let targetHost = target.host?.lowercased(),
      let originHost = origin.host?.lowercased(),
      targetHost == originHost,
      (target.port ?? 443) == (origin.port ?? 443)
    else { return false }
    return [openCodeHost, openAIAPIHost, openAIAuthHost].contains(targetHost)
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

/// Incremental byte-level SSE line decoder per HTML Living Standard §9.2.6.
/// Splits strictly on ASCII LF, CR, and CRLF (never Unicode U+2028/U+2029/U+0085),
/// preserves empty delimiter lines, strips one leading UTF-8 BOM, and handles
/// arbitrary chunk boundaries including split CRLF pairs and split multi-byte UTF-8.
public struct SSELineDecoder: Sendable {
  public static let defaultMaxLineBytes = 16 * 1024 * 1024

  private var lineBytes: [UInt8] = []
  private var pendingCR = false
  private var emittedAnyLine = false
  private var strippedBOM = false
  private let maxLineBytes: Int

  public init(maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes) {
    self.maxLineBytes = max(1, maxLineBytes)
  }

  public mutating func feed(_ byte: UInt8) throws -> String? {
    if byte == 0x0A {
      if pendingCR {
        pendingCR = false
        return nil
      }
      return finalizeLine()
    }
    if byte == 0x0D {
      pendingCR = true
      return finalizeLine()
    }
    pendingCR = false
    guard lineBytes.count < maxLineBytes else {
      throw Problem(
        "Response stream line exceeded maximum size (\(maxLineBytes) bytes). Nothing was executed."
      )
    }
    lineBytes.append(byte)
    return nil
  }

  public mutating func feed<S: Sequence>(_ bytes: S) throws -> [String] where S.Element == UInt8 {
    var lines: [String] = []
    for byte in bytes {
      if let line = try feed(byte) {
        lines.append(line)
      }
    }
    return lines
  }

  public mutating func finish() -> String? {
    pendingCR = false
    guard !lineBytes.isEmpty else { return nil }
    stripLeadingBOMIfNeeded()
    emittedAnyLine = true
    guard !lineBytes.isEmpty else { return nil }
    let line = String(decoding: lineBytes, as: UTF8.self)
    lineBytes.removeAll(keepingCapacity: false)
    return line
  }

  public static func lines(
    from data: Data,
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes
  ) throws -> [String] {
    var decoder = SSELineDecoder(maxLineBytes: maxLineBytes)
    var lines = try decoder.feed(data)
    if let trailing = decoder.finish() {
      lines.append(trailing)
    }
    return lines
  }

  public static func lineStream(
    from chunks: AsyncThrowingStream<Data, Error>,
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes
  ) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream<String, Error> { continuation in
      let task = Task {
        var decoder = SSELineDecoder(maxLineBytes: maxLineBytes)
        var count = 0
        do {
          for try await chunk in chunks {
            for byte in chunk {
              count &+= 1
              if count & 0xFF == 0 {
                try Task.checkCancellation()
              }
              if let line = try decoder.feed(byte) {
                try Task.checkCancellation()
                continuation.yield(line)
              }
            }
          }
          try Task.checkCancellation()
          if let trailing = decoder.finish() {
            continuation.yield(trailing)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { @Sendable _ in task.cancel() }
    }
  }

  private mutating func stripLeadingBOMIfNeeded() {
    guard !emittedAnyLine, !strippedBOM, lineBytes.count >= 3,
      lineBytes[0] == 0xEF, lineBytes[1] == 0xBB, lineBytes[2] == 0xBF
    else { return }
    strippedBOM = true
    lineBytes.removeFirst(3)
  }

  private mutating func finalizeLine() -> String {
    stripLeadingBOMIfNeeded()
    emittedAnyLine = true
    let line = String(decoding: lineBytes, as: UTF8.self)
    lineBytes.removeAll(keepingCapacity: true)
    return line
  }
}

/// One shared ephemeral URLSession: no cookies, no disk cache, no stored credentials, strict redirects.
public final class EphemeralHTTPTransport: HTTPTransport, @unchecked Sendable {
  private let session: URLSession
  private let redirectDelegate = TrustedRedirectDelegate()

  public convenience init() {
    self.init(protocolClasses: nil)
  }

  /// Creates an ephemeral transport preserving all cookie, cache, and redirect invariants.
  /// `protocolClasses` lets offline tests exercise the real URLSession streaming path.
  public init(protocolClasses: [AnyClass]?) {
    let settings = URLSessionConfiguration.ephemeral
    settings.httpShouldSetCookies = false
    settings.httpCookieAcceptPolicy = .never
    settings.urlCache = nil
    if let protocolClasses {
      settings.protocolClasses = protocolClasses
    }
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
          // Read raw bytes instead of `bytes.lines`: Swift's AsyncLineSequence drops empty
          // lines, which destroys mandatory SSE blank-line event delimiters.
          var decoder = SSELineDecoder()
          var count = 0
          do {
            for try await byte in bytes {
              count &+= 1
              if count & 0xFF == 0 {
                try Task.checkCancellation()
              }
              if let line = try decoder.feed(byte) {
                try Task.checkCancellation()
                continuation.yield(line)
              }
            }
            try Task.checkCancellation()
            if let trailing = decoder.finish() {
              continuation.yield(trailing)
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
      let stream = AsyncThrowingStream<String, Error> { continuation in
        let task = Task {
          var decoder = SSELineDecoder()
          var count = 0
          do {
            for byte in data {
              count &+= 1
              if count & 0xFF == 0 {
                try Task.checkCancellation()
              }
              if let line = try decoder.feed(byte) {
                try Task.checkCancellation()
                continuation.yield(line)
              }
            }
            try Task.checkCancellation()
            if let trailing = decoder.finish() {
              continuation.yield(trailing)
            }
            continuation.finish()
          } catch {
            continuation.finish(throwing: error)
          }
        }
        continuation.onTermination = { @Sendable _ in task.cancel() }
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
