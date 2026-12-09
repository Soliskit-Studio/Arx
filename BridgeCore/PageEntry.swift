//
//  PageEntry.swift
//  Arx
//
//  Created by David Solis on 12/8/26.
//

import Foundation

/// A row's position in a list's stable read order: incomplete rows first,
/// then due date, then title, then id. Unscheduled rows sort after dated
/// ones. Sealed page boundaries store the whole entry so a row that turned
/// completed or vanished between visits still compares: the read resumes
/// where the order passed the boundary instead of skipping to the last page.
public struct PageEntry: Codable, Comparable, Equatable, Sendable {
  public let id: String
  public let completed: Bool
  public let due: Date?
  public let title: String

  public init(id: String, completed: Bool, due: Date?, title: String) {
    self.id = id
    self.completed = completed
    self.due = due
    self.title = title
  }

  public static func < (left: Self, right: Self) -> Bool {
    if left.completed != right.completed {
      return right.completed
    }
    if left.due != right.due {
      return (left.due ?? .distantFuture) < (right.due ?? .distantFuture)
    }
    if left.title != right.title {
      return left.title < right.title
    }
    return left.id < right.id
  }
}
