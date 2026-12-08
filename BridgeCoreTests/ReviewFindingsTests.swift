import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

@MainActor
internal struct ReviewFindingsTests {
  @Test
  internal func validSecretIsNotBlockedByStrangersWrongGuesses() throws {
    let controller: SharingController = SharingController(store: FixtureStore())
    try controller.start()
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Owner",
      rights: ClientRights()
    )
    for _ in 0..<10 { #expect(throws: BridgeFailure.denied) { try controller.exchange("wrong") } }
    #expect(throws: BridgeFailure.rateLimited) { try controller.exchange("wrong") }
    _ = try controller.exchange(secret)
  }
  @Test
  internal func expiredUnusedPairingsDoNotConsumeClientSlots() throws {
    let clock: ReviewClock = ReviewClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    for index in 0..<20 {
      _ = try controller.pairClient(label: "Old \(index)", rights: ClientRights())
    }
    clock.value.addTimeInterval(121)
    _ = try controller.pairClient(label: "New", rights: ClientRights())
    #expect(controller.clientInfo.map(\.label) == ["New"])
  }
  @Test
  internal func idleExpiredSessionsAreRemovedOnStatusRefresh() throws {
    let clock: ReviewClock = ReviewClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    var tokens: [String] = []
    for index in 0..<20 {
      let (_, secret): (UUID, String) = try controller.pairClient(
        label: "Old \(index)",
        rights: ClientRights()
      )
      tokens.append(try controller.exchange(secret).token)
    }
    clock.value.addTimeInterval(1_800)
    #expect(controller.clientInfo.isEmpty)
    _ = try controller.pairClient(label: "New", rights: ClientRights())
    for token in tokens {
      #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
    }
  }
  @Test
  internal func absoluteExpiredActiveSessionIsRemoved() throws {
    let clock: ReviewClock = ReviewClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Active",
      rights: ClientRights()
    )
    let token: String = try controller.exchange(secret).token
    for _ in 0..<86 {
      clock.value.addTimeInterval(1_000)
      _ = try controller.session(token, csrf: nil)
    }
    clock.value.addTimeInterval(400)
    #expect(controller.clientInfo.isEmpty)
    #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
  }
  @Test
  internal func validSessionSurvivesExpiredPairingCleanup() throws {
    let clock: ReviewClock = ReviewClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Valid",
      rights: ClientRights()
    )
    let token: String = try controller.exchange(secret).token
    _ = try controller.pairClient(label: "Unused", rights: ClientRights())
    clock.value.addTimeInterval(121)
    #expect(controller.clientInfo.map(\.label) == ["Valid"])
    _ = try controller.sessionState(token)
    _ = try controller.pairClient(label: "New", rights: ClientRights())
    #expect(controller.clientInfo.map(\.label) == ["New", "Valid"])
    _ = try controller.sessionState(token)
  }
  @Test
  internal func malformedBodyIsBadRequestWithoutLosingSession() async throws {
    let sharing: SharingController = SharingController(store: FixtureStore())
    try sharing.start()
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    let (_, secret): (UUID, String) = try sharing.pairClient(label: "HTTP review", rights: rights)
    let state: (token: String, csrf: String) = try sharing.exchange(secret)
    let server: BridgeServer = BridgeServer(
      sharing: sharing, configuration: try .init(origin: "https://bridge.example.com", port: 18_767)
    )
    try await server.application().test(.live) { live in
      guard let port = live.port else { throw BridgeFailure.unavailable }
      try await TestClient.withClient(host: "localhost", port: port) { connection in
        try await verifyMalformedBodySession(
          connection: connection, sharing: sharing, state: state
        )
      }
    }
    sharing.stop()
  }
}

private func verifyMalformedBodySession(
  connection: TestClient,
  sharing: SharingController,
  state: (token: String, csrf: String)
) async throws {
  var headers: HTTPFields = HTTPFields()
  let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
  headers[forwardedProto] = "https"
  headers[.origin] = "https://bridge.example.com"
  headers[.contentType] = "application/json"
  let page: TestClient.Response = try await connection.execute(
    .init("/", method: .get, authority: "bridge.example.com", headers: headers, body: nil)
  )
  #expect(page.status == .ok)
  headers[.cookie] = "__Host-arx=\(state.token)"
  let csrfTokenName: HTTPField.Name = try #require(HTTPField.Name("X-CSRF-Token"))
  headers[csrfTokenName] = state.csrf
  try await verifyConflictPayload(connection: connection, headers: headers, sharing: sharing)
  let bad: TestClient.Response = try await connection.execute(
    .init(
      "/api/read",
      method: .post,
      authority: "bridge.example.com",
      headers: headers,
      body: .init(string: "{not json")
    )
  )
  #expect(bad.status == .badRequest)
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
  try await verifyReplayAfterAuthLoss(
    connection: connection, headers: headers, sharing: sharing
  )
}

private func verifyConflictPayload(
  connection: TestClient, headers: HTTPFields, sharing: SharingController
) async throws {
  let base: SharedReminder = try await MainActor.run { try sharing.store.current("book") }
  var stale: SharedReminder = base
  stale.fields.title = "Stale fixture snapshot"
  let conflictCommand: Mutation = Mutation(
    action: .edit,
    listID: "inbox",
    itemID: base.id,
    base: stale,
    fields: base.fields
  )
  let conflict: TestClient.Response = try await connection.execute(
    .init(
      "/api/mutate",
      method: .post,
      authority: "bridge.example.com",
      headers: headers,
      body: .init(bytes: try JSONEncoder().encode(conflictCommand))
    )
  )
  #expect(conflict.status == .conflict)
  let payload: [String: String] = try JSONDecoder().decode(
    [String: String].self,
    from: Data(try #require(conflict.body).readableBytesView)
  )
  #expect(payload["writeOutcome"] == "refused")
  #expect(payload["code"] == "conflict")
}

private func verifyReplayAfterAuthLoss(
  connection: TestClient, headers: HTTPFields, sharing: SharingController
) async throws {
  let replayCommand: Mutation = Mutation(
    action: .create,
    listID: "inbox",
    fields: .init(title: "Private replay")
  )
  let replayData: Data = try JSONEncoder().encode(replayCommand)
  let saved: TestClient.Response = try await connection.execute(
    .init(
      "/api/mutate",
      method: .post,
      authority: "bridge.example.com",
      headers: headers,
      body: .init(bytes: replayData)
    )
  )
  #expect(saved.status == .ok)
  await MainActor.run {
    guard let fixtureStore = sharing.store as? FixtureStore else {
      Issue.record("Expected a FixtureStore behind the sharing controller")
      return
    }
    fixtureStore.authorized = false
  }
  let replay: TestClient.Response = try await connection.execute(
    .init(
      "/api/mutate",
      method: .post,
      authority: "bridge.example.com",
      headers: headers,
      body: .init(bytes: replayData)
    )
  )
  #expect(replay.status == .forbidden)
  let replayPayload: [String: String] = try JSONDecoder().decode(
    [String: String].self,
    from: Data(try #require(replay.body).readableBytesView)
  )
  #expect(replayPayload["writeOutcome"] == "committed")
  #expect(!replayPayload.values.contains { $0.contains("Private replay") })
}
