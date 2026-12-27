//
//  TrackChangeNotifierTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Darwin
import XCTest

@testable import Beardie

/// Unit tests for the identity-aware track-change notifier with mocked
/// services: unchanged identity -> wait -> change -> notify with the
/// refreshed adapter; deadline -> show with current data; generation
/// cancellation on rapid presses; the debounce; the snapshot fallback.
final class TrackChangeNotifierTests: XCTestCase {

    // MARK: - Fakes

    private final class FakeTrackChangeServices: TrackChangeServices {
        private let lock = NSLock()
        private var startWatchCalls: [(bundle: String, deadlineSeconds: TimeInterval)] = []
        private var watchStateReadCount = 0
        private var forcedClientCallCount = 0
        private var sonosIdentityCallCount = 0
        private var refreshCalls: [(tab: TabAdapter, client: NowPlayingClient?)] = []
        private var notificationCount = 0

        /// Scripted watch state per read.
        var watchStateProvider: (Int) -> NowPlayingTrackWatchState? = { _ in nil }
        /// Scripted forced client per read.
        var forcedClientProvider: (Int) -> NowPlayingClient? = { _ in nil }
        /// Scripted Sonos identity per read.
        var sonosIdentityProvider: (Int) -> String? = { _ in nil }

        var startWatchCallsSnapshot: [(bundle: String, deadlineSeconds: TimeInterval)] {
            lock.lock()
            defer { lock.unlock() }
            return startWatchCalls
        }

        var watchStateReads: Int {
            lock.lock()
            defer { lock.unlock() }
            return watchStateReadCount
        }

        var refreshCallsSnapshot: [(tab: TabAdapter, client: NowPlayingClient?)] {
            lock.lock()
            defer { lock.unlock() }
            return refreshCalls
        }

        var notifications: Int {
            lock.lock()
            defer { lock.unlock() }
            return notificationCount
        }

        var sonosIdentityReads: Int {
            lock.lock()
            defer { lock.unlock() }
            return sonosIdentityCallCount
        }

        func startTrackWatch(bundleIdentifier: String, deadlineSeconds: TimeInterval) {
            lock.lock()
            startWatchCalls.append((bundleIdentifier, deadlineSeconds))
            lock.unlock()
        }

        func readTrackWatchState(bundleIdentifier: String) -> NowPlayingTrackWatchState? {
            lock.lock()
            watchStateReadCount += 1
            let read = watchStateReadCount
            lock.unlock()
            return watchStateProvider(read)
        }

        func forcedClient(bundleIdentifier: String) -> NowPlayingClient? {
            lock.lock()
            forcedClientCallCount += 1
            let read = forcedClientCallCount
            lock.unlock()
            return forcedClientProvider(read)
        }

        func sonosTrackIdentity(_ adapter: SonosTabAdapter) -> String? {
            lock.lock()
            sonosIdentityCallCount += 1
            let read = sonosIdentityCallCount
            lock.unlock()
            return sonosIdentityProvider(read)
        }

        func refreshAdapter(tab: TabAdapter, client: NowPlayingClient?) {
            lock.lock()
            refreshCalls.append((tab, client))
            lock.unlock()
        }

        func showNotification(selection: BSActiveTab) {
            lock.lock()
            notificationCount += 1
            lock.unlock()
        }
    }

    private func makeNotifier(
        services: FakeTrackChangeServices,
        changeTrackDelay: TimeInterval = 0.05,
        watchWindow: TimeInterval = 0.4,
        watchPollInterval: TimeInterval = 0.02,
        snapshotPollInterval: TimeInterval = 0.02,
        sonosPollInterval: TimeInterval = 0.02
    ) -> TrackChangeNotifier {
        TrackChangeNotifier(
            changeTrackDelay: changeTrackDelay,
            watchWindow: watchWindow,
            watchPollInterval: watchPollInterval,
            snapshotPollInterval: snapshotPollInterval,
            sonosPollInterval: sonosPollInterval,
            services: services
        )
    }

    private func makeClient(title: String, artist: String = "Artist") -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: title,
            artist: artist,
            album: nil,
            isPlaying: true,
            playbackRate: 1,
            duration: 200,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
    }

    private func watchState(
        _ kind: NowPlayingTrackWatchStateKind,
        identity: String?,
        bundle: String = "test.player"
    ) -> NowPlayingTrackWatchState {
        NowPlayingTrackWatchState(
            state: kind,
            bundleIdentifier: bundle,
            trackIdentity: identity,
            observedAt: Date(),
            deadline: Date().addingTimeInterval(30)
        )
    }

    private func makeSonosAdapter() -> SonosTabAdapter {
        let operations = SonosTabAdapter.Operations(
            singleTrack: { .just(nil) },
            singleImage: { _ in .never() },
            singleTransportState: { .just(.stopped) },
            getTransportState: { .just(.stopped) },
            setTransport: { _ in .empty() },
            setNextTrack: { .empty() },
            setPreviousTrack: { .empty() }
        )
        return SonosTabAdapter(displayName: "Test Room", operations: operations)
    }

    private func waitForNotification(
        _ services: FakeTrackChangeServices,
        timeout: TimeInterval = 2
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while services.notifications == 0, Date() < deadline {
            usleep(20_000)
        }
        return services.notifications > 0
    }

    // MARK: - Constants

    func testProductionIntervalsMatchTheAgreedDesign() {
        XCTAssertEqual(TrackChangeNotifier.changeTrackDelay, 2.0, accuracy: 0.0001)
        XCTAssertEqual(TrackChangeNotifier.watchWindow, 20.0, accuracy: 0.0001)
        XCTAssertEqual(TrackChangeNotifier.watchPollInterval, 0.5, accuracy: 0.0001)
        XCTAssertEqual(TrackChangeNotifier.snapshotPollInterval, 1.0, accuracy: 0.0001)
    }

    // MARK: - MediaRemote strategy

    func testScheduleStartsTheWatchWindowForTheBundle() throws {
        let services = FakeTrackChangeServices()
        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: "Old\u{1F}Artist\u{1F}"
        )

        XCTAssertEqual(services.startWatchCallsSnapshot.count, 1)
        XCTAssertEqual(services.startWatchCallsSnapshot.first?.bundle, "test.player")
        let deadlineSeconds = try XCTUnwrap(
            services.startWatchCallsSnapshot.first?.deadlineSeconds
        )
        XCTAssertEqual(
            deadlineSeconds,
            TrackChangeNotifierTests.defaultWatchWindow,
            accuracy: 0.0001
        )
    }

    private static let defaultWatchWindow: TimeInterval = 0.4

    func testUnchangedIdentityWaitsForTheWatchChangeThenNotifiesWithRefresh() {
        let services = FakeTrackChangeServices()
        let baseline = "Old\u{1F}Artist\u{1F}"
        let newClient = makeClient(title: "New")

        // The first two forced reads (debounce + change confirmation) must
        // decide: the debounce read still sees the old track.
        services.forcedClientProvider = { call in
            call == 1 ? self.makeClient(title: "Old") : newClient
        }
        // The watch reports the baseline identity twice, then the change.
        var watchReads = 0
        services.watchStateProvider = { _ in
            watchReads += 1
            let identity = watchReads <= 2 ? baseline : "New\u{1F}Artist\u{1F}"
            return self.watchState(.running, identity: identity)
        }

        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: baseline
        )

        XCTAssertTrue(waitForNotification(services))
        usleep(100_000)
        XCTAssertEqual(services.notifications, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.count, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.first?.client?.title, "New")
        XCTAssertTrue(services.refreshCallsSnapshot.first?.tab === tab)
        XCTAssertGreaterThanOrEqual(services.watchStateReads, 2)
    }

    func testDeadlineShowsTheNotificationWithoutRefreshing() {
        let services = FakeTrackChangeServices()
        let baseline = "Old\u{1F}Artist\u{1F}"
        services.watchStateProvider = { _ in
            self.watchState(.running, identity: "Old\u{1F}Artist\u{1F}")
        }
        services.forcedClientProvider = { _ in self.makeClient(title: "Old") }

        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        let start = ProcessInfo.processInfo.systemUptime
        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: baseline
        )

        XCTAssertTrue(waitForNotification(services))
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        XCTAssertEqual(services.notifications, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.count, 0)
        // The notification shows at the deadline, not earlier.
        XCTAssertGreaterThanOrEqual(elapsed, 0.4)
    }

    func testRapidPressesNotifyOnceForTheLatestWatch() {
        let services = FakeTrackChangeServices()
        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        // First press; let its debounce fire and the wait loop start.
        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: "First\u{1F}Artist\u{1F}"
        )
        usleep(120_000)

        // Second press before any change: bumps the generation.
        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: "Second\u{1F}Artist\u{1F}"
        )

        // Every press starts/extends the XPC watch window.
        XCTAssertEqual(services.startWatchCallsSnapshot.count, 2)

        // An identity that differs from BOTH baselines: a stale first watch
        // would notify too; only the latest generation may.
        services.watchStateProvider = { _ in
            self.watchState(.running, identity: "Changed\u{1F}Artist\u{1F}")
        }
        services.forcedClientProvider = { _ in self.makeClient(title: "Changed") }

        XCTAssertTrue(waitForNotification(services))
        usleep(150_000)
        XCTAssertEqual(services.notifications, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.count, 1)
    }

    func testDeadWatchFallsBackToForcedSnapshotPolling() {
        let services = FakeTrackChangeServices()
        let baseline = "Old\u{1F}Artist\u{1F}"
        let newClient = makeClient(title: "New")

        services.watchStateProvider = { _ in
            self.watchState(.dead, identity: nil)
        }
        var forcedReads = 0
        services.forcedClientProvider = { _ in
            forcedReads += 1
            // The debounce read and the first fallback reads still see the
            // old track; the fallback poll then observes the change.
            return forcedReads <= 3 ? self.makeClient(title: "Old") : newClient
        }

        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: baseline
        )

        XCTAssertTrue(waitForNotification(services))
        XCTAssertEqual(services.notifications, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.count, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.first?.client?.title, "New")
    }

    func testUnavailableWatchFallsBackToForcedSnapshotPolling() {
        let services = FakeTrackChangeServices()
        let baseline = "Old\u{1F}Artist\u{1F}"

        services.watchStateProvider = { _ in nil }
        var forcedReads = 0
        services.forcedClientProvider = { _ in
            forcedReads += 1
            return forcedReads <= 2
                ? self.makeClient(title: "Old")
                : self.makeClient(title: "New")
        }

        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: baseline
        )

        XCTAssertTrue(waitForNotification(services))
        XCTAssertEqual(services.notifications, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.count, 1)
    }

    func testMismatchWatchFallsBackToForcedSnapshotPolling() {
        let services = FakeTrackChangeServices()
        let baseline = "Old\u{1F}Artist\u{1F}"

        services.watchStateProvider = { _ in
            self.watchState(.mismatch, identity: nil, bundle: "other.player")
        }
        var forcedReads = 0
        services.forcedClientProvider = { _ in
            forcedReads += 1
            return forcedReads <= 2
                ? self.makeClient(title: "Old")
                : self.makeClient(title: "New")
        }

        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let tab = NowPlayingNativeTabAdapter(client: makeClient(title: "Old"))

        notifier.schedule(
            selection: selection,
            tab: tab,
            strategy: .mediaRemote(bundleIdentifier: "test.player"),
            baselineIdentity: baseline
        )

        XCTAssertTrue(waitForNotification(services))
        XCTAssertEqual(services.notifications, 1)
    }

    // MARK: - Sonos strategy

    func testSonosStrategyPollsIdentityAndNotifiesWithoutRefresh() {
        let services = FakeTrackChangeServices()
        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let sonos = makeSonosAdapter()

        var reads = 0
        services.sonosIdentityProvider = { _ in
            reads += 1
            return reads <= 2 ? "Old\u{1F}Artist\u{1F}" : "New\u{1F}Artist\u{1F}"
        }

        notifier.schedule(
            selection: selection,
            tab: sonos,
            strategy: .sonos(sonos),
            baselineIdentity: "Old\u{1F}Artist\u{1F}"
        )

        // The Sonos strategy never starts the MediaRemote watch.
        XCTAssertEqual(services.startWatchCallsSnapshot.count, 0)

        XCTAssertTrue(waitForNotification(services))
        XCTAssertEqual(services.notifications, 1)
        // Sonos trackInfo is live: nothing to refresh.
        XCTAssertEqual(services.refreshCallsSnapshot.count, 0)
        XCTAssertGreaterThanOrEqual(services.sonosIdentityReads, 2)
    }

    func testSonosTimeoutShowsTheCurrentData() {
        let services = FakeTrackChangeServices()
        let notifier = makeNotifier(services: services)
        let selection = BSActiveTab()
        let sonos = makeSonosAdapter()

        services.sonosIdentityProvider = { _ in "Old\u{1F}Artist\u{1F}" }

        notifier.schedule(
            selection: selection,
            tab: sonos,
            strategy: .sonos(sonos),
            baselineIdentity: "Old\u{1F}Artist\u{1F}"
        )

        XCTAssertTrue(waitForNotification(services))
        XCTAssertEqual(services.notifications, 1)
        XCTAssertEqual(services.refreshCallsSnapshot.count, 0)
    }

    func testSonosPollsAtTheSonosIntervalNotTheWatchInterval() {
        // Distinct intervals: if the Sonos branch polled at watchPollInterval
        // (0.02 s) the identity read count would be an order of magnitude
        // higher than with the 0.5 s Sonos poll.
        let services = FakeTrackChangeServices()
        let notifier = makeNotifier(
            services: services,
            changeTrackDelay: 0.05,
            watchWindow: 1.0,
            watchPollInterval: 0.02,
            sonosPollInterval: 0.5
        )
        let selection = BSActiveTab()
        let sonos = makeSonosAdapter()
        services.sonosIdentityProvider = { _ in "Old\u{1F}Artist\u{1F}" }

        notifier.schedule(
            selection: selection,
            tab: sonos,
            strategy: .sonos(sonos),
            baselineIdentity: "Old\u{1F}Artist\u{1F}"
        )

        XCTAssertTrue(waitForNotification(services, timeout: 4))
        // Debounce read plus ~2 wait ticks at 0.5 s inside the 1 s window.
        XCTAssertGreaterThanOrEqual(services.sonosIdentityReads, 2)
        XCTAssertLessThanOrEqual(services.sonosIdentityReads, 8)
    }
}
