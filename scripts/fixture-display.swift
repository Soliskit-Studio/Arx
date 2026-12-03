//
//  fixture-display.swift
//  Arx
//
//  Created by David Solis on 11/15/26.
//

import AppKit
import CoreGraphics
import Foundation

private let errorDisplayModesUnreadable: Int = 2
private let errorDisplayConfigFailed: Int = 3
private let errorNoSuitableMode: Int = 4
private let errorGeometryNotReached: Int = 5
private let errorModeRestoreMismatch: Int = 6
private let errorMultipleScreens: Int = 7
private let minScreenWidth: Int = 1_280
private let minScreenHeight: Int = 800
private let geometryRetryCount: Int = 20
private let geometryRetrySleepSeconds: Double = 0.1

// CI-only: use an advertised mode for the fixture child, then restore it.
@MainActor
internal func withFixtureDisplay() throws -> Int32 {
  try requireCI()
  let display: CGDirectDisplayID = CGMainDisplayID()
  let read: (original: CGDisplayMode, modes: [CGDisplayMode]) = try readModes(display: display)
  let original: CGDisplayMode = read.original
  let modes: [CGDisplayMode] = read.modes
  let bounds: CGRect = CGDisplayBounds(display)
  let needsMode: Bool =
    bounds.width < CGFloat(minScreenWidth) || bounds.height < CGFloat(minScreenHeight)
  if needsMode {
    try configureDisplay(smallestFittingMode(modes), display: display)

  }
  var result: Int32 = 1
  var childError: (any Error)?
  do {
    result = try runFixtureChild(display: display)
  } catch {
    childError = error
  }
  if needsMode {
    try configureDisplay(original, display: display)
    guard CGDisplayCopyDisplayMode(display)?.ioDisplayModeID == original.ioDisplayModeID else {
      throw NSError(
        domain: "FixtureDisplay",
        code: errorModeRestoreMismatch,
        userInfo: [
          NSLocalizedDescriptionKey: "CI display mode restoration did not match."
        ]
      )
    }
    print("Restored CI mode \(original.ioDisplayModeID)")
  }
  if let childError { throw childError }
  return result
}

do {
  exit(try await withFixtureDisplay())
} catch {
  FileHandle.standardError.write(Data("Fixture display error: \(error)\n".utf8))
  exit(1)
}

private func requireCI() throws {
  guard ProcessInfo.processInfo.environment["CI"] == "true" else {
    throw NSError(
      domain: "FixtureDisplay",
      code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "Display setup is restricted to CI."
      ]
    )
  }
}

private func readModes(
  display: CGDirectDisplayID
) throws -> (original: CGDisplayMode, modes: [CGDisplayMode]) {
  guard let original = CGDisplayCopyDisplayMode(display),
    let modes = CGDisplayCopyAllDisplayModes(display, nil) as? [CGDisplayMode]
  else {
    throw NSError(
      domain: "FixtureDisplay",
      code: errorDisplayModesUnreadable,
      userInfo: [
        NSLocalizedDescriptionKey: "Cannot read the CI display modes."
      ]
    )
  }
  print("CI display \(display): bounds=\(CGDisplayBounds(display))")
  for screen in NSScreen.screens {
    print("Screen frame=\(screen.frame), visible=\(screen.visibleFrame)")
  }
  guard NSScreen.screens.count == 1 else {
    throw NSError(
      domain: "FixtureDisplay",
      code: errorMultipleScreens,
      userInfo: [
        NSLocalizedDescriptionKey: "Fixture display setup requires one CI screen."
      ]
    )
  }
  for mode in modes {
    print("Mode \(mode.ioDisplayModeID): \(mode.width)x\(mode.height)")
  }
  return (original, modes)
}

private func configureDisplay(_ mode: CGDisplayMode, display: CGDirectDisplayID) throws {
  var configuration: CGDisplayConfigRef?
  guard CGBeginDisplayConfiguration(&configuration) == .success,
    let configuration
  else {
    throw NSError(domain: "FixtureDisplay", code: errorDisplayConfigFailed)
  }
  let prepared: CGError = CGConfigureDisplayWithDisplayMode(configuration, display, mode, nil)
  guard prepared == .success else {
    CGCancelDisplayConfiguration(configuration)
    throw NSError(domain: "FixtureDisplay", code: Int(prepared.rawValue))
  }
  let applied: CGError = CGCompleteDisplayConfiguration(configuration, .forSession)
  guard applied == .success else {
    throw NSError(domain: "FixtureDisplay", code: Int(applied.rawValue))
  }
}

private func smallestFittingMode(_ modes: [CGDisplayMode]) throws -> CGDisplayMode {
  guard
    let selected = modes.filter({ $0.width >= minScreenWidth && $0.height >= minScreenHeight })
      .min(by: { $0.width * $0.height < $1.width * $1.height })
  else {
    let tooSmall: String = "No advertised CI mode is large enough for the 1200x650 fixture."
    throw NSError(
      domain: "FixtureDisplay",
      code: errorNoSuitableMode,
      userInfo: [NSLocalizedDescriptionKey: tooSmall]
    )
  }
  print("Selected temporary CI mode \(selected.ioDisplayModeID)")
  return selected
}

private func runFixtureChild(display: CGDirectDisplayID) throws -> Int32 {
  for _ in 0..<geometryRetryCount {
    let current: CGRect = CGDisplayBounds(display)
    if current.width >= CGFloat(minScreenWidth), current.height >= CGFloat(minScreenHeight) {
      break
    }
    Thread.sleep(forTimeInterval: geometryRetrySleepSeconds)
  }
  guard CGDisplayBounds(display).width >= CGFloat(minScreenWidth),
    CGDisplayBounds(display).height >= CGFloat(minScreenHeight)
  else {
    throw NSError(
      domain: "FixtureDisplay",
      code: errorGeometryNotReached,
      userInfo: [
        NSLocalizedDescriptionKey: "CI display did not reach the required geometry."
      ]
    )
  }
  let child: Process = Process()
  child.executableURL = URL(fileURLWithPath: "/bin/bash")
  child.arguments = [CommandLine.arguments[1]]
  var environment: [String: String] = ProcessInfo.processInfo.environment
  environment["ARX_FIXTURE_DISPLAY_READY"] = "1"
  child.environment = environment
  try child.run()
  child.waitUntilExit()
  return child.terminationStatus
}
