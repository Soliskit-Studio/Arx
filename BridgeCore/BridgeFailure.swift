import Foundation

public enum BridgeFailure: Error, Equatable, Sendable {
  case denied, invalid, conflict, unavailable, ambiguous, rateLimited, sessionFull, tooLarge
}
