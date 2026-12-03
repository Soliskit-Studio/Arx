import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

internal struct ListenerFixture {
  internal let task: Task<Void, Never>
  internal let state: ListenerState
  internal let sharing: SharingController
}
