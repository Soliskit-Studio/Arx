//
//  SharingTests.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation
import Testing

@testable import BridgeCore

private let editedYear: Int = 2_030
private let editedMonth: Int = 1
private let editedStartDay: Int = 1
private let editedDueDay: Int = 2
private let editedDueHour: Int = 10
private let editedDueMinute: Int = 30
private let editedPriority: Int = 5
private let editedAlarmOffset: Double = -900
private let editedLatitude: Double = 37
private let editedLongitude: Double = -122
private let editedRadius: Double = 100
private let editedRepeatInterval: Int = 2
private let editedRepeatWeekday: Int = 2
private let editedRepeatWeek: Int = 0
private let editedRepeatCount: Int = 4

@MainActor
internal struct SharingTests {
  private func setupDefault() throws -> SharingFixture {
    try setup(
      read: true,
      manage: true,
      delete: true,
      lists: ["inbox", "weekend"]
    )
  }

  internal func setup(
    read: Bool,
    manage: Bool,
    delete: Bool,
    lists: Set<String>
  ) throws -> SharingFixture {
    let store: FixtureStore = FixtureStore()
    let sharing: SharingController = SharingController(store: FixtureStore())
    let controller: SharingController = SharingController(store: store)
    // Separate, unused controller proves grants are instance-local.
    #expect(sharing.clientInfo.isEmpty)
    try controller.start()
    var rights: ClientRights = ClientRights()
    rights.lists = lists
    rights.read = read
    rights.manage = manage
    rights.delete = delete
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Test client",
      rights: rights
    )
    let session: (token: String, csrf: String) = try controller.exchange(secret)
    return SharingFixture(
      store: store,
      controller: controller,
      token: session.token,
      csrf: session.csrf
    )
  }
  @Test
  internal func defaultNone() throws {
    let store: FixtureStore = FixtureStore()
    let sharing: SharingController = SharingController(store: FixtureStore())
    #expect(store.authorized)
    try sharing.start()
    let (_, secret): (UUID, String) = try sharing.pairClient(
      label: "Untrusted label",
      rights: ClientRights()
    )
    let session: (token: String, csrf: String) = try sharing.exchange(secret)
    #expect(throws: BridgeFailure.denied) { try sharing.sharedLists(session.token) }
  }
  @Test
  internal func selectedListsAndSourcePrivacy() throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: true,
      lists: [
        "inbox"
      ]
    )
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let lists: [ReminderList] = try controller.sharedLists(token)
    #expect(lists.map(\.id) == ["inbox"])
    #expect(lists[0].source.isEmpty)
  }
  @Test
  internal func unsharedAndMissingFailSame() async throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: true,
      lists: [
        "inbox"
      ]
    )
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    await #expect(throws: BridgeFailure.denied) {
      try await controller.read(token, list: "weekend")
    }
    await #expect(throws: BridgeFailure.denied) {
      try await controller.read(token, list: "missing")
    }
  }
  @Test
  internal func independentClients() throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: true,
      lists: [
        "inbox"
      ]
    )
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    var rights: ClientRights = ClientRights()
    rights.read = true
    rights.lists = ["weekend"]
    let (_, secret): (UUID, String) = try controller.pairClient(label: "Second", rights: rights)
    let other: (token: String, csrf: String) = try controller.exchange(secret)
    #expect(try controller.sharedLists(other.token).map(\.id) == ["weekend"])
    #expect(try controller.sharedLists(token).map(\.id) == ["inbox"])
  }
  @Test
  internal func pairingSingleUseAndThrottle() throws {
    let controller: SharingController = SharingController(store: FixtureStore())
    try controller.start()
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Client",
      rights: ClientRights()
    )
    _ = try controller.exchange(secret)
    #expect(throws: BridgeFailure.denied) { try controller.exchange(secret) }
    for _ in 0..<9 { #expect(throws: BridgeFailure.denied) { try controller.exchange("wrong") } }
    #expect(throws: BridgeFailure.rateLimited) { try controller.exchange("wrong") }
  }
  @Test
  internal func revocationAndRestart() throws {
    let fixture: SharingFixture = try setupDefault()
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    controller.revoke(controller.clientInfo[0].id)
    #expect(throws: BridgeFailure.denied) { try controller.sharedLists(token) }
    controller.stop()
    try controller.start()
    #expect(throws: BridgeFailure.denied) { try controller.sharedLists(token) }
  }
  @Test
  internal func noReadWithoutReadGrant() async throws {
    let fixture: SharingFixture = try setup(
      read: false,
      manage: false,
      delete: false,
      lists: ["inbox", "weekend"]
    )
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    await #expect(throws: BridgeFailure.denied) { try await controller.read(token, list: "inbox") }
  }
  @Test
  internal func revokeDuringFetch() async throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.beforeFetch = { controller.revoke(controller.clientInfo[0].id) }
    await #expect(throws: BridgeFailure.denied) { try await controller.read(token, list: "inbox") }
  }
  @Test
  internal func permissionLossDuringFetch() async throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.beforeFetch = { store.authorized = false }
    await #expect(throws: BridgeFailure.denied) { try await controller.read(token, list: "inbox") }
    #expect(controller.clientInfo.isEmpty)
  }
  @Test
  internal func moveOutDuringFetch() async throws {
    let fixture: SharingFixture = try setup(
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
    store.beforeFetch = { store.rows["book"]?.listID = "weekend" }
    #expect(try await controller.read(token, list: "inbox").items.isEmpty)
  }
  @Test
  internal func removedListFailsClosed() async throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.collections.removeAll { $0.id == "inbox" }
    store.collections.append(.init(id: "replacement", title: "Inbox"))
    await #expect(throws: BridgeFailure.denied) { try await controller.read(token, list: "inbox") }
    await #expect(throws: BridgeFailure.denied) {
      try await controller.read(token, list: "replacement")
    }
  }
  @Test
  internal func pagesTraverseMoreThan5000WithoutLossOrDuplicates() async throws {
    let fixture: SharingFixture = try setup(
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
    for index in 0..<5_107 {
      let id: String = String(format: "%06d", index)
      store.rows[id] = SharedReminder(id: id, listID: "inbox", fields: .init(title: id))
    }
    var after: String?
    var seen: [String] = []
    repeat {
      let page: ReminderPage = try await controller.read(token, list: "inbox", after: after)
      #expect(page.items.count <= 100)
      seen += page.items.map(\.id)
      after = page.next
    } while after != nil
    #expect(seen.count == 5_107)
    #expect(Set(seen).count == 5_107)
    #expect(seen == seen.sorted())
    let first: ReminderPage = try await controller.read(token, list: "inbox")
    let second: ReminderPage = try await controller.read(token, list: "inbox", after: first.next)
    let previous: ReminderPage = try await controller.read(
      token,
      list: "inbox",
      before: second.previous
    )
    #expect(previous.items == first.items)
    #expect(previous.previous == nil)
    await #expect(throws: BridgeFailure.denied) {
      try await controller.read(token, list: "weekend", after: first.next)
    }
    await #expect(throws: BridgeFailure.invalid) {
      try await controller.read(token, list: "inbox", after: "a", before: "z")
    }
    await #expect(throws: BridgeFailure.invalid) {
      try await controller.read(token, list: "inbox", after: String(repeating: "a", count: 8_193))
    }
    store.beforeFetch = { controller.revoke(controller.clientInfo[0].id) }
    await #expect(throws: BridgeFailure.denied) {
      try await controller.read(token, list: "inbox", after: first.next)
    }
  }
  @Test
  internal func readsOrderByDueDateWithCompletedLast() async throws {
    let fixture: SharingFixture = try setup(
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
    let fixture: SharingFixture = try setup(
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
  @Test
  internal func movedBoundaryDoesNotLeakThroughCursor() async throws {
    let fixture: SharingFixture = try setup(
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
      let id: String = String(format: "private-boundary-%06d", index)
      store.rows[id] = SharedReminder(id: id, listID: "inbox", fields: .init(title: id))
    }
    store.beforeFetch = {
      for index in 0..<100 {
        store.rows[String(format: "private-boundary-%06d", index)]?.listID = "weekend"
      }
    }
    let first: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(first.items.isEmpty)
    #expect(first.next != nil)
    let serialized: String = try #require(
      String(bytes: JSONEncoder().encode(first), encoding: .utf8)
    )
    #expect(!serialized.contains("private-boundary"))
    store.beforeFetch = nil
    let next: ReminderPage = try await controller.read(token, list: "inbox", after: first.next)
    #expect(next.items.count == 5)
    #expect(next.next == nil)
    await #expect(throws: BridgeFailure.invalid) {
      try await controller.read(token, list: "inbox", after: "forged")
    }
    var rights: ClientRights = ClientRights()
    rights.read = true
    rights.lists = ["inbox"]
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Other client",
      rights: rights
    )
    let other: (token: String, csrf: String) = try controller.exchange(secret)
    await #expect(throws: BridgeFailure.invalid) {
      try await controller.read(other.token, list: "inbox", after: first.next)
    }
  }
  @Test
  internal func overlappingReadsAreBounded() async throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.beforeFetch = {
      await #expect(throws: BridgeFailure.rateLimited) {
        try await controller.read(token, list: "inbox")
      }
    }
    #expect(try await controller.read(token, list: "inbox").items.count == 1)
    store.beforeFetch = nil
    #expect(try await controller.read(token, list: "inbox").items.count == 1)
  }
  @Test
  internal func createAndReplayNoDuplicate() throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let command: Mutation = Mutation(action: .create, listID: "inbox", fields: .init(title: "New"))
    let first: SharedReminder? = try controller.mutate(token, csrf: csrf, command: command)
    #expect(try controller.mutate(token, csrf: csrf, command: command) == first)
    #expect(store.rows.count == 3)
    var changed: Mutation = command
    changed.fields = .init(title: "Different")
    #expect(throws: WriteFailure(.conflict, outcome: .committed)) {
      try controller.mutate(token, csrf: csrf, command: changed)
    }
  }
  @Test
  internal func allBasicMutations() throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    var item: SharedReminder = try store.current("book")
    var fields: ReminderFields = editedFields(from: item)
    item = try verifyEdit(controller, token: token, csrf: csrf, item: item, fields: fields)
    fields.start = nil
    fields.due = nil
    fields.alarms = []
    fields.repeats = []
    item = try verifyEdit(controller, token: token, csrf: csrf, item: item, fields: fields)
    for action in [Mutation.Action.complete, .reopen] {
      item = try applyMutation(
        controller,
        token: token,
        csrf: csrf,
        command: .init(action: action, listID: item.listID, itemID: item.id, base: item)
      )
      #expect(item.fields.completed == (action == .complete))
    }
    item = try applyMutation(
      controller,
      token: token,
      csrf: csrf,
      command: .init(
        action: .move,
        listID: item.listID,
        itemID: item.id,
        base: item,
        destination: "weekend"
      )
    )
    #expect(item.listID == "weekend")
    try verifyDelete(controller, token: token, csrf: csrf, item: item, store: store)
  }
  @Test
  internal func unchangedUnsupportedRecurrenceIsPreserved() throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    var bookReminder: SharedReminder = try #require(store.rows["book"])
    bookReminder.fields.repeats = [
      .init(frequency: "monthly", interval: 1, calendarIdentifier: "hebrew", firstDayOfWeek: 2)
    ]
    store.rows["book"] = bookReminder
    let base: SharedReminder = try store.current("book")
    var fields: ReminderFields = base.fields
    fields.notes = "Only notes changed"
    let result: SharedReminder = try #require(
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .edit, listID: "inbox", itemID: "book", base: base, fields: fields)
      ))
    #expect(result.fields.repeats == base.fields.repeats)
    fields.repeats[0].interval = 2
    #expect(throws: WriteFailure(.invalid, outcome: .refused)) {
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .edit, listID: "inbox", itemID: "book", base: result, fields: fields)
      )
    }
  }
  @Test
  internal func csrfAndDeleteSeparate() throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: false,
      lists: ["inbox", "weekend"]
    )
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let item: SharedReminder = try store.current("book")
    let command: Mutation = Mutation(
      action: .delete,
      listID: "inbox",
      itemID: "book",
      base: item,
      confirmation: item.fields.title
    )
    #expect(throws: WriteFailure(.denied, outcome: .refused)) {
      try controller.mutate(token, csrf: csrf, command: command)
    }
    #expect(throws: WriteFailure(.denied, outcome: .unknown)) {
      try controller.mutate(
        token,
        csrf: "wrong",
        command: .init(action: .create, listID: "inbox", fields: .init(title: "Bad"))
      )
    }
    #expect(store.rows.count == 2)
  }
  @Test
  internal func deleteConfirmationRequired() throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let item: SharedReminder = try store.current("book")
    #expect(throws: WriteFailure(.invalid, outcome: .refused)) {
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(
          action: .delete,
          listID: "inbox",
          itemID: "book",
          base: item,
          confirmation: "wrong"
        )
      )
    }
    #expect(store.rows.count == 2)
  }
  @Test
  internal func writableBothEndsAndNoManage() throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: true,
      lists: ["inbox", "readonly"]
    )
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let item: SharedReminder = try store.current("book")
    #expect(throws: WriteFailure(.denied, outcome: .refused)) {
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(
          action: .move,
          listID: "inbox",
          itemID: "book",
          base: item,
          destination: "readonly"
        )
      )
    }
    let readonlyFixture: SharingFixture = try setup(
      read: true,
      manage: false,
      delete: true,
      lists: ["inbox", "weekend"]
    )
    let readonly: SharingController = readonlyFixture.controller
    let readonlyToken: String = readonlyFixture.token
    let readonlyCsrf: String = readonlyFixture.csrf
    #expect(throws: WriteFailure(.denied, outcome: .refused)) {
      try readonly.mutate(
        readonlyToken,
        csrf: readonlyCsrf,
        command: .init(action: .create, listID: "inbox", fields: .init(title: "No"))
      )
    }
  }
  @Test
  internal func staleEditsAndIDsFailClosed() throws {
    let fixture: SharingFixture = try setupDefault()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let base: SharedReminder = try store.current("book")
    var bookReminder: SharedReminder = try #require(store.rows["book"])
    bookReminder.fields.notes = "External edit"
    store.rows["book"] = bookReminder
    #expect(throws: WriteFailure(.conflict, outcome: .refused)) {
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(
          action: .edit,
          listID: "inbox",
          itemID: "book",
          base: base,
          fields: .init(title: "Overwrite")
        )
      )
    }
    store.rows.removeValue(forKey: "book")
    store.rows["new-id"] = .init(id: "new-id", listID: "inbox", fields: base.fields)
    #expect(throws: WriteFailure(.denied, outcome: .refused)) {
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(
          action: .delete,
          listID: "inbox",
          itemID: "book",
          base: base,
          confirmation: base.fields.title
        )
      )
    }
  }
  @Test
  internal func emptyAndStoreDeniedAreDifferent() async throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: true,
      lists: [
        "later"
      ]
    )
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    #expect(try await controller.read(token, list: "later").items.isEmpty)
    store.authorized = false
    await #expect(throws: BridgeFailure.denied) { try await controller.read(token, list: "later") }
  }
  @Test
  internal func originValidation() throws {
    _ = try BridgeConfiguration(origin: "https://bridge.example.com")
    for origin in [
      "http://example.com", "https://example.com/path", "https://a:b@example.com",
      "https://example.com?secret=a", "https://localhost",
    ] {
      #expect(throws: BridgeFailure.invalid) { try BridgeConfiguration(origin: origin) }
    }
  }
  @Test
  internal func replayAfterExternalMoveDoesNotDiscloseUnsharedContent() throws {
    let fixture: SharingFixture = try setup(
      read: true,
      manage: true,
      delete: true,
      lists: ["inbox"]
    )
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let command: Mutation = Mutation(
      action: .create,
      listID: "inbox",
      fields: .init(title: "Replay fixture")
    )
    let created: SharedReminder = try #require(
      try controller.mutate(token, csrf: csrf, command: command))
    var createdReminder: SharedReminder = try #require(store.rows[created.id])
    createdReminder.listID = "weekend"
    store.rows[created.id] = createdReminder
    #expect(throws: WriteFailure(.denied, outcome: .committed)) {
      try controller.mutate(token, csrf: csrf, command: command)
    }
  }
  @Test
  internal func rejectedCommandsDoNotConsumeUncertainStorage() throws {
    let fixture: SharingFixture = try setupDefault()
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    for _ in 0..<600 {
      #expect(throws: WriteFailure(.denied, outcome: .refused)) {
        try controller.mutate(token, csrf: csrf, command: .init(action: .edit, listID: "inbox"))
      }
    }
    #expect(
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .create, listID: "inbox", fields: .init(title: "Still usable"))
      )
        != nil)
  }
}

@MainActor
private func applyMutation(
  _ controller: SharingController, token: String, csrf: String, command: Mutation
) throws -> SharedReminder {
  try #require(try controller.mutate(token, csrf: csrf, command: command))
}

private func editedFields(from item: SharedReminder) -> ReminderFields {
  var fields: ReminderFields = item.fields
  fields.title = "Edited"
  fields.notes = "Notes"
  fields.priority = editedPriority
  fields.location = "Place"
  fields.url = "https://example.com"
  fields.start = .init(year: editedYear, month: editedMonth, day: editedStartDay)
  fields.due = .init(
    year: editedYear,
    month: editedMonth,
    day: editedDueDay,
    hour: editedDueHour,
    minute: editedDueMinute,
    timeZone: "America/Los_Angeles"
  )
  fields.alarms = [
    .init(relativeOffset: editedAlarmOffset),
    .init(
      latitude: editedLatitude, longitude: editedLongitude, radius: editedRadius, proximity: "enter"
    ),
  ]
  let editedRepeat: ReminderRepeat = .init(
    frequency: "weekly",
    interval: editedRepeatInterval,
    daysOfWeek: [.init(day: editedRepeatWeekday, week: editedRepeatWeek)],
    count: editedRepeatCount
  )
  fields.repeats = [editedRepeat]
  return fields
}

@MainActor
private func verifyEdit(
  _ controller: SharingController,
  token: String,
  csrf: String,
  item: SharedReminder,
  fields: ReminderFields
) throws -> SharedReminder {
  let updated: SharedReminder = try applyMutation(
    controller,
    token: token,
    csrf: csrf,
    command: .init(
      action: .edit,
      listID: item.listID,
      itemID: item.id,
      base: item,
      fields: fields
    )
  )
  #expect(updated.fields == fields)
  return updated
}

@MainActor
private func verifyDelete(
  _ controller: SharingController,
  token: String,
  csrf: String,
  item: SharedReminder,
  store: FixtureStore
) throws {
  let command: Mutation = Mutation(
    action: .delete,
    listID: item.listID,
    itemID: item.id,
    base: item,
    confirmation: item.fields.title
  )
  #expect(try controller.mutate(token, csrf: csrf, command: command) == nil)
  #expect(store.rows["book"] == nil)
}
