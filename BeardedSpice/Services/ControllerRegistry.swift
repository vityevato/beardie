//
//  ControllerRegistry.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import CocoaLumberjackSwift
import Foundation

/// One persistent controller row. Only native applications and web players are
/// stored; Sonos rooms stay live in `SonosRoomsController`.
struct ControllerRecord: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case app
        case web
    }

    let id: String
    let kind: Kind
    var displayName: String
    var detail: String?
    var enabled: Bool
    let firstSeen: Date
    var lastSeen: Date

    /// Bundle identifier for an `app:` record.
    var appBundleIdentifier: String? {
        guard kind == .app, id.hasPrefix(ControllerIdentity.appPrefix) else {
            return nil
        }
        return String(id.dropFirst(ControllerIdentity.appPrefix.count))
    }

    /// Normalized host for a `web:` record.
    var webHost: String? {
        guard kind == .web, id.hasPrefix(ControllerIdentity.webPrefix) else {
            return nil
        }
        return String(id.dropFirst(ControllerIdentity.webPrefix.count))
    }
}

/// Identity rules shared by discovery, exclusions and the Controllers pane.
enum ControllerIdentity {
    static let appPrefix = "app:"
    static let webPrefix = "web:"

    static func appID(bundleIdentifier: String) -> String {
        appPrefix + bundleIdentifier
    }

    static func webID(host: String) -> String {
        webPrefix + host
    }

    /// Normalizes a browser tab URL to the row identity:
    ///
    /// - lower-case host;
    /// - no leading `www.`;
    /// - Unicode host (IDN), not punycode;
    /// - a non-standard port is kept, for example `localhost:5173`;
    /// - `music.youtube.com` and `youtube.com` remain different hosts.
    static func normalizedWebHost(from urlString: String?) -> String? {
        guard let urlString = urlString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !urlString.isEmpty,
              let components = URLComponents(string: urlString),
              var host = components.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }

        if host.hasPrefix("www.") {
            host.removeFirst("www.".count)
        }
        guard !host.isEmpty else {
            return nil
        }

        if let port = components.port {
            let scheme = components.scheme?.lowercased()
            let defaultPort = scheme == "http" ? 80 : (scheme == "https" ? 443 : nil)
            if port != defaultPort {
                host += ":\(port)"
            }
        }
        return host
    }

    static func trimmedText(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Persistent list of controllers discovered from MediaRemote and the browser
/// bridge. The registry is the single source for exclusions used by player
/// selection, the status menu, pause-all and the Controllers pane.
@objc(ControllerRegistry)
final class ControllerRegistry: NSObject {

    /// Posted on the main queue when a visible controller property changes.
    /// `lastSeen`-only updates intentionally do not post to avoid discovery
    /// feedback loops.
    @objc static let didChangeNotification = Notification.Name("ControllerRegistryDidChange")

    @objc static let shared: ControllerRegistry = {
        let defaults = UserDefaults.standard
        let fixturePath = defaults.string(forKey: "ControllersRegistryFixture")
        let configuredDiscovery = defaults.object(forKey: "ControllersDiscoveryEnabled") as? Bool
        let fileURL = fixturePath.map { URL(fileURLWithPath: $0) }
        let discoveryEnabled = configuredDiscovery ?? (fileURL == nil)
        return ControllerRegistry(
            fileURL: fileURL,
            discoveryEnabled: discoveryEnabled,
            notificationCenter: .default
        )
    }()

    private struct RegistryFile: Codable {
        let version: Int
        let controllers: [ControllerRecord]
    }

    private static let fileVersion = 1

    private let lock = NSLock()
    private let fileURL: URL?
    private let discoveryEnabled: Bool
    private let notificationCenter: NotificationCenter
    private let persistenceQueue = DispatchQueue(
        label: "com.calm-apps.mac.beardie.controller-registry"
    )
    private let discoveryQueue = DispatchQueue(
        label: "com.calm-apps.mac.beardie.controller-discovery"
    )
    private var recordsByID: [String: ControllerRecord] = [:]
    private var observers: [NSObjectProtocol] = []

    init(
        fileURL: URL?,
        discoveryEnabled: Bool,
        notificationCenter: NotificationCenter = .default
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        self.discoveryEnabled = discoveryEnabled
        self.notificationCenter = notificationCenter
        super.init()
        load()
        if discoveryEnabled {
            observeDiscoverySources()
        }
    }

    deinit {
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
    }

    // MARK: - Query

    /// Records sorted with `localizedStandardCompare` and the record id as the
    /// tie-breaker. New records are inserted into this order, never on top.
    var records: [ControllerRecord] {
        lock.lock()
        let values = Array(recordsByID.values)
        lock.unlock()
        return Self.sorted(values)
    }

    var disabledAppBundleIDs: Set<String> {
        Set(
            records.compactMap { record in
                guard record.kind == .app, !record.enabled else {
                    return nil
                }
                return record.appBundleIdentifier?.lowercased()
            }
        )
    }

    var disabledWebHosts: Set<String> {
        Set(
            records.compactMap { record in
                guard record.kind == .web, !record.enabled else {
                    return nil
                }
                return record.webHost
            }
        )
    }

    /// Case- and diacritic-insensitive filter over the name and the detail.
    func records(matching filter: String) -> [ControllerRecord] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return records
        }
        return records.filter { Self.matches($0, query: query) }
    }

    static func matches(_ record: ControllerRecord, query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return true
        }
        if record.displayName.localizedStandardContains(query) {
            return true
        }
        return record.detail?.localizedStandardContains(query) ?? false
    }

    // MARK: - Mutations

    func setEnabled(_ enabled: Bool, for id: String) {
        lock.lock()
        guard var record = recordsByID[id], record.enabled != enabled else {
            lock.unlock()
            return
        }
        record.enabled = enabled
        recordsByID[id] = record
        let snapshot = Array(recordsByID.values)
        lock.unlock()

        save(records: snapshot)
        postDidChange()
    }

    func forget(id: String) {
        lock.lock()
        guard recordsByID.removeValue(forKey: id) != nil else {
            lock.unlock()
            return
        }
        let snapshot = Array(recordsByID.values)
        lock.unlock()

        save(records: snapshot)
        postDidChange()
    }

    /// The explicit test/integration entry point. App code normally calls
    /// `refreshDiscovery()`, which reads the same live sources.
    func update(
        nativeClients: [NowPlayingClient],
        bridgeInstances: [BrowserBridgeInstance],
        isRunningRegularApplication: (String) -> Bool = NowPlayingNativeTabs.liveIsRunningRegularApplication,
        now: Date = Date()
    ) {
        let discoverable = NowPlayingNativeTabs.discoveryClients(
            from: nativeClients,
            bridgeInstances: bridgeInstances,
            isRunningRegularApplication: isRunningRegularApplication
        )

        lock.lock()
        var contentChanged = false
        for client in discoverable {
            guard let bundleIdentifier = client.effectiveBundleIdentifier,
                  !bundleIdentifier.isEmpty
            else {
                continue
            }
            let bundle = bundleIdentifier.lowercased()
            let application = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleIdentifier)
                .first
            let name = ControllerIdentity.trimmedText(application?.localizedName)
                ?? ControllerIdentity.trimmedText(client.displayName)
                ?? bundleIdentifier
            contentChanged = upsertLocked(
                id: ControllerIdentity.appID(bundleIdentifier: bundle),
                kind: .app,
                displayName: name,
                detail: bundleIdentifier,
                now: now
            ) || contentChanged
        }

        for instance in bridgeInstances {
            for tab in instance.tabs where tab.mediaTitle != nil {
                guard let host = ControllerIdentity.normalizedWebHost(from: tab.url) else {
                    DDLogDebug(
                        "ControllerRegistry: web tab \(instance.instanceId)#\(tab.tabId) "
                            + "has no host; not adding a controller"
                    )
                    continue
                }
                let pageTitle = ControllerIdentity.trimmedText(tab.title)
                let detail = pageTitle
                    ?? BSLocalizedString("Web player", "Controllers pane web player fallback subtitle")
                contentChanged = upsertLocked(
                    id: ControllerIdentity.webID(host: host),
                    kind: .web,
                    displayName: host,
                    detail: detail,
                    now: now
                ) || contentChanged
            }
        }
        let snapshot = Array(recordsByID.values)
        lock.unlock()

        // Persist inserts and visible name/subtitle changes. `lastSeen`-only
        // updates are kept in memory and written by the next visible change or
        // by `flush()` on termination, so menu refreshes do not rewrite the
        // registry file.
        if contentChanged {
            save(records: snapshot)
            postDidChange()
        }
    }

    /// Rebuilds the registry from the current MediaRemote snapshot and browser
    /// bridge state on a background queue. Discovery intentionally runs before
    /// the exclusion filters so a disabled controller keeps updating `lastSeen`
    /// and its name/detail.
    @objc func refreshDiscovery() {
        guard discoveryEnabled else {
            return
        }
        discoveryQueue.async { [weak self] in
            guard let self else {
                return
            }
            let instances = BrowserBridgeService.shared.activeInstances
            let snapshot = NowPlayingCoordinator.isEnabled
                ? NowPlayingCoordinator.snapshotSync()
                : nil
            self.update(
                nativeClients: snapshot?.clients ?? [],
                bridgeInstances: instances
            )
        }
    }

    /// Writes pending state synchronously before termination.
    @objc func flush() {
        lock.lock()
        let snapshot = Array(recordsByID.values)
        lock.unlock()
        guard let fileURL else {
            return
        }
        persistenceQueue.sync {
            write(records: snapshot, to: fileURL)
        }
    }

    // MARK: - Persistence

    static func defaultFileURL() -> URL? {
        let base: URL?
        if let groupURL = BSSharedResources.sharedResuorcesURL {
            base = groupURL
        } else {
            base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first?.appendingPathComponent(BS_BUNDLE_ID, isDirectory: true)
        }
        return base?
            .appendingPathComponent("Controllers", isDirectory: true)
            .appendingPathComponent("registry.json")
    }

    private func load() {
        guard let fileURL else {
            DDLogDebug("ControllerRegistry: no registry file location; starting empty")
            return
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            DDLogDebug("ControllerRegistry: no registry file at \(fileURL.path); starting empty")
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let payload = try decoder.decode(RegistryFile.self, from: data)
            guard payload.version == Self.fileVersion else {
                DDLogDebug(
                    "ControllerRegistry: unsupported registry version "
                        + "\(payload.version); starting empty"
                )
                return
            }
            var loaded: [String: ControllerRecord] = [:]
            for record in payload.controllers {
                loaded[record.id] = record
            }
            lock.lock()
            recordsByID = loaded
            lock.unlock()
        } catch {
            DDLogDebug(
                "ControllerRegistry: cannot read \(fileURL.path): "
                    + "\(error.localizedDescription); starting empty"
            )
        }
    }

    private func save(records: [ControllerRecord]) {
        guard let fileURL else {
            return
        }
        persistenceQueue.async {
            self.write(records: records, to: fileURL)
        }
    }

    private func write(records: [ControllerRecord], to fileURL: URL) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let payload = RegistryFile(
                version: Self.fileVersion,
                controllers: records.sorted(by: Self.sort)
            )
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            DDLogError(
                "ControllerRegistry: cannot write \(fileURL.path): "
                    + "\(error.localizedDescription)"
            )
        }
    }

    // MARK: - Discovery sources

    private func observeDiscoverySources() {
        let center = notificationCenter
        observers.append(
            center.addObserver(
                forName: BrowserBridgeService.didChangeStateNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.refreshDiscovery()
            }
        )
        observers.append(
            center.addObserver(
                forName: NowPlayingCoordinator.didUpdateSnapshotNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.refreshDiscovery()
            }
        )
    }

    // MARK: - Private

    /// Returns `true` when a visible field changed. A `lastSeen` update alone
    /// does not notify observers.
    private func upsertLocked(
        id: String,
        kind: ControllerRecord.Kind,
        displayName: String,
        detail: String?,
        now: Date
    ) -> Bool {
        if var existing = recordsByID[id] {
            // `enabled` is user-owned and is never changed by discovery.
            let contentChanged = existing.displayName != displayName
                || existing.detail != detail
                || existing.kind != kind
            existing.displayName = displayName
            existing.detail = detail
            existing.lastSeen = now
            recordsByID[id] = existing
            return contentChanged
        }

        recordsByID[id] = ControllerRecord(
            id: id,
            kind: kind,
            displayName: displayName,
            detail: detail,
            enabled: true,
            firstSeen: now,
            lastSeen: now
        )
        return true
    }

    private func postDidChange() {
        let center = notificationCenter
        let name = Self.didChangeNotification
        let registry = self
        if Thread.isMainThread {
            center.post(name: name, object: registry)
        } else {
            DispatchQueue.main.async {
                center.post(name: name, object: registry)
            }
        }
    }

    private static func sorted(_ records: [ControllerRecord]) -> [ControllerRecord] {
        records.sorted(by: sort)
    }

    private static func sort(_ lhs: ControllerRecord, _ rhs: ControllerRecord) -> Bool {
        let comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
        if comparison == .orderedSame {
            return lhs.id < rhs.id
        }
        return comparison == .orderedAscending
    }
}

/// Exclusion checks for the currently selected player. Re-election deliberately
/// clears the property instead of calling `updateActiveTab`, so an excluded
/// player is never paused.
@objc(ControllerExclusion)
final class ControllerExclusion: NSObject {

    static func isExcluded(tab: TabAdapter, registry: ControllerRegistry) -> Bool {
        if let native = tab as? NowPlayingNativeTabAdapter {
            guard let bundle = native.currentClient.effectiveBundleIdentifier else {
                return false
            }
            return registry.disabledAppBundleIDs.contains(bundle.lowercased())
        }

        if let bridge = tab as? BrowserBridgeTabAdapter {
            guard let host = ControllerIdentity.normalizedWebHost(
                from: bridge.bridgeTabSnapshot.url
            ) else {
                return false
            }
            return registry.disabledWebHosts.contains(host)
        }

        // Compatibility fallback for test adapters and any future adapter that
        // uses the bundle identifier as its key. Sonos keys are room UUIDs and
        // are never present in the registry.
        if let key = tab.key(), !key.isEmpty {
            return registry.disabledAppBundleIDs.contains(key.lowercased())
        }
        return false
    }

    /// Clears an excluded active player without pausing it. The caller runs a
    /// normal re-election afterwards; `BSActiveTab.updateActiveTab` only pauses
    /// the previous tab when it is still set.
    @objc(dropExcludedActiveTabIn:registry:)
    @discardableResult
    static func dropExcludedActiveTab(
        in selection: BSActiveTab,
        registry: ControllerRegistry
    ) -> Bool {
        guard let tab = selection.activeTab,
              isExcluded(tab: tab, registry: registry)
        else {
            return false
        }
        selection.activeTab = nil
        return true
    }
}
