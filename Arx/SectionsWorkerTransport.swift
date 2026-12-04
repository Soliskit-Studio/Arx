//
//  SectionsWorkerTransport.swift
//  Arx
//
//  Transport to the embedded section-reading helper. Moved without behavior
//  change from the qualified local-proof build; no UI lives here.
//

import Darwin
import Foundation

// Fixed-shape rows in a batch reply, 64 KiB.
nonisolated private let sectionsRowByteCap: Int = 65_536
// Marker prefix and framing on top of the rows.
nonisolated private let sectionsReplySlackBytes: Int = 64
// A line still open at 33+ bytes is never a marker.
nonisolated private let markerScanPrefixBytes: Int = 33
// Longest valid marker line, newline included.
nonisolated private let maxMarkerLineBytes: Int = 32
nonisolated private let newlineByte: UInt8 = 0x0A
nonisolated private let stagePrefixLength: Int = 6  // "stage=".
nonisolated private let beforeSuffix: Int = 7  // ".before".
nonisolated private let afterSuffix: Int = 6  // ".after".
nonisolated internal let workerNanosecondsPerSecond: UInt64 = 1_000_000_000
nonisolated private let gitRevisionHexLength: Int = 40
nonisolated private let manifestHexLength: Int = 64
nonisolated internal let maxInputBytes: Int = 4_096
// 10 seconds.
nonisolated internal let defaultDeadlineNanoseconds: UInt64 = 10_000_000_000
nonisolated internal let pipeRetrySleepSeconds: Double = 0.025
nonisolated internal let readChunkBytes: Int = 8_192
// The worker's self-terminating alarm.
nonisolated internal let timeoutExitStatus: Int32 = 124
nonisolated internal let unavailableExitStatus: Int32 = 69  // EX_UNAVAILABLE.
nonisolated internal let protocolExitStatus: Int32 = 77  // EX_PROTOCOL.
nonisolated internal let openBraceByte: UInt8 = 0x7B  // '{'.

// The child is the ArxSectionsWorker helper tool embedded in this app bundle.
// It has no GUI, listener or permission request. Missing inherited access refuses.
internal enum SectionsWorkerTransport {
  nonisolated internal struct ChildChannels {
    internal let process: Process
    internal let input: Pipe
    internal let output: Pipe
  }

  internal struct BuildStamps {
    internal var enabled: Bool
    internal var revision: String
    internal var manifest: String
  }

  internal struct ExchangeExpectations {
    internal var expectedNonce: String?
    internal var expectedRevision: String?
    internal var expectedManifest: String?
    internal var deadline: UInt64?
  }

  // A summary marker that is genuinely three-valued: present-true,
  // present-false, or never observed.
  internal enum MarkerFlag {
    case unknown
    case yes
    case no
  }

  internal struct SummaryMarkers {
    internal var exitStatus: Int32?
    internal var startsWithBrace: MarkerFlag = .unknown
    internal var stage: String?
  }

  nonisolated internal struct ExchangeOutcome {
    internal let drained: DrainOutcome
    internal let split: MarkerSplit
    internal let caps: (nonMarker: Int, aggregate: Int)
  }

  nonisolated internal struct ExpectedBindings {
    internal let nonce: String?
    internal let revision: String?
    internal let manifest: String?
  }

  nonisolated internal struct DrainOutcome: Sendable {
    internal let output: Data
    internal let total: Int
    internal let sawEOF: Bool
    internal let readFailed: Bool
  }

  nonisolated internal struct MarkerSplit: Sendable {
    internal var stage: String?
    internal var rest: Data
    internal var overflow: Bool
    internal var malformed: Bool
  }

  // Fixed marker protocol: the worker emits complete lines "stage=<op>.<before|after>"
  // in program order, all before the result JSON. The parent validates them as
  // an in-order subsequence of the expected per-action sequence and composes a
  // bounded interval phrase from the last complete line. Byte bounds, fail
  // closed: non-marker bytes <= 16384, complete marker lines <= 512, and the
  // aggregate buffer <= 16896 at all times, so no partial or unknown line can
  // accumulate without bound.
  nonisolated internal static let markerByteCap: Int = 512
  nonisolated internal static let nonMarkerByteCap: Int = 16_384
  nonisolated internal static let aggregateByteCap: Int = 16_896
  // The batch action also carries the per-reminder reader markers: four fixed
  // lines (108 bytes) for each of at most 200 reminders, plus the outer lines.
  // Only the batch action gets this larger marker bound.
  nonisolated internal static let sectionsMarkerByteCap: Int = 24_576

  // Reader markers the batch worker's reader emits for each reminder, inside
  // the sections.read window. Within one reminder they come in this order, but
  // a stream may lose lines or repeat a cycle, so the parser counts cycles
  // rather than demanding one exact sequence.
  nonisolated internal static let sectionsInnerStages: [String] = [
    "objects.bind.before", "objects.bind.after",
    "membership.call.before", "membership.call.after",
  ]
  nonisolated internal static let sectionsReminderBound: Int = 200

  // Zero validated markers is its own closed wording, stated as-is: the child
  // died before the first marker, or the marker output was lost. It is never
  // silently folded into the plain no-stage phrases.
  nonisolated internal static let noMarkerStage: String =
    "no stage marker received (checkpoint not reached or output lost)"
  nonisolated internal static let expectedStages: [String: [String]] = [
    "labels": [
      "input.read", "permission.check", "store.create", "lists.enumerate",
      "labels.validate", "reply.encode",
    ],
    "locate": [
      "input.read", "permission.check", "store.create", "calendar.bind",
      "predicate.create", "reminders.fetch", "row.check", "reply.encode",
    ],
    "read": [
      "input.read", "permission.check", "store.create", "calendar.bind",
      "framework.load", "objects.bind", "membership.call", "reply.encode",
    ],
    "sections": [
      "input.read", "permission.check", "store.create", "calendar.bind",
      "sections.enumerate", "framework.load", "sections.read", "reply.encode",
    ],
  ]
  nonisolated internal static let stagePhrases: [String: String] = [
    "input.read": "input read",
    "permission.check": "permission checking",
    "store.create": "EventKit setup",
    "lists.enumerate": "list enumeration",
    "labels.validate": "label checking",
    "reply.encode": "report encoding",
    "calendar.bind": "list binding",
    "predicate.create": "query setup",
    "reminders.fetch": "reminder lookup",
    "row.check": "reminder check",
    "framework.load": "framework loading",
    "objects.bind": "object selection",
    "membership.call": "section lookup",
    "sections.enumerate": "reminder enumeration",
    "sections.read": "section reads",
  ]

  nonisolated internal static func markerCap(for action: String) -> Int {
    action == "sections" ? sectionsMarkerByteCap : markerByteCap
  }

  // The batch reply carries up to 64KB of fixed-shape rows plus its marker
  // prefix; every other action keeps the original bounds.
  nonisolated internal static func outputCaps(for action: String) -> (
    nonMarker: Int, aggregate: Int
  ) {
    action == "sections"
      ? (
        sectionsRowByteCap, sectionsRowByteCap + sectionsMarkerByteCap + sectionsReplySlackBytes
      ) : (nonMarkerByteCap, aggregateByteCap)
  }

  nonisolated internal static func splitMarkers(_ output: Data, action: String) -> MarkerSplit {
    let operations: [String] = expectedStages[action] ?? []
    let expected: [String] = operations.flatMap { [$0 + ".before", $0 + ".after"] }
    var markers: [String] = []
    var markerBytes: Int = 0
    var rest: Data = output
    let caps: (nonMarker: Int, aggregate: Int) = outputCaps(for: action)
    let markerLimit: Int = markerCap(for: action)
    let inner: [String] = action == "sections" ? sectionsInnerStages : []
    // A line still open at 33+ bytes can never be a valid marker and stays in
    // the non-marker rest; a partial line at the end likewise stays behind.
    while let newline = rest.prefix(markerScanPrefixBytes).firstIndex(of: newlineByte) {
      let line: Data = rest[...newline]
      guard line.count <= maxMarkerLineBytes,
        let text = String(data: line, encoding: .utf8),
        text.hasPrefix("stage="), text.hasSuffix("\n")
      else { break }
      let token: String = String(text.dropFirst(stagePrefixLength).dropLast(1))
      guard expected.contains(token) || inner.contains(token) else { break }
      markers.append(token)
      markerBytes += line.count
      if markerBytes > markerLimit {
        return MarkerSplit(stage: nil, rest: output, overflow: true, malformed: false)
      }
      rest = Data(rest.dropFirst(line.count))
    }
    if rest.count > caps.nonMarker {
      return MarkerSplit(stage: nil, rest: output, overflow: true, malformed: false)
    }
    if markerSequenceMalformed(markers: markers, expected: expected, inner: inner) {
      return MarkerSplit(stage: nil, rest: output, overflow: false, malformed: true)
    }
    var stage: String?
    if let last = markers.last {
      let isBefore: Bool = last.hasSuffix(".before")
      let operation: String = String(last.dropLast(isBefore ? beforeSuffix : afterSuffix))
      let phrase: String = stagePhrases[operation] ?? operation
      if isBefore {
        stage = "during " + phrase
      } else if let index = operations.firstIndex(of: operation), index + 1 < operations.count {
        let next: String = stagePhrases[operations[index + 1]] ?? operations[index + 1]
        stage = "after " + phrase + ", before " + next
      } else {
        stage = "after " + phrase
      }
    }
    return MarkerSplit(stage: stage, rest: rest, overflow: false, malformed: false)
  }

  nonisolated internal static func call(
    action: String, fields: [String: String], budgetSeconds: UInt64
  ) -> SectionsReply {
    guard let executable = Bundle.main.url(forAuxiliaryExecutable: "ArxSectionsWorker") else {
      return SectionsReply(state: "unknown", reason: "spawn_unavailable")
    }
    return callWithBuildContext(
      executable: executable,
      action: action,
      fields: fields,
      stamps: BuildStamps(
        enabled: ARXSectionWorker.requiresAttribution(),
        revision: ARXSectionWorker.sourceRevision(),
        manifest: ARXSectionWorker.sourceManifest()
      ),
      budgetSeconds: budgetSeconds
    )
  }

  // Exact production orchestration, separately callable with disposable child
  // fixtures. No fixture uses the real app helper or a provider.
  nonisolated internal static func callWithBuildContext(
    executable: URL,
    action: String,
    fields: [String: String],
    stamps: BuildStamps,
    budgetSeconds: UInt64
  ) -> SectionsReply {
    // All admission hashing and the child exchange share one budget. Batch
    // callers pass a budget above the worker's 30-second self-terminating
    // alarm; every other caller keeps the original 10 seconds.
    let stampsAdmitted: Bool =
      stamps.enabled
      && SectionsBuildAttribution.lowercaseHex(stamps.revision, count: gitRevisionHexLength)
      && SectionsBuildAttribution.lowercaseHex(stamps.manifest, count: manifestHexLength)
    if !stampsAdmitted {
      return sectionsOrdinaryReply(
        executable: executable,
        action: action,
        fields: fields,
        budgetSeconds: budgetSeconds
      )
    }
    return sectionsVerifiedReply(
      executable: executable,
      action: action,
      fields: fields,
      stamps: (revision: stamps.revision, manifest: stamps.manifest),
      budgetSeconds: budgetSeconds
    )
  }

  // Synthetic tests substitute the child executable and arguments. The protocol,
  // 10-second deadline, output bound and exit-status rules below stay identical.
  nonisolated internal static func call(
    executable: URL,
    arguments: [String],
    action: String,
    fields: [String: String],
    expectations: ExchangeExpectations
  ) -> SectionsReply {
    guard
      let bytes = encodeInput(
        action: action, fields: fields, expectedNonce: expectations.expectedNonce
      )
    else {
      return SectionsReply(state: "unknown", reason: "input_unavailable")
    }
    let child: ChildChannels = makeChildProcess(
      executable: executable,
      arguments: arguments
    )
    let process: Process = child.process
    // A fast permission refusal may close stdin before this write. Ignore only
    // SIGPIPE for this thread so EPIPE becomes a caught error, not app death.
    let previousMask: sigset_t = blockSIGPIPE()
    defer { restoreSIGPIPE(previousMask) }
    // One deadline bounds everything that waits on the child: the input write,
    // the run and the output drain. Launch itself is a single spawn call that
    // refuses fast on a missing child. The worker enforces SIGALRM at entry.
    guard let until: UInt64 = exchangeDeadline(expectations.deadline) else {
      return SectionsReply(state: "unknown", reason: "timeout")
    }
    do {
      try process.run()
    } catch {
      // A missing or unexecutable child refuses without any waiting.
      return SectionsReply(state: "unknown", reason: "spawn_failed")
    }
    // Both pipe ends must be nonblocking so no child behavior can stall the
    // parent past the deadline; failing to set that refuses the exchange closed.
    guard let pipes = preparePipes(child, process: process) else {
      return SectionsReply(state: "unknown", reason: "pipe_setup_failed")
    }
    // The input write shares the deadline: a child that never reads cannot stall
    // the parent, and a fast refusal closing stdin fails the write with EPIPE.
    let writeComplete: Bool = writeInput(bytes, to: pipes.input, until: until)
    try? child.input.fileHandleForWriting.close()
    // Drain stdout while the child runs so a full pipe can never stall it into
    // the deadline; bytes past the aggregate bound are counted and discarded.
    // Each read rechecks the deadline, so even a continuously writing child
    // cannot hold the parent past it.
    let caps: (nonMarker: Int, aggregate: Int) = outputCaps(for: action)
    let drained: DrainOutcome = drainOutput(
      from: pipes.output,
      process: process,
      until: until,
      caps: caps
    )
    if drained.readFailed {
      killIfRunning(process)
      return SectionsReply(state: "unknown", reason: "read_failed")
    }
    // Marker extraction happens before fate classification so a stopped child
    // can name the bounded interval it reached. Overflow and malformed marker
    // sequences fail closed here, after any needed kill.
    let split: Self.MarkerSplit = splitMarkers(drained.output, action: action)
    return classifyOutcome(
      process: process,
      writeComplete: writeComplete,
      output: ExchangeOutcome(drained: drained, split: split, caps: caps),
      bindings: ExpectedBindings(
        nonce: expectations.expectedNonce,
        revision: expectations.expectedRevision,
        manifest: expectations.expectedManifest
      )
    )
  }
}
