import SwiftUI
import UniformTypeIdentifiers

/// Self-contained SwiftUI sections for Windwake's Voice settings tab.
/// Drop into `SettingsPages.swift` (`voice` view) without coupling to `AppModel` or `QuickBar`.
struct SpeechSettingsSection: View {
  @Bindable var service: LocalSpeechService
  @State private var showingImporter = false
  @State private var statusBanner: String?

  private var modelTypes: [UTType] {
    var list: [UTType] = []
    if let bin = UTType(filenameExtension: "bin") { list.append(bin) }
    list.append(.data)
    return list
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

      if !service.compatibleInstalledModels.isEmpty {
        Picker(
          selection: Binding(
            get: { service.selectedModelID ?? service.compatibleInstalledModels[0].id },
            set: { _ = service.selectModel($0) }
          )
        ) {
          ForEach(service.compatibleInstalledModels) { model in
            Text(model.displayName).tag(model.id)
          }
        } label: {
          Text("Active speech model")
          Text("Only compatible installed speech models are offered.")
        }
        .disabled(service.isTranscribing)
      } else {
        LabeledContent("Active speech model") {
          Text("None installed — typing still works")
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
    } header: {
      Text("Speech recognition")
    } footer: {
      Text("Speech audio is transcribed locally on this Mac using Windwake’s bundled Afterquill helper and whisper-cli worker. Audio is never sent to an AI provider.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }

    Section {
      let option = service.languageOption
      Picker(
        selection: Binding(
          get: { service.language },
          set: { service.setLanguage($0) }
        )
      ) {
        ForEach(SpeechLanguageOption.allCases, id: \.rawValue) { choice in
          Text(choice.displayName).tag(choice.rawValue)
        }
      } label: {
        Text("Spoken language")
        Text(option.detail)
          .fixedSize(horizontal: false, vertical: true)
      }
      .disabled(service.isTranscribing)
      if option.isCodeSwitched {
        Label(
          "Hinglish uses the multilingual auto-detect path. Command verbs such as “kholo” and “batao” are mapped locally; dictation keeps the words and script as heard.",
          systemImage: "character.bubble"
        )
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("Language")
    } footer: {
      Text("Language detection and Hinglish normalization happen on this Mac. Audio never goes to an AI provider.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }

    Section {
      if service.catalogModels.isEmpty {
        Text(
          service.isRefreshing
            ? "Loading speech model catalog…"
            : "No curated models are listed right now. Reinstall Windwake if the speech helper is missing, or import a local Whisper .bin model."
        )
        .font(Look.ours(12.5))
        .foregroundStyle(Look.quiet)
      } else {
        ForEach(service.catalogModels) { model in
          SpeechModelRow(
            model: model,
            isSelected: service.selectedModelID == model.id,
            isInstalling: service.installingModelID == model.id,
            installBusy: service.installingModelID != nil,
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

      let imported = service.installedModels.filter { $0.source == .imported }
      ForEach(imported) { model in
        SpeechModelRow(
          model: model,
          isSelected: service.selectedModelID == model.id,
          isInstalling: false,
          installBusy: service.installingModelID != nil,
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

      HStack {
        Button("Import Local Model…") { showingImporter = true }
          .disabled(service.installingModelID != nil)
          .accessibilityHint("Imports a local Whisper ggml .bin speech model file.")
        Spacer()
      }
    } header: {
      Text("Models")
    } footer: {
      Text("Weights are never bundled inside Windwake. Downloads start only when you press Download.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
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
    .task {
      await service.refresh()
    }

    VoiceConfigurationSections(service: service)
  }
}

/// Compact menu picker for `Panel.swift`, replacing the retired Whisper Turbo / Parakeet picker.
struct SpeechModelPicker: View {
  let service: LocalSpeechService

  var body: some View {
    HStack(spacing: 8) {
      Text("Speech model")
        .font(Look.ours(11.5, .medium))
        .foregroundStyle(Look.ink.opacity(0.84))
      Spacer(minLength: 8)
      if service.compatibleInstalledModels.isEmpty {
        Text("No model installed")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .accessibilityLabel("No local speech model installed")
      } else {
        Picker(
          "Speech model",
          selection: Binding(
            get: { service.selectedModelID ?? service.compatibleInstalledModels[0].id },
            set: { _ = service.selectModel($0) }
          )
        ) {
          ForEach(service.compatibleInstalledModels) { model in
            Text(model.displayName).tag(model.id)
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
            if model.isDefault {
              Text("Default")
                .font(Look.ours(10.5, .medium))
                .foregroundStyle(Look.falls)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Look.falls.opacity(0.14), in: Capsule())
            }
            if model.source == .imported {
              Text("Imported")
                .font(Look.ours(10.5, .medium))
                .foregroundStyle(Look.quiet)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Look.fill, in: Capsule())
            }
          }
          Text(metadataLine)
            .font(Look.ours(11.5))
            .foregroundStyle(Look.quiet)
          if let note = model.statusNote, !note.isEmpty {
            Text(note)
              .font(Look.ours(11.5))
              .foregroundStyle(Look.quiet)
              .fixedSize(horizontal: false, vertical: true)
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

  private var metadataLine: String {
    var parts: [String] = []
    if model.downloadSizeBytes > 0 {
      parts.append("\(model.downloadSizeLabel) download")
    }
    if model.requiredStorageBytes > 0 {
      parts.append("\(model.requiredStorageLabel) disk")
    }
    parts.append(model.licenseName)
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private var actions: some View {
    if isInstalling {
      Button("Cancel", action: onCancelInstall)
    } else if model.isInstalled {
      HStack(spacing: 6) {
        if !isSelected, model.isCompatible {
          Button("Use", action: onSelect)
        } else if isSelected {
          Text("Active")
            .font(Look.ours(11.5, .medium))
            .foregroundStyle(Look.moss)
        }
        Button("Verify", action: onVerify)
        Button("Remove", role: .destructive, action: onRemove)
      }
    } else if model.isCompatible {
      Button("Download", action: onInstall)
        .disabled(installBusy)
    } else {
      Text("Incompatible")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }
}
