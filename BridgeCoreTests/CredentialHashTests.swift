import Foundation
import Testing

@testable import BridgeCore

@MainActor
internal struct CredentialHashTests {
  @Test
  internal func pairingHashesOnceWithTwentyClientsAndPreservesRateLimit() throws {
    var hashes: Int = 0
    let controller: SharingController = SharingController(
      store: FixtureStore(),
      clock: { Date() },
      credentialDigest: { value in
        hashes += 1
        return SharingController.digest(value)
      }
    )
    try controller.start()
    var secrets: [String] = []
    for index in 0..<20 {
      secrets.append(try controller.pairClient(label: "Client \(index)", rights: ClientRights()).1)
    }
    #expect(hashes == 0)
    // Oversized guesses still consume the existing ten-attempt allowance, but never hash.
    for _ in 0..<10 {
      #expect(throws: BridgeFailure.denied) {
        try controller.exchange(String(repeating: "x", count: 129))
      }
    }
    #expect(hashes == 0)
    #expect(throws: BridgeFailure.rateLimited) {
      try controller.exchange(String(repeating: "界", count: 43))
    }
    #expect(hashes == 0)
    let invalids: [String] = [
      "wrong",
      String(repeating: "x", count: 128),
      String(repeating: "界", count: 42),
    ]
    for invalid in invalids {
      let before: Int = hashes
      #expect(throws: BridgeFailure.rateLimited) { try controller.exchange(invalid) }
      #expect(hashes == before + 1)
    }
    // A valid secret remains usable even after strangers exhaust failed guesses.
    for secret in secrets {
      let before: Int = hashes
      _ = try controller.exchange(secret)
      #expect(hashes == before + 1)
    }
  }

  @Test
  internal func sessionsHashOnceWithTwentyClientsAndRejectOversizedBeforeHashing() throws {
    var hashes: Int = 0
    let controller: SharingController = SharingController(
      store: FixtureStore(),
      clock: { Date() },
      credentialDigest: { value in
        hashes += 1
        return SharingController.digest(value)
      }
    )
    try controller.start()
    var tokens: [String] = []
    for index in 0..<20 {
      let (_, secret): (UUID, String) = try controller.pairClient(
        label: "Client \(index)",
        rights: ClientRights()
      )
      tokens.append(try controller.exchange(secret).token)
    }
    hashes = 0
    for token in tokens {
      let before: Int = hashes
      _ = try controller.sessionState(token)
      #expect(hashes == before + 1)
    }
    let deniedInvalids: [String] = [
      "wrong",
      String(repeating: "x", count: 128),
      String(repeating: "界", count: 42),
    ]
    for invalid in deniedInvalids {
      let before: Int = hashes
      #expect(throws: BridgeFailure.denied) { try controller.sessionState(invalid) }
      #expect(hashes == before + 1)
    }
    for oversized in [String(repeating: "x", count: 129), String(repeating: "界", count: 43)] {
      let before: Int = hashes
      #expect(throws: BridgeFailure.denied) { try controller.sessionState(oversized) }
      #expect(hashes == before)
    }
  }
  @Test
  internal func mutationIdentityAndEnvelopeEachHashOnceWithTwentyClients() throws {
    var hashes: Int = 0
    let controller: SharingController = SharingController(
      store: FixtureStore(),
      clock: { Date() },
      credentialDigest: { value in
        hashes += 1
        return SharingController.digest(value)
      }
    )
    try controller.start()
    var states: [(token: String, csrf: String)] = []
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    for index in 0..<20 {
      states.append(
        try controller.exchange(
          controller.pairClient(label: "Client \(index)", rights: rights).1
        )
      )
    }
    for state in states {
      var before: Int = hashes
      try controller.authorizeMutationEnvelope(state.token, csrf: state.csrf)
      #expect(hashes == before + 1)
      before = hashes
      _ = try controller.mutate(
        state.token,
        csrf: state.csrf,
        command: .init(action: .create, listID: "inbox", fields: .init(title: "Hash fixture"))
      )
      #expect(hashes == before + 1)
    }
  }

}
