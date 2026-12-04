import Darwin
import Foundation

nonisolated internal struct SectionsReply: Codable, Sendable {
  internal var state: String
  internal var reason: String
  internal var lists: [SectionsList] = []
  internal var item: SectionsItem?
  internal var sectionMatched: Bool = false
  // Bounded capture fields and structured error detail. The worker
  // may send these; stage is only ever composed by the parent from validated
  // marker lines, never accepted from the stream.
  internal var expectedSection: String?
  internal var actualSection: String?
  // Batch rows for action "sections"; empty on single-read and labels replies.
  internal var results: [SectionsEntry] = []
  internal var detail: String?
  // Parent-composed, closed-format transport facts for an unreadable reply.
  // Never accepted from the worker stream.
  internal var transport: String?
  internal var errorDomain: String?
  internal var errorCode: Int?
  internal var exceptionName: String?
  internal var stage: String?
  internal var requestNonce: String?
  internal var requestBound: Bool = false
  internal var sourceRevision: String?
  internal var sourceManifest: String?
  internal var buildBound: Bool = false
  internal var helperFileSHA256: String?

  internal init(state: String, reason: String) {
    self.state = state
    self.reason = reason
  }

  /// Creates a reply that also carries the stage the exchange reached.
  internal init(state: String, reason: String, stage: String?) {
    self.init(state: state, reason: reason)
    self.stage = stage
  }

  /// Creates a reply that also carries the closed-format transport summary.
  internal init(state: String, reason: String, transport: String) {
    self.init(state: state, reason: reason)
    self.transport = transport
  }

  /// Creates a reply that also carries batch rows.
  internal init(state: String, reason: String, results: [SectionsEntry]) {
    self.init(state: state, reason: reason)
    self.results = results
  }

  // Deployed helpers omit absent fields, so decoding tolerates every key:
  // missing collections decode empty and missing flags decode false, which is
  // exactly how the parent already treats an absent value.
  nonisolated internal init(from decoder: Decoder) throws {
    let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(
      keyedBy: CodingKeys.self
    )
    state = try container.decode(String.self, forKey: .state)
    reason = try container.decode(String.self, forKey: .reason)
    lists = try container.decodeIfPresent([SectionsList].self, forKey: .lists) ?? []
    item = try container.decodeIfPresent(SectionsItem.self, forKey: .item)
    sectionMatched =
      try container.decodeIfPresent(Bool.self, forKey: .sectionMatched) ?? false
    expectedSection = try container.decodeIfPresent(String.self, forKey: .expectedSection)
    actualSection = try container.decodeIfPresent(String.self, forKey: .actualSection)
    results = try container.decodeIfPresent([SectionsEntry].self, forKey: .results) ?? []
    detail = try container.decodeIfPresent(String.self, forKey: .detail)
    transport = try container.decodeIfPresent(String.self, forKey: .transport)
    errorDomain = try container.decodeIfPresent(String.self, forKey: .errorDomain)
    errorCode = try container.decodeIfPresent(Int.self, forKey: .errorCode)
    exceptionName = try container.decodeIfPresent(String.self, forKey: .exceptionName)
    stage = try container.decodeIfPresent(String.self, forKey: .stage)
    requestNonce = try container.decodeIfPresent(String.self, forKey: .requestNonce)
    requestBound =
      try container.decodeIfPresent(Bool.self, forKey: .requestBound) ?? false
    sourceRevision = try container.decodeIfPresent(String.self, forKey: .sourceRevision)
    sourceManifest = try container.decodeIfPresent(String.self, forKey: .sourceManifest)
    buildBound = try container.decodeIfPresent(Bool.self, forKey: .buildBound) ?? false
    helperFileSHA256 = try container.decodeIfPresent(String.self, forKey: .helperFileSHA256)
  }
}
