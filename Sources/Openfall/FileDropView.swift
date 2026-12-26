import AppKit
import OpenfallCore
import SwiftUI

/// User-started copy or move of one explicit local file between unique Finder controls.
/// This is not a simulated drag: Windwake verifies both Finder targets, then copies or moves
/// the file directly with FileManager only after explicit confirmation. Completed operations
/// cannot be rolled back here.
struct FileDropView: View {
  let agent: AgentController
  let privacy: PrivacyController
  @Environment(\.dismiss) private var dismiss

  @State private var sourceFile: URL?
  @State private var destinationFolder: URL?
  @State private var operation: ControlFileDropOperation = .copy
  @State private var sourceX = ""
  @State private var sourceY = ""
  @State private var destinationX = ""
  @State private var destinationY = ""
  @State private var statusMessage = ""
  @State private var isRunning = false
  @State private var captureLabel: String?
  @State private var captureTask: Task<Void, Never>?

  private var sourcePoint: ControlPoint? { point(x: sourceX, y: sourceY) }
  private var destinationPoint: ControlPoint? { point(x: destinationX, y: destinationY) }
  private var isReadOnly: Bool { privacy.isReadOnly }

  private var canSubmit: Bool {
    !isReadOnly && !isRunning && sourceFile != nil && destinationFolder != nil
      && sourcePoint != nil && destinationPoint != nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Rectangle().fill(Look.line).frame(height: 1)
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if isReadOnly {
            banner("Read-only mode is on. Turn it off in Privacy before copying or moving files.")
          }
          if !agent.pointerControlEnabled {
            banner("Guarded pointer control is off. Enable it below or in Settings → Control first.")
          }
          if agent.loop.state.isActive {
            Text("A task is active. Both Finder windows must belong to the apps granted to this task, or finish the task first.")
              .font(Look.ours(11.5))
              .foregroundStyle(Look.amber)
              .fixedSize(horizontal: false, vertical: true)
          }
          disclosure
          operationSection
          fileSection
          pointerSection
          if !statusMessage.isEmpty {
            Text(statusMessage)
              .font(Look.ours(12))
              .foregroundStyle(Look.ink)
              .fixedSize(horizontal: false, vertical: true)
              .textSelection(.enabled)
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(Look.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
              .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .strokeBorder(Look.line, lineWidth: 0.8)
              }
              .accessibilityLabel("File operation status: \(statusMessage)")
          }
        }
        .padding(20)
        .frame(maxWidth: 620, alignment: .leading)
      }
      Rectangle().fill(Look.line).frame(height: 1)
      footer
    }
    .frame(minWidth: 540, idealWidth: 620, minHeight: 540, idealHeight: 620)
    .background { AirflowBackdrop() }
    .tint(Look.falls)
    .onDisappear {
      captureTask?.cancel()
      captureTask = nil
    }
  }

  private var header: some View {
    HStack(spacing: 10) {
      Image(systemName: "doc.on.doc")
        .font(Look.ours(14, .semibold))
        .foregroundStyle(Look.falls)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text("Copy or move a file in Finder")
          .font(Look.ours(16, .semibold))
          .foregroundStyle(Look.ink)
          .accessibilityAddTraits(.isHeader)
        Text("One explicit local file and one existing Finder folder, always confirmed first.")
          .font(Look.ours(11.5))
          .foregroundStyle(Look.quiet)
      }
      Spacer(minLength: 8)
      Button("Done") { dismiss() }
        .buttonStyle(WordButton())
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Close file copy or move")
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  private var disclosure: some View {
    Text("Windwake copies or moves the file directly after verifying both visible Finder controls and showing you the exact operation. It does not synthesize a mouse drag. Refusal rules for hidden/search paths, packages, sensitive files, links, collisions, blocked apps, tasks and secure input still apply. A completed copy or move cannot be rolled back here.")
      .font(Look.ours(11.5))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)
  }

  private func banner(_ text: String) -> some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: "hand.raised.fill")
        .foregroundStyle(Look.amber)
        .accessibilityHidden(true)
      Text(text)
        .font(Look.ours(12))
        .foregroundStyle(Look.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .strokeBorder(Look.amber.opacity(0.30), lineWidth: 0.8)
    }
  }

  private var operationSection: some View {
    section("Operation") {
      Picker(
        "File operation",
        selection: Binding(
          get: { operation.rawValue },
          set: { raw in
            if let next = ControlFileDropOperation(rawValue: raw) { operation = next }
          })
      ) {
        Text("Copy").tag(ControlFileDropOperation.copy.rawValue)
        Text("Move").tag(ControlFileDropOperation.move.rawValue)
      }
      .pickerStyle(.segmented)
      .accessibilityLabel("File operation")
      .accessibilityValue(operation.label)
      Text(
        operation == .copy
          ? "Copies the file to the chosen folder and leaves the source in place."
          : "Moves the file to the chosen folder. The source is removed only as part of that move."
      )
      .font(Look.ours(11.5))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)
      Toggle(
        "Guarded pointer control",
        isOn: Binding(
          get: { agent.pointerControlEnabled },
          set: { agent.setPointerControlEnabled($0) }))
      .toggleStyle(.switch)
      .controlSize(.small)
      .disabled(isRunning)
      .accessibilityHint("Required before Windwake verifies and acts on Finder targets.")
    }
  }

  private var fileSection: some View {
    section("Source and destination") {
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Source file")
            .font(Look.ours(12, .medium))
            .foregroundStyle(Look.ink)
          Text(sourceFile?.path ?? "Choose one regular local file.")
            .font(Look.mono(11))
            .foregroundStyle(sourceFile == nil ? Look.quiet : Look.ink)
            .lineLimit(3)
            .textSelection(.enabled)
        }
        Spacer(minLength: 8)
        Button("Choose file…") { chooseSourceFile() }
          .buttonStyle(WordButton())
          .disabled(isRunning)
          .accessibilityLabel("Choose source file")
      }
      Rectangle().fill(Look.line).frame(height: 1)
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 3) {
          Text("Destination folder")
            .font(Look.ours(12, .medium))
            .foregroundStyle(Look.ink)
          Text(destinationFolder?.path ?? "Choose one existing folder.")
            .font(Look.mono(11))
            .foregroundStyle(destinationFolder == nil ? Look.quiet : Look.ink)
            .lineLimit(3)
            .textSelection(.enabled)
        }
        Spacer(minLength: 8)
        Button("Choose folder…") { chooseDestinationFolder() }
          .buttonStyle(WordButton())
          .disabled(isRunning)
          .accessibilityLabel("Choose destination folder")
      }
    }
  }

  private var pointerSection: some View {
    section("Finder pointer points") {
      Text("Keep Finder visible on an active display. The source point must be over the file's Finder icon or name control; the destination point must be over the folder's Finder icon or window content. Points are in global display coordinates.")
        .font(Look.ours(11.5))
        .foregroundStyle(Look.quiet)
        .fixedSize(horizontal: false, vertical: true)

      pointerRow(
        title: "Source point",
        x: $sourceX, y: $sourceY,
        captureTitle: "Capture source point (3 s)",
        captureAction: { startCapture(source: true) },
        accessibilityPrefix: "Source")
      Rectangle().fill(Look.line).frame(height: 1)
      pointerRow(
        title: "Destination point",
        x: $destinationX, y: $destinationY,
        captureTitle: "Capture destination point (3 s)",
        captureAction: { startCapture(source: false) },
        accessibilityPrefix: "Destination")

      if let captureLabel {
        Text(captureLabel)
          .font(Look.ours(11.5, .medium))
          .foregroundStyle(Look.amber)
          .accessibilityLabel(captureLabel)
      }
    }
  }

  private func pointerRow(
    title: String,
    x: Binding<String>,
    y: Binding<String>,
    captureTitle: String,
    captureAction: @escaping () -> Void,
    accessibilityPrefix: String
  ) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(title)
          .font(Look.ours(12, .medium))
          .foregroundStyle(Look.ink)
        Spacer(minLength: 8)
        Button(captureTitle, action: captureAction)
          .buttonStyle(WordButton())
          .disabled(isRunning || captureLabel != nil)
          .accessibilityLabel(captureTitle)
          .accessibilityHint("Gives you three seconds to position the pointer over the Finder control before capturing its coordinates.")
      }
      HStack(spacing: 8) {
        TextField("X", text: x)
          .textFieldStyle(.roundedBorder)
          .font(Look.mono(11))
          .frame(width: 110)
          .disabled(isRunning)
          .accessibilityLabel("\(accessibilityPrefix) pointer X coordinate")
        TextField("Y", text: y)
          .textFieldStyle(.roundedBorder)
          .font(Look.mono(11))
          .frame(width: 110)
          .disabled(isRunning)
          .accessibilityLabel("\(accessibilityPrefix) pointer Y coordinate")
        Text(point(x: x.wrappedValue, y: y.wrappedValue) == nil ? "Enter finite X and Y" : "Ready to verify")
          .font(Look.ours(11))
          .foregroundStyle(point(x: x.wrappedValue, y: y.wrappedValue) == nil ? Look.quiet : Look.moss)
      }
    }
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Text(
        isReadOnly
          ? "Read-only mode blocks file changes."
          : "You will see the exact file, folder, and operation once more before anything changes on disk."
      )
      .font(Look.ours(11.5))
      .foregroundStyle(Look.quiet)
      .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      Button("Cancel") { dismiss() }
        .buttonStyle(WordButton())
        .disabled(isRunning)
      Button(isRunning ? "Checking…" : "Review and \(operation.label.lowercased())…") {
        submit()
      }
      .buttonStyle(WordButton(isMain: true))
      .disabled(!canSubmit)
      .accessibilityLabel("Review and \(operation.label.lowercased()) file")
      .accessibilityHint("Verifies both Finder controls, then asks you to confirm this exact \(operation.label.lowercased()).")
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 14)
  }

  @ViewBuilder private func section<Content: View>(
    _ title: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title.uppercased())
        .font(Look.ours(11.5, .semibold))
        .foregroundStyle(Look.quiet)
        .accessibilityAddTraits(.isHeader)
      content()
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Look.surface.opacity(0.75), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 14, style: .continuous)
        .strokeBorder(Look.line, lineWidth: 0.85)
    }
  }

  private func point(x: String, y: String) -> ControlPoint? {
    let trimmedX = x.trimmingCharacters(in: .whitespacesAndNewlines)
    let trimmedY = y.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let x = Double(trimmedX), let y = Double(trimmedY), x.isFinite, y.isFinite else {
      return nil
    }
    let point = ControlPoint(x: x, y: y)
    return point.isFinite ? point : nil
  }

  private func chooseSourceFile() {
    let panel = NSOpenPanel()
    panel.title = "Choose the file to \(operation.label.lowercased())"
    panel.prompt = "Choose File"
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    sourceFile = url
    statusMessage = ""
  }

  private func chooseDestinationFolder() {
    let panel = NSOpenPanel()
    panel.title = "Choose the destination folder"
    panel.prompt = "Choose Folder"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    destinationFolder = url
    statusMessage = ""
  }

  private func startCapture(source: Bool) {
    captureTask?.cancel()
    let action = source ? "source file icon" : "destination folder control"
    captureLabel = "Move the pointer over the Finder \(action). Capturing in 3…"
    captureTask = Task { @MainActor in
      for remaining in [2, 1] {
        try? await Task.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        captureLabel = "Move the pointer over the Finder \(action). Capturing in \(remaining)…"
      }
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      captureLabel = nil
      guard let point = NextIntegration.currentPointerPoint() else {
        statusMessage = "Could not read the current pointer position. Enter X and Y manually."
        return
      }
      let x = String(format: "%.1f", point.x)
      let y = String(format: "%.1f", point.y)
      if source {
        sourceX = x
        sourceY = y
      } else {
        destinationX = x
        destinationY = y
      }
      statusMessage = "Captured \(source ? "source" : "destination") pointer point at (\(x), \(y))."
    }
  }

  private func submit() {
    guard !isRunning else { return }
    guard !isReadOnly else {
      statusMessage = "Read-only mode is on. Turn it off in Privacy before copying or moving files."
      return
    }
    guard let sourceFile else {
      statusMessage = "Choose one source file first."
      return
    }
    guard let destinationFolder else {
      statusMessage = "Choose one destination folder first."
      return
    }
    guard let sourcePoint else {
      statusMessage = "Enter a finite source pointer point over the Finder file control."
      return
    }
    guard let destinationPoint else {
      statusMessage = "Enter a finite destination pointer point over the Finder folder control."
      return
    }
    captureTask?.cancel()
    captureTask = nil
    captureLabel = nil
    let operation = self.operation
    isRunning = true
    statusMessage = "Checking the Finder targets and preparing confirmation…"
    Task { @MainActor in
      let outcome = await agent.dropFile(
        sourceFile, from: sourcePoint,
        to: destinationFolder, at: destinationPoint,
        operation: operation)
      isRunning = false
      statusMessage = outcome.message
    }
  }
}
