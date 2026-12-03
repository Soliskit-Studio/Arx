import Foundation

public enum WriteOutcome: String, Codable, Sendable { case committed, refused, unknown }
