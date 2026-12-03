//
//  FixtureUITests.swift
//  ArxUITests
//
//  Fixture-mode UI tests. The app launches with --bridge-fixtures, so no real
//  Reminders data, account or network permission is ever touched.
//

import XCTest

internal final class FixtureUITests: XCTestCase {
  private lazy var app: XCUIApplication = XCUIApplication()

  override internal func setUpWithError() throws {
    continueAfterFailure = false
    app.launchArguments = ["--bridge-fixtures"]
    app.launch()
  }

  override internal func tearDownWithError() throws {
    app.terminate()
  }

  @MainActor
  internal func testSectionsStatusIsReadOnly() {
    let status: XCUIElement = app.staticTexts["sections-status"]
    XCTAssertTrue(status.waitForExistence(timeout: 10))
    // Fixture mode serves fixture labels, so the read-only wording applies.
    XCTAssertTrue(status.label.contains("read-only"))
    XCTAssertTrue(status.label.contains("Unknown"))
  }

  @MainActor
  internal func testFixtureBannerAndGrantControls() {
    let banner: XCUIElement = app.staticTexts["Fixture data - no real Reminders access"]
    XCTAssertTrue(banner.waitForExistence(timeout: 10))
    for id in ["inbox", "weekend", "later"] {
      XCTAssertTrue(app.checkBoxes["list-grant-" + id].exists, "Missing grant control for \(id)")
    }
    XCTAssertTrue(app.buttons["Refresh lists"].exists)
  }

  @MainActor
  internal func testGrantCheckboxToggles() {
    let inbox: XCUIElement = app.checkBoxes["list-grant-inbox"]
    XCTAssertTrue(inbox.waitForExistence(timeout: 10))
    XCTAssertEqual(inbox.value as? Int, 0)
    inbox.click()
    XCTAssertEqual(inbox.value as? Int, 1)
    inbox.click()
    XCTAssertEqual(inbox.value as? Int, 0)
  }

  deinit {
    // The lazy app instance is released with the test case.
  }
}
