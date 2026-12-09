//
//  ControllersPreferencesUITests.swift
//  BeardieUITests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import XCTest

final class ControllersPreferencesUITests: BeardieUITestCase {

    func testCaptureControllersPaneWithoutSonos() {
        relaunch(extraArguments: ["-SonosSupport", "NO"])

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        let table = window.tables["controllers.table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: TestTimeouts.element),
                      "The Controllers table did not appear")
        XCTAssertFalse(window.staticTexts["Native"].firstMatch.exists,
                       "The legacy native controller group should not be present")
        XCTAssertFalse(window.staticTexts["Web"].firstMatch.exists,
                       "The legacy web strategy group should not be present")
        XCTAssertFalse(window.staticTexts["Unsupported Web Strategies"].firstMatch.exists,
                       "The unsupported strategies section should not be present")

        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertNotNil(saveScreenshot("controllers-pane", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane"))
    }

    func testCaptureControllersPaneWithSonos() throws {
        relaunch(extraArguments: ["-SonosSupport", "YES"])

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        let table = window.tables["controllers.table"].firstMatch
        XCTAssertTrue(table.waitForExistence(timeout: TestTimeouts.element),
                      "The Controllers table did not appear")

        let sonosGroup = window.staticTexts["Sonos"].firstMatch
        guard sonosGroup.waitForExistence(timeout: 20) else {
            throw XCTSkip("Sonos is not discoverable; check Local Network permission and Sonos availability")
        }

        // Let the room rows settle after the first group notification.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertNotNil(saveScreenshot("controllers-pane-sonos", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-sonos"))
    }

    func testReopeningControllersDoesNotBlock() {
        relaunch(extraArguments: ["-SonosSupport", "NO"])

        XCTAssertTrue(openPreferences())
        for _ in 0..<3 {
            XCTAssertTrue(selectGeneralTab())
            XCTAssertTrue(selectControllersTab())
        }

        XCTAssertTrue(app.windows["Preferences"].exists)
    }
}
