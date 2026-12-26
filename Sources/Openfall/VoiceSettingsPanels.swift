import SwiftUI
import UniformTypeIdentifiers

/// Voice settings sections composed into `SpeechSettingsSection` (Settings → Voice).
/// Everything here is local: wake aliases, dictionary, microphone choice, and performance knobs
/// persist on this Mac only. No section starts a microphone.
struct VoiceConfigurationSections: View {
  @Bindable var service: LocalSpeechService
  @State private var draftAlias = ""
  @State private var draftSpoken = ""
  @State private var draftReplacement = ""
  @State private var draftIsSnippet = false
  @State private var showingDictionaryImporter = false

  private var preferences: VoicePreferencesStore { VoicePreferencesStore.shared }
  private var wakeAliases: WakeAliasStore { WakeAliasStore.shared }
  private var microphones: MicrophoneCatalog { MicrophoneCatalog.shared }

  var body: some View {
    inputSection
    wakeSection
    microphoneSection
    noiseSection
    dictionarySection
    performanceSection
  }

  private var inputSection: some View {
    Section {
      Picker(
        selection: Binding(
          get: { preferences.inputMode },
          set: { preferences.inputMode = $0 }
        )
      ) {
        ForEach(VoiceInputMode.allCases, id: \.rawValue) { mode in
          Text(mode.displayName).tag(mode.rawValue)
        }
      } label: {
        Text("Voice input")
        Text(preferences.inputMode.detail)
          .fixedSize(horizontal: false, vertical: true)
      }
      Text(
        "The microphone opens only after an explicit press, push-to-talk hold, or when you opt in to hands-free/wake listening. Spoken responses are local and interruptible; the microphone is ignored while Windwake speaks."
      )
      .font(Look.ours(11.5))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)
    } header: {
      Text("Push-to-talk & hands-free")
    } footer: {
      Text("Push-to-talk records only while held. Hands-free ends each phrase after a pause and stops after silence. Neither starts on its own.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }

  private var wakeSection: some View {
    Section {
      if wakeAliases.aliases.isEmpty {
        Text("No custom wake phrases yet. Built-in names: “Hey Windwake” and “Hey Openfall”.")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(wakeAliases.aliases) { alias in
          HStack(spacing: 8) {
            Toggle(
              "",
              isOn: Binding(
                get: { alias.isEnabled },
                set: { wakeAliases.setEnabled(id: alias.id, isEnabled: $0) }
              )
            )
            .labelsHidden()
            .accessibilityLabel(Text("Enable wake phrase \(alias.phrase)"))
            Text(alias.phrase)
              .font(Look.ours(12.5, .medium))
              .foregroundStyle(Look.ink)
            Spacer(minLength: 8)
            Button("Remove", role: .destructive) {
              wakeAliases.remove(id: alias.id)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove wake phrase \(alias.phrase)")
          }
        }
      }
      HStack(spacing: 8) {
        TextField("Add a wake phrase, e.g. Hey Jarvis", text: $draftAlias)
          .textFieldStyle(.roundedBorder)
          .onSubmit { addAlias() }
        Button("Add") { addAlias() }
          .disabled(draftAlias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      if let notice = wakeAliases.notice {
        Text(notice)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("Custom wake phrases")
    } footer: {
      Text("Up to 8 local aliases. Matching checks these first, with an optional “hey/hi/okay” greeting, then falls back to Windwake/Openfall. Matched audio is still transcribed locally; nothing is uploaded.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }

  private func addAlias() {
    if wakeAliases.add(draftAlias) {
      draftAlias = ""
    }
  }

  private var microphoneSection: some View {
    Section {
      Picker(
        selection: Binding(
          get: { microphones.selectedID },
          set: { microphones.select($0) }
        )
      ) {
        Text("System default").tag(String?.none)
        ForEach(microphones.devices) { device in
          Text(device.isDefault ? "\(device.name) (Default)" : device.name)
            .tag(Optional(device.id))
        }
      } label: {
        Text("Microphone")
        Text("Used for push-to-talk and hands-free capture.")
      }
      HStack {
        Text("Selected: \(microphones.selectedDeviceName)")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
        Spacer()
        Button("Refresh") { microphones.refresh() }
      }
      if let error = microphones.lastError {
        Text(error)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("Microphone")
    } footer: {
      Text("Windwake never opens the microphone from this screen. The selected input is applied when you start a voice capture.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
    .task {
      await MainActor.run {
        MicrophoneCatalog.shared.refresh()
      }
    }
  }

  private var noiseSection: some View {
    Section {
      Picker(
        selection: Binding(
          get: { service.performance.sensitivity },
          set: { service.setSensitivity($0) }
        )
      ) {
        ForEach(SpeechSensitivity.allCases, id: \.rawValue) { sensitivity in
          Text(sensitivity.displayName).tag(sensitivity.rawValue)
        }
      } label: {
        Text("Noise handling")
        Text(service.performance.sensitivity.detail)
          .fixedSize(horizontal: false, vertical: true)
      }
      Toggle(
        isOn: Binding(
          get: { service.performance.boostsQuietSpeech },
          set: { service.setBoostsQuietSpeech($0) }
        )
      ) {
        Text("Boost quiet speech")
        Text("Lifts softly spoken phrases before local transcription without amplifying silence.")
      }
      Toggle(
        isOn: Binding(
          get: { service.performance.partialTranscriptionEnabled },
          set: { service.setPartialTranscriptionEnabled($0) }
        )
      ) {
        Text("Show partial transcription while speaking")
        Text("Provisional words are display-only. They are never run as commands or inserted into fields.")
      }
    } header: {
      Text("Noise & quiet speech")
    } footer: {
      Text("Partial transcription re-runs the local Afterquill worker on a rolling window while you speak. It is paused automatically by Battery saver on battery or Low Power Mode.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
  }

  private var dictionarySection: some View {
    Section {
      if service.personalDictionary.entries.isEmpty {
        Text("No personal corrections or snippets yet.")
          .font(Look.ours(12))
          .foregroundStyle(Look.quiet)
      } else {
        ForEach(service.personalDictionary.entries) { entry in
          HStack(alignment: .top, spacing: 8) {
            Toggle(
              "",
              isOn: Binding(
                get: { entry.isEnabled },
                set: { service.setDictionaryEntryEnabled(id: entry.id, isEnabled: $0) }
              )
            )
            .labelsHidden()
            .accessibilityLabel(Text("Enable correction \(entry.spoken)"))
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(entry.spoken)
                  .font(Look.ours(12.5, .medium))
                  .foregroundStyle(Look.ink)
                if entry.isSnippet {
                  Text("Snippet")
                    .font(Look.ours(10.5, .medium))
                    .foregroundStyle(Look.falls)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Look.falls.opacity(0.14), in: Capsule())
                }
              }
              Text(entry.replacement)
                .font(Look.ours(11.5))
                .foregroundStyle(Look.quiet)
                .lineLimit(2)
            }
            Spacer(minLength: 8)
            Button("Remove", role: .destructive) {
              service.removeDictionaryEntry(id: entry.id)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove dictionary entry \(entry.spoken)")
          }
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        TextField("Spoken phrase (e.g. my email or project codename)", text: $draftSpoken)
          .textFieldStyle(.roundedBorder)
        TextField("Replacement text or snippet", text: $draftReplacement, axis: .vertical)
          .textFieldStyle(.roundedBorder)
          .lineLimit(1...3)
        HStack {
          Toggle("Snippet", isOn: $draftIsSnippet)
          Spacer()
          Button("Import JSON…") { showingDictionaryImporter = true }
            .buttonStyle(.borderless)
          Button("Add") { addDictionaryEntry() }
            .disabled(draftSpoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      if let notice = service.dictionaryNotice {
        Text(notice)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.amber)
          .fixedSize(horizontal: false, vertical: true)
      }
    } header: {
      Text("Personal dictionary & snippets")
    } footer: {
      Text("Matched only on finished transcripts on this Mac, whole-word and longest phrase first. Snippets expand once (never recursively). Provisional, uncertain, and sensitive-field text is never changed or inserted.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
    .fileImporter(
      isPresented: $showingDictionaryImporter,
      allowedContentTypes: [.json]
    ) { result in
      switch result {
      case .success(let url):
        Task { @MainActor in
          let needsAccess = url.startAccessingSecurityScopedResource()
          defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
          if let data = try? Data(contentsOf: url) {
            _ = service.importDictionary(from: data)
          }
        }
      case .failure:
        break
      }
    }
  }

  private func addDictionaryEntry() {
    if service.addDictionaryEntry(
      spoken: draftSpoken, replacement: draftReplacement, isSnippet: draftIsSnippet)
    {
      draftSpoken = ""
      draftReplacement = ""
      draftIsSnippet = false
    }
  }

  private var performanceSection: some View {
    Section {
      Toggle(
        isOn: Binding(
          get: { service.performance.warmHelperEnabled },
          set: { service.setWarmHelperEnabled($0) }
        )
      ) {
        Text("Warm local speech helper")
        Text("Preloads the local runtime while idle so the first phrase is faster.")
      }
      Toggle(
        isOn: Binding(
          get: { service.performance.batterySaverEnabled },
          set: { service.setBatterySaverEnabled($0) }
        )
      ) {
        Text("Battery saver")
        Text("Turns off partial transcription on battery, Low Power Mode, or thermal pressure, and skips warm-up.")
      }
      Toggle(
        isOn: Binding(
          get: { service.performance.allowWarmHelperOnBattery },
          set: { service.setAllowWarmHelperOnBattery($0) }
        )
      ) {
        Text("Allow warm-up on battery")
        Text("Only applies while Battery saver is on.")
      }
      .disabled(!service.performance.batterySaverEnabled)
      LabeledContent("Performance status") {
        Text(service.performanceSummary)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .multilineTextAlignment(.trailing)
      }
      LabeledContent("Local runtime") {
        Text(
          service.warmHelperAvailable
            ? (service.isWarmHelperRunning ? "Warm" : service.isWarming ? "Warming…" : "Available")
            : "Warm helper binary missing (typing and models still work)"
        )
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
      }
      if let warm = service.lastWarmupSummary {
        Text(warm)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
      LabeledContent("Latency") {
        Text(service.latencySummary.label)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
      HStack {
        Text(
          "This Mac: \(service.isLowPowerMode ? "Low Power Mode" : "Normal power") · \(service.isOnBattery ? "Battery" : "Power adapter") · Thermal \(service.thermalPressure.rawValue)"
        )
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        Spacer()
        Button("Reset stats") { service.resetLatencyStats() }
          .buttonStyle(.borderless)
        Button("Refresh") { service.refreshPowerState() }
          .buttonStyle(.borderless)
      }
    } header: {
      Text("Performance, warm helper & battery")
    } footer: {
      Text("Latency samples stay in memory only. Audio, transcripts, and dictionary entries stay on this Mac with Afterquill; nothing here is uploaded.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
    }
    .task {
      await MainActor.run {
        service.refreshPowerState()
      }
    }
  }
}
