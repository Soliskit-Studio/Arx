//
//  SectionsWorkerTransportTests.swift
//  Arx
//
//  Created by David Solis on 11/17/26.
//

import Foundation
import Testing

@testable import Arx

// Synthetic children only: scripts and the same app executable in its fixture
// worker mode. No EventKit store, permission state or private provider is
// reachable from any child these tests launch.
@Suite(.serialized)
internal struct SectionsWorkerTransportTests {
  internal final class TempArtifacts {
    internal var paths: [URL] = []

    internal func removeAll() {
      for path in paths {
        try? FileManager.default.removeItem(at: path)
      }
    }

    deinit {
      // Test callers invoke removeAll; the deinit stays explicit for the lint contract.
    }
  }

  // One crash point per marker position of every action, plus the zero-marker
  // case. Marker input comes from the production sequence table; every
  // expected interval phrase below is hardcoded so the wording itself is
  // tested, not rederived. The type is file-internal (not private) because it
  // appears in the signature of the parametrized test below.
  internal struct CrashPoint: Sendable, CustomTestStringConvertible {
    internal static let phrases: [String: [String]] = [
      "labels": [
        "during input read",
        "after input read, before permission checking",
        "during permission checking",
        "after permission checking, before EventKit setup",
        "during EventKit setup",
        "after EventKit setup, before list enumeration",
        "during list enumeration",
        "after list enumeration, before label checking",
        "during label checking",
        "after label checking, before report encoding",
        "during report encoding",
        "after report encoding",
      ],
      "locate": [
        "during input read",
        "after input read, before permission checking",
        "during permission checking",
        "after permission checking, before EventKit setup",
        "during EventKit setup",
        "after EventKit setup, before list binding",
        "during list binding",
        "after list binding, before query setup",
        "during query setup",
        "after query setup, before reminder lookup",
        "during reminder lookup",
        "after reminder lookup, before reminder check",
        "during reminder check",
        "after reminder check, before report encoding",
        "during report encoding",
        "after report encoding",
      ],
      "read": [
        "during input read",
        "after input read, before permission checking",
        "during permission checking",
        "after permission checking, before EventKit setup",
        "during EventKit setup",
        "after EventKit setup, before list binding",
        "during list binding",
        "after list binding, before framework loading",
        "during framework loading",
        "after framework loading, before object selection",
        "during object selection",
        "after object selection, before section lookup",
        "during section lookup",
        "after section lookup, before report encoding",
        "during report encoding",
        "after report encoding",
      ],
    ]

    internal static let all: [Self] = phrases.flatMap { action, expected in
      let stages: [String] = SectionsWorkerTransport.expectedStages[action] ?? []
      let sequence: [String] = stages.flatMap { stage in
        [stage + ".before", stage + ".after"]
      }
      precondition(
        sequence.count == expected.count,
        "hardcoded phrases must cover every marker position of \(action)"
      )
      let noMarker: Self = Self(
        action: action,
        markerCount: 0,
        expectedStage: SectionsWorkerTransport.noMarkerStage
      )
      return [noMarker]
        + expected.indices.map { index in
          Self(action: action, markerCount: index + 1, expectedStage: expected[index])
        }
    }

    internal var action: String
    internal var markerCount: Int
    internal var expectedStage: String
    internal var testDescription: String { "\(action) death after \(markerCount) markers" }

    internal var script: String {
      guard markerCount > 0 else {
        return "cat > /dev/null\nkill -TRAP $$"
      }
      let stages: [String] = SectionsWorkerTransport.expectedStages[action] ?? []
      let sequence: [String] = stages.flatMap { stage in
        [stage + ".before", stage + ".after"]
      }
      let printed: String = sequence.prefix(markerCount).map { "stage=" + $0 + "\\n" }.joined()
      return "cat > /dev/null\nprintf '" + printed + "'\nkill -TRAP $$"
    }
  }

  // Marker knobs for sectionsLines. standardLines covers the full-marker
  // case; window cases set only the knobs they lose.
  internal struct SectionsLinesOptions {
    internal var readBefore: Bool
    internal var readAfter: Bool
    internal var encode: Bool
    internal var afterEncode: [String]
    internal var body: String
  }

  internal static let standardLines: SectionsLinesOptions = SectionsLinesOptions(
    readBefore: true,
    readAfter: true,
    encode: true,
    afterEncode: [],
    body: "{}"
  )

  internal static let readFields: [String: String] = [
    "sourceID": "fixture-source",
    "listID": "fixture-list",
    "reminderID": "fixture-item",
    "expectedSection": "Fixture section",
    "scratchConfirmed": "yes",
  ]

  // The batch worker's per-reminder reader emits four inner markers inside the
  // sections.read window; a stream may lose lines or repeat a cycle. These fixtures
  // reproduce that exact shape (the real
  // native failure was 13 outer lines, 355 bytes, then objects.bind.before).
  internal static let sectionsOuterPrefix: [String] =
    [
      "input.read", "permission.check", "store.create", "calendar.bind", "sections.enumerate",
      "framework.load",
    ].flatMap { ["stage=\($0).before\n", "stage=\($0).after\n"] }
    + ["stage=sections.read.before\n"]
  internal static let sectionsInner: [String] =
    [
      "stage=objects.bind.before\n", "stage=objects.bind.after\n",
      "stage=membership.call.before\n", "stage=membership.call.after\n",
    ]

  internal static func sectionsOutput(
    reminders: Int,
    inner: [String],
    closing: Bool,
    body: String
  ) -> Data {
    var text: String = sectionsOuterPrefix.joined()
    for _ in 0..<reminders { text += inner.joined() }
    if closing {
      text += "stage=sections.read.after\nstage=reply.encode.before\nstage=reply.encode.after\n"
    }
    return Data((text + body).utf8)
  }

  // Flexible marker builder for window cases. `outer` marker groups are named
  // so a case can drop one (a lost marker) without touching the others.
  internal static func sectionsLines(
    inner: [String],
    options: SectionsLinesOptions
  ) -> Data {
    var text: String = Self.sectionsOuterPrefix.dropLast().joined()
    if options.readBefore { text += "stage=sections.read.before\n" }
    text += inner.joined()
    if options.readAfter { text += "stage=sections.read.after\n" }
    if options.encode { text += "stage=reply.encode.before\nstage=reply.encode.after\n" }
    text += options.afterEncode.joined()
    return Data((text + options.body).utf8)
  }

  internal func makeChild(_ body: String, into artifacts: TempArtifacts) throws -> URL {
    let directory: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("sections-transport-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    artifacts.paths.append(directory)
    let script: URL = directory.appendingPathComponent("child.sh")
    try ("#!/bin/sh\n" + body + "\n").write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
  }

  internal func call(
    _ child: URL, action: String, fields: [String: String]
  ) async -> SectionsReply {
    await Task.detached {
      SectionsWorkerTransport.call(
        executable: child,
        arguments: [],
        action: action,
        fields: fields,
        expectations: SectionsWorkerTransport.ExchangeExpectations()
      )
    }.value
  }

  internal func isMalformed(_ data: Data) -> Bool {
    SectionsWorkerTransport.splitMarkers(data, action: "sections").malformed
  }
}
