import Darwin
import Foundation

nonisolated internal struct SectionsList: Codable, Identifiable, Sendable {
  internal let id: String
  internal let sourceID: String
  internal let title: String
  internal let sourceTitle: String
}
