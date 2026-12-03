import Foundation

public struct WriteFailure: Error, Equatable, Sendable {
  public let failure: BridgeFailure
  public let outcome: WriteOutcome

  public init(_ failure: BridgeFailure, outcome: WriteOutcome) {
    self.failure = failure
    self.outcome = outcome
  }
}
