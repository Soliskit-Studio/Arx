import Foundation

public struct ReminderAlarm: Codable, Equatable, Sendable {
  private static let maxLabelLength: Int = 256
  private static let maxRadiusMeters: Double = 100_000
  private static let maxLongitudeDegrees: Double = 180
  private static let maxLatitudeDegrees: Double = 90
  // One year; offsets look backward only.
  private static let maxRelativeOffsetSeconds: Double = 31_536_000
  public var absoluteDate: Date?
  public var relativeOffset: Double?
  public var latitude: Double?
  public var longitude: Double?
  public var radius: Double?
  public var proximity: String?
  public var label: String?

  public init(
    absoluteDate: Date? = nil,
    relativeOffset: Double? = nil,
    latitude: Double? = nil,
    longitude: Double? = nil,
    radius: Double? = nil,
    proximity: String? = nil,
    label: String? = nil
  ) {
    self.absoluteDate = absoluteDate
    self.relativeOffset = relativeOffset
    self.latitude = latitude
    self.longitude = longitude
    self.radius = radius
    self.proximity = proximity
    self.label = label
  }
  public func validate() throws {
    let geo: Bool = latitude != nil || longitude != nil || proximity != nil || radius != nil
    guard [absoluteDate != nil, relativeOffset != nil, geo].filter({ $0 }).count == 1 else {
      throw BridgeFailure.invalid
    }
    if let offset = relativeOffset {
      guard offset.isFinite, (-Self.maxRelativeOffsetSeconds...0).contains(offset) else {
        throw BridgeFailure.invalid
      }
    }
    if geo {
      guard let lat = latitude, let lon = longitude, let radius = radius, let proximity = proximity,
        lat.isFinite, lon.isFinite, radius.isFinite,
        (-Self.maxLatitudeDegrees...Self.maxLatitudeDegrees).contains(lat),
        (-Self.maxLongitudeDegrees...Self.maxLongitudeDegrees).contains(lon),
        (0...Self.maxRadiusMeters).contains(radius), ["enter", "leave"].contains(proximity)
      else { throw BridgeFailure.invalid }
    }
    guard (label?.count ?? 0) <= Self.maxLabelLength else { throw BridgeFailure.invalid }
  }
}
