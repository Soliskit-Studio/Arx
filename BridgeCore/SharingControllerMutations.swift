//
//  SharingControllerMutations.swift
//  Arx
//
//  Created by David Solis on 12/2/26.
//

import Foundation

#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif

extension SharingController {
  private func validateCommandFields(_ command: Mutation) throws {
    if let fields = command.fields {
      if let field = fields.invalidBasicField(from: command.base?.fields) {
        throw WriteFailure(.invalid, outcome: .refused, invalidField: field)
      }
      if fields.alarms != command.base?.fields.alarms {
        guard fields.alarms.count <= ReminderFields.maxAlarmsPerReminder else {
          throw BridgeFailure.invalid
        }
        for alarm in fields.alarms { try alarm.validate() }
      }
      if fields.repeats != command.base?.fields.repeats {
        guard fields.repeats.count <= ReminderFields.maxRepeatRulesPerReminder else {
          throw BridgeFailure.invalid
        }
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
      // Keep a digest, not the request: a repeat still matches exactly, and a large
      // request doesn't stay in memory until the session ends
      let digest: SHA256.Digest = SHA256.hash(data: try encoder.encode(command))
      if let previous = clients[id]?.operations[command.operationID] {
        outcome = .committed
        guard previous.0 == digest else { throw BridgeFailure.conflict }
        try require(id, list: command.listID, action: command.action)
        guard let prior = previous.1 else {
          return nil
        }
        // Certainty survives access changes, but cached contents do not cross them.
        let current: SharedReminder = try store.current(prior.id)
        try require(id, list: current.listID, action: nil)
        return current
      }
      guard clients[id]?.uncertain.contains(command.operationID) != true else {
        throw BridgeFailure.ambiguous
      }
      outcome = .refused
      try require(id, list: command.listID, action: command.action)
      // The replay record is never evicted: a session past the cap must pair again.
      let recordedOps: Int =
        (clients[id]?.operations.count ?? 0) + (clients[id]?.uncertain.count ?? 0)
      guard recordedOps < maxRecordedOps else {
        throw BridgeFailure.sessionFull
      }
      try validateCommandFields(command)
      let result: SharedReminder? = try applyMutation(command, id: id, outcome: &outcome)
      clients[id]?.operations[command.operationID] = (digest, result)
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
      try require(id, list: destination, action: .move)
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
      let title: String = current.fields.title
      let expected: String = title.isEmpty ? "DELETE" : title
      guard command.confirmation == expected else { throw BridgeFailure.invalid }
      outcome = .unknown
      clients[id]?.uncertain.insert(command.operationID)
      try store.remove(current)
      return nil
    }
  }
}
