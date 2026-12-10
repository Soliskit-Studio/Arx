//
//  SectionsWorkerTransportTests+ReaderMarker.swift
//  Arx
//
//  Created by David Solis on 12/5/26.
//

import Foundation
import Testing

@testable import Arx

extension SectionsWorkerTransportTests {
  @Test
  internal func sectionsMarkerPrefixMatchesTheRealFailureShape() {
    #expect(Self.sectionsOuterPrefix.joined().utf8.count == 355)
    #expect(Self.sectionsInner.joined().utf8.count == 108)
  }

  @Test
  internal func sectionsInnerMarkersAreAcceptedForOneTwoAndTwoHundredReminders() {
    for count in [0, 1, 2, 3, 200] {
      let split: SectionsWorkerTransport.MarkerSplit = SectionsWorkerTransport.splitMarkers(
        Self.sectionsOutput(reminders: count, inner: Self.sectionsInner, closing: true, body: "{}"),
        action: "sections"
      )
      #expect(!split.malformed)
      #expect(!split.overflow)
      #expect(String(data: split.rest, encoding: .utf8) == "{}")
    }
  }

  @Test
  internal func sectionsInnerMarkersStayWithinTheirWindowAndBound() {
    // Two hundred and one reminders exceed the worker's own bound.
    #expect(
      SectionsWorkerTransport.splitMarkers(
        Self.sectionsOutput(reminders: 201, inner: Self.sectionsInner, closing: true, body: "{}"),
        action: "sections"
      ).malformed)
    // A reversed stream is the minimum-cycle reading (four cycles), not malformed.
    let reversed: [String] = Array(Self.sectionsInner.reversed())
    #expect(
      !SectionsWorkerTransport.splitMarkers(
        Self.sectionsOutput(reminders: 1, inner: reversed, closing: true, body: "{}"),
        action: "sections"
      ).malformed)
    // After the window has closed.
    var late: Data = Self.sectionsOutput(
      reminders: 0,
      inner: Self.sectionsInner,
      closing: true,
      body: ""
    )
    late.append(Data((Self.sectionsInner.joined() + "{}").utf8))
    #expect(SectionsWorkerTransport.splitMarkers(late, action: "sections").malformed)
  }

  @Test
  internal func objectBindingMarkerBelongsToReadButNotLocate() {
    let output: Data = Data("stage=input.read.before\nstage=objects.bind.before\n{}".utf8)
    let locate: SectionsWorkerTransport.MarkerSplit = SectionsWorkerTransport.splitMarkers(
      output, action: "locate"
    )
    #expect(String(data: locate.rest, encoding: .utf8) == "stage=objects.bind.before\n{}")

    let read: SectionsWorkerTransport.MarkerSplit = SectionsWorkerTransport.splitMarkers(
      output, action: "read"
    )
    #expect(!read.malformed)
    #expect(String(data: read.rest, encoding: .utf8) == "{}")
    #expect(read.stage == "during object selection")
  }

  @Test
  internal func otherActionsKeepTheOriginalMarkerCap() {
    #expect(SectionsWorkerTransport.markerCap(for: "locate") == 512)
    #expect(SectionsWorkerTransport.markerCap(for: "read") == 512)
    #expect(SectionsWorkerTransport.markerCap(for: "sections") == 24_576)
    let overflow: Data = Data(String(repeating: "stage=input.read.before\n", count: 30).utf8)
    #expect(SectionsWorkerTransport.splitMarkers(overflow, action: "locate").overflow)
  }

  @Test
  internal func batchReplyWithInnerReaderMarkersDecodesEndToEnd() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let directory: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("sections-inner-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    artifacts.paths.append(directory)
    let markerFile: URL = directory.appendingPathComponent("markers.txt")
    let output3: Data = Self.sectionsOutput(
      reminders: 3,
      inner: Self.sectionsInner,
      closing: true,
      body: ""
    )
    try output3.write(to: markerFile)
    let child: URL = try makeChild(
      """
      cat > /dev/null
      cat '\(markerFile.path)'
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "sections", fields: [:])
    #expect(reply.reason == "fixture_no_provider")
    #expect(reply.reason != "output_undecodable")
  }

  @Test
  internal func innerMarkersAfterTheReplyAreUndecodable() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let directory: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("sections-noise-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    artifacts.paths.append(directory)
    let markerFile: URL = directory.appendingPathComponent("markers.txt")
    let output0: Data = Self.sectionsOutput(
      reminders: 0,
      inner: Self.sectionsInner,
      closing: true,
      body: ""
    )
    try output0.write(to: markerFile)
    let child: URL = try makeChild(
      """
      cat > /dev/null
      cat '\(markerFile.path)'
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider"}'
      printf 'stage=objects.bind.before\n'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await call(child, action: "sections", fields: [:])
    #expect(reply.reason == "output_undecodable")
  }

  @Test
  internal func partialReaderCyclesRestartAndMixWithFullAndEmptyRows() {
    let bind: [String] = Self.sectionsInner
    let full: [String] = bind
    let cases: [[String]] = [
      [bind[0]] + full,
      [bind[0], bind[1], bind[2]] + full,
      [bind[0]] + full + [bind[0], bind[1], bind[2]] + full,
      full + full + [bind[0]],
    ]
    for lines in cases {
      let split: SectionsWorkerTransport.MarkerSplit = SectionsWorkerTransport.splitMarkers(
        Self.sectionsLines(inner: lines, options: Self.standardLines),
        action: "sections"
      )
      #expect(!split.malformed)
      #expect(!split.overflow)
    }
    // A row with no reader markers at all (identity unverified) is just absent.
    #expect(
      !isMalformed(
        Self.sectionsLines(inner: full + full, options: Self.standardLines)
      ))
  }

  @Test
  internal func duplicateAndBackwardReaderMarkersAreCountedAsCyclesAndBounded() {
    // A stream cannot tell a duplicate or backward line from the next reminder's
    // cycle with lost lines, so each is the minimum cycle reading, bounded at 200.
    let bind: [String] = Self.sectionsInner
    #expect(
      !isMalformed(
        Self.sectionsLines(inner: [bind[0], bind[1], bind[1]], options: Self.standardLines)
      ))
    #expect(
      !isMalformed(
        Self.sectionsLines(inner: [bind[2], bind[1]], options: Self.standardLines)
      ))
    #expect(
      !isMalformed(
        Self.sectionsLines(inner: [bind[0], bind[2], bind[1]], options: Self.standardLines)
      ))
    let duplicates: (Int) -> [String] = { (count: Int) in Array(repeating: bind[1], count: count) }
    #expect(
      !isMalformed(
        Self.sectionsLines(inner: duplicates(200), options: Self.standardLines)
      ))
    #expect(
      isMalformed(
        Self.sectionsLines(inner: duplicates(201), options: Self.standardLines)
      ))
  }

  @Test
  internal func readerMarkersAfterReplyEncodeAreMalformedEvenWithoutReadAfter() {
    // sections.read.after lost: the later outer reply.encode lines close the window.
    #expect(
      isMalformed(
        Self.sectionsLines(
          inner: Self.sectionsInner,
          options: SectionsLinesOptions(
            readBefore: true,
            readAfter: false,
            encode: true,
            afterEncode: [Self.sectionsInner[0]],
            body: ""
          )
        )
      ))
    // And with read.after present.
    #expect(
      isMalformed(
        Self.sectionsLines(
          inner: [],
          options: SectionsLinesOptions(
            readBefore: true,
            readAfter: true,
            encode: true,
            afterEncode: [Self.sectionsInner[0]],
            body: ""
          )
        )
      ))
  }

  @Test
  internal func lostOuterMarkersStillAcceptReaderMarkersBeforeLaterOuterProgress() {
    #expect(
      !isMalformed(
        Self.sectionsLines(
          inner: Self.sectionsInner,
          options: SectionsLinesOptions(
            readBefore: false,
            readAfter: true,
            encode: true,
            afterEncode: [],
            body: "{}"
          )
        )
      ))
    #expect(
      !isMalformed(
        Self.sectionsLines(
          inner: Self.sectionsInner,
          options: SectionsLinesOptions(
            readBefore: true,
            readAfter: false,
            encode: false,
            afterEncode: [],
            body: "{}"
          )
        )
      ))
    #expect(
      !isMalformed(
        Self.sectionsLines(
          inner: Self.sectionsInner,
          options: SectionsLinesOptions(
            readBefore: false,
            readAfter: false,
            encode: false,
            afterEncode: [],
            body: "{}"
          )
        )
      ))
    // Reader lines with no outer marker before them (all lost) are not rejected by position.
    let bare: Data = Data((Self.sectionsInner.joined() + "{}").utf8)
    #expect(!SectionsWorkerTransport.splitMarkers(bare, action: "sections").malformed)
  }

  @Test
  internal func readerLinesAdvanceTheOuterCursor() {
    let outer: String = Self.sectionsOuterPrefix.dropLast().joined()
    let inner: String = Self.sectionsInner[0]
    // Reader line, then an earlier outer marker: malformed.
    #expect(isMalformed(Data((outer + inner + "stage=framework.load.after\n{}").utf8)))
    #expect(isMalformed(Data((outer + inner + "stage=sections.enumerate.after\n{}").utf8)))
    // Earlier outer, reader, another earlier outer: malformed.
    #expect(
      isMalformed(
        Data(("stage=input.read.before\n" + inner + "stage=permission.check.before\n{}").utf8)
      ))
    // Bare reader lines, then read.after and encode: accepted.
    #expect(
      !isMalformed(
        Data(
          (inner
            + "stage=sections.read.after\nstage=reply.encode.before\nstage=reply.encode.after\n{}")
            .utf8
        )
      ))
    #expect(
      !isMalformed(
        Data((inner + "stage=reply.encode.before\nstage=reply.encode.after\n{}").utf8)
      ))
  }

  @Test
  internal func exactTwoHundredAreAcceptedAndMarkerCapOverflowsFirst() {
    #expect(
      !isMalformed(
        Self.sectionsOutput(
          reminders: 200,
          inner: Self.sectionsInner,
          closing: true,
          body: "{}"
        )
      ))
    #expect(
      isMalformed(
        Self.sectionsOutput(
          reminders: 201,
          inner: Self.sectionsInner,
          closing: true,
          body: "{}"
        )
      ))
    let capped: SectionsWorkerTransport.MarkerSplit = SectionsWorkerTransport.splitMarkers(
      Self.sectionsOutput(reminders: 230, inner: Self.sectionsInner, closing: true, body: "{}"),
      action: "sections"
    )
    #expect(capped.overflow)
  }

  @Test
  internal func transportBodyBoundaryAtTwoHundredReminders() async throws {
    for (size, tooLarge) in [(65_536, false), (65_537, true)] {
      let artifacts: TempArtifacts = TempArtifacts()
      defer { artifacts.removeAll() }
      let directory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("sections-boundary-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      artifacts.paths.append(directory)
      let markerFile: URL = directory.appendingPathComponent("markers.txt")
      let output200: Data = Self.sectionsOutput(
        reminders: 200,
        inner: Self.sectionsInner,
        closing: true,
        body: ""
      )
      try output200.write(to: markerFile)
      let child: URL = try makeChild(
        """
        cat > /dev/null
        cat '\(markerFile.path)'
        /usr/bin/head -c \(size) /dev/zero | /usr/bin/tr '\\0' 'x'
        exit 0
        """,
        into: artifacts
      )
      let reply: SectionsReply = await call(child, action: "sections", fields: [:])
      #expect((reply.reason == "output_too_large") == tooLarge)
    }
  }
}
