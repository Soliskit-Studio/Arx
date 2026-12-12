//
//  main.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import BridgeCore
import Foundation

private let expectedArgumentCount: Int = 4  // Executable, origin, fixtures directory, port.
private let directoryArgumentIndex: Int = 2
private let portArgumentIndex: Int = 3
private let pagedFixtureRowCount: Int = 105

@main
internal enum FixtureServer {
  @MainActor
  internal static func main() async throws {
    // This executable never constructs EventKitStore or requests Apple access.
    guard CommandLine.arguments.count == expectedArgumentCount else { throw BridgeFailure.invalid }
    let origin: String = CommandLine.arguments[1]
    let path: String = CommandLine.arguments[directoryArgumentIndex]
    let directory: URL = URL(fileURLWithPath: path, isDirectory: true)
    let port: Int = Int(CommandLine.arguments[portArgumentIndex]) ?? 0
    let store: FixtureStore = FixtureStore()
    store.rows["untitled"] = SharedReminder(id: "untitled", listID: "weekend", fields: .init())
    // A separate selected fixture list exercises browser pagination without
    // changing the small CRUD examples or touching real EventKit data.
    store.collections.append(.init(id: "pages", title: "Paged fixture"))
    for index in 0..<pagedFixtureRowCount {
      let id: String = String(format: "page-%03d", index)
      store.rows[id] = SharedReminder(
        id: id,
        listID: "pages",
        fields: .init(title: "Page fixture \(index)")
      )
    }
    // One reminder has a verified section name; every other fixture reminder
    // stays Unknown, so the browser proof sees both display paths.
    store.sectionLabelsByID["book"] = .named("Fixture section")
    let controller: SharingController = SharingController(store: store)
    try controller.start()
    var rights: ClientRights = ClientRights()
    rights.read = true
    rights.manage = true
    rights.delete = true
    rights.lists = ["inbox", "weekend", "pages"]
    let (_, secret): (UUID, String) = try controller.pairClient(
      label: "Browser fixture",
      rights: rights
    )
    let (_, noneSecret): (UUID, String) = try controller.pairClient(
      label: "No-access browser fixture",
      rights: ClientRights()
    )
    try writeSecret(noneSecret, named: "pairing-none", in: directory)
    let server: BridgeServer = BridgeServer(
      sharing: controller,
      configuration: try .init(origin: origin, port: port)
    )
    try writeSecret(secret, named: "pairing", in: directory)
    try await server.run {
      try? Data().write(to: directory.appendingPathComponent("ready"), options: .atomic)
    }
  }

  private static func writeSecret(_ secret: String, named name: String, in directory: URL) throws {
    let file: URL = directory.appendingPathComponent(name)
    try Data(secret.utf8).write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }
}
