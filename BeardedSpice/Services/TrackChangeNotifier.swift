//
//  TrackChangeNotifier.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import Foundation

/// Player-specific way of watching a track change after next/previous.
enum TrackChangeStrategy {
    /// MediaRemote player (native client or matched bridge tab): the XPC
    /// service streams the now playing adapter and the watch window bounds
    /// the wait.
    case mediaRemote(bundleIdentifier: String)
    /// Sonos room: the adapter's lightweight identity read is polled.
    case sonos(SonosTabAdapter)
}

/// External operations the track-change notifier needs. The live
/// implementation talks to the XPC controller, the adapters and `BSActiveTab`;
/// unit tests inject fakes.
protocol TrackChangeServices {
    /// Starts or extends the XPC watch window for a MediaRemote bundle.
    func startTrackWatch(bundleIdentifier: String, deadlineSeconds: TimeInterval)

    /// The cheap in-memory watch state, or nil when unavailable.
    func readTrackWatchState(bundleIdentifier: String) -> NowPlayingTrackWatchState?

    /// A forced MediaRemote snapshot's client for the bundle, or nil.
    func forcedClient(bundleIdentifier: String) -> NowPlayingClient?

    /// The lightweight Sonos identity read (bounded), or nil.
    func sonosTrackIdentity(_ adapter: SonosTabAdapter) -> String?

    /// Refreshes the selected adapter's data before the notification.
    func refreshAdapter(tab: TabAdapter, client: NowPlayingClient?)

    /// Shows the track notification now through `BSActiveTab`.
    func showNotification(selection: BSActiveTab)
}

/// The live service operations: XPC watch reads, forced snapshots, the
/// adapter refresh and the existing `BSActiveTab` notification path.
struct LiveTrackChangeServices: TrackChangeServices {

    func startTrackWatch(bundleIdentifier: String, deadlineSeconds: TimeInterval) {
        NowPlayingCoordinator.startTrackWatch(
            bundleIdentifier: bundleIdentifier,
            deadlineSeconds: deadlineSeconds
        )
    }

    func readTrackWatchState(bundleIdentifier: String) -> NowPlayingTrackWatchState? {
        NowPlayingCoordinator.trackWatchState(bundleIdentifier: bundleIdentifier)
    }

    func forcedClient(bundleIdentifier: String) -> NowPlayingClient? {
        NowPlayingCoordinator.client(matching: bundleIdentifier, forceRefresh: true)
    }

    func sonosTrackIdentity(_ adapter: SonosTabAdapter) -> String? {
        adapter.trackIdentity()
    }

    func refreshAdapter(tab: TabAdapter, client: NowPlayingClient?) {
        TrackChangeAdapterRefresher.refresh(tab: tab, client: client)
    }

    func showNotification(selection: BSActiveTab) {
        selection.showNotificationNow(usingFallback: false)
    }
}

/// Refreshes the selected adapter's data from a fresh MediaRemote client so
/// the notification shows the NEW track instead of the cached one.
///
/// - Native players take the fresh client directly.
/// - Matched bridge tabs re-resolve through the same `BrowserTargetResolver`
///   path the player-list refresh uses, so a client that moved to another tab
///   is never paired with this tab. An ambiguous or missing re-resolution
///   keeps the existing match.
/// - Sonos `trackInfo` is live; nothing to refresh.
///
/// Artwork relies on the existing bounded resolution inside `trackInfo`
/// (`NowPlayingArtworkResolver`); the notification never blocks on it.
enum TrackChangeAdapterRefresher {

    static func refresh(tab: TabAdapter, client: NowPlayingClient?) {
        if let native = tab as? NowPlayingNativeTabAdapter {
            guard let client else {
                return
            }
            native.update(client: client)
            DDLogDebug(
                "TrackChangeNotifier: refreshed native adapter "
                    + "bundle=\(client.effectiveBundleIdentifier ?? "unknown")"
            )
            return
        }

        if let bridge = tab as? BrowserBridgeTabAdapter {
            guard
                let instance = BrowserBridgeService.shared.activeInstances.first(
                    where: { $0.instanceId == bridge.bridgeInstanceId }
                ),
                let tabModel = instance.tabs.first(where: { $0.tabId == bridge.bridgeTabId }),
                let snapshot = NowPlayingCoordinator.snapshotSync(force: true)
            else {
                DDLogDebug(
                    "TrackChangeNotifier: bridge refresh skipped (no live context); "
                        + "keeping the existing match"
                )
                return
            }
            guard let resolved = BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tabModel,
                clients: snapshot.clients,
                now: Date()
            ) else {
                DDLogDebug(
                    "TrackChangeNotifier: bridge re-resolution failed; "
                        + "keeping the existing match"
                )
                return
            }
            bridge.update(
                instance: instance,
                tab: tabModel,
                systemClient: resolved
            )
            DDLogDebug(
                "TrackChangeNotifier: refreshed bridge adapter "
                    + "tab=\(bridge.bridgeTabId) client=\(resolved.sourceIdentifier)"
            )
        }
        // Sonos: trackInfo is live; nothing to refresh.
    }
}

/// The track-change notification scheduling the router performs for covered
/// commands. `TrackChangeNotifier` is the live implementation; unit tests
/// inject a recorder.
protocol TrackChangeNotifying {
    func schedule(
        selection: BSActiveTab,
        tab: TabAdapter,
        strategy: TrackChangeStrategy,
        baselineIdentity: String?
    )
}

/// Identity-aware track-change notification.
///
/// After a delivered next/previous command the router schedules a watch
/// instead of the fixed 2-second delay (`CHANGE_TRACK_DELAY` in
/// `BSActiveTab.h`). Slow players publish the new track to MediaRemote
/// seconds later, so a fixed delay shows the OLD track:
///
/// 1. `schedule` captures the baseline identity, restarts a 2-second
///    debounce and starts/extends the XPC stream watch window (MediaRemote
///    strategy) or nothing (Sonos: the adapter is polled directly).
/// 2. When the debounce fires, the current identity is read with a fresh
///    reader. Changed: refresh the adapter and show the notification.
///    Unchanged: wait until the deadline — the MediaRemote strategy polls
///    the watch state (~0.5 s) and falls back to forced snapshots (~1 s)
///    when the stream is dead, mismatched or unavailable; the Sonos strategy
///    polls the lightweight identity read (~1 s, `sonosPollInterval`).
/// 3. The first observed change wins (no stability wait); the adapter data
///    is refreshed before showing. On the deadline the notification shows
///    with the current data (show-on-timeout is decided behavior).
///
/// Rapid presses bump the generation: stale debounce items and wait loops
/// exit silently at their next check, and every press restarts the debounce
/// and extends the watch window.
///
/// All waiting runs on a dedicated serial queue; XPC/semaphore work never
/// runs on the main thread.
final class TrackChangeNotifier: TrackChangeNotifying {

    static let shared = TrackChangeNotifier()

    /// Mirrors `CHANGE_TRACK_DELAY` (`BSActiveTab.h`): the debounce before
    /// the first identity read.
    static let changeTrackDelay: TimeInterval = 2.0
    /// Bound for the whole watch window, measured from the last schedule.
    static let watchWindow: TimeInterval = 20.0
    /// Watch-state poll interval while the XPC stream watch runs.
    static let watchPollInterval: TimeInterval = 0.5
    /// Forced-snapshot poll interval used when the stream watch is not
    /// available (dead, mismatch, not started or unavailable).
    static let snapshotPollInterval: TimeInterval = 1.0
    /// Sonos identity poll interval. Half the MediaRemote watch poll: a
    /// struggling Sonos device gets fewer requests, and the extra 0.5 s of
    /// detection latency is acceptable inside the 20 s window.
    static let sonosPollInterval: TimeInterval = 1.0

    private struct PendingWatch {
        let generation: Int
        let selection: BSActiveTab
        let tab: TabAdapter
        let strategy: TrackChangeStrategy
        let baselineIdentity: String?
        let deadline: Date
    }

    private let lock = NSLock()
    private let queue = DispatchQueue(label: BS_BUNDLE_ID + ".track-change-notifier")
    private var generation = 0
    private var pending: PendingWatch?
    /// Queue-confined: only touched from work items on `queue`.
    private var debounceItem: DispatchWorkItem?

    private let changeTrackDelay: TimeInterval
    private let watchWindow: TimeInterval
    private let watchPollInterval: TimeInterval
    private let snapshotPollInterval: TimeInterval
    private let sonosPollInterval: TimeInterval
    private let services: TrackChangeServices

    init(
        changeTrackDelay: TimeInterval = TrackChangeNotifier.changeTrackDelay,
        watchWindow: TimeInterval = TrackChangeNotifier.watchWindow,
        watchPollInterval: TimeInterval = TrackChangeNotifier.watchPollInterval,
        snapshotPollInterval: TimeInterval = TrackChangeNotifier.snapshotPollInterval,
        sonosPollInterval: TimeInterval = TrackChangeNotifier.sonosPollInterval,
        services: TrackChangeServices = LiveTrackChangeServices()
    ) {
        self.changeTrackDelay = changeTrackDelay
        self.watchWindow = watchWindow
        self.watchPollInterval = watchPollInterval
        self.snapshotPollInterval = snapshotPollInterval
        self.sonosPollInterval = sonosPollInterval
        self.services = services
    }

    // MARK: - Scheduling

    /// Schedules the identity-aware notification for a delivered
    /// next/previous command.
    ///
    /// Bumps the generation (stale watches exit silently), captures the
    /// baseline and the deadline (last schedule + `watchWindow`), restarts
    /// the debounce and starts/extends the XPC watch window for the
    /// MediaRemote strategy.
    func schedule(
        selection: BSActiveTab,
        tab: TabAdapter,
        strategy: TrackChangeStrategy,
        baselineIdentity: String?
    ) {
        lock.lock()
        generation += 1
        let currentGeneration = generation
        pending = PendingWatch(
            generation: currentGeneration,
            selection: selection,
            tab: tab,
            strategy: strategy,
            baselineIdentity: baselineIdentity,
            deadline: Date().addingTimeInterval(watchWindow)
        )
        lock.unlock()

        // Start or extend the MediaRemote watch window right away so the
        // stream observes the change even before the debounce fires.
        if case .mediaRemote(let bundleIdentifier) = strategy {
            services.startTrackWatch(
                bundleIdentifier: bundleIdentifier,
                deadlineSeconds: watchWindow
            )
        }

        queue.async {
            self.lock.lock()
            guard self.generation == currentGeneration else {
                self.lock.unlock()
                return
            }
            self.lock.unlock()

            self.debounceItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.debounceFired(currentGeneration)
            }
            self.debounceItem = item
            self.queue.asyncAfter(
                deadline: .now() + self.changeTrackDelay,
                execute: item
            )
        }

        DDLogInfo(
            "TrackChangeNotifier: watch scheduled generation=\(currentGeneration) "
                + "baseline=\(NowPlayingTrackWatchController.describeIdentity(baselineIdentity))"
        )
    }

    // MARK: - Debounce

    private func debounceFired(_ firedGeneration: Int) {
        lock.lock()
        let isCurrent = generation == firedGeneration
        let pendingWatch = isCurrent ? pending : nil
        lock.unlock()
        guard isCurrent, let pendingWatch else {
            // A newer press replaced this watch; exit silently.
            return
        }

        // First identity read after the debounce: fast players have already
        // published the new track.
        if let current = readCurrentIdentity(pendingWatch),
           current != pendingWatch.baselineIdentity {
            handleChange(pendingWatch, source: "debounce")
            return
        }

        DDLogDebug(
            "TrackChangeNotifier: debounce fired, identity unchanged; "
                + "entering wait loop generation=\(firedGeneration)"
        )
        waitTick(pendingWatch, fallbackToSnapshots: false)
    }

    // MARK: - Wait loop

    private func waitTick(_ pendingWatch: PendingWatch, fallbackToSnapshots: Bool) {
        lock.lock()
        let isCurrent = generation == pendingWatch.generation
        lock.unlock()
        guard isCurrent else {
            // A newer press replaced this watch; exit silently.
            return
        }

        if Date() >= pendingWatch.deadline {
            handleTimeout(pendingWatch)
            return
        }

        switch pendingWatch.strategy {
        case .mediaRemote(let bundleIdentifier):
            if fallbackToSnapshots {
                // The stream watch is dead/mismatched/unavailable: poll
                // forced snapshots for the identity change.
                if let current = services.forcedClient(bundleIdentifier: bundleIdentifier)?
                    .trackIdentityKey,
                   current != pendingWatch.baselineIdentity {
                    handleChange(pendingWatch, source: "snapshot-fallback")
                    return
                }
                scheduleNextTick(
                    pendingWatch,
                    delay: snapshotPollInterval,
                    fallbackToSnapshots: true
                )
            } else {
                let watchState = services.readTrackWatchState(
                    bundleIdentifier: bundleIdentifier
                )
                switch watchState?.state {
                case .running:
                    if let observed = watchState?.trackIdentity,
                       observed != pendingWatch.baselineIdentity {
                        handleChange(pendingWatch, source: "watch")
                        return
                    }
                    scheduleNextTick(
                        pendingWatch,
                        delay: watchPollInterval,
                        fallbackToSnapshots: false
                    )
                case .dead, .mismatch, .notStarted, .none:
                    // dead/mismatch/not started/unavailable: fall back to
                    // forced snapshots.
                    scheduleNextTick(
                        pendingWatch,
                        delay: snapshotPollInterval,
                        fallbackToSnapshots: true
                    )
                }
            }

        case .sonos(let adapter):
            if let current = services.sonosTrackIdentity(adapter),
               current != pendingWatch.baselineIdentity {
                handleChange(pendingWatch, source: "sonos-poll")
                return
            }
            scheduleNextTick(
                pendingWatch,
                delay: sonosPollInterval,
                fallbackToSnapshots: false
            )
        }
    }

    private func scheduleNextTick(
        _ pendingWatch: PendingWatch,
        delay: TimeInterval,
        fallbackToSnapshots: Bool
    ) {
        let item = DispatchWorkItem { [weak self] in
            self?.waitTick(pendingWatch, fallbackToSnapshots: fallbackToSnapshots)
        }
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: - Outcomes

    /// The first observed change wins; no stability wait. The adapter data
    /// is refreshed before the notification shows.
    private func handleChange(_ pendingWatch: PendingWatch, source: String) {
        // A newer press may have replaced this watch between the observation
        // and this point; only the current generation notifies.
        lock.lock()
        let isCurrent = generation == pendingWatch.generation
        lock.unlock()
        guard isCurrent else {
            return
        }

        switch pendingWatch.strategy {
        case .mediaRemote(let bundleIdentifier):
            let client = services.forcedClient(bundleIdentifier: bundleIdentifier)
            services.refreshAdapter(tab: pendingWatch.tab, client: client)
            DDLogInfo(
                "TrackChangeNotifier: change source=\(source) "
                    + "bundle=\(bundleIdentifier) "
                    + "baseline=\(NowPlayingTrackWatchController.describeIdentity(pendingWatch.baselineIdentity)) "
                    + "current=\(NowPlayingTrackWatchController.describeIdentity(client?.trackIdentityKey))"
            )
        case .sonos:
            DDLogInfo(
                "TrackChangeNotifier: change source=\(source) "
                    + "sonos=\(pendingWatch.tab.key() ?? "unknown")"
            )
        }
        services.showNotification(selection: pendingWatch.selection)
    }

    /// Show-on-timeout is decided behavior: the player never published a
    /// change within the window, so the notification shows with the data the
    /// adapters already hold.
    private func handleTimeout(_ pendingWatch: PendingWatch) {
        lock.lock()
        let isCurrent = generation == pendingWatch.generation
        lock.unlock()
        guard isCurrent else {
            return
        }

        switch pendingWatch.strategy {
        case .mediaRemote(let bundleIdentifier):
            DDLogInfo(
                "TrackChangeNotifier: timeout bundle=\(bundleIdentifier) "
                    + "baseline=\(NowPlayingTrackWatchController.describeIdentity(pendingWatch.baselineIdentity)); "
                    + "showing current data"
            )
        case .sonos:
            DDLogInfo(
                "TrackChangeNotifier: timeout "
                    + "sonos=\(pendingWatch.tab.key() ?? "unknown"); showing current data"
            )
        }
        services.showNotification(selection: pendingWatch.selection)
    }

    // MARK: - Identity reads

    private func readCurrentIdentity(_ pendingWatch: PendingWatch) -> String? {
        switch pendingWatch.strategy {
        case .mediaRemote(let bundleIdentifier):
            return services.forcedClient(bundleIdentifier: bundleIdentifier)?.trackIdentityKey
        case .sonos(let adapter):
            return services.sonosTrackIdentity(adapter)
        }
    }
}
