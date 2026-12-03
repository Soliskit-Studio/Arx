//
//  ArxTests.swift
//  ArxTests
//
//  Created by David Solis on 11/15/26.
//

import BridgeCore
import Foundation
import Testing

@testable import Arx

@MainActor
internal struct ArxTests {
  @Test
  internal func startsWithFirstListAndNoReminder() {
    let navigation: SampleNavigation = SampleNavigation()
    #expect(navigation.selectedList?.id == "inbox")
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func selectsReminderWithinItsList() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    #expect(navigation.selectedReminder?.title == "Return the library book")
    #expect(navigation.selectedReminder?.notes == "Bring it on the next walk.")
  }

  @Test
  internal func switchingListsClearsReminderSelection() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("weekend")
    #expect(navigation.selectedList?.id == "weekend")
    #expect(navigation.selectedReminder == nil)
    navigation.selectReminder("walk")
    #expect(navigation.selectedReminder?.id == "walk")
  }

  @Test
  internal func cannotSelectReminderFromAnotherList() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("walk")
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func emptyListHasNoSelectedReminder() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("later")
    #expect(navigation.selectedList?.reminders.isEmpty == true)
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func invalidOrClearedSelectionsAreSafe() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("missing")
    #expect(navigation.selectedList == nil)
    #expect(navigation.selectedReminder == nil)
    navigation.selectList("inbox")
    navigation.selectReminder("missing")
    #expect(navigation.selectedReminder == nil)
    navigation.selectList(nil)
    #expect(navigation.selectedList == nil)
  }

  @Test
  internal func reselectingCurrentListKeepsReminderSelection() {
    var navigation: SampleNavigation = SampleNavigation()
    navigation.selectReminder("book")
    navigation.selectList("inbox")
    #expect(navigation.selectedReminder?.id == "book")
    navigation.selectReminder(nil)
    #expect(navigation.selectedReminder == nil)
  }

  @Test
  internal func emptyCollectionHasSafeEmptySelections() {
    var navigation: SampleNavigation = SampleNavigation(lists: [])
    #expect(navigation.lists.isEmpty)
    #expect(navigation.selectedList == nil)
    navigation.selectList("inbox")
    navigation.selectReminder("book")
    #expect(navigation.selectedList == nil)
    #expect(navigation.selectedReminder == nil)
  }
}

@MainActor
internal struct BridgePanelTests {
  @Test
  internal func fixtureLaunchDoesNotRequestRealPermission() {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    #expect(model.fixture)
    #expect(model.connected)
    #expect(!model.lists.isEmpty)
    #expect(!model.running)
    #expect(!model.starting)
    #expect(model.clients.isEmpty)
    #expect(model.rights.lists.isEmpty)
    #expect(!model.rights.read && !model.rights.manage && !model.rights.delete)
  }
  @Test
  internal func invalidOriginDoesNotStartOrGrantAccess() {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.origin = "http://not-https.example"
    model.start()
    #expect(!model.running && !model.starting)
    #expect(!model.sharing.running)
    #expect(model.clients.isEmpty)
  }
  @Test
  internal func stopClearsSecretsAndClients() throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    try model.sharing.start()
    model.pair()
    #expect(!model.pairingSecret.isEmpty)
    #expect(model.clients.count == 1)
    model.stop()
    #expect(model.pairingSecret.isEmpty)
    #expect(model.clients.isEmpty)
    #expect(!model.sharing.running)
  }
}

@MainActor
internal struct BridgeRestartTests {
  private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    try #require(condition(), "Fixture listener did not settle")
  }
  @Test
  internal func stopWhileStartingBlocksReplacementUntilTaskFinishes() async throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.origin = "https://bridge.example.com"
    model.port = String(Int.random(in: 20_000...60_000))
    model.start()
    #expect(model.starting)
    model.stop()
    #expect(model.stopping)
    #expect(!model.running && !model.starting && !model.sharing.running)
    model.start()
    #expect(model.stopping && !model.starting && !model.sharing.running)
    // No actor suspension happened between Start/Stop/Start above.
    try await waitUntil { !model.stopping }
    #expect(!model.running && !model.starting)
    model.start()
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
    model.port = String(Int.random(in: 20_000...60_000))
    for _ in 0..<2 {
      model.start()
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
        model.start()
        #expect(!model.starting && !model.running && model.stopping)
        try await waitUntil { !model.stopping }
        model.start()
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

@MainActor
internal struct DraftGrantTests {
  @Test
  internal func refreshDropsDeletedDraftIDsWithoutChangingExistingClientGrant() throws {
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    let store: FixtureStore = try #require(model.store as? FixtureStore)
    try model.sharing.start()
    model.rights.read = true
    model.rights.lists = ["inbox", "weekend"]
    let state: (token: String, csrf: String) = try model.sharing.exchange(
      model.sharing.pairClient(label: "Existing fixture", rights: model.rights).1
    )
    store.collections.removeAll { $0.id == "weekend" }
    // A same-named replacement never inherits selection or a grant.
    store.collections.append(.init(id: "replacement", title: "Weekend"))
    model.refresh()
    #expect(model.rights.lists == ["inbox"])
    #expect(try model.sharing.sessionState(state.token).rights.lists == ["inbox", "weekend"])
    model.pair()
    #expect(!model.pairingSecret.isEmpty)
    store.collections.removeAll()
    model.refresh()
    #expect(model.rights.lists.isEmpty)
    #expect(model.rights.read)
    model.pair()
    #expect(!model.pairingSecret.isEmpty)
    model.stop()
  }
}
