//
//  BSBrowserExtensionsController.swift
//  Beardie
//
//  Copyright © 2017 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Cocoa

/// Opens the browser-extension install sheet.
///
/// The legacy web-strategy WebSocket lifecycle was removed in Stage 6. The
/// current browser bridge is owned by `BrowserBridgeService`, and this class
/// only hosts the user-facing extension installation window.
@objc(BSBrowserExtensionsController)
final class BrowserExtensionsController: NSObject {

    private static let sharedInstance = BrowserExtensionsController()

    @objc class func singleton() -> BrowserExtensionsController {
        sharedInstance
    }

    @objc func openGetExtensions() {
        guard let app = NSApp.delegate as? AppDelegate else {
            return
        }
        app.openPreferences(self)

        DispatchQueue.main.async {
            guard let parentWindow = app.preferencesWindowController.window else {
                return
            }
            let dialog = GetExtensions(windowNibName: "GetExtensions")
            dialog.beginSheetForWindow(parentWindow)
        }
    }
}
