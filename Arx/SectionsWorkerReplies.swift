//
//  SectionsWorkerReplies.swift
//  Arx
//
//  Created by David Solis on 12/2/26.
//

import Darwin
import Foundation

// One read through the helper, bound to this request by a fresh nonce.
nonisolated internal func sectionsReply(
  executable: URL,
  action: String,
  fields: [String: String],
  budgetSeconds: UInt64
) -> SectionsReply {
  let nonce: String = UUID().uuidString
  let deadline: UInt64 =
    DispatchTime.now().uptimeNanoseconds + budgetSeconds * workerNanosecondsPerSecond
  var reply: SectionsReply = SectionsWorkerTransport.call(
    executable: executable,
    arguments: [],
    action: action,
    fields: fields,
    expectations: SectionsWorkerTransport.ExchangeExpectations(
      expectedNonce: nonce,
      deadline: deadline
    )
  )
  reply.requestNonce = nonce
  return reply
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
