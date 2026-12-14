//
//  BSStrategiesPreferencesViewController.swift
//  Beardie
//
//  Copyright © 2017 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Cocoa
import MASPreferences
import SwiftUI

/// Controllers preferences pane.
///
/// The view is SwiftUI hosted in the existing MASPreferences controller. The
/// persistent native/web list comes from `ControllerRegistry`; Sonos rooms are
/// read live from `SonosRoomsController`.
@objc(BSStrategiesPreferencesViewController)
final class ControllersPreferencesViewController: NSViewController, MASPreferencesViewController {

    @objc static let identifier = "StrategiesPreferencesViewController"

    private let store = ControllersStore()
    private let searchReference = ControllersSearchFieldReference()

    // MARK: - NSViewController

    override func loadView() {
        let rootView = ControllersPaneView(
            store: store,
            searchReference: searchReference
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: 540, height: 480)
        hostingView.autoresizingMask = [.width, .height]
        view = hostingView
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        store.refresh()
    }

    // MARK: - MASPreferencesViewController

    var viewIdentifier: String {
        Self.identifier
    }

    var toolbarItemImage: NSImage? {
        NSImage(named: NSImage.Name("NSAdvanced"))
    }

    var toolbarItemLabel: String? {
        BSLocalizedString("Controllers", "Toolbar item name for the Media Controllers preference pane")
    }

    func initialKeyView() -> NSView! {
        searchReference.field ?? view
    }
}
