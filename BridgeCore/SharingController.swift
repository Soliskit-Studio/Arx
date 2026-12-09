//
//  SharingController.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation

/// At most this many clients can be paired at once.
public let maxClients: Int = 20
/// A client label longer than this is refused.
public let maxLabelLength: Int = 80
private let pairingSecretBytes: Int = 16
private let pairingExpiryInterval: TimeInterval = 120
private let failedPairingWindowSeconds: TimeInterval = 60
private let maxSecretBytes: Int = 128  // Longest accepted secret or token, in UTF-8 bytes.
private let maxFailedPairings: Int = 10
private let sessionTokenBytes: Int = 32
private let sessionAge: TimeInterval = 86_400  // One day.
private let sessionIdle: TimeInterval = 1_800  // 30 minutes.
internal let maxCursorBytes: Int = 8_192
internal let maxReadsPerClient: Int = 4
internal let maxRecordedOps: Int = 500
internal let maxAlarmsPerReminder: Int = 10
internal let maxRepeatRules: Int = 10

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

/// Coordinates pairing, sessions and scoped reminder access for paired bridge clients.
@preconcurrency
@MainActor
public final class SharingController {
  internal struct Client {
    internal var info: ClientInfo
    internal var pairingHash: String?
    internal var pairingExpiry: Date
    internal var sessionHash: String?
    internal var csrf: String?
    internal var issued: Date?
    internal var lastSeen: Date?
    internal var revision: UInt64 = 0
    internal var operations: [UUID: (Data, SharedReminder?)] = [:]
    internal var uncertain: Set<UUID> = []
  }

  internal struct Cursor: Codable {
    internal var client: UUID
    internal var list: String
    internal var boundary: PageEntry
  }

  /// The reminder store this controller shares with paired clients.
  public let store: any ReminderStore
  /// Whether the controller is accepting client traffic.
  public private(set) var running: Bool = false
  internal var clients: [UUID: Client] = [:]
  private var failedPairings: [Date] = []
  internal let clock: @Sendable () -> Date
  private let credentialDigest: (String) -> String

  /// Paired clients, sorted by label.
  public var clientInfo: [ClientInfo] {
    prune()
    return clients.values.map(\.info).sorted { $0.label < $1.label }
  }

  internal var activeReads: Set<UUID> = []
  internal let cursorKey: SymmetricKey = SymmetricKey(size: .bits256)

  /// Creates a controller that digests pairing credentials with the built-in digest.
  @preconcurrency
  public convenience init(
    store: any ReminderStore, clock: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.init(store: store, clock: clock, credentialDigest: Self.digest)
  }
  internal init(
    store: any ReminderStore,
    clock: @escaping @Sendable () -> Date,
    credentialDigest: @escaping (String) -> String
  ) {
    self.store = store
    self.clock = clock
    self.credentialDigest = credentialDigest
  }

  private static func secret(bytes: Int) -> String {
    var random: SystemRandomNumberGenerator = SystemRandomNumberGenerator()
    return (0..<bytes)
      .map { _ in
        String(format: "%02x", UInt8.random(in: .min ... .max, using: &random))
      }
      .joined()
  }
  internal static func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8))
      .map { String(format: "%02x", $0) }
      .joined()
  }

  /// Marks the controller running; throws `BridgeFailure.unavailable` if already running or unauthorized.
  public func start() throws {
    guard !running, store.authorized else { throw BridgeFailure.unavailable }
    running = true
  }
  /// Stops the controller and forgets every paired client and pairing failure.
  public func stop() {
    running = false
    clients.removeAll()
    failedPairings.removeAll()
  }
  /// Removes the paired client with the given identifier, if present.
  public func revoke(_ id: UUID) { clients.removeValue(forKey: id) }
  /// Returns the store's reminder lists; stops and throws `BridgeFailure.unavailable` when unauthorized.
  public func inventory() throws -> [ReminderList] {
    guard store.authorized else {
      stop()
      throw BridgeFailure.unavailable
    }
    return try store.lists()
  }
  /// Registers a new client and returns its identifier and single-use pairing secret.
  public func pairClient(label: String, rights: ClientRights) throws -> (UUID, String) {
    prune()
    guard running, clients.count < maxClients, !label.isEmpty, label.count <= maxLabelLength,
      rights.read || (!rights.manage && !rights.delete),
      rights.lists.isSubset(of: Set(try inventory().map(\.id)))
    else { throw BridgeFailure.invalid }
    let id: UUID = UUID()
    let secret: String = Self.secret(bytes: pairingSecretBytes)
    clients[id] = Client(
      info: ClientInfo(id: id, label: label, rights: rights, paired: false),
      pairingHash: Self.digest(secret),
      pairingExpiry: clock().addingTimeInterval(pairingExpiryInterval)
    )
    return (id, secret)
  }
  /// Exchanges a single-use pairing secret for a session token and CSRF token.
  public func exchange(_ secret: String) throws -> (token: String, csrf: String) {
    guard running, store.authorized else {
      stop()
      throw BridgeFailure.denied
    }
    let now: Date = clock()
    failedPairings.removeAll { now.timeIntervalSince($0) > failedPairingWindowSeconds }
    // A correct secret is never refused because strangers guessed wrongly first.
    let presented: String? = secret.utf8.count <= maxSecretBytes ? credentialDigest(secret) : nil
    guard let presented,
      let id = clients.first(where: { entry in
        entry.value.pairingHash == presented && entry.value.pairingExpiry > now
      })?.key, var client = clients[id]
    else {
      guard failedPairings.count < maxFailedPairings else { throw BridgeFailure.rateLimited }
      failedPairings.append(now)
      throw BridgeFailure.denied
    }
    let token: String = Self.secret(bytes: sessionTokenBytes)
    let csrf: String = Self.secret(bytes: sessionTokenBytes)
    client.pairingHash = nil
    client.sessionHash = Self.digest(token)
    client.csrf = csrf
    client.issued = now
    client.lastSeen = now
    client.info.paired = true
    clients[id] = client
    return (token, csrf)
  }
  /// Drops pairings that expired unused and sessions past their idle or absolute limit.
  private func prune() {
    let now: Date = clock()
    clients = clients.filter { _, client in
      guard client.info.paired else {
        return client.pairingExpiry > now
      }
      guard let issued = client.issued, let seen = client.lastSeen else {
        return false
      }
      return now.timeIntervalSince(issued) < sessionAge
        && now.timeIntervalSince(seen) < sessionIdle
    }
  }
  /// Validates client identity without opening or authorizing provider data.
  /// Mutation envelopes use this before collecting a potentially large body.
  public func authorizeMutationEnvelope(_ token: String, csrf: String) throws {
    _ = try identity(token, csrf: csrf)
  }
  internal func identity(_ token: String, csrf: String?) throws -> UUID {
    guard running, token.utf8.count <= maxSecretBytes else { throw BridgeFailure.denied }
    let presented: String = credentialDigest(token)
    let now: Date = clock()
    guard let id = clients.first(where: { $0.value.sessionHash == presented })?.key,
      let client = clients[id], let issued = client.issued, let seen = client.lastSeen,
      now.timeIntervalSince(issued) < sessionAge, now.timeIntervalSince(seen) < sessionIdle,
      csrf == nil || csrf == client.csrf
    else { throw BridgeFailure.denied }
    return id
  }
  internal func session(_ token: String, csrf: String?) throws -> UUID {
    guard running, store.authorized else {
      stop()
      throw BridgeFailure.denied
    }
    let id: UUID = try identity(token, csrf: csrf)
    clients[id]?.lastSeen = clock()
    return id
  }
  /// Returns the rights and CSRF token for a valid session token. A status
  /// check validates the session without extending its idle limit; only
  /// reminder traffic counts as activity.
  public func sessionState(_ token: String) throws -> (rights: ClientRights, csrf: String) {
    guard running, store.authorized else {
      stop()
      throw BridgeFailure.denied
    }
    let id: UUID = try identity(token, csrf: nil)
    guard let client = clients[id], let csrf = client.csrf else { throw BridgeFailure.denied }
    return (client.info.rights, csrf)
  }
  /// Ends the session belonging to the presented token, forgetting the client.
  public func endSession(_ token: String) {
    guard running, token.utf8.count <= maxSecretBytes else {
      return
    }
    let presented: String = credentialDigest(token)
    if let id = clients.first(where: { $0.value.sessionHash == presented })?.key {
      clients.removeValue(forKey: id)
    }
  }
  /// Returns the reminder lists shared with the session's client, without source inventory.
  public func sharedLists(_ token: String) throws -> [ReminderList] {
    let id: UUID = try session(token, csrf: nil)
    guard let client = clients[id] else { throw BridgeFailure.denied }
    let rights: ClientRights = client.info.rights
    guard rights.read else { throw BridgeFailure.denied }
    // Never return source/account inventory to a client.
    return try inventory().filter { rights.lists.contains($0.id) }.map { list in
      ReminderList(id: list.id, title: list.title, writable: list.writable)
    }
  }

  deinit {
    // Clients and sessions live in memory only; no teardown is required.
  }
}
