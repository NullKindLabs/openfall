import Foundation
import OpenfallCore
#if canImport(Security)
  import Security
#endif

/// Stable identity for one legacy login-Keychain generic-password item.
/// Service and account names are part of the upgrade contract and must not change.
struct KeychainItem: Hashable, Sendable {
  let service: String
  let account: String
}

/// Raw OSStatus values returned by the legacy Keychain APIs.
/// Kept as plain constants so error classification is testable without live Keychain access.
enum KeychainOSStatus {
  static let success: Int32 = 0
  static let userCanceled: Int32 = -128
  static let aclNotSimple: Int32 = -25240
  static let noAccessForItem: Int32 = -25243
  static let notAvailable: Int32 = -25291
  static let authFailed: Int32 = -25293
  static let noSuchKeychain: Int32 = -25294
  static let duplicateItem: Int32 = -25299
  static let itemNotFound: Int32 = -25300
  static let interactionNotAllowed: Int32 = -25308
  static let decode: Int32 = -26275
  static let missingEntitlement: Int32 = -34018
}

/// Safe, typed Keychain failures. Never contains credential material or raw Keychain payloads.
enum KeychainAccessError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible,
  CustomDebugStringConvertible
{
  case itemNotFound
  case userCanceled
  case authorizationDenied
  case interactionNotAllowed
  case missingEntitlement
  case notAvailable
  case duplicateItem
  case invalidStoredData
  case unexpectedStatus(Int32)

  init?(status: Int32) {
    switch status {
    case KeychainOSStatus.success:
      return nil
    case KeychainOSStatus.itemNotFound:
      self = .itemNotFound
    case KeychainOSStatus.userCanceled:
      self = .userCanceled
    case KeychainOSStatus.authFailed, KeychainOSStatus.noAccessForItem,
      KeychainOSStatus.aclNotSimple:
      self = .authorizationDenied
    case KeychainOSStatus.interactionNotAllowed:
      self = .interactionNotAllowed
    case KeychainOSStatus.missingEntitlement:
      self = .missingEntitlement
    case KeychainOSStatus.notAvailable, KeychainOSStatus.noSuchKeychain:
      self = .notAvailable
    case KeychainOSStatus.duplicateItem:
      self = .duplicateItem
    case KeychainOSStatus.decode:
      self = .invalidStoredData
    default:
      self = .unexpectedStatus(status)
    }
  }

  /// True when macOS may have shown (or attempted to show) an authorization prompt.
  /// Automatic retries must pause until the user explicitly asks to retry.
  var requiresExplicitRecovery: Bool {
    switch self {
    case .itemNotFound, .duplicateItem, .invalidStoredData:
      false
    case .userCanceled, .authorizationDenied, .interactionNotAllowed, .missingEntitlement,
      .notAvailable, .unexpectedStatus:
      true
    }
  }

  var isCancellationOrDenial: Bool {
    self == .userCanceled || self == .authorizationDenied
  }

  var safeMessage: String {
    switch self {
    case .itemNotFound:
      "No saved credential was found in Keychain."
    case .userCanceled:
      "Keychain access was cancelled. Choose Retry Keychain Access to try again."
    case .authorizationDenied:
      "Keychain access was denied. Choose Retry Keychain Access to try again."
    case .interactionNotAllowed:
      "Keychain approval needs Windwake to be active. Choose Retry Keychain Access when ready."
    case .missingEntitlement:
      "This build cannot access the login Keychain. Rebuild with stable signing, then retry."
    case .notAvailable:
      "The login Keychain is unavailable or locked. Unlock it, then choose Retry Keychain Access."
    case .duplicateItem:
      "A Keychain item already exists for this account. Choose Retry Keychain Access to update it."
    case .invalidStoredData:
      "The saved Keychain item could not be decoded as valid credentials and was left unchanged."
    case .unexpectedStatus(let status):
      "Keychain returned an unexpected error (OSStatus \(status)). The saved item was left unchanged."
    }
  }

  var errorDescription: String? { safeMessage }
  var description: String { safeMessage }
  var debugDescription: String { safeMessage }
}

enum KeychainValueResult<Value: Equatable & Sendable>: Equatable, Sendable {
  case found(Value)
  case notFound
  case failed(KeychainAccessError)

  var value: Value? {
    if case .found(let value) = self { return value }
    return nil
  }

  var error: KeychainAccessError? {
    if case .failed(let error) = self { return error }
    return nil
  }
}

enum KeychainWriteResult: Equatable, Sendable {
  case success
  case failed(KeychainAccessError)

  var isSuccess: Bool { self == .success }

  var error: KeychainAccessError? {
    if case .failed(let error) = self { return error }
    return nil
  }
}

enum KeychainReadOutcome: Equatable, Sendable {
  case found(Data)
  case notFound
  case failed(KeychainAccessError)
}

enum KeychainWriteOutcome: Equatable, Sendable {
  case success
  case failed(KeychainAccessError)
}

struct KeychainRawReadResult: Equatable, Sendable {
  let status: Int32
  let data: Data?

  static func success(_ data: Data) -> KeychainRawReadResult {
    KeychainRawReadResult(status: KeychainOSStatus.success, data: data)
  }

  static func failure(_ status: Int32) -> KeychainRawReadResult {
    KeychainRawReadResult(status: status, data: nil)
  }
}

/// Narrow seam over the legacy Keychain item operations used by ProviderStorage.
/// It deliberately offers no ACL, access-group, accessibility, or migration operations.
protocol KeychainBackend: Sendable {
  func readData(for item: KeychainItem) -> KeychainRawReadResult
  func updateData(for item: KeychainItem, data: Data) -> Int32
  func addData(for item: KeychainItem, data: Data) -> Int32
  func deleteItem(_ item: KeychainItem) -> Int32
}

#if canImport(Security)
  struct SecurityKeychainBackend: KeychainBackend, Sendable {
    private func baseQuery(for item: KeychainItem) -> [String: Any] {
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: item.service,
        kSecAttrAccount as String: item.account,
      ]
    }

    func readData(for item: KeychainItem) -> KeychainRawReadResult {
      var query = baseQuery(for: item)
      query[kSecReturnData as String] = true
      var result: CFTypeRef?
      let status = Int32(SecItemCopyMatching(query as CFDictionary, &result))
      if status == KeychainOSStatus.success {
        guard let data = result as? Data else {
          return .failure(KeychainOSStatus.decode)
        }
        return .success(data)
      }
      return .failure(status)
    }

    func updateData(for item: KeychainItem, data: Data) -> Int32 {
      let update: [String: Any] = [kSecValueData as String: data]
      return Int32(SecItemUpdate(baseQuery(for: item) as CFDictionary, update as CFDictionary))
    }

    func addData(for item: KeychainItem, data: Data) -> Int32 {
      var add = baseQuery(for: item)
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      return Int32(SecItemAdd(add as CFDictionary, nil))
    }

    func deleteItem(_ item: KeychainItem) -> Int32 {
      Int32(SecItemDelete(baseQuery(for: item) as CFDictionary))
    }
  }
#endif

enum KeychainDefaultBackend {
  static func make() -> any KeychainBackend {
    #if canImport(Security)
      SecurityKeychainBackend()
    #else
      UnavailableKeychainBackend()
    #endif
  }
}

/// Linux-only test fallback; macOS builds use `SecurityKeychainBackend`.
struct UnavailableKeychainBackend: KeychainBackend {
  func readData(for item: KeychainItem) -> KeychainRawReadResult {
    .failure(KeychainOSStatus.notAvailable)
  }

  func updateData(for item: KeychainItem, data: Data) -> Int32 {
    KeychainOSStatus.notAvailable
  }

  func addData(for item: KeychainItem, data: Data) -> Int32 {
    KeychainOSStatus.notAvailable
  }

  func deleteItem(_ item: KeychainItem) -> Int32 {
    KeychainOSStatus.notAvailable
  }
}

/// Serializes legacy Keychain operations, coalesces concurrent identical reads in flight,
/// and pauses automatic prompt-capable retries after denial/cancel or another Keychain failure
/// until an explicit recovery call. It never stores credentials beyond an in-flight read.
final class KeychainAccessCoordinator: @unchecked Sendable {
  static let shared = KeychainAccessCoordinator()

  private struct ItemState {
    var blockedError: KeychainAccessError?
    var lastError: KeychainAccessError?
  }

  private final class ReadFlight {
    var result: KeychainReadOutcome?
  }

  private enum ActiveOperation {
    case read(KeychainItem)
    case write(KeychainItem)
  }

  private let condition = NSCondition()
  private var itemStates: [KeychainItem: ItemState] = [:]
  private var activeOperation: ActiveOperation?
  private var readFlights: [KeychainItem: ReadFlight] = [:]

  init() {}

  func read(item: KeychainItem, using backend: any KeychainBackend) -> KeychainReadOutcome {
    condition.lock()
    while true {
      if let blocked = itemStates[item]?.blockedError {
        condition.unlock()
        return .failed(blocked)
      }
      if let flight = readFlights[item] {
        while flight.result == nil {
          condition.wait()
        }
        let result = flight.result ?? .failed(.unexpectedStatus(-1))
        condition.unlock()
        return result
      }
      if activeOperation == nil {
        let flight = ReadFlight()
        readFlights[item] = flight
        activeOperation = .read(item)
        condition.unlock()
        let outcome = Self.readOutcome(from: backend.readData(for: item))
        condition.lock()
        record(readOutcome: outcome, for: item)
        flight.result = outcome
        readFlights.removeValue(forKey: item)
        activeOperation = nil
        condition.broadcast()
        condition.unlock()
        return outcome
      }
      condition.wait()
    }
  }

  func save(item: KeychainItem, data: Data, using backend: any KeychainBackend)
    -> KeychainWriteOutcome
  {
    if let blocked = acquireWrite(item: item) {
      return .failed(blocked)
    }
    let updateStatus = backend.updateData(for: item, data: data)
    let outcome: KeychainWriteOutcome
    if updateStatus == KeychainOSStatus.success {
      outcome = .success
    } else if updateStatus == KeychainOSStatus.itemNotFound {
      outcome = Self.writeOutcome(from: backend.addData(for: item, data: data))
    } else {
      outcome = .failed(
        KeychainAccessError(status: updateStatus) ?? .unexpectedStatus(updateStatus))
    }
    finishWrite(item: item, outcome: outcome)
    return outcome
  }

  func delete(item: KeychainItem, using backend: any KeychainBackend) -> KeychainWriteOutcome {
    if let blocked = acquireWrite(item: item) {
      return .failed(blocked)
    }
    let status = backend.deleteItem(item)
    let outcome: KeychainWriteOutcome
    if status == KeychainOSStatus.success || status == KeychainOSStatus.itemNotFound {
      outcome = .success
    } else {
      outcome = .failed(KeychainAccessError(status: status) ?? .unexpectedStatus(status))
    }
    finishWrite(item: item, outcome: outcome)
    return outcome
  }

  func lastError(for item: KeychainItem) -> KeychainAccessError? {
    condition.lock()
    defer { condition.unlock() }
    return itemStates[item]?.lastError
  }

  func blockedError(for item: KeychainItem) -> KeychainAccessError? {
    condition.lock()
    defer { condition.unlock() }
    return itemStates[item]?.blockedError
  }

  func requiresRecovery(for item: KeychainItem) -> Bool {
    condition.lock()
    defer { condition.unlock() }
    return itemStates[item]?.blockedError != nil
  }

  /// Explicit user recovery only: permits the next operation to prompt/try again.
  func recover(_ item: KeychainItem) {
    condition.lock()
    clearState(for: item)
    condition.broadcast()
    condition.unlock()
  }

  func recoverAll() {
    condition.lock()
    for item in Array(itemStates.keys) {
      clearState(for: item)
    }
    condition.broadcast()
    condition.unlock()
  }

  func recordLocalError(_ error: KeychainAccessError, for item: KeychainItem) {
    condition.lock()
    record(error: error, for: item)
    condition.unlock()
  }

  private func acquireWrite(item: KeychainItem) -> KeychainAccessError? {
    condition.lock()
    defer { condition.unlock() }
    while true {
      if let blocked = itemStates[item]?.blockedError {
        return blocked
      }
      if activeOperation == nil {
        activeOperation = .write(item)
        return nil
      }
      condition.wait()
    }
  }

  private func finishWrite(item: KeychainItem, outcome: KeychainWriteOutcome) {
    condition.lock()
    record(writeOutcome: outcome, for: item)
    activeOperation = nil
    condition.broadcast()
    condition.unlock()
  }

  private func clearState(for item: KeychainItem) {
    guard var state = itemStates[item] else { return }
    state.blockedError = nil
    state.lastError = nil
    itemStates[item] = state
  }

  private func record(readOutcome outcome: KeychainReadOutcome, for item: KeychainItem) {
    switch outcome {
    case .found, .notFound:
      clearState(for: item)
    case .failed(let error):
      record(error: error, for: item)
    }
  }

  private func record(writeOutcome outcome: KeychainWriteOutcome, for item: KeychainItem) {
    switch outcome {
    case .success:
      clearState(for: item)
    case .failed(let error):
      record(error: error, for: item)
    }
  }

  private func record(error: KeychainAccessError, for item: KeychainItem) {
    var state = itemStates[item] ?? ItemState(blockedError: nil, lastError: nil)
    state.lastError = error
    if error.requiresExplicitRecovery {
      state.blockedError = error
    }
    itemStates[item] = state
  }

  private static func readOutcome(from raw: KeychainRawReadResult) -> KeychainReadOutcome {
    if raw.status == KeychainOSStatus.success {
      guard let data = raw.data else {
        return .failed(.invalidStoredData)
      }
      return .found(data)
    }
    if raw.status == KeychainOSStatus.itemNotFound {
      return .notFound
    }
    let error = KeychainAccessError(status: raw.status) ?? .unexpectedStatus(raw.status)
    return .failed(error)
  }

  private static func writeOutcome(from status: Int32) -> KeychainWriteOutcome {
    if status == KeychainOSStatus.success {
      return .success
    }
    let error = KeychainAccessError(status: status) ?? .unexpectedStatus(status)
    return .failed(error)
  }
}

/// OpenCode API key in the user's Keychain, preserving the v0.0.2 service and account names.
enum OpenCodeKeyStore {
  static let service = "app.openfall.desktop"
  static let account = "OpenCode key"
  static var item: KeychainItem { KeychainItem(service: service, account: account) }

  static func load() -> String? {
    loadResult().value
  }

  static func loadResult(
    backend: any KeychainBackend = KeychainDefaultBackend.make(),
    coordinator: KeychainAccessCoordinator = KeychainAccessCoordinator.shared
  ) -> KeychainValueResult<String> {
    switch coordinator.read(item: item, using: backend) {
    case .notFound:
      return .notFound
    case .failed(let error):
      return .failed(error)
    case .found(let data):
      guard let value = String(data: data, encoding: .utf8) else {
        coordinator.recordLocalError(.invalidStoredData, for: item)
        return .failed(.invalidStoredData)
      }
      return .found(value)
    }
  }

  static func save(_ key: String) -> Bool {
    saveResult(key).isSuccess
  }

  @discardableResult
  static func saveResult(
    _ key: String,
    backend: any KeychainBackend = KeychainDefaultBackend.make(),
    coordinator: KeychainAccessCoordinator = KeychainAccessCoordinator.shared
  ) -> KeychainWriteResult {
    switch coordinator.save(item: item, data: Data(key.utf8), using: backend) {
    case .success:
      return .success
    case .failed(let error):
      return .failed(error)
    }
  }

  static func remove() {
    _ = removeResult()
  }

  @discardableResult
  static func removeResult(
    backend: any KeychainBackend = KeychainDefaultBackend.make(),
    coordinator: KeychainAccessCoordinator = KeychainAccessCoordinator.shared
  ) -> KeychainWriteResult {
    switch coordinator.delete(item: item, using: backend) {
    case .success:
      return .success
    case .failed(let error):
      return .failed(error)
    }
  }

  static var lastError: KeychainAccessError? {
    KeychainAccessCoordinator.shared.lastError(for: item)
  }

  static var needsRecovery: Bool {
    KeychainAccessCoordinator.shared.requiresRecovery(for: item)
  }

  /// Explicit user recovery only. Does not modify, delete, or recreate the Keychain item.
  static func recover() {
    KeychainAccessCoordinator.shared.recover(item)
  }
}

/// Per-profile ChatGPT OAuth token bundles stored strictly in Keychain, never in UserDefaults or UI state.
final class ChatGPTKeychainStore: SIWCCredentialStore, Sendable {
  static let service = "app.openfall.desktop.chatgpt"

  private let backend: any KeychainBackend
  private let coordinator: KeychainAccessCoordinator

  init(
    backend: any KeychainBackend = KeychainDefaultBackend.make(),
    coordinator: KeychainAccessCoordinator = KeychainAccessCoordinator.shared
  ) {
    self.backend = backend
    self.coordinator = coordinator
  }

  static func account(profileID: String) -> String {
    ProviderAccountRef(provider: .chatGPT, accountID: profileID).profileKey
  }

  static func item(profileID: String) -> KeychainItem {
    KeychainItem(service: service, account: account(profileID: profileID))
  }

  func loadTokens(profileID: String) -> SIWCTokenBundle? {
    loadTokensResult(profileID: profileID).value
  }

  func loadTokensResult(profileID: String) -> KeychainValueResult<SIWCTokenBundle> {
    let item = Self.item(profileID: profileID)
    switch coordinator.read(item: item, using: backend) {
    case .notFound:
      return .notFound
    case .failed(let error):
      return .failed(error)
    case .found(let data):
      do {
        let bundle = try JSONDecoder().decode(SIWCTokenBundle.self, from: data)
        return .found(bundle)
      } catch {
        coordinator.recordLocalError(.invalidStoredData, for: item)
        return .failed(.invalidStoredData)
      }
    }
  }

  @discardableResult
  func saveTokens(_ bundle: SIWCTokenBundle, profileID: String) -> Bool {
    saveTokensResult(bundle, profileID: profileID).isSuccess
  }

  @discardableResult
  func saveTokensResult(_ bundle: SIWCTokenBundle, profileID: String) -> KeychainWriteResult {
    let item = Self.item(profileID: profileID)
    guard let data = try? JSONEncoder().encode(bundle) else {
      coordinator.recordLocalError(.invalidStoredData, for: item)
      return .failed(.invalidStoredData)
    }
    switch coordinator.save(item: item, data: data, using: backend) {
    case .success:
      return .success
    case .failed(let error):
      return .failed(error)
    }
  }

  func removeTokens(profileID: String) {
    _ = removeTokensResult(profileID: profileID)
  }

  @discardableResult
  func removeTokensResult(profileID: String) -> KeychainWriteResult {
    let item = Self.item(profileID: profileID)
    switch coordinator.delete(item: item, using: backend) {
    case .success:
      return .success
    case .failed(let error):
      return .failed(error)
    }
  }

  func lastKeychainError(profileID: String) -> KeychainAccessError? {
    coordinator.lastError(for: Self.item(profileID: profileID))
  }

  func requiresKeychainRecovery(profileID: String) -> Bool {
    coordinator.requiresRecovery(for: Self.item(profileID: profileID))
  }

  /// Explicit user recovery only: clears the prompt gate without touching the stored item.
  func recoverKeychainAccess(profileID: String) {
    coordinator.recover(Self.item(profileID: profileID))
  }

  func recoverAllKeychainAccess() {
    coordinator.recoverAll()
  }

  static func sharedLastKeychainError(profileID: String) -> KeychainAccessError? {
    KeychainAccessCoordinator.shared.lastError(for: item(profileID: profileID))
  }

  static func sharedRequiresKeychainRecovery(profileID: String) -> Bool {
    KeychainAccessCoordinator.shared.requiresRecovery(for: item(profileID: profileID))
  }

  static func sharedRecoverKeychainAccess(profileID: String) {
    KeychainAccessCoordinator.shared.recover(item(profileID: profileID))
  }

  static func sharedRecoverAllKeychainAccess() {
    KeychainAccessCoordinator.shared.recoverAll()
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
    static let pendingChatGPTCleanup = "siwc.pendingChatGPTCleanup.v1"
    static let hasMigratedLegacyModel = "provider.migratedLegacyModel.v1"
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

  /// Opaque non-secret JSON for durable ChatGPT Keychain cleanup tombstones owned by
  /// ProviderController. Credentials, tokens, and Keychain error payloads are never stored here.
  var pendingChatGPTCleanupData: Data? {
    get { defaults.data(forKey: Keys.pendingChatGPTCleanup) }
    set {
      if let newValue {
        defaults.set(newValue, forKey: Keys.pendingChatGPTCleanup)
      } else {
        defaults.removeObject(forKey: Keys.pendingChatGPTCleanup)
      }
    }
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
