import Foundation

/// One control the agent may address by id. Ids are valid for one observation only.
public struct ScreenControl: Equatable, Sendable {
  public enum Kind: String, Sendable {
    case button, link, field, area, checkbox, radio, menu, tab, item
  }
  public let id: Int
  public let kind: Kind
  public let label: String
  public let value: String
  public let isSecure: Bool
  /// The address or search field of a browser's own toolbar, never one inside a page.
  public let isAddressBar: Bool
  /// Part of the browser itself, such as its find bar. No page can read it.
  public let isBrowserUI: Bool
  /// The page itself says this is a search field.
  public let isSearch: Bool
  public init(
    id: Int, kind: Kind, label: String, value: String = "", isSecure: Bool = false,
    isAddressBar: Bool = false, isBrowserUI: Bool = false, isSearch: Bool = false
  ) {
    self.id = id
    self.kind = kind
    self.label = label
    self.value = value
    self.isSecure = isSecure
    self.isAddressBar = isAddressBar
    self.isBrowserUI = isBrowserUI
    self.isSearch = isSearch
  }
  public var acceptsText: Bool { kind == .field || kind == .area }
}

public enum ScreenLine: Equatable, Sendable {
  case control(ScreenControl)
  case text(String)
}

/// What is visible in the front window, in reading order.
public struct ScreenState: Equatable, Sendable {
  public let app: String
  public let window: String
  public let isBrowser: Bool
  public let lines: [ScreenLine]
  /// The lines in view, when the page has more than that.
  public let inView: Range<Int>?
  /// The app's bundle identifier, when known, so bundle-ID permission rules apply.
  public let bundleID: String?
  /// The page address for browser reads, when Accessibility exposes it, so site rules apply.
  public let url: URL?
  public init(
    app: String, window: String, isBrowser: Bool = false, lines: [ScreenLine],
    inView: Range<Int>? = nil, bundleID: String? = nil, url: URL? = nil
  ) {
    self.inView = inView
    self.app = app
    self.window = window
    self.isBrowser = isBrowser
    self.lines = lines
    self.bundleID = bundleID
    self.url = url
  }
  public var controls: [ScreenControl] {
    lines.compactMap { if case .control(let control) = $0 { control } else { nil } }
  }
  public func control(_ id: Int) -> ScreenControl? {
    for case .control(let control) in lines where control.id == id { return control }
    return nil
  }
  /// True when both show the same controls under the same ids, whatever text or values changed.
  func hasSameControls(as other: ScreenState) -> Bool {
    guard app == other.app, window == other.window else { return false }
    let (mine, theirs) = (controls, other.controls)
    return mine.count == theirs.count
      && zip(mine, theirs).allSatisfy {
        $0.id == $1.id && $0.kind == $1.kind && $0.label == $1.label && $0.isSecure == $1.isSecure
      }
  }

  static let maxCharacters = 18_000

  /// The screen as the model reads it. Values of secure fields never appear.
  ///
  /// A page that fits is given whole. Of a longer one, what is in view comes first, and scrolling
  /// moves on from there. Written in one pass that stops at the limit: long pages have thousands of
  /// lines, and only the first few hundred are ever sent.
  public var rendered: String {
    var page = Page()
    write(lines[...], to: &page)
    if page.isOver, let inView, inView.lowerBound > 0, inView.upperBound <= lines.count {
      page = Page()
      _ = page.add("(more above, scroll up to see it)")
      write(lines[inView.lowerBound...], to: &page)
    }
    return page.text.isEmpty ? "(nothing readable)" : page.text
  }

  /// Rows up to the limit, counted as they are added.
  private struct Page {
    var text = ""
    var count = 0
    /// The rows with their line ends are more than fit.
    var isOver = false
    private var isFull = false
    init() { text.reserveCapacity(4096) }
    /// False once nothing more fits.
    mutating func add(_ row: String) -> Bool {
      guard !isFull else { return false }
      let length = ScreenState.length(row)
      if count + length + 1 > ScreenState.maxCharacters { isOver = true }
      guard count + length <= ScreenState.maxCharacters else {
        text += "(more below, scroll to see it)\n"
        isFull = true
        return false
      }
      text += row
      text += "\n"
      count += length + 1
      return true
    }
  }

  private func write(_ lines: ArraySlice<ScreenLine>, to page: inout Page) {
    // Pages split a sentence into many pieces; neighbors become one line again.
    var text: String?
    var length = 0
    func flush() -> Bool {
      guard let whole = text else { return true }
      text = nil
      return page.add("- " + Self.clean(whole, 300))
    }
    for line in lines {
      switch line {
      case .text(let next):
        let more = Self.length(next)
        if let previous = text, length + more < 280 {
          text = previous + " " + next
          length = Self.length(text!)
        } else {
          guard flush() else { return }
          text = next
          length = more
        }
      case .control(let control):
        guard flush(), page.add(Self.row(control)) else { return }
      }
    }
    _ = flush()
  }

  private static func row(_ control: ScreenControl) -> String {
    var text = "[\(control.id)] \(control.kind.rawValue) \"\(clean(control.label, 100))\""
    if control.isAddressBar { text += " (address bar)" }
    if control.isSearch { text += " (search field)" }
    if control.isSecure {
      text += " (password, off limits)"
    } else if !control.value.isEmpty {
      text += " = \"\(clean(control.value, 120))\""
    }
    return text
  }

  /// `text.count`, without looking for grapheme clusters where there can be none.
  static func length(_ text: String) -> Int {
    var text = text
    let bytes: Int? = text.withUTF8 { bytes in
      // Of plain characters only a carriage return joins the next one.
      bytes.allSatisfy { $0 < 0x80 && $0 != 0x0D } ? bytes.count : nil
    }
    return bytes ?? text.count
  }

  /// One line without control characters or quotes, and at most `limit` characters long.
  public static func clean(_ text: String, _ limit: Int) -> String {
    var text = text
    // Most text is plain ASCII, where a byte is a character.
    let plain: String? = text.withUTF8 { bytes in
      var line: [UInt8] = []
      line.reserveCapacity(min(bytes.count, limit + 2))
      var hasGap = false
      for byte in bytes {
        guard byte < 0x80 else { return nil }
        if byte <= 0x20 || byte == 0x7F || byte == 0x22 {
          hasGap = !line.isEmpty
          continue
        }
        if hasGap { line.append(0x20) }
        hasGap = false
        line.append(byte)
        // What follows may still not be ASCII, but it is cut off either way.
        if line.count > limit { return String(decoding: line.prefix(limit - 1), as: UTF8.self) + "…" }
      }
      return String(decoding: line, as: UTF8.self)
    }
    if let plain { return plain }
    var flat = String.UnicodeScalarView()
    for scalar in text.unicodeScalars {
      let isSpace =
        scalar.isASCII
        ? scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\""
        : CharacterSet.controlCharacters.contains(scalar)
      flat.append(isSpace ? " " : scalar)
    }
    let line = String(flat).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
  }
}

public enum AgentKey: String, CaseIterable, Sendable {
  case enter, escape, tab, up, down, left, right
  case newTab, closeTab, find, reload, back, address, new
}

public enum AgentStep: Equatable, Sendable {
  case open(String)
  case search(String)
  case url(URL)
  case click(Int)
  case type(id: Int, text: String, submit: Bool)
  case press(AgentKey)
  case scroll(String)
  case wait
  case answer(String)
  case ask(String)

  /// Acts on a control or the keyboard, so another such step may follow without a new decision.
  /// The rest end what one look at the screen is good for.
  var canFollow: Bool {
    switch self {
    case .click, .type, .press: true
    default: false
    }
  }

  /// A short line for the card and the model's history, resolved against the screen it was made for.
  public func summary(on screen: ScreenState) -> String {
    func name(_ id: Int) -> String {
      guard let control = screen.control(id) else { return "control \(id)" }
      let label = ScreenState.clean(control.label, 60)
      return label.isEmpty ? "unlabeled \(control.kind.rawValue)" : "“\(label)”"
    }
    switch self {
    case .open(let app): return "Open \(app)"
    case .search(let query): return "Search the web for “\(query)”"
    case .url(let url): return "Go to \(url.absoluteString)"
    case .click(let id): return "Click \(name(id))"
    case .type(let id, let text, let submit):
      return "Type “\(ScreenState.clean(text, 80))” in \(name(id))" + (submit ? " and press Return" : "")
    case .press(let key): return "Press \(key.rawValue)"
    case .scroll(let direction): return "Scroll \(direction)"
    case .wait: return "Wait for the screen"
    case .answer(let text): return text
    case .ask(let text): return text
    }
  }
}

/// The desktop as the loop sees it. Tests use a simulated one.
@MainActor public protocol AgentWorld: AnyObject {
  /// Resolves what the model called an app to one installed app.
  func resolveApp(_ name: String) -> String?
  func observe() async throws -> ScreenState
  /// Performs a step made for `screen`. Throws `Problem` when the target is gone or nothing was done.
  func perform(_ step: AgentStep, on screen: ScreenState) async throws
}

/// Chooses the next step from a prompt. Tests use a scripted one.
public protocol AgentBrain: Sendable {
  func reply(system: String, user: String) async throws -> (String, tokens: Int)
  /// Called when a task starts, while the screen is read, to open the connection. Sends nothing of
  /// the task.
  func prepare() async
}
extension AgentBrain {
  public func prepare() async {}
}

// MARK: - Desktop control and accessibility

/// A point in global display coordinates (origin at the main display's top-left, y down),
/// matching Accessibility frames and pointer events.
public struct ControlPoint: Equatable, Sendable {
  public let x: Double
  public let y: Double
  public init(x: Double, y: Double) {
    self.x = x
    self.y = y
  }
  public var isFinite: Bool { x.isFinite && y.isFinite }
}

/// A rectangle in global display coordinates. Pure Swift so the policy, grid and numbering
/// layers can be checked offline without AppKit.
public struct ControlRect: Equatable, Sendable {
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double
  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }
  public var minX: Double { x }
  public var minY: Double { y }
  public var maxX: Double { x + width }
  public var maxY: Double { y + height }
  public var midX: Double { x + width / 2 }
  public var midY: Double { y + height / 2 }
  public var center: ControlPoint { ControlPoint(x: midX, y: midY) }
  public var isUsable: Bool {
    x.isFinite && y.isFinite && width.isFinite && height.isFinite && width > 0 && height > 0
  }
  public func contains(_ point: ControlPoint) -> Bool {
    point.isFinite && point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
  }
  public func insetBy(_ amount: Double) -> ControlRect {
    let dx = min(amount, width / 2)
    let dy = min(amount, height / 2)
    return ControlRect(x: x + dx, y: y + dy, width: max(0, width - dx * 2), height: max(0, height - dy * 2))
  }
  public func intersects(_ other: ControlRect) -> Bool {
    isUsable && other.isUsable && minX <= other.maxX && maxX >= other.minX && minY <= other.maxY
      && maxY >= other.minY
  }
  public func union(_ other: ControlRect) -> ControlRect {
    let left = min(minX, other.minX)
    let top = min(minY, other.minY)
    return ControlRect(
      x: left, y: top, width: max(maxX, other.maxX) - left,
      height: max(maxY, other.maxY) - top)
  }
  /// True when two frames are within `tolerance` points on every edge. Used to verify that an
  /// accessibility target or window has not moved since it was surveyed.
  public func isApproximatelyEqual(to other: ControlRect, tolerance: Double = 2) -> Bool {
    abs(x - other.x) <= tolerance && abs(y - other.y) <= tolerance
      && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
  }
}

/// Converts between display (top-left) coordinates and Cocoa/panel coordinates.
public enum ControlGeometry {
  /// Cocoa screen origin is bottom-left of the display holding the menu bar.
  public static func cocoaPoint(fromDisplay point: ControlPoint, primaryHeight: Double) -> ControlPoint {
    ControlPoint(x: point.x, y: primaryHeight - point.y)
  }
  public static func cocoaRect(fromDisplay rect: ControlRect, primaryHeight: Double) -> ControlRect {
    ControlRect(
      x: rect.x, y: primaryHeight - (rect.y + rect.height), width: rect.width, height: rect.height)
  }
  /// Top-left coordinate inside an overlay that spans `overlayDisplayOrigin` in display space.
  /// SwiftUI hosting views use top-left coordinates, so this is a plain subtraction.
  public static func overlayPoint(fromDisplay point: ControlPoint, overlayDisplayOrigin origin: ControlPoint)
    -> ControlPoint
  {
    ControlPoint(x: point.x - origin.x, y: point.y - origin.y)
  }
  public static func overlayRect(fromDisplay rect: ControlRect, overlayDisplayOrigin origin: ControlPoint)
    -> ControlRect
  {
    ControlRect(
      x: rect.x - origin.x, y: rect.y - origin.y, width: rect.width, height: rect.height)
  }
}

/// How deliberately Windwake acts in the task app. Pacing never changes approvals.
public enum ControlPace: String, CaseIterable, Hashable, Sendable {
  case careful, balanced, fast

  public var label: String {
    switch self {
    case .careful: "Careful"
    case .balanced: "Balanced"
    case .fast: "Fast"
    }
  }
  public var detail: String {
    switch self {
    case .careful: "Slow keys and a longer pause after each click, for fragile forms."
    case .balanced: "Normal speed with a short settle after clicking."
    case .fast: "Quick keys and almost no pause between steps."
    }
  }
  /// Delay between typed characters posted to the app.
  public var keyDelayMilliseconds: Int {
    switch self {
    case .careful: 36
    case .balanced: 12
    case .fast: 4
    }
  }
  public var postClickMilliseconds: Int {
    switch self {
    case .careful: 120
    case .balanced: 30
    case .fast: 0
    }
  }
  /// How much of the window height one scroll step covers.
  public var scrollFraction: Double {
    switch self {
    case .careful: 0.45
    case .balanced: 0.7
    case .fast: 0.95
    }
  }
  public var keyDelay: Duration { .milliseconds(keyDelayMilliseconds) }
  public var postClickDelay: Duration { .milliseconds(postClickMilliseconds) }
  public static func from(raw: String?) -> ControlPace {
    raw.flatMap { ControlPace(rawValue: $0) } ?? .balanced
  }
}

/// A verified control or element under a pointer, captured immediately before acting.
public struct PointerTarget: Equatable, Sendable {
  public let app: String
  public let bundleID: String?
  public let pid: Int32
  public let role: String
  public let label: String
  public let isSecure: Bool
  public let isText: Bool
  public let frame: ControlRect?
  public let isBlockedApp: Bool

  public init(
    app: String, bundleID: String?, pid: Int32, role: String, label: String, isSecure: Bool,
    isText: Bool, frame: ControlRect?, isBlockedApp: Bool
  ) {
    self.app = app
    self.bundleID = bundleID
    self.pid = pid
    self.role = role
    self.label = label
    self.isSecure = isSecure
    self.isText = isText
    self.frame = frame
    self.isBlockedApp = isBlockedApp
  }
  public var spokenName: String {
    let clean = ScreenState.clean(label, 80)
    return clean.isEmpty ? ElementExplainer.kindWords(role).lowercased() : "“\(clean)”"
  }
  public var identityKey: String {
    "\(pid)|\(role)|\(label)|\(isSecure ? 1 : 0)|\(Int((frame?.x ?? 0).rounded())):\(Int((frame?.y ?? 0).rounded()))"
  }
}

/// Gestures a person explicitly asks Windwake to perform at a pointer location.
/// These never come from a model reply: `AgentPrompt` has no coordinate or drag steps.
public enum ControlGesture: Equatable, Sendable {
  case click(at: ControlPoint, target: PointerTarget?)
  case dwell(at: ControlPoint, target: PointerTarget)
  case drag(
    from: ControlPoint, to: ControlPoint, source: PointerTarget, destination: PointerTarget)

  public var isDrag: Bool {
    if case .drag = self { return true }
    return false
  }
  public var summary: String {
    switch self {
    case .click(let point, let target):
      if let target { return "Click \(target.spokenName) in \(target.app)" }
      return "Click at \(Int(point.x.rounded())), \(Int(point.y.rounded()))"
    case .dwell(_, let target):
      return "Dwell-click \(target.spokenName) in \(target.app)"
    case .drag(_, _, let source, let destination):
      return "Drag \(source.spokenName) to \(destination.spokenName) in \(source.app)"
    }
  }
}

/// A window identity captured immediately before a reversible window step. Matching includes the
/// title and frame so duplicate titles stay ambiguous and are refused rather than guessed.
public struct ControlWindowSnapshot: Equatable, Sendable {
  public let app: String
  public let bundleID: String?
  public let pid: Int32
  public let title: String
  public let frame: ControlRect
  public let isMinimized: Bool
  public init(
    app: String, bundleID: String?, pid: Int32, title: String, frame: ControlRect,
    isMinimized: Bool = false
  ) {
    self.app = app
    self.bundleID = bundleID
    self.pid = pid
    self.title = title
    self.frame = frame
    self.isMinimized = isMinimized
  }
  public var isUsable: Bool { !app.isEmpty && pid > 0 && frame.isUsable }
  public var displayName: String {
    let clean = ScreenState.clean(title, 60)
    return clean.isEmpty ? "\(app) window" : "“\(clean)” in \(app)"
  }
  /// Compares identity only (title and frame); minimized state is checked separately where needed.
  public func matches(_ other: ControlWindowSnapshot, tolerance: Double = 2) -> Bool {
    app == other.app && pid == other.pid && title == other.title
      && frame.isApproximatelyEqual(to: other.frame, tolerance: tolerance)
  }
}

/// A window state change Windwake may undo only after re-reading and verifying the exact window.
/// Unsupported or ambiguous window actions are never recorded as undoable.
public enum ControlWindowUndo: Equatable, Sendable {
  /// A minimized window that was visible before Windwake minimized it.
  case restoreMinimized(ControlWindowSnapshot)
  /// Switched from `from` (the window Windwake switched to) back to `to`.
  case switchBack(from: ControlWindowSnapshot, to: ControlWindowSnapshot)
  /// Restored a window resized through Accessibility to its previous frame.
  case restoreFrame(ControlWindowSnapshot, previous: ControlRect)

  public var summary: String {
    switch self {
    case .restoreMinimized(let window):
      return "Undo minimizing \(window.displayName)"
    case .switchBack(let from, _):
      return "Undo switching to \(from.displayName)"
    case .restoreFrame(let window, _):
      return "Undo resizing \(window.displayName)"
    }
  }
  public var isUsable: Bool {
    switch self {
    case .restoreMinimized(let window):
      return window.isUsable
    case .switchBack(let from, let to):
      return from.isUsable && to.isUsable && !from.matches(to)
    case .restoreFrame(let window, let previous):
      return window.isUsable && previous.isUsable
    }
  }
}

/// Outcome of a window command: the user-facing message and, only when reliably reversible,
/// an undo entry for `AgentLoop.recordWindowUndo(_:)`.
public struct ControlWindowCommandResult: Equatable, Sendable {
  public let message: String
  public let undo: ControlWindowUndo?
  public init(message: String, undo: ControlWindowUndo? = nil) {
    self.message = message
    self.undo = undo
  }
}

/// A window identity validated for a file drop. File drops are limited to allowed Finder windows;
/// source and destination may be different windows of that app.
public struct ControlWindowIdentity: Equatable, Sendable {
  public let app: String
  public let bundleID: String?
  public let pid: Int32
  public let title: String
  public let frame: ControlRect
  public let isBlockedApp: Bool
  public init(
    app: String, bundleID: String?, pid: Int32, title: String, frame: ControlRect,
    isBlockedApp: Bool = false
  ) {
    self.app = app
    self.bundleID = bundleID
    self.pid = pid
    self.title = title
    self.frame = frame
    self.isBlockedApp = isBlockedApp
  }
}

/// One explicit local file or folder URL named by a person for a file drop.
public struct ControlFileReference: Equatable, Sendable {
  public let url: URL
  public init(url: URL) { self.url = url }
  public var path: String { url.standardizedFileURL.path }
  public var name: String { url.lastPathComponent }
}

public enum ControlFileDropOperation: String, Equatable, Sendable {
  case move, copy
  public var label: String {
    switch self {
    case .move: "Move"
    case .copy: "Copy"
    }
  }
}

/// One accessible endpoint of a file drop: a unique control inside one validated window.
public struct ControlFileDropTarget: Equatable, Sendable {
  public let point: ControlPoint
  public let target: PointerTarget
  public let window: ControlWindowIdentity
  /// The number of accessible elements in the window matching this role, label and frame.
  /// Anything other than 1 is ambiguous and refused.
  public let matchCount: Int
  public init(
    point: ControlPoint, target: PointerTarget, window: ControlWindowIdentity,
    matchCount: Int = 1
  ) {
    self.point = point
    self.target = target
    self.window = window
    self.matchCount = matchCount
  }
}

/// An explicit, user-initiated file drop between unique accessible Finder targets. Not an
/// `AgentStep`: the model can neither create nor see one.
public struct ControlFileDrop: Equatable, Sendable {
  public let sourceFile: ControlFileReference
  public let destinationFolder: ControlFileReference
  public let source: ControlFileDropTarget
  public let destination: ControlFileDropTarget
  public let operation: ControlFileDropOperation
  public init(
    sourceFile: ControlFileReference, destinationFolder: ControlFileReference,
    source: ControlFileDropTarget, destination: ControlFileDropTarget,
    operation: ControlFileDropOperation
  ) {
    self.sourceFile = sourceFile
    self.destinationFolder = destinationFolder
    self.source = source
    self.destination = destination
    self.operation = operation
  }
  public var summary: String {
    "\(operation.label) “\(ScreenState.clean(sourceFile.name, 80))” to “\(ScreenState.clean(destinationFolder.name, 80))”"
  }
  /// Long, explicit prompt shown to the person before anything touches the disk.
  public var confirmationPrompt: String {
    let sourceName = ScreenState.clean(sourceFile.name, 80)
    let folderName = ScreenState.clean(destinationFolder.name, 80)
    let fromWindow = ScreenState.clean(source.window.title, 60)
    let toWindow = ScreenState.clean(destination.window.title, 60)
    return """
      \(operation.label) “\(sourceName)” from \(source.window.app) window “\(fromWindow)” \
      to “\(folderName)” in \(destination.window.app) window “\(toWindow)”? \
      Source: \(sourceFile.path). Destination: \(destinationFolder.path). \
      This changes files on disk.
      """
  }
}

/// A monotonic ticket for a pending file drop. Stop, pointer takeover, a new task or a newer drop
/// cancels the old ticket so an in-flight confirmation can never mutate files afterward.
public struct ControlFileDropGate: Equatable, Sendable {
  public private(set) var token = 0
  public init() {}
  @discardableResult public mutating func begin() -> Int {
    token += 1
    return token
  }
  public mutating func cancel() { token += 1 }
  public func isCurrent(_ candidate: Int) -> Bool { candidate > 0 && candidate == token }
}

/// Normalized checkbox state for verified undo. Mixed or unknown values are not undoable.
public enum ControlCheckboxState: String, Equatable, Sendable {
  case on, off
  public static func parse(_ raw: String) -> ControlCheckboxState? {
    switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "1", "true", "on", "yes", "checked": .on
    case "0", "false", "off", "no", "unchecked": .off
    default: nil
    }
  }
  public var label: String { self == .on ? "on" : "off" }
}

/// Pure checks that decide whether a checkbox or window change is safe to offer as verified undo.
public enum ControlUndoRules {
  /// A checkbox click is undoable only when exactly one non-secure checkbox with the same label
  /// remains and its value is a different, readable boolean state.
  public static func checkboxChange(
    before: ScreenControl, after: ScreenState
  ) -> (previous: ControlCheckboxState, current: ControlCheckboxState)? {
    guard before.kind == .checkbox, !before.isSecure,
      let previous = ControlCheckboxState.parse(before.value)
    else { return nil }
    let matches = after.controls.filter {
      $0.kind == .checkbox && !$0.isSecure && $0.label == before.label
    }
    guard matches.count == 1, let match = matches.first,
      let current = ControlCheckboxState.parse(match.value), current != previous
    else { return nil }
    return (previous: previous, current: current)
  }
  public static func checkboxMatches(
    label: String, state: ControlCheckboxState, in screen: ScreenState
  ) -> ScreenControl? {
    let matches = screen.controls.filter {
      $0.kind == .checkbox && !$0.isSecure && $0.label == label
    }
    guard matches.count == 1, let control = matches.first,
      ControlCheckboxState.parse(control.value) == state
    else { return nil }
    return control
  }
  public static func windowChangeIsUsable(_ change: ControlWindowUndo) -> Bool { change.isUsable }
}

/// Optional world support for undoing verified window state changes. A world that does not
/// conform simply refuses window undo instead of claiming it.
@MainActor public protocol AgentWindowUndoWorld: AnyObject {
  func restoreWindowChange(_ change: ControlWindowUndo) async throws -> String
}

/// A control read from an app for numbering, grids and explanations.
public struct ControlTarget: Equatable, Sendable {
  public let id: Int
  public let kind: ScreenControl.Kind
  public let label: String
  public let isSecure: Bool
  public let isEnabled: Bool
  public let frame: ControlRect?

  public init(
    id: Int, kind: ScreenControl.Kind, label: String, isSecure: Bool = false,
    isEnabled: Bool = true, frame: ControlRect? = nil
  ) {
    self.id = id
    self.kind = kind
    self.label = label
    self.isSecure = isSecure
    self.isEnabled = isEnabled
    self.frame = frame
  }
  public var spokenName: String {
    let clean = ScreenState.clean(label, 80)
    return clean.isEmpty ? ElementExplainer.kindWords(kind).lowercased() : "“\(clean)”"
  }
}

public struct NumberedTarget: Equatable, Sendable {
  public let number: Int
  public let target: ControlTarget
  public init(number: Int, target: ControlTarget) {
    self.number = number
    self.target = target
  }
  public var spokenLabel: String {
    "\(number). \(ElementExplainer.kindWords(target.kind)) \(target.spokenName)"
  }
}

/// Voice Control style element numbers: reading order, usable frames, enabled controls only.
public enum ControlNumbering {
  public static let maxNumbers = 99
  public static func numbered(_ targets: [ControlTarget]) -> [NumberedTarget] {
    var result: [NumberedTarget] = []
    for target in targets where target.isEnabled {
      guard let frame = target.frame, frame.isUsable else { continue }
      result.append(NumberedTarget(number: result.count + 1, target: target))
      if result.count == maxNumbers { break }
    }
    return result
  }
}

public struct GridCell: Equatable, Sendable {
  public let label: String
  public let frame: ControlRect
  public init(label: String, frame: ControlRect) {
    self.label = label
    self.frame = frame
  }
  public var center: ControlPoint { frame.center }
}

/// Voice Control style pointer grid: columns lettered A… across, rows numbered 1… down.
public enum ControlGrid {
  public static let defaultColumns = 8
  public static let defaultRows = 6
  public static let maxColumns = 12
  public static let maxRows = 10
  static let columnLetters = Array("ABCDEFGHIJKL")

  public static func columnLabel(_ index: Int) -> String? {
    guard columnLetters.indices.contains(index) else { return nil }
    return String(columnLetters[index])
  }
  public static func normalizedLabel(_ text: String) -> String? {
    let cleaned = text.uppercased().filter { $0.isLetter || $0.isNumber }
    return cleaned.isEmpty ? nil : cleaned
  }
  public static func isValidLabel(_ label: String) -> Bool {
    guard let text = normalizedLabel(label), text.count >= 2, text.count <= 3 else { return false }
    let letters = text.prefix { $0.isLetter }
    let digits = text.dropFirst(letters.count)
    guard !letters.isEmpty, letters.count <= 2, let row = Int(digits), (1...maxRows).contains(row),
      let column = letters.unicodeScalars.first.map({ Int($0.value) - 65 }),
      (0..<maxColumns).contains(column), letters.unicodeScalars.count == 1
    else { return false }
    return true
  }
  public static func cells(
    in rect: ControlRect, columns: Int = defaultColumns, rows: Int = defaultRows
  ) -> [GridCell] {
    guard rect.isUsable else { return [] }
    let columns = min(max(columns, 1), maxColumns)
    let rows = min(max(rows, 1), maxRows)
    var result: [GridCell] = []
    result.reserveCapacity(columns * rows)
    for row in 0..<rows {
      let top = rect.minY + rect.height * Double(row) / Double(rows)
      let bottom =
        row == rows - 1 ? rect.maxY : rect.minY + rect.height * Double(row + 1) / Double(rows)
      for column in 0..<columns {
        guard let letter = columnLabel(column) else { continue }
        let left = rect.minX + rect.width * Double(column) / Double(columns)
        let right =
          column == columns - 1
          ? rect.maxX : rect.minX + rect.width * Double(column + 1) / Double(columns)
        result.append(
          GridCell(
            label: "\(letter)\(row + 1)",
            frame: ControlRect(x: left, y: top, width: right - left, height: bottom - top)))
      }
    }
    return result
  }
  public static func cell(
    named label: String, in rect: ControlRect, columns: Int = defaultColumns,
    rows: Int = defaultRows
  ) -> GridCell? {
    guard let wanted = normalizedLabel(label) else { return nil }
    return cells(in: rect, columns: columns, rows: rows).first { $0.label == wanted }
  }
  public static func cell(
    at point: ControlPoint, in rect: ControlRect, columns: Int = defaultColumns,
    rows: Int = defaultRows
  ) -> GridCell? {
    guard rect.contains(point) else { return nil }
    return cells(in: rect, columns: columns, rows: rows).first { $0.frame.contains(point) }
  }
}

/// Plain-language descriptions for numbered elements and the element under the pointer.
/// Never includes a secure field's value.
public enum ElementExplainer {
  public static func kindWords(_ role: String) -> String {
    switch role {
    case "AXButton", "AXDisclosureTriangle": return "Button"
    case "AXLink": return "Link"
    case "AXTextField", "AXSearchField", "AXComboBox": return "Text field"
    case "AXTextArea": return "Text area"
    case "AXCheckBox", "AXSwitch": return "Checkbox"
    case "AXRadioButton": return "Radio button"
    case "AXPopUpButton", "AXMenuButton", "AXMenuItem": return "Menu"
    case "AXTab": return "Tab"
    case "AXStaticText": return "Text"
    case "AXImage": return "Image"
    default:
      let stripped = role.hasPrefix("AX") ? String(role.dropFirst(2)) : role
      return stripped.isEmpty ? "Element" : stripped
    }
  }
  public static func kindWords(_ kind: ScreenControl.Kind) -> String {
    switch kind {
    case .button: "Button"
    case .link: "Link"
    case .field: "Text field"
    case .area: "Text area"
    case .checkbox: "Checkbox"
    case .radio: "Radio button"
    case .menu: "Menu"
    case .tab: "Tab"
    case .item: "Item"
    }
  }
  public static func hint(for kind: ScreenControl.Kind) -> String {
    switch kind {
    case .button: "presses this button"
    case .link: "opens this link"
    case .field: "typing puts text into this field"
    case .area: "typing puts text into this text area"
    case .checkbox: "toggles this checkbox"
    case .radio: "selects this option"
    case .menu: "opens this menu"
    case .tab: "switches to this tab"
    case .item: "chooses this item"
    }
  }
  public static func hint(forRole role: String, isText: Bool) -> String {
    if isText { return "typing puts text into this field" }
    switch role {
    case "AXLink": return "opens this link"
    case "AXButton", "AXDisclosureTriangle": return "presses this button"
    case "AXCheckBox", "AXSwitch": return "toggles this checkbox"
    case "AXRadioButton": return "selects this option"
    case "AXPopUpButton", "AXMenuButton", "AXMenuItem": return "opens this menu"
    case "AXTab": return "switches to this tab"
    default: return "is a readable element"
    }
  }
  public static func explain(_ target: ControlTarget, number: Int? = nil, secureInput: Bool = false)
    -> String
  {
    let prefix = number.map { "\($0). " } ?? ""
    let kind = kindWords(target.kind).lowercased()
    let name = ScreenState.clean(target.label, 80)
    let subject = name.isEmpty ? "\(prefix)\(kind) with no name" : "\(prefix)\(kind) “\(name)”"
    if target.isSecure {
      return "\(subject): password field, off limits — Windwake will not read it or click it."
    }
    if !target.isEnabled { return "\(subject): unavailable right now." }
    if secureInput {
      return "\(subject): secure keyboard entry is on, so it cannot be used right now."
    }
    return "\(subject): \(hint(for: target.kind))."
  }
  public static func explain(_ target: PointerTarget, secureInput: Bool = false) -> String {
    let kind = kindWords(target.role).lowercased()
    let name = ScreenState.clean(target.label, 80)
    let subject = name.isEmpty ? "\(kind) with no name in \(target.app)" : "\(kind) “\(name)” in \(target.app)"
    if target.isBlockedApp {
      return "\(subject): \(target.app) is off limits to Windwake."
    }
    if target.isSecure {
      return "\(subject): password field, off limits — Windwake will not read it or click it."
    }
    if secureInput {
      return "\(subject): secure keyboard entry is on, so it cannot be used right now."
    }
    return "\(subject): \(hint(forRole: target.role, isText: target.isText))."
  }
}

/// One overlay annotation: a target highlight, a step label or an explanation callout.
public struct ControlHighlight: Equatable, Sendable {
  public enum Style: Equatable, Sendable { case target, action, refusal }
  public let frame: ControlRect
  public let label: String
  public let style: Style
  public init(frame: ControlRect, label: String, style: Style = .target) {
    self.frame = frame
    self.label = label
    self.style = style
  }
}

public struct ControlAnnotation: Identifiable, Equatable, Sendable {
  public let id: UUID
  public let frame: ControlRect
  public let text: String
  public let style: ControlHighlight.Style
  public init(
    id: UUID = UUID(), frame: ControlRect, text: String,
    style: ControlHighlight.Style = .action
  ) {
    self.id = id
    self.frame = frame
    self.text = text
    self.style = style
  }
}

/// Deterministic dwell-click state machine driven by sampled pointer positions.
/// A click fires once per stable hover; leaving the slop radius or the target re-arms it.
public struct DwellClickEngine: Sendable {
  public struct Configuration: Equatable, Sendable {
    public let duration: TimeInterval
    public let movementTolerance: Double
    public init(duration: TimeInterval = 1.2, movementTolerance: Double = 14) {
      self.duration = max(0.2, duration)
      self.movementTolerance = max(2, movementTolerance)
    }
  }
  public struct Event: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case started, cancelled, fired }
    public let kind: Kind
    public let targetID: String?
    public let point: ControlPoint
    public init(kind: Kind, targetID: String?, point: ControlPoint) {
      self.kind = kind
      self.targetID = targetID
      self.point = point
    }
  }

  public private(set) var targetID: String?
  public private(set) var anchor: ControlPoint?
  public private(set) var startedAt: TimeInterval?
  public private(set) var progress: Double = 0
  public private(set) var didFire = false

  public init() {}

  public var isHovering: Bool { startedAt != nil }

  public mutating func reset() {
    targetID = nil
    anchor = nil
    startedAt = nil
    progress = 0
    didFire = false
  }

  /// Samples the pointer. `now` is monotonic seconds supplied by the caller so tests stay offline.
  public mutating func update(
    point: ControlPoint, targetID: String?, now: TimeInterval, enabled: Bool,
    configuration: Configuration = Configuration()
  ) -> Event? {
    guard point.isFinite, now.isFinite else { return nil }
    guard enabled, let targetID, !targetID.isEmpty else {
      guard startedAt != nil || self.targetID != nil else { return nil }
      let previous = self.targetID
      reset()
      return Event(kind: .cancelled, targetID: previous, point: point)
    }
    if let anchor = anchor, let started = startedAt, self.targetID == targetID {
      let distance = hypot(point.x - anchor.x, point.y - anchor.y)
      if distance <= configuration.movementTolerance {
        let elapsed = max(0, now - started)
        progress = min(1, elapsed / configuration.duration)
        if !didFire, elapsed >= configuration.duration {
          didFire = true
          progress = 1
          return Event(kind: .fired, targetID: targetID, point: point)
        }
        return nil
      }
      reset()
      start(targetID: targetID, point: point, now: now)
      return Event(kind: .cancelled, targetID: targetID, point: point)
    }
    reset()
    start(targetID: targetID, point: point, now: now)
    return Event(kind: .started, targetID: targetID, point: point)
  }

  private mutating func start(targetID: String, point: ControlPoint, now: TimeInterval) {
    self.targetID = targetID
    anchor = point
    startedAt = now
    progress = 0
    didFire = false
  }
}

/// Window and scrolling commands a person can give the control layer.
public enum ControlWindowCommand: String, CaseIterable, Sendable {
  case nextWindow, previousWindow, minimize, zoom
  public var label: String {
    switch self {
    case .nextWindow: "Next window"
    case .previousWindow: "Previous window"
    case .minimize: "Minimize window"
    case .zoom: "Zoom window"
    }
  }
}

/// Voice Control style spoken or typed commands for the control layer. The parser is strict
/// and only produces control-layer commands; it never produces model steps or shell text.
public enum VoiceControlCommand: Equatable, Sendable {
  case showNumbers, hideNumbers, showGrid, hideGrid
  case clickNumber(Int)
  case clickGrid(String)
  case pause, resume, stop, undo
  case takeOverMouse, handBackMouse
  case scroll(String)
  case nextWindow, previousWindow, minimizeWindow, zoomWindow
  case explainNumber(Int), explainThis

  public static func parse(_ raw: String) -> VoiceControlCommand? {
    let trimmed = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
    let cleaned = trimmed.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !cleaned.isEmpty else { return nil }
    switch cleaned {
    case "show numbers", "show numbered elements", "show numbers on screen", "show numbers overlay":
      return .showNumbers
    case "hide numbers", "hide numbered elements", "hide numbers on screen":
      return .hideNumbers
    case "show grid", "show pointer grid", "show grid on screen":
      return .showGrid
    case "hide grid", "hide pointer grid":
      return .hideGrid
    case "pause", "pause windwake", "pause agent", "hold on":
      return .pause
    case "resume", "resume windwake", "continue", "carry on":
      return .resume
    case "stop", "stop windwake", "stop agent", "cancel":
      return .stop
    case "undo", "undo that", "undo last step", "undo action":
      return .undo
    case "take over mouse", "take over the mouse", "take over pointer", "i have the mouse":
      return .takeOverMouse
    case "hand back mouse", "hand back the mouse", "hand back control", "return control",
      "return the mouse":
      return .handBackMouse
    case "scroll up", "scroll down", "scroll left", "scroll right":
      return .scroll(String(cleaned.dropFirst("scroll ".count)))
    case "next window", "switch window":
      return .nextWindow
    case "previous window", "last window":
      return .previousWindow
    case "minimize window", "minimise window":
      return .minimizeWindow
    case "zoom window", "maximize window", "maximise window":
      return .zoomWindow
    case "explain this", "explain pointer", "explain that", "what is this", "explain pointed element":
      return .explainThis
    default:
      break
    }
    let parts = cleaned.split(separator: " ").map(String.init)
    if parts.count == 2 {
      let verb = parts[0]
      let value = parts[1]
      if ["click", "press", "choose", "tap", "dwell"].contains(verb) {
        if let number = Int(value), (1...99).contains(number) { return .clickNumber(number) }
        if let cell = ControlGrid.normalizedLabel(value), ControlGrid.isValidLabel(cell) {
          return .clickGrid(cell)
        }
        return nil
      }
      if ["explain", "describe"].contains(verb), let number = Int(value), (1...99).contains(number) {
        return .explainNumber(number)
      }
    }
    if parts.count == 3 {
      let verb = parts[0]
      let middle = parts[1]
      let value = parts[2]
      if ["click", "press", "choose", "tap"].contains(verb), ["number", "element", "control"].contains(middle),
        let number = Int(value), (1...99).contains(number)
      {
        return .clickNumber(number)
      }
      if ["click", "press", "tap"].contains(verb), ["cell", "grid"].contains(middle),
        let cell = ControlGrid.normalizedLabel(value), ControlGrid.isValidLabel(cell)
      {
        return .clickGrid(cell)
      }
      if ["what", "explain"].contains(verb), ["is", "number"].contains(middle), let number = Int(value),
        (1...99).contains(number)
      {
        return .explainNumber(number)
      }
    }
    return nil
  }
}

/// Result of a user-started control action (numbered click, pointer gesture, command).
public enum ControlOutcome: Equatable, Sendable {
  case done(String)
  case refused(String)
  public var message: String {
    switch self {
    case .done(let text): return text
    case .refused(let text): return text
    }
  }
  public var isDone: Bool {
    if case .done = self { return true }
    return false
  }
}

/// Read-only summary for the control center, QuickBar and other workers.
public struct ControlStatus: Equatable, Sendable {
  public enum Activity: String, Sendable {
    case idle, working, paused, awaitingUser, mouseTakenOver, finished, stopped
  }
  public let activity: Activity
  public let pauseReason: String
  public let pendingSteering: Int
  public let canUndo: Bool
  public let pace: ControlPace
  public let backgroundPreferred: Bool
  public let pointerControlEnabled: Bool
  public let dwellEnabled: Bool
  public let numbersVisible: Bool
  public let gridVisible: Bool
  public let pointerTakenOver: Bool
  public let message: String

  public init(
    activity: Activity, pauseReason: String = "", pendingSteering: Int = 0, canUndo: Bool = false,
    pace: ControlPace = .balanced, backgroundPreferred: Bool = false,
    pointerControlEnabled: Bool = false, dwellEnabled: Bool = false, numbersVisible: Bool = false,
    gridVisible: Bool = false, pointerTakenOver: Bool = false, message: String = ""
  ) {
    self.activity = activity
    self.pauseReason = pauseReason
    self.pendingSteering = pendingSteering
    self.canUndo = canUndo
    self.pace = pace
    self.backgroundPreferred = backgroundPreferred
    self.pointerControlEnabled = pointerControlEnabled
    self.dwellEnabled = dwellEnabled
    self.numbersVisible = numbersVisible
    self.gridVisible = gridVisible
    self.pointerTakenOver = pointerTakenOver
    self.message = message
  }
  public var isPaused: Bool { activity == .paused || activity == .mouseTakenOver }
  public var badgeText: String {
    switch activity {
    case .idle: "Ready"
    case .working: "Working"
    case .paused: "Paused"
    case .awaitingUser: "Waiting for you"
    case .mouseTakenOver: "Mouse is yours"
    case .finished: "Finished"
    case .stopped: "Stopped"
    }
  }
}
