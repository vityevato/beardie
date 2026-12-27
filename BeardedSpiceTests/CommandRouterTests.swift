//
//  CommandRouterTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import RxSonosLib
import RxSwift
import XCTest

@testable import Beardie

final class CommandRouterTests: XCTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        // The app registers BeardedSpiceAlwaysShowNotification = YES in
        // Defaults.plist, so the notification gate would be open during an
        // app-host test run. Keep it closed here: the tests that predate the
        // identity-aware watch must never reach the live shared notifier
        // (real XPC watch processes, real notifications). The new track-watch
        // tests open the gate explicitly with withTrackNotificationGateEnabled.
        UserDefaults.standard.set(false, forKey: "BeardedSpiceAlwaysShowNotification")
    }

    override func tearDownWithError() throws {
        UserDefaults.standard.removeObject(forKey: "BeardedSpiceAlwaysShowNotification")
        try super.tearDownWithError()
    }

    final class FakeRouting: NowPlayingRouting {
        var targetedCommandsAvailable = true
        var client: NowPlayingClient?
        var clientList: [NowPlayingClient] = []
        /// When set, forced snapshots use this list; nil falls back to the
        /// normal client/clientList state and lets existing tests keep working.
        var liveClients: [NowPlayingClient]?
        var simulateStateChanges = true
        var failingCommands = Set<Int>()
        var commands: [(identifier: Int, bundle: String)] = []
        var pauseRequests: [String?] = []

        func client(
            matching bundleIdentifier: String,
            forceRefresh: Bool
        ) -> NowPlayingClient? {
            let clients = clients(forceRefresh: forceRefresh)
            let target = bundleIdentifier.lowercased()
            return clients
                .filter { ($0.effectiveBundleIdentifier ?? "").lowercased() == target }
                .max { left, right in
                    score(left) < score(right)
                }
        }

        func clients(forceRefresh: Bool) -> [NowPlayingClient] {
            if forceRefresh, let liveClients {
                return liveClients
            }
            if !clientList.isEmpty {
                return clientList
            }
            return client.map { [$0] } ?? []
        }

        func sendCommand(
            _ command: Int,
            to bundleIdentifier: String,
            hold: TimeInterval
        ) -> NowPlayingCommandResult? {
            commands.append((command, bundleIdentifier))
            guard !failingCommands.contains(command) else {
                return nil
            }
            if simulateStateChanges {
                applyPlayback(command: command, bundle: bundleIdentifier)
            }
            return NowPlayingCommandResult(
                target: bundleIdentifier,
                command: command,
                elected: true,
                sent: true,
                error: nil
            )
        }

        func pauseOthers(exceptBundleIdentifier: String?) -> NowPlayingPauseOthersResult? {
            pauseRequests.append(exceptBundleIdentifier)
            return NowPlayingPauseOthersResult(paused: [], failed: [])
        }

        private func score(_ client: NowPlayingClient) -> Int {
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

        private func applyPlayback(command: Int, bundle: String) {
            let target = bundle.lowercased()
            let update: (NowPlayingClient) -> NowPlayingClient = { client in
                guard (client.effectiveBundleIdentifier ?? "").lowercased() == target else {
                    return client
                }
                switch command {
                case 0:
                    return client.withPlaying(true)
                case 1:
                    return client.withPlaying(false)
                case 2:
                    return client.withPlaying(!client.isPlaying)
                default:
                    return client
                }
            }
            client = client.map(update)
            clientList = clientList.map(update)
            liveClients = liveClients?.map(update)
        }
    }

    final class FakeBridgeRouting: BrowserBridgeRouting {
        var instances: [BrowserBridgeInstance] = []
        var activeInstanceIDs = Set<String>()
        var commandSucceeds = true
        var commands: [(instanceId: String, tabId: Int, command: String, offset: Double?)] = []

        var activeInstances: [BrowserBridgeInstance] {
            instances
        }

        func hasActiveInstance(_ instanceId: String) -> Bool {
            activeInstanceIDs.contains(instanceId)
        }

        func sendCommand(
            instanceId: String,
            tabId: Int,
            command: String,
            position: Double?,
            offset: Double?,
            completion: @escaping (Bool) -> Void
        ) {
            commands.append((instanceId, tabId, command, offset))
            completion(commandSucceeds)
        }
    }

    final class FakePlayerTab: TabAdapter {
        var playing = true
        var pauseCount = 0

        override func isPlaying() -> Bool {
            playing
        }

        override func pause() -> Bool {
            pauseCount += 1
            playing = false
            return true
        }

        override func key() -> String! {
            "fake-player"
        }
    }

    private func makeClient(
        isPlaying: Bool = false,
        bundleIdentifier: String = "test.player",
        sourceIdentifier: String? = nil,
        title: String? = "Song",
        artist: String? = "Artist",
        supportedCommands: [NowPlayingCommand] = [
            NowPlayingCommand(identifier: 2, name: "TogglePlayPause", enabled: true),
            NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true),
            NowPlayingCommand(identifier: 5, name: "PreviousTrack", enabled: true),
            NowPlayingCommand(identifier: 21, name: "LikeTrack", enabled: true)
        ]
    ) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: sourceIdentifier ?? "\(bundleIdentifier)#1",
            bundleIdentifier: bundleIdentifier,
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: title,
            artist: artist,
            album: nil,
            isPlaying: isPlaying,
            playbackRate: isPlaying ? 1 : 0,
            duration: 200,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: supportedCommands,
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
    }

    private func makeSelection(
        client: NowPlayingClient? = nil,
        adapter: TabAdapter? = nil
    ) -> BSActiveTab {
        let selection = BSActiveTab()
        selection.activeTab = adapter ?? NowPlayingNativeTabAdapter(client: client ?? makeClient())
        return selection
    }

    private func makeBridgeTab(
        tabId: Int = 7,
        playing: Bool = true,
        mediaTitle: String = "Song",
        artist: String = "Artist"
    ) -> BrowserBridgeTab {
        BrowserBridgeTab(
            tabId: tabId,
            windowId: 1,
            active: true,
            title: "Browser Tab",
            url: "https://example.test",
            mediaTitle: mediaTitle,
            artist: artist,
            album: nil,
            playbackState: playing ? "playing" : "paused",
            position: 10,
            duration: 200,
            artworkURLs: [],
            updatedAt: Date()
        )
    }

    private func makeBridgeAdapter(
        client: NowPlayingClient?,
        tabId: Int = 7,
        playing: Bool = true
    ) -> BrowserBridgeTabAdapter {
        let tab = makeBridgeTab(tabId: tabId, playing: playing)
        let instance = BrowserBridgeInstance(
            instanceId: "safari-1",
            browser: "Safari",
            bundleIdentifier: client?.effectiveBundleIdentifier ?? "com.apple.Safari",
            processIdentifier: nil,
            protocolVersion: 1,
            tabs: [tab],
            lastUpdatedAt: Date()
        )
        return BrowserBridgeTabAdapter(
            instance: instance,
            tab: tab,
            systemClient: client
        )
    }

    private func makeBridgeInstance(
        tabId: Int = 9,
        playing: Bool = true,
        instanceId: String = "safari-2"
    ) -> BrowserBridgeInstance {
        BrowserBridgeInstance(
            instanceId: instanceId,
            browser: "Safari",
            bundleIdentifier: "com.apple.Safari",
            processIdentifier: nil,
            protocolVersion: 1,
            tabs: [makeBridgeTab(tabId: tabId, playing: playing)],
            lastUpdatedAt: Date()
        )
    }

    private func makeSkipClient(
        isPlaying: Bool = true,
        name: String = "SkipForward",
        identifier: Int = 17,
        interval: Double?
    ) -> NowPlayingClient {
        var options: [String: NowPlayingCommandOptionValue]?
        if let interval {
            // The macOS/iOS MediaRemote shape: the interval is carried on the
            // skip command itself under the preferred intervals key.
            options = [
                "kMRMediaRemoteCommandInfoPreferredIntervalsKey": .array([.number(interval)])
            ]
        }
        return makeClient(
            isPlaying: isPlaying,
            supportedCommands: [
                NowPlayingCommand(
                    identifier: identifier,
                    name: name,
                    enabled: true,
                    options: options
                )
            ]
        )
    }

    func testRoutesNativeNextThroughMediaRemote() {
        let routing = FakeRouting()
        let client = makeClient()
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertEqual(routing.commands.count, 1)
        XCTAssertEqual(routing.commands.first?.identifier, 4)
        XCTAssertEqual(routing.commands.first?.bundle, "test.player")
    }

    func testNextFallsBackToFifteenSecondSkipWhenNextTrackIsUnsupported() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 13, name: "SkipFifteenSeconds", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 13)
    }

    func testPreviousFallsBackToFifteenSecondRewindWhenPreviousTrackIsUnsupported() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 12, name: "GoBackFifteenSeconds", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performPrevious(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 12)
    }

    func testNextPrefersNextTrackOverFifteenSecondSkip() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true),
            NowPlayingCommand(identifier: 13, name: "SkipFifteenSeconds", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 4)
    }

    func testNextUsesReportedSkipForwardIdentifier() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 113, name: "SkipForward", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 113)
    }

    func testPreviousUsesReportedSkipBackwardIdentifier() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 112, name: "SkipBackward", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performPrevious(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 112)
    }

    func testNextUsesSkipForwardNumberWhenNameIsMissing() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 17, name: nil, enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 17)
    }

    func testPreviousUsesSkipBackwardNumberWhenNameIsMissing() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 18, name: nil, enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performPrevious(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 18)
    }

    func testDisabledSkipCommandsFallBackToLegacyPath() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: false),
            NowPlayingCommand(identifier: 13, name: "SkipFifteenSeconds", enabled: false)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertFalse(router.performNext(with: selection))
        XCTAssertTrue(routing.commands.isEmpty)
    }

    func testTogglePrefersReportedCommandName() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 42, name: "TogglePlayPause", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 42)
    }

    func testToggleFallsBackToPlayWhenToggleIsUnsupported() {
        let routing = FakeRouting()
        let client = makeClient(isPlaying: false, supportedCommands: [
            NowPlayingCommand(identifier: 0, name: "Play", enabled: true)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 0)
    }

    func testFavoriteUsesReportedLikeIdentifier() {
        let routing = FakeRouting()
        let client = makeClient()
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertTrue(router.performFavorite(with: selection))
        XCTAssertEqual(routing.commands.first?.identifier, 21)
    }

    func testUnsupportedCommandFallsBackToLegacyPath() {
        let routing = FakeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: false)
        ])
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertFalse(router.performNext(with: selection))
        XCTAssertTrue(routing.commands.isEmpty)
    }

    func testUnavailableTargetedCommandsFallBackToLegacyPath() {
        let routing = FakeRouting()
        routing.targetedCommandsAvailable = false
        let client = makeClient()
        routing.client = client
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(client: client)

        XCTAssertFalse(router.performNext(with: selection))
        XCTAssertTrue(routing.commands.isEmpty)
    }

    func testPlainAdapterIsNotRouted() {
        let routing = FakeRouting()
        routing.client = makeClient()
        let router = CommandRouter(routing: routing)
        let selection = makeSelection(adapter: TabAdapter())

        XCTAssertFalse(router.performToggle(with: selection))
        XCTAssertTrue(routing.commands.isEmpty)
    }

    func testPauseOthersExcludesSelectedBundle() {
        let routing = FakeRouting()
        let router = CommandRouter(routing: routing)
        let selection = makeSelection()

        XCTAssertTrue(router.pauseOthers(except: selection))
        XCTAssertEqual(routing.pauseRequests, ["test.player"])
    }

    // MARK: - System First bridge commands

    func testBridgeToggleUsesMatchedSystemClientBeforePage() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(isPlaying: true)
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .toggle, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testPausedBridgeToggleUsesSystemPlay() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let client = makeClient(
            isPlaying: false,
            supportedCommands: [
                NowPlayingCommand(identifier: 0, name: "Play", enabled: true)
            ]
        )
        let adapter = makeBridgeAdapter(client: client, playing: false)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .toggle, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [0])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testBridgeFallsBackToPageWhenSystemCommandIsUnsupported() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(
            supportedCommands: [
                NowPlayingCommand(identifier: 2, name: "TogglePlayPause", enabled: false),
                NowPlayingCommand(identifier: 0, name: "Play", enabled: false),
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: false)
            ]
        )
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .toggle, bridge: adapter))
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.map(\.command), ["toggle"])
    }

    func testBridgeFallsBackToPageWhenSystemTransactionFails() {
        let routing = FakeRouting()
        routing.failingCommands = [2]
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let adapter = makeBridgeAdapter(client: makeClient())
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .toggle, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertEqual(bridge.commands.map(\.command), ["toggle"])
    }

    func testBridgeWithoutMatchUsesPageAndNoBrowserWideClient() {
        let routing = FakeRouting()
        routing.client = makeClient()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let adapter = makeBridgeAdapter(client: nil)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.map(\.command), ["next"])
    }

    func testBridgeNextUsesSystemNextTrackSlashBeforeSkip() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true),
            NowPlayingCommand(
                identifier: 17,
                name: "SkipForward",
                enabled: true,
                options: [
                    "kMRMediaRemoteCommandInfoPreferredIntervalsKey": .array([.number(30)])
                ]
            )
        ])
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [4])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testBridgeNextPageFallbackCarriesPreferredInterval() {
        let routing = FakeRouting()
        routing.failingCommands = [17]
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeSkipClient(interval: 30)
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [17])
        XCTAssertEqual(bridge.commands.count, 1)
        XCTAssertEqual(bridge.commands.first?.command, "next")
        XCTAssertEqual(bridge.commands.first?.offset, 30)
    }

    func testBridgePreviousSystemCommandWinsOverPage() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 5, name: "PreviousTrack", enabled: true)
        ])
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .previous, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [5])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testBridgePreviousSeekFallbackCarriesPreferredInterval() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(
                identifier: 18,
                name: "SkipBackward",
                enabled: true,
                options: [
                    "kMRMediaRemoteCommandInfoPreferredIntervalsKey": .array([.number(40)])
                ]
            )
        ])
        routing.failingCommands = [18]
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .previous, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [18])
        XCTAssertEqual(bridge.commands.first?.command, "previous")
        XCTAssertEqual(bridge.commands.first?.offset, 40)
    }

    func testBridgeFavoriteUsesSystemLikeTrackOnly() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let adapter = makeBridgeAdapter(client: makeClient())
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .favorite, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [21])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testBridgeUsesPageWhenTargetedCommandsAreUnavailable() {
        let routing = FakeRouting()
        routing.targetedCommandsAvailable = false
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let adapter = makeBridgeAdapter(client: makeSkipClient(interval: 30))
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.first?.command, "next")
        XCTAssertEqual(bridge.commands.first?.offset, 30)
    }

    func testBridgePauseUsesMatchedClientAndNotBrowserBundle() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let browserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        let adapter = makeBridgeAdapter(client: browserClient)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.performPause(for: adapter))
        XCTAssertEqual(routing.commands.map(\.bundle), ["com.apple.Safari"])
        XCTAssertEqual(routing.commands.map(\.identifier), [1])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testBridgePauseFallsBackToPageWhenClientCannotPause() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let browserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: false),
                NowPlayingCommand(identifier: 2, name: "TogglePlayPause", enabled: false)
            ]
        )
        let adapter = makeBridgeAdapter(client: browserClient)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.performPause(for: adapter))
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.map(\.command), ["pause"])
    }

    func testBridgeNextRunsSystemFirstWithSeveralMediaTabs() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let client = makeClient(
            bundleIdentifier: "com.apple.Safari",
            supportedCommands: [
                NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true)
            ]
        )
        let firstTab = makeBridgeTab(tabId: 7, playing: true)
        let secondTab = makeBridgeTab(
            tabId: 8,
            playing: true,
            mediaTitle: "Other Song",
            artist: "Other Artist"
        )
        let instance = BrowserBridgeInstance(
            instanceId: "safari-1",
            browser: "Safari",
            bundleIdentifier: "com.apple.Safari",
            processIdentifier: nil,
            protocolVersion: 1,
            tabs: [firstTab, secondTab],
            lastUpdatedAt: Date()
        )
        routing.client = client
        let adapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: firstTab,
            systemClient: client
        )
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [4])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testNextPlanRecognizesSeekToPlaybackPositionWhenNoTrackOrSkipExists() {
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 24, name: "SeekToPlaybackPosition", enabled: true)
        ])

        let plan = CommandRouter.mediaRemotePlan(for: .next, client: client)
        XCTAssertEqual(plan?.identifier, 24)
        XCTAssertEqual(plan?.kind, .seekToPlaybackPosition)
        XCTAssertNil(plan?.preferredInterval)
    }

    func testSeekToPlaybackPositionFallsBackToPageWithoutPositionPayload() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(supportedCommands: [
            NowPlayingCommand(identifier: 24, name: "SeekToPlaybackPosition", enabled: true)
        ])
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        // The vendored targeted transaction cannot carry the seek position,
        // so the router uses the page seek instead of sending a parameterless
        // SeekToPlaybackPosition.
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.map(\.command), ["next"])
    }

    // MARK: - Command-time browser validation

    func testBridgeCommandSkipsSystemWhenLiveClientMismatches() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let cached = makeClient(
            isPlaying: true,
            title: "Song",
            supportedCommands: [
                NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true)
            ]
        )
        let live = makeClient(
            isPlaying: true,
            sourceIdentifier: "test.player#2",
            title: "Different Song",
            supportedCommands: [
                NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true)
            ]
        )
        routing.client = cached
        routing.clientList = [live]
        let adapter = makeBridgeAdapter(client: cached)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.map(\.command), ["next"])
    }

    func testBridgeCommandSkipsSystemWhenLiveClientIsMissing() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let cached = makeClient(
            isPlaying: true,
            supportedCommands: [
                NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true)
            ]
        )
        routing.client = cached
        routing.liveClients = []
        let adapter = makeBridgeAdapter(client: cached)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .next, bridge: adapter))
        XCTAssertTrue(routing.commands.isEmpty)
        XCTAssertEqual(bridge.commands.map(\.command), ["next"])
    }

    func testPostCommandUnchangedStateRetriesPageOnce() {
        let routing = FakeRouting()
        routing.simulateStateChanges = false
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(isPlaying: true)
        routing.client = client
        routing.liveClients = [client]
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .toggle, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertEqual(bridge.commands.map(\.command), ["toggle"])
    }

    func testPostCommandUnchangedPageResultIsReportedHonestly() {
        let routing = FakeRouting()
        routing.simulateStateChanges = false
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        bridge.commandSucceeds = false
        let client = makeClient(isPlaying: true)
        routing.client = client
        routing.liveClients = [client]
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertFalse(router.perform(command: .toggle, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertEqual(bridge.commands.map(\.command), ["toggle"])
    }

    func testPostCommandStateChangeSkipsPageRetry() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(isPlaying: true)
        routing.client = client
        routing.liveClients = [client]
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.perform(command: .toggle, bridge: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testBridgePauseRetriesPageWhenSystemStateUnchanged() {
        let routing = FakeRouting()
        routing.simulateStateChanges = false
        let bridge = FakeBridgeRouting()
        bridge.activeInstanceIDs = ["safari-1"]
        let client = makeClient(
            isPlaying: true,
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.client = client
        routing.liveClients = [client]
        let adapter = makeBridgeAdapter(client: client)
        routing.client = adapter.systemClient
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.performPause(for: adapter))
        XCTAssertEqual(routing.commands.map(\.identifier), [1])
        XCTAssertEqual(bridge.commands.map(\.command), ["pause"])
    }

    // MARK: - Automatic pause-all

    func testPauseAllPausesOtherMatchedClientOnToggle() {
        let routing = FakeRouting()
        let selected = makeClient(
            isPlaying: true,
            bundleIdentifier: "test.player",
            sourceIdentifier: "test.player#1"
        )
        let other = makeClient(
            isPlaying: true,
            bundleIdentifier: "other.player",
            sourceIdentifier: "other.player#2",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.clientList = [selected, other]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: FakeBridgeRouting(),
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(routing.commands.map(\.identifier), [1, 2])
        XCTAssertEqual(routing.commands.map(\.bundle), ["other.player", "test.player"])
    }

    func testPauseAllDoesNothingWhenOnlySelectedPlayerIsPlaying() {
        let routing = FakeRouting()
        let selected = makeClient(isPlaying: true)
        routing.clientList = [selected]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: FakeBridgeRouting(),
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
    }

    func testPauseAllPausesUnmatchedBridgeTabThroughPage() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.instances = [makeBridgeInstance(tabId: 9, playing: true)]
        bridge.activeInstanceIDs = ["safari-2"]
        let selected = makeClient(isPlaying: true)
        routing.clientList = [selected]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertEqual(bridge.commands.map(\.command), ["pause"])
        XCTAssertEqual(bridge.commands.first?.tabId, 9)
    }

    func testPauseAllPausesMatchedBrowserClientThroughMediaRemote() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let browserTab = makeBridgeTab(tabId: 9, playing: true)
        bridge.instances = [
            BrowserBridgeInstance(
                instanceId: "safari-2",
                browser: "Safari",
                bundleIdentifier: "com.apple.Safari",
                processIdentifier: nil,
                protocolVersion: 1,
                tabs: [browserTab],
                lastUpdatedAt: Date()
            )
        ]
        bridge.activeInstanceIDs = ["safari-2"]
        let selected = makeClient(isPlaying: true)
        let browserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#9",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.clientList = [selected, browserClient]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(
            routing.commands.map(\.bundle),
            ["com.apple.Safari", "test.player"]
        )
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testPauseAllCountsMatchedSystemClientWhenBridgeTabIsPaused() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        bridge.instances = [makeBridgeInstance(tabId: 9, playing: false)]
        bridge.activeInstanceIDs = ["safari-2"]
        let selected = makeClient(isPlaying: true)
        let browserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#9",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.clientList = [selected, browserClient]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        // The bridge tab says paused, but its matched system client is
        // playing, so it is part of the pause-all inventory and gets a
        // targeted Pause before the selected toggle.
        XCTAssertEqual(routing.commands.map(\.identifier), [1, 2])
        XCTAssertEqual(
            routing.commands.map(\.bundle),
            ["com.apple.Safari", "test.player"]
        )
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testPauseAllSkipsWhenOnlyMatchedSystemClientIsPlaying() throws {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let instance = makeBridgeInstance(tabId: 9, playing: false)
        let tab = try XCTUnwrap(instance.tabs.first)
        let client = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#9"
        )
        bridge.instances = [instance]
        bridge.activeInstanceIDs = ["safari-2"]
        routing.clientList = [client]
        let adapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: tab,
            systemClient: client
        )
        let selection = makeSelection(adapter: adapter)
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.performToggle(with: selection))
        // One playing player is the selected one; pause-all must not send a
        // second Pause or a page pause.
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertTrue(bridge.commands.isEmpty)
    }

    func testPauseAllFallsBackToPageWhenMatchedClientPauseFails() {
        let routing = FakeRouting()
        routing.failingCommands = [1]
        let bridge = FakeBridgeRouting()
        let browserTab = makeBridgeTab(tabId: 9, playing: true)
        bridge.instances = [
            BrowserBridgeInstance(
                instanceId: "safari-2",
                browser: "Safari",
                bundleIdentifier: "com.apple.Safari",
                processIdentifier: nil,
                protocolVersion: 1,
                tabs: [browserTab],
                lastUpdatedAt: Date()
            )
        ]
        bridge.activeInstanceIDs = ["safari-2"]
        let selected = makeClient(isPlaying: true)
        let browserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#9",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.clientList = [selected, browserClient]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(bridge.commands.map(\.command), ["pause"])
    }

    func testPauseAllDoesNotTargetAnUnmatchedBrowserClient() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let browserTab = makeBridgeTab(tabId: 9, playing: true)
        bridge.instances = [
            BrowserBridgeInstance(
                instanceId: "safari-2",
                browser: "Safari",
                bundleIdentifier: "com.apple.Safari",
                processIdentifier: nil,
                protocolVersion: 1,
                tabs: [browserTab],
                lastUpdatedAt: Date()
            )
        ]
        bridge.activeInstanceIDs = ["safari-2"]
        let selected = makeClient(isPlaying: true)
        // Different metadata keeps the resolver from matching this browser
        // client to the tab, so the tab must use the page pause path.
        let browserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#9",
            title: "Other Song",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        // A second Safari client prevents the single-client shortcut from
        // pairing the tab without matching metadata.
        let secondBrowserClient = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#10",
            title: "Third Song",
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.clientList = [selected, browserClient, secondBrowserClient]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(routing.commands.map(\.bundle), ["test.player"])
        XCTAssertEqual(bridge.commands.map(\.command), ["pause"])
    }

    func testPauseAllPausesPlayingSonosRoom() {
        let routing = FakeRouting()
        let selected = makeClient(isPlaying: true)
        routing.clientList = [selected]
        let sonos = FakePlayerTab()
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: FakeBridgeRouting(),
            sonosTabs: { [sonos] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertTrue(router.performToggle(with: selection))
        XCTAssertEqual(sonos.pauseCount, 1)
    }

    func testPauseAllIgnoresTimedOutSonosRoomAndDoesNotPauseIt() {
        let routing = FakeRouting()
        let selected = makeClient(isPlaying: true)
        routing.clientList = [selected]
        var setTransportCalls: [TransportState] = []
        let sonos = SonosTabAdapter(
            displayName: "Test Room",
            operations: SonosTabAdapter.Operations(
                singleTrack: { .just(nil) },
                singleImage: { _ in .never() },
                singleTransportState: { .never() },
                getTransportState: { .just(.playing) },
                setTransport: { state in
                    setTransportCalls.append(state)
                    return .empty()
                },
                setNextTrack: { .never() },
                setPreviousTrack: { .never() }
            )
        )
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: FakeBridgeRouting(),
            sonosTabs: { [sonos] }
        )
        let selection = makeSelection(client: selected)

        XCTAssertFalse(router.pauseOtherPlayingPlayers(excluding: selection))
        XCTAssertTrue(setTransportCalls.isEmpty)
    }

    func testPauseAllExcludesSelectedBridgeTabButPausesAnotherTab() {
        let routing = FakeRouting()
        let bridge = FakeBridgeRouting()
        let selectedTab = makeBridgeTab(tabId: 7, playing: true)
        let otherTab = makeBridgeTab(
            tabId: 8,
            playing: true,
            mediaTitle: "Other Song",
            artist: "Other Artist"
        )
        let instance = BrowserBridgeInstance(
            instanceId: "safari-1",
            browser: "Safari",
            bundleIdentifier: "com.apple.Safari",
            processIdentifier: nil,
            protocolVersion: 1,
            tabs: [selectedTab, otherTab],
            lastUpdatedAt: Date()
        )
        bridge.instances = [instance]
        bridge.activeInstanceIDs = ["safari-1"]
        let selected = makeClient(
            isPlaying: true,
            bundleIdentifier: "com.apple.Safari",
            sourceIdentifier: "com.apple.Safari#7",
            supportedCommands: [
                NowPlayingCommand(identifier: 2, name: "TogglePlayPause", enabled: true),
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true)
            ]
        )
        routing.clientList = [selected]
        let adapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: selectedTab,
            systemClient: selected
        )
        let selection = makeSelection(adapter: adapter)
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridge,
            sonosTabs: { [] }
        )

        XCTAssertTrue(router.performToggle(with: selection))
        // The selected tab uses the system toggle; pause-all must not send a
        // second Pause to the selected client.
        XCTAssertEqual(routing.commands.map(\.identifier), [2])
        XCTAssertEqual(bridge.commands.map(\.tabId), [8])
        XCTAssertEqual(bridge.commands.map(\.command), ["pause"])
    }

    // MARK: - Identity-aware track-change notification

    /// Records the notifier schedules instead of running the live watch.
    private final class RecordingTrackChangeNotifier: TrackChangeNotifying {
        private let lock = NSLock()
        private var recorded:
            [(selection: BSActiveTab, tab: TabAdapter,
              strategy: TrackChangeStrategy, baselineIdentity: String?)] = []

        var schedules:
            [(selection: BSActiveTab, tab: TabAdapter,
              strategy: TrackChangeStrategy, baselineIdentity: String?)] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }

        func schedule(
            selection: BSActiveTab,
            tab: TabAdapter,
            strategy: TrackChangeStrategy,
            baselineIdentity: String?
        ) {
            lock.lock()
            recorded.append((selection, tab, strategy, baselineIdentity))
            lock.unlock()
        }
    }

    /// Records the fixed-delay notification path without scheduling the real
    /// delayed block or posting real notifications.
    private final class RecordingSelection: BSActiveTab {
        private let lock = NSLock()
        private var delayedCount = 0
        private var nowCount = 0

        var delayedNotificationCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return delayedCount
        }

        var nowNotificationCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return nowCount
        }

        override func showNotificationDelayed(usingFallback useFallback: Bool) {
            lock.lock()
            delayedCount += 1
            lock.unlock()
        }

        override func showNotificationNow(usingFallback useFallback: Bool) {
            lock.lock()
            nowCount += 1
            lock.unlock()
        }
    }

    private struct IdentityTrack: Track {
        let queueItem: Int = 0
        let duration: UInt = 180
        let uri: String = "track://test"
        let description: [TrackDescription: String]
        let contentType: TrackContentType
        let progress: GroupProgress? = nil

        init(title: String?, artist: String?, album: String?) {
            var description: [TrackDescription: String] = [:]
            if let title {
                description[.title] = title
            }
            if let artist {
                description[.artist] = artist
            }
            if let album {
                description[.album] = album
            }
            self.description = description
            self.contentType = .musicTrack
        }
    }

    /// Runs `body` with the notification gate and the Sonos seek options in
    /// a deterministic state.
    private func withTrackNotificationGateEnabled(_ body: () -> Void) {
        UserDefaults.standard.set(true, forKey: "BeardedSpiceAlwaysShowNotification")
        UserDefaults.standard.set(false, forKey: UserDefaultsKeys.SonosSeekOnPodcast)
        UserDefaults.standard.set(false, forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
        defer {
            UserDefaults.standard.removeObject(forKey: "BeardedSpiceAlwaysShowNotification")
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnPodcast)
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
        }
        body()
    }

    private func makeSonosTab(
        track: Single<Track?>,
        transport: Single<TransportState> = .just(.stopped),
        nextTrack: Completable = .empty(),
        previousTrack: Completable = .empty()
    ) -> SonosTabAdapter {
        let operations = SonosTabAdapter.Operations(
            singleTrack: { track },
            singleImage: { _ in .never() },
            singleTransportState: { transport },
            getTransportState: { .just(.stopped) },
            setTransport: { _ in .empty() },
            setNextTrack: { nextTrack },
            setPreviousTrack: { previousTrack }
        )
        return SonosTabAdapter(displayName: "Test Room", operations: operations)
    }

    func testNativeTrackChangeSchedulesIdentityAwareWatch() {
        withTrackNotificationGateEnabled {
            let routing = FakeRouting()
            let client = makeClient()
            routing.client = client
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: routing,
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = NowPlayingNativeTabAdapter(client: client)

            XCTAssertTrue(router.performNext(with: selection))
            XCTAssertEqual(routing.commands.map(\.identifier), [4])

            let schedules = notifier.schedules
            XCTAssertEqual(schedules.count, 1)
            XCTAssertEqual(schedules.first?.baselineIdentity, client.trackIdentityKey)
            guard case .mediaRemote(let bundle)? = schedules.first?.strategy else {
                return XCTFail("expected the MediaRemote strategy")
            }
            XCTAssertEqual(bundle, "test.player")
            // The fixed-delay path must not run for a covered command.
            XCTAssertEqual(selection.delayedNotificationCount, 0)
        }
    }

    func testNativeSkipDeliveryKeepsTheFixedDelayNotification() {
        withTrackNotificationGateEnabled {
            let routing = FakeRouting()
            let client = makeSkipClient(interval: 30)
            routing.client = client
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: routing,
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = NowPlayingNativeTabAdapter(client: client)

            XCTAssertTrue(router.performNext(with: selection))
            XCTAssertEqual(routing.commands.map(\.identifier), [17])

            // A delivered seek is not covered: the old 2 s path stays.
            XCTAssertTrue(notifier.schedules.isEmpty)
            XCTAssertEqual(selection.delayedNotificationCount, 1)
        }
    }

    func testFailedTrackDeliverySchedulesNothing() {
        withTrackNotificationGateEnabled {
            let routing = FakeRouting()
            routing.failingCommands = [4]
            let client = makeClient()
            routing.client = client
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: routing,
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = NowPlayingNativeTabAdapter(client: client)

            XCTAssertFalse(router.performNext(with: selection))
            XCTAssertTrue(notifier.schedules.isEmpty)
            XCTAssertEqual(selection.delayedNotificationCount, 0)
        }
    }

    func testMatchedBridgeTrackChangeSchedulesIdentityAwareWatch() {
        withTrackNotificationGateEnabled {
            let routing = FakeRouting()
            let bridge = FakeBridgeRouting()
            let client = makeClient(supportedCommands: [
                NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: true)
            ])
            let adapter = makeBridgeAdapter(client: client)
            routing.client = adapter.systemClient
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: routing,
                bridgeRouting: bridge,
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = adapter

            XCTAssertTrue(router.performNext(with: selection))
            XCTAssertEqual(routing.commands.map(\.identifier), [4])
            XCTAssertTrue(bridge.commands.isEmpty)

            let schedules = notifier.schedules
            XCTAssertEqual(schedules.count, 1)
            XCTAssertEqual(schedules.first?.baselineIdentity, client.trackIdentityKey)
            guard case .mediaRemote(let bundle)? = schedules.first?.strategy else {
                return XCTFail("expected the MediaRemote strategy")
            }
            XCTAssertEqual(bundle, "test.player")
            XCTAssertEqual(selection.delayedNotificationCount, 0)
        }
    }

    func testPageOnlyBridgeTabKeepsTheFixedDelayNotification() {
        withTrackNotificationGateEnabled {
            let routing = FakeRouting()
            routing.client = makeClient()
            let bridge = FakeBridgeRouting()
            bridge.activeInstanceIDs = ["safari-1"]
            // No confident match: the page command delivers next.
            let adapter = makeBridgeAdapter(client: nil)
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: routing,
                bridgeRouting: bridge,
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = adapter

            XCTAssertTrue(router.performNext(with: selection))
            XCTAssertTrue(routing.commands.isEmpty)
            XCTAssertEqual(bridge.commands.map(\.command), ["next"])

            // Page fallback is not covered: the old 2 s path stays.
            XCTAssertTrue(notifier.schedules.isEmpty)
            XCTAssertEqual(selection.delayedNotificationCount, 1)
        }
    }

    func testSonosNextSchedulesWatchWithTheSonosStrategy() {
        withTrackNotificationGateEnabled {
            let sonos = makeSonosTab(
                track: .just(IdentityTrack(title: " Song ", artist: " Artist ", album: " Album ")),
                nextTrack: .empty()
            )
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: FakeRouting(),
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = sonos

            XCTAssertTrue(router.performNext(with: selection))

            let schedules = notifier.schedules
            XCTAssertEqual(schedules.count, 1)
            // The baseline is the bounded lightweight identity read taken
            // BEFORE the command.
            XCTAssertEqual(
                schedules.first?.baselineIdentity,
                "Song\u{1F}Artist\u{1F}Album"
            )
            guard case .sonos(let scheduledSonos)? = schedules.first?.strategy else {
                return XCTFail("expected the Sonos strategy")
            }
            XCTAssertTrue(scheduledSonos === sonos)
            XCTAssertEqual(selection.delayedNotificationCount, 0)
            // The track path (no seek settings) records a non-seek delivery.
            XCTAssertFalse(sonos.lastTrackCommandSeeked)
        }
    }

    func testSonosPreviousSchedulesWatchWithTheSonosStrategy() {
        withTrackNotificationGateEnabled {
            let sonos = makeSonosTab(
                track: .just(IdentityTrack(title: "Song", artist: nil, album: nil)),
                previousTrack: .empty()
            )
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: FakeRouting(),
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = sonos

            XCTAssertTrue(router.performPrevious(with: selection))

            XCTAssertEqual(notifier.schedules.count, 1)
            guard case .sonos = notifier.schedules.first?.strategy else {
                return XCTFail("expected the Sonos strategy")
            }
        }
    }

    func testSonosFailureSchedulesNothingAndReturnsFalse() {
        withTrackNotificationGateEnabled {
            struct SonosError: Error {}
            let sonos = makeSonosTab(
                track: .just(nil),
                nextTrack: .error(SonosError())
            )
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: FakeRouting(),
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = sonos

            // false lets the caller run the adapter fallback path, which
            // keeps the old fixed-delay notification.
            XCTAssertFalse(router.performNext(with: selection))
            XCTAssertTrue(notifier.schedules.isEmpty)
            XCTAssertEqual(selection.delayedNotificationCount, 0)
        }
    }

    func testSonosBaselineIsNilWhenTheLightweightReadTimesOut() {
        withTrackNotificationGateEnabled {
            // A hanging endpoint: the bounded read returns nil, the command
            // still delivers and the watch starts without a baseline.
            let sonos = makeSonosTab(
                track: .never(),
                nextTrack: .empty()
            )
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: FakeRouting(),
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = sonos

            XCTAssertTrue(router.performNext(with: selection))
            XCTAssertEqual(notifier.schedules.count, 1)
            XCTAssertNil(notifier.schedules.first?.baselineIdentity)
        }
    }

    func testSonosSeekDeliveryUsesFixedDelayAndNoWatch() {
        UserDefaults.standard.set(true, forKey: "BeardedSpiceAlwaysShowNotification")
        UserDefaults.standard.set(true, forKey: UserDefaultsKeys.SonosSeekOnPodcast)
        defer {
            UserDefaults.standard.removeObject(forKey: "BeardedSpiceAlwaysShowNotification")
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnPodcast)
        }
        var nextTrackCalls = 0
        let sonos = SonosTabAdapter(
            displayName: "Test Room",
            operations: SonosTabAdapter.Operations(
                singleTrack: { .just(nil) },
                singleImage: { _ in .never() },
                singleTransportState: { .just(.stopped) },
                getTransportState: { .just(.stopped) },
                setTransport: { _ in .empty() },
                setNextTrack: {
                    nextTrackCalls += 1
                    return .empty()
                },
                setPreviousTrack: { .empty() }
            )
        )
        // A seeded seek session makes next() take the seek path: the
        // position moves inside the same track and the identity never
        // changes, so no identity watch may start.
        sonos.seekSubject = BehaviorSubject(value: (pos: 60, duration: 300))

        let notifier = RecordingTrackChangeNotifier()
        let router = CommandRouter(
            routing: FakeRouting(),
            sonosTabs: { [] },
            trackChangeNotifier: notifier
        )
        let selection = RecordingSelection()
        selection.activeTab = sonos

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertTrue(sonos.lastTrackCommandSeeked)
        XCTAssertEqual(nextTrackCalls, 0)
        XCTAssertTrue(notifier.schedules.isEmpty)
        // The old ~2 s fixed-delay path reads trackInfo at show time and
        // carries the new position.
        XCTAssertEqual(selection.delayedNotificationCount, 1)
    }

    func testSonosGateClosedSuppressesNotificationButDelivers() {
        // Defaults.plist registers the seek options as true; keep them off so
        // the delivery takes the track-change path.
        UserDefaults.standard.set(false, forKey: UserDefaultsKeys.SonosSeekOnPodcast)
        UserDefaults.standard.set(false, forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
        defer {
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnPodcast)
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
        }
        // setUpWithError keeps the notification gate closed; a delivered
        // Sonos command with a closed gate still returns true and must not
        // schedule a watch or show a notification.
        let sonos = makeSonosTab(
            track: .just(IdentityTrack(title: "Song", artist: nil, album: nil)),
            nextTrack: .empty()
        )
        let notifier = RecordingTrackChangeNotifier()
        let router = CommandRouter(
            routing: FakeRouting(),
            sonosTabs: { [] },
            trackChangeNotifier: notifier
        )
        let selection = RecordingSelection()
        selection.activeTab = sonos

        XCTAssertTrue(router.performNext(with: selection))
        XCTAssertTrue(notifier.schedules.isEmpty)
        XCTAssertEqual(selection.delayedNotificationCount, 0)
    }

    func testSonosPlayingRoomNoLongerSuppressesTheWatch() {
        withTrackNotificationGateEnabled {
            // A playing room sets needNoti=false. The old gate suppressed
            // the delivered Sonos track command notification in that state;
            // the new policy ignores needNoti for delivered commands.
            let sonos = makeSonosTab(
                track: .just(IdentityTrack(title: "Song", artist: nil, album: nil)),
                transport: .just(.playing),
                nextTrack: .empty()
            )
            sonos.needNoti = false
            let notifier = RecordingTrackChangeNotifier()
            let router = CommandRouter(
                routing: FakeRouting(),
                sonosTabs: { [] },
                trackChangeNotifier: notifier
            )
            let selection = RecordingSelection()
            selection.activeTab = sonos

            XCTAssertTrue(router.performNext(with: selection))
            XCTAssertEqual(notifier.schedules.count, 1)
            XCTAssertEqual(selection.delayedNotificationCount, 0)
        }
    }
}

private extension NowPlayingClient {
    func withPlaying(_ isPlaying: Bool) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: sourceIdentifier,
            bundleIdentifier: bundleIdentifier,
            parentBundleIdentifier: parentBundleIdentifier,
            processIdentifier: processIdentifier,
            displayName: displayName,
            title: title,
            artist: artist,
            album: album,
            isPlaying: isPlaying,
            playbackRate: isPlaying ? 1 : 0,
            duration: duration,
            elapsedTime: elapsedTime,
            timestamp: timestamp,
            supportedCommands: supportedCommands,
            artworkMimeType: artworkMimeType,
            artworkFingerprint: artworkFingerprint
        )
    }
}
