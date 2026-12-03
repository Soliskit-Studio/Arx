import BridgeCore
import Foundation
import Testing

@testable import Arx

// Holds reads open until the test opens it.
internal actor QueueGate {
  private var isOpen: Bool = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  internal func wait() async {
    if isOpen {
      return
    }
    await withCheckedContinuation { waiters.append($0) }
  }
  internal func open() {
    isOpen = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}
