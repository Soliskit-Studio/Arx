import Foundation

public enum BridgeFailure: Error, Equatable, Sendable {
  case ambiguous, conflict, denied, invalid, rateLimited, sessionFull, tooLarge, unavailable
}
