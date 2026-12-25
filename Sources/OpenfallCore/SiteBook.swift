import Foundation
import Synchronization

/// A page the user has been to, known from their own browser.
public struct KnownSite: Equatable, Sendable {
  public let url: URL
  public let title: String
  public let visits: Int
  /// Bundle id of the browser it was found in, where the user is signed in.
  public let browser: String?
  public init(url: URL, title: String, visits: Int, browser: String? = nil) {
    self.url = url
    self.title = title
    self.visits = visits
    self.browser = browser
  }
  public var origin: String { Self.origin(of: url) }
  static func origin(of url: URL) -> String {
    let port = url.port.map { ":\($0)" } ?? ""
    return "\(url.scheme?.lowercased() ?? "")://\(url.host()?.lowercased() ?? "")\(port)"
  }
  /// What the model may see: never a query or fragment.
  var address: String { origin + url.path() }
}

/// Finds the page meant by "my CI dashboard" on this Mac, without a model.
public struct SiteBook: Sendable {
  public struct Match: Equatable, Sendable {
    /// Set when one site is clearly meant.
    public var best: KnownSite?
    /// The closest sites, for the model to choose from.
    public var close: [KnownSite] = []
    /// True when opening the site is the whole request.
    public var isWhole = false
  }

  private struct Entry: Sendable {
    let site: KnownSite
    let words: Set<String>
    let titleWords: Set<String>
    let hostWords: Set<String>
    /// Host and port: "www" or a missing "s" do not make another site.
    let place: String
  }
  private struct Word: Sendable {
    let text: String
    let bytes: [UInt8]
    /// How many pages have it.
    let count: Int
  }
  private let entries: [Entry]
  private let vocabulary: [Word]
  private let recent = Recent()
  public var count: Int { entries.count }

  /// The last answer. The bar and the task ask about the same request several times in a row.
  private final class Recent: Sendable {
    private let last = Mutex<(request: String, match: Match)?>(nil)
    func match(_ request: String, or find: () -> Match) -> Match {
      if let known = last.withLock({ $0?.request == request ? $0?.match : nil }) { return known }
      let match = find()
      last.withLock { $0 = (request, match) }
      return match
    }
  }

  /// `sites` may hold several addresses of one page; the most visited one is kept.
  public init(_ sites: [KnownSite] = []) {
    var pages: [String: (site: KnownSite, visits: Int)] = [:]
    for site in sites {
      guard let clean = Self.cleaned(site) else { continue }
      let old = pages[clean.address]
      let top = old.map { $0.site.visits >= clean.visits ? $0.site : clean } ?? clean
      pages[clean.address] = (top, (old?.visits ?? 0) + clean.visits)
    }
    entries = pages.values.map { page in
      let url = page.site.url
      let host = Set(Self.words(url.host() ?? "")).subtracting(["www", "com", "org", "net", "io"])
      let title = Set(Self.words(page.site.title))
      var words = title.union(host).union(Self.words(url.path()))
      if let port = url.port { words.insert(String(port)) }
      return Entry(
        site: KnownSite(
          url: url, title: page.site.title, visits: page.visits, browser: page.site.browser),
        words: words, titleWords: title, hostWords: host,
        place: Self.bare(url.host() ?? "") + ":\(url.port ?? 0)")
    }
    var counts: [String: Int] = [:]
    for entry in entries { for word in entry.words { counts[word, default: 0] += 1 } }
    vocabulary = counts.map { Word(text: $0.key, bytes: Array($0.key.utf8), count: $0.value) }
  }

  private static func bare(_ host: String) -> String {
    host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// True for an address that probably does something, such as signing out, when it is opened.
  static func acts(_ url: URL) -> Bool {
    let place = AgentPolicy.words(url.path() + " " + (url.fragment() ?? ""))
    return !Set(place).isDisjoint(with: [
      "logout", "signout", "login", "signin", "auth", "oauth", "oauth2", "callback", "sso", "token",
      "delete", "remove", "unsubscribe", "confirm", "verify", "reset", "revoke", "cancel",
    ])
  }

  /// Leaves out pages that do something when opened, and search results.
  private static func cleaned(_ site: KnownSite) -> KnownSite? {
    guard let scheme = site.url.scheme?.lowercased(), ["http", "https"].contains(scheme),
      let host = site.url.host()?.lowercased(), !host.isEmpty, site.url.user() == nil,
      site.url.query() == nil
    else { return nil }
    let place = Set(AgentPolicy.words(site.url.path() + " " + (site.url.fragment() ?? "")))
    guard !acts(site.url), !place.contains("search") else { return nil }
    guard var parts = URLComponents(url: site.url, resolvingAgainstBaseURL: false) else { return nil }
    // "#/projects" is a page of its own in many web apps; "#history" is only a place in one.
    if parts.fragment?.hasPrefix("/") != true { parts.fragment = nil }
    if parts.path.isEmpty { parts.path = "/" }
    guard let url = parts.url else { return nil }
    return KnownSite(url: url, title: site.title, visits: site.visits, browser: site.browser)
  }

  /// "CI/CD" is written and heard in many ways.
  private static let sameWord = ["cicd": "ci", "cict": "ci", "cicity": "ci", "cacd": "ci"]
  static func words(_ text: String) -> [String] {
    var result: [String] = []
    for word in AgentPolicy.words(text) {
      if word == "cd" || word == "d", result.last == "ci" { continue }
      if word == "i", result.last == "c" {
        result[result.count - 1] = "ci"
        continue
      }
      if word == "c", result.last == "ci" { continue }
      result.append(sameWord[word] ?? word)
    }
    return result
  }

  private static let fillers: Set<String> = [
    "my", "the", "a", "an", "our", "to", "on", "in", "at", "of", "for", "me", "up", "and", "page",
    "site", "website", "web", "please", "tab", "link", "url", "port", "running", "is", "which",
    "that", "one", "now", "brave", "chrome", "safari", "browser", "again", "called", "with", "from",
  ]

  /// The thing to open in "open my CI dashboard and …", and whether more follows it.
  static func subject(of request: String) -> (text: String, isWhole: Bool)? {
    let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
    let lead =
      /^(?:(?:please|can you|could you|would you|hey|okay|ok|i want to|i want you to)[\s,]+)*(?:open|go|launch|show|take|visit|navigate|bring|pull|switch|load)(?:\s+(?:me|up|to|on|into))*\s+(.+)$/
      .ignoresCase().dotMatchesNewlines()
    guard let match = text.firstMatch(of: lead) else { return nil }
    let rest = String(match.1)
    let end = rest.firstRange(of: /[,;]\s|\.\s|\s(?:and|then|after|where|so)\s/.ignoresCase())
    guard let end else { return (rest, true) }
    let more = rest[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    return (String(rest[..<end.lowerBound]), more.isEmpty)
  }

  public func match(_ request: String) -> Match {
    recent.match(request) { find(request) }
  }

  private func find(_ request: String) -> Match {
    guard let subject = Self.subject(of: request) else { return Match() }
    let wanted = Array(Set(Self.words(subject.text)).subtracting(Self.fillers))
    guard !wanted.isEmpty, wanted.count <= 8, !entries.isEmpty else { return Match() }

    // How well each known word fits each wanted one; rare words say more than common ones.
    let total = Double(entries.count)
    var fits: [[String: Double]] = []
    var weights: [Double] = []
    for word in wanted {
      var fit: [String: Double] = [:]
      var seen = 0
      let bytes = Array(word.utf8)
      for known in vocabulary {
        let value = Self.likeness(word, bytes, known.text, known.bytes)
        if value > 0 {
          fit[known.text] = value
          seen += known.count
        }
      }
      fits.append(fit)
      weights.append(log(1 + total / Double(max(1, seen))))
    }
    let sum = weights.reduce(0, +)
    let scored = entries.compactMap { entry -> (entry: Entry, score: Double)? in
      var score = 0.0
      for (index, fit) in fits.enumerated() {
        score += weights[index] * (entry.words.compactMap { fit[$0] }.max() ?? 0)
      }
      guard score > 0 else { return nil }
      // A page called "CI Dashboard" fits better than one that has both words in a long title.
      func share(_ words: Set<String>) -> Double {
        guard !words.isEmpty else { return 0 }
        return Double(words.count { word in fits.contains { $0[word] != nil } }) / Double(words.count)
      }
      return (entry, score / sum * (0.6 + 0.4 * max(share(entry.titleWords), share(entry.hostWords))))
    }
    // The best page of every site: the one that fits, and of those the one used most.
    func isBetter(_ a: (entry: Entry, score: Double), _ b: (entry: Entry, score: Double)) -> Bool {
      abs(a.score - b.score) > 0.05
        ? a.score > b.score : a.entry.site.visits > b.entry.site.visits
    }
    var sites: [String: (entry: Entry, score: Double)] = [:]
    for item in scored {
      if let old = sites[item.entry.place], !isBetter(item, old) { continue }
      sites[item.entry.place] = item
    }
    let ranked = sites.values.sorted(by: isBetter)
    var result = Match(isWhole: subject.isWhole)
    result.close = ranked.prefix(5).filter { $0.score >= 0.4 }.map(\.entry.site)
    guard let top = ranked.first, top.score >= 0.6, top.entry.site.visits >= 2 else { return result }
    let isClear = ranked.dropFirst().allSatisfy {
      $0.score < top.score * 0.85 || $0.entry.site.visits * 3 <= top.entry.site.visits
    }
    guard isClear else { return result }
    // "Open GitLab" means its start page, not the page seen most often there.
    let site = top.entry.site
    let namesHost = zip(wanted, fits).allSatisfy { pair in
      top.entry.hostWords.contains { pair.1[$0] ?? 0 >= 0.8 }
    }
    // "Jira" is in the title of every ticket: it names the site too.
    let alike = scored.count { item in
      item.entry.place == top.entry.place
        && fits.allSatisfy { fit in item.entry.titleWords.contains { fit[$0] ?? 0 >= 0.8 } }
    }
    if namesHost || alike >= 4, let root = URL(string: site.origin + "/") {
      result.best = KnownSite(
        url: root, title: site.url.host() ?? site.title, visits: site.visits, browser: site.browser)
    } else {
      result.best = site
    }
    return result
  }

  /// 1 for the same word, less for one that was probably meant.
  public static func likeness(_ a: String, _ b: String) -> Double {
    likeness(a, Array(a.utf8), b, Array(b.utf8))
  }
  /// Thousands of words are tried for every request, and nearly all are ruled out by their bytes.
  private static func likeness(_ a: String, _ x: [UInt8], _ b: String, _ y: [UInt8]) -> Double {
    if x == y { return 1 }
    guard isPlain(x), isPlain(y) else { return slowLikeness(a, b) }
    let short = min(x.count, y.count)
    guard short >= 4 else { return 0 }
    var head = 0
    while head < short, x[head] == y[head] { head += 1 }
    if head == short { return 0.85 }
    guard abs(x.count - y.count) <= 1 else { return 0 }
    var tail = 0
    while tail < short, x[x.count - 1 - tail] == y[y.count - 1 - tail] { tail += 1 }
    guard head + tail >= max(x.count, y.count) - 1 else { return 0 }
    let isDigits = { (word: [UInt8]) in word.allSatisfy { (0x30...0x39).contains($0) } }
    return short >= 5 || (isDigits(x) && isDigits(y)) ? 0.8 : 0
  }
  /// ASCII, where a byte is a character.
  private static func isPlain(_ word: [UInt8]) -> Bool { word.allSatisfy { $0 < 0x80 } }

  private static func slowLikeness(_ a: String, _ b: String) -> Double {
    if a == b { return 1 }
    let short = min(a.count, b.count)
    guard short >= 4 else { return 0 }
    if a.hasPrefix(b) || b.hasPrefix(a) { return 0.85 }
    let isNumber = a.allSatisfy(\.isNumber) && b.allSatisfy(\.isNumber)
    guard isNumber || short >= 5, abs(a.count - b.count) <= 1 else { return 0 }
    return isOneEditApart(Array(a), Array(b)) ? 0.8 : 0
  }
  private static func isOneEditApart(_ a: [Character], _ b: [Character]) -> Bool {
    let head = zip(a, b).prefix { $0 == $1 }.count
    let tail = zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count
    return head + tail >= max(a.count, b.count) - 1
  }
}
