import AppKit
import OpenfallCore
import SQLite3

/// Reads which pages the user has been to from the browsers' own files, read-only. Nothing is
/// copied, kept or sent; the list lives in memory while Windwake runs.
@MainActor @Observable final class BrowserHistory {
  private(set) var book = SiteBook()
  var isUsed: Bool {
    didSet {
      UserDefaults.standard.set(isUsed, forKey: "usesBrowserHistory")
      if isUsed { refresh() } else { clear() }
    }
  }
  @ObservationIgnored private var read = Date.distantPast
  /// When the files were last written, as of the last look.
  @ObservationIgnored private var stamps: [URL: Date] = [:]
  @ObservationIgnored private var task: Task<Void, Never>?

  init() { isUsed = UserDefaults.standard.object(forKey: "usesBrowserHistory") as? Bool ?? true }

  private func clear() {
    task?.cancel()
    task = nil
    read = .distantPast
    stamps = [:]
    book = SiteBook()
  }

  /// Reads again when the last look is more than a minute old.
  func refresh() {
    guard isUsed, task == nil, Date().timeIntervalSince(read) > 60 else { return }
    let known = stamps
    task = Task {
      let (found, stamps) = await Task.detached(priority: .utility) {
        let stamps = Self.written()
        // Sorting tens of thousands of pages takes most of a second, so not for the same files again.
        return (stamps == known ? nil : SiteBook(Self.sites()), stamps)
      }.value
      guard !Task.isCancelled else { return }
      if let found { book = found }
      self.stamps = stamps
      read = Date()
      task = nil
    }
  }

  private nonisolated static let chromium: [(String, String)] = [
    ("BraveSoftware/Brave-Browser", "com.brave.Browser"), ("Google/Chrome", "com.google.Chrome"),
    ("Microsoft Edge", "com.microsoft.edgemac"), ("Vivaldi", "com.vivaldi.Vivaldi"),
    ("Arc/User Data", "company.thebrowser.Browser"),
  ]
  private nonisolated static let mozilla: [(String, String)] = [
    ("Firefox/Profiles", "org.mozilla.firefox"), ("zen/Profiles", "app.zen-browser.zen"),
  ]

  private nonisolated static func files(_ support: URL, _ folder: String, _ name: String) -> [URL] {
    let root = support.appendingPathComponent(folder)
    let profiles = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    return profiles.map { $0.appendingPathComponent(name) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  private nonisolated static func written(in support: URL = URL.applicationSupportDirectory) -> [URL: Date] {
    let all =
      chromium.flatMap { files(support, $0.0, "History") }
      + mozilla.flatMap { files(support, $0.0, "places.sqlite") }
    return all.reduce(into: [:]) { result, file in
      result[file] =
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }
  }

  nonisolated static func sites(
    in support: URL = URL.applicationSupportDirectory
  ) -> [KnownSite] {
    var result: [KnownSite] = []
    for (folder, browser) in chromium {
      for file in files(support, folder, "History") {
        result += rows(
          file, browser,
          "select url, title, visit_count from urls where hidden = 0 and url not like '%?%' "
            + "and length(url) < 500 order by last_visit_time desc limit 20000")
      }
    }
    for (folder, browser) in mozilla {
      for file in files(support, folder, "places.sqlite") {
        result += rows(
          file, browser,
          "select url, title, visit_count from moz_places where hidden = 0 and visit_count > 0 "
            + "and url not like '%?%' and length(url) < 500 order by last_visit_date desc limit 20000")
      }
    }
    return result
  }

  private nonisolated static func rows(_ file: URL, _ browser: String, _ query: String) -> [KnownSite] {
    var database: OpaquePointer?
    defer { sqlite3_close(database) }
    // "immutable" reads past the lock a running browser holds, and never writes.
    let path = file.absoluteString + "?mode=ro&immutable=1"
    guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK
    else { return [] }
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK else { return [] }
    var result: [KnownSite] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let address = sqlite3_column_text(statement, 0),
        let url = URL(string: String(cString: address))
      else { continue }
      let title = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
      result.append(
        KnownSite(
          url: url, title: title, visits: Int(sqlite3_column_int(statement, 2)), browser: browser))
    }
    return result
  }
}
