import Foundation

public struct ReminderPage: Codable, Sendable {
  /// Section names are read only for lists up to this many incomplete reminders,
  /// matching the native helper's own bound. Larger lists read as Unknown.
  /// Completed reminders stay listed so they can be reopened; their sections
  /// read as Unknown.
  public static let sectionReadLimit: Int = 200
  public var items: [SharedReminder]
  /// Section label per reminder id on this page. Kept apart from `SharedReminder`
  /// so edit bases and mutations are unchanged by section reading.
  public var sections: [String: SectionLabel] = [:]
  public var next: String?
  public var previous: String?
}
