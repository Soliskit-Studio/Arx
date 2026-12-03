import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Testing

@testable import BridgeCore

internal struct WireSession: Decodable { internal var csrf: String }
