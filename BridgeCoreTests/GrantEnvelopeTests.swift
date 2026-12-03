import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

private let readBodyByteLimit: Int = 65_536
private let oversizedBodyByteCount: Int = 65_537

@MainActor
internal struct GrantEnvelopeTests {
  @Test
  internal func writeGrantsRequireReadButNoAccessStaysValid() throws {
    let sharing: SharingController = SharingController(store: FixtureStore())
    try sharing.start()
    defer { sharing.stop() }
    for read in [false, true] {
      for manage in [false, true] {
        for delete in [false, true] {
          var rights: ClientRights = ClientRights()
          rights.read = read
          rights.manage = manage
          rights.delete = delete
          rights.lists = ["inbox"]
          if !read, manage || delete {
            #expect(throws: BridgeFailure.invalid) {
              try sharing.pairClient(label: "Fixture", rights: rights)
            }
          } else {
            let state: (token: String, csrf: String) = try sharing.exchange(
              sharing.pairClient(label: "Fixture", rights: rights).1
            )
            #expect(try sharing.sessionState(state.token).rights == rights)
          }
        }
      }
    }
    let none: (token: String, csrf: String) = try sharing.exchange(
      sharing.pairClient(label: "None", rights: ClientRights()).1
    )
    #expect(try sharing.sessionState(none.token).rights == ClientRights())
  }
  @Test
  internal func fallbackGuardsAndReadBodyBoundaries() async throws {
    let sharing: SharingController = SharingController(store: FixtureStore())
    try sharing.start()
    defer { sharing.stop() }
    var rights: ClientRights = ClientRights()
    rights.read = true
    rights.lists = ["inbox"]
    let state: (token: String, csrf: String) = try sharing.exchange(
      sharing.pairClient(label: "Envelope fixture", rights: rights).1
    )
    let server: BridgeServer = BridgeServer(
      sharing: sharing, configuration: try .init(origin: "https://bridge.example.com", port: 18_772)
    )
    try await server.application().test(.live) { live in
      let port: Int = try #require(live.port)
      try await TestClient.withClient(host: "localhost", port: port) { client in
        var headers: HTTPFields = HTTPFields()
        let forwardedProto: HTTPField.Name = try #require(HTTPField.Name("X-Forwarded-Proto"))
        headers[forwardedProto] = "https"
        headers[.origin] = "https://bridge.example.com"
        headers[.contentType] = "application/json"
        headers[.cookie] = "__Host-arx=\(state.token)"
        let csrfTokenName: HTTPField.Name = try #require(HTTPField.Name("X-CSRF-Token"))
        headers[csrfTokenName] = state.csrf
        try await verifyFallbackGuards(client: client, headers: headers)
        try await verifyReadBodyBoundaries(client: client, headers: headers)
        try await verifyMalformedAuth(
          client: client, headers: headers, csrfTokenName: csrfTokenName
        )
        try await verifyPairBodyBoundaries(client: client, headers: headers)
      }
    }
  }
}

private func verifyFallbackGuards(client: TestClient, headers: HTTPFields) async throws {
  for (path, method) in [("/unknown", HTTPRequest.Method.get), ("/api/read", .put)] {
    let fallback: TestClient.Response = try await client.execute(
      .init(
        path,
        method: method,
        authority: "bridge.example.com",
        headers: headers,
        body: nil
      )
    )
    #expect(fallback.status == .notFound)
    #expect(fallback.headers[.cacheControl] == "no-store")
    let frameOptions: HTTPField.Name = try #require(HTTPField.Name("X-Frame-Options"))
    #expect(fallback.headers[frameOptions] == "DENY")
    #expect(fallback.headers[.contentSecurityPolicy] != nil)
    let wrongHost: TestClient.Response = try await client.execute(
      .init(path, method: method, authority: "wrong.example.com", headers: headers, body: nil)
    )
    #expect(wrongHost.status == .forbidden)
    let query: TestClient.Response = try await client.execute(
      .init(
        path + "?x=1",
        method: method,
        authority: "bridge.example.com",
        headers: headers,
        body: nil
      )
    )
    #expect(query.status == .forbidden)
    var wrongOrigin: HTTPFields = headers
    wrongOrigin[.origin] = "https://wrong.example.com"
    let denied: TestClient.Response = try await client.execute(
      .init(
        path,
        method: method,
        authority: "bridge.example.com",
        headers: wrongOrigin,
        body: nil
      )
    )
    #expect(denied.status == .forbidden)
  }
}

private func verifyReadBodyBoundaries(client: TestClient, headers: HTTPFields) async throws {
  let valid: String = "{\"listID\":\"inbox\"}"
  for (body, expected) in [
    (
      String(repeating: " ", count: readBodyByteLimit - valid.utf8.count) + valid,
      HTTPResponse.Status.ok
    ),
    (String(repeating: "x", count: oversizedBodyByteCount), .contentTooLarge),
    ("not-json", .badRequest),
  ] {
    let response: TestClient.Response = try await client.execute(
      .init(
        "/api/read",
        method: .post,
        authority: "bridge.example.com",
        headers: headers,
        body: .init(string: body)
      )
    )
    #expect(response.status == expected)
    let session: TestClient.Response = try await client.execute(
      .init(
        "/api/session",
        method: .get,
        authority: "bridge.example.com",
        headers: headers,
        body: nil
      )
    )
    #expect(session.status == .ok)
  }
}

private func verifyMalformedAuth(
  client: TestClient, headers: HTTPFields, csrfTokenName: HTTPField.Name
) async throws {
  // Malformed JSON with bad credentials must fail authentication, not decoding.
  for badCookie in [false, true] {
    var invalid: HTTPFields = headers
    if badCookie {
      invalid[.cookie] = "__Host-arx=wrong"
    } else {
      invalid[csrfTokenName] = "wrong"
    }
    let denied: TestClient.Response = try await client.execute(
      .init(
        "/api/read",
        method: .post,
        authority: "bridge.example.com",
        headers: invalid,
        body: .init(string: "not-json")
      )
    )
    #expect(denied.status == .forbidden)
  }
}

private func verifyPairBodyBoundaries(client: TestClient, headers: HTTPFields) async throws {
  let pair: String = "{\"secret\":\"wrong\"}"
  for (body, expected) in [
    (
      String(repeating: " ", count: readBodyByteLimit - pair.utf8.count) + pair,
      HTTPResponse.Status.forbidden
    ),
    (String(repeating: "x", count: oversizedBodyByteCount), .contentTooLarge),
  ] {
    let response: TestClient.Response = try await client.execute(
      .init(
        "/api/pair",
        method: .post,
        authority: "bridge.example.com",
        headers: headers,
        body: .init(string: body)
      )
    )
    #expect(response.status == expected)
  }
}
