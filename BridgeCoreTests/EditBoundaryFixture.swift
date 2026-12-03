import Foundation
import HTTPTypes
import HummingbirdTesting
import Testing

@testable import BridgeCore

internal struct EditBoundaryFixture {
  internal let store: FixtureStore
  internal let controller: SharingController
  internal let token: String
  internal let csrf: String
}
