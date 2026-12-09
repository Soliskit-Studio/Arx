//
//  SectionsReadTests.swift
//  Arx
//
//  Created by David Solis on 11/27/26.
//

import Foundation
import Testing

@testable import BridgeCore

@MainActor
internal struct SectionsReadTests {
  internal func setup(lists: Set<String>) throws -> SectionsFixture {
    let store: FixtureStore = FixtureStore()
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    var rights: ClientRights = ClientRights()
    rights.lists = lists
    rights.read = true
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Section reader",
      rights: rights
    )
    let session: (token: String, csrf: String) = try controller.exchange(secret)
    return SectionsFixture(store: store, controller: controller, token: session.token)
  }

  @Test
  internal func namedAndUnknownLabelsTravelWithThePage() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.rows["a"] = .init(id: "a", listID: "inbox", fields: .init(title: "A"))
    store.rows["b"] = .init(id: "b", listID: "inbox", fields: .init(title: "B"))
    store.sectionLabelsByID = [
      "book": .named("Alpha"),
      "a": .unknown("provider reported no section"),
    ]
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(Set(page.items.map(\.id)) == ["book", "a", "b"])
    #expect(page.sections["book"] == .named("Alpha"))
    #expect(page.sections["a"] == .unknown("provider reported no section"))
    // A reminder with no label from the store is Unknown, never an empty answer.
    #expect(page.sections["b"] == .unavailable)
    #expect(page.sections.count == page.items.count)
  }

  @Test
  internal func aStoreWithoutSectionReadingAnswersUnknownForEveryReminder() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(!page.items.isEmpty)
    for item in page.items { #expect(page.sections[item.id] == .unavailable) }
    #expect(SectionLabel.unavailable.name == nil)
    #expect(SectionLabel.unavailable.unknownReason != nil)
  }

  @Test
  internal func labelsOnlyDescribeRemindersOnTheReturnedPage() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.sectionLabelsByID = ["book": .named("Alpha"), "walk": .named("Bravo")]
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    // "walk" belongs to another list, so its label never leaks into this page.
    #expect(page.sections.keys.sorted() == ["book"])
  }

  @Test
  internal func listsOverTheReadLimitAreUnknownWithoutStartingARead() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    for index in 0..<ReminderPage.sectionReadLimit {
      let id: String = String(format: "r-%03d", index)
      store.rows[id] = .init(id: id, listID: "inbox", fields: .init(title: id))
    }
    // "book" plus the added rows is one over the limit.
    store.sectionLabelsByID["book"] = .named("Alpha")
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(page.items.count == 100)
    #expect(store.sectionReadCount == 0)
    #expect(page.sections.count == page.items.count)
    #expect(page.sections.values.allSatisfy { $0.name == nil && $0.unknownReason != nil })
  }

  @Test
  internal func aListAtTheLimitIsStillRead() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    for index in 0..<(ReminderPage.sectionReadLimit - 1) {
      let id: String = String(format: "r-%03d", index)
      store.rows[id] = .init(id: id, listID: "inbox", fields: .init(title: id))
    }
    _ = try await controller.read(token, list: "inbox")
    #expect(store.sectionReadCount == 1)
  }

  @Test
  internal func completedRemindersDoNotCountTowardTheReadLimit() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    // "book" plus the added incomplete rows is exactly at the limit; the
    // completed rows on top would overflow it if they still counted.
    for index in 0..<(ReminderPage.sectionReadLimit - 1) {
      let id: String = String(format: "r-%03d", index)
      store.rows[id] = .init(id: id, listID: "inbox", fields: .init(title: id))
    }
    for index in 0..<50 {
      let id: String = String(format: "done-%03d", index)
      var fields: ReminderFields = ReminderFields(title: id)
      fields.completed = true
      store.rows[id] = .init(id: id, listID: "inbox", fields: fields)
    }
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    #expect(store.sectionReadCount == 1)
    #expect(page.items.count == 100)
  }

  @Test
  internal func wireShapeIsNameOrReasonAndPageDecodes() async throws {
    let fixture: SectionsFixture = try setup(lists: ["inbox"])
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    store.sectionLabelsByID = ["book": .named("Alpha")]
    let page: ReminderPage = try await controller.read(token, list: "inbox")
    let encoder: JSONEncoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let data: Data = try encoder.encode(page)
    let object: [String: Any] = try #require(
      try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let sections: [String: [String: Any]] = try #require(
      object["sections"] as? [String: [String: Any]])
    #expect(sections["book"]?["name"] as? String == "Alpha")
    #expect(sections["book"]?["unknownReason"] == nil)
    let decoded: ReminderPage = try JSONDecoder().decode(ReminderPage.self, from: data)
    #expect(decoded.sections["book"] == .named("Alpha"))
  }

  @Test
  internal func sectionReadingAddsNoWritePath() throws {
    // Edit bases and mutation bodies carry no section data.
    let item: SharedReminder = SharedReminder(id: "x", listID: "inbox", fields: .init(title: "X"))
    let itemJSON: String = try #require(
      String(bytes: JSONEncoder().encode(item), encoding: .utf8)
    )
    #expect(!itemJSON.localizedCaseInsensitiveContains("section"))
    let mutation: Mutation = Mutation(
      action: .edit,
      listID: "inbox",
      itemID: "x",
      base: item,
      fields: item.fields
    )
    let mutationJSON: String = try #require(
      String(bytes: JSONEncoder().encode(mutation), encoding: .utf8)
    )
    #expect(!mutationJSON.localizedCaseInsensitiveContains("section"))
    // The only actions are the existing six; none moves a reminder between sections.
    let actions: Set<String> = ["create", "edit", "move", "complete", "reopen", "delete"]
    for action in actions { #expect(Mutation.Action(rawValue: action) != nil) }
    #expect(Mutation.Action(rawValue: "section") == nil)
  }
}
