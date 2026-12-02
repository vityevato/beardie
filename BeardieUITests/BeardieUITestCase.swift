//
//  BeardieUITestCase.swift
//  BeardieUITests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import XCTest

enum UITestLaunchArguments {
    /// Network-neutral. Tests that do not want Sonos append
    /// `-SonosSupport NO`; Controllers capture tests opt in explicitly.
    static let base: [String] = [
        "-AppleLanguages", "(en)",
        "-AppleLocale", "en_US",
        "-BeardedSpiceFirstRun", "NO",
        "-BeardieBrowserExtensionsFirstRun", "NO",
        "-SUEnableAutomaticChecks", "NO",
        "-SUHasLaunchedBefore", "YES",
        "-BSHideStatusItem", "NO",
        "-BeardedSpiceLaunchAtLogin", "NO",
    ]
}

enum TestTimeouts {
    static let applicationStart: TimeInterval = 30
    static let element: TimeInterval = 5
    static let quick: TimeInterval = 1.5
}

/// Base class for Beardie UI tests.
///
/// Beardie is an accessory application (`LSUIElement`), so Preferences are
/// opened through the status bar item, not through the main menu.
class BeardieUITestCase: XCTestCase {

    private(set) var app: XCUIApplication!
    private var didSaveFailureDiagnostics = false

    /// Launch arguments used by `setUpWithError`. Subclasses override this to
    /// opt into network-dependent state such as Sonos.
    var launchArguments: [String] {
        UITestLaunchArguments.base
    }

    var defaultScreenshotElement: XCUIElement? {
        app.windows["Preferences"]
    }

    override func setUpWithError() throws {
        try super.setUpWithError()

        continueAfterFailure = false

        let app = XCUIApplication()
        app.launchArguments = launchArguments
        app.launch()
        self.app = app
    }

    override func tearDownWithError() throws {
        app?.terminate()
        app = nil

        try super.tearDownWithError()
    }

    /// Relaunches the app with additional launch arguments. Used by tests that
    /// need a deterministic keyboard-navigation mode or an explicit Sonos mode.
    func relaunch(extraArguments: [String]) {
        app?.terminate()

        let app = XCUIApplication()
        app.launchArguments = launchArguments + extraArguments
        app.launch()
        self.app = app
    }

    override func record(_ issue: XCTIssue) {
        if issue.type == .assertionFailure, !didSaveFailureDiagnostics, app != nil {
            didSaveFailureDiagnostics = true
            saveFailureDiagnostics()
        }

        super.record(issue)
    }

    private func saveFailureDiagnostics() {
        let name = "failure-\(safeFileName(self.name))"
        saveScreenshot(name, fullScreen: true)
        _ = saveAccessibilityHierarchy(name)
    }

    private var screenshotDirectory: URL {
        if let path = ProcessInfo.processInfo.environment["UI_SCREENSHOT_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }

        return FileManager.default.temporaryDirectory
            .appendingPathComponent("BeardieUITests/latest", isDirectory: true)
    }

    // MARK: - Preferences

    @discardableResult
    func openPreferences() -> Bool {
        let statusItem = app.statusItems.firstMatch
        guard statusItem.waitForExistence(timeout: TestTimeouts.applicationStart) else {
            XCTFail("The Beardie status bar item did not appear")
            return false
        }

        statusItem.click()

        let preferencesItem = app.menuItems
            .matching(NSPredicate(format: "identifier == %@ OR title BEGINSWITH %@",
                                  "menu.preferences", "Preferences"))
            .firstMatch
        guard preferencesItem.waitForExistence(timeout: TestTimeouts.element) else {
            XCTFail("The Preferences menu item did not appear")
            return false
        }

        preferencesItem.click()

        let window = app.windows["Preferences"]
        guard window.waitForExistence(timeout: TestTimeouts.element) else {
            XCTFail("The Preferences window did not appear")
            return false
        }

        return true
    }

    @discardableResult
    func selectPreferencesTab(_ title: String) -> Bool {
        let window = app.windows["Preferences"]

        let candidates = [
            window.toolbars.buttons[title],
            app.toolbars.buttons[title],
            window.buttons[title],
        ]

        for candidate in candidates where candidate.waitForExistence(timeout: TestTimeouts.quick) {
            candidate.click()
            return true
        }

        XCTFail("The \(title) toolbar item did not appear")
        return false
    }

    @discardableResult
    func selectShortcutsTab() -> Bool {
        selectPreferencesTab("Shortcuts")
    }

    @discardableResult
    func selectControllersTab() -> Bool {
        selectPreferencesTab("Controllers")
    }

    @discardableResult
    func selectGeneralTab() -> Bool {
        selectPreferencesTab("General")
    }

    // MARK: - Screenshots

    @discardableResult
    func saveScreenshot(_ name: String,
                        of element: XCUIElement? = nil,
                        fullScreen: Bool = false) -> URL? {
        let screenshot = fullScreen
            ? XCUIScreen.main.screenshot()
            : (element ?? defaultScreenshotElement)?.screenshot() ?? XCUIScreen.main.screenshot()

        let directory = screenshotDirectory
        let fileURL = directory.appendingPathComponent("\(safeFileName(name)).png")

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try screenshot.pngRepresentation.write(to: fileURL)
            print("Screenshot saved: \(fileURL.path)")
            return fileURL
        } catch {
            XCTFail("Could not save screenshot '\(name)': \(error)")
            return nil
        }
    }

    /// Saves the current accessibility hierarchy for visual inspection. This is
    /// useful even for passing capture tests: it lists labels, identifiers and
    /// row structure that may be hard to read from a screenshot alone.
    @discardableResult
    func saveAccessibilityHierarchy(_ name: String) -> URL? {
        let directory = screenshotDirectory
        let fileURL = directory.appendingPathComponent("\(safeFileName(name))-ax.txt")

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try app.debugDescription.write(to: fileURL, atomically: true, encoding: .utf8)
            print("Accessibility hierarchy saved: \(fileURL.path)")
            return fileURL
        } catch {
            XCTFail("Could not save accessibility hierarchy '\(name)': \(error)")
            return nil
        }
    }

    func safeFileName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics
        let characters = value.unicodeScalars.map {
            allowed.contains($0) ? Character(String($0)) : "-"
        }
        return String(characters)
            .replacingOccurrences(of: "-+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
