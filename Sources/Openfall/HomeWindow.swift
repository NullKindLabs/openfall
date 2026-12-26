import OpenfallCore
import SwiftUI

/// Windwake · Airflow (A) main window.
/// Centers the voice-reactive Airflow ribbon, request input, and active task controls;
/// keeps setup, examples, and session-only history in a calm secondary drawer.
struct HomeWindow: View {
  @Bindable var model: AppModel
  @Environment(\.openSettings) private var openSettings
  @FocusState private var isTyping: Bool
  @State private var showsDrawer = true
  @State private var showsWorkspace = false
  @State private var showsPrivacyCenter = false
  @State private var showsMemory = false
  @State private var showsControl = false
  @State private var showsAutomation = false
  @State private var showsWatchLearn = false
  @State private var showsFileTransfer = false
  @State private var appearance = AppearanceStore.shared
  @State private var settingsToken = UUID()
  @AppStorage("windwakeRemoteDataNoticeAck") private var remoteNoticeAccepted = false

  private var bar: QuickBar { model.bar }
  private var task: AgentLoop { model.agent.loop }
  private var phase: TaskPhase { TaskPhase.from(bar: bar, loop: task) }
  private var showsActiveCard: Bool { task.state != .idle }

  /// Never falls back to a cloud selection disallowed by the current egress mode.
  private var visualConsentSelection: ModelSelection? {
    if let pending = model.capture.pendingConsentSelection {
      if model.providers.egressMode == .localOnly,
        !ProviderEndpointResolver.isLocalSelection(pending)
      {
        return nil
      }
      if model.providers.egressMode == .hybrid,
        !ProviderEndpointResolver.isLocalSelection(pending),
        model.providers.cloudPermission == .none
      {
        return nil
      }
      return pending
    }
    if let routed = model.providers.selectionSnapshot(for: .vision) { return routed }
    guard let active = model.providers.activeSelection else { return nil }
    if ProviderEndpointResolver.isLocalSelection(active) { return active }
    switch model.providers.egressMode {
    case .localOnly: return nil
    case .hybrid:
      return model.providers.cloudPermission == .none ? nil : active
    case .cloud: return active
    }
  }

  var body: some View {
    GeometryReader { proxy in
      let isNarrow = proxy.size.width < 540
      let isCompactHeader = proxy.size.width < 660
      let isShort = proxy.size.height < 480

      VStack(alignment: .leading, spacing: 0) {
        header(isNarrow: isNarrow, isCompactHeader: isCompactHeader)
          .padding(.leading, 72)
          .padding(.trailing, isNarrow ? 14 : 20)
          .padding(.top, 12)
          .padding(.bottom, 10)

        if model.capture.status.showsPill {
          HStack {
            CaptureStatusPill(capture: model.capture)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, isNarrow ? 14 : 22)
          .padding(.bottom, 6)
        }

        heroStage(isNarrow: isNarrow, isShort: isShort)

        Rectangle().fill(Look.line).frame(height: 1)

        if showsDrawer {
          secondaryDrawer(isNarrow: isNarrow)
            .transition(.opacity)
        }

        footer(isNarrow: isNarrow)
          .padding(.horizontal, isNarrow ? 14 : 22)
          .padding(.vertical, 10)
          .background(Look.fill.opacity(0.42))
          .overlay(alignment: .top) { Rectangle().fill(Look.line).frame(height: 1) }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
    .ignoresSafeArea()
    .frame(minWidth: 480, minHeight: 420)
    .background { AirflowBackdrop() }
    .containerBackground(Look.ground, for: .window)
    .tint(Look.falls)
    .onAppear {
      bar.isHomeShown = true
      AppDelegate.keepWindow()
      model.prepareVoiceIfNeeded()
      model.refreshWorkspaceState()
      let open = openSettings
      model.setOpenSettingsHandler(id: settingsToken) { open() }
    }
    .onDisappear {
      model.setOpenSettingsHandler(id: settingsToken, nil)
      bar.isHomeShown = false
      bar.leaveWindow()
    }
    .onChange(of: bar.isDocked) { if bar.isDocked { isTyping = true } }
    .onChange(of: model.missing.count) { _, count in
      if count > 0 { showsDrawer = true }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
      guard note.object as? NSWindow === AppDelegate.window, bar.isDocked else { return }
      bar.leaveWindow()
    }
    .sheet(
      isPresented: Binding(
        get: { model.capture.showsReplaySheet },
        set: { model.capture.showsReplaySheet = $0 }
      )
    ) {
      ScreenReplayView(capture: model.capture)
    }
    .sheet(
      isPresented: Binding(
        get: { model.capture.showsConsentSheet && model.capture.pendingPreviewFrame != nil },
        set: { presented in
          if !presented && model.capture.showsConsentSheet {
            let requestID = model.capture.pendingConsentRequestID
            model.capture.dismissPendingPreview()
            if let requestID {
              task.resolveVisualConsent(id: requestID, approved: false)
            }
          }
        }
      )
    ) {
      VisualConsentSheet(
        capture: model.capture,
        selection: visualConsentSelection
      ) { approved, requestID in
        if let requestID {
          task.resolveVisualConsent(id: requestID, approved: approved)
        }
      }
    }
    .sheet(
      isPresented: $showsWorkspace,
      onDismiss: { model.refreshWorkspaceState() }
    ) {
      WorkspaceDashboardView(
        workspace: model.workspace, privacy: model.privacy,
        memory: model.memory, capture: model.capture)
    }
    .sheet(isPresented: $showsPrivacyCenter) {
      PrivacyCenterView(
        privacy: model.privacy, capture: model.capture, workspace: model.workspace,
        showsHeader: true)
        .frame(minWidth: 660, idealWidth: 740, minHeight: 540, idealHeight: 640)
    }
    .sheet(isPresented: $showsMemory) {
      MemorySettingsView(memory: model.memory, privacy: model.privacy, showsHeader: true)
        .frame(minWidth: 600, idealWidth: 680, minHeight: 480, idealHeight: 580)
    }
    .sheet(
      isPresented: $showsAutomation,
      onDismiss: { model.refreshWorkspaceState() }
    ) {
      WorkflowAutomationView(controller: model.automation)
        .frame(minWidth: 740, idealWidth: 920, minHeight: 560, idealHeight: 660)
    }
    .sheet(
      isPresented: $showsWatchLearn,
      onDismiss: { model.refreshWorkspaceState() }
    ) {
      WorkflowRecorderView { workflow in
        model.automation.saveWorkflow(workflow)
      }
    }
    .sheet(isPresented: $showsFileTransfer) {
      FileDropView(agent: model.agent, privacy: model.privacy)
    }
  }

  // MARK: Header

  private func header(isNarrow: Bool, isCompactHeader: Bool) -> some View {
    HStack(spacing: isNarrow ? 6 : 8) {
      HStack(spacing: 8) {
        WindwakeIcon(size: 24)
        if !isNarrow {
          Text("Windwake")
            .font(Look.ours(14.5, .semibold))
            .foregroundStyle(Look.ink)
            .tracking(-0.3)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Windwake")

      Spacer(minLength: 4)

      StateBadge(phase: phase, micLevel: bar.mic.level, showsSource: !isCompactHeader)

      if isCompactHeader {
        Menu {
          Button {
            model.refreshWorkspaceState()
            showsWorkspace = true
          } label: {
            Label("Workspace dashboard", systemImage: "square.grid.2x2")
          }
          Button {
            model.privacy.refreshIndicator(
              captureStatus: model.capture.status, isListening: bar.isAnswering)
            showsPrivacyCenter = true
          } label: {
            Label("Privacy center · \(model.privacy.indicator.title)", systemImage: model.privacy.indicator.symbol)
          }
          Button {
            showsMemory = true
          } label: {
            Label("Local memory", systemImage: "brain")
          }
          Button {
            showsControl = true
          } label: {
            Label("Desktop control", systemImage: model.agent.loop.isPaused ? "play.circle" : "cursorarrow.rays")
          }
          Button {
            model.refreshWorkspaceState()
            showsAutomation = true
          } label: {
            Label("Automations", systemImage: "square.stack.3d.up")
          }
        } label: {
          Image(systemName: "ellipsis")
            .font(Look.ours(11.5, .semibold))
            .foregroundStyle(Look.quiet)
            .frame(width: 28, height: 28)
            .background(Look.fill, in: Circle())
            .overlay { Circle().strokeBorder(Look.line.opacity(0.75), lineWidth: 0.75) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("More Windwake views")
        .help("Workspace, Privacy, Memory, Control, and Automations")
        .popover(isPresented: $showsControl, arrowEdge: .bottom) {
          ControlCenterView(agent: model.agent)
            .frame(width: 360)
            .padding(4)
        }
      } else {
        Button {
          model.refreshWorkspaceState()
          showsWorkspace = true
        } label: {
          Image(systemName: "square.grid.2x2")
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Workspace dashboard")
        .accessibilityHint("Shows tasks, approvals, queue, history, media, and diagnostics.")
        .help("Workspace")

        Button {
          model.privacy.refreshIndicator(
            captureStatus: model.capture.status, isListening: bar.isAnswering)
          showsPrivacyCenter = true
        } label: {
          Image(systemName: model.privacy.indicator.symbol)
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Privacy center")
        .accessibilityValue(model.privacy.indicator.title)
        .help("Privacy center · \(model.privacy.indicator.title)")

        Button {
          showsMemory = true
        } label: {
          Image(systemName: "brain")
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Local memory")
        .accessibilityHint("Optional opt-in local memory entries and settings.")
        .help("Local memory")

        Button {
          showsControl.toggle()
        } label: {
          Image(systemName: model.agent.loop.isPaused ? "play.circle" : "cursorarrow.rays")
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Desktop control")
        .accessibilityValue(model.agent.controlStatus.badgeText)
        .accessibilityHint("Pause, steer, take over the mouse, show numbers or a grid.")
        .help("Desktop control")
        .popover(isPresented: $showsControl, arrowEdge: .bottom) {
          ControlCenterView(agent: model.agent)
            .frame(width: 360)
            .padding(4)
        }

        Button {
          model.refreshWorkspaceState()
          showsAutomation = true
        } label: {
          Image(systemName: "square.stack.3d.up")
        }
        .buttonStyle(SymbolButton())
        .accessibilityLabel("Automations")
        .accessibilityHint("Workflows, quicklinks, queue, notifications, and Watch & Learn.")
        .help("Automations")
      }

      Button {
        appearance.cycle()
      } label: {
        Image(systemName: appearance.current.symbol)
      }
      .buttonStyle(SymbolButton())
      .accessibilityLabel("Appearance: \(appearance.current.title)")
      .accessibilityHint("Switches between Dark, Light, and System appearance.")
      .help("Appearance: \(appearance.current.title) (click to switch)")

      Button {
        withAnimation(.easeOut(duration: 0.16)) { showsDrawer.toggle() }
      } label: {
        Image(systemName: showsDrawer ? "rectangle.bottomhalf.inset.filled" : "rectangle.bottomhalf.filled")
      }
      .buttonStyle(SymbolButton())
      .accessibilityLabel(showsDrawer ? "Hide setup and history" : "Show setup and history")
      .help(showsDrawer ? "Hide setup and history" : "Show setup and history")

      Button {
        openSettings()
      } label: {
        Image(systemName: "gearshape")
      }
      .buttonStyle(SymbolButton())
      .accessibilityLabel("Settings")
      .help("Settings (⌘,)")
    }
  }

  // MARK: Airflow Hero Stage

  private func heroStage(isNarrow: Bool, isShort: Bool) -> some View {
    VStack(spacing: 0) {
      if showsActiveCard {
        AgentCard(
          loop: task,
          isCard: false,
          isListening: { bar.isAnswering },
          observationStatus: { model.agent.observationStatus },
          onRetry: {
            let goal = task.goal
            if !goal.isEmpty { model.runAgain(goal) }
          },
          onReviewVisualConsent: {
            if model.capture.pendingPreviewFrame != nil {
              model.capture.showsConsentSheet = true
            }
          }
        )
        .padding(.horizontal, isNarrow ? 18 : 30)
        .padding(.top, isShort ? 10 : 18)
        .padding(.bottom, isShort ? 14 : 22)
        .frame(maxWidth: 660)
      } else {
        Group {
          if phase.showsProgressLine {
            let grace: Duration? = {
              if case .preparing(let g) = phase { return g }
              return nil
            }()
            AirflowProgressLine(grace: grace, height: 3)
              .padding(.horizontal, isNarrow ? 28 : 56)
              .padding(.vertical, isShort ? 18 : 32)
          } else {
            AirflowRibbon(
              isLive: phase.isMicLive,
              level: bar.mic.level,
              height: isShort ? 64 : 104,
              compact: isShort)
          }
        }

        VStack(spacing: isShort ? 8 : 11) {
          TextField(
            "",
            text: Binding(
              get: { bar.isOpen ? bar.text : "" },
              set: { value in
                if !bar.isOpen {
                  guard !value.isEmpty else { return }
                  bar.open(docked: true, listens: false)
                }
                bar.typed(value)
              }),
            prompt: Text("What should I do?").foregroundStyle(Look.quiet.opacity(0.85))
          )
          .textFieldStyle(.plain)
          .font(Look.yours(isNarrow || isShort ? 22 : 27))
          .multilineTextAlignment(.center)
          .foregroundStyle(Look.ink)
          .focused($isTyping)
          .onSubmit { bar.submit() }
          .onExitCommand { bar.escape() }
          .accessibilityLabel("Request")
          .padding(.horizontal, 12)
          .frame(maxWidth: 540)

          Text(hintText)
            .font(Look.ours(12.5))
            .foregroundStyle(Look.quiet)
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)

          actionRow
            .padding(.top, 4)
        }
        .padding(.horizontal, isNarrow ? 16 : 28)
        .padding(.bottom, isShort ? 16 : 24)
      }
    }
    .frame(maxWidth: .infinity)
  }

  private var actionRow: some View {
    HStack(spacing: 10) {
      let hasDraft = bar.isOpen && !bar.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      if bar.isListening || hasDraft || bar.isStarting {
        Button("Cancel") { bar.escape() }
          .buttonStyle(WordButton())
          .accessibilityHint("Cancels the draft or stops listening.")
      }

      if hasDraft {
        Button {
          bar.submit()
        } label: {
          HStack(spacing: 6) {
            Text("Run task")
            Text("↵").opacity(0.75)
          }
        }
        .buttonStyle(WordButton(isMain: true))
        .accessibilityLabel("Run task")
      } else {
        MicButton(bar: bar, size: 38) {
          if !bar.isOpen {
            bar.open(docked: true)
          } else if bar.isListening {
            bar.silence()
          } else {
            bar.listen()
          }
        }
      }
    }
  }

  private var hintText: String {
    if bar.isOpen, bar.isListening || !bar.message.hasPrefix("Done") { return bar.hint }
    if !model.providers.hasActiveCredential {
      return "Local commands like “Open Notes” work without an AI provider. Press Return to run."
    }
    return bar.usesHotKey
      ? "Press Return to run. ⌥Space opens the compact bar over any app."
      : "Press Return to run."
  }

  // MARK: Secondary Drawer (Setup, Privacy Notice, Examples, History)

  private func secondaryDrawer(isNarrow: Bool) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        if !remoteNoticeAccepted {
          remoteDataBanner
        }
        quickActionsRow
        if !model.missing.isEmpty {
          setupSection
        }
        if model.activity.isEmpty {
          examplesSection
        } else {
          historySection
        }
      }
      .padding(.horizontal, isNarrow ? 18 : 28)
      .padding(.vertical, 18)
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private var quickActionsRow: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        Button {
          showsWatchLearn = true
        } label: {
          Label("Watch & Learn", systemImage: "record.circle")
        }
        .buttonStyle(WordButton())
        .accessibilityHint("Records semantic Accessibility actions in one app after explicit consent.")
        Button {
          model.refreshWorkspaceState()
          showsAutomation = true
        } label: {
          Label("Automations", systemImage: "square.stack.3d.up")
        }
        .buttonStyle(WordButton())
        Button {
          showsFileTransfer = true
        } label: {
          Label("Copy or move file…", systemImage: "doc.on.doc")
        }
        .buttonStyle(WordButton())
        .accessibilityHint("Verifies Finder controls and asks you to confirm an explicit file copy or move.")
      }
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private var remoteDataBanner: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "hand.raised")
        .font(Look.ours(12, .semibold))
        .foregroundStyle(Look.falls)
        .padding(.top, 2)
      VStack(alignment: .leading, spacing: 3) {
        Text("What remote tasks can send")
          .font(Look.ours(12.5, .semibold))
          .foregroundStyle(Look.ink)
        Text("For multi-step tasks, visible app controls, window text (excluding password fields), and matching browser history titles or addresses may go to your AI provider. Spoken audio is transcribed on this Mac. Optional screen capture stays off until you enable it; audio is never recorded and replay video stays local.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Button("Got it") { remoteNoticeAccepted = true }
        .buttonStyle(WordButton())
        .accessibilityLabel("Acknowledge remote data notice")
    }
    .padding(12)
    .background(Look.falls.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.falls.opacity(0.22), lineWidth: 0.85)
    }
  }

  private var setupSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Still to set up")
        .font(Look.ours(12, .semibold))
        .foregroundStyle(Look.quiet)
      VStack(spacing: 0) {
        ForEach(model.missing) { item in
          if item.id != model.missing.first?.id {
            Rectangle().fill(Look.line).frame(height: 1)
          }
          HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.title)
                .font(Look.ours(13, .medium))
                .foregroundStyle(Look.ink)
              Text(setupDetail(for: item))
                .font(Look.ours(12))
                .foregroundStyle(Look.quiet)
                .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            Button(setupButtonTitle(for: item)) {
              switch item {
              case .key:
                model.settingsPage = .ai
                openSettings()
              case .control:
                model.allowControl()
              case .microphone:
                model.allowMicrophone()
              case .speech:
                model.settingsPage = .voice
                openSettings()
              }
            }
            .buttonStyle(WordButton(isMain: item == model.missing.first))
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 11)
        }
      }
      .background(Look.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
    }
  }

  private func setupDetail(for item: AppModel.Missing) -> String {
    switch item {
    case .key: "Optional for local commands. Needed only for multi-step tasks with an AI provider."
    case .control: "Lets Windwake read and operate controls in apps you grant."
    case .microphone: "Requested only when you enable voice input."
    case .speech: "On-device speech engine not found. Typing works without it; review status in Voice settings."
    }
  }

  private func setupButtonTitle(for item: AppModel.Missing) -> String {
    switch item {
    case .speech: "Voice settings"
    default: item.button
    }
  }

  private var examplesSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Try one of these")
        .font(Look.ours(12, .semibold))
        .foregroundStyle(Look.quiet)
      VStack(alignment: .leading, spacing: 0) {
        let items = [
          ("Open Notes", "Local command"),
          ("What is 15% of 8500?", "Instant"),
          ("Search for the weather in Paris", "Browser"),
          ("Find a quiet café near me and tell me when it opens", "Multi-step"),
        ]
        ForEach(Array(items.enumerated()), id: \.offset) { idx, entry in
          if idx > 0 { Rectangle().fill(Look.line).frame(height: 1) }
          Button {
            if !bar.isOpen { bar.open(docked: true, listens: false) }
            bar.typed(entry.0)
            isTyping = true
          } label: {
            HStack(spacing: 10) {
              Text(entry.0)
                .font(Look.yours(15.5, .regular))
                .foregroundStyle(Look.falls)
                .multilineTextAlignment(.leading)
              Spacer(minLength: 8)
              Text(entry.1)
                .font(Look.ours(11, .medium))
                .foregroundStyle(Look.quiet)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Look.fill, in: Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .background(Look.surface.opacity(0.60), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
    }
  }

  private var historySection: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("This session")
          .font(Look.ours(12, .semibold))
          .foregroundStyle(Look.quiet)
        Text("· cleared on quit")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet.opacity(0.75))
        Spacer()
        Button("Clear") { model.clearActivity() }
          .buttonStyle(.plain)
          .font(Look.ours(12, .medium))
          .foregroundStyle(Look.quiet)
          .help("Requests are kept in memory only until Windwake quits")
      }
      LazyVStack(alignment: .leading, spacing: 0) {
        let visible = model.activity.filter { !($0.outcome == .running && showsActiveCard) }
        ForEach(visible) { item in
          if item.id != visible.first?.id { Rectangle().fill(Look.line).frame(height: 1) }
          HistoryRow(item: item, canRun: !task.state.isActive) { model.runAgain(item.request) }
        }
        if visible.isEmpty && showsActiveCard {
          Text("Current task is shown above.")
            .font(Look.ours(12))
            .foregroundStyle(Look.quiet)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
        }
      }
      .background(Look.surface.opacity(0.68), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(Look.line, lineWidth: 0.85)
      }
    }
  }

  // MARK: Footer

  private func footer(isNarrow: Bool) -> some View {
    let speech = model.speech
    let speechText = speech.selectedModel?.displayName ?? (speech.isReady ? "On-device" : "Not set up")
    return HStack(spacing: 10) {
      ModelPickerPopoverButton(providers: model.providers, isTaskRunning: task.state.isActive)

      Text("·").foregroundStyle(Look.quiet.opacity(0.45))

      Button {
        model.settingsPage = .voice
        openSettings()
      } label: {
        Label("Speech · \(speechText)", systemImage: "waveform")
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(speech.isReady ? Look.ink : Look.quiet)
          .lineLimit(1)
      }
      .buttonStyle(.plain)
      .help("Open local speech settings")

      Text("·").foregroundStyle(Look.quiet.opacity(0.45))

      Button {
        if SpokenResponse.shared.isSpeaking {
          SpokenResponse.shared.stop()
        } else if let selection = VoiceAccessibility.selectedText() {
          _ = SpokenResponse.shared.readSelection(selection)
        } else {
          bar.showMessage("Select some text to read aloud.")
        }
      } label: {
        Label(
          SpokenResponse.shared.isSpeaking ? "Stop speaking" : "Read selection",
          systemImage: SpokenResponse.shared.isSpeaking ? "speaker.slash.fill" : "speaker.wave.2")
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }
      .buttonStyle(.plain)
      .help("Read the selected text aloud on this Mac")

      if !isNarrow {
        Text("·").foregroundStyle(Look.quiet.opacity(0.45))
        Button("Data notice") { remoteNoticeAccepted = false }
          .buttonStyle(.plain)
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
          .help("Review what remote tasks can send to your AI provider")
      }

      Spacer(minLength: 8)

      if bar.usesHotKey && !isNarrow {
        Text("⌥Space")
          .font(Look.mono(11, .medium))
          .foregroundStyle(Look.quiet)
          .padding(.horizontal, 6)
          .padding(.vertical, 2)
          .background(Look.fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      }

      if phase.isActive || (bar.isOpen && !bar.text.isEmpty) {
        Text("Esc to stop")
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.quiet)
          .lineLimit(1)
      }
    }
  }
}

private struct HistoryRow: View {
  let item: AppModel.Activity
  let canRun: Bool
  let runAgain: () -> Void
  @State private var isOpen = false
  @State private var isUnderPointer = false
  @FocusState private var isActionFocused: Bool

  private var status: HistoryStatus {
    HistoryStatus.from(outcome: item.outcome, result: item.result)
  }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: status.symbol)
        .font(Look.ours(12, .semibold))
        .foregroundStyle(status.color)
        .frame(width: 16, height: 18)
        .padding(.top, 2)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 4) {
        Text(item.request)
          .font(Look.yours(15.5, .regular))
          .foregroundStyle(Look.ink)
          .lineLimit(isOpen ? nil : 2)
        HStack(spacing: 6) {
          Text(status.label)
            .font(Look.ours(11, .semibold))
            .foregroundStyle(status.color)
          Text(item.date, style: .time)
            .font(Look.ours(11).monospacedDigit())
            .foregroundStyle(Look.quiet)
        }
        if !item.result.isEmpty {
          Text(item.result)
            .font(Look.ours(12.5))
            .foregroundStyle(Look.quiet)
            .lineSpacing(2)
            .lineLimit(isOpen ? nil : 2)
        }
      }
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)

      Spacer(minLength: 6)

      Button(status.isRetryProminent ? "Retry" : "Run again", action: runAgain)
        .buttonStyle(WordButton(isMain: status == .failed))
        .focused($isActionFocused)
        .disabled(!canRun)
        .opacity(status.isRetryProminent || isUnderPointer || isActionFocused ? 1 : 0)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .contentShape(Rectangle())
    .onHover { isUnderPointer = $0 }
    .onTapGesture { isOpen.toggle() }
    .contextMenu {
      Button(status.isRetryProminent ? "Retry" : "Run again", action: runAgain).disabled(!canRun)
      Button("Copy result") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.result, forType: .string)
      }.disabled(item.result.isEmpty)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(status.label): \(item.request). \(item.result)")
    .accessibilityAction(named: status.isRetryProminent ? "Retry" : "Run again") {
      if canRun { runAgain() }
    }
  }
}
