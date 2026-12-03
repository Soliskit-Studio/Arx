//
//  SharingController.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation

private let maxClients: Int = 20
private let maxLabelLength: Int = 80
private let pairingSecretBytes: Int = 16
private let pairingExpiryInterval: TimeInterval = 120
private let failedPairingWindowSeconds: TimeInterval = 60
private let maxSecretBytes: Int = 128  // Longest accepted secret or token, in UTF-8 bytes.
private let maxFailedPairings: Int = 10
private let sessionTokenBytes: Int = 32
private let sessionAge: TimeInterval = 86_400  // One day.
private let sessionIdle: TimeInterval = 1_800  // 30 minutes.
private let maxCursorBytes: Int = 8_192
private let maxReadsPerClient: Int = 4
private let maxRecordedOps: Int = 500
private let maxAlarmsPerReminder: Int = 10
private let maxRepeatRules: Int = 10

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

/// Coordinates pairing, sessions and scoped reminder access for paired bridge clients.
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

  private struct Cursor: Codable {
    var client: UUID
    var list: String
    var boundary: String
  }

  /// The reminder store this controller shares with paired clients.
  public let store: any ReminderStore
  /// Whether the controller is accepting client traffic.
  public private(set) var running: Bool = false
  private var clients: [UUID: Client] = [:]
  private var failedPairings: [Date] = []
  private let clock: @Sendable () -> Date
  private let credentialDigest: (String) -> String

  /// Paired clients, sorted by label.
  public var clientInfo: [ClientInfo] {
    prune()
    return clients.values.map(\.info).sorted { $0.label < $1.label }
  }

  private var activeReads: Set<UUID> = []
  private let cursorKey: SymmetricKey = SymmetricKey(size: .bits256)

  /// Creates a controller that digests pairing credentials with the built-in digest.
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
    return (0..<bytes).map { _ in
      String(format: "%02x", UInt8.random(in: .min ... .max, using: &random))
    }.joined()
  }
  internal static func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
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
  private func identity(_ token: String, csrf: String? = nil) throws -> UUID {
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
  private func session(_ token: String, csrf: String? = nil) throws -> UUID {
    guard running, store.authorized else {
      stop()
      throw BridgeFailure.denied
    }
    let id: UUID = try identity(token, csrf: csrf)
    clients[id]?.lastSeen = clock()
    return id
  }
  /// Returns the rights and CSRF token for a valid session token.
  public func sessionState(_ token: String) throws -> (rights: ClientRights, csrf: String) {
    let id: UUID = try session(token)
    guard let client = clients[id], let csrf = client.csrf else { throw BridgeFailure.denied }
    return (client.info.rights, csrf)
  }
  /// Returns the reminder lists shared with the session's client, without source inventory.
  public func sharedLists(_ token: String) throws -> [ReminderList] {
    let id: UUID = try session(token)
    guard let client = clients[id] else { throw BridgeFailure.denied }
    let rights: ClientRights = client.info.rights
    guard rights.read else { throw BridgeFailure.denied }
    // Never return source/account inventory to a client.
    return try inventory().filter { rights.lists.contains($0.id) }.map { list in
      ReminderList(id: list.id, title: list.title, writable: list.writable)
    }
  }
  private func require(_ id: UUID, list: String, action: Mutation.Action? = nil) throws -> UInt64 {
    guard running, store.authorized, let client = clients[id],
      client.info.rights.lists.contains(list),
      try store.lists().contains(where: { $0.id == list })
    else { throw BridgeFailure.denied }
    if let action {
      guard action == .delete ? client.info.rights.delete : client.info.rights.manage,
        try store.lists().contains(where: { $0.id == list && $0.writable })
      else { throw BridgeFailure.denied }
    } else if !client.info.rights.read {
      throw BridgeFailure.denied
    }
    return client.revision
  }

  private func openCursor(_ value: String?, client: UUID, list: String) throws -> String? {
    guard let value else {
      return nil
    }
    guard value.utf8.count <= maxCursorBytes, let data = Data(base64Encoded: value) else {
      throw BridgeFailure.invalid
    }
    do {
      let bytes: Data = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: cursorKey)
      let cursor: SharingController.Cursor = try JSONDecoder().decode(Cursor.self, from: bytes)
      guard cursor.client == client, cursor.list == list else { throw BridgeFailure.invalid }
      return cursor.boundary
    } catch { throw BridgeFailure.invalid }
  }
  private func sealCursor(_ boundary: String?, client: UUID, list: String) throws -> String? {
    guard let boundary else {
      return nil
    }
    let bytes: Data = try JSONEncoder().encode(
      Cursor(client: client, list: list, boundary: boundary)
    )
    guard let sealed = try AES.GCM.seal(bytes, using: cursorKey).combined else {
      throw BridgeFailure.unavailable
    }
    return sealed.base64EncodedString()
  }
  /// Reads a page of reminders from a shared list, optionally paged by sealed cursors.
  public func read(
    _ token: String, list: String, after: String? = nil, before: String? = nil
  ) async throws -> ReminderPage {
    let id: UUID = try session(token)
    let revision: UInt64 = try require(id, list: list)
    guard after == nil || before == nil else { throw BridgeFailure.invalid }
    let afterID: String? = try openCursor(after, client: id, list: list)
    let beforeID: String? = try openCursor(before, client: id, list: list)
    guard activeReads.count < maxReadsPerClient, !activeReads.contains(id) else {
      throw BridgeFailure.rateLimited
    }
    activeReads.insert(id)
    defer { activeReads.remove(id) }
    let identifiers: [String] = try await store.reminderIDs(in: list)
    _ = try session(token)
    guard try require(id, list: list) == revision else { throw BridgeFailure.denied }
    // EventKit has no paged fetch API. Only identifiers survive its fetch; at
    // most one page is converted to wire snapshots. Cursors are not grants.
    let sorted: [String] = Set(identifiers).sorted()
    let page: [String] = pageWindow(
      sorted: sorted,
      afterID: afterID,
      beforeID: beforeID,
      before: before
    )
    // Current store membership, not the asynchronous snapshot, is authoritative.
    let items: [SharedReminder] = currentPageItems(page: page, list: list, store: store)
    // Labels are read after the items so that they describe the same page. Re-check the
    // client's access afterwards, as for the identifier fetch above.
    // A list over the helper's bound reads as Unknown without starting a read. The
    // count comes from this same fetch, so a list that shrinks is read again.
    let labels: [String: SectionLabel] =
      identifiers.count > ReminderPage.sectionReadLimit
      ? Dictionary(
        items.map { item in
          (item.id, SectionLabel.unknown("list over \(ReminderPage.sectionReadLimit) reminders"))
        }
      ) { first, _ in first }
      : await store.sectionLabels(in: list, ids: items.map(\.id))
    _ = try session(token)
    guard try require(id, list: list) == revision else { throw BridgeFailure.denied }
    var sections: [String: SectionLabel] = [:]
    for item in items { sections[item.id] = labels[item.id] ?? .unavailable }
    return ReminderPage(
      items: items,
      sections: sections,
      next: try sealCursor(
        page.last.flatMap { last in sorted.last.map { $0 > last } == true ? last : nil },
        client: id,
        list: list
      ),
      previous: try sealCursor(
        page.first.flatMap { first in sorted.first.map { $0 < first } == true ? first : nil },
        client: id,
        list: list
      )
    )
  }
  private func validateCommandFields(_ command: Mutation) throws {
    if let fields = command.fields {
      var basic: ReminderFields = fields
      basic.alarms = []
      basic.repeats = []
      try basic.validate()
      if fields.alarms != command.base?.fields.alarms {
        guard fields.alarms.count <= maxAlarmsPerReminder else { throw BridgeFailure.invalid }
        for alarm in fields.alarms { try alarm.validate() }
      }
      if fields.repeats != command.base?.fields.repeats {
        guard fields.repeats.count <= maxRepeatRules else { throw BridgeFailure.invalid }
        for rule in fields.repeats { try rule.validate() }
      }
    }
  }
  private func verifiedCurrent(
    _ command: Mutation
  ) throws -> (base: SharedReminder, current: SharedReminder) {
    guard let itemID = command.itemID, let base = command.base,
      base.id == itemID, base.listID == command.listID
    else { throw BridgeFailure.denied }
    let current: SharedReminder
    do { current = try store.current(itemID) } catch { throw BridgeFailure.denied }
    guard current.listID == command.listID else { throw BridgeFailure.denied }
    guard current == base else { throw BridgeFailure.conflict }
    return (base, current)
  }
  private func applyMutation(
    _ command: Mutation,
    id: UUID,
    outcome: inout WriteOutcome
  ) throws -> SharedReminder? {
    var result: SharedReminder?
    // Mark before entering store: a throwing save may already have committed.
    do {
      if command.action == .create {
        guard let fields = command.fields, command.itemID == nil, command.base == nil else {
          throw BridgeFailure.invalid
        }
        outcome = .unknown
        clients[id]?.uncertain.insert(command.operationID)
        result = try store.create(in: command.listID, fields: fields)
      } else {
        result = try applyVerified(command, id: id, outcome: &outcome)
      }
    } catch let refusal as PrecommitRefusal {
      clients[id]?.uncertain.remove(command.operationID)
      throw WriteFailure(refusal.failure, outcome: .refused)
    }
    return result
  }
  /// Applies a mutation on behalf of a session, preserving outcome certainty across provider loss.
  public func mutate(_ token: String, csrf: String, command: Mutation) throws -> SharedReminder? {
    var outcome: WriteOutcome = WriteOutcome.unknown
    do {
      let id: UUID = try identity(token, csrf: csrf)
      guard clients[id] != nil else { throw BridgeFailure.denied }
      // Preserve certainty before provider loss can invalidate all clients.
      if clients[id]?.operations[command.operationID] != nil { outcome = .committed }
      guard store.authorized else {
        stop()
        throw BridgeFailure.denied
      }
      clients[id]?.lastSeen = clock()
      let encoder: JSONEncoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      let encoded: Data = try encoder.encode(command)
      if let previous = clients[id]?.operations[command.operationID] {
        outcome = .committed
        guard previous.0 == encoded else { throw BridgeFailure.conflict }
        _ = try require(id, list: command.listID, action: command.action)
        guard let prior = previous.1 else {
          return nil
        }
        // Certainty survives access changes, but cached contents do not cross them.
        let current: SharedReminder = try store.current(prior.id)
        _ = try require(id, list: current.listID)
        return current
      }
      guard clients[id]?.uncertain.contains(command.operationID) != true else {
        throw BridgeFailure.ambiguous
      }
      outcome = .refused
      _ = try require(id, list: command.listID, action: command.action)
      // The replay record is never evicted: a session past the cap must pair again.
      let recordedOps: Int =
        (clients[id]?.operations.count ?? 0) + (clients[id]?.uncertain.count ?? 0)
      guard recordedOps < maxRecordedOps else {
        throw BridgeFailure.sessionFull
      }
      try validateCommandFields(command)
      let result: SharedReminder? = try applyMutation(command, id: id, outcome: &outcome)
      clients[id]?.operations[command.operationID] = (encoded, result)
      clients[id]?.uncertain.remove(command.operationID)
      return result
    } catch let failure as WriteFailure {
      throw failure
    } catch {
      throw WriteFailure(error as? BridgeFailure ?? .ambiguous, outcome: outcome)
    }
  }

  private func applyVerified(
    _ command: Mutation,
    id: UUID,
    outcome: inout WriteOutcome
  ) throws -> SharedReminder? {
    let verified: (base: SharedReminder, current: SharedReminder) = try verifiedCurrent(command)
    var current: SharedReminder = verified.current
    let base: SharedReminder = verified.base
    switch command.action {
    case .create:
      throw BridgeFailure.invalid

    case .edit:
      guard let fields = command.fields, fields.completed == current.fields.completed else {
        throw BridgeFailure.invalid
      }
      current.fields = fields
      outcome = .unknown
      clients[id]?.uncertain.insert(command.operationID)
      return try store.save(current, replacing: base)

    case .move:
      guard let destination = command.destination else { throw BridgeFailure.invalid }
      _ = try require(id, list: destination, action: .move)
      current.listID = destination
      outcome = .unknown
      clients[id]?.uncertain.insert(command.operationID)
      return try store.save(current, replacing: base)

    case .complete, .reopen:
      current.fields.completed = command.action == .complete
      outcome = .unknown
      clients[id]?.uncertain.insert(command.operationID)
      return try store.save(current, replacing: base)

    case .delete:
      guard command.confirmation == current.fields.title else { throw BridgeFailure.invalid }
      outcome = .unknown
      clients[id]?.uncertain.insert(command.operationID)
      try store.remove(current)
      return nil
    }
  }

  deinit {
    // Clients and sessions live in memory only; no teardown is required.
  }
}

// One page of identifiers around the open cursors. A concurrent deletion may
// remove everything beyond a valid boundary; recover the nearest remaining
// page rather than claiming the whole list is empty.
private func pageWindow(
  sorted: [String], afterID: String?, beforeID: String?, before: String?
) -> [String] {
  let candidates: [String] = sorted.filter { key in
    if let afterID, key <= afterID {
      return false
    }
    if let beforeID, key >= beforeID {
      return false
    }
    return true
  }
  if candidates.isEmpty, afterID != nil || beforeID != nil {
    return before == nil ? Array(sorted.suffix(100)) : Array(sorted.prefix(100))
  }
  return before == nil ? Array(candidates.prefix(100)) : Array(candidates.suffix(100))
}

@MainActor
private func currentPageItems(
  page: [String], list: String, store: any ReminderStore
) -> [SharedReminder] {
  page.compactMap { key -> SharedReminder? in
    guard let item = try? store.current(key), item.listID == list else {
      return nil
    }
    return item
  }
}
