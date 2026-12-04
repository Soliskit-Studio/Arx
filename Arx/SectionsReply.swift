import Darwin
import Foundation

nonisolated internal struct SectionsReply: Codable, Sendable {
  internal var state: String
  internal var reason: String
  internal var lists: [SectionsList]
  internal var item: SectionsItem?
  internal var sectionMatched: Bool
  // Bounded capture fields and structured error detail. The worker
  // may send these; stage is only ever composed by the parent from validated
  // marker lines, never accepted from the stream.
  internal var expectedSection: String?
  internal var actualSection: String?
  // Batch rows for action "sections"; empty on single-read and labels replies.
  internal var results: [SectionsEntry]
  internal var detail: String?
  // Parent-composed, closed-format transport facts for an unreadable reply.
  // Never accepted from the worker stream.
  internal var transport: String?
  internal var errorDomain: String?
  internal var errorCode: Int?
  internal var exceptionName: String?
  internal var stage: String?
  internal var requestNonce: String?
  internal var requestBound: Bool
  internal var sourceRevision: String?
  internal var sourceManifest: String?
  internal var buildBound: Bool
  internal var helperFileSHA256: String?

  internal init(
    state: String,
    reason: String,
    lists: [SectionsList] = [],
    item: SectionsItem? = nil,
    sectionMatched: Bool = false,
    expectedSection: String? = nil,
    actualSection: String? = nil,
    results: [SectionsEntry] = [],
    detail: String? = nil,
    transport: String? = nil,
    errorDomain: String? = nil,
    errorCode: Int? = nil,
    exceptionName: String? = nil,
    stage: String? = nil,
    requestNonce: String? = nil,
    requestBound: Bool = false,
    sourceRevision: String? = nil,
    sourceManifest: String? = nil,
    buildBound: Bool = false,
    helperFileSHA256: String? = nil
  ) {
    self.state = state
    self.reason = reason
    self.lists = lists
    self.item = item
    self.sectionMatched = sectionMatched
    self.expectedSection = expectedSection
    self.actualSection = actualSection
    self.results = results
    self.detail = detail
    self.transport = transport
    self.errorDomain = errorDomain
    self.errorCode = errorCode
    self.exceptionName = exceptionName
    self.stage = stage
    self.requestNonce = requestNonce
    self.requestBound = requestBound
    self.sourceRevision = sourceRevision
    self.sourceManifest = sourceManifest
    self.buildBound = buildBound
    self.helperFileSHA256 = helperFileSHA256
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
