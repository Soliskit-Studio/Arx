import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

@MainActor
internal final class ListenerState {
  internal var ready: Bool = false
  internal var result: String?

  deinit {
    // Plain state holder; no teardown is required.
  }
}
