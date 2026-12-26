import Foundation
import OpenfallCore
import Security

/// OpenCode API key in the user's Keychain, preserving the v0.0.2 service and account names.
enum OpenCodeKeyStore {
  private static var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.openfall.desktop",
      kSecAttrAccount as String: "OpenCode key",
    ]
  }

  static func load() -> String? {
    var query = baseQuery
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func save(_ key: String) -> Bool {
    let data: [String: Any] = [kSecValueData as String: Data(key.utf8)]
    let status = SecItemUpdate(baseQuery as CFDictionary, data as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    var add = baseQuery
    add[kSecValueData as String] = Data(key.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  static func remove() {
    SecItemDelete(baseQuery as CFDictionary)
  }
}

/// Per-profile ChatGPT OAuth token bundles stored strictly in Keychain, never in UserDefaults or UI state.
final class ChatGPTKeychainStore: SIWCCredentialStore, Sendable {
  private static let service = "app.openfall.desktop.chatgpt"

  private func query(profileID: String) -> [String: Any] {
    let account = ProviderAccountRef(provider: .chatGPT, accountID: profileID).profileKey
    return [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: account,
    ]
  }

  func loadTokens(profileID: String) -> SIWCTokenBundle? {
    var req = query(profileID: profileID)
    req[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(req as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return try? JSONDecoder().decode(SIWCTokenBundle.self, from: data)
  }

  @discardableResult
  func saveTokens(_ bundle: SIWCTokenBundle, profileID: String) -> Bool {
    guard let data = try? JSONEncoder().encode(bundle) else { return false }
    let base = query(profileID: profileID)
    let update: [String: Any] = [kSecValueData as String: data]
    let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    var add = base
    add[kSecValueData as String] = data
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  func removeTokens(profileID: String) {
    SecItemDelete(query(profileID: profileID) as CFDictionary)
  }
}

/// Storage abstraction for non-OpenCode/non-ChatGPT provider API keys. Secrets never enter UserDefaults or ModelSelection.
protocol ProviderAPIKeyStoring: Sendable {
  func load(for account: ProviderAccountRef) -> String?
  @discardableResult
  func save(_ key: String, for account: ProviderAccountRef) -> Bool
  func remove(for account: ProviderAccountRef)
}

/// Keychain-backed store for cloud/local provider API keys, keyed by non-secret account profileKey.
final class KeychainProviderAPIKeyStore: ProviderAPIKeyStoring, Sendable {
  private static let service = "app.openfall.desktop.providers"

  private func query(for account: ProviderAccountRef) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecAttrAccount as String: account.profileKey,
    ]
  }

  func load(for account: ProviderAccountRef) -> String? {
    var req = query(for: account)
    req[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(req as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  @discardableResult
  func save(_ key: String, for account: ProviderAccountRef) -> Bool {
    let base = query(for: account)
    let update: [String: Any] = [kSecValueData as String: Data(key.utf8)]
    let status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    var add = base
    add[kSecValueData as String] = Data(key.utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  func remove(for account: ProviderAccountRef) {
    SecItemDelete(query(for: account) as CFDictionary)
  }
}

/// Non-secret disk cache for per-profile model catalogs. Contains no tokens or keys.
final class FileCatalogStorage: ModelCatalogStorage, @unchecked Sendable {
  private let directory: URL
  private let lock = NSLock()

  init(directory: URL? = nil) {
    if let directory {
      self.directory = directory
    } else {
      let base =
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? URL.applicationSupportDirectory
      self.directory = base.appendingPathComponent("Openfall/catalogs", isDirectory: true)
    }
  }

  private func fileURL(for account: ProviderAccountRef) -> URL {
    directory.appendingPathComponent("\(account.profileKey).json")
  }

  func load(for account: ProviderAccountRef) -> ModelCatalogSnapshot? {
    lock.lock()
    defer { lock.unlock() }
    let url = fileURL(for: account)
    guard let data = try? Data(contentsOf: url),
      let snapshot = try? JSONDecoder().decode(ModelCatalogSnapshot.self, from: data),
      snapshot.account == account
    else { return nil }
    return snapshot.asCached()
  }

  func save(_ snapshot: ModelCatalogSnapshot) {
    lock.lock()
    defer { lock.unlock() }
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let data = try JSONEncoder().encode(snapshot)
      let url = fileURL(for: snapshot.account)
      try data.write(to: url, options: [.atomic])
      try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    } catch {
      // Cache failures must never block model selection or inference.
    }
  }

  func remove(for account: ProviderAccountRef) {
    lock.lock()
    defer { lock.unlock() }
    try? FileManager.default.removeItem(at: fileURL(for: account))
  }
}

/// Non-secret persisted preferences for providers, host ID, ChatGPT profile metadata, and selected model IDs.
final class ProviderPreferences {
  struct SavedModelChoice: Codable, Equatable, Sendable {
    let modelID: String
    let isCustom: Bool
  }

  private enum Keys {
    static let provider = "provider"
    static let selectedModels = "selectedModelsByProfile.v1"
    static let hostID = "siwc.extAgentHostID.v1"
    static let chatGPTProfiles = "siwc.profiles.v1"
    static let activeChatGPTProfileID = "siwc.activeProfileID.v1"
    static let pendingRegistration = "siwc.pendingRegistration.v1"
    static let hasMigratedLegacyModel = "provider.migratedLegacyModel.v1"
    static let savedAccounts = "providers.savedAccounts.v1"
    static let activeAccountByProvider = "providers.activeAccountByProvider.v1"
    static let egressMode = "providers.egressMode.v1"
    static let modelRoutes = "providers.modelRoutes.v1"
    static let fallbackPolicy = "providers.fallbackPolicy.v1"
    static let budgetPolicy = "providers.budgetPolicy.v1"
    static let capabilityOverrides = "providers.capabilityOverrides.v1"
    static let hybridCloudPermissionPersistent = "providers.hybridCloudPermissionPersistent.v1"
  }

  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var provider: Provider {
    get { Provider.fromLegacyRawValue(defaults.string(forKey: Keys.provider)) ?? .go }
    set { defaults.set(newValue.rawValue, forKey: Keys.provider) }
  }

  var hasLegacyProviderSetting: Bool {
    defaults.string(forKey: Keys.provider) != nil
  }

  /// Stable installation-scoped host ID (`ext_agent_host_id`), generated once before first sign-in.
  var installationHostID: String {
    if let existing = defaults.string(forKey: Keys.hostID), !existing.isEmpty {
      return existing
    }
    let created = "urn:uuid:\(UUID().uuidString.lowercased())"
    defaults.set(created, forKey: Keys.hostID)
    return created
  }

  var chatGPTProfiles: [SIWCProfile] {
    get {
      guard let data = defaults.data(forKey: Keys.chatGPTProfiles),
        let decoded = try? JSONDecoder().decode([SIWCProfile].self, from: data)
      else { return [] }
      return decoded
    }
    set {
      if let data = try? JSONEncoder().encode(newValue) {
        defaults.set(data, forKey: Keys.chatGPTProfiles)
      }
    }
  }

  var activeChatGPTProfileID: String? {
    get { defaults.string(forKey: Keys.activeChatGPTProfileID) }
    set {
      if let newValue {
        defaults.set(newValue, forKey: Keys.activeChatGPTProfileID)
      } else {
        defaults.removeObject(forKey: Keys.activeChatGPTProfileID)
      }
    }
  }

  /// Non-secret issued dynamic registration awaiting a completed token exchange.
  var pendingRegistration: SIWCPendingRegistration? {
    get {
      guard let data = defaults.data(forKey: Keys.pendingRegistration),
        let decoded = try? JSONDecoder().decode(SIWCPendingRegistration.self, from: data),
        SIWCConfiguration.isValidIssuedClientID(decoded.clientID),
        SIWCConfiguration.isValidHostID(decoded.hostID)
      else { return nil }
      return decoded
    }
    set {
      if let newValue,
        SIWCConfiguration.isValidIssuedClientID(newValue.clientID),
        SIWCConfiguration.isValidHostID(newValue.hostID),
        let data = try? JSONEncoder().encode(newValue)
      {
        defaults.set(data, forKey: Keys.pendingRegistration)
      } else {
        defaults.removeObject(forKey: Keys.pendingRegistration)
      }
    }
  }

  func makePendingRegistrationStore() -> any SIWCPendingRegistrationStore {
    UserDefaultsPendingRegistrationStore(defaults: defaults, key: Keys.pendingRegistration)
  }

  func modelChoice(for account: ProviderAccountRef) -> SavedModelChoice? {
    let map = loadModelMap()
    if let found = map[account.profileKey] { return found }
    // On upgrade from v0.0.2, preserve DeepSeek V4.1 Flash for OpenCode accounts until user chooses otherwise.
    if account.provider.isOpenCode {
      return SavedModelChoice(modelID: Planner.model, isCustom: false)
    }
    return nil
  }

  func setModelChoice(_ choice: SavedModelChoice?, for account: ProviderAccountRef) {
    var map = loadModelMap()
    if let choice {
      map[account.profileKey] = choice
    } else {
      map.removeValue(forKey: account.profileKey)
    }
    if let data = try? JSONEncoder().encode(map) {
      defaults.set(data, forKey: Keys.selectedModels)
    }
    defaults.set(true, forKey: Keys.hasMigratedLegacyModel)
  }

  private func loadModelMap() -> [String: SavedModelChoice] {
    guard let data = defaults.data(forKey: Keys.selectedModels),
      let decoded = try? JSONDecoder().decode([String: SavedModelChoice].self, from: data)
    else { return [:] }
    return decoded
  }

  // MARK: Saved accounts, egress, routing, and budgets (non-secret only)

  var savedAccounts: [ProviderAccountRef] {
    get {
      guard let data = defaults.data(forKey: Keys.savedAccounts),
        let decoded = try? JSONDecoder().decode([ProviderAccountRef].self, from: data)
      else { return [] }
      return decoded
    }
    set {
      if let data = try? JSONEncoder().encode(newValue) {
        defaults.set(data, forKey: Keys.savedAccounts)
      }
    }
  }

  func activeAccountID(for provider: Provider) -> String? {
    let map = loadActiveAccountMap()
    return map[provider.rawValue]
  }

  func setActiveAccountID(_ accountID: String?, for provider: Provider) {
    var map = loadActiveAccountMap()
    if let accountID {
      map[provider.rawValue] = accountID
    } else {
      map.removeValue(forKey: provider.rawValue)
    }
    if let data = try? JSONEncoder().encode(map) {
      defaults.set(data, forKey: Keys.activeAccountByProvider)
    }
  }

  private func loadActiveAccountMap() -> [String: String] {
    guard let data = defaults.data(forKey: Keys.activeAccountByProvider),
      let decoded = try? JSONDecoder().decode([String: String].self, from: data)
    else { return [:] }
    return decoded
  }

  var egressMode: ProviderEgressMode {
    get {
      guard let raw = defaults.string(forKey: Keys.egressMode),
        let mode = ProviderEgressMode(rawValue: raw)
      else { return .cloud }
      return mode
    }
    set { defaults.set(newValue.rawValue, forKey: Keys.egressMode) }
  }

  var hybridCloudPermissionPersistent: Bool {
    get { defaults.bool(forKey: Keys.hybridCloudPermissionPersistent) }
    set { defaults.set(newValue, forKey: Keys.hybridCloudPermissionPersistent) }
  }

  var modelRoutes: ProviderModelRoutes {
    get {
      guard let data = defaults.data(forKey: Keys.modelRoutes),
        let decoded = try? JSONDecoder().decode(ProviderModelRoutes.self, from: data)
      else { return ProviderModelRoutes() }
      return decoded
    }
    set {
      if let data = try? JSONEncoder().encode(newValue) {
        defaults.set(data, forKey: Keys.modelRoutes)
      }
    }
  }

  var fallbackPolicy: ProviderFallbackPolicy {
    get {
      guard let data = defaults.data(forKey: Keys.fallbackPolicy),
        let decoded = try? JSONDecoder().decode(ProviderFallbackPolicy.self, from: data)
      else { return .none }
      return decoded
    }
    set {
      if let data = try? JSONEncoder().encode(newValue) {
        defaults.set(data, forKey: Keys.fallbackPolicy)
      }
    }
  }

  var budgetPolicy: ProviderBudgetPolicy {
    get {
      guard let data = defaults.data(forKey: Keys.budgetPolicy),
        let decoded = try? JSONDecoder().decode(ProviderBudgetPolicy.self, from: data)
      else { return .unlimited }
      return decoded
    }
    set {
      if let data = try? JSONEncoder().encode(newValue) {
        defaults.set(data, forKey: Keys.budgetPolicy)
      }
    }
  }

  static func capabilityOverrideKey(provider: Provider, modelID: String) -> String {
    "\(provider.rawValue)::\(modelID)"
  }

  func capabilityOverride(provider: Provider, modelID: String) -> ModelCapabilities? {
    loadCapabilityOverrides()[Self.capabilityOverrideKey(provider: provider, modelID: modelID)]
  }

  func setCapabilityOverride(
    _ capabilities: ModelCapabilities?,
    provider: Provider,
    modelID: String
  ) {
    var map = loadCapabilityOverrides()
    let key = Self.capabilityOverrideKey(provider: provider, modelID: modelID)
    if let capabilities {
      map[key] = capabilities
    } else {
      map.removeValue(forKey: key)
    }
    if let data = try? JSONEncoder().encode(map) {
      defaults.set(data, forKey: Keys.capabilityOverrides)
    }
  }

  private func loadCapabilityOverrides() -> [String: ModelCapabilities] {
    guard let data = defaults.data(forKey: Keys.capabilityOverrides),
      let decoded = try? JSONDecoder().decode([String: ModelCapabilities].self, from: data)
    else { return [:] }
    return decoded
  }
}

/// Thread-safe UserDefaults-backed store for non-secret pending SIWC dynamic registrations.
final class UserDefaultsPendingRegistrationStore: SIWCPendingRegistrationStore,
  @unchecked Sendable
{
  private let defaults: UserDefaults
  private let key: String
  private let lock = NSLock()

  init(defaults: UserDefaults, key: String) {
    self.defaults = defaults
    self.key = key
  }

  func loadPendingRegistration(hostID: String) -> SIWCPendingRegistration? {
    lock.lock()
    defer { lock.unlock() }
    guard let data = defaults.data(forKey: key),
      let decoded = try? JSONDecoder().decode(SIWCPendingRegistration.self, from: data),
      decoded.hostID == hostID,
      SIWCConfiguration.isValidIssuedClientID(decoded.clientID),
      SIWCConfiguration.isValidHostID(decoded.hostID)
    else { return nil }
    return decoded
  }

  @discardableResult
  func savePendingRegistration(_ registration: SIWCPendingRegistration) -> Bool {
    guard SIWCConfiguration.isValidIssuedClientID(registration.clientID),
      SIWCConfiguration.isValidHostID(registration.hostID),
      let data = try? JSONEncoder().encode(registration)
    else { return false }
    lock.lock()
    defer { lock.unlock() }
    defaults.set(data, forKey: key)
    return true
  }

  func clearPendingRegistration(hostID: String, clientID: String?) {
    lock.lock()
    defer { lock.unlock() }
    guard let data = defaults.data(forKey: key),
      let decoded = try? JSONDecoder().decode(SIWCPendingRegistration.self, from: data),
      decoded.hostID == hostID
    else { return }
    if let clientID, decoded.clientID != clientID { return }
    defaults.removeObject(forKey: key)
  }
}
