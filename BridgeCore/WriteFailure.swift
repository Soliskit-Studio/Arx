import Foundation

public struct WriteFailure: Error, Equatable, Sendable {
  public let failure: BridgeFailure
  public let outcome: WriteOutcome
  internal let invalidField: String?

  public init(_ failure: BridgeFailure, outcome: WriteOutcome) {
    self.init(failure, outcome: outcome, invalidField: nil)
  }

  internal init(_ failure: BridgeFailure, outcome: WriteOutcome, invalidField: String?) {
    self.failure = failure
    self.outcome = outcome
    self.invalidField = invalidField
  }
}
