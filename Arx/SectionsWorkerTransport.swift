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
nonisolated private let nanosecondsPerSecond: UInt64 = 1_000_000_000
nonisolated private let gitRevisionHexLength: Int = 40
nonisolated private let manifestHexLength: Int = 64
nonisolated private let maxInputBytes: Int = 4_096
// 10 seconds.
nonisolated private let defaultDeadlineNanoseconds: UInt64 = 10_000_000_000
nonisolated private let pipeRetrySleepSeconds: Double = 0.025
nonisolated private let readChunkBytes: Int = 8_192
// The worker's self-terminating alarm.
nonisolated private let timeoutExitStatus: Int32 = 124
nonisolated private let unavailableExitStatus: Int32 = 69  // EX_UNAVAILABLE.
nonisolated private let protocolExitStatus: Int32 = 77  // EX_PROTOCOL.
nonisolated private let openBraceByte: UInt8 = 0x7B  // '{'.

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

  internal struct SummaryMarkers {
    internal var exitStatus: Int32?
    internal var startsWithBrace: Bool?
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

// Preserve the ordinary one-read route without imposing source-stamp or
// helper-file admission. It reports no established build attribution.
nonisolated private func sectionsOrdinaryReply(
  executable: URL,
  action: String,
  fields: [String: String],
  budgetSeconds: UInt64
) -> SectionsReply {
  let nonce: String = UUID().uuidString
  let deadline: UInt64 =
    DispatchTime.now().uptimeNanoseconds + budgetSeconds * nanosecondsPerSecond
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
nonisolated private func sectionsVerifiedReply(
  executable: URL,
  action: String,
  fields: [String: String],
  stamps: (revision: String, manifest: String),
  budgetSeconds: UInt64
) -> SectionsReply {
  let nonce: String = UUID().uuidString
  let deadline: UInt64 =
    DispatchTime.now().uptimeNanoseconds + budgetSeconds * nanosecondsPerSecond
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

nonisolated private func markerSequenceMalformed(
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

// A fast permission refusal may close stdin before the write. Ignore only
// SIGPIPE for this thread so EPIPE becomes a caught error, not app death.
nonisolated private func blockSIGPIPE() -> sigset_t {
  var blocked: sigset_t = sigset_t()
  var previous: sigset_t = sigset_t()
  sigemptyset(&blocked)
  sigaddset(&blocked, SIGPIPE)
  pthread_sigmask(SIG_BLOCK, &blocked, &previous)
  return previous
}

nonisolated private func restoreSIGPIPE(_ previous: sigset_t) {
  var previous: sigset_t = previous
  var pending: sigset_t = sigset_t()
  sigpending(&pending)
  if sigismember(&pending, SIGPIPE) == 1 {
    var received: Int32 = 0
    var blocked: sigset_t = sigset_t()
    sigemptyset(&blocked)
    sigaddset(&blocked, SIGPIPE)
    sigwait(&blocked, &received)
  }
  pthread_sigmask(SIG_SETMASK, &previous, nil)
}

nonisolated private func makeNonblocking(_ fileDescriptor: Int32) -> Bool {
  let flags: Int32 = fcntl(fileDescriptor, F_GETFL)
  return flags >= 0 && fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) == 0
}

// The input write shares the deadline: a child that never reads cannot stall
// the parent, and a fast refusal closing stdin fails the write with EPIPE.
nonisolated private func writeInput(
  _ bytes: Data,
  to writeDescriptor: Int32,
  until: UInt64
) -> Bool {
  var writeComplete: Bool = false
  var written: Int = 0
  while !writeComplete, DispatchTime.now().uptimeNanoseconds < until {
    let count: Int = bytes.withUnsafeBytes { buffer -> Int in
      guard let base = buffer.baseAddress else {
        return 0
      }
      return write(writeDescriptor, base + written, buffer.count - written)
    }
    if count > 0 {
      written += count
      writeComplete = written == bytes.count
    } else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
      Thread.sleep(forTimeInterval: pipeRetrySleepSeconds)
    } else {
      // EPIPE from a fast refusal, or another write error: the child never got
      // the full input, so the exchange cannot produce an accepted reply.
      break
    }
  }
  return writeComplete
}

// Drain stdout while the child runs so a full pipe can never stall it into the
// deadline; bytes past the aggregate bound are counted and discarded.
nonisolated private func drainOutput(
  from descriptor: Int32,
  process: Process,
  until: UInt64,
  caps: (nonMarker: Int, aggregate: Int)
) -> SectionsWorkerTransport.DrainOutcome {
  var output: Data = Data()
  var total: Int = 0
  var sawEOF: Bool = false
  var readFailed: Bool = false
  var chunk: [UInt8] = [UInt8](repeating: 0, count: readChunkBytes)
  drain: while DispatchTime.now().uptimeNanoseconds < until {
    while DispatchTime.now().uptimeNanoseconds < until {
      let count: Int = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
      if count > 0 {
        total += count
        if output.count < caps.aggregate {
          output.append(contentsOf: chunk.prefix(min(count, caps.aggregate - output.count)))
        }
      } else if count == 0 {
        sawEOF = true
        break
      } else if errno == EAGAIN || errno == EWOULDBLOCK {
        break
      } else {
        readFailed = true
        break drain
      }
    }
    // The exchange completes only when the output stream has closed AND the
    // child has finished; a reply already at EOF never makes the parent kill
    // a child that has simply not been reaped yet.
    if sawEOF, !process.isRunning { break }
    // A descendant holding stdout open after the child exits reaches this same
    // deadline; the parent never blocks on a post-exit read again.
    Thread.sleep(forTimeInterval: pipeRetrySleepSeconds)
  }
  return SectionsWorkerTransport.DrainOutcome(
    output: output,
    total: total,
    sawEOF: sawEOF,
    readFailed: readFailed
  )
}

nonisolated private func encodeInput(
  action: String,
  fields: [String: String],
  expectedNonce: String?
) -> Data? {
  var input: [String: String] = fields
  input["action"] = action
  if let expectedNonce {
    guard UUID(uuidString: expectedNonce)?.uuidString == expectedNonce else {
      return nil
    }
    input["requestNonce"] = expectedNonce
  }
  guard let bytes = try? JSONEncoder().encode(input), bytes.count <= maxInputBytes else {
    return nil
  }
  return bytes
}

nonisolated private func makeChildProcess(
  executable: URL,
  arguments: [String]
) -> SectionsWorkerTransport.ChildChannels {
  let process: Process = Process()
  process.executableURL = executable
  process.arguments = arguments
  let stdin: Pipe = Pipe()
  let stdout: Pipe = Pipe()
  process.standardInput = stdin
  process.standardOutput = stdout
  // No private diagnostic stream is retained or allowed to fill a pipe.
  process.standardError = FileHandle.nullDevice
  return SectionsWorkerTransport.ChildChannels(process: process, input: stdin, output: stdout)
}

nonisolated private func classifyOutcome(
  process: Process,
  writeComplete: Bool,
  output: SectionsWorkerTransport.ExchangeOutcome,
  bindings: SectionsWorkerTransport.ExpectedBindings
) -> SectionsReply {
  if output.split.overflow || output.drained.total > output.caps.aggregate {
    killIfRunning(process)
    return SectionsReply(state: "unknown", reason: "output_too_large")
  }
  if output.split.malformed {
    killIfRunning(process)
    return SectionsReply(
      state: "unknown",
      reason: "output_undecodable",
      transport: transportSummary(
        path: "markers",
        total: output.drained.total,
        body: output.split.rest.count,
        markers: SectionsWorkerTransport.SummaryMarkers()
      )
    )
  }
  if process.isRunning {
    killIfRunning(process)
    return timeoutReply(stage: output.split.stage)
  }
  process.waitUntilExit()
  if !output.drained.sawEOF {
    // The child exited but its output stream never closed before the deadline.
    return timeoutReply(stage: output.split.stage)
  }
  if process.terminationReason == .exit, process.terminationStatus == timeoutExitStatus {
    return timeoutReply(stage: output.split.stage)
  }
  // Each transport leg names its own fixed stop reason; none of these tokens
  // carries worker output, only the failed leg and a tiny status number.
  guard writeComplete else {
    return SectionsReply(state: "unknown", reason: "write_failed")
  }
  guard process.terminationReason == .exit else {
    return SectionsReply(
      state: "unknown",
      reason: "child_signaled_\(process.terminationStatus)",
      stage: output.split.stage ?? SectionsWorkerTransport.noMarkerStage
    )
  }
  guard [0, unavailableExitStatus, protocolExitStatus].contains(process.terminationStatus)
  else {
    return SectionsReply(
      state: "unknown",
      reason: "child_exit_\(process.terminationStatus)",
      stage: output.split.stage ?? SectionsWorkerTransport.noMarkerStage
    )
  }
  return decodeOutcome(process: process, output: output, bindings: bindings)
}

nonisolated private func decodeOutcome(
  process: Process,
  output: SectionsWorkerTransport.ExchangeOutcome,
  bindings: SectionsWorkerTransport.ExpectedBindings
) -> SectionsReply {
  guard var result = try? JSONDecoder().decode(SectionsReply.self, from: output.split.rest) else {
    return SectionsReply(
      state: "unknown",
      reason: "output_undecodable",
      transport: transportSummary(
        path: "json",
        total: output.drained.total,
        body: output.split.rest.count,
        markers: SectionsWorkerTransport.SummaryMarkers(
          exitStatus: process.terminationStatus,
          startsWithBrace: output.split.rest.first == openBraceByte,
          stage: output.split.stage
        )
      )
    )
  }
  // The worker's JSON is untrusted: the interval stage is never accepted from
  // the stream. A decoded reply always carries no stage; only the parent's
  // own transport-fate replies attach one, composed from validated markers.
  result.stage = nil
  result.transport = nil
  result.requestBound = nil
  result.buildBound = nil
  result.helperFileSHA256 = nil
  if let nonce = bindings.nonce {
    guard result.requestNonce == nonce else {
      return SectionsReply(state: "unknown", reason: "request_binding_unverified")
    }
    result.requestBound = true
  }
  if let revision = bindings.revision, let manifest = bindings.manifest {
    guard result.sourceRevision == revision, result.sourceManifest == manifest
    else {
      return SectionsReply(state: "unknown", reason: "build_binding_unverified")
    }
    result.buildBound = true
  }
  result.sourceRevision = nil
  result.sourceManifest = nil
  // Never display or trust a worker-supplied binding verdict.
  result.requestNonce = nil
  return result
}

nonisolated private func exchangeDeadline(_ deadline: UInt64?) -> UInt64? {
  let until: UInt64 =
    deadline ?? (DispatchTime.now().uptimeNanoseconds + defaultDeadlineNanoseconds)
  guard DispatchTime.now().uptimeNanoseconds < until else {
    return nil
  }
  return until
}

nonisolated private func killIfRunning(_ process: Process) {
  if process.isRunning {
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
  }
}

nonisolated private func timeoutReply(stage: String?) -> SectionsReply {
  SectionsReply(
    state: "unknown",
    reason: "timeout",
    stage: stage ?? SectionsWorkerTransport.noMarkerStage
  )
}

// Closed format only: fixed tokens and decimal counts computed by the parent.
// No byte of the worker's output is copied into the summary.
nonisolated private func transportSummary(
  path: String,
  total: Int,
  body: Int,
  markers: SectionsWorkerTransport.SummaryMarkers
) -> String {
  var parts: [String] = ["path=" + path, "bytes=\(total)", "body=\(body)"]
  if let exitStatus = markers.exitStatus { parts.append("exit=\(exitStatus)") }
  if let startsWithBrace = markers.startsWithBrace {
    parts.append("starts_with_brace=" + (startsWithBrace ? "yes" : "no"))
  }
  if let stage = markers.stage { parts.append("stage=" + stage) }
  return parts.joined(separator: "; ")
}

nonisolated private func preparePipes(
  _ child: SectionsWorkerTransport.ChildChannels, process: Process
) -> (output: Int32, input: Int32)? {
  let descriptor: Int32 = child.output.fileHandleForReading.fileDescriptor
  let writeDescriptor: Int32 = child.input.fileHandleForWriting.fileDescriptor
  guard makeNonblocking(descriptor), makeNonblocking(writeDescriptor) else {
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
    return nil
  }
  return (descriptor, writeDescriptor)
}
