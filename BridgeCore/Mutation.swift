import Foundation

public struct Mutation: Codable, Sendable {
  public enum Action: String, Codable, Sendable {
    case complete = "complete"
    case create = "create"
    case delete = "delete"
    case edit = "edit"
    case move = "move"
    case reopen = "reopen"
  }

  public var operationID: UUID
  public var action: Action
  public var listID: String
  public var itemID: String?
  public var base: SharedReminder?
  public var fields: ReminderFields?
  public var destination: String?
  public var confirmation: String?

  public init(
    action: Action,
    listID: String,
    operationID: UUID = UUID(),
    itemID: String? = nil,
    base: SharedReminder? = nil,
    fields: ReminderFields? = nil,
    destination: String? = nil,
    confirmation: String? = nil
  ) {
    self.operationID = operationID
    self.action = action
    self.listID = listID
    self.itemID = itemID
    self.base = base
    self.fields = fields
    self.destination = destination
    self.confirmation = confirmation
  }
}
