import Foundation

public struct ReminderRepeat: Codable, Equatable, Sendable {
  private static let maxRuleValues: Int = 366  // Longest by-day/by-position list in a repeat rule.
  private static let maxDaysPerYear: Int = 366
  private static let maxWeeksPerYear: Int = 53
  private static let daysPerWeek: Int = 7
  private static let maxRecurrenceCount: Int = 100_000
  private static let maxRecurrenceInterval: Int = 999
  public var frequency: String
  public var interval: Int
  public var daysOfWeek: [RepeatDay] = []
  public var daysOfMonth: [Int] = []
  public var monthsOfYear: [Int] = []
  public var weeksOfYear: [Int] = []
  public var daysOfYear: [Int] = []
  public var positions: [Int] = []
  public var endDate: Date?
  public var count: Int?
  public var calendarIdentifier: String?
  public var firstDayOfWeek: Int?

  public init(
    frequency: String,
    interval: Int,
    daysOfWeek: [RepeatDay] = [],
    daysOfMonth: [Int] = [],
    monthsOfYear: [Int] = [],
    weeksOfYear: [Int] = [],
    daysOfYear: [Int] = [],
    positions: [Int] = [],
    endDate: Date? = nil,
    count: Int? = nil,
    calendarIdentifier: String? = nil,
    firstDayOfWeek: Int? = nil
  ) {
    self.frequency = frequency
    self.interval = interval
    self.daysOfWeek = daysOfWeek
    self.daysOfMonth = daysOfMonth
    self.monthsOfYear = monthsOfYear
    self.weeksOfYear = weeksOfYear
    self.daysOfYear = daysOfYear
    self.positions = positions
    self.endDate = endDate
    self.count = count
    self.calendarIdentifier = calendarIdentifier
    self.firstDayOfWeek = firstDayOfWeek
  }
  public func validate() throws {
    guard ["daily", "weekly", "monthly", "yearly"].contains(frequency),
      (1...Self.maxRecurrenceInterval).contains(interval),
      !(count != nil && endDate != nil),
      count.map({ (1...Self.maxRecurrenceCount).contains($0) }) ?? true,
      calendarIdentifier == nil || calendarIdentifier == "gregorian",
      firstDayOfWeek == nil || firstDayOfWeek == 0, daysOfWeek.count <= 100,
      daysOfWeek.allSatisfy({ dayOfWeek in
        (1...Self.daysPerWeek).contains(dayOfWeek.day)
          && (-Self.maxWeeksPerYear...Self.maxWeeksPerYear).contains(dayOfWeek.week)
      })
    else { throw BridgeFailure.invalid }
    for (values, limit) in [
      (daysOfMonth, ReminderDate.maxDaysPerMonth), (monthsOfYear, ReminderDate.monthsPerYear),
      (weeksOfYear, Self.maxWeeksPerYear),
      (daysOfYear, Self.maxDaysPerYear), (positions, Self.maxDaysPerYear),
    ] {
      guard values.count <= Self.maxRuleValues,
        values.allSatisfy({ $0 != 0 && (-limit...limit).contains($0) })
      else { throw BridgeFailure.invalid }
    }
    guard monthsOfYear.allSatisfy({ $0 > 0 }) else { throw BridgeFailure.invalid }
  }
}

extension ReminderRepeat {
  // Clients may omit rule fields they never set: a missing by-day list means
  // no filter, which the empty array now spells out.
  nonisolated public init(from decoder: Decoder) throws {
    let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(
      keyedBy: CodingKeys.self
    )
    frequency = try container.decode(String.self, forKey: .frequency)
    interval = try container.decode(Int.self, forKey: .interval)
    daysOfWeek = try container.decodeIfPresent([RepeatDay].self, forKey: .daysOfWeek) ?? []
    daysOfMonth = try container.decodeIfPresent([Int].self, forKey: .daysOfMonth) ?? []
    monthsOfYear = try container.decodeIfPresent([Int].self, forKey: .monthsOfYear) ?? []
    weeksOfYear = try container.decodeIfPresent([Int].self, forKey: .weeksOfYear) ?? []
    daysOfYear = try container.decodeIfPresent([Int].self, forKey: .daysOfYear) ?? []
    positions = try container.decodeIfPresent([Int].self, forKey: .positions) ?? []
    endDate = try container.decodeIfPresent(Date.self, forKey: .endDate)
    count = try container.decodeIfPresent(Int.self, forKey: .count)
    calendarIdentifier = try container.decodeIfPresent(String.self, forKey: .calendarIdentifier)
    firstDayOfWeek = try container.decodeIfPresent(Int.self, forKey: .firstDayOfWeek)
  }
}
