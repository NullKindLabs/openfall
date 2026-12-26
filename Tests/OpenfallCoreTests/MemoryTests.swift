import Foundation
import OpenfallCore

/// Offline fixture tests for optional local personal memory: opt-in, expiry, private mode,
/// validation (no secrets), aliases/preferences/corrections/folders/task context, export,
/// delete, and private `0600` persistence.
struct MemoryTests {
  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "OpenfallMemoryTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func permissions(_ url: URL) -> Int? {
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes?[.posixPermissions] as? NSNumber)?.intValue
  }

  func optInPrivateModeAndExpiryDefaults() throws {
    let archive = PersonalMemoryArchive()
    expect(!archive.settings.isEnabled)
    expect(!PersonalMemoryAccess.canRead(settings: archive.settings, privateMode: false))
    expect(!PersonalMemoryAccess.canWrite(settings: archive.settings, privateMode: false))

    var enabled = archive
    enabled.settings.isEnabled = true
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var disabled = archive
    expect(throws: PersonalMemoryError.self) {
      _ = try PersonalMemoryEngine.add(
        kind: .alias, key: "inbox", value: "Mail", to: &disabled, now: now)
    }
    expect(throws: PersonalMemoryError.self) {
      var privateArchive = enabled
      _ = try PersonalMemoryEngine.add(
        kind: .alias, key: "inbox", value: "Mail", to: &privateArchive,
        privateMode: true, now: now)
    }
    expect(PersonalMemoryEngine.activeEntries(in: enabled, privateMode: true, now: now).isEmpty)
    expect(
      MemoryResolver.promptContext(
        goal: "open my inbox", archive: enabled, privateMode: true, now: now) == nil)

    var live = enabled
    let entry = try PersonalMemoryEngine.add(
      kind: .alias, key: "inbox", value: "Mail", to: &live, now: now)
    expect(entry.expiresAt == now.addingTimeInterval(90 * 86_400))
    expect(PersonalMemoryEngine.activeEntries(in: live, now: now).count == 1)
    expect(PersonalMemoryEngine.activeEntries(in: live, now: entry.expiresAt).isEmpty)
  }

  func aliasesPreferencesCorrectionsFoldersAndTaskContext() throws {
    var archive = PersonalMemoryArchive(settings: PersonalMemorySettings(isEnabled: true))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let taskID = UUID()
    _ = try PersonalMemoryEngine.add(
      kind: .alias, key: "My Inbox", value: "Mail", folder: "Work",
      to: &archive, now: now)
    _ = try PersonalMemoryEngine.add(
      kind: .alias, key: "gym", value: "Notes", folder: "Personal",
      to: &archive, now: now)
    _ = try PersonalMemoryEngine.add(
      kind: .preference, key: "Browser", value: "Brave Browser", folder: "Work",
      to: &archive, now: now)
    _ = try PersonalMemoryEngine.add(
      kind: .correction, key: "open my ink box", value: "open my inbox",
      to: &archive, now: now)
    _ = try PersonalMemoryEngine.add(
      kind: .folder, key: "Work", value: "Work apps and sites",
      to: &archive, now: now)
    _ = try PersonalMemoryEngine.add(
      kind: .taskContext, key: "timesheet", value: "Project Phoenix",
      taskID: taskID, to: &archive, now: now)
    _ = try PersonalMemoryEngine.add(
      kind: .taskContext, key: "general", value: "Use metric units",
      to: &archive, now: now)

    let entries = PersonalMemoryEngine.activeEntries(in: archive, now: now)
    expect(MemoryResolver.resolveAlias("  my   INBOX ", entries: entries, now: now) == "Mail")
    expect(MemoryResolver.resolveAlias("unknown", entries: entries, now: now) == nil)
    expect(MemoryResolver.applyCorrection("Open my ink box", entries: entries, now: now) == "open my inbox")
    expect(MemoryResolver.preference(named: "browser", entries: entries, now: now) == "Brave Browser")
    expect(MemoryResolver.preferences(entries: entries, now: now)["Browser"] == "Brave Browser")

    let folders = MemoryResolver.folders(entries: entries, now: now)
    expect(folders.map(\.name) == ["Personal", "Work"])
    let work = try require(folders.first { $0.name == "Work" })
    expect(work.entries.contains { $0.key == "My Inbox" && $0.kind == .alias })
    expect(work.entries.contains { $0.key == "Work" && $0.kind == .folder })

    let context = MemoryResolver.taskContext(taskID: taskID, entries: entries, now: now)
    expect(context.contains { $0.key == "timesheet" })
    expect(context.contains { $0.key == "general" })

    let prompt = try require(
      MemoryResolver.promptContext(
        goal: "open my inbox and update my timesheet", taskID: taskID,
        archive: archive, privateMode: false, now: now))
    expect(prompt.contains("LOCAL MEMORY"))
    expect(prompt.contains("My Inbox"))
    expect(prompt.contains("Brave Browser"))
    expect(prompt.contains("timesheet"))
    expect(prompt.contains("general"))
    expect(prompt.contains("gym") == false)
    expect(prompt.contains("Work apps") == false)
    expect(prompt.count < 1400)
  }

  func validationAndDuplicateRejection() throws {
    var archive = PersonalMemoryArchive(settings: PersonalMemorySettings(isEnabled: true))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for (key, value, expected) in [
      ("", "Mail", PersonalMemoryError.invalidKey("x")),
      ("bad\nkey", "Mail", PersonalMemoryError.invalidKey("x")),
      ("inbox", "", PersonalMemoryError.invalidValue("x")),
      ("inbox", "password=hunter2", PersonalMemoryError.secretDetected),
      ("inbox", "sam@example.com", PersonalMemoryError.secretDetected),
      ("inbox", "Bearer abcdefgh12345678", PersonalMemoryError.secretDetected),
    ] {
      do {
        _ = try PersonalMemoryEngine.add(kind: .alias, key: key, value: value, to: &archive, now: now)
        fatalError("Expected validation failure for \(expected)")
      } catch let error as PersonalMemoryError {
        switch (error, expected) {
        case (.invalidKey(_), .invalidKey(_)), (.invalidValue(_), .invalidValue(_)),
          (.secretDetected, .secretDetected):
          break
        default:
          fatalError("Unexpected error: \(error)")
        }
      }
    }
    _ = try PersonalMemoryEngine.add(kind: .alias, key: "Inbox", value: "Mail", to: &archive, now: now)
    expect(throws: PersonalMemoryError.self) {
      _ = try PersonalMemoryEngine.add(kind: .alias, key: " inbox ", value: "Notes", to: &archive, now: now)
    }
    expect(throws: PersonalMemoryError.self) {
      _ = try PersonalMemoryEngine.add(
        kind: .alias, key: "future", value: "Notes",
        expiresAt: now.addingTimeInterval(-10), to: &archive, now: now)
    }
    expect(throws: PersonalMemoryError.self) {
      _ = try PersonalMemoryEngine.add(
        kind: .alias, key: String(repeating: "k", count: 121), value: "Notes",
        to: &archive, now: now)
    }
  }

  func expiryPruneUpdateDeleteAndPersistence() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("memory.json")
    let store = PersonalMemoryStore(file: file)
    var archive = PersonalMemoryArchive(
      settings: PersonalMemorySettings(isEnabled: true, defaultExpiryDays: 30))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let shortLived = try PersonalMemoryEngine.add(
      kind: .alias, key: "soon", value: "Notes",
      expiresAt: now.addingTimeInterval(60), to: &archive, now: now)
    let longLived = try PersonalMemoryEngine.add(
      kind: .preference, key: "tone", value: "concise",
      folder: "Writing", to: &archive, now: now)
    expect(longLived.expiresAt == now.addingTimeInterval(30 * 86_400))

    let updated = try PersonalMemoryEngine.update(
      id: longLived.id, value: "friendly", folder: .some(.some("Style")), expiresAt: now.addingTimeInterval(10 * 86_400),
      in: &archive, now: now)
    expect(updated.value == "friendly")
    expect(updated.folder == "Style")
    expect(updated.updatedAt == now)

    let removed = PersonalMemoryEngine.pruneExpired(
      in: &archive, now: now.addingTimeInterval(120), maximumAgeDays: 3650)
    expect(removed == 1)
    expect(archive.entries.count == 1)
    expect(archive.entries.first?.id == longLived.id)
    expect(shortLived.isExpired(at: now.addingTimeInterval(120)))

    let deletedFirst = try PersonalMemoryEngine.delete(id: longLived.id, from: &archive)
    expect(deletedFirst)
    let deletedSecond = try PersonalMemoryEngine.delete(id: longLived.id, from: &archive)
    expect(!deletedSecond)
    expect(archive.entries.isEmpty)

    _ = try PersonalMemoryEngine.add(
      kind: .alias, key: "inbox", value: "Mail", to: &archive, now: now)
    try store.save(archive)
    expect(permissions(file) == 0o600)
    expect(permissions(directory) == 0o700)
    let loaded = try PersonalMemoryStore(file: file).load()
    expect(loaded.settings == archive.settings)
    expect(loaded.entries.map(\.id) == archive.entries.map(\.id))
    expect(loaded.entries.map(\.key) == archive.entries.map(\.key))
    expect(loaded.entries.map(\.value) == archive.entries.map(\.value))
    let loadedExpiry = try require(loaded.entries.first?.expiresAt)
    let originalExpiry = try require(archive.entries.first?.expiresAt)
    expect(abs(loadedExpiry.timeIntervalSince(originalExpiry)) < 0.001)

    let exportData = try PersonalMemoryEngine.exportData(
      archive: archive, privateMode: false, now: now)
    let exportText = String(decoding: exportData, as: UTF8.self)
    expect(exportText.contains("\"entries\""))
    expect(exportText.contains("inbox"))
    let decoded = try JSONSerialization.jsonObject(with: exportData)
    expect(decoded is [String: Any])
    let privateExport = try PersonalMemoryEngine.exportData(
      archive: archive, privateMode: true, now: now)
    let privateText = String(decoding: privateExport, as: UTF8.self)
    expect(privateText.contains("inbox") == false)

    try store.deleteArchive()
    expect(!FileManager.default.fileExists(atPath: file.path))
    expect(try store.load() == PersonalMemoryArchive())

    try Data("not-json".utf8).write(to: file)
    expect(throws: PersonalMemoryError.self) { _ = try store.load() }
    var badSchema = PersonalMemoryArchive(settings: PersonalMemorySettings(isEnabled: true))
    badSchema.schemaVersion = 99
    let badData = try JSONEncoder().encode(badSchema)
    try badData.write(to: file)
    expect(throws: PersonalMemoryError.self) { _ = try store.load() }

    var secretArchive = PersonalMemoryArchive(settings: PersonalMemorySettings(isEnabled: true))
    secretArchive.entries = [
      MemoryEntry(
        kind: .alias, key: "inbox", value: "token=supersecret123",
        expiresAt: now.addingTimeInterval(86_400))
    ]
    expect(throws: PersonalMemoryError.self) { try store.save(secretArchive) }
  }

  func all() throws {
    try optInPrivateModeAndExpiryDefaults()
    try aliasesPreferencesCorrectionsFoldersAndTaskContext()
    try validationAndDuplicateRejection()
    try expiryPruneUpdateDeleteAndPersistence()
  }
}
