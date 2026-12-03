import Darwin
import Foundation

// One batch name-reporting row: fixed fields only. The worker attaches
// reminderID to every row it returns, including rows whose identity check
// failed; actualSection is present only on a verified name read. Every display
// use passes the same bounded re-allowlist as the single-read fields.
nonisolated internal struct SectionsEntry: Codable, Sendable {
  internal let state: String
  internal let reason: String
  internal let reminderID: String?
  internal let actualSection: String?
  internal var errorDomain: String?
  internal var errorCode: Int?
  internal var exceptionName: String?
}
