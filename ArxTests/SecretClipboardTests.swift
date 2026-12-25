import AppKit
import BridgeCore
import Foundation
import Testing

@testable import Arx

@MainActor
internal struct SecretClipboardTests {
  @Test
  internal func copyMarksTheSecretConcealed() {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let clipboard: SecretClipboard = SecretClipboard(pasteboard: pasteboard)
    clipboard.copy("secret-value", for: UUID())
    #expect(pasteboard.string(forType: .string) == "secret-value")
    #expect(pasteboard.types?.contains(SecretClipboard.concealedType) == true)
  }
  @Test
  internal func clearEmptiesTheClipboardWhileItHoldsTheSecret() {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let clipboard: SecretClipboard = SecretClipboard(pasteboard: pasteboard)
    clipboard.copy("secret-value", for: UUID())
    clipboard.clear()
    #expect(pasteboard.string(forType: .string) == nil)
    #expect(pasteboard.types?.contains(SecretClipboard.concealedType) != true)
  }
  @Test
  internal func clearKeepsAnythingCopiedAfterTheSecret() {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let clipboard: SecretClipboard = SecretClipboard(pasteboard: pasteboard)
    let client: UUID = UUID()
    clipboard.copy("secret-value", for: client)
    pasteboard.clearContents()
    pasteboard.setString("later text", forType: .string)
    clipboard.clear(for: client)
    #expect(pasteboard.string(forType: .string) == "later text")
  }
  @Test
  internal func clearWithoutACopyLeavesTheClipboard() {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("other text", forType: .string)
    let clipboard: SecretClipboard = SecretClipboard(pasteboard: pasteboard)
    clipboard.clear()
    #expect(pasteboard.string(forType: .string) == "other text")
  }
  @Test
  internal func hidingTheSecretClearsTheCopiedSecret() throws {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.clipboard = SecretClipboard(pasteboard: pasteboard)
    try model.sharing.start()
    defer { model.stop() }
    model.pair()
    try #require(!model.pairingSecret.isEmpty)
    model.copyPairingSecret()
    #expect(pasteboard.string(forType: .string) == model.pairingSecret)
    model.hidePairingSecret()
    #expect(pasteboard.string(forType: .string) == nil)
  }
  @Test
  internal func stoppingClearsTheCopiedSecret() throws {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.clipboard = SecretClipboard(pasteboard: pasteboard)
    try model.sharing.start()
    model.pair()
    try #require(!model.pairingSecret.isEmpty)
    model.copyPairingSecret()
    model.stop()
    #expect(pasteboard.string(forType: .string) == nil)
  }
  @Test
  internal func revokingAClientClearsOnlyItsOwnSecret() throws {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.clipboard = SecretClipboard(pasteboard: pasteboard)
    try model.sharing.start()
    defer { model.stop() }
    model.label = "First fixture"
    model.pair()
    model.label = "Second fixture"
    model.pair()
    let secret: String = model.pairingSecret
    try #require(!secret.isEmpty)
    model.copyPairingSecret()
    model.revoke(try #require(model.clients.first))
    #expect(model.pairingSecret == secret)
    #expect(pasteboard.string(forType: .string) == secret)
    model.revoke(try #require(model.clients.first))
    #expect(model.pairingSecret.isEmpty)
    #expect(pasteboard.string(forType: .string) == nil)
  }
  @Test
  internal func revokingAnEarlierInvitationClearsItsCopyAndKeepsTheDisplay() throws {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.clipboard = SecretClipboard(pasteboard: pasteboard)
    try model.sharing.start()
    defer { model.stop() }
    model.label = "Earlier fixture"
    model.pair()
    let earlier: String = model.pairingSecret
    try #require(!earlier.isEmpty)
    let client: ClientInfo = try #require(model.clients.first)
    model.copyPairingSecret()
    model.label = "Later fixture"
    model.pair()
    let latest: String = model.pairingSecret
    try #require(!latest.isEmpty && latest != earlier)
    try #require(pasteboard.string(forType: .string) == earlier)

    model.revoke(client)

    #expect(model.pairingSecret == latest)
    #expect(pasteboard.string(forType: .string) == nil)
    #expect(model.clients.map(\.label) == ["Later fixture"])
  }
  @Test
  internal func copyWithNoSecretLeavesTheClipboard() {
    let pasteboard: NSPasteboard = NSPasteboard.withUniqueName()
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    pasteboard.setString("other text", forType: .string)
    let model: BridgeViewModel = BridgeViewModel(fixture: true)
    model.clipboard = SecretClipboard(pasteboard: pasteboard)
    model.copyPairingSecret()
    #expect(pasteboard.string(forType: .string) == "other text")
  }
}
