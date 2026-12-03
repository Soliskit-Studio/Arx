// Fixture-only lifecycle regression. Never constructs an EventKit adapter.
import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

@MainActor
private final class ListenerState {
  var ready: Bool = false
  var result: String?
}
private struct ListenerFixture {
  fileprivate let task: Task<Void, Never>
  fileprivate let state: ListenerState
  fileprivate let sharing: SharingController
}
@MainActor
internal struct ListenerQualificationTests {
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
  private func settle(_ state: ListenerState) async throws {
    for _ in 0..<100 where !state.ready && state.result == nil {
      try await Task.sleep(for: .milliseconds(50))
    }
  }
  private func headers() throws -> HTTPFields {
    var fields: HTTPFields = HTTPFields()
    let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
    fields[forwardedProto] = "https"
    return fields
  }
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
      let secondFixture: ListenerFixture = try launch(port)
      let second: Task<Void, Never> = secondFixture.task
      let secondState: ListenerState = secondFixture.state
      let secondSharing: SharingController = secondFixture.sharing
      do {
        try await settle(secondState)
        #expect(!secondState.ready)
        #expect(secondState.result?.contains("Address already in use") == true)
      } catch {
        second.cancel()
        await second.value
        secondSharing.stop()
        throw error
      }
      second.cancel()
      await second.value
      secondSharing.stop()
      if connection != "no-client" {
        let opened: TestClient = TestClient(host: "127.0.0.1", port: port)
        client = opened
        opened.connect()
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
        if connection == "closed-client" {
          try await opened.shutdown()
          client = nil
        }
      }
      firstSharing.stop()
      first.cancel()
      await first.value
      // For open-client, leave the client object alive through the next bind.
      let restartFixture: ListenerFixture = try launch(port)
      let restart: Task<Void, Never> = restartFixture.task
      let restartState: ListenerState = restartFixture.state
      let restartSharing: SharingController = restartFixture.sharing
      do {
        try await settle(restartState)
        try #require(
          restartState.ready, "Same-port restart must succeed, not accept address-in-use")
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
        restart.cancel()
        await restart.value
        restartSharing.stop()
        throw error
      }
      restartSharing.stop()
      restart.cancel()
      await restart.value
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
