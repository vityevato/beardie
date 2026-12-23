//
//  BrowserBridgeTabAdapter.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import CocoaLumberjackSwift
import Foundation

/// Where a merged browser metadata field came from.
enum BrowserMetadataOrigin: String {
    case system
    case page
    case mixed
    case none
}

/// Metadata for one browser player after applying System First precedence.
///
/// The System First rule applies to any bridge tab with a confidently matched
/// MediaRemote client, regardless of playback state. System title, artist and
/// album win per field; page values fill missing fields. System progress wins
/// when both elapsed time and duration are usable. System artwork wins when a
/// local file URL is available for the matched client; page artwork is the
/// fallback.
struct BrowserTabMetadata: Equatable {
    let title: String?
    let artist: String?
    let album: String?
    let position: Double?
    let duration: Double?
    let artworkURLs: [String]
    /// Origin of the merged title/artist/album fields.
    let source: BrowserMetadataOrigin
    let progressSource: BrowserMetadataOrigin
    let artworkSource: BrowserMetadataOrigin
}

/// A bridge tab exposed as a regular `TabAdapter`, so the existing player
/// selection (`autoSelectTabWithForceFocused:` / `BSActiveTab`) can choose it
/// exactly like a native app, Sonos room or legacy web tab.
///
/// Application activation and hiding are delegated to `TabAdapter` through
/// `runningSBApplication`, the same path used by native applications, Sonos
/// and the legacy web adapters. The adapter only owns the browser-specific
/// tab/window switching.
///
/// The adapter is a player handle: `toggleTab` raises the tab and a second
/// invocation restores the previously active tab. Playing or paused state is
/// not a condition for Raise/Hide; it only contributes to player selection
/// through `isPlaying`.
@objc(BrowserBridgeTabAdapter)
final class BrowserBridgeTabAdapter: TabAdapter {

    private struct Snapshot {
        let instance: BrowserBridgeInstance
        let instanceId: String
        let browserBundleIdentifier: String
        let browserDisplayName: String
        let processIdentifier: Int32?
        let tab: BrowserBridgeTab
        let systemClient: NowPlayingClient?
        let systemArtworkURL: URL?
    }

    private static let stateLock = NSLock()
    private static var raisedKeys = Set<String>()
    private static var pendingKeys = Set<String>()

    private let snapshotLock = NSLock()
    private var snapshot: Snapshot

    init(
        instance: BrowserBridgeInstance,
        tab: BrowserBridgeTab,
        systemClient: NowPlayingClient? = nil,
        systemArtworkURL: URL? = nil
    ) {
        self.snapshot = Self.makeSnapshot(
            instance: instance,
            tab: tab,
            systemClient: systemClient,
            systemArtworkURL: systemArtworkURL
        )
        super.init()
    }

    func update(
        instance: BrowserBridgeInstance,
        tab: BrowserBridgeTab,
        systemClient: NowPlayingClient? = nil,
        systemArtworkURL: URL? = nil
    ) {
        snapshotLock.lock()
        snapshot = Self.makeSnapshot(
            instance: instance,
            tab: tab,
            systemClient: systemClient,
            systemArtworkURL: systemArtworkURL
        )
        snapshotLock.unlock()
    }

    // MARK: - TabAdapter overrides

    override func title() -> String! {
        withSnapshot {
            Self.mergedMetadata(
                tab: $0.tab,
                systemClient: $0.systemClient,
                systemArtworkURL: $0.systemArtworkURL
            ).title ?? ""
        }
    }

    override func url() -> String! {
        withSnapshot { $0.tab.url }
    }

    override func key() -> String! {
        withSnapshot { "\($0.instanceId)#\($0.tab.tabId)" }
    }

    override func autoSelectable() -> Bool {
        true
    }

    /// The common application-level adapter. `TabAdapter` uses it for
    /// activation with `holdCurrentFrontmost`, the KVO wait on
    /// `NSRunningApplication.isActive`, and `repairFrontmost` on Hide.
    override var application: runningSBApplication! {
        let bundleIdentifier = withSnapshot { $0.browserBundleIdentifier }
        guard !bundleIdentifier.isEmpty else {
            return nil
        }
        return runningSBApplication.sharedApplication(forBundleIdentifier: bundleIdentifier)
    }

    override func isPlaying() -> Bool {
        withSnapshot { $0.tab.playbackState?.lowercased() == "playing" }
    }

    override func frontmost() -> Bool {
        // `tab.active` is true for the active tab of every window, so it
        // cannot distinguish two browser windows with a media tab each.
        // Selection runs on the working queue; query the extension for the
        // tab that is active in the last focused window.
        let current = withSnapshot { $0 }
        return liveFrontmost(current)
    }

    override func isActivated() -> Bool {
        let current = withSnapshot { $0 }
        let key = Self.key(for: current)
        return Self.isRaised(key) && liveFrontmost(current)
    }

    /// Switches to this tab/window without activating the application. Called
    /// by `BSActiveTab.updateActiveTab` when Beardie changes the selected
    /// player; the common `activateApp` path runs before this method.
    override func activateTab() -> Bool {
        let current = withSnapshot { $0 }
        return activateTabNow(current)
    }

    /// Restores the tab/window that was active before the Raise. This is the
    /// tab-level half of Hide; the application half is `deactivateApp`.
    override func deactivateTab() -> Bool {
        let current = withSnapshot { $0 }
        let key = Self.key(for: current)
        guard Self.isRaised(key), liveFrontmost(current) else {
            return false
        }
        return restoreTabNow(current, key: key)
    }

    override func trackInfo() -> BSTrack! {
        let current = withSnapshot { $0 }
        // Paused browser tabs fetch the matched system artwork lazily here,
        // off the main thread. Playing tabs are prefetched during the player
        // list refresh. A missing/failed image leaves the page fallback.
        let systemArtworkURL: URL?
        if let client = current.systemClient {
            systemArtworkURL = current.systemArtworkURL
                ?? NowPlayingCoordinator.cachedArtworkFileURL(for: client)
                ?? NowPlayingCoordinator.artworkFileURL(for: client)
        } else {
            systemArtworkURL = nil
        }

        let metadata = Self.mergedMetadata(
            tab: current.tab,
            systemClient: current.systemClient,
            systemArtworkURL: systemArtworkURL
        )
        DDLogDebug(
            "BrowserBridgeTabAdapter: trackInfo \(current.instanceId)#\(current.tab.tabId) "
                + "metadata=\(metadata.source.rawValue) artwork=\(metadata.artworkSource.rawValue) "
                + "title=\(metadata.title ?? "none")"
        )
        var info: [String: Any] = [
            kBSTrackNameTrack: metadata.title ?? "",
            kBSTrackNameArtist: metadata.artist ?? "",
            kBSTrackNameAlbum: metadata.album ?? ""
        ]
        if let position = metadata.position,
           let duration = metadata.duration {
            info[kBSTrackNameProgress] =
                "\(Self.formatTime(position)) / \(Self.formatTime(duration))"
        }
        if let artwork = metadata.artworkURLs.first {
            info[kBSTrackNameImage] = artwork
        }
        return BSTrack(info: info)
    }

    override func toggle() -> Bool {
        CommandRouter.shared.perform(command: .toggle, bridge: self)
    }

    override func pause() -> Bool {
        CommandRouter.shared.performPause(for: self)
    }

    override func next() -> Bool {
        CommandRouter.shared.perform(command: .next, bridge: self)
    }

    override func previous() -> Bool {
        CommandRouter.shared.perform(command: .previous, bridge: self)
    }

    override func favorite() -> Bool {
        CommandRouter.shared.perform(command: .favorite, bridge: self)
    }

    /// Raise when the tab is not the active frontmost tab. When it is already
    /// raised, restore the target tab/window and the application that was
    /// frontmost before Raise. A failed restore keeps the raised state so the
    /// next invocation can retry.
    override func toggleTab() {
        let current = withSnapshot { $0 }
        let key = Self.key(for: current)

        Self.stateLock.lock()
        if Self.pendingKeys.contains(key) {
            Self.stateLock.unlock()
            return
        }
        let isRaised = Self.raisedKeys.contains(key)
        Self.pendingKeys.insert(key)
        Self.stateLock.unlock()

        if isRaised && liveFrontmost(current) {
            restore(current: current, key: key)
        } else {
            raise(current: current, key: key)
        }
    }

    private func raise(current: Snapshot, key: String) {
        let frontmostBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier

        // Use the common TabAdapter -> runningSBApplication path. It holds the
        // current frontmost application and its focused window, sends the
        // activation request and waits for NSRunningApplication.isActive (KVO)
        // before returning. The return value is false when the browser was
        // already frontmost, so it is informational rather than a success flag.
        let activated = super.activateApp(withHoldFrontmost: true)
        let browserActive = Self.isBrowserActive(current)
        DDLogInfo(
            "BrowserBridgeTabAdapter: raise tab \(current.tab.tabId) in \(current.instanceId) "
                + "previousApp=\(frontmostBundle ?? "none") activated=\(activated) "
                + "browserActive=\(browserActive)"
        )
        guard browserActive else {
            Self.complete(key: key, action: "raise", current: current, success: false)
            return
        }

        // Switch the tab only after the application is active: Safari may
        // restore its last active tab/window when it becomes active, which
        // would undo a switch performed while it was in the background.
        let switched = activateTabNow(current)
        Self.complete(key: key, action: "raise", current: current, success: switched)
    }

    private func restore(current: Snapshot, key: String) {
        DDLogInfo(
            "BrowserBridgeTabAdapter: restore tab \(current.tab.tabId) in \(current.instanceId)"
        )
        let restored = restoreTabNow(current, key: key)
        if restored {
            // Return to the application and focused window that were
            // frontmost before Raise. runningSBApplication.repairFrontmost
            // performs both steps.
            let restoredApp = deactivateApp()
            DDLogInfo(
                "BrowserBridgeTabAdapter: restore previous app result=\(restoredApp)"
            )
        }
        Self.complete(key: key, action: "restore", current: current, success: restored)
    }

    /// Live check: the browser must be frontmost and the tab must be the
    /// active tab of the last focused browser window. The cached `tab.active`
    /// can lag behind an actual window/tab switch.
    private func liveFrontmost(_ current: Snapshot) -> Bool {
        let browserFrontmost = Self.isBrowserActive(current)
        DDLogDebug(
            "BrowserBridgeTabAdapter: frontmost check tab \(current.tab.tabId) "
                + "window \(current.tab.windowId) main=\(Thread.isMainThread) "
                + "browserActive=\(browserFrontmost) cached=\(current.tab.active)"
        )
        guard browserFrontmost else {
            return false
        }
        if Thread.isMainThread {
            return current.tab.active
        }

        let semaphore = DispatchSemaphore(value: 0)
        var active = false
        BrowserBridgeService.shared.isActive(
            instanceId: current.instanceId,
            tabId: current.tab.tabId,
            windowId: current.tab.windowId
        ) { result in
            active = result
            semaphore.signal()
        }
        let waitResult = semaphore.wait(timeout: .now() + 1.0)
        DDLogDebug(
            "BrowserBridgeTabAdapter: frontmost result tab \(current.tab.tabId) "
                + "active=\(active) timeout=\(waitResult == .timedOut)"
        )
        return active
    }

    private static func complete(
        key: String,
        action: String,
        current: Snapshot,
        success: Bool
    ) {
        DDLogInfo(
            "BrowserBridgeTabAdapter: \(action) result=\(success) "
                + "tab \(current.tab.tabId) in \(current.instanceId)"
        )
        Self.stateLock.lock()
        Self.pendingKeys.remove(key)
        Self.stateLock.unlock()
    }

    /// Sends `activateTab` and waits for the extension ack. The tab is marked
    /// raised only when the request succeeded and the browser is active, so a
    /// failed application activation does not leave a false raised state.
    private func activateTabNow(_ current: Snapshot) -> Bool {
        let key = Self.key(for: current)
        let acknowledged = Self.performSynchronously { completion in
            BrowserBridgeService.shared.activateTab(
                instanceId: current.instanceId,
                tabId: current.tab.tabId,
                windowId: current.tab.windowId,
                completion: completion
            )
        }
        let browserActive = Self.isBrowserActive(current)
        let success = acknowledged && browserActive
        DDLogInfo(
            "BrowserBridgeTabAdapter: activate tab \(current.tab.tabId) in \(current.instanceId) "
                + "ack=\(acknowledged) browserActive=\(browserActive) result=\(success)"
        )
        if success {
            Self.setRaised(true, key: key)
        }
        return success
    }

    /// Sends `restoreTab` and waits for the extension ack. A successful restore
    /// clears the raised state; a failed one keeps it for the next attempt.
    private func restoreTabNow(_ current: Snapshot, key: String) -> Bool {
        let acknowledged = Self.performSynchronously { completion in
            BrowserBridgeService.shared.restoreTab(
                instanceId: current.instanceId,
                tabId: current.tab.tabId,
                windowId: current.tab.windowId,
                completion: completion
            )
        }
        DDLogInfo(
            "BrowserBridgeTabAdapter: restore tab \(current.tab.tabId) in \(current.instanceId) "
                + "ack=\(acknowledged)"
        )
        if acknowledged {
            Self.setRaised(false, key: key)
        }
        return acknowledged
    }

    /// The bridge service delivers requests asynchronously on the main queue.
    /// The TabAdapter methods that call this helper are synchronous and run on
    /// the working queue; waiting on the main thread would deadlock until the
    /// timeout because the completion could never run.
    private static func performSynchronously(
        _ request: (@escaping (Bool) -> Void) -> Void
    ) -> Bool {
        guard !Thread.isMainThread else {
            DDLogError(
                "BrowserBridgeTabAdapter: synchronous tab request on the main thread"
            )
            return false
        }

        let semaphore = DispatchSemaphore(value: 0)
        var success = false
        request { result in
            success = result
            semaphore.signal()
        }

        if semaphore.wait(timeout: .now() + 3.5) == .timedOut {
            DDLogError("BrowserBridgeTabAdapter: tab request timed out")
            return false
        }
        return success
    }

    private static func key(for current: Snapshot) -> String {
        "\(current.instanceId)#\(current.tab.tabId)"
    }

    private static func isRaised(_ key: String) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return raisedKeys.contains(key)
    }

    private static func setRaised(_ raised: Bool, key: String) {
        stateLock.lock()
        if raised {
            raisedKeys.insert(key)
        } else {
            raisedKeys.remove(key)
        }
        stateLock.unlock()
    }

    /// The bridge instance PID is authoritative; fall back to the bundle when
    /// the hello message did not include a PID.
    private static func runningBrowser(_ current: Snapshot) -> NSRunningApplication? {
        if let processIdentifier = current.processIdentifier,
           let application = NSRunningApplication(processIdentifier: processIdentifier) {
            return application
        }
        return NSRunningApplication
            .runningApplications(withBundleIdentifier: current.browserBundleIdentifier)
            .first
    }

    private static func isBrowserActive(_ current: Snapshot) -> Bool {
        runningBrowser(current)?.isActive ?? false
    }

    private static func formatTime(_ time: Double) -> String {
        let total = max(0, Int(time.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - System first metadata

    /// Applies the System First precedence to one bridge tab.
    ///
    /// A matched system client is used regardless of playback state. Each field
    /// falls back to the page independently: a missing system artist does not
    /// discard a system title. Progress uses the system pair only when both
    /// elapsed time and duration are usable. System artwork wins when a local
    /// file URL was fetched for the matched client; page artwork is the fallback.
    static func mergedMetadata(
        tab: BrowserBridgeTab,
        systemClient: NowPlayingClient?,
        systemArtworkURL: URL? = nil
    ) -> BrowserTabMetadata {
        let client = systemClient

        let title = mergedField(
            system: client?.title,
            page: trimmedText(tab.mediaTitle) ?? tab.title
        )
        let artist = mergedField(system: client?.artist, page: tab.artist)
        let album = mergedField(system: client?.album, page: tab.album)

        let systemProgress = usableProgress(elapsed: client?.elapsedTime, duration: client?.duration)
        let pageProgress = usableProgress(elapsed: tab.position, duration: tab.duration)
        let progress = systemProgress ?? pageProgress

        let systemArtwork = client == nil ? nil : systemArtworkURL
        let artworkURLs: [String]
        let artworkSource: BrowserMetadataOrigin
        if let systemArtwork {
            artworkURLs = [systemArtwork.absoluteString]
            artworkSource = .system
        } else if !tab.artworkURLs.isEmpty {
            artworkURLs = tab.artworkURLs
            artworkSource = .page
        } else {
            artworkURLs = []
            artworkSource = .none
        }

        let origins = [title.origin, artist.origin, album.origin].filter { $0 != .none }
        let source: BrowserMetadataOrigin
        if origins.isEmpty {
            source = .none
        } else if origins.allSatisfy({ $0 == .system }) {
            source = .system
        } else if origins.allSatisfy({ $0 == .page }) {
            source = .page
        } else {
            source = .mixed
        }

        return BrowserTabMetadata(
            title: title.value,
            artist: artist.value,
            album: album.value,
            position: progress?.elapsed,
            duration: progress?.duration,
            artworkURLs: artworkURLs,
            source: source,
            progressSource: systemProgress != nil ? .system : (pageProgress != nil ? .page : .none),
            artworkSource: artworkSource
        )
    }

    private static func mergedField(
        system: String?,
        page: String?
    ) -> (value: String?, origin: BrowserMetadataOrigin) {
        if let system = trimmedText(system) {
            return (system, .system)
        }
        if let page = trimmedText(page) {
            return (page, .page)
        }
        return (nil, .none)
    }

    private static func trimmedText(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func usableProgress(
        elapsed: Double?,
        duration: Double?
    ) -> (elapsed: Double, duration: Double)? {
        guard let elapsed, let duration,
              duration > 0,
              elapsed >= 0,
              elapsed <= duration + 1
        else {
            return nil
        }
        return (elapsed, duration)
    }

    @objc var browserDisplayName: String {
        withSnapshot { $0.browserDisplayName }
    }

    /// Player-facing name for notifications and player rotation. The browser
    /// name alone is not useful when several browser players are open; use the
    /// site host for bridge tabs and fall back to the browser name.
    @objc var playerDisplayName: String {
        withSnapshot { current in
            guard let urlString = current.tab.url,
                  let host = URL(string: urlString)?.host,
                  !host.isEmpty else {
                return current.browserDisplayName
            }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
    }

    @objc var bridgeInstanceId: String {
        withSnapshot { $0.instanceId }
    }

    @objc var bridgeTabId: Int {
        withSnapshot { $0.tab.tabId }
    }

    @objc var bridgeWindowId: Int {
        withSnapshot { $0.tab.windowId }
    }

    @objc var bridgeBrowserBundleIdentifier: String {
        withSnapshot { $0.browserBundleIdentifier }
    }

    /// The confidently matched system client for this tab, if any.
    ///
    /// The match is produced by `BrowserTargetResolver.resolveClient` during
    /// the player refresh and is valid for any playback state. Command routing
    /// targets this client first; the bridge page command is only a fallback.
    var systemClient: NowPlayingClient? {
        withSnapshot { $0.systemClient }
    }

    /// Cached bridge instance/tab used as a fallback when the live bridge
    /// instance is unavailable during command-time validation.
    var bridgeInstanceSnapshot: BrowserBridgeInstance {
        withSnapshot { $0.instance }
    }

    var bridgeTabSnapshot: BrowserBridgeTab {
        withSnapshot { $0.tab }
    }

    /// Stable identity used in command validation logs and results.
    var bridgeIdentityKey: String {
        "\(bridgeInstanceId)#\(bridgeTabId)"
    }

    static func pruneRaisedTabs(keeping keys: Set<String>) {
        stateLock.lock()
        raisedKeys.formIntersection(keys)
        stateLock.unlock()
    }

    // MARK: - Snapshot helpers

    private func withSnapshot<T>(_ body: (Snapshot) -> T) -> T {
        snapshotLock.lock()
        let current = snapshot
        snapshotLock.unlock()
        return body(current)
    }

    private static func makeSnapshot(
        instance: BrowserBridgeInstance,
        tab: BrowserBridgeTab,
        systemClient: NowPlayingClient?,
        systemArtworkURL: URL?
    ) -> Snapshot {
        let bundleIdentifier = instance.bundleIdentifier ?? instance.browser
        let displayName = instance.processIdentifier
            .flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName }
            ?? instance.browser
        return Snapshot(
            instance: instance,
            instanceId: instance.instanceId,
            browserBundleIdentifier: bundleIdentifier,
            browserDisplayName: displayName,
            processIdentifier: instance.processIdentifier,
            tab: tab,
            systemClient: systemClient,
            systemArtworkURL: systemArtworkURL
        )
    }
}

/// Builds and caches `BrowserBridgeTabAdapter` instances from the current
/// bridge state. The cache keeps adapter identity stable for `BSActiveTab` and
/// the Raise/Hide state across menu refreshes.
@objc(NowPlayingBrowserTabs)
final class NowPlayingBrowserTabs: NSObject {

    private static let cacheLock = NSLock()
    private static let maximumInstanceAge: TimeInterval = 120
    private static var cache: [String: BrowserBridgeTabAdapter] = [:]

    @objc static func tabs() -> [BrowserBridgeTabAdapter] {
        let instances = BrowserBridgeService.shared.activeInstances
        // Selection already refreshes the MediaRemote snapshot; this read uses
        // the same short TTL cache. System client metadata is an enrichment
        // only: a missing snapshot must not change bridge playback/selection.
        let clients: [NowPlayingClient]
        if NowPlayingCoordinator.isEnabled,
           let snapshot = NowPlayingCoordinator.snapshotSync() {
            clients = snapshot.clients
        } else {
            clients = []
        }
        return tabs(
            instances: instances,
            clients: clients,
            disabledWebHosts: ControllerRegistry.shared.disabledWebHosts
        )
    }

    /// Builds adapters for the given bridge state. Hosts disabled in
    /// Controllers are removed here, so the status menu, player selection and
    /// pause-all never see them. Registry exclusions are applied here rather
    /// than during registry discovery, which keeps `lastSeen` current.
    static func tabs(
        instances: [BrowserBridgeInstance],
        clients: [NowPlayingClient],
        disabledWebHosts: Set<String>,
        now: Date = Date()
    ) -> [BrowserBridgeTabAdapter] {
        var current: [String: BrowserBridgeTabAdapter] = [:]
        let disabledHosts = Set(disabledWebHosts.map { $0.lowercased() })

        cacheLock.lock()
        for instance in instances where now.timeIntervalSince(instance.lastUpdatedAt) <= maximumInstanceAge {
            for tab in instance.tabs where tab.mediaTitle != nil {
                if let host = ControllerIdentity.normalizedWebHost(from: tab.url),
                   disabledHosts.contains(host) {
                    continue
                }
                let key = "\(instance.instanceId)#\(tab.tabId)"
                let systemClient = BrowserTargetResolver.resolveClient(
                    instance: instance,
                    tab: tab,
                    clients: clients,
                    now: now
                )
                // Playing tabs prefetch artwork during the list refresh. A
                // paused tab uses only an already-cached file here; the
                // adapter fetches its system artwork lazily in trackInfo().
                let systemArtworkURL: URL?
                if let systemClient, systemClient.hasArtwork {
                    if tab.playbackState?.lowercased() == "playing" {
                        systemArtworkURL = NowPlayingCoordinator.artworkFileURL(for: systemClient)
                    } else {
                        systemArtworkURL = NowPlayingCoordinator.cachedArtworkFileURL(for: systemClient)
                    }
                } else {
                    systemArtworkURL = nil
                }
                let adapter: BrowserBridgeTabAdapter
                if let existing = cache[key] {
                    adapter = existing
                    adapter.update(
                        instance: instance,
                        tab: tab,
                        systemClient: systemClient,
                        systemArtworkURL: systemArtworkURL
                    )
                } else {
                    adapter = BrowserBridgeTabAdapter(
                        instance: instance,
                        tab: tab,
                        systemClient: systemClient,
                        systemArtworkURL: systemArtworkURL
                    )
                }
                current[key] = adapter

                let metadata = BrowserBridgeTabAdapter.mergedMetadata(
                    tab: tab,
                    systemClient: systemClient,
                    systemArtworkURL: systemArtworkURL
                )
                DDLogDebug(
                    "NowPlayingBrowserTabs: \(key) metadata=\(metadata.source.rawValue) "
                        + "title=\(metadata.title ?? "none") "
                        + "artist=\(metadata.artist ?? "none") "
                        + "progress=\(metadata.progressSource.rawValue) "
                        + "artwork=\(metadata.artworkSource.rawValue) "
                        + "system=\(systemClient?.title ?? "none")"
                )
            }
        }
        cache = current
        cacheLock.unlock()

        BrowserBridgeTabAdapter.pruneRaisedTabs(keeping: Set(current.keys))
        return current.values.sorted {
            let left = $0.browserDisplayName
            let right = $1.browserDisplayName
            if left != right {
                return left < right
            }
            let leftTitle = $0.title() ?? ""
            let rightTitle = $1.title() ?? ""
            if leftTitle != rightTitle {
                return leftTitle < rightTitle
            }
            return ($0.key() ?? "") < ($1.key() ?? "")
        }
    }
}
