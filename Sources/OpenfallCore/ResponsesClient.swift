import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct ResponsesCompletion: Equatable, Sendable {
  public let text: String
  public let tokens: Int?
  public init(text: String, tokens: Int?) {
    self.text = text
    self.tokens = tokens
  }
}

/// Privacy-safe outcome classification for a Responses SSE request.
public enum ResponsesStreamOutcome: String, Equatable, Sendable {
  case completed
  case cancelled
  case httpError
  case streamError
  case malformed
  case incomplete
  case refused
  case limitExceeded
  case transportError
}

/// Non-negative token counts extracted from `response.completed.response.usage`.
public struct ResponsesTokenUsage: Equatable, Sendable {
  public let inputTokens: Int?
  public let cachedInputTokens: Int?
  public let outputTokens: Int?
  public let reasoningTokens: Int?
  public let totalTokens: Int?

  public init(
    inputTokens: Int? = nil,
    cachedInputTokens: Int? = nil,
    outputTokens: Int? = nil,
    reasoningTokens: Int? = nil,
    totalTokens: Int? = nil
  ) {
    self.inputTokens = inputTokens.map { max(0, $0) }
    self.cachedInputTokens = cachedInputTokens.map { max(0, $0) }
    self.outputTokens = outputTokens.map { max(0, $0) }
    self.reasoningTokens = reasoningTokens.map { max(0, $0) }
    self.totalTokens = totalTokens.map { max(0, $0) }
  }
}

/// Bounds applied across the HTTP transport and SSE parser for Responses streaming.
public struct ResponsesStreamLimits: Equatable, Sendable {
  public static let defaultMaxEventNameBytes = 128
  public static let defaultMaxDataLinesPerEvent = 4_096
  public static let defaultMaxEvents = 32_768

  public let maxLineBytes: Int
  public let maxEventBytes: Int
  public let maxEventNameBytes: Int
  public let maxDataLinesPerEvent: Int
  public let maxTotalBytes: Int
  public let maxLines: Int
  public let maxEvents: Int
  public let maxQueuedLines: Int
  public let maxQueuedBytes: Int
  public let maxErrorBodyBytes: Int
  public let requestTimeout: TimeInterval
  public let resourceTimeout: TimeInterval

  public static let `default` = ResponsesStreamLimits()

  public init(
    maxLineBytes: Int = SSELineDecoder.defaultMaxLineBytes,
    maxEventBytes: Int = SSELineDecoder.defaultMaxLineBytes,
    maxEventNameBytes: Int = ResponsesStreamLimits.defaultMaxEventNameBytes,
    maxDataLinesPerEvent: Int = ResponsesStreamLimits.defaultMaxDataLinesPerEvent,
    maxTotalBytes: Int = HTTPStreamLimits.defaultMaxTotalBytes,
    maxLines: Int = HTTPStreamLimits.defaultMaxLines,
    maxEvents: Int = ResponsesStreamLimits.defaultMaxEvents,
    maxQueuedLines: Int = HTTPStreamLimits.defaultMaxQueuedLines,
    maxQueuedBytes: Int = HTTPStreamLimits.defaultMaxQueuedBytes,
    maxErrorBodyBytes: Int = HTTPStreamLimits.defaultMaxErrorBodyBytes,
    requestTimeout: TimeInterval = HTTPStreamLimits.defaultRequestTimeout,
    resourceTimeout: TimeInterval = HTTPStreamLimits.defaultResourceTimeout
  ) {
    self.maxLineBytes = max(1, maxLineBytes)
    self.maxEventBytes = max(1, maxEventBytes)
    self.maxEventNameBytes = max(1, maxEventNameBytes)
    self.maxDataLinesPerEvent = max(1, maxDataLinesPerEvent)
    self.maxTotalBytes = max(1, maxTotalBytes)
    self.maxLines = max(1, maxLines)
    self.maxEvents = max(1, maxEvents)
    self.maxQueuedLines = max(1, maxQueuedLines)
    self.maxQueuedBytes = max(1, maxQueuedBytes)
    self.maxErrorBodyBytes = max(1, maxErrorBodyBytes)
    self.requestTimeout = requestTimeout.isFinite ? min(max(requestTimeout, 1), 300) : 60
    self.resourceTimeout = resourceTimeout.isFinite ? min(max(resourceTimeout, 1), 600) : 120
  }

  public var transportLimits: HTTPStreamLimits {
    HTTPStreamLimits(
      maxLineBytes: maxLineBytes,
      maxTotalBytes: maxTotalBytes,
      maxLines: maxLines,
      maxQueuedLines: maxQueuedLines,
      maxQueuedBytes: maxQueuedBytes,
      maxErrorBodyBytes: maxErrorBodyBytes,
      requestTimeout: requestTimeout,
      resourceTimeout: resourceTimeout
    )
  }
}

/// Privacy-safe timing, connection, and token diagnostics.
/// Never carries tokens, prompts, model outputs, error messages, URLs, hostnames, or IPs.
public struct ResponsesStreamDiagnostics: Equatable, Sendable, CustomStringConvertible {
  public let statusCode: Int?
  public let outcome: ResponsesStreamOutcome
  public let headersMs: Double?
  public let firstEventMs: Double?
  public let firstTextDeltaMs: Double?
  public let completedMs: Double
  public let eventCount: Int
  public let lineCount: Int
  public let commentLineCount: Int
  public let bytesReceived: Int
  public let reusedConnection: Bool?
  public let networkProtocol: String?
  public let dnsMs: Double?
  public let connectMs: Double?
  public let tlsMs: Double?
  public let fetchMs: Double?
  public let requestStartToResponseStartMs: Double?
  public let usage: ResponsesTokenUsage?

  public init(
    statusCode: Int? = nil,
    outcome: ResponsesStreamOutcome,
    headersMs: Double? = nil,
    firstEventMs: Double? = nil,
    firstTextDeltaMs: Double? = nil,
    completedMs: Double,
    eventCount: Int = 0,
    lineCount: Int = 0,
    commentLineCount: Int = 0,
    bytesReceived: Int = 0,
    reusedConnection: Bool? = nil,
    networkProtocol: String? = nil,
    dnsMs: Double? = nil,
    connectMs: Double? = nil,
    tlsMs: Double? = nil,
    fetchMs: Double? = nil,
    requestStartToResponseStartMs: Double? = nil,
    usage: ResponsesTokenUsage? = nil
  ) {
    self.statusCode = statusCode
    self.outcome = outcome
    self.headersMs = HTTPConnectionMetrics.sanitizeDurationMs(headersMs)
    self.firstEventMs = HTTPConnectionMetrics.sanitizeDurationMs(firstEventMs)
    self.firstTextDeltaMs = HTTPConnectionMetrics.sanitizeDurationMs(firstTextDeltaMs)
    self.completedMs = HTTPConnectionMetrics.sanitizeDurationMs(completedMs) ?? 0
    self.eventCount = max(0, eventCount)
    self.lineCount = max(0, lineCount)
    self.commentLineCount = max(0, commentLineCount)
    self.bytesReceived = max(0, bytesReceived)
    self.reusedConnection = reusedConnection
    self.networkProtocol = HTTPConnectionMetrics.sanitizeProtocol(networkProtocol)
    self.dnsMs = HTTPConnectionMetrics.sanitizeDurationMs(dnsMs)
    self.connectMs = HTTPConnectionMetrics.sanitizeDurationMs(connectMs)
    self.tlsMs = HTTPConnectionMetrics.sanitizeDurationMs(tlsMs)
    self.fetchMs = HTTPConnectionMetrics.sanitizeDurationMs(fetchMs)
    self.requestStartToResponseStartMs = HTTPConnectionMetrics.sanitizeDurationMs(
      requestStartToResponseStartMs)
    self.usage = usage
  }

  public var description: String {
    var parts = ["outcome=\(outcome.rawValue)"]
    if let statusCode { parts.append("status=\(statusCode)") }
    if let headersMs { parts.append(String(format: "headersMs=%.1f", headersMs)) }
    if let firstEventMs { parts.append(String(format: "firstEventMs=%.1f", firstEventMs)) }
    if let firstTextDeltaMs { parts.append(String(format: "ttftMs=%.1f", firstTextDeltaMs)) }
    parts.append(String(format: "totalMs=%.1f", completedMs))
    parts.append("events=\(eventCount)")
    parts.append("lines=\(lineCount)")
    if commentLineCount > 0 { parts.append("comments=\(commentLineCount)") }
    parts.append("bytes=\(bytesReceived)")
    if let reusedConnection { parts.append("reused=\(reusedConnection ? "yes" : "no")") }
    if let networkProtocol { parts.append("proto=\(networkProtocol)") }
    if let dnsMs { parts.append(String(format: "dnsMs=%.1f", dnsMs)) }
    if let connectMs { parts.append(String(format: "connectMs=%.1f", connectMs)) }
    if let tlsMs { parts.append(String(format: "tlsMs=%.1f", tlsMs)) }
    if let fetchMs { parts.append(String(format: "fetchMs=%.1f", fetchMs)) }
    if let requestStartToResponseStartMs {
      parts.append(String(format: "ttfbMs=%.1f", requestStartToResponseStartMs))
    }
    if let input = usage?.inputTokens { parts.append("inTok=\(input)") }
    if let cached = usage?.cachedInputTokens { parts.append("cachedTok=\(cached)") }
    if let output = usage?.outputTokens { parts.append("outTok=\(output)") }
    if let reasoning = usage?.reasoningTokens { parts.append("reasonTok=\(reasoning)") }
    if let total = usage?.totalTokens { parts.append("totTok=\(total)") }
    return parts.joined(separator: ", ")
  }
}

public struct ResponsesStreamResult: Equatable, Sendable {
  public let completion: ResponsesCompletion
  public let diagnostics: ResponsesStreamDiagnostics

  public init(completion: ResponsesCompletion, diagnostics: ResponsesStreamDiagnostics) {
    self.completion = completion
    self.diagnostics = diagnostics
  }
}

/// Builds OpenAI Responses API requests per SIWC open-source preview contract.
/// Explicitly omits Chat Completions fields, SIWC-unsupported fields, and system-role items in `input`.
public enum ResponsesRequestBuilder {
  public static let endpoint = URL(string: "https://api.openai.com/v1/responses")!

  public static func request(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    timeoutInterval: TimeInterval = HTTPStreamLimits.defaultRequestTimeout
  ) throws -> URLRequest {
    guard selection.provider == .chatGPT, selection.model.transport == .responses else {
      throw Problem("Responses API requires a ChatGPT model selection.")
    }
    guard TrustedEndpointPolicy.isTrustedOpenAIAPIURL(endpoint) else {
      throw CatalogError.untrustedEndpoint("Responses endpoint is untrusted.")
    }
    let token = try credential.bearerToken()
    let clampedTimeout = timeoutInterval.isFinite ? min(max(timeoutInterval, 1), 300) : 60
    var req = URLRequest(url: endpoint, timeoutInterval: clampedTimeout)
    req.httpMethod = "POST"
    req.cachePolicy = .reloadIgnoringLocalCacheData
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    let body: [String: Any] = [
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
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    return req
  }
}

/// Incremental SSE parser for POST /v1/responses (`stream: true`).
/// Buffers text strictly until validated `response.completed`; never yields partial actions.
public struct ResponsesSSEParser: Sendable {
  public struct ParserStats: Equatable, Sendable {
    public let linesReceived: Int
    public let commentLines: Int
    public let eventsDispatched: Int
    public let bytesReceived: Int
    public let sawFirstTextDelta: Bool
  }

  private static let oversizedEventSentinel = "__oversized_event__"
  private static let terminalErrorOrRefusalEvents: Set<String> = [
    "error",
    "response.failed",
    "response.incomplete",
    "response.refusal.delta",
    "response.refusal.done",
  ]
  private static let safeIdentifierChars = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
  private static let safeMediaTypeChars = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789!#$&^_.+-/")

  private var currentEvent: String?
  private var dataLines: [String] = []
  private var currentEventDataBytes = 0
  private var deltaBuffer = ""
  private var doneTexts: [String] = []
  private var doneTextBytes = 0
  private var seenDoneKeys: Set<String> = []
  private var sawRefusal = false
  private var completed: ResponsesCompletion?
  private var sawAnyLine = false
  private var linesReceived = 0
  private var commentLines = 0
  private var ignoredNonSSELines = 0
  private var sawHTMLMarker = false
  private var sawJSONNonSSE = false
  private var sawDoneSentinel = false
  private var eventsDispatched = 0
  private var totalBytesReceived = 0
  private var lastEventType: String?
  private let secrets: [String]
  private let contentType: String?
  private let maxEventBytes: Int
  private let maxEventNameBytes: Int
  private let maxDataLinesPerEvent: Int
  private let maxTotalBytes: Int
  private let maxLines: Int
  private let maxEvents: Int

  public private(set) var sawFirstTextDelta = false
  public private(set) var lastUsage: ResponsesTokenUsage?
  public private(set) var lastOutcome: ResponsesStreamOutcome?

  public var stats: ParserStats {
    ParserStats(
      linesReceived: linesReceived,
      commentLines: commentLines,
      eventsDispatched: eventsDispatched,
      bytesReceived: totalBytesReceived,
      sawFirstTextDelta: sawFirstTextDelta
    )
  }

  public init(
    secrets: [String] = [],
    contentType: String? = nil,
    maxEventBytes: Int = SSELineDecoder.defaultMaxLineBytes
  ) {
    self.init(
      secrets: secrets,
      contentType: contentType,
      limits: ResponsesStreamLimits(maxEventBytes: maxEventBytes)
    )
  }

  public init(
    secrets: [String] = [],
    contentType: String? = nil,
    limits: ResponsesStreamLimits
  ) {
    self.secrets = secrets
    self.contentType = Self.sanitizedContentType(contentType)
    self.maxEventBytes = max(1, limits.maxEventBytes)
    self.maxEventNameBytes = max(1, limits.maxEventNameBytes)
    self.maxDataLinesPerEvent = max(1, limits.maxDataLinesPerEvent)
    self.maxTotalBytes = max(1, limits.maxTotalBytes)
    self.maxLines = max(1, limits.maxLines)
    self.maxEvents = max(1, limits.maxEvents)
  }

  public mutating func feed(line rawLine: String) throws -> ResponsesCompletion? {
    if completed != nil { return completed }
    guard linesReceived < maxLines else {
      lastOutcome = .limitExceeded
      let diag = diagnosticSummary(
        eventIndex: eventsDispatched + 1,
        eventName: currentEvent,
        dataLineCount: dataLines.count,
        payloadBytes: currentEventDataBytes,
        reason: "too-many-lines"
      )
      throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
    }
    let rawByteCount = rawLine.utf8.count
    guard rawByteCount <= maxTotalBytes - totalBytesReceived else {
      lastOutcome = .limitExceeded
      let diag = diagnosticSummary(
        eventIndex: eventsDispatched + 1,
        eventName: currentEvent,
        dataLineCount: dataLines.count,
        payloadBytes: currentEventDataBytes,
        reason: "stream-too-large"
      )
      throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
    }
    totalBytesReceived += rawByteCount

    var line = rawLine
    if !sawAnyLine, line.hasPrefix("\u{FEFF}") {
      line.removeFirst()
    }
    sawAnyLine = true
    linesReceived += 1
    if line.hasSuffix("\r") {
      line.removeLast()
    }
    if line.isEmpty {
      return try dispatchEvent(atEOF: false)
    }
    if line.hasPrefix(":") {
      commentLines += 1
      return nil
    }
    let field: Substring
    var value: Substring
    if let colon = line.firstIndex(of: ":") {
      field = line[..<colon]
      value = line[line.index(after: colon)...]
      if value.hasPrefix(" ") {
        value = value.dropFirst()
      }
    } else {
      field = line[...]
      value = ""
    }
    switch field {
    case "event":
      let trimmed = value.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty {
        currentEvent = nil
      } else if trimmed.utf8.count > maxEventNameBytes {
        currentEvent = Self.oversizedEventSentinel
      } else {
        currentEvent = trimmed
      }
    case "data":
      guard dataLines.count < maxDataLinesPerEvent else {
        lastOutcome = .limitExceeded
        let diag = diagnosticSummary(
          eventIndex: eventsDispatched + 1,
          eventName: currentEvent,
          dataLineCount: dataLines.count + 1,
          payloadBytes: currentEventDataBytes,
          reason: "too-many-data-lines"
        )
        throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
      }
      let separatorBytes = dataLines.isEmpty ? 0 : 1
      let addedBytes = value.utf8.count + separatorBytes
      guard currentEventDataBytes <= maxEventBytes - min(currentEventDataBytes, maxEventBytes),
        addedBytes <= maxEventBytes - currentEventDataBytes
      else {
        lastOutcome = .limitExceeded
        let diag = diagnosticSummary(
          eventIndex: eventsDispatched + 1,
          eventName: currentEvent,
          dataLineCount: dataLines.count + 1,
          payloadBytes: currentEventDataBytes + addedBytes,
          reason: "event-too-large"
        )
        throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
      }
      currentEventDataBytes += addedBytes
      dataLines.append(String(value))
    case "id", "retry":
      break
    default:
      ignoredNonSSELines += 1
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      let loweredPrefix = trimmed.prefix(10).lowercased()
      if loweredPrefix.hasPrefix("<!doctype") || loweredPrefix.hasPrefix("<html") {
        sawHTMLMarker = true
      } else if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
        sawJSONNonSSE = true
      }
    }
    return nil
  }

  public mutating func finish() throws -> ResponsesCompletion {
    if let completed { return completed }
    if !dataLines.isEmpty {
      if let completed = try dispatchEvent(atEOF: true) { return completed }
    }
    if sawRefusal {
      lastOutcome = .refused
      throw Problem("The model refused this request. Nothing was executed.")
    }
    lastOutcome = .incomplete
    let diag = completionMissingDiagnostic()
    throw Problem("Response stream ended before completion (\(diag)). Nothing was executed.")
  }

  private mutating func dispatchEvent(atEOF: Bool) throws -> ResponsesCompletion? {
    let eventName = currentEvent
    let dataLinesSnapshot = dataLines
    let payload = dataLinesSnapshot.joined(separator: "\n")
    let payloadBytes = payload.utf8.count
    currentEvent = nil
    dataLines.removeAll(keepingCapacity: true)
    currentEventDataBytes = 0
    guard !payload.isEmpty else { return nil }
    if payload == "[DONE]" {
      sawDoneSentinel = true
      return nil
    }
    guard eventsDispatched < maxEvents else {
      lastOutcome = .limitExceeded
      let diag = diagnosticSummary(
        eventIndex: eventsDispatched + 1,
        eventName: eventName,
        dataLineCount: dataLinesSnapshot.count,
        payloadBytes: payloadBytes,
        reason: "too-many-events"
      )
      throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
    }
    let nextEventIndex = eventsDispatched + 1
    guard let data = payload.data(using: .utf8) else {
      lastOutcome = .malformed
      let diag = diagnosticSummary(
        eventIndex: nextEventIndex,
        eventName: eventName,
        dataLineCount: dataLinesSnapshot.count,
        payloadBytes: payloadBytes,
        reason: "invalid-utf8"
      )
      throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
    }
    let rawJSON: Any
    do {
      rawJSON = try JSONSerialization.jsonObject(with: data)
    } catch {
      lastOutcome = .malformed
      let reason = Self.classifyMalformedPayload(
        dataLines: dataLinesSnapshot,
        payload: payload,
        atEOF: atEOF
      )
      let diag = diagnosticSummary(
        eventIndex: nextEventIndex,
        eventName: eventName,
        dataLineCount: dataLinesSnapshot.count,
        payloadBytes: payloadBytes,
        reason: reason
      )
      throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
    }
    guard let object = rawJSON as? [String: Any] else {
      lastOutcome = .malformed
      let diag = diagnosticSummary(
        eventIndex: nextEventIndex,
        eventName: eventName,
        dataLineCount: dataLinesSnapshot.count,
        payloadBytes: payloadBytes,
        reason: "unexpected-json-type",
        shape: Self.jsonShape(of: rawJSON)
      )
      throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
    }

    eventsDispatched += 1
    let normalizedEvent = eventName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let payloadType = (object["type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let effectiveType: String
    if let normalizedEvent, Self.terminalErrorOrRefusalEvents.contains(normalizedEvent) {
      effectiveType = normalizedEvent
    } else if let payloadType, Self.terminalErrorOrRefusalEvents.contains(payloadType) {
      effectiveType = payloadType
    } else {
      effectiveType = payloadType ?? normalizedEvent ?? ""
    }
    lastEventType = Self.sanitizedToken(effectiveType, fallback: "unknown", secrets: secrets)

    switch effectiveType {
    case "response.output_text.delta":
      if let delta = object["delta"] as? String {
        guard delta.utf8.count <= maxEventBytes - deltaBuffer.utf8.count else {
          lastOutcome = .limitExceeded
          let diag = diagnosticSummary(
            eventIndex: eventsDispatched,
            eventName: effectiveType,
            dataLineCount: dataLinesSnapshot.count,
            payloadBytes: payloadBytes,
            reason: "event-too-large"
          )
          throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
        }
        if !delta.isEmpty {
          sawFirstTextDelta = true
        }
        deltaBuffer += delta
      }
      return nil

    case "response.output_text.done":
      if let text = object["text"] as? String {
        let shouldAppend: Bool
        if let outputIndex = object["output_index"] as? Int,
          let contentIndex = object["content_index"] as? Int
        {
          shouldAppend = seenDoneKeys.insert("\(outputIndex):\(contentIndex)").inserted
        } else {
          shouldAppend = doneTexts.isEmpty
        }
        if shouldAppend {
          guard text.utf8.count <= maxEventBytes - doneTextBytes else {
            lastOutcome = .limitExceeded
            let diag = diagnosticSummary(
              eventIndex: eventsDispatched,
              eventName: effectiveType,
              dataLineCount: dataLinesSnapshot.count,
              payloadBytes: payloadBytes,
              reason: "event-too-large"
            )
            throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
          }
          doneTextBytes += text.utf8.count
          doneTexts.append(text)
        }
      }
      return nil

    case "response.content_part.added", "response.content_part.done":
      if let part = object["part"] as? [String: Any], (part["type"] as? String) == "refusal" {
        sawRefusal = true
        lastOutcome = .refused
        throw Problem("The model refused this request. Nothing was executed.")
      }
      return nil

    case "response.output_item.added", "response.output_item.done":
      if let item = object["item"] as? [String: Any], containsRefusal(inItem: item) {
        sawRefusal = true
        lastOutcome = .refused
        throw Problem("The model refused this request. Nothing was executed.")
      }
      return nil

    case "response.refusal.delta", "response.refusal.done":
      sawRefusal = true
      lastOutcome = .refused
      throw Problem("The model refused this request. Nothing was executed.")

    case "response.incomplete":
      lastOutcome = .incomplete
      let responseObj = object["response"] as? [String: Any]
      let details = responseObj?["incomplete_details"] as? [String: Any]
      let reason = Self.sanitizedMessage(
        details?["reason"] as? String, maxLength: 160, secrets: secrets) ?? "unknown reason"
      throw Problem("Response was incomplete (\(reason)). Nothing was executed.")

    case "response.failed":
      lastOutcome = .streamError
      let responseObj = object["response"] as? [String: Any]
      let errorObj = (responseObj?["error"] as? [String: Any]) ?? (object["error"] as? [String: Any])
      throw errorFromObject(errorObj, fallbackPrefix: "Response failed")

    case "error":
      lastOutcome = .streamError
      let errorObj = (object["error"] as? [String: Any]) ?? object
      throw errorFromObject(errorObj, fallbackPrefix: "Response stream error")

    case "response.completed":
      guard let responseObj = object["response"] as? [String: Any] else {
        lastOutcome = .malformed
        let diag = diagnosticSummary(
          eventIndex: eventsDispatched,
          eventName: effectiveType,
          dataLineCount: dataLinesSnapshot.count,
          payloadBytes: payloadBytes,
          reason: "missing-response-object"
        )
        throw Problem("Incomplete response.completed payload (\(diag)). Nothing was executed.")
      }
      if let rawError = responseObj["error"], !(rawError is NSNull) {
        lastOutcome = .streamError
        throw errorFromObject(rawError as? [String: Any], fallbackPrefix: "Response completed with error")
      }
      if let rawStatus = responseObj["status"] {
        guard let status = rawStatus as? String else {
          lastOutcome = .malformed
          throw Problem("Response ended with an invalid status field. Nothing was executed.")
        }
        guard status == "completed" else {
          lastOutcome = .incomplete
          let safeStatus = Self.sanitizedMessage(status, maxLength: 64, secrets: secrets) ?? "unknown"
          throw Problem("Response ended with status “\(safeStatus)”. Nothing was executed.")
        }
      }
      if let rawDetails = responseObj["incomplete_details"], !(rawDetails is NSNull) {
        lastOutcome = .incomplete
        let details = rawDetails as? [String: Any]
        let reason = Self.sanitizedMessage(
          details?["reason"] as? String, maxLength: 160, secrets: secrets) ?? "unknown reason"
        throw Problem("Response was incomplete (\(reason)). Nothing was executed.")
      }
      if sawRefusal || containsRefusal(responseObj) {
        lastOutcome = .refused
        throw Problem("The model refused this request. Nothing was executed.")
      }
      if hasFailedOrIncompleteOutputItem(responseObj) {
        lastOutcome = .incomplete
        throw Problem("Response contained an incomplete or failed output item. Nothing was executed.")
      }
      let canonical = extractOutputText(from: responseObj)
      let buffered = doneTexts.isEmpty ? deltaBuffer : doneTexts.joined()
      let text = !canonical.isEmpty ? canonical : buffered
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        lastOutcome = .malformed
        throw Problem("Empty response. Nothing was executed.")
      }
      let usage = Self.extractUsage(from: responseObj["usage"] as? [String: Any])
      lastUsage = usage
      lastOutcome = .completed
      let result = ResponsesCompletion(text: text, tokens: usage?.totalTokens)
      completed = result
      return result

    default:
      return nil
    }
  }

  private func containsRefusal(inItem item: [String: Any]) -> Bool {
    if (item["type"] as? String) == "refusal" { return true }
    guard let content = item["content"] as? [[String: Any]] else { return false }
    for part in content {
      if (part["type"] as? String) == "refusal" { return true }
    }
    return false
  }

  private func containsRefusal(_ responseObj: [String: Any]) -> Bool {
    guard let output = responseObj["output"] as? [[String: Any]] else { return false }
    return output.contains { containsRefusal(inItem: $0) }
  }

  private func hasFailedOrIncompleteOutputItem(_ responseObj: [String: Any]) -> Bool {
    guard let output = responseObj["output"] as? [[String: Any]] else { return false }
    for item in output {
      if let status = item["status"] as? String, status == "incomplete" || status == "failed" {
        return true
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

  private static func extractUsage(from usage: [String: Any]?) -> ResponsesTokenUsage? {
    guard let usage else { return nil }
    let input = nonNegativeInt(usage["input_tokens"])
    let inputDetails = usage["input_tokens_details"] as? [String: Any]
    let cachedInput = nonNegativeInt(inputDetails?["cached_tokens"])
    let output = nonNegativeInt(usage["output_tokens"])
    let outputDetails = usage["output_tokens_details"] as? [String: Any]
    let reasoning = nonNegativeInt(outputDetails?["reasoning_tokens"])
    let total = nonNegativeInt(usage["total_tokens"])
    if input == nil && cachedInput == nil && output == nil && reasoning == nil && total == nil {
      return nil
    }
    return ResponsesTokenUsage(
      inputTokens: input,
      cachedInputTokens: cachedInput,
      outputTokens: output,
      reasoningTokens: reasoning,
      totalTokens: total
    )
  }

  private static func nonNegativeInt(_ raw: Any?) -> Int? {
    if let number = raw as? NSNumber {
      #if canImport(Darwin)
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
      #else
        if type(of: number) == type(of: NSNumber(value: true)) { return nil }
      #endif
    }
    guard let value = raw as? Int, value >= 0 else { return nil }
    return value
  }

  private func errorFromObject(_ errorObj: [String: Any]?, fallbackPrefix: String) -> Error {
    let rawCode = errorObj?["code"] as? String ?? errorObj?["type"] as? String
    let code = (rawCode ?? "").lowercased()
    let message = Self.sanitizedMessage(
      errorObj?["message"] as? String, maxLength: 240, secrets: secrets)
    if code == "subscription_sharing_usage_limit_exceeded"
      || code == "insufficient_quota"
      || code == "quota_exceeded"
      || code == "rate_limit_exceeded"
    {
      return CatalogError.quotaExhausted(.chatGPT, message)
    }
    if code == "model_not_found" {
      return CatalogError.unavailableModel("selected model", .chatGPT)
    }
    if let message {
      if message.localizedCaseInsensitiveContains("nothing was executed") {
        return Problem(message)
      }
      let punctuation =
        message.hasSuffix(".") || message.hasSuffix("!") || message.hasSuffix("?") ? "" : "."
      return Problem("\(message)\(punctuation) Nothing was executed.")
    }
    if let safeCode = Self.sanitizedToken(rawCode, fallback: nil, secrets: secrets) {
      return Problem("\(fallbackPrefix) (\(safeCode)). Nothing was executed.")
    }
    return Problem("\(fallbackPrefix). Nothing was executed.")
  }

  private func diagnosticSummary(
    eventIndex: Int,
    eventName: String?,
    dataLineCount: Int,
    payloadBytes: Int,
    reason: String,
    shape: String? = nil
  ) -> String {
    var parts = ["event #\(eventIndex)"]
    if let safeType = Self.sanitizedToken(eventName, fallback: nil, secrets: secrets) {
      parts.append("type=\(safeType)")
    }
    parts.append("dataLines=\(dataLineCount)")
    parts.append("bytes=\(payloadBytes)")
    parts.append("reason=\(reason)")
    if let shape {
      parts.append("shape=\(shape)")
    }
    if let contentType {
      parts.append("contentType=\(contentType)")
    }
    return parts.joined(separator: ", ")
  }

  private func completionMissingDiagnostic() -> String {
    var parts = ["events=\(eventsDispatched)"]
    if let lastEventType {
      parts.append("last=\(lastEventType)")
    }
    parts.append("lines=\(linesReceived)")
    if commentLines > 0 {
      parts.append("comments=\(commentLines)")
    }
    if ignoredNonSSELines > 0 {
      parts.append("nonSSE=\(ignoredNonSSELines)")
      if sawHTMLMarker {
        parts.append("shape=html")
      } else if sawJSONNonSSE {
        parts.append("shape=json")
      }
    }
    if sawDoneSentinel {
      parts.append("sawDone=yes")
    }
    let hasText = !deltaBuffer.isEmpty || !doneTexts.isEmpty
    parts.append("hasText=\(hasText ? "yes" : "no")")
    if let contentType {
      parts.append("contentType=\(contentType)")
    }
    return parts.joined(separator: ", ")
  }

  private static func classifyMalformedPayload(
    dataLines: [String],
    payload: String,
    atEOF: Bool
  ) -> String {
    if dataLines.count > 1 {
      var jsonContainerLines = 0
      for line in dataLines {
        let trimmedLine = line.trimmingCharacters(in: .whitespaces)
        guard trimmedLine.hasPrefix("{") || trimmedLine.hasPrefix("["),
          let lineData = trimmedLine.data(using: .utf8),
          (try? JSONSerialization.jsonObject(with: lineData)) != nil
        else { continue }
        jsonContainerLines += 1
        if jsonContainerLines >= 2 {
          return "multiple-json-lines"
        }
      }
    }
    let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
    let loweredPrefix = trimmed.prefix(10).lowercased()
    if loweredPrefix.hasPrefix("<!doctype") || loweredPrefix.hasPrefix("<html") {
      return "html"
    }
    if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
      return atEOF ? "truncated-event-at-eof" : "invalid-json"
    }
    return "non-json"
  }

  private static func jsonShape(of value: Any) -> String {
    if value is [Any] { return "array" }
    if value is String { return "string" }
    if let number = value as? NSNumber {
      // Distinguish JSON booleans from numbers across Darwin and swift-corelibs-foundation.
      #if canImport(Darwin)
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return "boolean" }
      #else
        if type(of: number) == type(of: NSNumber(value: true)) { return "boolean" }
      #endif
      return "number"
    }
    if value is NSNull { return "null" }
    return "other"
  }

  private static func sanitizedContentType(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let mediaType = raw
      .split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0]
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !mediaType.isEmpty, mediaType.count <= 64,
      mediaType.unicodeScalars.allSatisfy({ safeMediaTypeChars.contains($0) }),
      mediaType.filter({ $0 == "/" }).count == 1,
      !mediaType.hasPrefix("/"), !mediaType.hasSuffix("/")
    else { return nil }
    return mediaType
  }

  private static func sanitizedToken(
    _ raw: String?,
    fallback: String?,
    secrets: [String]
  ) -> String? {
    guard let raw else { return fallback }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return fallback }
    let redacted = SecretRedactor.redact(trimmed, secrets: secrets)
    if redacted != trimmed {
      return "<redacted>"
    }
    guard trimmed.count <= 64,
      trimmed.unicodeScalars.allSatisfy({ safeIdentifierChars.contains($0) })
    else {
      return "custom"
    }
    return trimmed
  }

  private static func sanitizedMessage(
    _ raw: String?,
    maxLength: Int,
    secrets: [String]
  ) -> String? {
    guard let raw else { return nil }
    let flattened = raw
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !flattened.isEmpty else { return nil }
    let redacted = SecretRedactor.redact(flattened, secrets: secrets)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !redacted.isEmpty else { return nil }
    if redacted.count <= maxLength { return redacted }
    return String(redacted.prefix(max(0, maxLength - 1))) + "…"
  }
}

private final class TransportDiagnosticsCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var statusCode: Int?
  private var headersMs: Double?
  private var metrics: HTTPConnectionMetrics?
  private var bytesReceived: Int?

  func record(_ event: HTTPTransportEvent) {
    lock.lock()
    switch event {
    case .responseHeaders(let status, let ms):
      statusCode = status
      headersMs = ms
    case .metrics(let value):
      metrics = value
    case .finished(let bytes, _):
      bytesReceived = bytes
    case .cancelled:
      break
    }
    lock.unlock()
  }

  func snapshot() -> (
    statusCode: Int?,
    headersMs: Double?,
    metrics: HTTPConnectionMetrics?,
    bytesReceived: Int?
  ) {
    lock.lock()
    defer { lock.unlock() }
    return (statusCode, headersMs, metrics, bytesReceived)
  }
}

public enum ResponsesClient {
  /// Executes exactly one streaming Responses request; never retries after uncertain execution.
  public static func complete(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> ResponsesCompletion {
    try await completeWithDiagnostics(
      instructions: instructions,
      user: user,
      credential: credential,
      selection: selection,
      transport: transport,
      limits: .default,
      onDiagnostics: nil
    ).completion
  }

  /// Executes exactly one streaming Responses request and returns privacy-safe timing diagnostics.
  /// Buffers output strictly until validated `response.completed`; never yields partial actions.
  public static func completeWithDiagnostics(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    transport: any HTTPTransport = Planner.defaultTransport,
    limits: ResponsesStreamLimits = .default,
    onDiagnostics: (@Sendable (ResponsesStreamDiagnostics) -> Void)? = nil
  ) async throws -> ResponsesStreamResult {
    let clock = ContinuousClock()
    let startedAt = clock.now
    let collector = TransportDiagnosticsCollector()
    var outcome: ResponsesStreamOutcome = .transportError
    var fallbackStatusCode: Int?
    var fallbackHeadersMs: Double?
    var firstEventMs: Double?
    var firstTextDeltaMs: Double?
    var parserStats = ResponsesSSEParser.ParserStats(
      linesReceived: 0,
      commentLines: 0,
      eventsDispatched: 0,
      bytesReceived: 0,
      sawFirstTextDelta: false
    )
    var usage: ResponsesTokenUsage?
    var errorBodyBytes = 0

    func elapsedMs(to end: ContinuousClock.Instant) -> Double {
      let components = startedAt.duration(to: end).components
      return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1e15
    }

    func diagnosticSnapshot(at end: ContinuousClock.Instant) -> ResponsesStreamDiagnostics {
      let snap = collector.snapshot()
      return ResponsesStreamDiagnostics(
        statusCode: snap.statusCode ?? fallbackStatusCode,
        outcome: outcome,
        headersMs: snap.headersMs ?? fallbackHeadersMs,
        firstEventMs: firstEventMs,
        firstTextDeltaMs: firstTextDeltaMs,
        completedMs: elapsedMs(to: end),
        eventCount: parserStats.eventsDispatched,
        lineCount: parserStats.linesReceived,
        commentLineCount: parserStats.commentLines,
        bytesReceived: max(snap.bytesReceived ?? 0, parserStats.bytesReceived + errorBodyBytes),
        reusedConnection: snap.metrics?.reusedConnection,
        networkProtocol: snap.metrics?.networkProtocol,
        dnsMs: snap.metrics?.dnsMs,
        connectMs: snap.metrics?.connectMs,
        tlsMs: snap.metrics?.tlsMs,
        fetchMs: snap.metrics?.fetchMs,
        requestStartToResponseStartMs: snap.metrics?.requestStartToResponseStartMs,
        usage: usage
      )
    }

    defer {
      onDiagnostics?(diagnosticSnapshot(at: clock.now))
    }

    do {
      try Task.checkCancellation()
      let token = try credential.bearerToken()
      let request = try ResponsesRequestBuilder.request(
        instructions: instructions,
        user: user,
        credential: credential,
        selection: selection,
        timeoutInterval: limits.requestTimeout
      )
      let (http, lines) = try await transport.streamLines(
        for: request,
        limits: limits.transportLimits,
        onEvent: { collector.record($0) }
      )
      fallbackStatusCode = http.statusCode
      fallbackHeadersMs = elapsedMs(to: clock.now)

      guard http.statusCode == 200 else {
        outcome = .httpError
        var errorBody = Data()
        let maxErrorBytes = limits.maxErrorBodyBytes
        for try await line in lines {
          try Task.checkCancellation()
          if !errorBody.isEmpty {
            guard errorBody.count < maxErrorBytes else { break }
            errorBody.append(0x0A)
          }
          let remaining = maxErrorBytes - errorBody.count
          if remaining <= 0 { break }
          errorBody.append(contentsOf: line.utf8.prefix(remaining))
          errorBodyBytes = errorBody.count
          if errorBody.count >= maxErrorBytes { break }
        }
        throw ProviderHTTPErrorClassifier.error(
          statusCode: http.statusCode,
          data: errorBody,
          provider: .chatGPT,
          modelID: selection.modelID,
          secrets: [token]
        )
      }

      var parser = ResponsesSSEParser(
        secrets: [token],
        contentType: http.value(forHTTPHeaderField: "Content-Type"),
        limits: limits
      )
      defer {
        parserStats = parser.stats
        usage = parser.lastUsage
        if let parserOutcome = parser.lastOutcome {
          outcome = parserOutcome
        }
      }

      for try await line in lines {
        try Task.checkCancellation()
        let now = clock.now
        let completed = try parser.feed(line: line)
        if firstEventMs == nil, parser.stats.eventsDispatched > 0 {
          firstEventMs = elapsedMs(to: now)
        }
        if firstTextDeltaMs == nil, parser.sawFirstTextDelta {
          firstTextDeltaMs = elapsedMs(to: now)
        }
        if let completed {
          parserStats = parser.stats
          usage = parser.lastUsage
          outcome = .completed
          return ResponsesStreamResult(
            completion: completed,
            diagnostics: diagnosticSnapshot(at: now)
          )
        }
      }
      try Task.checkCancellation()
      let completed = try parser.finish()
      let now = clock.now
      if firstEventMs == nil, parser.stats.eventsDispatched > 0 {
        firstEventMs = elapsedMs(to: now)
      }
      if firstTextDeltaMs == nil, parser.sawFirstTextDelta {
        firstTextDeltaMs = elapsedMs(to: now)
      }
      parserStats = parser.stats
      usage = parser.lastUsage
      outcome = .completed
      return ResponsesStreamResult(
        completion: completed,
        diagnostics: diagnosticSnapshot(at: now)
      )
    } catch is CancellationError {
      outcome = .cancelled
      throw CancellationError()
    } catch let urlError as URLError where urlError.code == .cancelled {
      outcome = .cancelled
      throw urlError
    } catch let error as Problem {
      if outcome == .transportError {
        let message = error.localizedDescription
        if message.contains("exceeded maximum") || message.contains("buffer exceeded limit") {
          outcome = .limitExceeded
        } else if message.contains("Malformed response stream event") {
          outcome = .malformed
        }
      }
      throw error
    } catch {
      throw error
    }
  }
}
