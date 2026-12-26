import SwiftUI
import UniformTypeIdentifiers

private enum SpeechModelFilter: String, CaseIterable, Identifiable {
  case all = "All"
  case available = "Available"
  case whisper = "Whisper"
  case parakeet = "Parakeet"
  case catalog = "Catalog"

  var id: String { rawValue }
}

/// Self-contained SwiftUI sections for Windwake's Voice settings tab.
/// Drop into `SettingsPages.swift` (`voice` view) without coupling to `AppModel` or `QuickBar`.
struct SpeechSettingsSection: View {
  @Bindable var service: LocalSpeechService
  @State private var showingImporter = false
  @State private var showingFolderPicker = false
  @State private var searchQuery = ""
  @State private var selectedFilter: SpeechModelFilter = .all
  @State private var showUnsupported = false
  @State private var statusBanner: String?

  private var modelTypes: [UTType] {
    var list: [UTType] = []
    if let bin = UTType(filenameExtension: "bin") { list.append(bin) }
    if let gguf = UTType(filenameExtension: "gguf") { list.append(gguf) }
    list.append(.data)
    return list
  }

  private var filteredLocalModels: [SpeechModelDescriptor] {
    guard selectedFilter != .catalog else { return [] }
    let base = service.installedModels.filter { model in
      switch selectedFilter {
      case .all, .available: true
      case .whisper: model.engine == .whisper
      case .parakeet: model.engine == .parakeet
      case .catalog: false
      }
    }
    return service.searchModels(query: searchQuery, in: base)
  }

  private var filteredCatalogModels: [SpeechModelDescriptor] {
    guard selectedFilter != .available else { return [] }
    let base = service.catalogModels.filter { model in
      switch selectedFilter {
      case .all, .catalog: true
      case .whisper: model.engine == .whisper
      case .parakeet: model.engine == .parakeet
      case .available: false
      }
    }
    return service.searchModels(query: searchQuery, in: base)
  }

  private var filteredUnsupportedModels: [UnsupportedSpeechCandidate] {
    let tokens = searchQuery
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
    guard !tokens.isEmpty else { return service.unsupportedModels }
    return service.unsupportedModels.filter { item in
      let haystack = "\(item.displayName) \(item.formatLabel) \(item.reason) \(item.origin.badgeLabel)"
        .lowercased()
      return tokens.allSatisfy { haystack.contains($0) }
    }
  }

  var body: some View {
    if let notice = service.migrationNotice {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label("Migrated from Hex", systemImage: "arrow.triangle.2.circlepath")
            .font(Look.ours(13, .semibold))
            .foregroundStyle(Look.amber)
          Text(notice)
            .font(Look.ours(12.5))
            .foregroundStyle(Look.ink)
            .fixedSize(horizontal: false, vertical: true)
          HStack {
            Spacer()
            Button("Dismiss") { service.dismissMigrationNotice() }
              .buttonStyle(WordButton())
          }
        }
        .padding(.vertical, 4)
      }
    }

    Section {
      LabeledContent {
        HStack(spacing: 8) {
          Circle()
            .fill(service.isReady ? Look.moss : Look.amber)
            .frame(width: 8, height: 8)
            .accessibilityHidden(true)
          Text(service.readiness.statusLabel)
            .font(Look.ours(12.5, .medium))
            .foregroundStyle(service.isReady ? Look.ink : Look.amber)
          Button(service.isRefreshing ? "Checking…" : "Refresh") {
            Task { await service.refresh() }
          }
          .disabled(service.isRefreshing || service.installingModelID != nil)
        }
      } label: {
        Text("Local speech runtime")
        Text(service.readiness.detail)
          .fixedSize(horizontal: false, vertical: true)
      }

      runtimeStatusGrid

      if !service.compatibleInstalledModels.isEmpty {
        Picker(
          selection: Binding(
            get: { service.selectedModelID ?? service.compatibleInstalledModels[0].id },
            set: { _ = service.selectModel($0) }
          )
        ) {
          ForEach(service.compatibleInstalledModels) { model in
            Text("\(model.displayName) · \(model.engine.label)").tag(model.id)
          }
        } label: {
          Text("Active speech model")
          Text("Only validated models with an available bundled runtime can be selected.")
        }
        .disabled(service.isTranscribing)
      } else {
        LabeledContent("Active speech model") {
          Text("None runnable — typing still works")
            .foregroundStyle(Look.quiet)
        }
      }

      if let error = service.lastError {
        Text(error)
          .font(Look.ours(12))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let statusBanner {
        Text(statusBanner)
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
      ForEach(service.discoveryWarnings, id: \.self) { warning in
        Text(warning)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("Speech recognition")
    } footer: {
      Text("Speech audio is transcribed locally on this Mac using Windwake’s bundled, network-isolated speech runtimes. Windwake does not launch Hex or Afterquill, and audio is never sent to an AI provider.")
        .foregroundStyle(.secondary)
    }

    Section {
      HStack(spacing: 8) {
        TextField("Search models, formats, languages, or folders…", text: $searchQuery)
          .textFieldStyle(.roundedBorder)
        if !searchQuery.isEmpty {
          Button("Clear") { searchQuery = "" }
            .buttonStyle(.plain)
            .font(Look.ours(11.5, .medium))
            .foregroundStyle(Look.quiet)
        }
      }

      Picker("Filter", selection: $selectedFilter) {
        ForEach(SpeechModelFilter.allCases) { filter in
          Text(filter.rawValue).tag(filter)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      if filteredLocalModels.isEmpty && filteredCatalogModels.isEmpty {
        Text(
          service.isRefreshing
            ? "Scanning local caches and model catalog…"
            : emptySearchMessage
        )
        .font(Look.ours(12.5))
        .foregroundStyle(Look.quiet)
        .padding(.vertical, 4)
      } else {
        ForEach(filteredLocalModels) { model in
          SpeechModelRow(
            model: model,
            isSelected: service.selectedModelID == model.id,
            isInstalling: false,
            installBusy: service.installingModelID != nil,
            canDownload: false,
            canRemove: model.source != .discovered,
            installProgress: "",
            onSelect: { _ = service.selectModel(model.id) },
            onInstall: {},
            onCancelInstall: {},
            onVerify: {
              Task {
                statusBanner = await service.verifyModel(model.id)
              }
            },
            onRemove: {
              Task {
                statusBanner = nil
                await service.removeModel(model.id)
              }
            }
          )
        }

        ForEach(filteredCatalogModels.filter { cat in
          !filteredLocalModels.contains(where: { $0.id == cat.id })
        }) { model in
          SpeechModelRow(
            model: model,
            isSelected: service.selectedModelID == model.id,
            isInstalling: service.installingModelID == model.id,
            installBusy: service.installingModelID != nil,
            canDownload: service.canDownloadModel(model.id),
            canRemove: model.isInstalled && !model.reusesExistingModel && model.source != .discovered,
            installProgress: service.installProgressText,
            onSelect: { _ = service.selectModel(model.id) },
            onInstall: { Task { await service.installModel(model.id) } },
            onCancelInstall: { service.cancelInstall() },
            onVerify: {
              Task {
                statusBanner = await service.verifyModel(model.id)
              }
            },
            onRemove: {
              Task {
                statusBanner = nil
                await service.removeModel(model.id)
              }
            }
          )
        }
      }

      HStack(spacing: 10) {
        Button("Import Local Model…") { showingImporter = true }
          .disabled(service.installingModelID != nil)
          .accessibilityHint("Imports a local Whisper ggml .bin model or authorizes a Parakeet .gguf folder.")
        Button("Add Model Folder…") { showingFolderPicker = true }
          .disabled(service.installingModelID != nil)
          .accessibilityHint("Grants permission to scan a folder for existing Whisper or Parakeet models.")
        Spacer()
      }
    } header: {
      Text("Models")
    } footer: {
      Text("Weights are never bundled inside Windwake. Verified existing Whisper models found locally are reused automatically to prevent duplicate downloads; downloads start only when you press Download.")
        .foregroundStyle(.secondary)
    }
    .fileImporter(isPresented: $showingImporter, allowedContentTypes: modelTypes) { result in
      switch result {
      case .success(let url):
        let needsAccess = url.startAccessingSecurityScopedResource()
        Task {
          defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
          await service.importModel(from: url)
        }
      case .failure:
        break
      }
    }
    .fileImporter(isPresented: $showingFolderPicker, allowedContentTypes: [.folder]) { result in
      switch result {
      case .success(let url):
        Task {
          statusBanner = await service.addAuthorizedFolder(url)
        }
      case .failure:
        break
      }
    }

    Section {
      if service.authorizedFolders.isEmpty {
        Text("No extra folders added. Windwake scans standard local caches (FluidAudio, Hex cache, Afterquill cache, MacWhisper, superwhisper, Handy, and ~/.cache) read-only. Add Documents, Downloads, or external drives explicitly if your models live there.")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        ForEach(service.authorizedFolders) { folder in
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Circle()
                  .fill(folder.isAccessible ? Look.moss : Look.amber)
                  .frame(width: 7, height: 7)
                Text(folder.displayName)
                  .font(Look.ours(12.5, .medium))
                  .foregroundStyle(Look.ink)
              }
              Text(folder.path)
                .font(Look.ours(11))
                .foregroundStyle(Look.quiet)
                .lineLimit(1)
                .truncationMode(.middle)
              if let msg = folder.statusMessage {
                Text(msg)
                  .font(Look.ours(11))
                  .foregroundStyle(Look.amber)
              }
            }
            Spacer(minLength: 8)
            Button("Remove") {
              Task {
                statusBanner = "Removed folder permission for “\(folder.displayName)”. Files on disk were not changed."
                await service.removeAuthorizedFolder(id: folder.id)
              }
            }
          }
          .padding(.vertical, 2)
        }
      }
    } header: {
      Text("Authorized model folders")
    } footer: {
      Text("Removing a folder revokes Windwake’s permission only; your model files are never modified or deleted.")
        .foregroundStyle(.secondary)
    }
    .task {
      await service.refresh()
    }

    if !filteredUnsupportedModels.isEmpty {
      Section {
        DisclosureGroup(
          isExpanded: $showUnsupported
        ) {
          ForEach(filteredUnsupportedModels) { item in
            VStack(alignment: .leading, spacing: 3) {
              HStack(spacing: 6) {
                Text(item.displayName)
                  .font(Look.ours(12.5, .medium))
                  .foregroundStyle(Look.ink)
                badge(item.formatLabel, color: Look.amber)
                badge(item.origin.badgeLabel, color: Look.quiet)
              }
              Text(item.reason)
                .font(Look.ours(11.5))
                .foregroundStyle(Look.quiet)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 3)
          }
        } label: {
          Text("Unsupported or incomplete files (\(filteredUnsupportedModels.count))")
            .font(Look.ours(12.5, .medium))
            .foregroundStyle(Look.amber)
        }
      }
    }
  }

  private var emptySearchMessage: String {
    if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "No speech models match “\(searchQuery)”."
    }
    switch selectedFilter {
    case .available:
      return "No local speech models detected yet. Download Whisper Small or add a folder containing existing models."
    case .parakeet:
      return "No Parakeet models detected. Add a folder with Parakeet CoreML (.mlmodelc), ONNX (sherpa-onnx), or GGUF files."
    case .whisper:
      return "No Whisper models found. Download Whisper Small or add a folder containing ggml .bin files."
    case .catalog:
      return "No curated models are listed right now. Add an existing local Whisper .bin or Parakeet model folder instead."
    case .all:
      return "No speech models are listed right now. Reinstall Windwake if runtimes are missing, or add a local model folder."
    }
  }

  private var runtimeStatusGrid: some View {
    let caps = service.runtimeCapabilities
    return VStack(alignment: .leading, spacing: 4) {
      runtimeRow("Whisper (whisper-cli)", available: caps.whisperCLIAvailable, detail: "ggml .bin models")
      runtimeRow("Catalog helper (hewn)", available: caps.hewnHelperAvailable, detail: "Curated downloads")
      runtimeRow("Parakeet CoreML", available: caps.parakeetCoreMLAvailable, detail: "parakeet-coreml-cli")
      runtimeRow("Parakeet ONNX", available: caps.parakeetONNXAvailable, detail: "sherpa-onnx-offline")
      runtimeRow("Parakeet GGUF", available: caps.parakeetGGUFAvailable, detail: "parakeet-cli")
    }
    .padding(.vertical, 2)
  }

  private func runtimeRow(_ label: String, available: Bool, detail: String) -> some View {
    HStack(spacing: 8) {
      Image(systemName: available ? "checkmark.circle.fill" : "minus.circle")
        .font(.system(size: 11))
        .foregroundStyle(available ? Look.moss : Look.quiet)
      Text(label)
        .font(Look.ours(11.5, .medium))
        .foregroundStyle(Look.ink)
      Text("· \(detail)")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
      Spacer()
      Text(available ? "Bundled" : "Not bundled")
        .font(Look.ours(11))
        .foregroundStyle(available ? Look.moss : Look.quiet)
    }
  }

  private func badge(_ text: String, color: Color) -> some View {
    Text(text)
      .font(Look.ours(10.5, .medium))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(color.opacity(0.12), in: Capsule())
  }
}

/// Compact menu picker for `Panel.swift`, showing only validated runnable models.
struct SpeechModelPicker: View {
  let service: LocalSpeechService

  var body: some View {
    HStack(spacing: 8) {
      Text("Speech model")
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Color.white.opacity(0.72))
      Spacer(minLength: 8)
      if service.compatibleInstalledModels.isEmpty {
        Text("No runnable model")
          .font(.system(size: 11.5))
          .foregroundStyle(Color.white.opacity(0.48))
          .accessibilityLabel("No runnable local speech model installed")
      } else {
        Picker(
          "Speech model",
          selection: Binding(
            get: { service.selectedModelID ?? service.compatibleInstalledModels[0].id },
            set: { _ = service.selectModel($0) }
          )
        ) {
          ForEach(service.compatibleInstalledModels) { model in
            Text("\(model.displayName) · \(model.engine.label)").tag(model.id)
          }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .disabled(service.isTranscribing)
        .accessibilityLabel("Speech model")
      }
    }
  }
}

private struct SpeechModelRow: View {
  let model: SpeechModelDescriptor
  let isSelected: Bool
  let isInstalling: Bool
  let installBusy: Bool
  let canDownload: Bool
  let canRemove: Bool
  let installProgress: String
  let onSelect: () -> Void
  let onInstall: () -> Void
  let onCancelInstall: () -> Void
  let onVerify: () -> Void
  let onRemove: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(model.displayName)
              .font(Look.ours(13, .medium))
              .foregroundStyle(Look.ink)
            pill(model.engine.label, color: model.engine == .parakeet ? Look.falls : Look.quiet)
            if model.isDefault {
              pill("Default", color: Look.falls)
            }
            if model.reusesExistingModel, let cache = model.cacheLabel {
              pill(cache, color: Look.moss)
            } else if model.source == .imported {
              pill("Imported", color: Look.quiet)
            }
            if model.isInstalled && !model.runtimeAvailable {
              pill("Runtime missing", color: Look.amber)
            }
          }
          Text(metadataLine)
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
          if let reason = model.unavailableReason, !reason.isEmpty, !model.runtimeAvailable {
            Text(reason)
              .font(Look.ours(11.5))
              .foregroundStyle(Look.amber)
              .fixedSize(horizontal: false, vertical: true)
          } else if let note = model.statusNote, !note.isEmpty {
            Text(note)
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
              .fixedSize(horizontal: false, vertical: true)
          }
          if let localPath = model.localPath, !localPath.isEmpty {
            Text(localPath)
              .font(Look.ours(10.5))
              .foregroundStyle(Look.quiet.opacity(0.8))
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        Spacer(minLength: 8)
        actions
      }

      if isInstalling {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text(installProgress.isEmpty ? "Downloading and verifying…" : installProgress)
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
            .lineLimit(1)
        }
      }
    }
    .padding(.vertical, 4)
  }

  private func pill(_ text: String, color: Color) -> some View {
    Text(text)
      .font(Look.ours(10.5, .medium))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .padding(.vertical, 2)
      .background(color.opacity(0.14), in: Capsule())
  }

  private var metadataLine: String {
    var parts: [String] = [model.formatLabel]
    if let total = model.totalSizeBytes, total > 0 {
      parts.append("\(model.sizeLabel) on disk")
    } else if model.downloadSizeBytes > 0 {
      parts.append("\(model.downloadSizeLabel) download")
    }
    if !model.languages.isEmpty {
      let langSummary = model.languages.prefix(5).joined(separator: ", ")
      parts.append(model.languages.count > 5 ? "\(langSummary) +\(model.languages.count - 5)" : langSummary)
    }
    parts.append(model.licenseName)
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private var actions: some View {
    if isInstalling {
      Button("Cancel", action: onCancelInstall)
    } else if model.isInstalled {
      HStack(spacing: 6) {
        if !model.runtimeAvailable {
          Text("Needs runtime")
            .font(Look.ours(11.5, .medium))
            .foregroundStyle(Look.amber)
        } else if !isSelected, model.isCompatible {
          Button("Use", action: onSelect)
        } else if isSelected {
          Text("Active")
            .font(Look.ours(11.5, .medium))
            .foregroundStyle(Look.moss)
        }
        Button("Verify", action: onVerify)
        if canRemove {
          Button("Remove", role: .destructive, action: onRemove)
        }
      }
    } else if canDownload {
      Button("Download", action: onInstall)
        .disabled(installBusy)
    } else if model.isCompatible && !model.runtimeAvailable {
      Text("Runtime missing")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.amber)
    } else if model.isCompatible {
      Text("Add locally")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    } else {
      Text("Incompatible")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }
}
