//
//  BrowserBridgeTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import XCTest

@testable import Beardie

final class BrowserBridgeTests: XCTestCase {

    func testParsesHello() throws {
        let data = Data(
            """
            {"type":"hello","protocolVersion":1,"instanceId":"inst","browser":"org.chromium.Chromium","bundleId":"org.chromium.Chromium","processIdentifier":123}
            """.utf8
        )
        guard case .hello(let hello) = BrowserBridgeIncomingMessage.parse(data) else {
            return XCTFail("Expected hello")
        }
        XCTAssertEqual(hello.protocolVersion, 1)
        XCTAssertEqual(hello.instanceId, "inst")
        XCTAssertEqual(hello.browser, "org.chromium.Chromium")
        XCTAssertEqual(hello.processIdentifier, 123)
    }

    func testParsesStateWithMediaFields() throws {
        let data = Data(
            """
            {
              "type":"state",
              "instanceId":"inst",
              "tabs":[{
                "tabId":1,
                "windowId":2,
                "active":true,
                "title":"Tab",
                "url":"https://example.com/page",
                "mediaTitle":"Track",
                "artist":"Artist",
                "album":"Album",
                "playbackState":"playing",
                "position":10.5,
                "duration":200,
                "artworkURLs":["https://example.com/a.jpg"],
                "updatedAt":1800000000000
              }]
            }
            """.utf8
        )
        guard case .state(let state) = BrowserBridgeIncomingMessage.parse(data) else {
            return XCTFail("Expected state")
        }
        XCTAssertEqual(state.instanceId, "inst")
        XCTAssertEqual(state.tabs.count, 1)
        let tab = try XCTUnwrap(state.tabs.first)
        XCTAssertEqual(tab.tabId, 1)
        XCTAssertEqual(tab.windowId, 2)
        XCTAssertTrue(tab.active)
        XCTAssertEqual(tab.mediaTitle, "Track")
        XCTAssertEqual(tab.artist, "Artist")
        XCTAssertEqual(tab.playbackState, "playing")
        XCTAssertEqual(tab.position, 10.5)
        XCTAssertEqual(tab.artworkURLs, ["https://example.com/a.jpg"])
    }

    func testParsesAck() {
        let data = Data(#"{"type":"ack","requestId":"req","success":false,"error":"no-tab"}"#.utf8)
        guard case .ack(let ack) = BrowserBridgeIncomingMessage.parse(data) else {
            return XCTFail("Expected ack")
        }
        XCTAssertEqual(ack.requestId, "req")
        XCTAssertFalse(ack.success)
        XCTAssertEqual(ack.error, "no-tab")
    }

    func testParsesDiagnostic() {
        let data = Data(#"{"type":"diagnostic","event":"activate","message":"{\"focused\":true}"}"#.utf8)
        guard case .diagnostic(let diagnostic) = BrowserBridgeIncomingMessage.parse(data) else {
            return XCTFail("Expected diagnostic")
        }
        XCTAssertEqual(diagnostic.event, "activate")
        XCTAssertEqual(diagnostic.message, #"{"focused":true}"#)
    }

    func testIsActiveAndConfigureMessageEncoding() throws {
        let isActive = try XCTUnwrap(
            BrowserBridgeOutgoingMessage.isActive(requestId: "req", tabId: 5, windowId: 2)
        )
        let isActiveObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: isActive) as? [String: Any]
        )
        XCTAssertEqual(isActiveObject["type"] as? String, "isActive")
        XCTAssertEqual(isActiveObject["requestId"] as? String, "req")
        XCTAssertEqual(isActiveObject["tabId"] as? Int, 5)
        XCTAssertEqual(isActiveObject["windowId"] as? Int, 2)

        let configure = try XCTUnwrap(BrowserBridgeOutgoingMessage.configure(debug: true))
        let configureObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: configure) as? [String: Any]
        )
        XCTAssertEqual(configureObject["type"] as? String, "configure")
        XCTAssertEqual(configureObject["debug"] as? Bool, true)
    }

    func testUnknownMessagesAreIgnored() {
        if case .unknown = BrowserBridgeIncomingMessage.parse(Data("not json".utf8)) {
            // Expected.
        } else {
            XCTFail("Expected unknown for invalid JSON")
        }

        if case .unknown = BrowserBridgeIncomingMessage.parse(Data(#"{"type":"other"}"#.utf8)) {
            // Expected.
        } else {
            XCTFail("Expected unknown for an unsupported type")
        }
    }

    func testGetStateMessageEncoding() throws {
        let data = try XCTUnwrap(BrowserBridgeOutgoingMessage.getState(requestId: "req"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "getState")
        XCTAssertEqual(object["requestId"] as? String, "req")
    }

    func testActivateAndRestoreMessageEncoding() throws {
        let activate = try XCTUnwrap(
            BrowserBridgeOutgoingMessage.activateTab(requestId: "req", tabId: 5, windowId: 2)
        )
        let activateObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: activate) as? [String: Any]
        )
        XCTAssertEqual(activateObject["type"] as? String, "activateTab")
        XCTAssertEqual(activateObject["requestId"] as? String, "req")
        XCTAssertEqual(activateObject["tabId"] as? Int, 5)
        XCTAssertEqual(activateObject["windowId"] as? Int, 2)

        let restore = try XCTUnwrap(
            BrowserBridgeOutgoingMessage.restoreTab(requestId: "req2", tabId: 5, windowId: 2)
        )
        let restoreObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: restore) as? [String: Any]
        )
        XCTAssertEqual(restoreObject["type"] as? String, "restoreTab")
        XCTAssertEqual(restoreObject["requestId"] as? String, "req2")
    }

    func testCommandMessageEncoding() throws {
        let data = try XCTUnwrap(
            BrowserBridgeOutgoingMessage.command(requestId: "req", tabId: 5, command: "next")
        )
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["type"] as? String, "command")
        XCTAssertEqual(object["requestId"] as? String, "req")
        XCTAssertEqual(object["tabId"] as? Int, 5)
        XCTAssertEqual(object["command"] as? String, "next")

        let seek = try XCTUnwrap(
            BrowserBridgeOutgoingMessage.command(requestId: "req2", tabId: 5, command: "seek", position: 42)
        )
        let seekObject = try XCTUnwrap(JSONSerialization.jsonObject(with: seek) as? [String: Any])
        XCTAssertEqual(seekObject["position"] as? Double, 42)

        let offsetNext = try XCTUnwrap(
            BrowserBridgeOutgoingMessage.command(
                requestId: "req3",
                tabId: 5,
                command: "next",
                offset: 30
            )
        )
        let offsetObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: offsetNext) as? [String: Any]
        )
        XCTAssertEqual(offsetObject["command"] as? String, "next")
        XCTAssertEqual(offsetObject["offset"] as? Double, 30)
    }
}

final class BrowserTargetResolverTests: XCTestCase {

    func testResolvesExactBrowserTrack() {
        let now = Date()
        let target = BrowserTargetResolver.resolve(
            client: makeClient(
                title: "Song",
                artist: "Artist",
                bundleIdentifier: "com.google.Chrome.helper",
                parentBundleIdentifier: "com.google.Chrome",
                duration: 200,
                elapsedTime: 30
            ),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [
                        makeTab(
                            tabId: 7,
                            mediaTitle: "Song",
                            artist: "Artist",
                            playbackState: "playing",
                            position: 30,
                            duration: 200,
                            updatedAt: now
                        )
                    ],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertEqual(target?.tabId, 7)
        XCTAssertEqual(target?.instanceId, "instance")
        XCTAssertEqual(target?.browserBundleIdentifier, "com.google.Chrome")
    }

    func testResolvesPausedPlayer() {
        let now = Date()
        let target = BrowserTargetResolver.resolve(
            client: makeClient(
                title: "Song",
                artist: "Artist",
                bundleIdentifier: "com.google.Chrome",
                isPlaying: false
            ),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [
                        makeTab(
                            mediaTitle: "Song",
                            artist: "Artist",
                            playbackState: "paused",
                            updatedAt: now
                        )
                    ],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertEqual(target?.tabId, 7)
    }

    func testRejectsDifferentBrowserBundle() {
        let now = Date()
        let target = BrowserTargetResolver.resolve(
            client: makeClient(
                title: "Song",
                artist: "Artist",
                bundleIdentifier: "com.apple.Safari"
            ),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [
                        makeTab(mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: now)
                    ],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertNil(target)
    }

    func testMatchesChromeHelperBundle() {
        let now = Date()
        let target = BrowserTargetResolver.resolve(
            client: makeClient(
                title: "Song",
                artist: "Artist",
                bundleIdentifier: "com.google.Chrome.helper"
            ),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [makeTab(mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: now)],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertNotNil(target)
    }

    func testRejectsAmbiguousTabs() {
        let now = Date()
        let tabs = [
            makeTab(tabId: 1, mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: now),
            makeTab(tabId: 2, mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: now)
        ]
        let target = BrowserTargetResolver.resolve(
            client: makeClient(title: "Song", artist: "Artist", bundleIdentifier: "com.google.Chrome"),
            instances: [makeInstance(bundleIdentifier: "com.google.Chrome", tabs: tabs, updatedAt: now)],
            now: now
        )

        XCTAssertNil(target)
    }

    func testPrefersPlayingTab() {
        let now = Date()
        let tabs = [
            makeTab(tabId: 1, active: true, mediaTitle: "Song", artist: "Artist", playbackState: "paused", updatedAt: now),
            makeTab(tabId: 2, mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: now)
        ]
        let target = BrowserTargetResolver.resolve(
            client: makeClient(title: "Song", artist: "Artist", bundleIdentifier: "com.google.Chrome"),
            instances: [makeInstance(bundleIdentifier: "com.google.Chrome", tabs: tabs, updatedAt: now)],
            now: now
        )

        XCTAssertEqual(target?.tabId, 2)
    }

    func testRejectsStaleInstance() {
        let now = Date()
        let stale = now.addingTimeInterval(-60)
        let target = BrowserTargetResolver.resolve(
            client: makeClient(title: "Song", artist: "Artist", bundleIdentifier: "com.google.Chrome"),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [makeTab(mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: stale)],
                    updatedAt: stale
                )
            ],
            now: now
        )

        XCTAssertNil(target)
    }

    func testRejectsConflictingArtist() {
        let now = Date()
        let target = BrowserTargetResolver.resolve(
            client: makeClient(
                title: "Song",
                artist: "Artist",
                bundleIdentifier: "com.google.Chrome",
                duration: 200,
                elapsedTime: 30
            ),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [
                        makeTab(
                            mediaTitle: "Song",
                            artist: "Different Artist",
                            playbackState: "playing",
                            position: 30,
                            duration: 200,
                            updatedAt: now
                        )
                    ],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertNil(target)
    }

    func testPicksTheInstanceWithMatchingTrack() {
        let now = Date()
        let instances = [
            makeInstance(
                instanceId: "first",
                bundleIdentifier: "com.google.Chrome",
                tabs: [makeTab(mediaTitle: "Other Song", artist: "Other Artist", playbackState: "playing", updatedAt: now)],
                updatedAt: now
            ),
            makeInstance(
                instanceId: "second",
                bundleIdentifier: "com.google.Chrome",
                tabs: [makeTab(mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: now)],
                updatedAt: now
            )
        ]
        let target = BrowserTargetResolver.resolve(
            client: makeClient(title: "Song", artist: "Artist", bundleIdentifier: "com.google.Chrome"),
            instances: instances,
            now: now
        )

        XCTAssertEqual(target?.instanceId, "second")
    }

    func testRejectsStaleTab() {
        let now = Date()
        let stale = now.addingTimeInterval(-60)
        let target = BrowserTargetResolver.resolve(
            client: makeClient(title: "Song", artist: "Artist", bundleIdentifier: "com.google.Chrome"),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [makeTab(mediaTitle: "Song", artist: "Artist", playbackState: "playing", updatedAt: stale)],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertNil(target)
    }

    func testRejectsUnrelatedTitle() {
        let now = Date()
        let target = BrowserTargetResolver.resolve(
            client: makeClient(title: "Song", artist: "Artist", bundleIdentifier: "com.google.Chrome"),
            instances: [
                makeInstance(
                    bundleIdentifier: "com.google.Chrome",
                    tabs: [makeTab(mediaTitle: "Completely Different", artist: "Artist", playbackState: "playing", updatedAt: now)],
                    updatedAt: now
                )
            ],
            now: now
        )

        XCTAssertNil(target)
    }

    func testBridgeTabAdapterExposesMediaState() {
        let now = Date()
        let adapter = BrowserBridgeTabAdapter(
            instance: makeInstance(
                instanceId: "instance",
                bundleIdentifier: "com.google.Chrome",
                tabs: [],
                updatedAt: now
            ),
            tab: makeTab(
                tabId: 42,
                mediaTitle: "Song",
                artist: "Artist",
                playbackState: "paused",
                updatedAt: now
            )
        )

        XCTAssertEqual(adapter.title(), "Song")
        XCTAssertEqual(adapter.key(), "instance#42")
        XCTAssertFalse(adapter.isPlaying())
        XCTAssertEqual(adapter.browserDisplayName, "com.google.Chrome")
    }

    // MARK: - System First metadata

    func testSinglePlayingTabIsMatchedDespiteDocumentTitle() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Koel ♫ Music",
            artist: nil,
            playbackState: "playing",
            position: 12,
            duration: 200,
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.apple.Safari", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "Summer Connection",
            artist: "Taeko Ohnuki",
            album: "Sunshower",
            bundleIdentifier: "com.apple.WebKit.GPU",
            parentBundleIdentifier: "com.apple.Safari",
            duration: 210,
            elapsedTime: 30
        )

        let match = BrowserTargetResolver.resolveClient(
            instance: instance,
            tab: tab,
            clients: [client],
            now: now
        )
        XCTAssertEqual(match?.title, "Summer Connection")

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tab, systemClient: match)
        XCTAssertEqual(metadata.title, "Summer Connection")
        XCTAssertEqual(metadata.artist, "Taeko Ohnuki")
        XCTAssertEqual(metadata.album, "Sunshower")
        XCTAssertEqual(metadata.source, .system)
        XCTAssertEqual(metadata.position, 30)
        XCTAssertEqual(metadata.duration, 210)
        XCTAssertEqual(metadata.progressSource, .system)
    }

    func testMissingSystemFieldsUsePageValues() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Page Title",
            artist: "Page Artist",
            album: "Page Album",
            playbackState: "playing",
            position: 12,
            duration: 200,
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "System Title",
            artist: nil,
            album: nil,
            bundleIdentifier: "com.google.Chrome"
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tab, systemClient: client)
        XCTAssertEqual(metadata.title, "System Title")
        XCTAssertEqual(metadata.artist, "Page Artist")
        XCTAssertEqual(metadata.album, "Page Album")
        XCTAssertEqual(metadata.source, .mixed)
        XCTAssertEqual(metadata.position, 12)
        XCTAssertEqual(metadata.progressSource, .page)
    }

    func testPausedTabMatchesPausedSystemClient() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Page Title",
            artist: "Page Artist",
            playbackState: "paused",
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "System Title",
            artist: "System Artist",
            bundleIdentifier: "com.google.Chrome",
            isPlaying: false
        )

        let match = BrowserTargetResolver.resolveClient(
            instance: instance,
            tab: tab,
            clients: [client],
            now: now
        )
        XCTAssertEqual(match?.title, "System Title")

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tab, systemClient: match)
        XCTAssertEqual(metadata.title, "System Title")
        XCTAssertEqual(metadata.artist, "System Artist")
        XCTAssertEqual(metadata.source, .system)
    }

    func testPausedTabWithNoSystemMatchUsesPageMetadata() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Page Title",
            artist: "Page Artist",
            playbackState: "paused",
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: [tab], updatedAt: now)

        XCTAssertNil(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tab,
                clients: [],
                now: now
            )
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tab, systemClient: nil)
        XCTAssertEqual(metadata.title, "Page Title")
        XCTAssertEqual(metadata.artist, "Page Artist")
        XCTAssertEqual(metadata.source, .page)
    }

    func testPausedTabWithAmbiguousSystemClientsUsesPageMetadata() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Same Song",
            artist: "Same Artist",
            playbackState: "paused",
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: [tab], updatedAt: now)
        let clients = [
            makeClient(
                title: "Same Song",
                artist: "Same Artist",
                bundleIdentifier: "com.google.Chrome",
                isPlaying: false
            ),
            makeClient(
                title: "Same Song",
                artist: "Same Artist",
                bundleIdentifier: "com.google.Chrome",
                isPlaying: false
            )
        ]

        XCTAssertNil(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tab,
                clients: clients,
                now: now
            )
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tab, systemClient: nil)
        XCTAssertEqual(metadata.title, "Same Song")
        XCTAssertEqual(metadata.source, .page)
    }

    func testPausedTabWithinInstanceLifetimeMatches() {
        let now = Date()
        let oldTabDate = now.addingTimeInterval(-60)
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Paused Song",
            artist: "Artist",
            playbackState: "paused",
            updatedAt: oldTabDate
        )
        let instance = makeInstance(
            bundleIdentifier: "com.google.Chrome",
            tabs: [tab],
            updatedAt: now
        )
        let client = makeClient(
            title: "Paused Song",
            artist: "Artist",
            bundleIdentifier: "com.google.Chrome",
            isPlaying: false
        )

        XCTAssertEqual(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tab,
                clients: [client],
                now: now
            )?.title,
            "Paused Song"
        )
    }

    func testAmbiguousPlayingTabsUsePageMetadata() {
        let now = Date()
        let tabs = [
            makeTab(tabId: 1, mediaTitle: "Same Song", artist: "Same Artist", playbackState: "playing", updatedAt: now),
            makeTab(tabId: 2, mediaTitle: "Same Song", artist: "Same Artist", playbackState: "playing", updatedAt: now)
        ]
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: tabs, updatedAt: now)
        let client = makeClient(
            title: "Same Song",
            artist: "Same Artist",
            bundleIdentifier: "com.google.Chrome"
        )

        XCTAssertNil(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tabs[0],
                clients: [client],
                now: now
            )
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tabs[0], systemClient: nil)
        XCTAssertEqual(metadata.title, "Same Song")
        XCTAssertEqual(metadata.artist, "Same Artist")
        XCTAssertEqual(metadata.source, .page)
    }

    func testProgressFallsBackToPageWhenSystemProgressIsIncomplete() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Page Title",
            artist: "Page Artist",
            playbackState: "playing",
            position: 12,
            duration: 200,
            updatedAt: now
        )
        let client = makeClient(
            title: "System Title",
            artist: nil,
            bundleIdentifier: "com.google.Chrome",
            duration: 200,
            elapsedTime: nil
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(tab: tab, systemClient: client)
        XCTAssertEqual(metadata.position, 12)
        XCTAssertEqual(metadata.duration, 200)
        XCTAssertEqual(metadata.progressSource, .page)
    }

    func testPausedSystemClientMatchesWithDirectPairing() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Page Title",
            artist: "Page Artist",
            playbackState: "paused",
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "System Title",
            artist: "System Artist",
            bundleIdentifier: "com.google.Chrome",
            isPlaying: false
        )

        XCTAssertEqual(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tab,
                clients: [client],
                now: now
            )?.title,
            "System Title"
        )
    }

    func testSystemClientMustMatchBrowserBundle() {
        let now = Date()
        let tab = makeTab(
            tabId: 7,
            mediaTitle: "Page Title",
            artist: "Page Artist",
            playbackState: "playing",
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.google.Chrome", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "System Title",
            artist: "System Artist",
            bundleIdentifier: "com.apple.Safari"
        )

        XCTAssertNil(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: tab,
                clients: [client],
                now: now
            )
        )
    }

    func testReverseScoringSelectsTheMatchingTabAmongSeveralPlayingTabs() {
        let now = Date()
        let otherTab = makeTab(
            tabId: 1,
            mediaTitle: "Completely Different",
            artist: "Other Artist",
            playbackState: "playing",
            updatedAt: now
        )
        let songTab = makeTab(
            tabId: 2,
            mediaTitle: "Song",
            artist: "Artist",
            playbackState: "playing",
            updatedAt: now
        )
        let instance = makeInstance(
            bundleIdentifier: "com.google.Chrome",
            tabs: [otherTab, songTab],
            updatedAt: now
        )
        let client = makeClient(
            title: "Song",
            artist: "Artist",
            bundleIdentifier: "com.google.Chrome",
            duration: 200,
            elapsedTime: 30
        )

        XCTAssertNil(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: otherTab,
                clients: [client],
                now: now
            )
        )
        XCTAssertEqual(
            BrowserTargetResolver.resolveClient(
                instance: instance,
                tab: songTab,
                clients: [client],
                now: now
            )?.title,
            "Song"
        )
    }

    func testBridgeTabAdapterMergesSystemMetadataIntoTitleAndTrackInfo() throws {
        let now = Date()
        let tab = makeTab(
            tabId: 42,
            mediaTitle: "Koel ♫ Music",
            artist: nil,
            playbackState: "playing",
            position: 12,
            duration: 200,
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.apple.Safari", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "Summer Connection",
            artist: "Taeko Ohnuki",
            album: "Sunshower",
            bundleIdentifier: "com.apple.WebKit.GPU",
            parentBundleIdentifier: "com.apple.Safari",
            duration: 210,
            elapsedTime: 30
        )
        let adapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: tab,
            systemClient: client
        )

        XCTAssertEqual(adapter.title(), "Summer Connection")
        XCTAssertTrue(adapter.isPlaying())

        let info = try XCTUnwrap(adapter.trackInfo())
        XCTAssertEqual(info.track, "Summer Connection")
        XCTAssertEqual(info.artist, "Taeko Ohnuki")
        XCTAssertEqual(info.album, "Sunshower")
        XCTAssertEqual(info.progress, "0:30 / 3:30")
    }

    func testSystemArtworkWinsForPlayingAndPausedTabs() throws {
        let now = Date()
        let pageArtwork = "https://example.com/page-cover.jpg"
        let systemArtwork = URL(string: "file:///Users/test/nowplaying-artwork/cover.avif")!
        let tab = makeTab(
            tabId: 42,
            mediaTitle: "Law of Nature",
            artist: "Taeko Ohnuki",
            playbackState: "playing",
            artworkURLs: [pageArtwork],
            updatedAt: now
        )
        let instance = makeInstance(bundleIdentifier: "com.apple.Safari", tabs: [tab], updatedAt: now)
        let client = makeClient(
            title: "Law of Nature",
            artist: "Taeko Ohnuki",
            album: "Sunshower",
            bundleIdentifier: "com.apple.WebKit.GPU",
            parentBundleIdentifier: "com.apple.Safari",
            artworkMimeType: "image/avif",
            artworkFingerprint: "fingerprint"
        )

        let playing = BrowserBridgeTabAdapter.mergedMetadata(
            tab: tab,
            systemClient: client,
            systemArtworkURL: systemArtwork
        )
        XCTAssertEqual(playing.artworkSource, .system)
        XCTAssertEqual(playing.artworkURLs, [systemArtwork.absoluteString])

        let adapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: tab,
            systemClient: client,
            systemArtworkURL: systemArtwork
        )
        let track = try XCTUnwrap(adapter.trackInfo())
        XCTAssertEqual((track.image as? URL)?.absoluteString, systemArtwork.absoluteString)

        let pausedTab = makeTab(
            tabId: 42,
            mediaTitle: "Law of Nature",
            artist: "Taeko Ohnuki",
            playbackState: "paused",
            artworkURLs: [pageArtwork],
            updatedAt: now
        )
        let paused = BrowserBridgeTabAdapter.mergedMetadata(
            tab: pausedTab,
            systemClient: client,
            systemArtworkURL: systemArtwork
        )
        XCTAssertEqual(paused.artworkSource, .system)
        XCTAssertEqual(paused.artworkURLs, [systemArtwork.absoluteString])
        XCTAssertEqual(paused.title, "Law of Nature")
        XCTAssertEqual(paused.artist, "Taeko Ohnuki")
        XCTAssertEqual(paused.album, "Sunshower")
        XCTAssertEqual(paused.source, .system)

        let pausedAdapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: pausedTab,
            systemClient: client,
            systemArtworkURL: systemArtwork
        )
        let pausedTrack = try XCTUnwrap(pausedAdapter.trackInfo())
        XCTAssertEqual(pausedTrack.track, "Law of Nature")
        XCTAssertEqual(pausedTrack.artist, "Taeko Ohnuki")
        XCTAssertEqual(pausedTrack.album, "Sunshower")
        XCTAssertEqual((pausedTrack.image as? URL)?.absoluteString, systemArtwork.absoluteString)
    }

    func testPausedTabWithoutSystemArtworkUsesPageArtwork() {
        let now = Date()
        let pageArtwork = "https://example.com/page-cover.jpg"
        let tab = makeTab(
            tabId: 42,
            mediaTitle: "Law of Nature",
            artist: "Taeko Ohnuki",
            playbackState: "paused",
            artworkURLs: [pageArtwork],
            updatedAt: now
        )
        let client = makeClient(
            title: "Law of Nature",
            artist: "Taeko Ohnuki",
            bundleIdentifier: "com.apple.Safari",
            isPlaying: false,
            artworkMimeType: "image/avif",
            artworkFingerprint: "fingerprint"
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(
            tab: tab,
            systemClient: client,
            systemArtworkURL: nil
        )
        XCTAssertEqual(metadata.source, .system)
        XCTAssertEqual(metadata.artworkSource, .page)
        XCTAssertEqual(metadata.artworkURLs, [pageArtwork])
    }

    func testSystemArtworkFallsBackToPageWhenFileIsMissing() {
        let now = Date()
        let pageArtwork = "https://example.com/page-cover.jpg"
        let tab = makeTab(
            tabId: 42,
            mediaTitle: "Law of Nature",
            artist: "Taeko Ohnuki",
            playbackState: "playing",
            artworkURLs: [pageArtwork],
            updatedAt: now
        )
        let client = makeClient(
            title: "Law of Nature",
            artist: "Taeko Ohnuki",
            bundleIdentifier: "com.apple.Safari",
            artworkMimeType: "image/avif",
            artworkFingerprint: "fingerprint"
        )

        let metadata = BrowserBridgeTabAdapter.mergedMetadata(
            tab: tab,
            systemClient: client,
            systemArtworkURL: nil
        )
        XCTAssertEqual(metadata.artworkSource, .page)
        XCTAssertEqual(metadata.artworkURLs, [pageArtwork])
    }

    // MARK: - Fixtures

    private func makeClient(
        title: String?,
        artist: String?,
        album: String? = nil,
        bundleIdentifier: String?,
        parentBundleIdentifier: String? = nil,
        isPlaying: Bool = true,
        duration: Double? = nil,
        elapsedTime: Double? = nil,
        artworkMimeType: String? = nil,
        artworkFingerprint: String? = nil
    ) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: "\(bundleIdentifier ?? "unknown")-\(title ?? "untitled")",
            bundleIdentifier: bundleIdentifier,
            parentBundleIdentifier: parentBundleIdentifier,
            processIdentifier: 100,
            displayName: "Browser",
            title: title,
            artist: artist,
            album: album,
            isPlaying: isPlaying,
            playbackRate: isPlaying ? 1 : 0,
            duration: duration,
            elapsedTime: elapsedTime,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: artworkMimeType,
            artworkFingerprint: artworkFingerprint
        )
    }

    private func makeInstance(
        instanceId: String = "instance",
        bundleIdentifier: String,
        tabs: [BrowserBridgeTab],
        updatedAt: Date
    ) -> BrowserBridgeInstance {
        BrowserBridgeInstance(
            instanceId: instanceId,
            browser: bundleIdentifier,
            bundleIdentifier: bundleIdentifier,
            processIdentifier: 200,
            protocolVersion: BrowserBridgeProtocol.version,
            tabs: tabs,
            lastUpdatedAt: updatedAt
        )
    }

    private func makeTab(
        tabId: Int = 7,
        windowId: Int = 1,
        active: Bool = false,
        mediaTitle: String?,
        artist: String?,
        album: String? = nil,
        playbackState: String?,
        position: Double? = nil,
        duration: Double? = nil,
        artworkURLs: [String] = [],
        updatedAt: Date
    ) -> BrowserBridgeTab {
        BrowserBridgeTab(
            tabId: tabId,
            windowId: windowId,
            active: active,
            title: mediaTitle,
            url: "https://example.com",
            mediaTitle: mediaTitle,
            artist: artist,
            album: album,
            playbackState: playbackState,
            position: position,
            duration: duration,
            artworkURLs: artworkURLs,
            updatedAt: updatedAt
        )
    }
}
