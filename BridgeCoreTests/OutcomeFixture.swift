import Foundation
import Testing

@testable import BridgeCore

internal struct OutcomeFixture {
  internal let store: OutcomeStore
  internal let controller: SharingController
  internal let token: String
  internal let csrf: String
}
