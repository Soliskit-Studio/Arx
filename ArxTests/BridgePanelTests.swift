import BridgeCore
import Foundation
import Testing

@testable import Arx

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
