//
//  FixtureUITests.swift
//  ArxUITests
//
//  Fixture-mode UI tests. The app launches with --bridge-fixtures, so no real
//  Reminders data, account or network permission is ever touched.
//

import XCTest

internal final class FixtureUITests: XCTestCase {
  @MainActor
  internal func testSectionsStatusIsReadOnly() throws {
    let app: XCUIApplication = launchFixtureApp()
    let status: XCUIElement = app.staticTexts["sections-status"]
    XCTAssertTrue(status.waitForExistence(timeout: 10))
    // macOS exposes the static text through its value rather than its label.
    let text: String = try XCTUnwrap(status.value as? String)
    XCTAssertTrue(text.contains("read-only"), "Sections status: \(text)")
    XCTAssertTrue(text.contains("Unknown"), "Sections status: \(text)")
  }

  @MainActor
  internal func testFixtureBannerAndGrantControls() {
    let app: XCUIApplication = launchFixtureApp()
    let banner: XCUIElement = app.staticTexts["Fixture data - no real Reminders access"]
    XCTAssertTrue(banner.waitForExistence(timeout: 10))
    for id in ["inbox", "weekend", "later"] {
      XCTAssertTrue(app.checkBoxes["list-grant-" + id].exists, "Missing grant control for \(id)")
    }
    XCTAssertTrue(app.buttons["Refresh lists"].exists)
  }

  @MainActor
  internal func testGrantCheckboxToggles() {
    let app: XCUIApplication = launchFixtureApp()
    let inbox: XCUIElement = app.checkBoxes["list-grant-inbox"]
    XCTAssertTrue(inbox.waitForExistence(timeout: 10))
    XCTAssertEqual(inbox.value as? Int, 0)
    inbox.click()
    XCTAssertEqual(inbox.value as? Int, 1)
    inbox.click()
    XCTAssertEqual(inbox.value as? Int, 0)
  }

  /// Launches the app with fixture data and ends it when the test finishes. XCUIApplication
  /// belongs to the main actor under Swift 6, so each test makes its own from a main actor method.
  @MainActor
  private func launchFixtureApp() -> XCUIApplication {
    continueAfterFailure = false
    let app: XCUIApplication = XCUIApplication()
    app.launchArguments = ["--bridge-fixtures"]
    app.launch()
    addTeardownBlock { @MainActor in
      app.terminate()
    }
    return app
  }

  deinit {
    // Each test's app ends in its own teardown block.
  }
}
