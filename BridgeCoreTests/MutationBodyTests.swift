import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

private let largeNotesCharacterCount: Int = 32_768
private let mutationBodyByteCap: Int = 1_048_576
private let boundaryPaddingByte: UInt8 = 32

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
          try await verifyLargeNotes(
            character: character, connection: connection, headers: headers, store: store
          )
        }
        let before: Int = await store.rows.count
        let oversized: String = String(repeating: "x", count: 1_048_577)
        let rejected: TestClient.Response = try await postMutation(
          connection: connection, headers: headers, body: .init(string: oversized)
        )
        #expect(rejected.status == .contentTooLarge)
        let after: Int = await store.rows.count
        #expect(after == before)
        let session: TestClient.Response = try await getSession(
          connection: connection, headers: headers
        )
        #expect(session.status == .ok)
        try await verifyBoundaryBody(connection: connection, headers: headers)
        headers[csrfTokenName] = "wrong"
        let unauthorized: TestClient.Response = try await postMutation(
          connection: connection, headers: headers, body: .init(string: oversized)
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

private func postMutation(
  connection: TestClient, headers: HTTPFields, body: ByteBuffer?
) async throws -> TestClient.Response {
  try await connection.execute(
    .init(
      "/api/mutate",
      method: .post,
      authority: "bridge.example.com",
      headers: headers,
      body: body
    )
  )
}

private func getSession(
  connection: TestClient, headers: HTTPFields
) async throws -> TestClient.Response {
  try await connection.execute(
    .init(
      "/api/session",
      method: .get,
      authority: "bridge.example.com",
      headers: headers,
      body: nil
    )
  )
}

private func verifyLargeNotes(
  character: String, connection: TestClient, headers: HTTPFields, store: FixtureStore
) async throws {
  var fields: ReminderFields = ReminderFields(title: "Large notes")
  fields.notes = String(repeating: character, count: largeNotesCharacterCount)
  let create: Data = try JSONEncoder().encode(
    Mutation(action: .create, listID: "inbox", fields: fields)
  )
  let creation: TestClient.Response = try await postMutation(
    connection: connection, headers: headers, body: .init(bytes: create)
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
  #expect(data.count < mutationBodyByteCap)
  let edited: TestClient.Response = try await postMutation(
    connection: connection, headers: headers, body: .init(bytes: data)
  )
  #expect(edited.status == .ok)
  let saved: SharedReminder = try await store.current(created.id)
  #expect(saved.fields == fields)
}

// One byte under the cap must pass: padding fills the head so the JSON tail
// lands exactly on the boundary.
private func verifyBoundaryBody(connection: TestClient, headers: HTTPFields) async throws {
  let small: Data = try JSONEncoder().encode(
    Mutation(action: .create, listID: "inbox", fields: ReminderFields(title: "Boundary"))
  )
  let exact: Data =
    Data(repeating: boundaryPaddingByte, count: mutationBodyByteCap - small.count) + small
  let boundary: TestClient.Response = try await postMutation(
    connection: connection, headers: headers, body: .init(bytes: exact)
  )
  #expect(boundary.status == .ok)
}
