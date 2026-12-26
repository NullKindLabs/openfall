import Foundation

private struct WorkflowKey: CodingKey {
  let stringValue: String
  var intValue: Int? { nil }

  init(_ value: String) { stringValue = value }
  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { return nil }
}

private func checkedContainer(
  _ decoder: Decoder, required: Set<String>, optional: Set<String> = []
) throws -> KeyedDecodingContainer<WorkflowKey> {
  let container = try decoder.container(keyedBy: WorkflowKey.self)
  let keys = Set(container.allKeys.map(\.stringValue))
  guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
    throw Problem("Workflow data has unexpected or missing fields.")
  }
  return container
}

private func nonEmpty(_ value: String?, _ field: String) throws -> String {
  guard let value else { throw Problem("Workflow data is missing \(field).") }
  return value
}

private func requiredValue<T>(_ value: T?, _ field: String) throws -> T {
  guard let value else { throw Problem("Workflow data is missing \(field).") }
  return value
}

private func controlKind(_ raw: String?) throws -> ScreenControl.Kind? {
  guard let raw, !raw.isEmpty else { return nil }
  switch raw {
  case "button": return .button
  case "link": return .link
  case "field": return .field
  case "area": return .area
  case "checkbox": return .checkbox
  case "radio": return .radio
  case "menu": return .menu
  case "tab": return .tab
  case "item": return .item
  default: throw Problem("Workflow data has an unsupported control kind.")
  }
}

private struct ParameterFileDTO: Codable {
  var key = ""
  var label = ""
  var kind = ""
  var defaultValue = ""
  var choices: [String] = []
  var isRequired = true
  var maxLength = 120
  var isSensitive = false

  init() {}

  init(_ parameter: WorkflowParameter) {
    key = parameter.key
    label = parameter.label
    kind = parameter.kind.rawValue
    defaultValue = parameter.defaultValue
    choices = parameter.choices
    isRequired = parameter.isRequired
    maxLength = parameter.maxLength
    isSensitive = parameter.isSensitive
  }

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(
      decoder,
      required: [
        "key", "label", "kind", "defaultValue", "choices", "isRequired", "maxLength",
        "isSensitive",
      ])
    key = try c.decode(String.self, forKey: WorkflowKey("key"))
    label = try c.decode(String.self, forKey: WorkflowKey("label"))
    kind = try c.decode(String.self, forKey: WorkflowKey("kind"))
    defaultValue = try c.decode(String.self, forKey: WorkflowKey("defaultValue"))
    choices = try c.decode([String].self, forKey: WorkflowKey("choices"))
    isRequired = try c.decode(Bool.self, forKey: WorkflowKey("isRequired"))
    maxLength = try c.decode(Int.self, forKey: WorkflowKey("maxLength"))
    isSensitive = try c.decode(Bool.self, forKey: WorkflowKey("isSensitive"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(key, forKey: WorkflowKey("key"))
    try c.encode(label, forKey: WorkflowKey("label"))
    try c.encode(kind, forKey: WorkflowKey("kind"))
    try c.encode(defaultValue, forKey: WorkflowKey("defaultValue"))
    try c.encode(choices, forKey: WorkflowKey("choices"))
    try c.encode(isRequired, forKey: WorkflowKey("isRequired"))
    try c.encode(maxLength, forKey: WorkflowKey("maxLength"))
    try c.encode(isSensitive, forKey: WorkflowKey("isSensitive"))
  }

  func parameter() throws -> WorkflowParameter {
    guard let kind = WorkflowParameterKind(rawValue: kind) else {
      throw Problem("Workflow data has an unsupported parameter kind.")
    }
    return try WorkflowParameter(
      key: key, label: label, kind: kind, defaultValue: defaultValue, choices: choices,
      isRequired: isRequired, maxLength: maxLength, isSensitive: isSensitive
    ).validated()
  }
}

private struct ActionFileDTO: Codable {
  var action = ""
  var app: String?
  var query: String?
  var url: String?
  var shortcut: String?
  var direction: String?
  var label: String?
  var kind: String?
  var value: String?
  var submit: Bool?

  init() {}

  init(_ action: WorkflowAction) {
    switch action {
    case .openApp(let app):
      self.action = "openApp"
      self.app = app
    case .search(let query):
      self.action = "search"
      self.query = query
    case .openURL(let url):
      self.action = "url"
      self.url = url.absoluteString
    case .shortcut(let shortcut):
      self.action = "shortcut"
      self.shortcut = shortcut
    case .scroll(let direction):
      self.action = "scroll"
      self.direction = direction
    case .click(let label, let kind):
      self.action = "click"
      self.label = label
      self.kind = kind?.rawValue
    case .type(let label, let kind, let value, let submit):
      self.action = "type"
      self.label = label
      self.kind = kind?.rawValue
      self.value = value
      self.submit = submit
    }
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WorkflowKey.self)
    let name = try c.decode(String.self, forKey: WorkflowKey("action"))
    let keys = Set(c.allKeys.map(\.stringValue))
    func check(_ required: Set<String>, _ optional: Set<String> = []) throws {
      guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw Problem("Workflow data has unexpected or missing action fields.")
      }
    }
    self.action = name
    switch name {
    case "openApp":
      try check(["action", "app"])
      app = try c.decode(String.self, forKey: WorkflowKey("app"))
    case "search":
      try check(["action", "query"])
      query = try c.decode(String.self, forKey: WorkflowKey("query"))
    case "url":
      try check(["action", "url"])
      url = try c.decode(String.self, forKey: WorkflowKey("url"))
    case "shortcut":
      try check(["action", "shortcut"])
      shortcut = try c.decode(String.self, forKey: WorkflowKey("shortcut"))
    case "scroll":
      try check(["action", "direction"])
      direction = try c.decode(String.self, forKey: WorkflowKey("direction"))
    case "click":
      try check(["action", "label"], ["kind"])
      label = try c.decode(String.self, forKey: WorkflowKey("label"))
      kind = try c.decodeIfPresent(String.self, forKey: WorkflowKey("kind"))
    case "type":
      try check(["action", "label", "value", "submit"], ["kind"])
      label = try c.decode(String.self, forKey: WorkflowKey("label"))
      kind = try c.decodeIfPresent(String.self, forKey: WorkflowKey("kind"))
      value = try c.decode(String.self, forKey: WorkflowKey("value"))
      submit = try c.decode(Bool.self, forKey: WorkflowKey("submit"))
    default:
      throw Problem("Workflow data has an unsupported action.")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(action, forKey: WorkflowKey("action"))
    switch action {
    case "openApp":
      try c.encode(try requiredValue(app, "app"), forKey: WorkflowKey("app"))
    case "search":
      try c.encode(try requiredValue(query, "query"), forKey: WorkflowKey("query"))
    case "url":
      try c.encode(try requiredValue(url, "url"), forKey: WorkflowKey("url"))
    case "shortcut":
      try c.encode(try requiredValue(shortcut, "shortcut"), forKey: WorkflowKey("shortcut"))
    case "scroll":
      try c.encode(try requiredValue(direction, "direction"), forKey: WorkflowKey("direction"))
    case "click":
      try c.encode(try requiredValue(label, "label"), forKey: WorkflowKey("label"))
      try c.encodeIfPresent(kind, forKey: WorkflowKey("kind"))
    case "type":
      try c.encode(try requiredValue(label, "label"), forKey: WorkflowKey("label"))
      try c.encodeIfPresent(kind, forKey: WorkflowKey("kind"))
      try c.encode(try requiredValue(value, "value"), forKey: WorkflowKey("value"))
      try c.encode(try requiredValue(submit, "submit"), forKey: WorkflowKey("submit"))
    default:
      throw Problem("Workflow data has an unsupported action.")
    }
  }

  func actionValue() throws -> WorkflowAction {
    switch action {
    case "openApp":
      let clean = try nonEmpty(app, "app")
      return try WorkflowAction.openApp(clean).validated(parameters: [])
    case "search":
      return .search(try nonEmpty(query, "query"))
    case "url":
      let raw = try nonEmpty(url, "url")
      return try WorkflowAction.openURL(WorkflowValidation.url(raw)).validated(parameters: [])
    case "shortcut":
      return .shortcut(try nonEmpty(shortcut, "shortcut"))
    case "scroll":
      return .scroll(try nonEmpty(direction, "direction"))
    case "click":
      let labelValue = try nonEmpty(label, "label")
      let kindValue = try controlKind(kind)
      return .click(label: labelValue, kind: kindValue)
    case "type":
      let labelValue = try nonEmpty(label, "label")
      let kindValue = try controlKind(kind)
      let textValue = try nonEmpty(value, "value")
      let submitValue = try requiredValue(submit, "submit")
      return .type(label: labelValue, kind: kindValue, value: textValue, submit: submitValue)
    default:
      throw Problem("Workflow data has an unsupported action.")
    }
  }
}

private struct ScheduleFileDTO: Codable {
  var kind = ""
  var at: Date?
  var hour: Int?
  var minute: Int?
  var timeZone: String?
  var weekdays: [Int]?
  var seconds: Int?

  init() {}

  init(_ schedule: WorkflowSchedule) {
    switch schedule {
    case .once(let at):
      kind = "once"
      self.at = at
    case .daily(let hour, let minute, let timeZone):
      kind = "daily"
      self.hour = hour
      self.minute = minute
      self.timeZone = timeZone
    case .weekly(let weekdays, let hour, let minute, let timeZone):
      kind = "weekly"
      self.weekdays = weekdays
      self.hour = hour
      self.minute = minute
      self.timeZone = timeZone
    case .interval(let seconds):
      kind = "interval"
      self.seconds = seconds
    }
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WorkflowKey.self)
    kind = try c.decode(String.self, forKey: WorkflowKey("kind"))
    let keys = Set(c.allKeys.map(\.stringValue))
    switch kind {
    case "once":
      guard keys == ["kind", "at"] else { throw Problem("Schedule data has unexpected fields.") }
      at = try c.decode(Date.self, forKey: WorkflowKey("at"))
    case "daily":
      guard keys.subtracting(["timeZone"]).isSubset(of: ["kind", "hour", "minute"]),
        ["kind", "hour", "minute"].allSatisfy({ keys.contains($0) }),
        keys.isSubset(of: ["kind", "hour", "minute", "timeZone"])
      else { throw Problem("Schedule data has unexpected fields.") }
      hour = try c.decode(Int.self, forKey: WorkflowKey("hour"))
      minute = try c.decode(Int.self, forKey: WorkflowKey("minute"))
      timeZone = try c.decodeIfPresent(String.self, forKey: WorkflowKey("timeZone"))
    case "weekly":
      guard keys.isSubset(of: ["kind", "weekdays", "hour", "minute", "timeZone"]),
        ["kind", "weekdays", "hour", "minute"].allSatisfy({ keys.contains($0) })
      else { throw Problem("Schedule data has unexpected fields.") }
      weekdays = try c.decode([Int].self, forKey: WorkflowKey("weekdays"))
      hour = try c.decode(Int.self, forKey: WorkflowKey("hour"))
      minute = try c.decode(Int.self, forKey: WorkflowKey("minute"))
      timeZone = try c.decodeIfPresent(String.self, forKey: WorkflowKey("timeZone"))
    case "interval":
      guard keys == ["kind", "seconds"] else { throw Problem("Schedule data has unexpected fields.") }
      seconds = try c.decode(Int.self, forKey: WorkflowKey("seconds"))
    default:
      throw Problem("Schedule data has an unsupported kind.")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(kind, forKey: WorkflowKey("kind"))
    switch kind {
    case "once":
      try c.encode(try requiredValue(at, "at"), forKey: WorkflowKey("at"))
    case "daily":
      try c.encode(try requiredValue(hour, "hour"), forKey: WorkflowKey("hour"))
      try c.encode(try requiredValue(minute, "minute"), forKey: WorkflowKey("minute"))
      try c.encodeIfPresent(timeZone, forKey: WorkflowKey("timeZone"))
    case "weekly":
      try c.encode(try requiredValue(weekdays, "weekdays"), forKey: WorkflowKey("weekdays"))
      try c.encode(try requiredValue(hour, "hour"), forKey: WorkflowKey("hour"))
      try c.encode(try requiredValue(minute, "minute"), forKey: WorkflowKey("minute"))
      try c.encodeIfPresent(timeZone, forKey: WorkflowKey("timeZone"))
    case "interval":
      try c.encode(try requiredValue(seconds, "seconds"), forKey: WorkflowKey("seconds"))
    default:
      throw Problem("Schedule data has an unsupported kind.")
    }
  }

  func schedule() throws -> WorkflowSchedule {
    switch kind {
    case "once": return .once(try requiredValue(at, "at"))
    case "daily":
      return .daily(
        hour: try requiredValue(hour, "hour"), minute: try requiredValue(minute, "minute"), timeZone: timeZone)
    case "weekly":
      return .weekly(
        weekdays: try requiredValue(weekdays, "weekdays"), hour: try requiredValue(hour, "hour"),
        minute: try requiredValue(minute, "minute"), timeZone: timeZone)
    case "interval": return .interval(seconds: try requiredValue(seconds, "seconds"))
    default: throw Problem("Schedule data has an unsupported kind.")
    }
  }
}

private struct TriggerFileDTO: Codable {
  var trigger = ""
  var schedule: ScheduleFileDTO?
  var app: String?
  var path: String?
  var changes: [String]?
  var event: String?
  var calendarID: String?
  var titleContains: String?
  var explicitOptIn: Bool?

  init() {}

  init(_ trigger: WorkflowTrigger) {
    switch trigger {
    case .schedule(let schedule):
      self.trigger = "schedule"
      self.schedule = ScheduleFileDTO(schedule)
    case .appLaunch(let app):
      self.trigger = "appLaunch"
      self.app = app
    case .fileFolder(let path, let changes):
      self.trigger = "fileFolder"
      self.path = path
      self.changes = changes.map(\.rawValue)
    case .calendar(let event, let calendarID, let titleContains):
      self.trigger = "calendar"
      self.event = event.rawValue
      self.calendarID = calendarID
      self.titleContains = titleContains
    case .clipboardChange(let explicitOptIn):
      self.trigger = "clipboardChange"
      self.explicitOptIn = explicitOptIn
    }
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WorkflowKey.self)
    trigger = try c.decode(String.self, forKey: WorkflowKey("trigger"))
    let keys = Set(c.allKeys.map(\.stringValue))
    func check(_ required: Set<String>, _ optional: Set<String> = []) throws {
      guard required.isSubset(of: keys), keys.isSubset(of: required.union(optional)) else {
        throw Problem("Trigger data has unexpected or missing fields.")
      }
    }
    switch trigger {
    case "schedule":
      try check(["trigger", "schedule"])
      schedule = try c.decode(ScheduleFileDTO.self, forKey: WorkflowKey("schedule"))
    case "appLaunch":
      try check(["trigger", "app"])
      app = try c.decode(String.self, forKey: WorkflowKey("app"))
    case "fileFolder":
      try check(["trigger", "path", "changes"])
      path = try c.decode(String.self, forKey: WorkflowKey("path"))
      changes = try c.decode([String].self, forKey: WorkflowKey("changes"))
    case "calendar":
      try check(["trigger", "event"], ["calendarID", "titleContains"])
      event = try c.decode(String.self, forKey: WorkflowKey("event"))
      calendarID = try c.decodeIfPresent(String.self, forKey: WorkflowKey("calendarID"))
      titleContains = try c.decodeIfPresent(String.self, forKey: WorkflowKey("titleContains"))
    case "clipboardChange":
      try check(["trigger", "explicitOptIn"])
      explicitOptIn = try c.decode(Bool.self, forKey: WorkflowKey("explicitOptIn"))
    default:
      throw Problem("Trigger data has an unsupported kind.")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(trigger, forKey: WorkflowKey("trigger"))
    switch trigger {
    case "schedule":
      try c.encode(try requiredValue(schedule, "schedule"), forKey: WorkflowKey("schedule"))
    case "appLaunch":
      try c.encode(try requiredValue(app, "app"), forKey: WorkflowKey("app"))
    case "fileFolder":
      try c.encode(try requiredValue(path, "path"), forKey: WorkflowKey("path"))
      try c.encode(try requiredValue(changes, "changes"), forKey: WorkflowKey("changes"))
    case "calendar":
      try c.encode(try requiredValue(event, "event"), forKey: WorkflowKey("event"))
      try c.encodeIfPresent(calendarID, forKey: WorkflowKey("calendarID"))
      try c.encodeIfPresent(titleContains, forKey: WorkflowKey("titleContains"))
    case "clipboardChange":
      try c.encode(try requiredValue(explicitOptIn, "explicitOptIn"), forKey: WorkflowKey("explicitOptIn"))
    default:
      throw Problem("Trigger data has an unsupported kind.")
    }
  }

  func triggerValue() throws -> WorkflowTrigger {
    switch trigger {
    case "schedule":
      return .schedule(try requiredValue(schedule, "schedule").schedule())
    case "appLaunch":
      return .appLaunch(app: try nonEmpty(app, "app"))
    case "fileFolder":
      let changeKinds = try (try requiredValue(changes, "changes")).map { raw -> FileChangeKind in
        guard let kind = FileChangeKind(rawValue: raw) else {
          throw Problem("Trigger data has an unsupported file change.")
        }
        return kind
      }
      return .fileFolder(path: try nonEmpty(path, "path"), changes: changeKinds)
    case "calendar":
      guard let event = CalendarTriggerEvent(rawValue: try nonEmpty(event, "event")) else {
        throw Problem("Trigger data has an unsupported calendar event.")
      }
      return .calendar(event: event, calendarID: calendarID, titleContains: titleContains)
    case "clipboardChange":
      return .clipboardChange(explicitOptIn: try requiredValue(explicitOptIn, "explicitOptIn"))
    default:
      throw Problem("Trigger data has an unsupported kind.")
    }
  }
}

private struct WorkflowFileDTO: Codable {
  var id = UUID()
  var name = ""
  var target = ""
  var actions: [ActionFileDTO] = []
  var parameters: [ParameterFileDTO] = []
  var voiceAliases: [String] = []
  var triggers: [TriggerFileDTO] = []
  var notifications = ""
  var isEnabled = false
  var trust = ""
  var createdAt = Date()
  var updatedAt = Date()

  init() {}

  init(_ workflow: WorkflowDefinition) {
    id = workflow.id
    name = workflow.name
    target = workflow.target
    actions = workflow.actions.map { ActionFileDTO($0) }
    parameters = workflow.parameters.map { ParameterFileDTO($0) }
    voiceAliases = workflow.voiceAliases
    triggers = workflow.triggers.map { TriggerFileDTO($0) }
    notifications = workflow.notifications.rawValue
    isEnabled = workflow.isEnabled
    trust = workflow.trust.rawValue
    createdAt = workflow.createdAt
    updatedAt = workflow.updatedAt
  }

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(
      decoder,
      required: [
        "id", "name", "target", "actions", "parameters", "voiceAliases", "triggers",
        "notifications", "isEnabled", "trust", "createdAt", "updatedAt",
      ])
    id = try c.decode(UUID.self, forKey: WorkflowKey("id"))
    name = try c.decode(String.self, forKey: WorkflowKey("name"))
    target = try c.decode(String.self, forKey: WorkflowKey("target"))
    actions = try c.decode([ActionFileDTO].self, forKey: WorkflowKey("actions"))
    parameters = try c.decode([ParameterFileDTO].self, forKey: WorkflowKey("parameters"))
    voiceAliases = try c.decode([String].self, forKey: WorkflowKey("voiceAliases"))
    triggers = try c.decode([TriggerFileDTO].self, forKey: WorkflowKey("triggers"))
    notifications = try c.decode(String.self, forKey: WorkflowKey("notifications"))
    isEnabled = try c.decode(Bool.self, forKey: WorkflowKey("isEnabled"))
    trust = try c.decode(String.self, forKey: WorkflowKey("trust"))
    createdAt = try c.decode(Date.self, forKey: WorkflowKey("createdAt"))
    updatedAt = try c.decode(Date.self, forKey: WorkflowKey("updatedAt"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(id, forKey: WorkflowKey("id"))
    try c.encode(name, forKey: WorkflowKey("name"))
    try c.encode(target, forKey: WorkflowKey("target"))
    try c.encode(actions, forKey: WorkflowKey("actions"))
    try c.encode(parameters, forKey: WorkflowKey("parameters"))
    try c.encode(voiceAliases, forKey: WorkflowKey("voiceAliases"))
    try c.encode(triggers, forKey: WorkflowKey("triggers"))
    try c.encode(notifications, forKey: WorkflowKey("notifications"))
    try c.encode(isEnabled, forKey: WorkflowKey("isEnabled"))
    try c.encode(trust, forKey: WorkflowKey("trust"))
    try c.encode(createdAt, forKey: WorkflowKey("createdAt"))
    try c.encode(updatedAt, forKey: WorkflowKey("updatedAt"))
  }

  func workflow() throws -> WorkflowDefinition {
    guard let notifications = WorkflowNotificationPreference(rawValue: notifications) else {
      throw Problem("Workflow data has an unsupported notification setting.")
    }
    guard let trust = WorkflowTrust(rawValue: trust) else {
      throw Problem("Workflow data has an unsupported trust setting.")
    }
    return try WorkflowDefinition(
      id: id, name: name, target: target, actions: try actions.map { try $0.actionValue() },
      parameters: try parameters.map { try $0.parameter() }, voiceAliases: voiceAliases,
      triggers: try triggers.map { try $0.triggerValue() }, notifications: notifications,
      isEnabled: isEnabled, trust: trust, createdAt: createdAt, updatedAt: updatedAt
    ).validated()
  }
}

private struct QuicklinkActionFileDTO: Codable {
  var action = ""
  var workflowID: UUID?
  var url: String?
  var app: String?

  init() {}

  init(_ action: QuicklinkAction) {
    switch action {
    case .workflow(let id):
      self.action = "workflow"
      workflowID = id
    case .url(let url):
      self.action = "url"
      self.url = url.absoluteString
    case .openApp(let app):
      self.action = "openApp"
      self.app = app
    }
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: WorkflowKey.self)
    action = try c.decode(String.self, forKey: WorkflowKey("action"))
    let keys = Set(c.allKeys.map(\.stringValue))
    switch action {
    case "workflow":
      guard keys == ["action", "workflowID"] else {
        throw Problem("Quicklink data has unexpected fields.")
      }
      workflowID = try c.decode(UUID.self, forKey: WorkflowKey("workflowID"))
    case "url":
      guard keys == ["action", "url"] else {
        throw Problem("Quicklink data has unexpected fields.")
      }
      url = try c.decode(String.self, forKey: WorkflowKey("url"))
    case "openApp":
      guard keys == ["action", "app"] else {
        throw Problem("Quicklink data has unexpected fields.")
      }
      app = try c.decode(String.self, forKey: WorkflowKey("app"))
    default:
      throw Problem("Quicklink data has an unsupported action.")
    }
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(action, forKey: WorkflowKey("action"))
    switch action {
    case "workflow":
      try c.encode(try requiredValue(workflowID, "workflowID"), forKey: WorkflowKey("workflowID"))
    case "url":
      try c.encode(try requiredValue(url, "url"), forKey: WorkflowKey("url"))
    case "openApp":
      try c.encode(try requiredValue(app, "app"), forKey: WorkflowKey("app"))
    default:
      throw Problem("Quicklink data has an unsupported action.")
    }
  }

  func actionValue() throws -> QuicklinkAction {
    switch action {
    case "workflow": return .workflow(try requiredValue(workflowID, "workflowID"))
    case "url": return .url(try WorkflowValidation.url(try nonEmpty(url, "url")))
    case "openApp": return .openApp(try nonEmpty(app, "app"))
    default: throw Problem("Quicklink data has an unsupported action.")
    }
  }
}

private struct QuicklinkFileDTO: Codable {
  var id = UUID()
  var name = ""
  var phrase = ""
  var action = QuicklinkActionFileDTO()
  var isEnabled = false
  var trust = ""
  var createdAt = Date()
  var updatedAt = Date()

  init() {}

  init(_ quicklink: Quicklink) {
    id = quicklink.id
    name = quicklink.name
    phrase = quicklink.phrase
    action = QuicklinkActionFileDTO(quicklink.action)
    isEnabled = quicklink.isEnabled
    trust = quicklink.trust.rawValue
    createdAt = quicklink.createdAt
    updatedAt = quicklink.updatedAt
  }

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(
      decoder,
      required: ["id", "name", "phrase", "action", "isEnabled", "trust", "createdAt", "updatedAt"])
    id = try c.decode(UUID.self, forKey: WorkflowKey("id"))
    name = try c.decode(String.self, forKey: WorkflowKey("name"))
    phrase = try c.decode(String.self, forKey: WorkflowKey("phrase"))
    action = try c.decode(QuicklinkActionFileDTO.self, forKey: WorkflowKey("action"))
    isEnabled = try c.decode(Bool.self, forKey: WorkflowKey("isEnabled"))
    trust = try c.decode(String.self, forKey: WorkflowKey("trust"))
    createdAt = try c.decode(Date.self, forKey: WorkflowKey("createdAt"))
    updatedAt = try c.decode(Date.self, forKey: WorkflowKey("updatedAt"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(id, forKey: WorkflowKey("id"))
    try c.encode(name, forKey: WorkflowKey("name"))
    try c.encode(phrase, forKey: WorkflowKey("phrase"))
    try c.encode(action, forKey: WorkflowKey("action"))
    try c.encode(isEnabled, forKey: WorkflowKey("isEnabled"))
    try c.encode(trust, forKey: WorkflowKey("trust"))
    try c.encode(createdAt, forKey: WorkflowKey("createdAt"))
    try c.encode(updatedAt, forKey: WorkflowKey("updatedAt"))
  }

  func quicklink() throws -> Quicklink {
    guard let trust = WorkflowTrust(rawValue: trust) else {
      throw Problem("Quicklink data has an unsupported trust setting.")
    }
    return try Quicklink(
      id: id, name: name, phrase: phrase, action: try action.actionValue(), isEnabled: isEnabled,
      trust: trust, createdAt: createdAt, updatedAt: updatedAt
    ).validated()
  }
}

private struct LibraryEnvelopeDTO: Codable {
  var schemaVersion = 2
  var workflows: [WorkflowFileDTO] = []
  var quicklinks: [QuicklinkFileDTO] = []

  init() {}

  init(_ library: WorkflowLibrary) {
    workflows = library.workflows.map { WorkflowFileDTO($0) }
    quicklinks = library.quicklinks.map { QuicklinkFileDTO($0) }
  }

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(
      decoder, required: ["schemaVersion", "workflows", "quicklinks"])
    schemaVersion = try c.decode(Int.self, forKey: WorkflowKey("schemaVersion"))
    workflows = try c.decode([WorkflowFileDTO].self, forKey: WorkflowKey("workflows"))
    quicklinks = try c.decode([QuicklinkFileDTO].self, forKey: WorkflowKey("quicklinks"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(schemaVersion, forKey: WorkflowKey("schemaVersion"))
    try c.encode(workflows, forKey: WorkflowKey("workflows"))
    try c.encode(quicklinks, forKey: WorkflowKey("quicklinks"))
  }
}

private struct ShareEnvelopeDTO: Codable {
  var format = ""
  var version = 1
  var exportedAt = Date()
  var workflows: [WorkflowFileDTO] = []
  var quicklinks: [QuicklinkFileDTO] = []

  init() {}

  init(
    format: String, version: Int, exportedAt: Date, workflows: [WorkflowFileDTO],
    quicklinks: [QuicklinkFileDTO]
  ) {
    self.format = format
    self.version = version
    self.exportedAt = exportedAt
    self.workflows = workflows
    self.quicklinks = quicklinks
  }

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(
      decoder, required: ["format", "version", "exportedAt", "workflows", "quicklinks"])
    format = try c.decode(String.self, forKey: WorkflowKey("format"))
    version = try c.decode(Int.self, forKey: WorkflowKey("version"))
    exportedAt = try c.decode(Date.self, forKey: WorkflowKey("exportedAt"))
    workflows = try c.decode([WorkflowFileDTO].self, forKey: WorkflowKey("workflows"))
    quicklinks = try c.decode([QuicklinkFileDTO].self, forKey: WorkflowKey("quicklinks"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(format, forKey: WorkflowKey("format"))
    try c.encode(version, forKey: WorkflowKey("version"))
    try c.encode(exportedAt, forKey: WorkflowKey("exportedAt"))
    try c.encode(workflows, forKey: WorkflowKey("workflows"))
    try c.encode(quicklinks, forKey: WorkflowKey("quicklinks"))
  }
}

private struct LegacyStepDTO: Codable {
  let action: String
  let value: String

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(decoder, required: ["action", "value"])
    action = try c.decode(String.self, forKey: WorkflowKey("action"))
    value = try c.decode(String.self, forKey: WorkflowKey("value"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(action, forKey: WorkflowKey("action"))
    try c.encode(value, forKey: WorkflowKey("value"))
  }
}

private struct LegacyWorkflowDTO: Codable {
  let id: UUID
  let name: String
  let target: String
  let steps: [LegacyStepDTO]

  init(from decoder: Decoder) throws {
    let c = try checkedContainer(decoder, required: ["id", "name", "target", "steps"])
    id = try c.decode(UUID.self, forKey: WorkflowKey("id"))
    name = try c.decode(String.self, forKey: WorkflowKey("name"))
    target = try c.decode(String.self, forKey: WorkflowKey("target"))
    steps = try c.decode([LegacyStepDTO].self, forKey: WorkflowKey("steps"))
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: WorkflowKey.self)
    try c.encode(id, forKey: WorkflowKey("id"))
    try c.encode(name, forKey: WorkflowKey("name"))
    try c.encode(target, forKey: WorkflowKey("target"))
    try c.encode(steps, forKey: WorkflowKey("steps"))
  }

  func workflow() throws -> WorkflowDefinition {
    let actions: [WorkflowAction] = try steps.map { step in
      switch step.action {
      case "open": return .openApp(step.value)
      case "shortcut": return .shortcut(step.value)
      case "scroll": return .scroll(step.value)
      case "search": return .search(step.value)
      default: throw Problem("Unsupported workflow step.")
      }
    }
    return try WorkflowStore.legacyDefinition(
      id: id, name: name, target: target, actions: actions,
      createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0))
  }
}

enum WorkflowCoding {
  static func encodeLibrary(_ library: WorkflowLibrary) throws -> Data {
    let clean = try library.validated()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(LibraryEnvelopeDTO(clean))
  }

  static func decodeLibrary(_ data: Data) throws -> WorkflowLibrary {
    do {
      let whitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
      let first = data.first(where: { !whitespace.contains($0) })
      if first == UInt8(ascii: "[") {
        let legacy = try JSONDecoder().decode([LegacyWorkflowDTO].self, from: data)
        let workflows = try legacy.map { try $0.workflow() }
        return try WorkflowLibrary(workflows: workflows, quicklinks: []).validated()
      }
      let envelope = try JSONDecoder().decode(LibraryEnvelopeDTO.self, from: data)
      guard envelope.schemaVersion == 2 else {
        throw Problem("Unsupported workflow file version.")
      }
      let workflows = try envelope.workflows.map { try $0.workflow() }
      let quicklinks = try envelope.quicklinks.map { try $0.quicklink() }
      return try WorkflowLibrary(workflows: workflows, quicklinks: quicklinks).validated()
    } catch let problem as Problem {
      throw problem
    } catch {
      throw Problem("Saved workflows file is malformed.")
    }
  }
}

/// Result of decoding and validating an untrusted share before it is added to the store.
public struct WorkflowImportPreview: Equatable, Sendable {
  public let workflows: [WorkflowDefinition]
  public let quicklinks: [Quicklink]
  public let exportedAt: Date

  init(workflows: [WorkflowDefinition], quicklinks: [Quicklink], exportedAt: Date) {
    self.workflows = workflows
    self.quicklinks = quicklinks
    self.exportedAt = exportedAt
  }

  public var isEmpty: Bool { workflows.isEmpty && quicklinks.isEmpty }

  /// Safe review text: never includes parameter values, typed text or clipboard content.
  public var reviewLines: [String] {
    var lines: [String] = []
    for workflow in workflows {
      lines.append(
        "Workflow “\(workflow.name)” → \(workflow.target), \(workflow.actions.count) actions, \(workflow.parameters.count) parameters, \(workflow.triggers.count) triggers")
      for action in workflow.actions {
        lines.append("  • \(action.summary)")
      }
      if !workflow.voiceAliases.isEmpty {
        lines.append("  Voice phrases: \(workflow.voiceAliases.joined(separator: ", "))")
      }
      for trigger in workflow.triggers {
        lines.append("  Trigger: \(trigger.summary)")
      }
      lines.append("  Imported disabled and untrusted until you review and enable it.")
    }
    for quicklink in quicklinks {
      let destination: String
      switch quicklink.action {
      case .workflow: destination = "a workflow"
      case .url(let url): destination = url.host ?? "a website"
      case .openApp(let app): destination = app
      }
      lines.append(
        "Quicklink “\(quicklink.name)” (“\(quicklink.phrase)”) → \(destination). Imported disabled and untrusted.")
    }
    return lines
  }
}

public struct WorkflowImportResult: Equatable, Sendable {
  public let workflowIDs: [UUID]
  public let quicklinkIDs: [UUID]

  init(workflowIDs: [UUID], quicklinkIDs: [UUID]) {
    self.workflowIDs = workflowIDs
    self.quicklinkIDs = quicklinkIDs
  }
}

public enum WorkflowShareCodec {
  public static let format = "windwake.workflow.share"
  public static let version = 1
  public static let maximumBytes = 512 * 1024
  public static let maximumWorkflows = 40
  public static let maximumQuicklinks = 40

  public static func export(
    library: WorkflowLibrary,
    workflowIDs: [UUID]? = nil,
    includeQuicklinks: Bool = false,
    includeTriggers: Bool = false,
    now: Date = Date()
  ) throws -> Data {
    let clean = try library.validated()
    var selected: [WorkflowDefinition] = []
    if let workflowIDs {
      var seen = Set<UUID>()
      for id in workflowIDs where seen.insert(id).inserted {
        guard let workflow = clean.workflows.first(where: { $0.id == id }) else {
          throw Problem("A workflow to export was not found.")
        }
        guard workflow.trust != .untrustedImport else {
          throw Problem("Review an imported workflow before exporting it.")
        }
        selected.append(workflow)
      }
    } else {
      selected = clean.workflows.filter { $0.trust != .untrustedImport }
    }

    let selectedIDs = Set(selected.map(\.id))
    var selectedQuicklinks: [Quicklink] = []
    if includeQuicklinks {
      selectedQuicklinks = clean.quicklinks.filter { quicklink in
        guard quicklink.trust != .untrustedImport else { return false }
        switch quicklink.action {
        case .workflow(let id): return selectedIDs.contains(id)
        case .url(_), .openApp(_): return workflowIDs == nil
        }
      }
    }
    guard !selected.isEmpty || !selectedQuicklinks.isEmpty else {
      throw Problem("There is nothing to export.")
    }

    let exportedWorkflows = selected.map { workflow -> WorkflowFileDTO in
      var copy = workflow
      copy.trust = .local
      copy.parameters = copy.parameters.map { parameter in
        var cleanParameter = parameter
        if cleanParameter.isSensitive { cleanParameter.defaultValue = "" }
        return cleanParameter
      }
      if !includeTriggers { copy.triggers = [] }
      return WorkflowFileDTO(copy)
    }
    let exportedQuicklinks = selectedQuicklinks.map { quicklink -> QuicklinkFileDTO in
      var copy = quicklink
      copy.trust = .local
      return QuicklinkFileDTO(copy)
    }
    let envelope = ShareEnvelopeDTO(
      format: format, version: version, exportedAt: now, workflows: exportedWorkflows,
      quicklinks: exportedQuicklinks)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(envelope)
    guard data.count <= maximumBytes else {
      throw Problem("Exported workflow is too large.")
    }
    return data
  }

  public static func decodeImport(data: Data, now: Date = Date()) throws -> WorkflowImportPreview {
    guard data.count <= maximumBytes else {
      throw Problem("Workflow import is too large.")
    }
    let envelope: ShareEnvelopeDTO
    do {
      envelope = try JSONDecoder().decode(ShareEnvelopeDTO.self, from: data)
    } catch let problem as Problem {
      throw problem
    } catch {
      throw Problem("Workflow import is malformed.")
    }
    guard envelope.format == format else {
      throw Problem("This file is not a Windwake workflow share.")
    }
    guard envelope.version == version else {
      throw Problem("Unsupported workflow share version.")
    }
    guard envelope.workflows.count <= maximumWorkflows else {
      throw Problem("Workflow import has too many workflows.")
    }
    guard envelope.quicklinks.count <= maximumQuicklinks else {
      throw Problem("Workflow import has too many quicklinks.")
    }
    guard !envelope.workflows.isEmpty || !envelope.quicklinks.isEmpty else {
      throw Problem("Workflow import is empty.")
    }

    let rawWorkflows = try envelope.workflows.map { try $0.workflow() }
    var idMap: [UUID: UUID] = [:]
    for raw in rawWorkflows {
      guard idMap[raw.id] == nil else {
        throw Problem("Workflow import repeats a workflow ID.")
      }
      idMap[raw.id] = UUID()
    }
    var importedWorkflows: [WorkflowDefinition] = []
    for raw in rawWorkflows {
      let newID = try requiredValue(idMap[raw.id], "workflow ID")
      importedWorkflows.append(
        WorkflowDefinition(
          id: newID, name: raw.name, target: raw.target, actions: raw.actions,
          parameters: raw.parameters, voiceAliases: raw.voiceAliases, triggers: raw.triggers,
          notifications: raw.notifications, isEnabled: false, trust: .untrustedImport,
          createdAt: raw.createdAt, updatedAt: now))
    }

    let rawQuicklinks = try envelope.quicklinks.map { try $0.quicklink() }
    var seenQuicklinkIDs = Set<UUID>()
    var importedQuicklinks: [Quicklink] = []
    for raw in rawQuicklinks {
      guard seenQuicklinkIDs.insert(raw.id).inserted else {
        throw Problem("Workflow import repeats a quicklink ID.")
      }
      let action: QuicklinkAction
      switch raw.action {
      case .workflow(let oldID):
        guard let newID = idMap[oldID] else {
          throw Problem("Quicklink references a workflow that is not in this share.")
        }
        action = .workflow(newID)
      case .url(let url):
        action = .url(url)
      case .openApp(let app):
        action = .openApp(app)
      }
      importedQuicklinks.append(
        Quicklink(
          id: UUID(), name: raw.name, phrase: raw.phrase, action: action, isEnabled: false,
          trust: .untrustedImport, createdAt: raw.createdAt, updatedAt: now))
    }

    let clean = try WorkflowLibrary(
      workflows: importedWorkflows, quicklinks: importedQuicklinks
    ).validated()
    return WorkflowImportPreview(
      workflows: clean.workflows, quicklinks: clean.quicklinks, exportedAt: envelope.exportedAt)
  }
}
