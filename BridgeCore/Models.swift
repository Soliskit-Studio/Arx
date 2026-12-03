//
//  Models.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation

private let maximumYear: Int = 9_999
private let monthsPerYear: Int = 12
private let maxDaysPerMonth: Int = 31
private let maxHour: Int = 23
private let maxMinute: Int = 59
private let maxRelativeOffsetSeconds: Double = 31_536_000  // One year; offsets look backward only.
private let maxLatitudeDegrees: Double = 90
private let maxLongitudeDegrees: Double = 180
private let maxRadiusMeters: Double = 100_000
private let maxLabelLength: Int = 256
private let maxRecurrenceInterval: Int = 999
private let maxRecurrenceCount: Int = 100_000
private let daysPerWeek: Int = 7
private let maxWeeksPerYear: Int = 53
private let maxDaysPerYear: Int = 366
private let maxRuleValues: Int = 366  // Longest by-day/by-position list in a repeat rule.
private let maxTitleLength: Int = 1_024
private let maxNotesLength: Int = 32_768
private let maxLocationLength: Int = 1_024
private let maxURLLength: Int = 2_048
private let maxPriority: Int = 9
private let maxAlarmsPerReminder: Int = 10
private let maxRepeatRulesPerReminder: Int = 10

public enum BridgeFailure: Error, Equatable, Sendable {
  case denied, invalid, conflict, unavailable, ambiguous, rateLimited, sessionFull, tooLarge
}

/// Only a store path proved to run before any persistent write may throw this.
public struct PrecommitRefusal: Error, Sendable {
  public let failure: BridgeFailure

  public init(_ failure: BridgeFailure) { self.failure = failure }
}
public enum WriteOutcome: String, Codable, Sendable { case refused, unknown, committed }
public struct WriteFailure: Error, Equatable, Sendable {
  public let failure: BridgeFailure
  public let outcome: WriteOutcome

  public init(_ failure: BridgeFailure, outcome: WriteOutcome) {
    self.failure = failure
    self.outcome = outcome
  }
}

public struct ReminderList: Codable, Identifiable, Equatable, Sendable {
  public var id: String
  public var title: String
  public var source: String
  public var writable: Bool

  public init(id: String, title: String, source: String = "", writable: Bool = true) {
    self.id = id
    self.title = title
    self.source = source
    self.writable = writable
  }
}

public struct ReminderDate: Codable, Equatable, Sendable {
  public var year: Int
  public var month: Int
  public var day: Int
  public var hour: Int?
  public var minute: Int?
  public var timeZone: String?

  public init(
    year: Int, month: Int, day: Int, hour: Int? = nil, minute: Int? = nil, timeZone: String? = nil
  ) {
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.timeZone = timeZone
  }
  public func validate() throws {
    guard (1...maximumYear).contains(year), (1...monthsPerYear).contains(month),
      (1...maxDaysPerMonth).contains(day),
      (hour == nil) == (minute == nil), hour.map({ (0...maxHour).contains($0) }) ?? true,
      minute.map({ (0...maxMinute).contains($0) }) ?? true,
      timeZone.map({ TimeZone(identifier: $0) != nil }) ?? true
    else { throw BridgeFailure.invalid }
    var calendar: Calendar = Calendar(identifier: .gregorian)
    guard let gmtTimeZone = TimeZone(secondsFromGMT: 0) else { throw BridgeFailure.invalid }
    calendar.timeZone = gmtTimeZone
    let parts: DateComponents = DateComponents(year: year, month: month, day: day)
    guard let date = calendar.date(from: parts),
      calendar.dateComponents([.year, .month, .day], from: date) == parts
    else { throw BridgeFailure.invalid }
  }
}

public struct ReminderAlarm: Codable, Equatable, Sendable {
  public var absoluteDate: Date?
  public var relativeOffset: Double?
  public var latitude: Double?
  public var longitude: Double?
  public var radius: Double?
  public var proximity: String?
  public var label: String?

  public init(
    absoluteDate: Date? = nil,
    relativeOffset: Double? = nil,
    latitude: Double? = nil,
    longitude: Double? = nil,
    radius: Double? = nil,
    proximity: String? = nil,
    label: String? = nil
  ) {
    self.absoluteDate = absoluteDate
    self.relativeOffset = relativeOffset
    self.latitude = latitude
    self.longitude = longitude
    self.radius = radius
    self.proximity = proximity
    self.label = label
  }
  public func validate() throws {
    let geo: Bool = latitude != nil || longitude != nil || proximity != nil || radius != nil
    guard [absoluteDate != nil, relativeOffset != nil, geo].filter({ $0 }).count == 1 else {
      throw BridgeFailure.invalid
    }
    if let offset = relativeOffset {
      guard offset.isFinite, (-maxRelativeOffsetSeconds...0).contains(offset) else {
        throw BridgeFailure.invalid
      }
    }
    if geo {
      guard let lat = latitude, let lon = longitude, let radius = radius, let proximity = proximity,
        lat.isFinite, lon.isFinite, radius.isFinite,
        (-maxLatitudeDegrees...maxLatitudeDegrees).contains(lat),
        (-maxLongitudeDegrees...maxLongitudeDegrees).contains(lon),
        (0...maxRadiusMeters).contains(radius), ["enter", "leave"].contains(proximity)
      else { throw BridgeFailure.invalid }
    }
    guard (label?.count ?? 0) <= maxLabelLength else { throw BridgeFailure.invalid }
  }
}

public struct RepeatDay: Codable, Equatable, Sendable {
  public var day: Int
  public var week: Int

  public init(day: Int, week: Int) {
    self.day = day
    self.week = week
  }
}
public struct ReminderRepeat: Codable, Equatable, Sendable {
  public var frequency: String
  public var interval: Int
  public var daysOfWeek: [RepeatDay]?
  public var daysOfMonth: [Int]?
  public var monthsOfYear: [Int]?
  public var weeksOfYear: [Int]?
  public var daysOfYear: [Int]?
  public var positions: [Int]?
  public var endDate: Date?
  public var count: Int?
  public var calendarIdentifier: String?
  public var firstDayOfWeek: Int?

  public init(
    frequency: String,
    interval: Int,
    daysOfWeek: [RepeatDay]? = nil,
    daysOfMonth: [Int]? = nil,
    monthsOfYear: [Int]? = nil,
    weeksOfYear: [Int]? = nil,
    daysOfYear: [Int]? = nil,
    positions: [Int]? = nil,
    endDate: Date? = nil,
    count: Int? = nil,
    calendarIdentifier: String? = nil,
    firstDayOfWeek: Int? = nil
  ) {
    self.frequency = frequency
    self.interval = interval
    self.daysOfWeek = daysOfWeek
    self.daysOfMonth = daysOfMonth
    self.monthsOfYear = monthsOfYear
    self.weeksOfYear = weeksOfYear
    self.daysOfYear = daysOfYear
    self.positions = positions
    self.endDate = endDate
    self.count = count
    self.calendarIdentifier = calendarIdentifier
    self.firstDayOfWeek = firstDayOfWeek
  }
  public func validate() throws {
    guard ["daily", "weekly", "monthly", "yearly"].contains(frequency),
      (1...maxRecurrenceInterval).contains(interval),
      !(count != nil && endDate != nil),
      count.map({ (1...maxRecurrenceCount).contains($0) }) ?? true,
      calendarIdentifier == nil || calendarIdentifier == "gregorian",
      firstDayOfWeek == nil || firstDayOfWeek == 0, (daysOfWeek?.count ?? 0) <= 100,
      daysOfWeek?.allSatisfy({ dayOfWeek in
        (1...daysPerWeek).contains(dayOfWeek.day)
          && (-maxWeeksPerYear...maxWeeksPerYear).contains(dayOfWeek.week)
      }) ?? true
    else { throw BridgeFailure.invalid }
    for (values, limit) in [
      (daysOfMonth, maxDaysPerMonth), (monthsOfYear, monthsPerYear),
      (weeksOfYear, maxWeeksPerYear),
      (daysOfYear, maxDaysPerYear), (positions, maxDaysPerYear),
    ] {
      guard (values?.count ?? 0) <= maxRuleValues,
        values?.allSatisfy({ $0 != 0 && (-limit...limit).contains($0) }) ?? true
      else { throw BridgeFailure.invalid }
    }
    guard monthsOfYear?.allSatisfy({ $0 > 0 }) ?? true else { throw BridgeFailure.invalid }
  }
}

public struct ReminderFields: Codable, Equatable, Sendable {
  public var title: String = ""
  public var notes: String?
  public var url: String?
  public var location: String?
  public var priority: Int = 0
  public var start: ReminderDate?
  public var due: ReminderDate?
  public var completed: Bool = false
  public var alarms: [ReminderAlarm] = []
  public var repeats: [ReminderRepeat] = []

  public init(title: String = "") { self.title = title }
  public func validate() throws {
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      title.count <= maxTitleLength,
      (notes?.count ?? 0) <= maxNotesLength, (location?.count ?? 0) <= maxLocationLength,
      (url?.count ?? 0) <= maxURLLength, (0...maxPriority).contains(priority),
      alarms.count <= maxAlarmsPerReminder,
      repeats.count <= maxRepeatRulesPerReminder
    else { throw BridgeFailure.invalid }
    if let url {
      guard let urlValue = URL(string: url),
        ["http", "https"].contains(urlValue.scheme?.lowercased() ?? ""),
        urlValue.host != nil, urlValue.user == nil, urlValue.password == nil
      else { throw BridgeFailure.invalid }
    }
    try start?.validate()
    try due?.validate()
    for alarm in alarms { try alarm.validate() }
    for rule in repeats { try rule.validate() }
  }
}

public struct SharedReminder: Codable, Identifiable, Equatable, Sendable {
  public var id: String
  public var listID: String
  public var fields: ReminderFields
  public var unsupportedAlarms: Bool = false

  public init(id: String, listID: String, fields: ReminderFields, unsupportedAlarms: Bool = false) {
    self.id = id
    self.listID = listID
    self.fields = fields
    self.unsupportedAlarms = unsupportedAlarms
  }
}

public struct ClientRights: Codable, Equatable, Sendable {
  public var lists: Set<String> = []
  public var read: Bool = false
  public var manage: Bool = false
  public var delete: Bool = false

  public init() {}
}

public struct ClientInfo: Identifiable, Equatable, Sendable {
  public var id: UUID
  public var label: String
  public var rights: ClientRights
  public var paired: Bool
}

public struct Mutation: Codable, Sendable {
  public enum Action: String, Codable, Sendable {
    case create, edit, move, complete, reopen, delete
  }

  public var operationID: UUID
  public var action: Action
  public var listID: String
  public var itemID: String?
  public var base: SharedReminder?
  public var fields: ReminderFields?
  public var destination: String?
  public var confirmation: String?

  public init(
    operationID: UUID = UUID(),
    action: Action,
    listID: String,
    itemID: String? = nil,
    base: SharedReminder? = nil,
    fields: ReminderFields? = nil,
    destination: String? = nil,
    confirmation: String? = nil
  ) {
    self.operationID = operationID
    self.action = action
    self.listID = listID
    self.itemID = itemID
    self.base = base
    self.fields = fields
    self.destination = destination
    self.confirmation = confirmation
  }
}

/// Read-only section membership for one reminder. Exactly one of `name` and
/// `unknownReason` is set. A failed or unverifiable lookup is always Unknown,
/// never an absence of a section.
public struct SectionLabel: Codable, Equatable, Sendable {
  public static let unavailable: SectionLabel = Self.unknown("section reading unavailable")

  public var name: String?
  public var unknownReason: String?

  public static func named(_ name: String) -> Self { .init(name: name, unknownReason: nil) }
  public static func unknown(_ reason: String) -> Self {
    .init(name: nil, unknownReason: reason)
  }
}

public struct ReminderPage: Codable, Sendable {
  /// Section names are read only for lists up to this many reminders, matching the
  /// native helper's own whole-list bound. Larger lists read as Unknown.
  public static let sectionReadLimit: Int = 200
  public var items: [SharedReminder]
  /// Section label per reminder id on this page. Kept apart from `SharedReminder`
  /// so edit bases and mutations are unchanged by section reading.
  public var sections: [String: SectionLabel] = [:]
  public var next: String?
  public var previous: String?
}

@MainActor
public protocol ReminderStore: AnyObject {
  var authorized: Bool { get }

  func lists() throws -> [ReminderList]
  func reminderIDs(in list: String) async throws -> [String]
  func current(_ id: String) throws -> SharedReminder
  func create(in list: String, fields: ReminderFields) throws -> SharedReminder
  func save(_ item: SharedReminder, replacing base: SharedReminder) throws -> SharedReminder
  func remove(_ item: SharedReminder) throws
  /// Read-only section labels for reminders already read from `list`. A store that
  /// cannot read sections answers Unknown for every id. Never writes.
  func sectionLabels(in list: String, ids: [String]) async -> [String: SectionLabel]
}

extension ReminderStore {
  public func sectionLabels(in _: String, ids: [String]) -> [String: SectionLabel] {
    Dictionary(ids.map { ($0, SectionLabel.unavailable) }) { first, _ in first }
  }
}
