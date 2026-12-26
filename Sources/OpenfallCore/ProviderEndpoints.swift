import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Wire protocol used to talk to a provider. `ModelTransport` remains two-valued for compatibility
/// with existing OpenCode/ChatGPT paths and shared visual-consent code.
public enum ProviderAPI: String, Codable, Equatable, Sendable {
  case openAIChatCompletions
  case openAIResponses
  case anthropicMessages
  case geminiGenerateContent
}

public enum ProviderEndpointError: LocalizedError, Equatable, Sendable {
  case missingEndpoint(Provider)
  case invalidURL
  case insecureScheme(Provider)
  case nonLoopbackLocalEndpoint(Provider)
  case fixedEndpointForCloud(Provider)

  public var errorDescription: String? {
    switch self {
    case .missingEndpoint(let provider):
      "Enter an OpenAI-compatible endpoint URL for \(provider.shortName)."
    case .invalidURL:
      "Enter a valid endpoint URL."
    case .insecureScheme(let provider):
      "\(provider.shortName) endpoints must use HTTPS (plain HTTP is allowed only on loopback)."
    case .nonLoopbackLocalEndpoint(let provider):
      "\(provider.shortName) endpoints must use 127.0.0.1, localhost, or [::1]."
    case .fixedEndpointForCloud(let provider):
      "\(provider.shortName) uses its fixed trusted cloud endpoint."
    }
  }
}

/// Resolves trusted endpoints for every provider. Credentials are never sent to an unvalidated URL.
public enum ProviderEndpointResolver {
  public static let localPlaceholderURL = URL(string: "https://invalid.invalid/v1")!

  public static func defaultBaseURL(for provider: Provider) -> URL? {
    switch provider {
    case .go:
      return URL(string: "https://opencode.ai/inference/go/openai/v1")!
    case .console:
      return URL(string: "https://opencode.ai/inference/openai/v1")!
    case .chatGPT, .openAI:
      return URL(string: "https://api.openai.com/v1")!
    case .anthropic:
      return URL(string: "https://api.anthropic.com/v1")!
    case .gemini:
      return URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    case .openRouter:
      return URL(string: "https://openrouter.ai/api/v1")!
    case .groq:
      return URL(string: "https://api.groq.com/openai/v1")!
    case .mistral:
      return URL(string: "https://api.mistral.ai/v1")!
    case .deepSeek:
      return URL(string: "https://api.deepseek.com/v1")!
    case .customEndpoint:
      return nil
    case .ollama:
      return URL(string: "http://127.0.0.1:11434/v1")!
    case .lmStudio:
      return URL(string: "http://127.0.0.1:1234/v1")!
    case .llamaCpp, .mlx, .localOpenAICompatible:
      return URL(string: "http://127.0.0.1:8080/v1")!
    }
  }

  public static func isFixedCloudProvider(_ provider: Provider) -> Bool {
    !provider.isLocal && provider != .customEndpoint
  }

  /// Validates and normalizes a user-entered base URL (normally ending in `/v1`).
  public static func normalizeBaseURL(_ url: URL, provider: Provider) throws -> URL {
    let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty, !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) else {
      throw ProviderEndpointError.missingEndpoint(provider)
    }
    guard let components = URLComponents(string: raw),
      components.user == nil, components.password == nil,
      components.query == nil, components.fragment == nil,
      let scheme = components.scheme?.lowercased(),
      let host = components.host, !host.isEmpty
    else { throw ProviderEndpointError.invalidURL }
    if let port = components.port, !(1...65535).contains(port) {
      throw ProviderEndpointError.invalidURL
    }

    if provider.isLocal {
      guard TrustedEndpointPolicy.isLocalHost(host) else {
        throw ProviderEndpointError.nonLoopbackLocalEndpoint(provider)
      }
      guard scheme == "http" || scheme == "https" else {
        throw ProviderEndpointError.insecureScheme(provider)
      }
    } else if provider == .customEndpoint {
      if scheme == "http" {
        guard TrustedEndpointPolicy.isLocalHost(host) else {
          throw ProviderEndpointError.insecureScheme(provider)
        }
      } else if scheme == "https" {
        // Any public host is allowed for an explicitly configured HTTPS custom endpoint.
      } else {
        throw ProviderEndpointError.insecureScheme(provider)
      }
    } else {
      throw ProviderEndpointError.fixedEndpointForCloud(provider)
    }

    var normalized = URLComponents()
    normalized.scheme = scheme
    normalized.host = host.lowercased()
    normalized.port = components.port
    var path = components.path
    if path.isEmpty || path == "/" {
      path = "/v1"
    }
    while path.count > 1 && path.hasSuffix("/") {
      path.removeLast()
    }
    guard path.hasPrefix("/") else { throw ProviderEndpointError.invalidURL }
    normalized.path = path
    guard let result = normalized.url, validatedBaseURL(result, provider: provider) else {
      throw ProviderEndpointError.invalidURL
    }
    return result
  }

  public static func parseBaseURLString(_ raw: String, provider: Provider) throws -> URL {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty {
      if provider.isLocal, let fallback = defaultBaseURL(for: provider) {
        return fallback
      }
      throw ProviderEndpointError.missingEndpoint(provider)
    }
    guard let url = URL(string: trimmed) else { throw ProviderEndpointError.invalidURL }
    return try normalizeBaseURL(url, provider: provider)
  }

  /// Returns nil for fixed cloud providers (their endpoint cannot be overridden).
  public static func validatedAccountEndpoint(_ raw: String, provider: Provider) throws -> URL? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if isFixedCloudProvider(provider) {
      if !trimmed.isEmpty {
        guard let url = URL(string: trimmed),
          let fixed = defaultBaseURL(for: provider),
          sameOrigin(url, fixed)
        else { throw ProviderEndpointError.fixedEndpointForCloud(provider) }
      }
      return nil
    }
    if provider.isLocal {
      if trimmed.isEmpty { return nil }
      return try parseBaseURLString(trimmed, provider: provider)
    }
    return try parseBaseURLString(trimmed, provider: provider)
  }

  private static func validatedBaseURL(_ url: URL, provider: Provider) -> Bool {
    if provider.isLocal {
      return TrustedEndpointPolicy.isLoopbackEndpoint(url)
    }
    if provider == .customEndpoint {
      return TrustedEndpointPolicy.isTrustedCustomEndpoint(url)
    }
    return TrustedEndpointPolicy.isTrusted(url: url, for: provider)
  }

  public static func baseURL(for account: ProviderAccountRef) throws -> URL {
    let provider = account.provider
    if isFixedCloudProvider(provider) {
      guard let fixed = defaultBaseURL(for: provider) else {
        throw ProviderEndpointError.invalidURL
      }
      if let endpoint = account.endpoint, !sameOrigin(endpoint, fixed) {
        throw ProviderEndpointError.fixedEndpointForCloud(provider)
      }
      return fixed
    }
    if provider == .customEndpoint {
      guard let endpoint = account.endpoint else {
        throw ProviderEndpointError.missingEndpoint(.customEndpoint)
      }
      return try normalizeBaseURL(endpoint, provider: .customEndpoint)
    }
    if let endpoint = account.endpoint {
      return try normalizeBaseURL(endpoint, provider: provider)
    }
    guard let fallback = defaultBaseURL(for: provider) else {
      throw ProviderEndpointError.missingEndpoint(provider)
    }
    return fallback
  }

  public static func isLocalAccount(_ account: ProviderAccountRef) -> Bool {
    if account.provider.isLocal { return true }
    guard account.provider == .customEndpoint, let endpoint = account.endpoint else { return false }
    guard let normalized = try? normalizeBaseURL(endpoint, provider: .customEndpoint) else {
      return false
    }
    return normalized.host.map { TrustedEndpointPolicy.isLocalHost($0) } ?? false
  }

  public static func isLocalSelection(_ selection: ModelSelection) -> Bool {
    isLocalAccount(selection.account)
  }

  public static func validateInferenceEndpoint(_ url: URL, account: ProviderAccountRef) -> Bool {
    guard let base = try? baseURL(for: account) else { return false }
    guard sameOrigin(url, base) else { return false }
    if account.provider == .customEndpoint {
      return TrustedEndpointPolicy.isTrustedCustomEndpoint(url)
    }
    if account.provider.isLocal {
      return TrustedEndpointPolicy.isLoopbackEndpoint(url)
    }
    return TrustedEndpointPolicy.isTrusted(url: url, for: account.provider)
  }

  public static func modelsURL(for account: ProviderAccountRef) throws -> URL {
    let provider = account.provider
    let base = try baseURL(for: account)
    switch provider {
    case .go:
      return URL(string: "https://opencode.ai/inference/go/v1/models")!
    case .console:
      return URL(string: "https://opencode.ai/inference/v1/models")!
    case .chatGPT, .openAI:
      return URL(string: "https://api.openai.com/v1/models")!
    case .anthropic:
      return URL(string: "https://api.anthropic.com/v1/models")!
    case .gemini:
      return URL(string: "https://generativelanguage.googleapis.com/v1beta/models")!
    case .customEndpoint, .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible,
      .openRouter, .groq, .mistral, .deepSeek:
      return try appendingPath(base, "/models", provider: provider)
    }
  }

  public static func inferenceURL(for account: ProviderAccountRef, modelID: String) throws -> URL {
    let provider = account.provider
    let base = try baseURL(for: account)
    switch provider {
    case .go:
      return URL(string: "https://opencode.ai/inference/go/openai/v1/chat/completions")!
    case .console:
      return URL(string: "https://opencode.ai/inference/openai/v1/chat/completions")!
    case .chatGPT, .openAI:
      return URL(string: "https://api.openai.com/v1/responses")!
    case .anthropic:
      return try appendingPath(base, "/messages", provider: provider)
    case .gemini:
      let segment = try geminiModelSegment(modelID)
      guard
        let url = URL(
          string:
            "https://generativelanguage.googleapis.com/v1beta/models/\(segment):generateContent"
        ),
        TrustedEndpointPolicy.isTrusted(url: url, for: .gemini)
      else { throw ProviderEndpointError.invalidURL }
      return url
    case .openRouter, .groq, .mistral, .deepSeek, .customEndpoint, .ollama, .lmStudio, .llamaCpp,
      .mlx, .localOpenAICompatible:
      return try appendingPath(base, "/chat/completions", provider: provider)
    }
  }

  public static func inferenceURL(for selection: ModelSelection) throws -> URL {
    try inferenceURL(for: selection.account, modelID: selection.modelID)
  }

  public static func geminiModelSegment(_ rawModelID: String) throws -> String {
    var id = rawModelID.trimmingCharacters(in: .whitespacesAndNewlines)
    if id.hasPrefix("models/") { id.removeFirst("models/".count) }
    guard !id.isEmpty, id.count <= 200,
      !id.unicodeScalars.contains(where: {
        CharacterSet.whitespacesAndNewlines.contains($0)
          || CharacterSet.controlCharacters.contains($0)
      }),
      !id.contains("/"), !id.contains("?"), !id.contains("#")
    else { throw ProviderEndpointError.invalidURL }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~:")
    guard let encoded = id.addingPercentEncoding(withAllowedCharacters: allowed) else {
      throw ProviderEndpointError.invalidURL
    }
    return encoded
  }

  private static func appendingPath(_ base: URL, _ suffix: String, provider: Provider) throws -> URL {
    guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
      throw ProviderEndpointError.invalidURL
    }
    var path = components.path
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    components.path = path + suffix
    guard let url = components.url else { throw ProviderEndpointError.invalidURL }
    guard validatedEndpointURL(url, provider: provider) else {
      throw ProviderEndpointError.invalidURL
    }
    return url
  }

  private static func validatedEndpointURL(_ url: URL, provider: Provider) -> Bool {
    if provider.isLocal { return TrustedEndpointPolicy.isLoopbackEndpoint(url) }
    if provider == .customEndpoint { return TrustedEndpointPolicy.isTrustedCustomEndpoint(url) }
    return TrustedEndpointPolicy.isTrusted(url: url, for: provider)
  }

  private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
    guard lhs.user == nil, lhs.password == nil, rhs.user == nil, rhs.password == nil,
      let ls = lhs.scheme?.lowercased(), let rs = rhs.scheme?.lowercased(), ls == rs,
      let lh = lhs.host?.lowercased(), let rh = rhs.host?.lowercased(), lh == rh
    else { return false }
    let lp = lhs.port ?? (ls == "https" ? 443 : 80)
    let rp = rhs.port ?? (rs == "https" ? 443 : 80)
    return lp == rp
  }
}

/// Builds authenticated catalog requests for every provider and saved account.
public enum ProviderCatalogRequestBuilder {
  public static func secrets(from credential: ProviderCredential?) -> [String] {
    guard let credential, let token = credential.optionalBearerToken else { return [] }
    return [token]
  }

  public static func request(
    account: ProviderAccountRef,
    credential: ProviderCredential?
  ) throws -> URLRequest {
    let provider = account.provider
    let url: URL
    do {
      url = try ProviderEndpointResolver.modelsURL(for: account)
    } catch let error as ProviderEndpointError {
      switch error {
      case .missingEndpoint:
        throw CatalogError.untrustedEndpoint(error.localizedDescription)
      default:
        throw CatalogError.untrustedEndpoint(error.localizedDescription)
      }
    }
    guard trustCatalogURL(url, account: account) else {
      throw CatalogError.untrustedEndpoint("Catalog URL is outside trusted provider origin.")
    }

    var request = URLRequest(url: url, timeoutInterval: 20)
    request.httpMethod = "GET"
    request.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")

    switch provider {
    case .anthropic:
      guard let token = credential?.optionalBearerToken else {
        throw CatalogError.unauthorized(provider)
      }
      request.setValue(token, forHTTPHeaderField: "x-api-key")
      request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    case .gemini:
      guard let token = credential?.optionalBearerToken else {
        throw CatalogError.unauthorized(provider)
      }
      request.setValue(token, forHTTPHeaderField: "x-goog-api-key")
    case .go, .console:
      if let token = credential?.optionalBearerToken {
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      }
    case .chatGPT, .openAI, .openRouter, .groq, .mistral, .deepSeek:
      guard let token = credential?.optionalBearerToken else {
        throw CatalogError.unauthorized(provider)
      }
      request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    case .customEndpoint, .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      if let token = credential?.optionalBearerToken {
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
      }
    }
    return request
  }

  private static func trustCatalogURL(_ url: URL, account: ProviderAccountRef) -> Bool {
    if account.provider == .customEndpoint {
      guard let base = try? ProviderEndpointResolver.baseURL(for: account) else { return false }
      return TrustedEndpointPolicy.isTrustedCustomEndpoint(url) && sameOrigin(url, base)
    }
    if account.provider.isLocal {
      guard let base = try? ProviderEndpointResolver.baseURL(for: account) else { return false }
      return TrustedEndpointPolicy.isLoopbackEndpoint(url) && sameOrigin(url, base)
    }
    return TrustedEndpointPolicy.isTrusted(url: url, for: account.provider)
  }

  private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
    guard lhs.user == nil, lhs.password == nil, rhs.user == nil, rhs.password == nil,
      let ls = lhs.scheme?.lowercased(), let rs = rhs.scheme?.lowercased(), ls == rs,
      let lh = lhs.host?.lowercased(), let rh = rhs.host?.lowercased(), lh == rh
    else { return false }
    let lp = lhs.port ?? (ls == "https" ? 443 : 80)
    let rp = rhs.port ?? (rs == "https" ? 443 : 80)
    return lp == rp
  }
}
