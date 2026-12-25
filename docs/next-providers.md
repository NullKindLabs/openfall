# Next provider & local reasoning roadmap — integration guide

This workstream adds local and cloud reasoning providers, explicit egress policy, model routing,
budget ledgers, authorized fallback, vision request builders, saved accounts, and user GGUF model
management/hardware recommendations. It intentionally touches only provider-owned files; the
shared files below are left for the integrator.

> Status note: some integrator edits described below are already present in the shared checkout
> (`SettingsPages.swift`, `Panel.swift`, `AppModel.swift`, `HomeWindow.swift`, and
> `Tests/OpenfallCoreTests/main.swift` reference these provider APIs/types). Treat the snippets as
> the exact contract to verify when merging; do not duplicate sections or routes.

## Owned files

Core (`Sources/OpenfallCore`):

- `Providers.swift`, `HTTPTransport.swift`, `ResponsesClient.swift` — extended existing provider code
- `ProviderEndpoints.swift` — endpoint resolution, trusted/local/custom endpoint policy, catalog request builder
- `ProviderCapabilities.swift` — conservative curated capability hints + no-guess defaults
- `ProviderClients.swift` — OpenAI-compatible Chat Completions, Anthropic Messages, Gemini generateContent clients and parsers
- `ProviderVision.swift` — new-provider multimodal request builders and client (gated by `AuthorizedVisualFrame`)
- `ProviderBudgets.swift` — `ModelPricing`, `ProviderTokenUsage`, `ProviderBudgetPolicy`, `ProviderBudgetLedger`
- `ProviderRouting.swift` — `ProviderEgressMode`, `ProviderCloudPermission`, `ProviderModelRoutes`, authorized fallback gate, `ProviderRouter`
- `LocalModels.swift` — bounded GGUF metadata parser, local model store, download URL/file policy, download manager
- `LocalHardware.swift` — hardware profile detector and GGUF memory/quantization recommendations
- `SHA256Streaming.swift` — streaming SHA-256 for download verification

App (`Sources/Openfall`):

- `ProviderController.swift`, `ProviderStorage.swift`, `ModelPickerView.swift`
- `ProviderSettingsView.swift` — `ProviderAccountFields`, `ProviderAccountSetupView`, `ProviderAccountInlineView`,
  `ProviderEgressRoutingView`, `ProviderBudgetView`, `ProviderFallbackView`, `ProviderLocalModelsView`, `ProviderAIExtrasView`
- `LocalModelDownloader.swift` — explicit user-initiated URLSession GGUF downloader

Tests:

- `Tests/OpenfallCoreTests/ProviderRoadmapTests.swift`
- `Tests/OpenfallCoreTests/LocalModelTests.swift`

No `Package.swift` change is needed (new files are auto-discovered).

## Features added

Providers: `OpenCode Go`, `OpenCode Console`, `ChatGPT` (SIWC), `OpenAI API`, `Anthropic`, `Gemini`,
`OpenRouter`, `Groq`, `Mistral`, `DeepSeek`, `Custom endpoint`, `Ollama`, `LM Studio`, `llama.cpp`,
`MLX`, `Local OpenAI-compatible`.

- **Local-only no egress:** local providers accept only `http(s)://127.0.0.1`, `localhost`, `[::1]`.
  `ProviderEgressMode.localOnly` blocks cloud inference, cloud catalog discovery, connection tests,
  and cloud fallback.
- **Hybrid with permission:** local targets run freely; cloud targets require an explicit
  `ProviderCloudPermission` (`.task(UUID)`, `.session`, or persisted `.persistent`). Cloud catalog
  discovery is also gated in hybrid mode (use session/persistent permission before refreshing).
- **Cloud:** existing OpenCode/Cloud/ChatGPT behavior is preserved. `openAI` uses Responses API with
  API key; `anthropic`/`gemini` use native wire formats; the rest use OpenAI-compatible Chat Completions.
- **Dynamic discovery:** account/endpoint-aware catalog requests with per-provider auth headers:
  Bearer for OpenAI-compatible/OpenCode, `x-api-key` + `anthropic-version` for Anthropic,
  `x-goog-api-key` for Gemini. Local/custom servers send Bearer only if a key is configured.
- **Saved accounts:** non-secret `ProviderAccountRef`s (including optional loopback/custom `endpoint`)
  are persisted in `ProviderPreferences.savedAccounts`; API keys are stored in Keychain service
  `app.openfall.desktop.providers` keyed by non-secret `profileKey`. Existing OpenCode Keychain
  (`app.openfall.desktop` / `OpenCode key`) and ChatGPT SIWC Keychain (`app.openfall.desktop.chatgpt`)
  are unchanged.
- **Routing:** per-task-tag route overrides task-kind route (`general`, `reasoning`, `vision`), then
  active picker selection. `.vision` requires a verified model with explicit image-input capability.
- **Authorized fallback only:** fallback targets from `ProviderFallbackPolicy.authorizedTargets` are
  only used when `isAuthorized == true`; fallback never occurs after dispatch
  (`ProviderFallbackGate.canFallback(policy:after: .afterDispatch) == false`). There is no silent
  provider/model switch on catalog removal or error.
- **Vision:** new providers have native multimodal request builders, still reachable only with an
  `AuthorizedVisualFrame` produced by `VisualUploadGate` (active-task consent preserved). Capabilities
  come from explicit provider metadata, conservative curated hints for known families, or explicit
  user override; unknown names are never guessed.
- **GGUF & hardware:** bounded streaming GGUF metadata/tensor-shape parser (no model weights loaded
  into memory), local library persistence, URL allowlist (`huggingface.co`, `hf.co`, `modelscope.cn`),
  optional explicit custom HTTPS host opt-in, optional SHA-256 and size verification, GGUF magic
  validation, cleanup on failure, and memory/KV-cache/quantization recommendations from
  `ProcessInfo`/architecture only. No shell commands, no server spawning, no automatic download.
- **Budgets:** per-task/day/month token and USD limits, pricing from OpenRouter catalog metadata or
  explicit catalog fields; cost limits fail closed when pricing is unknown unless `allowUnknownCost`.

## Required integrator edits (shared files)

### 1. `Sources/Openfall/SettingsPages.swift` (required compile fix + UI)

Adding `Provider` cases makes `providerSummary` non-exhaustive. Replace it with:

```swift
private var providerSummary: String {
  switch model.providers.provider {
  case .go: "Uses your OpenCode Go plan."
  case .console: "Each request uses paid credits."
  case .chatGPT: "Optional ChatGPT plan usage via browser sign-in."
  case .openAI, .anthropic, .gemini, .openRouter, .groq, .mistral, .deepSeek:
    "API key provider · usage-based billing."
  case .customEndpoint:
    "Custom OpenAI-compatible endpoint."
  case .ollama, .lmStudio, .llamaCpp, .mlx, .localOpenAICompatible:
    "Local loopback model server. No cloud egress unless you switch modes."
  }
}
```

In `ai`, replace the `else { ChatGPTConnectionView(providers: model.providers) }` branch with:

```swift
} else if model.providers.provider == .chatGPT {
  ChatGPTConnectionView(providers: model.providers)
} else {
  ProviderAccountFields(providers: model.providers)
}
```

After the existing `Section("Connection test")`, add these sections inside the `Form`:

```swift
ProviderEgressRoutingView(providers: model.providers)
ProviderBudgetView(providers: model.providers)
ProviderFallbackView(providers: model.providers)
ProviderLocalModelsView(providers: model.providers)
```

Also update the existing `ai` footer conditions if desired; `model.providers.provider.planLabel` is the
generic fallback. The provider picker (`ForEach(Provider.allCases)`) automatically lists all providers.

### 2. `Sources/Openfall/Panel.swift`

The compact settings menu has a non-exhaustive-looking ternary and shows ChatGPT for any non-OpenCode
provider. Replace the description with:

```swift
Text(
  activeProviders.provider.isOpenCode
    ? (activeProviders.provider == .go
      ? "Go is designed for coding workflows. Check your plan’s balance fallback setting."
      : "Console requests use paid credits.")
    : activeProviders.provider == .chatGPT
      ? "Optional ChatGPT plan usage via Sign in with ChatGPT."
      : activeProviders.provider.planLabel
)
```

Replace the account branch:

```swift
if activeProviders.provider.isOpenCode {
  // existing OpenCode SecureField
} else if activeProviders.provider == .chatGPT {
  ChatGPTConnectionView(providers: activeProviders)
} else {
  ProviderAccountInlineView(providers: activeProviders)
}
```

Use routing in `sendToPlanner()` if per-task/vision routes matter:

```swift
guard let requestSelection = activeProviders.selectionSnapshot(for: .reasoning) else {
  showSettings = true
  status = activeProviders.startBlockerMessage() ?? "Choose a provider and model first."
  return
}
// Optional: pass estimatedTokens/estimatedCostUSD here to enforce preflight budget caps.
```

`ProviderController.testConnection()` already routes through `selectionSnapshot()` (defaults to
`.reasoning`).

### 3. `Sources/Openfall/AppModel.swift`

Use the vision route for visual capture consent/selection and the reasoning route for agents:

```swift
capture.currentSelection = { [weak self] in
  self?.providers.selectionSnapshot(for: .vision)
}
```

`bar.startAgent`:

```swift
guard let selection = providers.selectionSnapshot(for: .reasoning) else {
  return providers.startBlockerMessage() ?? "Configure an AI provider and model in Settings → AI."
}
```

`AppModel.Missing.key.detail` can mention local providers:

```swift
"Needed for longer tasks. Add an OpenCode key, configure a cloud API key, or use a local model server. Opening apps and sites works without one."
```

For budget usage and active-task permissions:

- Configure caps through Settings → AI (persisted in `ProviderPreferences.budgetPolicy`).
- Preflight happens in `selectionSnapshot(for:taskID:estimatedTokens:estimatedCostUSD:)`. Pass estimated
  tokens/cost from the caller when known.
- Record actual usage from the agent's usage hook (see `AgentLoop.swift` below) with
  `providers.recordUsage(usage, model: selection.model, taskID: taskID)`.
- For hybrid mode, call `providers.grantCloudPermissionForSession()` from a user action, or
  `providers.grantCloudPermissionOnce(taskID: taskID)` when a task ID is known, or persist
  `providers.cloudPermissionPersistent = true` from the settings UI.

### 4. `Sources/OpenfallCore/AgentLoop.swift` (ProviderBrain usage hook, optional but needed for active-step budgets)

`ProviderInference.completeWithUsage` returns `ProviderInferenceResult` with normalized
`ProviderTokenUsage`. Add an optional usage observer to `ProviderBrain` (default nil keeps call sites
compatible):

```swift
public struct ProviderBrain: VisualAgentBrain {
  public let selection: ModelSelection
  public let sessionID: UUID
  private let credentialProvider: @Sendable () async throws -> ProviderCredential
  private let transport: any HTTPTransport
  private let onUsage: (@Sendable (ProviderTokenUsage) -> Void)?

  public init(
    selection: ModelSelection,
    sessionID: UUID = UUID(),
    transport: any HTTPTransport = Planner.defaultTransport,
    onUsage: (@Sendable (ProviderTokenUsage) -> Void)? = nil,
    credentialProvider: @escaping @Sendable () async throws -> ProviderCredential
  ) {
    // existing assignments...
    self.onUsage = onUsage
  }

  public func reply(system: String, user: String) async throws -> (String, tokens: Int) {
    let credential = try await credentialProvider()
    if let onUsage {
      let result = try await ProviderInference.completeWithUsage(
        system: system, user: user, credential: credential, selection: selection,
        sessionID: sessionID, transport: transport)
      onUsage(result.usage)
      return (result.text, result.tokens)
    }
    return try await ProviderInference.complete(
      system: system, user: user, credential: credential, selection: selection,
      sessionID: sessionID, transport: transport)
  }
  // visual reply can similarly call completeWithUsage? Vision completes via ProviderInference.complete(visualFrame:)
}
```

Pass `onUsage` where `AgentController.start` builds `ProviderBrain`; forward to the main actor:

```swift
let onUsage: @Sendable (ProviderTokenUsage) -> Void = { [weak providers] usage in
  Task { @MainActor in
    providers?.recordUsage(usage, model: selection.model, taskID: taskID)
  }
}
```

If you need strict step-level blocking, check `providers.budgetSnapshot(taskID:)` before each step or
between steps; `ProviderInference.completeWithUsage` records usage after the response because the
exact cost is known only then. `ProviderBudgetLedger.check` supports `estimatedTokens`/`estimatedCostUSD`
for preflight.

Fallback: `ProviderRouter.select` already selects an authorized fallback target before dispatch when
the preferred target is unavailable due to egress/capability/budget/credential gates. If you add retry
logic in `AgentLoop`, gate it with:

```swift
guard ProviderFallbackGate.canFallback(policy: providers.fallbackPolicy, after: .beforeDispatch) else {
  // do not retry after a request may have reached the provider
}
```

Never retry after an uncertain dispatch.

### 5. `Sources/Openfall/HomeWindow.swift`

Use the vision selection for the visual consent sheet:

```swift
VisualConsentSheet(
  capture: model.capture,
  selection: model.capture.pendingConsentSelection
    ?? model.providers.selectionSnapshot(for: .vision)
    ?? model.providers.activeSelection
) { approved, requestID in
  // unchanged
}
```

### 6. `Sources/OpenfallCore/VisualConsent.swift`

No required compile fix (we intentionally kept `ModelTransport` two-valued so its switches remain
exhaustive). `ProviderInference.complete(visualFrame:)` now routes new providers to
`ProviderVisionClient`, which only accepts `AuthorizedVisualFrame` tokens created by
`VisualUploadGate`. Existing active-task/once/provider consent rules, exclusions, sensitive-context
checks, and vision capability checks remain in force.

Optional wording only: for local-only providers the consent sheet still says "remote visual upload".
If you want local-only wording, adjust display strings in `VisualConsent.swift` without weakening the
gate; local vision still requires explicit approval in this workstream.

### 7. `Tests/OpenfallCoreTests/main.swift`

Register the two new offline test suites (no live network, credentials, commands, or downloads):

```swift
try await ProviderRoadmapTests().all()
try await LocalModelTests().all()
```

Recommended update to the final summary line, e.g. append `provider roadmap and local model tests`.

## Useful APIs

```swift
// Selection & routing
let reasoning = providers.selectionSnapshot(for: .reasoning)
let vision = providers.selectionSnapshot(for: .vision)
let perTask = providers.selectionSnapshot(
  for: .reasoning, taskKey: "capture-audit", taskID: taskID,
  estimatedTokens: 2048, estimatedCostUSD: 0.01)

providers.egressMode = .localOnly   // or .hybrid / .cloud
providers.cloudPermissionPersistent = true
providers.grantCloudPermissionForSession()
providers.grantCloudPermissionOnce(taskID: taskID)
providers.revokeCloudPermissions()

providers.assignRoute(.reasoning)            // assigns current picker selection
providers.assignTaskRoute(taskKey: "capture-audit")
providers.clearRoute(.reasoning)
providers.clearTaskRoute("capture-audit")

providers.setFallbackAuthorized(true)
providers.addCurrentSelectionAsAuthorizedFallback()
providers.setAllowCloudFallbackInHybrid(true)
providers.removeAuthorizedFallback(target)

// Budgets
let snapshot = providers.budgetSnapshot(taskID: taskID)
providers.recordUsage(usage, model: selection.model, taskID: taskID)
providers.resetTaskBudgetUsage(taskID)
providers.resetAllBudgetUsage()

// Accounts & local models
providers.apiKeyInput = "…"; providers.saveAPIKey()
providers.endpointInput = "http://127.0.0.1:11434/v1"; providers.saveAccountDetails()
providers.addAccount(); providers.switchAccount(id); providers.removeAccount(id)
providers.importLocalModel(from: url)
providers.downloadLocalModel(
  urlString: "https://huggingface.co/…/resolve/main/model.gguf",
  expectedSHA256: nil, allowsCustomHosts: false)
providers.localModelRecommendation(record)
```

Core API examples:

```swift
// Direct router (used by ProviderController.selectionSnapshot)
let result = ProviderRouter.select(
  activeSelection: active,
  taskKind: .vision,
  taskKey: "capture-audit",
  routes: routes,
  fallbackPolicy: fallbackPolicy,
  egressMode: egressMode,
  cloudPermission: cloudPermission,
  taskID: taskID,
  isAvailable: { selection in hasCredential(selection) },
  budgetAllows: { selection in budgetDenial(selection) }
)

// Detailed completion usage
let completed = try await ProviderInference.completeWithUsage(
  system: system, user: user, credential: credential, selection: selection,
  sessionID: sessionID, preferredReasoning: "low", maxTokens: 4096)

// Budget ledger
let decision = ledger.check(
  policy: policy, pricing: selection.model.pricing,
  estimatedTokens: 2048, taskID: taskID)
ledger.record(usage: completed.usage, pricing: selection.model.pricing, taskID: taskID)

// Local GGUF
let metadata = try GGUFMetadataParser.parse(fileURL: ggufURL)
let record = try LocalModelStore().registerExistingModel(at: ggufURL)
let recommendation = LocalHardwareAdvisor.recommendation(for: record)
```

## Behavior notes & gaps

- Local GGUF files are registered/downloaded and can be selected as model descriptors; Windwake does
  **not** launch or control Ollama/LM Studio/llama.cpp/MLX servers (no arbitrary commands). Start the
  runtime yourself and enter/select its served model ID (GGUF rows include a served-ID field).
- MLX typically serves MLX/safetensors models; its OpenAI-compatible `/v1` server works via the same
  local provider path. The GGUF library is primarily for llama.cpp/Ollama-compatible GGUF artifacts.
- GGUF parsing reads metadata and tensor shapes from the head of the file with a bounded 4 MB budget;
  large tokenizer arrays can mark metadata truncated, in which case later fields may be missing.
- Hardware recommendations use conservative memory fractions and f16 KV-cache assumptions; they are
  estimates, not benchmarks. No `system_profiler` or shell process is invoked.
- Cost budgets need pricing metadata (OpenRouter provides it; other catalogs may not) or
  `allowUnknownCost = true`. Token budgets always work from reported usage.
- Fallback selection is implemented and gated before dispatch; automatic retry after dispatch is
  intentionally absent. Follow `ProviderFallbackGate.canFallback(policy:after: .beforeDispatch)` in any
  retry integration.
- Vision for local/custom models requires explicit metadata or an explicit user attestation; filenames
  are never used to guess capabilities. Local vision still passes through `VisualUploadGate` consent.
- The UI files (`ProviderSettingsView.swift`, `ModelPickerView.swift`) and macOS app target were
  syntax-parsed only in the Linux verification environment; `ProviderController` was typechecked
  against the core module and stubs. Run `swift build --product Openfall` on macOS after applying the
  integrator edits above.
