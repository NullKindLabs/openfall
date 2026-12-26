@preconcurrency import EventKit
import Foundation
import Observation
import OpenfallCore
@preconcurrency import UserNotifications

/// Host-side opt-in bridges for automation system integrations. Calendar access is requested only
/// after an explicit user toggle, and calendar events are read only while Automation triggers are
/// on and an enabled workflow actually uses a calendar trigger. Clipboard triggers stay inside
/// `WorkflowTriggerMonitor`, which reads only `changeCount` after a workflow explicitly opts in.
@MainActor @Observable final class WorkflowSystemBridges {
  static let calendarOptInKey = "windwake.automation.calendarOptIn"
  static let notificationsOptInKey = "windwake.automation.notificationsOptIn"

  private struct CalendarEventState {
    var start: Date
    var end: Date
    var startEmitted: Bool
    var endEmitted: Bool
  }

  var calendarOptIn: Bool {
    didSet {
      guard calendarOptIn != oldValue else { return }
      defaults.set(calendarOptIn, forKey: Self.calendarOptInKey)
      if calendarOptIn {
        requestCalendarAccessAndStart()
      } else {
        stopCalendarWork()
        calendarStatus = "Calendar triggers are off."
      }
    }
  }

  var notificationsOptIn: Bool {
    didSet {
      guard notificationsOptIn != oldValue else { return }
      defaults.set(notificationsOptIn, forKey: Self.notificationsOptInKey)
      if notificationsOptIn {
        requestNotifications()
      } else {
        notificationStatus = "System notifications are off."
      }
    }
  }

  private(set) var calendarStatus = "Calendar triggers are off."
  private(set) var notificationStatus = "System notifications are off."

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let calendarStore = EKEventStore()
  @ObservationIgnored private var calendarObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var calendarTask: Task<Void, Never>?
  @ObservationIgnored private var calendarKnown: [String: CalendarEventState] = [:]
  @ObservationIgnored private var calendarBaselineReady = false
  @ObservationIgnored private var isActive = false
  @ObservationIgnored private var automationProvider: (@MainActor () -> WorkflowAutomationController?)?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    self.calendarOptIn = defaults.bool(forKey: Self.calendarOptInKey)
    self.notificationsOptIn = defaults.bool(forKey: Self.notificationsOptInKey)
  }

  /// Restores previously opted-in integrations without prompting or reading calendar data.
  func activate(automation: @escaping @MainActor () -> WorkflowAutomationController?) {
    automationProvider = automation
    isActive = true
    if calendarOptIn {
      if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
        startCalendarMonitor()
      } else {
        calendarOptIn = false
        calendarStatus = "Calendar access is not granted. Enable calendar triggers to allow access."
      }
    }
    if notificationsOptIn {
      refreshNotificationStatus()
    }
  }

  func shutdown() {
    isActive = false
    stopCalendarWork()
    automationProvider = nil
  }

  // MARK: Calendar

  private func requestCalendarAccessAndStart() {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .fullAccess:
      startCalendarMonitor()
    case .notDetermined:
      calendarStatus = "Requesting calendar access…"
      let store = calendarStore
      Task { @MainActor [weak self] in
        do {
          let granted = try await store.requestFullAccessToEvents()
          guard let self, self.calendarOptIn else { return }
          if granted {
            self.startCalendarMonitor()
          } else {
            self.calendarOptIn = false
            self.calendarStatus =
              "Calendar access was not granted. Calendar triggers remain off."
          }
        } catch {
          guard let self else { return }
          self.calendarOptIn = false
          self.calendarStatus =
            "Calendar access could not be requested: \(error.localizedDescription)"
        }
      }
    case .denied, .restricted, .writeOnly:
      calendarOptIn = false
      calendarStatus = "Calendar access is off in System Settings → Privacy & Security → Calendars."
    @unknown default:
      calendarStatus = "Calendar access is unavailable."
    }
  }

  private func startCalendarMonitor() {
    guard calendarOptIn, EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
      return
    }
    stopCalendarWork()
    calendarStatus =
      "Calendar access granted. Events are read only while Automations triggers are on."
    calendarObserver = NotificationCenter.default.addObserver(
      forName: .EKEventStoreChanged, object: calendarStore, queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        await self?.pollCalendarIfAllowed()
      }
    }
    calendarTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(15))
        guard let self, !Task.isCancelled else { return }
        await self.pollCalendarIfAllowed()
      }
    }
  }

  private func stopCalendarWork() {
    if let calendarObserver {
      NotificationCenter.default.removeObserver(calendarObserver)
    }
    calendarObserver = nil
    calendarTask?.cancel()
    calendarTask = nil
    calendarBaselineReady = false
    calendarKnown = [:]
  }

  private func pollCalendarIfAllowed() async {
    guard calendarOptIn, isActive, EKEventStore.authorizationStatus(for: .event) == .fullAccess,
      let automation = automationProvider?(),
      automation.triggersEnabled
    else {
      calendarBaselineReady = false
      calendarKnown = [:]
      return
    }
    let hasCalendarTrigger = automation.library.workflows.contains { workflow in
      workflow.isRunnable && workflow.triggers.contains { trigger in
        if case .calendar = trigger { return true }
        return false
      }
    }
    guard hasCalendarTrigger else {
      calendarBaselineReady = false
      calendarKnown = [:]
      calendarStatus =
        "Calendar access granted. No enabled workflow uses a calendar trigger."
      return
    }

    let now = Date()
    let predicate = calendarStore.predicateForEvents(
      withStart: now.addingTimeInterval(-180), end: now.addingTimeInterval(3600), calendars: nil)
    let events = calendarStore.events(matching: predicate)
    let isBaseline = !calendarBaselineReady
    var nextState: [String: CalendarEventState] = [:]
    var signals: [WorkflowCalendarSignal] = []

    for event in events {
      guard let id = event.eventIdentifier, !id.isEmpty else { continue }
      let start = event.startDate ?? now
      let end = event.endDate ?? start
      var state =
        calendarKnown[id]
        ?? CalendarEventState(start: start, end: end, startEmitted: false, endEmitted: false)
      if let previous = calendarKnown[id] {
        if previous.start != start {
          state.start = start
          state.startEmitted = false
        }
        if previous.end != end {
          state.end = end
          state.endEmitted = false
        }
      } else if !isBaseline {
        signals.append(signal(.created, event: event))
        if start <= now { state.startEmitted = true }
        if end <= now { state.endEmitted = true }
      }

      if isBaseline {
        if start <= now { state.startEmitted = true }
        if end <= now { state.endEmitted = true }
      } else {
        if !state.startEmitted, start <= now, now.timeIntervalSince(start) <= 90 {
          state.startEmitted = true
          signals.append(signal(.starts, event: event))
        }
        if !state.endEmitted, end <= now, now.timeIntervalSince(end) <= 90 {
          state.endEmitted = true
          signals.append(signal(.ends, event: event))
        }
      }
      nextState[id] = state
    }

    calendarKnown = nextState.filter { $0.value.end >= now.addingTimeInterval(-180) }
    calendarBaselineReady = true
    if signals.isEmpty {
      calendarStatus =
        "Calendar access granted. Watching \(nextState.count) event(s) only while Triggers are on."
      return
    }
    calendarStatus = "Calendar text matched locally; checking \(signals.count) signal(s)."
    for signal in signals {
      _ = await automation.ingestCalendarSignal(signal)
    }
  }

  private func signal(_ kind: CalendarTriggerEvent, event: EKEvent) -> WorkflowCalendarSignal {
    WorkflowCalendarSignal(
      kind: kind,
      calendarID: event.calendar?.calendarIdentifier,
      title: event.title,
      eventID: event.eventIdentifier)
  }

  // MARK: Notifications

  private func requestNotifications() {
    notificationStatus = "Requesting notification permission…"
    let center = UNUserNotificationCenter.current()
    Task { @MainActor [weak self] in
      do {
        let granted = try await center.requestAuthorization(options: [.alert, .sound])
        guard let self, self.notificationsOptIn else { return }
        if granted {
          self.notificationStatus = "System notifications are enabled."
        } else {
          self.notificationsOptIn = false
          self.notificationStatus =
            "Notification permission was not granted. In-app notifications remain in Automations."
        }
      } catch {
        guard let self else { return }
        self.notificationsOptIn = false
        self.notificationStatus =
          "Notification permission could not be requested: \(error.localizedDescription)"
      }
    }
  }

  private func refreshNotificationStatus() {
    let center = UNUserNotificationCenter.current()
    Task { @MainActor [weak self] in
      let settings = await center.notificationSettings()
      guard let self else { return }
      switch settings.authorizationStatus {
      case .authorized, .provisional:
        self.notificationStatus = "System notifications are enabled."
      case .denied:
        self.notificationStatus =
          "Notifications are off in System Settings. In-app notifications remain in Automations."
      case .notDetermined:
        self.notificationsOptIn = false
        self.notificationStatus =
          "Enable system notifications again to confirm permission. In-app notifications remain in Automations."
      @unknown default:
        break
      }
    }
  }

  func deliver(_ notification: WorkflowNotification) {
    guard notificationsOptIn else { return }
    let center = UNUserNotificationCenter.current()
    Task { @MainActor [weak self] in
      let settings = await center.notificationSettings()
      guard let self, self.notificationsOptIn else { return }
      let allowed =
        settings.authorizationStatus == .authorized
        || settings.authorizationStatus == .provisional
      guard allowed else {
        self.notificationStatus =
          "Notifications are not authorized. In-app notifications remain in Automations."
        return
      }
      let content = UNMutableNotificationContent()
      content.title = notification.title
      content.body = notification.body
      content.sound = .default
      let request = UNNotificationRequest(
        identifier: notification.id.uuidString, content: content, trigger: nil)
      do {
        try await center.add(request)
      } catch {
        self.notificationStatus =
          "Could not schedule notification: \(error.localizedDescription)"
      }
    }
  }
}
