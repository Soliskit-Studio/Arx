import AppKit

/// Copies the pairing secret so clipboard history apps skip it, and clears it
/// once the secret is hidden, used or expires.
@MainActor
internal final class SecretClipboard {
  /// The marker that clipboard history apps check before they save an item.
  internal static let concealedType: NSPasteboard.PasteboardType =
    NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  private let pasteboard: NSPasteboard
  private var copiedChangeCount: Int?

  internal init(pasteboard: NSPasteboard) {
    self.pasteboard = pasteboard
  }

  /// Uses the general clipboard that people copy and paste with.
  internal convenience init() {
    self.init(pasteboard: .general)
  }

  /// Puts the secret on the clipboard with the concealed marker.
  internal func copy(_ secret: String) {
    pasteboard.clearContents()
    pasteboard.setString(secret, forType: .string)
    pasteboard.setString("", forType: Self.concealedType)
    copiedChangeCount = pasteboard.changeCount
  }

  /// Empties the clipboard only while it still holds the copied secret, so
  /// anything copied since then stays.
  internal func clear() {
    guard let count = copiedChangeCount else {
      return
    }
    copiedChangeCount = nil
    if pasteboard.changeCount == count {
      pasteboard.clearContents()
    }
  }

  deinit {
    // The clipboard keeps no observers; no teardown is required.
  }
}

extension BridgeViewModel {
  /// Copies the displayed pairing secret, if there is one.
  internal func copyPairingSecret() {
    guard !pairingSecret.isEmpty else {
      return
    }
    clipboard.copy(pairingSecret)
  }

  /// Drops the displayed pairing secret and any copy of it on the clipboard.
  internal func forgetPairingSecret() {
    pairingSecret = ""
    clipboard.clear()
  }
}
