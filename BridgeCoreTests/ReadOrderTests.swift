//
//  ReadOrderTests.swift
//  Arx
//
//  Created by David Solis on 12/8/26.
//

import Foundation
import Testing

@testable import BridgeCore

@MainActor
internal struct ReadOrderTests {
  @Test
  internal func readsOrderByDueDateWithCompletedLast() async throws {
    let fixture: SharingFixture = try SharingTests().setup(
      read: true,
      manage: true,
      delete: true,
      lists: [
        "inbox"
      ]
    )
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.rows.removeAll()
    var done: ReminderFields = ReminderFields(title: "Finished task")
    done.completed = true
    store.rows["done"] = SharedReminder(id: "done", listID: "inbox", fields: done)
    var later: ReminderFields = ReminderFields(title: "Later task")
    later.due = ReminderDate(year: 2_027, month: 1, day: 1)
    store.rows["later"] = SharedReminder(id: "later", listID: "inbox", fields: later)
    var sooner: ReminderFields = ReminderFields(title: "Sooner task")
    sooner.due = ReminderDate(year: 2_026, month: 6, day: 1)
    store.rows["sooner"] = SharedReminder(id: "sooner", listID: "inbox", fields: sooner)
    store.rows["plain"] = SharedReminder(
      id: "plain", listID: "inbox", fields: .init(title: "No due date")
    )
    // Completed reminders stay in the order, sorted last, so the browser can
    // still reopen them.
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(page.items.map(\.id) == ["sooner", "later", "plain", "done"])
  }
  @Test
  internal func completedBoundaryKeepsTheNextPage() async throws {
    let fixture: SharingFixture = try SharingTests().setup(
      read: true,
      manage: true,
      delete: true,
      lists: [
        "inbox"
      ]
    )
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.rows.removeAll()
    for index in 0..<105 {
      let id: String = String(format: "boundary-%06d", index)
      store.rows[id] = SharedReminder(id: id, listID: "inbox", fields: .init(title: id))
    }
    let first: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(first.items.count == 100)
    #expect(first.next != nil)
    // The page boundary is completed elsewhere before the next read. The
    // sealed sort key still locates the following page instead of skipping
    // ahead to the last one.
    store.rows[String(format: "boundary-%06d", 99)]?.fields.completed = true
    let next: ReminderPage = try await controller.read(token, list: "inbox", after: first.next)
    let tail: [String] = (100..<105).map { index in String(format: "boundary-%06d", index) }
    let want: [String] = tail + [String(format: "boundary-%06d", 99)]
    #expect(next.items.map(\.id) == want)
    #expect(next.items.last?.fields.completed == true)
    #expect(next.next == nil)
  }
}
