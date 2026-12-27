//
//  CommandRouter.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import AppKit
import CocoaLumberjackSwift
import Foundation

/// The Now Playing operations the router needs. The live implementation talks
/// to the XPC controller; unit tests inject a stub.
protocol NowPlayingRouting {
    var targetedCommandsAvailable: Bool { get }
    func client(matching bundleIdentifier: String, forceRefresh: Bool) -> NowPlayingClient?
    func clients(forceRefresh: Bool) -> [NowPlayingClient]
    func sendCommand(
        _ command: Int,
        to bundleIdentifier: String,
        hold: TimeInterval
    ) -> NowPlayingCommandResult?
    func pauseOthers(exceptBundleIdentifier: String?) -> NowPlayingPauseOthersResult?
}

extension NowPlayingRouting {
    func client(matching bundleIdentifier: String) -> NowPlayingClient? {
        client(matching: bundleIdentifier, forceRefresh: false)
    }

    func clients() -> [NowPlayingClient] {
        clients(forceRefresh: false)
    }
}

struct LiveNowPlayingRouting: NowPlayingRouting {

    var targetedCommandsAvailable: Bool {
        NowPlayingCoordinator.targetedCommandsAvailable
    }

    func client(matching bundleIdentifier: String, forceRefresh: Bool) -> NowPlayingClient? {
        if !forceRefresh,
           let client = NowPlayingCoordinator.client(matching: bundleIdentifier) {
            return client
        }
        return NowPlayingCoordinator.client(
            matching: bundleIdentifier,
            forceRefresh: forceRefresh
        )
    }

    func clients(forceRefresh: Bool) -> [NowPlayingClient] {
        NowPlayingCoordinator.snapshotSync(force: forceRefresh)?.clients ?? []
    }

    func sendCommand(
        _ command: Int,
        to bundleIdentifier: String,
        hold: TimeInterval = 0.25
    ) -> NowPlayingCommandResult? {
        NowPlayingCoordinator.sendCommand(command, to: bundleIdentifier, hold: hold)
    }

    func pauseOthers(exceptBundleIdentifier: String?) -> NowPlayingPauseOthersResult? {
        NowPlayingCoordinator.pauseOthers(exceptBundleIdentifier: exceptBundleIdentifier)
    }
}

/// The bridge operations the router needs. A protocol keeps command routing
/// testable without a live WebSocket connection.
protocol BrowserBridgeRouting {
    var activeInstances: [BrowserBridgeInstance] { get }
    func hasActiveInstance(_ instanceId: String) -> Bool
    func sendCommand(
        instanceId: String,
        tabId: Int,
        command: String,
        position: Double?,
        offset: Double?,
        completion: @escaping (Bool) -> Void
    )
}

struct LiveBrowserBridgeRouting: BrowserBridgeRouting {

    var activeInstances: [BrowserBridgeInstance] {
        BrowserBridgeService.shared.activeInstances
    }

    func hasActiveInstance(_ instanceId: String) -> Bool {
        BrowserBridgeService.shared.hasActiveInstance(instanceId)
    }

    func sendCommand(
        instanceId: String,
        tabId: Int,
        command: String,
        position: Double?,
        offset: Double?,
        completion: @escaping (Bool) -> Void
    ) {
        BrowserBridgeService.shared.sendCommand(
            instanceId: instanceId,
            tabId: tabId,
            command: command,
            position: position,
            offset: offset,
            completion: completion
        )
    }
}

/// Routes media commands for the player that the existing selection
/// (`autoSelectTabWithForceFocused:` / `BSActiveTab`) already chose.
///
/// System First: a bridge tab or native player that is confidently matched to
/// a MediaRemote client uses a targeted MediaRemote transaction first, for
/// every command and for any playback state. The bridge page command is only a
/// fallback when the match is missing/ambiguous, the XPC or targeted commands
/// are unavailable, the client reports the command as unsupported, or the
/// transaction fails.
///
/// The router never changes `activeApp.activeTab`. Each method returns `true`
/// only when a transport delivered the command. A `false` result means the
/// caller must run the adapter fallback path.
///
/// Command methods block while they wait for the bridge ack or the XPC
/// transaction. Call them off the main queue; the app's working queue is the
/// intended caller.
@objc(CommandRouter)
final class CommandRouter: NSObject {

    @objc static let shared = CommandRouter()

    /// MediaRemote command numbers. They are the stable core of `MRCommand`;
    /// the router still prefers the command names reported by the client when
    /// they are available (favorite/like changed numbers between releases).
    private enum MediaCommand {
        static let play = 0
        static let pause = 1
        static let togglePlayPause = 2
        static let nextTrack = 4
        static let previousTrack = 5
        static let goBackFifteenSeconds = 12
        static let skipFifteenSeconds = 13
        static let skipForward = 17
        static let skipBackward = 18
        /// `SeekToPlaybackPosition` is 24 on current macOS releases. It needs a
        /// position payload, which the vendored targeted transaction cannot
        /// send yet; the router recognizes it as a seek-capable system command
        /// and uses the page seek fallback instead.
        static let seekToPlaybackPosition = 24
    }

    enum RoutedCommand {
        case toggle
        case next
        case previous
        case favorite
    }

    /// One targeted MediaRemote action chosen for a client.
    struct MediaRemotePlan: Equatable {
        enum Kind: Equatable {
            case transport
            case track
            case skip
            case seekToPlaybackPosition
            case favorite
        }

        let identifier: Int
        let name: String?
        let kind: Kind
        let preferredInterval: Double?
    }

    /// Detailed delivery classification for the track commands
    /// (next/previous). The public Bool API is unchanged; the classification
    /// decides which notification path runs.
    enum TrackDelivery {
        /// A successful system plan whose kind is `.track`: the player will
        /// publish a new track. Covered by the identity-aware watch; the
        /// payload is the bundle the command targeted.
        case trackChange(bundleIdentifier: String)
        /// A delivered seek (`.skip`/`.seekToPlaybackPosition`) or a
        /// page-fallback command. Keeps the fixed-delay notification.
        case other
        /// Nothing was delivered.
        case failed

        var delivered: Bool {
            switch self {
            case .trackChange, .other:
                return true
            case .failed:
                return false
            }
        }
    }

    private struct BrowserPlayer {
        let instance: BrowserBridgeInstance
        let tab: BrowserBridgeTab
        let client: NowPlayingClient?

        var key: String {
            "\(instance.instanceId)#\(tab.tabId)"
        }

        var isPlaying: Bool {
            tab.playbackState?.lowercased() == "playing"
        }
    }

    private struct PauseExclusions {
        var clientIdentifiers = Set<String>()
        var bundleIdentifiers = Set<String>()
        var bridgeTabKey: String?
        var sonosKey: String?
    }

    private static let maximumBridgeInstanceAge: TimeInterval = 120

    private let routing: NowPlayingRouting
    private let bridgeRouting: BrowserBridgeRouting
    private let sonosTabsProvider: () -> [TabAdapter]
    private let disabledAppBundleIDsProvider: () -> Set<String>
    private let disabledWebHostsProvider: () -> Set<String>
    private let trackChangeNotifier: TrackChangeNotifying

    init(
        routing: NowPlayingRouting = LiveNowPlayingRouting(),
        bridgeRouting: BrowserBridgeRouting = LiveBrowserBridgeRouting(),
        sonosTabs: @escaping () -> [TabAdapter] = CommandRouter.liveSonosTabs,
        disabledAppBundleIDs: @escaping () -> Set<String> = {
            ControllerRegistry.shared.disabledAppBundleIDs
        },
        disabledWebHosts: @escaping () -> Set<String> = {
            ControllerRegistry.shared.disabledWebHosts
        },
        trackChangeNotifier: TrackChangeNotifying = TrackChangeNotifier.shared
    ) {
        self.routing = routing
        self.bridgeRouting = bridgeRouting
        self.sonosTabsProvider = sonosTabs
        self.disabledAppBundleIDsProvider = disabledAppBundleIDs
        self.disabledWebHostsProvider = disabledWebHosts
        self.trackChangeNotifier = trackChangeNotifier
        super.init()
    }

    // MARK: - Commands

    @objc(performToggleWithSelection:)
    func performToggle(with selection: BSActiveTab) -> Bool {
        guard let tab = selection.activeTab else {
            return false
        }
        // Play/pause is the one action that pauses other playing players. The
        // trigger lives here so every entry point that reaches the selected
        // player's toggle (media key, shortcut, adapter fallback) shares it.
        // It runs before the selected toggle so the decision uses the
        // pre-action playing state; the selected player is always excluded and
        // nothing runs while only one player is playing.
        _ = pauseOtherPlayingPlayers(excluding: selection)
        let performed = route(tab: tab, command: .toggle)
        if performed {
            notifyToggle(tab: tab, selection: selection)
        }
        return performed
    }

    @objc(performNextWithSelection:)
    func performNext(with selection: BSActiveTab) -> Bool {
        performTrackCommand(.next, selection: selection)
    }

    @objc(performPreviousWithSelection:)
    func performPrevious(with selection: BSActiveTab) -> Bool {
        performTrackCommand(.previous, selection: selection)
    }

    /// Delivers next/previous for the selected player.
    ///
    /// Covered commands — a confirmed `.track` system plan and Sonos
    /// next/previous delivered through the adapter — hand the notification
    /// to `TrackChangeNotifier`, which waits for the observed track identity
    /// change instead of the fixed delay. Every other delivery keeps the
    /// fixed-delay notification. The public Bool result is unchanged: `true`
    /// means a transport delivered the command.
    private func performTrackCommand(_ command: RoutedCommand, selection: BSActiveTab) -> Bool {
        guard let tab = selection.activeTab else {
            return false
        }

        // Sonos: the router delivers the command through the adapter itself,
        // preserving the old BSActiveTab call order.
        if let sonos = tab as? SonosTabAdapter {
            return performSonosTrackCommand(sonos, selection: selection, command: command)
        }

        // The baseline identity is captured BEFORE routing. Only covered
        // players have one; page-only (unmatched) tabs return nil and keep
        // the fixed-delay notification.
        let baselineIdentity = trackChangeBaseline(for: tab)
        let delivery = routeDetailed(tab: tab, command: command)
        handleTrackDelivery(
            delivery,
            tab: tab,
            selection: selection,
            baselineIdentity: baselineIdentity
        )
        return delivery.delivered
    }

    /// Delivers next/previous to a Sonos room through its adapter.
    ///
    /// Preserves the adapter-command-first call order of the old
    /// `BSActiveTab` path. The baseline identity is read before the command
    /// with the bounded lightweight read. Delivery classification:
    /// - seek path (podcast/long-track seek settings): fixed-delay
    ///   notification (~2 s, reads trackInfo at show time, carries the new
    ///   position); no identity watch;
    /// - track-change path: the identity-aware watch takes over the
    ///   notification;
    /// - failure: returns false so the caller runs the adapter fallback,
    ///   which keeps the old fixed-delay behavior.
    ///
    /// Notification policy for delivered commands: always notify unless the
    /// `BeardedSpiceAlwaysShowNotification` setting is off or the PLAYER app
    /// is frontmost. The old `needNoti`/`showNotifications()` gate is not
    /// part of this branch. A closed gate logs the reason and still returns
    /// true (delivered).
    private func performSonosTrackCommand(
        _ sonos: SonosTabAdapter,
        selection: BSActiveTab,
        command: RoutedCommand
    ) -> Bool {
        guard command == .next || command == .previous else {
            return false
        }

        let commandName = command == .next ? "next" : "previous"

        // The baseline identity is captured BEFORE routing, like every other
        // covered player. Identity-read and command durations are logged as
        // evidence for future bounded-wait decisions.
        let identityStart = Date()
        let baselineIdentity = sonos.trackIdentity()
        let identityMs = Date().timeIntervalSince(identityStart)

        // The old BSActiveTab path wrapped the adapter command and the gates
        // in @try; keep that exception safety. An exception leaves the
        // command undelivered and the caller runs the adapter fallback.
        var performed = false
        var alwaysShow = false
        var playerFrontmost = false
        let commandStart = Date()
        let exception = tryBlock {
            performed = command == .next ? sonos.next() : sonos.previous()
            if performed {
                alwaysShow = alwaysShowNotification()
                playerFrontmost = sonos.frontmost()
            }
        }
        let commandMs = Date().timeIntervalSince(commandStart)
        guard exception == nil else {
            DDLogDebug(
                "CommandRouter: sonos \(commandName) raised an exception; "
                    + "adapter fallback keeps the fixed-delay notification"
            )
            return performed
        }
        guard performed else {
            DDLogDebug(
                "CommandRouter: sonos \(commandName) failed "
                    + "(identityReadMs=\(Int(identityMs * 1000)) "
                    + "commandMs=\(Int(commandMs * 1000))); "
                    + "adapter fallback keeps the fixed-delay notification"
            )
            return false
        }

        // The seek path (podcast / long-track seek settings) moves the
        // position inside the SAME track: the identity never changes, so an
        // identity watch would always run into the deadline. The old ~2 s
        // fixed-delay notification reads trackInfo at show time and carries
        // the NEW position.
        let mode = sonos.lastTrackCommandSeeked ? "seek" : "track-change"

        // Delivered Sonos track commands always notify unless the user turned
        // notifications off or the PLAYER app is frontmost (a frontmost
        // player needs no notification). The old needNoti/showNotifications
        // gate is intentionally NOT part of this branch: it suppressed
        // delivered commands whenever the room was playing and the Sonos
        // controller app was present. It stays on the fallback path only.
        DDLogInfo(
            "CommandRouter: sonos track command delivered mode=\(mode); "
                + "baseline=\(NowPlayingTrackWatchController.describeIdentity(baselineIdentity))"
        )
        DDLogDebug(
            "CommandRouter: sonos \(commandName) mode=\(mode) "
                + "alwaysShow=\(alwaysShow) playerFrontmost=\(playerFrontmost) "
                + "needNoti=\(sonos.needNoti) "
                + "identityReadMs=\(Int(identityMs * 1000)) "
                + "commandMs=\(Int(commandMs * 1000))"
        )

        guard alwaysShow, !playerFrontmost else {
            // Delivered commands never fall back to the old path, so a closed
            // gate must log the reason: silent no-notification cases are
            // banned.
            DDLogDebug(
                "CommandRouter: sonos \(commandName) gate closed; no notification "
                    + "(alwaysShow=\(alwaysShow) playerFrontmost=\(playerFrontmost))"
            )
            return true
        }

        if sonos.lastTrackCommandSeeked {
            DDLogDebug(
                "CommandRouter: sonos \(commandName) seek path; "
                    + "fixed-delay notification"
            )
            selection.showNotificationDelayed(usingFallback: false)
        } else {
            DDLogDebug(
                "CommandRouter: sonos \(commandName) watch path scheduled"
            )
            trackChangeNotifier.schedule(
                selection: selection,
                tab: sonos,
                strategy: .sonos(sonos),
                baselineIdentity: baselineIdentity
            )
        }
        return true
    }

    /// The pre-command track identity used as the watch baseline.
    ///
    /// Native players use their current client; matched bridge tabs use the
    /// cached system client. Page-only (unmatched) tabs return nil: they are
    /// not covered and keep the fixed-delay notification.
    private func trackChangeBaseline(for tab: TabAdapter) -> String? {
        if let native = tab as? NowPlayingNativeTabAdapter {
            return native.currentClient.trackIdentityKey
        }
        if let bridge = tab as? BrowserBridgeTabAdapter {
            return bridge.systemClient?.trackIdentityKey
        }
        return nil
    }

    /// Routes a track command and classifies the delivery.
    private func routeDetailed(tab: TabAdapter, command: RoutedCommand) -> TrackDelivery {
        if let bridge = tab as? BrowserBridgeTabAdapter {
            return performDetailed(command: command, bridge: bridge)
        }
        if let native = tab as? NowPlayingNativeTabAdapter {
            return performDetailed(command: command, client: native.currentClient)
        }
        return .failed
    }

    /// Turns the detailed delivery into a notification: covered `.track`
    /// deliveries schedule the identity-aware watch behind the existing
    /// gates; seek/page deliveries and the defensive fallback keep the
    /// fixed-delay path; failures notify nothing.
    private func handleTrackDelivery(
        _ delivery: TrackDelivery,
        tab: TabAdapter,
        selection: BSActiveTab,
        baselineIdentity: String?
    ) {
        switch delivery {
        case .trackChange(let bundleIdentifier):
            var shouldNotify = false
            let exception = tryBlock {
                shouldNotify = tab.showNotifications() && alwaysShowNotification() && !tab.frontmost()
            }
            if exception == nil, shouldNotify, let baselineIdentity {
                DDLogInfo(
                    "CommandRouter: track-delivery result=track-change "
                        + "target=\(bundleIdentifier) "
                        + "baseline=\(NowPlayingTrackWatchController.describeIdentity(baselineIdentity))"
                )
                trackChangeNotifier.schedule(
                    selection: selection,
                    tab: tab,
                    strategy: .mediaRemote(bundleIdentifier: bundleIdentifier),
                    baselineIdentity: baselineIdentity
                )
            } else {
                // Defensive: without a baseline the watch cannot compare
                // identities; keep the fixed-delay path.
                notifyTrackChange(tab: tab, selection: selection)
            }
        case .other:
            notifyTrackChange(tab: tab, selection: selection)
        case .failed:
            DDLogDebug("CommandRouter: track-delivery result=failed; no notification")
        }
    }

    @objc(performFavoriteWithSelection:)
    func performFavorite(with selection: BSActiveTab) -> Bool {
        guard let tab = selection.activeTab else {
            return false
        }
        let performed = route(tab: tab, command: .favorite)
        if performed {
            notifyFavorite(tab: tab, selection: selection)
        }
        return performed
    }

    /// Pauses every other playing player. Matched MediaRemote clients and
    /// native players use targeted pause transactions, unmatched browser tabs
    /// use the bridge page `pause`, and playing Sonos rooms use their adapter.
    ///
    /// The selected player is excluded. Nothing happens unless at least two
    /// players are playing, counted from bridge tabs, non-browser MediaRemote
    /// clients and Sonos rooms. Returns `true` when at least one other player
    /// was paused.
    @discardableResult
    func pauseOtherPlayingPlayers(excluding selection: BSActiveTab?) -> Bool {
        let now = Date()
        let clients = routing.clients()
        let disabledBundles = Set(disabledAppBundleIDsProvider().map { $0.lowercased() })
        let disabledHosts = disabledWebHostsProvider()
        let browserPlayers = makeBrowserPlayers(
            clients: clients,
            now: now,
            disabledWebHosts: disabledHosts
        )
        // System First: a confident MediaRemote match is authoritative for
        // pause-all. A stale bridge playback state must not hide a player that
        // the system says is playing. Either source reporting "playing" keeps
        // the player in the inventory.
        let playingBrowserTabs = browserPlayers.filter {
            $0.isPlaying || $0.client?.isPlaying == true
        }
        let playingSonosTabs = sonosTabsProvider().filter { $0.isPlaying() }
        let playingClients = clients.filter { $0.isPlaying }

        let bridgeBundles = Set(
            bridgeRouting.activeInstances.compactMap {
                ($0.bundleIdentifier ?? $0.browser).lowercased()
            }
        )
        let nativePlayingBundles = Set(playingClients.compactMap { client -> String? in
            guard let bundle = client.effectiveBundleIdentifier else {
                return nil
            }
            let key = bundle.lowercased()
            guard !disabledBundles.contains(key),
                  !bridgeBundles.contains(key),
                  !NowPlayingNativeTabs.isBrowserBundle(bundle),
                  key != SonosTabAdapter.bundleId.lowercased()
            else {
                return nil
            }
            if let application = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundle)
                .first,
               application.activationPolicy != .regular {
                return nil
            }
            return key
        })

        let playingCount = playingBrowserTabs.count
            + nativePlayingBundles.count
            + playingSonosTabs.count
        guard playingCount > 1 else {
            DDLogDebug("CommandRouter: pause-all skipped playing=\(playingCount)")
            return false
        }

        let exclusions = pauseExclusions(for: selection)
        var pausedBundles = Set<String>()
        var failedBundles = Set<String>()
        var pausedClientBundles: [String] = []
        var failedClientBundles: [String] = []

        let matchedPlayingClientIdentifiers = Set(
            playingBrowserTabs.compactMap { $0.client?.sourceIdentifier }
        )

        for client in playingClients {
            guard let bundle = client.effectiveBundleIdentifier, !bundle.isEmpty else {
                continue
            }
            let key = bundle.lowercased()
            if disabledBundles.contains(key)
                || exclusions.clientIdentifiers.contains(client.sourceIdentifier)
                || exclusions.bundleIdentifiers.contains(key) {
                continue
            }
            // A browser client is targeted only when the resolver matched it to
            // a playing tab. An unmatched browser tab is paused through the
            // page command, so the MediaRemote election cannot hit another tab.
            let isBrowserClient = bridgeBundles.contains(key)
                || NowPlayingNativeTabs.isBrowserBundle(bundle)
            if isBrowserClient,
               !matchedPlayingClientIdentifiers.contains(client.sourceIdentifier) {
                continue
            }
            guard !pausedBundles.contains(key), !failedBundles.contains(key) else {
                continue
            }
            if performPause(for: client) {
                pausedBundles.insert(key)
                pausedClientBundles.append(bundle)
            } else {
                failedBundles.insert(key)
                failedClientBundles.append(bundle)
            }
        }

        var pausedTabKeys: [String] = []
        var failedTabKeys: [String] = []
        for player in playingBrowserTabs {
            if player.key == exclusions.bridgeTabKey {
                continue
            }
            let matchedBundle = player.client?.effectiveBundleIdentifier?.lowercased()
            if let matchedBundle, pausedBundles.contains(matchedBundle) {
                continue
            }
            if sendBridgeCommand(named: "pause", bridge: player) {
                pausedTabKeys.append(player.key)
            } else {
                failedTabKeys.append(player.key)
            }
        }

        var pausedSonosKeys: [String] = []
        var failedSonosKeys: [String] = []
        for tab in playingSonosTabs {
            let key = playerKey(for: tab)
            if let key, key == exclusions.sonosKey {
                continue
            }
            if tab.pause() {
                if let key {
                    pausedSonosKeys.append(key)
                }
            } else if let key {
                failedSonosKeys.append(key)
            }
        }

        let paused = !pausedClientBundles.isEmpty
            || !pausedTabKeys.isEmpty
            || !pausedSonosKeys.isEmpty
        DDLogDebug(
            "CommandRouter: pause-all playing=\(playingCount) "
                + "clients=\(pausedClientBundles.count)/\(failedClientBundles.count) "
                + "tabs=\(pausedTabKeys.count)/\(failedTabKeys.count) "
                + "sonos=\(pausedSonosKeys.count)/\(failedSonosKeys.count)"
        )
        if !failedClientBundles.isEmpty {
            DDLogDebug(
                "CommandRouter: pause-all failed clients=\(failedClientBundles.joined(separator: ", "))"
            )
        }
        if !failedTabKeys.isEmpty {
            DDLogDebug(
                "CommandRouter: pause-all failed tabs=\(failedTabKeys.joined(separator: ", "))"
            )
        }
        return paused
    }

    /// Pauses every other playing MediaRemote client through separate XPC
    /// transactions. Kept as the MediaRemote-only debug entry point; the
    /// automatic pause-all also covers unmatched bridge tabs and Sonos.
    @objc(pauseOthersExceptSelection:)
    func pauseOthers(except selection: BSActiveTab?) -> Bool {
        let excluded = selection?.activeTab.flatMap { mediaRemoteBundleIdentifier(for: $0) }
        return routing.pauseOthers(exceptBundleIdentifier: excluded) != nil
    }

    // MARK: - Direct commands

    private func isExcluded(client: NowPlayingClient) -> Bool {
        guard let bundleIdentifier = client.effectiveBundleIdentifier else {
            return false
        }
        return disabledAppBundleIDsProvider().contains(bundleIdentifier.lowercased())
    }

    private func isExcluded(bridge: BrowserBridgeTabAdapter) -> Bool {
        guard let host = ControllerIdentity.normalizedWebHost(
            from: bridge.bridgeTabSnapshot.url
        ) else {
            return false
        }
        return disabledWebHostsProvider().contains(host)
    }

    /// Runs one targeted MediaRemote command for an already known client.
    /// Used by the generic native adapter when it is called through
    /// `BSActiveTab` rather than through the selection-based router methods.
    func perform(command: RoutedCommand, client: NowPlayingClient) -> Bool {
        performDetailed(command: command, client: client).delivered
    }

    /// Detailed native delivery: the same guards and logs as
    /// `perform(command:client:)`, plus the track-change classification for
    /// next/previous. A successful `.track` plan is `.trackChange` (the
    /// player publishes a new track); a successful skip/seek plan is `.other`.
    private func performDetailed(
        command: RoutedCommand,
        client: NowPlayingClient
    ) -> TrackDelivery {
        guard !isExcluded(client: client) else {
            DDLogDebug(
                "CommandRouter: excluded native client; command ignored"
            )
            return .failed
        }
        guard routing.targetedCommandsAvailable else {
            DDLogDebug(
                "CommandRouter: transport=system command=\(routedCommandName(for: command)) "
                    + "result=unavailable reason=targeted-commands-unavailable"
            )
            return .failed
        }
        guard let bundleIdentifier = client.effectiveBundleIdentifier else {
            return .failed
        }
        guard let plan = Self.mediaRemotePlan(for: command, client: client) else {
            DDLogDebug(
                "CommandRouter: transport=system command=\(routedCommandName(for: command)) "
                    + "target=\(bundleIdentifier) result=unavailable "
                    + "reason=unsupported available=\(availableCommands(client))"
            )
            return .failed
        }
        guard send(
            plan: plan,
            client: client,
            bundleIdentifier: bundleIdentifier,
            source: "native"
        ) else {
            return .failed
        }
        return plan.kind == .track
            ? .trackChange(bundleIdentifier: bundleIdentifier)
            : .other
    }

    /// Explicit pause for the generic native adapter. A paused client is
    /// already in the desired state and does not need a transaction. When the
    /// client cannot pause directly but exposes `TogglePlayPause`, the toggle is
    /// safe because the client is playing.
    func performPause(for client: NowPlayingClient) -> Bool {
        guard !isExcluded(client: client) else {
            return false
        }
        guard routing.targetedCommandsAvailable else {
            return false
        }
        guard let bundleIdentifier = client.effectiveBundleIdentifier else {
            return false
        }
        guard client.isPlaying else {
            return true
        }
        guard let plan = Self.pausePlan(for: client) else {
            DDLogDebug(
                "CommandRouter: transport=system command=pause target=\(bundleIdentifier) "
                    + "result=unavailable reason=unsupported"
            )
            return false
        }
        return send(plan: plan, client: client, bundleIdentifier: bundleIdentifier, source: "pause")
    }

    // MARK: - Browser command validation

    private func bridgeCommandContext(
        for bridge: BrowserBridgeTabAdapter
    ) -> (instance: BrowserBridgeInstance, tab: BrowserBridgeTab)? {
        if let instance = bridgeRouting.activeInstances.first(
            where: { $0.instanceId == bridge.bridgeInstanceId }
        ),
           let tab = instance.tabs.first(where: { $0.tabId == bridge.bridgeTabId }) {
            return (instance, tab)
        }
        return (bridge.bridgeInstanceSnapshot, bridge.bridgeTabSnapshot)
    }

    private func bestBrowserClient(
        bundleIdentifier: String,
        clients: [NowPlayingClient]
    ) -> NowPlayingClient? {
        let target = bundleIdentifier.lowercased()
        let matches = clients.filter {
            ($0.effectiveBundleIdentifier ?? "").lowercased() == target
        }
        return matches.max { left, right in
            clientScore(left) < clientScore(right)
        }
    }

    private func clientScore(_ client: NowPlayingClient) -> Int {
        var score = 0
        if client.isPlaying {
            score += 4
        }
        if client.title != nil {
            score += 2
        }
        if !client.supportedCommands.isEmpty {
            score += 1
        }
        return score
    }

    /// Command-time System First gate for browser tabs.
    ///
    /// The cached adapter match is not enough: MediaRemote can move its browser
    /// client to another playing tab between selection and the command. This
    /// re-reads the live clients, re-resolves the selected tab through the same
    /// `BrowserTargetResolver` path, and requires the resolver and the browser's
    /// currently exposed client to agree with the cached client.
    private func validatedSystemClient(
        for bridge: BrowserBridgeTabAdapter,
        cachedClient: NowPlayingClient
    ) -> NowPlayingClient? {
        guard let context = bridgeCommandContext(for: bridge) else {
            DDLogDebug(
                "CommandRouter: transport=system skipped reason=client-mismatch "
                    + "selected=\(bridge.bridgeIdentityKey)|\(cachedClient.sourceIdentifier) "
                    + "current=no-context; trying page"
            )
            return nil
        }

        let now = Date()
        let clients = routing.clients(forceRefresh: true)
        let resolved = BrowserTargetResolver.resolveClient(
            instance: context.instance,
            tab: context.tab,
            clients: clients,
            now: now
        )
        let current = bestBrowserClient(
            bundleIdentifier: bridge.bridgeBrowserBundleIdentifier,
            clients: clients
        )
        let currentDescription = current.map {
            "\($0.sourceIdentifier)|\($0.title ?? "untitled")|playing=\($0.isPlaying)"
        } ?? "none"
        let resolvedDescription = resolved.map {
            "\($0.sourceIdentifier)|\($0.title ?? "untitled")"
        } ?? "none"

        guard let resolved,
              let current,
              resolved.sourceIdentifier == cachedClient.sourceIdentifier,
              current.sourceIdentifier == cachedClient.sourceIdentifier
        else {
            DDLogDebug(
                "CommandRouter: transport=system skipped reason=client-mismatch "
                    + "selected=\(bridge.bridgeIdentityKey)|\(cachedClient.sourceIdentifier) "
                    + "resolved=\(resolvedDescription) current=\(currentDescription); trying page"
            )
            return nil
        }

        DDLogDebug(
            "CommandRouter: client-check selected=\(bridge.bridgeIdentityKey)|"
                + "\(cachedClient.sourceIdentifier) current=\(currentDescription) result=match"
        )
        return resolved
    }

    /// Post-command state check for a browser toggle/pause/resume. A successful
    /// MediaRemote transaction only means Safari accepted the command; it does
    /// not prove the selected tab changed. The live client is re-resolved after
    /// a short settle window.
    private func verifyBrowserState(
        bridge: BrowserBridgeTabAdapter,
        expectedPlaying: Bool,
        attempts: Int = 2
    ) -> (matched: Bool, detail: String) {
        var detail = "no-context"
        for attempt in 0..<attempts {
            if attempt > 0 {
                Thread.sleep(forTimeInterval: 0.35)
            }
            guard let context = bridgeCommandContext(for: bridge) else {
                detail = "no-context"
                continue
            }
            let now = Date()
            let clients = routing.clients(forceRefresh: true)
            guard let client = BrowserTargetResolver.resolveClient(
                instance: context.instance,
                tab: context.tab,
                clients: clients,
                now: now
            ) else {
                detail = "client-mismatch"
                continue
            }
            detail = "\(client.sourceIdentifier)|\(client.title ?? "untitled") "
                + "|playing=\(client.isPlaying)"
            if client.isPlaying == expectedPlaying {
                return (true, detail)
            }
        }
        return (false, detail)
    }

    /// Runs a command for the selected bridge tab.
    ///
    /// The confidently matched system client is tried first, regardless of the
    /// tab's playback state. The bridge page command runs only when the match is
    /// missing/ambiguous, targeted commands are unavailable, the live client no
    /// longer corresponds to the selected tab, the client does not expose the
    /// command, the targeted transaction fails, or a toggle/pause does not
    /// change the selected tab's state.
    func perform(command: RoutedCommand, bridge: BrowserBridgeTabAdapter) -> Bool {
        performDetailed(command: command, bridge: bridge).delivered
    }

    /// Detailed bridge delivery: the same System First logic, guards and logs
    /// as `perform(command:bridge:)`, plus the track-change classification
    /// for next/previous. A successful system `.track` plan is `.trackChange`
    /// (the player publishes a new track); a successful system skip plan or a
    /// delivered page command is `.other`.
    private func performDetailed(
        command: RoutedCommand,
        bridge: BrowserBridgeTabAdapter
    ) -> TrackDelivery {
        guard !isExcluded(bridge: bridge) else {
            DDLogDebug(
                "CommandRouter: excluded web controller; command ignored"
            )
            return .failed
        }
        let cachedClient = bridge.systemClient
        var systemClient: NowPlayingClient?
        var plan: MediaRemotePlan?

        if let cachedClient {
            if routing.targetedCommandsAvailable {
                systemClient = validatedSystemClient(
                    for: bridge,
                    cachedClient: cachedClient
                )
                if let systemClient {
                    plan = Self.mediaRemotePlan(for: command, client: systemClient)
                }
            } else {
                DDLogDebug(
                    "CommandRouter: transport=system command=\(routedCommandName(for: command)) "
                        + "result=unavailable reason=targeted-commands-unavailable; trying page"
                )
            }
        } else {
            DDLogDebug(
                "CommandRouter: transport=system command=\(routedCommandName(for: command)) "
                    + "result=unavailable reason=no-confident-match; trying page"
            )
        }

        let offsetClient = systemClient ?? cachedClient
        let offsetPlan = plan ?? offsetClient.flatMap {
            Self.mediaRemotePlan(for: command, client: $0)
        }
        let pageOffset = pageSeekOffset(
            for: command,
            client: offsetClient,
            plan: offsetPlan
        )

        if let systemClient, let bundleIdentifier = systemClient.effectiveBundleIdentifier {
            if let plan {
                let wasPlaying = systemClient.isPlaying
                if send(
                    plan: plan,
                    client: systemClient,
                    bundleIdentifier: bundleIdentifier,
                    source: "bridge tab \(bridge.bridgeTabId)"
                ) {
                    guard command == .toggle else {
                        return plan.kind == .track
                            ? .trackChange(bundleIdentifier: bundleIdentifier)
                            : .other
                    }
                    let expectedPlaying = !wasPlaying
                    let check = verifyBrowserState(
                        bridge: bridge,
                        expectedPlaying: expectedPlaying
                    )
                    DDLogDebug(
                        "CommandRouter: post-check command=toggle "
                            + "expected=\(expectedPlaying) selected=\(bridge.bridgeIdentityKey) "
                            + "current=\(check.detail) "
                            + "result=\(check.matched ? "match" : "unchanged")"
                    )
                    if check.matched {
                        return .other
                    }
                    DDLogDebug(
                        "CommandRouter: transport=system command=toggle "
                            + "result=state-unchanged selected=\(bridge.bridgeIdentityKey); "
                            + "trying page"
                    )
                    let pageRetry = sendBridgeCommand(
                        named: "toggle",
                        bridge: bridge,
                        offset: pageOffset
                    )
                    DDLogDebug(
                        "CommandRouter: transport=page-retry command=toggle "
                            + "target=\(bridge.bridgeInstanceId)#\(bridge.bridgeTabId) "
                            + "offset=\(pageOffset.map { String($0) } ?? "default") "
                            + "result=\(pageRetry)"
                    )
                    if pageRetry {
                        let pageCheck = verifyBrowserState(
                            bridge: bridge,
                            expectedPlaying: expectedPlaying
                        )
                        DDLogDebug(
                            "CommandRouter: post-check transport=page command=toggle "
                                + "expected=\(expectedPlaying) current=\(pageCheck.detail) "
                                + "result=\(pageCheck.matched ? "match" : "unchanged")"
                        )
                    }
                    return pageRetry ? .other : .failed
                }
                DDLogDebug(
                    "CommandRouter: transport=system command=\(routedCommandName(for: command)) "
                        + "target=\(bundleIdentifier) result=failed; trying page"
                )
            } else {
                DDLogDebug(
                    "CommandRouter: transport=system command=\(routedCommandName(for: command)) "
                        + "target=\(bundleIdentifier) result=unavailable "
                        + "reason=unsupported available=\(availableCommands(systemClient))"
                )
            }
        }

        guard let pageCommand = bridgeCommandName(for: command) else {
            return .failed
        }
        let sent = sendBridgeCommand(named: pageCommand, bridge: bridge, offset: pageOffset)
        DDLogDebug(
            "CommandRouter: transport=page command=\(routedCommandName(for: command)) "
                + "target=\(bridge.bridgeInstanceId)#\(bridge.bridgeTabId) "
                + "offset=\(pageOffset.map { String($0) } ?? "default") result=\(sent)"
        )
        return sent ? .other : .failed
    }

    /// Explicit pause for the bridge tab. The live matched client is targeted
    /// first; the page `pause` is the fallback for an unmatched tab, a client
    /// mismatch, an unsupported Pause command, a failed transaction, or a
    /// transaction that leaves the selected tab playing.
    func performPause(for bridge: BrowserBridgeTabAdapter) -> Bool {
        guard !isExcluded(bridge: bridge) else {
            return false
        }
        if let cachedClient = bridge.systemClient, routing.targetedCommandsAvailable {
            if let client = validatedSystemClient(
                for: bridge,
                cachedClient: cachedClient
            ), let bundleIdentifier = client.effectiveBundleIdentifier {
                if performPause(for: client) {
                    let check = verifyBrowserState(
                        bridge: bridge,
                        expectedPlaying: false
                    )
                    DDLogDebug(
                        "CommandRouter: post-check command=pause expected=false "
                            + "selected=\(bridge.bridgeIdentityKey) current=\(check.detail) "
                            + "result=\(check.matched ? "match" : "unchanged")"
                    )
                    if check.matched {
                        DDLogDebug(
                            "CommandRouter: transport=system command=pause "
                                + "target=\(bundleIdentifier) tab=\(bridge.bridgeTabId) "
                                + "result=success"
                        )
                        return true
                    }
                    DDLogDebug(
                        "CommandRouter: transport=system command=pause "
                            + "result=state-unchanged selected=\(bridge.bridgeIdentityKey); "
                            + "trying page"
                    )
                    let pageRetry = sendBridgeCommand(named: "pause", bridge: bridge)
                    DDLogDebug(
                        "CommandRouter: transport=page-retry command=pause "
                            + "target=\(bridge.bridgeInstanceId)#\(bridge.bridgeTabId) "
                            + "result=\(pageRetry)"
                    )
                    if pageRetry {
                        let pageCheck = verifyBrowserState(
                            bridge: bridge,
                            expectedPlaying: false
                        )
                        DDLogDebug(
                            "CommandRouter: post-check transport=page command=pause "
                                + "current=\(pageCheck.detail) "
                                + "result=\(pageCheck.matched ? "match" : "unchanged")"
                        )
                    }
                    return pageRetry
                }
                DDLogDebug(
                    "CommandRouter: transport=system command=pause "
                        + "target=\(bundleIdentifier) tab=\(bridge.bridgeTabId) "
                        + "result=unavailable; trying page"
                )
            }
        } else if bridge.systemClient != nil {
            DDLogDebug(
                "CommandRouter: transport=system command=pause "
                    + "result=unavailable reason=targeted-commands-unavailable; trying page"
            )
        }

        let sent = sendBridgeCommand(named: "pause", bridge: bridge)
        DDLogDebug(
            "CommandRouter: transport=page command=pause "
                + "target=\(bridge.bridgeInstanceId)#\(bridge.bridgeTabId) result=\(sent)"
        )
        return sent
    }

    // MARK: - Routing

    private func route(tab: TabAdapter, command: RoutedCommand) -> Bool {
        if let bridge = tab as? BrowserBridgeTabAdapter {
            return perform(command: command, bridge: bridge)
        }

        if let native = tab as? NowPlayingNativeTabAdapter {
            return perform(command: command, client: native.currentClient)
        }

        return false
    }

    private func sendBridgeCommand(
        named name: String,
        bridge: BrowserBridgeTabAdapter,
        offset: Double? = nil
    ) -> Bool {
        guard bridgeRouting.hasActiveInstance(bridge.bridgeInstanceId) else {
            return false
        }

        let semaphore = DispatchSemaphore(value: 0)
        var success = false
        bridgeRouting.sendCommand(
            instanceId: bridge.bridgeInstanceId,
            tabId: bridge.bridgeTabId,
            command: name,
            position: nil,
            offset: offset
        ) { result in
            success = result
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 3.5)

        if success {
            DDLogInfo("CommandRouter: bridge \(name) sent to tab \(bridge.bridgeTabId)")
        }
        return success
    }

    private func sendBridgeCommand(named name: String, bridge: BrowserPlayer) -> Bool {
        guard bridgeRouting.hasActiveInstance(bridge.instance.instanceId) else {
            return false
        }

        let semaphore = DispatchSemaphore(value: 0)
        var success = false
        bridgeRouting.sendCommand(
            instanceId: bridge.instance.instanceId,
            tabId: bridge.tab.tabId,
            command: name,
            position: nil,
            offset: nil
        ) { result in
            success = result
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 3.5)
        return success
    }

    private func bridgeCommandName(for command: RoutedCommand) -> String? {
        switch command {
        case .toggle:
            return "toggle"
        case .next:
            return "next"
        case .previous:
            return "previous"
        case .favorite:
            return nil
        }
    }

    private func routedCommandName(for command: RoutedCommand) -> String {
        switch command {
        case .toggle:
            return "toggle"
        case .next:
            return "next"
        case .previous:
            return "previous"
        case .favorite:
            return "favorite"
        }
    }

    /// Sends one plan. `SeekToPlaybackPosition` is recognized as a supported
    /// system seek but cannot carry a position through the current targeted
    /// transaction; it deliberately falls through to the page seek with the
    /// client's preferred interval.
    private func send(
        plan: MediaRemotePlan,
        client: NowPlayingClient,
        bundleIdentifier: String,
        source: String
    ) -> Bool {
        guard routing.targetedCommandsAvailable else {
            return false
        }
        guard plan.kind != .seekToPlaybackPosition else {
            DDLogDebug(
                "CommandRouter: transport=system command=\(plan.name ?? "seek") "
                    + "target=\(bundleIdentifier) result=unavailable "
                    + "reason=seek-position-payload-unsupported"
            )
            return false
        }

        let commandName = plan.name ?? "unnamed"
        DDLogInfo(
            "CommandRouter: \(routedCommandName(forPlan: plan)) -> MediaRemote "
                + "\(plan.identifier) (\(commandName)) on \(bundleIdentifier) "
                + "source=\(source)"
        )
        let sent = sendMediaRemoteCommand(plan.identifier, to: bundleIdentifier)
        DDLogDebug(
            "CommandRouter: transport=system command=\(routedCommandName(forPlan: plan)) "
                + "target=\(bundleIdentifier) action=\(commandName) "
                + "id=\(plan.identifier) interval=\(plan.preferredInterval.map { String($0) } ?? "none") "
                + "result=\(sent ? "success" : "failure")"
        )
        return sent
    }

    private func routedCommandName(forPlan plan: MediaRemotePlan) -> String {
        switch plan.kind {
        case .transport:
            return plan.name == "Pause" ? "pause" : "toggle"
        case .track:
            let isPrevious = plan.identifier == MediaCommand.previousTrack
                || plan.name?.lowercased().contains("previous") == true
            return isPrevious ? "previous" : "next"
        case .skip, .seekToPlaybackPosition:
            let isPrevious = plan.identifier == MediaCommand.skipBackward
                || plan.identifier == MediaCommand.goBackFifteenSeconds
                || plan.name?.lowercased().contains("back") == true
            return isPrevious ? "previous" : "next"
        case .favorite:
            return "favorite"
        }
    }

    private func availableCommands(_ client: NowPlayingClient) -> String {
        let commands = client.supportedCommands
            .filter { $0.enabled }
            .map { "\($0.identifier):\($0.name ?? "unnamed")" }
        return commands.isEmpty ? "none" : commands.joined(separator: ", ")
    }

    private func sendMediaRemoteCommand(
        _ commandIdentifier: Int,
        to bundleIdentifier: String
    ) -> Bool {
        guard routing.targetedCommandsAvailable else {
            return false
        }

        guard let result = routing.sendCommand(
            commandIdentifier,
            to: bundleIdentifier,
            hold: 0.25
        ) else {
            DDLogInfo(
                "CommandRouter: MediaRemote command \(commandIdentifier) to "
                    + "\(bundleIdentifier) failed"
            )
            return false
        }

        DDLogInfo(
            "CommandRouter: MediaRemote command \(commandIdentifier) to "
                + "\(bundleIdentifier) sent=\(result.sent) elected=\(result.elected)"
        )
        return result.sent && result.elected
    }

    // MARK: - Command plans

    /// Chooses the targeted MediaRemote action for a command.
    ///
    /// Next/Previous precedence:
    /// 1. `NextTrack` / `PreviousTrack` when enabled;
    /// 2. otherwise a skip or seek command (`SkipForward`, `SkipBackward`,
    ///    `SkipFifteenSeconds`, `GoBackFifteenSeconds`,
    ///    `SeekToPlaybackPosition`).
    ///
    /// Track switching wins when both kinds are available. The preferred
    /// interval from the skip command's options is carried in the plan for the
    /// page fallback and diagnostics.
    static func mediaRemotePlan(
        for command: RoutedCommand,
        client: NowPlayingClient
    ) -> MediaRemotePlan? {
        switch command {
        case .toggle:
            if let identifier = client.commandIdentifier(named: "TogglePlayPause"),
               client.supportsCommand(identifier: identifier) != false {
                return MediaRemotePlan(
                    identifier: identifier,
                    name: reportedName(identifier, client: client) ?? "TogglePlayPause",
                    kind: .transport,
                    preferredInterval: nil
                )
            }
            let fallback = client.isPlaying ? MediaCommand.pause : MediaCommand.play
            if client.supportsCommand(identifier: fallback) != false {
                return MediaRemotePlan(
                    identifier: fallback,
                    name: reportedName(fallback, client: client)
                        ?? (client.isPlaying ? "Pause" : "Play"),
                    kind: .transport,
                    preferredInterval: nil
                )
            }
            return nil
        case .next:
            if let identifier = enabledCommand(
                client,
                names: ["NextTrack"],
                fallback: MediaCommand.nextTrack
            ) {
                return MediaRemotePlan(
                    identifier: identifier,
                    name: reportedName(identifier, client: client) ?? "NextTrack",
                    kind: .track,
                    preferredInterval: client.preferredSeekInterval(forward: true)
                )
            }
            return seekPlan(for: client, forward: true)
        case .previous:
            if let identifier = enabledCommand(
                client,
                names: ["PreviousTrack"],
                fallback: MediaCommand.previousTrack
            ) {
                return MediaRemotePlan(
                    identifier: identifier,
                    name: reportedName(identifier, client: client) ?? "PreviousTrack",
                    kind: .track,
                    preferredInterval: client.preferredSeekInterval(forward: false)
                )
            }
            return seekPlan(for: client, forward: false)
        case .favorite:
            guard let identifier = client.commandIdentifier(named: "LikeTrack") else {
                return nil
            }
            guard client.supportsCommand(identifier: identifier) != false else {
                return nil
            }
            return MediaRemotePlan(
                identifier: identifier,
                name: "LikeTrack",
                kind: .favorite,
                preferredInterval: nil
            )
        }
    }

    /// Explicit pause plan. `Pause` is the direct command; when it is not
    /// exposed, `TogglePlayPause` is safe because the client is playing.
    static func pausePlan(for client: NowPlayingClient) -> MediaRemotePlan? {
        if let identifier = client.commandIdentifier(named: "Pause") {
            return MediaRemotePlan(
                identifier: identifier,
                name: "Pause",
                kind: .transport,
                preferredInterval: nil
            )
        }
        if client.supportsCommand(identifier: MediaCommand.pause) != false {
            return MediaRemotePlan(
                identifier: MediaCommand.pause,
                name: reportedName(MediaCommand.pause, client: client) ?? "Pause",
                kind: .transport,
                preferredInterval: nil
            )
        }
        if let identifier = client.commandIdentifier(named: "TogglePlayPause") {
            return MediaRemotePlan(
                identifier: identifier,
                name: "TogglePlayPause",
                kind: .transport,
                preferredInterval: nil
            )
        }
        return nil
    }

    private static func seekPlan(
        for client: NowPlayingClient,
        forward: Bool
    ) -> MediaRemotePlan? {
        let skipNames = forward
            ? ["SkipForward", "SkipForward15Seconds"]
            : ["SkipBackward", "SkipBackward15Seconds"]
        let skipFallback = forward ? MediaCommand.skipForward : MediaCommand.skipBackward
        if let identifier = enabledCommand(client, names: skipNames, fallback: skipFallback) {
            let command = command(identifier, client: client)
            return MediaRemotePlan(
                identifier: identifier,
                name: command?.name ?? (forward ? "SkipForward" : "SkipBackward"),
                kind: .skip,
                preferredInterval: command?.preferredInterval
                    ?? client.preferredSeekInterval(forward: forward)
            )
        }

        let fixedNames = forward
            ? ["SkipFifteenSeconds"]
            : ["GoBackFifteenSeconds"]
        let fixedFallback = forward
            ? MediaCommand.skipFifteenSeconds
            : MediaCommand.goBackFifteenSeconds
        if let identifier = enabledCommand(client, names: fixedNames, fallback: fixedFallback) {
            let command = command(identifier, client: client)
            return MediaRemotePlan(
                identifier: identifier,
                name: command?.name ?? (forward ? "SkipFifteenSeconds" : "GoBackFifteenSeconds"),
                kind: .skip,
                preferredInterval: command?.preferredInterval ?? 15
            )
        }

        if let identifier = enabledCommand(
            client,
            names: ["SeekToPlaybackPosition"],
            fallback: MediaCommand.seekToPlaybackPosition
        ) {
            let command = command(identifier, client: client)
            return MediaRemotePlan(
                identifier: identifier,
                name: command?.name ?? "SeekToPlaybackPosition",
                kind: .seekToPlaybackPosition,
                preferredInterval: command?.preferredInterval
                    ?? client.preferredSeekInterval(forward: forward)
            )
        }
        return nil
    }

    /// Prefers a command identifier reported by name and falls back to the
    /// stable MediaRemote number when the client does not enumerate commands.
    /// `nil` means the client positively reported that the command is disabled.
    private static func enabledCommand(
        _ client: NowPlayingClient,
        names: [String],
        fallback: Int
    ) -> Int? {
        for name in names {
            if let identifier = client.commandIdentifier(named: name),
               client.supportsCommand(identifier: identifier) != false {
                return identifier
            }
        }
        return client.supportsCommand(identifier: fallback) == false ? nil : fallback
    }

    private static func command(_ identifier: Int, client: NowPlayingClient) -> NowPlayingCommand? {
        client.supportedCommands.first { $0.identifier == identifier }
    }

    private static func reportedName(_ identifier: Int, client: NowPlayingClient) -> String? {
        command(identifier, client: client)?.name
    }

    private func pageSeekOffset(
        for command: RoutedCommand,
        client: NowPlayingClient?,
        plan: MediaRemotePlan?
    ) -> Double? {
        switch command {
        case .next:
            return plan?.preferredInterval ?? client?.preferredSeekInterval(forward: true)
        case .previous:
            return plan?.preferredInterval ?? client?.preferredSeekInterval(forward: false)
        case .toggle, .favorite:
            return nil
        }
    }

    // MARK: - Pause-all inventory

    private func makeBrowserPlayers(
        clients: [NowPlayingClient],
        now: Date,
        disabledWebHosts: Set<String>
    ) -> [BrowserPlayer] {
        let disabledHosts = Set(disabledWebHosts.map { $0.lowercased() })
        var players: [BrowserPlayer] = []
        for instance in bridgeRouting.activeInstances {
            let age = now.timeIntervalSince(instance.lastUpdatedAt)
            guard age >= -2, age <= Self.maximumBridgeInstanceAge else {
                continue
            }
            for tab in instance.tabs where tab.mediaTitle != nil {
                if let host = ControllerIdentity.normalizedWebHost(from: tab.url),
                   disabledHosts.contains(host) {
                    continue
                }
                let client = BrowserTargetResolver.resolveClient(
                    instance: instance,
                    tab: tab,
                    clients: clients,
                    now: now
                )
                players.append(
                    BrowserPlayer(instance: instance, tab: tab, client: client)
                )
            }
        }
        return players
    }

    private func pauseExclusions(for selection: BSActiveTab?) -> PauseExclusions {
        var exclusions = PauseExclusions()
        guard let tab = selection?.activeTab else {
            return exclusions
        }
        if let bridge = tab as? BrowserBridgeTabAdapter {
            exclusions.bridgeTabKey = "\(bridge.bridgeInstanceId)#\(bridge.bridgeTabId)"
            if let client = bridge.systemClient {
                exclusions.clientIdentifiers.insert(client.sourceIdentifier)
                if let bundle = client.effectiveBundleIdentifier {
                    exclusions.bundleIdentifiers.insert(bundle.lowercased())
                }
            } else {
                // Without a confident match the browser's client could still be
                // this selected tab; do not pause it through MediaRemote.
                exclusions.bundleIdentifiers.insert(
                    bridge.bridgeBrowserBundleIdentifier.lowercased()
                )
            }
        } else if let native = tab as? NowPlayingNativeTabAdapter {
            let client = native.currentClient
            exclusions.clientIdentifiers.insert(client.sourceIdentifier)
            if let bundle = client.effectiveBundleIdentifier {
                exclusions.bundleIdentifiers.insert(bundle.lowercased())
            }
        } else if let sonos = tab as? SonosTabAdapter {
            exclusions.sonosKey = sonos.key()
        }
        return exclusions
    }

    private func playerKey(for tab: TabAdapter) -> String? {
        if let bridge = tab as? BrowserBridgeTabAdapter {
            return "\(bridge.bridgeInstanceId)#\(bridge.bridgeTabId)"
        }
        if let native = tab as? NowPlayingNativeTabAdapter {
            return "native#\(native.currentClient.sourceIdentifier)"
        }
        if let sonos = tab as? SonosTabAdapter {
            return "sonos#\(sonos.key() ?? "")"
        }
        return tab.key()
    }

    private static func liveSonosTabs() -> [TabAdapter] {
        guard UserDefaults.standard.bool(forKey: "SonosSupport") else {
            return []
        }
        return SonosRoomsController.singleton.tabs
    }

    private func mediaRemoteBundleIdentifier(for tab: TabAdapter) -> String? {
        if let bridge = tab as? BrowserBridgeTabAdapter {
            return bridge.bridgeBrowserBundleIdentifier
        }
        if let native = tab as? NowPlayingNativeTabAdapter {
            return native.currentClient.effectiveBundleIdentifier
        }
        return nil
    }

    // MARK: - Notifications

    private func notifyToggle(tab: TabAdapter, selection: BSActiveTab) {
        var shouldNotify = false
        let exception = tryBlock {
            shouldNotify = tab.showNotifications()
                && alwaysShowNotification()
                && !tab.frontmost()
        }
        if exception == nil && shouldNotify {
            _ = tryBlock { selection.showNotification() }
        }
    }

    private func notifyTrackChange(tab: TabAdapter, selection: BSActiveTab) {
        _ = tryBlock {
            if tab.showNotifications() && alwaysShowNotification() && !tab.frontmost() {
                selection.showNotificationDelayed(usingFallback: false)
            }
        }
    }

    private func notifyFavorite(tab: TabAdapter, selection: BSActiveTab) {
        var shouldNotify = false
        let exception = tryBlock {
            shouldNotify = tab.showNotifications()
                && tab.trackInfo()?.favorited != nil
        }
        if exception == nil && shouldNotify {
            _ = tryBlock { selection.showNotificationDelayed(usingFallback: false) }
        }
    }
}
