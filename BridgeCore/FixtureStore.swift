//
//  FixtureStore.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation

@preconcurrency
@MainActor
public final class FixtureStore: ReminderStore {
  public var authorized: Bool = true
  public var collections: [ReminderList] = [
    .init(id: "inbox", title: "Inbox", source: "Fixture account"),
    .init(id: "weekend", title: "Weekend", source: "Fixture account"),
    .init(id: "later", title: "Later", source: "Fixture account"),
    .init(id: "readonly", title: "Read-only list", writable: false),
  ]
  public var rows: [String: SharedReminder] = [
    "book": .init(id: "book", listID: "inbox", fields: .init(title: "Return the library book")),
    "walk": .init(id: "walk", listID: "weekend", fields: .init(title: "Plan a walk")),
  ]
  /// Fixture section labels by reminder id. Reminders without an entry read as Unknown.
  public var sectionLabelsByID: [String: SectionLabel] = [:]
  /// Number of section reads requested, for tests of the read bound.
  public private(set) var sectionReadCount: Int = 0
  public var beforeFetch: (@MainActor () async -> Void)?

  public init() {
    // Fixture state starts from the defaults above.
  }
  public func lists() throws -> [ReminderList] {
    guard authorized else { throw BridgeFailure.unavailable }
    return collections
  }
  /// Completed reminders are not listed, so they never fill a page. The order is
  /// stable and meaningful: due date, then title, then identifier.
  public func reminderIDs(in list: String) async -> [String] {
    let visible: [SharedReminder] = rows.values.filter { row in
      row.listID == list && !row.fields.completed
    }
    let ordered: [SharedReminder] = visible.sorted { left, right in
      let leftDate: Date = dueSortDate(left.fields.due)
      let rightDate: Date = dueSortDate(right.fields.due)
      if leftDate != rightDate {
        return leftDate < rightDate
      }
      if left.fields.title != right.fields.title {
        return left.fields.title < right.fields.title
      }
      return left.id < right.id
    }
    await beforeFetch?()
    return ordered.map(\.id)
  }
  public func sectionLabels(in _: String, ids: [String]) -> [String: SectionLabel] {
    sectionReadCount += 1
    let pairs: [(String, SectionLabel)] = ids.map { ($0, sectionLabelsByID[$0] ?? .unavailable) }
    return Dictionary(pairs) { first, _ in first }
  }
  public func current(_ id: String) throws -> SharedReminder {
    guard authorized, let item = rows[id] else { throw BridgeFailure.denied }
    return item
  }
  public func create(in list: String, fields: ReminderFields) throws -> SharedReminder {
    do {
      try writable(list)
      try fields.validate()
    } catch { throw PrecommitRefusal(error as? BridgeFailure ?? .unavailable) }
    let item: SharedReminder = SharedReminder(id: UUID().uuidString, listID: list, fields: fields)
    rows[item.id] = item
    return item
  }
  public func save(
    _ item: SharedReminder, replacing base: SharedReminder
  ) throws -> SharedReminder {
    do {
      guard try current(base.id) == base else { throw BridgeFailure.conflict }
      try writable(base.listID)
      try writable(item.listID)
    } catch { throw PrecommitRefusal(error as? BridgeFailure ?? .unavailable) }
    rows[item.id] = item
    return item
  }
  public func remove(_ item: SharedReminder) throws {
    do {
      guard try current(item.id) == item else { throw BridgeFailure.conflict }
      try writable(item.listID)
    } catch { throw PrecommitRefusal(error as? BridgeFailure ?? .unavailable) }
    rows.removeValue(forKey: item.id)
  }
  private func writable(_ id: String) throws {
    guard authorized, collections.contains(where: { $0.id == id && $0.writable }) else {
      throw BridgeFailure.denied
    }
  }

  deinit {
    // Fixture rows are value types; no teardown is required.
  }
}

// Due dates order first; reminders without one sort last.
private func dueSortDate(_ date: ReminderDate?) -> Date {
  guard let date else {
    return .distantFuture
  }
  var components: DateComponents = DateComponents()
  components.year = date.year
  components.month = date.month
  components.day = date.day
  components.hour = date.hour ?? 0
  components.minute = date.minute ?? 0
  components.timeZone = TimeZone(secondsFromGMT: 0)
  return Calendar(identifier: .gregorian).date(from: components) ?? .distantFuture
}
