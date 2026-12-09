//
//  GeneralPreferencesUITests.swift
//  BeardieUITests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import XCTest

final class GeneralPreferencesUITests: BeardieUITestCase {

    override var launchArguments: [String] {
        UITestLaunchArguments.base + ["-SonosSupport", "NO"]
    }

    func testCaptureGeneralPane() {
        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectGeneralTab())

        let window = app.windows["Preferences"]
        let getExtensions = window.buttons["general.getExtensions"].firstMatch
        XCTAssertTrue(getExtensions.waitForExistence(timeout: TestTimeouts.element),
                      "The Get Extensions button did not appear")
        XCTAssertFalse(window.checkBoxes["Enable Browser Extensions"].exists,
                       "The legacy browser extension toggle should not be present")
        XCTAssertFalse(window.staticTexts["Check for Compatibility Updates at Launch"].exists,
                       "The legacy compatibility update toggle should not be present")

        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertNotNil(saveScreenshot("general-pane", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("general-pane"))
    }
}
