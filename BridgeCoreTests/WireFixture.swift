import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

// Hummingbird's live convenience client fixes authority to localhost. Use its
// bound port with a separate real connection so the test sends exactly the
// remote Host authority, not a second raw Host beside localhost.
internal struct WireFixture {
  internal let connection: TestClient

  internal func execute(
    uri: String,
    method: HTTPRequest.Method,
    headers: HTTPFields,
    testCallback: (TestClient.Response) async throws -> Void
  ) async throws {
    try await run(
      uri: uri,
      method: method,
      headers: headers,
      extras: (body: nil, duplicateHost: nil),
      testCallback: testCallback
    )
  }

  internal func execute(
    uri: String,
    method: HTTPRequest.Method,
    headers: HTTPFields,
    body: String,
    testCallback: (TestClient.Response) async throws -> Void
  ) async throws {
    try await run(
      uri: uri,
      method: method,
      headers: headers,
      extras: (body: body, duplicateHost: nil),
      testCallback: testCallback
    )
  }

  internal func execute(
    uri: String,
    method: HTTPRequest.Method,
    headers: HTTPFields,
    duplicateHost: String,
    testCallback: (TestClient.Response) async throws -> Void
  ) async throws {
    try await run(
      uri: uri,
      method: method,
      headers: headers,
      extras: (body: nil, duplicateHost: duplicateHost),
      testCallback: testCallback
    )
  }

  private func run(
    uri: String,
    method: HTTPRequest.Method,
    headers: HTTPFields,
    extras: (body: String?, duplicateHost: String?),
    testCallback: (TestClient.Response) async throws -> Void
  ) async throws {
    var fields: HTTPFields = headers
    let host: HTTPField.Name = try #require(HTTPField.Name("Host"))
    let authority: String? = fields[host]
    fields[host] = extras.duplicateHost
    let request: TestClient.Request = TestClient.Request(
      uri,
      method: method,
      authority: authority,
      headers: fields,
      body: extras.body.map { .init(string: $0) }
    )
    let response: TestClient.Response = try await connection.execute(request)
    try await testCallback(response)
  }
}
