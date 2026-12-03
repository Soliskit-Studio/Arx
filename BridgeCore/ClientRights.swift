import Foundation

public struct ClientRights: Codable, Equatable, Sendable {
  public var lists: Set<String> = []
  public var read: Bool = false
  public var manage: Bool = false
  public var delete: Bool = false

  public init() {
    // Every right starts refused.
  }
}
