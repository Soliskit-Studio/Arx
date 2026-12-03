import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

private let testClockStart: TimeInterval = 1_900_000_000  // Fixed clock for deterministic tests.

@MainActor
internal final class ReviewClock: @unchecked Sendable {
  internal var value: Date = Date(timeIntervalSince1970: testClockStart)

  nonisolated internal func now() -> Date { MainActor.assumeIsolated { value } }

  deinit {
    // The clock value needs no teardown.
  }
}
