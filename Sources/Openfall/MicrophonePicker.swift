import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import Observation

struct MicrophoneDevice: Identifiable, Equatable, Sendable {
  /// AVCaptureDevice unique ID, also resolvable to a CoreAudio device ID.
  let id: String
  let name: String
  let isDefault: Bool
}

/// Explicit microphone picker. The selection is stored locally and applied to `AVAudioEngine`'s
/// input audio unit before each recording/hands-free session. No microphone is opened here.
@MainActor @Observable final class MicrophoneCatalog {
  static let shared = MicrophoneCatalog()
  static let selectedKey = "windwake.speech.microphoneUID"

  private(set) var devices: [MicrophoneDevice] = []
  private(set) var lastError: String?
  private(set) var selectedID: String?

  @ObservationIgnored private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard, refreshNow: Bool = true) {
    self.defaults = defaults
    self.selectedID = defaults.string(forKey: Self.selectedKey)
    if refreshNow { refresh() }
  }

  var selectedDeviceName: String {
    guard let selectedID else { return "System default" }
    return devices.first(where: { $0.id == selectedID })?.name ?? "System default"
  }

  func refresh() {
    let discovery = AVCaptureDevice.DiscoverySession(
      deviceTypes: [.microphone, .external],
      mediaType: .audio,
      position: .unspecified
    )
    let defaultID = AVCaptureDevice.default(for: .audio)?.uniqueID
    var seen = Set<String>()
    var found: [MicrophoneDevice] = []
    for device in discovery.devices {
      let uid = device.uniqueID
      guard !uid.isEmpty, !seen.contains(uid) else { continue }
      seen.insert(uid)
      found.append(
        MicrophoneDevice(id: uid, name: device.localizedName, isDefault: uid == defaultID))
    }
    devices = found.sorted { lhs, rhs in
      if lhs.isDefault != rhs.isDefault { return lhs.isDefault }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
    if let selectedID, !devices.contains(where: { $0.id == selectedID }) {
      // Keep the stored choice; if the device comes back it will match again. The picker shows
      // "System default" while it is absent.
      lastError = "The selected microphone isn’t connected; using the system default."
    } else {
      lastError = nil
    }
  }

  func select(_ id: String?) {
    if let id, let device = devices.first(where: { $0.id == id }) {
      // Only select a known device; also allow a previously stored device when it is absent.
      selectedID = device.id
    } else if let id, !id.isEmpty {
      selectedID = id
    } else {
      selectedID = nil
    }
    persist()
  }

  func clearSelection() {
    selectedID = nil
    persist()
  }

  private func persist() {
    if let selectedID {
      defaults.set(selectedID, forKey: Self.selectedKey)
    } else {
      defaults.removeObject(forKey: Self.selectedKey)
    }
  }

  /// Applies the selected microphone to the engine's input audio unit. Returns true when the
  /// engine should proceed (no selection or selection applied), false when a selected device is
  /// missing so callers can fall back or report.
  @discardableResult
  func apply(to engine: AVAudioEngine) -> Bool {
    guard let selectedID else { return true }
    guard let deviceID = Self.audioDeviceID(forUID: selectedID) else { return false }
    guard let unit = engine.inputNode.audioUnit else { return false }
    var device = deviceID
    let status = AudioUnitSetProperty(
      unit,
      kAudioOutputUnitProperty_CurrentDevice,
      kAudioUnitScope_Global,
      0,
      &device,
      UInt32(MemoryLayout<AudioDeviceID>.size)
    )
    return status == noErr
  }

  static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
    guard !uid.isEmpty else { return nil }
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var cfUID = uid as CFString
    var deviceID = AudioDeviceID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    let status = withUnsafePointer(to: &cfUID) { pointer -> OSStatus in
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        UInt32(MemoryLayout<CFString?>.size),
        UnsafeRawPointer(pointer),
        &size,
        &deviceID
      )
    }
    guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
    return deviceID
  }
}
