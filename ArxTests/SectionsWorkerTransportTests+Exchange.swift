//
//  SectionsWorkerTransportTests+Exchange.swift
//  Arx
//
//  Created by David Solis on 12/5/26.
//

import Foundation
import Testing

@testable import Arx

extension SectionsWorkerTransportTests {
  @Test
  internal func launchWritesInputAndDecodesReply() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      input=$(cat)
      case "$input" in
        *'"action":"read"'*) ;;
        *) exit 64 ;;
      esac
      printf '%s' '{"state":"section","reason":"exact_object_candidate","sectionMatched":true}'
      exit 0
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "section")
    #expect(reply.sectionMatched)
  }

  @Test
  internal func acceptedWorkerStatusesReturnReply() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    for status in [69, 77] {
      let child: URL = try makeChild(
        """
        cat > /dev/null
        printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
        exit \(status)
        """,
        into: artifacts
      )
      let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
      #expect(reply.state == "unknown")
      #expect(reply.reason == "fixture_no_provider")
    }
  }

  @Test
  internal func unlistedExitStatusNamesTheCode() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf '%s' '{"state":"section","reason":"exact_object_candidate","sectionMatched":true}'
      exit 1
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "child_exit_1")
  }

  @Test
  internal func workerExitStatusesAreNamed() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    for status in [64, 70, 74] {
      let child: URL = try makeChild(
        """
        cat > /dev/null
        exit \(status)
        """,
        into: artifacts
      )
      let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
      #expect(reply.state == "unknown")
      #expect(reply.reason == "child_exit_\(status)")
    }
  }

  @Test
  internal func sectionsTooLargeRefusalPassesThrough() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf '%s' '{"state":"unknown","reason":"sections_too_large"}'
      exit 77
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(
      child, action: "sections", fields: ["sourceID": "fixture-source", "listID": "fixture-list"]
    )
    #expect(reply.state == "unknown")
    #expect(reply.reason == "sections_too_large")
  }

  @Test
  internal func workerDeadlineExitIsReportedAsTimeout() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      exit 124
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "timeout")
  }

  @Test
  internal func signalDeathNamesTheSignalNotTimeout() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      kill -KILL $$
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "child_signaled_9")
  }

  @Test
  internal func malformedOutputIsUndecodable() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf '%s' 'not a sections reply'
      exit 0
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "output_undecodable")
  }

  @Test
  internal func oversizedOutputIsUnavailableWithoutReachingTheDeadline() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      dd if=/dev/zero bs=1024 count=20 2>/dev/null | tr '\\0' 'x'
      exit 0
      """,
      into: artifacts
    )
    let started: Date = Date()
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    let elapsed: TimeInterval = Date().timeIntervalSince(started)
    // The parent drains while the child runs, so a full pipe never stalls the
    // writer into the deadline; oversize is classified from the byte count.
    #expect(reply.state == "unknown")
    #expect(reply.reason == "output_too_large")
    #expect(elapsed < 8)
  }

  @Test
  internal func largeValidReplyDecodesAcrossPipeCapacity() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      padding=$(head -c 15000 < /dev/zero | tr '\\0' 'x')
      printf '{"state":"unknown","reason":"%s"}' "$padding"
      exit 0
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == String(repeating: "x", count: 15_000))
  }

  @Test
  internal func nonexistentExecutableIsSpawnFailed() async {
    let missing: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("sections-transport-missing-" + UUID().uuidString)
    let reply: SectionsReply = await call(missing, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "spawn_failed")
  }

  @Test
  internal func childClosingStdinEarlyIsUnavailable() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      exit 0
      """,
      into: artifacts
    )
    // Whether the input write lands first or meets EPIPE, the exchange refuses
    // and names the leg it actually saw.
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(["write_failed", "output_undecodable"].contains(reply.reason))
  }

  @Test
  internal func descendantHoldingStdoutEndsAtTheDeadline() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      ( exec sleep 12 ) &
      printf '%s' "$!" > "$(dirname "$0")/descendant.pid"
      cat > /dev/null
      printf '%s' '{"state":"section","reason":"exact_object_candidate","sectionMatched":true}'
      exit 0
      """,
      into: artifacts
    )
    let pidFile: URL = child.deletingLastPathComponent().appendingPathComponent("descendant.pid")
    let started: Date = Date()
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    let elapsed: TimeInterval = Date().timeIntervalSince(started)
    // The child replied and exited, but its descendant keeps stdout open; the
    // parent stops waiting at the same deadline instead of reading forever.
    #expect(reply.state == "unknown")
    #expect(reply.reason == "timeout")
    #expect(elapsed >= 8 && elapsed < 20)
    // The fixture owns this descendant: it outlives the parent deadline by two
    // seconds and then exits on its own. Verify expiry without ever signalling
    // it, so a reused PID can never catch a blind signal.
    let pidText: String = try String(contentsOf: pidFile, encoding: .utf8)
    let pid: Int32 = try #require(Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))
    var gone: Bool = false
    for _ in 0..<200 {
      if kill(pid, 0) != 0, errno == ESRCH {
        gone = true
        break
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    #expect(gone)
  }

  @Test
  internal func parentDeadlineStopsRunawayChild() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      exec sleep 60
      """,
      into: artifacts
    )
    let started: Date = Date()
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    let elapsed: TimeInterval = Date().timeIntervalSince(started)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "timeout")
    #expect(elapsed >= 8 && elapsed < 20)
  }

  @Test
  internal func refusalDoesNotRetryTheChild() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let countFile: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("sections-launches-" + UUID().uuidString)
    artifacts.paths.append(countFile)
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'launched\\n' >> '\(countFile.path)'
      exit 1
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    let launches: Int = try String(contentsOf: countFile, encoding: .utf8)
      .split(separator: "\n").count
    #expect(reply.state == "unknown")
    #expect(reply.reason == "child_exit_1")
    #expect(launches == 1)
  }

  @MainActor
  @Test
  internal func fixedReasonPhrasesCoverTheNewTokens() {
    #expect(
      SectionsDiagnostics.diagnosticReason("sections_too_large")
        == "section labels too large; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("child_exit_70")
        == "worker exited, code 70; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("child_signaled_6")
        == "worker stopped by signal 6; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("child_exit_abc")
        == "unrecognized result; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("child_signaled_")
        == "unrecognized result; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("output_too_large")
        == "reply too large; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("spawn_failed")
        == "worker launch failed; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("worker_unavailable")
        == "worker result unavailable; read unknown")
  }

  @Test
  internal func sameAppFixtureWorkerRefusesBeforeAnyProvider() async throws {
    let app: URL = try #require(Bundle.main.executableURL)
    let reply: SectionsReply = await Task.detached {
      SectionsWorkerTransport.call(
        executable: app,
        arguments: ["--sections-local-worker", "--sections-local-fixtures"],
        action: "read",
        fields: Self.readFields,
        expectations: SectionsWorkerTransport.ExchangeExpectations()
      )
    }.value
    #expect(reply.state == "unknown")
    #expect(reply.reason == "fixture_no_provider")
  }

  @Test(arguments: CrashPoint.all)
  internal func deathAfterEveryMarkerPointNamesTheInterval(
    point: CrashPoint
  ) async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(point.script, into: artifacts)
    let reply: SectionsReply = await call(child, action: point.action, fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "child_signaled_5")
    #expect(reply.stage == point.expectedStage)
  }
}
