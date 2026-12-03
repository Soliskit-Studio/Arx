//
//  SectionsWorkerReplies.swift
//  Arx
//
//  Created by David Solis on 12/2/26.
//

import Darwin
import Foundation

// Preserve the ordinary one-read route without imposing source-stamp or
// helper-file admission. It reports no established build attribution.
nonisolated internal func sectionsOrdinaryReply(
  executable: URL,
  action: String,
  fields: [String: String],
  budgetSeconds: UInt64
) -> SectionsReply {
  let nonce: String = UUID().uuidString
  let deadline: UInt64 =
    DispatchTime.now().uptimeNanoseconds + budgetSeconds * workerNanosecondsPerSecond
  var ordinary: SectionsReply = SectionsWorkerTransport.call(
    executable: executable,
    arguments: [],
    action: action,
    fields: fields,
    expectations: SectionsWorkerTransport.ExchangeExpectations(
      expectedNonce: nonce,
      deadline: deadline
    )
  )
  ordinary.requestNonce = nonce
  return ordinary
}

// The source-stamped route: call with the expected stamps and trust the
// reply only if the helper file did not change around the exchange.
nonisolated internal func sectionsVerifiedReply(
  executable: URL,
  action: String,
  fields: [String: String],
  stamps: (revision: String, manifest: String),
  budgetSeconds: UInt64
) -> SectionsReply {
  let nonce: String = UUID().uuidString
  let deadline: UInt64 =
    DispatchTime.now().uptimeNanoseconds + budgetSeconds * workerNanosecondsPerSecond
  var result: SectionsReply = SectionsReply(
    state: "unknown",
    reason: "helper_identity_unverified"
  )
  do {
    let beforeHash: String = try SectionsBuildAttribution.helperDigest(
      executable,
      deadline: deadline
    )
    result = SectionsWorkerTransport.call(
      executable: executable,
      arguments: [],
      action: action,
      fields: fields,
      expectations: SectionsWorkerTransport.ExchangeExpectations(
        expectedNonce: nonce,
        expectedRevision: stamps.revision,
        expectedManifest: stamps.manifest,
        deadline: deadline
      )
    )
    let afterHash: String = try SectionsBuildAttribution.helperDigest(
      executable,
      deadline: deadline
    )
    guard beforeHash == afterHash else {
      throw SectionsBuildAttribution.AttributionFailure.unverified
    }
    result.helperFileSHA256 = beforeHash
  } catch {
    result = SectionsReply(
      state: "unknown",
      reason: "helper_identity_unverified",
      stage: result.stage
    )
  }
  // These values originate in the parent, never from decoded worker text.
  result.requestNonce = nonce
  result.sourceRevision = stamps.revision
  result.sourceManifest = stamps.manifest
  return result
}

nonisolated internal func markerSequenceMalformed(
  markers: [String], expected: [String], inner: [String]
) -> Bool {
  // The received lines must form an in-order subsequence of the expected
  // sequence for OUTER markers: out-of-order, duplicate or unknown-position
  // outer markers are malformed output, never silently absorbed.
  var cursor: Int = 0
  var innerPosition: Int = -1
  var reminderCycles: Int = 0
  // Reader markers are loss-tolerant: a lost line must never turn a valid
  // reply into a rejected one, and a present line never proves a read. A
  // marker stream cannot tell a duplicate or backward line from the next
  // reminder's cycle with lost lines, so the grammar takes the minimum-cycle
  // reading: the first reader line starts a cycle, and any line whose position
  // does not increase starts another one. The cycle count is bounded by the
  // worker's own 200-reminder limit. The window closes by OUTER progress: any
  // matched outer token after sections.read.before (including a lost
  // sections.read.after's successors, reply.encode) makes later reader lines
  // malformed. Every decoded identity and reply gate is unchanged.
  let windowClose: Array<String>.Index = expected.firstIndex(of: "sections.read.before") ?? -1
  for token in markers {
    if let position = inner.firstIndex(of: token) {
      guard cursor - 1 <= windowClose else {
        return true
      }
      if position <= innerPosition || innerPosition < 0 {
        reminderCycles += 1
        guard reminderCycles <= SectionsWorkerTransport.sectionsReminderBound else {
          return true
        }
      }
      innerPosition = position
      // A reader line proves the stream passed sections.read.before, so no
      // earlier outer marker may follow it; the window stays open at that bound.
      cursor = max(cursor, windowClose + 1)
      continue
    }
    guard let hit = expected[cursor...].firstIndex(of: token) else {
      return true
    }
    cursor = hit + 1
  }
  return false
}
