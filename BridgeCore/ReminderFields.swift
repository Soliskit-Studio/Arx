import Foundation

public struct ReminderFields: Codable, Equatable, Sendable {
  /// Most repeat rules one reminder may carry.
  public static let maxRepeatRulesPerReminder: Int = 10
  /// Most alarms one reminder may carry.
  public static let maxAlarmsPerReminder: Int = 10
  private static let maxPriority: Int = 9
  private static let maxURLLength: Int = 2_048
  private static let maxLocationLength: Int = 1_024
  private static let maxNotesLength: Int = 32_768
  private static let maxTitleLength: Int = 1_024
  public var title: String = ""
  public var notes: String?
  public var url: String?
  public var location: String?
  public var priority: Int = 0
  public var start: ReminderDate?
  public var due: ReminderDate?
  public var completed: Bool = false
  public var alarms: [ReminderAlarm] = []
  public var repeats: [ReminderRepeat] = []

  public init(title: String = "") { self.title = title }
  public func validate() throws {
    try validateBasicChanges(from: nil)
    guard alarms.count <= Self.maxAlarmsPerReminder,
      repeats.count <= Self.maxRepeatRulesPerReminder
    else { throw BridgeFailure.invalid }
    for alarm in alarms { try alarm.validate() }
    for rule in repeats { try rule.validate() }
  }

  /// A nil base means a new reminder. For changes, the caller must verify the
  /// base against the current reminder before writing.
  public func validateBasicChanges(from base: Self?) throws {
    guard invalidBasicField(from: base) == nil else { throw BridgeFailure.invalid }
  }

  internal func invalidBasicField(from base: Self?) -> String? {
    if title != base?.title {
      guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        title.count <= Self.maxTitleLength
      else { return "title" }
    }
    if notes != base?.notes, (notes?.count ?? 0) > Self.maxNotesLength {
      return "notes"
    }
    if location != base?.location, (location?.count ?? 0) > Self.maxLocationLength {
      return "location"
    }
    if priority != base?.priority, !(0...Self.maxPriority).contains(priority) {
      return "priority"
    }
    if url != base?.url, let url {
      guard url.count <= Self.maxURLLength, let urlValue = URL(string: url),
        ["http", "https"].contains(urlValue.scheme?.lowercased() ?? ""),
        urlValue.host != nil, urlValue.user == nil, urlValue.password == nil
      else { return "link" }
    }
    if let start, start != base?.start, (try? start.validate()) == nil {
      return "start date"
    }
    if let due, due != base?.due, (try? due.validate()) == nil {
      return "due date"
    }
    return nil
  }
}
