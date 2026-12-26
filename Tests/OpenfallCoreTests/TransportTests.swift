import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenfallCore

private func tExpect(_ condition: Bool, file: StaticString = #file, line: UInt = #line) {
  if !condition { fatalError("Transport test expectation failed", file: file, line: line) }
}

private func tRequire<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) throws -> T {
  guard let value else { fatalError("Transport test missing value", file: file, line: line) }
  return value
}

private func tWait(
  timeoutMs: Int = 2_000,
  until predicate: @escaping @Sendable () -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
  while ContinuousClock.now < deadline {
    if predicate() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return predicate()
}

private final class TransportEventLog: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [HTTPTransportEvent] = []

  func append(_ event: HTTPTransportEvent) {
    lock.lock()
    values.append(event)
    lock.unlock()
  }

  var all: [HTTPTransportEvent] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

private final class TransportDiagnosticsLog: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [ResponsesStreamDiagnostics] = []

  func append(_ diagnostics: ResponsesStreamDiagnostics) {
    lock.lock()
    values.append(diagnostics)
    lock.unlock()
  }

  var all: [ResponsesStreamDiagnostics] {
    lock.lock()
    defer { lock.unlock() }
    return values
  }
}

/// Offline URLProtocol covering scripted bytes, connection-loss errors, hangs, and stop tracking.
final class TransportTestURLProtocol: URLProtocol, @unchecked Sendable {
  struct Stub: Sendable {
    var statusCode: Int = 200
    var headers: [String: String] = ["Content-Type": "text/event-stream"]
    var chunks: [Data] = []
    var error: URLError?
    var hangBeforeHeaders = false
    var hangOpen = false
  }

  private final class State: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Stub] = []
    private var recorded: [URLRequest] = []
    private var started = 0
    private var stopped = 0

    func reset(_ stubs: [Stub]) {
      lock.lock()
      queue = stubs
      recorded = []
      started = 0
      stopped = 0
      lock.unlock()
    }

    func next(for request: URLRequest) -> Stub {
      lock.lock()
      recorded.append(request)
      started += 1
      let stub: Stub
      if queue.isEmpty {
        stub = Stub(
          statusCode: 500,
          headers: ["Content-Type": "application/json"],
          chunks: [Data(#"{"error":{"message":"No scripted transport response"}}"#.utf8)])
      } else {
        stub = queue.removeFirst()
      }
      lock.unlock()
      return stub
    }

    func recordStop() {
      lock.lock()
      stopped += 1
      lock.unlock()
    }

    var requests: [URLRequest] {
      lock.lock()
      defer { lock.unlock() }
      return recorded
    }

    var startedCount: Int {
      lock.lock()
      defer { lock.unlock() }
      return started
    }

    var stoppedCount: Int {
      lock.lock()
      defer { lock.unlock() }
      return stopped
    }
  }

  private static let state = State()
  private let localLock = NSLock()
  private var locallyStopped = false

  static func reset(_ stubs: [Stub]) { state.reset(stubs) }
  static func requests() -> [URLRequest] { state.requests }
  static var startedCount: Int { state.startedCount }
  static var stoppedCount: Int { state.stoppedCount }

  private var isStopped: Bool {
    localLock.lock()
    defer { localLock.unlock() }
    return locallyStopped
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let stub = Self.state.next(for: request)
    if let error = stub.error {
      client?.urlProtocol(self, didFailWithError: error)
      return
    }
    if stub.hangBeforeHeaders { return }
    let url = request.url ?? URL(string: "https://api.openai.com/v1/responses")!
    let response = HTTPURLResponse(
      url: url,
      statusCode: stub.statusCode,
      httpVersion: "HTTP/1.1",
      headerFields: stub.headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    for chunk in stub.chunks {
      if isStopped { return }
      client?.urlProtocol(self, didLoad: chunk)
    }
    if stub.hangOpen || isStopped { return }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {
    localLock.lock()
    locallyStopped = true
    localLock.unlock()
    Self.state.recordStop()
  }
}

private func tSelection() -> ModelSelection {
  let account = ProviderAccountRef(
    provider: .chatGPT, accountID: "sub1:acct1", displayLabel: "me")
  let model = ModelDescriptor(
    id: "gpt-6.1-terra",
    displayName: "GPT-6.1 Terra",
    provider: .chatGPT,
    transport: .responses,
    capabilities: ModelCapabilities(isVerified: true)
  )
  return ModelSelection(account: account, model: model)
}

private func tChunks(_ data: Data, size: Int) -> [Data] {
  guard size > 0 else { return [data] }
  var chunks: [Data] = []
  var offset = data.startIndex
  while offset < data.endIndex {
    let end = data.index(offset, offsetBy: size, limitedBy: data.endIndex) ?? data.endIndex
    chunks.append(Data(data[offset..<end]))
    offset = end
  }
  return chunks
}

private func tAsyncChunks(_ chunks: [Data]) -> AsyncThrowingStream<Data, Error> {
  AsyncThrowingStream<Data, Error> { continuation in
    let task = Task {
      for chunk in chunks {
        if Task.isCancelled {
          continuation.finish(throwing: CancellationError())
          return
        }
        continuation.yield(chunk)
      }
      continuation.finish()
    }
    continuation.onTermination = { @Sendable _ in task.cancel() }
  }
}

private func tSubscriptionPayload(
  secret: String,
  userText: String
) -> Data {
  let sse = (
    "event: response.created\r\n"
      + #"data: {"type":"response.created","response":{"id":"r1","status":"in_progress"}}"#
      + "\r\n\r\n"
      + ": keep-alive\r\n\r\n"
      + "event: response.output_text.delta\r\n"
      + #"data: {"type":"response.output_text.delta","delta":"Hello "}"#
      + "\r\n\r\n"
      + "event: response.output_text.delta\r\n"
      + #"data: {"type":"response.output_text.delta","delta":"world"}"#
      + "\r\n\r\n"
      + "event: response.output_text.done\r\n"
      + #"data: {"type":"response.output_text.done","output_index":0,"content_index":0,"text":"Hello world"}"#
      + "\r\n\r\n"
      + "event: response.completed\r\n"
      + #"data: {"type":"response.completed","response":{"status":"completed","output_text":"Hello world","usage":{"input_tokens":10,"input_tokens_details":{"cached_tokens":4},"output_tokens":3,"output_tokens_details":{"reasoning_tokens":1},"total_tokens":13}}}"#
      + "\r\n\r\n"
      + "data: [DONE]\r\n\r\n"
  )
  _ = secret
  _ = userText
  return Data(sse.utf8)
}

struct TransportTests {
  func all() async throws {
    try validatesTransportConfigurationPoliciesAndRequestContract()
    try await decodesSSEWithBoundsAndLineStreamErrors()
    try sanitizesConnectionMetricsTimingAndUsageDiagnostics()
    try await streamsRealTransportWithEventsAndFinishedMetrics()
    try await returnsCompletionWithPrivacySafeDiagnostics()
    try await validatesCompletionAndDiagnosesFailures()
    try await cancelsStreamingAndBufferedRequestsFast()
    try await cancelAllKeepsTransportReusable()
    try await cancelAllDoesNotCancelRequestsStartedAfterStop()
    try await retriesOnlyIdempotentReadsOnConnectionLoss()
    try await enforcesQueueLineTotalBodyAndErrorBounds()
    try await headWarmsTrustedEndpointsWithoutCredentials()
  }

  func validatesTransportConfigurationPoliciesAndRequestContract() throws {
    let limits = HTTPStreamLimits(
      maxLineBytes: 123, maxTotalBytes: 456, maxLines: 7,
      maxQueuedLines: 9, maxQueuedBytes: 11, maxErrorBodyBytes: 13,
      maxDataBytes: 15, requestTimeout: 17, resourceTimeout: 19)
    let config = EphemeralHTTPTransport.makeConfiguration(
      protocolClasses: [TransportTestURLProtocol.self], limits: limits)
    tExpect(config.httpShouldSetCookies == false)
    tExpect(config.httpCookieAcceptPolicy == .never)
    tExpect(config.httpCookieStorage == nil)
    tExpect(config.urlCache == nil)
    tExpect(config.urlCredentialStorage == nil)
    tExpect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    tExpect(config.httpShouldUsePipelining == false)
    #if canImport(Darwin)
      tExpect(config.waitsForConnectivity == false)
    #endif
    tExpect(config.timeoutIntervalForRequest == 17)
    tExpect(config.timeoutIntervalForResource == 19)
    tExpect(config.httpMaximumConnectionsPerHost == 4)

    let customLimits = ResponsesStreamLimits(
      maxEventBytes: 20, maxTotalBytes: 30, maxLines: 40, maxEvents: 50,
      requestTimeout: 7, resourceTimeout: 8)
    tExpect(customLimits.transportLimits.maxLineBytes == SSELineDecoder.defaultMaxLineBytes)
    tExpect(customLimits.transportLimits.maxTotalBytes == 30)
    tExpect(customLimits.transportLimits.maxLines == 40)
    tExpect(customLimits.transportLimits.requestTimeout == 7)
    tExpect(customLimits.transportLimits.resourceTimeout == 8)

    let secret = "oat_TRANSPORT_SECRET_12345"
    let selection = tSelection()
    let request = try ResponsesRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
      selection: selection, timeoutInterval: 7.5)
    tExpect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
    tExpect(request.httpMethod == "POST")
    tExpect(request.timeoutInterval == 7.5)
    tExpect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + secret)
    tExpect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    tExpect(request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
    tExpect(request.value(forHTTPHeaderField: "User-Agent") == "Windwake/0.2")
    let body = try tRequire(
      try JSONSerialization.jsonObject(with: try tRequire(request.httpBody)) as? [String: Any])
    tExpect(
      Set(body.keys) == Set(["model", "instructions", "input", "store", "stream"]))
    tExpect(body["model"] as? String == "gpt-6.1-terra")
    tExpect(body["instructions"] as? String == "sys")
    tExpect(body["store"] as? Bool == false)
    tExpect(body["stream"] as? Bool == true)
    let input = try tRequire(body["input"] as? [[String: String]])
    tExpect(input == [["role": "user", "content": "usr"]])

    tExpect(
      TrustedEndpointPolicy.isTrustedOpenAIAPIURL(
        URL(string: "https://api.openai.com/v1/responses")!))
    tExpect(
      !TrustedEndpointPolicy.isTrustedOpenAIAPIURL(
        URL(string: "http://api.openai.com/v1/responses")!))
    tExpect(
      !TrustedEndpointPolicy.isTrustedOpenAIAPIURL(
        URL(string: "https://chatgpt.com/backend-api/wham/responses")!))
    tExpect(
      !TrustedEndpointPolicy.isTrustedOpenAIAPIURL(
        URL(string: "https://api.openai.com.evil.example/v1/responses")!))
    tExpect(
      !TrustedEndpointPolicy.isTrustedOpenAIAPIURL(
        URL(string: "https://user:pass@api.openai.com/v1/responses")!))
    tExpect(
      TrustedEndpointPolicy.isSameTrustedOrigin(
        URL(string: "https://api.openai.com/v1/other")!,
        as: URL(string: "https://api.openai.com/v1/responses")!))
    tExpect(
      !TrustedEndpointPolicy.isSameTrustedOrigin(
        URL(string: "https://evil.example/v1/responses")!,
        as: URL(string: "https://api.openai.com/v1/responses")!))
    tExpect(
      !TrustedEndpointPolicy.isSameTrustedOrigin(
        URL(string: "http://api.openai.com/v1/responses")!,
        as: URL(string: "https://api.openai.com/v1/responses")!))

    do {
      _ = try ResponsesRequestBuilder.request(
        instructions: "sys", user: "usr", credential: .oauthAccessToken("   "),
        selection: selection)
      fatalError("Expected blank credential rejection")
    } catch is Problem {}
  }

  func decodesSSEWithBoundsAndLineStreamErrors() async throws {
    let mixed = Data("a\r\n\r\nb\n\nc\r\rd\r\n\ne\n\rf\r\r\ng".utf8)
    for size in [1, 2, 3, 5, 7, mixed.count] {
      var decoder = SSELineDecoder()
      var lines: [String] = []
      for chunk in tChunks(mixed, size: size) {
        lines.append(contentsOf: try decoder.feed(chunk))
      }
      if let trailing = try decoder.finishChecked() { lines.append(trailing) }
      tExpect(lines == ["a", "", "b", "", "c", "", "d", "", "e", "", "f", "", "g"])
    }

    var lineLimited = SSELineDecoder(maxLineBytes: 5)
    tExpect(try lineLimited.feed(Data("12345\r\n".utf8)) == ["12345"])
    do {
      _ = try lineLimited.feed(Data("123456\n".utf8))
      fatalError("Expected max line rejection")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("line exceeded maximum size"))
    }

    var totalLimited = SSELineDecoder(maxTotalBytes: 4)
    tExpect(try totalLimited.feed(Data("abcd".utf8)).isEmpty)
    tExpect(totalLimited.bytesProcessed == 4)
    do {
      _ = try totalLimited.feed(Data("e".utf8))
      fatalError("Expected max total byte rejection")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("exceeded maximum size"))
    }

    var lineCountLimited = SSELineDecoder(maxLines: 2)
    tExpect(try lineCountLimited.feed(Data("a\nb\n".utf8)) == ["a", "b"])
    tExpect(try lineCountLimited.feed(Data("c".utf8)).isEmpty)
    do {
      _ = try lineCountLimited.finishChecked()
      fatalError("Expected trailing line count bound")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("exceeded maximum line count"))
    }
    tExpect(lineCountLimited.finish() == nil)

    var trailingLineCount = SSELineDecoder(maxLines: 2)
    do {
      _ = try trailingLineCount.feed(Data("a\nb\nc\n".utf8))
      fatalError("Expected third terminated line rejection")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("exceeded maximum line count"))
    }
    tExpect(trailingLineCount.linesEmitted == 2)

    let chunkStream = SSELineDecoder.lineStream(
      from: tAsyncChunks(tChunks(Data("a\r\n\r\nb\n".utf8), size: 1)),
      maxLineBytes: 8, maxTotalBytes: 100, maxLines: 10)
    var streamed: [String] = []
    for try await line in chunkStream { streamed.append(line) }
    tExpect(streamed == ["a", "", "b"])

    let failingStream = SSELineDecoder.lineStream(
      from: tAsyncChunks([Data("123456\n".utf8)]),
      maxLineBytes: 4, maxTotalBytes: 100, maxLines: 10)
    do {
      for try await _ in failingStream {}
      fatalError("Expected lineStream max line failure")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("line exceeded maximum size"))
    }
  }

  func sanitizesConnectionMetricsTimingAndUsageDiagnostics() throws {
    let metrics = HTTPConnectionMetrics(
      reusedConnection: true,
      networkProtocol: "  H2 ",
      fetchMs: 12.5,
      dnsMs: 1.25,
      connectMs: -1,
      tlsMs: .infinity,
      requestStartToResponseStartMs: 3.5)
    tExpect(metrics.reusedConnection == true)
    tExpect(metrics.networkProtocol == "h2")
    tExpect(metrics.fetchMs == 12.5)
    tExpect(metrics.dnsMs == 1.25)
    tExpect(metrics.connectMs == nil)
    tExpect(metrics.tlsMs == nil)
    tExpect(metrics.requestStartToResponseStartMs == 3.5)
    let disallowed = HTTPConnectionMetrics(
      reusedConnection: false, networkProtocol: "HTTP/2", fetchMs: .infinity,
      dnsMs: .nan, connectMs: 0, tlsMs: -0.1)
    tExpect(disallowed.networkProtocol == nil)
    tExpect(disallowed.dnsMs == nil)
    tExpect(disallowed.connectMs == 0)
    tExpect(disallowed.tlsMs == nil)
    tExpect(disallowed.fetchMs == nil)

    let usage = ResponsesTokenUsage(
      inputTokens: -5, cachedInputTokens: 4, outputTokens: -1,
      reasoningTokens: 2, totalTokens: 6)
    tExpect(usage.inputTokens == 0)
    tExpect(usage.cachedInputTokens == 4)
    tExpect(usage.outputTokens == 0)
    tExpect(usage.reasoningTokens == 2)
    tExpect(usage.totalTokens == 6)

    let diagnostics = ResponsesStreamDiagnostics(
      statusCode: 200,
      outcome: .completed,
      headersMs: -1,
      firstEventMs: .nan,
      firstTextDeltaMs: .infinity,
      completedMs: -3,
      eventCount: -1,
      lineCount: -2,
      commentLineCount: -3,
      bytesReceived: -4,
      reusedConnection: true,
      networkProtocol: "HTTP/2",
      dnsMs: 1.25,
      connectMs: -2,
      tlsMs: .nan,
      fetchMs: 5,
      requestStartToResponseStartMs: 6,
      usage: usage)
    tExpect(diagnostics.headersMs == nil)
    tExpect(diagnostics.firstEventMs == nil)
    tExpect(diagnostics.firstTextDeltaMs == nil)
    tExpect(diagnostics.completedMs == 0)
    tExpect(diagnostics.eventCount == 0)
    tExpect(diagnostics.lineCount == 0)
    tExpect(diagnostics.commentLineCount == 0)
    tExpect(diagnostics.bytesReceived == 0)
    tExpect(diagnostics.networkProtocol == nil)
    tExpect(diagnostics.dnsMs == 1.25)
    tExpect(diagnostics.connectMs == nil)
    tExpect(diagnostics.tlsMs == nil)
    tExpect(diagnostics.fetchMs == 5)
    tExpect(diagnostics.requestStartToResponseStartMs == 6)
    let description = diagnostics.description
    tExpect(description.contains("outcome=completed"))
    tExpect(description.contains("dnsMs=1.2"))
    tExpect(description.contains("fetchMs=5.0"))
    tExpect(description.contains("ttfbMs=6.0"))
    tExpect(!description.contains("https"))
    tExpect(!description.contains("api.openai.com"))
    tExpect(!description.contains("HTTP/2"))
  }

  func streamsRealTransportWithEventsAndFinishedMetrics() async throws {
    let payload = tSubscriptionPayload(secret: "oat_secret", userText: "private")
    let chunks = tChunks(payload, size: 13)
    TransportTestURLProtocol.reset([
      .init(statusCode: 200, chunks: chunks, hangOpen: false)
    ])
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let request = try ResponsesRequestBuilder.request(
      instructions: "sys", user: "private", credential: .oauthAccessToken("oat_secret"),
      selection: tSelection())
    let log = TransportEventLog()
    let (http, lines) = try await transport.streamLines(
      for: request,
      limits: HTTPStreamLimits(maxQueuedLines: 1_024, maxQueuedBytes: 1_048_576),
      onEvent: { log.append($0) })
    tExpect(http.statusCode == 200)
    var received: [String] = []
    for try await line in lines {
      received.append(line)
    }
    tExpect(received.contains(""))
    tExpect(received.contains(": keep-alive"))
    tExpect(TransportTestURLProtocol.requests().count == 1)

    let events = log.all
    let headersEvent = events.first {
      if case .responseHeaders(let status, let ms) = $0 {
        return status == 200 && ms.isFinite && ms >= 0
      }
      return false
    }
    tExpect(headersEvent != nil)
    let finishedEvent = events.compactMap { event -> (Int, Int)? in
      if case .finished(let bytes, let lines) = event { return (bytes, lines) }
      return nil
    }.first
    let finished = try tRequire(finishedEvent)
    tExpect(finished.0 == payload.count)
    tExpect(finished.1 == received.count)
    tExpect(!events.contains(.cancelled))
    for event in events {
      if case .metrics(let metrics) = event {
        if let proto = metrics.networkProtocol {
          tExpect(["h3", "h2", "http/1.1", "http/1.0", "spdy/3.1"].contains(proto))
        }
      }
    }
  }

  func returnsCompletionWithPrivacySafeDiagnostics() async throws {
    let secret = "oat_PRIVATE_DIAGNOSTIC_TOKEN_98765"
    let userText = "PRIVATE_USER_DOCUMENT_MARKER"
    let payload = tSubscriptionPayload(secret: secret, userText: userText)
    TransportTestURLProtocol.reset([
      .init(statusCode: 200, chunks: tChunks(payload, size: 11), hangOpen: false)
    ])
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let log = TransportDiagnosticsLog()
    let result = try await ResponsesClient.completeWithDiagnostics(
      instructions: "sys", user: userText,
      credential: .oauthAccessToken(secret), selection: tSelection(),
      transport: transport,
      onDiagnostics: { log.append($0) })
    tExpect(result.completion.text == "Hello world")
    tExpect(result.completion.tokens == 13)
    let diagnostics = result.diagnostics
    tExpect(diagnostics.statusCode == 200)
    tExpect(diagnostics.outcome == .completed)
    tExpect(diagnostics.headersMs != nil && diagnostics.headersMs! >= 0)
    tExpect(diagnostics.firstEventMs != nil && diagnostics.firstEventMs! >= 0)
    tExpect(diagnostics.firstTextDeltaMs != nil && diagnostics.firstTextDeltaMs! >= 0)
    tExpect(
      diagnostics.completedMs >= (diagnostics.firstTextDeltaMs ?? 0))
    tExpect(diagnostics.eventCount >= 4)
    tExpect(diagnostics.lineCount > 0)
    tExpect(diagnostics.commentLineCount == 1)
    tExpect(diagnostics.bytesReceived > 0)
    tExpect(diagnostics.usage == ResponsesTokenUsage(
      inputTokens: 10, cachedInputTokens: 4, outputTokens: 3,
      reasoningTokens: 1, totalTokens: 13))
    let emitted = log.all
    tExpect(emitted.count == 1)
    tExpect(emitted[0].outcome == .completed)
    tExpect(emitted[0].statusCode == 200)
    for text in [diagnostics.description, emitted[0].description] {
      tExpect(!text.contains(secret))
      tExpect(!text.contains(userText))
      tExpect(!text.contains("https"))
      tExpect(!text.contains("api.openai.com"))
      tExpect(!text.contains("PRIVATE"))
    }
  }

  func validatesCompletionAndDiagnosesFailures() async throws {
    let secret = "oat_FAILURE_SECRET_4242"
    let userText = "PRIVATE_FAILURE_MARKER"
    TransportTestURLProtocol.reset([])
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let diagnosticsLog = TransportDiagnosticsLog()

    func run(_ stubs: [TransportTestURLProtocol.Stub], limits: ResponsesStreamLimits = .default)
      async -> Error?
    {
      TransportTestURLProtocol.reset(stubs)
      do {
        _ = try await ResponsesClient.completeWithDiagnostics(
          instructions: "sys", user: userText,
          credential: .oauthAccessToken(secret), selection: tSelection(),
          transport: transport, limits: limits,
          onDiagnostics: { diagnosticsLog.append($0) })
        return nil
      } catch {
        return error
      }
    }

    // Missing SSE delimiters merge two JSON events and fail closed as malformed.
    let missingDelimiter = Data((
      "event: response.created\r\n"
        + #"data: {"type":"response.created","response":{"id":"r1","status":"in_progress"}}"#
        + "\r\n"
        + "event: response.completed\r\n"
        + #"data: {"type":"response.completed","response":{"status":"completed","output_text":"ok"}}"#
        + "\r\n"
    ).utf8)
    let malformed = await run([
      .init(statusCode: 200, chunks: [missingDelimiter], hangOpen: false)
    ])
    if let error = malformed as? Problem {
      tExpect(error.localizedDescription.contains("Malformed response stream event"))
      tExpect(!error.localizedDescription.contains(secret))
      tExpect(!error.localizedDescription.contains(userText))
    } else {
      fatalError("Expected malformed stream Problem")
    }
    tExpect(diagnosticsLog.all.last?.outcome == .malformed)

    // Partial delta without response.completed never returns a completion.
    let partial = Data((
      "event: response.output_text.delta\r\n"
        + #"data: {"type":"response.output_text.delta","delta":"partial"}"#
        + "\r\n\r\n"
    ).utf8)
    let cut = await run([
      .init(statusCode: 200, chunks: [partial], hangOpen: false)
    ])
    if let error = cut as? Problem {
      tExpect(error.localizedDescription.contains("ended before completion"))
    } else {
      fatalError("Expected incomplete stream Problem")
    }
    tExpect(diagnosticsLog.all.last?.outcome == .incomplete)

    // Refusal events fail closed.
    let refusal = Data((
      "event: response.refusal.delta\r\n"
        + #"data: {"type":"response.refusal.delta","delta":"\#(userText) \#(secret)"}"#
        + "\r\n\r\n"
    ).utf8)
    let refused = await run([
      .init(statusCode: 200, chunks: [refusal], hangOpen: false)
    ])
    if let error = refused as? Problem {
      tExpect(error.localizedDescription.contains("refused"))
      tExpect(!error.localizedDescription.contains(secret))
      tExpect(!error.localizedDescription.contains(userText))
    } else {
      fatalError("Expected refusal Problem")
    }
    tExpect(diagnosticsLog.all.last?.outcome == .refused)

    // response.completed with failed/incomplete status cannot complete.
    let badStatus = Data((
      "event: response.completed\r\n"
        + #"data: {"type":"response.completed","response":{"status":"incomplete","output_text":"partial"}}"#
        + "\r\n\r\n"
    ).utf8)
    _ = await run([.init(statusCode: 200, chunks: [badStatus], hangOpen: false)])
    tExpect(diagnosticsLog.all.last?.outcome == .incomplete)

    // Non-200 error bodies are bounded and redacted.
    let errorBody = Data((
      #"{"error":{"code":"rate_limit_exceeded","message":"\#(secret) "#
        + String(repeating: "A", count: 200) + "TAIL_NOT_READ\"}}"
    ).utf8)
    let httpError = await run(
      [
        .init(
          statusCode: 429,
          headers: ["Content-Type": "application/json"],
          chunks: [errorBody], hangOpen: false)
      ],
      limits: ResponsesStreamLimits(maxErrorBodyBytes: 48))
    if let error = httpError as? CatalogError {
      if case .quotaExhausted(let provider, let detail) = error {
        tExpect(provider == .chatGPT)
        tExpect(detail?.contains(secret) != true)
        tExpect(detail?.contains("TAIL_NOT_READ") != true)
      } else {
        fatalError("Expected quotaExhausted, got \(error)")
      }
    } else {
      fatalError("Expected CatalogError quotaExhausted")
    }
    let httpDiagnostics = try tRequire(diagnosticsLog.all.last)
    tExpect(httpDiagnostics.outcome == .httpError)
    tExpect(httpDiagnostics.statusCode == 429)
    tExpect(!httpDiagnostics.description.contains(secret))
    tExpect(httpDiagnostics.bytesReceived <= 48 || httpDiagnostics.bytesReceived == errorBody.count)

    // Stream-level quota error preserves typed classification and redaction.
    let streamQuota = Data((
      "event: response.failed\r\n"
        + #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"cap \#(secret)"}}}"#
        + "\r\n\r\n"
    ).utf8)
    let streamError = await run([
      .init(statusCode: 200, chunks: [streamQuota], hangOpen: false)
    ])
    if let error = streamError as? CatalogError {
      if case .quotaExhausted(.chatGPT, let detail) = error {
        tExpect(detail?.contains("<redacted>") == true)
        tExpect(detail?.contains(secret) != true)
      } else {
        fatalError("Expected quotaExhausted")
      }
    } else {
      fatalError("Expected CatalogError quotaExhausted")
    }
    tExpect(diagnosticsLog.all.last?.outcome == .streamError)
  }

  func cancelsStreamingAndBufferedRequestsFast() async throws {
    let secret = "oat_CANCEL_SECRET_1111"
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let request = try ResponsesRequestBuilder.request(
      instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
      selection: tSelection())

    // 1. Breaking out of the stream releases disposal and cancels the URLSession task.
    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200,
        chunks: [Data("event: response.created\r\ndata: {}\r\n\r\n".utf8)],
        hangOpen: true)
    ])
    let events = TransportEventLog()
    func firstLineThenReturn() async throws -> String? {
      let (_, lines) = try await transport.streamLines(
        for: request, limits: .default, onEvent: { events.append($0) })
      var iterator = lines.makeAsyncIterator()
      return try await iterator.next()
    }
    let first = try await firstLineThenReturn()
    tExpect(first == "event: response.created")
    let stoppedAfterBreak = await tWait {
      TransportTestURLProtocol.stoppedCount >= 1
    }
    tExpect(stoppedAfterBreak)
    tExpect(await tWait { events.all.contains(.cancelled) })

    // 2. Cancelling a consumer task while awaiting stream lines cancels fast.
    TransportTestURLProtocol.reset([
      .init(statusCode: 200, chunks: [], hangOpen: true)
    ])
    let diagnosticsLog = TransportDiagnosticsLog()
    let consumer = Task {
      try await ResponsesClient.completeWithDiagnostics(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: tSelection(), transport: transport,
        onDiagnostics: { diagnosticsLog.append($0) })
    }
    tExpect(await tWait { TransportTestURLProtocol.startedCount >= 1 })
    try? await Task.sleep(for: .milliseconds(25))
    consumer.cancel()
    do {
      _ = try await consumer.value
      fatalError("Expected consumer cancellation")
    } catch is CancellationError {
    } catch let error as URLError where error.code == .cancelled {
    } catch {
      tExpect(error is CancellationError || (error as? URLError)?.code == .cancelled)
    }
    tExpect(await tWait { TransportTestURLProtocol.stoppedCount >= 1 })
    tExpect(await tWait { diagnosticsLog.all.last?.outcome == .cancelled })
    tExpect(diagnosticsLog.all.last?.statusCode == 200)
    tExpect(!(diagnosticsLog.all.last?.description.contains(secret) ?? true))

    // 3. Cancelling buffered data(for:) cancels the task and preserves cancellation error.
    TransportTestURLProtocol.reset([
      .init(hangBeforeHeaders: true)
    ])
    let buffered = Task {
      try await transport.data(for: request)
    }
    tExpect(await tWait { TransportTestURLProtocol.startedCount >= 1 })
    buffered.cancel()
    do {
      _ = try await buffered.value
      fatalError("Expected buffered cancellation")
    } catch let error as URLError {
      tExpect(error.code == .cancelled)
    } catch is CancellationError {
    } catch {
      fatalError("Expected URLError.cancelled or CancellationError, got \(error)")
    }
    tExpect(await tWait { TransportTestURLProtocol.stoppedCount >= 1 })

    // 4. Pre-cancelled tasks never start a request.
    TransportTestURLProtocol.reset([.init(statusCode: 200, chunks: [Data("ok".utf8)], hangOpen: false)])
    let preCancelledData = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await transport.data(for: request)
    }
    do {
      _ = try await preCancelledData.value
      fatalError("Expected pre-cancelled data rejection")
    } catch is CancellationError {}
    let preCancelledStream = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await transport.streamLines(for: request)
    }
    do {
      _ = try await preCancelledStream.value
      fatalError("Expected pre-cancelled stream rejection")
    } catch is CancellationError {}
    tExpect(await tWait { TransportTestURLProtocol.requests().isEmpty })
  }

  func cancelAllKeepsTransportReusable() async throws {
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    TransportTestURLProtocol.reset([
      .init(hangBeforeHeaders: true),
      .init(hangBeforeHeaders: true),
    ])
    let first = Task { try await transport.data(for: request) }
    let second = Task { try await transport.data(for: request) }
    tExpect(await tWait { TransportTestURLProtocol.startedCount == 2 })
    transport.cancelAll()
    for task in [first, second] {
      do {
        _ = try await task.value
        fatalError("Expected cancelAll task cancellation")
      } catch let error as URLError {
        tExpect(error.code == .cancelled)
      } catch is CancellationError {
      } catch {
        fatalError("Expected cancellation, got \(error)")
      }
    }
    tExpect(await tWait { TransportTestURLProtocol.stoppedCount >= 2 })

    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200, headers: ["Content-Type": "application/json"],
        chunks: [Data("reused".utf8)], hangOpen: false)
    ])
    let (data, response) = try await transport.data(for: request)
    tExpect(response.statusCode == 200)
    tExpect(String(decoding: data, as: UTF8.self) == "reused")
    tExpect(TransportTestURLProtocol.requests().count == 1)
  }

  func cancelAllDoesNotCancelRequestsStartedAfterStop() async throws {
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    var stubs: [TransportTestURLProtocol.Stub] = [
      .init(hangBeforeHeaders: true),
      .init(statusCode: 200, chunks: [], hangOpen: true),
    ]
    let freshStub = TransportTestURLProtocol.Stub(
      statusCode: 200, headers: ["Content-Type": "application/json"],
      chunks: [Data("fresh".utf8)], hangOpen: false)
    stubs.append(contentsOf: Array(repeating: freshStub, count: 4))
    TransportTestURLProtocol.reset(stubs)

    let oldBuffered = Task { _ = try await transport.data(for: request) }
    let oldStream = Task {
      let (_, lines) = try await transport.streamLines(for: request)
      for try await _ in lines {}
    }
    tExpect(await tWait { TransportTestURLProtocol.startedCount == 2 })

    transport.cancelAll()
    let newBuffered = (0..<2).map { _ in
      Task { try await transport.data(for: request) }
    }
    let newStreams = (0..<2).map { _ in
      Task { () async throws -> [String] in
        let (response, lines) = try await transport.streamLines(for: request)
        var received: [String] = []
        for try await line in lines { received.append(line) }
        return ["\(response.statusCode)"] + received
      }
    }

    for task in newBuffered {
      let (data, response) = try await task.value
      tExpect(response.statusCode == 200)
      tExpect(String(decoding: data, as: UTF8.self) == "fresh")
    }
    for task in newStreams {
      let received = try await task.value
      tExpect(received == ["200", "fresh"])
    }

    for task in [oldBuffered, oldStream] {
      do {
        try await task.value
        fatalError("Expected cancelAll task cancellation")
      } catch let error as URLError {
        tExpect(error.code == .cancelled)
      } catch is CancellationError {
      } catch {
        fatalError("Expected cancellation, got \(error)")
      }
    }
    tExpect(await tWait { TransportTestURLProtocol.stoppedCount >= 2 })
    tExpect(TransportTestURLProtocol.requests().count == 6)
  }

  func retriesOnlyIdempotentReadsOnConnectionLoss() async throws {
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let get = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    TransportTestURLProtocol.reset([
      .init(error: URLError(.networkConnectionLost)),
      .init(
        statusCode: 200, headers: ["Content-Type": "application/json"],
        chunks: [Data("ok".utf8)], hangOpen: false),
    ])
    let (data, response) = try await transport.data(for: get)
    tExpect(response.statusCode == 200)
    tExpect(String(decoding: data, as: UTF8.self) == "ok")
    let getRequests = TransportTestURLProtocol.requests()
    tExpect(getRequests.count == 2)
    tExpect(getRequests.allSatisfy { $0.httpMethod?.uppercased() == "GET" })

    let post = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
    var mutablePost = post
    mutablePost.httpMethod = "POST"
    mutablePost.httpBody = Data("{}".utf8)
    TransportTestURLProtocol.reset([
      .init(error: URLError(.networkConnectionLost)),
      .init(statusCode: 200, headers: [:], chunks: [Data("never".utf8)], hangOpen: false),
    ])
    do {
      _ = try await transport.data(for: mutablePost)
      fatalError("Expected POST not retried")
    } catch let error as URLError {
      tExpect(error.code == .networkConnectionLost)
    }
    tExpect(TransportTestURLProtocol.requests().count == 1)
  }

  func enforcesQueueLineTotalBodyAndErrorBounds() async throws {
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    let secret = "oat_BOUND_SECRET_2222"
    let request = try ResponsesRequestBuilder.request(
      instructions: "sys", user: "PRIVATE_BOUND_MARKER",
      credential: .oauthAccessToken(secret), selection: tSelection())

    // Queue line overflow fails closed rather than dropping SSE delimiters.
    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200,
        chunks: [Data(((0..<12).map { "data: line\($0)\n" }.joined() + "\n").utf8)],
        hangOpen: true)
    ])
    let (_, queuedLines) = try await transport.streamLines(
      for: request,
      limits: HTTPStreamLimits(maxLines: 100, maxQueuedLines: 3, maxQueuedBytes: 1_024),
      onEvent: nil)
    try? await Task.sleep(for: .milliseconds(25))
    do {
      for try await _ in queuedLines {}
      fatalError("Expected queue overflow failure")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("buffer exceeded limit"))
      tExpect(error.localizedDescription.contains("Nothing was executed."))
    }
    tExpect(await tWait { TransportTestURLProtocol.stoppedCount >= 1 })

    // Queue byte overflow also fails closed.
    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200,
        chunks: [Data("data: too-large-line\n\n".utf8)],
        hangOpen: true)
    ])
    let (_, byteLines) = try await transport.streamLines(
      for: request,
      limits: HTTPStreamLimits(maxLines: 100, maxQueuedLines: 100, maxQueuedBytes: 4),
      onEvent: nil)
    do {
      for try await _ in byteLines {}
      fatalError("Expected queue byte overflow failure")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("buffer exceeded limit"))
    }

    // Line size overflow through the real streaming transport.
    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200,
        chunks: [Data("0123456789\r\n".utf8)],
        hangOpen: false)
    ])
    let (_, lineStream) = try await transport.streamLines(
      for: request,
      limits: HTTPStreamLimits(maxLineBytes: 5, maxLines: 100),
      onEvent: nil)
    do {
      for try await _ in lineStream {}
      fatalError("Expected streaming line bound failure")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("line exceeded maximum size"))
    }

    // Total bytes / lines bounds surface as limitExceeded diagnostics.
    let diagnostics = TransportDiagnosticsLog()
    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200,
        chunks: [Data("data: 0123456789abcdef\n\n".utf8)],
        hangOpen: true)
    ])
    do {
      _ = try await ResponsesClient.completeWithDiagnostics(
        instructions: "sys", user: "PRIVATE_BOUND_MARKER",
        credential: .oauthAccessToken(secret), selection: tSelection(),
        transport: transport,
        limits: ResponsesStreamLimits(maxTotalBytes: 8, maxLines: 100),
        onDiagnostics: { diagnostics.append($0) })
      fatalError("Expected total byte bound failure")
    } catch is Problem {}
    tExpect(await tWait { diagnostics.all.last?.outcome == .limitExceeded })
    tExpect(!(diagnostics.all.last?.description.contains(secret) ?? true))

    TransportTestURLProtocol.reset([
      .init(statusCode: 200, chunks: [Data(": a\n: b\n: c\n: d\n\n".utf8)], hangOpen: true)
    ])
    do {
      _ = try await ResponsesClient.completeWithDiagnostics(
        instructions: "sys", user: "PRIVATE_BOUND_MARKER",
        credential: .oauthAccessToken(secret), selection: tSelection(),
        transport: transport,
        limits: ResponsesStreamLimits(maxTotalBytes: 1_024, maxLines: 3),
        onDiagnostics: { diagnostics.append($0) })
      fatalError("Expected line count bound failure")
    } catch is Problem {}
    tExpect(await tWait { diagnostics.all.last?.outcome == .limitExceeded })

    // Buffered response cap cancels the task and never returns oversized data.
    TransportTestURLProtocol.reset([
      .init(
        statusCode: 200, headers: ["Content-Type": "application/json"],
        chunks: [Data("0123456789".utf8)], hangOpen: true)
    ])
    let capped = EphemeralHTTPTransport(
      protocolClasses: [TransportTestURLProtocol.self],
      defaultLimits: HTTPStreamLimits(maxDataBytes: 8))
    do {
      _ = try await capped.data(for: request)
      fatalError("Expected buffered data cap")
    } catch let error as Problem {
      tExpect(error.localizedDescription.contains("Response exceeded maximum size"))
    }
    tExpect(await tWait { TransportTestURLProtocol.stoppedCount >= 1 })
  }

  func headWarmsTrustedEndpointsWithoutCredentials() async throws {
    let transport = EphemeralHTTPTransport(protocolClasses: [TransportTestURLProtocol.self])
    TransportTestURLProtocol.reset([
      .init(statusCode: 200, headers: [:], chunks: [], hangOpen: false)
    ])
    await transport.head(
      url: URL(string: "https://api.openai.com/v1/responses")!,
      userAgent: "Windwake/Test",
      timeout: 10)
    let requests = TransportTestURLProtocol.requests()
    tExpect(requests.count == 1)
    let request = try tRequire(requests.first)
    tExpect(request.httpMethod == "HEAD")
    tExpect(request.url?.absoluteString == "https://api.openai.com/v1/responses")
    tExpect(request.value(forHTTPHeaderField: "User-Agent") == "Windwake/Test")
    tExpect(request.value(forHTTPHeaderField: "Authorization") == nil)
    tExpect(request.httpBody == nil)

    TransportTestURLProtocol.reset([])
    for raw in [
      "https://evil.example/v1/responses",
      "http://api.openai.com/v1/responses",
      "https://api.openai.com.evil.example/v1/responses",
      "https://chatgpt.com/backend-api/wham/responses",
    ] {
      await transport.head(
        url: URL(string: raw)!, userAgent: "Windwake/Test", timeout: 10)
    }
    tExpect(TransportTestURLProtocol.requests().isEmpty)
  }
}
