import Foundation

/// Only a store path proved to run before any persistent write may throw this.
public struct PrecommitRefusal: Error, Sendable {
  public let failure: BridgeFailure

  public init(_ failure: BridgeFailure) { self.failure = failure }
}
