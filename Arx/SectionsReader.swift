//
//  SectionsReader.swift
//  Arx
//
//  Maps the embedded helper's batch reply to section labels. A name is shown
//  only for a row that the helper verified; everything else is Unknown, never
//  "no section".
//

import BridgeCore
import Foundation

nonisolated private let maxListNameBytes: Int = 256

nonisolated internal enum SectionsReader {
  internal static let status: String =
    "Sections: read-only. Names appear only for lists a client can read, or Unknown."

  /// Pure mapping, separately testable. `ids` are the reminders being served;
  /// rows for any other id are ignored, and an id answered twice is Unknown.
  internal static func labels(from reply: SectionsReply, ids: [String]) -> [String: SectionLabel] {
    // The reply must answer this request.
    guard reply.state == "sections", reply.requestBound
    else {
      let reason: String = SectionsDiagnostics.diagnosticReason(reply.reason)
      return Dictionary(
        ids.map { ($0, SectionLabel.unknown(reason)) }
      ) { first, _ in first }
    }
    let rows: [SectionsEntry] = reply.results
    let wanted: Set<String> = Set(ids)
    var named: [String: String] = [:]
    var reasons: [String: String] = [:]
    var seen: Set<String> = Set<String>()
    var repeated: Set<String> = Set<String>()
    for row in rows {
      guard let id = row.reminderID, wanted.contains(id) else { continue }
      if !seen.insert(id).inserted {
        repeated.insert(id)
        continue
      }
      let isExactNameRow: Bool = row.state == "section" && row.reason == "exact_object_name"
      if isExactNameRow, let name = boundedName(row.actualSection) {
        named[id] = name
      } else {
        reasons[id] = SectionsDiagnostics.diagnosticReason(row.reason)
      }
    }
    var result: [String: SectionLabel] = [:]
    for id in ids {
      if repeated.contains(id) {
        result[id] = .unknown("membership unverified (conflicting rows)")
      } else if let name = named[id] {
        result[id] = .named(name)
      } else {
        result[id] = .unknown(reasons[id] ?? "membership unverified")
      }
    }
    return result
  }

  internal static func boundedName(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.utf8.count <= maxListNameBytes,
      !value.contains("\n"), !value.contains("\r")
    else { return nil }
    return value
  }

  /// One batch read of one list through the serial queue. Mapping runs on the caller's
  /// actor; only the wait is on the queue.
  internal static func read(
    sourceID: String, listID: String, ids: [String]
  ) async -> [String: SectionLabel] {
    let reply: SectionsReply = await SectionsReadQueue.shared.read(
      sourceID: sourceID,
      listID: listID
    )
    return labels(from: reply, ids: ids)
  }
}
