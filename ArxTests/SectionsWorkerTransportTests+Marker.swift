//
//  SectionsWorkerTransportTests+Marker.swift
//  Arx
//
//  Created by David Solis on 12/5/26.
//

import Foundation
import Testing

@testable import Arx

extension SectionsWorkerTransportTests {
  @Test
  internal func decodedStageFromTheStreamIsAlwaysCleared() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\n'
      printf '%s' '{"state":"unknown","reason":"timeout","stage":"during FORGED injection"}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.reason == "timeout")
    // The stream's own stage claim never survives decoding.
    #expect(reply.stage == nil)
  }

  @Test
  internal func outOfOrderMarkersAreMalformed() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.after\nstage=input.read.before\n'
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "output_undecodable")
  }

  @Test
  internal func duplicateMarkersAreMalformed() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\nstage=input.read.before\n'
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.reason == "output_undecodable")
  }

  @Test
  internal func unknownMarkerLineStaysInTheResultAndFailsDecode() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    // A line naming an operation the action never expects is not a marker: it
    // stays in the non-marker rest, which then is not a reply and fails closed.
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=bogus.op.before\n'
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.reason == "output_undecodable")
  }

  @Test
  internal func undecodableJSONReportsClosedTransportFacts() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\nstage=input.read.after\n'
      printf '%s' 'PRIVATE not json'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.reason == "output_undecodable")
    let transport: String = try #require(reply.transport)
    #expect(transport.hasPrefix("path=json; bytes=63; body=16; exit=69; starts_with_brace=no"))
    #expect(transport.contains("stage=after input read, before permission checking"))
    #expect(!transport.contains("PRIVATE"))
  }

  @Test
  internal func malformedMarkersReportClosedTransportFacts() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.after\nstage=input.read.before\n'
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.reason == "output_undecodable")
    let transport: String = try #require(reply.transport)
    #expect(transport.hasPrefix("path=markers; bytes="))
    #expect(!transport.contains("fixture_no_provider"))
  }

  @Test
  internal func markerByteOverflowIsOutputTooLarge() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      i=0
      while [ $i -lt 24 ]; do
        printf 'stage=input.read.before\n'
        i=$((i + 1))
      done
      exit 0
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "output_too_large")
  }

  @Test
  internal func partialMarkerLineAtSignalIsAbsent() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\nstage=input.read.after\nstage=perm'
      kill -TRAP $$
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.reason == "child_signaled_5")
    // Only the complete line counts; the partial tail is missing data.
    #expect(reply.stage == "after input read, before permission checking")
  }

  @Test
  internal func markersWithValidReplyStillDecode() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\nstage=input.read.after\nstage=permission.check.before\n'
      printf 'stage=permission.check.after\nstage=store.create.before\nstage=store.create.after\n'
      printf 'stage=calendar.bind.before\nstage=calendar.bind.after\nstage=framework.load.before\n'
      printf 'stage=framework.load.after\nstage=objects.bind.before\nstage=objects.bind.after\n'
      printf 'stage=membership.call.before\nstage=membership.call.after\n'
      printf 'stage=reply.encode.before\nstage=reply.encode.after\n'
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
  internal func nearMaxReplyWithMarkersDecodes() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\n'
      padding=$(head -c 16000 < /dev/zero | tr '\\0' 'x')
      printf '{"state":"unknown","reason":"%s"}' "$padding"
      exit 0
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == String(repeating: "x", count: 16_000))
  }

  @Test
  internal func nonMarkerBytesOverBoundAreOutputTooLarge() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    // Under the aggregate bound but over the non-marker bound: still refuse.
    let child: URL = try makeChild(
      """
      cat > /dev/null
      printf 'stage=input.read.before\n'
      padding=$(head -c 16400 < /dev/zero | tr '\\0' 'x')
      printf '{"state":"unknown","reason":"%s"}' "$padding"
      exit 0
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "read", fields: Self.readFields)
    #expect(reply.state == "unknown")
    #expect(reply.reason == "output_too_large")
  }

  @MainActor
  @Test
  internal func markerPhrasesAndIdentitySubReasons() {
    #expect(
      SectionsDiagnostics.diagnosticReason("identity_list_unverified")
        == "list identity unverified")
    #expect(
      SectionsDiagnostics.diagnosticReason("identity_source_unverified")
        == "account identity unverified")
    #expect(
      SectionsDiagnostics.diagnosticReason("identity_title_unverified")
        == "title identity unverified")
    #expect(
      SectionsDiagnostics.diagnosticReason(
        "child_signaled_5",
        stage: "during permission checking"
      )
        == "worker stopped by signal 5 during permission checking; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason(
        "timeout",
        stage: "after input read, before permission checking"
      )
        == "worker timed out after input read, before permission checking; read unknown")
    // Without a validated stage the phrases stay exactly as before.
    #expect(
      SectionsDiagnostics.diagnosticReason("child_signaled_5")
        == "worker stopped by signal 5; read unknown")
    #expect(
      SectionsDiagnostics.diagnosticReason("timeout")
        == "worker timed out; read unknown")
    // Zero validated markers is stated as its own closed ambiguity.
    #expect(
      SectionsDiagnostics.diagnosticReason(
        "timeout",
        stage: SectionsWorkerTransport.noMarkerStage
      )
        == "worker timed out no stage marker received (checkpoint not reached or output lost); read unknown"
    )
  }
}
