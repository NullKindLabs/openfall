import AppKit
import OpenfallCore
import SwiftUI

/// Owns provider accounts, Keychain-backed credentials, model catalogs, OAuth sign-in, and routing state.
/// Keeps secrets strictly out of `ModelSelection`, UserDefaults, logs, and SwiftUI view state dumps.
@MainActor @Observable final class ProviderController {
  let preferences: ProviderPreferences
  @ObservationIgnored private let catalogLoader: ModelCatalogLoader
  @ObservationIgnored private let tokenManager: SIWCTokenManager
  @ObservationIgnored private let transport: any HTTPTransport
  @ObservationIgnored private let isTestHost: Bool

  // MARK: Provider & OpenCode Key

  var provider: Provider {
    didSet {
      guard provider != oldValue else { return }
      preferences.provider = provider
      connection = nil
      testResult = nil
      missingPreviousModelID = nil
      syncActiveAccountState()
      refreshCatalog(force: false)
    }
  }

  var key = "" {
    didSet {
      guard key != oldValue else { return }
      if provider.isOpenCode {
        connection = nil
        testResult = nil
      }
      if !isTestHost, !isStarting, provider.isOpenCode {
        scheduleKeyCatalogRefresh()
      }
    }
  }

  private(set) var savedKey: String?
  var isKeySaved: Bool { savedKey != nil && savedKey == key }
  var hasSavedKey: Bool { savedKey != nil }

  // MARK: ChatGPT Accounts (non-secret metadata only)

  private(set) var chatGPTProfiles: [SIWCProfile] = []
  private(set) var activeChatGPTProfileID: String?
  private(set) var pendingChatGPTRegistration: SIWCPendingRegistration?
  private(set) var isChatGPTSigningIn = false
  private(set) var chatGPTStatus: String?
  private(set) var chatGPTError: String?

  var activeChatGPTProfile: SIWCProfile? {
    if let activeChatGPTProfileID,
      let found = chatGPTProfiles.first(where: { $0.id == activeChatGPTProfileID })
    {
      return found
    }
    return chatGPTProfiles.first
  }

  // MARK: Model Catalog & Selection

  private(set) var catalog: ModelCatalogSnapshot?
  private(set) var catalogError: CatalogError?
  private(set) var isLoadingCatalog = false
  private(set) var selectedModel: ModelDescriptor?
  private(set) var missingPreviousModelID: String?
  var customModelInput = ""

  // MARK: Connection Test

  private(set) var connection: (isGood: Bool, text: String)?
  private(set) var testResult: ConnectionTestResult?
  private(set) var isTesting = false

  // MARK: Callbacks

  /// Invoked when an account is disconnected so active runs or pending requests using it can cancel.
  @ObservationIgnored var onDisconnectAccount: ((ProviderAccountRef) -> Void)?
  /// Invoked whenever the active provider, account, or model selection changes.
  @ObservationIgnored var onSelectionChange: ((ModelSelection?) -> Void)?
  /// Reports token usage returned from explicit connection tests.
  @ObservationIgnored var onTokensUsed: ((Int) -> Void)?

  private struct SelectionState: Equatable {
    let provider: Provider
    let account: ProviderAccountRef
    let modelID: String?
  }

  @ObservationIgnored private var lastNotifiedSelectionState: SelectionState?

  private var currentSelectionState: SelectionState {
    SelectionState(
      provider: provider,
      account: activeAccount,
      modelID: selectedModel?.provider == provider ? selectedModel?.id : nil
    )
  }

  /// Notifies consent expiration hooks only when provider/account/model actually changed.
  /// Comparing stable fields avoids spurious expiration from `ModelSelection.capturedAt`.
  private func notifySelectionChangeIfNeeded() {
    let state = currentSelectionState
    guard state != lastNotifiedSelectionState else { return }
    lastNotifiedSelectionState = state
    onSelectionChange?(activeSelection)
  }

  // MARK: Concurrency Fencing

  @ObservationIgnored private var catalogGeneration: UInt64 = 0
  @ObservationIgnored private var catalogTask: Task<Void, Never>?
  @ObservationIgnored private var keyRefreshTask: Task<Void, Never>?
  @ObservationIgnored private var isStarting = false
  @ObservationIgnored private var signInGeneration: UInt64 = 0
  @ObservationIgnored private var signInTask: Task<Void, Never>?
  @ObservationIgnored private var activeCallbackServer: LoopbackCallbackServer?
  @ObservationIgnored private var testGeneration: UInt64 = 0
  @ObservationIgnored private var testTask: Task<Void, Never>?

  init(
    preferences: ProviderPreferences = ProviderPreferences(),
    transport: any HTTPTransport = Planner.defaultTransport,
    catalogStorage: any ModelCatalogStorage = FileCatalogStorage(),
    credentialStore: any SIWCCredentialStore = ChatGPTKeychainStore(),
    pendingRegistrationStore: (any SIWCPendingRegistrationStore)? = nil,
    isTestHost: Bool = false
  ) {
    self.preferences = preferences
    self.transport = transport
    self.isTestHost = isTestHost
    self.catalogLoader = ModelCatalogLoader(transport: transport, storage: catalogStorage)
    let resolvedPendingStore = pendingRegistrationStore ?? preferences.makePendingRegistrationStore()
    self.tokenManager = SIWCTokenManager(
      transport: transport,
      credentialStore: credentialStore,
      pendingRegistrationStore: resolvedPendingStore,
      signatureVerifier: JWKSIDTokenSignatureVerifier(transport: transport)
    )
    self.provider = preferences.provider
    self.chatGPTProfiles = preferences.chatGPTProfiles
    self.activeChatGPTProfileID = preferences.activeChatGPTProfileID
    self.pendingChatGPTRegistration = preferences.pendingRegistration
    if self.activeChatGPTProfileID == nil {
      self.activeChatGPTProfileID = self.chatGPTProfiles.first?.id
    }
    syncActiveAccountState()
  }

  func start() {
    isStarting = true
    defer { isStarting = false }
    if CommandLine.arguments.contains("--key-stdin") {
      key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      FileHandle.standardInput.closeFile()
      FileHandle.standardError.write(
        Data((key.isEmpty ? "Missing key\n" : "Session key loaded\n").utf8))
    } else {
      key = ProcessInfo.processInfo.environment["OPENCODE_API_KEY"] ?? ""
    }
    savedKey = OpenCodeKeyStore.load()
    if key.isEmpty, let savedKey { key = savedKey }
    syncActiveAccountState()
    if !isTestHost {
      refreshCatalog(force: false)
    }
  }

  // MARK: Active Account & Immutable Selection

  var activeAccount: ProviderAccountRef {
    switch provider {
    case .go, .console:
      return .openCodeDefault(provider: provider)
    case .chatGPT:
      if let profile = activeChatGPTProfile { return profile.accountRef }
      return ProviderAccountRef(
        provider: .chatGPT,
        accountID: "disconnected",
        displayLabel: "Not signed in",
        planLabel: "ChatGPT plan"
      )
    }
  }

  var hasActiveCredential: Bool {
    switch provider {
    case .go, .console:
      return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .chatGPT:
      return activeChatGPTProfile?.canUsePlan == true
    }
  }

  var isCatalogStale: Bool {
    guard let catalog else { return false }
    return catalog.isStale() || catalogError != nil
  }

  var activeSelection: ModelSelection? {
    guard let selectedModel, selectedModel.provider == provider else { return nil }
    return ModelSelection(account: activeAccount, model: selectedModel)
  }

  var activeSourceLabel: String {
    if let selection = activeSelection { return selection.sourceLabel }
    if let missingPreviousModelID {
      return "\(provider.shortName) · \(missingPreviousModelID) (unavailable)"
    }
    return "\(provider.shortName) · Choose a model"
  }

  /// Captures an immutable selection snapshot for one request or agent run.
  func selectionSnapshot() -> ModelSelection? {
    guard hasActiveCredential, let selectedModel, selectedModel.provider == provider else {
      return nil
    }
    if missingPreviousModelID != nil { return nil }
    return ModelSelection(account: activeAccount, model: selectedModel, capturedAt: Date())
  }

  /// Explains why a cloud task cannot start right now, or returns nil when ready.
  func startBlockerMessage() -> String? {
    switch provider {
    case .go, .console:
      if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return "Add your OpenCode key in Settings → AI to run this request."
      }
    case .chatGPT:
      guard let profile = activeChatGPTProfile, profile.isSignedIn else {
        return "Sign in with ChatGPT in Settings → AI to run this request."
      }
      if !profile.planUsageEnabled {
        return "Enable ChatGPT plan usage in Settings → AI to run this request."
      }
    }
    if let missingPreviousModelID {
      return "Model “\(missingPreviousModelID)” is no longer in the catalog. Pick a model in Settings → AI."
    }
    if selectedModel == nil {
      return "Choose a model in Settings → AI to run this request."
    }
    return nil
  }

  /// Returns an async credential provider bound to the captured selection's account.
  /// ChatGPT tokens refresh safely on demand without living inside `ModelSelection`.
  func credentialProvider(for selection: ModelSelection)
    -> @Sendable () async throws -> ProviderCredential
  {
    switch selection.provider {
    case .go, .console:
      let capturedKey = key
      return {
        .apiKey(capturedKey)
      }
    case .chatGPT:
      let manager = tokenManager
      guard let profile = chatGPTProfiles.first(where: { $0.accountRef == selection.account }) else {
        return { throw SIWCError.disconnected }
      }
      return {
        let token = try await manager.validAccessToken(for: profile)
        return .oauthAccessToken(token)
      }
    }
  }

  // MARK: OpenCode Key Management

  func saveKey() {
    key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return }
    if OpenCodeKeyStore.save(key) {
      savedKey = key
    } else {
      connection = (false, "The Keychain did not accept the key.")
    }
  }

  /// Removes the OpenCode key from Keychain; stays in memory until Windwake quits (matches v0.0.2).
  func forgetKey() {
    OpenCodeKeyStore.remove()
    savedKey = nil
  }

  func clearOpenCodeSessionKey() {
    let affected = activeAccount
    cancelInFlightProviderWork(for: affected)
    if provider.isOpenCode { onDisconnectAccount?(affected) }
    OpenCodeKeyStore.remove()
    savedKey = nil
    key = ""
    connection = nil
    testResult = nil
  }

  // MARK: Model Selection & Catalog Discovery

  func selectModel(_ descriptor: ModelDescriptor) {
    guard descriptor.provider == provider else { return }
    selectedModel = descriptor
    missingPreviousModelID = nil
    connection = nil
    testResult = nil
    preferences.setModelChoice(
      .init(modelID: descriptor.id, isCustom: descriptor.isCustom),
      for: activeAccount
    )
    notifySelectionChangeIfNeeded()
  }

  /// Selects an exact custom model ID verbatim and labels it unverified.
  @discardableResult
  func selectCustomModel(_ rawID: String) -> String? {
    do {
      let descriptor = try ModelDescriptor.manual(id: rawID, provider: provider)
      customModelInput = descriptor.id
      selectModel(descriptor)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  func keepMissingModelAsCustom() {
    guard let missing = missingPreviousModelID else { return }
    _ = selectCustomModel(missing)
  }

  private func scheduleKeyCatalogRefresh() {
    keyRefreshTask?.cancel()
    let snapshotKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
    let account = activeAccount
    keyRefreshTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(450))
      guard !Task.isCancelled, let self, self.provider.isOpenCode,
        self.activeAccount == account,
        self.key.trimmingCharacters(in: .whitespacesAndNewlines) == snapshotKey
      else { return }
      self.refreshCatalog(force: true)
    }
  }

  func refreshCatalog(force: Bool = true) {
    let account = activeAccount
    catalogTask?.cancel()
    catalogGeneration &+= 1
    let generation = catalogGeneration
    catalogError = nil

    if provider == .chatGPT, activeChatGPTProfile?.canUsePlan != true {
      isLoadingCatalog = false
      catalog = nil
      return
    }

    isLoadingCatalog = true
    let credentialFetch: @Sendable () async -> ProviderCredential?
    switch provider {
    case .go, .console:
      let currentKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
      credentialFetch = { currentKey.isEmpty ? nil : .apiKey(currentKey) }
    case .chatGPT:
      let manager = tokenManager
      guard let profile = activeChatGPTProfile, profile.canUsePlan else {
        isLoadingCatalog = false
        return
      }
      credentialFetch = {
        guard let token = try? await manager.validAccessToken(for: profile) else { return nil }
        return .oauthAccessToken(token)
      }
    }

    let loader = catalogLoader
    catalogTask = Task { [weak self] in
      let credential = await credentialFetch()
      guard !Task.isCancelled else { return }
      let result = await loader.load(
        account: account,
        credential: credential,
        forceRefresh: force
      )
      guard let self, self.catalogGeneration == generation, !result.wasSuperseded,
        self.activeAccount == account
      else { return }
      self.isLoadingCatalog = false
      if let snapshot = result.snapshot {
        self.catalog = snapshot
      }
      self.catalogError = result.error
      if case .unauthorized(.chatGPT) = result.error {
        self.chatGPTError = result.error?.localizedDescription
      }
      self.resolveSelectedModel(with: self.catalog)
    }
  }

  private func syncActiveAccountState() {
    catalogTask?.cancel()
    catalogGeneration &+= 1
    isLoadingCatalog = false
    catalogError = nil
    testTask?.cancel()
    testGeneration &+= 1
    isTesting = false
    catalog = nil
    selectedModel = nil
    missingPreviousModelID = nil

    let account = activeAccount
    if provider == .chatGPT, activeChatGPTProfile?.canUsePlan != true { return }
    let loader = catalogLoader
    let generation = catalogGeneration
    let saved = preferences.modelChoice(for: account)
    let initialResolution = ModelSelectionResolver.resolve(
      previousModelID: saved?.modelID,
      previousWasCustom: saved?.isCustom ?? false,
      account: account,
      catalog: nil
    )
    apply(resolution: initialResolution)

    Task { [weak self] in
      let cached = await loader.cached(for: account)
      guard let self, self.catalogGeneration == generation, self.activeAccount == account else {
        return
      }
      if let cached {
        self.catalog = cached
        self.resolveSelectedModel(with: cached)
      }
    }
    notifySelectionChangeIfNeeded()
  }

  private func resolveSelectedModel(with snapshot: ModelCatalogSnapshot?) {
    let account = activeAccount
    let saved = preferences.modelChoice(for: account)
    let resolution = ModelSelectionResolver.resolve(
      previousModelID: saved?.modelID ?? selectedModel?.id,
      previousWasCustom: saved?.isCustom ?? selectedModel?.isCustom ?? false,
      account: account,
      catalog: snapshot
    )
    apply(resolution: resolution)
  }

  private func apply(resolution: ModelSelectionResolver.Resolution) {
    switch resolution {
    case .resolved(let selection):
      selectedModel = selection.model
      missingPreviousModelID = nil
    case .missingFromCatalog(let previousID, _):
      selectedModel = nil
      missingPreviousModelID = previousID
    case .needsChoice:
      selectedModel = nil
      missingPreviousModelID = nil
    }
    notifySelectionChangeIfNeeded()
  }

  // MARK: ChatGPT OAuth (Sign in with ChatGPT)

  func connectChatGPT() {
    startChatGPTSignIn(reconnecting: nil, promptConsent: false)
  }

  func reconnectChatGPT(profileID: String? = nil) {
    let target =
      profileID.flatMap { id in chatGPTProfiles.first(where: { $0.id == id }) }
      ?? activeChatGPTProfile
    startChatGPTSignIn(reconnecting: target, promptConsent: false)
  }

  func enableChatGPTPlanUsage(profileID: String? = nil) {
    let target =
      profileID.flatMap { id in chatGPTProfiles.first(where: { $0.id == id }) }
      ?? activeChatGPTProfile
    guard let target else { return }
    startChatGPTSignIn(reconnecting: target, promptConsent: true)
  }

  func discardPendingChatGPTRegistration() {
    let hostID = preferences.installationHostID
    pendingChatGPTRegistration = nil
    preferences.pendingRegistration = nil
    let manager = tokenManager
    Task { await manager.clearPendingRegistration(for: hostID, clientID: nil) }
    chatGPTStatus = "Cleared pending registration. Next sign-in will register a new client."
    chatGPTError = nil
  }

  func cancelChatGPTSignIn() {
    signInGeneration &+= 1
    signInTask?.cancel()
    signInTask = nil
    activeCallbackServer?.close()
    activeCallbackServer = nil
    isChatGPTSigningIn = false
    chatGPTStatus = "Sign-in cancelled."
  }

  func switchChatGPTAccount(_ profileID: String) {
    guard chatGPTProfiles.contains(where: { $0.id == profileID }) else { return }
    activeChatGPTProfileID = profileID
    preferences.activeChatGPTProfileID = profileID
    connection = nil
    testResult = nil
    chatGPTError = nil
    // Expire prior account-bound consent before the selected model is reset for the new account.
    notifySelectionChangeIfNeeded()
    if provider == .chatGPT {
      syncActiveAccountState()
      refreshCatalog(force: false)
    }
  }

  /// Signs out locally, revokes the renewable session remotely, and retains the client/account mapping for re-sign-in.
  func disconnectChatGPT(profileID: String? = nil) {
    let target =
      profileID.flatMap { id in chatGPTProfiles.first(where: { $0.id == id }) }
      ?? activeChatGPTProfile
    guard let target else { return }
    let account = target.accountRef
    cancelInFlightProviderWork(for: account)
    onDisconnectAccount?(account)

    let signedOut = target.signedOutCopy()
    if let index = chatGPTProfiles.firstIndex(where: { $0.id == target.id }) {
      chatGPTProfiles[index] = signedOut
      preferences.chatGPTProfiles = chatGPTProfiles
    }
    if provider == .chatGPT {
      connection = nil
      testResult = nil
      syncActiveAccountState()
    }
    chatGPTError = nil
    chatGPTStatus = "Signed out locally. Revoking session…"

    let manager = tokenManager
    let loader = catalogLoader
    Task { [weak self] in
      await loader.clear(for: account)
      let revoked = await manager.disconnect(profile: target)
      guard let self else { return }
      switch revoked {
      case true:
        self.chatGPTStatus = "Signed out and revoked. Account mapping retained for sign-in."
      case false:
        self.chatGPTStatus = "Signed out locally. Remote revocation could not be confirmed."
      case nil:
        self.chatGPTStatus = "Signed out locally."
      }
    }
  }

  /// Signs out, revokes remotely, and removes the saved account entry from the local account picker.
  func removeChatGPTAccount(profileID: String? = nil) {
    let target =
      profileID.flatMap { id in chatGPTProfiles.first(where: { $0.id == id }) }
      ?? activeChatGPTProfile
    guard let target else { return }
    let account = target.accountRef
    cancelInFlightProviderWork(for: account)
    onDisconnectAccount?(account)

    chatGPTProfiles.removeAll { $0.id == target.id }
    preferences.chatGPTProfiles = chatGPTProfiles
    if activeChatGPTProfileID == target.id {
      activeChatGPTProfileID = chatGPTProfiles.first?.id
      preferences.activeChatGPTProfileID = activeChatGPTProfileID
      notifySelectionChangeIfNeeded()
    }
    if provider == .chatGPT {
      connection = nil
      testResult = nil
      syncActiveAccountState()
    }
    chatGPTError = nil
    chatGPTStatus = "Removed locally. Revoking session…"

    let manager = tokenManager
    let loader = catalogLoader
    Task { [weak self] in
      await loader.clear(for: account)
      let revoked = await manager.disconnect(profile: target)
      guard let self else { return }
      switch revoked {
      case true:
        self.chatGPTStatus = "Removed and revoked."
      case false:
        self.chatGPTStatus = "Removed locally. Remote revocation could not be confirmed."
      case nil:
        self.chatGPTStatus = "Removed locally."
      }
    }
  }

  private func startChatGPTSignIn(reconnecting profile: SIWCProfile?, promptConsent: Bool) {
    cancelChatGPTSignIn()
    signInGeneration &+= 1
    let generation = signInGeneration
    chatGPTError = nil
    chatGPTStatus = "Opening browser to sign in with ChatGPT…"
    isChatGPTSigningIn = true

    let hostID = profile?.hostID ?? preferences.installationHostID
    let savedPending = profile == nil ? preferences.pendingRegistration : nil
    let reusableClientID =
      profile?.clientID
      ?? (savedPending?.hostID == hostID ? savedPending?.clientID : nil)
    let manager = tokenManager
    let transport = self.transport

    signInTask = Task { [weak self] in
      var server: LoopbackCallbackServer?
      defer {
        server?.close()
        Task { @MainActor [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.activeCallbackServer = nil
          self.isChatGPTSigningIn = false
          self.signInTask = nil
        }
      }
      do {
        let discovery = try await SIWCDiscovery.fetch(transport: transport)
        try await manager.setDiscovery(discovery)
        try Task.checkCancellation()

        let localServer = try LoopbackCallbackServer()
        server = localServer
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else {
            localServer.close()
            return
          }
          self.activeCallbackServer = localServer
        }

        let pkce = PKCE.generate()
        let state = PKCE.randomURLSafeToken(byteCount: 32)
        let nonce = PKCE.randomURLSafeToken(byteCount: 32)
        let hint: String?
        if let profile, profile.isSignedIn {
          hint = await manager.idTokenHint(for: profile.id)
        } else {
          hint = nil
        }
        let authURL = try SIWCOAuthFlow.buildAuthorizationURL(
          discovery: discovery,
          pkce: pkce,
          state: state,
          nonce: nonce,
          redirectURI: localServer.redirectURI,
          hostID: hostID,
          issuedClientID: reusableClientID,
          idTokenHint: hint,
          loginHint: profile?.email,
          promptConsent: promptConsent
        )
        let opened = NSWorkspace.shared.open(authURL)
        guard opened else {
          throw SIWCError.tokenExchangeFailed("Could not open the system browser.")
        }
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.chatGPTStatus = "Waiting for sign-in in your browser…"
        }

        let callbackURL = try await localServer.waitForCallback(timeout: 180)
        try Task.checkCancellation()

        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.chatGPTStatus = "Verifying ChatGPT session…"
        }

        let newProfile = try await manager.completeSignIn(
          callbackURL: callbackURL,
          expectedState: state,
          redirectURI: localServer.redirectURI,
          codeVerifier: pkce.verifier,
          expectedNonce: nonce,
          hostID: hostID,
          expectedProfile: profile,
          pendingClientID: reusableClientID
        )
        try Task.checkCancellation()

        let remainingPending = await manager.pendingRegistration(for: hostID)
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.pendingChatGPTRegistration = remainingPending
          self.upsertProfile(newProfile)
          if newProfile.planUsageEnabled {
            self.chatGPTStatus = "Signed in as \(newProfile.accountRef.displayLabel)."
          } else {
            self.chatGPTStatus =
              "Signed in as \(newProfile.accountRef.displayLabel), but ChatGPT plan usage is not enabled."
          }
          self.chatGPTError = nil
          if self.provider == .chatGPT {
            self.syncActiveAccountState()
            if newProfile.planUsageEnabled {
              self.refreshCatalog(force: true)
            }
          }
        }
      } catch is CancellationError {
        let remainingPending = await manager.pendingRegistration(for: hostID)
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.pendingChatGPTRegistration = remainingPending
          self.chatGPTStatus = "Sign-in cancelled."
        }
      } catch {
        let remainingPending = await manager.pendingRegistration(for: hostID)
        let safeMessage = SecretRedactor.redact(error.localizedDescription)
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.pendingChatGPTRegistration = remainingPending
          self.chatGPTError = safeMessage
          self.chatGPTStatus = nil
        }
      }
    }
  }

  private func upsertProfile(_ profile: SIWCProfile) {
    if let index = chatGPTProfiles.firstIndex(where: { $0.id == profile.id }) {
      chatGPTProfiles[index] = profile
    } else {
      chatGPTProfiles.append(profile)
    }
    preferences.chatGPTProfiles = chatGPTProfiles
    activeChatGPTProfileID = profile.id
    preferences.activeChatGPTProfileID = profile.id
    notifySelectionChangeIfNeeded()
  }

  private func cancelInFlightProviderWork(for account: ProviderAccountRef) {
    if activeAccount == account {
      keyRefreshTask?.cancel()
      keyRefreshTask = nil
      catalogTask?.cancel()
      catalogGeneration &+= 1
      isLoadingCatalog = false
      testTask?.cancel()
      testGeneration &+= 1
      isTesting = false
    }
    let loader = catalogLoader
    Task { await loader.cancel(for: account) }
  }

  // MARK: Explicit Connection Test

  func testConnection() {
    guard !isTesting else { return }
    guard let selection = selectionSnapshot() else {
      connection = (false, startBlockerMessage() ?? "Select a provider and model first.")
      return
    }
    isTesting = true
    connection = nil
    testResult = nil
    testGeneration &+= 1
    let generation = testGeneration
    let credProvider = credentialProvider(for: selection)
    let transport = self.transport

    testTask = Task { [weak self] in
      defer {
        Task { @MainActor [weak self] in
          if self?.testGeneration == generation {
            self?.isTesting = false
            self?.testTask = nil
          }
        }
      }
      do {
        let credential = try await credProvider()
        let result = try await ProviderInference.testConnection(
          credential: credential,
          selection: selection,
          transport: transport
        )
        guard let self, self.testGeneration == generation,
          self.activeAccount == selection.account,
          self.selectedModel?.id == selection.modelID
        else { return }
        self.testResult = result
        self.connection = (result.authenticated && result.formatCompatible, result.summary)
        if let tokens = result.tokens { self.onTokensUsed?(tokens) }
      } catch is CancellationError {
        return
      } catch {
        guard let self, self.testGeneration == generation,
          self.activeAccount == selection.account
        else { return }
        let safe = SecretRedactor.redact(error.localizedDescription)
        self.connection = (false, safe)
        self.testResult = nil
      }
    }
  }
}
