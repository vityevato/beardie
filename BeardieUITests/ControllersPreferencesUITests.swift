//
//  ControllersPreferencesUITests.swift
//  BeardieUITests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import XCTest

final class ControllersPreferencesUITests: BeardieUITestCase {

    // MARK: - Captures

    func testCaptureEmptyControllersPaneWithoutSonos() {
        let fixture = makeFixture(name: "empty", controllers: [])
        relaunch(extraArguments: fixtureArguments(fixture))

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        let list = controllersList(in: window)
        XCTAssertTrue(list.waitForExistence(timeout: TestTimeouts.element),
                      "The Controllers list did not appear")
        let empty = element("controllers.empty", in: window)
        XCTAssertTrue(empty.waitForExistence(timeout: TestTimeouts.element),
                      "The empty Controllers state did not appear")

        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertNotNil(saveScreenshot("controllers-pane-empty", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-empty"))
    }

    func testCaptureControllersPaneWithFixture() {
        let fixture = makeFixture(name: "sample", controllers: sampleControllers)
        relaunch(extraArguments: fixtureArguments(fixture))

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        XCTAssertTrue(
            controllersList(in: window).waitForExistence(timeout: TestTimeouts.element),
            "The Controllers list did not appear"
        )
        XCTAssertTrue(
            element("controllers.group.apps", in: window)
                .waitForExistence(timeout: TestTimeouts.element),
            "The Apps group did not appear"
        )
        XCTAssertTrue(
            element("controllers.group.web", in: window)
                .waitForExistence(timeout: TestTimeouts.element),
            "The Web Players group did not appear"
        )
        XCTAssertTrue(
            element("controllers.row.app:com.example.beardie.alpha", in: window).exists
        )
        XCTAssertTrue(
            element("controllers.row.web:music.youtube.com", in: window).exists
        )
        XCTAssertFalse(window.staticTexts["Native"].firstMatch.exists,
                       "The legacy native controller group should not be present")
        XCTAssertFalse(window.staticTexts["Web"].firstMatch.exists,
                       "The legacy web strategy group should not be present")
        XCTAssertFalse(window.staticTexts["Unsupported Web Strategies"].firstMatch.exists,
                       "The unsupported strategies section should not be present")

        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertNotNil(saveScreenshot("controllers-pane-fixture", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-fixture"))
    }

    func testFilterAndNoMatches() {
        let fixture = makeFixture(name: "filter", controllers: sampleControllers)
        relaunch(extraArguments: fixtureArguments(fixture))

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        let search = element("controllers.search", in: window)
        XCTAssertTrue(search.waitForExistence(timeout: TestTimeouts.element))
        search.click()
        search.typeText("youtube")

        XCTAssertFalse(
            element("controllers.row.app:com.example.beardie.alpha", in: window)
                .waitForExistence(timeout: TestTimeouts.quick),
            "The filter did not hide the app rows"
        )
        XCTAssertTrue(
            element("controllers.row.web:music.youtube.com", in: window)
                .waitForExistence(timeout: TestTimeouts.element),
            "The matching web row is missing"
        )
        XCTAssertFalse(
            element("controllers.group.apps", in: window).exists,
            "Empty groups must be hidden"
        )

        XCTAssertNotNil(saveScreenshot("controllers-pane-filter", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-filter"))

        let clearButton = search.buttons["cancel"].firstMatch
        if clearButton.waitForExistence(timeout: TestTimeouts.quick) {
            clearButton.click()
        } else {
            search.typeKey("a", modifierFlags: .command)
            search.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        search.click()
        search.typeText("no-such-controller")

        let empty = element("controllers.empty", in: window)
        XCTAssertTrue(empty.waitForExistence(timeout: TestTimeouts.element))
        let message = (empty.value as? String) ?? empty.label
        XCTAssertTrue(
            message.contains("No controllers match"),
            "Unexpected no-match message: \(message)"
        )
        XCTAssertNotNil(saveScreenshot("controllers-pane-no-matches", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-no-matches"))
    }

    func testCheckboxTogglesAndPersists() {
        let fixture = makeFixture(name: "toggle", controllers: sampleControllers)
        relaunch(extraArguments: fixtureArguments(fixture))

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        let identifier = "controllers.enabled.app:com.example.beardie.alpha"
        let checkbox = element(identifier, in: window)
        XCTAssertTrue(checkbox.waitForExistence(timeout: TestTimeouts.element))
        XCTAssertEqual(checkboxValue(checkbox), 1)

        checkbox.click()
        let disabledCheckbox = element(identifier, in: window)
        XCTAssertTrue(disabledCheckbox.waitForExistence(timeout: TestTimeouts.element))
        XCTAssertEqual(checkboxValue(disabledCheckbox), 0)

        // Relaunch with the same fixture: enabled is persisted immediately.
        relaunch(extraArguments: fixtureArguments(fixture))
        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let reloadedWindow = app.windows["Preferences"]
        let reloaded = element(identifier, in: reloadedWindow)
        XCTAssertTrue(reloaded.waitForExistence(timeout: TestTimeouts.element))
        XCTAssertEqual(checkboxValue(reloaded), 0)
    }

    func testForgetControllerWithConfirmation() {
        let fixture = makeFixture(name: "forget", controllers: sampleControllers)
        relaunch(extraArguments: fixtureArguments(fixture))

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        let row = element("controllers.row.app:com.example.beardie.alpha", in: window)
        XCTAssertTrue(row.waitForExistence(timeout: TestTimeouts.element))

        let delete = element("controllers.delete.app:com.example.beardie.alpha", in: window)
        XCTAssertTrue(delete.waitForExistence(timeout: TestTimeouts.element))
        delete.click()

        let alert = app.sheets.firstMatch
        if !alert.waitForExistence(timeout: TestTimeouts.quick) {
            XCTAssertTrue(app.dialogs.firstMatch.waitForExistence(timeout: TestTimeouts.quick),
                          "The forget confirmation did not appear")
        }
        let confirmation = alert.exists ? alert : app.dialogs.firstMatch
        XCTAssertNotNil(saveScreenshot("controllers-forget-alert", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-forget-alert"))

        let cancel = confirmation.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: TestTimeouts.element))
        cancel.click()
        XCTAssertTrue(row.exists, "Cancel must keep the controller row")

        XCTAssertTrue(delete.exists)
        delete.click()
        let secondConfirmation = app.sheets.firstMatch
        XCTAssertTrue(secondConfirmation.waitForExistence(timeout: TestTimeouts.element))
        let forget = secondConfirmation.buttons["Forget"].firstMatch
        XCTAssertTrue(forget.waitForExistence(timeout: TestTimeouts.element))
        forget.click()

        XCTAssertFalse(
            row.waitForExistence(timeout: TestTimeouts.quick),
            "The forgotten controller row is still visible"
        )
    }

    func testCaptureControllersPaneWithSonos() throws {
        let fixture = makeFixture(name: "sonos", controllers: [])
        relaunch(extraArguments: [
            "-SonosSupport", "YES",
            "-ControllersRegistryFixture", fixture
        ])

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        XCTAssertTrue(
            controllersList(in: window).waitForExistence(timeout: TestTimeouts.element),
            "The Controllers list did not appear"
        )

        let sonosGroup = element("controllers.group.sonos", in: window)
        guard sonosGroup.waitForExistence(timeout: 20) else {
            throw XCTSkip("Sonos is not discoverable; check Local Network permission and Sonos availability")
        }

        // Let the room rows settle after the first group notification.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(
            window.checkBoxes
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "controllers.enabled.sonos:"))
                .firstMatch.exists,
            "A Sonos room checkbox is missing"
        )
        XCTAssertFalse(
            window.buttons
                .matching(NSPredicate(format: "identifier BEGINSWITH %@", "controllers.delete.sonos:"))
                .firstMatch.exists,
            "Sonos rows must not have a trash button"
        )
        XCTAssertNotNil(saveScreenshot("controllers-pane-sonos", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-sonos"))
    }

    func testCaptureLiveControllersPane() throws {
        relaunch(extraArguments: ["-SonosSupport", "YES"])

        XCTAssertTrue(openPreferences())
        XCTAssertTrue(selectControllersTab())

        let window = app.windows["Preferences"]
        XCTAssertTrue(
            controllersList(in: window).waitForExistence(timeout: TestTimeouts.element),
            "The Controllers list did not appear"
        )

        let groups = window.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "controllers.group."))
        guard groups.firstMatch.waitForExistence(timeout: 20) else {
            throw XCTSkip("No live controllers are available; start a native, web or Sonos player")
        }

        Thread.sleep(forTimeInterval: 1)
        XCTAssertNotNil(saveScreenshot("controllers-pane-live", of: window))
        XCTAssertNotNil(saveAccessibilityHierarchy("controllers-pane-live"))
    }

    func testReopeningControllersDoesNotBlock() {
        let fixture = makeFixture(name: "reopen", controllers: sampleControllers)
        relaunch(extraArguments: fixtureArguments(fixture))

        XCTAssertTrue(openPreferences())
        for _ in 0..<3 {
            XCTAssertTrue(selectGeneralTab())
            XCTAssertTrue(selectControllersTab())
        }

        XCTAssertTrue(app.windows["Preferences"].exists)
    }

    // MARK: - Queries

    private func controllersList(in window: XCUIElement) -> XCUIElement {
        window.descendants(matching: .any)["controllers.table"].firstMatch
    }

    private func element(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        window.descendants(matching: .any)[identifier].firstMatch
    }

    private func checkboxValue(_ element: XCUIElement) -> Int {
        (element.value as? NSNumber)?.intValue ?? -1
    }

    // MARK: - Fixtures

    private struct FixtureController {
        let id: String
        let kind: String
        let displayName: String
        let detail: String
        let enabled: Bool
    }

    private var sampleControllers: [FixtureController] {
        [
            FixtureController(
                id: "app:com.example.beardie.alpha",
                kind: "app",
                displayName: "Alpha Player",
                detail: "com.example.beardie.alpha",
                enabled: true
            ),
            FixtureController(
                id: "app:com.example.beardie.zulu",
                kind: "app",
                displayName: "Zulu Player",
                detail: "com.example.beardie.zulu",
                enabled: false
            ),
            FixtureController(
                id: "web:example.com",
                kind: "web",
                displayName: "example.com",
                detail: "Example Song - Artist",
                enabled: true
            ),
            FixtureController(
                id: "web:music.youtube.com",
                kind: "web",
                displayName: "music.youtube.com",
                detail: "YT Music Song",
                enabled: true
            )
        ]
    }

    private func fixtureArguments(_ path: String) -> [String] {
        [
            "-SonosSupport", "NO",
            "-ControllersRegistryFixture", path
        ]
    }

    private func makeFixture(
        name: String,
        controllers: [FixtureController]
    ) -> String {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let directory = root.appendingPathComponent(".tmp/ui-fixtures", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let file = directory.appendingPathComponent("controllers-\(name).json")
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let payload: [String: Any] = [
            "version": 1,
            "controllers": controllers.map { controller in
                [
                    "id": controller.id,
                    "kind": controller.kind,
                    "displayName": controller.displayName,
                    "detail": controller.detail,
                    "enabled": controller.enabled,
                    "firstSeen": timestamp,
                    "lastSeen": timestamp
                ]
            }
        ]
        if let data = try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.prettyPrinted, .sortedKeys]
        ) {
            try? data.write(to: file, options: .atomic)
        } else {
            XCTFail("Could not write the Controllers fixture")
        }
        return file.path
    }
}
