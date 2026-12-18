import Foundation
import Testing

@testable import BridgeCore

/// The size of a SHA-256 digest, which is all a recorded write keeps of its request.
private let digestBytes: Int = 32
/// A confirmation far longer than any request a client needs to send.
private let paddedConfirmationLength: Int = 900_000

@MainActor
internal struct WriteOutcomeTests {
  private func setup() throws -> OutcomeFixture {
    let store: OutcomeStore = OutcomeStore()
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    let state: (token: String, csrf: String) = try controller.exchange(
      controller.pairClient(label: "Outcome fixture", rights: rights).1
    )
    return OutcomeFixture(
      store: store,
      controller: controller,
      token: state.token,
      csrf: state.csrf
    )
  }
  @Test
  internal func provedStoreRefusalsDoNotConsumeUncertainAllowance() throws {
    let fixture: OutcomeFixture = try setup()
    let store: OutcomeStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    store.mode = "refuse"
    for _ in 0..<600 {
      #expect(throws: WriteFailure(.denied, outcome: .refused)) {
        try controller.mutate(
          token,
          csrf: csrf,
          command: .init(action: .create, listID: "inbox", fields: .init(title: "Refused"))
        )
      }
    }
    #expect(store.writes == 0)
    store.mode = "normal"
    #expect(
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .create, listID: "inbox", fields: .init(title: "Allowed"))
      ) != nil)
  }
  @Test
  internal func unknownReplayStaysUnknownAfterPayloadAndRightsChangeAndAtCap() throws {
    let fixture: OutcomeFixture = try setup()
    let store: OutcomeStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    store.mode = "throw-after-write"
    let command: Mutation = Mutation(
      action: .create,
      listID: "inbox",
      fields: .init(title: "Uncertain")
    )
    #expect(throws: WriteFailure(.denied, outcome: .unknown)) {
      try controller.mutate(token, csrf: csrf, command: command)
    }
    for _ in 1..<500 {
      #expect(throws: WriteFailure(.denied, outcome: .unknown)) {
        try controller.mutate(
          token,
          csrf: csrf,
          command: .init(action: .create, listID: "inbox", fields: .init(title: "Fill cap"))
        )
      }
    }
    #expect(throws: WriteFailure(.sessionFull, outcome: .refused)) {
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .create, listID: "inbox", fields: .init(title: "Over cap"))
      )
    }
    var changed: Mutation = command
    changed.fields?.title = "Changed retry"
    store.fixture.collections.removeAll()
    #expect(throws: WriteFailure(.ambiguous, outcome: .unknown)) {
      try controller.mutate(token, csrf: csrf, command: changed)
    }
    #expect(store.writes == 500)
  }
  @Test
  internal func committedReplayNeverBecomesRefusedOrDisclosesLostAccess() throws {
    let fixture: OutcomeFixture = try setup()
    let store: OutcomeStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let command: Mutation = Mutation(
      action: .create,
      listID: "inbox",
      fields: .init(title: "Private")
    )
    let item: SharedReminder = try #require(
      try controller.mutate(token, csrf: csrf, command: command))
    var changed: Mutation = command
    changed.fields?.title = "Changed retry"
    #expect(throws: WriteFailure(.conflict, outcome: .committed)) {
      try controller.mutate(token, csrf: csrf, command: changed)
    }
    store.fixture.collections.removeAll()
    #expect(throws: WriteFailure(.denied, outcome: .committed)) {
      try controller.mutate(token, csrf: csrf, command: command)
    }
    #expect(try store.fixture.current(item.id).fields.title == "Private")
    #expect(store.writes == 1)
  }
  @Test
  internal func committedCertaintySurvivesProviderPermissionLossWithoutCachedData() throws {
    let fixture: OutcomeFixture = try setup()
    let store: OutcomeStore = fixture.store
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let command: Mutation = Mutation(
      action: .create,
      listID: "inbox",
      fields: .init(title: "Private")
    )
    _ = try controller.mutate(token, csrf: csrf, command: command)
    store.fixture.authorized = false
    #expect(throws: WriteFailure(.denied, outcome: .committed)) {
      try controller.mutate(token, csrf: csrf, command: command)
    }
    #expect(!controller.running)
    #expect(controller.clientInfo.isEmpty)
  }
  @Test
  internal func aRecordedWriteKeepsOnlyADigestOfItsRequest() throws {
    let fixture: OutcomeFixture = try setup()
    let controller: SharingController = fixture.controller
    let token: String = fixture.token
    let csrf: String = fixture.csrf
    let item: SharedReminder = try #require(
      try controller.mutate(
        token,
        csrf: csrf,
        command: .init(action: .create, listID: "inbox", fields: .init(title: "Padded"))
      ))
    let complete: Mutation = Mutation(
      action: .complete,
      listID: "inbox",
      itemID: item.id,
      base: item,
      confirmation: String(repeating: "x", count: paddedConfirmationLength)
    )
    _ = try controller.mutate(token, csrf: csrf, command: complete)
    let recorded: [UInt8] = Array(
      try #require(controller.clients.values.first?.operations[complete.operationID]).0
    )
    #expect(recorded.count == digestBytes)
    var changed: Mutation = complete
    changed.confirmation = "Changed retry"
    #expect(throws: WriteFailure(.conflict, outcome: .committed)) {
      try controller.mutate(token, csrf: csrf, command: changed)
    }
    #expect(try controller.mutate(token, csrf: csrf, command: complete)?.fields.completed == true)
  }
}
