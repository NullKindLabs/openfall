import OpenfallCore
import SwiftUI

/// Searchable provider model picker shared by Settings, Step-by-step Panel, and future bar surfaces.
struct ModelPickerView: View {
  @Bindable var providers: ProviderController
  var isTaskRunning = false
  var onSelected: (() -> Void)?

  @State private var query = ""
  @State private var showCustomEntry = false
  @State private var customError: String?

  private var filteredModels: [ModelDescriptor] {
    providers.displayedModels.filter { $0.matches(search: query) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      header
      if let missingID = providers.missingPreviousModelID {
        missingModelBanner(missingID)
      }
      if let error = providers.catalogError {
        catalogErrorBanner(error)
      }
      if isTaskRunning {
        Text("Model changes apply to the next task. The running task keeps its captured model.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
      searchBar
      modelList
      customEntrySection
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var header: some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(providers.activeAccount.displayLabel)
          .font(Look.ours(12.5, .semibold))
          .foregroundStyle(Look.ink)
          .lineLimit(1)
        HStack(spacing: 6) {
          Text(providers.activeAccount.planLabel ?? providers.provider.planLabel)
          if let catalog = providers.catalog {
            Text("·")
            Text(catalog.fetchedAt, style: .relative)
              + Text(" ago")
            if providers.isCatalogStale {
              Text("· Stale")
                .foregroundStyle(Look.amber)
            }
          }
        }
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
        .lineLimit(1)
      }
      Spacer(minLength: 8)
      Button {
        providers.refreshCatalog(force: true)
      } label: {
        if providers.isLoadingCatalog {
          ProgressView().controlSize(.small)
        } else {
          Label("Refresh", systemImage: "arrow.clockwise")
            .font(Look.ours(11.5, .medium))
        }
      }
      .buttonStyle(WordButton())
      .disabled(providers.isLoadingCatalog || (providers.provider == .chatGPT && providers.activeChatGPTProfile == nil))
      .accessibilityLabel("Refresh model catalog")
    }
  }

  private func missingModelBanner(_ missingID: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .top, spacing: 6) {
        Image(systemName: "exclamationmark.triangle")
          .font(Look.ours(11.5, .semibold))
          .foregroundStyle(Look.amber)
        Text("Previously selected model “\(missingID)” is missing from the catalog. Choose another model or keep it as an unverified custom ID.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.ink)
          .fixedSize(horizontal: false, vertical: true)
      }
      Button("Keep “\(missingID)” as custom ID") {
        providers.keepMissingModelAsCustom()
        onSelected?()
      }
      .buttonStyle(WordButton())
    }
    .padding(9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
  }

  private func catalogErrorBanner(_ error: CatalogError) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: "wifi.exclamationmark")
        .font(Look.ours(11.5, .semibold))
        .foregroundStyle(Look.amber)
      Text(error.localizedDescription)
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.fill, in: RoundedRectangle(cornerRadius: 8))
  }

  private var searchBar: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(Look.ours(11))
        .foregroundStyle(Look.quiet)
      TextField("Search by label or model ID", text: $query)
        .textFieldStyle(.plain)
        .font(Look.ours(12.5))
        .accessibilityLabel("Search models")
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(Look.ours(11))
            .foregroundStyle(Look.quiet)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear search")
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .background(Look.fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.8)
    }
  }

  @ViewBuilder private var modelList: some View {
    if providers.provider == .chatGPT && providers.activeChatGPTProfile == nil {
      Text("Connect ChatGPT to load available models.")
        .font(Look.ours(12))
        .foregroundStyle(Look.quiet)
        .padding(.vertical, 6)
    } else if filteredModels.isEmpty {
      Text(
        providers.isLoadingCatalog
          ? "Loading models…"
          : query.isEmpty
            ? "No compatible models loaded. Refresh or enter a custom model ID below."
            : "No models match “\(query)”."
      )
      .font(Look.ours(12))
      .foregroundStyle(Look.quiet)
      .padding(.vertical, 6)
    } else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(filteredModels) { model in
            modelRow(model)
          }
        }
      }
      .frame(maxHeight: 200)
      .scrollBounceBehavior(.basedOnSize)
    }
  }

  private func modelRow(_ model: ModelDescriptor) -> some View {
    let isSelected = providers.selectedModel?.id == model.id && providers.missingPreviousModelID == nil
    return Button {
      providers.selectModel(model)
      onSelected?()
    } label: {
      HStack(spacing: 8) {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .font(Look.ours(12, .semibold))
          .foregroundStyle(isSelected ? Look.falls : Look.quiet)
        VStack(alignment: .leading, spacing: 1) {
          Text(model.displayName)
            .font(Look.ours(12.5, isSelected ? .semibold : .regular))
            .foregroundStyle(Look.ink)
            .lineLimit(1)
          if model.displayName != model.id {
            Text(model.id)
              .font(Look.mono(10.5, .regular))
              .foregroundStyle(Look.quiet)
              .lineLimit(1)
          }
        }
        Spacer(minLength: 6)
        if !model.isVerified {
          Text("Unverified")
            .font(Look.ours(10, .medium))
            .foregroundStyle(Look.amber)
        } else {
          if model.capabilities.supportsImageInput {
            Text("Vision")
              .font(Look.ours(10, .medium))
              .foregroundStyle(Look.falls)
          }
          if model.capabilities.supportsReasoning {
            Text("Reasoning")
              .font(Look.ours(10, .medium))
              .foregroundStyle(Look.quiet)
          }
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(
        isSelected ? Look.falls.opacity(0.12) : Color.clear,
        in: RoundedRectangle(cornerRadius: 7)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(model.displayName), ID \(model.id)")
    .accessibilityValue(isSelected ? "Selected" : model.isVerified ? "Catalog model" : "Unverified")
  }

  private var customEntrySection: some View {
    DisclosureGroup("Advanced: custom model ID", isExpanded: $showCustomEntry) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          TextField("Exact provider model ID", text: $providers.customModelInput)
            .textFieldStyle(.roundedBorder)
            .font(Look.mono(12, .regular))
            .onSubmit { applyCustom() }
            .accessibilityLabel("Custom model ID")
          Button("Use ID") { applyCustom() }
            .buttonStyle(WordButton())
            .disabled(providers.customModelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        Text("Sent verbatim. Optional reasoning parameters are omitted until verified in a catalog.")
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
        if let customError {
          Text(customError)
            .font(Look.ours(11))
            .foregroundStyle(Look.amber)
        }
        if let selected = providers.selectedModel, !selected.isCustom {
          Divider().padding(.vertical, 2)
          Text("Capabilities for \(selected.displayName)")
            .font(Look.ours(11.5, .semibold))
            .foregroundStyle(Look.ink)
          Toggle(
            "Vision-capable model",
            isOn: Binding(
              get: { selected.capabilities.supportsImageInput },
              set: { enabled in
                providers.setSelectedModelCapabilityOverride(
                  supportsVision: enabled,
                  supportsReasoning: selected.capabilities.supportsReasoning)
              }
            )
          )
          .font(Look.ours(11.5))
          Toggle(
            "Reasoning model",
            isOn: Binding(
              get: { selected.capabilities.supportsReasoning },
              set: { enabled in
                providers.setSelectedModelCapabilityOverride(
                  supportsVision: selected.capabilities.supportsImageInput,
                  supportsReasoning: enabled)
              }
            )
          )
          .font(Look.ours(11.5))
          Button("Reset capabilities") {
            providers.clearSelectedModelCapabilityOverride()
          }
          .buttonStyle(WordButton())
          .disabled(selected.isCustom)
          Text(
            "Overrides are explicit user attestations, kept locally. Captured images still require active-task visual consent and a verified model."
          )
          .font(Look.ours(11))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(.top, 6)
    }
    .font(Look.ours(11.5, .medium))
    .foregroundStyle(Look.quiet)
    .onAppear {
      if providers.selectedModel?.isCustom == true, let id = providers.selectedModel?.id {
        providers.customModelInput = id
        showCustomEntry = true
      }
    }
  }

  private func applyCustom() {
    customError = providers.selectCustomModel(providers.customModelInput)
    if customError == nil { onSelected?() }
  }
}

/// Compact model selector button with a searchable popover for bars, headers, and panels.
struct ModelPickerPopoverButton: View {
  @Bindable var providers: ProviderController
  var isTaskRunning = false
  @State private var isPresented = false

  var body: some View {
    Button {
      isPresented.toggle()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: providers.selectedModel?.isCustom == true ? "exclamationmark.circle" : "sparkle")
          .font(Look.ours(10.5, .semibold))
          .foregroundStyle(providers.missingPreviousModelID != nil || providers.selectedModel?.isCustom == true ? Look.amber : Look.falls)
        Text(providers.selectedModel?.displayName ?? providers.missingPreviousModelID ?? "Choose model")
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.ink)
          .lineLimit(1)
          .truncationMode(.tail)
        Image(systemName: "chevron.down")
          .font(Look.ours(8.5, .bold))
          .foregroundStyle(Look.quiet)
      }
      .padding(.horizontal, 8)
      .frame(height: 24)
      .background(Look.fill, in: RoundedRectangle(cornerRadius: 7))
      .contentShape(RoundedRectangle(cornerRadius: 7))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("AI model")
    .accessibilityValue(providers.activeSourceLabel)
    .help(providers.activeSourceLabel)
    .popover(isPresented: $isPresented) {
      ModelPickerView(providers: providers, isTaskRunning: isTaskRunning) {
        isPresented = false
      }
      .padding(14)
      .frame(width: 380)
    }
  }
}
