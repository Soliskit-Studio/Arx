import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

@MainActor
internal struct MutationBodyTests {
  @Test
  internal func largeNotesAndEditBaseFitAndOversizeKeepsSession() async throws {
    let store: FixtureStore = FixtureStore()
    let sharing: SharingController = SharingController(store: store)
    try sharing.start()
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    let state: (token: String, csrf: String) = try sharing.exchange(
      sharing.pairClient(label: "Body fixture", rights: rights).1
    )
    let server: BridgeServer = BridgeServer(
      sharing: sharing, configuration: try .init(origin: "https://bridge.example.com", port: 18_768)
    )
    try await server.application().test(.live) { live in
      guard let port = live.port else { throw BridgeFailure.unavailable }
      try await TestClient.withClient(host: "localhost", port: port) { connection in
        var headers: HTTPFields = try baseHeaders(state)
        let csrfTokenName: HTTPField.Name = try #require(HTTPField.Name("X-CSRF-Token"))
        headers[csrfTokenName] = state.csrf
        // Full character-limit notes, both one-byte and multibyte, including original edit copy.
        for character in ["a", "界"] {
          var fields: ReminderFields = ReminderFields(title: "Large notes")
          fields.notes = String(repeating: character, count: 32_768)
          let create: Data = try JSONEncoder().encode(
            Mutation(action: .create, listID: "inbox", fields: fields)
          )
          let creation: TestClient.Response = try await connection.execute(
            .init(
              "/api/mutate",
              method: .post,
              authority: "bridge.example.com",
              headers: headers,
              body: .init(bytes: create)
            )
          )
          #expect(creation.status == .ok)
          let created: SharedReminder = try #require(
            await store.rows.values.first { $0.fields.notes == fields.notes })
          fields.title = "Edited large notes"
          let command: Mutation = Mutation(
            action: .edit,
            listID: "inbox",
            itemID: created.id,
            base: created,
            fields: fields
          )
          let data: Data = try JSONEncoder().encode(command)
          #expect(data.count < 1_048_576)
          let edited: TestClient.Response = try await connection.execute(
            .init(
              "/api/mutate",
              method: .post,
              authority: "bridge.example.com",
              headers: headers,
              body: .init(bytes: data)
            )
          )
          #expect(edited.status == .ok)
          let saved: SharedReminder = try await store.current(created.id)
          #expect(saved.fields == fields)
        }
        let before: Int = await store.rows.count
        let oversized: String = String(repeating: "x", count: 1_048_577)
        let rejected: TestClient.Response = try await connection.execute(
          .init(
            "/api/mutate",
            method: .post,
            authority: "bridge.example.com",
            headers: headers,
            body: .init(string: oversized)
          )
        )
        #expect(rejected.status == .contentTooLarge)
        let after: Int = await store.rows.count
        #expect(after == before)
        let session: TestClient.Response = try await connection.execute(
          .init(
            "/api/session",
            method: .get,
            authority: "bridge.example.com",
            headers: headers,
            body: nil
          )
        )
        #expect(session.status == .ok)
        let small: Data = try JSONEncoder().encode(
          Mutation(action: .create, listID: "inbox", fields: ReminderFields(title: "Boundary"))
        )
        let exact: Data = Data(repeating: 32, count: 1_048_576 - small.count) + small
        let boundary: TestClient.Response = try await connection.execute(
          .init(
            "/api/mutate",
            method: .post,
            authority: "bridge.example.com",
            headers: headers,
            body: .init(bytes: exact)
          )
        )
        #expect(boundary.status == .ok)
        headers[csrfTokenName] = "wrong"
        let unauthorized: TestClient.Response = try await connection.execute(
          .init(
            "/api/mutate",
            method: .post,
            authority: "bridge.example.com",
            headers: headers,
            body: .init(string: oversized)
          )
        )
        #expect(unauthorized.status == .forbidden)
      }
    }
    sharing.stop()
  }
}

private func baseHeaders(_ state: (token: String, csrf: String)) throws -> HTTPFields {
  var headers: HTTPFields = HTTPFields()
  let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
  headers[forwardedProto] = "https"
  headers[.origin] = "https://bridge.example.com"
  headers[.contentType] = "application/json"
  headers[.cookie] = "__Host-arx=\(state.token)"
  return headers
}
