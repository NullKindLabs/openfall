import AppKit
import Foundation
import OpenfallCore
import SwiftUI

/// Observable wrapper around `PersonalMemoryStore` for the optional local memory editor.
/// Memory is off by default, inert in private mode, never persisted while private mode is on,
/// and only ever stores validated, non-secret entries.
@MainActor @Observable final class MemoryController {
  private let store: PersonalMemoryStore
  private(set) var archive: PersonalMemoryArchive
  private(set) var lastError: String?

  @ObservationIgnored var isPrivateModeProvider: () -> Bool = { false }
  @ObservationIgnored var maximumAgeDaysProvider: () -> Int = { 90 }

  init(file: URL? = nil) {
    self.store = PersonalMemoryStore(file: file ?? Self.defaultFileURL())
    self.archive = PersonalMemoryArchive()
    loadFromDisk()
  }

  var isPrivateMode: Bool { isPrivateModeProvider() }
  var isEnabled: Bool { archive.settings.isEnabled }
  var canUseMemory: Bool { PersonalMemoryAccess.canRead(settings: archive.settings, privateMode: isPrivateMode) }
  var defaultExpiryDays: Int { archive.settings.defaultExpiryDays }
  var entries: [MemoryEntry] {
    PersonalMemoryEngine.activeEntries(in: archive, privateMode: isPrivateMode)
  }
  var allEntries: [MemoryEntry] { archive.entries }
  var folders: [MemoryFolder] { MemoryResolver.folders(entries: entries) }
  var expiredCount: Int {
    let now = Date()
    return archive.entries.filter { $0.isExpired(at: now) }.count
  }
  var summaryForDiagnostics: DiagnosticMemorySummary {
    DiagnosticMemorySummary(
      memoryEnabled: archive.settings.isEnabled,
      privateMode: isPrivateMode,
      entryCount: entries.count,
      expiredCount: expiredCount)
  }

  nonisolated static func defaultFileURL() -> URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
        "Library/Application Support", isDirectory: true)
    return base
      .appendingPathComponent("app.openfall.desktop", isDirectory: true)
      .appendingPathComponent("memory.json", isDirectory: false)
  }

  func refresh() {
    loadFromDisk()
  }

  private func loadFromDisk() {
    do {
      var loaded = try store.load()
      _ = PersonalMemoryEngine.pruneExpired(
        in: &loaded, maximumAgeDays: maximumAgeDaysProvider())
      archive = loaded
      lastError = nil
    } catch {
      archive = PersonalMemoryArchive()
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
  }

  private func persist() {
    guard !isPrivateMode else { return }
    do {
      try store.save(archive)
    } catch {
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
  }

  func setEnabled(_ enabled: Bool) {
    archive.settings.isEnabled = enabled
    lastError = nil
    if enabled {
      _ = PersonalMemoryEngine.pruneExpired(
        in: &archive, maximumAgeDays: maximumAgeDaysProvider())
    }
    persist()
  }

  func setDefaultExpiryDays(_ days: Int) {
    archive.settings.defaultExpiryDays = min(max(days, 1), 3650)
    persist()
  }

  @discardableResult
  func add(
    kind: MemoryKind,
    key: String,
    value: String,
    folder: String? = nil,
    taskID: UUID? = nil,
    expiresAt: Date? = nil
  ) -> Bool {
    do {
      _ = try PersonalMemoryEngine.add(
        kind: kind, key: key, value: value, folder: folder, taskID: taskID,
        expiresAt: expiresAt, to: &archive, privateMode: isPrivateMode)
      lastError = nil
      persist()
      return true
    } catch {
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return false
    }
  }

  @discardableResult
  func update(
    id: UUID,
    key: String? = nil,
    value: String? = nil,
    folder: String? = nil,
    updateFolder: Bool = false,
    expiresAt: Date? = nil
  ) -> Bool {
    do {
      _ = try PersonalMemoryEngine.update(
        id: id,
        key: key,
        value: value,
        folder: updateFolder ? .some(folder) : nil,
        expiresAt: expiresAt,
        in: &archive,
        privateMode: isPrivateMode)
      lastError = nil
      persist()
      return true
    } catch {
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return false
    }
  }

  @discardableResult
  func delete(id: UUID) -> Bool {
    do {
      let removed = try PersonalMemoryEngine.delete(
        id: id, from: &archive, privateMode: isPrivateMode)
      lastError = nil
      if removed { persist() }
      return removed
    } catch {
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return false
    }
  }

  @discardableResult
  func pruneExpired() -> Int {
    let removed = PersonalMemoryEngine.pruneExpired(
      in: &archive, maximumAgeDays: maximumAgeDaysProvider())
    if removed > 0 { persist() }
    return removed
  }

  func exportJSONString() -> String? {
    do {
      let data = try PersonalMemoryEngine.exportData(
        archive: archive, privateMode: isPrivateMode)
      lastError = nil
      return String(data: data, encoding: .utf8)
    } catch {
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return nil
    }
  }

  @discardableResult
  func wipe() -> Bool {
    do {
      try store.deleteArchive()
      archive = PersonalMemoryArchive()
      lastError = nil
      return true
    } catch {
      lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
      return false
    }
  }

  /// Reloads after leaving private mode; entering private mode keeps data untouched but inert.
  func handlePrivateModeChanged(_ isPrivate: Bool) {
    if !isPrivate { loadFromDisk() }
  }

  func promptContext(goal: String, taskID: UUID? = nil) -> String? {
    MemoryResolver.promptContext(
      goal: goal, taskID: taskID, archive: archive, privateMode: isPrivateMode)
  }

  func resolveAlias(_ phrase: String) -> String? {
    guard canUseMemory else { return nil }
    return MemoryResolver.resolveAlias(phrase, entries: entries)
  }

  func resolveCorrection(_ phrase: String) -> String? {
    guard canUseMemory else { return nil }
    return MemoryResolver.resolveCorrection(phrase, entries: entries)
  }

  func preference(named name: String) -> String? {
    guard canUseMemory else { return nil }
    return MemoryResolver.preference(named: name, entries: entries)
  }

  func taskContext(for taskID: UUID?) -> [MemoryEntry] {
    guard canUseMemory else { return [] }
    return MemoryResolver.taskContext(taskID: taskID, entries: entries)
  }
}
