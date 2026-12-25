import AppKit
import ApplicationServices
import OpenfallCore

@MainActor enum Desktop {
  static let apps: [String: String] = InstalledApps.apps
  #if DEBUG
    static var testSearchURL: URL?
  #endif
  static func launchURL(_ name: String) throws -> URL {
    if let id = InstalledApps.builtinBundleIDs[name] {
      guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
        throw Problem("\(name) is unavailable.")
      }
      return url
    }
    guard let entry = InstalledApps.catalog.entries[name] else {
      throw Problem("\(name) is unavailable.")
    }
    return try InstalledApps.revalidatedURL(for: entry)
  }
  static func running(_ name: String) -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: apps[name] ?? "").first
  }
  static func attribute(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
  }
  static func buttons(_ pid: pid_t) -> [(String, AXUIElement)] {
    guard AXIsProcessTrusted(),
      let window = attribute(AXUIElementCreateApplication(pid), kAXFocusedWindowAttribute),
      CFGetTypeID(window) == AXUIElementGetTypeID()
    else { return [] }
    var queue = [window as! AXUIElement]
    var i = 0
    var found: [(String, AXUIElement)] = []
    while i < queue.count && found.count < 60 {
      let item = queue[i]
      i += 1
      if attribute(item, kAXRoleAttribute) as? String == kAXButtonRole,
        let label = (attribute(item, kAXTitleAttribute) as? String)
          ?? (attribute(item, kAXDescriptionAttribute) as? String),
        !label.isEmpty, label.count <= 80,
        !label.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
      {
        found.append((label, item))
      }
      if queue.count < 300, let children = attribute(item, kAXChildrenAttribute) as? [AXUIElement] {
        queue += children.prefix(300 - queue.count)
      }
    }
    return found
  }
  static func hasWindow(_ pid: pid_t) -> Bool {
    // Metadata only (owner PID and layer, never kCGWindowName or pixel capture), so no Screen
    // Recording permission is requested.
    let windows =
      CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
      as? [[String: Any]]
    return windows?.contains {
      $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0
    } == true
  }

  static func newSafariTab() async throws {
    // Prefer Safari's own File > New Tab menu item over synthetic keyboard events.
    if let app = running("Safari"), hasWindow(app.processIdentifier), AXIsProcessTrusted(),
      let bar = attribute(AXUIElementCreateApplication(app.processIdentifier), kAXMenuBarAttribute),
      CFGetTypeID(bar) == AXUIElementGetTypeID()
    {
      func children(_ item: AXUIElement) -> [AXUIElement] {
        attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
      }
      for heading in children(bar as! AXUIElement) {
        for item in children(heading).flatMap(children) {
          guard (attribute(item, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "T",
            attribute(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0,
            attribute(item, kAXEnabledAttribute) as? Bool == true
          else { continue }
          guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            throw Problem("Safari did not confirm New Tab. Check Safari before retrying.")
          }
          _ = app.activate()
          return
        }
      }
    }
    guard
      let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
    else {
      throw Problem("Safari is unavailable.")
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    let app = try await NSWorkspace.shared.open(
      [URL(string: "about:blank")!],
      withApplicationAt: safari, configuration: config)
    for _ in 0..<30 {
      if hasWindow(app.processIdentifier) { return }
      try await Task.sleep(for: .milliseconds(100))
    }
    throw Problem("No Safari window appeared. Check Safari for a dialog before retrying.")
  }

  static func perform(
    _ action: Action, target: String, pid: pid_t?, expected: AXUIElement?, activates: Bool = true
  ) async throws {
    if case .search(let query) = action {
      let url = try WebSearch.url(for: query)
      #if DEBUG
        if CommandLine.arguments.contains("--check-search")
          || CommandLine.arguments.contains("--check-search-plan")
        {
          testSearchURL = url
          return
        }
      #endif
      guard
        let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari")
      else {
        throw Problem("Safari is unavailable.")
      }
      let config = NSWorkspace.OpenConfiguration()
      config.activates = true
      do {
        _ = try await NSWorkspace.shared.open(
          [url], withApplicationAt: safari, configuration: config)
      } catch {
        throw Problem("Could not open the search in Safari. Check Safari before retrying.")
      }
      return
    }
    if case .open(let name) = action {
      if let id = InstalledApps.builtinBundleIDs[name] {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
          throw Problem("\(name) is unavailable.")
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = activates
        let launched = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        if activates { launched.unhide() }
        if name == "Calculator" {
          if activates {
            _ = launched.activate(options: [.activateAllWindows])
            for _ in 0..<40 {
              if launched.isActive && hasWindow(launched.processIdentifier) { return }
              try await Task.sleep(for: .milliseconds(100))
            }
          } else {
            for _ in 0..<40 {
              if hasWindow(launched.processIdentifier) { return }
              try await Task.sleep(for: .milliseconds(100))
            }
          }
          throw Problem(
            "Calculator launched but its window was not in front. Check the Dock or retry.")
        }
        return
      }
      guard let entry = InstalledApps.catalog.entries[name] else {
        throw Problem("\(name) is unavailable.")
      }
      let url = try InstalledApps.revalidatedURL(for: entry)
      let config = NSWorkspace.OpenConfiguration()
      config.activates = activates
      let launched = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
      guard launched.bundleIdentifier == entry.bundleID,
        let launchedURL = launched.bundleURL,
        launchedURL.standardizedFileURL.path == url.standardizedFileURL.path,
        launchedURL.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path
      else {
        throw Problem("\(name) did not open from its catalog location. Check the app.")
      }
      if activates { launched.unhide() }
      return
    }
    if action == .shortcut("newTab"), target == "Safari" {
      if let pid, running("Safari")?.processIdentifier != pid {
        throw Problem("Open the target app and preview again.")
      }
      try await newSafariTab()
      return
    }
    guard AXIsProcessTrusted() else {
      throw Problem("Enable Windwake in Privacy & Security → Accessibility.")
    }
    guard let app = running(target), app.processIdentifier == pid else {
      throw Problem("Open the target app and preview again.")
    }
    let id = app.processIdentifier
    guard app.activate() else { throw Problem("Could not activate target.") }
    try await Task.sleep(for: .milliseconds(250))
    guard app.isActive else { throw Problem("Focus changed. Preview again.") }
    switch action {
    case .click(let label):
      let matches = buttons(id).filter { $0.0 == label }
      guard matches.count == 1, let expected, CFEqual(expected, matches[0].1), app.isActive,
        AXUIElementPerformAction(expected, kAXPressAction as CFString) == .success
      else {
        throw Problem("Button unavailable, changed or ambiguous. Check the window.")
      }
    case .shortcut(let key):
      let codes: [String: CGKeyCode] = ["reload": 15, "find": 3]
      guard target == "Safari", let code = codes[key],
        let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
      else {
        throw Problem("Shortcuts currently require Safari.")
      }
      for event in [down, up] {
        event.flags = .maskCommand
        event.postToPid(id)
      }
    case .scroll(let direction):
      guard
        let event = CGEvent(
          scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
          wheel1: direction == "up" ? 6 : -6, wheel2: 0, wheel3: 0)
      else { throw Problem("Scroll unavailable.") }
      event.postToPid(id)
    default: throw Problem("No executable action.")
    }
  }
}
