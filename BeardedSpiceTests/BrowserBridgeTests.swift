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

    func testUpdateSystemClientRefreshesTrackMetadata() throws {
        let now = Date()
        let tab = makeTab(
            tabId: 42,
            mediaTitle: "Old Track",
            artist: "Old Artist",
            playbackState: "playing",
            updatedAt: now
        )
        let instance = makeInstance(
            bundleIdentifier: "com.apple.Safari",
            tabs: [tab],
            updatedAt: now
        )
        let oldClient = makeClient(
            title: "Old Track",
            artist: "Old Artist",
            bundleIdentifier: "com.apple.WebKit.GPU",
            parentBundleIdentifier: "com.apple.Safari"
        )
        let adapter = BrowserBridgeTabAdapter(
            instance: instance,
            tab: tab,
            systemClient: oldClient
        )
        XCTAssertEqual(adapter.title(), "Old Track")

        // The track-change notifier refreshes the matched client after an
        // observed change; the adapter must then report the NEW track.
        let newClient = makeClient(
            title: "New Track",
            artist: "New Artist",
            album: "New Album",
            bundleIdentifier: "com.apple.WebKit.GPU",
            parentBundleIdentifier: "com.apple.Safari",
            duration: 210,
            elapsedTime: 5
        )
        adapter.update(
            instance: instance,
            tab: tab,
            systemClient: newClient
        )

        XCTAssertEqual(adapter.title(), "New Track")
        let info = try XCTUnwrap(adapter.trackInfo())
        XCTAssertEqual(info.track, "New Track")
        XCTAssertEqual(info.artist, "New Artist")
        XCTAssertEqual(info.album, "New Album")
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

final class BrowserBridgeRetryTests: XCTestCase {

    private final class LockedBox<T> {
        private let lock = NSLock()
        private var storage: T?

        func set(_ value: T) {
            lock.lock()
            storage = value
            lock.unlock()
        }

        var value: T? {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    private enum TestError: Error {
        case timeout
    }

    private final class TestWebSocketClient {
        private let session: URLSession
        let task: URLSessionWebSocketTask

        init(url: URL) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 2
            configuration.timeoutIntervalForResource = 5
            session = URLSession(configuration: configuration)
            task = session.webSocketTask(with: url)
            task.resume()
        }

        func sendJSON(_ object: [String: Any]) throws {
            let data = try JSONSerialization.data(withJSONObject: object)
            let string = String(decoding: data, as: UTF8.self)
            let expectation = XCTestExpectation(description: "websocket send")
            let box = LockedBox<Error?>()
            task.send(.string(string)) { error in
                box.set(error)
                expectation.fulfill()
            }
            guard XCTWaiter().wait(for: [expectation], timeout: 2) == .completed else {
                throw TestError.timeout
            }
            if let error = box.value ?? nil {
                throw error
            }
        }

        func receiveJSON(timeout: TimeInterval = 2) throws -> [String: Any] {
            let expectation = XCTestExpectation(description: "websocket receive")
            let box = LockedBox<Result<String, Error>>()
            task.receive { result in
                switch result {
                case .failure(let error):
                    box.set(.failure(error))
                case .success(let message):
                    switch message {
                    case .string(let string):
                        box.set(.success(string))
                    case .data(let data):
                        box.set(.success(String(decoding: data, as: UTF8.self)))
                    @unknown default:
                        box.set(.success(""))
                    }
                }
                expectation.fulfill()
            }
            guard XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed else {
                throw TestError.timeout
            }
            guard let result = box.value else {
                throw TestError.timeout
            }
            let string = try result.get()
            return try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any]
            )
        }

        func cancel() {
            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
        }
    }

    private final class CompletionRecorder {
        private let lock = NSLock()
        private var storage: [Bool] = []
        let expectation: XCTestExpectation

        init(testCase: XCTestCase, expectedCount: Int = 1, description: String = "completion") {
            expectation = testCase.expectation(description: description)
            expectation.expectedFulfillmentCount = expectedCount
            expectation.assertForOverFulfill = true
        }

        func record(_ result: Bool) {
            lock.lock()
            storage.append(result)
            lock.unlock()
            expectation.fulfill()
        }

        var values: [Bool] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }

        var count: Int {
            lock.lock()
            defer { lock.unlock() }
            return storage.count
        }
    }

    private func startService(
        timeout: TimeInterval = 3
    ) throws -> (service: BrowserBridgeService, url: URL) {
        let service = BrowserBridgeService(requestTimeout: timeout)
        let endpoint = try XCTUnwrap(service.startForTesting())
        let started = waitUntil(timeout: 2) { service.isStartedForTesting }
        XCTAssertTrue(started, "bridge server did not start")
        let url = try XCTUnwrap(
            URL(string: "ws://127.0.0.1:\(endpoint.port)/nowplaying?token=\(endpoint.token)")
        )
        addTeardownBlock {
            service.stopForTesting()
        }
        return (service, url)
    }

    @discardableResult
    private func connect(url: URL, instanceId: String) throws -> TestWebSocketClient {
        let client = TestWebSocketClient(url: url)
        try client.sendJSON([
            "type": "hello",
            "protocolVersion": BrowserBridgeProtocol.version,
            "instanceId": instanceId,
            "browser": "org.chromium.Chromium",
            "bundleId": "org.chromium.Chromium",
            "processIdentifier": 4242
        ])
        let helloAck = try client.receiveJSON()
        XCTAssertEqual(helloAck["type"] as? String, "helloAck")
        let configure = try client.receiveJSON()
        XCTAssertEqual(configure["type"] as? String, "configure")
        let getState = try client.receiveJSON()
        XCTAssertEqual(getState["type"] as? String, "getState")
        return client
    }

    private func waitUntil(timeout: TimeInterval = 2, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() {
                return true
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        return condition()
    }

    func testPauseIsRetriedOnceAfterReconnectAndAcknowledged() throws {
        let (service, url) = try startService(timeout: 3)
        let recorder = CompletionRecorder(testCase: self)
        let clientA = try connect(url: url, instanceId: "inst")

        service.sendCommand(instanceId: "inst", tabId: 7, command: "pause") {
            recorder.record($0)
        }

        let sent = try clientA.receiveJSON()
        XCTAssertEqual(sent["type"] as? String, "command")
        XCTAssertEqual(sent["tabId"] as? Int, 7)
        XCTAssertEqual(sent["command"] as? String, "pause")
        let requestId = try XCTUnwrap(sent["requestId"] as? String)

        let original = try XCTUnwrap(
            service.pendingRequestsSnapshotForTesting()[requestId]
        )
        XCTAssertEqual(original.command, "pause")
        XCTAssertTrue(original.retrySafe)
        XCTAssertFalse(original.retried)
        XCTAssertFalse(original.orphaned)

        clientA.cancel()
        XCTAssertTrue(waitUntil { !service.hasActiveInstance("inst") })
        let orphaned = try XCTUnwrap(
            service.pendingRequestsSnapshotForTesting()[requestId]
        )
        XCTAssertTrue(orphaned.orphaned)
        XCTAssertFalse(orphaned.retried)
        XCTAssertEqual(recorder.count, 0)

        let clientB = try connect(url: url, instanceId: "inst")
        let retried = try clientB.receiveJSON(timeout: 2)
        XCTAssertEqual(retried["type"] as? String, "command")
        XCTAssertEqual(retried["requestId"] as? String, requestId)
        XCTAssertEqual(retried["command"] as? String, "pause")
        XCTAssertEqual(retried["tabId"] as? Int, 7)
        XCTAssertTrue((retried as NSDictionary).isEqual(to: sent))

        let afterRetry = try XCTUnwrap(
            service.pendingRequestsSnapshotForTesting()[requestId]
        )
        XCTAssertTrue(afterRetry.orphaned == false)
        XCTAssertTrue(afterRetry.retried)
        XCTAssertTrue(afterRetry.retrySafe)
        XCTAssertEqual(afterRetry.command, "pause")
        XCTAssertEqual(afterRetry.payload, original.payload)

        try clientB.sendJSON([
            "type": "ack",
            "requestId": requestId,
            "success": true
        ])
        wait(for: [recorder.expectation], timeout: 2)
        XCTAssertEqual(recorder.values, [true])
        XCTAssertTrue(waitUntil { service.pendingRequestCountForTesting == 0 })
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(recorder.values, [true])
    }

    func testNextTogglePreviousAndSeekAreNotRetriedAfterReconnect() throws {
        let (service, url) = try startService(timeout: 2.0)
        let recorder = CompletionRecorder(
            testCase: self,
            expectedCount: 4,
            description: "non-retryable completions"
        )
        let clientA = try connect(url: url, instanceId: "inst")
        let commands = ["next", "toggle", "previous", "seek"]

        for command in commands {
            service.sendCommand(
                instanceId: "inst",
                tabId: 3,
                command: command,
                position: command == "seek" ? 12 : nil
            ) {
                recorder.record($0)
            }
        }

        var requestIds = Set<String>()
        for _ in commands {
            let message = try clientA.receiveJSON()
            XCTAssertEqual(message["type"] as? String, "command")
            let requestId = try XCTUnwrap(message["requestId"] as? String)
            requestIds.insert(requestId)
        }
        XCTAssertEqual(requestIds.count, commands.count)

        let snapshots = service.pendingRequestsSnapshotForTesting()
        XCTAssertEqual(snapshots.count, commands.count)
        for requestId in requestIds {
            let snapshot = try XCTUnwrap(snapshots[requestId])
            XCTAssertFalse(snapshot.retrySafe, "\(snapshot.command) must not be retry-safe")
            XCTAssertFalse(snapshot.retried)
        }

        clientA.cancel()
        XCTAssertTrue(waitUntil { !service.hasActiveInstance("inst") })
        let orphaned = service.pendingRequestsSnapshotForTesting()
        XCTAssertEqual(orphaned.count, commands.count)
        for requestId in requestIds {
            let snapshot = try XCTUnwrap(orphaned[requestId])
            XCTAssertTrue(snapshot.orphaned)
            XCTAssertFalse(snapshot.retried)
            XCTAssertFalse(snapshot.retrySafe)
        }

        let clientB = try connect(url: url, instanceId: "inst")
        let unexpected = expectation(description: "no retried non-idempotent command")
        unexpected.isInverted = true
        clientB.task.receive { result in
            guard case .success(let message) = result else {
                return
            }
            let data: Data
            switch message {
            case .string(let string):
                data = Data(string.utf8)
            case .data(let payload):
                data = payload
            @unknown default:
                return
            }
            if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["type"] as? String == "command" {
                unexpected.fulfill()
            }
        }
        wait(for: [unexpected], timeout: 0.3)

        let stillPending = service.pendingRequestsSnapshotForTesting()
        XCTAssertEqual(stillPending.count, commands.count)
        for requestId in requestIds {
            let snapshot = try XCTUnwrap(stillPending[requestId])
            XCTAssertFalse(snapshot.retried)
        }

        wait(for: [recorder.expectation], timeout: 3)
        XCTAssertEqual(recorder.values, [false, false, false, false])
        XCTAssertTrue(waitUntil { service.pendingRequestCountForTesting == 0 })
    }

    func testOrphanedPauseTimesOutAtOriginalDeadline() throws {
        let (service, url) = try startService(timeout: 0.5)
        let recorder = CompletionRecorder(testCase: self)
        let client = try connect(url: url, instanceId: "inst")

        service.sendCommand(instanceId: "inst", tabId: 9, command: "pause") {
            recorder.record($0)
        }
        let message = try client.receiveJSON()
        let requestId = try XCTUnwrap(message["requestId"] as? String)

        client.cancel()
        XCTAssertTrue(waitUntil { !service.hasActiveInstance("inst") })
        XCTAssertEqual(recorder.count, 0)

        wait(for: [recorder.expectation], timeout: 2)
        XCTAssertEqual(recorder.values, [false])
        XCTAssertTrue(waitUntil { service.pendingRequestCountForTesting == 0 })
        XCTAssertNil(service.pendingRequestsSnapshotForTesting()[requestId])
    }

    func testPendingRequestsAreRemovedAfterAckTimeoutAndStop() throws {
        let (service, url) = try startService(timeout: 0.6)
        let client = try connect(url: url, instanceId: "inst")

        let ackRecorder = CompletionRecorder(testCase: self, description: "ack completion")
        service.sendCommand(instanceId: "inst", tabId: 1, command: "play") {
            ackRecorder.record($0)
        }
        let playMessage = try client.receiveJSON()
        let playRequestId = try XCTUnwrap(playMessage["requestId"] as? String)
        try client.sendJSON([
            "type": "ack",
            "requestId": playRequestId,
            "success": true
        ])
        wait(for: [ackRecorder.expectation], timeout: 2)
        XCTAssertEqual(ackRecorder.values, [true])
        XCTAssertTrue(waitUntil { service.pendingRequestCountForTesting == 0 })

        let timeoutRecorder = CompletionRecorder(testCase: self, description: "timeout completion")
        service.sendCommand(instanceId: "inst", tabId: 1, command: "next") {
            timeoutRecorder.record($0)
        }
        _ = try client.receiveJSON()
        XCTAssertEqual(service.pendingRequestCountForTesting, 1)
        wait(for: [timeoutRecorder.expectation], timeout: 2)
        XCTAssertEqual(timeoutRecorder.values, [false])
        XCTAssertTrue(waitUntil { service.pendingRequestCountForTesting == 0 })

        let stopRecorder = CompletionRecorder(testCase: self, description: "stop completion")
        service.sendCommand(instanceId: "inst", tabId: 1, command: "pause") {
            stopRecorder.record($0)
        }
        _ = try client.receiveJSON()
        XCTAssertEqual(service.pendingRequestCountForTesting, 1)
        service.stopForTesting()
        wait(for: [stopRecorder.expectation], timeout: 2)
        XCTAssertEqual(stopRecorder.values, [false])
        XCTAssertEqual(service.pendingRequestCountForTesting, 0)
    }

    func testNormalPlayPauseNextAndPreviousAreDeliveredAndAcknowledged() throws {
        let (service, url) = try startService(timeout: 3)
        let client = try connect(url: url, instanceId: "inst")

        for command in ["play", "pause", "next", "previous"] {
            let recorder = CompletionRecorder(
                testCase: self,
                description: "\(command) completion"
            )
            service.sendCommand(instanceId: "inst", tabId: 11, command: command) {
                recorder.record($0)
            }
            let message = try client.receiveJSON()
            XCTAssertEqual(message["type"] as? String, "command")
            XCTAssertEqual(message["tabId"] as? Int, 11)
            XCTAssertEqual(message["command"] as? String, command)
            let requestId = try XCTUnwrap(message["requestId"] as? String)

            let snapshot = try XCTUnwrap(
                service.pendingRequestsSnapshotForTesting()[requestId]
            )
            XCTAssertEqual(snapshot.command, command)
            XCTAssertEqual(
                snapshot.retrySafe,
                BrowserBridgeService.isRetrySafeCommand(command)
            )
            XCTAssertEqual(
                snapshot.retrySafe,
                command == "play" || command == "pause"
            )

            try client.sendJSON([
                "type": "ack",
                "requestId": requestId,
                "success": true
            ])
            wait(for: [recorder.expectation], timeout: 2)
            XCTAssertEqual(recorder.values, [true])
            XCTAssertTrue(waitUntil { service.pendingRequestCountForTesting == 0 })
        }
    }
}
