import Foundation

public struct ClientInfo: Identifiable, Equatable, Sendable {
  public var id: UUID
  public var label: String
  public var rights: ClientRights
  public var paired: Bool
}
