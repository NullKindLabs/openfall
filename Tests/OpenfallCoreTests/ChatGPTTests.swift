import Dispatch
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import OpenfallCore

struct FakeSignatureVerifier: IDTokenSignatureVerifier {
  let shouldPass: Bool
  func verify(
    signedData: Data, signature: Data, algorithm: String, keyID: String?, jwksURL: URL?
  ) async throws {
    if !shouldPass {
      throw SIWCError.invalidIDToken("Invalid signature.")
    }
  }
}

actor SignatureGate {
  private var started = false
  private var released = false
  private var startWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

  func markStarted() {
    guard !started else { return }
    started = true
    let waiters = startWaiters
    startWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }

  func waitUntilStarted() async {
    if started { return }
    await withCheckedContinuation { startWaiters.append($0) }
  }

  func waitForRelease() async {
    if released { return }
    await withCheckedContinuation { releaseWaiters.append($0) }
  }

  func release() {
    guard !released else { return }
    released = true
    let waiters = releaseWaiters
    releaseWaiters.removeAll()
    for waiter in waiters { waiter.resume() }
  }
}

final class GatedSignatureVerifier: IDTokenSignatureVerifier, @unchecked Sendable {
  let gate: SignatureGate

  init(gate: SignatureGate) {
    self.gate = gate
  }

  func verify(
    signedData: Data, signature: Data, algorithm: String, keyID: String?, jwksURL: URL?
  ) async throws {
    await gate.markStarted()
    await gate.waitForRelease()
  }
}

/// Captures persistence order relative to outbound token requests.
final class RecordingPendingRegistrationStore: SIWCPendingRegistrationStore, @unchecked Sendable {
  private let lock = NSLock()
  private var byHost: [String: SIWCPendingRegistration] = [:]
  private(set) var events: [String] = []

  func loadPendingRegistration(hostID: String) -> SIWCPendingRegistration? {
    lock.lock()
    defer { lock.unlock() }
    return byHost[hostID]
  }

  @discardableResult
  func savePendingRegistration(_ registration: SIWCPendingRegistration) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    byHost[registration.hostID] = registration
    events.append("save:\(registration.clientID)")
    return true
  }

  func clearPendingRegistration(hostID: String, clientID: String?) {
    lock.lock()
    defer { lock.unlock() }
    if let clientID {
      guard byHost[hostID]?.clientID == clientID else { return }
    }
    byHost.removeValue(forKey: hostID)
    events.append("clear:\(clientID ?? "*")")
  }
}

final class AttemptCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0

  func next() -> Int {
    lock.lock()
    defer { lock.unlock() }
    count += 1
    return count
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
}

final class FailingPendingRegistrationStore: SIWCPendingRegistrationStore, @unchecked Sendable {
  func loadPendingRegistration(hostID: String) -> SIWCPendingRegistration? { nil }
  @discardableResult func savePendingRegistration(_ registration: SIWCPendingRegistration) -> Bool {
    false
  }
  func clearPendingRegistration(hostID: String, clientID: String?) {}
}

/// Counting credential-store fake to verify Keychain reads/saves are not repeated unnecessarily.
final class CountingSIWCCredentialStore: SIWCCredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private let base = InMemorySIWCCredentialStore()
  private var loads = 0
  private var saves = 0
  private var removes = 0

  var loadCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return loads
  }

  var saveCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return saves
  }

  var removeCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return removes
  }

  func resetCounts() {
    lock.lock()
    defer { lock.unlock() }
    loads = 0
    saves = 0
    removes = 0
  }

  func currentTokens(profileID: String) -> SIWCTokenBundle? {
    base.loadTokens(profileID: profileID)
  }

  func loadTokens(profileID: String) -> SIWCTokenBundle? {
    lock.lock()
    loads += 1
    lock.unlock()
    return base.loadTokens(profileID: profileID)
  }

  @discardableResult
  func saveTokens(_ bundle: SIWCTokenBundle, profileID: String) -> Bool {
    lock.lock()
    saves += 1
    lock.unlock()
    return base.saveTokens(bundle, profileID: profileID)
  }

  func removeTokens(profileID: String) {
    lock.lock()
    removes += 1
    lock.unlock()
    base.removeTokens(profileID: profileID)
  }
}

struct ChatGPTTests {
  private func queryDict(_ url: URL) -> [String: String] {
    Dictionary(
      (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .map { ($0.name, $0.value ?? "") },
      uniquingKeysWith: { first, _ in first }
    )
  }

  private func formDict(_ request: URLRequest) -> [String: String] {
    guard let body = request.httpBody else { return [:] }
    let text = String(decoding: body, as: UTF8.self)
    var result: [String: String] = [:]
    for pair in text.split(separator: "&") {
      let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
      let value = parts.count == 2
        ? (String(parts[1]).removingPercentEncoding ?? String(parts[1]))
        : ""
      result[key] = value
    }
    return result
  }

  func verifiesPKCEAndSHA256Vectors() {
    let emptyHex = PKCE.sha256(Data()).map { String(format: "%02x", $0) }.joined()
    expect(emptyHex == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    let abcHex = PKCE.sha256(Data("abc".utf8)).map { String(format: "%02x", $0) }.joined()
    expect(abcHex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let challenge = PKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
    expect(challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    expect(PKCE.constantTimeEqual("abc123", "abc123"))
    expect(!PKCE.constantTimeEqual("abc123", "abc124"))
    expect(PKCE.base64URLDecode("abc+def") == nil)
    expect(PKCE.base64URLDecode("abc=") == nil)
  }

  func buildsWindwakeAuthorizationURLsAndValidatesStrictCallbacks() throws {
    let pkce = PKCE.Pair(verifier: "verifier", challenge: "challenge")
    let redirect = ProviderFixtures.testRedirectURI
    let hostID = ProviderFixtures.testHostID

    expect(SIWCConfiguration.agentNameHint == "Windwake")
    expect(ProviderClientIdentity.userAgent == "Windwake/0.2")

    // First-time dynamic registration uses Windwake agent_name_hint and omits hints.
    let freshURL = try SIWCOAuthFlow.buildAuthorizationURL(
      discovery: ProviderFixtures.validSIWCDiscovery,
      pkce: pkce,
      state: "st-1",
      nonce: "n-1",
      redirectURI: redirect,
      hostID: hostID
    )
    let freshItems = queryDict(freshURL)
    expect(freshItems["client_id"] == "dynamic_agent_client")
    expect(freshItems["agent_name_hint"] == "Windwake")
    expect(freshItems["ext_agent_host_id"] == hostID)
    expect(freshItems["code_challenge_method"] == "S256")
    expect(freshItems["resource"] == "https://api.openai.com/v1")
    expect(freshItems["scope"]?.contains("chatgpt.tokens.use.direct") == true)
    expect(freshItems["scope"]?.contains("resource.invoke") == true)
    expect(freshItems["scope"]?.contains("offline_access") == true)
    expect(freshItems["id_token_hint"] == nil)
    expect(freshItems["login_hint"] == nil)
    expect(freshItems["prompt"] == nil)

    // Reauthorization reuses issued client_id, omits agent_name_hint, sends encoded hints.
    let reauthURL = try SIWCOAuthFlow.buildAuthorizationURL(
      discovery: ProviderFixtures.validSIWCDiscovery,
      pkce: pkce,
      state: "st-2",
      nonce: "n-2",
      redirectURI: redirect,
      hostID: hostID,
      issuedClientID: "oaiapp_issued_123",
      idTokenHint: "hint-jwt",
      loginHint: "user@example.com",
      promptConsent: true
    )
    let reauthItems = queryDict(reauthURL)
    expect(reauthItems["client_id"] == "oaiapp_issued_123")
    expect(reauthItems["agent_name_hint"] == nil)
    expect(reauthItems["id_token_hint"] == "hint-jwt")
    expect(reauthItems["login_hint"] == "user@example.com")
    expect(
      URLComponents(url: reauthURL, resolvingAgainstBaseURL: false)?.percentEncodedQuery?.contains(
        "login_hint=user%40example.com") == true)
    expect(reauthItems["prompt"] == "consent")

    // Rejects placeholder issuedClientID, bad hostID, non-127.0.0.1 / wrong-path redirects.
    for badClientID in ["", "dynamic_agent_client", "<ISSUED_CLIENT_ID>", "null", "bad id"] {
      expect(throws: SIWCError.self) {
        _ = try SIWCOAuthFlow.buildAuthorizationURL(
          discovery: ProviderFixtures.validSIWCDiscovery,
          pkce: pkce, state: "st", nonce: "n", redirectURI: redirect,
          hostID: hostID, issuedClientID: badClientID)
      }
    }
    for badHostID in ["", "user@example.com", "urn:uuid:not-a-uuid", "plain-host"] {
      expect(throws: SIWCError.self) {
        _ = try SIWCOAuthFlow.buildAuthorizationURL(
          discovery: ProviderFixtures.validSIWCDiscovery,
          pkce: pkce, state: "st", nonce: "n", redirectURI: redirect, hostID: badHostID)
      }
    }
    for badRedirect in [
      "https://evil.example/auth/callback",
      "http://localhost:49152/auth/callback",
      "http://[::1]:49152/auth/callback",
      "http://127.0.0.1:49152/callback",
      "http://127.0.0.1/auth/callback",
    ] {
      expect(throws: SIWCError.self) {
        _ = try SIWCOAuthFlow.buildAuthorizationURL(
          discovery: ProviderFixtures.validSIWCDiscovery,
          pkce: pkce, state: "st", nonce: "n",
          redirectURI: URL(string: badRedirect)!, hostID: hostID)
      }
    }

    // Valid first-registration callback decodes '+' in scope and keeps issued client ID.
    let okFirst = try SIWCOAuthFlow.parseCallback(
      url: URL(
        string:
          "http://127.0.0.1:49152/auth/callback?code=authcode&scope=openid+profile+email+offline_access+resource.invoke+chatgpt.tokens.use.direct&state=expected&client_id=oaiapp_issued_99"
      )!,
      expectedState: "expected",
      expectedRedirectURI: redirect,
      expectedClientID: nil
    )
    expect(okFirst.code == "authcode")
    expect(okFirst.issuedClientID == "oaiapp_issued_99")
    expect(
      okFirst.scope
        == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct")

    // Reauth callback omitting client_id retains saved client ID; matching client_id also succeeds.
    let okOmitted = try SIWCOAuthFlow.parseCallback(
      url: URL(string: "http://127.0.0.1:49152/auth/callback?code=authcode&state=expected")!,
      expectedState: "expected",
      expectedRedirectURI: redirect,
      expectedClientID: "oaiapp_saved_1"
    )
    expect(okOmitted.issuedClientID == "oaiapp_saved_1")

    let okMatched = try SIWCOAuthFlow.parseCallback(
      url: URL(
        string:
          "http://127.0.0.1:49152/auth/callback?code=authcode&state=expected&client_id=oaiapp_saved_1"
      )!,
      expectedState: "expected",
      expectedRedirectURI: redirect,
      expectedClientID: "oaiapp_saved_1"
    )
    expect(okMatched.issuedClientID == "oaiapp_saved_1")

    // Fail closed when scopes are missing or empty.
    expect(!SIWCOAuthFlow.missingScopes(from: nil).isEmpty)
    expect(!SIWCOAuthFlow.missingScopes(from: "   ").isEmpty)
    expect(
      SIWCOAuthFlow.missingScopes(from: SIWCConfiguration.requiredScopes.joined(separator: " "))
        .isEmpty)

    // Denied scope rejected.
    do {
      _ = try SIWCOAuthFlow.parseCallback(
        url: URL(
          string: "http://127.0.0.1:49152/auth/callback?error=invalid_scope&state=expected")!,
        expectedState: "expected",
        expectedRedirectURI: redirect,
        expectedClientID: nil)
      fatalError("Expected missingRequiredScopes")
    } catch let error as SIWCError {
      if case .missingRequiredScopes = error { } else { fatalError("Unexpected: \(error)") }
    }

    // error + wrong state fails on state validation first.
    do {
      _ = try SIWCOAuthFlow.parseCallback(
        url: URL(
          string: "http://127.0.0.1:49152/auth/callback?error=access_denied&state=wrong")!,
        expectedState: "expected",
        expectedRedirectURI: redirect,
        expectedClientID: nil)
      fatalError("Expected invalidState")
    } catch let error as SIWCError {
      expect(error == .invalidState)
    }

    // Negative cases: missing ID, placeholders, duplicates, mismatch, wrong URI, empty error, encoded dup key.
    let badFirstCallbacks: [String] = [
      "http://127.0.0.1:49152/auth/callback?code=c1&state=wrong&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=dynamic_agent_client",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=DYNAMIC_AGENT_CLIENT",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=%3CISSUED_CLIENT_ID%3E",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=placeholder",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&client_id=oaiapp_2",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&client%5Fid=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&code=c2&state=expected&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&state=other&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&error=",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&error=access_denied",
      "http://127.0.0.1:49152/auth/callback?state=expected&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1#frag",
      "http://127.0.0.1:49153/auth/callback?code=c1&state=expected&client_id=oaiapp_1",
      "http://localhost:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1",
      "http://127.0.0.1:49152/callback?code=c1&state=expected&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&foo=1&foo=2",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&",
    ]
    for raw in badFirstCallbacks {
      expect(throws: SIWCError.self) {
        _ = try SIWCOAuthFlow.parseCallback(
          url: URL(string: raw)!,
          expectedState: "expected",
          expectedRedirectURI: redirect,
          expectedClientID: nil)
      }
    }

    // Reauth rejects mismatched, empty, and placeholder client IDs.
    do {
      _ = try SIWCOAuthFlow.parseCallback(
        url: URL(
          string:
            "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_other")!,
        expectedState: "expected",
        expectedRedirectURI: redirect,
        expectedClientID: "oaiapp_saved_1")
      fatalError("Expected clientIDMismatch")
    } catch let error as SIWCError {
      expect(error == .clientIDMismatch)
    }
    for badReauth in [
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=dynamic_agent_client",
    ] {
      expect(throws: SIWCError.self) {
        _ = try SIWCOAuthFlow.parseCallback(
          url: URL(string: badReauth)!,
          expectedState: "expected",
          expectedRedirectURI: redirect,
          expectedClientID: "oaiapp_saved_1")
      }
    }
  }

  func invalidCallbacksMakeZeroTokenRequestsAndPersistBeforeExchange() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let redirect = ProviderFixtures.testRedirectURI
    let hostID = ProviderFixtures.testHostID

    // 1. Invalid callbacks send ZERO token requests and do NOT persist pending registrations.
    let noCallTransport = FakeHTTPTransport(responses: [])
    let noCallPending = RecordingPendingRegistrationStore()
    let noCallStore = InMemorySIWCCredentialStore()
    let noCallManager = SIWCTokenManager(
      transport: noCallTransport,
      credentialStore: noCallStore,
      pendingRegistrationStore: noCallPending,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    let existing = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_existing", subject: "user-1"),
      subject: "user-1",
      clientID: "oaiapp_existing",
      hostID: hostID,
      displayName: "Existing",
      email: "a@example.com",
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    for badURL in [
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=dynamic_agent_client",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_1&client_id=oaiapp_2",
      "http://127.0.0.1:49152/auth/callback?error=access_denied&state=expected&code=c1&client_id=oaiapp_1",
      "http://127.0.0.1:49152/auth/callback?code=c1&state=wrong&client_id=oaiapp_1",
    ] {
      do {
        _ = try await noCallManager.completeSignIn(
          callbackURL: URL(string: badURL)!,
          expectedState: "expected",
          redirectURI: redirect,
          codeVerifier: "verifier-1",
          expectedNonce: "nonce-1",
          hostID: hostID,
          expectedProfile: nil,
          now: now
        )
        fatalError("Expected failure for \(badURL)")
      } catch is SIWCError {}
    }
    // Mismatched callback on reauth must NOT override existing registration or send a token request.
    do {
      _ = try await noCallManager.completeSignIn(
        callbackURL: URL(
          string:
            "http://127.0.0.1:49152/auth/callback?code=c1&state=expected&client_id=oaiapp_attacker")!,
        expectedState: "expected",
        redirectURI: redirect,
        codeVerifier: "verifier-1",
        expectedNonce: "nonce-1",
        hostID: hostID,
        expectedProfile: existing,
        now: now
      )
      fatalError("Expected clientIDMismatch")
    } catch let error as SIWCError {
      expect(error == .clientIDMismatch)
    }
    // Direct exchange with nil or dynamic_agent_client must also refuse before HTTP.
    do {
      _ = try await noCallManager.exchangeAuthorizationCode(
        code: "c1", redirectURI: redirect, codeVerifier: "verifier-1",
        expectedNonce: "nonce-1", hostID: hostID, issuedClientID: nil, now: now)
      fatalError("Expected incompleteRegistration")
    } catch let error as SIWCError {
      if case .incompleteRegistration = error { } else { fatalError("Unexpected: \(error)") }
    }
    expect((await noCallTransport.requests).isEmpty)
    expect(noCallPending.loadPendingRegistration(hostID: hostID) == nil)

    // 2. First callback persists issued registration BEFORE the exchange request runs,
    //    keeps it on failed exchange, reuses it on retry without agent_name_hint, and clears it on success.
    let pendingStore = RecordingPendingRegistrationStore()
    let credStore = InMemorySIWCCredentialStore()
    let idToken = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_issued_retry", subject: "user-retry", nonce: "nonce-retry", now: now)
    let okBody = try ProviderFixtures.tokenResponseJSON(
      accessToken: "at_retry_ok", refreshToken: "rt_retry_ok", idToken: idToken,
      clientID: "oaiapp_issued_retry", earliestRefreshAt: now.addingTimeInterval(600).timeIntervalSince1970)
    let retryTransport = FakeHTTPTransport { _, index in
      // At the moment the token endpoint is invoked, the issued registration MUST already be saved!
      expect(pendingStore.loadPendingRegistration(hostID: hostID)?.clientID == "oaiapp_issued_retry")
      if index == 0 {
        return .json(#"{"error":"invalid_grant","error_description":"Code expired"}"#, statusCode: 400)
      }
      return .json(okBody, statusCode: 200)
    }
    let retryManager = SIWCTokenManager(
      transport: retryTransport,
      credentialStore: credStore,
      pendingRegistrationStore: pendingStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await retryManager.completeSignIn(
        callbackURL: URL(
          string:
            "http://127.0.0.1:49152/auth/callback?code=c-first&state=st-1&client_id=oaiapp_issued_retry")!,
        expectedState: "st-1",
        redirectURI: redirect,
        codeVerifier: "verifier-1",
        expectedNonce: "nonce-retry",
        hostID: hostID,
        now: now
      )
      fatalError("Expected reauthorizationRequired on invalid_grant")
    } catch let error as SIWCError {
      if case .reauthorizationRequired = error { } else { fatalError("Unexpected: \(error)") }
    }
    expect(pendingStore.loadPendingRegistration(hostID: hostID)?.clientID == "oaiapp_issued_retry")

    // Retry authorization URL reuses saved pending client ID and omits agent_name_hint.
    let retryAuthURL = try SIWCOAuthFlow.buildAuthorizationURL(
      discovery: ProviderFixtures.validSIWCDiscovery,
      pkce: PKCE.Pair(verifier: "verifier-2", challenge: "challenge-2"),
      state: "st-2", nonce: "nonce-retry", redirectURI: redirect, hostID: hostID,
      issuedClientID: pendingStore.loadPendingRegistration(hostID: hostID)?.clientID
    )
    let retryAuthItems = queryDict(retryAuthURL)
    expect(retryAuthItems["client_id"] == "oaiapp_issued_retry")
    expect(retryAuthItems["agent_name_hint"] == nil)

    // Retry callback omitting client_id retains pending client ID and clears pending store on success.
    let savedProfile = try await retryManager.completeSignIn(
      callbackURL: URL(string: "http://127.0.0.1:49152/auth/callback?code=c-retry&state=st-2")!,
      expectedState: "st-2",
      redirectURI: redirect,
      codeVerifier: "verifier-2",
      expectedNonce: "nonce-retry",
      hostID: hostID,
      pendingClientID: pendingStore.loadPendingRegistration(hostID: hostID)?.clientID,
      now: now
    )
    expect(savedProfile.clientID == "oaiapp_issued_retry")
    expect(savedProfile.planUsageEnabled)
    expect(pendingStore.loadPendingRegistration(hostID: hostID) == nil)
    expect(pendingStore.events == ["save:oaiapp_issued_retry", "save:oaiapp_issued_retry", "clear:oaiapp_issued_retry"])

    // If persisting the issued registration fails, fail closed with zero token request.
    let failPersistTransport = FakeHTTPTransport(responses: [])
    let failPersistManager = SIWCTokenManager(
      transport: failPersistTransport,
      credentialStore: InMemorySIWCCredentialStore(),
      pendingRegistrationStore: FailingPendingRegistrationStore(),
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await failPersistManager.completeSignIn(
        callbackURL: URL(
          string:
            "http://127.0.0.1:49152/auth/callback?code=c-fail&state=st-3&client_id=oaiapp_not_saved")!,
        expectedState: "st-3",
        redirectURI: redirect,
        codeVerifier: "verifier-3",
        expectedNonce: "nonce-3",
        hostID: hostID,
        now: now
      )
      fatalError("Expected failure when pending registration cannot persist")
    } catch is SIWCError {}
    expect((await failPersistTransport.requests).isEmpty)
    let sent = await retryTransport.requests
    expect(sent.count == 2)
    expect(sent[0].value(forHTTPHeaderField: "User-Agent") == "Windwake/0.2")
    let exchangeForm = formDict(sent[1])
    expect(exchangeForm["grant_type"] == "authorization_code")
    expect(exchangeForm["client_id"] == "oaiapp_issued_retry")
    expect(exchangeForm["code"] == "c-retry")
    expect(exchangeForm["redirect_uri"] == redirect.absoluteString)
    expect(exchangeForm["resource"] == SIWCConfiguration.resource)
    expect(exchangeForm["ext_agent_host_id"] == nil)
  }

  func validatesIDTokenClaimsAndRejectsBadTokens() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let validJWT = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_client_1",
      authorizedParty: "oaiapp_client_1",
      subject: "user-123",
      nonce: "nonce-abc",
      email: "user@example.com",
      emailVerified: true,
      accountID: "acct-456",
      planType: "plus",
      now: now
    )
    let claims = try await IDTokenVerifier.parseAndValidate(
      validJWT,
      expectedAudience: "oaiapp_client_1",
      expectedNonce: "nonce-abc",
      jwksURL: ProviderFixtures.validSIWCDiscovery.jwks_uri,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      now: now
    )
    expect(claims.profileID == "user-123:acct-456")
    expect(claims.chatGPTPlanType == "plus")
    expect(claims.email == "user@example.com")
    expect(claims.emailVerified == true)
    expect(claims.authorizedParty == "oaiapp_client_1")

    // Reject failing signature.
    do {
      _ = try await IDTokenVerifier.parseAndValidate(
        validJWT, expectedAudience: "oaiapp_client_1", expectedNonce: "nonce-abc",
        jwksURL: ProviderFixtures.validSIWCDiscovery.jwks_uri,
        signatureVerifier: FakeSignatureVerifier(shouldPass: false), now: now)
      fatalError("Expected signature rejection")
    } catch is SIWCError {}

    // Reject expired, wrong nonce, wrong issuer, wrong audience, azp mismatch, multi-aud without azp,
    // nbf in future, boolean exp, invalid sid, alg=none, and dynamic_agent_client expected audience.
    let badTokens: [(String, String)] = [
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "sub": "u",
          "nonce": "nonce-abc", "exp": now.addingTimeInterval(-300).timeIntervalSince1970,
          "iat": now.addingTimeInterval(-600).timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "sub": "u",
          "nonce": "wrong-nonce", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://evil.example", "aud": "oaiapp_client_1", "sub": "u",
          "nonce": "nonce-abc", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_other", "sub": "u",
          "nonce": "nonce-abc", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "azp": "oaiapp_other",
          "sub": "u", "nonce": "nonce-abc", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": ["oaiapp_client_1", "oaiapp_second"],
          "sub": "u", "nonce": "nonce-abc", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "sub": "u",
          "nonce": "nonce-abc", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970, "nbf": now.addingTimeInterval(300).timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "sub": "u",
          "nonce": "nonce-abc", "exp": true, "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(payload: [
          "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "sub": "u",
          "nonce": "nonce-abc", "sid": "   ", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
          "iat": now.timeIntervalSince1970,
        ]),
        "oaiapp_client_1"
      ),
      (
        try ProviderFixtures.makeJWT(
          header: ["alg": "none"],
          payload: [
            "iss": "https://auth.openai.com", "aud": "oaiapp_client_1", "sub": "u",
            "nonce": "nonce-abc", "exp": now.addingTimeInterval(3600).timeIntervalSince1970,
            "iat": now.timeIntervalSince1970,
          ]),
        "oaiapp_client_1"
      ),
      (validJWT, "dynamic_agent_client"),
    ]
    for (token, audience) in badTokens {
      do {
        _ = try await IDTokenVerifier.parseAndValidate(
          token, expectedAudience: audience, expectedNonce: "nonce-abc",
          signatureVerifier: FakeSignatureVerifier(shouldPass: true), now: now)
        fatalError("Expected ID token rejection")
      } catch is SIWCError {}
    }
  }

  func validatesTokenResponseIdentityBindingAndAccountSeparation() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let redirect = ProviderFixtures.testRedirectURI
    let hostID = ProviderFixtures.testHostID
    let store = InMemorySIWCCredentialStore()

    // Token responses with bad token_type, non-positive expires_in, empty scope, missing refresh_token
    // under offline_access, or mismatched client_id must all fail closed.
    let validID = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_1", subject: "user-1", nonce: "n-1", now: now)
    let badResponses: [String] = [
      try ProviderFixtures.tokenResponseJSON(idToken: validID, tokenType: "MAC"),
      try ProviderFixtures.tokenResponseJSON(idToken: validID, tokenType: nil),
      try ProviderFixtures.tokenResponseJSON(idToken: validID, expiresIn: 0),
      try ProviderFixtures.tokenResponseJSON(idToken: validID, expiresIn: nil),
      try ProviderFixtures.tokenResponseJSON(idToken: validID, scope: ""),
      try ProviderFixtures.tokenResponseJSON(idToken: validID, scope: nil),
      try ProviderFixtures.tokenResponseJSON(refreshToken: nil, idToken: validID),
      try ProviderFixtures.tokenResponseJSON(idToken: validID, clientID: "oaiapp_wrong"),
    ]
    for body in badResponses {
      let manager = SIWCTokenManager(
        transport: FakeHTTPTransport(responses: [.json(body)]),
        credentialStore: store,
        discovery: ProviderFixtures.validSIWCDiscovery,
        signatureVerifier: FakeSignatureVerifier(shouldPass: true),
        revocationRetryDelays: []
      )
      do {
        _ = try await manager.exchangeAuthorizationCode(
          code: "c", redirectURI: redirect, codeVerifier: "v",
          expectedNonce: "n-1", hostID: hostID, issuedClientID: "oaiapp_1", now: now)
        fatalError("Expected rejection for token response: \(body)")
      } catch is SIWCError {}
    }

    // Two distinct issued client IDs for the SAME subject and email remain completely isolated.
    let id1 = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_ws_one", subject: "same-sub", nonce: "n-ws1",
      email: "same@example.com", accountID: nil, planType: "plus", now: now)
    let id2 = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_ws_two", subject: "same-sub", nonce: "n-ws2",
      email: "same@example.com", accountID: nil, planType: "pro", now: now)
    let multiTransport = FakeHTTPTransport(responses: [
      .json(try ProviderFixtures.tokenResponseJSON(accessToken: "at-1", refreshToken: "rt-1", idToken: id1)),
      .json(try ProviderFixtures.tokenResponseJSON(accessToken: "at-2", refreshToken: "rt-2", idToken: id2)),
    ])
    let multiManager = SIWCTokenManager(
      transport: multiTransport,
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    let p1 = try await multiManager.exchangeAuthorizationCode(
      code: "c1", redirectURI: redirect, codeVerifier: "v1",
      expectedNonce: "n-ws1", hostID: hostID, issuedClientID: "oaiapp_ws_one", now: now)
    let p2 = try await multiManager.exchangeAuthorizationCode(
      code: "c2", redirectURI: redirect, codeVerifier: "v2",
      expectedNonce: "n-ws2", hostID: hostID, issuedClientID: "oaiapp_ws_two", now: now)
    expect(p1.id != p2.id)
    expect(p1.pickerLabel(among: [p1, p2]) != p2.pickerLabel(among: [p1, p2]))
    expect(try await multiManager.validAccessToken(for: p1, now: now) == "at-1")
    expect(try await multiManager.validAccessToken(for: p2, now: now) == "at-2")

    // Reauthorization with mismatched subject fails and preserves existing tokens for p1.
    let wrongSubID = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_ws_one", subject: "attacker-sub", nonce: "n-reauth",
      email: "same@example.com", accountID: nil, now: now)
    let mismatchManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(try ProviderFixtures.tokenResponseJSON(accessToken: "at-attacker", refreshToken: "rt-x", idToken: wrongSubID))
      ]),
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await mismatchManager.exchangeAuthorizationCode(
        code: "c3", redirectURI: redirect, codeVerifier: "v3",
        expectedNonce: "n-reauth", hostID: hostID, issuedClientID: "oaiapp_ws_one",
        expectedProfile: p1, now: now)
      fatalError("Expected identityMismatch")
    } catch let error as SIWCError {
      expect(error == .identityMismatch)
    }
    expect(store.loadTokens(profileID: p1.id)?.accessToken == "at-1")

    // Identity-only sign-in (valid ID token without chatgpt.tokens.use.direct) retains profile
    // with planUsageEnabled == false and blocks inference token access.
    let idOnly = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_id_only", subject: "user-idonly", nonce: "n-idonly", now: now)
    let idOnlyManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(try ProviderFixtures.tokenResponseJSON(
          accessToken: "at-idonly", refreshToken: nil, idToken: idOnly, scope: "openid profile email"))
      ]),
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    let idOnlyProfile = try await idOnlyManager.exchangeAuthorizationCode(
      code: "c-id", redirectURI: redirect, codeVerifier: "v-id",
      expectedNonce: "n-idonly", hostID: hostID, issuedClientID: "oaiapp_id_only", now: now)
    expect(idOnlyProfile.isSignedIn)
    expect(!idOnlyProfile.planUsageEnabled)
    expect(!idOnlyProfile.canUsePlan)
    do {
      _ = try await idOnlyManager.validAccessToken(for: idOnlyProfile, now: now)
      fatalError("Expected missingRequiredScopes for identity-only profile")
    } catch let error as SIWCError {
      if case .missingRequiredScopes = error { } else { fatalError("Unexpected: \(error)") }
    }

    // Legacy profile JSON without new fields still decodes cleanly and preserves identity binding.
    let legacyJSON = """
      {
        "id": "legacy-sub:legacy-acct",
        "clientID": "oaiapp_legacy_1",
        "hostID": "\(hostID)",
        "displayName": "Legacy User",
        "email": "legacy@example.com",
        "planType": "plus",
        "grantedScopes": ["openid","profile","email","offline_access","resource.invoke","chatgpt.tokens.use.direct"],
        "connectedAt": \(now.timeIntervalSinceReferenceDate)
      }
      """
    let legacyProfile = try JSONDecoder().decode(SIWCProfile.self, from: Data(legacyJSON.utf8))
    expect(legacyProfile.issuer == SIWCConfiguration.issuer)
    expect(legacyProfile.subject == "legacy-sub")
    expect(legacyProfile.chatGPTAccountID == "legacy-acct")
    expect(legacyProfile.isSignedIn && legacyProfile.canUsePlan)
    expect(
      legacyProfile.matchesIdentity(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_legacy_1",
        subject: "legacy-sub", chatGPTAccountID: "legacy-acct"))
    expect(
      !legacyProfile.matchesIdentity(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_legacy_1",
        subject: "other-sub", chatGPTAccountID: "legacy-acct"))
  }

  func handlesRefreshContentionRotationRevocationRetryAndDisconnectFence() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let scopeStr = SIWCConfiguration.requiredScopes.joined(separator: " ")
    let store = InMemorySIWCCredentialStore()
    let profileA = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_clientA", subject: "subA"),
      subject: "subA", clientID: "oaiapp_clientA", hostID: ProviderFixtures.testHostID,
      displayName: "Account A", email: "a@example.com", planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes)
    let profileB = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_clientB", subject: "subB"),
      subject: "subB", clientID: "oaiapp_clientB", hostID: ProviderFixtures.testHostID,
      displayName: "Account B", email: "b@example.com", planType: "pro",
      grantedScopes: SIWCConfiguration.requiredScopes)
    store.saveTokens(
      SIWCTokenBundle(
        accessToken: "expired-a", refreshToken: "refresh-a-1", idToken: "id-a",
        expiresAt: now.addingTimeInterval(-10), scope: scopeStr),
      profileID: profileA.id)
    store.saveTokens(
      SIWCTokenBundle(
        accessToken: "valid-b", refreshToken: "refresh-b-1", idToken: "id-b",
        expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
      profileID: profileB.id)

    let rotatedIDToken = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_clientA", subject: "subA", nonce: nil, accountID: nil, now: now)
    let refreshJSON = try ProviderFixtures.tokenResponseJSON(
      accessToken: "fresh-a-2", refreshToken: "refresh-a-2", idToken: rotatedIDToken,
      scope: scopeStr)
    let revokeAttempts = AttemptCounter()
    let transport = FakeHTTPTransport { req, _ in
      if req.url?.path.contains("revoke") == true {
        let attempt = revokeAttempts.next()
        // First revoke returns 503; retry succeeds with empty 200.
        return attempt == 1 ? .json("", statusCode: 503) : .json("", statusCode: 200)
      }
      return .json(refreshJSON, delay: .milliseconds(60))
    }
    let manager = SIWCTokenManager(
      transport: transport,
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: [.milliseconds(5)]
    )

    // Two concurrent requests on expired profile A trigger ONE single-flight refresh.
    async let t1 = manager.validAccessToken(for: profileA, now: now)
    async let t2 = manager.validAccessToken(for: profileA, now: now)
    let (token1, token2) = try await (t1, t2)
    expect(token1 == "fresh-a-2" && token2 == "fresh-a-2")
    let afterRefresh = await transport.requests
    expect(afterRefresh.count == 1)
    let refreshForm = formDict(afterRefresh[0])
    expect(refreshForm["grant_type"] == "refresh_token")
    expect(refreshForm["client_id"] == "oaiapp_clientA")
    expect(refreshForm["scope"] == nil)
    expect(refreshForm["ext_agent_host_id"] == nil)
    expect(store.loadTokens(profileID: profileA.id)?.refreshToken == "refresh-a-2")
    // Account B stays isolated.
    expect(try await manager.validAccessToken(for: profileB, now: now) == "valid-b")

    // Sign-out retries 503 revocation, wipes local tokens, and preserves client mapping in signedOutCopy().
    let revoked = await manager.disconnect(profile: profileA)
    expect(revoked == true)
    expect(revokeAttempts.value == 2)
    expect(store.loadTokens(profileID: profileA.id) == nil)
    expect(store.loadTokens(profileID: profileB.id)?.accessToken == "valid-b")
    let signedOutA = profileA.signedOutCopy()
    expect(!signedOutA.isSignedIn && !signedOutA.canUsePlan && signedOutA.clientID == profileA.clientID)

    // Refresh returning an id_token for a different subject fails closed without replacing tokens.
    let badRefreshStore = InMemorySIWCCredentialStore()
    badRefreshStore.saveTokens(
      SIWCTokenBundle(
        accessToken: "keep-me", refreshToken: "rt-keep", idToken: "id-keep",
        expiresAt: now.addingTimeInterval(-10), scope: scopeStr),
      profileID: profileA.id)
    let wrongRefreshID = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_clientA", subject: "wrong-sub", nonce: nil, accountID: nil, now: now)
    let badRefreshManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(try ProviderFixtures.tokenResponseJSON(
          accessToken: "evil-token", refreshToken: "evil-rt", idToken: wrongRefreshID, scope: scopeStr))
      ]),
      credentialStore: badRefreshStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await badRefreshManager.validAccessToken(for: profileA, now: now)
      fatalError("Expected identityMismatch on refresh")
    } catch let error as SIWCError {
      expect(error == .identityMismatch)
    }
    expect(badRefreshStore.loadTokens(profileID: profileA.id)?.accessToken == "keep-me")

    // Unexpired token respects earliest_refresh_at inside refreshLeeway and stays cached,
    // even if a later Keychain read would fail or the underlying store is unavailable.
    let earliestStore = CountingSIWCCredentialStore()
    earliestStore.saveTokens(
      SIWCTokenBundle(
        accessToken: "still-valid", refreshToken: "rt-early", idToken: nil,
        expiresAt: now.addingTimeInterval(30), scope: scopeStr,
        tokenType: "Bearer", earliestRefreshAt: now.addingTimeInterval(15)),
      profileID: profileB.id)
    earliestStore.resetCounts()
    let earliestTransport = FakeHTTPTransport(responses: [.failure(SIWCError.disconnected)])
    let earliestManager = SIWCTokenManager(
      transport: earliestTransport,
      credentialStore: earliestStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    for _ in 0..<3 {
      expect(try await earliestManager.validAccessToken(for: profileB, now: now) == "still-valid")
    }
    expect(earliestStore.loadCount == 1)
    expect((await earliestTransport.requests).isEmpty)
    // Cache remains usable during the earliest-refresh window without reading Keychain again,
    // while an explicit invalidation still forces a fresh store read (and fails closed).
    earliestStore.removeTokens(profileID: profileB.id)
    expect(try await earliestManager.validAccessToken(for: profileB, now: now) == "still-valid")
    expect(earliestStore.loadCount == 1)
    await earliestManager.invalidateCachedAccessToken(for: profileB.id)
    do {
      _ = try await earliestManager.validAccessToken(for: profileB, now: now)
      fatalError("Expected disconnected after cache invalidation and store removal")
    } catch let error as SIWCError {
      expect(error == .disconnected)
    }
    expect(earliestStore.loadCount == 2)

    // Terminal refresh error clears tokens; temporary 503 preserves tokens.
    let termStore = InMemorySIWCCredentialStore()
    termStore.saveTokens(
      SIWCTokenBundle(
        accessToken: "exp-a", refreshToken: "rt-temp", idToken: nil,
        expiresAt: now.addingTimeInterval(-10), scope: scopeStr),
      profileID: profileA.id)
    let tempFailManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [.json(#"{"detail":"temporarily unavailable"}"#, statusCode: 503)]),
      credentialStore: termStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await tempFailManager.validAccessToken(for: profileA, now: now)
      fatalError("Expected failure on 503")
    } catch is SIWCError {}
    expect(termStore.loadTokens(profileID: profileA.id) != nil)

    let reusedManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(#"{"error":"refresh_token_reused","error_description":"Refresh token reused"}"#, statusCode: 400)
      ]),
      credentialStore: termStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await reusedManager.validAccessToken(for: profileA, now: now)
      fatalError("Expected reauthorizationRequired")
    } catch let error as SIWCError {
      if case .reauthorizationRequired = error { } else { fatalError("Unexpected: \(error)") }
    }
    expect(termStore.loadTokens(profileID: profileA.id) == nil)

    // Late refresh completion after disconnect must NOT restore deleted tokens.
    let lateStore = InMemorySIWCCredentialStore()
    let profileC = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_clientC", subject: "subC"),
      subject: "subC", clientID: "oaiapp_clientC", hostID: ProviderFixtures.testHostID,
      displayName: "C", email: nil, planType: "plus", grantedScopes: SIWCConfiguration.requiredScopes)
    lateStore.saveTokens(
      SIWCTokenBundle(
        accessToken: "exp-c", refreshToken: "ref-c", idToken: nil,
        expiresAt: now.addingTimeInterval(-10), scope: scopeStr),
      profileID: profileC.id)
    let zombieJSON = try ProviderFixtures.tokenResponseJSON(
      accessToken: "zombie-token", refreshToken: "zombie-ref", scope: scopeStr)
    let slowTransport = FakeHTTPTransport { req, _ in
      if req.url?.path.contains("revoke") == true { return .json("", statusCode: 200) }
      return .json(zombieJSON, delay: .milliseconds(120))
    }
    let lateManager = SIWCTokenManager(
      transport: slowTransport,
      credentialStore: lateStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    let refreshTask = Task { try await lateManager.validAccessToken(for: profileC, now: now) }
    try await Task.sleep(for: .milliseconds(20))
    _ = await lateManager.disconnect(profile: profileC)
    do {
      _ = try await refreshTask.value
      fatalError("Expected disconnected/cancelled error")
    } catch {}
    try await Task.sleep(for: .milliseconds(150))
    expect(lateStore.loadTokens(profileID: profileC.id) == nil)
  }

  func cachesAccessTokensWithCountingStoreAndCoalescesRefreshRotationAndExpiry() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_600)
    let scopeStr = SIWCConfiguration.requiredScopes.joined(separator: " ")
    let profile = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_cacheA", subject: "sub-cacheA"),
      subject: "sub-cacheA",
      clientID: "oaiapp_cacheA",
      hostID: ProviderFixtures.testHostID,
      displayName: "Cache A",
      email: "cache-a@example.com",
      chatGPTAccountID: nil,
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    let store = CountingSIWCCredentialStore()
    expect(
      store.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-cache-1",
          refreshToken: "rt-cache-1",
          idToken: "id-cache-1",
          expiresAt: now.addingTimeInterval(3600),
          scope: scopeStr
        ),
        profileID: profile.id
      )
    )
    store.resetCounts()

    let rotatedIDToken = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_cacheA", subject: "sub-cacheA", nonce: nil, accountID: nil, now: now)
    let refreshOne = try ProviderFixtures.tokenResponseJSON(
      accessToken: "at-cache-2",
      refreshToken: "rt-cache-2",
      idToken: rotatedIDToken,
      scope: scopeStr
    )
    let refreshTwo = try ProviderFixtures.tokenResponseJSON(
      accessToken: "at-cache-3",
      refreshToken: "rt-cache-3",
      scope: scopeStr
    )
    let transport = FakeHTTPTransport(responses: [
      .json(refreshOne, delay: .milliseconds(60)),
      .json(refreshTwo, delay: .milliseconds(60)),
    ])
    let manager = SIWCTokenManager(
      transport: transport,
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )

    // Repeated valid-token calls use the actor cache: one store load, no refreshes.
    for _ in 0..<5 {
      expect(try await manager.validAccessToken(for: profile, now: now) == "at-cache-1")
    }
    expect(store.loadCount == 1)
    expect(store.saveCount == 0)
    expect((await transport.requests).isEmpty)
    expect(
      try await manager.validAccessToken(for: profile, now: now.addingTimeInterval(3500))
        == "at-cache-1")
    expect(store.loadCount == 1)

    // Cached entries still fail closed when the supplied profile is signed out or loses scopes.
    do {
      _ = try await manager.validAccessToken(for: profile.signedOutCopy(), now: now)
      fatalError("Expected reauthorizationRequired for signed-out profile")
    } catch let error as SIWCError {
      expect(error == .reauthorizationRequired("Account is signed out."))
    }
    let missingPlanScope = SIWCProfile(
      id: profile.id,
      issuer: profile.issuer,
      subject: profile.subject,
      clientID: profile.clientID,
      hostID: profile.hostID,
      displayName: profile.displayName,
      email: profile.email,
      planType: profile.planType,
      grantedScopes: ["openid", "profile", "email", "offline_access", "resource.invoke"]
    )
    do {
      _ = try await manager.validAccessToken(for: missingPlanScope, now: now)
      fatalError("Expected missingRequiredScopes for profile without plan usage scope")
    } catch let error as SIWCError {
      expect(error == .missingRequiredScopes(SIWCConfiguration.mandatoryPlanScopes))
    }
    let missingOfflineScope = SIWCProfile(
      id: profile.id,
      issuer: profile.issuer,
      subject: profile.subject,
      clientID: profile.clientID,
      hostID: profile.hostID,
      displayName: profile.displayName,
      email: profile.email,
      planType: profile.planType,
      grantedScopes: ["openid", "resource.invoke", SIWCConfiguration.planUsageScope]
    )
    do {
      _ = try await manager.validAccessToken(for: missingOfflineScope, now: now)
      fatalError("Expected missingRequiredScopes for profile without offline_access")
    } catch let error as SIWCError {
      expect(error == .missingRequiredScopes(["offline_access"]))
    }
    expect(store.loadCount == 1)

    // Concurrent calls inside refresh leeway coalesce into one store load and one refresh.
    let expiryNow = now.addingTimeInterval(3600 - 30)
    let concurrentTokens = try await withThrowingTaskGroup(of: String.self) { group in
      for _ in 0..<6 {
        group.addTask {
          try await manager.validAccessToken(for: profile, now: expiryNow)
        }
      }
      var values: [String] = []
      for try await token in group {
        values.append(token)
      }
      return values
    }
    expect(concurrentTokens.count == 6)
    expect(concurrentTokens.allSatisfy { $0 == "at-cache-2" })
    expect(store.loadCount == 2)
    expect(store.saveCount == 1)
    expect((await transport.requests).count == 1)
    expect(store.currentTokens(profileID: profile.id)?.accessToken == "at-cache-2")
    expect(store.currentTokens(profileID: profile.id)?.refreshToken == "rt-cache-2")
    expect(store.currentTokens(profileID: profile.id)?.idToken == rotatedIDToken)

    // Rotation updates the cache without another store read; expiry/leeway still refreshes.
    expect(try await manager.validAccessToken(for: profile, now: expiryNow) == "at-cache-2")
    expect(store.loadCount == 2)
    let nearSecondExpiry = expiryNow.addingTimeInterval(3600 - 30)
    expect(
      try await manager.validAccessToken(
        for: profile, now: nearSecondExpiry, refreshLeeway: 10) == "at-cache-2")
    expect(store.loadCount == 2)
    expect((await transport.requests).count == 1)
    expect(try await manager.validAccessToken(for: profile, now: nearSecondExpiry) == "at-cache-3")
    expect(store.loadCount == 3)
    expect(store.saveCount == 2)
    expect((await transport.requests).count == 2)
    expect(store.currentTokens(profileID: profile.id)?.accessToken == "at-cache-3")
    expect(store.currentTokens(profileID: profile.id)?.refreshToken == "rt-cache-3")
    expect(try await manager.validAccessToken(for: profile, now: nearSecondExpiry) == "at-cache-3")
    expect(store.loadCount == 3)

    // A different account binding for the same profile ID never receives the cached entry.
    let changedBinding = SIWCProfile(
      id: profile.id,
      issuer: profile.issuer,
      subject: "sub-other",
      clientID: profile.clientID,
      hostID: profile.hostID,
      displayName: "Other",
      email: nil,
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    expect(try await manager.validAccessToken(for: changedBinding, now: nearSecondExpiry) == "at-cache-3")
    expect(store.loadCount == 4)
  }

  func invalidatesCachedTokensForExplicitChangesReloginStaleResultsAndSignOut() async throws {
    let now = Date(timeIntervalSince1970: 1_800_001_000)
    let scopeStr = SIWCConfiguration.requiredScopes.joined(separator: " ")
    let redirect = ProviderFixtures.testRedirectURI
    let hostID = ProviderFixtures.testHostID

    // Explicit invalidation API drops cached tokens and picks up external credential changes.
    let externalProfile = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_external", subject: "sub-external"),
      subject: "sub-external",
      clientID: "oaiapp_external",
      hostID: hostID,
      displayName: "External",
      email: "external@example.com",
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    let externalStore = CountingSIWCCredentialStore()
    expect(
      externalStore.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-live", refreshToken: "rt-live", idToken: nil,
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: externalProfile.id)
    )
    externalStore.resetCounts()
    let externalTransport = FakeHTTPTransport(responses: [])
    let externalManager = SIWCTokenManager(
      transport: externalTransport,
      credentialStore: externalStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    expect(try await externalManager.validAccessToken(for: externalProfile, now: now) == "at-live")
    expect(try await externalManager.validAccessToken(for: externalProfile, now: now) == "at-live")
    expect(externalStore.loadCount == 1)
    expect(
      externalStore.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-external", refreshToken: "rt-external", idToken: nil,
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: externalProfile.id)
    )
    expect(
      try await externalManager.validAccessToken(for: externalProfile, now: now) == "at-live")
    expect(externalStore.loadCount == 1)
    await externalManager.invalidateCachedAccessToken(for: externalProfile)
    expect(
      try await externalManager.validAccessToken(for: externalProfile, now: now) == "at-external")
    expect(externalStore.loadCount == 2)
    expect(try await externalManager.validAccessToken(for: externalProfile, now: now) == "at-external")
    expect(externalStore.loadCount == 2)
    expect(
      externalStore.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-all", refreshToken: "rt-all", idToken: nil,
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: externalProfile.id)
    )
    await externalManager.invalidateAllCachedAccessTokens()
    expect(try await externalManager.validAccessToken(for: externalProfile, now: now) == "at-all")
    expect(externalStore.loadCount == 3)

    // Successful re-login invalidates old cached access token and primes the new one.
    let reloginProfile = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_relogin", subject: "sub-relogin"),
      subject: "sub-relogin",
      clientID: "oaiapp_relogin",
      hostID: hostID,
      displayName: "Relogin",
      email: "relogin@example.com",
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    let reloginStore = CountingSIWCCredentialStore()
    expect(
      reloginStore.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-old-session", refreshToken: "rt-old-session", idToken: nil,
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: reloginProfile.id)
    )
    reloginStore.resetCounts()
    let reloginIDToken = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_relogin", subject: "sub-relogin", nonce: "nonce-relogin",
      accountID: nil, now: now)
    let reloginResponse = try ProviderFixtures.tokenResponseJSON(
      accessToken: "at-relogin", refreshToken: "rt-relogin", idToken: reloginIDToken,
      scope: scopeStr)
    let reloginTransport = FakeHTTPTransport { req, _ in
      if req.url?.path.contains("revoke") == true {
        return .json("", statusCode: 200)
      }
      return .json(reloginResponse, statusCode: 200)
    }
    let reloginManager = SIWCTokenManager(
      transport: reloginTransport,
      credentialStore: reloginStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    expect(
      try await reloginManager.validAccessToken(for: reloginProfile, now: now)
        == "at-old-session")
    expect(reloginStore.loadCount == 1)
    let relogged = try await reloginManager.exchangeAuthorizationCode(
      code: "code-relogin",
      redirectURI: redirect,
      codeVerifier: "verifier-relogin",
      expectedNonce: "nonce-relogin",
      hostID: hostID,
      issuedClientID: "oaiapp_relogin",
      expectedProfile: reloginProfile,
      now: now
    )
    expect(relogged.id == reloginProfile.id)
    expect(try await reloginManager.validAccessToken(for: relogged, now: now) == "at-relogin")
    expect(reloginStore.loadCount == 1)
    expect(reloginStore.currentTokens(profileID: reloginProfile.id)?.refreshToken == "rt-relogin")

    // Sign-out clears cached tokens immediately; later calls cannot return the old token.
    let signedOut = await reloginManager.disconnect(profile: relogged)
    expect(signedOut == true)
    expect(reloginStore.currentTokens(profileID: reloginProfile.id) == nil)
    do {
      _ = try await reloginManager.validAccessToken(for: relogged, now: now)
      fatalError("Expected disconnected after sign-out")
    } catch let error as SIWCError {
      expect(error == .disconnected)
    }

    // A stale in-flight refresh cannot write its result into storage or the cache after invalidation.
    let staleProfile = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_stale", subject: "sub-stale"),
      subject: "sub-stale",
      clientID: "oaiapp_stale",
      hostID: hostID,
      displayName: "Stale",
      email: "stale@example.com",
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    let staleStore = CountingSIWCCredentialStore()
    expect(
      staleStore.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-expired", refreshToken: "rt-stale-1", idToken: nil,
          expiresAt: now.addingTimeInterval(-10), scope: scopeStr),
        profileID: staleProfile.id)
    )
    staleStore.resetCounts()
    let staleResponse = try ProviderFixtures.tokenResponseJSON(
      accessToken: "at-stale-result", refreshToken: "rt-stale-2", scope: scopeStr)
    let staleTransport = FakeHTTPTransport(responses: [
      .json(staleResponse, delay: .milliseconds(140))
    ])
    let staleManager = SIWCTokenManager(
      transport: staleTransport,
      credentialStore: staleStore,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    let staleRefresh = Task {
      try await staleManager.validAccessToken(for: staleProfile, now: now)
    }
    for _ in 0..<100 {
      if (await staleTransport.requests).count >= 1 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    expect((await staleTransport.requests).count == 1)
    expect(
      staleStore.saveTokens(
        SIWCTokenBundle(
          accessToken: "at-new-session", refreshToken: "rt-new-session", idToken: nil,
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: staleProfile.id)
    )
    await staleManager.invalidateCachedAccessToken(for: staleProfile.id)
    expect(
      try await staleManager.validAccessToken(for: staleProfile, now: now) == "at-new-session")
    let loadsAfterNewSession = staleStore.loadCount
    do {
      _ = try await staleRefresh.value
      fatalError("Expected invalidated stale refresh to fail")
    } catch {}
    try await Task.sleep(for: .milliseconds(200))
    expect(
      staleStore.currentTokens(profileID: staleProfile.id)?.accessToken == "at-new-session")
    expect(
      staleStore.currentTokens(profileID: staleProfile.id)?.refreshToken == "rt-new-session")
    expect(
      try await staleManager.validAccessToken(for: staleProfile, now: now) == "at-new-session")
    expect(staleStore.loadCount == loadsAfterNewSession)
  }

  func mapsUnsupportedPlanInvalidClientDeniedScopesAndLimits() async throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let redirect = ProviderFixtures.testRedirectURI
    let hostID = ProviderFixtures.testHostID
    let store = InMemorySIWCCredentialStore()

    let planManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(
          #"{"error":"invalid_grant","error_description":"Your ChatGPT plan is not eligible."}"#,
          statusCode: 400)
      ]),
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await planManager.exchangeAuthorizationCode(
        code: "c", redirectURI: redirect, codeVerifier: "v",
        expectedNonce: "n", hostID: hostID, issuedClientID: "oaiapp_1", now: now)
      fatalError("Expected unsupportedPlan")
    } catch let error as SIWCError {
      if case .unsupportedPlan = error { } else { fatalError("Unexpected: \(error)") }
    }

    let invalidClientManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(#"{"error":"invalid_client","error_description":"Unknown client"}"#, statusCode: 400)
      ]),
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await invalidClientManager.exchangeAuthorizationCode(
        code: "c", redirectURI: redirect, codeVerifier: "v",
        expectedNonce: "n", hostID: hostID, issuedClientID: "oaiapp_bad", now: now)
      fatalError("Expected invalidClient")
    } catch let error as SIWCError {
      if case .invalidClient = error { } else { fatalError("Unexpected: \(error)") }
    }

    let missingScopeManager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [
        .json(#"{"access_token":"at","token_type":"Bearer","expires_in":3600,"id_token":"it","scope":""}"#)
      ]),
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )
    do {
      _ = try await missingScopeManager.exchangeAuthorizationCode(
        code: "c", redirectURI: redirect, codeVerifier: "v",
        expectedNonce: "n", hostID: hostID, issuedClientID: "oaiapp_1", now: now)
      fatalError("Expected missingRequiredScopes")
    } catch let error as SIWCError {
      if case .missingRequiredScopes = error { } else { fatalError("Unexpected: \(error)") }
    }
  }

  func responsesRequestOmitsChatCompletionsFieldsAndHandlesSSE() async throws {
    let account = ProviderAccountRef(provider: .chatGPT, accountID: "sub1:acct1", displayLabel: "me")
    let model = ModelDescriptor(
      id: "gpt-6.1-sol",
      displayName: "GPT-6.1 Sol",
      provider: .chatGPT,
      transport: .responses,
      capabilities: ModelCapabilities(isVerified: true)
    )
    let selection = ModelSelection(account: account, model: model)
    let req = try ResponsesRequestBuilder.request(
      instructions: "sys", user: "usr",
      credential: .oauthAccessToken("oat_secret"), selection: selection)
    expect(req.url?.absoluteString == "https://api.openai.com/v1/responses")
    expect(req.value(forHTTPHeaderField: "User-Agent") == "Windwake/0.2")
    let json = try require(
      try JSONSerialization.jsonObject(with: try require(req.httpBody)) as? [String: Any])
    expect(json["model"] as? String == "gpt-6.1-sol")
    expect(json["instructions"] as? String == "sys")
    expect(json["store"] as? Bool == false)
    expect(json["stream"] as? Bool == true)
    expect(json["messages"] == nil && json["max_tokens"] == nil && json["reasoning_effort"] == nil)
    let input = try require(json["input"] as? [[String: String]])
    expect(input.count == 1 && input[0]["role"] == "user" && input[0]["content"] == "usr")

    let okTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.output_text.delta",
        #"data: {"type":"response.output_text.delta","delta":"{\"action\":\"click\","}"#,
        "",
        "event: response.output_text.delta",
        #"data: {"type":"response.output_text.delta","delta":"\"value\":\"Save\"}"}"#,
        "",
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","usage":{"total_tokens":55}}}"#,
        "",
      ])
    ])
    let sample = Context(
      goal: "Save my edits", app: "TextEdit", buttons: ["Cancel", "Save"], history: [])
    let (suggestion, tokens) = try await ProviderInference.suggest(
      sample, credential: .oauthAccessToken("oat_secret"), selection: selection,
      sessionID: UUID(), transport: okTransport)
    expect(suggestion == .single(.click("Save")) && tokens == 55)

    let cutTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.output_text.delta",
        #"data: {"type":"response.output_text.delta","delta":"{\"action\":\"click\",\"value\":\"Save\"}"}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken("oat"),
        selection: selection, transport: cutTransport)
      fatalError("Expected incomplete stream error")
    } catch is Problem {}
    expect((await cutTransport.requests).count == 1)

    let refusalTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.refusal.delta",
        #"data: {"type":"response.refusal.delta","delta":"Cannot comply"}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken("oat"),
        selection: selection, transport: refusalTransport)
      fatalError("Expected refusal error")
    } catch is Problem {}

    let limitTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.failed",
        #"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"App cap hit"}}}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken("oat"),
        selection: selection, transport: limitTransport)
      fatalError("Expected quota error")
    } catch let error as CatalogError {
      expect(error == .quotaExhausted(.chatGPT, "App cap hit"))
    }
  }

  private func splitChunks(_ data: Data, size: Int) -> [Data] {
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

  private func makeChunkStream(_ chunks: [Data]) -> AsyncThrowingStream<Data, Error> {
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

  private func makeChatGPTSelection(modelID: String = "gpt-6.1-terra") -> ModelSelection {
    let account = ProviderAccountRef(provider: .chatGPT, accountID: "sub1:acct1", displayLabel: "me")
    let model = ModelDescriptor(
      id: modelID,
      displayName: modelID,
      provider: .chatGPT,
      transport: .responses,
      capabilities: ModelCapabilities(isVerified: true)
    )
    return ModelSelection(account: account, model: model)
  }

  func decodesSSEBytesAcrossCRLFArbitraryChunksAndUnicode() async throws {
    // 1. Mixed CRLF, LF, bare CR, consecutive blank delimiters, and trailing unterminated line.
    let mixed = Data("a\r\n\r\nb\n\nc\r\rd\r\n\ne\n\rf\r\r\ng".utf8)
    for chunkSize in [1, 2, 3, 5, 7, mixed.count] {
      var decoder = SSELineDecoder()
      var lines: [String] = []
      for chunk in splitChunks(mixed, size: chunkSize) {
        lines.append(contentsOf: try decoder.feed(chunk))
      }
      if let trailing = decoder.finish() {
        lines.append(trailing)
      }
      expect(lines == ["a", "", "b", "", "c", "", "d", "", "e", "", "f", "", "g"])
    }

    // 2. Leading UTF-8 BOM stripped once on line 1 only; preserved on line 2.
    let bomStream = Data([0xEF, 0xBB, 0xBF]) + Data("event: response.completed\r\n".utf8)
      + Data([0xEF, 0xBB, 0xBF]) + Data("second\r\n".utf8)
    var bomDecoder = SSELineDecoder()
    var bomLines: [String] = []
    for byte in bomStream {
      if let line = try bomDecoder.feed(byte) {
        bomLines.append(line)
      }
    }
    expect(bomDecoder.finish() == nil)
    expect(bomLines == ["event: response.completed", "\u{FEFF}second"])

    // BOM-only stream emits no phantom line.
    expect(try SSELineDecoder.lines(from: Data([0xEF, 0xBB, 0xBF])).isEmpty)

    // 3. Literal U+2028, U+2029, U+0085, and multi-byte UTF-8 split mid-codepoint stay intact.
    let emoji = "Saved ✓🚀"
    let unicodeText = "Notes\u{2028}Line2\u{2029}Para\u{0085}NEL \(emoji)"
    let eventJSONData = try JSONSerialization.data(withJSONObject: [
      "type": "response.completed",
      "response": [
        "status": "completed",
        "output_text": unicodeText,
        "usage": ["total_tokens": 77],
      ],
    ])
    let eventJSON = String(decoding: eventJSONData, as: UTF8.self)
    let rawSSE = Data([0xEF, 0xBB, 0xBF]) + Data((
      ": keepalive\r\n"
      + "id: 1\r\n"
      + "retry: 1000\r\n"
      + "event: response.created\r\n"
      + #"data: {"type":"response.created","response":{"id":"r1","status":"in_progress"}}"# + "\r\n\r\n"
      + "event: response.in_progress\r"
      + #"data: {"type":"response.in_progress","response":{"id":"r1","status":"in_progress"}}"# + "\r\r"
      + "event: response.completed\r\n"
      + "data: " + eventJSON + "\r\n\r\n"
      + "data: [DONE]\n\n"
    ).utf8)

    for chunkSize in [1, 2, 3, 7, 19, rawSSE.count] {
      let lineStream = SSELineDecoder.lineStream(from: makeChunkStream(splitChunks(rawSSE, size: chunkSize)))
      var parser = ResponsesSSEParser(secrets: ["oat_secret"], contentType: "text/event-stream; charset=utf-8")
      var completion: ResponsesCompletion?
      for try await line in lineStream {
        if let result = try parser.feed(line: line) {
          completion = result
          break
        }
      }
      let final = try completion ?? parser.finish()
      expect(final.text == unicodeText)
      expect(final.tokens == 77)
    }

    // 4. Max line size cap fails closed.
    var tinyDecoder = SSELineDecoder(maxLineBytes: 8)
    expect(throws: Problem.self) {
      _ = try tinyDecoder.feed(Data("123456789\n".utf8))
    }

    // 5. Pretty-printed single JSON object across multiple data: lines succeeds.
    var prettyParser = ResponsesSSEParser(contentType: "text/event-stream")
    for line in [
      "event: response.completed",
      "data: {",
      #"data:   "type": "response.completed","#,
      #"data:   "response": {"#,
      #"data:     "status": "completed","#,
      #"data:     "output_text": "{\"do\":\"answer\",\"text\":\"Done\"}""#,
      "data:   }",
      "data: }",
      "",
    ] {
      _ = try prettyParser.feed(line: line)
    }
    let pretty = try prettyParser.finish()
    expect(pretty.text == #"{"do":"answer","text":"Done"}"#)
  }

  func failsClosedWithPrivacySafeDiagnosticsForMalformedAndTerminalEvents() async throws {
    let secret = "oat_TOPSECRET_TOKEN_987654"
    let userText = "PRIVATE_USER_TAX_DOCUMENT_MARKER"
    let selection = makeChatGPTSelection()

    // 1. Exact reproduction of Darwin bytes.lines dropping blank SSE delimiters.
    let noDelimiterTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.created",
        #"data: {"type":"response.created","response":{"id":"r1","status":"in_progress"}}"#,
        "event: response.in_progress",
        #"data: {"type":"response.in_progress","response":{"id":"r1","status":"in_progress"}}"#,
        "event: response.output_text.delta",
        #"data: {"type":"response.output_text.delta","delta":"\#(userText) \#(secret)"}"#,
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","output_text":"\#(userText)"}}"#,
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: userText, credential: .oauthAccessToken(secret),
        selection: selection, transport: noDelimiterTransport)
      fatalError("Expected malformed stream error when SSE blank delimiters are missing")
    } catch let error as Problem {
      let msg = error.localizedDescription
      expect(msg.contains("Malformed response stream event"))
      expect(msg.contains("dataLines=4"))
      expect(msg.contains("reason=multiple-json-lines"))
      expect(msg.contains("contentType=text/event-stream"))
      expect(msg.contains("Nothing was executed."))
      expect(!msg.contains(secret))
      expect(!msg.contains(userText))
    }

    // 2. Non-SSE HTML and raw JSON returned on HTTP 200 fail closed without leaking body.
    let htmlTransport = FakeHTTPTransport(responses: [
      .json(
        "<!DOCTYPE html><html><body>Proxy error for \(userText) \(secret)</body></html>",
        statusCode: 200,
        headerFields: ["Content-Type": "text/html; charset=utf-8; secret=\(secret)"])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: userText, credential: .oauthAccessToken(secret),
        selection: selection, transport: htmlTransport)
      fatalError("Expected non-SSE HTML failure")
    } catch let error as Problem {
      let msg = error.localizedDescription
      expect(msg.contains("Response stream ended before completion"))
      expect(msg.contains("nonSSE=1"))
      expect(msg.contains("shape=html"))
      expect(msg.contains("contentType=text/html"))
      expect(!msg.contains(secret))
      expect(!msg.contains(userText))
    }

    let rawJSONTransport = FakeHTTPTransport(responses: [
      .json(
        #"{"error":{"message":"\#(userText) \#(secret)"}}"#,
        statusCode: 200,
        headerFields: ["Content-Type": "application/json"])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: userText, credential: .oauthAccessToken(secret),
        selection: selection, transport: rawJSONTransport)
      fatalError("Expected non-SSE JSON failure")
    } catch let error as Problem {
      let msg = error.localizedDescription
      expect(msg.contains("shape=json"))
      expect(msg.contains("contentType=application/json"))
      expect(!msg.contains(secret))
      expect(!msg.contains(userText))
    }

    // 3. Truncated JSON at EOF, non-object JSON, oversized event, and [DONE] without completion.
    let truncatedTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","output_text":"\#(userText)"#,
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: userText, credential: .oauthAccessToken(secret),
        selection: selection, transport: truncatedTransport)
      fatalError("Expected truncated EOF failure")
    } catch let error as Problem {
      let msg = error.localizedDescription
      expect(msg.contains("reason=truncated-event-at-eof"))
      expect(!msg.contains(userText))
    }

    let arrayEventTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.completed",
        #"data: ["\#(userText)"]"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: userText, credential: .oauthAccessToken(secret),
        selection: selection, transport: arrayEventTransport)
      fatalError("Expected unexpected-json-type failure")
    } catch let error as Problem {
      let msg = error.localizedDescription
      expect(msg.contains("reason=unexpected-json-type"))
      expect(msg.contains("shape=array"))
      expect(!msg.contains(userText))
    }

    var cappedParser = ResponsesSSEParser(secrets: [secret], contentType: "text/event-stream", maxEventBytes: 32)
    do {
      _ = try cappedParser.feed(line: "event: response.output_text.delta")
      _ = try cappedParser.feed(line: "data: " + String(repeating: "x", count: 40))
      fatalError("Expected event-too-large failure")
    } catch let error as Problem {
      expect(error.localizedDescription.contains("reason=event-too-large"))
    }

    let doneOnlyTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.output_text.delta",
        #"data: {"type":"response.output_text.delta","delta":"partial"}"#,
        "",
        "data: [DONE]",
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: selection, transport: doneOnlyTransport)
      fatalError("Expected missing completion error on [DONE]-only stream")
    } catch let error as Problem {
      let msg = error.localizedDescription
      expect(msg.contains("sawDone=yes"))
      expect(msg.contains("hasText=yes"))
      expect(msg.contains("events=1"))
      expect(msg.contains("last=response.output_text.delta"))
    }

    // 4. Error subtype under `event: error`, `response.failed` code-only, `model_not_found`, and `response.incomplete`.
    let subtypeErrorTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: error",
        #"data: {"type":"invalid_request_error","code":"bad_param","message":"Failed with \#(secret)"}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: selection, transport: subtypeErrorTransport)
      fatalError("Expected error event failure")
    } catch let error as Problem {
      expect(error.localizedDescription.contains("<redacted>"))
      expect(!error.localizedDescription.contains(secret))
    }

    let codeOnlyFailedTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.failed",
        #"data: {"type":"response.failed","response":{"error":{"code":"server_error"}}}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: selection, transport: codeOnlyFailedTransport)
      fatalError("Expected server_error failure")
    } catch let error as Problem {
      expect(error.localizedDescription.contains("server_error"))
    }

    let missingModelTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.failed",
        #"data: {"type":"response.failed","response":{"error":{"code":"model_not_found","message":"Gone"}}}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: selection, transport: missingModelTransport)
      fatalError("Expected unavailableModel")
    } catch let error as CatalogError {
      expect(error == .unavailableModel("selected model", .chatGPT))
    }

    let incompleteEventTransport = FakeHTTPTransport(responses: [
      .sse([
        "event: response.incomplete",
        #"data: {"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens \#(secret)"}}}"#,
        "",
      ])
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: selection, transport: incompleteEventTransport)
      fatalError("Expected response.incomplete failure")
    } catch let error as Problem {
      expect(error.localizedDescription.contains("max_output_tokens"))
      expect(!error.localizedDescription.contains(secret))
    }

    // 5. Refusals and non-completed response.completed payloads fail closed.
    let badPayloads: [[String]] = [
      [
        "event: response.refusal.done",
        #"data: {"type":"response.refusal.done","refusal":"\#(userText)"}"#,
        "",
      ],
      [
        "event: response.content_part.added",
        #"data: {"type":"response.content_part.added","part":{"type":"refusal","refusal":"\#(userText)"}}"#,
        "",
      ],
      [
        "event: response.output_item.done",
        #"data: {"type":"response.output_item.done","item":{"type":"message","content":[{"type":"refusal","refusal":"\#(userText)"}]}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"\#(userText)"}]}]}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"incomplete","output_text":"{\"do\":\"wait\"}"}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":null,"output_text":"{\"do\":\"wait\"}"}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","incomplete_details":{"reason":"length"},"output_text":"{\"do\":\"wait\"}"}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","error":{"code":"server_error","message":"failed late"},"output_text":"{\"do\":\"wait\"}"}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"message","status":"incomplete","content":[{"type":"output_text","text":"{\"do\":\"wait\"}"}]}]}}"#,
        "",
      ],
      [
        "event: response.completed",
        #"data: {"type":"response.completed","response":{"status":"completed","output_text":"   "}}"#,
        "",
      ],
    ]
    for lines in badPayloads {
      let transport = FakeHTTPTransport(responses: [.sse(lines)])
      do {
        _ = try await ResponsesClient.complete(
          instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
          selection: selection, transport: transport)
        fatalError("Expected fail-closed rejection for payload: \(lines)")
      } catch let error as Problem {
        expect(error.localizedDescription.contains("Nothing was executed."))
        expect(!error.localizedDescription.contains(userText))
        expect(!error.localizedDescription.contains(secret))
      }
    }

    // 6. Distinct multi-part output_text.done concatenated; duplicate (output_index, content_index) deduplicated.
    var partsParser = ResponsesSSEParser(contentType: "text/event-stream")
    for line in [
      "event: response.output_text.done",
      #"data: {"type":"response.output_text.done","output_index":0,"content_index":0,"text":"{\"do\":\"answer\","}"#,
      "",
      "event: response.output_text.done",
      #"data: {"type":"response.output_text.done","output_index":0,"content_index":0,"text":"DUPLICATE"}"#,
      "",
      "event: response.output_text.done",
      #"data: {"type":"response.output_text.done","output_index":0,"content_index":1,"text":"\"text\":\"ok\"}"}"#,
      "",
      "event: response.completed",
      #"data: {"type":"response.completed","response":{"status":"completed","usage":{"total_tokens":12}}}"#,
      "",
    ] {
      _ = try partsParser.feed(line: line)
    }
    let partsResult = try partsParser.finish()
    expect(partsResult.text == #"{"do":"answer","text":"ok"}"#)
    expect(partsResult.tokens == 12)
  }

  @MainActor
  func responsesStreamsThroughRealTransportAndAgentLoop() async throws {
    let secret = "oat_OFFLINE_FIXTURE_TOKEN_4242"
    let selection = makeChatGPTSelection(modelID: "gpt-6.1-terra")

    let turn1SSE = Data((
      "event: response.created\r\n"
      + #"data: {"type":"response.created","response":{"id":"r1","status":"in_progress"}}"# + "\r\n\r\n"
      + ": keep-alive\r\n\r\n"
      + "event: response.output_text.delta\r\n"
      + #"data: {"type":"response.output_text.delta","delta":"{\"do\":\"open\","}"# + "\r\n\r\n"
      + "event: response.output_text.delta\r\n"
      + #"data: {"type":"response.output_text.delta","delta":"\"app\":\"Notes\"}"}"# + "\r\n\r\n"
      + "event: response.completed\r\n"
      + #"data: {"type":"response.completed","response":{"status":"completed","usage":{"total_tokens":21}}}"# + "\r\n\r\n"
    ).utf8)
    let turn2SSE = Data((
      "event: response.created\r\n"
      + #"data: {"type":"response.created","response":{"id":"r2","status":"in_progress"}}"# + "\r\n\r\n"
      + "event: response.output_text.delta\r\n"
      + #"data: {"type":"response.output_text.delta","delta":"{\"do\":\"answer\",\"text\":\"Opened Notes ✓\"}"}"# + "\r\n\r\n"
      + "event: response.completed\r\n"
      + #"data: {"type":"response.completed","response":{"status":"completed","usage":{"total_tokens":34}}}"# + "\r\n\r\n"
      + "data: [DONE]\r\n\r\n"
    ).utf8)

    // 1. Multi-app AgentLoop task succeeds through real EphemeralHTTPTransport with split CRLF chunks.
    ScriptedSSEURLProtocol.reset(responses: [
      .init(
        statusCode: 200,
        headerFields: ["Content-Type": "text/event-stream; charset=utf-8"],
        chunks: splitChunks(turn1SSE, size: 3)),
      .init(
        statusCode: 200,
        headerFields: ["Content-Type": "text/event-stream"],
        chunks: splitChunks(turn2SSE, size: 2)),
    ])
    let transport = EphemeralHTTPTransport(protocolClasses: [ScriptedSSEURLProtocol.self])
    let world = AgentTestWorld(app: "Brave Browser", page: "start")
    let brain = ProviderBrain(
      selection: selection,
      transport: transport,
      credentialProvider: { .oauthAccessToken(secret) }
    )
    let loop = AgentLoop(world: world)
    loop.start(goal: "Open Notes and confirm", granted: ["Brave Browser", "Notes"], brain: brain)
    for _ in 0..<400 where loop.state.isActive {
      try await Task.sleep(for: .milliseconds(5))
    }
    expect(loop.state == .finished("Opened Notes ✓"))
    expect(loop.tokens == 55)
    expect(world.performed == [.open("Notes")])
    let sentRequests = ScriptedSSEURLProtocol.requests()
    expect(sentRequests.count == 2)
    for req in sentRequests {
      expect(req.url?.absoluteString == "https://api.openai.com/v1/responses")
      expect(req.value(forHTTPHeaderField: "Accept") == "text/event-stream")
    }

    // 2. Non-200 multi-line JSON error body through real EphemeralHTTPTransport is classified & redacted.
    let multilineError = Data("""
      {
        "error": {
          "code": "subscription_sharing_usage_limit_exceeded",
          "message": "Limit reached for \(secret)"
        }
      }
      """.utf8)
    ScriptedSSEURLProtocol.reset(responses: [
      .init(
        statusCode: 429,
        headerFields: ["Content-Type": "application/json"],
        chunks: splitChunks(multilineError, size: 5))
    ])
    do {
      _ = try await ResponsesClient.complete(
        instructions: "sys", user: "usr", credential: .oauthAccessToken(secret),
        selection: selection, transport: transport)
      fatalError("Expected quotaExhausted on HTTP 429")
    } catch let error as CatalogError {
      if case .quotaExhausted(.chatGPT, let detail) = error {
        expect(detail?.contains("<redacted>") == true)
        expect(detail?.contains(secret) != true)
      } else {
        fatalError("Unexpected CatalogError: \(error)")
      }
    }

    // 3. Dropped blank SSE delimiter through real EphemeralHTTPTransport stops AgentLoop with zero actions.
    let missingDelimiterSSE = Data((
      "event: response.created\r\n"
      + #"data: {"type":"response.created","response":{"id":"r1","status":"in_progress"}}"# + "\r\n"
      + "event: response.completed\r\n"
      + #"data: {"type":"response.completed","response":{"status":"completed","output_text":"{\"do\":\"open\",\"app\":\"Notes\"}"}}"# + "\r\n"
    ).utf8)
    ScriptedSSEURLProtocol.reset(responses: [
      .init(statusCode: 200, headerFields: ["Content-Type": "text/event-stream"], chunks: [missingDelimiterSSE]),
      .init(statusCode: 200, headerFields: ["Content-Type": "text/event-stream"], chunks: [missingDelimiterSSE]),
      .init(statusCode: 200, headerFields: ["Content-Type": "text/event-stream"], chunks: [missingDelimiterSSE]),
      .init(statusCode: 200, headerFields: ["Content-Type": "text/event-stream"], chunks: [missingDelimiterSSE]),
    ])
    let safeWorld = AgentTestWorld(app: "Brave Browser", page: "start")
    let safeLoop = AgentLoop(world: safeWorld)
    safeLoop.start(goal: "Open Notes", granted: ["Brave Browser", "Notes"], brain: brain)
    for _ in 0..<400 where safeLoop.state.isActive {
      try await Task.sleep(for: .milliseconds(5))
    }
    if case .stopped(let reason) = safeLoop.state {
      expect(reason.contains("Malformed response stream event"))
      expect(reason.contains("dataLines=2"))
      expect(reason.contains("reason=multiple-json-lines"))
      expect(reason.contains("contentType=text/event-stream"))
      expect(!reason.contains(secret))
    } else {
      fatalError("Expected stopped state, got \(safeLoop.state)")
    }
    expect(safeWorld.performed.isEmpty)
  }

  func cancelsAuthorizationCodeExchangeBeforePersistence() async throws {
    let now = Date(timeIntervalSince1970: 1_800_002_000)
    let hostID = ProviderFixtures.testHostID
    let store = CountingSIWCCredentialStore()
    let pending = RecordingPendingRegistrationStore()
    let idToken = try ProviderFixtures.makeIDToken(
      audience: "oaiapp_cancel", subject: "sub-cancel", nonce: "nonce-cancel", now: now)
    let body = try ProviderFixtures.tokenResponseJSON(
      accessToken: "at-cancel", refreshToken: "rt-cancel", idToken: idToken)
    let gate = SignatureGate()
    let manager = SIWCTokenManager(
      transport: FakeHTTPTransport(responses: [.json(body)]),
      credentialStore: store,
      pendingRegistrationStore: pending,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: GatedSignatureVerifier(gate: gate),
      revocationRetryDelays: []
    )
    let task = Task {
      try await manager.exchangeAuthorizationCode(
        code: "code-cancel",
        redirectURI: ProviderFixtures.testRedirectURI,
        codeVerifier: "verifier-cancel",
        expectedNonce: "nonce-cancel",
        hostID: hostID,
        issuedClientID: "oaiapp_cancel",
        now: now
      )
    }
    await gate.waitUntilStarted()
    task.cancel()
    await gate.release()
    do {
      _ = try await task.value
      fatalError("Expected cancellation before token persistence")
    } catch is CancellationError {
      // Expected.
    }
    expect(store.saveCount == 0)
    let cancelledProfileID = SIWCProfile.makeProfileID(
      issuer: SIWCConfiguration.issuer, clientID: "oaiapp_cancel", subject: "sub-cancel")
    expect(store.currentTokens(profileID: cancelledProfileID) == nil)
    expect(pending.loadPendingRegistration(hostID: hostID)?.clientID == "oaiapp_cancel")
    expect(store.loadCount == 0)
  }

  func separatesLocalCleanupFromRevocationAndProtectsNewerCredentials() async throws {
    let now = Date(timeIntervalSince1970: 1_800_003_000)
    let scopeStr = SIWCConfiguration.requiredScopes.joined(separator: " ")
    let profile = SIWCProfile(
      id: SIWCProfile.makeProfileID(
        issuer: SIWCConfiguration.issuer, clientID: "oaiapp_clean", subject: "sub-clean"),
      subject: "sub-clean",
      clientID: "oaiapp_clean",
      hostID: ProviderFixtures.testHostID,
      displayName: "Cleanup",
      email: "cleanup@example.com",
      planType: "plus",
      grantedScopes: SIWCConfiguration.requiredScopes
    )
    let store = CountingSIWCCredentialStore()
    store.saveTokens(
      SIWCTokenBundle(
        accessToken: "old-access", refreshToken: "old-refresh", idToken: "old-id",
        expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
      profileID: profile.id)
    store.resetCounts()
    let transport = FakeHTTPTransport(responses: [.json("", statusCode: 200)])
    let manager = SIWCTokenManager(
      transport: transport,
      credentialStore: store,
      discovery: ProviderFixtures.validSIWCDiscovery,
      signatureVerifier: FakeSignatureVerifier(shouldPass: true),
      revocationRetryDelays: []
    )

    // A cleanup with a stale expected fingerprint must leave current credentials untouched.
    let mismatch = await manager.prepareDisconnect(
      profile: profile, expectedCredentialFingerprint: "stale-fingerprint")
    expect(mismatch.protectedNewerCredentials)
    expect(store.currentTokens(profileID: profile.id)?.accessToken == "old-access")
    expect((await transport.requests).isEmpty)
    let oldFingerprint = mismatch.credentialFingerprint
    expect(oldFingerprint != nil)
    expect(await manager.revoke(mismatch) == nil)
    expect((await transport.requests).isEmpty)

    // Replace with a newer session, then prove a delayed cleanup cannot delete it.
    expect(
      store.saveTokens(
        SIWCTokenBundle(
          accessToken: "new-access", refreshToken: "new-refresh", idToken: "new-id",
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: profile.id))
    let stale = await manager.prepareDisconnect(
      profile: profile, expectedCredentialFingerprint: oldFingerprint)
    expect(stale.protectedNewerCredentials)
    expect(store.currentTokens(profileID: profile.id)?.accessToken == "new-access")
    expect(store.currentTokens(profileID: profile.id)?.refreshToken == "new-refresh")
    expect(store.removeCount == 0)
    expect((await transport.requests).isEmpty)
    let newFingerprint = stale.credentialFingerprint
    expect(newFingerprint != nil && newFingerprint != oldFingerprint)

    // Local cleanup finishes immediately and does not start remote revocation by itself.
    let current = await manager.prepareDisconnect(
      profile: profile, expectedCredentialFingerprint: newFingerprint)
    expect(!current.protectedNewerCredentials)
    expect(store.currentTokens(profileID: profile.id) == nil)
    expect(store.removeCount == 1)
    expect((await transport.requests).isEmpty)

    // A newer session saved while the old remote revocation is waiting must survive it,
    // and revocation must send only the old prepared refresh token.
    expect(
      store.saveTokens(
        SIWCTokenBundle(
          accessToken: "latest-access", refreshToken: "latest-refresh", idToken: "latest-id",
          expiresAt: now.addingTimeInterval(3600), scope: scopeStr),
        profileID: profile.id))
    let revoked = await manager.revoke(current)
    expect(revoked == true)
    expect(store.currentTokens(profileID: profile.id)?.accessToken == "latest-access")
    expect(store.currentTokens(profileID: profile.id)?.refreshToken == "latest-refresh")
    let sent = await transport.requests
    expect(sent.count == 1)
    expect(formDict(sent[0])["token"] == "new-refresh")
  }

  func all() async throws {
    verifiesPKCEAndSHA256Vectors()
    try buildsWindwakeAuthorizationURLsAndValidatesStrictCallbacks()
    try await invalidCallbacksMakeZeroTokenRequestsAndPersistBeforeExchange()
    try await validatesIDTokenClaimsAndRejectsBadTokens()
    try await validatesTokenResponseIdentityBindingAndAccountSeparation()
    try await handlesRefreshContentionRotationRevocationRetryAndDisconnectFence()
    try await cachesAccessTokensWithCountingStoreAndCoalescesRefreshRotationAndExpiry()
    try await invalidatesCachedTokensForExplicitChangesReloginStaleResultsAndSignOut()
    try await cancelsAuthorizationCodeExchangeBeforePersistence()
    try await separatesLocalCleanupFromRevocationAndProtectsNewerCredentials()
    try await mapsUnsupportedPlanInvalidClientDeniedScopesAndLimits()
    try await responsesRequestOmitsChatCompletionsFieldsAndHandlesSSE()
    try await decodesSSEBytesAcrossCRLFArbitraryChunksAndUnicode()
    try await failsClosedWithPrivacySafeDiagnosticsForMalformedAndTerminalEvents()
    try await responsesStreamsThroughRealTransportAndAgentLoop()
  }
}
