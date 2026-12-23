//
//  NowPlayingNativeTabAdapter.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import CocoaLumberjackSwift
import Foundation

/// A native application exposed as a regular `TabAdapter` through the Now
/// Playing MediaRemote client list.
///
/// Application activation and hiding are delegated to `TabAdapter` through
/// `runningSBApplication`, the same path used by Sonos and the browser bridge.
/// Media commands use targeted MediaRemote transactions through the XPC
/// controller.
@objc(NowPlayingNativeTabAdapter)
final class NowPlayingNativeTabAdapter: TabAdapter {

    private struct Snapshot {
        let client: NowPlayingClient
        let displayName: String
    }

    private let snapshotLock = NSLock()
    private var snapshot: Snapshot
    private let artworkURLResolver: (NowPlayingClient) -> URL?

    init(
        client: NowPlayingClient,
        artworkURLResolver: @escaping (NowPlayingClient) -> URL? = { client in
            NowPlayingCoordinator.cachedArtworkFileURL(for: client)
                ?? NowPlayingCoordinator.artworkFileURL(for: client)
        }
    ) {
        self.artworkURLResolver = artworkURLResolver
        self.snapshot = Self.makeSnapshot(client: client)
        super.init()
    }

    func update(client: NowPlayingClient) {
        snapshotLock.lock()
        snapshot = Self.makeSnapshot(client: client)
        snapshotLock.unlock()
    }

    var currentClient: NowPlayingClient {
        withSnapshot { $0.client }
    }

    @objc var displayName: String {
        withSnapshot { $0.displayName }
    }

    // MARK: - TabAdapter overrides

    override var application: runningSBApplication! {
        guard let bundleIdentifier = withSnapshot({ $0.client.effectiveBundleIdentifier }),
              !bundleIdentifier.isEmpty else {
            return nil
        }
        return runningSBApplication.sharedApplication(forBundleIdentifier: bundleIdentifier)
    }

    override func title() -> String! {
        withSnapshot {
            $0.client.title ?? $0.displayName
        }
    }

    override func url() -> String! {
        nil
    }

    override func key() -> String! {
        withSnapshot {
            $0.client.effectiveBundleIdentifier ?? $0.client.sourceIdentifier
        }
    }

    override func autoSelectable() -> Bool {
        true
    }

    override func isPlaying() -> Bool {
        withSnapshot { $0.client.isPlaying }
    }

    override func frontmost() -> Bool {
        let client = withSnapshot { $0.client }
        if let processIdentifier = client.processIdentifier,
           let application = NSRunningApplication(processIdentifier: processIdentifier),
           application.isActive {
            return true
        }
        guard let bundleIdentifier = client.effectiveBundleIdentifier else {
            return false
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleIdentifier
    }

    override func trackInfo() -> BSTrack! {
        let client = withSnapshot { $0.client }
        var info: [String: Any] = [
            kBSTrackNameTrack: client.title ?? "",
            kBSTrackNameArtist: client.artist ?? "",
            kBSTrackNameAlbum: client.album ?? ""
        ]
        if let elapsed = client.elapsedTime, let duration = client.duration, duration > 0 {
            info[kBSTrackNameProgress] =
                "\(Self.formatTime(elapsed)) / \(Self.formatTime(duration))"
        }
        if let artworkURL = artworkURLResolver(client) {
            info[kBSTrackNameImage] = artworkURL.absoluteString
        }
        return BSTrack(info: info)
    }

    override func toggle() -> Bool {
        perform(.toggle)
    }

    override func pause() -> Bool {
        let client = currentClient
        guard client.isPlaying else {
            return true
        }
        return CommandRouter.shared.performPause(for: client)
    }

    override func next() -> Bool {
        perform(.next)
    }

    override func previous() -> Bool {
        perform(.previous)
    }

    override func favorite() -> Bool {
        perform(.favorite)
    }

    // MARK: - Private

    private func perform(_ command: CommandRouter.RoutedCommand) -> Bool {
        CommandRouter.shared.perform(command: command, client: currentClient)
    }

    private func withSnapshot<T>(_ body: (Snapshot) -> T) -> T {
        snapshotLock.lock()
        let current = snapshot
        snapshotLock.unlock()
        return body(current)
    }

    private static func makeSnapshot(client: NowPlayingClient) -> Snapshot {
        let bundleIdentifier = client.effectiveBundleIdentifier
        let application = bundleIdentifier.flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).first
        }
        let displayName = client.displayName
            ?? application?.localizedName
            ?? bundleIdentifier
            ?? client.sourceIdentifier
        return Snapshot(client: client, displayName: displayName)
    }

    private static func formatTime(_ time: Double) -> String {
        let total = max(0, Int(time.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Builds and caches native Now Playing players from the MediaRemote client
/// list. Browser clients and Sonos are excluded: browser tabs come from the
/// browser bridge, Sonos has its own adapter.
@objc(NowPlayingNativeTabs)
final class NowPlayingNativeTabs: NSObject {

    private static let cacheLock = NSLock()
    private static var cache: [String: NowPlayingNativeTabAdapter] = [:]

    /// Browsers and browser helpers are handled by the browser bridge. The
    /// list also covers browsers without a connected bridge instance so they
    /// do not appear as native applications.
    private static let browserBundles: Set<String> = [
        BS_DEFAULT_SAFARI_BUBDLE_ID.lowercased(),
        BS_SAFARI_TECHPREVIEW_ID.lowercased(),
        BS_DEFAULT_CHROME_BUNDLE_ID.lowercased(),
        "com.google.chrome.canary",
        "org.chromium.chromium",
        "com.microsoft.edgemac",
        "com.brave.browser",
        "company.thebrowser.browser",
        "org.mozilla.firefox",
        "app.zen-browser.zen",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
        "ru.yandex.desktop.yandex-browser",
        "com.apple.webkit.gpu",
        "com.apple.webkit.webcontent"
    ]

    /// System UI and non-player agents that may register with MediaRemote.
    private static let excludedBundles: Set<String> = [
        "com.sonos.maccontroller2",
        BS_BUNDLE_ID,
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
        "com.apple.notificationcenterui",
        "com.apple.dock",
        "com.apple.windowmanager",
        "com.apple.spotlight",
        "com.apple.loginwindow"
    ]

    @objc static func tabs() -> [NowPlayingNativeTabAdapter] {
        guard NowPlayingCoordinator.isEnabled,
              let snapshot = NowPlayingCoordinator.snapshotSync() else {
            return []
        }
        return tabs(
            for: discoveryClients(in: snapshot),
            disabledBundleIDs: ControllerRegistry.shared.disabledAppBundleIDs
        )
    }

    /// Base discovery rules shared by the native player source and the
    /// Controllers registry. Registry exclusions are applied by the callers so
    /// a disabled controller still updates its name and `lastSeen`.
    static func discoveryClients(
        in snapshot: NowPlayingSnapshot,
        bridgeInstances: [BrowserBridgeInstance] = BrowserBridgeService.shared.activeInstances,
        isRunningRegularApplication: (String) -> Bool = liveIsRunningRegularApplication
    ) -> [NowPlayingClient] {
        discoveryClients(
            from: snapshot.clients,
            bridgeInstances: bridgeInstances,
            isRunningRegularApplication: isRunningRegularApplication
        )
    }

    static func discoveryClients(
        from clients: [NowPlayingClient],
        bridgeInstances: [BrowserBridgeInstance],
        isRunningRegularApplication: (String) -> Bool = liveIsRunningRegularApplication
    ) -> [NowPlayingClient] {
        let bridgeBundles = Set(
            bridgeInstances.compactMap {
                $0.bundleIdentifier?.lowercased()
            }
        )
        var bestByBundle: [String: NowPlayingClient] = [:]
        var skippedPhantoms: Set<String> = []

        for client in clients {
            guard let bundleIdentifier = client.effectiveBundleIdentifier,
                  !bundleIdentifier.isEmpty
            else {
                continue
            }
            let normalizedBundle = bundleIdentifier.lowercased()
            guard !isExcluded(bundleIdentifier: normalizedBundle, bridgeBundles: bridgeBundles),
                  isRunningRegularApplication(bundleIdentifier)
            else {
                continue
            }
            guard shouldExpose(client: client) else {
                skippedPhantoms.insert(normalizedBundle)
                continue
            }

            if let existing = bestByBundle[normalizedBundle],
               score(client) <= score(existing) {
                continue
            }
            bestByBundle[normalizedBundle] = client
        }

        if !skippedPhantoms.isEmpty {
            DDLogDebug(
                "NowPlayingNativeTabs: skipped phantom bundles=\(skippedPhantoms.count) "
                    + "[\(skippedPhantoms.sorted().joined(separator: " | "))]"
            )
        }
        return bestByBundle.values.sorted {
            ($0.effectiveBundleIdentifier ?? "") < ($1.effectiveBundleIdentifier ?? "")
        }
    }

    /// Builds adapters for already discoverable clients, filtering the bundle
    /// identifiers the user excluded in Controllers.
    static func tabs(
        for clients: [NowPlayingClient],
        disabledBundleIDs: Set<String>
    ) -> [NowPlayingNativeTabAdapter] {
        let disabled = Set(disabledBundleIDs.map { $0.lowercased() })
        var bestByBundle: [String: NowPlayingClient] = [:]
        for client in clients {
            guard let bundleIdentifier = client.effectiveBundleIdentifier,
                  !bundleIdentifier.isEmpty
            else {
                continue
            }
            let normalizedBundle = bundleIdentifier.lowercased()
            guard !disabled.contains(normalizedBundle) else {
                continue
            }
            if let existing = bestByBundle[normalizedBundle],
               score(client) <= score(existing) {
                continue
            }
            bestByBundle[normalizedBundle] = client
        }

        // Warm the shared artwork cache only for playing native clients. The
        // fetch is cached by the coordinator and never runs for every client
        // in the snapshot. This method runs on the working queue, not the main
        // thread; a failure leaves the notification image empty.
        for client in bestByBundle.values where client.isPlaying {
            _ = NowPlayingCoordinator.artworkFileURL(for: client)
        }

        cacheLock.lock()
        var current: [String: NowPlayingNativeTabAdapter] = [:]
        for (bundleIdentifier, client) in bestByBundle {
            if let adapter = cache[bundleIdentifier] {
                adapter.update(client: client)
                current[bundleIdentifier] = adapter
            } else {
                current[bundleIdentifier] = NowPlayingNativeTabAdapter(client: client)
            }
        }
        cache = current
        let adapters = current.values.sorted {
            let left = $0.displayName
            let right = $1.displayName
            if left != right {
                return left < right
            }
            return ($0.key() ?? "") < ($1.key() ?? "")
        }
        cacheLock.unlock()
        DDLogDebug(
            "NowPlayingNativeTabs: players=\(adapters.count) "
                + "[\(adapters.map { $0.displayName }.joined(separator: " | "))]"
        )
        return adapters
    }

    static func liveIsRunningRegularApplication(_ bundleIdentifier: String) -> Bool {
        NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first?.activationPolicy == .regular
    }

    /// A native client is a player only when it is playing or carries track
    /// metadata. Some applications keep a MediaRemote client registered while
    /// paused with no track; exposing those adds phantom players and makes
    /// player selection target an application that cannot respond to commands.
    static func shouldExpose(client: NowPlayingClient) -> Bool {
        client.isPlaying || client.hasTrackMetadata
    }

    private static func isExcluded(bundleIdentifier: String, bridgeBundles: Set<String>) -> Bool {
        bridgeBundles.contains(bundleIdentifier)
            || excludedBundles.contains(bundleIdentifier)
            || isBrowserBundle(bundleIdentifier)
    }

    /// True for browsers and browser helper processes. Browser players come
    /// from the browser bridge, not from the generic native source. The
    /// command router uses the same classification when it counts players for
    /// automatic pause-all.
    static func isBrowserBundle(_ bundleIdentifier: String) -> Bool {
        let bundleIdentifier = bundleIdentifier.lowercased()
        return browserBundles.contains(bundleIdentifier)
            || bundleIdentifier.contains("helper")
            || bundleIdentifier.hasPrefix("com.apple.webkit")
            || bundleIdentifier.contains("chrome")
            || bundleIdentifier.contains("chromium")
            || bundleIdentifier.contains("firefox")
    }

    private static func score(_ client: NowPlayingClient) -> Int {
        var result = 0
        if client.isPlaying {
            result += 4
        }
        if client.title != nil {
            result += 2
        }
        if !client.supportedCommands.isEmpty {
            result += 1
        }
        return result
    }
}
