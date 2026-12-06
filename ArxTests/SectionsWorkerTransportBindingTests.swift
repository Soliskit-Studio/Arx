//
//  SectionsWorkerTransportBindingTests.swift
//  Arx
//
//  Created by David Solis on 12/5/26.
//

import Foundation
import Testing

@testable import Arx

extension SectionsWorkerTransportTests {
  @Test
  internal func nonceEchoBindsOnlyTheExpectedRequest() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let nonce: String = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
    let child: URL = try makeChild(
      """
      cat >/dev/null
      printf '%s' '{"state":"unknown","reason":"fixture_no_provider","requestNonce":"\(nonce)","requestBound":false}'
      exit 69
      """,
      into: artifacts
    )
    let reply: SectionsReply = await Task.detached {
      SectionsWorkerTransport.call(
        executable: child,
        arguments: [],
        action: "labels",
        fields: [:],
        expectations: SectionsWorkerTransport.ExchangeExpectations(expectedNonce: nonce)
      )
    }.value
    #expect(reply.requestBound == true)
    #expect(reply.requestNonce == nil)
  }

  @Test
  internal func missingOrDifferentNonceCannotClaimBinding() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let nonce: String = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
    for echo in ["", ",\"requestNonce\":\"11111111-2222-4333-8444-555555555555\""] {
      let child: URL = try makeChild(
        """
        cat >/dev/null
        printf '%s' '{"state":"section","reason":"exact_object_candidate",'
        printf '%s' '"sectionMatched":true,"requestBound":true\(echo)}'
        exit 0
        """,
        into: artifacts
      )
      let reply: SectionsReply = await Task.detached {
        SectionsWorkerTransport.call(
          executable: child,
          arguments: [],
          action: "labels",
          fields: [:],
          expectations: SectionsWorkerTransport.ExchangeExpectations(expectedNonce: nonce)
        )
      }.value
      #expect(reply.state == "unknown")
      #expect(reply.reason == "request_binding_unverified")
      #expect(reply.sectionMatched != true)
      #expect(reply.requestBound != true)
    }
  }

  @Test
  internal func compiledStampEchoMustMatchBothParentFields() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let nonce: String = "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"
    let revision: String = String(repeating: "a", count: 40)
    let manifest: String = String(repeating: "b", count: 64)
    for mode in ["match", "revision", "manifest", "missing"] {
      let wrong: Bool = mode != "match"
      let observed: String = mode == "revision" ? String(repeating: "c", count: 40) : revision
      let observedManifest: String =
        mode == "manifest" ? String(repeating: "d", count: 64) : manifest
      let stampFields: String =
        mode == "missing"
        ? ""
        : ",\"sourceRevision\":\"\(observed)\",\"sourceManifest\":\"\(observedManifest)\""
      let child: URL = try makeChild(
        """
        cat >/dev/null
        printf '%s' '{"state":"unknown","reason":"fixture_no_provider",'
        printf '%s' '"requestNonce":"\(nonce)","buildBound":true\(stampFields)}'
        exit 69
        """,
        into: artifacts
      )
      let reply: SectionsReply = await Task.detached {
        SectionsWorkerTransport.call(
          executable: child,
          arguments: [],
          action: "labels",
          fields: [:],
          expectations: SectionsWorkerTransport.ExchangeExpectations(
            expectedNonce: nonce,
            expectedRevision: revision,
            expectedManifest: manifest
          )
        )
      }.value
      #expect(reply.buildBound == (wrong ? false : true))
      #expect(reply.sourceRevision == nil)
      #expect(reply.sourceManifest == nil)
      if wrong { #expect(reply.reason == "build_binding_unverified") }
    }
  }

  @Test
  internal func helperDigestRefusesExpiredBudgetAndSymlink() throws {
    let directory: URL = FileManager.default.temporaryDirectory
      .appendingPathComponent("sections-hash-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file: URL = directory.appendingPathComponent("helper")
    try Data("abc".utf8).write(to: file)
    let deadline: UInt64 = DispatchTime.now().uptimeNanoseconds + 1_000_000_000
    let digest: String = try SectionsBuildAttribution.helperDigest(file, deadline: deadline)
    #expect(digest == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(throws: (any Error).self) {
      _ = try SectionsBuildAttribution.helperDigest(file, deadline: 0)
    }
    let oversized: URL = directory.appendingPathComponent("oversized")
    FileManager.default.createFile(atPath: oversized.path, contents: nil)
    let handle: FileHandle = try FileHandle(forWritingTo: oversized)
    try handle.truncate(atOffset: 16 * 1_024 * 1_024 + 1)
    try handle.close()
    #expect(throws: (any Error).self) {
      _ = try SectionsBuildAttribution.helperDigest(oversized, deadline: deadline)
    }
    let link: URL = directory.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(throws: (any Error).self) {
      _ = try SectionsBuildAttribution.helperDigest(link, deadline: deadline)
    }
  }

  @Test
  internal func ordinaryAndUnstampedContextsUseTheRealNonceOnlyAssembly() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      /usr/bin/python3 -c 'import json,sys
      r=json.load(sys.stdin)
      d={"state":"unknown","reason":"fixture_no_provider","requestNonce":r["requestNonce"],"buildBound":True}
      print(json.dumps(d))'
      exit 69
      """,
      into: artifacts
    )
    let link: URL = child.deletingLastPathComponent().appendingPathComponent("helper-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: child)
    for enabled in [false, true] {
      let reply: SectionsReply = await Task.detached {
        SectionsWorkerTransport.callWithBuildContext(
          executable: link,
          action: "labels",
          fields: [:],
          stamps: SectionsWorkerTransport.BuildStamps(enabled: enabled, revision: "", manifest: ""),
          budgetSeconds: 10
        )
      }.value
      // An accidentally imposed helper-hash admission would refuse this symlink.
      #expect(reply.reason == "fixture_no_provider")
      #expect(reply.requestBound == true)
      #expect(reply.requestNonce != nil)
      #expect(reply.buildBound == false)
      #expect(reply.sourceRevision == nil)
      #expect(reply.sourceManifest == nil)
      #expect(reply.helperFileSHA256 == nil)
    }
  }

  @Test
  internal func attributedAssemblyDetectsChangedHelperFile() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let revision: String = String(repeating: "a", count: 40)
    let manifest: String = String(repeating: "b", count: 64)
    for mutate in [false, true] {
      let mutation: String = mutate ? "printf '#changed\\n' >> \"$0\"" : ":"
      let child: URL = try makeChild(
        """
        \(mutation)
        /usr/bin/python3 -c 'import json,sys
        r=json.load(sys.stdin)
        d={"state":"unknown","reason":"fixture_no_provider","requestNonce":r["requestNonce"]}
        d["sourceRevision"]="\(revision)"
        d["sourceManifest"]="\(manifest)"
        print(json.dumps(d))'
        exit 69
        """,
        into: artifacts
      )
      let reply: SectionsReply = await Task.detached {
        SectionsWorkerTransport.callWithBuildContext(
          executable: child,
          action: "labels",
          fields: [:],
          stamps: SectionsWorkerTransport.BuildStamps(
            enabled: true,
            revision: revision,
            manifest: manifest
          ),
          budgetSeconds: 10
        )
      }.value
      if mutate {
        #expect(reply.reason == "helper_identity_unverified")
        #expect(reply.buildBound != true)
        #expect(reply.helperFileSHA256 == nil)
      } else {
        #expect(reply.reason == "fixture_no_provider")
        #expect(reply.buildBound == true)
        #expect(reply.helperFileSHA256?.count == 64)
      }
      #expect(reply.sourceRevision == revision)
      #expect(reply.sourceManifest == manifest)
    }
  }

}
