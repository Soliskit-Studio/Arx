import Foundation

public enum WriteOutcome: String, Codable, Sendable {
  case committed = "committed"
  case refused = "refused"
  case unknown = "unknown"
}
