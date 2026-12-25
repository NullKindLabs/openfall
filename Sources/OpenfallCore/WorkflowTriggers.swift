import Foundation

public struct WorkflowCalendarSignal: Equatable, Sendable {
  public let kind: CalendarTriggerEvent
  public let calendarID: String?
  public let title: String?
  public let eventID: String?

  public init(
    kind: CalendarTriggerEvent, calendarID: String? = nil, title: String? = nil,
    eventID: String? = nil
  ) {
    self.kind = kind
    self.calendarID = calendarID
    self.title = title
    self.eventID = eventID
  }
}

/// An event delivered by a concrete trigger source. Clipboard events carry only a change counter,
/// never clipboard contents; calendar events carry metadata that is not persisted or copied into
/// notifications.
public struct WorkflowTriggerEvent: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case time(Date)
    case appLaunched(app: String)
    case fileFolderChanged(path: String, change: FileChangeKind)
    case calendar(WorkflowCalendarSignal)
    case clipboardChanged(changeCount: Int)
  }

  public let id: UUID
  public let occurredAt: Date
  public let kind: Kind

  public init(id: UUID = UUID(), occurredAt: Date = Date(), kind: Kind) {
    self.id = id
    self.occurredAt = occurredAt
    self.kind = kind
  }
}

public enum WorkflowInvocationSource: Equatable, Sendable {
  case manual
  case alias(String)
  case quicklink(UUID)
  case scheduled(triggerIndex: Int)
  case appLaunch(app: String, triggerIndex: Int)
  case fileFolder(path: String, change: FileChangeKind, triggerIndex: Int)
  case calendar(event: CalendarTriggerEvent, triggerIndex: Int)
  case clipboard(changeCount: Int, triggerIndex: Int)

  public var isUnattended: Bool {
    switch self {
    case .manual, .alias(_), .quicklink(_): return false
    case .scheduled(_), .appLaunch(_, _), .fileFolder(_, _, _), .calendar(_, _), .clipboard(_, _): return true
    }
  }
}

public struct WorkflowInvocation: Equatable, Sendable {
  public let workflowID: UUID?
  public let source: WorkflowInvocationSource
  public let occurredAt: Date
  public let reason: String

  public init(
    source: WorkflowInvocationSource, occurredAt: Date = Date(), workflowID: UUID? = nil,
    reason: String? = nil
  ) {
    self.workflowID = workflowID
    self.source = source
    self.occurredAt = occurredAt
    self.reason = reason ?? Self.defaultReason(source)
  }

  private static func defaultReason(_ source: WorkflowInvocationSource) -> String {
    switch source {
    case .manual: return "Run manually"
    case .alias(let phrase): return "Voice phrase “\(phrase)”"
    case .quicklink: return "Quicklink"
    case .scheduled: return "Scheduled"
    case .appLaunch(let app, _): return "\(app) launched"
    case .fileFolder: return "A watched file or folder changed"
    case .calendar(let event, _): return "Calendar event \(event.rawValue)"
    case .clipboard: return "Clipboard changed (content not read)"
    }
  }
}

/// In-memory scheduler state. It never stores clipboard contents or calendar titles.
public struct WorkflowSchedulerState: Equatable, Sendable {
  public private(set) var lastFired: [String: Date] = [:]
  public private(set) var processedEventIDs: Set<UUID> = []
  public private(set) var lastClipboardChangeCount: Int?
  private var processedOrder: [UUID] = []
  private static let processedLimit = 256

  public init() {}

  public var processedEventCount: Int { processedEventIDs.count }

  mutating func markProcessed(_ id: UUID) -> Bool {
    guard processedEventIDs.insert(id).inserted else { return false }
    processedOrder.append(id)
    while processedOrder.count > Self.processedLimit {
      let old = processedOrder.removeFirst()
      processedEventIDs.remove(old)
    }
    return true
  }

  mutating func setLastFired(_ date: Date, for key: String) {
    lastFired[key] = date
  }

  mutating func setClipboardChangeCount(_ count: Int) {
    lastClipboardChangeCount = count
  }
}

/// Pure evaluator for time/recurrence, app launch, file/folder, calendar and opt-in clipboard
/// triggers. Only runnable workflows (enabled and not untrusted imports) can fire.
public struct WorkflowTriggerEngine: Sendable {
  public private(set) var state: WorkflowSchedulerState

  public init(state: WorkflowSchedulerState = WorkflowSchedulerState()) {
    self.state = state
  }

  public mutating func reset() {
    state = WorkflowSchedulerState()
  }

  public mutating func ingest(
    _ event: WorkflowTriggerEvent,
    library: WorkflowLibrary,
    calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> [WorkflowInvocation] {
    guard state.markProcessed(event.id) else { return [] }
    let workflows = library.workflows.filter { $0.isRunnable }
    var invocations: [WorkflowInvocation] = []

    switch event.kind {
    case .time(let eventDate):
      for workflow in workflows {
        for (triggerIndex, trigger) in workflow.triggers.enumerated() {
          guard case .schedule(let schedule) = trigger else { continue }
          let key = Self.fireKey(workflowID: workflow.id, triggerIndex: triggerIndex)
          let after =
            state.lastFired[key] ?? workflow.createdAt.addingTimeInterval(-0.001)
          guard
            let due = Self.dueOccurrence(
              schedule: schedule, after: after, anchor: workflow.createdAt, upTo: eventDate,
              calendar: calendar)
          else { continue }
          state.setLastFired(due, for: key)
          invocations.append(
            WorkflowInvocation(
              source: .scheduled(triggerIndex: triggerIndex), occurredAt: due,
              workflowID: workflow.id, reason: "Scheduled: \(schedule.summary)"))
        }
      }

    case .appLaunched(let app):
      let launched = app.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !launched.isEmpty else { return invocations }
      for workflow in workflows {
        for (triggerIndex, trigger) in workflow.triggers.enumerated() {
          guard case .appLaunch(let triggerApp) = trigger,
            triggerApp.caseInsensitiveCompare(launched) == .orderedSame
          else { continue }
          invocations.append(
            WorkflowInvocation(
              source: .appLaunch(app: triggerApp, triggerIndex: triggerIndex),
              occurredAt: event.occurredAt, workflowID: workflow.id,
              reason: "\(triggerApp) launched"))
        }
      }

    case .fileFolderChanged(let path, let change):
      let changedPath = Self.canonicalPath(path)
      for workflow in workflows {
        for (triggerIndex, trigger) in workflow.triggers.enumerated() {
          guard case .fileFolder(let root, let changes) = trigger,
            changes.contains(change), Self.path(changedPath, isInside: root)
          else { continue }
          invocations.append(
            WorkflowInvocation(
              source: .fileFolder(path: root, change: change, triggerIndex: triggerIndex),
              occurredAt: event.occurredAt, workflowID: workflow.id,
              reason: "A watched file or folder changed (\(change.rawValue))"))
        }
      }

    case .calendar(let signal):
      let loweredTitle = signal.title?.lowercased()
      for workflow in workflows {
        for (triggerIndex, trigger) in workflow.triggers.enumerated() {
          guard case .calendar(let calendarEvent, let calendarID, let titleFilter) = trigger,
            calendarEvent == signal.kind
          else { continue }
          if let calendarID, signal.calendarID != calendarID { continue }
          if let titleFilter {
            guard let loweredTitle, loweredTitle.contains(titleFilter.lowercased()) else {
              continue
            }
          }
          invocations.append(
            WorkflowInvocation(
              source: .calendar(event: calendarEvent, triggerIndex: triggerIndex),
              occurredAt: event.occurredAt, workflowID: workflow.id,
              reason: "Calendar event \(calendarEvent.rawValue)"))
        }
      }

    case .clipboardChanged(let changeCount):
      guard state.lastClipboardChangeCount != changeCount else { return invocations }
      state.setClipboardChangeCount(changeCount)
      for workflow in workflows {
        for (triggerIndex, trigger) in workflow.triggers.enumerated() {
          guard case .clipboardChange(let explicitOptIn) = trigger, explicitOptIn else {
            continue
          }
          invocations.append(
            WorkflowInvocation(
              source: .clipboard(changeCount: changeCount, triggerIndex: triggerIndex),
              occurredAt: event.occurredAt, workflowID: workflow.id,
              reason: "Clipboard changed (content not read)"))
        }
      }
    }
    return invocations
  }

  /// The next scheduled firing after `date`, for UI previews. Does not mutate state.
  public func nextScheduledFire(
    after date: Date,
    workflow: WorkflowDefinition,
    triggerIndex: Int,
    calendar: Calendar = Calendar(identifier: .gregorian)
  ) -> Date? {
    guard workflow.triggers.indices.contains(triggerIndex),
      case .schedule(let schedule) = workflow.triggers[triggerIndex]
    else { return nil }
    return Self.nextOccurrence(
      schedule: schedule, after: date, anchor: workflow.createdAt, calendar: calendar)
  }

  public static func dueOccurrence(
    schedule: WorkflowSchedule,
    after: Date,
    anchor: Date,
    upTo: Date,
    calendar: Calendar
  ) -> Date? {
    guard upTo > after else { return nil }
    let cal = Self.calendar(for: schedule, base: calendar)
    switch schedule {
    case .once(let at):
      guard at > after, at <= upTo, at >= anchor else { return nil }
      return at
    case .interval(let seconds):
      return Self.intervalOccurrence(anchor: anchor, seconds: seconds, after: after, upTo: upTo)
    case .daily(let hour, let minute, _):
      return Self.clockOccurrence(
        hour: hour, minute: minute, weekdays: nil, after: after, upTo: upTo, calendar: cal)
    case .weekly(let weekdays, let hour, let minute, _):
      return Self.clockOccurrence(
        hour: hour, minute: minute, weekdays: Set(weekdays), after: after, upTo: upTo,
        calendar: cal)
    }
  }

  public static func nextOccurrence(
    schedule: WorkflowSchedule,
    after: Date,
    anchor: Date,
    calendar: Calendar
  ) -> Date? {
    let cal = Self.calendar(for: schedule, base: calendar)
    switch schedule {
    case .once(let at):
      return at > after && at >= anchor ? at : nil
    case .interval(let seconds):
      let first = anchor.addingTimeInterval(Double(seconds))
      if after < first { return first }
      let elapsed = after.timeIntervalSince(anchor)
      let intervals = floor(elapsed / Double(seconds)) + 1
      return anchor.addingTimeInterval(intervals * Double(seconds))
    case .daily(let hour, let minute, _):
      return Self.nextClockOccurrence(
        hour: hour, minute: minute, weekdays: nil, after: after, calendar: cal)
    case .weekly(let weekdays, let hour, let minute, _):
      return Self.nextClockOccurrence(
        hour: hour, minute: minute, weekdays: Set(weekdays), after: after, calendar: cal)
    }
  }

  private static func fireKey(workflowID: UUID, triggerIndex: Int) -> String {
    "\(workflowID.uuidString)#\(triggerIndex)"
  }

  private static func calendar(for schedule: WorkflowSchedule, base: Calendar) -> Calendar {
    var result = base
    let identifier: String?
    switch schedule {
    case .daily(_, _, let zone), .weekly(_, _, _, let zone): identifier = zone
    case .once(_), .interval(_): identifier = nil
    }
    if let identifier, let zone = TimeZone(identifier: identifier) {
      result.timeZone = zone
    }
    return result
  }

  private static func intervalOccurrence(
    anchor: Date, seconds: Int, after: Date, upTo: Date
  ) -> Date? {
    let first = anchor.addingTimeInterval(Double(seconds))
    guard upTo >= first else { return nil }
    let elapsed = upTo.timeIntervalSince(anchor)
    let intervals = floor(elapsed / Double(seconds))
    let latest = anchor.addingTimeInterval(intervals * Double(seconds))
    guard latest >= first, latest > after, latest <= upTo else { return nil }
    return latest
  }

  private static func clockOccurrence(
    hour: Int, minute: Int, weekdays: Set<Int>?, after: Date, upTo: Date, calendar: Calendar
  ) -> Date? {
    guard upTo > after else { return nil }
    // Search from `upTo` back day by day; the first candidate is the latest due occurrence.
    for offset in 0..<800 {
      guard let day = calendar.date(byAdding: .day, value: -offset, to: upTo) else { continue }
      let dayStart = calendar.startOfDay(for: day)
      var components = calendar.dateComponents([.year, .month, .day], from: dayStart)
      components.hour = hour
      components.minute = minute
      components.second = 0
      components.nanosecond = 0
      guard let candidate = calendar.date(from: components) else { continue }
      if candidate > upTo { continue }
      if let weekdays, !weekdays.contains(calendar.component(.weekday, from: candidate)) {
        if candidate <= after { return nil }
        continue
      }
      if candidate > after { return candidate }
      return nil
    }
    return nil
  }

  private static func nextClockOccurrence(
    hour: Int, minute: Int, weekdays: Set<Int>?, after: Date, calendar: Calendar
  ) -> Date? {
    for offset in 0..<800 {
      guard let day = calendar.date(byAdding: .day, value: offset, to: after) else { continue }
      let dayStart = calendar.startOfDay(for: day)
      var components = calendar.dateComponents([.year, .month, .day], from: dayStart)
      components.hour = hour
      components.minute = minute
      components.second = 0
      components.nanosecond = 0
      guard let candidate = calendar.date(from: components), candidate > after else { continue }
      if let weekdays, !weekdays.contains(calendar.component(.weekday, from: candidate)) {
        continue
      }
      return candidate
    }
    return nil
  }

  public static func canonicalPath(_ path: String) -> String {
    let expanded = (path as NSString).expandingTildeInPath
    return URL(fileURLWithPath: expanded).standardizedFileURL.path
  }

  private static func path(_ changed: String, isInside root: String) -> Bool {
    if changed == root { return true }
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return changed.hasPrefix(prefix)
  }
}
