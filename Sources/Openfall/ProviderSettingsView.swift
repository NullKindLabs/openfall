import Foundation
import OpenfallCore
import SwiftUI
import UniformTypeIdentifiers

/// Compact provider account fields for Panel.swift and SettingsPages.swift.
struct ProviderAccountFields: View {
  @Bindable var providers: ProviderController

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if providers.provider.requiresAPIKey {
        HStack(spacing: 8) {
          SecureField(
            "API key", text: $providers.apiKeyInput, prompt: Text("Paste API key")
          )
          .labelsHidden()
          .textFieldStyle(.roundedBorder)
          .frame(maxWidth: 210)
          if providers.hasSavedAPIKey {
            Button("Remove") { providers.forgetAPIKey() }
          } else {
            Button("Save") { providers.saveAPIKey() }
              .disabled(providers.apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        }
        Text(
          providers.hasSavedAPIKey
            ? "API key saved in your Keychain."
            : "The key stays in memory until you save it to your Keychain."
        )
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
      }

      if providers.provider == .customEndpoint || providers.provider.isLocal {
        HStack(spacing: 8) {
          TextField(
            providers.provider == .customEndpoint ? "https://host/v1" : "http://127.0.0.1:11434/v1",
            text: $providers.endpointInput
          )
          .textFieldStyle(.roundedBorder)
          .font(.system(size: 12, design: .monospaced))
          Button("Save endpoint") { providers.saveAccountDetails() }
        }
        Text(
          providers.provider.isLocal
            ? "Local endpoints are restricted to loopback (127.0.0.1, localhost, or [::1]). Requests never leave this Mac."
            : "Custom endpoints require HTTPS (plain HTTP is allowed only on loopback)."
        )
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
        if !providers.provider.requiresAPIKey {
          HStack(spacing: 8) {
            SecureField(
              "Optional API key", text: $providers.apiKeyInput,
              prompt: Text("Optional local key")
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 210)
            if providers.hasSavedAPIKey {
              Button("Remove key") { providers.forgetAPIKey() }
            } else {
              Button("Save key") { providers.saveAPIKey() }
                .disabled(
                  providers.apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
          }
        }
      }

      if providers.provider != .chatGPT {
        HStack(spacing: 8) {
          TextField("Account label", text: $providers.accountLabelInput)
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 210)
          Button("Save label") { providers.saveAccountDetails() }
          if providers.provider != .go && providers.provider != .console {
            Button("Add account") { providers.addAccount() }
          }
        }
      }

      if providers.provider != .go && providers.provider != .console
        && providers.provider != .chatGPT
      {
        let accounts = providers.accounts(for: providers.provider)
        if !accounts.isEmpty {
          HStack(spacing: 8) {
            Picker(
              "Saved account",
              selection: Binding(
                get: { providers.activeAccount.accountID },
                set: { providers.switchAccount($0) }
              )
            ) {
              ForEach(accounts) { account in
                Text(account.displayLabel).tag(account.accountID)
              }
            }
            .pickerStyle(.menu)
            Button("Remove", role: .destructive) {
              providers.removeAccount(providers.activeAccount.accountID)
            }
          }
        }
      }

      if let status = providers.accountStatus, !status.isEmpty {
        Text(status)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.moss)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let error = providers.accountError, !error.isEmpty {
        Text(error)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Settings Form section for API-key, custom-endpoint, and local-provider accounts.
struct ProviderAccountSetupView: View {
  @Bindable var providers: ProviderController

  var body: some View {
    Section("Provider account") {
      ProviderAccountFields(providers: providers)
    }
  }
}

/// Compact inline version for Panel.swift (not wrapped in a Form Section).
struct ProviderAccountInlineView: View {
  @Bindable var providers: ProviderController

  var body: some View {
    ProviderAccountFields(providers: providers)
  }
}

struct ProviderEgressRoutingView: View {
  @Bindable var providers: ProviderController
  @State private var taskKeyInput = ""

  var body: some View {
    Section("Privacy & egress") {
      Picker("Egress mode", selection: $providers.egressMode) {
        ForEach(ProviderEgressMode.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      }
      Text(providers.egressMode.summary)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
      if providers.egressMode == .hybrid {
        Toggle(
          "Allow cloud for this session",
          isOn: Binding(
            get: { providers.cloudPermissionSession },
            set: { enabled in
              if enabled {
                providers.grantCloudPermissionForSession()
              } else {
                providers.revokeCloudPermissions()
              }
            }
          )
        )
        Toggle("Always allow cloud in hybrid mode", isOn: $providers.cloudPermissionPersistent)
        LabeledContent("Cloud permission", value: providers.cloudPermission.summary)
        if providers.cloudPermission != .none {
          Button("Revoke cloud permissions", role: .destructive) {
            providers.revokeCloudPermissions()
          }
        }
      }
      if providers.egressMode == .localOnly {
        Text("Cloud providers and cloud fallback are blocked. Only loopback servers on this Mac may run.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
    }

    Section("Model routing") {
      ForEach(ProviderTaskKind.allCases) { kind in
        routeRow(kind)
      }
      HStack(spacing: 8) {
        TextField("Per-task tag (e.g. capture-audit)", text: $taskKeyInput)
          .textFieldStyle(.roundedBorder)
        Button("Assign current model") {
          providers.assignTaskRoute(taskKey: taskKeyInput)
          taskKeyInput = ""
        }
        .disabled(
          taskKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || providers.activeSelection == nil)
      }
      if !providers.modelRoutes.perTask.isEmpty {
        ForEach(providers.modelRoutes.perTask.keys.sorted(), id: \.self) { key in
          HStack(spacing: 8) {
            Text(key)
              .font(Look.ours(11.5, .medium))
              .foregroundStyle(Look.ink)
            Text(providers.modelRoutes.perTask[key]?.summary ?? "")
              .font(Look.ours(11))
              .foregroundStyle(Look.quiet)
              .lineLimit(1)
            Spacer()
            Button("Clear") { providers.clearTaskRoute(key) }
              .controlSize(.small)
          }
        }
      }
      Text("The active picker model is used when no route is set. Per-task tags override task-kind routes.")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
    }
  }

  private func routeRow(_ kind: ProviderTaskKind) -> some View {
    let target = providers.modelRoutes.target(for: kind)?.target
    return LabeledContent {
      HStack(spacing: 6) {
        Text(target?.summary ?? "Active selection")
          .font(Look.ours(11.5))
          .foregroundStyle(target == nil ? Look.quiet : Look.ink)
          .lineLimit(1)
        Button("Use current") { providers.assignRoute(kind) }
          .controlSize(.small)
          .disabled(providers.activeSelection == nil)
        if target != nil {
          Button("Clear") { providers.clearRoute(kind) }
            .controlSize(.small)
        }
      }
    } label: {
      Text(kind.title)
      Text(routeDetail(kind))
    }
  }

  private func routeDetail(_ kind: ProviderTaskKind) -> String {
    switch kind {
    case .general: "Default text tasks."
    case .reasoning: "Agent planning and multi-step reasoning."
    case .vision: "Requires a verified vision-capable model."
    }
  }
}

struct ProviderBudgetView: View {
  @Bindable var providers: ProviderController

  var body: some View {
    let snapshot = providers.budgetSnapshot()
    Section("Cost & token budgets") {
      budgetRow(
        "Max tokens / task", value: intBinding(\.maxTokensPerTask))
      budgetRow(
        "Max tokens / day", value: intBinding(\.maxTokensPerDay))
      budgetRow(
        "Max tokens / month", value: intBinding(\.maxTokensPerMonth))
      budgetRow(
        "Max USD / task", value: doubleBinding(\.maxCostUSDPerTask))
      budgetRow(
        "Max USD / day", value: doubleBinding(\.maxCostUSDPerDay))
      budgetRow(
        "Max USD / month", value: doubleBinding(\.maxCostUSDPerMonth))
      Toggle(
        "Allow unknown pricing when cost budgets are set",
        isOn: Binding(
          get: { providers.budgetPolicy.allowUnknownCost },
          set: { enabled in
            var policy = providers.budgetPolicy
            policy.allowUnknownCost = enabled
            providers.budgetPolicy = policy
          }
        )
      )
      LabeledContent("Usage today", value: "\(snapshot.dayTokens) tokens · $\(money(snapshot.dayCostUSD))")
      LabeledContent("Usage this month", value: "\(snapshot.monthTokens) tokens · $\(money(snapshot.monthCostUSD))")
      if let block = providers.lastRoutingBlocker {
        Text(block)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Button("Reset task usage") { providers.resetTaskBudgetUsage() }
        Button("Reset all usage", role: .destructive) { providers.resetAllBudgetUsage() }
      }
      .controlSize(.small)
    }
  }

  private func budgetRow(_ title: String, value: Binding<String>) -> some View {
    LabeledContent {
      TextField("Unlimited", text: value)
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .frame(width: 110)
    } label: {
      Text(title)
    }
  }

  private func money(_ value: Double) -> String {
    String(format: "%.4f", value)
  }

  private func intBinding(_ keyPath: WritableKeyPath<ProviderBudgetPolicy, Int?>) -> Binding<String> {
    Binding(
      get: { providers.budgetPolicy[keyPath: keyPath].map(String.init) ?? "" },
      set: { text in
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var policy = providers.budgetPolicy
        policy[keyPath: keyPath] = trimmed.isEmpty ? nil : Int(trimmed)
        providers.budgetPolicy = policy
      }
    )
  }

  private func doubleBinding(_ keyPath: WritableKeyPath<ProviderBudgetPolicy, Double?>) -> Binding<String> {
    Binding(
      get: { providers.budgetPolicy[keyPath: keyPath].map { String(format: "%g", $0) } ?? "" },
      set: { text in
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var policy = providers.budgetPolicy
        policy[keyPath: keyPath] = trimmed.isEmpty ? nil : Double(trimmed)
        providers.budgetPolicy = policy
      }
    )
  }
}

struct ProviderFallbackView: View {
  @Bindable var providers: ProviderController

  var body: some View {
    Section("Authorized fallback") {
      Toggle(
        "Allow authorized fallback before dispatch",
        isOn: Binding(
          get: { providers.fallbackPolicy.isAuthorized },
          set: { providers.setFallbackAuthorized($0) }
        )
      )
      Toggle(
        "Allow local → cloud fallback in hybrid mode",
        isOn: Binding(
          get: { providers.fallbackPolicy.allowCloudFallbackInHybrid },
          set: { providers.setAllowCloudFallbackInHybrid($0) }
        )
      )
      .disabled(providers.egressMode != .hybrid)
      Button("Add current model as authorized fallback") {
        providers.addCurrentSelectionAsAuthorizedFallback()
      }
      .disabled(providers.activeSelection == nil)
      let targets = providers.fallbackPolicy.authorizedTargets
      if targets.isEmpty {
        Text("No fallback targets are authorized. Windwake will not switch models automatically.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(Array(targets.enumerated()), id: \.offset) { _, target in
          HStack(spacing: 8) {
            Text(target.summary)
              .font(Look.ours(11.5))
              .foregroundStyle(Look.ink)
              .lineLimit(1)
            Spacer()
            Button("Remove") { providers.removeAuthorizedFallback(target) }
              .controlSize(.small)
          }
        }
      }
      Text("Fallback is only attempted before a request is dispatched. Windwake never retries after an uncertain execution and never silently switches providers or models.")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct ProviderLocalModelsView: View {
  @Bindable var providers: ProviderController
  @State private var downloadURL = ""
  @State private var downloadSHA = ""
  @State private var allowsCustomDownloadHost = false
  @State private var showingImporter = false

  private var ggufTypes: [UTType] {
    var types: [UTType] = []
    if let gguf = UTType(filenameExtension: "gguf") { types.append(gguf) }
    types.append(.data)
    return types
  }

  var body: some View {
    Section("Local hardware") {
      let hardware = providers.hardwareProfile
      LabeledContent("Memory", value: hardware.totalMemoryLabel)
      LabeledContent("CPU cores", value: "\(hardware.cpuCoreCount)")
      LabeledContent(
        "Architecture",
        value: hardware.isAppleSilicon ? "Apple silicon (unified memory)" : "Intel / non-unified memory")
      LabeledContent(
        "Usable model memory",
        value: "\(hardware.usableModelMemoryBytes / (1024 * 1024)) MiB")
      Button("Refresh hardware profile") { providers.refreshHardwareProfile() }
        .controlSize(.small)
    }

    Section("Local GGUF models") {
      if providers.localModels.isEmpty {
        Text("No local GGUF models added yet. Add a .gguf file or download one from Hugging Face.")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(providers.localModels) { record in
          LocalModelRecordRow(providers: providers, record: record)
        }
      }
      HStack {
        Button("Add GGUF Model…") { showingImporter = true }
        Spacer()
      }
      Divider()
      Text("Download a GGUF model")
        .font(Look.ours(12, .semibold))
        .foregroundStyle(Look.ink)
      TextField("https://huggingface.co/…/resolve/main/model.gguf", text: $downloadURL)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 11.5, design: .monospaced))
      TextField("Optional SHA-256 checksum", text: $downloadSHA)
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 11.5, design: .monospaced))
      Toggle(
        "Allow a custom HTTPS host for this download",
        isOn: $allowsCustomDownloadHost
      )
      .font(Look.ours(11.5))
      HStack(spacing: 8) {
        Button(providers.isDownloadingLocalModel ? "Downloading…" : "Download model") {
          providers.downloadLocalModel(
            urlString: downloadURL,
            expectedSHA256: downloadSHA.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              ? nil : downloadSHA,
            allowsCustomHosts: allowsCustomDownloadHost)
        }
        .disabled(
          providers.isDownloadingLocalModel
            || downloadURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if providers.isDownloadingLocalModel {
          Button("Cancel") { providers.cancelLocalModelDownload() }
        }
      }
      if let status = providers.localDownloadStatus, !status.isEmpty {
        Text(status).font(Look.ours(11.5)).foregroundStyle(Look.quiet)
      }
      if let error = providers.localDownloadError, !error.isEmpty {
        Text(error).font(Look.ours(11.5)).foregroundStyle(Look.amber)
      }
      if let status = providers.localModelStatus, !status.isEmpty {
        Text(status).font(Look.ours(11.5)).foregroundStyle(Look.moss)
      }
      if let error = providers.localModelError, !error.isEmpty {
        Text(error).font(Look.ours(11.5)).foregroundStyle(Look.amber)
      }
      Text("Downloads start only when you press Download, are limited to HTTPS Hugging Face / ModelScope hosts, and are checksum-verified when provided. Windwake never downloads or runs local servers automatically.")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
    .fileImporter(isPresented: $showingImporter, allowedContentTypes: ggufTypes) { result in
      switch result {
      case .success(let url):
        Task { @MainActor in
          let needsAccess = url.startAccessingSecurityScopedResource()
          providers.importLocalModel(from: url)
          if needsAccess { url.stopAccessingSecurityScopedResource() }
        }
      case .failure:
        break
      }
    }
    .onAppear {
      providers.refreshLocalModels()
      providers.refreshHardwareProfile()
    }
  }
}

private struct LocalModelRecordRow: View {
  @Bindable var providers: ProviderController
  let record: LocalModelRecord
  @State private var servedID = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top, spacing: 8) {
        VStack(alignment: .leading, spacing: 2) {
          Text(record.displayName)
            .font(Look.ours(12.5, .semibold))
            .foregroundStyle(Look.ink)
          Text(metadataLine)
            .font(Look.ours(11))
            .foregroundStyle(Look.quiet)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        VStack(alignment: .trailing, spacing: 4) {
          Button("Use with local provider") {
            _ = providers.selectLocalModel(record)
          }
          .controlSize(.small)
          .disabled(!providers.provider.isLocal)
          Button("Remove", role: .destructive) {
            providers.removeLocalModel(record.id)
          }
          .controlSize(.small)
        }
      }
      let recommendation = providers.localModelRecommendation(record)
      Text("Hardware: \(recommendation.summary)")
        .font(Look.ours(11.5, .medium))
        .foregroundStyle(
          recommendation.fit == .insufficient ? Look.amber : Look.ink)
      ForEach(Array(recommendation.notes.enumerated()), id: \.offset) { _, note in
        Text(note)
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 8) {
        TextField("Served model ID (server)", text: $servedID)
          .textFieldStyle(.roundedBorder)
          .font(.system(size: 11.5, design: .monospaced))
          .frame(maxWidth: 230)
        Button("Save ID") { providers.updateLocalModelServedID(record, servedModelID: servedID) }
          .controlSize(.small)
        Toggle(
          "Vision capable",
          isOn: Binding(
            get: { record.capabilities.supportsImageInput },
            set: { providers.setLocalModelVision(record, enabled: $0) }
          )
        )
        .controlSize(.small)
      }
      Text("Windwake does not start a local server. Load this GGUF in your chosen runtime and enter the model ID that runtime serves.")
        .font(Look.ours(10.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.vertical, 4)
    .onAppear {
      servedID = record.servedModelID ?? record.descriptorModelID
    }
    .onChange(of: record.id) {
      servedID = record.servedModelID ?? record.descriptorModelID
    }
  }

  private var metadataLine: String {
    var parts: [String] = []
    parts.append(record.fileName)
    if let architecture = record.metadata.architecture { parts.append(architecture) }
    if let quantization = record.metadata.quantization { parts.append(quantization) }
    parts.append(record.sizeLabel)
    if let context = record.metadata.contextLength { parts.append("\(context) ctx") }
    if record.metadata.visionExplicit { parts.append("vision metadata") }
    return parts.joined(separator: " · ")
  }
}

/// Drop-in collection of provider sections for SettingsPages.swift's AI tab.
struct ProviderAIExtrasView: View {
  @Bindable var providers: ProviderController

  var body: some View {
    ProviderAccountSetupView(providers: providers)
    ProviderEgressRoutingView(providers: providers)
    ProviderBudgetView(providers: providers)
    ProviderFallbackView(providers: providers)
    ProviderLocalModelsView(providers: providers)
  }
}
