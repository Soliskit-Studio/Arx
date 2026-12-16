//
//  BridgeServer.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import Foundation
import HTTPTypes
import Hummingbird
import Logging

private let listenBacklog: Int = 32
private let maxMutationBodyBytes: Int = 1_048_576  // 1 MiB.

private let webContentTypes: [String: String] = [
  "/": "text/html; charset=utf-8",
  "/app-api.js": "text/javascript; charset=utf-8",
  "/app-controls.js": "text/javascript; charset=utf-8",
  "/app-editor.js": "text/javascript; charset=utf-8",
  "/app-sections.js": "text/javascript; charset=utf-8",
  "/app-state.js": "text/javascript; charset=utf-8",
  "/app.js": "text/javascript; charset=utf-8",
  "/apple-touch-icon.png": "image/png",
  "/favicon-32.png": "image/png",
  "/favicon.svg": "image/svg+xml",
  "/logic.js": "text/javascript; charset=utf-8",
  "/style.css": "text/css; charset=utf-8",
]

public struct BridgeServer: Sendable {
  private struct PairRequest: Decodable { var secret: String }
  private struct ReadRequest: Decodable {
    var listID: String
    var after: String?
    var before: String?
  }
  private struct SessionResponse: Encodable {
    var rights: ClientRights
    var csrf: String
  }
  private struct EndSessionResponse: Encodable {
    var ended: Bool
  }
  private struct ErrorResponse: Encodable {
    var error: String
    var code: String
    var writeOutcome: WriteOutcome
  }
  private struct WriteResponse: Encodable { var reminder: SharedReminder? }

  private struct EnvelopeMiddleware: RouterMiddleware {
    let server: BridgeServer

    func handle(
      _ request: Request,
      context: BasicRequestContext,
      next: (Request, BasicRequestContext) async throws -> Response
    ) async throws -> Response {
      var result: Response
      do {
        try server.validateEnvelope(request)
        result = try await next(request, context)
      } catch let error as any HTTPResponseError {
        result = try error.response(from: request, context: context)
      } catch {
        result = try server.failureResponse(error)
      }
      for field in try securityHeaders() { result.headers[field.name] = field.value }
      return result
    }
  }

  internal let sharing: SharingController
  public let configuration: BridgeConfiguration

  public init(sharing: SharingController, configuration: BridgeConfiguration) {
    self.sharing = sharing
    self.configuration = configuration
  }
  @preconcurrency
  public func application(
    onRunning: @escaping @Sendable () async -> Void = {
      // No startup action by default.
    }
  ) -> some ApplicationProtocol {
    makeApplication(port: configuration.port) { _ in await onRunning() }
  }
  @preconcurrency
  private func makeApplication(
    port: Int, onRunning: @escaping @Sendable (Int) async -> Void
  ) -> some ApplicationProtocol {
    let router: Router<BasicRequestContext> = Router()
    router.add(middleware: EnvelopeMiddleware(server: self))
    for path in webContentTypes.keys.sorted() + ["/api/session", "/api/lists"] {
      router.get(RouterPath(path)) { request, _ in try await handle(request) }
    }
    for path in ["/api/pair", "/api/read", "/api/mutate", "/api/session/end"] {
      router.post(RouterPath(path)) { request, _ in try await handle(request) }
    }
    var logger: Logger = Logger(label: "ArxBridge")
    logger.logLevel = .critical  // no request/body/auth data in routine logs
    return Application(
      router: router,
      configuration: .init(
        address: .hostname("127.0.0.1", port: port),
        backlog: listenBacklog,
        reuseAddress: true
      ),
      onServerRunning: { channel in
        guard let boundPort = channel.localAddress?.port else {
          return
        }
        await onRunning(boundPort)
      },
      logger: logger
    )
  }
  @preconcurrency
  public func run(
    onRunning: @escaping @Sendable () async -> Void = {
      // No startup action by default.
    }
  ) async throws {
    try await application(onRunning: onRunning).runService()
  }

  /// Test fixtures can let the OS assign the port on the actual listener.
  @preconcurrency
  public func runFixtureListener(onRunning: @escaping @Sendable (Int) async -> Void) async throws {
    try await makeApplication(port: 0, onRunning: onRunning).runService()
  }

  private func header(_ name: String, _ request: Request) -> String? {
    guard let field = HTTPField.Name(name) else {
      return nil
    }
    return request.headers[field]
  }
  private func handle(_ request: Request) async throws -> Response {
    do {
      let path: String = request.uri.path
      if request.method == .get, let contentType = webContentTypes[path] {
        let name: String = path == "/" ? "index.html" : String(path.dropFirst())
        guard
          let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Web"),
          let data = try? Data(contentsOf: url)
        else { throw BridgeFailure.unavailable }
        return try response(.ok, data: data, contentType: contentType)
      }
      if path == "/api/pair" {
        return try await handlePair(request)
      }
      return try await handleAuthorized(request, path: path)
    } catch { return try failureResponse(error) }
  }
  private func validateEnvelope(_ request: Request) throws {
    guard request.head.authority?.lowercased() == configuration.host,
      header("Host", request) == nil,
      header("X-Forwarded-Proto", request) == "https",
      request.uri.query == nil
    else { throw BridgeFailure.denied }
    if let origin = header("Origin", request), origin != configuration.origin {
      throw BridgeFailure.denied
    }
    if request.method == .post {
      guard header("Origin", request) == configuration.origin,
        header("Content-Type", request)?.lowercased() == "application/json"
      else { throw BridgeFailure.denied }
    }
  }

  private func failureResponse(_ error: any Error) throws -> Response {
    let status: HTTPResponse.Status
    let message: String
    let writeFailure: WriteFailure? = error as? WriteFailure
    let failure: BridgeFailure? = writeFailure?.failure ?? (error as? BridgeFailure)
    switch failure ?? .denied {
    case BridgeFailure.conflict:
      status = .conflict
      message = "This reminder changed. Refresh and review before trying again."

    case BridgeFailure.invalid:
      status = .badRequest
      message = invalidReminderMessage(writeFailure?.invalidField)

    case BridgeFailure.ambiguous:
      status = .conflict
      message =
        "Result uncertain. Refresh and check Reminders. Do not repeat this operation blindly."

    case BridgeFailure.tooLarge:
      status = .contentTooLarge
      message =
        "This request exceeds its body limit (64 KiB for pairing/reads; 1 MiB for changes)."

    case BridgeFailure.sessionFull:
      status = .tooManyRequests
      message =
        "This session reached its 500-write limit. Pair again from the Mac app to continue writing."

    case BridgeFailure.rateLimited:
      status = .tooManyRequests
      message = "Requests temporarily limited. Try later."

    case BridgeFailure.unavailable:
      status = .serviceUnavailable
      message = "The store or bridge is unavailable."

    default:
      status = .forbidden
      message = "Access unavailable. Refresh or pair again."
    }
    if let rendered = try? json(
      ErrorResponse(
        error: message,
        code: failure.map { String(describing: $0) } ?? "unavailable",
        writeOutcome: writeFailure?.outcome ?? .unknown
      ),
      status: status
    ) {
      return rendered
    }
    return try response(.internalServerError, data: Data())
  }
  private func handlePair(_ request: Request) async throws -> Response {
    let pair: PairRequest = try await decode(request)
    let state: (token: String, csrf: String) = try await sharing.exchange(pair.secret)
    var result: Response = try json(
      SessionResponse(
        rights: try await sharing.sessionState(state.token).rights,
        csrf: state.csrf
      )
    )
    result.headers[.setCookie] =
      "__Host-arx=\(state.token); Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=86400"
    return result
  }
  private func sessionToken(_ request: Request) throws -> String {
    let cookies: [String] =
      header("Cookie", request)?.split(separator: ";").map { cookie in
        cookie.trimmingCharacters(in: .whitespaces)
      } ?? []
    let matching: [String] = cookies.filter { $0.hasPrefix("__Host-arx=") }
    guard matching.count == 1 else { throw BridgeFailure.denied }
    return String(matching[0].dropFirst("__Host-arx=".count))
  }
  private func handleAuthorized(_ request: Request, path: String) async throws -> Response {
    let token: String = try sessionToken(request)
    if path == "/api/session" {
      let state: (rights: ClientRights, csrf: String) = try await sharing.sessionState(token)
      return try json(SessionResponse(rights: state.rights, csrf: state.csrf))
    }
    if path == "/api/lists" {
      return try json(try await sharing.sharedLists(token))
    }
    if path == "/api/session/end" {
      guard header("X-CSRF-Token", request) == (try await sharing.sessionState(token)).csrf else {
        throw BridgeFailure.denied
      }
      await sharing.endSession(token)
      var result: Response = try json(EndSessionResponse(ended: true))
      result.headers[.setCookie] =
        "__Host-arx=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0"
      return result
    }
    // Read is POST so list identifiers don't enter access-log URLs/history.
    if path == "/api/read" {
      guard header("X-CSRF-Token", request) == (try await sharing.sessionState(token)).csrf else {
        throw BridgeFailure.denied
      }
      let input: ReadRequest = try await decode(request)
      return try json(
        try await sharing.read(
          token,
          list: input.listID,
          after: input.after,
          before: input.before
        )
      )
    }
    if path == "/api/mutate" {
      try await sharing.authorizeMutationEnvelope(
        token,
        csrf: header("X-CSRF-Token", request) ?? ""
      )
      let command: Mutation = try await decode(request, limit: maxMutationBodyBytes)
      return try json(
        WriteResponse(
          reminder: try await sharing.mutate(
            token,
            csrf: header("X-CSRF-Token", request) ?? "",
            command: command
          )
        )
      )
    }
    throw BridgeFailure.denied
  }
}

private func invalidReminderMessage(_ field: String?) -> String {
  field.map { "Check the reminder's \($0)." } ?? "Check the fields and confirmation."
}

private func decode<T: Decodable>(_ request: Request, limit: Int = 65_536) async throws -> T {
  let body: ByteBuffer
  do {
    body = try await request.body.collect(upTo: limit)
  } catch {
    if let httpError = error as? any HTTPResponseError, httpError.status == .contentTooLarge {
      throw BridgeFailure.tooLarge
    }
    throw error
  }
  let decoder: JSONDecoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  // A body that does not parse is a bad request, not a lost session.
  do { return try decoder.decode(T.self, from: Data(body.readableBytesView)) } catch {
    throw BridgeFailure.invalid
  }
}
private func json<T: Encodable>(
  _ value: T, status: HTTPResponse.Status = .ok
) throws -> Response {
  let encoder: JSONEncoder = JSONEncoder()
  encoder.dateEncodingStrategy = .iso8601
  return try response(status, data: try encoder.encode(value))
}
private func response(
  _ status: HTTPResponse.Status, data: Data, contentType: String = "application/json"
) throws -> Response {
  var fields: HTTPFields = try securityHeaders()
  fields[.contentType] = contentType
  return Response(status: status, headers: fields, body: .init(byteBuffer: .init(bytes: data)))
}
private func securityHeaders() throws -> HTTPFields {
  var fields: HTTPFields = HTTPFields()
  fields[.cacheControl] = "no-store"
  fields[.xContentTypeOptions] = "nosniff"
  fields[.contentSecurityPolicy] =
    "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self';"
    + " img-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'"
  guard let referrerPolicy = HTTPField.Name("Referrer-Policy"),
    let frameOptions = HTTPField.Name("X-Frame-Options")
  else { throw BridgeFailure.unavailable }
  fields[referrerPolicy] = "no-referrer"
  fields[frameOptions] = "DENY"
  return fields
}
