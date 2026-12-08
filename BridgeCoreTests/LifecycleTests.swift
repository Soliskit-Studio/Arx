//
//  LifecycleTests.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation
import Testing

@testable import BridgeCore

@MainActor
internal struct LifecycleTests {
  private func grant(_ controller: SharingController) throws -> String {
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    return try controller.pairClient(label: "Clock fixture", rights: rights).1
  }
  @Test
  internal func pairingExpires() throws {
    let clock: TestClock = TestClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    let secret: String = try grant(controller)
    clock.value.addTimeInterval(120)
    #expect(throws: BridgeFailure.denied) { try controller.exchange(secret) }
  }
  @Test
  internal func idleSessionExpires() throws {
    let clock: TestClock = TestClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    let token: String = try controller.exchange(grant(controller)).token
    clock.value.addTimeInterval(1_800)
    #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
  }
  @Test
  internal func absoluteSessionExpiryDespiteActivity() throws {
    let clock: TestClock = TestClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    let token: String = try controller.exchange(grant(controller)).token
    for _ in 0..<86 {
      clock.value.addTimeInterval(1_000)
      _ = try controller.session(token, csrf: nil)
    }
    clock.value.addTimeInterval(400)
    #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
  }
  @Test
  internal func statusCheckDoesNotExtendIdleSession() throws {
    let clock: TestClock = TestClock()
    let controller: SharingController = SharingController(store: FixtureStore(), clock: clock.now)
    try controller.start()
    let token: String = try controller.exchange(grant(controller)).token
    // Every status check lands inside the un-extended idle lifetime.
    for _ in 0..<8 {
      clock.value.addTimeInterval(200)
      _ = try controller.sessionState(token)
    }
    // Past the un-extended expiry, yet inside the lifetime the checks would
    // have bought had any of them extended the idle clock.
    clock.value.addTimeInterval(1_700)
    #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
  }
  @Test
  internal func browserCanEndOwnSession() throws {
    let controller: SharingController = SharingController(store: FixtureStore())
    try controller.start()
    let token: String = try controller.exchange(grant(controller)).token
    controller.endSession(token)
    #expect(controller.clientInfo.isEmpty)
    #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
  }
  @Test
  internal func uncertainCreateNeverAutomaticallyRepeats() throws {
    let store: UncertainStore = UncertainStore()
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    let state: (token: String, csrf: String) = try controller.exchange(grant(controller))
    let command: Mutation = Mutation(
      action: .create,
      listID: "inbox",
      fields: .init(title: "Uncertain fixture")
    )
    let before: Int = store.fixture.rows.count
    #expect(throws: WriteFailure(.ambiguous, outcome: .unknown)) {
      try controller.mutate(state.token, csrf: state.csrf, command: command)
    }
    #expect(store.fixture.rows.count == before + 1)
    #expect(throws: WriteFailure(.ambiguous, outcome: .unknown)) {
      try controller.mutate(state.token, csrf: state.csrf, command: command)
    }
    #expect(store.fixture.rows.count == before + 1)
  }
  @Test
  internal func stopInvalidatesInFlightFetchAndAllClients() async throws {
    let store: FixtureStore = FixtureStore()
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    let token: String = try controller.exchange(grant(controller)).token
    store.beforeFetch = { controller.stop() }
    await #expect(throws: BridgeFailure.denied) { try await controller.read(token, list: "inbox") }
    #expect(controller.clientInfo.isEmpty)
    #expect(!controller.running)
    try controller.start()
    #expect(throws: BridgeFailure.denied) { try controller.sessionState(token) }
  }
  @Test
  internal func uncertainAndSuccessfulOperationsShareOneBound() throws {
    let store: UncertainStore = UncertainStore()
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    let state: (token: String, csrf: String) = try controller.exchange(grant(controller))
    for index in 0..<510 {
      #expect(
        throws: WriteFailure(
          index < 500 ? .ambiguous : .sessionFull,
          outcome: index < 500 ? .unknown : .refused
        )
      ) {
        try controller.mutate(
          state.token,
          csrf: state.csrf,
          command: .init(
            action: .create,
            listID: "inbox",
            fields: .init(title: "Uncertain fixture")
          )
        )
      }
    }
    #expect(store.fixture.rows.count == 502)
  }
}
