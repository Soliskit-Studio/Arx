import Foundation
import Testing

@testable import BridgeCore

@MainActor
internal final class OutcomeStore: ReminderStore {
  internal let fixture: FixtureStore = FixtureStore()
  internal var mode: String = "normal"
  internal var writes: Int = 0
  internal var authorized: Bool { fixture.authorized }

  internal func lists() throws -> [ReminderList] { try fixture.lists() }
  internal func reminderIDs(in list: String) async throws -> [String] {
    try await fixture.reminderIDs(in: list)
  }
  internal func current(_ id: String) throws -> SharedReminder { try fixture.current(id) }
  internal func create(in list: String, fields: ReminderFields) throws -> SharedReminder {
    if mode == "refuse" { throw PrecommitRefusal(.denied) }
    writes += 1
    let item: SharedReminder = try fixture.create(in: list, fields: fields)
    if mode == "throw-after-write" { throw BridgeFailure.denied }
    return item
  }
  internal func save(
    _ item: SharedReminder, replacing base: SharedReminder
  ) throws -> SharedReminder {
    try fixture.save(item, replacing: base)
  }
  internal func remove(_ item: SharedReminder) throws { try fixture.remove(item) }

  deinit {
    // The wrapped fixture releases itself; no teardown is required.
  }
}
