import Foundation
import Testing

@testable import BridgeCore

internal struct SharingFixture {
  internal let store: FixtureStore
  internal let controller: SharingController
  internal let token: String
  internal let csrf: String
}
