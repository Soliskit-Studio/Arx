import Foundation
import HTTPTypes
import Hummingbird
import Logging

private let minimumPort: Int = 1_024  // Listener ports stay out of the privileged range.
private let maximumPort: Int = 65_535
private let defaultHTTPSPort: Int = 443  // Implicit in an https origin, so it is omitted.

public struct BridgeConfiguration: Sendable {
  public let origin: String
  public let host: String
  public let port: Int

  public init(origin: String, port: Int = 8_765) throws {
    guard let url = URL(string: origin), url.scheme == "https", let urlHost = url.host,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      url.path.isEmpty || url.path == "/", (minimumPort...maximumPort).contains(port),
      !urlHost.contains(":"), !urlHost.contains("localhost"), urlHost != "127.0.0.1"
    else { throw BridgeFailure.invalid }
    let portSuffix: String = url.port.flatMap { $0 == defaultHTTPSPort ? nil : ":\($0)" } ?? ""
    let authority: String = urlHost.lowercased() + portSuffix
    self.origin = "https://" + authority
    self.host = authority
    self.port = port
  }
}
