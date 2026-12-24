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
  public init(
    app: String, window: String, isBrowser: Bool = false, lines: [ScreenLine],
    inView: Range<Int>? = nil
  ) {
    self.inView = inView
    self.app = app
    self.window = window
    self.isBrowser = isBrowser
    self.lines = lines
  }
  public var controls: [ScreenControl] {
    lines.compactMap { if case .control(let control) = $0 { control } else { nil } }
  }
  public func control(_ id: Int) -> ScreenControl? { controls.first { $0.id == id } }

  static let maxCharacters = 18_000

  /// The screen as the model reads it. Values of secure fields never appear.
  public var rendered: String {
    // A page that fits is given whole. Of a longer one, what is in view comes first, and scrolling
    // moves on from there.
    let rows = Self.rows(lines)
    if rows.reduce(0, { $0 + $1.count + 1 }) > Self.maxCharacters, let inView,
      inView.lowerBound > 0, inView.upperBound <= lines.count
    {
      return Self.capped(["(more above, scroll up to see it)"] + Self.rows(Array(lines[inView.lowerBound...])))
    }
    return Self.capped(rows)
  }

  private static func rows(_ lines: [ScreenLine]) -> [String] {
    joined(lines).map { line in
      switch line {
      case .text(let text): return "- " + clean(text, 300)
      case .control(let control):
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
    }
  }

  private static func capped(_ rows: [String]) -> String {
    var output = ""
    for row in rows {
      if output.count + row.count > maxCharacters {
        output += "(more below, scroll to see it)\n"
        break
      }
      output += row + "\n"
    }
    return output.isEmpty ? "(nothing readable)" : output
  }

  /// Pages split a sentence into many pieces; neighbors become one line again.
  static func joined(_ lines: [ScreenLine]) -> [ScreenLine] {
    var result: [ScreenLine] = []
    for line in lines {
      if case .text(let next) = line, case .text(let previous)? = result.last,
        previous.count + next.count < 280
      {
        result[result.count - 1] = .text(previous + " " + next)
      } else {
        result.append(line)
      }
    }
    return result
  }

  static func clean(_ text: String, _ limit: Int) -> String {
    let flat = text.unicodeScalars
      .map { CharacterSet.controlCharacters.contains($0) || $0 == "\"" ? " " : String($0) }
      .joined()
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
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
}
