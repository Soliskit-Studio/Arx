import Foundation

/// Read-only section membership for one reminder. Exactly one of `name` and
/// `unknownReason` is set. A failed or unverifiable lookup is always Unknown,
/// never an absence of a section.
public struct SectionLabel: Codable, Equatable, Sendable {
  public static let unavailable: SectionLabel = Self.unknown("section reading unavailable")

  public var name: String?
  public var unknownReason: String?

  public static func named(_ name: String) -> Self { .init(name: name, unknownReason: nil) }
  public static func unknown(_ reason: String) -> Self {
    .init(name: nil, unknownReason: reason)
  }
}
