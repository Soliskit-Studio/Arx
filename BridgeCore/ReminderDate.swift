import Foundation

public struct ReminderDate: Codable, Equatable, Sendable {
  internal static let maxDaysPerMonth: Int = 31
  internal static let monthsPerYear: Int = 12
  private static let maxMinute: Int = 59
  private static let maxHour: Int = 23
  private static let maximumYear: Int = 9_999
  public var year: Int
  public var month: Int
  public var day: Int
  public var hour: Int?
  public var minute: Int?
  public var timeZone: String?

  public init(
    year: Int, month: Int, day: Int, hour: Int? = nil, minute: Int? = nil, timeZone: String? = nil
  ) {
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.timeZone = timeZone
  }
  public func validate() throws {
    guard (1...Self.maximumYear).contains(year), (1...Self.monthsPerYear).contains(month),
      (1...Self.maxDaysPerMonth).contains(day),
      (hour == nil) == (minute == nil), hour.map({ (0...Self.maxHour).contains($0) }) ?? true,
      minute.map({ (0...Self.maxMinute).contains($0) }) ?? true,
      timeZone.map({ TimeZone(identifier: $0) != nil }) ?? true
    else { throw BridgeFailure.invalid }
    var calendar: Calendar = Calendar(identifier: .gregorian)
    guard let gmtTimeZone = TimeZone(secondsFromGMT: 0) else { throw BridgeFailure.invalid }
    calendar.timeZone = gmtTimeZone
    let parts: DateComponents = DateComponents(year: year, month: month, day: day)
    guard let date = calendar.date(from: parts),
      calendar.dateComponents([.year, .month, .day], from: date) == parts
    else { throw BridgeFailure.invalid }
  }
}
