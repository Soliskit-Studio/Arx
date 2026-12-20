//
//  BridgeViewModel.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import BridgeCore
import EventKit
import Foundation
import Observation

@MainActor
@Observable
internal final class BridgeViewModel {
  private static let connectMessage: String = "Connect Reminders to choose what you share."
  private static let chooseMessage: String =
    "Choose lists and actions for a new client. Highlighting a list does not share it."
  private static let deniedMessage: String =
    "Reminders access was denied or could not be granted. Check System Settings."
  private static let unavailableMessage: String =
    "Reminders access is unavailable. Connect again after checking System Settings."
  private static let pairingHintMessage: String =
    "Single-use pairing secret expires in two minutes. Enter it privately on the HTTPS"
    + " browser page. Never put it in chat."
  private static let clientPollNanoseconds: UInt64 = 30_000_000_000
  internal let store: any ReminderStore
  internal let sharing: SharingController
  internal var clipboard: SecretClipboard = SecretClipboard()
  internal var lists: [ReminderList] = []
  internal var clients: [ClientInfo] = []
  internal var rights: ClientRights = ClientRights()
  internal var label: String = "Browser client"
  internal var origin: String = ""
  internal var port: String = "8765"
  internal var pairingSecret: String = ""
  private var displayedPairingClientID: UUID?
  private var listeningReport: String = ""
  internal var message: String = BridgeViewModel.connectMessage
  internal var messageIsFailure: Bool = false
  internal var connected: Bool = false
  internal var running: Bool = false
  internal var starting: Bool = false
  internal var stopping: Bool = false
  internal let fixture: Bool
  private var generation: UUID = UUID()
  private var serverTask: Task<Void, Never>?
  private var clientPollTask: Task<Void, Never>?
  private var observer: NSObjectProtocol?

  internal convenience init() {
    self.init(fixture: ProcessInfo.processInfo.arguments.contains("--bridge-fixtures"))
  }

  internal convenience init(fixture: Bool) {
    self.init(fixture: fixture) { Date() }
  }

  internal init(fixture: Bool, clock: @escaping @Sendable () -> Date) {
    self.fixture = fixture
    let reminderStore: any ReminderStore = fixture ? FixtureStore() : EventKitStore()
    self.store = reminderStore
    self.sharing = SharingController(store: reminderStore, clock: clock)
    if fixture {
      connected = true
      refresh()
      if ProcessInfo.processInfo.arguments.contains("--fixture-stopping") {
        stopping = true
        report("Access revoked. Waiting for the local listener to stop.")
      }
    }
    observer = NotificationCenter.default.addObserver(
      forName: .EKEventStoreChanged, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
  }
  internal func connect() async {
    do {
      if let real = store as? EventKitStore { try await real.connect() }
      connected = true
      refresh()
    } catch {
      reportFailure(Self.deniedMessage)
    }
  }
  internal func refresh() {
    do {
      lists = try sharing.inventory()
      rights.lists.formIntersection(Set(lists.map(\.id)))
      refreshClientStatus()
      // Only a neutral message is replaced; a failure report stays until it is resolved.
      if connected, message == Self.connectMessage || message == Self.chooseMessage {
        report(Self.chooseMessage)
      } else if connected, message == Self.deniedMessage || message == Self.unavailableMessage {
        // A successful read also proves Reminders access works; that failure is resolved.
        report(Self.chooseMessage)
      }
    } catch {
      connected = false
      lists = []
      rights = ClientRights()
      stop()
      reportFailure(Self.unavailableMessage)
    }
  }
  internal func start() { start(ephemeral: false) }

  internal func startFixtureListener() {
    if fixture { start(ephemeral: true) }
  }

  private func start(ephemeral: Bool) {
    guard !running, !starting, !stopping, serverTask == nil else {
      return
    }
    guard let config = startConfiguration() else {
      return
    }
    do {
      try sharing.start()
    } catch {
      reportFailure(
        store.authorized
          ? "Could not start sharing. Stop the bridge and try again." : Self.unavailableMessage
      )
      return
    }
    starting = true
    let server: BridgeServer = BridgeServer(sharing: sharing, configuration: config)
    let identity: UUID = UUID()
    generation = identity
    serverTask = Task { [self] in
      do {
        try await runBridgeListener(server, ephemeral: ephemeral) { [weak self] port in
          await self?.listenerStarted(port: port, identity: identity)
        }
      } catch is CancellationError {
        // A stop cancels the server task; there is nothing to report.
      } catch {
        if generation == identity, !Task.isCancelled {
          reportFailure(
            "The local listener stopped or could not bind. Check the port and refresh."
              + " No wider network bind was attempted."
          )
        }
      }
      guard generation == identity else {
        return
      }
      let wasStopping: Bool = stopping
      sharing.stop()
      clientPollTask?.cancel()
      clientPollTask = nil
      serverTask = nil
      running = false
      starting = false
      stopping = false
      if wasStopping { report("Sharing stopped. Start the bridge to pair new clients.") }
      clients = []
      hidePairingSecret()
    }
  }
  private func report(_ text: String, failure: Bool = false) {
    message = text
    messageIsFailure = failure
  }
  private func reportFailure(_ text: String) {
    report(text, failure: true)
  }
  private func startConfiguration() -> BridgeConfiguration? {
    do {
      return try BridgeConfiguration(
        origin: origin,
        port: Int(port.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
      )
    } catch {
      report(
        "Enter an exact HTTPS origin without a path, and a local port from 1024 to 65535.",
        failure: true
      )
      return nil
    }
  }
  private func listenerStarted(port: Int, identity: UUID) {
    guard starting, generation == identity else {
      return
    }
    running = true
    starting = false
    listeningReport =
      "Listening on 127.0.0.1:\(port). Remote HTTPS connectivity is not yet verified."
    report(listeningReport)
    // Client rows refresh on their own while the listener runs, so a pairing
    // secret that expires or a browser that pairs shows up without a click.
    clientPollTask?.cancel()
    clientPollTask = Task { [self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: Self.clientPollNanoseconds)
        guard !Task.isCancelled else {
          return
        }
        refreshClientStatus()
      }
    }
  }
  internal func stop() {
    sharing.stop()
    clientPollTask?.cancel()
    clientPollTask = nil
    running = false
    starting = false
    // Cancellation begins teardown; only the listener task can finish it.
    // Keeping the task blocks a replacement from racing its still-bound socket.
    stopping = serverTask != nil
    report(
      stopping
        ? "Access revoked. Waiting for the local listener to stop."
        : "Sharing stopped. Start the bridge to pair new clients."
    )
    serverTask?.cancel()
    clients = []
    hidePairingSecret()
  }
  internal func pair() {
    guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      reportFailure("Enter a label for the new client.")
      return
    }
    guard label.count <= maxLabelLength else {
      reportFailure("Shorten the label to \(maxLabelLength) characters or fewer.")
      return
    }
    guard clients.count < maxClients else {
      let full: String =
        "Revoke a client before pairing another. At most \(maxClients) clients can pair."
      reportFailure(full)
      return
    }
    guard rights.read || (!rights.manage && !rights.delete) else {
      reportFailure("Read access is required before manage or delete can be shared.")
      return
    }
    do {
      let (id, secret): (UUID, String) = try sharing.pairClient(label: label, rights: rights)
      displayedPairingClientID = id
      pairingSecret = secret
      refreshClientStatus()
      // Each new pairing starts with nothing selected.
      rights = ClientRights()
      report(Self.pairingHintMessage)
    } catch {
      reportFailure("Could not prepare pairing. Start the service and check selected lists.")
    }
  }
  internal func refreshClientStatus() {
    clients = sharing.clientInfo
    guard let id = displayedPairingClientID else {
      return
    }
    if !clients.contains(where: { $0.id == id && !$0.paired }) {
      hidePairingSecret()
    }
  }
  internal func revoke(_ client: ClientInfo) {
    sharing.revoke(client.id)
    hidePairingSecret()
    refreshClientStatus()
  }

  deinit {
    // Observation ends with the view model; no teardown is required.
  }
}

// The pairing secret's display and clipboard copy, kept apart from the class
// body so it stays within the type length limit.
extension BridgeViewModel {
  internal func copyPairingSecret() {
    guard !pairingSecret.isEmpty else {
      return
    }
    clipboard.copy(pairingSecret)
  }
  internal func hidePairingSecret() {
    displayedPairingClientID = nil
    pairingSecret = ""
    clipboard.clear()
    if message == Self.pairingHintMessage {
      report(running ? listeningReport : Self.chooseMessage)
    }
  }
}

private func runBridgeListener(
  _ server: BridgeServer, ephemeral: Bool, onRunning: @escaping @Sendable (Int) async -> Void
) async throws {
  if ephemeral {
    try await server.runFixtureListener(onRunning: onRunning)
  } else {
    try await server.run { await onRunning(server.configuration.port) }
  }
}
