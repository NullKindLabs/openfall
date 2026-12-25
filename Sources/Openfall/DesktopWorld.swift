import AppKit
import Carbon.HIToolbox
import ApplicationServices
import OpenfallCore

private let axTimeout: Float = 1.0

/// AXUIElement is an immutable, thread-safe reference; Swift does not know that.
struct AXRef: @unchecked Sendable { let element: AXUIElement }

/// One read of a window, and the elements its control ids stand for.
struct ScreenRead: Sendable {
  let state: ScreenState
  let elements: [Int: AXRef]
  let pid: pid_t
  let hasPage: Bool
  /// The page says it is loaded.
  var isLoaded = false
  /// The address of the page, to tell a new one from the one before it.
  var address: URL?
  /// The page shows that something is still on its way.
  var isBusy = false
  /// Characters of plain text on the page. Menus and links are often there long before the content.
  var pageText = 0
  /// The controls alone: clocks and live numbers change the text around them forever.
  var shape: [String] { state.controls.map { $0.kind.rawValue + $0.label } }
}

enum ScreenReader {
  static let browsers: Set<String> = [
    "com.apple.safari", "com.google.chrome", "com.brave.browser", "com.microsoft.edgemac",
    "org.chromium.chromium", "company.thebrowser.browser", "com.vivaldi.vivaldi",
    "com.operasoftware.opera", "org.mozilla.firefox", "app.zen-browser.zen",
  ]
  static func isBrowser(_ id: String?) -> Bool { browsers.contains(id?.lowercased() ?? "") }

  /// Chromium and Electron build the accessibility tree of a page only when asked.
  static func pageFlag(_ app: NSRunningApplication) -> String? {
    let id = app.bundleIdentifier?.lowercased() ?? ""
    if isBrowser(id), id != "com.apple.safari", !id.hasPrefix("org.mozilla"), !id.hasPrefix("app.zen")
    {
      return "AXEnhancedUserInterface"
    }
    guard
      let electron = app.bundleURL?.appendingPathComponent(
        "Contents/Frameworks/Electron Framework.framework"),
      FileManager.default.fileExists(atPath: electron.path)
    else { return nil }
    return "AXManualAccessibility"
  }

  private static let keys =
    [
      kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
      kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute,
      kAXEnabledAttribute, kAXPlaceholderValueAttribute,
    ] as [String]

  fileprivate static func kind(_ role: String) -> ScreenControl.Kind? {
    switch role {
    case "AXButton", "AXDisclosureTriangle": .button
    case "AXLink": .link
    case "AXTextField", "AXComboBox", "AXSearchField": .field
    case "AXTextArea": .area
    case "AXCheckBox", "AXSwitch": .checkbox
    case "AXRadioButton": .radio
    case "AXPopUpButton", "AXMenuButton", "AXMenuItem": .menu
    case "AXTab": .tab
    default: nil
    }
  }

  static func isSecure(role: String, subrole: String) -> Bool {
    subrole == "AXSecureTextField" || role == "AXSecureTextField"
  }

  static func label(title: String, detail: String, placeholder: String) -> String {
    let primary = title.isEmpty ? detail : title
    return primary.isEmpty ? placeholder : primary
  }

  static func string(_ value: Any?) -> String {
    if let text = value as? String { return text }
    if let number = value as? NSNumber { return number.stringValue }
    return ""
  }
  static func frame(_ position: Any?, _ size: Any?) -> CGRect? {
    guard let position, let size,
      CFGetTypeID(position as CFTypeRef) == AXValueGetTypeID(),
      CFGetTypeID(size as CFTypeRef) == AXValueGetTypeID()
    else { return nil }
    var origin = CGPoint.zero
    var extent = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
      AXValueGetValue(size as! AXValue, .cgSize, &extent)
    else { return nil }
    return CGRect(origin: origin, size: extent)
  }
  static func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success ? value : nil
  }
  static func element(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }
  static func window(of pid: pid_t) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, axTimeout)
    return element(attribute(app, kAXFocusedWindowAttribute))
      ?? element(attribute(app, kAXMainWindowAttribute))
  }

  /// Reads only the page address from a window's AXWebArea, for site-permission checks.
  static func webAreaAddress(of window: AXUIElement) -> URL? {
    var visited = 0
    func find(_ node: AXUIElement, _ depth: Int) -> URL? {
      guard visited < 400, depth < 24 else { return nil }
      visited += 1
      if string(attribute(node, kAXRoleAttribute)) == "AXWebArea" {
        return attribute(node, kAXURLAttribute) as? URL
      }
      guard let children = attribute(node, kAXChildrenAttribute) as? [AXUIElement] else {
        return nil
      }
      for child in children {
        if let url = find(child, depth + 1) { return url }
      }
      return nil
    }
    return find(window, 0)
  }

  /// Walks the front window depth first, which is reading order, keeping what is in view.
  /// The titles of other tabs and the bookmarks bar are left out unless the task is about them.
  static func read(
    pid: pid_t, app: String, bundleID: String? = nil, browser: Bool, tabs: Bool = true
  ) -> ScreenRead {
    var lines: [ScreenLine] = []
    var elements: [Int: AXRef] = [:]
    var hasPage = false
    var isLoaded = true
    var address: URL?
    var isBusy = false
    var pageText = 0
    guard let window = window(of: pid) else {
      return ScreenRead(
        state: ScreenState(
          app: app, window: "", isBrowser: browser,
          lines: [.text("(no window is open or exposed to Accessibility)")]),
        elements: [:], pid: pid, hasPage: false)
    }
    let title = string(attribute(window, kAXTitleAttribute))
    let bounds = frame(
      attribute(window, kAXPositionAttribute), attribute(window, kAXSizeAttribute))
    let deadline = ContinuousClock.now + .seconds(3)
    var visited = 0
    var lastText = ""
    var hiddenLinks = 0
    var inView: (first: Int, last: Int)?
    func see() {
      let index = lines.count - 1
      inView = (min(inView?.first ?? index, index), index)
    }

    func add(_ text: String) {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed != lastText else { return }
      lastText = trimmed
      lines.append(.text(trimmed))
    }

    func walk(_ node: AXUIElement, depth: Int, inPage: Bool) -> String {
      guard visited < 9000, depth < 90, elements.count < 400, ContinuousClock.now < deadline else { return "" }
      visited += 1
      var raw: CFArray?
      guard
        AXUIElementCopyMultipleAttributeValues(
          node, keys as CFArray, AXCopyMultipleAttributeOptions(), &raw) == .success,
        let values = raw as? [Any], values.count == keys.count
      else { return "" }
      let role = string(values[0])
      let subrole = string(values[1])
      if role == "AXMenuBar" || role == "AXScrollBar" { return "" }
      // Tables list their cells by row and then all over again for every column.
      if role == "AXColumn" { return "" }
      if browser, !inPage, !tabs {
        if role == "AXTabGroup" || subrole == "AXTabButton" || role == "AXTab" { return "" }
        if role == "AXToolbar", string(values[2]).isEmpty, string(values[3]).lowercased().contains("bookmark") {
          return ""
        }
      }
      let rect = frame(values[5], values[6])
      let page = inPage || role == "AXWebArea"
      let isInside = bounds.map { bounds in rect.map { $0.intersects(bounds) } ?? true } ?? true
      // Native lists are skipped where they are scrolled away, but not containers without a size.
      if !page, let rect, rect.width > 0, rect.height > 0, !isInside { return "" }
      if role == "AXWebArea" {
        hasPage = true
        // Absent in some browsers, which then count as still loading.
        if !inPage {
          isLoaded = isLoaded && attribute(node, "AXLoaded") as? Bool == true
          if address == nil { address = attribute(node, kAXURLAttribute) as? URL }
        }
      }
      // Chromium gives what is scrolled away no size, other browsers a place outside the window.
      let isVisible = isInside && (rect.map { $0.width > 1 && $0.height > 1 } ?? !page)
      let isSecure = Self.isSecure(role: role, subrole: subrole)
      let label = Self.label(
        title: string(values[2]), detail: string(values[3]), placeholder: string(values[9]))
      if isSecure {
        // Never read the value or descend into children of a secure control.
        let enabled = (values[8] as? Bool) ?? true
        if let kind = kind(role), enabled, isVisible || page {
          let id = elements.count + 1
          elements[id] = AXRef(element: node)
          lines.append(
            .control(
              ScreenControl(
                id: id, kind: kind, label: label, value: "", isSecure: true,
                isAddressBar: false, isBrowserUI: browser && !page, isSearch: false)))
          if page, isVisible {
            let slot = lines.count - 1
            inView = (min(inView?.first ?? slot, slot), max(inView?.last ?? slot, slot))
          }
          lastText = label
        }
        return label
      }
      var children = (values[7] as? [AXUIElement]) ?? []
      // A long list names every row it has. Each costs a question to the app only to be left out,
      // so take the rows in view when the list can tell them.
      if !page, children.count > 60, role == kAXTableRole || role == kAXOutlineRole,
        let rows = attribute(node, kAXVisibleRowsAttribute) as? [AXUIElement], !rows.isEmpty
      {
        children = (element(attribute(node, kAXHeaderAttribute)).map { [$0] } ?? []) + rows
      }

      if isVisible, role == kAXProgressIndicatorRole || role == kAXBusyIndicatorRole { isBusy = true }
      if role == "AXStaticText" {
        guard isVisible || page else { return "" }
        let text = string(values[4]).isEmpty ? label : string(values[4])
        add(text)
        if page { pageText += text.utf8.count }
        if page, isVisible { see() }
        return text
      }
      var kind = kind(role)
      // Hundreds of links in a long article are plain text until they are in view.
      if kind == .link, page, !isVisible {
        hiddenLinks += 1
        if hiddenLinks > 60 { kind = nil }
      }
      let enabled = (values[8] as? Bool) ?? true
      if let kind, enabled, isVisible || page {
        let id = elements.count + 1
        let slot = lines.count
        elements[id] = AXRef(element: node)
        lines.append(.text(""))
        let isText = kind == .field || kind == .area
        var inner = ""
        var label = label
        // Links and buttons are named by what is inside them when they have no name.
        if !isText, label.isEmpty {
          let mark = lines.count
          let before = pageText
          inner = children.prefix(40).map { walk($0, depth: depth + 1, inPage: page) }
            .filter { !$0.isEmpty }.joined(separator: " ")
          // Text inside is the name now, not a line of its own.
          let nested = lines[mark...].filter { if case .control = $0 { true } else { false } }
          lines.replaceSubrange(mark..., with: nested)
          pageText = before
          label = inner
        }
        let value = isText || kind == .checkbox || kind == .radio ? string(values[4]) : ""
        lines[slot] = .control(
          ScreenControl(
            id: id, kind: kind, label: label, value: value, isSecure: isSecure,
            isAddressBar: browser && isText && !page
              && label.lowercased().contains(/address|search|url|location/),
            isBrowserUI: browser && !page,
            isSearch: isText && page && (subrole == "AXSearchField" || role == "AXSearchField")))
        if page, isVisible { inView = (min(inView?.first ?? slot, slot), max(inView?.last ?? slot, slot)) }
        lastText = label
        return label
      }
      var inner: [String] = []
      for child in children { 
        let text = walk(child, depth: depth + 1, inPage: page)
        if !text.isEmpty { inner.append(text) }
      }
      // An image or a group that is only described by its label.
      if inner.isEmpty, children.isEmpty, !label.isEmpty, isVisible || page { add(label) }
      return inner.isEmpty ? label : inner.joined(separator: " ")
    }
    _ = walk(window, depth: 0, inPage: false)
    if lines.isEmpty && elements.isEmpty {
      lines.append(
        .text(
          "(insufficient Accessibility context: no readable controls or text were exposed; do not guess visual details or coordinates — ask the user for guidance or stop)"
        ))
    }
    return ScreenRead(
      state: ScreenState(
        app: app, window: title, isBrowser: browser, lines: lines,
        inView: inView.map { $0.first..<min($0.last + 1, lines.count) },
        bundleID: bundleID, url: browser ? address : nil),
      elements: elements, pid: pid, hasPage: hasPage, isLoaded: hasPage && isLoaded,
      address: address, isBusy: isBusy, pageText: pageText)
  }
}

/// A read-only survey of the app a person is controlling: its controls, exact elements and
/// front-window frame, for numbered elements, the pointer grid and explanations.
struct ControlSurvey: Sendable {
  let app: String
  let window: String
  let windowFrame: ControlRect
  let targets: [ControlTarget]
  let screen: ScreenState
  let elements: [Int: AXRef]
  let pid: pid_t
}

enum ControlSurveyResult {
  case ready(ControlSurvey)
  case refused(String)
  case unavailable(String)
}

/// The real Mac behind the agent loop.
@MainActor final class DesktopWorld: AgentWorld, AgentWindowUndoWorld {
  /// Marks the agent's own events, so that its Escape is not taken for the user's.
  nonisolated static let eventTag: Int64 = 0x4F50_454E
  /// The app the task works in: the last one opened, or the one in front when it started.
  private var current: NSRunningApplication?
  private var last: ScreenRead?
  private var woken: [pid_t: String] = [:]

  /// macOS ignores activation asked for by an app that is not in front; Accessibility is not.
  static func bringForward(_ app: NSRunningApplication) {
    if app.isHidden { app.unhide() }
    _ = app.activate()
    let element = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(element, axTimeout)
    AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
  }

  private var selected = ""
  /// Where addresses open: the browser the request names, or the one that knows the site.
  private var browser: URL?
  /// What was on screen before a step that should change it.
  private var before: ScreenState?
  /// The page just asked for. It is empty at first, and calls itself loaded before its data is there.
  private var newPage: URL?
  /// The page that was there before it.
  private var oldPage: URL?
  private var changes: ScreenChanges?
  /// Changes heard before the last step, so that only what the step did counts.
  private var heard = 0
  /// Nothing has been done yet, so what is on screen has been there all along.
  private var isUntouched = false
  private var tabs = true
  /// How deliberately the agent types, clicks and scrolls. Never changes policy or approvals.
  var pace: ControlPace = .balanced
  /// Prefer Accessibility actions while another app is in front; raise the app when needed.
  var backgroundPreferred = false
  /// Target highlight and the agent's own cursor, for the control overlay.
  var onHighlight: ((ControlHighlight?) -> Void)?
  var onCursor: ((ControlPoint?) -> Void)?
  /// True while the user holds the pointer; agent actions are refused until handed back.
  private(set) var pointerTakenOver = false
  private var highlightToken = 0
  /// Cancels an in-flight file drop confirmation/validation on stop, takeover, end or new task.
  private var fileDropGate = ControlFileDropGate()
  /// Undo entry from the most recent window command, consumed by the controller.
  private var lastWindowUndo: ControlWindowUndo?

  /// Optional truthful observation status for UI surfaces (for example, "Reading Finder controls").
  var onStatus: ((String) -> Void)?

  /// Starts in the app selected in Windwake when the task may use it. Otherwise that app is only
  /// mentioned, and opening it asks first.
  func begin(with target: String, allowed: Bool, tabs: Bool = true, browser: URL? = nil) {
    self.browser = browser
    before = nil
    self.tabs = tabs
    current = allowed ? Desktop.running(target) : nil
    selected = target
    last = nil
    newPage = nil
    oldPage = nil
    isUntouched = true
    pointerTakenOver = false
    fileDropGate.cancel()
    highlightToken += 1
    onHighlight?(nil)
    onCursor?(nil)
    listen(to: current)
  }

  func end() {
    last = nil
    fileDropGate.cancel()
    listen(to: nil)
    onHighlight?(nil)
    onCursor?(nil)
    onStatus?("")
  }

  private func listen(to app: NSRunningApplication?) {
    guard changes?.pid != app?.processIdentifier else { return }
    changes?.stop()
    changes = app.map { ScreenChanges(pid: $0.processIdentifier) }
    heard = 0
  }

  /// Gives every app back the accessibility flag it had. Called when Windwake quits: building the
  /// tree again takes Chromium several seconds.
  func restore() {
    for (pid, flag) in woken where NSRunningApplication(processIdentifier: pid) != nil {
      AXUIElementSetAttributeValue(
        AXUIElementCreateApplication(pid), flag as CFString, kCFBooleanFalse)
    }
    woken = [:]
    last = nil
    pointerTakenOver = false
    fileDropGate.cancel()
    highlightToken += 1
    onHighlight?(nil)
    onCursor?(nil)
  }

  func resolveApp(_ name: String) -> String? {
    if Desktop.apps[name] != nil { return name }
    if case .open(let app)? = localAction("open " + name, installedApps: Array(Desktop.apps.keys)) {
      return app
    }
    return nil
  }

  private func name(of app: NSRunningApplication) -> String {
    Desktop.apps.first { $0.value.caseInsensitiveCompare(app.bundleIdentifier ?? "") == .orderedSame }?
      .key ?? app.localizedName ?? "Unknown app"
  }

  func observe() async throws -> ScreenState {
    guard let app = current, !app.isTerminated else {
      last = nil
      onStatus?("")
      return ScreenState(
        app: "Desktop", window: "", lines: [
          .text("(no app is open for this task yet; the app selected in Windwake is \(selected))")
        ])
    }
    let label = name(of: app)
    guard !AgentPolicy.isBlocked(app: label) else {
      last = nil
      onStatus?("Blocked: \(label) is off limits")
      return ScreenState(app: label, window: "", lines: [])
    }
    guard AXIsProcessTrusted() else {
      onStatus?("Waiting for Accessibility access for \(label)")
      throw Problem("Windwake needs Accessibility access to read \(label). Turn it on in Settings.")
    }
    // A window that is covered or on another Space often has no readable page.
    let wasInFront = app.isActive
    if !backgroundPreferred || wasInFront {
      try await bringToFront(app, within: .milliseconds(1500))
    }
    listen(to: app)
    let isFirst = wake(app)
    let browser = ScreenReader.isBrowser(app.bundleIdentifier)
    onStatus?(browser ? "Reading \(label) page text and controls" : "Reading \(label) controls")
    let pid = app.processIdentifier
    let tabs = tabs
    func read() async -> ScreenRead {
      await Task.detached(priority: .userInitiated) {
        ScreenReader.read(
          pid: pid, app: label, bundleID: app.bundleIdentifier, browser: browser, tabs: tabs)
      }.value
    }

    let clock = ContinuousClock()
    let start = clock.now
    let end = start + .milliseconds(isFirst ? 12000 : browser ? 5000 : 1500)
    let (before, newPage, oldPage) = (before, newPage, oldPage)
    self.before = nil
    self.newPage = nil
    // How long a screen that says what changes must be still, and how often another one is read.
    let rest: Duration = .milliseconds(newPage != nil ? 350 : browser ? 120 : 60)
    let pause: Duration = .milliseconds(browser ? 250 : 120)
    // The first look at an app that was already in front: there is nothing to wait for.
    let isUntouched = isUntouched && wasInFront && !isFirst && before == nil && newPage == nil
    self.isUntouched = false

    var previous: ScreenRead?
    var retries = 0
    while true {
      // Not longer than one pause at a time: a page with a clock never rests.
      if !isUntouched { try await changes?.settle(for: rest, until: min(end, clock.now + pause)) }
      let mark = changes?.count
      let next = await read()
      let age = clock.now - start
      // Another app can take the front while this one comes forward. Try again, but do not
      // fight a user who went elsewhere.
      if !app.isActive, retries < 3, next.elements.isEmpty, clock.now < end {
        retries += 1
        Self.bringForward(app)
        try await Task.sleep(for: .milliseconds(400))
        continue
      }
      // Settled means still, or two equal reads in a row for an app that does not say.
      let isStill = mark != nil && changes?.count == mark && (mark! > heard || isUntouched)
      let isSame = previous.map { $0.state == next.state } ?? false
      // A loaded page with a clock or live numbers never stands still; its controls do.
      let isLive = next.isLoaded && age > .milliseconds(600) && previous.map { $0.shape == next.shape } ?? false
      let isSettled = (isStill || isSame || isLive) && (!browser || next.hasPage)
      // A page that was asked for gets time to fetch its data, unless it is plainly there.
      let isThere = newPage.map { age > .milliseconds(1500) || Self.hasArrived(next, at: $0, from: oldPage) } ?? true
      previous = next
      // Right after a click the old page is still there: give the new one a moment to begin.
      if isSettled, isThere, before != next.state || age > .milliseconds(900) { break }
      if next.isLoaded, age > .milliseconds(2500) { break }
      if clock.now >= end { break }
      // Look again when something changes, or after the pause.
      let again = min(end, clock.now + pause)
      if let mark, let changes {
        try await changes.change(after: mark, until: again)
      } else {
        try await Task.sleep(until: again, clock: .continuous)
      }
    }
    guard let previous else {
      onStatus?("")
      throw CancellationError()
    }
    guard AXIsProcessTrusted() else {
      last = nil
      onStatus?("Waiting for Accessibility access for \(label)")
      throw Problem("Windwake needs Accessibility access to read \(label). Turn it on in Settings.")
    }
    last = previous
    onStatus?("")
    self.oldPage = previous.address
    heard = changes?.count ?? 0
    #if DEBUG
      if let flag = CommandLine.arguments.firstIndex(of: "--trace"),
        CommandLine.arguments.indices.contains(flag + 1),
        let file = FileHandle(forWritingAtPath: CommandLine.arguments[flag + 1])
      {
        file.seekToEndOfFile()
        file.write(Data("=== \(previous.state.window) loaded \(previous.isLoaded)\n\(previous.state.rendered)\n".utf8))
      }
    #endif
    return previous.state
  }

  /// True when this is the page that was asked for, with something to read on it and nothing on its
  /// way. A page that fetches its content shows only its menus at first; it gets the full time.
  static func hasArrived(_ read: ScreenRead, at asked: URL, from old: URL?) -> Bool {
    guard read.isLoaded, !read.isBusy, let address = read.address, read.pageText >= 200 else {
      return false
    }
    func bare(_ url: URL) -> String {
      let host = url.host()?.lowercased() ?? ""
      return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    }
    func whole(_ url: URL) -> String {
      let path = url.path()
      return bare(url) + (path.hasSuffix("/") ? String(path.dropLast()) : path) + "?" + (url.query() ?? "")
        + "#" + (url.fragment() ?? "")
    }
    if whole(address) == whole(asked) { return true }
    // Sites often send a visitor on to another page of theirs.
    guard let old else { return false }
    return bare(address) == bare(asked) && whole(address) != whole(old)
  }

  /// Asks for the front every half second and returns as soon as the app has it, or when time is up.
  @discardableResult private func bringToFront(_ app: NSRunningApplication, within time: Duration)
    async throws -> Bool
  {
    let end = ContinuousClock.now + time
    var asked: ContinuousClock.Instant?
    while !app.isActive {
      let now = ContinuousClock.now
      if now >= end { return false }
      if asked.map({ now - $0 > .milliseconds(500) }) ?? true {
        Self.bringForward(app)
        asked = now
      }
      try await Task.sleep(for: .milliseconds(15))
    }
    return true
  }

  /// True when the app has only now been asked to build its page tree.
  private func wake(_ app: NSRunningApplication) -> Bool {
    let pid = app.processIdentifier
    guard woken[pid] == nil, let flag = ScreenReader.pageFlag(app) else { return false }
    let element = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(element, axTimeout)
    // Already on for VoiceOver: not ours to turn off later.
    if ScreenReader.attribute(element, flag) as? Bool == true { return false }
    AXUIElementSetAttributeValue(element, flag as CFString, kCFBooleanTrue)
    woken[pid] = flag
    return true
  }

  func perform(_ step: AgentStep, on screen: ScreenState) async throws {
    guard !pointerTakenOver else {
      throw Problem("You have the mouse. Hand control back to Windwake first.")
    }
    switch step {
    case .click, .search, .url, .press, .type(_, _, true): before = last?.state
    default: before = nil
    }
    isUntouched = false
    switch step {
    case .open(let name):
      // In the background an app opens without taking the front; it is raised only if needed.
      try await Desktop.perform(
        .open(name), target: "", pid: nil, expected: nil, activates: !backgroundPreferred)
      let end = ContinuousClock.now + .seconds(5)
      while ContinuousClock.now < end {
        if let app = Desktop.running(name), app.isFinishedLaunching {
          current = app
          listen(to: app)
          if ScreenReader.isBrowser(app.bundleIdentifier) { browser = nil }
          if backgroundPreferred {
            if Desktop.hasWindow(app.processIdentifier) { return }
          } else if try await bringToFront(app, within: .milliseconds(500)) {
            return
          }
        }
        try await Task.sleep(for: .milliseconds(25))
      }
      guard current == Desktop.running(name), current != nil else {
        throw Problem("\(name) did not open.")
      }
    case .search(let query): try await browse(to: try WebSearch.url(for: query))
    case .url(let url): try await browse(to: url)
    case .wait:
      try await Task.sleep(for: .seconds(1))
    case .click(let id):
      guard let control = screen.control(id) else { throw Problem("That control is gone.") }
      // Where the app supports it, press the control through Accessibility without raising it.
      if backgroundPreferred, let app = current, !app.isTerminated,
        last?.state == screen, last?.pid == app.processIdentifier
      {
        let element = try verifiedTarget(id, on: screen, app: app).element
        focus(on: element, label: control.label)
        if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
          try await settleAfterAction()
          return
        }
      }
      let (app, element) = try await target(id, on: screen)
      focus(on: element, label: control.label)
      try click(element, in: app)
      try await settleAfterAction()
    case .type(let id, let text, let submit):
      let (app, element) = try await target(id, on: screen)
      guard let control = screen.control(id) else { throw Problem("That control is gone.") }
      focus(on: element, label: control.label)
      try await type(text, submit: submit, into: element, of: app, control)
      clearFocusSoon(after: .milliseconds(400))
    case .press(let key):
      let app = try await front(screen)
      guard let (code, flags) = Self.codes[key] else { throw Problem("That key is not available.") }
      try post(code, flags, to: app)
    case .scroll(let direction):
      let app = try await front(screen)
      try scroll(direction, in: app)
      try await settleAfterAction()
    case .answer, .ask: break
    }
  }

  /// A web address opens in the browser of the task, else in the default one.
  private func browse(to url: URL) async throws {
    let config = NSWorkspace.OpenConfiguration()
    config.activates = !backgroundPreferred
    let inUse = current.flatMap { ScreenReader.isBrowser($0.bundleIdentifier) ? $0.bundleURL : nil }
    guard let browser = browser ?? inUse ?? NSWorkspace.shared.urlForApplication(toOpen: url) else {
      throw Problem("No browser is available.")
    }
    current = try await NSWorkspace.shared.open(
      [url], withApplicationAt: browser, configuration: config)
    newPage = url
    listen(to: current)
  }

  /// Brings the task's app forward and proves it is the one the step was decided for.
  private func front(_ screen: ScreenState) async throws -> NSRunningApplication {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access to act in \(screen.app). Turn it on in Settings.")
    }
    guard let app = current, let last, last.state == screen, last.pid == app.processIdentifier,
      !app.isTerminated
    else { throw Problem("The app changed since the screen was read.") }
    if try await bringToFront(app, within: .seconds(2)) { return app }
    throw Problem("\(screen.app) could not be brought to the front.")
  }

  private func target(_ id: Int, on screen: ScreenState) async throws
    -> (NSRunningApplication, AXUIElement)
  {
    let app = try await front(screen)
    return (app, try verifiedTarget(id, on: screen, app: app).element)
  }

  /// Finds the control again and refuses it when it is no longer what the model saw.
  private func verifiedTarget(_ id: Int, on screen: ScreenState, app: NSRunningApplication) throws
    -> (element: AXUIElement, control: ScreenControl)
  {
    guard let element = last?.elements[id]?.element, let shown = screen.control(id) else {
      throw Problem("That control is gone.")
    }
    AXUIElementSetMessagingTimeout(element, axTimeout)
    var elementPid: pid_t = 0
    guard AXUIElementGetPid(element, &elementPid) == .success, elementPid == app.processIdentifier
    else { throw Problem("That control changed since the screen was read.") }
    let role = ScreenReader.string(ScreenReader.attribute(element, kAXRoleAttribute))
    guard !role.isEmpty else {
      throw Problem("That control is gone.")
    }
    let subrole = ScreenReader.string(ScreenReader.attribute(element, kAXSubroleAttribute))
    guard !ScreenReader.isSecure(role: role, subrole: subrole) else {
      throw Problem("Password fields are off limits.")
    }
    guard ScreenReader.kind(role) == shown.kind else {
      throw Problem("That control changed since the screen was read.")
    }
    guard (ScreenReader.attribute(element, kAXEnabledAttribute) as? Bool) ?? true else {
      throw Problem("That control is no longer available.")
    }
    let now = ScreenReader.label(
      title: ScreenReader.string(ScreenReader.attribute(element, kAXTitleAttribute)),
      detail: ScreenReader.string(ScreenReader.attribute(element, kAXDescriptionAttribute)),
      placeholder: ScreenReader.string(ScreenReader.attribute(element, kAXPlaceholderValueAttribute)))
    guard now.isEmpty || now == shown.label else {
      throw Problem("That control changed since the screen was read.")
    }
    return (element, shown)
  }

  private func click(_ element: AXUIElement, in app: NSRunningApplication) throws {
    if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success { return }
    // No press action: click the center of its Accessibility frame, never guessed coordinates,
    // and only if nothing of another app covers it.
    guard let rect = Self.frame(of: element), rect.width > 0, rect.height > 0 else {
      throw Problem("That control cannot be clicked.")
    }
    let point = CGPoint(x: rect.midX, y: rect.midY)
    guard !pointerTakenOver else {
      throw Problem("You have the mouse. Hand control back to Windwake first.")
    }
    guard !IsSecureEventInputEnabled() else { throw Problem("A password prompt is open.") }
    try requireOwner(of: point, app)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      guard
        let event = CGEvent(
          mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
      else { throw Problem("That control cannot be clicked.") }
      event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
      event.post(tap: .cghidEventTap)
    }
  }

  private static func frame(of element: AXUIElement) -> CGRect? {
    ScreenReader.frame(
      ScreenReader.attribute(element, kAXPositionAttribute),
      ScreenReader.attribute(element, kAXSizeAttribute))
  }

  private func requireOwner(of point: CGPoint, _ app: NSRunningApplication) throws {
    var hit: AXUIElement?
    var pid: pid_t = 0
    guard
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit) == .success,
      let hit, AXUIElementGetPid(hit, &pid) == .success, pid == app.processIdentifier
    else { throw Problem("Another window covers that control.") }
  }

  private func type(
    _ text: String, submit: Bool, into element: AXUIElement, of app: NSRunningApplication,
    _ control: ScreenControl
  ) async throws {
    AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    let hasFocus = { ScreenReader.attribute(element, kAXFocusedAttribute) as? Bool == true }
    if try await !Self.wait(.milliseconds(120), until: hasFocus) {
      try click(element, in: app)
      _ = try await Self.wait(.milliseconds(200), until: hasFocus)
    }
    // Keys go to whatever has focus, so it must be this very field.
    let root = AXUIElementCreateApplication(app.processIdentifier)
    guard
      let focused = ScreenReader.element(
        ScreenReader.attribute(root, kAXFocusedUIElementAttribute)), CFEqual(focused, element)
    else { throw Problem("The field did not take focus.") }
    guard !IsSecureEventInputEnabled() else { throw Problem("A password prompt is open.") }

    // A single-line field is replaced; a longer text only gets more, so nothing is lost.
    let value = { ScreenReader.string(ScreenReader.attribute(element, kAXValueAttribute)) }
    let old = control.kind == .field ? value() : ""
    if !old.isEmpty, old == text {
      if submit { try post(36, [], to: app) }
      return
    }
    if !old.isEmpty { try await empty(element, old, of: app) }
    for chunk in Self.chunks(text) {
      try Task.checkCancellation()
      guard app.isActive else { throw Problem("Focus moved away while typing.") }
      if chunk == "\n" {
        try post(36, [], to: app)
      } else {
        let units = Array(chunk.utf16)
        for down in [true, false] {
          guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else {
            throw Problem("Typing is unavailable.")
          }
          event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
          event.flags = []
          event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
          event.postToPid(app.processIdentifier)
        }
      }
      try await Task.sleep(for: pace.keyDelay)
    }
    // The keys are on their way; the field shows when they have arrived.
    _ = try await Self.wait(.milliseconds(150)) { value().hasSuffix(text) && value() != old + text }
    // Never send or search for the old text and the new one run together.
    if !old.isEmpty, value() == old + text {
      let preview = String((old + text).prefix(120))
      throw Problem("The old text could not be replaced; the field now has “\(preview)”.")
    }
    if submit { try post(36, [], to: app) }
  }

  /// Looks again every few milliseconds, for at most `time`.
  private static func wait(_ time: Duration, until isDone: () -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + time
    while !isDone() {
      if ContinuousClock.now >= end { return false }
      try await Task.sleep(for: .milliseconds(10))
    }
    return true
  }

  /// Selects what a field holds, so that typing replaces it. Browsers ignore ⌘A sent to them this
  /// way in some pages, so the selection is checked and the text deleted if need be.
  private func empty(_ element: AXUIElement, _ old: String, of app: NSRunningApplication)
    async throws
  {
    let length = old.utf16.count
    var range = CFRange(location: 0, length: length)
    if let all = AXValueCreate(.cfRange, &range) {
      AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, all)
    }
    for _ in 0..<5 {
      try await Task.sleep(for: .milliseconds(30))
      var now = CFRange()
      if let raw = ScreenReader.attribute(element, kAXSelectedTextRangeAttribute),
        CFGetTypeID(raw) == AXValueGetTypeID(), AXValueGetValue(raw as! AXValue, .cfRange, &now),
        now.location == 0, now.length >= length
      {
        return
      }
    }
    guard old.count <= 200 else { throw Problem("The text in that field could not be replaced.") }
    try post(124, .maskCommand, to: app)
    for _ in 0..<old.count {
      try post(51, [], to: app)
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(80))
  }

  /// Key events carry about 20 UTF-16 units; characters are never split.
  static func chunks(_ text: String) -> [String] {
    var result: [String] = []
    var part = ""
    for character in text {
      if character.isNewline {
        if !part.isEmpty { result.append(part) }
        result.append("\n")
        part = ""
        continue
      }
      if !part.isEmpty, part.utf16.count + character.utf16.count > 18 {
        result.append(part)
        part = ""
      }
      part.append(character)
    }
    if !part.isEmpty { result.append(part) }
    return result
  }

  private func scroll(_ direction: String, in app: NSRunningApplication) throws {
    guard let window = ScreenReader.window(of: app.processIdentifier),
      let rect = Self.frame(of: window), rect.width > 0, rect.height > 0,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
        wheel1: Int32(rect.height * pace.scrollFraction) * (direction == "up" ? 1 : -1),
        wheel2: 0, wheel3: 0)
    else { throw Problem("Nothing to scroll.") }
    // Windwake itself floats over a corner, so try more than the middle.
    let points = [(0.5, 0.5), (0.35, 0.6), (0.65, 0.75), (0.25, 0.8)].map {
      CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1)
    }
    guard let point = points.first(where: { (try? requireOwner(of: $0, app)) != nil }) else {
      throw Problem("Another window covers \(app.localizedName ?? "the app").")
    }
    event.location = point
    event.post(tap: .cghidEventTap)
  }

  private func post(_ code: CGKeyCode, _ flags: CGEventFlags, to app: NSRunningApplication) throws {
    guard app.isActive else { throw Problem("Focus moved away.") }
    for down in [true, false] {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
        throw Problem("That key is unavailable.")
      }
      event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
      event.flags = flags
      event.postToPid(app.processIdentifier)
    }
  }

  private static let codes: [AgentKey: (CGKeyCode, CGEventFlags)] = [
    .enter: (36, []), .escape: (53, []), .tab: (48, []), .up: (126, []), .down: (125, []),
    .left: (123, []), .right: (124, []), .newTab: (17, .maskCommand), .closeTab: (13, .maskCommand),
    .find: (3, .maskCommand), .reload: (15, .maskCommand), .back: (33, .maskCommand),
    .address: (37, .maskCommand), .new: (45, .maskCommand),
  ]

  // MARK: - Control overlay focus and pacing

  var taskAppName: String? { current.flatMap { $0.isTerminated ? nil : name(of: $0) } }
  var isSecureInputActive: Bool { IsSecureEventInputEnabled() }

  /// Shows the agent's own cursor on an element and highlights it briefly. Never runs when the
  /// user holds the pointer.
  private func focus(on element: AXUIElement, label: String) {
    guard !pointerTakenOver, let rect = Self.frame(of: element),
      let frame = Self.controlRect(rect)
    else { return }
    focus(at: ControlPoint(x: frame.midX, y: frame.midY), frame: frame, label: label)
  }

  private func focus(at point: ControlPoint, frame: ControlRect?, label: String) {
    guard !pointerTakenOver else { return }
    highlightToken += 1
    let token = highlightToken
    let rect: ControlRect
    if let frame, frame.isUsable {
      rect = frame
    } else {
      rect = ControlRect(x: point.x - 10, y: point.y - 10, width: 20, height: 20)
    }
    onHighlight?(
      ControlHighlight(frame: rect, label: ScreenState.clean(label, 48), style: .target))
    onCursor?(point)
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(2500))
      guard let self, self.highlightToken == token else { return }
      self.onHighlight?(nil)
      self.onCursor?(nil)
    }
  }

  private func clearFocusSoon(after delay: Duration = .milliseconds(700)) {
    let token = highlightToken
    Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, self.highlightToken == token else { return }
      self.onHighlight?(nil)
      self.onCursor?(nil)
    }
  }

  private func settleAfterAction() async throws {
    if pace.postClickMilliseconds > 0 {
      try await Task.sleep(for: pace.postClickDelay)
    }
    clearFocusSoon()
  }

  private static func controlRect(_ rect: CGRect) -> ControlRect? {
    guard rect.width > 1, rect.height > 1, rect.minX.isFinite, rect.minY.isFinite,
      rect.width.isFinite, rect.height.isFinite
    else { return nil }
    return ControlRect(
      x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width),
      height: Double(rect.height))
  }

  private static func primaryDisplayRect() -> ControlRect {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    return ControlRect(
      x: Double(bounds.minX), y: Double(bounds.minY), width: max(Double(bounds.width), 1),
      height: max(Double(bounds.height), 1))
  }

  private static func activeDisplayBounds() -> [ControlRect] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
    return ids.prefix(Int(count)).map { id in
      let bounds = CGDisplayBounds(id)
      return ControlRect(
        x: Double(bounds.minX), y: Double(bounds.minY), width: Double(bounds.width),
        height: Double(bounds.height))
    }.filter(\.isUsable)
  }

  private static func pointIsOnDisplay(_ point: ControlPoint) -> Bool {
    guard point.isFinite else { return false }
    return activeDisplayBounds().contains { $0.contains(point) }
  }

  // MARK: - Pointer takeover, surveys and guarded pointer actions

  func takeOverPointer() {
    pointerTakenOver = true
    fileDropGate.cancel()
    highlightToken += 1
    onHighlight?(nil)
    onCursor?(nil)
  }

  func returnPointer() {
    pointerTakenOver = false
  }

  // MARK: - Verified file drops

  /// Starts a file drop ticket. Any earlier ticket, stop, takeover, task change or `end()` cancels it.
  func beginFileDrop() -> Int { fileDropGate.begin() }
  func cancelPendingFileDrop() { fileDropGate.cancel() }
  func fileDropIsCurrent(_ ticket: Int) -> Bool {
    fileDropGate.isCurrent(ticket) && !pointerTakenOver
  }

  private struct ResolvedFileDropTarget {
    let target: ControlFileDropTarget
    let element: AXUIElement
  }

  private static func framesMatch(_ a: ControlRect, _ b: ControlRect, tolerance: Double = 2)
    -> Bool
  {
    a.isApproximatelyEqual(to: b, tolerance: tolerance)
  }

  private static func elementLabel(_ element: AXUIElement) -> String {
    ScreenReader.label(
      title: ScreenReader.string(ScreenReader.attribute(element, kAXTitleAttribute)),
      detail: ScreenReader.string(ScreenReader.attribute(element, kAXDescriptionAttribute)),
      placeholder: ScreenReader.string(ScreenReader.attribute(element, kAXPlaceholderValueAttribute)))
  }

  private static func windowBounds(from entry: [String: Any]) -> ControlRect? {
    guard let dict = entry[kCGWindowBounds as String] as? [String: Any] else { return nil }
    func number(_ key: String) -> Double? {
      if let value = dict[key] as? NSNumber { return value.doubleValue }
      if let value = dict[key] as? Double { return value }
      if let value = dict[key] as? Int { return Double(value) }
      return nil
    }
    guard let x = number("X"), let y = number("Y"), let width = number("Width"),
      let height = number("Height")
    else { return nil }
    let rect = ControlRect(x: x, y: y, width: width, height: height)
    return rect.isUsable ? rect : nil
  }

  /// Finds the single allowed, non-blocked window and accessible control under `point`, across all
  /// on-screen eligible windows rather than only the frontmost one. Overlapping allowed windows,
  /// covering apps, non-unique controls and off-display points are refused.
  private func resolveFileDropTarget(at point: ControlPoint, allowedApps: Set<String>?)
    throws -> ResolvedFileDropTarget
  {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access to control files. Turn it on in Settings.")
    }
    guard point.isFinite, Self.pointIsOnDisplay(point) else {
      throw Problem("That point is not on an active display.")
    }
    guard
      let info = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { throw Problem("No app window is available for that drop target.") }

    var covering: [(pid: pid_t, app: NSRunningApplication, name: String, bounds: ControlRect)] = []
    for entry in info {
      guard entry[kCGWindowLayer as String] as? Int == 0,
        let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
        let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
        let bounds = Self.windowBounds(from: entry), bounds.contains(point)
      else { continue }
      let name = name(of: app)
      guard !AgentPolicy.isBlocked(app: name),
        !ControlFilePolicy.excludedAppNames.contains(name.lowercased())
      else { continue }
      if let allowedApps, !allowedApps.contains(name) { continue }
      covering.append((pid, app, name, bounds))
    }
    guard !covering.isEmpty else {
      throw Problem("No allowed window is under that drop target.")
    }
    guard covering.count == 1, let candidate = covering.first else {
      throw Problem("More than one allowed window covers that drop target. Use non-overlapping windows.")
    }
    guard let hit = pointerTarget(at: point), hit.pid == candidate.pid else {
      throw Problem("Another window covers that drop target.")
    }
    guard !hit.isBlockedApp, !AgentPolicy.isBlocked(app: hit.app) else {
      throw Problem("\(hit.app) is off limits to the agent.")
    }
    guard !hit.isSecure else { throw Problem("Password fields are off limits.") }
    guard let hitFrame = hit.frame, hitFrame.isUsable, hitFrame.contains(point) else {
      throw Problem("That drop target has no usable accessible frame.")
    }

    let pid = candidate.pid
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, axTimeout)
    let axWindows = (ScreenReader.attribute(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    var matched: [(element: AXUIElement, title: String, frame: ControlRect)] = []
    for window in axWindows {
      guard let frame = Self.frame(of: window).flatMap(Self.controlRect), frame.isUsable,
        Self.framesMatch(frame, candidate.bounds, tolerance: 8),
        (ScreenReader.attribute(window, kAXMinimizedAttribute) as? Bool) != true
      else { continue }
      let title = ScreenReader.string(ScreenReader.attribute(window, kAXTitleAttribute))
      matched.append((element: window, title: title, frame: frame))
    }
    guard matched.count == 1, let window = matched.first else {
      throw Problem(
        matched.isEmpty
          ? "The app window for that drop target could not be read."
          : "More than one window matches that drop target.")
    }
    guard window.frame.contains(point) else {
      throw Problem("That point is outside the app window.")
    }
    guard hitFrame.intersects(window.frame) else {
      throw Problem("That control is outside the app window.")
    }

    // Count exact accessible matches in this window; anything other than one is ambiguous.
    var queue: [AXUIElement] = [window.element]
    var index = 0
    var matches: [AXUIElement] = []
    let limit = 3000
    while index < queue.count, queue.count <= limit, matches.count <= 1 {
      let element = queue[index]
      index += 1
      let role = ScreenReader.string(ScreenReader.attribute(element, kAXRoleAttribute))
      if role == hit.role, let frame = Self.frame(of: element).flatMap(Self.controlRect),
        Self.framesMatch(frame, hitFrame), Self.elementLabel(element) == hit.label
      {
        matches.append(element)
      }
      if queue.count < limit,
        let children = ScreenReader.attribute(element, kAXChildrenAttribute) as? [AXUIElement]
      {
        queue.append(contentsOf: children.prefix(max(0, limit - queue.count)))
      }
    }
    guard matches.count == 1, let element = matches.first else {
      throw Problem(
        matches.isEmpty
          ? "That drop target is not a readable control."
          : "That drop target is ambiguous: more than one control matches.")
    }
    let identity = ControlWindowIdentity(
      app: hit.app, bundleID: candidate.app.bundleIdentifier, pid: pid, title: window.title,
      frame: window.frame, isBlockedApp: false)
    return ResolvedFileDropTarget(
      target: ControlFileDropTarget(
        point: point, target: hit, window: identity, matchCount: matches.count),
      element: element)
  }

  /// Resolves one explicit accessible drop target across allowed on-screen windows.
  func fileDropTarget(at point: ControlPoint, allowedApps: Set<String>? = nil) throws
    -> ControlFileDropTarget
  {
    try resolveFileDropTarget(at: point, allowedApps: allowedApps).target
  }

  private static func elementFileURL(_ value: CFTypeRef?) -> URL? {
    guard let value else { return nil }
    if let url = value as? URL { return url.isFileURL ? url : nil }
    if let url = value as? NSURL { return url.isFileURL ? url as URL : nil }
    if let text = value as? String, let url = URL(string: text), url.isFileURL { return url }
    return nil
  }

  /// Re-checks a stored target immediately before mutating files. Verifies the window, frame,
  /// role, label, uniqueness and, when Finder exposes it, the exact file/folder URL.
  private func verifyFileDropTarget(
    _ stored: ControlFileDropTarget, file: ControlFileReference, isDestination: Bool,
    allowedApps: Set<String>?
  ) throws {
    let resolved = try resolveFileDropTarget(at: stored.point, allowedApps: allowedApps)
    let live = resolved.target
    guard live.window.app == stored.window.app, live.window.pid == stored.window.pid,
      live.window.title == stored.window.title,
      Self.framesMatch(live.window.frame, stored.window.frame),
      live.target.pid == stored.target.pid, live.target.app == stored.target.app,
      live.target.role == stored.target.role, live.target.label == stored.target.label,
      live.target.isSecure == stored.target.isSecure, live.target.isText == stored.target.isText,
      let liveFrame = live.target.frame, let storedFrame = stored.target.frame,
      Self.framesMatch(liveFrame, storedFrame), live.matchCount == 1
    else {
      throw Problem("The file drop target changed. Check the windows and try again.")
    }
    if let issue = ControlFilePolicy.targetIssue(live, file: file, isDestination: isDestination) {
      throw Problem(issue)
    }
    if let url = Self.elementFileURL(
      ScreenReader.attribute(resolved.element, kAXURLAttribute as String))
    {
      let expected = file.url.standardizedFileURL.path
      guard url.standardizedFileURL.path == expected else {
        throw Problem(
          "The control at that point is for a different \(isDestination ? "folder" : "file").")
      }
    }
  }

  /// Filesystem checks that complement the pure path policy: no symlink in the path, one regular
  /// file only, an existing plain destination folder, no collision and readable/writable access.
  private func validatedFileDropPaths(_ drop: ControlFileDrop) throws
    -> (source: URL, folder: URL, destination: URL)
  {
    if let issue = ControlFilePolicy.pathIssue(
      source: drop.sourceFile, destinationFolder: drop.destinationFolder)
    {
      throw Problem(issue)
    }
    let fm = FileManager.default
    let source = drop.sourceFile.url.standardizedFileURL
    let folder = drop.destinationFolder.url.standardizedFileURL
    guard source.resolvingSymlinksInPath().standardizedFileURL.path == source.path,
      folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.path
    else { throw Problem("File drop paths cannot go through links or shortcuts.") }
    func values(_ url: URL) throws -> URLResourceValues {
      do {
        return try url.resourceValues(
          forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .isPackageKey])
      } catch {
        throw Problem("That file or folder is no longer there.")
      }
    }
    let sourceValues = try values(source)
    let folderValues = try values(folder)
    guard sourceValues.isSymbolicLink != true, folderValues.isSymbolicLink != true else {
      throw Problem("File drop paths cannot be links.")
    }
    guard sourceValues.isRegularFile == true, sourceValues.isDirectory != true,
      sourceValues.isPackage != true
    else {
      throw Problem(
        "Only one regular file can be dropped; folders, apps and bundles are off limits.")
    }
    guard folderValues.isDirectory == true, folderValues.isPackage != true else {
      throw Problem("The destination must be a plain folder.")
    }
    guard fm.isReadableFile(atPath: source.path) else {
      throw Problem("That source file cannot be read.")
    }
    guard fm.isWritableFile(atPath: folder.path) else {
      throw Problem("That destination folder is not writable.")
    }
    let destination = folder.appendingPathComponent(source.lastPathComponent, isDirectory: false)
    guard !fm.fileExists(atPath: destination.path) else {
      throw Problem(
        "A file named “\(ScreenState.clean(source.lastPathComponent, 60))” is already in that folder.")
    }
    return (source, folder, destination)
  }

  /// Performs one explicit, already-confirmed copy or move without using a pasteboard or synthetic
  /// drag. Stop, takeover or a newer drop invalidates the ticket before any filesystem mutation.
  func performFileDrop(_ drop: ControlFileDrop, ticket: Int) async throws -> String {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access to control files. Turn it on in Settings.")
    }
    guard !IsSecureEventInputEnabled() else {
      throw Problem("Secure keyboard entry is on. File drops are unavailable.")
    }
    guard !pointerTakenOver else {
      throw Problem("You have the mouse. Hand control back to Windwake first.")
    }
    guard fileDropIsCurrent(ticket) else {
      throw Problem("The file drop was cancelled because the task stopped or you took over.")
    }
    let apps = Set([drop.source.window.app, drop.destination.window.app])
    if let issue = ControlFilePolicy.issue(
      for: drop, granted: apps, pointerArmed: true)
    {
      throw Problem(issue)
    }
    try Task.checkCancellation()
    let paths = try validatedFileDropPaths(drop)
    try verifyFileDropTarget(
      drop.source, file: drop.sourceFile, isDestination: false, allowedApps: apps)
    try verifyFileDropTarget(
      drop.destination, file: drop.destinationFolder, isDestination: true, allowedApps: apps)
    guard fileDropIsCurrent(ticket) else {
      throw Problem("The file drop was cancelled because the task stopped or you took over.")
    }
    guard !IsSecureEventInputEnabled() else {
      throw Problem("Secure keyboard entry is on. File drops are unavailable.")
    }
    try Task.checkCancellation()
    let checked = try validatedFileDropPaths(drop)
    guard checked.source.path == paths.source.path,
      checked.folder.path == paths.folder.path,
      checked.destination.path == paths.destination.path
    else { throw Problem("The file drop paths changed before the drop could run.") }
    let fm = FileManager.default
    do {
      switch drop.operation {
      case .move:
        try fm.moveItem(at: checked.source, to: checked.destination)
      case .copy:
        try fm.copyItem(at: checked.source, to: checked.destination)
      }
    } catch {
      throw Problem(
        "The file could not be \(drop.operation == .move ? "moved" : "copied"): \(error.localizedDescription)")
    }
    let verb = drop.operation == .move ? "Moved" : "Copied"
    return
      "\(verb) “\(ScreenState.clean(checked.source.lastPathComponent, 60))” to “\(ScreenState.clean(checked.folder.lastPathComponent, 60))”."
  }

  /// The frontmost app other than Windwake, using window-owner metadata only (no titles, no pixels).
  private func frontmostExternalApp() -> NSRunningApplication? {
    let ours = Bundle.main.bundleIdentifier ?? "app.openfall.desktop"
    guard
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return nil }
    for window in windows {
      guard window[kCGWindowLayer as String] as? Int == 0,
        let pid = window[kCGWindowOwnerPID as String] as? pid_t,
        let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
        app.bundleIdentifier != ours
      else { continue }
      return app
    }
    return nil
  }

  private func controlApp(preferTaskApp: Bool) -> NSRunningApplication? {
    let preferred = preferTaskApp ? current.flatMap { $0.isTerminated ? nil : $0 } : nil
    return preferred ?? frontmostExternalApp() ?? current
  }

  /// App, bundle ID, front-window title and browser page address for live policy gates.
  func currentActionContext(preferTaskApp: Bool = true) -> PrivacyActionContext? {
    guard let app = controlApp(preferTaskApp: preferTaskApp), !app.isTerminated else {
      return nil
    }
    let appName = name(of: app)
    let browser = ScreenReader.isBrowser(app.bundleIdentifier)
    guard let window = ScreenReader.window(of: app.processIdentifier) else {
      return PrivacyActionContext(
        app: appName, bundleID: app.bundleIdentifier, isBrowser: browser)
    }
    let title = ScreenReader.string(ScreenReader.attribute(window, kAXTitleAttribute))
    let url = browser ? ScreenReader.webAreaAddress(of: window) : nil
    return PrivacyActionContext(
      app: appName, bundleID: app.bundleIdentifier, windowTitle: title, url: url,
      isBrowser: browser)
  }

  /// Read-only survey of the task app (when preferred) or the frontmost other app.
  func controlSurvey(preferTaskApp: Bool = true) async -> ControlSurveyResult {
    guard AXIsProcessTrusted() else {
      return .unavailable(
        "Enable Windwake in System Settings → Privacy & Security → Accessibility first.")
    }
    guard let app = controlApp(preferTaskApp: preferTaskApp), !app.isTerminated else {
      return .unavailable("No app window is available for control.")
    }
    let appName = name(of: app)
    guard !AgentPolicy.isBlocked(app: appName) else {
      return .refused("\(appName) is off limits to the agent.")
    }
    let pid = app.processIdentifier
    let browser = ScreenReader.isBrowser(app.bundleIdentifier)
    let read = await Task.detached(priority: .userInitiated) {
      ScreenReader.read(
        pid: pid, app: appName, bundleID: app.bundleIdentifier, browser: browser, tabs: true)
    }.value
    let windowFrame =
      ScreenReader.window(of: pid).flatMap { Self.frame(of: $0) }.flatMap { Self.controlRect($0) }
      ?? Self.primaryDisplayRect().insetBy(24)
    var targets: [ControlTarget] = []
    for line in read.state.lines {
      guard case .control(let control) = line, let ref = read.elements[control.id] else { continue }
      let rect = Self.frame(of: ref.element).flatMap(Self.controlRect)
      let enabled = (ScreenReader.attribute(ref.element, kAXEnabledAttribute) as? Bool) ?? true
      targets.append(
        ControlTarget(
          id: control.id, kind: control.kind, label: control.label, isSecure: control.isSecure,
          isEnabled: enabled, frame: rect))
    }
    let screen = ScreenState(
      app: appName, window: read.state.window, isBrowser: browser, lines: read.state.lines,
      inView: read.state.inView, bundleID: app.bundleIdentifier, url: read.state.url)
    return .ready(
      ControlSurvey(
        app: appName, window: read.state.window, windowFrame: windowFrame, targets: targets,
        screen: screen, elements: read.elements, pid: pid))
  }

  /// AX hit test under a point, without reading any field value. Nil outside displays or AX.
  func pointerTarget(at point: ControlPoint) -> PointerTarget? {
    guard point.isFinite, AXIsProcessTrusted(), Self.pointIsOnDisplay(point) else { return nil }
    var hit: AXUIElement?
    var pid: pid_t = 0
    let cgPoint = CGPoint(x: point.x, y: point.y)
    guard
      AXUIElementCopyElementAtPosition(
        AXUIElementCreateSystemWide(), Float(cgPoint.x), Float(cgPoint.y), &hit) == .success,
      let hit, AXUIElementGetPid(hit, &pid) == .success,
      let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated
    else { return nil }
    let appName = name(of: app)
    let role = ScreenReader.string(ScreenReader.attribute(hit, kAXRoleAttribute))
    let subrole = ScreenReader.string(ScreenReader.attribute(hit, kAXSubroleAttribute))
    let label = ScreenReader.label(
      title: ScreenReader.string(ScreenReader.attribute(hit, kAXTitleAttribute)),
      detail: ScreenReader.string(ScreenReader.attribute(hit, kAXDescriptionAttribute)),
      placeholder: ScreenReader.string(ScreenReader.attribute(hit, kAXPlaceholderValueAttribute)))
    let frame = Self.frame(of: hit).flatMap(Self.controlRect)
    let isText = ScreenReader.kind(role).map { $0 == .field || $0 == .area } ?? false
    return PointerTarget(
      app: appName, bundleID: app.bundleIdentifier, pid: pid, role: role, label: label,
      isSecure: ScreenReader.isSecure(role: role, subrole: subrole), isText: isText, frame: frame,
      isBlockedApp: AgentPolicy.isBlocked(app: appName))
  }

  /// Performs a numbered element click through Accessibility, re-verifying the exact element.
  func performSurveyClick(_ survey: ControlSurvey, target: ControlTarget) async throws -> String {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access. Turn it on in Settings.")
    }
    guard !IsSecureEventInputEnabled() else { throw Problem("A password prompt is open.") }
    guard !AgentPolicy.isBlocked(app: survey.app) else {
      throw Problem("\(survey.app) is off limits to the agent.")
    }
    guard let app = NSRunningApplication(processIdentifier: survey.pid), !app.isTerminated else {
      throw Problem("The app is no longer open.")
    }
    guard let ref = survey.elements[target.id], let shown = survey.screen.control(target.id) else {
      throw Problem("That control is gone.")
    }
    let element = ref.element
    AXUIElementSetMessagingTimeout(element, axTimeout)
    var elementPid: pid_t = 0
    guard AXUIElementGetPid(element, &elementPid) == .success, elementPid == survey.pid else {
      throw Problem("That control changed since the screen was read.")
    }
    let role = ScreenReader.string(ScreenReader.attribute(element, kAXRoleAttribute))
    let subrole = ScreenReader.string(ScreenReader.attribute(element, kAXSubroleAttribute))
    guard !ScreenReader.isSecure(role: role, subrole: subrole), !target.isSecure, !shown.isSecure
    else { throw Problem("Password fields are off limits.") }
    guard ScreenReader.kind(role) == target.kind else {
      throw Problem("That control changed since the screen was read.")
    }
    guard (ScreenReader.attribute(element, kAXEnabledAttribute) as? Bool) ?? true else {
      throw Problem("That control is no longer available.")
    }
    let now = ScreenReader.label(
      title: ScreenReader.string(ScreenReader.attribute(element, kAXTitleAttribute)),
      detail: ScreenReader.string(ScreenReader.attribute(element, kAXDescriptionAttribute)),
      placeholder: ScreenReader.string(ScreenReader.attribute(element, kAXPlaceholderValueAttribute)))
    guard now.isEmpty || now == target.label else {
      throw Problem("That control changed since the screen was read.")
    }
    focus(on: element, label: target.label)
    if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
      try await settleAfterAction()
      return "Clicked \(target.spokenName) in \(survey.app)."
    }
    guard !pointerTakenOver else {
      clearFocusSoon(after: .milliseconds(100))
      throw Problem("You have the mouse. Hand control back to Windwake first.")
    }
    if try await bringToFront(app, within: .seconds(2)) {
      try click(element, in: app)
      try await settleAfterAction()
      return "Clicked \(target.spokenName) in \(survey.app)."
    }
    clearFocusSoon(after: .milliseconds(100))
    throw Problem("\(survey.app) could not be brought to the front to click that control.")
  }

  private func runningApp(for target: PointerTarget) throws -> NSRunningApplication {
    guard !target.isBlockedApp, !AgentPolicy.isBlocked(app: target.app) else {
      throw Problem("\(target.app) is off limits to the agent.")
    }
    guard target.pid > 0, let app = NSRunningApplication(processIdentifier: target.pid),
      !app.isTerminated
    else { throw Problem("The app is no longer open.") }
    guard name(of: app) == target.app else {
      throw Problem("The app changed since that target was read.")
    }
    return app
  }

  /// Re-verifies the exact pointer target, display, front window and security right before acting.
  private func verifyPointerTarget(
    _ target: PointerTarget, at point: ControlPoint, in app: NSRunningApplication
  ) throws -> PointerTarget {
    guard point.isFinite, Self.pointIsOnDisplay(point) else {
      throw Problem("That point is not on a display.")
    }
    guard let window = ScreenReader.window(of: app.processIdentifier).flatMap({ Self.frame(of: $0) }),
      let windowRect = Self.controlRect(window)
    else { throw Problem("The app has no readable front window.") }
    guard windowRect.contains(point) else {
      throw Problem("That point is outside the app window.")
    }
    guard let live = pointerTarget(at: point), live.pid == app.processIdentifier else {
      throw Problem("Another window covers that point.")
    }
    guard live.pid == target.pid, live.role == target.role, live.label == target.label else {
      throw Problem("The control under that point changed. Check the screen and try again.")
    }
    guard !live.isBlockedApp, !AgentPolicy.isBlocked(app: live.app) else {
      throw Problem("\(live.app) is off limits to the agent.")
    }
    guard !live.isSecure else { throw Problem("Password fields are off limits.") }
    return live
  }

  /// Performs an explicitly user-started guarded pointer click, dwell click or in-app drag.
  /// Refuses blocked apps, password fields, points outside the app's front window and cross-app
  /// drags. Never puts files or text on a pasteboard.
  func performGuardedGesture(_ gesture: ControlGesture) async throws -> String {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access. Turn it on in Settings.")
    }
    guard !IsSecureEventInputEnabled() else {
      throw Problem("Secure keyboard entry is on. Pointer control is unavailable.")
    }
    guard !pointerTakenOver else {
      throw Problem("You have the mouse. Hand control back to Windwake first.")
    }
    switch gesture {
    case .click(let point, let target):
      guard let target else { throw Problem("Nothing readable is under that point.") }
      return try await performGuardedClick(at: point, target: target)
    case .dwell(let point, let target):
      return try await performGuardedClick(at: point, target: target)
    case .drag(let from, let to, let source, let destination):
      guard source.pid == destination.pid, source.app == destination.app else {
        throw Problem("Dragging between apps is off limits.")
      }
      let app = try runningApp(for: source)
      let start = try verifyPointerTarget(source, at: from, in: app)
      let end = try verifyPointerTarget(destination, at: to, in: app)
      guard !start.isSecure, !end.isSecure else { throw Problem("Password fields are off limits.") }
      focus(at: from, frame: start.frame, label: "Drag \(start.spokenName)")
      try await postDrag(from: from, to: to)
      try await settleAfterAction()
      return "Dragged \(start.spokenName) to \(end.spokenName) in \(start.app)."
    }
  }

  private func performGuardedClick(
    at point: ControlPoint, target: PointerTarget
  ) async throws -> String {
    let app = try runningApp(for: target)
    let live = try verifyPointerTarget(target, at: point, in: app)
    guard !live.isSecure else { throw Problem("Password fields are off limits.") }
    focus(at: point, frame: live.frame, label: live.label)
    try postClick(at: point)
    try await settleAfterAction()
    return "Clicked \(live.spokenName) in \(live.app)."
  }

  private func postClick(at point: ControlPoint) throws {
    guard !pointerTakenOver, !IsSecureEventInputEnabled() else {
      throw Problem("Pointer control is unavailable right now.")
    }
    let cgPoint = CGPoint(x: point.x, y: point.y)
    guard CGWarpMouseCursorPosition(cgPoint) == .success else {
      throw Problem("That point cannot be clicked.")
    }
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      guard
        let event = CGEvent(
          mouseEventSource: nil, mouseType: type, mouseCursorPosition: cgPoint, mouseButton: .left)
      else { throw Problem("That point cannot be clicked.") }
      event.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
      event.post(tap: .cghidEventTap)
    }
  }

  private func postDrag(from: ControlPoint, to: ControlPoint) async throws {
    guard !pointerTakenOver, !IsSecureEventInputEnabled() else {
      throw Problem("Pointer control is unavailable right now.")
    }
    let start = CGPoint(x: from.x, y: from.y)
    guard CGWarpMouseCursorPosition(start) == .success,
      let down = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: start,
        mouseButton: .left)
    else { throw Problem("That drag cannot start.") }
    down.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
    down.post(tap: .cghidEventTap)
    var lastPoint = start
    // Even if the task is cancelled or Secure Input turns on mid-drag, release the mouse button.
    defer {
      _ = CGWarpMouseCursorPosition(lastPoint)
      if let up = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: lastPoint,
        mouseButton: .left)
      {
        up.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
        up.post(tap: .cghidEventTap)
      }
    }
    let steps = 12
    for step in 1..<steps {
      try Task.checkCancellation()
      let t = Double(step) / Double(steps)
      let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
      guard
        let drag = CGEvent(
          mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: point,
          mouseButton: .left)
      else { continue }
      drag.setIntegerValueField(.eventSourceUserData, value: Self.eventTag)
      drag.post(tap: .cghidEventTap)
      lastPoint = point
      let pause = pace == .careful ? 28 : pace == .balanced ? 16 : 8
      try await Task.sleep(for: .milliseconds(pause))
    }
  }

  // MARK: - Window management and scroll commands

  private static func windowSnapshot(
    of window: AXUIElement, app: String, bundleID: String?, pid: pid_t
  ) -> ControlWindowSnapshot? {
    guard let frame = Self.frame(of: window).flatMap(Self.controlRect), frame.isUsable else {
      return nil
    }
    let title = ScreenReader.string(ScreenReader.attribute(window, kAXTitleAttribute))
    let minimized = (ScreenReader.attribute(window, kAXMinimizedAttribute) as? Bool) ?? false
    return ControlWindowSnapshot(
      app: app, bundleID: bundleID, pid: pid, title: title, frame: frame,
      isMinimized: minimized)
  }

  private static func matchingWindows(
    _ windows: [AXUIElement], snapshot: ControlWindowSnapshot, tolerance: Double = 2
  ) -> [AXUIElement] {
    windows.filter { window in
      guard let live = Self.windowSnapshot(
        of: window, app: snapshot.app, bundleID: snapshot.bundleID, pid: snapshot.pid)
      else { return false }
      return live.matches(snapshot, tolerance: tolerance)
    }
  }

  /// Next/previous, minimize and zoom commands for the task app (or the frontmost other app).
  func performWindowCommand(_ command: ControlWindowCommand, preferTaskApp: Bool = true) async throws
    -> String
  {
    lastWindowUndo = nil
    let result = try await performWindowCommandResult(command, preferTaskApp: preferTaskApp)
    lastWindowUndo = result.undo
    return result.message
  }

  /// Returns and clears the undo entry recorded by the most recent `performWindowCommand` call.
  func consumeLastWindowUndo() -> ControlWindowUndo? {
    defer { lastWindowUndo = nil }
    return lastWindowUndo
  }

  /// Same window commands, also returning undo information only when Windwake can identify and
  /// later verify the exact window state. Native zoom-button actions are intentionally not undoable.
  func performWindowCommandResult(
    _ command: ControlWindowCommand, preferTaskApp: Bool = true
  ) async throws -> ControlWindowCommandResult {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access. Turn it on in Settings.")
    }
    guard let app = controlApp(preferTaskApp: preferTaskApp), !app.isTerminated else {
      throw Problem("No app window is available for control.")
    }
    let appName = name(of: app)
    guard !AgentPolicy.isBlocked(app: appName) else {
      throw Problem("\(appName) is off limits to the agent.")
    }
    let pid = app.processIdentifier
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, axTimeout)
    let windows = (ScreenReader.attribute(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    guard let focused = ScreenReader.window(of: pid) ?? windows.first else {
      throw Problem("\(appName) has no readable window.")
    }
    switch command {
    case .nextWindow, .previousWindow:
      guard windows.count > 1 else {
        return ControlWindowCommandResult(message: "\(appName) has only one window.")
      }
      let index = windows.firstIndex { CFEqual($0, focused) } ?? 0
      let offset = command == .nextWindow ? 1 : -1
      let next = windows[(index + offset + windows.count) % windows.count]
      let from = Self.windowSnapshot(
        of: focused, app: appName, bundleID: app.bundleIdentifier, pid: pid)
      let to = Self.windowSnapshot(
        of: next, app: appName, bundleID: app.bundleIdentifier, pid: pid)
      focus(on: next, label: command.label)
      AXUIElementSetAttributeValue(next, kAXMainAttribute as CFString, kCFBooleanTrue)
      AXUIElementSetAttributeValue(next, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      _ = AXUIElementPerformAction(next, kAXRaiseAction as CFString)
      _ = try? await bringToFront(app, within: .milliseconds(600))
      clearFocusSoon()
      var undo: ControlWindowUndo?
      if let from, let to, Self.matchingWindows(windows, snapshot: from).count == 1,
        Self.matchingWindows(windows, snapshot: to).count == 1,
        let nowWindow = ScreenReader.window(of: pid),
        let now = Self.windowSnapshot(
          of: nowWindow, app: appName, bundleID: app.bundleIdentifier, pid: pid),
        now.matches(to)
      {
        undo = .switchBack(from: now, to: from)
      }
      let message =
        command == .nextWindow
        ? "Switched to the next window of \(appName)." : "Switched to the previous window of \(appName)."
      return ControlWindowCommandResult(message: message, undo: undo)
    case .minimize:
      let before = Self.windowSnapshot(
        of: focused, app: appName, bundleID: app.bundleIdentifier, pid: pid)
      guard AXUIElementSetAttributeValue(focused, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
        == .success
      else { throw Problem("\(appName) did not minimize its window.") }
      var undo: ControlWindowUndo?
      if let before, before.isUsable, Self.matchingWindows(windows, snapshot: before).count == 1 {
        let minimized = ControlWindowSnapshot(
          app: before.app, bundleID: before.bundleID, pid: before.pid, title: before.title,
          frame: before.frame, isMinimized: true)
        undo = .restoreMinimized(minimized)
      }
      return ControlWindowCommandResult(
        message: "Minimized the front window of \(appName).", undo: undo)
    case .zoom:
      if let button = ScreenReader.element(ScreenReader.attribute(focused, kAXZoomButtonAttribute)),
        AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
      {
        // The app's own zoom button is app-specific and may toggle full screen or a saved frame;
        // never claim an undo we cannot verify.
        return ControlWindowCommandResult(message: "Zoomed the front window of \(appName).")
      }
      let before = Self.windowSnapshot(
        of: focused, app: appName, bundleID: app.bundleIdentifier, pid: pid)
      guard let current = Self.frame(of: focused).flatMap({ Self.controlRect($0) }),
        let display = Self.activeDisplayBounds().first(where: { $0.contains(current.center) })
      else { throw Problem("\(appName) did not allow its window to be resized.") }
      focus(on: focused, label: command.label)
      let target = display.insetBy(24)
      guard setAXFrame(target, of: focused) else {
        clearFocusSoon(after: .milliseconds(100))
        throw Problem("\(appName) did not allow its window to be resized.")
      }
      clearFocusSoon()
      var undo: ControlWindowUndo?
      if let before, before.isUsable,
        Self.matchingWindows(windows, snapshot: before).count == 1,
        let after = Self.windowSnapshot(
          of: focused, app: appName, bundleID: app.bundleIdentifier, pid: pid),
        Self.framesMatch(after.frame, target, tolerance: 3),
        Self.matchingWindows(windows, snapshot: after).count == 1
      {
        undo = .restoreFrame(after, previous: current)
      }
      return ControlWindowCommandResult(
        message: "Resized the front window of \(appName).", undo: undo)
    }
  }

  /// Re-verifies the exact window and restores a supported, previously recorded state change.
  func restoreWindowChange(_ change: ControlWindowUndo) async throws -> String {
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access to undo window changes. Turn it on in Settings.")
    }
    guard !IsSecureEventInputEnabled() else { throw Problem("A password prompt is open.") }
    guard !pointerTakenOver else {
      throw Problem("You have the mouse. Hand control back to Windwake first.")
    }
    guard change.isUsable else { throw Problem("That window change is not usable for undo.") }
    let snapshot: ControlWindowSnapshot
    switch change {
    case .restoreMinimized(let window): snapshot = window
    case .switchBack(let from, _): snapshot = from
    case .restoreFrame(let window, _): snapshot = window
    }
    guard !AgentPolicy.isBlocked(app: snapshot.app) else {
      throw Problem("\(snapshot.app) is off limits to the agent.")
    }
    guard let app = NSRunningApplication(processIdentifier: snapshot.pid), !app.isTerminated,
      name(of: app) == snapshot.app
    else { throw Problem("The app changed since that window step.") }
    let pid = app.processIdentifier
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, axTimeout)
    let windows = (ScreenReader.attribute(root, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    switch change {
    case .restoreMinimized(let target):
      let matches = Self.matchingWindows(windows, snapshot: target)
      guard matches.count == 1, let window = matches.first else {
        throw Problem(
          matches.isEmpty ? "That window is no longer open." : "That window is ambiguous now.")
      }
      guard ((ScreenReader.attribute(window, kAXMinimizedAttribute) as? Bool) ?? false) else {
        throw Problem("That window is not minimized now.")
      }
      guard
        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
          == .success
      else { throw Problem("The app did not restore its window.") }
      _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
      _ = try? await bringToFront(app, within: .milliseconds(600))
      guard
        ((ScreenReader.attribute(window, kAXMinimizedAttribute) as? Bool) ?? false) == false
      else { throw Problem("Windwake could not verify the window was restored.") }
      return "Restored \(target.displayName)."
    case .switchBack(let from, let to):
      guard let current = ScreenReader.window(of: pid),
        let currentSnapshot = Self.windowSnapshot(
          of: current, app: snapshot.app, bundleID: snapshot.bundleID, pid: pid),
        currentSnapshot.matches(from)
      else { throw Problem("The front window changed since Windwake switched it.") }
      let matches = Self.matchingWindows(windows, snapshot: to)
      guard matches.count == 1, let target = matches.first else {
        throw Problem(
          matches.isEmpty ? "The previous window is no longer open." : "The previous window is ambiguous now.")
      }
      guard
        ((ScreenReader.attribute(target, kAXMinimizedAttribute) as? Bool) ?? false) == false
      else { throw Problem("The previous window is minimized now.") }
      focus(on: target, label: "Switch back")
      AXUIElementSetAttributeValue(target, kAXMainAttribute as CFString, kCFBooleanTrue)
      AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      _ = AXUIElementPerformAction(target, kAXRaiseAction as CFString)
      _ = try? await bringToFront(app, within: .milliseconds(600))
      guard let now = ScreenReader.window(of: pid),
        let nowSnapshot = Self.windowSnapshot(
          of: now, app: snapshot.app, bundleID: snapshot.bundleID, pid: pid),
        nowSnapshot.matches(to)
      else { throw Problem("Windwake could not verify the window switch back.") }
      clearFocusSoon()
      return "Switched back to \(to.displayName)."
    case .restoreFrame(let target, let previous):
      let matches = Self.matchingWindows(windows, snapshot: target)
      guard matches.count == 1, let window = matches.first else {
        throw Problem(
          matches.isEmpty ? "That window is no longer open." : "That window is ambiguous now.")
      }
      guard let current = Self.frame(of: window).flatMap(Self.controlRect),
        Self.framesMatch(current, target.frame)
      else { throw Problem("That window moved or changed since Windwake resized it.") }
      guard setAXFrame(previous, of: window) else {
        throw Problem("The app did not restore its window size.")
      }
      guard let restored = Self.frame(of: window).flatMap(Self.controlRect),
        Self.framesMatch(restored, previous, tolerance: 3)
      else { throw Problem("Windwake could not verify the window size was restored.") }
      return "Restored \(target.displayName) to its previous size."
    }
  }

  private func setAXFrame(_ rect: ControlRect, of window: AXUIElement) -> Bool {
    var origin = CGPoint(x: rect.x, y: rect.y)
    var size = CGSize(width: rect.width, height: rect.height)
    guard let position = AXValueCreate(.cgPoint, &origin),
      let extent = AXValueCreate(.cgSize, &size)
    else { return false }
    let moved = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
    let resized = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, extent)
    return moved == .success && resized == .success
  }

  /// Scrolls the task app (or frontmost other app) in response to a control command.
  func performScrollCommand(_ direction: String, preferTaskApp: Bool = true) async throws -> String {
    guard ["up", "down", "left", "right"].contains(direction) else {
      throw Problem("Scroll up, down, left or right.")
    }
    guard AXIsProcessTrusted() else {
      throw Problem("Windwake needs Accessibility access. Turn it on in Settings.")
    }
    guard !IsSecureEventInputEnabled() else { throw Problem("A password prompt is open.") }
    guard let app = controlApp(preferTaskApp: preferTaskApp), !app.isTerminated else {
      throw Problem("No app window is available for control.")
    }
    let appName = name(of: app)
    guard !AgentPolicy.isBlocked(app: appName) else {
      throw Problem("\(appName) is off limits to the agent.")
    }
    guard try await bringToFront(app, within: .seconds(2)) else {
      throw Problem("\(appName) could not be brought to the front.")
    }
    if direction == "up" || direction == "down" {
      try scroll(direction, in: app)
      try await settleAfterAction()
      return "Scrolled \(direction)."
    }
    guard let window = ScreenReader.window(of: app.processIdentifier),
      let rect = Self.frame(of: window), rect.width > 0, rect.height > 0,
      let event = CGEvent(
        scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0,
        wheel2: Int32(Double(rect.width) * pace.scrollFraction) * (direction == "left" ? 1 : -1),
        wheel3: 0)
    else { throw Problem("Nothing to scroll.") }
    let points = [(0.5, 0.5), (0.35, 0.6), (0.65, 0.75), (0.25, 0.8)].map {
      CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1)
    }
    guard let point = points.first(where: { (try? requireOwner(of: $0, app)) != nil }) else {
      throw Problem("Another window covers \(appName).")
    }
    event.location = point
    event.post(tap: .cghidEventTap)
    try await settleAfterAction()
    return "Scrolled \(direction)."
  }
}
