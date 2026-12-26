import Foundation
#if canImport(CryptoKit)
  import CryptoKit
#endif
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
#if canImport(Security)
  import Security
#endif

/// FIPS 180-4 SHA-256 fallback for platforms without CryptoKit (e.g. Linux offline checks).
enum PureSHA256 {
  private static let k: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
    0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
    0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
    0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
    0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
    0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
    0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
    0xc671_78f2,
  ]

  static func hash(_ data: Data) -> Data {
    var h: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    var message = Array(data)
    let bitLength = UInt64(message.count) * 8
    message.append(0x80)
    while (message.count % 64) != 56 { message.append(0x00) }
    for shift in stride(from: 56, through: 0, by: -8) {
      message.append(UInt8((bitLength >> shift) & 0xff))
    }

    func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }

    var w = [UInt32](repeating: 0, count: 64)
    for chunkStart in stride(from: 0, to: message.count, by: 64) {
      for i in 0..<16 {
        let base = chunkStart + i * 4
        w[i] =
          (UInt32(message[base]) << 24)
          | (UInt32(message[base + 1]) << 16)
          | (UInt32(message[base + 2]) << 8)
          | UInt32(message[base + 3])
      }
      for i in 16..<64 {
        let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
        let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
        w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
      }
      var a = h[0]
      var b = h[1]
      var c = h[2]
      var d = h[3]
      var e = h[4]
      var f = h[5]
      var g = h[6]
      var hh = h[7]
      for i in 0..<64 {
        let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
        let ch = (e & f) ^ ((~e) & g)
        let temp1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
        let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
        let maj = (a & b) ^ (a & c) ^ (b & c)
        let temp2 = s0 &+ maj
        hh = g
        g = f
        f = e
        e = d &+ temp1
        d = c
        c = b
        b = a
        a = temp1 &+ temp2
      }
      h[0] = h[0] &+ a
      h[1] = h[1] &+ b
      h[2] = h[2] &+ c
      h[3] = h[3] &+ d
      h[4] = h[4] &+ e
      h[5] = h[5] &+ f
      h[6] = h[6] &+ g
      h[7] = h[7] &+ hh
    }

    var out = Data()
    out.reserveCapacity(32)
    for word in h {
      for shift in stride(from: 24, through: 0, by: -8) {
        out.append(UInt8((word >> shift) & 0xff))
      }
    }
    return out
  }
}

public enum PKCE {
  public struct Pair: Equatable, Sendable {
    public let verifier: String
    public let challenge: String
    public let method = "S256"

    public init(verifier: String, challenge: String) {
      self.verifier = verifier
      self.challenge = challenge
    }
  }

  public static func generate() -> Pair {
    let verifier = randomURLSafeToken(byteCount: 32)
    return Pair(verifier: verifier, challenge: challenge(for: verifier))
  }

  public static func challenge(for verifier: String) -> String {
    base64URLEncode(sha256(Data(verifier.utf8)))
  }

  public static func randomURLSafeToken(byteCount: Int = 32) -> String {
    var rng = SystemRandomNumberGenerator()
    var bytes = [UInt8](repeating: 0, count: max(16, byteCount))
    for index in bytes.indices {
      bytes[index] = UInt8.random(in: 0...255, using: &rng)
    }
    return base64URLEncode(Data(bytes))
  }

  public static func sha256(_ data: Data) -> Data {
    #if canImport(CryptoKit)
      return Data(SHA256.hash(data: data))
    #else
      return PureSHA256.hash(data)
    #endif
  }

  static func sha256Hex(_ string: String) -> String {
    sha256(Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  public static func base64URLEncode(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  public static func base64URLDecode(_ string: String) -> Data? {
    guard !string.isEmpty,
      !string.contains("+"), !string.contains("/"), !string.contains("="),
      !string.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) })
    else { return nil }
    var base64 = string
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.count % 4
    if remainder == 1 { return nil }
    if remainder != 0 {
      base64 += String(repeating: "=", count: 4 - remainder)
    }
    return Data(base64Encoded: base64)
  }

  /// Constant-time comparison for CSRF state and OIDC nonce values.
  public static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
    let a = Array(lhs.utf8)
    let b = Array(rhs.utf8)
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in a.indices { diff |= a[i] ^ b[i] }
    return diff == 0
  }
}

public enum SIWCConfiguration {
  public static let discoveryURL = URL(
    string: "https://auth.openai.com/.well-known/openid-configuration")!
  public static let issuer = "https://auth.openai.com"
  public static let dynamicClientID = "dynamic_agent_client"
  public static let agentNameHint = ProviderClientIdentity.productName
  public static let resource = "https://api.openai.com/v1"
  public static let usageSettingsURL = URL(string: "https://chatgpt.com/settings/usage")!
  public static let planUsageScope = "chatgpt.tokens.use.direct"
  public static let resourceInvokeScope = "resource.invoke"
  public static let mandatoryPlanScopes: [String] = [
    "openid", "offline_access", resourceInvokeScope, planUsageScope,
  ]
  public static let requiredScopes: [String] = [
    "openid", "profile", "email", "offline_access", resourceInvokeScope, planUsageScope,
  ]
  public static let callbackPath = "/auth/callback"

  private static let placeholderClientIDs: Set<String> = [
    dynamicClientID, "null", "none", "undefined", "placeholder", "client_id",
  ]

  public static func isValidOpaqueValue(_ raw: String, maxLength: Int = 4096) -> Bool {
    !raw.isEmpty
      && raw.count <= maxLength
      && raw == raw.trimmingCharacters(in: .whitespacesAndNewlines)
      && !raw.unicodeScalars.contains(where: {
        CharacterSet.whitespacesAndNewlines.contains($0)
          || CharacterSet.controlCharacters.contains($0)
      })
  }

  /// Rejects empty, whitespace/control-character, `dynamic_agent_client`, and obvious placeholder client IDs.
  public static func isValidIssuedClientID(_ raw: String) -> Bool {
    guard isValidOpaqueValue(raw, maxLength: 256) else { return false }
    if raw.contains("<") || raw.contains(">") { return false }
    if placeholderClientIDs.contains(raw.lowercased()) { return false }
    return true
  }

  /// Accepts documented opaque `ext_agent_host_id` formats: `urn:uuid:`, RFC 9278 JWK thumbprint URI, or `did:key:`.
  public static func isValidHostID(_ raw: String) -> Bool {
    guard isValidOpaqueValue(raw, maxLength: 512) else { return false }
    if raw.hasPrefix("urn:uuid:") {
      let suffix = String(raw.dropFirst("urn:uuid:".count))
      return UUID(uuidString: suffix) != nil
    }
    if raw.hasPrefix("urn:ietf:params:oauth:jwk-thumbprint:") {
      let suffix = raw.dropFirst("urn:ietf:params:oauth:jwk-thumbprint:".count)
      return !suffix.isEmpty
    }
    if raw.hasPrefix("did:key:") {
      let suffix = raw.dropFirst("did:key:".count)
      return !suffix.isEmpty
    }
    return false
  }
}

public struct SIWCDiscovery: Codable, Equatable, Sendable {
  public let issuer: String
  public let authorization_endpoint: URL
  public let token_endpoint: URL
  public let revocation_endpoint: URL?
  public let jwks_uri: URL?

  public init(
    issuer: String,
    authorizationEndpoint: URL,
    tokenEndpoint: URL,
    revocationEndpoint: URL? = nil,
    jwksURI: URL? = nil
  ) {
    self.issuer = issuer
    self.authorization_endpoint = authorizationEndpoint
    self.token_endpoint = tokenEndpoint
    self.revocation_endpoint = revocationEndpoint
    self.jwks_uri = jwksURI
  }

  public func validated() throws -> SIWCDiscovery {
    let normalizedIssuer = issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard normalizedIssuer == SIWCConfiguration.issuer else {
      throw SIWCError.untrustedDiscovery("Unexpected issuer.")
    }
    guard TrustedEndpointPolicy.isTrustedOpenAIAuthURL(authorization_endpoint),
      TrustedEndpointPolicy.isTrustedOpenAIAuthURL(token_endpoint)
    else {
      throw SIWCError.untrustedDiscovery(
        "Authorization or token endpoint is not on auth.openai.com.")
    }
    if let revocation_endpoint, !TrustedEndpointPolicy.isTrustedOpenAIAuthURL(revocation_endpoint) {
      throw SIWCError.untrustedDiscovery("Revocation endpoint is not on auth.openai.com.")
    }
    if let jwks_uri, !TrustedEndpointPolicy.isTrustedOpenAIAuthURL(jwks_uri) {
      throw SIWCError.untrustedDiscovery("JWKS endpoint is not on auth.openai.com.")
    }
    return self
  }

  public static func fetch(transport: any HTTPTransport = Planner.defaultTransport) async throws
    -> SIWCDiscovery
  {
    var req = URLRequest(url: SIWCConfiguration.discoveryURL, timeoutInterval: 20)
    req.httpMethod = "GET"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, http) = try await transport.data(for: req)
    guard http.statusCode == 200 else {
      throw SIWCError.untrustedDiscovery("Discovery returned HTTP \(http.statusCode).")
    }
    let decoded = try JSONDecoder().decode(SIWCDiscovery.self, from: data)
    return try decoded.validated()
  }
}

public enum SIWCError: LocalizedError, Equatable, Sendable {
  case untrustedDiscovery(String)
  case invalidRedirectURI
  case invalidState
  case invalidCallback(String)
  case authorizationDenied(String)
  case missingCode
  case incompleteRegistration(String)
  case invalidClientID(String)
  case clientIDMismatch
  case identityMismatch
  case invalidClient(String)
  case missingRequiredScopes([String])
  case invalidIDToken(String)
  case unsupportedPlan(String?)
  case reauthorizationRequired(String)
  case tokenExchangeFailed(String)
  case quotaExhausted(String?)
  case disconnected
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .untrustedDiscovery(let reason): "ChatGPT sign-in discovery failed: \(reason)"
    case .invalidRedirectURI:
      "Sign-in callback must use http://127.0.0.1:<port>/auth/callback."
    case .invalidState: "Sign-in callback state did not match. Please try again."
    case .invalidCallback(let reason): "Invalid sign-in callback: \(reason)"
    case .authorizationDenied(let reason): "ChatGPT sign-in was declined: \(reason)"
    case .missingCode: "Sign-in callback did not include an authorization code."
    case .incompleteRegistration(let reason):
      "ChatGPT client registration was incomplete: \(reason)"
    case .invalidClientID(let reason): "Invalid ChatGPT client ID: \(reason)"
    case .clientIDMismatch:
      "Sign-in callback client ID did not match the selected ChatGPT account."
    case .identityMismatch:
      "Signed-in ChatGPT identity did not match the selected account. Existing credentials were kept."
    case .invalidClient(let reason):
      "ChatGPT client registration is invalid: \(reason)"
    case .missingRequiredScopes(let scopes):
      "Required ChatGPT plan permissions were not granted (\(scopes.joined(separator: ", ")))."
    case .invalidIDToken(let reason): "Could not verify ChatGPT identity token: \(reason)"
    case .unsupportedPlan(let detail):
      detail ?? "This ChatGPT account or plan is not eligible for Windwake token sharing."
    case .reauthorizationRequired(let reason):
      "Reconnect ChatGPT to continue: \(reason)"
    case .tokenExchangeFailed(let reason): "ChatGPT token exchange failed: \(reason)"
    case .quotaExhausted(let detail):
      detail ?? "ChatGPT plan usage limit reached for this app."
    case .disconnected: "ChatGPT account is disconnected."
    case .cancelled: "ChatGPT sign-in was cancelled."
    }
  }
}

public struct SIWCCallback: Equatable, Sendable {
  public let code: String
  public let issuedClientID: String
  public let scope: String?

  public init(code: String, issuedClientID: String, scope: String? = nil) {
    self.code = code
    self.issuedClientID = issuedClientID
    self.scope = scope
  }
}

public struct IDTokenClaims: Equatable, Sendable {
  public let issuer: String
  public let audience: [String]
  public let authorizedParty: String?
  public let subject: String
  public let nonce: String?
  public let expiresAt: Date
  public let issuedAt: Date
  public let email: String?
  public let emailVerified: Bool?
  public let name: String?
  public let chatGPTAccountID: String?
  public let chatGPTPlanType: String?

  public var displayName: String {
    if let name, !name.isEmpty { return name }
    if let email, !email.isEmpty { return email }
    return "ChatGPT Account"
  }

  public var profileID: String {
    if let chatGPTAccountID, !chatGPTAccountID.isEmpty {
      return "\(subject):\(chatGPTAccountID)"
    }
    return subject
  }
}

public protocol IDTokenSignatureVerifier: Sendable {
  func verify(
    signedData: Data,
    signature: Data,
    algorithm: String,
    keyID: String?,
    jwksURL: URL?
  ) async throws
}

/// Default JWS verifier: verifies RS256/ES256 signatures against discovery JWKS when Security is available.
public struct JWKSIDTokenSignatureVerifier: IDTokenSignatureVerifier {
  private let transport: any HTTPTransport

  public init(transport: any HTTPTransport = Planner.defaultTransport) {
    self.transport = transport
  }

  public func verify(
    signedData: Data,
    signature: Data,
    algorithm: String,
    keyID: String?,
    jwksURL: URL?
  ) async throws {
    guard algorithm == "RS256" || algorithm == "ES256" else {
      throw SIWCError.invalidIDToken("Unsupported signing algorithm “\(algorithm)”.")
    }
    guard let keyID = keyID?.trimmingCharacters(in: .whitespacesAndNewlines), !keyID.isEmpty else {
      throw SIWCError.invalidIDToken("Missing signing key ID.")
    }
    guard let jwksURL, TrustedEndpointPolicy.isTrustedOpenAIAuthURL(jwksURL) else {
      throw SIWCError.invalidIDToken("Missing trusted JWKS endpoint.")
    }
    #if canImport(Security) && canImport(Darwin)
      var request = URLRequest(url: jwksURL, timeoutInterval: 15)
      request.httpMethod = "GET"
      request.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
      let (data, http) = try await transport.data(for: request)
      guard http.statusCode == 200,
        data.count <= (1 << 20),
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let keys = root["keys"] as? [[String: Any]]
      else {
        throw SIWCError.invalidIDToken("Could not load signing keys.")
      }
      let expectedKty = algorithm == "RS256" ? "RSA" : "EC"
      let matching = keys.filter { key in
        guard (key["kid"] as? String) == keyID else { return false }
        guard (key["kty"] as? String) == expectedKty else { return false }
        if let rawAlg = key["alg"] {
          guard let keyAlg = rawAlg as? String, !keyAlg.isEmpty, keyAlg == algorithm else {
            return false
          }
        }
        if let rawUse = key["use"] {
          guard let use = rawUse as? String, !use.isEmpty, use == "sig" else { return false }
        }
        return true
      }
      guard matching.count == 1, let jwk = matching.first else {
        throw SIWCError.invalidIDToken("Unknown or ambiguous signing key.")
      }
      let secKey: SecKey?
      let secAlg: SecKeyAlgorithm
      let verifySignatureData: Data
      if algorithm == "RS256" {
        guard let nStr = jwk["n"] as? String,
          let eStr = jwk["e"] as? String,
          let modulus = PKCE.base64URLDecode(nStr),
          let exponent = PKCE.base64URLDecode(eStr),
          Self.isValidRSAKeyParameters(modulus: modulus, exponent: exponent)
        else {
          throw SIWCError.invalidIDToken("Invalid RSA signing key.")
        }
        secKey = Self.rsaPublicKey(modulus: modulus, exponent: exponent)
        secAlg = .rsaSignatureMessagePKCS1v15SHA256
        verifySignatureData = signature
      } else {
        guard (jwk["crv"] as? String) == "P-256",
          let xStr = jwk["x"] as? String,
          let yStr = jwk["y"] as? String,
          let xData = PKCE.base64URLDecode(xStr),
          let yData = PKCE.base64URLDecode(yStr),
          let derSig = Self.ecdsaRawToDER(signature)
        else {
          throw SIWCError.invalidIDToken("Invalid EC signing key.")
        }
        secKey = Self.ecP256PublicKey(x: xData, y: yData)
        secAlg = .ecdsaSignatureMessageX962SHA256
        verifySignatureData = derSig
      }
      guard let secKey else {
        throw SIWCError.invalidIDToken("Could not construct signing key.")
      }
      var cfError: Unmanaged<CFError>?
      let valid = SecKeyVerifySignature(
        secKey,
        secAlg,
        signedData as CFData,
        verifySignatureData as CFData,
        &cfError
      )
      guard valid else {
        throw SIWCError.invalidIDToken("Signature verification failed.")
      }
    #else
      // Offline non-Darwin builds verify claims strictly and allow injecting a fake verifier in tests.
      _ = signedData
      _ = signature
      throw SIWCError.invalidIDToken("Platform JWS verifier unavailable without Security framework.")
    #endif
  }

  #if canImport(Security) && canImport(Darwin)
    private static func isValidRSAKeyParameters(modulus: Data, exponent: Data) -> Bool {
      var modBytes = Array(modulus)
      while modBytes.count > 1 && modBytes[0] == 0 { modBytes.removeFirst() }
      guard let firstMod = modBytes.first, firstMod != 0 else { return false }
      let leadingZeros = firstMod.leadingZeroBitCount
      let bitLength = modBytes.count * 8 - leadingZeros
      guard bitLength >= 2048 else { return false }

      var expBytes = Array(exponent)
      while expBytes.count > 1 && expBytes[0] == 0 { expBytes.removeFirst() }
      guard !expBytes.isEmpty, expBytes.count <= 4 else { return false }
      var expValue: UInt64 = 0
      for byte in expBytes { expValue = (expValue << 8) | UInt64(byte) }
      return expValue >= 3 && expValue <= UInt64(Int32.max) && (expValue & 1) == 1
    }

    private static func rsaPublicKey(modulus: Data, exponent: Data) -> SecKey? {
      let der = derRSAPublicKey(modulus: modulus, exponent: exponent)
      let attributes: [CFString: Any] = [
        kSecAttrKeyType: kSecAttrKeyTypeRSA,
        kSecAttrKeyClass: kSecAttrKeyClassPublic,
      ]
      return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }

    private static func derLength(_ length: Int) -> [UInt8] {
      if length < 0x80 { return [UInt8(length)] }
      var temp = length
      var bytes: [UInt8] = []
      while temp > 0 {
        bytes.insert(UInt8(temp & 0xff), at: 0)
        temp >>= 8
      }
      return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func derInteger(_ raw: Data) -> [UInt8] {
      var bytes = Array(raw)
      while bytes.count > 1 && bytes[0] == 0 { bytes.removeFirst() }
      if let first = bytes.first, first & 0x80 != 0 { bytes.insert(0x00, at: 0) }
      return [0x02] + derLength(bytes.count) + bytes
    }

    private static func derRSAPublicKey(modulus: Data, exponent: Data) -> Data {
      let body = derInteger(modulus) + derInteger(exponent)
      return Data([0x30] + derLength(body.count) + body)
    }

    private static func ecP256PublicKey(x: Data, y: Data) -> SecKey? {
      guard x.count <= 32, y.count <= 32 else { return nil }
      var raw = Data([0x04])
      raw.append(Data(repeating: 0, count: 32 - x.count))
      raw.append(x)
      raw.append(Data(repeating: 0, count: 32 - y.count))
      raw.append(y)
      let attributes: [CFString: Any] = [
        kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeyClass: kSecAttrKeyClassPublic,
        kSecAttrKeySizeInBits: 256,
      ]
      return SecKeyCreateWithData(raw as CFData, attributes as CFDictionary, nil)
    }

    /// Converts IEEE P1363 (r || s, 64 bytes) JWS ES256 signature into ASN.1 DER.
    private static func ecdsaRawToDER(_ raw: Data) -> Data? {
      guard raw.count == 64 else { return nil }
      let r = raw.prefix(32)
      let s = raw.suffix(32)
      let body = derInteger(r) + derInteger(s)
      return Data([0x30] + derLength(body.count) + body)
    }
  #endif
}

public enum IDTokenVerifier {
  private struct JWSHeader: Decodable {
    let alg: String
    let kid: String?
  }

  private enum Audience: Decodable {
    case single(String)
    case multiple([String])

    var values: [String] {
      switch self {
      case .single(let value): [value]
      case .multiple(let list): list
      }
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let value = try? container.decode(String.self) {
        self = .single(value)
      } else if let list = try? container.decode([String].self) {
        self = .multiple(list)
      } else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "Invalid audience claim.")
      }
    }
  }

  private struct AuthClaims: Decodable {
    let chatgpt_account_id: String?
    let chatgpt_plan_type: String?
  }

  private struct Payload: Decodable {
    let iss: String
    let aud: Audience
    let azp: String?
    let sub: String
    let nonce: String?
    let sid: String?
    let hasInvalidSID: Bool
    let exp: Double
    let iat: Double
    let nbf: Double?
    let email: String?
    let email_verified: Bool?
    let name: String?
    let auth: AuthClaims?

    private enum CodingKeys: String, CodingKey {
      case iss, aud, azp, sub, nonce, sid, exp, iat, nbf, email, email_verified, name
      case auth = "https://api.openai.com/auth"
    }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      iss = try c.decode(String.self, forKey: .iss)
      aud = try c.decode(Audience.self, forKey: .aud)
      if c.contains(.azp) {
        let decodedAZP = try c.decode(String.self, forKey: .azp)
        guard !decodedAZP.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
          throw DecodingError.dataCorruptedError(
            forKey: .azp, in: c, debugDescription: "Empty azp claim.")
        }
        azp = decodedAZP
      } else {
        azp = nil
      }
      sub = try c.decode(String.self, forKey: .sub)
      nonce = try c.decodeIfPresent(String.self, forKey: .nonce)
      if c.contains(.sid) {
        if let decodedSID = try? c.decode(String.self, forKey: .sid),
          !decodedSID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          sid = decodedSID
          hasInvalidSID = false
        } else {
          sid = nil
          hasInvalidSID = true
        }
      } else {
        sid = nil
        hasInvalidSID = false
      }
      exp = try c.decode(Double.self, forKey: .exp)
      iat = try c.decode(Double.self, forKey: .iat)
      nbf = try c.decodeIfPresent(Double.self, forKey: .nbf)
      email = try c.decodeIfPresent(String.self, forKey: .email)
      email_verified = try c.decodeIfPresent(Bool.self, forKey: .email_verified)
      name = try c.decodeIfPresent(String.self, forKey: .name)
      auth = try? c.decodeIfPresent(AuthClaims.self, forKey: .auth)
    }
  }

  public static func parseAndValidate(
    _ jwt: String,
    expectedIssuer: String = SIWCConfiguration.issuer,
    expectedAudience: String,
    expectedNonce: String?,
    jwksURL: URL? = nil,
    signatureVerifier: (any IDTokenSignatureVerifier)? = nil,
    now: Date = Date(),
    clockSkew: TimeInterval = 60
  ) async throws -> IDTokenClaims {
    guard SIWCConfiguration.isValidIssuedClientID(expectedAudience) else {
      throw SIWCError.invalidIDToken("Expected audience must be an issued client ID.")
    }
    let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 else {
      throw SIWCError.invalidIDToken("Malformed JWT structure.")
    }
    guard let headerData = PKCE.base64URLDecode(String(parts[0])),
      let payloadData = PKCE.base64URLDecode(String(parts[1])),
      let signatureData = PKCE.base64URLDecode(String(parts[2])),
      let header = try? JSONDecoder().decode(JWSHeader.self, from: headerData),
      let payload = try? JSONDecoder().decode(Payload.self, from: payloadData)
    else {
      throw SIWCError.invalidIDToken("Invalid base64url or claims in token.")
    }

    guard header.alg == "RS256" || header.alg == "ES256" else {
      throw SIWCError.invalidIDToken("Disallowed JWT algorithm.")
    }
    if let signatureVerifier {
      let signed = Data("\(parts[0]).\(parts[1])".utf8)
      try await signatureVerifier.verify(
        signedData: signed,
        signature: signatureData,
        algorithm: header.alg,
        keyID: header.kid,
        jwksURL: jwksURL
      )
    }

    guard !payload.hasInvalidSID else {
      throw SIWCError.invalidIDToken("Invalid session identifier claim.")
    }

    let normalizedExpected = expectedIssuer.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let iss = payload.iss.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard iss == normalizedExpected else {
      throw SIWCError.invalidIDToken("Issuer mismatch.")
    }

    let audiences = payload.aud.values
    guard !audiences.isEmpty, audiences.contains(expectedAudience) else {
      throw SIWCError.invalidIDToken("Audience mismatch.")
    }
    if audiences.count > 1 {
      guard let azp = payload.azp, azp == expectedAudience else {
        throw SIWCError.invalidIDToken("Authorized party mismatch for multi-audience token.")
      }
    } else if let azp = payload.azp, azp != expectedAudience {
      throw SIWCError.invalidIDToken("Authorized party mismatch.")
    }

    if let expectedNonce {
      guard !expectedNonce.isEmpty,
        let nonce = payload.nonce,
        PKCE.constantTimeEqual(nonce, expectedNonce)
      else {
        throw SIWCError.invalidIDToken("Nonce mismatch.")
      }
    }

    guard payload.exp.isFinite, payload.iat.isFinite else {
      throw SIWCError.invalidIDToken("Invalid token timestamps.")
    }
    let expiresAt = Date(timeIntervalSince1970: payload.exp)
    guard expiresAt.addingTimeInterval(clockSkew) > now else {
      throw SIWCError.invalidIDToken("Token is expired.")
    }

    let issuedAt = Date(timeIntervalSince1970: payload.iat)
    guard issuedAt.timeIntervalSince(now) <= max(clockSkew, 300) else {
      throw SIWCError.invalidIDToken("Token issued-at time is in the future.")
    }

    if let nbf = payload.nbf {
      guard nbf.isFinite else {
        throw SIWCError.invalidIDToken("Invalid not-before claim.")
      }
      let notBefore = Date(timeIntervalSince1970: nbf)
      guard notBefore.addingTimeInterval(-clockSkew) <= now else {
        throw SIWCError.invalidIDToken("Token is not yet valid.")
      }
    }

    let subject = payload.sub.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !subject.isEmpty else {
      throw SIWCError.invalidIDToken("Missing subject claim.")
    }

    let accountID = payload.auth?.chatgpt_account_id?.trimmingCharacters(in: .whitespacesAndNewlines)
    let planType = payload.auth?.chatgpt_plan_type?.trimmingCharacters(in: .whitespacesAndNewlines)
    let email = payload.email?.trimmingCharacters(in: .whitespacesAndNewlines)
    let name = payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)

    return IDTokenClaims(
      issuer: iss,
      audience: audiences,
      authorizedParty: payload.azp,
      subject: subject,
      nonce: payload.nonce,
      expiresAt: expiresAt,
      issuedAt: issuedAt,
      email: (email?.isEmpty ?? true) ? nil : email,
      emailVerified: payload.email_verified,
      name: (name?.isEmpty ?? true) ? nil : name,
      chatGPTAccountID: (accountID?.isEmpty ?? true) ? nil : accountID,
      chatGPTPlanType: (planType?.isEmpty ?? true) ? nil : planType
    )
  }
}

/// Non-secret profile metadata persisted separately from tokens.
public struct SIWCProfile: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let issuer: String
  public let subject: String
  public let clientID: String
  public let hostID: String
  public let displayName: String
  public let email: String?
  public let chatGPTAccountID: String?
  public let planType: String?
  public let grantedScopes: [String]
  public let isSignedIn: Bool
  public let connectedAt: Date

  private enum CodingKeys: String, CodingKey {
    case id, issuer, subject, clientID, hostID, displayName, email
    case chatGPTAccountID, planType, grantedScopes, isSignedIn, connectedAt
  }

  public init(
    id: String,
    issuer: String = SIWCConfiguration.issuer,
    subject: String? = nil,
    clientID: String,
    hostID: String,
    displayName: String,
    email: String?,
    chatGPTAccountID: String? = nil,
    planType: String?,
    grantedScopes: [String],
    isSignedIn: Bool = true,
    connectedAt: Date = Date()
  ) {
    self.id = id
    self.issuer = issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let legacyParts = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    if let subject, !subject.isEmpty {
      self.subject = subject
    } else if legacyParts.count == 2, !id.contains("|") {
      self.subject = String(legacyParts[0])
    } else {
      self.subject = id
    }
    self.clientID = clientID
    self.hostID = hostID
    self.displayName = displayName
    self.email = email
    if let chatGPTAccountID {
      self.chatGPTAccountID = chatGPTAccountID.isEmpty ? nil : chatGPTAccountID
    } else if legacyParts.count == 2, !id.contains("|") {
      let suffix = String(legacyParts[1])
      self.chatGPTAccountID = suffix.isEmpty ? nil : suffix
    } else {
      self.chatGPTAccountID = nil
    }
    self.planType = planType
    self.grantedScopes = grantedScopes
    self.isSignedIn = isSignedIn
    self.connectedAt = connectedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let id = try c.decode(String.self, forKey: .id)
    let issuer = try c.decodeIfPresent(String.self, forKey: .issuer) ?? SIWCConfiguration.issuer
    let subject = try c.decodeIfPresent(String.self, forKey: .subject)
    let clientID = try c.decode(String.self, forKey: .clientID)
    let hostID = try c.decode(String.self, forKey: .hostID)
    let displayName = try c.decode(String.self, forKey: .displayName)
    let email = try c.decodeIfPresent(String.self, forKey: .email)
    let chatGPTAccountID = try c.decodeIfPresent(String.self, forKey: .chatGPTAccountID)
    let planType = try c.decodeIfPresent(String.self, forKey: .planType)
    let grantedScopes = try c.decode([String].self, forKey: .grantedScopes)
    let isSignedIn = try c.decodeIfPresent(Bool.self, forKey: .isSignedIn) ?? true
    let connectedAt = try c.decode(Date.self, forKey: .connectedAt)
    self.init(
      id: id,
      issuer: issuer,
      subject: subject,
      clientID: clientID,
      hostID: hostID,
      displayName: displayName,
      email: email,
      chatGPTAccountID: chatGPTAccountID,
      planType: planType,
      grantedScopes: grantedScopes,
      isSignedIn: isSignedIn,
      connectedAt: connectedAt
    )
  }

  /// Canonical collision-free profile key combining issuer, issued client ID, and validated subject.
  public static func makeProfileID(issuer: String, clientID: String, subject: String) -> String {
    let normalizedIssuer = issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return "\(normalizedIssuer)|\(clientID)|\(subject)"
  }

  public var planUsageEnabled: Bool {
    let granted = Set(grantedScopes)
    return granted.contains("openid")
      && granted.contains(SIWCConfiguration.resourceInvokeScope)
      && granted.contains(SIWCConfiguration.planUsageScope)
  }

  public var canUsePlan: Bool { isSignedIn && planUsageEnabled }

  public func matchesIdentity(
    issuer: String,
    clientID: String,
    subject: String,
    chatGPTAccountID: String?
  ) -> Bool {
    let normalizedIssuer = issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard normalizedIssuer == self.issuer,
      clientID == self.clientID,
      subject == self.subject
    else { return false }
    if let existingAccount = self.chatGPTAccountID, !existingAccount.isEmpty,
      let returnedAccount = chatGPTAccountID, !returnedAccount.isEmpty,
      existingAccount != returnedAccount
    {
      return false
    }
    return true
  }

  /// Retains the account/client registration mapping while clearing active session scopes after sign-out.
  public func signedOutCopy() -> SIWCProfile {
    SIWCProfile(
      id: id,
      issuer: issuer,
      subject: subject,
      clientID: clientID,
      hostID: hostID,
      displayName: displayName,
      email: email,
      chatGPTAccountID: chatGPTAccountID,
      planType: planType,
      grantedScopes: [],
      isSignedIn: false,
      connectedAt: connectedAt
    )
  }

  public var shortClientLabel: String {
    "…\(clientID.suffix(6))"
  }

  public func pickerLabel(among profiles: [SIWCProfile]) -> String {
    let base = accountRef.displayLabel
    let duplicates = profiles.filter {
      $0.accountRef.displayLabel.caseInsensitiveCompare(base) == .orderedSame
    }
    if duplicates.count > 1 {
      return "\(base) (\(shortClientLabel))"
    }
    return base
  }

  public var accountRef: ProviderAccountRef {
    let label = email ?? displayName
    let plan: String
    if !isSignedIn {
      plan = "Signed out · ChatGPT"
    } else if !planUsageEnabled {
      plan = "Signed in · plan usage off"
    } else {
      plan = planType.map { "ChatGPT \($0.capitalized)" } ?? "ChatGPT plan"
    }
    return ProviderAccountRef(
      provider: .chatGPT,
      accountID: id,
      displayLabel: label,
      planLabel: plan
    )
  }
}

/// Non-secret issued dynamic registration saved immediately after callback validation,
/// before token exchange, so interrupted or failed exchanges can retry with the same client ID.
public struct SIWCPendingRegistration: Codable, Equatable, Sendable {
  public let clientID: String
  public let hostID: String
  public let targetProfileID: String?
  public let createdAt: Date

  public init(
    clientID: String,
    hostID: String,
    targetProfileID: String? = nil,
    createdAt: Date = Date()
  ) {
    self.clientID = clientID
    self.hostID = hostID
    self.targetProfileID = targetProfileID
    self.createdAt = createdAt
  }
}

public protocol SIWCPendingRegistrationStore: Sendable {
  func loadPendingRegistration(hostID: String) -> SIWCPendingRegistration?
  @discardableResult func savePendingRegistration(_ registration: SIWCPendingRegistration) -> Bool
  func clearPendingRegistration(hostID: String, clientID: String?)
}

public final class InMemorySIWCPendingRegistrationStore: SIWCPendingRegistrationStore,
  @unchecked Sendable
{
  private let lock = NSLock()
  private var byHost: [String: SIWCPendingRegistration] = [:]

  public init() {}

  public func loadPendingRegistration(hostID: String) -> SIWCPendingRegistration? {
    lock.lock()
    defer { lock.unlock() }
    return byHost[hostID]
  }

  @discardableResult
  public func savePendingRegistration(_ registration: SIWCPendingRegistration) -> Bool {
    guard SIWCConfiguration.isValidIssuedClientID(registration.clientID),
      SIWCConfiguration.isValidHostID(registration.hostID)
    else { return false }
    lock.lock()
    defer { lock.unlock() }
    byHost[registration.hostID] = registration
    return true
  }

  public func clearPendingRegistration(hostID: String, clientID: String?) {
    lock.lock()
    defer { lock.unlock() }
    if let clientID {
      if byHost[hostID]?.clientID == clientID {
        byHost.removeValue(forKey: hostID)
      }
    } else {
      byHost.removeValue(forKey: hostID)
    }
  }
}

/// Secret token bundle stored ONLY in Keychain (or in-memory store for tests).
public struct SIWCTokenBundle: Codable, Equatable, Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public let accessToken: String
  public let refreshToken: String?
  public let idToken: String?
  public let expiresAt: Date
  public let scope: String?
  public let tokenType: String?
  public let earliestRefreshAt: Date?

  public init(
    accessToken: String,
    refreshToken: String?,
    idToken: String?,
    expiresAt: Date,
    scope: String?,
    tokenType: String? = "Bearer",
    earliestRefreshAt: Date? = nil
  ) {
    self.accessToken = accessToken
    self.refreshToken = refreshToken
    self.idToken = idToken
    self.expiresAt = expiresAt
    self.scope = scope
    self.tokenType = tokenType
    self.earliestRefreshAt = earliestRefreshAt
  }

  public var description: String { "SIWCTokenBundle(<redacted>, expiresAt: \(expiresAt))" }
  public var debugDescription: String { description }
}

public protocol SIWCCredentialStore: Sendable {
  func loadTokens(profileID: String) -> SIWCTokenBundle?
  @discardableResult func saveTokens(_ bundle: SIWCTokenBundle, profileID: String) -> Bool
  func removeTokens(profileID: String)
}

public final class InMemorySIWCCredentialStore: SIWCCredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private var store: [String: SIWCTokenBundle] = [:]
  public init() {}
  public func loadTokens(profileID: String) -> SIWCTokenBundle? {
    lock.lock()
    defer { lock.unlock() }
    return store[profileID]
  }
  @discardableResult public func saveTokens(_ bundle: SIWCTokenBundle, profileID: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    store[profileID] = bundle
    return true
  }
  public func removeTokens(profileID: String) {
    lock.lock()
    defer { lock.unlock() }
    store.removeValue(forKey: profileID)
  }
}

public struct SIWCSessionResult: Equatable, Sendable {
  public let profile: SIWCProfile
  public let revokedRemotely: Bool?

  public init(profile: SIWCProfile, revokedRemotely: Bool? = nil) {
    self.profile = profile
    self.revokedRemotely = revokedRemotely
  }
}

/// Local result of preparing a sign-out. The refresh token stays inside the token manager;
/// callers may inspect the non-secret credential fingerprint and whether newer credentials
/// were protected before deciding to await remote revocation.
public struct SIWCDisconnectOperation: Sendable {
  fileprivate let refreshToken: String?
  fileprivate let clientID: String
  public let credentialFingerprint: String?
  public let protectedNewerCredentials: Bool
}

/// Pure OAuth request/callback builders for OpenAI Sign in with ChatGPT (open-source contract).
public enum SIWCOAuthFlow {
  public static func buildAuthorizationURL(
    discovery: SIWCDiscovery,
    pkce: PKCE.Pair,
    state: String,
    nonce: String,
    redirectURI: URL,
    hostID: String,
    issuedClientID: String? = nil,
    idTokenHint: String? = nil,
    loginHint: String? = nil,
    promptConsent: Bool = false
  ) throws -> URL {
    let valid = try discovery.validated()
    guard TrustedEndpointPolicy.isSIWCRedirectURI(redirectURI) else {
      throw SIWCError.invalidRedirectURI
    }
    guard SIWCConfiguration.isValidHostID(hostID) else {
      throw SIWCError.tokenExchangeFailed("Invalid installation host ID.")
    }
    guard SIWCConfiguration.isValidOpaqueValue(state),
      SIWCConfiguration.isValidOpaqueValue(nonce),
      SIWCConfiguration.isValidOpaqueValue(pkce.challenge)
    else {
      throw SIWCError.tokenExchangeFailed("Invalid OAuth request parameters.")
    }

    let requestClientID: String
    if let issuedClientID {
      guard SIWCConfiguration.isValidIssuedClientID(issuedClientID) else {
        throw SIWCError.invalidClientID("Refusing to authorize with placeholder or invalid client ID.")
      }
      requestClientID = issuedClientID
    } else {
      requestClientID = SIWCConfiguration.dynamicClientID
    }

    var items: [(String, String)] = [
      ("response_type", "code"),
      ("client_id", requestClientID),
      ("redirect_uri", redirectURI.absoluteString),
      ("scope", SIWCConfiguration.requiredScopes.joined(separator: " ")),
      ("resource", SIWCConfiguration.resource),
      ("code_challenge", pkce.challenge),
      ("code_challenge_method", pkce.method),
      ("state", state),
      ("nonce", nonce),
      ("ext_agent_host_id", hostID),
    ]
    if issuedClientID == nil {
      // Sent only during first-time dynamic registration; omitted on subsequent reauthorization.
      items.append(("agent_name_hint", SIWCConfiguration.agentNameHint))
    } else {
      if let idTokenHint, !idTokenHint.isEmpty {
        items.append(("id_token_hint", idTokenHint))
      }
      if let loginHint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines),
        !loginHint.isEmpty
      {
        items.append(("login_hint", loginHint))
      }
    }
    if promptConsent {
      items.append(("prompt", "consent"))
    }

    var components = URLComponents(url: valid.authorization_endpoint, resolvingAgainstBaseURL: false)
    components?.percentEncodedQuery = percentEncodedPairs(items)
    guard let url = components?.url else {
      throw SIWCError.tokenExchangeFailed("Could not build authorization URL.")
    }
    return url
  }

  public static func parseCallback(
    url: URL,
    expectedState: String,
    expectedRedirectURI: URL? = nil,
    expectedClientID: String?
  ) throws -> SIWCCallback {
    guard url.absoluteString.count <= 16_384,
      url.user == nil, url.password == nil,
      url.fragment == nil,
      url.scheme?.lowercased() == "http",
      url.host == "127.0.0.1",
      let port = url.port, (1...65535).contains(port),
      url.path == SIWCConfiguration.callbackPath
    else {
      throw SIWCError.invalidRedirectURI
    }
    if let expectedRedirectURI {
      guard TrustedEndpointPolicy.isSIWCRedirectURI(expectedRedirectURI),
        url.scheme?.lowercased() == expectedRedirectURI.scheme?.lowercased(),
        url.host == expectedRedirectURI.host,
        url.port == expectedRedirectURI.port,
        url.path == expectedRedirectURI.path
      else {
        throw SIWCError.invalidRedirectURI
      }
    }

    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw SIWCError.invalidCallback("Malformed callback URL.")
    }
    let query = try parseStrictQuery(components.percentEncodedQuery ?? "")

    guard SIWCConfiguration.isValidOpaqueValue(expectedState),
      let receivedState = query["state"],
      !receivedState.isEmpty,
      PKCE.constantTimeEqual(receivedState, expectedState)
    else {
      throw SIWCError.invalidState
    }

    if let error = query["error"] {
      let trimmedError = error.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmedError.isEmpty else {
        throw SIWCError.invalidCallback("Callback contained an empty error parameter.")
      }
      let detail = query["error_description"].map { SecretRedactor.redact($0) }
      if trimmedError == "invalid_scope" {
        throw SIWCError.missingRequiredScopes(SIWCConfiguration.requiredScopes)
      }
      throw SIWCError.authorizationDenied(
        (detail?.isEmpty ?? true) ? trimmedError : detail!)
    }

    guard let code = query["code"], SIWCConfiguration.isValidOpaqueValue(code) else {
      throw SIWCError.missingCode
    }

    let issuedClientID: String
    if let expectedClientID {
      guard SIWCConfiguration.isValidIssuedClientID(expectedClientID) else {
        throw SIWCError.invalidClientID("Saved client ID is invalid.")
      }
      if let returnedClientID = query["client_id"] {
        guard SIWCConfiguration.isValidIssuedClientID(returnedClientID) else {
          throw SIWCError.invalidClientID(
            "Callback returned a placeholder or invalid client ID.")
        }
        guard returnedClientID == expectedClientID else {
          throw SIWCError.clientIDMismatch
        }
      }
      issuedClientID = expectedClientID
    } else {
      guard let returnedClientID = query["client_id"] else {
        throw SIWCError.incompleteRegistration(
          "Callback did not include an issued client ID.")
      }
      guard !returnedClientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw SIWCError.incompleteRegistration(
          "Callback returned an empty client ID.")
      }
      guard SIWCConfiguration.isValidIssuedClientID(returnedClientID) else {
        throw SIWCError.invalidClientID(
          "Callback returned a placeholder or invalid client ID.")
      }
      issuedClientID = returnedClientID
    }

    let rawScope = query["scope"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    return SIWCCallback(
      code: code,
      issuedClientID: issuedClientID,
      scope: (rawScope?.isEmpty ?? true) ? nil : rawScope
    )
  }

  private static func parseStrictQuery(_ rawQuery: String) throws -> [String: String] {
    guard !rawQuery.isEmpty else { return [:] }
    var result: [String: String] = [:]
    for pair in rawQuery.split(separator: "&", omittingEmptySubsequences: false) {
      guard !pair.isEmpty else {
        throw SIWCError.invalidCallback("Empty parameter segment in callback query.")
      }
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let rawKey = String(parts[0]).replacingOccurrences(of: "+", with: "%20")
      let rawValue = parts.count == 2
        ? String(parts[1]).replacingOccurrences(of: "+", with: "%20")
        : ""
      guard let key = rawKey.removingPercentEncoding,
        let value = rawValue.removingPercentEncoding
      else {
        throw SIWCError.invalidCallback("Malformed percent-encoding in callback query.")
      }
      guard SIWCConfiguration.isValidOpaqueValue(key, maxLength: 128) else {
        throw SIWCError.invalidCallback("Invalid parameter name in callback query.")
      }
      guard result[key] == nil else {
        throw SIWCError.invalidCallback("Duplicate parameter “\(key)” in callback query.")
      }
      result[key] = value
    }
    return result
  }

  private static func percentEncodedPairs(_ pairs: [(String, String)]) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return pairs.map { key, value in
      let k = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
      let v = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
      return "\(k)=\(v)"
    }.joined(separator: "&")
  }

  public static func formEncoded(_ pairs: [(String, String)]) -> Data {
    Data(percentEncodedPairs(pairs).utf8)
  }

  public static func parseScopes(_ scopeString: String?) -> [String] {
    guard let scopeString else { return [] }
    var seen = Set<String>()
    var scopes: [String] = []
    for part in scopeString.split(whereSeparator: \.isWhitespace) {
      let scope = String(part)
      if seen.insert(scope).inserted {
        scopes.append(scope)
      }
    }
    return scopes
  }

  /// Fails closed when `scope` is missing or empty rather than assuming required scopes were granted.
  public static func missingScopes(from scopeString: String?) -> [String] {
    let granted = Set(parseScopes(scopeString))
    guard !granted.isEmpty else { return SIWCConfiguration.mandatoryPlanScopes }
    return SIWCConfiguration.mandatoryPlanScopes.filter { !granted.contains($0) }
  }
}

/// Manages per-profile ChatGPT OAuth tokens with serialized refresh, rotation, generation fencing, and revocation.
public actor SIWCTokenManager {
  private enum FlexibleTimestamp: Decodable {
    case date(Date)
    case ignored

    var value: Date? {
      if case .date(let date) = self { return date }
      return nil
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let intValue = try? container.decode(Int.self), intValue > 0 {
        self = .date(Date(timeIntervalSince1970: TimeInterval(intValue)))
      } else if let doubleValue = try? container.decode(Double.self),
        doubleValue.isFinite, doubleValue > 0
      {
        self = .date(Date(timeIntervalSince1970: doubleValue))
      } else if let str = try? container.decode(String.self) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = formatter.date(from: str) {
          self = .date(parsed)
          return
        }
        formatter.formatOptions = [.withInternetDateTime]
        if let parsed = formatter.date(from: str) {
          self = .date(parsed)
          return
        }
        self = .ignored
      } else {
        self = .ignored
      }
    }
  }

  private struct TokenResponse: Decodable {
    let access_token: String?
    let refresh_token: String?
    let id_token: String?
    let token_type: String?
    let expires_in: Int?
    let scope: String?
    let client_id: String?
    let earliest_refresh_at: FlexibleTimestamp?
    let error: String?
    let error_description: String?
  }

  private static let terminalRefreshErrorCodes: Set<String> = [
    "invalid_grant",
    "invalid_refresh_token",
    "token_expired",
    "refresh_token_expired",
    "refresh_token_invalidated",
    "refresh_token_reused",
  ]

  private struct AccountBinding: Equatable, Sendable {
    let profileID: String
    let issuer: String
    let clientID: String
    let subject: String
    let hostID: String
    let chatGPTAccountID: String?

    init(_ profile: SIWCProfile) {
      self.profileID = profile.id
      self.issuer = profile.issuer.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
      self.clientID = profile.clientID
      self.subject = profile.subject
      self.hostID = profile.hostID
      self.chatGPTAccountID = profile.chatGPTAccountID
    }
  }

  /// In-memory cache entry: only the access token, its expiry, refresh-backoff boundary,
  /// and the account binding. Refresh tokens and ID tokens are never kept in this cache;
  /// they remain in the credential store.
  private struct CachedAccessToken: Sendable {
    let accessToken: String
    let expiresAt: Date
    let earliestRefreshAt: Date?
    let binding: AccountBinding

    func isUsable(now: Date, refreshLeeway: TimeInterval) -> Bool {
      if expiresAt.timeIntervalSince(now) > refreshLeeway {
        return true
      }
      guard let earliestRefreshAt else { return false }
      // Still valid and the server told us not to refresh before earliestRefreshAt.
      return earliestRefreshAt > now && expiresAt > now
    }
  }

  private struct InFlightAccessToken {
    let id: UInt64
    let generation: UInt64
    let binding: AccountBinding
    let task: Task<CachedAccessToken, Error>
  }

  private let transport: any HTTPTransport
  private let credentialStore: any SIWCCredentialStore
  private let pendingRegistrationStore: (any SIWCPendingRegistrationStore)?
  private let signatureVerifier: any IDTokenSignatureVerifier
  private let revocationRetryDelays: [Duration]
  private var discovery: SIWCDiscovery?
  private var generations: [String: UInt64] = [:]
  private var cachedAccessTokens: [String: CachedAccessToken] = [:]
  private var inFlightAccessTokens: [String: InFlightAccessToken] = [:]
  private var nextInFlightID: UInt64 = 0

  public init(
    transport: any HTTPTransport = Planner.defaultTransport,
    credentialStore: any SIWCCredentialStore,
    pendingRegistrationStore: (any SIWCPendingRegistrationStore)? = nil,
    discovery: SIWCDiscovery? = nil,
    signatureVerifier: (any IDTokenSignatureVerifier)? = nil,
    revocationRetryDelays: [Duration] = [.milliseconds(200), .milliseconds(500)]
  ) {
    self.transport = transport
    self.credentialStore = credentialStore
    self.pendingRegistrationStore = pendingRegistrationStore
    self.discovery = discovery
    self.signatureVerifier = signatureVerifier ?? JWKSIDTokenSignatureVerifier(transport: transport)
    self.revocationRetryDelays = revocationRetryDelays
  }

  public func setDiscovery(_ discovery: SIWCDiscovery) throws {
    self.discovery = try discovery.validated()
  }

  public func pendingRegistration(for hostID: String) -> SIWCPendingRegistration? {
    pendingRegistrationStore?.loadPendingRegistration(hostID: hostID)
  }

  public func clearPendingRegistration(for hostID: String, clientID: String? = nil) {
    pendingRegistrationStore?.clearPendingRegistration(hostID: hostID, clientID: clientID)
  }

  private func resolveDiscovery() async throws -> SIWCDiscovery {
    if let discovery { return try discovery.validated() }
    let fetched = try await SIWCDiscovery.fetch(transport: transport)
    discovery = fetched
    return fetched
  }

  /// Validates the callback strictly, persists any newly issued dynamic registration before exchanging,
  /// and completes token + ID-token verification. Invalid callbacks never send a token request.
  public func completeSignIn(
    callbackURL: URL,
    expectedState: String,
    redirectURI: URL,
    codeVerifier: String,
    expectedNonce: String,
    hostID: String,
    expectedProfile: SIWCProfile? = nil,
    pendingClientID: String? = nil,
    now: Date = Date()
  ) async throws -> SIWCProfile {
    let expectedClientID = expectedProfile?.clientID ?? pendingClientID
    let callback = try SIWCOAuthFlow.parseCallback(
      url: callbackURL,
      expectedState: expectedState,
      expectedRedirectURI: redirectURI,
      expectedClientID: expectedClientID
    )
    return try await exchangeAuthorizationCode(
      code: callback.code,
      redirectURI: redirectURI,
      codeVerifier: codeVerifier,
      expectedNonce: expectedNonce,
      hostID: hostID,
      issuedClientID: callback.issuedClientID,
      expectedProfile: expectedProfile,
      now: now
    )
  }

  public func exchangeAuthorizationCode(
    code: String,
    redirectURI: URL,
    codeVerifier: String,
    expectedNonce: String,
    hostID: String,
    issuedClientID: String?,
    expectedProfile: SIWCProfile? = nil,
    now: Date = Date()
  ) async throws -> SIWCProfile {
    let validDiscovery = try await resolveDiscovery()
    guard TrustedEndpointPolicy.isSIWCRedirectURI(redirectURI) else {
      throw SIWCError.invalidRedirectURI
    }
    guard SIWCConfiguration.isValidHostID(hostID) else {
      throw SIWCError.tokenExchangeFailed("Invalid installation host ID.")
    }
    guard SIWCConfiguration.isValidOpaqueValue(code) else {
      throw SIWCError.missingCode
    }
    guard SIWCConfiguration.isValidOpaqueValue(codeVerifier),
      SIWCConfiguration.isValidOpaqueValue(expectedNonce)
    else {
      throw SIWCError.tokenExchangeFailed("Invalid PKCE verifier or nonce.")
    }
    guard let issuedClientID else {
      throw SIWCError.incompleteRegistration(
        "Missing issued client ID; refusing dynamic_agent_client token exchange.")
    }
    guard SIWCConfiguration.isValidIssuedClientID(issuedClientID) else {
      throw SIWCError.invalidClientID(
        "Refusing token exchange with placeholder or invalid client ID.")
    }
    if let expectedProfile {
      guard expectedProfile.clientID == issuedClientID else {
        throw SIWCError.clientIDMismatch
      }
      guard expectedProfile.hostID == hostID else {
        throw SIWCError.identityMismatch
      }
    }
    let expectedGenerationAtStart: UInt64? = expectedProfile.map { expected in
      let current = generations[expected.id, default: 0]
      generations[expected.id] = current
      return current
    }

    // Persist newly issued registration before contacting the token endpoint so retries reuse it.
    if expectedProfile == nil, let pendingRegistrationStore {
      let pending = SIWCPendingRegistration(
        clientID: issuedClientID,
        hostID: hostID,
        targetProfileID: nil,
        createdAt: now
      )
      guard pendingRegistrationStore.savePendingRegistration(pending) else {
        throw SIWCError.tokenExchangeFailed(
          "Could not persist issued client registration before token exchange.")
      }
    }

    var req = URLRequest(url: validDiscovery.token_endpoint, timeoutInterval: 20)
    req.httpMethod = "POST"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    req.httpBody = SIWCOAuthFlow.formEncoded([
      ("grant_type", "authorization_code"),
      ("code", code),
      ("redirect_uri", redirectURI.absoluteString),
      ("client_id", issuedClientID),
      ("code_verifier", codeVerifier),
      ("resource", SIWCConfiguration.resource),
    ])

    let (data, http) = try await transport.data(for: req)
    try Task.checkCancellation()
    let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
    guard http.statusCode == 200, let decoded else {
      throw Self.mapTokenError(
        statusCode: http.statusCode,
        error: decoded?.error,
        description: decoded?.error_description,
        data: data,
        secrets: [code, codeVerifier],
        isRefresh: false
      )
    }

    guard let accessToken = decoded.access_token,
      SIWCConfiguration.isValidOpaqueValue(accessToken)
    else {
      throw SIWCError.tokenExchangeFailed("Token response was missing a valid access_token.")
    }
    guard let tokenType = decoded.token_type, tokenType.lowercased() == "bearer" else {
      throw SIWCError.tokenExchangeFailed("Token response must use Bearer token_type.")
    }
    guard let expiresIn = decoded.expires_in, expiresIn > 0 else {
      throw SIWCError.tokenExchangeFailed("Token response was missing a positive expires_in.")
    }

    if let responseClientID = decoded.client_id {
      guard SIWCConfiguration.isValidIssuedClientID(responseClientID) else {
        throw SIWCError.invalidClientID("Token response contained an invalid client_id.")
      }
      guard responseClientID == issuedClientID else {
        throw SIWCError.clientIDMismatch
      }
    }

    let grantedScopes = SIWCOAuthFlow.parseScopes(decoded.scope)
    guard !grantedScopes.isEmpty else {
      throw SIWCError.missingRequiredScopes(SIWCConfiguration.mandatoryPlanScopes)
    }
    let grantedSet = Set(grantedScopes)
    if let refreshToken = decoded.refresh_token {
      guard SIWCConfiguration.isValidOpaqueValue(refreshToken) else {
        throw SIWCError.tokenExchangeFailed("Token response contained an invalid refresh_token.")
      }
    } else if grantedSet.contains("offline_access") {
      throw SIWCError.tokenExchangeFailed(
        "Token response omitted refresh_token despite offline_access grant.")
    }

    guard let idToken = decoded.id_token, SIWCConfiguration.isValidOpaqueValue(idToken) else {
      throw SIWCError.invalidIDToken("Missing id_token in token response.")
    }
    let claims = try await IDTokenVerifier.parseAndValidate(
      idToken,
      expectedIssuer: validDiscovery.issuer,
      expectedAudience: issuedClientID,
      expectedNonce: expectedNonce,
      jwksURL: validDiscovery.jwks_uri,
      signatureVerifier: signatureVerifier,
      now: now
    )

    if let expectedProfile {
      guard expectedProfile.matchesIdentity(
        issuer: claims.issuer,
        clientID: issuedClientID,
        subject: claims.subject,
        chatGPTAccountID: claims.chatGPTAccountID
      ) else {
        throw SIWCError.identityMismatch
      }
    }

    guard grantedSet.contains("openid") else {
      throw SIWCError.missingRequiredScopes(["openid"])
    }

    let profileID =
      expectedProfile?.id
      ?? SIWCProfile.makeProfileID(
        issuer: claims.issuer, clientID: issuedClientID, subject: claims.subject)
    let profile = SIWCProfile(
      id: profileID,
      issuer: claims.issuer,
      subject: claims.subject,
      clientID: issuedClientID,
      hostID: hostID,
      displayName: claims.displayName,
      email: claims.email ?? expectedProfile?.email,
      chatGPTAccountID: claims.chatGPTAccountID ?? expectedProfile?.chatGPTAccountID,
      planType: claims.chatGPTPlanType ?? expectedProfile?.planType,
      grantedScopes: grantedScopes,
      isSignedIn: true,
      connectedAt: now
    )
    let bundle = SIWCTokenBundle(
      accessToken: accessToken,
      refreshToken: decoded.refresh_token,
      idToken: idToken,
      expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
      scope: grantedScopes.joined(separator: " "),
      tokenType: "Bearer",
      earliestRefreshAt: decoded.earliest_refresh_at?.value
    )
    if let expectedProfile, let expectedGenerationAtStart,
      generations[expectedProfile.id, default: 0] != expectedGenerationAtStart
    {
      throw SIWCError.disconnected
    }
    try Task.checkCancellation()
    guard credentialStore.saveTokens(bundle, profileID: profile.id) else {
      throw SIWCError.tokenExchangeFailed("Could not save credentials in Keychain.")
    }
    if Task.isCancelled {
      // Never publish a canceled first-time sign-in whose profile mapping was not written.
      // Existing profiles retain their mapping; roll back only an unmapped new credential set.
      _ = invalidateTokenState(profileID: profile.id)
      cachedAccessTokens.removeValue(forKey: profile.id)
      if expectedProfile == nil {
        credentialStore.removeTokens(profileID: profile.id)
      }
      throw CancellationError()
    }
    if expectedProfile == nil {
      pendingRegistrationStore?.clearPendingRegistration(hostID: hostID, clientID: issuedClientID)
    }
    _ = invalidateTokenState(profileID: profile.id)
    if profile.isSignedIn, profile.planUsageEnabled,
      SIWCOAuthFlow.missingScopes(from: profile.grantedScopes.joined(separator: " ")).isEmpty
    {
      cachedAccessTokens[profile.id] = CachedAccessToken(
        accessToken: bundle.accessToken,
        expiresAt: bundle.expiresAt,
        earliestRefreshAt: bundle.earliestRefreshAt,
        binding: AccountBinding(profile)
      )
    }
    return profile
  }

  public func idTokenHint(for profileID: String) -> String? {
    credentialStore.loadTokens(profileID: profileID)?.idToken
  }

  /// Drops the cached access token for one profile and fences any in-flight token work.
  /// Call after logout, re-login, account changes, or direct credential-store edits.
  public func invalidateCachedAccessToken(for profileID: String) {
    _ = invalidateTokenState(profileID: profileID)
  }

  public func invalidateCachedAccessToken(for profile: SIWCProfile) {
    invalidateCachedAccessToken(for: profile.id)
  }

  /// Compatibility alias for integration callers that name the cached value an access token.
  public func invalidateAccessToken(for profileID: String) {
    invalidateCachedAccessToken(for: profileID)
  }

  public func invalidateAccessToken(for profile: SIWCProfile) {
    invalidateCachedAccessToken(for: profile.id)
  }

  /// Drops every cached access token and fences all in-flight token work.
  public func invalidateAllCachedAccessTokens() {
    let ids = Set(cachedAccessTokens.keys)
      .union(inFlightAccessTokens.keys)
      .union(generations.keys)
    for id in ids {
      _ = invalidateTokenState(profileID: id)
    }
    cachedAccessTokens.removeAll()
    for inFlight in inFlightAccessTokens.values {
      inFlight.task.cancel()
    }
    inFlightAccessTokens.removeAll()
  }

  public func invalidateAllAccessTokens() {
    invalidateAllCachedAccessTokens()
  }

  /// Returns a valid access token for plan-usage requests, serializing concurrent refreshes per profile.
  /// Valid tokens are served from a non-secret in-memory cache without touching Keychain again.
  public func validAccessToken(
    for profile: SIWCProfile,
    now: Date = Date(),
    refreshLeeway: TimeInterval = 60
  ) async throws -> String {
    try validateProfileForTokenUse(profile)
    let binding = AccountBinding(profile)

    if let cached = cachedAccessTokens[profile.id] {
      if cached.binding == binding {
        if cached.isUsable(now: now, refreshLeeway: refreshLeeway) {
          return cached.accessToken
        }
      } else {
        _ = invalidateTokenState(profileID: profile.id)
      }
    }

    if let inFlight = inFlightAccessTokens[profile.id] {
      if inFlight.generation == generations[profile.id, default: 0],
        inFlight.binding == binding
      {
        let resolved = try await awaitInFlight(
          inFlight, profileID: profile.id, binding: binding)
        return resolved.accessToken
      }
      _ = invalidateTokenState(profileID: profile.id)
    }

    let generation = generations[profile.id, default: 0]
    guard let stored = credentialStore.loadTokens(profileID: profile.id) else {
      cachedAccessTokens.removeValue(forKey: profile.id)
      throw SIWCError.disconnected
    }
    let missingStored = SIWCOAuthFlow.missingScopes(from: stored.scope)
    guard missingStored.isEmpty else {
      cachedAccessTokens.removeValue(forKey: profile.id)
      throw SIWCError.missingRequiredScopes(missingStored)
    }
    if stored.expiresAt.timeIntervalSince(now) > refreshLeeway {
      cachedAccessTokens[profile.id] = CachedAccessToken(
        accessToken: stored.accessToken,
        expiresAt: stored.expiresAt,
        earliestRefreshAt: stored.earliestRefreshAt,
        binding: binding
      )
      return stored.accessToken
    }
    if let earliest = stored.earliestRefreshAt, earliest > now, stored.expiresAt > now {
      cachedAccessTokens[profile.id] = CachedAccessToken(
        accessToken: stored.accessToken,
        expiresAt: stored.expiresAt,
        earliestRefreshAt: earliest,
        binding: binding
      )
      return stored.accessToken
    }

    cachedAccessTokens.removeValue(forKey: profile.id)
    let refreshed = try await refresh(
      profile: profile,
      binding: binding,
      existing: stored,
      now: now,
      expectedGeneration: generation
    )
    return refreshed.accessToken
  }

  private func validateProfileForTokenUse(_ profile: SIWCProfile) throws {
    guard profile.isSignedIn else {
      throw SIWCError.reauthorizationRequired("Account is signed out.")
    }
    guard profile.planUsageEnabled else {
      throw SIWCError.missingRequiredScopes(SIWCConfiguration.mandatoryPlanScopes)
    }
    let missingProfileScopes = SIWCOAuthFlow.missingScopes(
      from: profile.grantedScopes.joined(separator: " "))
    guard missingProfileScopes.isEmpty else {
      throw SIWCError.missingRequiredScopes(missingProfileScopes)
    }
    guard SIWCConfiguration.isValidIssuedClientID(profile.clientID) else {
      throw SIWCError.invalidClientID("Saved client ID is invalid.")
    }
  }

  @discardableResult
  private func invalidateTokenState(profileID: String) -> UInt64 {
    generations[profileID, default: 0] &+= 1
    cachedAccessTokens.removeValue(forKey: profileID)
    if let inFlight = inFlightAccessTokens.removeValue(forKey: profileID) {
      inFlight.task.cancel()
    }
    return generations[profileID, default: 0]
  }

  private func finishInFlight(profileID: String, id: UInt64) {
    if inFlightAccessTokens[profileID]?.id == id {
      inFlightAccessTokens.removeValue(forKey: profileID)
    }
  }

  private func awaitInFlight(
    _ inFlight: InFlightAccessToken,
    profileID: String,
    binding: AccountBinding
  ) async throws -> CachedAccessToken {
    do {
      let resolved = try await inFlight.task.value
      finishInFlight(profileID: profileID, id: inFlight.id)
      guard generations[profileID, default: 0] == inFlight.generation,
        resolved.binding == binding
      else {
        throw SIWCError.disconnected
      }
      return resolved
    } catch {
      finishInFlight(profileID: profileID, id: inFlight.id)
      throw error
    }
  }

  private func tokenGenerationIsCurrent(
    profileID: String,
    expectedGeneration: UInt64
  ) -> Bool {
    generations[profileID, default: 0] == expectedGeneration && !Task.isCancelled
  }

  private func refresh(
    profile: SIWCProfile,
    binding: AccountBinding,
    existing: SIWCTokenBundle,
    now: Date,
    expectedGeneration: UInt64
  ) async throws -> CachedAccessToken {
    guard SIWCConfiguration.isValidIssuedClientID(profile.clientID) else {
      throw SIWCError.invalidClientID("Saved client ID is invalid.")
    }
    guard let refreshToken = existing.refreshToken,
      SIWCConfiguration.isValidOpaqueValue(refreshToken)
    else {
      throw SIWCError.reauthorizationRequired("No refresh token available.")
    }

    let task = Task<CachedAccessToken, Error> {
      guard self.tokenGenerationIsCurrent(
        profileID: profile.id, expectedGeneration: expectedGeneration)
      else {
        throw SIWCError.disconnected
      }
      let validDiscovery = try await self.resolveDiscovery()
      guard self.tokenGenerationIsCurrent(
        profileID: profile.id, expectedGeneration: expectedGeneration)
      else {
        throw SIWCError.disconnected
      }
      try Task.checkCancellation()
      var req = URLRequest(url: validDiscovery.token_endpoint, timeoutInterval: 20)
      req.httpMethod = "POST"
      req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
      req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      req.setValue("application/json", forHTTPHeaderField: "Accept")
      req.httpBody = SIWCOAuthFlow.formEncoded([
        ("grant_type", "refresh_token"),
        ("refresh_token", refreshToken),
        ("client_id", profile.clientID),
        ("resource", SIWCConfiguration.resource),
      ])
      let (data, http) = try await self.transport.data(for: req)
      try Task.checkCancellation()
      guard self.tokenGenerationIsCurrent(
        profileID: profile.id, expectedGeneration: expectedGeneration)
      else {
        throw SIWCError.disconnected
      }
      let decoded = try? JSONDecoder().decode(TokenResponse.self, from: data)
      guard http.statusCode == 200, let decoded else {
        let mapped = Self.mapTokenError(
          statusCode: http.statusCode,
          error: decoded?.error,
          description: decoded?.error_description,
          data: data,
          secrets: [refreshToken, existing.accessToken, existing.idToken ?? ""],
          isRefresh: true
        )
        if let code = decoded?.error?.lowercased(), Self.terminalRefreshErrorCodes.contains(code) {
          self.removeTokensIfCurrent(
            profileID: profile.id, expectedGeneration: expectedGeneration)
        }
        throw mapped
      }

      guard let accessToken = decoded.access_token,
        SIWCConfiguration.isValidOpaqueValue(accessToken)
      else {
        throw SIWCError.tokenExchangeFailed("Refresh response was missing a valid access_token.")
      }
      guard let tokenType = decoded.token_type, tokenType.lowercased() == "bearer" else {
        throw SIWCError.tokenExchangeFailed("Refresh response must use Bearer token_type.")
      }
      guard let expiresIn = decoded.expires_in, expiresIn > 0 else {
        throw SIWCError.tokenExchangeFailed("Refresh response was missing a positive expires_in.")
      }
      if let responseClientID = decoded.client_id {
        guard SIWCConfiguration.isValidIssuedClientID(responseClientID) else {
          throw SIWCError.invalidClientID("Refresh response contained an invalid client_id.")
        }
        guard responseClientID == profile.clientID else {
          throw SIWCError.clientIDMismatch
        }
      }
      if let newRefresh = decoded.refresh_token {
        guard SIWCConfiguration.isValidOpaqueValue(newRefresh) else {
          throw SIWCError.tokenExchangeFailed("Refresh response contained an invalid refresh_token.")
        }
      }

      let effectiveScope: String
      if let returnedScope = decoded.scope {
        let parsed = SIWCOAuthFlow.parseScopes(returnedScope)
        guard !parsed.isEmpty else {
          throw SIWCError.missingRequiredScopes(SIWCConfiguration.mandatoryPlanScopes)
        }
        effectiveScope = parsed.joined(separator: " ")
      } else {
        let parsed = SIWCOAuthFlow.parseScopes(existing.scope)
        guard !parsed.isEmpty else {
          throw SIWCError.missingRequiredScopes(SIWCConfiguration.mandatoryPlanScopes)
        }
        effectiveScope = parsed.joined(separator: " ")
      }
      let missing = SIWCOAuthFlow.missingScopes(from: effectiveScope)
      guard missing.isEmpty else {
        throw SIWCError.missingRequiredScopes(missing)
      }

      var finalIDToken = existing.idToken
      if let returnedIDToken = decoded.id_token {
        guard SIWCConfiguration.isValidOpaqueValue(returnedIDToken) else {
          throw SIWCError.invalidIDToken("Refresh response contained an invalid id_token.")
        }
        let claims = try await IDTokenVerifier.parseAndValidate(
          returnedIDToken,
          expectedIssuer: validDiscovery.issuer,
          expectedAudience: profile.clientID,
          expectedNonce: nil,
          jwksURL: validDiscovery.jwks_uri,
          signatureVerifier: self.signatureVerifier,
          now: now
        )
        guard profile.matchesIdentity(
          issuer: claims.issuer,
          clientID: profile.clientID,
          subject: claims.subject,
          chatGPTAccountID: claims.chatGPTAccountID
        ) else {
          throw SIWCError.identityMismatch
        }
        finalIDToken = returnedIDToken
      }

      guard self.tokenGenerationIsCurrent(
        profileID: profile.id, expectedGeneration: expectedGeneration)
      else {
        throw SIWCError.disconnected
      }
      let rotated = SIWCTokenBundle(
        accessToken: accessToken,
        refreshToken: decoded.refresh_token ?? existing.refreshToken,
        idToken: finalIDToken,
        expiresAt: now.addingTimeInterval(TimeInterval(expiresIn)),
        scope: effectiveScope,
        tokenType: "Bearer",
        earliestRefreshAt: decoded.earliest_refresh_at?.value
      )
      guard self.saveIfCurrent(
        rotated,
        profileID: profile.id,
        binding: binding,
        expectedGeneration: expectedGeneration)
      else {
        throw SIWCError.disconnected
      }
      return CachedAccessToken(
        accessToken: rotated.accessToken,
        expiresAt: rotated.expiresAt,
        earliestRefreshAt: rotated.earliestRefreshAt,
        binding: binding
      )
    }

    nextInFlightID &+= 1
    let inFlight = InFlightAccessToken(
      id: nextInFlightID,
      generation: expectedGeneration,
      binding: binding,
      task: task
    )
    inFlightAccessTokens[profile.id] = inFlight
    return try await awaitInFlight(
      inFlight, profileID: profile.id, binding: binding)
  }

  private func removeTokensIfCurrent(profileID: String, expectedGeneration: UInt64) {
    guard generations[profileID, default: 0] == expectedGeneration else { return }
    credentialStore.removeTokens(profileID: profileID)
    cachedAccessTokens.removeValue(forKey: profileID)
  }

  private func saveIfCurrent(
    _ bundle: SIWCTokenBundle,
    profileID: String,
    binding: AccountBinding,
    expectedGeneration: UInt64
  ) -> Bool {
    guard generations[profileID, default: 0] == expectedGeneration, !Task.isCancelled else {
      return false
    }
    guard credentialStore.saveTokens(bundle, profileID: profileID) else { return false }
    cachedAccessTokens[profileID] = CachedAccessToken(
      accessToken: bundle.accessToken,
      expiresAt: bundle.expiresAt,
      earliestRefreshAt: bundle.earliestRefreshAt,
      binding: binding
    )
    return true
  }

  /// Non-secret digest of the credential bundle a cleanup operation targets. The digest lets a
  /// later retry prove it is about to remove the same saved session, never newer credentials.
  private static func credentialFingerprint(for bundle: SIWCTokenBundle) -> String {
    let parts = [
      bundle.accessToken,
      bundle.refreshToken ?? "",
      bundle.idToken ?? "",
      bundle.scope ?? "",
    ]
    let encoded = parts.map { "\($0.utf8.count):\($0)" }.joined(separator: "|")
    return PKCE.sha256Hex("openfall-chatgpt-credential-v1|" + encoded)
  }

  /// Performs only the local, cancellable half of sign-out: fences in-flight refreshes, loads the
  /// saved bundle (when needed for revocation), removes local tokens, and clears the cache.
  /// Remote revocation is a separate `revoke(_:)` call so callers observe Keychain cleanup
  /// results before waiting on the network.
  ///
  /// When `expectedCredentialFingerprint` is supplied and the stored bundle no longer matches,
  /// newer credentials are left untouched and `protectedNewerCredentials` is true.
  public func prepareDisconnect(
    profile: SIWCProfile,
    expectedCredentialFingerprint: String? = nil
  ) -> SIWCDisconnectOperation {
    let stored = credentialStore.loadTokens(profileID: profile.id)
    let fingerprint = stored.map(Self.credentialFingerprint(for:))
    if let expectedCredentialFingerprint, let stored,
      fingerprint != expectedCredentialFingerprint
    {
      return SIWCDisconnectOperation(
        refreshToken: nil,
        clientID: profile.clientID,
        credentialFingerprint: fingerprint,
        protectedNewerCredentials: true
      )
    }

    _ = invalidateTokenState(profileID: profile.id)
    credentialStore.removeTokens(profileID: profile.id)
    cachedAccessTokens.removeValue(forKey: profile.id)

    let refreshToken: String?
    if let storedRefresh = stored?.refreshToken,
      SIWCConfiguration.isValidOpaqueValue(storedRefresh),
      SIWCConfiguration.isValidIssuedClientID(profile.clientID)
    {
      refreshToken = storedRefresh
    } else {
      refreshToken = nil
    }
    return SIWCDisconnectOperation(
      refreshToken: refreshToken,
      clientID: profile.clientID,
      credentialFingerprint: fingerprint,
      protectedNewerCredentials: false
    )
  }

  /// Attempts remote revocation for a prepared local disconnect. Never mutates local credentials.
  public func revoke(_ operation: SIWCDisconnectOperation) async -> Bool? {
    guard !operation.protectedNewerCredentials else { return nil }
    guard let refreshToken = operation.refreshToken,
      SIWCConfiguration.isValidOpaqueValue(refreshToken),
      SIWCConfiguration.isValidIssuedClientID(operation.clientID)
    else { return nil }
    guard let validDiscovery = try? await resolveDiscovery(),
      let revocationURL = validDiscovery.revocation_endpoint,
      TrustedEndpointPolicy.isTrustedOpenAIAuthURL(revocationURL)
    else { return false }

    var req = URLRequest(url: revocationURL, timeoutInterval: 15)
    req.httpMethod = "POST"
    req.setValue(ProviderClientIdentity.userAgent, forHTTPHeaderField: "User-Agent")
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.httpBody = SIWCOAuthFlow.formEncoded([
      ("token", refreshToken),
      ("token_type_hint", "refresh_token"),
      ("client_id", operation.clientID),
    ])

    let totalAttempts = 1 + revocationRetryDelays.count
    for attempt in 0..<totalAttempts {
      do {
        let (_, http) = try await transport.data(for: req)
        if (200...299).contains(http.statusCode) { return true }
        guard (500...599).contains(http.statusCode) else { return false }
      } catch {
        // Retry transient network failures while the refresh token is still in hand.
      }
      if attempt < revocationRetryDelays.count {
        try? await Task.sleep(for: revocationRetryDelays[attempt])
      }
    }
    return false
  }

  /// Cancels in-flight refreshes, removes local tokens immediately, and attempts remote revocation
  /// with bounded backoff retries on network failures or 5xx responses.
  public func disconnect(profile: SIWCProfile) async -> Bool? {
    let operation = prepareDisconnect(profile: profile)
    return await revoke(operation)
  }

  private static func mapTokenError(
    statusCode: Int,
    error: String?,
    description: String?,
    data: Data,
    secrets: [String],
    isRefresh: Bool
  ) -> SIWCError {
    let code = (error ?? "").lowercased()
    let rawDetail =
      description ?? SecretRedactor.sanitizedExcerpt(data, maxLength: 160, secrets: secrets)
    let detail = SecretRedactor.redact(rawDetail, secrets: secrets)
    if code == "invalid_scope" {
      return .missingRequiredScopes(SIWCConfiguration.requiredScopes)
    }
    if code == "invalid_client" {
      return .invalidClient(detail.isEmpty ? "Client ID rejected." : detail)
    }
    if code == "access_denied"
      || code == "chatpass_v2_scope_not_authorized"
      || code == "chatpass_v2_invalid_authorization_context"
    {
      return .authorizationDenied(detail.isEmpty ? "Access denied." : detail)
    }
    if code == "subscription_sharing_user_not_eligible" {
      return .unsupportedPlan(detail.isEmpty ? nil : detail)
    }
    if code == "subscription_sharing_usage_limit_exceeded" || statusCode == 429 {
      return .quotaExhausted(detail.isEmpty ? nil : detail)
    }
    if terminalRefreshErrorCodes.contains(code) {
      if !isRefresh,
        code == "invalid_grant",
        detail.lowercased().contains("plan") || detail.lowercased().contains("eligib")
          || detail.lowercased().contains("subscription")
      {
        return .unsupportedPlan(detail)
      }
      return .reauthorizationRequired(detail.isEmpty ? "Session expired or revoked." : detail)
    }
    return .tokenExchangeFailed(
      detail.isEmpty ? "HTTP \(statusCode)." : "HTTP \(statusCode): \(detail)")
  }
}
