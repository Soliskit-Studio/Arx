//
//  ArxUITests.swift
//  ArxUITests
//
//  Created by David Solis on 11/15/26.
//

import XCTest

internal final class ArxUITests: XCTestCase {
  @MainActor
  internal func testExample() {
    // In UI tests it is usually best to stop immediately when a failure occurs.
    continueAfterFailure = false

    // UI tests must launch the application that they test. XCUIApplication belongs to the
    // main actor under Swift 6, so the test makes it here and ends it in a teardown block.
    let app: XCUIApplication = XCUIApplication()
    app.launch()
    addTeardownBlock { @MainActor in
      app.terminate()
    }

    // Use XCTAssert and related functions to verify your tests produce the correct results.
    // XCUIAutomation Documentation
    // https://developer.apple.com/documentation/xcuiautomation
  }

  @MainActor
  internal func testLaunchPerformance() {
    // This measures how long it takes to launch your application.
    measure(metrics: [XCTApplicationLaunchMetric()]) {
      XCUIApplication().launch()
    }
  }

  deinit {
    // No resources to release.
  }
}
