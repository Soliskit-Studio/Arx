import Foundation

public struct RepeatDay: Codable, Equatable, Sendable {
  public var day: Int
  public var week: Int

  public init(day: Int, week: Int) {
    self.day = day
    self.week = week
  }
}
