//
//  HTTPTests.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

internal struct HTTPTests {
  @Test
  @MainActor
  internal func realListenerAndRoutes() async throws {
    let sharing: SharingController = SharingController(store: FixtureStore())
    try sharing.start()
    var rights: ClientRights = ClientRights()
    rights.lists = ["inbox"]
    rights.read = true
    rights.manage = true
    let (_, secret): (UUID, String) = try sharing.pairClient(label: "HTTP fixture", rights: rights)
    let server: BridgeServer = BridgeServer(
      sharing: sharing, configuration: try .init(origin: "https://bridge.example.com", port: 18_765)
    )
    let app: some ApplicationProtocol = server.application()
    // .live actually binds and sends HTTP, not just a direct router dispatch.
    try await app.test(.live) { live in
      guard let port = live.port else { throw BridgeFailure.unavailable }
      try await TestClient.withClient(host: "localhost", port: port) { connection in
        let client: WireFixture = WireFixture(connection: connection)
        let headers: HTTPFields = try fixtureHeaders()
        try await exercisePublicRoutes(client: client, headers: headers, secret: secret)
        let session: (pairHeaders: HTTPFields, csrf: String) = try await pairForSession(
          client: client, headers: headers, secret: secret
        )
        try await exerciseAuthedRoutes(
          client: client, headers: headers, pairHeaders: session.pairHeaders, csrf: session.csrf
        )
      }
    }
    sharing.stop()
  }
}

private func fixtureHeaders() throws -> HTTPFields {
  var headers: HTTPFields = HTTPFields()
  let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
  let hostName: HTTPField.Name = try #require(HTTPField.Name("Host"))
  headers[hostName] = "bridge.example.com"
  headers[forwardedProto] = "https"
  headers[.origin] = "https://bridge.example.com"
  headers[.contentType] = "application/json"
  return headers
}

private func exercisePublicRoutes(
  client: WireFixture, headers: HTTPFields, secret: String
) async throws {
  try await client.execute(uri: "/", method: .get, headers: headers) { response in
    #expect(response.status == .ok)
    #expect(String(buffer: response.body ?? .init()).contains("Pair this browser"))
    #expect(!String(buffer: response.body ?? .init()).contains("Return the library book"))
    #expect(response.headers[.cacheControl] == "no-store")
    #expect(
      response.headers[.contentSecurityPolicy]?.contains(
        "frame-ancestors 'none'"
      ) == true)
  }
  try await client.execute(uri: "/api/lists", method: .get, headers: headers) { response in
    #expect(response.status == .forbidden)
  }
  var wrongOrigin: HTTPFields = headers
  wrongOrigin[.origin] = "https://attacker.example"
  try await client.execute(
    uri: "/api/pair",
    method: .post,
    headers: wrongOrigin,
    body: "{\"secret\":\"\(secret)\"}"
  ) { response in #expect(response.status == .forbidden) }
}

private func pairForSession(
  client: WireFixture, headers: HTTPFields, secret: String
) async throws -> (pairHeaders: HTTPFields, csrf: String) {
  var pairHeaders: HTTPFields = headers
  var cookie: String = ""
  var csrf: String = ""
  try await client.execute(
    uri: "/api/pair",
    method: .post,
    headers: headers,
    body: "{\"secret\":\"\(secret)\"}"
  ) { response in
    #expect(response.status == .ok)
    cookie = response.headers[.setCookie] ?? ""
    let data: Data = Data((response.body ?? .init()).readableBytesView)
    csrf = try JSONDecoder().decode(WireSession.self, from: data).csrf
    #expect(cookie.contains("Secure; HttpOnly; SameSite=Strict"))
    #expect(!String(buffer: response.body ?? .init()).contains(secret))
  }
  pairHeaders[.cookie] = String(cookie.split(separator: ";").first ?? "")
  return (pairHeaders, csrf)
}

private func exerciseAuthedRoutes(
  client: WireFixture,
  headers: HTTPFields,
  pairHeaders: HTTPFields,
  csrf: String
) async throws {
  try await client.execute(uri: "/api/lists", method: .get, headers: pairHeaders) { response in
    #expect(response.status == .ok)
    #expect(String(buffer: response.body ?? .init()).contains("Inbox"))
    #expect(!String(buffer: response.body ?? .init()).contains("Fixture account"))
    #expect(!String(buffer: response.body ?? .init()).contains("Weekend"))
  }
  try await client.execute(
    uri: "/api/read",
    method: .post,
    headers: pairHeaders,
    body: "{\"listID\":\"inbox\"}"
  ) { response in #expect(response.status == .forbidden) }
  try await client.execute(
    uri: "/api/session?token=forbidden", method: .get, headers: pairHeaders
  ) { response in #expect(response.status == .forbidden) }
  var wrongHost: HTTPFields = headers
  let hostName: HTTPField.Name = try #require(HTTPField.Name("Host"))
  wrongHost[hostName] = "attacker.example"
  try await client.execute(uri: "/", method: .get, headers: wrongHost) { response in
    #expect(response.status == .forbidden)
  }
  var readHeaders: HTTPFields = pairHeaders
  let csrfTokenName: HTTPField.Name = try #require(HTTPField.Name("X-CSRF-Token"))
  readHeaders[csrfTokenName] = csrf
  try await client.execute(
    uri: "/api/read",
    method: .post,
    headers: readHeaders,
    body: "{\"listID\":\"inbox\"}"
  ) { response in
    #expect(response.status == .ok)
    let data: Data = Data((response.body ?? .init()).readableBytesView)
    let page: ReminderPage = try JSONDecoder().decode(ReminderPage.self, from: data)
    #expect(page.items.map(\.id) == ["book"])
    #expect(page.next == nil)
  }
  try await exerciseSessionEnd(client: client, pairHeaders: pairHeaders, endHeaders: readHeaders)
  try await client.execute(
    uri: "/", method: .get, headers: headers, duplicateHost: "attacker.example"
  ) { response in
    #expect(response.status == .forbidden || response.status == .badRequest)
  }
}

private func exerciseSessionEnd(
  client: WireFixture, pairHeaders: HTTPFields, endHeaders: HTTPFields
) async throws {
  try await client.execute(
    uri: "/api/session/end", method: .post, headers: pairHeaders, body: "{}"
  ) { response in #expect(response.status == .forbidden) }
  try await client.execute(
    uri: "/api/session/end", method: .post, headers: endHeaders, body: "{}"
  ) { response in
    #expect(response.status == .ok)
    #expect(String(buffer: response.body ?? .init()) == #"{"ended":true}"#)
    let expired: String? = response.headers[.setCookie]
    #expect(expired == "__Host-arx=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0")
  }
  try await client.execute(uri: "/api/session", method: .get, headers: pairHeaders) { response in
    #expect(response.status == .forbidden)
  }
}
