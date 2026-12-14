//
//  ControllersStore.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import Combine
import Foundation

/// Presentation model for the Controllers pane. The registry owns persistent
/// native/web controllers; Sonos rooms stay live in `SonosRoomsController` and
/// are only sorted for display here.
final class ControllersStore: ObservableObject {

    enum GroupID: String {
        case apps
        case web
        case sonos
    }

    struct Row: Identifiable {
        enum Content {
            case record(ControllerRecord)
            case sonos(SonosRoom)
        }

        let id: String
        let content: Content

        var record: ControllerRecord? {
            if case .record(let record) = content {
                return record
            }
            return nil
        }

        var kind: GroupID {
            if case .record(let record) = content {
                return record.kind == .app ? .apps : .web
            }
            return .sonos
        }

        var displayName: String {
            switch content {
            case .record(let record):
                return record.displayName
            case .sonos(let room):
                return room.displayName
            }
        }

        var detail: String? {
            switch content {
            case .record(let record):
                return record.detail
            case .sonos:
                return nil
            }
        }

        var enabled: Bool {
            switch content {
            case .record(let record):
                return record.enabled
            case .sonos(let room):
                return room.enabled
            }
        }

        var canForget: Bool {
            record != nil
        }

        var initial: String {
            let letter = displayName.first.map(String.init) ?? "?"
            return letter.uppercased()
        }

        var applicationIcon: NSImage? {
            guard let bundleIdentifier = record?.appBundleIdentifier else {
                return nil
            }
            return NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleIdentifier)
                .first?.icon
        }
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let rows: [Row]
    }

    @Published private(set) var sections: [Section] = []
    @Published var filterText = "" {
        didSet {
            rebuild()
        }
    }
    @Published var pendingForget: ControllerRecord?

    private let registry: ControllerRegistry
    private let sonosRoomsProvider: () -> [SonosRoom]
    private let refreshSonos: () -> Void
    private var observers: [NSObjectProtocol] = []

    init(
        registry: ControllerRegistry = .shared,
        sonosRooms: @escaping () -> [SonosRoom] = {
            SonosRoomsController.singleton.rooms
        },
        refreshSonos: @escaping () -> Void = {
            SonosRoomsController.singleton.refresh()
        }
    ) {
        self.registry = registry
        self.sonosRoomsProvider = sonosRooms
        self.refreshSonos = refreshSonos

        observers.append(
            NotificationCenter.default.addObserver(
                forName: ControllerRegistry.didChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.rebuild()
            }
        )
        observers.append(
            NotificationCenter.default.addObserver(
                forName: SonosRoomsController.SonosRoomsChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.rebuild()
            }
        )
        rebuild()
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var isFiltering: Bool {
        !filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Refreshes live Sonos discovery and schedules native/web discovery. The
    /// pane is then rebuilt from the registry and Sonos notifications.
    func refresh() {
        refreshSonos()
        registry.refreshDiscovery()
        rebuild()
    }

    func setEnabled(_ enabled: Bool, for row: Row) {
        switch row.content {
        case .record(let record):
            registry.setEnabled(enabled, for: record.id)
        case .sonos(let room):
            room.enabled = enabled
            rebuild()
        }
    }

    func requestForget(_ record: ControllerRecord) {
        pendingForget = record
    }

    func confirmForget() {
        guard let record = pendingForget else {
            return
        }
        pendingForget = nil
        registry.forget(id: record.id)
    }

    func cancelForget() {
        pendingForget = nil
    }

    // MARK: - Sections

    private func rebuild() {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        var updated: [Section] = []

        let apps = filteredRecords(kind: .app, query: query)
        if !apps.isEmpty {
            updated.append(
                Section(
                    id: GroupID.apps.rawValue,
                    title: "APPS",
                    rows: apps.map { row(for: $0) }
                )
            )
        }

        let web = filteredRecords(kind: .web, query: query)
        if !web.isEmpty {
            updated.append(
                Section(
                    id: GroupID.web.rawValue,
                    title: "WEB PLAYERS",
                    rows: web.map { row(for: $0) }
                )
            )
        }

        let rooms = filteredRooms(query: query)
        if !rooms.isEmpty {
            updated.append(
                Section(
                    id: GroupID.sonos.rawValue,
                    title: "SONOS",
                    rows: rooms.map { row(for: $0) }
                )
            )
        }

        sections = updated
    }

    private func filteredRecords(kind: ControllerRecord.Kind, query: String) -> [ControllerRecord] {
        registry.records.filter { record in
            guard record.kind == kind else {
                return false
            }
            guard !query.isEmpty else {
                return true
            }
            return ControllerRegistry.matches(record, query: query)
        }
    }

    private func filteredRooms(query: String) -> [SonosRoom] {
        let rooms = sonosRoomsProvider().filter { room in
            guard !query.isEmpty else {
                return true
            }
            return room.displayName.localizedStandardContains(query)
        }
        return rooms.sorted {
            let comparison = $0.displayName.localizedStandardCompare($1.displayName)
            if comparison == .orderedSame {
                return $0.displayName < $1.displayName
            }
            return comparison == .orderedAscending
        }
    }

    private func row(for record: ControllerRecord) -> Row {
        Row(id: record.id, content: .record(record))
    }

    private func row(for room: SonosRoom) -> Row {
        Row(id: "sonos:\(room.displayName)", content: .sonos(room))
    }
}
