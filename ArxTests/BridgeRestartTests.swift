import BridgeCore
import Foundation
import Synchronization
import Testing

@testable import Arx

@MainActor
internal struct BridgeRestartTests {
  nonisolated private final class PairingClock: Sendable {
    private let value: Mutex<Date> = Mutex(Date(timeIntervalSince1970: 0))

    func now() -> Date { value.withLock { $0 } }

    func expireInvitation() {
      value.withLock { $0 += 121 }
    }

    deinit {
      // The fixture clock has no resources to tear down.
    }
  }

  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
      if condition() {
        return
      }
      try await Task.sleep(for: .milliseconds(50))
    }
    try #require(condition(), "Fixture listener did not settle")
  }
  @Test
  internal func pairingDisplayFollowsTheLatestClient() throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    try model.sharing.start()
    defer { model.stop() }
    model.label = "Older fixture"
    model.rights.read = true
    model.rights.lists = ["inbox"]
    model.pair()
    let older: String = model.pairingSecret
    model.label = "Latest fixture"
    model.rights.read = true
    model.rights.lists = ["weekend"]
    model.pair()
    let latest: String = model.pairingSecret
    try #require(!older.isEmpty && !latest.isEmpty && older != latest)
    #expect(model.clients.count == 2)
    #expect(model.clients.map(\.rights.lists) == [["weekend"], ["inbox"]])
    #expect(model.clients.allSatisfy { $0.rights.read && !$0.paired })
    model.refreshClientStatus()
    #expect(model.pairingSecret == latest)
    _ = try model.sharing.exchange(older)
    model.refreshClientStatus()
    #expect(model.pairingSecret == latest)
    _ = try model.sharing.exchange(latest)
    model.refreshClientStatus()
    #expect(model.pairingSecret.isEmpty)
    let allPaired: Bool = model.clients.allSatisfy(\.paired)
    #expect(allPaired)
  }
  @Test
  internal func failuresClearOnlyWhenResolved() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    let store: FixtureStore = try #require(model.store as? FixtureStore)
    store.authorized = false
    model.origin = "https://bridge.example.com"
    model.port = " 8765 "
    model.refresh()
    #expect(model.messageIsFailure)
    #expect(model.message.contains("Reminders access is unavailable"))
    #expect(!model.connected)
    store.authorized = true
    model.refresh()
    // Manual Refresh cannot clear it while disconnected; the message directs to Connect.
    #expect(model.message.contains("Reminders access is unavailable"))
    await model.connect()
    #expect(!model.messageIsFailure)
    #expect(model.message.contains("Choose lists"))
    model.port = "invalid"
    model.start()
    #expect(model.messageIsFailure)
    #expect(model.message.contains("Enter an exact HTTPS origin"))
    model.refresh()
    #expect(model.message.contains("Enter an exact HTTPS origin"))
  }
  @Test
  internal func pairingHintClearsWhenTheSecretLeaves() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.origin = "https://bridge.example.com"
    model.startFixtureListener()
    try await waitUntil { model.running }
    let listeningMessage: String = model.message
    #expect(listeningMessage.hasPrefix("Listening on 127.0.0.1:"))
    #expect(!listeningMessage.hasPrefix("Listening on 127.0.0.1:0."))
    // pair() resets the selected rights, so each pairing reselects them.
    model.label = "First fixture"
    model.rights.read = true
    model.rights.lists = ["inbox"]
    model.pair()
    #expect(model.message.contains("Single-use pairing secret"))
    #expect(!model.messageIsFailure)
    model.hidePairingSecret()
    #expect(model.message == listeningMessage)
    #expect(model.pairingSecret.isEmpty)
    model.label = "Second fixture"
    model.rights.read = true
    model.rights.lists = ["inbox"]
    model.pair()
    #expect(model.message.contains("Single-use pairing secret"))
    // Revoking another client keeps the new secret's hint.
    model.revoke(try #require(model.clients.first))
    #expect(model.message.contains("Single-use pairing secret"))
    model.revoke(try #require(model.clients.first))
    #expect(model.message == listeningMessage)
    model.label = "Third fixture"
    model.rights.read = true
    model.rights.lists = ["inbox"]
    model.pair()
    model.stop()
    #expect(model.message.contains("Access revoked"))
    try await waitUntil { !model.stopping }
  }
  @Test
  internal func failureReportsAreMarked() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    let store: FixtureStore = try #require(model.store as? FixtureStore)
    model.origin = "https://bridge.example.com"
    model.port = "invalid"
    model.start()
    #expect(model.messageIsFailure)
    #expect(model.message.contains("Enter an exact HTTPS origin"))
    model.port = " 8765 "
    store.authorized = false
    model.start()
    #expect(model.messageIsFailure)
    #expect(model.message.contains("Reminders access is unavailable"))
    store.authorized = true
    model.start()
    try await waitUntil { model.running }
    #expect(!model.messageIsFailure)
    #expect(model.message.contains("Listening on 127.0.0.1"))
    model.label = "   "
    model.pair()
    #expect(model.messageIsFailure)
    model.stop()
    #expect(!model.messageIsFailure)
    try await waitUntil { !model.stopping }
    #expect(!model.messageIsFailure)
    #expect(model.message.contains("Sharing stopped"))
  }
  @Test
  internal func lostAccessStaysReportedAfterTheListenerStops() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    let store: FixtureStore = try #require(model.store as? FixtureStore)
    model.origin = "https://bridge.example.com"
    model.startFixtureListener()
    try await waitUntil { model.running }
    store.authorized = false
    model.refresh()
    #expect(model.stopping)
    try await waitUntil { !model.stopping }
    #expect(model.messageIsFailure)
    #expect(model.message.contains("Reminders access is unavailable"))
  }
  @Test
  internal func pairingDisplayClearsOnExpiry() throws {
    let clock: PairingClock = PairingClock()
    let model: BridgeViewModel = BridgeViewModel(fixture: true, clock: clock.now)
    try model.sharing.start()
    defer { model.stop() }
    model.pair()
    try #require(!model.pairingSecret.isEmpty)
    clock.expireInvitation()
    model.refreshClientStatus()
    #expect(model.pairingSecret.isEmpty)
    #expect(model.message.contains("Choose lists"))
    #expect(model.clients.isEmpty)
  }
  @Test
  internal func startSeparatesBadConfigurationFromDeniedReminders() throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    let store: FixtureStore = try #require(model.store as? FixtureStore)
    store.authorized = false
    model.origin = "https://bridge.example.com"
    model.port = "invalid"
    model.start()
    #expect(model.message.contains("Enter an exact HTTPS origin"))
    model.port = " 8765 "
    model.start()
    #expect(model.message.contains("Reminders access is unavailable"))
    #expect(!model.running && !model.starting && !model.sharing.running)
  }
  @Test
  internal func stopWhileStartingBlocksReplacementUntilTaskFinishes() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.origin = "https://bridge.example.com"
    model.startFixtureListener()
    #expect(model.starting)
    model.stop()
    #expect(model.stopping)
    #expect(!model.running && !model.starting && !model.sharing.running)
    model.startFixtureListener()
    #expect(model.stopping && !model.starting && !model.sharing.running)
    // No actor suspension happened between Start/Stop/Start above.
    try await waitUntil { !model.stopping }
    #expect(!model.running && !model.starting)
    model.startFixtureListener()
    do {
      try await waitUntil { model.running || !model.starting }
      try #require(model.running)
    } catch {
      model.stop()
      try? await waitUntil { !model.stopping }
      throw error
    }
    model.stop()
    try await waitUntil { !model.stopping }
  }
  @Test
  internal func repeatedRestartRevokesOldCredentialsAndClearsStopping() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.origin = "https://bridge.example.com"
    for _ in 0..<2 {
      model.startFixtureListener()
      do {
        try await waitUntil { model.running || !model.starting }
        try #require(model.running)
        let (_, secret): (UUID, String) = try model.sharing.pairClient(
          label: "Fixture",
          rights: ClientRights()
        )
        let session: (token: String, csrf: String) = try model.sharing.exchange(secret)
        let (_, unused): (UUID, String) = try model.sharing.pairClient(
          label: "Pending fixture",
          rights: ClientRights()
        )
        model.stop()
        model.stop()
        #expect(model.stopping)
        #expect(!model.sharing.running)
        #expect(model.clients.isEmpty && model.pairingSecret.isEmpty)
        #expect(throws: BridgeFailure.denied) { try model.sharing.sessionState(session.token) }
        model.startFixtureListener()
        #expect(!model.starting && !model.running && model.stopping)
        try await waitUntil { !model.stopping }
        model.startFixtureListener()
        try await waitUntil { model.running || !model.starting }
        try #require(model.running)
        #expect(throws: BridgeFailure.denied) { try model.sharing.sessionState(session.token) }
        #expect(throws: BridgeFailure.denied) { try model.sharing.exchange(unused) }
      } catch {
        model.stop()
        try? await waitUntil { !model.stopping }
        throw error
      }
      model.stop()
      try await waitUntil { !model.stopping }
    }
  }
}
