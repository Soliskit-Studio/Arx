import Foundation
import HTTPTypes
import HummingbirdTesting
import Testing

@testable import BridgeCore

@MainActor
internal struct EditBoundaryTests {
  private func setup() throws -> EditBoundaryFixture {
    let store: FixtureStore = FixtureStore()
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    let state: (token: String, csrf: String) = try controller.exchange(
      controller.pairClient(label: "Boundary fixture", rights: rights).1
    )
    return EditBoundaryFixture(
      store: store,
      controller: controller,
      token: state.token,
      csrf: state.csrf
    )
  }
  @Test
  internal func existingLongNotesDoNotBlockAnUnrelatedEdit() throws {
    let fixture: EditBoundaryFixture = try setup()
    var existing: SharedReminder = try fixture.store.current("book")
    existing.fields.notes = String(repeating: "a", count: 40_000)
    fixture.store.rows[existing.id] = existing
    var edited: ReminderFields = existing.fields
    edited.title = "Updated title"
    let saved: SharedReminder = try #require(
      try fixture.controller.mutate(
        fixture.token,
        csrf: fixture.csrf,
        command: .init(
          action: .edit, listID: "inbox", itemID: existing.id, base: existing, fields: edited
        )
      ))
    #expect(saved.fields.title == edited.title)
    #expect(saved.fields.notes == existing.fields.notes)
    edited.notes = String(repeating: "b", count: 40_000)
    #expect(throws: WriteFailure(.invalid, outcome: .refused, invalidField: "notes")) {
      try fixture.controller.mutate(
        fixture.token,
        csrf: fixture.csrf,
        command: .init(
          action: .edit, listID: "inbox", itemID: saved.id, base: saved, fields: edited
        )
      )
    }
    #expect(try fixture.store.current(saved.id) == saved)
  }

  @Test
  internal func invalidNotesResponseNamesTheField() async throws {
    let fixture: EditBoundaryFixture = try setup()
    let server: BridgeServer = BridgeServer(
      sharing: fixture.controller, configuration: try .init(origin: "https://bridge.example.com")
    )
    let original: SharedReminder = try fixture.store.current("book")
    var fields: ReminderFields = original.fields
    let longNotesCount: Int = 40_000
    fields.notes = String(repeating: "a", count: longNotesCount)
    let command: Mutation = Mutation(
      action: .edit, listID: "inbox", itemID: original.id, base: original, fields: fields
    )
    let encoded: Data = try JSONEncoder().encode(command)
    let jsonBody: String = try #require(String(bytes: encoded, encoding: .utf8))
    let headers: HTTPFields = try invalidNotesHeaders(fixture)
    try await server.application().test(.live) { live in
      let port: Int = try #require(live.port)
      try await TestClient.withClient(host: "localhost", port: port) { connection in
        let client: WireFixture = WireFixture(connection: connection)
        try await client.execute(
          uri: "/api/mutate", method: .post, headers: headers, body: jsonBody
        ) { response in
          #expect(response.status == .badRequest)
          let body: String = String(buffer: response.body ?? .init())
          #expect(body.contains("Check the reminder's notes."))
          #expect(body.contains(#""code":"invalid""#))
          #expect(body.contains(#""writeOutcome":"refused""#))
        }
      }
    }
  }

  private func invalidNotesHeaders(_ fixture: EditBoundaryFixture) throws -> HTTPFields {
    var headers: HTTPFields = HTTPFields()
    let host: HTTPField.Name = try #require(HTTPField.Name("Host"))
    let proto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
    let csrf: HTTPField.Name = try #require(HTTPField.Name("X-CSRF-Token"))
    headers[host] = "bridge.example.com"
    headers[proto] = "https"
    headers[csrf] = fixture.csrf
    headers[.origin] = "https://bridge.example.com"
    headers[.contentType] = "application/json"
    headers[.cookie] = "__Host-arx=\(fixture.token)"
    return headers
  }

  @Test
  internal func changedAdvancedCountsAreRefusedBeforeStore() throws {
    let fixture: EditBoundaryFixture = try setup()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    for count in [11, 5_000] {
      let base: SharedReminder = try store.current("book")
      for alarms in [true, false] {
        var fields: ReminderFields = base.fields
        if alarms {
          fields.alarms = Array(repeating: .init(relativeOffset: -60), count: count)
        } else {
          fields.repeats = Array(repeating: .init(frequency: "daily", interval: 1), count: count)
        }
        #expect(throws: WriteFailure(.invalid, outcome: .refused)) {
          try controller.mutate(
            token,
            csrf: csrf,
            command: .init(
              action: .edit,
              listID: "inbox",
              itemID: "book",
              base: base,
              fields: fields
            )
          )
        }
        #expect(try store.current("book") == base)
        #expect(throws: WriteFailure(.invalid, outcome: .refused)) {
          try controller.mutate(
            token,
            csrf: csrf,
            command: .init(action: .create, listID: "inbox", fields: fields)
          )
        }
        #expect(store.rows.count == 2)
      }
    }
  }
  @Test
  internal func unchangedLargeNativeArraysArePreservedButChangesAreBounded() throws {
    let fixture: EditBoundaryFixture = try setup()
    let store: FixtureStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    var bookReminder: SharedReminder = try #require(store.rows["book"])
    bookReminder.fields.alarms = Array(repeating: .init(relativeOffset: -60), count: 11)
    bookReminder.fields.repeats = Array(
      repeating: .init(frequency: "monthly", interval: 1, calendarIdentifier: "hebrew"),
      count: 11
    )
    store.rows["book"] = bookReminder
    let base: SharedReminder = try store.current("book")
    var fields: ReminderFields = base.fields
    fields.notes = "Only notes changed"
    let saved: SharedReminder = try #require(
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .edit, listID: "inbox", itemID: "book", base: base, fields: fields)
      ))
    #expect(saved.fields.alarms == base.fields.alarms)
    #expect(saved.fields.repeats == base.fields.repeats)
    fields.alarms = Array(repeating: .init(relativeOffset: -120), count: 10)
    fields.repeats = Array(repeating: .init(frequency: "daily", interval: 1), count: 10)
    let bounded: SharedReminder = try #require(
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .edit, listID: "inbox", itemID: "book", base: saved, fields: fields)
      )
    )
    #expect(bounded.fields.alarms.count == 10 && bounded.fields.repeats.count == 10)
  }
  @Test
  internal func removedTailAndHeadRecoverCurrentPage() async throws {
    for forward in [true, false] {
      let fixture: EditBoundaryFixture = try setup()
      let store: FixtureStore = fixture.store
      let controller: SharingController = fixture.controller
      let token: String = fixture.token
      store.rows.removeAll()
      for index in 0..<105 {
        let id: String = String(format: "row-%03d", index)
        store.rows[id] = SharedReminder(id: id, listID: "inbox", fields: .init(title: id))
      }
      let first: ReminderPage = try await controller.read(token, list: "inbox")
      let second: ReminderPage = try await controller.read(token, list: "inbox", after: first.next)
      let removed: Range<Int> = forward ? 100..<105 : 0..<100
      for index in removed { store.rows.removeValue(forKey: String(format: "row-%03d", index)) }
      let recovered: ReminderPage = try await controller.read(
        token,
        list: "inbox",
        after: forward ? first.next : nil,
        before: forward ? nil : second.previous
      )
      #expect(recovered.items.count == (forward ? 100 : 5))
      #expect(Set(recovered.items.map(\.id)) == Set(store.rows.keys))
      #expect(recovered.next == nil && recovered.previous == nil)
    }
  }
  @Test
  internal func defaultHTTPSPortNormalizesButOtherPortsStayExplicit() throws {
    let plain: BridgeConfiguration = try BridgeConfiguration(origin: "https://bridge.example.com")
    let explicit: BridgeConfiguration = try BridgeConfiguration(
      origin: "https://BRIDGE.example.com:443/"
    )
    #expect(explicit.host == plain.host)
    #expect(explicit.origin == plain.origin)
    let other: BridgeConfiguration = try BridgeConfiguration(
      origin: "https://bridge.example.com:8443"
    )
    #expect(other.host == "bridge.example.com:8443")
    #expect(other.origin == "https://bridge.example.com:8443")
  }
  @Test
  internal func normalizedDefaultPortAcceptsBrowserAuthorityRejectsOthers() async throws {
    let fixture: EditBoundaryFixture = try setup()
    let sharing: SharingController = fixture.controller
    let server: BridgeServer = BridgeServer(
      sharing: sharing,
      configuration: try .init(origin: "https://bridge.example.com:443", port: 18_801)
    )
    try await server.application().test(.live) { live in
      let port: Int = try #require(live.port)
      try await TestClient.withClient(host: "localhost", port: port) { client in
        var headers: HTTPFields = HTTPFields()
        let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
        headers[forwardedProto] = "https"
        headers[.origin] = "https://bridge.example.com"
        let good: TestClient.Response = try await client.execute(
          .init("/", method: .get, authority: "bridge.example.com", headers: headers, body: nil)
        )
        #expect(good.status == .ok)
        let wrongPort: TestClient.Response = try await client.execute(
          .init(
            "/",
            method: .get,
            authority: "bridge.example.com:8443",
            headers: headers,
            body: nil
          )
        )
        #expect(wrongPort.status == .forbidden)
        headers[.origin] = "https://elsewhere.example"
        let wrongOrigin: TestClient.Response = try await client.execute(
          .init("/", method: .get, authority: "bridge.example.com", headers: headers, body: nil)
        )
        #expect(wrongOrigin.status == .forbidden)
      }
    }
    sharing.stop()
  }
}
