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
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      title.count <= Self.maxTitleLength,
      (notes?.count ?? 0) <= Self.maxNotesLength, (location?.count ?? 0) <= Self.maxLocationLength,
      (url?.count ?? 0) <= Self.maxURLLength, (0...Self.maxPriority).contains(priority),
      alarms.count <= Self.maxAlarmsPerReminder,
      repeats.count <= Self.maxRepeatRulesPerReminder
    else { throw BridgeFailure.invalid }
    if let url {
      guard let urlValue = URL(string: url),
        ["http", "https"].contains(urlValue.scheme?.lowercased() ?? ""),
        urlValue.host != nil, urlValue.user == nil, urlValue.password == nil
      else { throw BridgeFailure.invalid }
    }
    try start?.validate()
    try due?.validate()
    for alarm in alarms { try alarm.validate() }
    for rule in repeats { try rule.validate() }
  }
}
