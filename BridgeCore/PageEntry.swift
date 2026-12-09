import Foundation

/// A reminder's place in the read order. Incomplete reminders come first so a
/// page of work is not buried under done items; completed reminders stay in
/// the order so the browser can still reopen them. The whole key travels in
/// the sealed cursor, so a boundary that vanished still finds its page.
public struct PageEntry: Codable, Equatable, Sendable {
  public var id: String
  public var completed: Bool
  public var due: Date?
  public var title: String

  public init(id: String, completed: Bool, due: Date?, title: String) {
    self.id = id
    self.completed = completed
    self.due = due
    self.title = title
  }
}

extension PageEntry: Comparable {
  /// The order is stable and meaningful: incomplete before completed, then
  /// due date, then title, then identifier. Undated reminders sort last.
  public static func < (left: PageEntry, right: PageEntry) -> Bool {
    if left.completed != right.completed {
      return !left.completed
    }
    let leftDate: Date = left.due ?? .distantFuture
    let rightDate: Date = right.due ?? .distantFuture
    if leftDate != rightDate {
      return leftDate < rightDate
    }
    if left.title != right.title {
      return left.title < right.title
    }
    return left.id < right.id
  }
}
