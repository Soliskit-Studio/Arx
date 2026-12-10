import Darwin
import Foundation

private let probeFailureExitCode: Int32 = 65  // EX_DATAERR: the probe could not complete.
private let probeTimeoutSeconds: Double = 15

// Synthetic smoke mode only: the signed app spawns its embedded helper with
// the fixture flag, so the helper refuses before any EventKit store, existing
// permission state or private provider is touched. The raw marker/JSON stream
// and the exit status pass through unmodified. This mode is never reachable
// from the production UI flow, and the app exits before any GUI.
internal enum SectionsHelperFixtureProbe {
  internal static func run() -> Int32 {
    signal(SIGPIPE, SIG_IGN)
    guard let helper = Bundle.main.url(forAuxiliaryExecutable: "ArxSectionsWorker") else {
      return probeFailureExitCode
    }
    let process: Process = Process()
    process.executableURL = helper
    process.arguments = ["--sections-local-fixtures"]
    let stdin: Pipe = Pipe()
    process.standardInput = stdin
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      return probeFailureExitCode
    }
    do {
      let request: String =
        #"{"action":"sections","sourceID":"fixture-source","listID":"fixture-list"}"#
      try stdin.fileHandleForWriting.write(contentsOf: Array(request.utf8))
      try stdin.fileHandleForWriting.close()
    } catch {
      process.terminate()
      return probeFailureExitCode
    }
    let done: DispatchSemaphore = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      process.waitUntilExit()
      done.signal()
    }
    if done.wait(timeout: .now() + probeTimeoutSeconds) == .timedOut {
      process.terminate()
      return probeFailureExitCode
    }
    guard process.terminationReason == .exit else {
      return probeFailureExitCode
    }
    return process.terminationStatus
  }
}
