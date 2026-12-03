import Darwin
import Foundation

nonisolated internal struct SectionsReply: Codable, Sendable {
  internal var state: String
  internal var reason: String
  internal var lists: [SectionsList]?
  internal var item: SectionsItem?
  internal var sectionMatched: Bool?
  // Bounded capture fields and structured error detail. The worker
  // may send these; stage is only ever composed by the parent from validated
  // marker lines, never accepted from the stream.
  internal var expectedSection: String?
  internal var actualSection: String?
  // Batch rows for action "sections"; nil on single-read and labels replies.
  internal var results: [SectionsEntry]?
  internal var detail: String?
  // Parent-composed, closed-format transport facts for an unreadable reply.
  // Never accepted from the worker stream.
  internal var transport: String?
  internal var errorDomain: String?
  internal var errorCode: Int?
  internal var exceptionName: String?
  internal var stage: String?
  internal var requestNonce: String?
  internal var requestBound: Bool?
  internal var sourceRevision: String?
  internal var sourceManifest: String?
  internal var buildBound: Bool?
  internal var helperFileSHA256: String?
}
