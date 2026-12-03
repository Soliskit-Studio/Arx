import Foundation

public struct SharedReminder: Codable, Identifiable, Equatable, Sendable {
  public var id: String
  public var listID: String
  public var fields: ReminderFields
  public var unsupportedAlarms: Bool = false

  public init(id: String, listID: String, fields: ReminderFields, unsupportedAlarms: Bool = false) {
    self.id = id
    self.listID = listID
    self.fields = fields
    self.unsupportedAlarms = unsupportedAlarms
  }
}
