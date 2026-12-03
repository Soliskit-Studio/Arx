// Fixture-only lifecycle regression. Never constructs an EventKit adapter.
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

@MainActor
internal struct ListenerQualificationTests {
  @Test(arguments: ["no-client", "closed-client", "open-client"])
  internal func restartSucceedsAndLivePortStaysExclusive(connection: String) async throws {
    let port: Int = Int.random(in: 20_000...60_000)
    let fixture: ListenerFixture = try launch(port)
    let first: Task<Void, Never> = fixture.task
    let firstState: ListenerState = fixture.state
    let firstSharing: SharingController = fixture.sharing
    var client: TestClient?
    do {
      try await settle(firstState)
      try #require(firstState.ready, "Fixture listener did not start")
      try await expectBindRefused(port: port)
      client = try await openProbeClient(port: port, connection: connection)
      firstSharing.stop()
      first.cancel()
      await first.value
      // For open-client, leave the client object alive through the next bind.
      try await expectRestartReady(port: port)
      if let client { try? await client.shutdown() }
      print("LISTENER REGRESSION: \(connection) restart ready; duplicate live listener refused")
    } catch {
      firstSharing.stop()
      first.cancel()
      await first.value
      if let client { try? await client.shutdown() }
      throw error
    }
  }
}

@MainActor
private func expectBindRefused(port: Int) async throws {
  let fixture: ListenerFixture = try launch(port)
  let task: Task<Void, Never> = fixture.task
  do {
    try await settle(fixture.state)
    #expect(!fixture.state.ready)
    #expect(fixture.state.result?.contains("Address already in use") == true)
  } catch {
    task.cancel()
    await task.value
    fixture.sharing.stop()
    throw error
  }
  task.cancel()
  await task.value
  fixture.sharing.stop()
}

@MainActor
private func openProbeClient(port: Int, connection: String) async throws -> TestClient? {
  guard connection != "no-client" else {
    return nil
  }
  let opened: TestClient = TestClient(host: "127.0.0.1", port: port)
  opened.connect()
  do {
    let response: TestClient.Response = try await opened.execute(
      .init(
        "/",
        method: .get,
        authority: "bridge.example.com",
        headers: try headers(),
        body: nil
      )
    )
    #expect(response.status == .ok)
  } catch {
    // Match the original outer-catch cleanup: a thrown probe still shuts down.
    try? await opened.shutdown()
    throw error
  }
  if connection == "closed-client" {
    try await opened.shutdown()
    return nil
  }
  return opened
}

@MainActor
private func expectRestartReady(port: Int) async throws {
  let fixture: ListenerFixture = try launch(port)
  let task: Task<Void, Never> = fixture.task
  do {
    try await settle(fixture.state)
    try #require(fixture.state.ready, "Same-port restart must succeed, not accept address-in-use")
    try await TestClient.withClient(host: "127.0.0.1", port: port) { fresh in
      let response: TestClient.Response = try await fresh.execute(
        .init(
          "/",
          method: .get,
          authority: "bridge.example.com",
          headers: try headers(),
          body: nil
        )
      )
      #expect(response.status == .ok)
    }
  } catch {
    task.cancel()
    await task.value
    fixture.sharing.stop()
    throw error
  }
  fixture.sharing.stop()
  task.cancel()
  await task.value
}

@MainActor
private func launch(_ port: Int) throws -> ListenerFixture {
  let sharing: SharingController = SharingController(store: FixtureStore())
  try sharing.start()
  let server: BridgeServer = BridgeServer(
    sharing: sharing,
    configuration: try .init(origin: "https://bridge.example.com", port: port)
  )
  let state: ListenerState = ListenerState()
  let task: Task<(), Never> = Task { @MainActor in
    do {
      try await server.run { await MainActor.run { state.ready = true } }
      state.result = "returned"
    } catch { state.result = String(describing: error) }
  }
  return ListenerFixture(task: task, state: state, sharing: sharing)
}

private let settlePollAttempts: Int = 100
private let settlePollSleepMilliseconds: Int = 50

@MainActor
private func settle(_ state: ListenerState) async throws {
  for _ in 0..<settlePollAttempts where !state.ready && state.result == nil {
    try await Task.sleep(for: .milliseconds(settlePollSleepMilliseconds))
  }
}
@MainActor
private func headers() throws -> HTTPFields {
  var fields: HTTPFields = HTTPFields()
  let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
  fields[forwardedProto] = "https"
  return fields
}
