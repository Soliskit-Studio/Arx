import Foundation

public struct ReminderList: Codable, Identifiable, Equatable, Sendable {
  public var id: String
  public var title: String
  public var source: String
  public var writable: Bool

  public init(id: String, title: String, source: String = "", writable: Bool = true) {
    self.id = id
    self.title = title
    self.source = source
    self.writable = writable
  }
}
