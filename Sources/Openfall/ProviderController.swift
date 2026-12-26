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

  // MARK: Keychain Recovery State

  struct KeychainRecoveryNotice: Identifiable, Equatable, Sendable {
    enum Target: Equatable, Sendable {
      case openCode
      case chatGPT(profileID: String?)
    }

    let target: Target
    let accountLabel: String?
    let message: String
    let requiresExplicitRecovery: Bool

    var id: String {
      switch target {
      case .openCode:
        return "opencode-keychain"
      case .chatGPT(let profileID):
        return "chatgpt-keychain-\(profileID ?? "sign-in")"
      }
    }
  }

  private enum OpenCodeKeychainRetry {
    case load
    case save
    case delete
  }

  private enum ChatGPTKeychainRetry {
    case refreshCatalog(profileID: String)
    case testConnection(profileID: String)
    case deleteTokens(profile: SIWCProfile, removed: Bool)
    case signIn(profileID: String)
  }

  private struct PendingChatGPTCleanup: Codable, Equatable, Sendable {
    let profile: SIWCProfile
    let removed: Bool
    let credentialFingerprint: String?
  }

  private struct ChatGPTKeychainState {
    let error: KeychainAccessError?
    let message: String
    let requiresExplicitRecovery: Bool
    let retry: ChatGPTKeychainRetry
    let accountLabel: String?

    init(error: KeychainAccessError, accountLabel: String?, retry: ChatGPTKeychainRetry) {
      self.error = error
      self.message = error.safeMessage
      self.requiresExplicitRecovery = error.requiresExplicitRecovery
      self.retry = retry
      self.accountLabel = accountLabel
    }

    init(pendingCleanup profile: SIWCProfile, removed: Bool) {
      self.error = nil
      self.message =
        "Keychain cleanup did not finish. Saved credentials may remain in Keychain; choose Retry Keychain Access to remove them."
      self.requiresExplicitRecovery = true
      self.retry = .deleteTokens(profile: profile, removed: removed)
      self.accountLabel = profile.accountRef.displayLabel
    }
  }

  @ObservationIgnored private let chatGPTKeychainStore: ChatGPTKeychainStore?
  private(set) var openCodeKeychainError: KeychainAccessError?
  @ObservationIgnored private var openCodeKeychainRetry: OpenCodeKeychainRetry?
  private var chatGPTKeychainStates: [String: ChatGPTKeychainState] = [:]
  private(set) var chatGPTSignInKeychainMessage: String?

  /// Durable non-secret cleanup intents plus the in-memory generation used to ignore stale
  /// cleanup completions after a newer cleanup or sign-in begins for the same profile.
  @ObservationIgnored private var pendingChatGPTCleanups: [String: PendingChatGPTCleanup] = [:]
  @ObservationIgnored private var cleanupGenerations: [String: UInt64] = [:]

  var openCodeKeychainNotice: KeychainRecoveryNotice? {
    guard let error = openCodeKeychainError else { return nil }
    return KeychainRecoveryNotice(
      target: .openCode,
      accountLabel: "OpenCode key",
      message: error.safeMessage,
      requiresExplicitRecovery: error.requiresExplicitRecovery || OpenCodeKeyStore.needsRecovery
    )
  }

  var chatGPTKeychainNotices: [KeychainRecoveryNotice] {
    var notices: [KeychainRecoveryNotice] = []
    let activeID = activeChatGPTProfile?.id
    if let activeID, let state = chatGPTKeychainStates[activeID] {
      notices.append(makeChatGPTKeychainNotice(profileID: activeID, state: state))
    }
    var otherNotices: [KeychainRecoveryNotice] = []
    for (profileID, state) in chatGPTKeychainStates where profileID != activeID {
      otherNotices.append(makeChatGPTKeychainNotice(profileID: profileID, state: state))
    }
    otherNotices.sort { $0.id < $1.id }
    notices.append(contentsOf: otherNotices)
    if let message = chatGPTSignInKeychainMessage {
      notices.append(
        KeychainRecoveryNotice(
          target: .chatGPT(profileID: nil),
          accountLabel: nil,
          message: message,
          requiresExplicitRecovery: true
        ))
    }
    return notices
  }

  var activeKeychainNotices: [KeychainRecoveryNotice] {
    switch provider {
    case .go, .console:
      return openCodeKeychainNotice.map { [$0] } ?? []
    case .chatGPT:
      return chatGPTKeychainNotices
    }
  }

  func hasChatGPTKeychainIssue(for profileID: String) -> Bool {
    chatGPTKeychainStates[profileID] != nil
  }

  private func makeChatGPTKeychainNotice(
    profileID: String,
    state: ChatGPTKeychainState
  ) -> KeychainRecoveryNotice {
    KeychainRecoveryNotice(
      target: .chatGPT(profileID: profileID),
      accountLabel: state.accountLabel,
      message: state.message,
      requiresExplicitRecovery: state.requiresExplicitRecovery
        || pendingChatGPTCleanups[profileID] != nil
        || (chatGPTKeychainStore?.requiresKeychainRecovery(profileID: profileID) ?? false)
    )
  }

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
    self.chatGPTKeychainStore = credentialStore as? ChatGPTKeychainStore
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
    restorePendingChatGPTCleanups()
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
    loadSavedOpenCodeKey()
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
        if let error = openCodeKeychainError {
          return error.safeMessage
        }
        return "Add your OpenCode key in Settings → AI to run this request."
      }
    case .chatGPT:
      guard let profile = activeChatGPTProfile, profile.isSignedIn else {
        return "Sign in with ChatGPT in Settings → AI to run this request."
      }
      if !profile.planUsageEnabled {
        return "Enable ChatGPT plan usage in Settings → AI to run this request."
      }
      if let state = chatGPTKeychainStates[profile.id] {
        return state.message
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
      let keychainStore = chatGPTKeychainStore
      guard let profile = chatGPTProfiles.first(where: { $0.accountRef == selection.account }) else {
        return { throw SIWCError.disconnected }
      }
      let profileID = profile.id
      let accountLabel = profile.accountRef.displayLabel
      return { [weak self] in
        do {
          let token = try await manager.validAccessToken(for: profile)
          return .oauthAccessToken(token)
        } catch {
          if let keychainError = keychainStore?.lastKeychainError(profileID: profileID) {
            await MainActor.run {
              self?.recordChatGPTKeychainFailure(
                keychainError,
                profileID: profileID,
                accountLabel: accountLabel,
                retry: .refreshCatalog(profileID: profileID)
              )
            }
            throw keychainError
          }
          throw error
        }
      }
    }
  }

  // MARK: OpenCode Key Management

  func saveKey() {
    key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return }
    switch OpenCodeKeyStore.saveResult(key) {
    case .success:
      savedKey = key
      clearOpenCodeKeychainFailure()
    case .failed(let error):
      recordOpenCodeKeychainFailure(error, retry: .save)
      connection = (false, error.safeMessage)
    }
  }

  /// Removes the OpenCode key from Keychain; stays in memory until Windwake quits (matches v0.0.2).
  func forgetKey() {
    removeSavedOpenCodeKey()
  }

  func clearOpenCodeSessionKey() {
    let affected = activeAccount
    cancelInFlightProviderWork(for: affected)
    if provider.isOpenCode { onDisconnectAccount?(affected) }
    key = ""
    testResult = nil
    switch OpenCodeKeyStore.removeResult() {
    case .success:
      savedKey = nil
      clearOpenCodeKeychainFailure()
      connection = nil
    case .failed(let error):
      recordOpenCodeKeychainFailure(error, retry: .delete)
      connection = (false, error.safeMessage)
    }
  }

  func retryOpenCodeKeychainAccess() {
    let retry = openCodeKeychainRetry
    let previousError = openCodeKeychainError
    OpenCodeKeyStore.recover()
    openCodeKeychainError = nil
    openCodeKeychainRetry = nil
    if let previousError, connection?.isGood == false, connection?.text == previousError.safeMessage {
      connection = nil
    }
    guard let retry else { return }
    switch retry {
    case .load:
      loadSavedOpenCodeKey()
    case .save:
      saveKey()
    case .delete:
      removeSavedOpenCodeKey()
    }
  }

  func retryKeychainAccess(_ notice: KeychainRecoveryNotice) {
    switch notice.target {
    case .openCode:
      retryOpenCodeKeychainAccess()
    case .chatGPT(let profileID):
      retryChatGPTKeychainAccess(profileID: profileID)
    }
  }

  private func loadSavedOpenCodeKey() {
    switch OpenCodeKeyStore.loadResult() {
    case .found(let value):
      savedKey = value
      clearOpenCodeKeychainFailure()
      if key.isEmpty { key = value }
    case .notFound:
      savedKey = nil
      clearOpenCodeKeychainFailure()
    case .failed(let error):
      savedKey = nil
      recordOpenCodeKeychainFailure(error, retry: .load)
      connection = (false, error.safeMessage)
    }
  }

  private func removeSavedOpenCodeKey() {
    switch OpenCodeKeyStore.removeResult() {
    case .success:
      savedKey = nil
      clearOpenCodeKeychainFailure()
    case .failed(let error):
      recordOpenCodeKeychainFailure(error, retry: .delete)
      connection = (false, error.safeMessage)
    }
  }

  private func recordOpenCodeKeychainFailure(
    _ error: KeychainAccessError,
    retry: OpenCodeKeychainRetry
  ) {
    openCodeKeychainError = error
    openCodeKeychainRetry = retry
  }

  private func clearOpenCodeKeychainFailure() {
    if let error = openCodeKeychainError,
      connection?.isGood == false, connection?.text == error.safeMessage
    {
      connection = nil
    }
    openCodeKeychainError = nil
    openCodeKeychainRetry = nil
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

  private enum ChatGPTCredentialFetch: Sendable {
    case credential(ProviderCredential)
    case keychain(KeychainAccessError)
    case unavailable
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
    let credentialFetch: @Sendable () async -> ChatGPTCredentialFetch
    switch provider {
    case .go, .console:
      let currentKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
      credentialFetch = { currentKey.isEmpty ? .unavailable : .credential(.apiKey(currentKey)) }
    case .chatGPT:
      let manager = tokenManager
      let keychainStore = chatGPTKeychainStore
      guard let profile = activeChatGPTProfile, profile.canUsePlan else {
        isLoadingCatalog = false
        return
      }
      credentialFetch = {
        do {
          let token = try await manager.validAccessToken(for: profile)
          return .credential(.oauthAccessToken(token))
        } catch {
          if let keychainError = keychainStore?.lastKeychainError(profileID: profile.id) {
            return .keychain(keychainError)
          }
          return .unavailable
        }
      }
    }

    let chatGPTProfileID = provider == .chatGPT ? activeChatGPTProfile?.id : nil
    let chatGPTProfileLabel = provider == .chatGPT ? activeChatGPTProfile?.accountRef.displayLabel : nil
    let loader = catalogLoader
    catalogTask = Task { [weak self] in
      let fetched = await credentialFetch()
      guard !Task.isCancelled else { return }
      let credential: ProviderCredential?
      var keychainError: KeychainAccessError?
      switch fetched {
      case .credential(let value):
        credential = value
      case .keychain(let error):
        credential = nil
        keychainError = error
      case .unavailable:
        credential = nil
      }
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
      if let keychainError, let chatGPTProfileID {
        self.recordChatGPTKeychainFailure(
          keychainError,
          profileID: chatGPTProfileID,
          accountLabel: chatGPTProfileLabel,
          retry: .refreshCatalog(profileID: chatGPTProfileID)
        )
        self.chatGPTError = nil
        self.catalogError = nil
      } else {
        if let chatGPTProfileID {
          self.clearChatGPTKeychainFailure(
            profileID: chatGPTProfileID,
            matching: { if case .refreshCatalog = $0 { return true } else { return false } })
        }
        self.catalogError = result.error
        if case .unauthorized(.chatGPT) = result.error {
          self.chatGPTError = result.error?.localizedDescription
        }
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
    chatGPTKeychainStates.removeValue(forKey: target.id)
    chatGPTStatus = "Signed out locally. Revoking session…"
    startChatGPTCleanup(profile: target, cleanupProfile: signedOut, removed: false)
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
    chatGPTKeychainStates.removeValue(forKey: target.id)
    chatGPTStatus = "Removed locally. Revoking session…"
    startChatGPTCleanup(
      profile: target,
      cleanupProfile: target.signedOutCopy(),
      removed: true)
  }

  private func startChatGPTCleanup(
    profile target: SIWCProfile,
    cleanupProfile: SIWCProfile,
    removed: Bool
  ) {
    let profileID = target.id
    let expectedFingerprint: String?
    if target.isSignedIn {
      // A fresh explicit sign-out/remove targets whatever is currently signed in, not an
      // older failed cleanup tombstone.
      if pendingChatGPTCleanups.removeValue(forKey: profileID) != nil {
        persistPendingChatGPTCleanups()
      }
      expectedFingerprint = nil
    } else {
      expectedFingerprint = pendingChatGPTCleanups[profileID]?.credentialFingerprint
    }
    rememberPendingChatGPTCleanup(
      profile: cleanupProfile,
      removed: removed,
      credentialFingerprint: expectedFingerprint)
    let generation = advanceCleanupGeneration(for: profileID)
    launchChatGPTCleanup(
      profile: cleanupProfile,
      removed: removed,
      expectedFingerprint: expectedFingerprint,
      generation: generation)
  }

  private func finishChatGPTAccountCleanup(profile: SIWCProfile, removed: Bool) {
    let profileID = profile.id
    if let current = chatGPTProfiles.first(where: { $0.id == profileID }), current.isSignedIn {
      // This intent predates a newer signed-in session; never delete the newer credentials.
      advanceCleanupGeneration(for: profileID)
      forgetPendingChatGPTCleanup(profileID: profileID)
      clearChatGPTKeychainFailureForCleanup(profileID: profileID)
      return
    }
    let expectedFingerprint = pendingChatGPTCleanups[profileID]?.credentialFingerprint
    rememberPendingChatGPTCleanup(
      profile: profile.signedOutCopy(),
      removed: removed,
      credentialFingerprint: expectedFingerprint)
    let generation = advanceCleanupGeneration(for: profileID)
    launchChatGPTCleanup(
      profile: profile,
      removed: removed,
      expectedFingerprint: expectedFingerprint,
      generation: generation)
  }

  private func launchChatGPTCleanup(
    profile: SIWCProfile,
    removed: Bool,
    expectedFingerprint: String?,
    generation: UInt64
  ) {
    let profileID = profile.id
    let account = profile.accountRef
    let manager = tokenManager
    let loader = catalogLoader
    let keychainStore = chatGPTKeychainStore
    Task { [weak self] in
      await manager.invalidateCachedAccessToken(for: profileID)
      await loader.clear(for: account)
      guard let self, self.cleanupGenerations[profileID] == generation else { return }

      // Local cleanup and outcome are sampled before any remote revocation wait so a Keychain
      // failure immediately surfaces a Retry action and cannot be overwritten by network delay.
      let operation = await manager.prepareDisconnect(
        profile: profile,
        expectedCredentialFingerprint: expectedFingerprint)
      let localKeychainError = keychainStore?.lastKeychainError(profileID: profileID)

      if operation.protectedNewerCredentials {
        guard self.cleanupGenerations[profileID] == generation else { return }
        self.forgetPendingChatGPTCleanup(profileID: profileID)
        self.clearChatGPTKeychainFailureForCleanup(profileID: profileID)
        return
      }

      if self.cleanupGenerations[profileID] == generation {
        if let localKeychainError {
          self.rememberPendingChatGPTCleanup(
            profile: profile,
            removed: removed,
            credentialFingerprint: operation.credentialFingerprint)
          self.recordChatGPTKeychainFailure(
            localKeychainError,
            profileID: profileID,
            accountLabel: profile.accountRef.displayLabel,
            retry: .deleteTokens(profile: profile, removed: removed))
          self.chatGPTError = nil
          self.chatGPTStatus = self.chatGPTCleanupStatus(
            revoked: nil, removed: removed, keychainError: true)
        } else {
          self.forgetPendingChatGPTCleanup(profileID: profileID)
          self.clearChatGPTKeychainFailureForCleanup(profileID: profileID)
        }
      }

      let revoked = await manager.revoke(operation)
      guard self.cleanupGenerations[profileID] == generation else { return }
      self.chatGPTStatus = self.chatGPTCleanupStatus(
        revoked: revoked,
        removed: removed,
        keychainError: localKeychainError != nil)
    }
  }

  private func chatGPTCleanupStatus(
    revoked: Bool?,
    removed: Bool,
    keychainError: Bool
  ) -> String {
    if keychainError {
      if removed {
        switch revoked {
        case true:
          return "Removed and revoked remotely. Saved credentials remain in Keychain; choose Retry Keychain Access to remove them."
        case false:
          return "Removed locally. Remote revocation could not be confirmed, and saved credentials remain in Keychain; choose Retry Keychain Access."
        case nil:
          return "Removed locally. Saved credentials remain in Keychain; choose Retry Keychain Access to remove them."
        }
      }
      switch revoked {
      case true:
        return "Signed out and revoked. Local credentials remain in Keychain; choose Retry Keychain Access to remove them."
      case false:
        return "Signed out locally. Remote revocation could not be confirmed, and local credentials remain in Keychain; choose Retry Keychain Access."
      case nil:
        return "Signed out locally. Local credentials remain in Keychain; choose Retry Keychain Access to remove them."
      }
    }
    if removed {
      switch revoked {
      case true: return "Removed and revoked."
      case false: return "Removed locally. Remote revocation could not be confirmed."
      case nil: return "Removed locally."
      }
    }
    switch revoked {
    case true: return "Signed out and revoked. Account mapping retained for sign-in."
    case false: return "Signed out locally. Remote revocation could not be confirmed."
    case nil: return "Signed out locally."
    }
  }

  private func recordChatGPTKeychainFailure(
    _ error: KeychainAccessError,
    profileID: String,
    accountLabel: String?,
    retry: ChatGPTKeychainRetry
  ) {
    if let pending = pendingChatGPTCleanups[profileID] {
      if case .deleteTokens = retry {
        chatGPTKeychainStates[profileID] = ChatGPTKeychainState(
          error: error,
          accountLabel: accountLabel,
          retry: retry)
      } else if chatGPTKeychainStates[profileID] == nil {
        // A durable cleanup intent must remain the primary recovery action until resolved;
        // otherwise it could be silently replaced and the local secret left behind.
        chatGPTKeychainStates[profileID] = ChatGPTKeychainState(
          pendingCleanup: pending.profile,
          removed: pending.removed)
      }
      return
    }
    chatGPTKeychainStates[profileID] = ChatGPTKeychainState(
      error: error,
      accountLabel: accountLabel,
      retry: retry)
  }

  private func clearChatGPTKeychainFailure(
    profileID: String,
    matching predicate: ((ChatGPTKeychainRetry) -> Bool)? = nil
  ) {
    // A durable cleanup tombstone owns this profile's recovery state until cleanup succeeds,
    // a newer sign-in replaces the credentials, or the user completes cleanup explicitly.
    if pendingChatGPTCleanups[profileID] != nil { return }
    if let predicate {
      guard let state = chatGPTKeychainStates[profileID], predicate(state.retry) else { return }
    }
    chatGPTKeychainStates.removeValue(forKey: profileID)
  }

  private func clearChatGPTKeychainFailureForCleanup(profileID: String) {
    guard pendingChatGPTCleanups[profileID] == nil,
      let state = chatGPTKeychainStates[profileID],
      case .deleteTokens = state.retry
    else { return }
    chatGPTKeychainStates.removeValue(forKey: profileID)
  }

  private func advanceCleanupGeneration(for profileID: String) -> UInt64 {
    let next = cleanupGenerations[profileID, default: 0] &+ 1
    cleanupGenerations[profileID] = next
    return next
  }

  private func restorePendingChatGPTCleanups() {
    guard let data = preferences.pendingChatGPTCleanupData,
      let decoded = try? JSONDecoder().decode([PendingChatGPTCleanup].self, from: data)
    else { return }
    var loaded: [String: PendingChatGPTCleanup] = [:]
    for item in decoded {
      let profile = item.profile
      guard !profile.id.isEmpty,
        SIWCConfiguration.isValidIssuedClientID(profile.clientID)
      else { continue }
      // If account metadata says a newer sign-in completed before relaunch, keep those
      // credentials and drop the old delete intent instead of removing new tokens.
      if let current = chatGPTProfiles.first(where: { $0.id == profile.id }), current.isSignedIn {
        continue
      }
      loaded[profile.id] = PendingChatGPTCleanup(
        profile: profile.signedOutCopy(),
        removed: item.removed,
        credentialFingerprint: item.credentialFingerprint)
    }
    pendingChatGPTCleanups = loaded
    if loaded.count != decoded.count {
      persistPendingChatGPTCleanups()
    }
    for pending in loaded.values where chatGPTKeychainStates[pending.profile.id] == nil {
      chatGPTKeychainStates[pending.profile.id] = ChatGPTKeychainState(
        pendingCleanup: pending.profile,
        removed: pending.removed)
    }
  }

  private func rememberPendingChatGPTCleanup(
    profile: SIWCProfile,
    removed: Bool,
    credentialFingerprint: String?
  ) {
    let existing = pendingChatGPTCleanups[profile.id]
    pendingChatGPTCleanups[profile.id] = PendingChatGPTCleanup(
      profile: profile.isSignedIn ? profile.signedOutCopy() : profile,
      removed: removed,
      credentialFingerprint: credentialFingerprint ?? existing?.credentialFingerprint)
    persistPendingChatGPTCleanups()
  }

  private func forgetPendingChatGPTCleanup(profileID: String) {
    if pendingChatGPTCleanups.removeValue(forKey: profileID) != nil {
      persistPendingChatGPTCleanups()
    }
  }

  private func persistPendingChatGPTCleanups() {
    guard !pendingChatGPTCleanups.isEmpty else {
      preferences.pendingChatGPTCleanupData = nil
      return
    }
    let sorted = pendingChatGPTCleanups.values.sorted { $0.profile.id < $1.profile.id }
    preferences.pendingChatGPTCleanupData = try? JSONEncoder().encode(Array(sorted))
  }

  func retryChatGPTKeychainAccess(profileID: String?) {
    guard let keychainStore = chatGPTKeychainStore else {
      if let profileID {
        chatGPTKeychainStates.removeValue(forKey: profileID)
      } else {
        chatGPTSignInKeychainMessage = nil
      }
      return
    }
    guard let profileID else {
      keychainStore.recoverAllKeychainAccess()
      chatGPTSignInKeychainMessage = nil
      chatGPTError = nil
      chatGPTStatus = "Keychain access reset. Choose Continue with ChatGPT to try again."
      return
    }
    let pending = chatGPTKeychainStates.removeValue(forKey: profileID)
    keychainStore.recoverKeychainAccess(profileID: profileID)
    guard let pending else { return }
    switch pending.retry {
    case .refreshCatalog(let pendingProfileID):
      if provider == .chatGPT, activeChatGPTProfile?.id == pendingProfileID {
        refreshCatalog(force: true)
      }
    case .testConnection(let pendingProfileID):
      if provider == .chatGPT, activeChatGPTProfile?.id == pendingProfileID {
        testConnection()
      }
    case .deleteTokens(let profile, let removed):
      finishChatGPTAccountCleanup(profile: profile, removed: removed)
    case .signIn(let pendingProfileID):
      if chatGPTProfiles.contains(where: { $0.id == pendingProfileID }) {
        reconnectChatGPT(profileID: pendingProfileID)
      } else {
        connectChatGPT()
      }
    }
  }

  private func startChatGPTSignIn(reconnecting profile: SIWCProfile?, promptConsent: Bool) {
    cancelChatGPTSignIn()
    if let profile {
      advanceCleanupGeneration(for: profile.id)
    } else {
      // A new-account sign-in does not know its derived profile ID yet; fence any active
      // cleanup task so a delayed delete can never touch credentials saved by this sign-in.
      for profileID in pendingChatGPTCleanups.keys {
        advanceCleanupGeneration(for: profileID)
      }
    }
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
    let keychainStore = chatGPTKeychainStore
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
          if let keychainError = keychainStore?.lastKeychainError(profileID: profile.id) {
            throw keychainError
          }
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

        // completeSignIn already invalidates and primes the signed-in profile ID.
        // Drop a previous account cache only when the signed-in profile ID changed.
        if let previousProfileID = profile?.id, previousProfileID != newProfile.id {
          await manager.invalidateCachedAccessToken(for: previousProfileID)
        }
        let remainingPending = await manager.pendingRegistration(for: hostID)
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.pendingChatGPTRegistration = remainingPending
          self.upsertProfile(newProfile)
          self.advanceCleanupGeneration(for: newProfile.id)
          self.forgetPendingChatGPTCleanup(profileID: newProfile.id)
          self.clearChatGPTKeychainFailure(profileID: newProfile.id)
          if let previousProfileID = profile?.id, previousProfileID != newProfile.id {
            self.clearChatGPTKeychainFailure(profileID: previousProfileID)
          }
          self.chatGPTSignInKeychainMessage = nil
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
        let isKeychainSaveFailure: Bool
        if let siwcError = error as? SIWCError,
          case .tokenExchangeFailed(let reason) = siwcError,
          reason.localizedCaseInsensitiveContains("Keychain")
        {
          isKeychainSaveFailure = true
        } else {
          isKeychainSaveFailure = false
        }
        let typedKeychainError: KeychainAccessError?
        if let direct = error as? KeychainAccessError {
          typedKeychainError = direct
        } else if isKeychainSaveFailure, let profile {
          typedKeychainError = keychainStore?.lastKeychainError(profileID: profile.id)
        } else {
          typedKeychainError = nil
        }
        await MainActor.run { [weak self] in
          guard let self, self.signInGeneration == generation else { return }
          self.pendingChatGPTRegistration = remainingPending
          if let profile, let typedKeychainError {
            self.recordChatGPTKeychainFailure(
              typedKeychainError,
              profileID: profile.id,
              accountLabel: profile.accountRef.displayLabel,
              retry: .signIn(profileID: profile.id)
            )
            self.chatGPTError = nil
            self.chatGPTStatus = nil
          } else if isKeychainSaveFailure {
            self.chatGPTSignInKeychainMessage =
              "ChatGPT could not save credentials to Keychain. Choose Retry Keychain Access, then continue signing in."
            self.chatGPTError = nil
            self.chatGPTStatus = nil
          } else if let typedKeychainError {
            self.chatGPTSignInKeychainMessage = typedKeychainError.safeMessage
            self.chatGPTError = nil
            self.chatGPTStatus = nil
          } else {
            self.chatGPTError = safeMessage
            self.chatGPTStatus = nil
          }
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
        if selection.account.provider == .chatGPT {
          self.clearChatGPTKeychainFailure(
            profileID: selection.account.accountID,
            matching: { if case .testConnection = $0 { return true } else { return false } })
        }
        if let tokens = result.tokens { self.onTokensUsed?(tokens) }
      } catch is CancellationError {
        return
      } catch {
        guard let self, self.testGeneration == generation,
          self.activeAccount == selection.account
        else { return }
        if let keychainError = error as? KeychainAccessError {
          self.recordChatGPTKeychainFailure(
            keychainError,
            profileID: selection.account.accountID,
            accountLabel: selection.account.displayLabel,
            retry: .testConnection(profileID: selection.account.accountID)
          )
          self.connection = (false, keychainError.safeMessage)
          self.testResult = nil
          return
        }
        let safe = SecretRedactor.redact(error.localizedDescription)
        self.connection = (false, safe)
        self.testResult = nil
      }
    }
  }
}
