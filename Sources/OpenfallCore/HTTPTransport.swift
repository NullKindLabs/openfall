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

/// Bounds memory, line/event counts, and timeouts for HTTP reads and SSE streams.
public struct HTTPStreamLimits: Equatable, Sendable {
  public static let defaultMaxTotalBytes = 32 * 1024 * 1024
  public static let defaultMaxLines = 65_536
  public static let defaultMaxQueuedLines = 4_096
  public static let defaultMaxQueuedBytes = 16 * 1024 * 1024
  public static let defaultMaxErrorBodyBytes = 8_192
  public static let defaultMaxDataBytes = 32 * 1024 * 1024
  public static let defaultRequestTimeout: TimeInterval = 60
  public static let defaultResourceTimeout: TimeInterval = 120

  public let maxLineBytes: Int
  public let maxTotalBytes: Int
  public let maxLines: Int
  public let maxQueuedLines: Int
  public let maxQueuedBytes: Int
  public let maxErrorBodyBytes: Int
  public let maxDataBytes: Int
  public let requestTimeout: TimeInterval
  public let resourceTimeout: TimeInterval

  public static let `default` = HTTPStreamLimits()

  public init(
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes,
    maxTotalBytes: Int = HTTPStreamLimits.defaultMaxTotalBytes,
    maxLines: Int = HTTPStreamLimits.defaultMaxLines,
    maxQueuedLines: Int = HTTPStreamLimits.defaultMaxQueuedLines,
    maxQueuedBytes: Int = HTTPStreamLimits.defaultMaxQueuedBytes,
    maxErrorBodyBytes: Int = HTTPStreamLimits.defaultMaxErrorBodyBytes,
    maxDataBytes: Int = HTTPStreamLimits.defaultMaxDataBytes,
    requestTimeout: TimeInterval = HTTPStreamLimits.defaultRequestTimeout,
    resourceTimeout: TimeInterval = HTTPStreamLimits.defaultResourceTimeout
  ) {
    self.maxLineBytes = max(1, maxLineBytes)
    self.maxTotalBytes = max(1, maxTotalBytes)
    self.maxLines = max(1, maxLines)
    self.maxQueuedLines = max(1, maxQueuedLines)
    self.maxQueuedBytes = max(1, maxQueuedBytes)
    self.maxErrorBodyBytes = max(1, maxErrorBodyBytes)
    self.maxDataBytes = max(1, maxDataBytes)
    self.requestTimeout = requestTimeout.isFinite ? min(max(requestTimeout, 1), 300) : 60
    self.resourceTimeout = resourceTimeout.isFinite ? min(max(resourceTimeout, 1), 600) : 120
  }
}

/// Privacy-safe connection metrics without URLs, headers, hostnames, IPs, or payload data.
public struct HTTPConnectionMetrics: Equatable, Sendable {
  private static let allowedProtocols: Set<String> = [
    "h3", "h2", "http/1.1", "http/1.0", "spdy/3.1",
  ]

  public let reusedConnection: Bool?
  public let networkProtocol: String?
  public let fetchMs: Double?
  public let dnsMs: Double?
  public let connectMs: Double?
  public let tlsMs: Double?
  public let requestStartToResponseStartMs: Double?

  public init(
    reusedConnection: Bool? = nil,
    networkProtocol: String? = nil,
    fetchMs: Double? = nil,
    dnsMs: Double? = nil,
    connectMs: Double? = nil,
    tlsMs: Double? = nil,
    requestStartToResponseStartMs: Double? = nil
  ) {
    self.reusedConnection = reusedConnection
    self.networkProtocol = Self.sanitizeProtocol(networkProtocol)
    self.fetchMs = Self.sanitizeDurationMs(fetchMs)
    self.dnsMs = Self.sanitizeDurationMs(dnsMs)
    self.connectMs = Self.sanitizeDurationMs(connectMs)
    self.tlsMs = Self.sanitizeDurationMs(tlsMs)
    self.requestStartToResponseStartMs = Self.sanitizeDurationMs(requestStartToResponseStartMs)
  }

  public static func sanitizeProtocol(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard allowedProtocols.contains(normalized) else { return nil }
    return normalized
  }

  static func sanitizeDurationMs(_ raw: Double?) -> Double? {
    guard let raw, raw.isFinite, raw >= 0 else { return nil }
    return raw
  }

  static func from(_ metrics: URLSessionTaskMetrics) -> HTTPConnectionMetrics? {
    guard let tx = metrics.transactionMetrics.last else {
      let fetchMs = metrics.taskInterval.duration * 1000
      return HTTPConnectionMetrics(fetchMs: fetchMs)
    }
    return HTTPConnectionMetrics(
      reusedConnection: tx.isReusedConnection,
      networkProtocol: tx.networkProtocolName,
      fetchMs: metrics.taskInterval.duration * 1000,
      dnsMs: intervalMs(from: tx.domainLookupStartDate, to: tx.domainLookupEndDate),
      connectMs: intervalMs(from: tx.connectStartDate, to: tx.connectEndDate),
      tlsMs: intervalMs(from: tx.secureConnectionStartDate, to: tx.secureConnectionEndDate),
      requestStartToResponseStartMs: intervalMs(
        from: tx.requestStartDate, to: tx.responseStartDate)
    )
  }

  private static func intervalMs(from start: Date?, to end: Date?) -> Double? {
    guard let start, let end else { return nil }
    return sanitizeDurationMs(end.timeIntervalSince(start) * 1000)
  }
}

/// Privacy-safe transport lifecycle events emitted during streaming requests.
public enum HTTPTransportEvent: Equatable, Sendable {
  case responseHeaders(statusCode: Int, headersMs: Double)
  case metrics(HTTPConnectionMetrics)
  case cancelled
  case finished(bytesReceived: Int, linesEmitted: Int)
}

/// Abstracted HTTP transport shared by catalog discovery, inference, connection tests, and OAuth.
public protocol HTTPTransport: Sendable {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
  func streamLines(for request: URLRequest) async throws -> (
    HTTPURLResponse, AsyncThrowingStream<String, Error>
  )
  func streamLines(
    for request: URLRequest,
    limits: HTTPStreamLimits,
    onEvent: (@Sendable (HTTPTransportEvent) -> Void)?
  ) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
  func head(url: URL, userAgent: String, timeout: TimeInterval) async
}

extension HTTPTransport {
  public func streamLines(
    for request: URLRequest,
    limits: HTTPStreamLimits,
    onEvent: (@Sendable (HTTPTransportEvent) -> Void)?
  ) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
    _ = limits
    _ = onEvent
    return try await streamLines(for: request)
  }

  public func head(url: URL, userAgent: String, timeout: TimeInterval) async {}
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
  private let maxTotalBytes: Int
  private let maxLines: Int

  public private(set) var bytesProcessed: Int = 0
  public private(set) var linesEmitted: Int = 0

  public init(
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes,
    maxTotalBytes: Int = HTTPStreamLimits.defaultMaxTotalBytes,
    maxLines: Int = HTTPStreamLimits.defaultMaxLines
  ) {
    self.maxLineBytes = max(1, maxLineBytes)
    self.maxTotalBytes = max(1, maxTotalBytes)
    self.maxLines = max(1, maxLines)
  }

  public mutating func feed(_ byte: UInt8) throws -> String? {
    try consumeTotalBytes(1)
    if byte == 0x0A {
      if pendingCR {
        pendingCR = false
        return nil
      }
      return try finalizeLine()
    }
    if byte == 0x0D {
      pendingCR = true
      return try finalizeLine()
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
    let handled: Void? = try bytes.withContiguousStorageIfAvailable { buffer -> Void in
      var index = 0
      let count = buffer.count
      while index < count {
        let byte = buffer[index]
        if byte == 0x0A || byte == 0x0D {
          if let line = try feed(byte) {
            lines.append(line)
          }
          index += 1
          continue
        }
        pendingCR = false
        var scan = index
        while scan < count {
          let b = buffer[scan]
          if b == 0x0A || b == 0x0D { break }
          scan += 1
        }
        let runLength = scan - index
        try consumeTotalBytes(runLength)
        guard runLength <= maxLineBytes - lineBytes.count else {
          throw Problem(
            "Response stream line exceeded maximum size (\(maxLineBytes) bytes). Nothing was executed."
          )
        }
        lineBytes.append(contentsOf: buffer[index..<scan])
        index = scan
      }
    }
    if handled == nil {
      for byte in bytes {
        if let line = try feed(byte) {
          lines.append(line)
        }
      }
    }
    return lines
  }

  /// Non-throwing compatibility wrapper for a trailing line; bounded and fail-closed.
  public mutating func finish() -> String? {
    do {
      return try finishChecked()
    } catch {
      return nil
    }
  }

  /// Finishes a trailing unterminated line while enforcing the same total/line bounds.
  public mutating func finishChecked() throws -> String? {
    pendingCR = false
    guard !lineBytes.isEmpty else { return nil }
    stripLeadingBOMIfNeeded()
    emittedAnyLine = true
    guard !lineBytes.isEmpty else { return nil }
    guard linesEmitted < maxLines else {
      lineBytes.removeAll(keepingCapacity: false)
      throw Problem(
        "Response stream exceeded maximum line count (\(maxLines)). Nothing was executed."
      )
    }
    let line = String(decoding: lineBytes, as: UTF8.self)
    lineBytes.removeAll(keepingCapacity: false)
    linesEmitted &+= 1
    return line
  }

  public static func lines(
    from data: Data,
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes,
    maxTotalBytes: Int = HTTPStreamLimits.defaultMaxTotalBytes,
    maxLines: Int = HTTPStreamLimits.defaultMaxLines
  ) throws -> [String] {
    var decoder = SSELineDecoder(
      maxLineBytes: maxLineBytes, maxTotalBytes: maxTotalBytes, maxLines: maxLines)
    var lines = try decoder.feed(data)
    if let trailing = try decoder.finishChecked() {
      lines.append(trailing)
    }
    return lines
  }

  public static func lineStream(
    from chunks: AsyncThrowingStream<Data, Error>,
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes,
    maxTotalBytes: Int = HTTPStreamLimits.defaultMaxTotalBytes,
    maxLines: Int = HTTPStreamLimits.defaultMaxLines
  ) -> AsyncThrowingStream<String, Error> {
    AsyncThrowingStream<String, Error> { continuation in
      let task = Task {
        var decoder = SSELineDecoder(
          maxLineBytes: maxLineBytes, maxTotalBytes: maxTotalBytes, maxLines: maxLines)
        do {
          for try await chunk in chunks {
            try Task.checkCancellation()
            let decoded = try decoder.feed(chunk)
            for line in decoded {
              try Task.checkCancellation()
              continuation.yield(line)
            }
          }
          try Task.checkCancellation()
          if let trailing = try decoder.finishChecked() {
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

  private mutating func consumeTotalBytes(_ delta: Int) throws {
    guard delta <= maxTotalBytes - bytesProcessed else {
      throw Problem(
        "Response stream exceeded maximum size (\(maxTotalBytes) bytes). Nothing was executed."
      )
    }
    bytesProcessed += delta
  }

  private mutating func stripLeadingBOMIfNeeded() {
    guard !emittedAnyLine, !strippedBOM, lineBytes.count >= 3,
      lineBytes[0] == 0xEF, lineBytes[1] == 0xBB, lineBytes[2] == 0xBF
    else { return }
    strippedBOM = true
    lineBytes.removeFirst(3)
  }

  private mutating func finalizeLine() throws -> String {
    guard linesEmitted < maxLines else {
      throw Problem(
        "Response stream exceeded maximum line count (\(maxLines)). Nothing was executed."
      )
    }
    stripLeadingBOMIfNeeded()
    emittedAnyLine = true
    linesEmitted += 1
    let line = String(decoding: lineBytes, as: UTF8.self)
    lineBytes.removeAll(keepingCapacity: true)
    return line
  }
}

/// Releases a cancellation callback immediately when a pull-driven stream stops being iterated.
private final class StreamDisposalBox: @unchecked Sendable {
  private let onDispose: @Sendable () -> Void

  init(_ onDispose: @escaping @Sendable () -> Void) {
    self.onDispose = onDispose
  }

  deinit {
    onDispose()
  }
}

/// Bounded pull-driven line channel: fails closed on overflow instead of dropping SSE delimiters.
private final class BoundedLineChannel: @unchecked Sendable {
  private enum State {
    case open
    case finished
    case failed(Error)
    case cancelled
  }

  private let lock = NSLock()
  private let maxQueuedLines: Int
  private let maxQueuedBytes: Int
  private let onCancel: @Sendable () -> Void

  private var queue: [String] = []
  private var head = 0
  private var queuedBytes = 0
  private var state: State = .open
  private var waiter: CheckedContinuation<String?, Error>?
  private var didInvokeCancel = false

  init(
    maxQueuedLines: Int,
    maxQueuedBytes: Int,
    onCancel: @escaping @Sendable () -> Void
  ) {
    self.maxQueuedLines = max(1, maxQueuedLines)
    self.maxQueuedBytes = max(1, maxQueuedBytes)
    self.onCancel = onCancel
  }

  func enqueue(_ line: String) -> Bool {
    var pendingWaiter: CheckedContinuation<String?, Error>?
    var pendingWaiterError: Error?
    var shouldInvokeCancel = false
    var accepted = true

    lock.lock()
    guard case .open = state else {
      lock.unlock()
      return false
    }
    let queuedCount = queue.count - head
    let lineByteCount = line.utf8.count
    let overflow =
      queuedCount >= maxQueuedLines || lineByteCount > maxQueuedBytes - queuedBytes
    if overflow {
      let error = Problem(
        "Response stream buffer exceeded limit (\(maxQueuedLines) lines, \(maxQueuedBytes) bytes). Nothing was executed."
      )
      state = .failed(error)
      queue.removeAll(keepingCapacity: false)
      head = 0
      queuedBytes = 0
      accepted = false
      if let waiter {
        self.waiter = nil
        pendingWaiter = waiter
        pendingWaiterError = error
      }
      if !didInvokeCancel {
        didInvokeCancel = true
        shouldInvokeCancel = true
      }
    } else if let waiter {
      self.waiter = nil
      pendingWaiter = waiter
    } else {
      queue.append(line)
      queuedBytes += lineByteCount
    }
    lock.unlock()

    if let pendingWaiter {
      if let pendingWaiterError {
        pendingWaiter.resume(throwing: pendingWaiterError)
      } else {
        pendingWaiter.resume(returning: line)
      }
    }
    if shouldInvokeCancel {
      onCancel()
    }
    return accepted
  }

  func finish() {
    let pendingWaiter: CheckedContinuation<String?, Error>?
    lock.lock()
    guard case .open = state else {
      lock.unlock()
      return
    }
    state = .finished
    pendingWaiter = waiter
    waiter = nil
    lock.unlock()
    pendingWaiter?.resume(returning: nil)
  }

  func fail(_ error: Error) {
    let pendingWaiter: CheckedContinuation<String?, Error>?
    var shouldInvokeCancel = false
    lock.lock()
    guard case .open = state else {
      lock.unlock()
      return
    }
    state = .failed(error)
    queue.removeAll(keepingCapacity: false)
    head = 0
    queuedBytes = 0
    pendingWaiter = waiter
    waiter = nil
    if !didInvokeCancel {
      didInvokeCancel = true
      shouldInvokeCancel = true
    }
    lock.unlock()
    if shouldInvokeCancel {
      onCancel()
    }
    pendingWaiter?.resume(throwing: error)
  }

  func cancel() {
    let pendingWaiter: CheckedContinuation<String?, Error>?
    var shouldInvokeCancel = false
    lock.lock()
    let wasOpen: Bool
    if case .open = state {
      wasOpen = true
      state = .cancelled
      queue.removeAll(keepingCapacity: false)
      head = 0
      queuedBytes = 0
    } else {
      wasOpen = false
    }
    pendingWaiter = waiter
    waiter = nil
    if !didInvokeCancel && wasOpen {
      didInvokeCancel = true
      shouldInvokeCancel = true
    }
    lock.unlock()
    if shouldInvokeCancel {
      onCancel()
    }
    pendingWaiter?.resume(throwing: CancellationError())
  }

  func next() async throws -> String? {
    if Task.isCancelled {
      cancel()
      throw CancellationError()
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
        enum Immediate {
          case line(String)
          case eof
          case failure(Error)
          case wait
        }
        let outcome: Immediate
        lock.lock()
        if head < queue.count {
          let line = queue[head]
          head += 1
          queuedBytes = max(0, queuedBytes - line.utf8.count)
          if head >= queue.count {
            queue.removeAll(keepingCapacity: true)
            head = 0
          } else if head >= 64 && head * 2 >= queue.count {
            queue.removeFirst(head)
            head = 0
          }
          outcome = .line(line)
        } else {
          switch state {
          case .open:
            if waiter != nil {
              outcome = .failure(Problem("Concurrent reads on response stream are not supported."))
            } else {
              waiter = continuation
              outcome = .wait
            }
          case .finished:
            outcome = .eof
          case .failed(let error):
            outcome = .failure(error)
          case .cancelled:
            outcome = .failure(CancellationError())
          }
        }
        lock.unlock()

        switch outcome {
        case .line(let line): continuation.resume(returning: line)
        case .eof: continuation.resume(returning: nil)
        case .failure(let error): continuation.resume(throwing: error)
        case .wait: break
        }
      }
    } onCancel: {
      self.cancel()
    }
  }
}

private protocol SessionTaskHandler: AnyObject, Sendable {
  func handleResponse(
    _ response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  )
  func handleData(_ data: Data)
  func handleMetrics(_ metrics: URLSessionTaskMetrics)
  func handleCompletion(error: Error?)
}

private final class BufferedTaskHandler: SessionTaskHandler, @unchecked Sendable {
  private let lock = NSLock()
  private let limits: HTTPStreamLimits
  private weak var task: URLSessionDataTask?
  private var continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>?
  private var response: HTTPURLResponse?
  private var buffer = Data()
  private var pendingError: Error?
  private var settled = false

  init(limits: HTTPStreamLimits) {
    self.limits = limits
  }

  @discardableResult
  func attach(
    task: URLSessionDataTask,
    continuation: CheckedContinuation<(Data, HTTPURLResponse), Error>
  ) -> Bool {
    var immediateError: Error?
    var started = false
    lock.lock()
    self.task = task
    if settled {
      immediateError = pendingError ?? URLError(.cancelled)
    } else {
      self.continuation = continuation
      task.resume()
      started = true
    }
    lock.unlock()
    if let immediateError {
      task.cancel()
      continuation.resume(throwing: immediateError)
    }
    return started
  }

  func cancel() {
    let taskToCancel: URLSessionDataTask?
    let contToResume: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    lock.lock()
    guard !settled else {
      lock.unlock()
      return
    }
    settled = true
    pendingError = URLError(.cancelled)
    taskToCancel = task
    contToResume = continuation
    continuation = nil
    buffer.removeAll(keepingCapacity: false)
    lock.unlock()
    taskToCancel?.cancel()
    contToResume?.resume(throwing: URLError(.cancelled))
  }

  func handleResponse(
    _ response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      completionHandler(.cancel)
      fail(Problem("Unexpected non-HTTP response."))
      return
    }
    lock.lock()
    guard !settled else {
      lock.unlock()
      completionHandler(.cancel)
      return
    }
    self.response = http
    lock.unlock()
    completionHandler(.allow)
  }

  func handleData(_ data: Data) {
    lock.lock()
    guard !settled else {
      lock.unlock()
      return
    }
    if data.count > limits.maxDataBytes - buffer.count {
      lock.unlock()
      fail(
        Problem(
          "Response exceeded maximum size (\(limits.maxDataBytes) bytes). Nothing was executed."
        ))
      return
    }
    buffer.append(data)
    lock.unlock()
  }

  func handleMetrics(_ metrics: URLSessionTaskMetrics) {
    _ = metrics
  }

  func handleCompletion(error: Error?) {
    let contToResume: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    let result: Result<(Data, HTTPURLResponse), Error>
    lock.lock()
    guard !settled else {
      lock.unlock()
      return
    }
    settled = true
    contToResume = continuation
    continuation = nil
    if let error {
      result = .failure(error)
    } else if let http = response {
      result = .success((buffer, http))
    } else {
      result = .failure(Problem("Unexpected non-HTTP response."))
    }
    buffer.removeAll(keepingCapacity: false)
    lock.unlock()
    contToResume?.resume(with: result)
  }

  private func fail(_ error: Error) {
    let taskToCancel: URLSessionDataTask?
    let contToResume: CheckedContinuation<(Data, HTTPURLResponse), Error>?
    lock.lock()
    guard !settled else {
      lock.unlock()
      return
    }
    settled = true
    pendingError = error
    taskToCancel = task
    contToResume = continuation
    continuation = nil
    buffer.removeAll(keepingCapacity: false)
    lock.unlock()
    taskToCancel?.cancel()
    contToResume?.resume(throwing: error)
  }
}

private final class StreamingTaskHandler: SessionTaskHandler, @unchecked Sendable {
  private let lock = NSLock()
  private let clock = ContinuousClock()
  private let startedAt: ContinuousClock.Instant
  private let limits: HTTPStreamLimits
  private let onEvent: (@Sendable (HTTPTransportEvent) -> Void)?

  private weak var task: URLSessionDataTask?
  private var headersContinuation:
    CheckedContinuation<(HTTPURLResponse, AsyncThrowingStream<String, Error>), Error>?
  private var headersSettled = false
  private var cancelledBeforeHeaders = false
  private var pendingHeaderError: Error?
  private var channel: BoundedLineChannel?
  private var decoder: SSELineDecoder
  private var failed = false
  private var emittedTerminalEvent = false

  init(
    limits: HTTPStreamLimits,
    onEvent: (@Sendable (HTTPTransportEvent) -> Void)?
  ) {
    self.startedAt = clock.now
    self.limits = limits
    self.onEvent = onEvent
    self.decoder = SSELineDecoder(
      maxLineBytes: limits.maxLineBytes,
      maxTotalBytes: limits.maxTotalBytes,
      maxLines: limits.maxLines
    )
  }

  @discardableResult
  func attach(
    task: URLSessionDataTask,
    continuation: CheckedContinuation<(HTTPURLResponse, AsyncThrowingStream<String, Error>), Error>
  ) -> Bool {
    var immediateError: Error?
    var started = false
    lock.lock()
    self.task = task
    if headersSettled || cancelledBeforeHeaders {
      headersSettled = true
      immediateError = pendingHeaderError ?? URLError(.cancelled)
    } else {
      headersContinuation = continuation
      task.resume()
      started = true
    }
    lock.unlock()
    if let immediateError {
      task.cancel()
      continuation.resume(throwing: immediateError)
    }
    return started
  }

  func cancelFromCaller() {
    let taskToCancel: URLSessionDataTask?
    let contToResume:
      CheckedContinuation<(HTTPURLResponse, AsyncThrowingStream<String, Error>), Error>?
    let activeChannel: BoundedLineChannel?
    let emitCancelled: Bool

    lock.lock()
    taskToCancel = task
    if !headersSettled {
      cancelledBeforeHeaders = true
      headersSettled = true
      pendingHeaderError = URLError(.cancelled)
      contToResume = headersContinuation
      headersContinuation = nil
      activeChannel = nil
    } else {
      contToResume = nil
      activeChannel = channel
    }
    if !emittedTerminalEvent {
      emittedTerminalEvent = true
      emitCancelled = true
    } else {
      emitCancelled = false
    }
    lock.unlock()

    taskToCancel?.cancel()
    contToResume?.resume(throwing: URLError(.cancelled))
    activeChannel?.cancel()
    if emitCancelled {
      onEvent?(.cancelled)
    }
  }

  func handleResponse(
    _ response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      completionHandler(.cancel)
      failHeaders(Problem("Unexpected non-HTTP response."))
      return
    }

    let headersMs = elapsedMs(from: startedAt, to: clock.now)
    let contToResume:
      CheckedContinuation<(HTTPURLResponse, AsyncThrowingStream<String, Error>), Error>?
    let createdChannel: BoundedLineChannel

    lock.lock()
    if headersSettled || cancelledBeforeHeaders {
      lock.unlock()
      completionHandler(.cancel)
      return
    }
    headersSettled = true
    contToResume = headersContinuation
    headersContinuation = nil
    createdChannel = BoundedLineChannel(
      maxQueuedLines: limits.maxQueuedLines,
      maxQueuedBytes: limits.maxQueuedBytes,
      onCancel: { [weak self] in
        self?.cancelFromStream()
      }
    )
    self.channel = createdChannel
    lock.unlock()

    onEvent?(.responseHeaders(statusCode: http.statusCode, headersMs: headersMs))
    let disposal = StreamDisposalBox {
      createdChannel.cancel()
    }
    let stream = AsyncThrowingStream<String, Error>(unfolding: {
      _ = disposal
      return try await createdChannel.next()
    })
    contToResume?.resume(returning: (http, stream))
    completionHandler(.allow)
  }

  func handleData(_ data: Data) {
    guard !data.isEmpty else { return }
    let decodedLines: [String]
    let activeChannel: BoundedLineChannel?

    lock.lock()
    guard !failed, let currentChannel = channel else {
      lock.unlock()
      return
    }
    do {
      decodedLines = try decoder.feed(data)
    } catch {
      failed = true
      lock.unlock()
      currentChannel.fail(error)
      return
    }
    activeChannel = currentChannel
    lock.unlock()

    guard let activeChannel else { return }
    for line in decodedLines {
      if !activeChannel.enqueue(line) {
        return
      }
    }
  }

  func handleMetrics(_ metrics: URLSessionTaskMetrics) {
    guard let parsed = HTTPConnectionMetrics.from(metrics) else { return }
    onEvent?(.metrics(parsed))
  }

  func handleCompletion(error: Error?) {
    let contToResume:
      CheckedContinuation<(HTTPURLResponse, AsyncThrowingStream<String, Error>), Error>?
    let activeChannel: BoundedLineChannel?
    let trailingLine: String?
    let finishError: Error?
    let bytesReceived: Int
    let linesEmitted: Int
    let emitFinished: Bool
    let emitCancelled: Bool
    let failedBeforeCompletion: Bool

    lock.lock()
    if !headersSettled {
      headersSettled = true
      let headerError = error ?? Problem("Unexpected non-HTTP response.")
      pendingHeaderError = headerError
      contToResume = headersContinuation
      headersContinuation = nil
      activeChannel = nil
      trailingLine = nil
      finishError = nil
      bytesReceived = decoder.bytesProcessed
      linesEmitted = decoder.linesEmitted
      failedBeforeCompletion = failed
      if !emittedTerminalEvent {
        emittedTerminalEvent = true
        emitCancelled = Self.isCancellation(error)
      } else {
        emitCancelled = false
      }
      emitFinished = false
    } else {
      contToResume = nil
      activeChannel = channel
      if error != nil {
        failed = true
      }
      var computedTrailing: String?
      var computedFinishError: Error?
      if error == nil && !failed {
        do {
          computedTrailing = try decoder.finishChecked()
        } catch {
          failed = true
          computedFinishError = error
        }
      }
      trailingLine = computedTrailing
      finishError = computedFinishError
      bytesReceived = decoder.bytesProcessed
      linesEmitted = decoder.linesEmitted
      failedBeforeCompletion = failed
      if !emittedTerminalEvent {
        emittedTerminalEvent = true
        if error != nil || finishError != nil {
          emitCancelled = Self.isCancellation(error)
          emitFinished = false
        } else {
          emitCancelled = false
          emitFinished = true
        }
      } else {
        emitCancelled = false
        emitFinished = false
      }
    }
    lock.unlock()

    if let contToResume {
      if emitCancelled { onEvent?(.cancelled) }
      contToResume.resume(throwing: error ?? Problem("Unexpected non-HTTP response."))
      return
    }
    guard let activeChannel else { return }
    if let failure = error ?? finishError {
      if emitCancelled { onEvent?(.cancelled) }
      activeChannel.fail(failure)
      return
    }
    if failedBeforeCompletion {
      return
    }
    if let trailingLine {
      guard activeChannel.enqueue(trailingLine) else { return }
    }
    if emitFinished {
      onEvent?(.finished(bytesReceived: bytesReceived, linesEmitted: linesEmitted))
    }
    activeChannel.finish()
  }

  private static func isCancellation(_ error: Error?) -> Bool {
    if error is CancellationError { return true }
    if let urlError = error as? URLError, urlError.code == .cancelled { return true }
    return false
  }

  private func cancelFromStream() {
    let taskToCancel: URLSessionDataTask?
    let emitCancelled: Bool
    lock.lock()
    failed = true
    taskToCancel = task
    if !emittedTerminalEvent {
      emittedTerminalEvent = true
      emitCancelled = true
    } else {
      emitCancelled = false
    }
    lock.unlock()
    taskToCancel?.cancel()
    if emitCancelled {
      onEvent?(.cancelled)
    }
  }

  private func failHeaders(_ error: Error) {
    let contToResume:
      CheckedContinuation<(HTTPURLResponse, AsyncThrowingStream<String, Error>), Error>?
    lock.lock()
    guard !headersSettled else {
      lock.unlock()
      return
    }
    headersSettled = true
    pendingHeaderError = error
    contToResume = headersContinuation
    headersContinuation = nil
    lock.unlock()
    contToResume?.resume(throwing: error)
  }

  private func elapsedMs(
    from start: ContinuousClock.Instant,
    to end: ContinuousClock.Instant
  ) -> Double {
    let duration = start.duration(to: end)
    let components = duration.components
    return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
  }
}

private enum SessionTaskAttachResult: Equatable {
  case started
  case cancelled
  case cancelledByStop
}

/// Shared URLSession delegate enforcing strict same-origin redirects and incremental task dispatch.
private final class EphemeralSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var handlers: [Int: any SessionTaskHandler] = [:]
  private var activeTasks: [Int: URLSessionTask] = [:]
  private var nextOperationID: UInt64 = 0
  private var stopCutoff: UInt64 = 0

  func beginOperation() -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    nextOperationID &+= 1
    return nextOperationID
  }

  func attach(
    _ handler: any SessionTaskHandler,
    to task: URLSessionTask,
    operationID: UInt64,
    start: () -> Bool
  ) -> SessionTaskAttachResult {
    lock.lock()
    guard operationID > stopCutoff else {
      lock.unlock()
      return .cancelledByStop
    }
    let taskIdentifier = task.taskIdentifier
    handlers[taskIdentifier] = handler
    activeTasks[taskIdentifier] = task
    let started = start()
    if !started {
      handlers.removeValue(forKey: taskIdentifier)
      activeTasks.removeValue(forKey: taskIdentifier)
    }
    lock.unlock()
    return started ? .started : .cancelled
  }

  func cancelAllTasks() {
    let tasks: [URLSessionTask]
    lock.lock()
    stopCutoff = nextOperationID
    tasks = Array(activeTasks.values)
    lock.unlock()
    for task in tasks { task.cancel() }
  }

  private func handler(for taskIdentifier: Int) -> (any SessionTaskHandler)? {
    lock.lock()
    defer { lock.unlock() }
    return handlers[taskIdentifier]
  }

  private func takeHandler(for taskIdentifier: Int) -> (any SessionTaskHandler)? {
    lock.lock()
    defer { lock.unlock() }
    activeTasks.removeValue(forKey: taskIdentifier)
    return handlers.removeValue(forKey: taskIdentifier)
  }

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

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let handler = handler(for: dataTask.taskIdentifier) else {
      completionHandler(.cancel)
      return
    }
    handler.handleResponse(response, completionHandler: completionHandler)
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive data: Data
  ) {
    handler(for: dataTask.taskIdentifier)?.handleData(data)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    handler(for: task.taskIdentifier)?.handleMetrics(metrics)
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    didCompleteWithError error: Error?
  ) {
    takeHandler(for: task.taskIdentifier)?.handleCompletion(error: error)
  }
}

/// One shared ephemeral URLSession: no cookies, no disk cache, no stored credentials, strict redirects,
/// safe HTTP/1.1 keep-alive & HTTP/2 connection reuse, incremental streaming, and fast cancellation.
public final class EphemeralHTTPTransport: HTTPTransport, @unchecked Sendable {
  private let session: URLSession
  private let sessionDelegate = EphemeralSessionDelegate()
  private let defaultLimits: HTTPStreamLimits

  public convenience init() {
    self.init(protocolClasses: nil, defaultLimits: .default)
  }

  /// Builds the shared ephemeral, cookie-free, cache-free configuration used by the transport.
  /// Reuse is limited to keep-alive / HTTP/2/3 connections managed by URLSession.
  public static func makeConfiguration(
    protocolClasses: [AnyClass]? = nil,
    limits: HTTPStreamLimits = .default
  ) -> URLSessionConfiguration {
    let settings = URLSessionConfiguration.ephemeral
    settings.httpShouldSetCookies = false
    settings.httpCookieAcceptPolicy = .never
    settings.httpCookieStorage = nil
    settings.urlCache = nil
    settings.urlCredentialStorage = nil
    settings.requestCachePolicy = .reloadIgnoringLocalCacheData
    settings.httpShouldUsePipelining = false
    #if canImport(Darwin)
      settings.waitsForConnectivity = false
    #endif
    settings.timeoutIntervalForRequest = limits.requestTimeout
    settings.timeoutIntervalForResource = limits.resourceTimeout
    settings.httpMaximumConnectionsPerHost = 4
    if let protocolClasses {
      settings.protocolClasses = protocolClasses
    }
    return settings
  }

  /// Creates an ephemeral transport preserving all cookie, cache, credential, and redirect invariants.
  /// `protocolClasses` lets offline tests exercise the real URLSession streaming path.
  public init(
    protocolClasses: [AnyClass]?,
    defaultLimits: HTTPStreamLimits = .default
  ) {
    self.defaultLimits = defaultLimits
    let settings = Self.makeConfiguration(
      protocolClasses: protocolClasses, limits: defaultLimits)
    let queue = OperationQueue()
    queue.name = "app.openfall.http-transport"
    queue.maxConcurrentOperationCount = 1
    queue.qualityOfService = .userInitiated
    session = URLSession(configuration: settings, delegate: sessionDelegate, delegateQueue: queue)
  }

  public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    let operationID = sessionDelegate.beginOperation()
    do {
      return try await performBuffered(
        request, limits: defaultLimits, operationID: operationID)
    } catch let error as URLError where error.code == .networkConnectionLost {
      try Task.checkCancellation()
      // Only retry safe idempotent reads; callers decide whether to retry mutations.
      let method = request.httpMethod?.uppercased()
      guard method == "GET" || method == "HEAD" else { throw error }
      return try await performBuffered(
        request, limits: defaultLimits, operationID: operationID)
    }
  }

  public func streamLines(for request: URLRequest) async throws -> (
    HTTPURLResponse, AsyncThrowingStream<String, Error>
  ) {
    try await streamLines(for: request, limits: defaultLimits, onEvent: nil)
  }

  public func streamLines(
    for request: URLRequest,
    limits: HTTPStreamLimits,
    onEvent: (@Sendable (HTTPTransportEvent) -> Void)?
  ) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
    try Task.checkCancellation()
    let operationID = sessionDelegate.beginOperation()
    let handler = StreamingTaskHandler(limits: limits, onEvent: onEvent)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let task = session.dataTask(with: request)
        let outcome = sessionDelegate.attach(
          handler, to: task, operationID: operationID,
          start: { handler.attach(task: task, continuation: continuation) })
        if outcome == .cancelledByStop {
          handler.cancelFromCaller()
          _ = handler.attach(task: task, continuation: continuation)
        }
      }
    } onCancel: {
      handler.cancelFromCaller()
    }
  }

  public func head(url: URL, userAgent: String, timeout: TimeInterval) async {
    guard !Task.isCancelled else { return }
    guard
      TrustedEndpointPolicy.isTrustedOpenCodeURL(url)
        || TrustedEndpointPolicy.isTrustedOpenAIAPIURL(url)
        || TrustedEndpointPolicy.isTrustedOpenAIAuthURL(url)
    else { return }
    let clampedTimeout = timeout.isFinite ? min(max(timeout, 1), 30) : 10
    var request = URLRequest(url: url, timeoutInterval: clampedTimeout)
    request.httpMethod = "HEAD"
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    let operationID = sessionDelegate.beginOperation()
    _ = try? await performBuffered(
      request, limits: defaultLimits, operationID: operationID)
  }

  /// Cancels operations started before this call synchronously while keeping the shared ephemeral session reusable.
  /// Requests started after this call are never affected by an earlier stop.
  public func cancelAll() {
    sessionDelegate.cancelAllTasks()
  }

  /// Releases the underlying URLSession and cancels pending tasks. Do not call on shared transports.
  public func invalidate() {
    session.invalidateAndCancel()
  }

  private func performBuffered(
    _ request: URLRequest,
    limits: HTTPStreamLimits,
    operationID: UInt64
  ) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    let handler = BufferedTaskHandler(limits: limits)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let task = session.dataTask(with: request)
        let outcome = sessionDelegate.attach(
          handler, to: task, operationID: operationID,
          start: { handler.attach(task: task, continuation: continuation) })
        if outcome == .cancelledByStop {
          handler.cancel()
          _ = handler.attach(task: task, continuation: continuation)
        }
      }
    } onCancel: {
      handler.cancel()
    }
  }
}
