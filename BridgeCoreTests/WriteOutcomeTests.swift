import Foundation
import Testing

@testable import BridgeCore

@MainActor
private final class OutcomeStore: ReminderStore {
  let fixture: FixtureStore = FixtureStore()
  var mode: String = "normal"
  var writes: Int = 0
  var authorized: Bool { fixture.authorized }

  func lists() throws -> [ReminderList] { try fixture.lists() }
  func reminderIDs(in list: String) async throws -> [String] {
    try await fixture.reminderIDs(in: list)
  }
  func current(_ id: String) throws -> SharedReminder { try fixture.current(id) }
  func create(in list: String, fields: ReminderFields) throws -> SharedReminder {
    if mode == "refuse" { throw PrecommitRefusal(.denied) }
    writes += 1
    let item: SharedReminder = try fixture.create(in: list, fields: fields)
    if mode == "throw-after-write" { throw BridgeFailure.denied }
    return item
  }
  func save(_ item: SharedReminder, replacing base: SharedReminder) throws -> SharedReminder {
    try fixture.save(item, replacing: base)
  }
  func remove(_ item: SharedReminder) throws { try fixture.remove(item) }
}

private struct OutcomeFixture {
  fileprivate let store: OutcomeStore
  fileprivate let controller: SharingController
  fileprivate let token: String
  fileprivate let csrf: String
}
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

}
