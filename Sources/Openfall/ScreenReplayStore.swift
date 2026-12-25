import Foundation
import OpenfallCore

/// Local-only storage for explicitly enabled screen replay MP4 recordings.
/// Contains ZERO network or upload functionality.
final class ScreenReplayStore: Sendable {
  let rootURL: URL
  private let encoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.prettyPrinted, .sortedKeys]
    return e
  }()
  private let decoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }()

  init(rootURL: URL? = nil) {
    if let rootURL {
      self.rootURL = rootURL
    } else {
      let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
      self.rootURL = base
        .appendingPathComponent("app.openfall.desktop", isDirectory: true)
        .appendingPathComponent("replays", isDirectory: true)
    }
  }

  /// Creates a private `0700` session directory and returns the target MP4 file URL.
  func prepareSessionOutput(id: UUID) throws -> (directoryURL: URL, videoURL: URL, relativePath: String) {
    try ensurePrivateDirectory(rootURL)
    let sessionDir = rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    try ensurePrivateDirectory(sessionDir)
    let relativePath = ReplayStoreLayout.relativeVideoPath(for: id)
    let videoURL = sessionDir.appendingPathComponent(ReplayStoreLayout.videoFileName, isDirectory: false)
    return (sessionDir, videoURL, relativePath)
  }

  func saveMetadata(_ record: ScreenReplayRecord) throws {
    guard ReplayStoreLayout.isSafeRelativePath(record.relativePath) else {
      throw Problem("Refused to save replay metadata with invalid path.")
    }
    let sessionDir = rootURL.appendingPathComponent(record.id.uuidString, isDirectory: true)
    try ensurePrivateDirectory(sessionDir)
    let videoURL = sessionDir.appendingPathComponent(ReplayStoreLayout.videoFileName, isDirectory: false)
    setOwnerOnlyFilePermissions(videoURL)
    let metadataURL = sessionDir.appendingPathComponent(ReplayStoreLayout.metadataFileName, isDirectory: false)
    let data = try encoder.encode(record)
    try data.write(to: metadataURL, options: [.atomic])
    setOwnerOnlyFilePermissions(metadataURL)
  }

  func list() -> [ScreenReplayRecord] {
    let fm = FileManager.default
    guard fm.fileExists(atPath: rootURL.path) else { return [] }
    guard let children = try? fm.contentsOfDirectory(
      at: rootURL,
      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
      options: [.skipsHiddenFiles]
    ) else { return [] }

    var records: [ScreenReplayRecord] = []
    for child in children {
      guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        values.isDirectory == true,
        values.isSymbolicLink != true,
        UUID(uuidString: child.lastPathComponent) != nil
      else { continue }
      let metadataURL = child.appendingPathComponent(ReplayStoreLayout.metadataFileName, isDirectory: false)
      guard isSafeRegularFile(metadataURL),
        let data = try? Data(contentsOf: metadataURL),
        let record = try? decoder.decode(ScreenReplayRecord.self, from: data),
        ReplayStoreLayout.isSafeRelativePath(record.relativePath),
        videoURL(for: record) != nil
      else { continue }
      records.append(record)
    }
    return records.sorted { $0.startedAt > $1.startedAt }
  }

  func videoURL(for record: ScreenReplayRecord) -> URL? {
    guard ReplayStoreLayout.isSafeRelativePath(record.relativePath) else { return nil }
    let candidate = rootURL.appendingPathComponent(record.relativePath, isDirectory: false)
      .standardizedFileURL
    let expectedRoot = rootURL.standardizedFileURL.path + "/"
    guard candidate.path.hasPrefix(expectedRoot), isSafeRegularFile(candidate) else {
      return nil
    }
    return candidate
  }

  func fileSize(at url: URL) -> UInt64 {
    let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
    guard values?.isRegularFile == true, values?.isSymbolicLink != true, let size = values?.fileSize, size >= 0 else {
      return 0
    }
    return UInt64(size)
  }

  func totalStorageBytes() -> UInt64 {
    list().reduce(UInt64(0)) { $0 &+ $1.sizeBytes }
  }

  func delete(_ record: ScreenReplayRecord) {
    let sessionDir = rootURL.appendingPathComponent(record.id.uuidString, isDirectory: true)
      .standardizedFileURL
    let expectedRoot = rootURL.standardizedFileURL.path + "/"
    guard sessionDir.path.hasPrefix(expectedRoot) else { return }
    try? FileManager.default.removeItem(at: sessionDir)
  }

  func deleteAll() {
    let fm = FileManager.default
    guard fm.fileExists(atPath: rootURL.path) else { return }
    guard let children = try? fm.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) else {
      return
    }
    for child in children {
      guard UUID(uuidString: child.lastPathComponent) != nil else { continue }
      try? fm.removeItem(at: child)
    }
  }

  func removeEmptySessionDirectory(id: UUID) {
    let sessionDir = rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    let videoURL = sessionDir.appendingPathComponent(ReplayStoreLayout.videoFileName, isDirectory: false)
    if fileSize(at: videoURL) == 0 {
      try? FileManager.default.removeItem(at: sessionDir)
    }
  }

  func enforceStorageLimit(maxBytes: UInt64) {
    let records = list()
    let pruneIDs = Set(ReplayStoreLayout.recordsToPrune(records: records, maxBytes: maxBytes))
    for record in records where pruneIDs.contains(record.id) {
      delete(record)
    }
  }

  private func ensurePrivateDirectory(_ url: URL) throws {
    let fm = FileManager.default
    if !fm.fileExists(atPath: url.path) {
      try fm.createDirectory(
        at: url,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: ReplayStoreLayout.directoryMode]
      )
    }
    try? fm.setAttributes([.posixPermissions: ReplayStoreLayout.directoryMode], ofItemAtPath: url.path)
  }

  private func setOwnerOnlyFilePermissions(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    try? FileManager.default.setAttributes(
      [.posixPermissions: ReplayStoreLayout.fileMode], ofItemAtPath: url.path)
  }

  private func isSafeRegularFile(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
      return false
    }
    return values.isRegularFile == true && values.isSymbolicLink != true
  }
}
