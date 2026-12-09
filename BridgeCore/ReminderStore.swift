import Foundation

@preconcurrency
@MainActor
public protocol ReminderStore: AnyObject {
  var authorized: Bool { get }

  func lists() throws -> [ReminderList]
  /// The list's reminders in read order, each with the key it sorts by.
  /// Cursors seal this key, so a boundary that vanished still finds its page.
  func readOrder(in list: String) async throws -> [PageEntry]
  func current(_ id: String) throws -> SharedReminder
  func create(in list: String, fields: ReminderFields) throws -> SharedReminder
  func save(_ item: SharedReminder, replacing base: SharedReminder) throws -> SharedReminder
  func remove(_ item: SharedReminder) throws
  /// Read-only section labels for reminders already read from `list`. A store that
  /// cannot read sections answers Unknown for every id. Never writes.
  func sectionLabels(in list: String, ids: [String]) async -> [String: SectionLabel]
}

extension ReminderStore {
  /// Maps reminder identifiers to their section labels; the default reports every label as unavailable.
  public func sectionLabels(in _: String, ids: [String]) -> [String: SectionLabel] {
    Dictionary(ids.map { ($0, SectionLabel.unavailable) }) { first, _ in first }
  }
}
