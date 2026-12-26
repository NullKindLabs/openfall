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

/// Builds OpenAI Responses API requests per SIWC open-source preview contract.
/// Explicitly omits Chat Completions fields and avoids system-role items inside `input`.
public enum ResponsesRequestBuilder {
  public static let endpoint = URL(string: "https://api.openai.com/v1/responses")!

  public static func request(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection
  ) throws -> URLRequest {
    guard selection.provider == .chatGPT, selection.model.transport == .responses else {
      throw Problem("Responses API requires a ChatGPT model selection.")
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
/// Buffers text strictly until `response.completed`; never yields partial actions.
public struct ResponsesSSEParser: Sendable {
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
  private var lastEventType: String?
  private let secrets: [String]
  private let contentType: String?
  private let maxEventBytes: Int

  public init(
    secrets: [String] = [],
    contentType: String? = nil,
    maxEventBytes: Int = SSELineDecoder.defaultMaxLineBytes
  ) {
    self.secrets = secrets
    self.contentType = Self.sanitizedContentType(contentType)
    self.maxEventBytes = max(1, maxEventBytes)
  }

  public mutating func feed(line rawLine: String) throws -> ResponsesCompletion? {
    if completed != nil { return completed }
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
      currentEvent = trimmed.isEmpty ? nil : trimmed
    case "data":
      let separatorBytes = dataLines.isEmpty ? 0 : 1
      let addedBytes = value.utf8.count + separatorBytes
      guard currentEventDataBytes <= maxEventBytes - min(currentEventDataBytes, maxEventBytes),
        addedBytes <= maxEventBytes - currentEventDataBytes
      else {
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
      throw Problem("The model refused this request. Nothing was executed.")
    }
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
    let nextEventIndex = eventsDispatched + 1
    guard let data = payload.data(using: .utf8) else {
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
          let diag = diagnosticSummary(
            eventIndex: eventsDispatched,
            eventName: effectiveType,
            dataLineCount: dataLinesSnapshot.count,
            payloadBytes: payloadBytes,
            reason: "event-too-large"
          )
          throw Problem("Malformed response stream event (\(diag)). Nothing was executed.")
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
        throw Problem("The model refused this request. Nothing was executed.")
      }
      return nil

    case "response.output_item.added", "response.output_item.done":
      if let item = object["item"] as? [String: Any], containsRefusal(inItem: item) {
        sawRefusal = true
        throw Problem("The model refused this request. Nothing was executed.")
      }
      return nil

    case "response.refusal.delta", "response.refusal.done":
      sawRefusal = true
      throw Problem("The model refused this request. Nothing was executed.")

    case "response.incomplete":
      let responseObj = object["response"] as? [String: Any]
      let details = responseObj?["incomplete_details"] as? [String: Any]
      let reason = Self.sanitizedMessage(
        details?["reason"] as? String, maxLength: 160, secrets: secrets) ?? "unknown reason"
      throw Problem("Response was incomplete (\(reason)). Nothing was executed.")

    case "response.failed":
      let responseObj = object["response"] as? [String: Any]
      let errorObj = (responseObj?["error"] as? [String: Any]) ?? (object["error"] as? [String: Any])
      throw errorFromObject(errorObj, fallbackPrefix: "Response failed")

    case "error":
      let errorObj = (object["error"] as? [String: Any]) ?? object
      throw errorFromObject(errorObj, fallbackPrefix: "Response stream error")

    case "response.completed":
      guard let responseObj = object["response"] as? [String: Any] else {
        let diag = diagnosticSummary(
          eventIndex: eventsDispatched,
          eventName: effectiveType,
          dataLineCount: dataLinesSnapshot.count,
          payloadBytes: payloadBytes,
          reason: "missing-response-object"
        )
        throw Problem("Incomplete response.completed payload (\(diag)). Nothing was executed.")
      }
      if let errorObj = responseObj["error"] as? [String: Any] {
        throw errorFromObject(errorObj, fallbackPrefix: "Response completed with error")
      }
      if let rawStatus = responseObj["status"] {
        guard let status = rawStatus as? String else {
          throw Problem("Response ended with an invalid status field. Nothing was executed.")
        }
        guard status == "completed" else {
          let safeStatus = Self.sanitizedMessage(status, maxLength: 64, secrets: secrets) ?? "unknown"
          throw Problem("Response ended with status “\(safeStatus)”. Nothing was executed.")
        }
      }
      if let details = responseObj["incomplete_details"] as? [String: Any] {
        let reason = Self.sanitizedMessage(
          details["reason"] as? String, maxLength: 160, secrets: secrets) ?? "unknown reason"
        throw Problem("Response was incomplete (\(reason)). Nothing was executed.")
      }
      if sawRefusal || containsRefusal(responseObj) {
        throw Problem("The model refused this request. Nothing was executed.")
      }
      if hasFailedOrIncompleteMessageItem(responseObj) {
        throw Problem("Response contained an incomplete or failed output item. Nothing was executed.")
      }
      let canonical = extractOutputText(from: responseObj)
      let buffered = doneTexts.isEmpty ? deltaBuffer : doneTexts.joined()
      let text = !canonical.isEmpty ? canonical : buffered
      guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw Problem("Empty response. Nothing was executed.")
      }
      let usage = responseObj["usage"] as? [String: Any]
      let tokens = usage?["total_tokens"] as? Int
      let result = ResponsesCompletion(text: text, tokens: tokens)
      completed = result
      return result

    default:
      return nil
    }
  }

  private func containsRefusal(inItem item: [String: Any]) -> Bool {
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

  private func hasFailedOrIncompleteMessageItem(_ responseObj: [String: Any]) -> Bool {
    guard let output = responseObj["output"] as? [[String: Any]] else { return false }
    for item in output {
      guard (item["type"] as? String) == "message" else { continue }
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

public enum ResponsesClient {
  /// Executes exactly one streaming Responses request; never retries after uncertain execution.
  public static func complete(
    instructions: String,
    user: String,
    credential: ProviderCredential,
    selection: ModelSelection,
    transport: any HTTPTransport = Planner.defaultTransport
  ) async throws -> ResponsesCompletion {
    let token = try credential.bearerToken()
    let request = try ResponsesRequestBuilder.request(
      instructions: instructions,
      user: user,
      credential: credential,
      selection: selection
    )
    let (http, lines) = try await transport.streamLines(for: request)
    guard http.statusCode == 200 else {
      var errorBody = Data()
      for try await line in lines {
        try Task.checkCancellation()
        if !errorBody.isEmpty { errorBody.append(0x0A) }
        errorBody.append(contentsOf: line.utf8)
        if errorBody.count > 8192 { break }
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
      contentType: http.value(forHTTPHeaderField: "Content-Type")
    )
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
