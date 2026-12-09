//
//  EventKitStore.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import BridgeCore
import CoreLocation
@preconcurrency import EventKit
import Foundation

private let maxAlarmsPerReminder: Int = 10
private let maxRepeatRulesPerReminder: Int = 10

@MainActor
internal final class EventKitStore: ReminderStore {
  private let store: EKEventStore = EKEventStore()
  internal var authorized: Bool { EKEventStore.authorizationStatus(for: .reminder) == .fullAccess }

  /// The supplied closure must contain preparation only, never save/remove/commit.
  internal static func precommit<T>(_ prepare: () throws -> T) throws -> T {
    do { return try prepare() } catch {
      throw PrecommitRefusal(error as? BridgeFailure ?? .unavailable)
    }
  }

  // Completed reminders are not listed, so they never fill a page. The order
  // is stable and meaningful: due date, then title, then identifier. This is
  // nonisolated because EventKit invokes the fetch completion on its own
  // queue; an isolated closure there traps on the executor assertion.
  nonisolated private static func visibleOrder(_ rows: [EKReminder]) -> [String] {
    let visible: [EKReminder] = rows.filter { !$0.isCompleted }
    let ordered: [EKReminder] = visible.sorted { left, right in
      let leftDate: Date = left.dueDateComponents?.date ?? .distantFuture
      let rightDate: Date = right.dueDateComponents?.date ?? .distantFuture
      if leftDate != rightDate {
        return leftDate < rightDate
      }
      let leftTitle: String = left.title ?? ""
      let rightTitle: String = right.title ?? ""
      if leftTitle != rightTitle {
        return leftTitle < rightTitle
      }
      return left.calendarItemIdentifier < right.calendarItemIdentifier
    }
    return ordered.map(\.calendarItemIdentifier)
  }

  internal func connect() async throws {
    guard try await store.requestFullAccessToReminders() else { throw BridgeFailure.denied }
  }
  internal func lists() throws -> [ReminderList] {
    try access()
    return store.calendars(for: .reminder).map { calendar in
      ReminderList(
        id: calendar.calendarIdentifier,
        title: calendar.title,
        source: calendar.source.title,
        writable: calendar.allowsContentModifications
      )
    }
  }
  internal func reminderIDs(in list: String) async throws -> [String] {
    let calendar: EKCalendar = try calendar(list)
    let predicate: NSPredicate = store.predicateForReminders(in: [calendar])
    // The completion inherits this class's main actor isolation, but EventKit
    // invokes it on EventKit's own queue; an isolated inner closure there
    // traps on the executor assertion. All work lives in the nonisolated
    // helper, and the completion only resumes the continuation.
    let identifiers: [String] = try await withCheckedThrowingContinuation { continuation in
      store.fetchReminders(matching: predicate) { rows in
        guard let rows else {
          continuation.resume(throwing: BridgeFailure.unavailable)
          return
        }
        continuation.resume(returning: Self.visibleOrder(rows))
      }
    }
    try access()
    return identifiers
  }
  /// Read-only. The helper receives only the list this client may already read.
  internal func sectionLabels(in list: String, ids: [String]) async -> [String: SectionLabel] {
    guard let calendar = try? calendar(list), !calendar.source.sourceIdentifier.isEmpty else {
      return Dictionary(
        ids.map { ($0, SectionLabel.unavailable) }
      ) { first, _ in first }
    }
    return await SectionsReader.read(
      sourceID: calendar.source.sourceIdentifier,
      listID: calendar.calendarIdentifier,
      ids: ids
    )
  }
  internal func current(_ id: String) throws -> SharedReminder { snapshot(try object(id)) }
  internal func create(in list: String, fields: ReminderFields) throws -> SharedReminder {
    let item: EKReminder = try Self.precommit {
      let destination: EKCalendar = try writable(list)
      let item: EKReminder = EKReminder(eventStore: store)
      item.calendar = destination
      try apply(fields, to: item, preserving: nil)
      return item
    }
    do {
      try store.save(item, commit: true)
    } catch {
      item.reset()
      throw BridgeFailure.ambiguous
    }
    return snapshot(item)
  }
  internal func save(
    _ updated: SharedReminder, replacing base: SharedReminder
  ) throws -> SharedReminder {
    let (item, destination): (EKReminder, EKCalendar) = try Self.precommit {
      let item: EKReminder = try object(base.id)
      do {
        guard snapshot(item) == base else { throw BridgeFailure.conflict }
        _ = try writable(base.listID)
        let destination: EKCalendar = try writable(updated.listID)
        try apply(updated.fields, to: item, preserving: base)
        return (item, destination)
      } catch {
        item.reset()
        throw error
      }
    }
    do {
      if updated.listID != base.listID { item.calendar = destination }
      try store.save(item, commit: true)
    } catch {
      item.reset()
      throw BridgeFailure.ambiguous
    }
    return snapshot(item)
  }
  internal func remove(_ reminder: SharedReminder) throws {
    let item: EKReminder = try Self.precommit {
      let item: EKReminder = try object(reminder.id)
      guard snapshot(item) == reminder else { throw BridgeFailure.conflict }
      _ = try writable(reminder.listID)
      return item
    }
    do { try store.remove(item, commit: true) } catch { throw BridgeFailure.ambiguous }
    guard store.calendarItem(withIdentifier: reminder.id) == nil else {
      throw BridgeFailure.ambiguous
    }
  }

  private func access() throws { guard authorized else { throw BridgeFailure.unavailable } }
  private func calendar(_ id: String) throws -> EKCalendar {
    try access()
    guard
      let reminderCalendar = store.calendars(for: .reminder).first(where: { candidate in
        candidate.calendarIdentifier == id
      })
    else { throw BridgeFailure.denied }
    return reminderCalendar
  }
  private func writable(_ id: String) throws -> EKCalendar {
    let reminderCalendar: EKCalendar = try calendar(id)
    guard reminderCalendar.allowsContentModifications else { throw BridgeFailure.denied }
    return reminderCalendar
  }
  private func object(_ id: String) throws -> EKReminder {
    try access()
    guard let reminder = store.calendarItem(withIdentifier: id) as? EKReminder, reminder.refresh()
    else {
      throw BridgeFailure.denied
    }
    return reminder
  }
  internal func apply(
    _ fields: ReminderFields, to reminder: EKReminder, preserving base: SharedReminder?
  ) throws {
    // Unchanged advanced fields are not reconstructed, preserving unsupported patterns.
    var basic: ReminderFields = fields
    basic.repeats = []
    basic.alarms = []
    if fields.url == base?.fields.url {
      // An unchanged link was accepted by Reminders already; skip rechecking it.
      basic.url = nil
    }
    try basic.validate()
    // Validate every changed advanced field before touching the EventKit object.
    try validateAdvanced(fields, base: base)
    try applyAdvanced(fields, to: reminder, base: base)
    if base == nil || fields.title != base?.fields.title { reminder.title = fields.title }
    if base == nil || fields.notes != base?.fields.notes { reminder.notes = fields.notes }
    if base == nil || fields.url != base?.fields.url {
      reminder.url = fields.url.flatMap(URL.init(string:))
    }
    if base == nil || fields.location != base?.fields.location {
      reminder.location = fields.location
    }
    if base == nil || fields.priority != base?.fields.priority {
      reminder.priority = fields.priority
    }
    if fields.start != base?.fields.start {
      reminder.startDateComponents = components(fields.start)
    }
    if fields.due != base?.fields.due { reminder.dueDateComponents = components(fields.due) }
    if reminder.isCompleted != fields.completed { reminder.isCompleted = fields.completed }
  }

  deinit {
    // The wrapped EKEventStore releases itself; no teardown is required.
  }
}

// EventKit conversion helpers, split out of the class body.

// Validates every changed advanced field before the EventKit object is touched.
private func validateAdvanced(_ fields: ReminderFields, base: SharedReminder?) throws {
  if fields.alarms != base?.fields.alarms {
    guard fields.alarms.count <= maxAlarmsPerReminder else { throw BridgeFailure.invalid }
    guard base?.unsupportedAlarms != true else { throw BridgeFailure.invalid }
    for value in fields.alarms { try value.validate() }
  }
  if fields.repeats != base?.fields.repeats {
    guard fields.repeats.count <= maxRepeatRulesPerReminder else { throw BridgeFailure.invalid }
    for value in fields.repeats { try value.validate() }
  }
}

// Applies the changed advanced fields; unchanged ones are not reconstructed.
private func applyAdvanced(
  _ fields: ReminderFields, to reminder: EKReminder, base: SharedReminder?
) throws {
  if fields.alarms != base?.fields.alarms {
    reminder.alarms = fields.alarms.map(ekAlarm)
  }
  if fields.repeats != base?.fields.repeats {
    for value in fields.repeats { try value.validate() }
    reminder.recurrenceRules = try fields.repeats.map(ekRecurrenceRule)
  }
}
private func dateValue(_ dateComponents: DateComponents?) -> ReminderDate? {
  guard let dateComponents, let year = dateComponents.year,
    let month = dateComponents.month, let day = dateComponents.day
  else { return nil }
  return ReminderDate(
    year: year,
    month: month,
    day: day,
    hour: dateComponents.hour,
    minute: dateComponents.minute,
    timeZone: dateComponents.timeZone?.identifier
  )
}
private func components(_ value: ReminderDate?) -> DateComponents? {
  guard let value else {
    return nil
  }
  return DateComponents(
    calendar: Calendar(identifier: .gregorian),
    timeZone: value.timeZone.flatMap(TimeZone.init(identifier:)),
    year: value.year,
    month: value.month,
    day: value.day,
    hour: value.hour,
    minute: value.minute
  )
}
// The wire format exposes second-resolution ISO dates. Compare at the same
// resolution while leaving unchanged native alarms/rules untouched.
private func canonicalDate(_ date: Date) -> Date {
  Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
}
private func snapshot(_ reminder: EKReminder) -> SharedReminder {
  var fields: ReminderFields = ReminderFields(title: reminder.title ?? "")
  fields.notes = reminder.notes
  fields.url = reminder.url?.absoluteString
  fields.location = reminder.location
  fields.priority = reminder.priority
  fields.start = dateValue(reminder.startDateComponents)
  fields.due = dateValue(reminder.dueDateComponents)
  fields.completed = reminder.isCompleted
  var unsupported: Bool = false
  fields.alarms = (reminder.alarms ?? []).compactMap { alarm in
    alarmSnapshot(alarm, unsupported: &unsupported)
  }
  fields.repeats = (reminder.recurrenceRules ?? []).map(repeatSnapshot)
  return SharedReminder(
    id: reminder.calendarItemIdentifier,
    listID: reminder.calendar.calendarIdentifier,
    fields: fields,
    unsupportedAlarms: unsupported
  )
}
private func alarmSnapshot(_ alarm: EKAlarm, unsupported: inout Bool) -> ReminderAlarm? {
  guard alarm.type == .display || alarm.type == .audio else {
    unsupported = true
    return nil
  }
  // A custom sound is dropped by the plain snapshot below; refuse edits instead.
  if alarm.type == .audio, alarm.soundName != nil {
    unsupported = true
    return nil
  }
  if let location = alarm.structuredLocation {
    // A location without coordinates, no proximity setting, or a date combined
    // with a location cannot round-trip; refuse edits instead of rewriting the
    // alarm into a plainer one.
    guard let geo = location.geoLocation, alarm.proximity != .none, alarm.absoluteDate == nil
    else {
      unsupported = true
      return nil
    }
    return ReminderAlarm(
      absoluteDate: nil,
      relativeOffset: nil,
      latitude: geo.coordinate.latitude,
      longitude: geo.coordinate.longitude,
      radius: location.radius,
      proximity: alarm.proximity == .enter ? "enter" : "leave",
      label: location.title
    )
  }
  return ReminderAlarm(
    absoluteDate: alarm.absoluteDate.map(canonicalDate),
    relativeOffset: alarm.absoluteDate == nil ? alarm.relativeOffset : nil,
    latitude: nil,
    longitude: nil,
    radius: nil,
    proximity: nil,
    label: nil
  )
}
private func repeatSnapshot(_ rule: EKRecurrenceRule) -> ReminderRepeat {
  ReminderRepeat(
    frequency: ["daily", "weekly", "monthly", "yearly"][rule.frequency.rawValue],
    interval: rule.interval,
    daysOfWeek: rule.daysOfTheWeek?.map { day in
      RepeatDay(day: day.dayOfTheWeek.rawValue, week: day.weekNumber)
    } ?? [],
    daysOfMonth: rule.daysOfTheMonth?.map(\.intValue) ?? [],
    monthsOfYear: rule.monthsOfTheYear?.map(\.intValue) ?? [],
    weeksOfYear: rule.weeksOfTheYear?.map(\.intValue) ?? [],
    daysOfYear: rule.daysOfTheYear?.map(\.intValue) ?? [],
    positions: rule.setPositions?.map(\.intValue) ?? [],
    endDate: rule.recurrenceEnd?.endDate.map(canonicalDate),
    count: (rule.recurrenceEnd?.occurrenceCount ?? 0) > 0
      ? rule.recurrenceEnd?.occurrenceCount : nil,
    calendarIdentifier: rule.calendarIdentifier,
    firstDayOfWeek: rule.firstDayOfTheWeek
  )
}
private func ekAlarm(from value: ReminderAlarm) -> EKAlarm {
  let alarm: EKAlarm
  if let absolute = value.absoluteDate {
    alarm = EKAlarm(absoluteDate: absolute)
  } else {
    alarm = EKAlarm(relativeOffset: value.relativeOffset ?? 0)
  }
  if let lat = value.latitude, let lon = value.longitude {
    let location: EKStructuredLocation = EKStructuredLocation(
      title: value.label ?? "Location"
    )
    location.geoLocation = CLLocation(latitude: lat, longitude: lon)
    location.radius = value.radius ?? 0
    alarm.structuredLocation = location
    alarm.proximity = value.proximity == "enter" ? .enter : .leave
  }
  return alarm
}
private func ekRecurrenceRule(from value: ReminderRepeat) throws -> EKRecurrenceRule {
  guard
    let frequency: EKRecurrenceFrequency = [
      "daily": .daily, "weekly": .weekly, "monthly": .monthly, "yearly": .yearly,
    ][value.frequency]
  else { throw BridgeFailure.invalid }
  let end: EKRecurrenceEnd? =
    value.endDate.map(EKRecurrenceEnd.init(end:))
    ?? value.count.map(EKRecurrenceEnd.init(occurrenceCount:))
  return EKRecurrenceRule(
    recurrenceWith: frequency,
    interval: value.interval,
    daysOfTheWeek: try value.daysOfWeek.isEmpty
      ? nil
      : value.daysOfWeek.map { day in
        guard let weekday = EKWeekday(rawValue: day.day) else { throw BridgeFailure.invalid }
        return EKRecurrenceDayOfWeek(weekday, weekNumber: day.week)
      },
    // EventKit's EKRecurrenceRule declares these five parameters [NSNumber]?;
    // no Swift-value-type overload exists, so a code change cannot satisfy the rule.
    daysOfTheMonth: value.daysOfMonth.isEmpty
      ? nil
      // swiftlint:disable:next legacy_objc_type
      : value.daysOfMonth.map(NSNumber.init(value:)),
    monthsOfTheYear: value.monthsOfYear.isEmpty
      ? nil
      // swiftlint:disable:next legacy_objc_type
      : value.monthsOfYear.map(NSNumber.init(value:)),
    weeksOfTheYear: value.weeksOfYear.isEmpty
      ? nil
      // swiftlint:disable:next legacy_objc_type
      : value.weeksOfYear.map(NSNumber.init(value:)),
    daysOfTheYear: value.daysOfYear.isEmpty
      ? nil
      // swiftlint:disable:next legacy_objc_type
      : value.daysOfYear.map(NSNumber.init(value:)),
    setPositions: value.positions.isEmpty
      ? nil
      // swiftlint:disable:next legacy_objc_type
      : value.positions.map(NSNumber.init(value:)),
    end: end
  )
}
