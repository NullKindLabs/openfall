import AppKit
import Darwin
import Foundation
import OpenfallCore

struct WorkflowTriggerMonitorConfiguration: Equatable {
  var observesAppLaunches = false
  var observesClipboard = false
  var pollsTime = false
  var watchedPaths: [String] = []
}

/// Opt-in local trigger sources for the automation UI. Nothing runs until `start` is called from the
/// explicit automation toggle. Clipboard monitoring reads only `changeCount`, never clipboard
/// contents. File events are coarse vnode notifications; calendar sources are wired by the host.
@MainActor final class WorkflowTriggerMonitor {
  private var configurationProvider: (@MainActor () -> WorkflowTriggerMonitorConfiguration)?
  private var onEvent: (@MainActor (WorkflowTriggerEvent) -> Void)?
  private var launchObserver: NSObjectProtocol?
  private var clipboardTask: Task<Void, Never>?
  private var timeTask: Task<Void, Never>?
  private var fileSources: [String: DispatchSourceFileSystemObject] = [:]
  private var lastPasteboardChangeCount = 0
  private var lastFileEventAt: [String: Date] = [:]
  private(set) var isRunning = false

  func start(
    configuration: @escaping @MainActor () -> WorkflowTriggerMonitorConfiguration,
    onEvent: @escaping @MainActor (WorkflowTriggerEvent) -> Void
  ) {
    stop()
    configurationProvider = configuration
    self.onEvent = onEvent
    isRunning = true
    lastPasteboardChangeCount = -1

    launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      let name = app?.localizedName
      Task { @MainActor in _ = self?.handleLaunch(name) }
    }

    clipboardTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(750))
        guard let self, !Task.isCancelled else { return }
        self.pollClipboard()
      }
    }
    timeTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(30))
        guard let self, !Task.isCancelled else { return }
        self.pollTime()
      }
    }
    refresh()
  }

  func stop() {
    isRunning = false
    if let launchObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(launchObserver)
    }
    launchObserver = nil
    clipboardTask?.cancel()
    clipboardTask = nil
    timeTask?.cancel()
    timeTask = nil
    for (_, source) in fileSources {
      source.cancel()
    }
    fileSources.removeAll()
    lastFileEventAt.removeAll()
    configurationProvider = nil
    onEvent = nil
  }

  /// Reconciles watched paths with the current configuration. Safe to call after workflow edits.
  func refresh() {
    guard isRunning, let configuration = configurationProvider?() else { return }
    let wanted = Set(configuration.watchedPaths)
    for path in Array(fileSources.keys) where !wanted.contains(path) {
      fileSources.removeValue(forKey: path)?.cancel()
      lastFileEventAt.removeValue(forKey: path)
    }
    for path in wanted where fileSources[path] == nil {
      guard FileManager.default.fileExists(atPath: path) else { continue }
      let descriptor = open(path, O_EVTONLY)
      guard descriptor >= 0 else { continue }
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .extend], queue: .main)
      source.setEventHandler { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, let live = self.fileSources[path] else { return }
          self.handleFileEvent(path: path, flags: live.data)
        }
      }
      source.setCancelHandler {
        _ = close(descriptor)
      }
      fileSources[path] = source
      source.resume()
    }
  }

  private func handleLaunch(_ rawName: String?) {
    guard isRunning, configurationProvider?().observesAppLaunches == true,
      let name = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
    else { return }
    onEvent?(WorkflowTriggerEvent(kind: .appLaunched(app: name)))
  }

  private func pollClipboard() {
    guard isRunning else { return }
    // Do not even read the pasteboard change counter until an enabled, reviewed workflow has an
    // explicit clipboard trigger. Turning opt-in on captures the current counter as baseline.
    guard configurationProvider?().observesClipboard == true else {
      lastPasteboardChangeCount = -1
      return
    }
    let current = NSPasteboard.general.changeCount
    guard lastPasteboardChangeCount >= 0 else {
      lastPasteboardChangeCount = current
      return
    }
    guard current != lastPasteboardChangeCount else { return }
    lastPasteboardChangeCount = current
    onEvent?(WorkflowTriggerEvent(kind: .clipboardChanged(changeCount: current)))
  }

  private func pollTime() {
    guard isRunning, configurationProvider?().pollsTime == true else { return }
    onEvent?(WorkflowTriggerEvent(kind: .time(Date())))
  }

  private func handleFileEvent(path: String, flags: DispatchSource.FileSystemEvent) {
    guard isRunning else { return }
    let now = Date()
    if let previous = lastFileEventAt[path], now.timeIntervalSince(previous) < 0.5 { return }
    lastFileEventAt[path] = now
    let change: FileChangeKind
    if flags.contains(.delete) {
      change = .deleted
    } else if flags.contains(.rename) {
      change = .renamed
    } else {
      change = .modified
    }
    onEvent?(
      WorkflowTriggerEvent(kind: .fileFolderChanged(path: path, change: change)))
  }
}
