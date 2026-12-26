import Dispatch
import Foundation
import OpenfallCore

@MainActor
@main
struct KeychainAccessTests {
  private static var passed = 0

  private static func check(_ condition: Bool, _ label: String, file: StaticString = #file, line: UInt = #line) {
    if condition {
      passed += 1
    } else {
      fatalError("FAIL [\(file):\(line)] \(label)")
    }
  }

  private static func checkEqual<T: Equatable>(
    _ actual: T, _ expected: T, _ label: String,
    file: StaticString = #file, line: UInt = #line
  ) {
    if actual != expected {
      fatalError("FAIL [\(file):\(line)] \(label): got \(actual), expected \(expected)")
    }
    passed += 1
  }

  private static func require<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { fatalError("FAIL \(label): missing value") }
    return value
  }

  static func main() throws {
    testIdentityAndQueryShape()
    try testOpenCodeRoundTripPreservesItemAndDoesNotCache()
    try testChatGPTRoundTripInvalidDataAndExistingTokens()
    testErrorClassificationIsDistinctAndSafe()
    testDenialAndCancellationStopLoopsUntilRecovery()
    testUpdateDeniedDoesNotAddOrDeleteExistingItem()
    testDeleteDeniedPreservesExistingItemAndBlocksRetry()
    testConcurrentIdenticalReadsCoalesceWithoutPersistentCache()
    testConcurrentFailedReadsShareFailureAndBlock()
    testDifferentItemsAreSerialized()
    testInvalidStoredDataDoesNotBlockOrDelete()
    testPendingCleanupPreferenceDataRoundTrips()
    print("KeychainAccessTests: \(passed) assertions passed")
  }

  // MARK: - Fake backend

  private final class FakeKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [KeychainItem: Data] = [:]
    private var readStatuses: [Int32] = []
    private var updateStatuses: [Int32] = []
    private var addStatuses: [Int32] = []
    private var deleteStatuses: [Int32] = []
    private var readCalls = 0
    private var updateCalls = 0
    private var addCalls = 0
    private var deleteCalls = 0
    private var lastItem: KeychainItem?
    private var recordedItems: [KeychainItem] = []

    func seed(_ data: Data, for item: KeychainItem) {
      lock.lock()
      stored[item] = data
      lock.unlock()
    }

    func data(for item: KeychainItem) -> Data? {
      lock.lock()
      defer { lock.unlock() }
      return stored[item]
    }

    func enqueueReadStatus(_ status: Int32) {
      lock.lock()
      readStatuses.append(status)
      lock.unlock()
    }

    func enqueueUpdateStatus(_ status: Int32) {
      lock.lock()
      updateStatuses.append(status)
      lock.unlock()
    }

    func enqueueAddStatus(_ status: Int32) {
      lock.lock()
      addStatuses.append(status)
      lock.unlock()
    }

    func enqueueDeleteStatus(_ status: Int32) {
      lock.lock()
      deleteStatuses.append(status)
      lock.unlock()
    }

    var counts: (read: Int, update: Int, add: Int, delete: Int) {
      lock.lock()
      defer { lock.unlock() }
      return (readCalls, updateCalls, addCalls, deleteCalls)
    }

    var itemsSeen: [KeychainItem] {
      lock.lock()
      defer { lock.unlock() }
      return recordedItems
    }

    var mostRecentItem: KeychainItem? {
      lock.lock()
      defer { lock.unlock() }
      return lastItem
    }

    func readData(for item: KeychainItem) -> KeychainRawReadResult {
      lock.lock()
      readCalls += 1
      lastItem = item
      recordedItems.append(item)
      if !readStatuses.isEmpty {
        let status = readStatuses.removeFirst()
        lock.unlock()
        return .failure(status)
      }
      let data = stored[item]
      lock.unlock()
      if let data { return .success(data) }
      return .failure(KeychainOSStatus.itemNotFound)
    }

    func updateData(for item: KeychainItem, data: Data) -> Int32 {
      lock.lock()
      updateCalls += 1
      lastItem = item
      recordedItems.append(item)
      if !updateStatuses.isEmpty {
        let status = updateStatuses.removeFirst()
        lock.unlock()
        return status
      }
      guard stored[item] != nil else {
        lock.unlock()
        return KeychainOSStatus.itemNotFound
      }
      stored[item] = data
      lock.unlock()
      return KeychainOSStatus.success
    }

    func addData(for item: KeychainItem, data: Data) -> Int32 {
      lock.lock()
      addCalls += 1
      lastItem = item
      recordedItems.append(item)
      if !addStatuses.isEmpty {
        let status = addStatuses.removeFirst()
        lock.unlock()
        return status
      }
      guard stored[item] == nil else {
        lock.unlock()
        return KeychainOSStatus.duplicateItem
      }
      stored[item] = data
      lock.unlock()
      return KeychainOSStatus.success
    }

    func deleteItem(_ item: KeychainItem) -> Int32 {
      lock.lock()
      deleteCalls += 1
      lastItem = item
      recordedItems.append(item)
      if !deleteStatuses.isEmpty {
        let status = deleteStatuses.removeFirst()
        lock.unlock()
        return status
      }
      guard stored[item] != nil else {
        lock.unlock()
        return KeychainOSStatus.itemNotFound
      }
      stored.removeValue(forKey: item)
      lock.unlock()
      return KeychainOSStatus.success
    }
  }

  private final class BlockingReadBackend: KeychainBackend, @unchecked Sendable {
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private var readCalls = 0
    private let firstResult: KeychainRawReadResult
    private let laterResult: KeychainRawReadResult

    init(first: KeychainRawReadResult, later: KeychainRawReadResult) {
      self.firstResult = first
      self.laterResult = later
    }

    var reads: Int {
      lock.lock()
      defer { lock.unlock() }
      return readCalls
    }

    func readData(for item: KeychainItem) -> KeychainRawReadResult {
      lock.lock()
      readCalls += 1
      let call = readCalls
      lock.unlock()
      if call == 1 {
        entered.signal()
        _ = release.wait(timeout: .now() + 5)
        return firstResult
      }
      return laterResult
    }

    func updateData(for item: KeychainItem, data: Data) -> Int32 { KeychainOSStatus.notAvailable }
    func addData(for item: KeychainItem, data: Data) -> Int32 { KeychainOSStatus.notAvailable }
    func deleteItem(_ item: KeychainItem) -> Int32 { KeychainOSStatus.notAvailable }
  }

  private final class SerializationProbeBackend: KeychainBackend, @unchecked Sendable {
    let firstEntered = DispatchSemaphore(value: 0)
    let releaseFirst = DispatchSemaphore(value: 0)

    private let lock = NSLock()
    private var readCalls = 0
    private var active = 0
    private var maxActive = 0

    var calls: Int {
      lock.lock()
      defer { lock.unlock() }
      return readCalls
    }

    var peakConcurrency: Int {
      lock.lock()
      defer { lock.unlock() }
      return maxActive
    }

    func readData(for item: KeychainItem) -> KeychainRawReadResult {
      lock.lock()
      readCalls += 1
      let call = readCalls
      active += 1
      maxActive = max(maxActive, active)
      lock.unlock()

      if call == 1 {
        firstEntered.signal()
        _ = releaseFirst.wait(timeout: .now() + 5)
      }

      lock.lock()
      active -= 1
      lock.unlock()
      return .success(Data(item.account.utf8))
    }

    func updateData(for item: KeychainItem, data: Data) -> Int32 { KeychainOSStatus.notAvailable }
    func addData(for item: KeychainItem, data: Data) -> Int32 { KeychainOSStatus.notAvailable }
    func deleteItem(_ item: KeychainItem) -> Int32 { KeychainOSStatus.notAvailable }
  }

  private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<Result>(_ body: (inout Value) -> Result) -> Result {
      lock.lock()
      defer { lock.unlock() }
      return body(&value)
    }
  }

  // MARK: - Tests

  private static func testIdentityAndQueryShape() {
    let openCode = OpenCodeKeyStore.item
    checkEqual(openCode.service, "app.openfall.desktop", "OpenCode service preserved")
    checkEqual(openCode.account, "OpenCode key", "OpenCode account preserved")

    let profileID = "profile-fixture-123"
    let chatGPT = ChatGPTKeychainStore.item(profileID: profileID)
    checkEqual(chatGPT.service, "app.openfall.desktop.chatgpt", "ChatGPT service preserved")
    checkEqual(
      chatGPT.account,
      ProviderAccountRef(provider: .chatGPT, accountID: profileID).profileKey,
      "ChatGPT account uses preserved per-profile key derivation")
  }

  private static func testOpenCodeRoundTripPreservesItemAndDoesNotCache() throws {
    let backend = FakeKeychainBackend()
    let coordinator = KeychainAccessCoordinator()
    let item = OpenCodeKeyStore.item

    checkEqual(
      OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
      .notFound,
      "missing OpenCode key is notFound")
    checkEqual(backend.counts.read, 1, "missing load calls read once")
    checkEqual(backend.counts.update, 0, "missing load does not write")

    let secret = "sk-fixture-never-print-this-key"
    checkEqual(
      OpenCodeKeyStore.saveResult(secret, backend: backend, coordinator: coordinator),
      .success,
      "OpenCode save adds when missing")
    checkEqual(backend.counts.update, 1, "save tries update before add")
    checkEqual(backend.counts.add, 1, "save adds only after notFound")
    checkEqual(backend.data(for: item), Data(secret.utf8), "stored data matches save")
    check(backend.itemsSeen.allSatisfy { $0 == item }, "all operations use preserved item identity")

    checkEqual(
      OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
      .found(secret),
      "OpenCode load returns saved value")
    checkEqual(backend.counts.read, 2, "load calls backend once")
    checkEqual(
      OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
      .found(secret),
      "sequential load returns saved value")
    checkEqual(backend.counts.read, 3, "no token/key cache retains values after completion")

    let oldData = backend.data(for: item)
    checkEqual(
      OpenCodeKeyStore.saveResult(secret + "-2", backend: backend, coordinator: coordinator),
      .success,
      "saving existing item succeeds")
    checkEqual(backend.counts.add, 1, "existing item update does not add/recreate")
    checkEqual(backend.counts.delete, 0, "updating existing item never deletes")
    checkEqual(backend.data(for: item), Data((secret + "-2").utf8), "existing item data updated in place")
    check(oldData != backend.data(for: item), "update changed data")

    checkEqual(
      OpenCodeKeyStore.removeResult(backend: backend, coordinator: coordinator),
      .success,
      "remove existing item succeeds")
    checkEqual(backend.data(for: item), nil, "remove deletes item")
    checkEqual(
      OpenCodeKeyStore.removeResult(backend: backend, coordinator: coordinator),
      .success,
      "removing a missing item is idempotent")
    checkEqual(backend.counts.delete, 2, "remove calls backend once per explicit call")
  }

  private static func testChatGPTRoundTripInvalidDataAndExistingTokens() throws {
    let backend = FakeKeychainBackend()
    let coordinator = KeychainAccessCoordinator()
    let store = ChatGPTKeychainStore(backend: backend, coordinator: coordinator)
    let profileID = "chatgpt-profile-fixture"
    let item = ChatGPTKeychainStore.item(profileID: profileID)
    let bundle = SIWCTokenBundle(
      accessToken: "access-fixture-secret",
      refreshToken: "refresh-fixture-secret",
      idToken: "id-fixture-secret",
      expiresAt: Date(timeIntervalSince1970: 2_000_000_000),
      scope: "openid offline_access",
      tokenType: "Bearer",
      earliestRefreshAt: Date(timeIntervalSince1970: 1_900_000_000))

    checkEqual(store.loadTokensResult(profileID: profileID), .notFound, "missing tokens are notFound")
    checkEqual(store.loadTokens(profileID: profileID), nil, "legacy load returns nil for notFound")
    checkEqual(backend.counts.read, 2, "legacy load uses shared coordinator/backend")

    checkEqual(store.saveTokensResult(bundle, profileID: profileID), .success, "token save succeeds")
    checkEqual(backend.counts.update, 1, "token save tries update first")
    checkEqual(backend.counts.add, 1, "token save adds after itemNotFound")
    checkEqual(backend.mostRecentItem, item, "token store uses preserved service/account")

    let storedData = backend.data(for: item)
    check(storedData != nil, "token bundle stored in Keychain backend")
    let decoded = try JSONDecoder().decode(SIWCTokenBundle.self, from: storedData!)
    checkEqual(decoded, bundle, "stored token bundle round-trips")

    checkEqual(store.loadTokensResult(profileID: profileID), .found(bundle), "saved token bundle loads")
    checkEqual(store.loadTokens(profileID: profileID), bundle, "legacy token load returns bundle")
    checkEqual(backend.counts.read, 4, "every load re-reads backend; no persistent bundle cache")

    let beforeUpdateCounts = backend.counts
    checkEqual(store.saveTokensResult(bundle, profileID: profileID), .success, "token update succeeds")
    checkEqual(backend.counts.update, beforeUpdateCounts.update + 1, "token update uses update in place")
    checkEqual(backend.counts.add, beforeUpdateCounts.add, "updating tokens does not add or recreate item")
    checkEqual(backend.counts.delete, 0, "updating tokens does not delete item")
    let updatedData = try require(backend.data(for: item), "updated token data exists")
    checkEqual(
      try JSONDecoder().decode(SIWCTokenBundle.self, from: updatedData), bundle,
      "updated token item preserves bundle semantics")

    let malformed = Data("{\"not\":\"a token bundle\"}".utf8)
    backend.seed(malformed, for: item)
    checkEqual(store.loadTokens(profileID: profileID), nil, "malformed data is nil via legacy API")
    checkEqual(
      store.loadTokensResult(profileID: profileID),
      .failed(.invalidStoredData),
      "malformed data has distinct typed error")
    checkEqual(backend.data(for: item), malformed, "malformed data is left untouched")
    checkEqual(backend.counts.delete, 0, "malformed data is never deleted automatically")
    checkEqual(store.lastKeychainError(profileID: profileID), .invalidStoredData, "last error is observable")
    checkEqual(store.requiresKeychainRecovery(profileID: profileID), false, "decode error does not block keychain")
    store.recoverKeychainAccess(profileID: profileID)
    checkEqual(store.lastKeychainError(profileID: profileID), nil, "explicit recovery clears decode error state")

    checkEqual(
      store.removeTokensResult(profileID: profileID),
      .success,
      "remove malformed token item works")
    checkEqual(backend.data(for: item), nil, "remove deletes token item")
  }

  private static func testErrorClassificationIsDistinctAndSafe() {
    let secret = "super-secret-fixture-value"
    check(KeychainAccessError(status: KeychainOSStatus.success) == nil, "success is not an error")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.itemNotFound), .itemNotFound, "itemNotFound mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.userCanceled), .userCanceled, "userCanceled mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.authFailed), .authorizationDenied, "authFailed mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.noAccessForItem), .authorizationDenied, "noAccess mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.aclNotSimple), .authorizationDenied, "acl mapped")
    checkEqual(
      KeychainAccessError(status: KeychainOSStatus.interactionNotAllowed),
      .interactionNotAllowed,
      "interactionNotAllowed mapped")
    checkEqual(
      KeychainAccessError(status: KeychainOSStatus.missingEntitlement),
      .missingEntitlement,
      "missingEntitlement mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.notAvailable), .notAvailable, "notAvailable mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.noSuchKeychain), .notAvailable, "noSuchKeychain mapped")
    checkEqual(
      KeychainAccessError(status: KeychainOSStatus.duplicateItem),
      .duplicateItem,
      "duplicateItem mapped")
    checkEqual(KeychainAccessError(status: KeychainOSStatus.decode), .invalidStoredData, "decode mapped")

    let unknown = KeychainAccessError(status: -999)
    checkEqual(unknown, .unexpectedStatus(-999), "unknown OSStatus preserved safely")
    check(unknown?.requiresExplicitRecovery == true, "unknown status blocks automatic retry")
    check(KeychainAccessError.itemNotFound.requiresExplicitRecovery == false, "notFound does not block")
    check(KeychainAccessError.duplicateItem.requiresExplicitRecovery == false, "duplicate does not block")
    check(KeychainAccessError.invalidStoredData.requiresExplicitRecovery == false, "decode error does not block")
    check(KeychainAccessError.userCanceled.isCancellationOrDenial, "cancel is cancellation")
    check(KeychainAccessError.authorizationDenied.isCancellationOrDenial, "denied is denial")
    check(!KeychainAccessError.interactionNotAllowed.isCancellationOrDenial, "interaction error is distinct")

    let errors: [KeychainAccessError] = [
      .itemNotFound, .userCanceled, .authorizationDenied, .interactionNotAllowed,
      .missingEntitlement, .notAvailable, .duplicateItem, .invalidStoredData,
      .unexpectedStatus(-999),
    ]
    var messages = Set<String>()
    for error in errors {
      let message = error.safeMessage
      check(!message.isEmpty, "safe message nonempty")
      check(!message.contains(secret), "safe message never contains secret")
      check(error.description == message && error.debugDescription == message, "descriptions stay safe")
      check(error.errorDescription == message, "localized message stays safe")
      check(messages.insert(message).inserted, "distinct errors have distinct safe messages")
    }
  }

  private static func testDenialAndCancellationStopLoopsUntilRecovery() {
    for status in [KeychainOSStatus.userCanceled, KeychainOSStatus.authFailed] {
      let backend = FakeKeychainBackend()
      let coordinator = KeychainAccessCoordinator()
      let item = OpenCodeKeyStore.item
      backend.enqueueReadStatus(status)

      let expected: KeychainAccessError = status == KeychainOSStatus.userCanceled
        ? .userCanceled : .authorizationDenied
      checkEqual(
        OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
        .failed(expected),
        "first denied/cancelled load reports typed failure")
      checkEqual(backend.counts.read, 1, "first failure reached backend once")
      checkEqual(
        OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
        .failed(expected),
        "second load is suppressed with same failure")
      checkEqual(backend.counts.read, 1, "suppressed load does not call Security again")
      checkEqual(
        OpenCodeKeyStore.saveResult("sk-not-stored", backend: backend, coordinator: coordinator),
        .failed(expected),
        "write is suppressed after denial/cancel")
      checkEqual(backend.counts.update, 0, "suppressed save does not call Security")
      checkEqual(
        OpenCodeKeyStore.removeResult(backend: backend, coordinator: coordinator),
        .failed(expected),
        "delete is suppressed after denial/cancel")
      checkEqual(backend.counts.delete, 0, "suppressed delete does not call Security")
      checkEqual(coordinator.lastError(for: item), expected, "last error recorded")
      checkEqual(coordinator.requiresRecovery(for: item), true, "recovery required")

      coordinator.recover(item)
      checkEqual(coordinator.requiresRecovery(for: item), false, "recovery clears gate")
      checkEqual(coordinator.lastError(for: item), nil, "recovery clears error state")
      checkEqual(
        OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
        .notFound,
        "explicit recovery allows next Keychain attempt")
      checkEqual(backend.counts.read, 2, "recovered load calls backend exactly once more")
    }

    let backend = FakeKeychainBackend()
    let coordinator = KeychainAccessCoordinator()
    let store = ChatGPTKeychainStore(backend: backend, coordinator: coordinator)
    let profileID = "chatgpt-denied-fixture"
    backend.enqueueReadStatus(KeychainOSStatus.authFailed)
    checkEqual(
      store.loadTokensResult(profileID: profileID),
      .failed(.authorizationDenied),
      "ChatGPT denial classified")
    checkEqual(store.loadTokens(profileID: profileID), nil, "legacy ChatGPT load returns nil on denial")
    checkEqual(backend.counts.read, 1, "ChatGPT denial suppresses automatic retries")
    checkEqual(store.requiresKeychainRecovery(profileID: profileID), true, "ChatGPT recovery flag set")
    checkEqual(
      store.saveTokensResult(SIWCTokenBundle(accessToken: "secret-fixture"), profileID: profileID),
      .failed(.authorizationDenied),
      "ChatGPT save suppressed after denial")
    checkEqual(backend.counts.update, 0, "ChatGPT denied save does not touch item")
    store.recoverKeychainAccess(profileID: profileID)
    checkEqual(store.requiresKeychainRecovery(profileID: profileID), false, "ChatGPT explicit recovery clears gate")
    checkEqual(store.loadTokensResult(profileID: profileID), .notFound, "ChatGPT retry after recovery works")
    checkEqual(backend.counts.read, 2, "ChatGPT recovered load reached backend")
  }

  private static func testUpdateDeniedDoesNotAddOrDeleteExistingItem() {
    let backend = FakeKeychainBackend()
    let coordinator = KeychainAccessCoordinator()
    let item = OpenCodeKeyStore.item
    let original = Data("existing-token-fixture".utf8)
    backend.seed(original, for: item)
    backend.enqueueUpdateStatus(KeychainOSStatus.authFailed)

    checkEqual(
      OpenCodeKeyStore.saveResult("replacement", backend: backend, coordinator: coordinator),
      .failed(.authorizationDenied),
      "denied update returns typed error")
    checkEqual(backend.counts.update, 1, "update was attempted")
    checkEqual(backend.counts.add, 0, "denied update never falls through to add")
    checkEqual(backend.counts.delete, 0, "denied update never deletes existing item")
    checkEqual(backend.data(for: item), original, "existing credential preserved after denial")
    checkEqual(
      OpenCodeKeyStore.saveResult("replacement-2", backend: backend, coordinator: coordinator),
      .failed(.authorizationDenied),
      "automatic save retry blocked")
    checkEqual(backend.counts.update, 1, "blocked save does not prompt again")

    coordinator.recover(item)
    checkEqual(
      OpenCodeKeyStore.saveResult("replacement-3", backend: backend, coordinator: coordinator),
      .success,
      "explicit recovery allows save retry")
    checkEqual(backend.counts.update, 2, "recovered save updates existing item")
    checkEqual(backend.counts.add, 0, "recovered save still updates in place")
    checkEqual(backend.data(for: item), Data("replacement-3".utf8), "existing item updated in place")
  }

  private static func testDeleteDeniedPreservesExistingItemAndBlocksRetry() {
    let backend = FakeKeychainBackend()
    let coordinator = KeychainAccessCoordinator()
    let item = OpenCodeKeyStore.item
    let existing = Data("existing-key-preserved".utf8)
    backend.seed(existing, for: item)
    backend.enqueueDeleteStatus(KeychainOSStatus.userCanceled)

    checkEqual(
      OpenCodeKeyStore.removeResult(backend: backend, coordinator: coordinator),
      .failed(.userCanceled),
      "cancelled delete returns typed cancellation")
    checkEqual(backend.counts.delete, 1, "delete reached backend once")
    checkEqual(backend.data(for: item), existing, "cancelled delete preserves existing credential")
    checkEqual(
      OpenCodeKeyStore.removeResult(backend: backend, coordinator: coordinator),
      .failed(.userCanceled),
      "repeated delete is suppressed after cancellation")
    checkEqual(backend.counts.delete, 1, "suppressed delete does not prompt again")

    coordinator.recover(item)
    checkEqual(
      OpenCodeKeyStore.removeResult(backend: backend, coordinator: coordinator),
      .success,
      "explicit recovery allows delete")
    checkEqual(backend.data(for: item), nil, "recovered delete removes item")
  }

  private static func testConcurrentIdenticalReadsCoalesceWithoutPersistentCache() {
    let item = KeychainItem(service: "app.openfall.desktop", account: "OpenCode key")
    let secret = Data("coalesced-secret-fixture".utf8)
    let backend = BlockingReadBackend(first: .success(secret), later: .success(secret))
    let coordinator = KeychainAccessCoordinator()
    let outcomes = Locked<[KeychainReadOutcome]>([])
    let secondStarted = DispatchSemaphore(value: 0)
    let group = DispatchGroup()

    group.enter()
    DispatchQueue.global().async {
      let outcome = coordinator.read(item: item, using: backend)
      outcomes.withLock { $0.append(outcome) }
      group.leave()
    }
    _ = backend.entered.wait(timeout: .now() + 2)

    group.enter()
    DispatchQueue.global().async {
      secondStarted.signal()
      let outcome = coordinator.read(item: item, using: backend)
      outcomes.withLock { $0.append(outcome) }
      group.leave()
    }
    _ = secondStarted.wait(timeout: .now() + 2)
    Thread.sleep(forTimeInterval: 0.15)
    backend.release.signal()
    _ = group.wait(timeout: .now() + 5)

    let results = outcomes.withLock { $0 }
    checkEqual(results.count, 2, "both concurrent loads returned")
    check(results.allSatisfy { $0 == .found(secret) }, "both concurrent loads got the same data")
    checkEqual(backend.reads, 1, "concurrent identical loads made one Security call")

    // A later call must not reuse cached data; it must read again (and not block now).
    let third = coordinator.read(item: item, using: backend)
    checkEqual(third, .found(secret), "later load still succeeds")
    checkEqual(backend.reads, 2, "no persistent token cache: later load calls backend again")
  }

  private static func testConcurrentFailedReadsShareFailureAndBlock() {
    let item = KeychainItem(service: "app.openfall.desktop.chatgpt", account: "profile-key")
    let backend = BlockingReadBackend(
      first: .failure(KeychainOSStatus.userCanceled),
      later: .failure(KeychainOSStatus.userCanceled))
    let coordinator = KeychainAccessCoordinator()
    let outcomes = Locked<[KeychainReadOutcome]>([])
    let secondStarted = DispatchSemaphore(value: 0)
    let group = DispatchGroup()

    group.enter()
    DispatchQueue.global().async {
      let outcome = coordinator.read(item: item, using: backend)
      outcomes.withLock { $0.append(outcome) }
      group.leave()
    }
    _ = backend.entered.wait(timeout: .now() + 2)

    group.enter()
    DispatchQueue.global().async {
      secondStarted.signal()
      let outcome = coordinator.read(item: item, using: backend)
      outcomes.withLock { $0.append(outcome) }
      group.leave()
    }
    _ = secondStarted.wait(timeout: .now() + 2)
    Thread.sleep(forTimeInterval: 0.15)
    backend.release.signal()
    _ = group.wait(timeout: .now() + 5)

    let results = outcomes.withLock { $0 }
    checkEqual(results.count, 2, "both concurrent failed loads returned")
    check(results.allSatisfy { $0 == .failed(.userCanceled) }, "both got cancellation failure")
    checkEqual(backend.reads, 1, "concurrent duplicate prompt suppressed to one Security call")
    checkEqual(coordinator.requiresRecovery(for: item), true, "shared failure blocks item")
    checkEqual(
      coordinator.read(item: item, using: backend),
      .failed(.userCanceled),
      "later automatic read stays suppressed")
    checkEqual(backend.reads, 1, "suppressed read did not call Security")

    coordinator.recover(item)
    let recovered = coordinator.read(item: item, using: backend)
    checkEqual(recovered, .failed(.userCanceled), "recovered read calls backend")
    checkEqual(backend.reads, 2, "recovered read reaches backend once")
  }

  private static func testDifferentItemsAreSerialized() {
    let backend = SerializationProbeBackend()
    let coordinator = KeychainAccessCoordinator()
    let firstItem = KeychainItem(service: "app.openfall.desktop", account: "OpenCode key")
    let secondItem = KeychainItem(service: "app.openfall.desktop.chatgpt", account: "other-key")
    let outcomes = Locked<[KeychainReadOutcome]>([])
    let secondStarted = DispatchSemaphore(value: 0)
    let group = DispatchGroup()

    group.enter()
    DispatchQueue.global().async {
      let outcome = coordinator.read(item: firstItem, using: backend)
      outcomes.withLock { $0.append(outcome) }
      group.leave()
    }
    _ = backend.firstEntered.wait(timeout: .now() + 2)

    group.enter()
    DispatchQueue.global().async {
      secondStarted.signal()
      let outcome = coordinator.read(item: secondItem, using: backend)
      outcomes.withLock { $0.append(outcome) }
      group.leave()
    }
    _ = secondStarted.wait(timeout: .now() + 2)
    Thread.sleep(forTimeInterval: 0.15)
    checkEqual(backend.calls, 1, "second item waits while first Keychain call is active")
    checkEqual(backend.peakConcurrency, 1, "only one Security prompt-capable call runs at a time")
    backend.releaseFirst.signal()
    _ = group.wait(timeout: .now() + 5)

    let results = outcomes.withLock { $0 }
    checkEqual(results.count, 2, "both serialized items returned")
    checkEqual(backend.calls, 2, "second item ran after first completed")
    checkEqual(backend.peakConcurrency, 1, "operations never overlapped")
  }

  private static func testInvalidStoredDataDoesNotBlockOrDelete() {
    let backend = FakeKeychainBackend()
    let coordinator = KeychainAccessCoordinator()
    let item = OpenCodeKeyStore.item
    let malformed = Data([0xFF, 0xFE, 0xFD])
    backend.seed(malformed, for: item)

    checkEqual(
      OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
      .failed(.invalidStoredData),
      "non-UTF8 key reports invalidStoredData")
    checkEqual(backend.counts.delete, 0, "invalid data is not deleted")
    checkEqual(backend.data(for: item), malformed, "invalid data remains untouched")
    checkEqual(coordinator.requiresRecovery(for: item), false, "decode failure does not block")
    checkEqual(coordinator.lastError(for: item), .invalidStoredData, "decode failure recorded")
    checkEqual(
      OpenCodeKeyStore.loadResult(backend: backend, coordinator: coordinator),
      .failed(.invalidStoredData),
      "repeated decode failure returns same typed error")
    checkEqual(backend.counts.read, 2, "decode failure did not create a prompt gate")
    coordinator.recover(item)
    checkEqual(coordinator.lastError(for: item), nil, "explicit recovery clears recorded decode failure")
  }

  private static func testPendingCleanupPreferenceDataRoundTrips() {
    let suite = "OpenfallKeychainTests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
      fatalError("FAIL could not create isolated defaults suite")
    }
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = ProviderPreferences(defaults: defaults)
    check(preferences.pendingChatGPTCleanupData == nil, "pending cleanup data starts absent")

    let payload = Data("non-secret-cleanup-tombstone-fixture".utf8)
    preferences.pendingChatGPTCleanupData = payload
    checkEqual(
      preferences.pendingChatGPTCleanupData,
      payload,
      "pending cleanup tombstone round-trips in UserDefaults")
    let key = "siwc.pendingChatGPTCleanup.v1"
    check(defaults.data(forKey: key) == payload, "tombstone uses the versioned non-secret key")
    check(!String(decoding: payload, as: UTF8.self).contains("accessToken"), "tombstone fixture has no tokens")

    preferences.pendingChatGPTCleanupData = nil
    check(preferences.pendingChatGPTCleanupData == nil, "clearing tombstone removes stored data")
  }
}
