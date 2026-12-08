import BridgeCore
import Foundation
import Testing

@testable import Arx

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
    // Pairing clears the draft selection by design; grant read again so the
    // refresh below is checked for keeping it.
    model.rights.read = true
    store.collections.removeAll()
    model.refresh()
    #expect(model.rights.lists.isEmpty)
    #expect(model.rights.read)
    model.pair()
    #expect(!model.pairingSecret.isEmpty)
    model.stop()
  }
}
