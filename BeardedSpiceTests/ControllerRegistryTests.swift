//
//  ControllerRegistryTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import XCTest

@testable import Beardie

final class ControllerRegistryTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("beardie-controller-registry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
        try super.tearDownWithError()
    }

    // MARK: - Identity and discovery

    func testNativeDiscoveryUpsertsByBundleIdentifier() {
        let registry = makeRegistry()
        let client = makeClient(
            bundleIdentifier: "com.example.Player",
            displayName: "Example Player"
        )

        registry.update(
            nativeClients: [client],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        registry.update(
            nativeClients: [client],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertEqual(registry.records.count, 1)
        let record = registry.records[0]
        XCTAssertEqual(record.id, "app:com.example.player")
        XCTAssertEqual(record.kind, .app)
        XCTAssertEqual(record.displayName, "Example Player")
        XCTAssertEqual(record.detail, "com.example.Player")
        XCTAssertTrue(record.enabled)
    }

    func testDiscoveryExcludesBrowsersSonosAndPhantoms() {
        let registry = makeRegistry()
        let clients = [
            makeClient(bundleIdentifier: "com.apple.Safari", displayName: "Safari"),
            makeClient(bundleIdentifier: "com.sonos.maccontroller2", displayName: "Sonos"),
            makeClient(
                bundleIdentifier: "com.example.Phantom",
                displayName: "Phantom",
                title: nil,
                isPlaying: false
            ),
            makeClient(bundleIdentifier: "com.example.Real", displayName: "Real")
        ]

        registry.update(
            nativeClients: clients,
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertEqual(registry.records.map(\.id), ["app:com.example.real"])
    }

    func testWebDiscoveryUsesExactNormalizedHostAndLastTitle() {
        let registry = makeRegistry()
        let instances = [
            makeInstance(
                id: "one",
                tabs: [
                    makeBridgeTab(
                        tabId: 1,
                        title: "First Title",
                        url: "https://WWW.Example.com/watch",
                        mediaTitle: "Song"
                    ),
                    makeBridgeTab(
                        tabId: 2,
                        title: "YouTube",
                        url: "https://youtube.com/watch",
                        mediaTitle: "Video"
                    ),
                    makeBridgeTab(
                        tabId: 3,
                        title: "Music",
                        url: "https://music.youtube.com/watch",
                        mediaTitle: "Music"
                    ),
                    makeBridgeTab(
                        tabId: 4,
                        title: "No media",
                        url: "https://ignored.example",
                        mediaTitle: nil
                    )
                ]
            ),
            makeInstance(
                id: "two",
                tabs: [
                    makeBridgeTab(
                        tabId: 5,
                        title: "Second Title",
                        url: "https://example.com/other",
                        mediaTitle: "Song"
                    )
                ]
            )
        ]

        registry.update(
            nativeClients: [],
            bridgeInstances: instances,
            isRunningRegularApplication: { _ in true }
        )

        let records = registry.records
        XCTAssertEqual(
            Set(records.map(\.id)),
            Set([
                "web:example.com",
                "web:youtube.com",
                "web:music.youtube.com"
            ])
        )
        let example = records.first { $0.id == "web:example.com" }
        XCTAssertEqual(example?.displayName, "example.com")
        XCTAssertEqual(example?.detail, "Second Title")
        XCTAssertNil(records.first { $0.id == "web:ignored.example" })
    }

    func testWebTabWithoutHostIsNotRegistered() {
        let registry = makeRegistry()
        let instance = makeInstance(
            id: "missing-host",
            tabs: [
                makeBridgeTab(
                    tabId: 1,
                    title: "Title",
                    url: nil,
                    mediaTitle: "Song"
                )
            ]
        )

        registry.update(
            nativeClients: [],
            bridgeInstances: [instance],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertTrue(registry.records.isEmpty)
    }

    func testWebTabWithoutTitleUsesWebPlayerDetail() {
        let registry = makeRegistry()
        let instance = makeInstance(
            id: "missing-title",
            tabs: [
                makeBridgeTab(
                    tabId: 1,
                    title: "",
                    url: "https://example.com/watch",
                    mediaTitle: "Song"
                )
            ]
        )

        registry.update(
            nativeClients: [],
            bridgeInstances: [instance],
            isRunningRegularApplication: { _ in true }
        )

        let record = registry.records.first
        XCTAssertEqual(record?.id, "web:example.com")
        XCTAssertEqual(record?.detail, "Web player")
    }

    func testHostNormalization() {
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "https://WWW.Example.COM/path"),
            "example.com"
        )
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "https://пример.рф/a"),
            "пример.рф"
        )
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "https://xn--e1afmkfd.xn--p1ai/a"),
            "пример.рф"
        )
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "http://localhost:5173"),
            "localhost:5173"
        )
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "https://example.com:8443"),
            "example.com:8443"
        )
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "https://example.com:443"),
            "example.com"
        )
        XCTAssertEqual(
            ControllerIdentity.normalizedWebHost(from: "http://example.com:80"),
            "example.com"
        )
        XCTAssertNil(ControllerIdentity.normalizedWebHost(from: nil))
        XCTAssertNil(ControllerIdentity.normalizedWebHost(from: "not a url"))
    }

    // MARK: - Ordering

    func testAlphabeticalOrderingAndTieBreaker() {
        let registry = makeRegistry()
        let clients = [
            makeClient(bundleIdentifier: "com.example.zulu", displayName: "Zulu"),
            makeClient(bundleIdentifier: "com.example.bravo", displayName: "Bravo"),
            makeClient(bundleIdentifier: "com.example.alpha", displayName: "Alpha"),
            makeClient(bundleIdentifier: "com.example.alpha2", displayName: "alpha")
        ]

        registry.update(
            nativeClients: clients,
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertEqual(
            registry.records.map(\.displayName),
            ["alpha", "Alpha", "Bravo", "Zulu"]
        )

        let sameName = makeRegistry()
        sameName.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.zeta", displayName: "Same"),
                makeClient(bundleIdentifier: "com.example.alpha", displayName: "Same")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        XCTAssertEqual(
            sameName.records.map(\.id),
            ["app:com.example.alpha", "app:com.example.zeta"]
        )
    }

    func testNewRecordTakesItsAlphabeticalPlace() {
        let registry = makeRegistry()
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.bravo", displayName: "Bravo")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.alpha", displayName: "Alpha"),
                makeClient(bundleIdentifier: "com.example.charlie", displayName: "Charlie")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertEqual(registry.records.map(\.displayName), ["Alpha", "Bravo", "Charlie"])
    }

    // MARK: - Enabled, forget and persistence

    func testEnabledStateAndExclusionSets() {
        let registry = makeRegistry()
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.Player", displayName: "Player")
            ],
            bridgeInstances: [
                makeInstance(
                    id: "one",
                    tabs: [
                        makeBridgeTab(
                            tabId: 1,
                            title: "Title",
                            url: "https://www.example.com/a",
                            mediaTitle: "Song"
                        )
                    ]
                )
            ],
            isRunningRegularApplication: { _ in true }
        )

        let app = try! XCTUnwrap(registry.records.first { $0.kind == .app })
        let web = try! XCTUnwrap(registry.records.first { $0.kind == .web })
        registry.setEnabled(false, for: app.id)
        registry.setEnabled(false, for: web.id)

        XCTAssertEqual(registry.disabledAppBundleIDs, ["com.example.player"])
        XCTAssertEqual(registry.disabledWebHosts, ["example.com"])

        // Discovery still updates a disabled controller, so lastSeen stays
        // current and the row's name/subtitle can change.
        let previousLastSeen = try! XCTUnwrap(
            registry.records.first { $0.id == app.id }?.lastSeen
        )
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.Player", displayName: "Renamed")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true },
            now: Date().addingTimeInterval(5)
        )
        let updated = try! XCTUnwrap(registry.records.first { $0.id == app.id })
        XCTAssertFalse(updated.enabled)
        XCTAssertEqual(updated.displayName, "Renamed")
        XCTAssertGreaterThan(updated.lastSeen, previousLastSeen)
    }

    func testEnabledStatePersists() {
        let file = directory.appendingPathComponent("registry.json")
        let registry = ControllerRegistry(
            fileURL: file,
            discoveryEnabled: false,
            notificationCenter: NotificationCenter()
        )
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.Player", displayName: "Player")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        let id = registry.records[0].id
        registry.setEnabled(false, for: id)
        registry.flush()

        let reloaded = ControllerRegistry(
            fileURL: file,
            discoveryEnabled: false,
            notificationCenter: NotificationCenter()
        )
        XCTAssertEqual(reloaded.records.count, 1)
        XCTAssertEqual(reloaded.records[0].id, id)
        XCTAssertFalse(reloaded.records[0].enabled)
    }

    func testForgetRemovesAndRediscoveryCreatesANewRecord() {
        let registry = makeRegistry()
        let client = makeClient(
            bundleIdentifier: "com.example.Player",
            displayName: "Player"
        )
        registry.update(
            nativeClients: [client],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        let first = registry.records[0]
        registry.forget(id: first.id)
        XCTAssertTrue(registry.records.isEmpty)

        registry.update(
            nativeClients: [client],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        let rediscovered = registry.records[0]
        XCTAssertEqual(rediscovered.id, first.id)
        XCTAssertTrue(rediscovered.enabled)
        XCTAssertGreaterThanOrEqual(rediscovered.firstSeen, first.firstSeen)
    }

    func testCorruptJSONStartsEmpty() throws {
        let file = directory.appendingPathComponent("registry.json")
        try Data("{ not json".utf8).write(to: file)

        let registry = ControllerRegistry(
            fileURL: file,
            discoveryEnabled: false,
            notificationCenter: NotificationCenter()
        )

        XCTAssertTrue(registry.records.isEmpty)
    }

    func testUnknownVersionStartsEmpty() throws {
        let file = directory.appendingPathComponent("registry.json")
        let payload = """
        {"version":99,"controllers":[]}
        """
        try Data(payload.utf8).write(to: file)

        let registry = ControllerRegistry(
            fileURL: file,
            discoveryEnabled: false,
            notificationCenter: NotificationCenter()
        )

        XCTAssertTrue(registry.records.isEmpty)
    }

    // MARK: - Filter

    func testFilterMatchesNameAndDetail() {
        let registry = makeRegistry()
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.Cafe", displayName: "Café Player")
            ],
            bridgeInstances: [
                makeInstance(
                    id: "one",
                    tabs: [
                        makeBridgeTab(
                            tabId: 1,
                            title: "A Song",
                            url: "https://youtube.com/watch",
                            mediaTitle: "A Song"
                        )
                    ]
                )
            ],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertEqual(registry.records(matching: "cafe").map(\.id), ["app:com.example.cafe"])
        XCTAssertEqual(
            registry.records(matching: "com.example").map(\.id),
            ["app:com.example.cafe"]
        )
        XCTAssertEqual(registry.records(matching: "youtube").map(\.id), ["web:youtube.com"])
        XCTAssertEqual(registry.records(matching: "a song").map(\.id), ["web:youtube.com"])
        XCTAssertTrue(registry.records(matching: "no such controller").isEmpty)
        XCTAssertEqual(registry.records(matching: "  ").count, 2)
    }

    // MARK: - Sonos boundary

    func testStoreSectionsSortFilterAndSonosBoundary() {
        let registry = makeRegistry()
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.zulu", displayName: "Zulu App"),
                makeClient(bundleIdentifier: "com.example.alpha", displayName: "Alpha App")
            ],
            bridgeInstances: [
                makeInstance(
                    id: "store-test",
                    tabs: [
                        makeBridgeTab(
                            tabId: 1,
                            title: "YouTube",
                            url: "https://youtube.com/watch",
                            mediaTitle: "Video"
                        )
                    ]
                )
            ],
            isRunningRegularApplication: { _ in true }
        )

        let kitchen = FakeSonosRoom(name: "Kitchen", enabled: false)
        let living = FakeSonosRoom(name: "Living Room", enabled: true)
        let store = ControllersStore(
            registry: registry,
            sonosRooms: { [kitchen, living] },
            refreshSonos: {}
        )

        XCTAssertEqual(store.sections.map(\.id), ["apps", "web", "sonos"])
        XCTAssertEqual(store.sections[0].rows.map(\.displayName), ["Alpha App", "Zulu App"])
        XCTAssertEqual(store.sections[2].rows.map(\.displayName), ["Kitchen", "Living Room"])
        XCTAssertTrue(store.sections[2].rows.allSatisfy { !$0.canForget })

        store.filterText = "youtube"
        XCTAssertEqual(store.sections.map(\.id), ["web"])

        store.filterText = "living"
        XCTAssertEqual(store.sections.map(\.id), ["sonos"])

        store.filterText = "no-match"
        XCTAssertTrue(store.sections.isEmpty)
        XCTAssertTrue(store.isFiltering)

        store.filterText = ""
        let kitchenRow = store.sections[2].rows[0]
        store.setEnabled(true, for: kitchenRow)
        XCTAssertTrue(kitchen.enabled)
    }

    func testSonosIsNeverStoredAndDisabledSonosRoomsIsUntouched() {
        let defaults = UserDefaults.standard
        let original = defaults.stringArray(forKey: "DisabledSonosRooms")
        defaults.set(["room-uuid"], forKey: "DisabledSonosRooms")

        let registry = makeRegistry()
        registry.update(
            nativeClients: [
                makeClient(
                    bundleIdentifier: "com.sonos.maccontroller2",
                    displayName: "Sonos"
                )
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )

        XCTAssertTrue(registry.records.isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: "DisabledSonosRooms"), ["room-uuid"])

        if let original {
            defaults.set(original, forKey: "DisabledSonosRooms")
        } else {
            defaults.removeObject(forKey: "DisabledSonosRooms")
        }
    }

    // MARK: - Source filtering

    func testNativeAdaptersSkipDisabledBundleIdentifiers() {
        let clients = [
            makeClient(bundleIdentifier: "com.example.enabled", displayName: "Enabled"),
            makeClient(bundleIdentifier: "com.example.disabled", displayName: "Disabled")
        ]
        let adapters = NowPlayingNativeTabs.tabs(
            for: clients,
            disabledBundleIDs: ["com.example.disabled"]
        )

        XCTAssertEqual(adapters.map(\.displayName), ["Enabled"])
    }

    func testBrowserAdaptersSkipDisabledWebHosts() {
        let instance = makeInstance(
            id: "filter-test-\(UUID().uuidString)",
            tabs: [
                makeBridgeTab(
                    tabId: 1,
                    title: "YouTube",
                    url: "https://youtube.com/watch",
                    mediaTitle: "Video"
                ),
                makeBridgeTab(
                    tabId: 2,
                    title: "Example",
                    url: "https://example.com/watch",
                    mediaTitle: "Song"
                )
            ]
        )
        let adapters = NowPlayingBrowserTabs.tabs(
            instances: [instance],
            clients: [],
            disabledWebHosts: ["youtube.com"]
        )

        XCTAssertEqual(adapters.count, 1)
        XCTAssertEqual(adapters[0].bridgeTabSnapshot.url, "https://example.com/watch")
    }

    func testPauseAllSkipsExcludedNativeAndWebPlayers() {
        let bridgeRouting = CommandRouterTests.FakeBridgeRouting()
        let instance = makeInstance(
            id: "pause-all-test-\(UUID().uuidString)",
            tabs: [
                makeBridgeTab(
                    tabId: 1,
                    title: "Excluded web",
                    url: "https://excluded.example/watch",
                    mediaTitle: "Song",
                    playbackState: "playing"
                ),
                makeBridgeTab(
                    tabId: 2,
                    title: "Included web",
                    url: "https://included.example/watch",
                    mediaTitle: "Song",
                    playbackState: "playing"
                )
            ]
        )
        bridgeRouting.instances = [instance]
        bridgeRouting.activeInstanceIDs = [instance.instanceId]

        let routing = FakeNowPlayingRouting()
        routing.clientList = [
            makeClient(
                bundleIdentifier: "com.example.excluded",
                displayName: "Excluded app",
                isPlaying: true
            ),
            makeClient(
                bundleIdentifier: "com.example.included",
                displayName: "Included app",
                isPlaying: true
            )
        ]
        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridgeRouting,
            sonosTabs: { [] },
            disabledAppBundleIDs: { ["com.example.excluded"] },
            disabledWebHosts: { ["excluded.example"] }
        )

        _ = router.pauseOtherPlayingPlayers(excluding: nil)

        XCTAssertEqual(routing.pausedBundles, ["com.example.included"])
        XCTAssertEqual(
            bridgeRouting.commands.map { $0.tabId },
            [2]
        )
    }

    // MARK: - Active exclusion re-election

    func testExcludedControllersIgnoreDirectCommands() {
        let routing = FakeNowPlayingRouting()
        let excludedClient = makeClient(
            bundleIdentifier: "com.example.excluded",
            displayName: "Excluded",
            isPlaying: true
        )
        routing.clientList = [excludedClient]

        let bridgeRouting = CommandRouterTests.FakeBridgeRouting()
        let instance = makeInstance(
            id: "direct-command-\(UUID().uuidString)",
            tabs: [
                makeBridgeTab(
                    tabId: 1,
                    title: "Excluded web",
                    url: "https://excluded.example/watch",
                    mediaTitle: "Song",
                    playbackState: "playing"
                )
            ]
        )
        bridgeRouting.instances = [instance]
        bridgeRouting.activeInstanceIDs = [instance.instanceId]
        let adapters = NowPlayingBrowserTabs.tabs(
            instances: [instance],
            clients: [],
            disabledWebHosts: []
        )
        let bridge = try! XCTUnwrap(adapters.first)

        let router = CommandRouter(
            routing: routing,
            bridgeRouting: bridgeRouting,
            sonosTabs: { [] },
            disabledAppBundleIDs: { ["com.example.excluded"] },
            disabledWebHosts: { ["excluded.example"] }
        )

        XCTAssertFalse(router.perform(command: .toggle, client: excludedClient))
        XCTAssertFalse(router.performPause(for: excludedClient))
        XCTAssertFalse(router.perform(command: .toggle, bridge: bridge))
        XCTAssertFalse(router.performPause(for: bridge))
        XCTAssertTrue(routing.sentCommands.isEmpty)
        XCTAssertTrue(bridgeRouting.commands.isEmpty)
    }

    func testDroppingExcludedActiveTabDoesNotPause() {
        let registry = makeRegistry()
        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "fake-player", displayName: "Fake")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        registry.setEnabled(false, for: "app:fake-player")

        let tab = FakePlayerTab()
        let selection = BSActiveTab()
        selection.activeTab = tab

        XCTAssertTrue(
            ControllerExclusion.dropExcludedActiveTab(in: selection, registry: registry)
        )
        XCTAssertNil(selection.activeTab)
        XCTAssertEqual(tab.pauseCount, 0)
    }

    func testNotificationFiresOnlyForVisibleChanges() {
        let center = NotificationCenter()
        let registry = ControllerRegistry(
            fileURL: directory.appendingPathComponent("registry.json"),
            discoveryEnabled: false,
            notificationCenter: center
        )
        var notifications = 0
        let observer = center.addObserver(
            forName: ControllerRegistry.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            notifications += 1
        }
        defer { center.removeObserver(observer) }

        let client = makeClient(bundleIdentifier: "com.example.Player", displayName: "Player")
        registry.update(
            nativeClients: [client],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        XCTAssertEqual(notifications, 1)

        registry.update(
            nativeClients: [client],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true },
            now: Date().addingTimeInterval(10)
        )
        XCTAssertEqual(notifications, 1)

        registry.update(
            nativeClients: [
                makeClient(bundleIdentifier: "com.example.Player", displayName: "Renamed")
            ],
            bridgeInstances: [],
            isRunningRegularApplication: { _ in true }
        )
        XCTAssertEqual(notifications, 2)
    }

    // MARK: - XPC pause policy

    func testPauseOthersPolicySkipsExcludedBundleIdentifiers() {
        let clients = [
            makeClient(
                bundleIdentifier: "com.example.excluded",
                displayName: "Excluded",
                isPlaying: true
            ),
            makeClient(
                bundleIdentifier: "com.example.included",
                displayName: "Included",
                isPlaying: true
            ),
            makeClient(
                bundleIdentifier: "com.example.included",
                displayName: "Included duplicate",
                isPlaying: true
            ),
            makeClient(
                bundleIdentifier: "com.example.paused",
                displayName: "Paused",
                isPlaying: false
            )
        ]

        let targets = NowPlayingPauseOthersPolicy.targets(
            clients: clients,
            excludingBundleIdentifier: nil,
            excludedBundleIdentifiers: ["com.example.excluded"]
        )
        XCTAssertEqual(targets, ["com.example.included"])

        let selectedExcluded = NowPlayingPauseOthersPolicy.targets(
            clients: clients,
            excludingBundleIdentifier: "com.example.included",
            excludedBundleIdentifiers: []
        )
        XCTAssertEqual(selectedExcluded, ["com.example.excluded"])
    }

    // MARK: - Helpers

    private func makeRegistry() -> ControllerRegistry {
        ControllerRegistry(
            fileURL: directory.appendingPathComponent("registry-\(UUID().uuidString).json"),
            discoveryEnabled: false,
            notificationCenter: NotificationCenter()
        )
    }

    private func makeClient(
        bundleIdentifier: String,
        displayName: String? = "Player",
        title: String? = "Song",
        isPlaying: Bool = false
    ) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: "\(bundleIdentifier)#1",
            bundleIdentifier: bundleIdentifier,
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: displayName,
            title: title,
            artist: title == nil ? nil : "Artist",
            album: nil,
            isPlaying: isPlaying,
            playbackRate: isPlaying ? 1 : 0,
            duration: 200,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: [
                NowPlayingCommand(identifier: 1, name: "Pause", enabled: true),
                NowPlayingCommand(identifier: 2, name: "TogglePlayPause", enabled: true)
            ],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
    }

    private func makeInstance(
        id: String,
        tabs: [BrowserBridgeTab]
    ) -> BrowserBridgeInstance {
        BrowserBridgeInstance(
            instanceId: id,
            browser: "Chromium",
            bundleIdentifier: "org.chromium.Chromium",
            processIdentifier: 1,
            protocolVersion: 1,
            tabs: tabs,
            lastUpdatedAt: Date()
        )
    }

    private func makeBridgeTab(
        tabId: Int,
        title: String,
        url: String?,
        mediaTitle: String?,
        playbackState: String = "paused"
    ) -> BrowserBridgeTab {
        BrowserBridgeTab(
            tabId: tabId,
            windowId: 1,
            active: false,
            title: title,
            url: url,
            mediaTitle: mediaTitle,
            artist: "Artist",
            album: nil,
            playbackState: playbackState,
            position: 1,
            duration: 200,
            artworkURLs: [],
            updatedAt: Date()
        )
    }
}

private final class FakeSonosRoom: NSObject, SonosRoom {
    let displayName: String
    var enabled: Bool

    init(name: String, enabled: Bool) {
        self.displayName = name
        self.enabled = enabled
        super.init()
    }
}

private final class FakePlayerTab: TabAdapter {
    var pauseCount = 0

    override func key() -> String! {
        "fake-player"
    }

    override func isPlaying() -> Bool {
        true
    }

    override func pause() -> Bool {
        pauseCount += 1
        return true
    }
}

private final class FakeNowPlayingRouting: NowPlayingRouting {
    var targetedCommandsAvailable = true
    var clientList: [NowPlayingClient] = []
    var pausedBundles: [String] = []
    var sentCommands: [Int] = []

    func client(matching bundleIdentifier: String, forceRefresh: Bool) -> NowPlayingClient? {
        clientList.first {
            ($0.effectiveBundleIdentifier ?? "").lowercased() == bundleIdentifier.lowercased()
        }
    }

    func clients(forceRefresh: Bool) -> [NowPlayingClient] {
        clientList
    }

    func sendCommand(
        _ command: Int,
        to bundleIdentifier: String,
        hold: TimeInterval
    ) -> NowPlayingCommandResult? {
        sentCommands.append(command)
        if command == 1 {
            pausedBundles.append(bundleIdentifier)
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
        NowPlayingPauseOthersResult(paused: [], failed: [])
    }
}
