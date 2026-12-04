//
//  SectionsWorkerProcess.swift
//  Arx
//
//  Created by David Solis on 12/2/26.
//

import Darwin
import Foundation

// A fast permission refusal may close stdin before the write. Ignore only
// SIGPIPE for this thread so EPIPE becomes a caught error, not app death.
nonisolated internal func blockSIGPIPE() -> sigset_t {
  var blocked: sigset_t = sigset_t()
  var previous: sigset_t = sigset_t()
  sigemptyset(&blocked)
  sigaddset(&blocked, SIGPIPE)
  pthread_sigmask(SIG_BLOCK, &blocked, &previous)
  return previous
}

nonisolated internal func restoreSIGPIPE(_ previous: sigset_t) {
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
nonisolated internal func writeInput(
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
nonisolated internal func drainOutput(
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

nonisolated internal func encodeInput(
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

nonisolated internal func makeChildProcess(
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

nonisolated internal func classifyOutcome(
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
          startsWithBrace: output.split.rest.first == openBraceByte ? .yes : .negative,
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
  result.requestBound = false
  result.buildBound = false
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

nonisolated internal func exchangeDeadline(_ deadline: UInt64?) -> UInt64? {
  let until: UInt64 =
    deadline ?? (DispatchTime.now().uptimeNanoseconds + defaultDeadlineNanoseconds)
  guard DispatchTime.now().uptimeNanoseconds < until else {
    return nil
  }
  return until
}

nonisolated internal func killIfRunning(_ process: Process) {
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
  switch markers.startsWithBrace {
  case .yes:
    parts.append("starts_with_brace=yes")

  case .negative:
    parts.append("starts_with_brace=no")

  case .unknown:
    break
  }
  if let stage = markers.stage { parts.append("stage=" + stage) }
  return parts.joined(separator: "; ")
}

nonisolated internal func preparePipes(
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
