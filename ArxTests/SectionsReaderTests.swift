//
//  SectionsReaderTests.swift
//  ArxTests
//
//  Pure mapping checks for helper replies. No helper, provider or Reminders
//  data is involved.
//

import BridgeCore
import Testing

@testable import Arx

internal struct SectionsReaderTests {
  private func row(
    _ id: String?,
    _ name: String?,
    state: String = "section",
    reason: String = "exact_object_name"
  ) -> SectionsEntry {
    SectionsEntry(state: state, reason: reason, reminderID: id, actualSection: name)
  }

  private func reply(
    _ rows: [SectionsEntry], bound: Bool? = true, build: Bool? = true
  ) -> SectionsReply {
    var value: SectionsReply = SectionsReply(
      state: "sections",
      reason: "local_selection_only",
      results: rows
    )
    value.requestBound = bound
    value.buildBound = build
    return value
  }

  @Test
  internal func verifiedRowsAreNamed() {
    let out: [String: SectionLabel] = SectionsReader.labels(
      from: reply([row("a", "Alpha"), row("b", "Bravo")]),
      ids: ["a", "b"]
    )
    #expect(out["a"] == .named("Alpha"))
    #expect(out["b"] == .named("Bravo"))
  }

  @Test
  internal func everyOtherRowIsUnknown() {
    let rows: [SectionsEntry] = [
      row("a", nil, state: "unknown", reason: "membership_none_3009"),
      row("b", "Bravo", reason: "exact_object_candidate"),
      row("c", ""),
    ]
    let out: [String: SectionLabel] = SectionsReader.labels(
      from: reply(rows),
      ids: ["a", "b", "c", "missing"]
    )
    for id in ["a", "b", "c", "missing"] {
      #expect(out[id]?.name == nil)
      #expect(out[id]?.unknownReason != nil)
    }
  }

  @Test
  internal func rowsForOtherIDsAreIgnoredAndRepeatsAreUnknown() {
    let rows: [SectionsEntry] = [
      row("a", "Alpha"), row("a", "Bravo"), row("other", "Zed"), row(nil, "Nil"),
    ]
    let out: [String: SectionLabel] = SectionsReader.labels(from: reply(rows), ids: ["a"])
    #expect(out.keys.sorted() == ["a"])
    #expect(out["a"]?.name == nil)
  }

  @Test
  internal func unboundOrFailedRepliesAreAllUnknown() {
    let unbound: [String: SectionLabel] = SectionsReader.labels(
      from: reply([row("a", "Alpha")], bound: nil),
      ids: ["a"]
    )
    #expect(unbound["a"]?.name == nil)
    let failed: [String: SectionLabel] = SectionsReader.labels(
      from: SectionsReply(state: "unknown", reason: "timeout"),
      ids: ["a", "b"]
    )
    #expect(failed.count == 2)
    #expect(failed.values.allSatisfy { $0.name == nil && $0.unknownReason != nil })
  }

  @Test
  internal func missingBuildBindingIsAllUnknown() {
    for build in [nil, false] as [Bool?] {
      let out: [String: SectionLabel] = SectionsReader.labels(
        from: reply([row("a", "Alpha")], build: build),
        ids: ["a"]
      )
      #expect(out["a"]?.name == nil)
      #expect(out["a"]?.unknownReason != nil)
    }
  }

  @Test
  internal func unattributedBuildsNeverReadSections() async {
    guard !SectionsReader.buildAttributed else { return }
    let out: [String: SectionLabel] = await SectionsReader.read(
      sourceID: "s",
      listID: "l",
      ids: ["a", "b"]
    )
    #expect(out.count == 2)
    #expect(out.values.allSatisfy { $0.name == nil && $0.unknownReason != nil })
  }

  @Test
  internal func overlongOrMultilineNamesAreUnknown() {
    let long: String = String(repeating: "x", count: 257)
    let out: [String: SectionLabel] = SectionsReader.labels(
      from: reply([row("a", long), row("b", "two\nlines")]),
      ids: ["a", "b"]
    )
    #expect(out["a"]?.name == nil)
    #expect(out["b"]?.name == nil)
  }

  @Test
  internal func repeatedIdsNeverTrapOnFailureOrOverLimitPaths() {
    let failed: [String: SectionLabel] = SectionsReader.labels(
      from: SectionsReply(state: "unknown", reason: "timeout"),
      ids: ["a", "a", "b"]
    )
    #expect(failed.count == 2)
    #expect(failed.values.allSatisfy { $0.name == nil && $0.unknownReason != nil })
  }

  @Test
  internal func noReasonPhraseReadsAsNoSection() {
    let keys: [String] = [
      "existing_permission_unavailable",
      "label_bound_exceeded",
      "labels_unverified",
      "selection_unavailable",
      "selection_timeout",
      "selection_not_exactly_one",
      "identity_unverified",
      "identity_list_unverified",
      "identity_source_unverified",
      "identity_title_unverified",
      "private_framework_unavailable",
      "membership_api_unavailable",
      "membership_unverified",
      "membership_nil_no_error",
      "membership_none_3009",
      "membership_error",
      "store_unavailable",
      "view_init_unavailable",
      "fetch_selector_unavailable",
      "id_construction_unavailable",
      "membership_section_identity",
      "membership_unnamed",
      "section_name_mismatch",
      "private_api_exception",
      "denied",
      "timeout",
      "read_busy",
      "worker_unavailable",
      "spawn_unavailable",
      "input_unavailable",
      "request_binding_unverified",
      "build_binding_unverified",
      "helper_identity_unverified",
      "spawn_failed",
      "pipe_setup_failed",
      "write_failed",
      "read_failed",
      "output_too_large",
      "output_undecodable",
      "labels_too_large",
      "sections_too_large",
      "sections_bound_exceeded",
      "exact_object_name",
      "exact_object_candidate",
      "fixture",
    ]
    for key in keys {
      let text: String = SectionsDiagnostics.diagnosticReason(key)
      #expect(!text.lowercased().contains("no section"), "\(key)")
    }
  }
}
