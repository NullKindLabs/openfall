import AppKit
import Foundation
import OpenfallCore
import SwiftUI

/// Owns privacy-center state: permission profiles, read-only/private modes, capture privacy and
/// performance policy, outgoing data previews, network activity forwarding, indicators, wipe and
/// emergency stop controls. Never holds credentials or raw screen content.
@MainActor @Observable final class PrivacyController {
  private static let policyKey = "windwake.privacy.policy.v1"

  var policy: PrivacyPolicy {
    didSet {
      guard policy != oldValue else { return }
      persist()
      onPolicyChanged?(policy)
      refreshIndicator()
    }
  }

  private(set) var outgoingPreview: OutgoingDataPreview?
  private(set) var indicator: PrivacyIndicator = PrivacyIndicatorBuilder.make(
    captureStatus: .accessibilityOnly, policy: .default)
  private(set) var lastWipeSummary: String?
  private(set) var lastEmergencyStop: Date?

  @ObservationIgnored var onPolicyChanged: ((PrivacyPolicy) -> Void)?
  @ObservationIgnored var onNetworkEntry: ((NetworkActivityEntry) -> Void)?
  @ObservationIgnored var onEmergencyStop: (() -> Void)?
  @ObservationIgnored var onWipe: ((WipeScope) -> Void)?
  @ObservationIgnored var memoryEnabledProvider: () -> Bool = { false }

  @ObservationIgnored private var lastCaptureStatus: CaptureStatus = .accessibilityOnly
  @ObservationIgnored private var lastListening = false
  @ObservationIgnored private var lastPendingApproval = false
  @ObservationIgnored private var lastPendingVisualConsent = false

  init() {
    self.policy = Self.loadPolicy()
    refreshIndicator()
  }

  var isReadOnly: Bool { policy.isReadOnly }
  var isPrivateMode: Bool { policy.privateMode }
  var activeProfile: PermissionProfile? { policy.activeProfile }

  /// Applies the current policy to the capture controller without losing callbacks.
  func apply(to capture: ScreenCaptureController) {
    capture.privacyPolicy = policy
    lastCaptureStatus = capture.status
    refreshIndicator()
  }

  func updatePolicy(_ transform: (inout PrivacyPolicy) -> Void) {
    var next = policy
    transform(&next)
    policy = next
  }

  func setReadOnly(_ enabled: Bool) {
    updatePolicy { $0.readOnlyMode = enabled }
  }

  func setPrivateMode(_ enabled: Bool) {
    updatePolicy { $0.privateMode = enabled }
    refreshIndicator()
  }

  func togglePrivateMode() {
    setPrivateMode(!policy.privateMode)
  }

  // MARK: Profiles & rules

  @discardableResult
  func addProfile(name: String = "New profile") -> PermissionProfile {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let profile = PermissionProfile(name: trimmed.isEmpty ? "Profile" : String(trimmed.prefix(40)))
    updatePolicy { policy in
      policy.profiles.append(profile)
      policy.activeProfileID = profile.id
    }
    return profile
  }

  func updateProfile(_ profile: PermissionProfile) {
    updatePolicy { policy in
      guard let index = policy.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
      policy.profiles[index] = profile
    }
  }

  func deleteProfile(id: UUID) {
    updatePolicy { policy in
      policy.profiles.removeAll { $0.id == id }
      if policy.activeProfileID == id { policy.activeProfileID = nil }
    }
  }

  func setActiveProfile(id: UUID?) {
    updatePolicy { policy in
      if let id, policy.profiles.contains(where: { $0.id == id }) {
        policy.activeProfileID = id
      } else {
        policy.activeProfileID = nil
      }
    }
  }

  func addAppRule(profileID: UUID, pattern: String, permission: PermissionLevel) {
    let normalized = AppPermissionRule.normalize(pattern)
    guard !normalized.isEmpty else { return }
    updatePolicy { policy in
      guard let index = policy.profiles.firstIndex(where: { $0.id == profileID }) else { return }
      let rule = AppPermissionRule(pattern: normalized, permission: permission)
      policy.profiles[index].appRules.removeAll {
        AppPermissionRule.normalize($0.pattern) == normalized
      }
      policy.profiles[index].appRules.append(rule)
    }
  }

  func addSiteRule(profileID: UUID, pattern: String, permission: PermissionLevel) {
    let normalized = SitePermissionRule.normalize(pattern)
    guard !normalized.isEmpty else { return }
    updatePolicy { policy in
      guard let index = policy.profiles.firstIndex(where: { $0.id == profileID }) else { return }
      let rule = SitePermissionRule(pattern: normalized, permission: permission)
      policy.profiles[index].siteRules.removeAll {
        SitePermissionRule.normalize($0.pattern) == normalized
      }
      policy.profiles[index].siteRules.append(rule)
    }
  }

  func removeAppRule(profileID: UUID, ruleID: UUID) {
    updatePolicy { policy in
      guard let index = policy.profiles.firstIndex(where: { $0.id == profileID }) else { return }
      policy.profiles[index].appRules.removeAll { $0.id == ruleID }
    }
  }

  func removeSiteRule(profileID: UUID, ruleID: UUID) {
    updatePolicy { policy in
      guard let index = policy.profiles.firstIndex(where: { $0.id == profileID }) else { return }
      policy.profiles[index].siteRules.removeAll { $0.id == ruleID }
    }
  }

  // MARK: Outgoing data preview

  func previewText(user: String, system: String = "", provider: String, modelID: String, sourceApps: [String] = []) {
    outgoingPreview = OutgoingDataPreviewBuilder.text(
      user: user, system: system,
      destination: "\(provider) · \(modelID)",
      provider: provider, modelID: modelID, sourceApps: sourceApps)
  }

  func previewVisual(
    targetAppName: String,
    width: Int, height: Int, byteCount: Int,
    provider: String, modelID: String,
    redaction: ScreenshotRedactionAttestation
  ) {
    outgoingPreview = OutgoingDataPreviewBuilder.visual(
      targetAppName: targetAppName, width: width, height: height, byteCount: byteCount,
      destination: "\(provider) · \(modelID)", provider: provider, modelID: modelID,
      redaction: redaction)
  }

  func previewSearch(query: String) {
    outgoingPreview = OutgoingDataPreviewBuilder.search(query: query)
  }

  func previewURL(_ url: URL) {
    outgoingPreview = OutgoingDataPreviewBuilder.url(url)
  }

  func showPreview(_ preview: OutgoingDataPreview?) {
    outgoingPreview = preview
  }

  func clearOutgoingPreview() {
    outgoingPreview = nil
  }

  // MARK: Network activity

  func recordNetwork(
    host: String,
    method: String = "POST",
    purpose: NetworkPurpose,
    taskID: UUID? = nil,
    accountLabel: String? = nil,
    bytesOut: Int? = nil,
    statusCode: Int? = nil,
    outcome: String = ""
  ) {
    let entry = NetworkActivityEntry(
      host: host, method: method, purpose: purpose, taskID: taskID,
      accountLabel: accountLabel, bytesOut: bytesOut, statusCode: statusCode, outcome: outcome)
    onNetworkEntry?(entry)
  }

  func recordNetwork(
    url: URL,
    method: String = "GET",
    purpose: NetworkPurpose,
    taskID: UUID? = nil,
    statusCode: Int? = nil,
    outcome: String = ""
  ) {
    let entry = NetworkActivityEntry(
      host: url.host() ?? "unknown", method: method, purpose: purpose, taskID: taskID,
      statusCode: statusCode, outcome: outcome)
    onNetworkEntry?(entry)
  }

  // MARK: Indicators & emergency controls

  func refreshIndicator(
    captureStatus: CaptureStatus? = nil,
    isListening: Bool? = nil,
    hasPendingApproval: Bool? = nil,
    hasPendingVisualConsent: Bool? = nil
  ) {
    if let captureStatus { lastCaptureStatus = captureStatus }
    if let isListening { lastListening = isListening }
    if let hasPendingApproval { lastPendingApproval = hasPendingApproval }
    if let hasPendingVisualConsent { lastPendingVisualConsent = hasPendingVisualConsent }
    indicator = PrivacyIndicatorBuilder.make(
      captureStatus: lastCaptureStatus,
      policy: policy,
      isListening: lastListening,
      hasPendingApproval: lastPendingApproval,
      hasPendingVisualConsent: lastPendingVisualConsent,
      memoryEnabled: memoryEnabledProvider())
  }

  func refreshIndicator(from capture: ScreenCaptureController, isListening: Bool = false) {
    refreshIndicator(captureStatus: capture.status, isListening: isListening)
  }

  func emergencyStop() {
    onEmergencyStop?()
    lastEmergencyStop = Date()
    refreshIndicator()
  }

  func requestWipe(_ scope: WipeScope) {
    guard !scope.isEmpty else { return }
    onWipe?(scope)
    lastWipeSummary = "Wiped: \(scope.summary)"
    outgoingPreview = nil
    refreshIndicator()
  }

  // MARK: Persistence

  private static func loadPolicy() -> PrivacyPolicy {
    guard let data = UserDefaults.standard.data(forKey: policyKey),
      let decoded = try? JSONDecoder().decode(PrivacyPolicy.self, from: data)
    else {
      return .default
    }
    return decoded
  }

  private func persist() {
    guard let data = try? JSONEncoder().encode(policy) else { return }
    UserDefaults.standard.set(data, forKey: Self.policyKey)
  }
}
