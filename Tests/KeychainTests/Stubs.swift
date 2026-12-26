import Foundation

// Minimal OpenfallCore stand-ins so ProviderStorage.swift can be compiled and
// exercised on Linux (and without a live Keychain) by Tests/KeychainTests/run.sh.
// These are test-only shapes; they contain no production behavior.

public enum Provider: String, CaseIterable, Codable, Sendable {
  case go = "OpenCode Go"
  case console = "Console"
  case chatGPT = "ChatGPT"

  public var isOpenCode: Bool { self == .go || self == .console }

  public static func fromLegacyRawValue(_ raw: String?) -> Provider? {
    guard let raw else { return nil }
    return Provider(rawValue: raw)
  }
}

public struct ProviderAccountRef: Equatable, Hashable, Codable, Identifiable, Sendable {
  public let provider: Provider
  public let accountID: String
  public let displayLabel: String
  public let planLabel: String?

  public init(
    provider: Provider,
    accountID: String,
    displayLabel: String? = nil,
    planLabel: String? = nil
  ) {
    self.provider = provider
    self.accountID = accountID
    self.displayLabel = displayLabel ?? provider.rawValue
    self.planLabel = planLabel
  }

  public var id: String { "\(provider.rawValue)::\(accountID)" }

  public var profileKey: String {
    let raw = "\(provider.rawValue)-\(accountID)"
    let sanitized = raw.unicodeScalars.map { scalar -> Character in
      if CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_" {
        return Character(scalar)
      }
      return "_"
    }
    return "\(String(sanitized).prefix(32))-\(accountID.count)"
  }
}

public struct SIWCTokenBundle: Codable, Equatable, Sendable {
  public let accessToken: String
  public let refreshToken: String?
  public let idToken: String?
  public let expiresAt: Date
  public let scope: String?
  public let tokenType: String?
  public let earliestRefreshAt: Date?

  public init(
    accessToken: String,
    refreshToken: String? = nil,
    idToken: String? = nil,
    expiresAt: Date = Date(timeIntervalSince1970: 0),
    scope: String? = nil,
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
}

public protocol SIWCCredentialStore: Sendable {
  func loadTokens(profileID: String) -> SIWCTokenBundle?
  @discardableResult func saveTokens(_ bundle: SIWCTokenBundle, profileID: String) -> Bool
  func removeTokens(profileID: String)
}

public struct SIWCProfile: Codable, Equatable, Sendable {
  public let id: String
  public init(id: String) { self.id = id }
}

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

public enum SIWCConfiguration {
  public static func isValidIssuedClientID(_ value: String) -> Bool { !value.isEmpty }
  public static func isValidHostID(_ value: String) -> Bool { !value.isEmpty }
}

public enum Planner {
  public static let model = "deepseek-v4.1-flash"
}

public struct ModelCatalogSnapshot: Codable, Equatable, Sendable {
  public let account: ProviderAccountRef

  public init(account: ProviderAccountRef) {
    self.account = account
  }

  public func asCached() -> ModelCatalogSnapshot { self }
}

public protocol ModelCatalogStorage: Sendable {
  func load(for account: ProviderAccountRef) -> ModelCatalogSnapshot?
  func save(_ snapshot: ModelCatalogSnapshot)
  func remove(for account: ProviderAccountRef)
}

#if os(Linux)
  extension URL {
    public static var applicationSupportDirectory: URL {
      URL(fileURLWithPath: "/tmp/openfall-keychain-tests", isDirectory: true)
    }
  }
#endif
