//
//  BSStrategiesPreferencesViewController.swift
//  Beardie
//
//  Copyright © 2017 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Cocoa
import MASPreferences

/// Controllers preferences pane.
///
/// Since Stage 6 the pane lists only Sonos rooms. Browser and native players
/// are discovered from the Now Playing bridge and MediaRemote, so they do not
/// need enable/disable rows here.
@objc(BSStrategiesPreferencesViewController)
final class ControllersPreferencesViewController: NSViewController, MASPreferencesViewController, NSTableViewDataSource, NSTableViewDelegate {

    @objc static let identifier = "StrategiesPreferencesViewController"

    @IBOutlet weak var strategiesView: NSTableView!
    @IBOutlet weak var firstResponderView: NSView!

    private enum Row {
        case group(String)
        case room(SonosRoom)
    }

    private var rows: [Row] = []

    // MARK: - NSViewController

    override func viewDidLoad() {
        super.viewDidLoad()

        strategiesView.setAccessibilityIdentifier("controllers.table")
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(sonosRoomsChanged),
            name: SonosRoomsController.SonosRoomsChanged,
            object: nil
        )
        reloadRows()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // Refresh once per opening, not on every table reload: a reset inside
        // reloadRows() created a notification feedback loop.
        SonosRoomsController.singleton.refresh()
        reloadRows()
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
        firstResponderView
    }

    // MARK: - Actions

    @objc private func toggleRoom(_ sender: NSButton) {
        let index = strategiesView.row(for: sender)
        guard index >= 0, index < rows.count,
              case .room(let room) = rows[index] else {
            return
        }
        room.enabled = sender.state == .on
    }

    @objc private func sonosRoomsChanged() {
        reloadRows()
    }

    // MARK: - Data

    private func reloadRows() {
        var updated: [Row] = []
        let rooms = SonosRoomsController.singleton.rooms
        if !rooms.isEmpty {
            updated.append(.group(BSLocalizedString("Sonos", "General preferences - controllers table")))
            updated.append(contentsOf: rooms.map { .room($0) })
        }
        rows = updated
        strategiesView.reloadData()
    }

    private func isGroupRow(_ row: Int) -> Bool {
        guard row >= 0, row < rows.count else {
            return false
        }
        if case .group = rows[row] {
            return true
        }
        return false
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    // MARK: - NSTableViewDelegate

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        isGroupRow(row)
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        !isGroupRow(row)
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        isGroupRow(row) ? 18.0 : 25.0
    }

    func tableView(_ tableView: NSTableView,
                   viewFor tableColumn: NSTableColumn?,
                   row: Int) -> NSView? {
        guard row >= 0, row < rows.count else {
            return nil
        }

        switch rows[row] {
        case .group(let name):
            return groupView(in: tableView, name: name)
        case .room(let room):
            switch tableColumn?.identifier.rawValue {
            case "check":
                return checkView(in: tableView, room: room)
            case "name":
                return nameView(in: tableView, room: room)
            default:
                return nil
            }
        }
    }

    // MARK: - Views

    private func groupView(in tableView: NSTableView, name: String) -> NSView {
        let identifier = NSUserInterfaceItemIdentifier("GroupView")
        let result: NSTextField
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField {
            result = reused
        } else {
            result = NSTextField(labelWithString: "")
            result.identifier = identifier
            result.alignment = .center
            result.isSelectable = false
            result.isEditable = false
            result.isBordered = false
            result.isBezeled = false
            result.refusesFirstResponder = true
            result.backgroundColor = NSColor(calibratedWhite: 1, alpha: 0.4)
            result.textColor = .headerColor
            result.font = NSFont.boldSystemFont(ofSize: 12)
        }
        result.stringValue = name
        result.setAccessibilityIdentifier("controllers.group")
        result.setAccessibilityLabel(name)
        return result
    }

    private func checkView(in tableView: NSTableView, room: SonosRoom) -> NSView {
        let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleRoom(_:)))
        button.setAccessibilityIdentifier("controllers.enabled")
        button.setAccessibilityLabel(room.displayName)
        button.state = room.enabled ? .on : .off
        return button
    }

    private func nameView(in tableView: NSTableView, room: SonosRoom) -> NSView {
        let label = NSTextField(labelWithString: room.displayName)
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityIdentifier("controllers.name")
        label.setAccessibilityLabel(room.displayName)
        return label
    }
}
