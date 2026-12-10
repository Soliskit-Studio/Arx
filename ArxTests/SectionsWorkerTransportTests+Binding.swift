//
//  SectionsWorkerTransportTests+Binding.swift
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
        action: "read",
        fields: Self.readFields,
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
          action: "read",
          fields: Self.readFields,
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
  internal func helperCallUsesTheRealNonceOnlyAssembly() async throws {
    let artifacts: TempArtifacts = TempArtifacts()
    defer { artifacts.removeAll() }
    let child: URL = try makeChild(
      """
      /usr/bin/python3 -c 'import json,sys
      r=json.load(sys.stdin)
      d={"state":"unknown","reason":"fixture_no_provider","requestNonce":r["requestNonce"]}
      print(json.dumps(d))'
      exit 69
      """,
      into: artifacts
    )
    let link: URL = child.deletingLastPathComponent().appendingPathComponent("helper-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: child)
    let reply: SectionsReply = await Task.detached {
      SectionsWorkerTransport.callHelper(
        executable: link,
        action: "read",
        fields: Self.readFields,
        budgetSeconds: 10
      )
    }.value
    #expect(reply.reason == "fixture_no_provider")
    #expect(reply.requestBound == true)
    #expect(reply.requestNonce != nil)
  }
}
