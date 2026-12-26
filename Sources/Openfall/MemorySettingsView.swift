import AppKit
import OpenfallCore
import SwiftUI
import UniformTypeIdentifiers

/// Optional local personal memory editor: explicit opt-in, aliases, preferences, corrections,
/// folders, task context, expiry, export, delete, and private mode. Off by default.
struct MemorySettingsView: View {
  @Bindable var memory: MemoryController
  @Bindable var privacy: PrivacyController
  var showsHeader = false
  @Environment(\.dismiss) private var dismiss

  @State private var showsAddSheet = false
  @State private var editingEntry: MemoryEntry?
  @State private var exportText = ""
  @State private var showsExport = false

  var body: some View {
    VStack(spacing: 0) {
      if showsHeader {
        HStack(spacing: 10) {
          Image(systemName: "brain")
            .font(Look.ours(15, .semibold))
            .foregroundStyle(Look.falls)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text("Local Memory")
              .font(Look.ours(16, .semibold))
              .foregroundStyle(Look.ink)
              .accessibilityAddTraits(.isHeader)
            Text("Optional opt-in aliases, preferences, corrections, folders, and task context.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
              .lineLimit(1)
          }
          Spacer(minLength: 8)
          Button("Done") { dismiss() }
            .buttonStyle(WordButton(isMain: true))
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close Local Memory")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        Rectangle().fill(Look.line).frame(height: 1)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          optInCard
          if privacy.isPrivateMode {
            privateBanner
          }
          if memory.isEnabled {
            addCard
            entriesCard
            exportCard
          }
        }
        .padding(18)
        .frame(maxWidth: 760, alignment: .leading)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .sheet(isPresented: $showsAddSheet) {
      MemoryEntryEditor(memory: memory, entry: nil)
    }
    .sheet(item: $editingEntry) { entry in
      MemoryEntryEditor(memory: memory, entry: entry)
    }
    .sheet(isPresented: $showsExport) {
      exportSheet
    }
  }

  private var optInCard: some View {
    card("Local personal memory", symbol: "brain") {
      Toggle(
        isOn: Binding(
          get: { memory.isEnabled },
          set: { memory.setEnabled($0) })
      ) {
        Text("Enable local memory (explicit opt-in)")
        Text("Stores user-edited aliases, preferences, corrections, folders, and task context in a private local file. Nothing is learned automatically. Off by default.")
      }
      .accessibilityLabel("Enable local memory")
      .accessibilityValue(memory.isEnabled ? "On" : "Off")

      Toggle(
        isOn: Binding(
          get: { privacy.isPrivateMode },
          set: { privacy.setPrivateMode($0) })
      ) {
        Text("Private mode")
        Text("Memory is neither read nor written; add/edit/delete/export are disabled.")
      }
      .accessibilityLabel("Private mode")
      .accessibilityValue(privacy.isPrivateMode ? "On" : "Off")

      HStack(spacing: 10) {
        Text("Default expiry")
          .font(Look.ours(12))
          .foregroundStyle(Look.ink)
        Stepper(
          value: Binding(
            get: { memory.defaultExpiryDays },
            set: { memory.setDefaultExpiryDays($0) }),
          in: 1...3650,
          step: 5
        ) {
          Text("\(memory.defaultExpiryDays) day(s)")
            .font(Look.ours(12))
            .foregroundStyle(Look.ink)
        }
        .accessibilityLabel("Default memory expiry in days")
        Spacer(minLength: 8)
        Button("Prune expired") { _ = memory.pruneExpired() }
          .buttonStyle(WordButton())
          .accessibilityLabel("Prune expired memory entries")
      }

      if let error = memory.lastError, !error.isEmpty {
        Text(error)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.danger)
          .accessibilityLabel("Memory error: \(error)")
      }
    }
  }

  private var privateBanner: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "eye.slash")
        .foregroundStyle(Look.amber)
        .accessibilityHidden(true)
      Text("Private mode is on. Existing entries stay untouched on disk while hidden, but Windwake will not read, add, edit, export, or persist memory until private mode is off.")
        .font(Look.ours(12))
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .strokeBorder(Look.amber.opacity(0.3), lineWidth: 0.8)
    }
    .accessibilityElement(children: .combine)
  }

  private var addCard: some View {
    card("Memory entries", symbol: "square.and.pencil") {
      HStack(spacing: 8) {
        Text("\(memory.entries.count) active · \(memory.expiredCount) expired · \(memory.folders.count) folder(s)")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
        Spacer(minLength: 8)
        Button("Add entry") { showsAddSheet = true }
          .buttonStyle(WordButton(isMain: true))
          .disabled(privacy.isPrivateMode)
          .accessibilityLabel("Add memory entry")
      }
      Text("Entries never accept passwords, tokens, keys, or other secrets. Each entry has an explicit expiry.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }

  private var entriesCard: some View {
    card("Saved memory", symbol: "tray.full") {
      if memory.entries.isEmpty {
        Text("No active memory entries. Add aliases, preferences, corrections, folder notes, or task context above.")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(memory.entries) { entry in
          HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon(for: entry.kind))
              .foregroundStyle(Look.falls)
              .frame(width: 18)
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
              Text("\(entry.kind.title) · \(entry.key)")
                .font(Look.ours(12.5, .semibold))
                .foregroundStyle(Look.ink)
              Text(entry.value)
                .font(Look.ours(12))
                .foregroundStyle(Look.ink)
                .fixedSize(horizontal: false, vertical: true)
              Text("\(entry.folder.map { "Folder: \($0) · " } ?? "")Expires \(entry.expiresAt.formatted(date: .abbreviated, time: .shortened))")
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
            }
            Spacer(minLength: 8)
            Button("Edit") { editingEntry = entry }
              .buttonStyle(WordButton())
              .disabled(privacy.isPrivateMode)
              .accessibilityLabel("Edit memory entry \(entry.key)")
            Button("Delete") { _ = memory.delete(id: entry.id) }
              .buttonStyle(WordButton(isDestructive: true))
              .disabled(privacy.isPrivateMode)
              .accessibilityLabel("Delete memory entry \(entry.key)")
          }
          .padding(10)
          .background(Look.surface.opacity(0.62), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
          .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
              .strokeBorder(Look.line, lineWidth: 0.8)
          }
        }
      }
      if !memory.folders.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("Folders")
            .font(Look.ours(12, .semibold))
            .foregroundStyle(Look.ink)
          ForEach(memory.folders) { folder in
            Text("\(folder.name) · \(folder.entries.count) entr\(folder.entries.count == 1 ? "y" : "ies")")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
          }
        }
        .padding(.top, 4)
      }
    }
  }

  private var exportCard: some View {
    card("Export & delete", symbol: "square.and.arrow.up") {
      HStack(spacing: 8) {
        Button("Export JSON") {
          exportText = memory.exportJSONString() ?? ""
          if memory.lastError == nil { showsExport = true }
        }
        .buttonStyle(WordButton())
        .disabled(privacy.isPrivateMode)
        .accessibilityLabel("Export local memory as JSON")
        Spacer(minLength: 8)
        Button("Delete all memory", role: .destructive) {
          _ = memory.wipe()
        }
        .buttonStyle(WordButton(isDestructive: true))
        .accessibilityLabel("Delete all local memory")
      }
      Text("Export contains only your active (non-expired) entries with any secret-like patterns redacted.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }

  private var exportSheet: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Export local memory")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
        Spacer()
        Button("Copy") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(exportText, forType: .string)
        }
        .buttonStyle(WordButton())
        Button("Save…") { saveExport() }
          .buttonStyle(WordButton())
        Button("Close") { showsExport = false }
          .buttonStyle(WordButton(isMain: true))
          .keyboardShortcut(.cancelAction)
      }
      ScrollView {
        Text(exportText)
          .font(Look.mono(11))
          .foregroundStyle(Look.ink)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
      }
      .background(Look.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
      .accessibilityLabel("Exported memory JSON")
    }
    .padding(20)
    .frame(minWidth: 520, idealWidth: 640, minHeight: 380, idealHeight: 460)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
  }

  private func saveExport() {
    let panel = NSSavePanel()
    panel.title = "Save memory export"
    panel.nameFieldStringValue = "windwake-memory.json"
    panel.allowedContentTypes = [.json]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    try? Data(exportText.utf8).write(to: url, options: [.atomic])
  }

  private func icon(for kind: MemoryKind) -> String {
    switch kind {
    case .alias: "arrow.triangle.branch"
    case .preference: "slider.horizontal.3"
    case .correction: "checkmark.circle"
    case .folder: "folder"
    case .taskContext: "doc.text"
    }
  }

  @ViewBuilder private func card<Content: View>(
    _ title: String, symbol: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Label(title, systemImage: symbol)
        .font(Look.ours(13.5, .semibold))
        .foregroundStyle(Look.ink)
        .accessibilityAddTraits(.isHeader)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background(Look.surface.opacity(0.78), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
  }
}

private struct MemoryEntryEditor: View {
  @Bindable var memory: MemoryController
  let entry: MemoryEntry?
  @Environment(\.dismiss) private var dismiss

  @State private var kind: MemoryKind
  @State private var key: String
  @State private var value: String
  @State private var folder: String
  @State private var expiresAt: Date
  @State private var localError = ""
  @State private var didApplyDefaultExpiry = false

  init(memory: MemoryController, entry: MemoryEntry?) {
    self.memory = memory
    self.entry = entry
    let fallbackExpiry = Date().addingTimeInterval(90 * 86_400)
    _kind = State(initialValue: entry?.kind ?? .alias)
    _key = State(initialValue: entry?.key ?? "")
    _value = State(initialValue: entry?.value ?? "")
    _folder = State(initialValue: entry?.folder ?? "")
    _expiresAt = State(initialValue: entry?.expiresAt ?? fallbackExpiry)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(entry == nil ? "Add memory entry" : "Edit memory entry")
        .font(Look.ours(16, .semibold))
        .foregroundStyle(Look.ink)
      Picker("Kind", selection: $kind) {
        ForEach(MemoryKind.allCases) { option in
          Text(option.title).tag(option)
        }
      }
      .accessibilityLabel("Memory kind")
      Text(kind.detail)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
      TextField(keyPlaceholder, text: $key)
        .textFieldStyle(.roundedBorder)
        .font(Look.ours(13))
        .accessibilityLabel("Memory key")
      TextField("Value", text: $value)
        .textFieldStyle(.roundedBorder)
        .font(Look.ours(13))
        .accessibilityLabel("Memory value")
      TextField("Folder (optional)", text: $folder)
        .textFieldStyle(.roundedBorder)
        .font(Look.ours(13))
        .accessibilityLabel("Memory folder")
      DatePicker(
        "Expires",
        selection: $expiresAt,
        in: Date()...,
        displayedComponents: [.date, .hourAndMinute]
      )
      .accessibilityLabel("Memory expiry date")
      if !localError.isEmpty {
        Text(localError)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.danger)
      }
      if let error = memory.lastError, !error.isEmpty {
        Text(error)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.danger)
      }
      HStack(spacing: 8) {
        Spacer()
        Button("Cancel") { dismiss() }
          .buttonStyle(WordButton())
          .keyboardShortcut(.cancelAction)
        Button(entry == nil ? "Add" : "Save") { save() }
          .buttonStyle(WordButton(isMain: true))
          .keyboardShortcut(.defaultAction)
          .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(20)
    .frame(minWidth: 420, idealWidth: 460)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onAppear {
      guard entry == nil, !didApplyDefaultExpiry else { return }
      didApplyDefaultExpiry = true
      expiresAt = Date().addingTimeInterval(Double(memory.defaultExpiryDays) * 86_400)
    }
  }

  private var keyPlaceholder: String {
    switch kind {
    case .alias: "Alias phrase (for example: my inbox)"
    case .preference: "Preference name"
    case .correction: "Misheard or mistaken phrase"
    case .folder: "Folder name"
    case .taskContext: "Task context label"
    }
  }

  private func save() {
    let cleanedFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
    let folderValue: String? = cleanedFolder.isEmpty ? nil : cleanedFolder
    let ok: Bool
    if let entry {
      ok = memory.update(
        id: entry.id,
        key: key,
        value: value,
        folder: folderValue,
        updateFolder: true,
        expiresAt: expiresAt)
    } else {
      ok = memory.add(
        kind: kind,
        key: key,
        value: value,
        folder: folderValue,
        expiresAt: expiresAt)
    }
    if ok {
      dismiss()
    } else {
      localError = memory.lastError ?? "Could not save the memory entry."
    }
  }
}
