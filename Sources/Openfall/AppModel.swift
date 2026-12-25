import AVFoundation
import AppKit
import OpenfallCore
import Security
import SwiftUI

/// The OpenCode key in the user's own Keychain, put there only when they press Save.
enum KeyStore {
  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.openfall.desktop", kSecAttrAccount as String: "OpenCode key",
    ]
  }
  static func load() -> String? {
    var query = query
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
  static func save(_ key: String) -> Bool {
    let data = [kSecValueData as String: Data(key.utf8)]
    let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
    if status == errSecSuccess { return true }
    guard status == errSecItemNotFound else { return false }
    return SecItemAdd(query.merging(data) { $1 } as CFDictionary, nil) == errSecSuccess
  }
  static func remove() { SecItemDelete(query as CFDictionary) }
}

/// What the window, the bar and the agent share for as long as Openfall runs.
@MainActor @Observable final class AppModel {
  /// One request of this session. Kept in memory only.
  struct Activity: Identifiable {
    enum Outcome { case running, done, stopped }
    let id = UUID()
    let request: String
    let date = Date()
    var outcome: Outcome
    var result: String
  }

  let agent = AgentController()
  let bar = QuickBar()
  let visited = BrowserHistory()
  private(set) var activity: [Activity] = []
  var settingsPage = SettingsPage.general

  /// What still keeps Openfall from working, the most important first.
  enum Missing: Identifiable {
    case key, control, hex, microphone
    var id: Self { self }
    var title: String {
      switch self {
      case .key: "OpenCode key"
      case .control: "Accessibility"
      case .hex: "Hex"
      case .microphone: "Microphone"
      }
    }
    var detail: String {
      switch self {
      case .key: "Needed for longer tasks. Opening apps and sites works without one."
      case .control: "Lets Openfall read and use your apps."
      case .hex: "A free app that turns your speech into text on this Mac. You can type without it."
      case .microphone: "Used only while the bar listens."
      }
    }
    var button: String {
      switch self {
      case .key: "Add key"
      case .control, .microphone: "Allow"
      case .hex: "Get Hex"
      }
    }
  }
  var missing: [Missing] {
    var result: [Missing] = []
    if key.isEmpty { result.append(.key) }
    if !canControl { result.append(.control) }
    if !Self.hasTranscriber { result.append(.hex) } else if microphone != .authorized { result.append(.microphone) }
    return result
  }
  private(set) var tokens = 0
  @ObservationIgnored private var countedTokens = 0

  var key = "" { didSet { if key != oldValue { connection = nil } } }
  private var savedKey: String?
  var isKeySaved: Bool { savedKey != nil && savedKey == key }
  var hasSavedKey: Bool { savedKey != nil }
  var provider: Provider {
    didSet {
      UserDefaults.standard.set(provider.rawValue, forKey: "provider")
      connection = nil
    }
  }
  /// The result of the last connection test.
  private(set) var connection: (isGood: Bool, text: String)?
  private(set) var isTesting = false

  var approvals: Approvals {
    didSet {
      UserDefaults.standard.set(approvals.everyday, forKey: "asksEveryday")
      UserDefaults.standard.set(approvals.serious, forKey: "asksSerious")
    }
  }

  private(set) var canControl = AXIsProcessTrusted()
  private(set) var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
  static let hasTranscriber = FileManager.default.isExecutableFile(
    atPath: "/Applications/Hex.app/Contents/MacOS/hex")

  init() {
    let defaults = UserDefaults.standard
    provider = defaults.string(forKey: "provider").flatMap(Provider.init) ?? .go
    approvals = Approvals(
      everyday: defaults.bool(forKey: "asksEveryday"),
      serious: defaults.object(forKey: "asksSerious") as? Bool ?? true)
  }

  /// Call once, when the window is there.
  func start() {
    if CommandLine.arguments.contains("--key-stdin") {
      key = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      FileHandle.standardInput.closeFile()
      FileHandle.standardError.write(
        Data((key.isEmpty ? "Missing key\n" : "Session key loaded\n").utf8))
    } else {
      key = ProcessInfo.processInfo.environment["OPENCODE_API_KEY"] ?? ""
    }
    savedKey = KeyStore.load()
    if key.isEmpty, let savedKey { key = savedKey }

    AppDelegate.toggleBar = { [bar] in bar.toggle() }
    AppDelegate.keepWindow()
    // Looks through the app folders once, which takes a moment, before anything asks for it.
    Task.detached(priority: .utility) { _ = InstalledApps.catalog }
    watchPermissions()
    visited.refresh()
    bar.task = agent.loop
    agent.loop.approvals = { [weak self] in self?.approvals ?? .all }
    agent.isListening = { [bar] in bar.isAnswering }
    agent.onChange = { [weak self] in self?.changed($0) }
    bar.sites = { [visited] in visited.book }
    bar.onOpen = { [visited] in visited.refresh() }
    bar.isAgentActive = { [agent] in agent.loop.state.isActive }
    bar.answerAgent = { [agent] in agent.loop.answer($0) }
    bar.stopAgent = { [agent] in agent.loop.stop("Stopped by voice.") }
    bar.onInstant = { [weak self] in self?.record($0, .done, $1) }
    bar.startAgent = { [weak self] request, front in
      guard let self else { return "Openfall is closing." }
      let problem = agent.start(
        goal: request, target: front ?? "Finder", key: key, provider: provider, fromBar: true,
        usesTarget: front != nil && BarRoute.meansFrontApp(request), sites: visited.book)
      if problem == nil { record(request, .running, "") }
      return problem
    }
    bar.activate()
  }

  func record(_ request: String, _ outcome: Activity.Outcome, _ result: String) {
    activity.insert(Activity(request: request, outcome: outcome, result: result), at: 0)
    if activity.count > 50 { activity.removeLast() }
  }
  func runAgain(_ request: String) {
    if !bar.isOpen { bar.open(docked: true, listens: false) }
    bar.typed(request)
    bar.submit()
  }
  func clearActivity() { activity.removeAll { $0.outcome != .running } }

  private func changed(_ state: AgentLoop.State) {
    bar.agentChanged(state)
    if !state.isActive {
      tokens += agent.loop.tokens - countedTokens
      countedTokens = agent.loop.tokens
    }
    guard let index = activity.firstIndex(where: { $0.outcome == .running }) else { return }
    switch state {
    case .finished(let text):
      activity[index].outcome = .done
      activity[index].result = text
    case .stopped(let reason):
      activity[index].outcome = .stopped
      activity[index].result = reason
    default: break
    }
  }

  // MARK: Key

  func saveKey() {
    key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else { return }
    if KeyStore.save(key) { savedKey = key } else { connection = (false, "The Keychain did not accept the key.") }
  }
  /// Takes it out of the Keychain; it stays in use until Openfall quits.
  func forgetKey() {
    KeyStore.remove()
    savedKey = nil
  }

  func testConnection() {
    guard !isTesting, !key.isEmpty else { return }
    isTesting = true
    connection = nil
    let (key, provider) = (key, provider)
    Task {
      defer { isTesting = false }
      do {
        tokens += try await Planner.testConnection(key: key, provider: provider) ?? 0
        if key == self.key, provider == self.provider { connection = (true, "Connected") }
      } catch { connection = (false, error.localizedDescription) }
    }
  }

  // MARK: Permissions

  /// The switches are in System Settings. macOS says when the one for Accessibility changes, a
  /// moment before it counts; the other is looked at when the user comes back.
  private func watchPermissions() {
    DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(300))
        self?.checkPermissions()
      }
    }
    NotificationCenter.default.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in MainActor.assumeIsolated { self?.checkPermissions() } }
  }

  func checkPermissions() {
    // Setting a value again would redraw the window.
    let control = AXIsProcessTrusted()
    if control != canControl { canControl = control }
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    if status != microphone { microphone = status }
  }
  func allowControl() {
    _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    openSettings("Privacy_Accessibility")
  }
  func allowMicrophone() {
    guard microphone == .notDetermined else { return openSettings("Privacy_Microphone") }
    Task {
      _ = await AVCaptureDevice.requestAccess(for: .audio)
      checkPermissions()
    }
  }
  private func openSettings(_ pane: String) {
    NSWorkspace.shared.open(
      URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
  }
}
