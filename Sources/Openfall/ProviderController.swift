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
  @ObservationIgnored private let apiKeyStore: any ProviderAPIKeyStoring
  @ObservationIgnored private let localModelStore: LocalModelStore
  @ObservationIgnored private let budgetLedger: ProviderBudgetLedger
  @ObservationIgnored let downloader: any ModelFileDownloader
  @ObservationIgnored private var localDownloadManager: LocalModelDownloadManager?

  // MARK: Provider & OpenCode Key

  var provider: Provider {
    didSet {
      guard provider != oldValue else { return }
      preferences.provider = provider
      connection = nil
      testResult = nil
      missingPreviousModelID = nil
      lastRoutingBlocker = nil
      syncActiveAccountFields()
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

  // MARK: API Key Accounts (non-secret metadata; secrets in Keychain)

  var apiKeyInput = "" {
    didSet {
      guard apiKeyInput != oldValue else { return }
      connection = nil
      testResult = nil
    }
  }
  var accountLabelInput = ""
  var endpointInput = ""
  private(set) var accountStatus: String?
  private(set) var accountError: String?
  private(set) var apiKeyRevision = 0
  private(set) var accountRevision = 0
  private(set) var savedAccounts: [ProviderAccountRef] = []

  // MARK: Egress, Routing, Budgets

  var egressMode: ProviderEgressMode {
    didSet {
      guard egressMode != oldValue else { return }
      preferences.egressMode = egressMode
      lastRoutingBlocker = nil
    }
  }
  var cloudPermissionPersistent: Bool {
    didSet {
      guard cloudPermissionPersistent != oldValue else { return }
      preferences.hybridCloudPermissionPersistent = cloudPermissionPersistent
      lastRoutingBlocker = nil
    }
  }
  private(set) var cloudPermissionSession = false
  private(set) var cloudPermissionTaskID: UUID?
  var modelRoutes: ProviderModelRoutes {
    didSet {
      guard modelRoutes != oldValue else { return }
      preferences.modelRoutes = modelRoutes
      lastRoutingBlocker = nil
    }
  }
  var fallbackPolicy: ProviderFallbackPolicy {
    didSet {
      guard fallbackPolicy != oldValue else { return }
      preferences.fallbackPolicy = fallbackPolicy
      lastRoutingBlocker = nil
    }
  }
  var budgetPolicy: ProviderBudgetPolicy {
    didSet {
      guard budgetPolicy != oldValue else { return }
      preferences.budgetPolicy = budgetPolicy
      budgetRevision &+= 1
      lastRoutingBlocker = nil
    }
  }
  private(set) var budgetRevision = 0
  private(set) var lastRoutingBlocker: String?

  // MARK: Local GGUF Models & Hardware

  private(set) var localModels: [LocalModelRecord] = []
  private(set) var hardwareProfile: LocalHardwareProfile = LocalHardwareDetector.current()
  private(set) var localModelStatus: String?
  private(set) var localModelError: String?
  private(set) var localDownloadStatus: String?
  private(set) var localDownloadError: String?
  private(set) var isDownloadingLocalModel = false
  @ObservationIgnored private var localDownloadTask: Task<Void, Never>?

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
  /// Reports token usage returned from explicit connection tests.
  @ObservationIgnored var onTokensUsed: ((Int) -> Void)?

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
    isTestHost: Bool = false,
    apiKeyStore: any ProviderAPIKeyStoring = KeychainProviderAPIKeyStore(),
    localModelStore: LocalModelStore = LocalModelStore(),
    budgetLedger: ProviderBudgetLedger = ProviderBudgetLedger(),
    downloader: any ModelFileDownloader = URLSessionModelFileDownloader()
  ) {
    self.preferences = preferences
    self.transport = transport
    self.isTestHost = isTestHost
    self.apiKeyStore = apiKeyStore
    self.localModelStore = localModelStore
    self.budgetLedger = budgetLedger
    self.downloader = downloader
    self.catalogLoader = ModelCatalogLoader(transport: transport, storage: catalogStorage)
    let resolvedPendingStore = pendingRegistrationStore ?? preferences.makePendingRegistrationStore()
    self.tokenManager = SIWCTokenManager(
      transport: transport,
      credentialStore: credentialStore,
      pendingRegistrationStore: resolvedPendingStore,
      signatureVerifier: JWKSIDTokenSignatureVerifier(transport: transport)
    )
    self.provider = preferences.provider
    self.egressMode = preferences.egressMode
    self.cloudPermissionPersistent = preferences.hybridCloudPermissionPersistent
    self.modelRoutes = preferences.modelRoutes
    self.fallbackPolicy = preferences.fallbackPolicy
    self.budgetPolicy = preferences.budgetPolicy
    self.savedAccounts = preferences.savedAccounts
    self.localModels = localModelStore.allRecords()
    self.chatGPTProfiles = preferences.chatGPTProfiles
    self.activeChatGPTProfileID = preferences.activeChatGPTProfileID
    self.pendingChatGPTRegistration = preferences.pendingRegistration
    if self.activeChatGPTProfileID == nil {
      self.activeChatGPTProfileID = self.chatGPTProfiles.first?.id
    }
    syncActiveAccountFields()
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
    _ = accountRevision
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
    default:
      let accounts = savedAccounts.filter { $0.provider == provider }
      if let activeID = preferences.activeAccountID(for: provider),
        let found = accounts.first(where: { $0.accountID == activeID })
      {
        return found
      }
      if let first = accounts.first { return first }
      return ProviderAccountRef(
        provider: provider,
        accountID: "default",
        displayLabel: provider.shortName,
        planLabel: provider.planLabel,
        endpoint: nil
      )
    }
  }

  func accounts(for provider: Provider) -> [ProviderAccountRef] {
    savedAccounts.filter { $0.provider == provider }
  }

  var hasActiveCredential: Bool {
    switch provider {
    case .go, .console:
      return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .chatGPT:
      return activeChatGPTProfile?.canUsePlan == true
    default:
      guard isEndpointValid(for: activeAccount) else { return false }
      if !provider.requiresAPIKey { return true }
      return hasAPIKey(for: activeAccount)
    }
  }

  var hasSavedAPIKey: Bool {
    _ = apiKeyRevision
    guard !provider.isOpenCode, provider != .chatGPT else { return false }
    guard let value = apiKeyStore.load(for: activeAccount) else { return false }
    return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var cloudPermission: ProviderCloudPermission {
    if cloudPermissionPersistent { return .persistent }
    if cloudPermissionSession { return .session }
    if let cloudPermissionTaskID { return .task(cloudPermissionTaskID) }
    return .none
  }

  var isCatalogStale: Bool {
    guard let catalog else { return false }
    return catalog.isStale() || catalogError != nil
  }

  var activeSelection: ModelSelection? {
    guard let selectedModel, selectedModel.provider == provider else { return nil }
    return ModelSelection(account: activeAccount, model: applyCapabilityOverride(to: selectedModel))
  }

  var activeSourceLabel: String {
    if let selection = activeSelection {
      if egressMode == .localOnly, !ProviderEndpointResolver.isLocalSelection(selection) {
        return "\(selection.sourceLabel) · blocked in local-only"
      }
      return selection.sourceLabel
    }
    if let missingPreviousModelID {
      return "\(provider.shortName) · \(missingPreviousModelID) (unavailable)"
    }
    return "\(provider.shortName) · Choose a model"
  }

  /// All models for the active account, including user GGUF records for local providers.
  var displayedModels: [ModelDescriptor] {
    var models: [ModelDescriptor] = []
    if let catalog {
      models = catalog.models.map { applyCapabilityOverride(to: $0) }
    }
    if provider.isLocal {
      for record in localModels {
        let descriptor = applyCapabilityOverride(to: record.modelDescriptor(for: provider))
        if let index = models.firstIndex(where: { $0.id == descriptor.id }) {
          models[index] = descriptor
        } else {
          models.append(descriptor)
        }
      }
    }
    return models
  }

  /// Captures an immutable selection snapshot for one request or agent run.
  /// Routes through explicit per-task/per-kind routes and authorized fallback policy.
  func selectionSnapshot() -> ModelSelection? {
    selectionSnapshot(for: .reasoning)
  }

  func selectionSnapshot(
    for taskKind: ProviderTaskKind,
    taskKey: String? = nil,
    taskID: UUID? = nil,
    estimatedTokens: Int? = nil,
    estimatedCostUSD: Double? = nil
  ) -> ModelSelection? {
    var active: ModelSelection?
    if let selectedModel, selectedModel.provider == provider, missingPreviousModelID == nil {
      active = ModelSelection(
        account: activeAccount,
        model: applyCapabilityOverride(to: selectedModel),
        capturedAt: Date()
      )
    }
    var candidates: [ModelSelection] = []
    if let active { candidates.append(active) }
    for target in modelRoutes.allTargets {
      candidates.append(target.selection)
    }
    for target in fallbackPolicy.authorizedTargets {
      candidates.append(target.selection)
    }
    let keyForAccount: @Sendable (ProviderAccountRef) -> String = { account in
      "\(account.profileKey)|\(account.endpoint?.absoluteString ?? "")"
    }
    var availability: [String: Bool] = [:]
    for candidate in candidates {
      availability[keyForAccount(candidate.account)] = isSelectionAvailable(candidate)
    }
    let resolvedAvailability = availability
    let ledger = budgetLedger
    let policy = budgetPolicy
    let budgetClosure: @Sendable (ModelSelection) -> String? = { selection in
      guard policy.hasAnyLimit else { return nil }
      let decision = ledger.check(
        policy: policy,
        pricing: selection.model.pricing,
        estimatedTokens: estimatedTokens,
        estimatedCostUSD: estimatedCostUSD,
        taskID: taskID
      )
      return decision.denialMessage
    }
    let result = ProviderRouter.select(
      activeSelection: active,
      taskKind: taskKind,
      taskKey: taskKey,
      routes: modelRoutes,
      fallbackPolicy: fallbackPolicy,
      egressMode: egressMode,
      cloudPermission: cloudPermission,
      taskID: taskID,
      isAvailable: { selection in
        resolvedAvailability[keyForAccount(selection.account)] ?? false
      },
      budgetAllows: budgetClosure
    )
    switch result {
    case .success(let decision):
      lastRoutingBlocker = nil
      return decision.selection
    case .failure(let error):
      lastRoutingBlocker = error.localizedDescription
      return nil
    }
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
    default:
      if provider == .customEndpoint,
        (try? ProviderEndpointResolver.baseURL(for: activeAccount)) == nil
      {
        return "Enter a valid OpenAI-compatible endpoint for \(provider.shortName) in Settings → AI."
      }
      if !isEndpointValid(for: activeAccount) {
        return provider.isLocal
          ? "Local endpoints for \(provider.shortName) must use 127.0.0.1, localhost, or [::1]."
          : "Check the \(provider.shortName) endpoint in Settings → AI."
      }
      if provider.requiresAPIKey, !hasAPIKey(for: activeAccount) {
        return "Add an API key for \(provider.shortName) in Settings → AI to run this request."
      }
    }
    if let missingPreviousModelID {
      return "Model “\(missingPreviousModelID)” is no longer in the catalog. Pick a model in Settings → AI."
    }
    if selectedModel == nil {
      return "Choose a model in Settings → AI to run this request."
    }
    if let lastRoutingBlocker { return lastRoutingBlocker }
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
    default:
      let store = apiKeyStore
      let account = selection.account
      let sessionKey: String = (activeAccount == account && provider == selection.provider)
        ? apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines) : ""
      let requiresKey = selection.provider.requiresAPIKey
      let providerName = selection.provider.shortName
      return {
        if let saved = store.load(for: account)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !saved.isEmpty
        {
          return .apiKey(saved)
        }
        if !sessionKey.isEmpty {
          return .apiKey(sessionKey)
        }
        if requiresKey {
          throw Problem("Add an API key for \(providerName) in Settings → AI.")
        }
        return .none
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
    let effective = applyCapabilityOverride(to: descriptor)
    selectedModel = effective
    missingPreviousModelID = nil
    connection = nil
    testResult = nil
    lastRoutingBlocker = nil
    preferences.setModelChoice(
      .init(modelID: effective.id, isCustom: effective.isCustom),
      for: activeAccount
    )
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

  // MARK: Provider Accounts, Endpoints & API Keys

  private func syncActiveAccountFields() {
    apiKeyInput = ""
    accountError = nil
    accountStatus = nil
    let account = activeAccount
    accountLabelInput = account.displayLabel
    switch provider {
    case .customEndpoint:
      endpointInput = account.endpoint?.absoluteString ?? ""
    case .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
      endpointInput = account.endpoint?.absoluteString
        ?? ProviderEndpointResolver.defaultBaseURL(for: provider)?.absoluteString ?? ""
    default:
      endpointInput = ""
    }
  }

  private func isEndpointValid(for account: ProviderAccountRef) -> Bool {
    (try? ProviderEndpointResolver.baseURL(for: account)) != nil
  }

  private func hasAPIKey(for account: ProviderAccountRef) -> Bool {
    _ = apiKeyRevision
    if account == activeAccount, provider == account.provider {
      let input = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
      if !input.isEmpty { return true }
    }
    guard let saved = apiKeyStore.load(for: account)?.trimmingCharacters(in: .whitespacesAndNewlines)
    else { return false }
    return !saved.isEmpty
  }

  private func isSelectionAvailable(_ selection: ModelSelection) -> Bool {
    guard selection.account.provider == selection.provider else { return false }
    guard isEndpointValid(for: selection.account) else { return false }
    switch selection.provider {
    case .go, .console:
      return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    case .chatGPT:
      guard let profile = chatGPTProfiles.first(where: { $0.accountRef == selection.account }) else {
        return false
      }
      return profile.canUsePlan
    default:
      if selection.provider.requiresAPIKey {
        return hasAPIKey(for: selection.account)
      }
      return true
    }
  }

  private func applyCapabilityOverride(to model: ModelDescriptor) -> ModelDescriptor {
    guard !model.isCustom,
      let override = preferences.capabilityOverride(provider: model.provider, modelID: model.id)
    else { return model }
    return model.withCapabilities(override.overriding(isVerified: true))
  }

  func setSelectedModelCapabilityOverride(supportsVision: Bool, supportsReasoning: Bool) {
    guard let model = selectedModel, !model.isCustom else { return }
    let efforts = supportsReasoning
      ? (model.capabilities.reasoningEfforts.isEmpty
        ? ["low", "medium", "high"] : model.capabilities.reasoningEfforts)
      : []
    let caps = model.capabilities.overriding(
      supportsImageInput: supportsVision,
      supportsReasoning: supportsReasoning,
      reasoningEfforts: efforts,
      isVerified: true
    )
    preferences.setCapabilityOverride(caps, provider: model.provider, modelID: model.id)
    if provider.isLocal,
      let index = localModels.firstIndex(where: {
        $0.modelDescriptor(for: provider).id == model.id || $0.descriptorModelID == model.id
      })
    {
      if let updated = try? localModelStore.updateCapabilities(
        id: localModels[index].id, capabilities: caps)
      {
        localModels[index] = updated
      }
    }
    selectedModel = model.withCapabilities(caps)
    connection = nil
    testResult = nil
    lastRoutingBlocker = nil
  }

  func clearSelectedModelCapabilityOverride() {
    guard let model = selectedModel else { return }
    preferences.setCapabilityOverride(nil, provider: model.provider, modelID: model.id)
    if provider.isLocal,
      let index = localModels.firstIndex(where: {
        $0.modelDescriptor(for: provider).id == model.id || $0.descriptorModelID == model.id
      })
    {
      let defaults = LocalModelRecord.defaultCapabilities(for: localModels[index].metadata)
      if let updated = try? localModelStore.updateCapabilities(
        id: localModels[index].id, capabilities: defaults)
      {
        localModels[index] = updated
        selectedModel = updated.modelDescriptor(for: provider)
      }
    } else {
      resolveSelectedModel(with: catalog)
    }
    connection = nil
    testResult = nil
    lastRoutingBlocker = nil
  }

  func saveAPIKey() {
    guard !provider.isOpenCode, provider != .chatGPT else { return }
    let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      accountError = "Enter an API key first."
      return
    }
    var account = activeAccount
    let label = accountLabelInput.trimmingCharacters(in: .whitespacesAndNewlines)
    if !label.isEmpty {
      account = ProviderAccountRef(
        provider: provider,
        accountID: account.accountID,
        displayLabel: label,
        planLabel: provider.planLabel,
        endpoint: account.endpoint
      )
    }
    if !ProviderEndpointResolver.isFixedCloudProvider(provider) {
      do {
        let endpoint = try ProviderEndpointResolver.validatedAccountEndpoint(
          endpointInput, provider: provider)
        account = ProviderAccountRef(
          provider: provider,
          accountID: account.accountID,
          displayLabel: account.displayLabel,
          planLabel: provider.planLabel,
          endpoint: endpoint
        )
      } catch {
        accountError = error.localizedDescription
        return
      }
    }
    guard apiKeyStore.save(trimmed, for: account) else {
      accountError = "The Keychain did not accept the API key."
      connection = (false, "The Keychain did not accept the API key.")
      return
    }
    upsertSavedAccount(account)
    preferences.setActiveAccountID(account.accountID, for: provider)
    apiKeyRevision &+= 1
    accountRevision &+= 1
    accountError = nil
    syncActiveAccountFields()
    accountStatus = "Saved API key in Keychain."
    connection = nil
    testResult = nil
    syncActiveAccountState()
    refreshCatalog(force: true)
  }

  func forgetAPIKey() {
    guard !provider.isOpenCode, provider != .chatGPT else { return }
    apiKeyStore.remove(for: activeAccount)
    apiKeyRevision &+= 1
    accountError = nil
    apiKeyInput = ""
    accountStatus = "Removed API key from Keychain."
    connection = nil
    testResult = nil
    syncActiveAccountState()
  }

  func saveAccountDetails() {
    guard !provider.isOpenCode, provider != .chatGPT else { return }
    let endpoint: URL?
    do {
      endpoint = try ProviderEndpointResolver.validatedAccountEndpoint(
        endpointInput, provider: provider)
    } catch {
      accountError = error.localizedDescription
      return
    }
    let current = activeAccount
    let rawLabel = accountLabelInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let label = rawLabel.isEmpty ? provider.shortName : rawLabel
    let account = ProviderAccountRef(
      provider: provider,
      accountID: current.accountID,
      displayLabel: label,
      planLabel: provider.planLabel,
      endpoint: endpoint
    )
    let changedEndpoint = current.endpoint != account.endpoint
    upsertSavedAccount(account)
    preferences.setActiveAccountID(account.accountID, for: provider)
    accountRevision &+= 1
    if changedEndpoint { cancelInFlightProviderWork(for: current) }
    accountError = nil
    syncActiveAccountFields()
    accountStatus = "Saved account details."
    connection = nil
    testResult = nil
    syncActiveAccountState()
    refreshCatalog(force: true)
  }

  func addAccount() {
    guard !provider.isOpenCode, provider != .chatGPT else { return }
    let endpoint: URL?
    do {
      endpoint = try ProviderEndpointResolver.validatedAccountEndpoint(
        endpointInput, provider: provider)
    } catch {
      accountError = error.localizedDescription
      return
    }
    let id = "acct-\(UUID().uuidString.prefix(8).lowercased())"
    let rawLabel = accountLabelInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let label = rawLabel.isEmpty ? "\(provider.shortName) \(accounts(for: provider).count + 1)" : rawLabel
    let account = ProviderAccountRef(
      provider: provider,
      accountID: id,
      displayLabel: label,
      planLabel: provider.planLabel,
      endpoint: endpoint
    )
    upsertSavedAccount(account)
    preferences.setActiveAccountID(id, for: provider)
    accountRevision &+= 1
    accountError = nil
    syncActiveAccountFields()
    accountStatus = "Added account \(label)."
    connection = nil
    testResult = nil
    syncActiveAccountState()
    refreshCatalog(force: true)
  }

  func switchAccount(_ accountID: String) {
    guard
      savedAccounts.contains(where: {
        $0.provider == provider && $0.accountID == accountID
      })
    else { return }
    let old = activeAccount
    cancelInFlightProviderWork(for: old)
    preferences.setActiveAccountID(accountID, for: provider)
    apiKeyRevision &+= 1
    accountRevision &+= 1
    accountError = nil
    syncActiveAccountFields()
    connection = nil
    testResult = nil
    syncActiveAccountState()
    refreshCatalog(force: false)
  }

  func removeAccount(_ accountID: String) {
    guard
      let account = savedAccounts.first(where: {
        $0.provider == provider && $0.accountID == accountID
      })
    else { return }
    savedAccounts.removeAll { $0.id == account.id }
    preferences.savedAccounts = savedAccounts
    apiKeyStore.remove(for: account)
    apiKeyRevision &+= 1
    cancelInFlightProviderWork(for: account)
    onDisconnectAccount?(account)
    let loader = catalogLoader
    Task { await loader.clear(for: account) }
    if preferences.activeAccountID(for: provider) == accountID {
      preferences.setActiveAccountID(accounts(for: provider).first?.accountID, for: provider)
    }
    accountRevision &+= 1
    accountError = nil
    syncActiveAccountFields()
    connection = nil
    testResult = nil
    syncActiveAccountState()
    refreshCatalog(force: true)
  }

  private func upsertSavedAccount(_ account: ProviderAccountRef) {
    if let index = savedAccounts.firstIndex(where: { $0.id == account.id }) {
      savedAccounts[index] = account
    } else {
      savedAccounts.append(account)
    }
    preferences.savedAccounts = savedAccounts
  }

  // MARK: Egress Permission, Routing, Fallback & Budgets

  func grantCloudPermissionForSession() {
    cloudPermissionSession = true
    cloudPermissionTaskID = nil
    lastRoutingBlocker = nil
  }

  func grantCloudPermissionOnce(taskID: UUID) {
    cloudPermissionTaskID = taskID
    cloudPermissionSession = false
    lastRoutingBlocker = nil
  }

  func revokeCloudPermissions() {
    cloudPermissionSession = false
    cloudPermissionTaskID = nil
    cloudPermissionPersistent = false
    lastRoutingBlocker = nil
  }

  func setFallbackAuthorized(_ enabled: Bool) {
    fallbackPolicy.isAuthorized = enabled
  }

  func setAllowCloudFallbackInHybrid(_ enabled: Bool) {
    fallbackPolicy.allowCloudFallbackInHybrid = enabled
  }

  func assignRoute(_ kind: ProviderTaskKind) {
    guard let selection = activeSelection else { return }
    modelRoutes.setTarget(ProviderRouteTarget(selection: selection), for: kind)
  }

  func assignTaskRoute(taskKey: String) {
    guard let selection = activeSelection,
      ProviderModelRoutes.normalizeTaskKey(taskKey) != nil
    else { return }
    modelRoutes.setTaskTarget(ProviderRouteTarget(selection: selection), taskKey: taskKey)
  }

  func clearRoute(_ kind: ProviderTaskKind) {
    modelRoutes.setTarget(nil, for: kind)
  }

  func clearTaskRoute(_ taskKey: String) {
    modelRoutes.setTaskTarget(nil, taskKey: taskKey)
  }

  func addCurrentSelectionAsAuthorizedFallback() {
    guard let selection = activeSelection else { return }
    fallbackPolicy.isAuthorized = true
    fallbackPolicy.authorize(ProviderRouteTarget(selection: selection))
  }

  func removeAuthorizedFallback(_ target: ProviderRouteTarget) {
    fallbackPolicy.remove(target)
  }

  func recordUsage(_ usage: ProviderTokenUsage, model: ModelDescriptor? = nil, taskID: UUID? = nil) {
    budgetLedger.record(usage: usage, pricing: model?.pricing, taskID: taskID)
    budgetRevision &+= 1
  }

  func budgetSnapshot(taskID: UUID? = nil) -> ProviderBudgetSnapshot {
    _ = budgetRevision
    return budgetLedger.snapshot(policy: budgetPolicy, taskID: taskID)
  }

  func resetTaskBudgetUsage(_ taskID: UUID? = nil) {
    budgetLedger.resetTask(taskID)
    budgetRevision &+= 1
    lastRoutingBlocker = nil
  }

  func resetAllBudgetUsage() {
    budgetLedger.resetAll()
    budgetRevision &+= 1
    lastRoutingBlocker = nil
  }

  // MARK: Local GGUF Models & Hardware Recommendations

  func refreshLocalModels() {
    localModels = localModelStore.allRecords()
  }

  func refreshHardwareProfile() {
    hardwareProfile = LocalHardwareDetector.current()
  }

  func importLocalModel(from url: URL) {
    do {
      let record = try localModelStore.importModel(from: url)
      refreshLocalModels()
      localModelError = nil
      localModelStatus = "Added \(record.displayName)."
    } catch {
      localModelError = error.localizedDescription
      localModelStatus = nil
    }
  }

  func downloadLocalModel(
    urlString: String,
    fileName: String? = nil,
    expectedSHA256: String? = nil,
    allowsCustomHosts: Bool = false
  ) {
    guard !isDownloadingLocalModel else { return }
    let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      localDownloadError = "Enter a GGUF download URL."
      return
    }
    let cleanedFileName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines)
    let finalFileName = (cleanedFileName?.isEmpty ?? true) ? nil : cleanedFileName
    let manager = LocalModelDownloadManager(
      store: localModelStore,
      downloader: downloader,
      allowsCustomHosts: allowsCustomHosts
    )
    localDownloadManager = manager
    isDownloadingLocalModel = true
    localDownloadError = nil
    localDownloadStatus = "Downloading…"
    localDownloadTask?.cancel()
    localDownloadTask = Task { @MainActor [weak self] in
      do {
        let record = try await manager.download(
          urlString: trimmed,
          fileName: finalFileName,
          expectedSHA256: expectedSHA256
        )
        guard let self else { return }
        self.refreshLocalModels()
        self.isDownloadingLocalModel = false
        self.localDownloadStatus = "Downloaded \(record.displayName)."
        self.localDownloadError = nil
        self.localDownloadTask = nil
      } catch is CancellationError {
        guard let self else { return }
        self.isDownloadingLocalModel = false
        self.localDownloadStatus = "Download cancelled."
        self.localDownloadTask = nil
      } catch {
        guard let self else { return }
        self.isDownloadingLocalModel = false
        self.localDownloadError = error.localizedDescription
        self.localDownloadStatus = nil
        self.localDownloadTask = nil
      }
    }
  }

  func cancelLocalModelDownload() {
    localDownloadTask?.cancel()
    localDownloadTask = nil
    isDownloadingLocalModel = false
    localDownloadStatus = "Download cancelled."
  }

  func removeLocalModel(_ id: UUID) {
    do {
      try localModelStore.removeRecord(id: id)
      refreshLocalModels()
      localModelError = nil
      localModelStatus = "Removed local model."
    } catch {
      localModelError = error.localizedDescription
    }
  }

  func localModelDescriptor(_ record: LocalModelRecord) -> ModelDescriptor {
    applyCapabilityOverride(to: record.modelDescriptor(for: provider))
  }

  func selectLocalModel(_ record: LocalModelRecord) -> String? {
    guard provider.isLocal else {
      return "Choose a local provider first (Ollama, LM Studio, llama.cpp, MLX, or local OpenAI-compatible)."
    }
    selectModel(record.modelDescriptor(for: provider))
    return nil
  }

  func updateLocalModelServedID(_ record: LocalModelRecord, servedModelID: String) {
    do {
      _ = try localModelStore.updateServedModelID(id: record.id, servedModelID: servedModelID)
      refreshLocalModels()
      localModelError = nil
      localModelStatus = "Updated served model ID."
    } catch {
      localModelError = error.localizedDescription
    }
  }

  func setLocalModelVision(_ record: LocalModelRecord, enabled: Bool) {
    let caps = record.capabilities.overriding(supportsImageInput: enabled, isVerified: true)
    do {
      let updated = try localModelStore.updateCapabilities(id: record.id, capabilities: caps)
      refreshLocalModels()
      if selectedModel?.id == updated.descriptorModelID && selectedModel?.provider == provider {
        selectedModel = updated.modelDescriptor(for: provider)
        connection = nil
        testResult = nil
      }
      localModelError = nil
      localModelStatus = enabled
        ? "Marked \(updated.displayName) as vision-capable (your explicit attestation)."
        : "Removed vision capability from \(updated.displayName)."
    } catch {
      localModelError = error.localizedDescription
    }
  }

  func localModelRecommendation(_ record: LocalModelRecord) -> LocalModelHardwareRecommendation {
    LocalHardwareAdvisor.recommendation(for: record, hardware: hardwareProfile)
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
    let isLocalAccount = ProviderEndpointResolver.isLocalAccount(account)
    if !isLocalAccount {
      if egressMode == .localOnly {
        isLoadingCatalog = false
        catalog = nil
        catalogError = .egressBlocked(
          "\(provider.shortName) is blocked in local-only mode. No cloud catalog request was sent.")
        resolveSelectedModel(with: catalog)
        return
      }
      if egressMode == .hybrid, !cloudPermission.allows(taskID: nil) {
        isLoadingCatalog = false
        catalog = nil
        catalogError = .egressBlocked(
          "Hybrid mode requires explicit cloud permission before contacting \(provider.shortName).")
        resolveSelectedModel(with: catalog)
        return
      }
    }
    if !provider.isOpenCode, provider != .chatGPT {
      if provider == .customEndpoint,
        (try? ProviderEndpointResolver.baseURL(for: account)) == nil
      {
        isLoadingCatalog = false
        catalog = nil
        catalogError = .untrustedEndpoint(
          ProviderEndpointError.missingEndpoint(.customEndpoint).localizedDescription)
        resolveSelectedModel(with: catalog)
        return
      }
      if provider.isLocal, !isEndpointValid(for: account) {
        isLoadingCatalog = false
        catalog = nil
        catalogError = .untrustedEndpoint(
          "Local endpoints must use http://127.0.0.1, localhost, or [::1].")
        resolveSelectedModel(with: catalog)
        return
      }
      if provider.requiresAPIKey, !hasAPIKey(for: account) {
        isLoadingCatalog = false
        catalog = nil
        catalogError = .unauthorized(provider)
        resolveSelectedModel(with: catalog)
        return
      }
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
    default:
      let store = apiKeyStore
      let accountSnapshot = account
      let sessionKey: String?
      if activeAccount == accountSnapshot {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        sessionKey = trimmed.isEmpty ? nil : trimmed
      } else {
        sessionKey = nil
      }
      credentialFetch = {
        if let saved = store.load(for: accountSnapshot)?
          .trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty
        {
          return .apiKey(saved)
        }
        if let sessionKey { return .apiKey(sessionKey) }
        return nil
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
      catalog: nil,
      additionalModels: additionalLocalModels()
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
  }

  private func effectiveSnapshot(_ snapshot: ModelCatalogSnapshot?) -> ModelCatalogSnapshot? {
    guard let snapshot else { return nil }
    return ModelCatalogSnapshot(
      account: snapshot.account,
      models: snapshot.models.map { applyCapabilityOverride(to: $0) },
      fetchedAt: snapshot.fetchedAt,
      isFromCache: snapshot.isFromCache
    )
  }

  private func additionalLocalModels() -> [ModelDescriptor] {
    guard provider.isLocal else { return [] }
    return localModels.map { applyCapabilityOverride(to: $0.modelDescriptor(for: provider)) }
  }

  private func resolveSelectedModel(with snapshot: ModelCatalogSnapshot?) {
    let account = activeAccount
    let saved = preferences.modelChoice(for: account)
    let resolution = ModelSelectionResolver.resolve(
      previousModelID: saved?.modelID ?? selectedModel?.id,
      previousWasCustom: saved?.isCustom ?? selectedModel?.isCustom ?? false,
      account: account,
      catalog: effectiveSnapshot(snapshot),
      additionalModels: additionalLocalModels()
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
      if revoked == true {
        self.chatGPTStatus = "Signed out and revoked. Account mapping retained for sign-in."
      } else if revoked == false {
        self.chatGPTStatus = "Signed out locally. Remote revocation could not be confirmed."
      } else {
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
      if revoked == true {
        self.chatGPTStatus = "Removed and revoked."
      } else if revoked == false {
        self.chatGPTStatus = "Removed locally. Remote revocation could not be confirmed."
      } else {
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
          self.provider == selection.provider
        else { return }
        self.testResult = result
        self.connection = (result.authenticated && result.formatCompatible, result.summary)
        if let tokens = result.tokens {
          self.onTokensUsed?(tokens)
          self.budgetLedger.record(
            tokens: tokens,
            costUSD: selection.model.pricing?.costUSD(
              for: ProviderTokenUsage(totalTokens: tokens)),
            taskID: nil
          )
          self.budgetRevision &+= 1
        }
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
