import BridgeCore
import Foundation
import Testing

@testable import Arx

// Records starts and the highest number of reads in flight at once.
nonisolated internal final class QueueProbe: @unchecked Sendable {
  private let lock: NSLock = NSLock()
  private var starts: [String] = []
  private var inFlight: Int = 0
  private var peak: Int = 0

  internal var snapshot: (starts: [String], peak: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (starts, peak)
  }

  internal func begin(_ key: SectionsReadQueue.Key) {
    lock.lock()
    starts.append(key.listID)
    inFlight += 1
    peak = max(peak, inFlight)
    lock.unlock()
  }
  internal func end() {
    lock.lock()
    inFlight -= 1
    lock.unlock()
  }

  deinit {
    // Lock-protected counters need no teardown.
  }
}
