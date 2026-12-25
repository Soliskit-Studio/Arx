import AppKit
import Foundation

/// Copies the pairing secret so clipboard history apps skip it, and clears it
/// once the secret is hidden, used or expires.
@MainActor
internal final class SecretClipboard {
  /// The marker that clipboard history apps check before they save an item.
  internal static let concealedType: NSPasteboard.PasteboardType =
    NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  private let pasteboard: NSPasteboard
  private var copiedItem: (client: UUID, changeCount: Int)?

  internal init(pasteboard: NSPasteboard) {
    self.pasteboard = pasteboard
  }

  /// Uses the general clipboard that people copy and paste with.
  internal convenience init() {
    self.init(pasteboard: .general)
  }

  /// Puts the secret on the clipboard with the concealed marker.
  internal func copy(_ secret: String, for client: UUID) {
    pasteboard.clearContents()
    pasteboard.setString(secret, forType: .string)
    pasteboard.setString("", forType: Self.concealedType)
    copiedItem = (client, pasteboard.changeCount)
  }

  /// Clears the clipboard copy if it belongs to this client.
  internal func clear(for client: UUID) {
    guard copiedItem?.client == client else {
      return
    }
    clear()
  }

  /// Empties the clipboard only while it still holds the copied secret, so
  /// anything copied since then stays.
  internal func clear() {
    guard let item = copiedItem else {
      return
    }
    copiedItem = nil
    if pasteboard.changeCount == item.changeCount {
      pasteboard.clearContents()
    }
  }

  deinit {
    // The clipboard keeps no observers; no teardown is required.
  }
}

extension BridgeViewModel {
  /// Copies the invitation for the client whose pairing secret is on screen.
  internal func copyPairingSecret() {
    guard let id = displayedPairingClientID, !pairingSecret.isEmpty else {
      return
    }
    clipboard.copy(pairingSecret, for: id)
  }

  /// Drops the displayed pairing secret and any copy of it on the clipboard.
  internal func forgetPairingSecret() {
    pairingSecret = ""
    clipboard.clear()
  }
}
