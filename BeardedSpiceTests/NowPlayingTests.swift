//
//  NowPlayingTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import Beardie

final class NowPlayingTests: XCTestCase {

    private func makePayload(artwork: String? = nil) -> Data {
        let artworkField: String
        if let artwork {
            artworkField = """
            ,"artworkMimeType":"image/jpeg","artworkData":"\(artwork)"
            """
        } else {
            artworkField = ""
        }

        let json = """
        [
          {
            "bundleIdentifier": "com.apple.WebKit.GPU",
            "parentApplicationBundleIdentifier": "com.apple.Safari",
            "processIdentifier": 99999,
            "title": "Browser Track",
            "artist": "Browser Artist",
            "album": "Browser Album",
            "playing": true,
            "playbackRate": 1,
            "duration": 240,
            "elapsedTime": 10,
            "elapsedTimeNow": 42.5,
            "timestamp": "2026-11-28T00:00:00Z",
            "supportedCommands": [
              {"id": 0, "name": "Play", "enabled": true},
              {
                "id": 17,
                "name": "SkipForward",
                "enabled": true,
                "options": {
                  "kMRMediaRemoteCommandInfoPreferredIntervalsKey": [30]
                }
              },
              {"id": 2, "name": "NextTrack", "enabled": false}
            ]
            \(artworkField)
          },
          {
            "bundleIdentifier": "test.beardie.playera",
            "processIdentifier": 123,
            "playing": false
          },
          {
            "title": "No identity"
          }
        ]
        """
        return Data(json.utf8)
    }

    private func makeNativeClient(
        title: String? = "Song",
        artist: String? = "Artist",
        album: String? = "Album",
        isPlaying: Bool = true,
        artworkMimeType: String? = nil,
        artworkFingerprint: String? = nil
    ) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: "app.navibeat.NaviBeatApp#42",
            bundleIdentifier: "app.navibeat.NaviBeatApp",
            parentBundleIdentifier: nil,
            processIdentifier: 42,
            displayName: "NaviBeat",
            title: title,
            artist: artist,
            album: album,
            isPlaying: isPlaying,
            playbackRate: isPlaying ? 1 : 0,
            duration: 240,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: artworkMimeType,
            artworkFingerprint: artworkFingerprint
        )
    }

    func testParsesAndNormalizesSafariClient() throws {
        let clients = try NowPlayingParser.parseClients(from: makePayload())
        XCTAssertEqual(clients.count, 2)

        let safari = try XCTUnwrap(clients.first)
        XCTAssertEqual(safari.bundleIdentifier, "com.apple.WebKit.GPU")
        XCTAssertEqual(safari.parentBundleIdentifier, "com.apple.Safari")
        XCTAssertEqual(safari.effectiveBundleIdentifier, "com.apple.Safari")
        XCTAssertEqual(safari.processIdentifier, 99999)
        XCTAssertEqual(safari.displayName, "com.apple.Safari")
        XCTAssertEqual(safari.sourceIdentifier, "com.apple.Safari#99999")
        XCTAssertEqual(safari.title, "Browser Track")
        XCTAssertTrue(safari.isPlaying)
        XCTAssertEqual(safari.elapsedTime, 42.5)
        XCTAssertEqual(safari.duration, 240)
        XCTAssertEqual(safari.supportedCommands.count, 3)
        XCTAssertEqual(safari.supportedCommands.first?.name, "Play")
        XCTAssertEqual(safari.supportedCommands[1].name, "SkipForward")
        XCTAssertEqual(safari.supportedCommands[1].preferredIntervals, [30])
        XCTAssertEqual(safari.supportedCommands[1].preferredInterval, 30)
        XCTAssertEqual(safari.supportedCommands.last?.enabled, false)
        XCTAssertNil(safari.supportedCommands.first?.preferredInterval)
    }

    func testPreferredIntervalsAcceptAllReportedShapes() {
        let arrayShape = NowPlayingCommand(
            identifier: 17,
            name: "SkipForward",
            enabled: true,
            options: [
                "kMRMediaRemoteCommandInfoPreferredIntervalsKey": .array([.number(30)])
            ]
        )
        XCTAssertEqual(arrayShape.preferredIntervals, [30])

        let numberShape = NowPlayingCommand(
            identifier: 18,
            name: "SkipBackward",
            enabled: true,
            options: [
                "kMRMediaRemoteCommandInfoPreferredIntervals": .number(45)
            ]
        )
        XCTAssertEqual(numberShape.preferredIntervals, [45])

        let dictionaryShape = NowPlayingCommand(
            identifier: 17,
            name: "SkipForward",
            enabled: true,
            options: [
                "preferredIntervals": .object([
                    "kMRMediaRemoteCommandInfoSkipForward": .number(20)
                ])
            ]
        )
        XCTAssertEqual(dictionaryShape.preferredIntervals, [20])

        let unrelatedOptions = NowPlayingCommand(
            identifier: 24,
            name: "SeekToPlaybackPosition",
            enabled: true,
            options: [
                "kMRMediaRemoteCommandInfoCanBeControlledByScrubbingKey": .bool(false)
            ]
        )
        XCTAssertTrue(unrelatedOptions.preferredIntervals.isEmpty)
        XCTAssertNil(unrelatedOptions.preferredInterval)
    }

    func testCommandOptionsPreserveMixedJSONShapes() throws {
        let json = """
        [
          {
            "bundleIdentifier": "test.player",
            "processIdentifier": 7,
            "title": "Song",
            "playing": true,
            "supportedCommands": [
              {
                "id": 17,
                "name": "SkipForward",
                "enabled": true,
                "options": {
                  "kMRMediaRemoteCommandInfoPreferredIntervalsKey": [25],
                  "flag": true,
                  "count": 2.5,
                  "nested": { "key": "value" }
                }
              }
            ]
          }
        ]
        """
        let clients = try NowPlayingParser.parseClients(from: Data(json.utf8))
        let command = try XCTUnwrap(clients.first?.supportedCommands.first)

        XCTAssertEqual(command.preferredInterval, 25)
        XCTAssertEqual(command.options?["flag"], .bool(true))
        XCTAssertEqual(command.options?["count"], .number(2.5))
        XCTAssertEqual(command.options?["nested"], .object(["key": .string("value")]))
    }

    func testPreferredSeekIntervalUsesTheDirectionalSkipCommand() {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: "Song",
            artist: "Artist",
            album: nil,
            isPlaying: true,
            playbackRate: 1,
            duration: 200,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: [
                NowPlayingCommand(
                    identifier: 17,
                    name: "SkipForward",
                    enabled: true,
                    options: [
                        "kMRMediaRemoteCommandInfoPreferredIntervalsKey": .array([.number(30)])
                    ]
                ),
                NowPlayingCommand(
                    identifier: 18,
                    name: "SkipBackward",
                    enabled: true,
                    options: [
                        "kMRMediaRemoteCommandInfoPreferredIntervalsKey": .array([.number(10)])
                    ]
                )
            ],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertEqual(client.preferredSeekInterval(forward: true), 30)
        XCTAssertEqual(client.preferredSeekInterval(forward: false), 10)
    }

    func testPreferredSeekIntervalFallsBackToFifteenForFixedCommands() {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: "Song",
            artist: nil,
            album: nil,
            isPlaying: true,
            playbackRate: 1,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [
                NowPlayingCommand(
                    identifier: 13,
                    name: "SkipFifteenSeconds",
                    enabled: true
                )
            ],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertEqual(client.preferredSeekInterval(forward: true), 15)
        XCTAssertNil(client.preferredSeekInterval(forward: false))
    }

    func testKeepsClientWithoutTitleOrMetadata() throws {
        let clients = try NowPlayingParser.parseClients(from: makePayload())
        let player = try XCTUnwrap(clients.last)
        XCTAssertEqual(player.bundleIdentifier, "test.beardie.playera")
        XCTAssertNil(player.title)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.sourceIdentifier, "test.beardie.playera#123")
    }

    func testArtworkFingerprintAndCache() throws {
        let artwork = Data("artwork-bytes".utf8)
        let encoded = artwork.base64EncodedString()
        let cache = ArtworkCache(capacity: 2)

        let clients = try NowPlayingParser.parseClients(from: makePayload(artwork: encoded), artworkCache: cache)
        let safari = try XCTUnwrap(clients.first)

        XCTAssertEqual(safari.artworkMimeType, "image/jpeg")
        let fingerprint = try XCTUnwrap(safari.artworkFingerprint)
        XCTAssertTrue(safari.hasArtwork)
        XCTAssertEqual(cache.data(for: fingerprint), artwork)
        XCTAssertEqual(cache.count, 1)
    }

    func testArtworkRequestIdentifierFallsBackToMimeIdentity() {
        let client = NowPlayingClient(
            sourceIdentifier: "com.apple.Safari#999",
            bundleIdentifier: "com.apple.WebKit.GPU",
            parentBundleIdentifier: "com.apple.Safari",
            processIdentifier: 999,
            displayName: "Safari",
            title: "Track",
            artist: "Artist",
            album: "Album",
            isPlaying: true,
            playbackRate: 1,
            duration: 100,
            elapsedTime: 1,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: "image/tiff",
            artworkFingerprint: nil
        )

        XCTAssertTrue(client.hasArtwork)
        // The fallback key carries a hash of the track identity
        // ("Track"/"Artist"/"Album") so it changes with the track.
        XCTAssertEqual(
            client.artworkRequestIdentifier,
            "request:com.apple.Safari#999|3475b92433ddf34c|image/tiff"
        )
    }

    func testParsesSingleClientDictionaryForArtworkFallback() throws {
        let artwork = Data("fallback-artwork".utf8)
        let json = """
        {
          "bundleIdentifier": "com.apple.WebKit.GPU",
          "parentApplicationBundleIdentifier": "com.apple.Safari",
          "processIdentifier": 999,
          "title": "Fallback Track",
          "artist": "Fallback Artist",
          "album": "Fallback Album",
          "playing": true,
          "artworkMimeType": "image/tiff",
          "artworkData": "\(artwork.base64EncodedString())"
        }
        """
        let cache = ArtworkCache()
        let clients = try NowPlayingParser.parseClientList(
            from: Data(json.utf8),
            artworkCache: cache
        )

        let client = try XCTUnwrap(clients.first)
        let fingerprint = try XCTUnwrap(client.artworkFingerprint)
        XCTAssertEqual(cache.data(for: fingerprint), artwork)
    }

    func testSnapshotCacheTTL() {
        let cache = NowPlayingSnapshotCache(ttl: 1)
        let old = NowPlayingSnapshot(
            clients: [],
            refreshedAt: Date(timeIntervalSinceNow: -2),
            adapterAvailable: true,
            error: nil
        )
        cache.store(old)
        XCTAssertNil(cache.value(now: Date()))

        let fresh = NowPlayingSnapshot(
            clients: [],
            refreshedAt: Date(),
            adapterAvailable: true,
            error: nil
        )
        cache.store(fresh)
        XCTAssertNotNil(cache.value(now: Date()))
    }

    func testInvalidJSONThrows() {
        XCTAssertThrowsError(try NowPlayingParser.parseClients(from: Data("not json".utf8)))
    }

    func testSnapshotCodableRoundTrip() throws {
        let clients = try NowPlayingParser.parseClients(from: makePayload())
        let snapshot = NowPlayingSnapshot(
            clients: clients,
            refreshedAt: Date(timeIntervalSince1970: 1_800_000_000),
            adapterAvailable: true,
            error: nil
        )

        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)
    }

    func testCommandLookupUsesReportedIdentifier() throws {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: "Song",
            artist: "Artist",
            album: nil,
            isPlaying: true,
            playbackRate: 1,
            duration: 200,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: [
                NowPlayingCommand(identifier: 21, name: "LikeTrack", enabled: true),
                NowPlayingCommand(identifier: 4, name: "NextTrack", enabled: false)
            ],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertEqual(client.commandIdentifier(named: "liketrack"), 21)
        XCTAssertNil(client.commandIdentifier(named: "NextTrack"))
        XCTAssertEqual(client.supportsCommand(identifier: 21), true)
        XCTAssertEqual(client.supportsCommand(identifier: 4), false)
        XCTAssertEqual(client.supportsCommand(identifier: 99), false)
    }

    func testMissingSupportedCommandsMeansUnknown() {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: "Song",
            artist: nil,
            album: nil,
            isPlaying: true,
            playbackRate: 1,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertNil(client.supportsCommand(identifier: 4))
    }

    func testNativeAdapterExposesMediaMetadata() throws {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: "Song",
            artist: "Artist",
            album: "Album",
            isPlaying: true,
            playbackRate: 1,
            duration: 120,
            elapsedTime: 65,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
        let adapter = NowPlayingNativeTabAdapter(client: client)

        XCTAssertEqual(adapter.title(), "Song")
        XCTAssertEqual(adapter.displayName, "Player")
        XCTAssertEqual(adapter.key(), "test.player")
        XCTAssertTrue(adapter.isPlaying())
        XCTAssertTrue(adapter.autoSelectable())

        let track = try XCTUnwrap(adapter.trackInfo() as? BSTrack)
        XCTAssertEqual(track.track, "Song")
        XCTAssertEqual(track.artist, "Artist")
        XCTAssertEqual(track.album, "Album")
        XCTAssertEqual(track.progress, "1:05 / 2:00")
    }

    func testNativeAdapterExposesCachedSystemArtwork() throws {
        let client = makeNativeClient(
            artworkMimeType: "image/tiff",
            artworkFingerprint: "native-fingerprint"
        )
        let artworkURL = URL(
            string: "file:///Users/test/nowplaying-artwork/native-cover.tiff"
        )!
        let adapter = NowPlayingNativeTabAdapter(client: client) { _ in artworkURL }

        let track = try XCTUnwrap(adapter.trackInfo() as? BSTrack)
        XCTAssertEqual((track.image as? URL)?.absoluteString, artworkURL.absoluteString)
    }

    func testNativeAdapterLeavesImageEmptyWhenArtworkIsNotReady() throws {
        let client = makeNativeClient(
            artworkMimeType: "image/avif",
            artworkFingerprint: "not-fetched-yet"
        )
        let adapter = NowPlayingNativeTabAdapter(client: client) { _ in nil }

        let track = try XCTUnwrap(adapter.trackInfo() as? BSTrack)
        XCTAssertNil(track.image)
        XCTAssertEqual(track.track, "Song")
        XCTAssertEqual(track.artist, "Artist")
    }

    func testSharedArtworkStoreCachesNativeArtworkFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("beardie-native-artwork-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let client = makeNativeClient(
            artworkMimeType: "image/tiff",
            artworkFingerprint: nil
        )
        let store = NowPlayingArtworkStore(directory: directory)
        XCTAssertNil(store.cachedFileURL(for: client))

        let artwork = Data("native-artwork-bytes".utf8)
        let url = try XCTUnwrap(store.store(data: artwork, for: client))
        XCTAssertEqual(url.pathExtension, "tiff")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: url), artwork)
        XCTAssertEqual(store.cachedFileURL(for: client), url)

        let missing = makeNativeClient(
            title: nil,
            artist: nil,
            album: nil,
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
        XCTAssertNil(store.cachedFileURL(for: missing))
    }

    func testHidesPausedClientWithoutTrackMetadata() {
        let client = NowPlayingClient(
            sourceIdentifier: "com.tdesktop.Telegram#19928",
            bundleIdentifier: "com.tdesktop.Telegram",
            parentBundleIdentifier: nil,
            processIdentifier: 19928,
            displayName: "Telegram",
            title: nil,
            artist: nil,
            album: nil,
            isPlaying: false,
            playbackRate: nil,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertFalse(client.hasTrackMetadata)
        XCTAssertFalse(NowPlayingNativeTabs.shouldExpose(client: client))
    }

    func testExposesPausedClientWithTitle() {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: "Song",
            artist: nil,
            album: nil,
            isPlaying: false,
            playbackRate: nil,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertTrue(client.hasTrackMetadata)
        XCTAssertTrue(NowPlayingNativeTabs.shouldExpose(client: client))
    }

    func testExposesPausedClientWithArtistOrAlbumOnly() {
        let artistOnly = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: nil,
            artist: "Artist",
            album: nil,
            isPlaying: false,
            playbackRate: nil,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
        let albumOnly = NowPlayingClient(
            sourceIdentifier: "test.player#2",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 2,
            displayName: "Player",
            title: nil,
            artist: nil,
            album: "Album",
            isPlaying: false,
            playbackRate: nil,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertTrue(NowPlayingNativeTabs.shouldExpose(client: artistOnly))
        XCTAssertTrue(NowPlayingNativeTabs.shouldExpose(client: albumOnly))
    }

    func testHidesClientWithWhitespaceOnlyMetadata() {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: " \n\t ",
            artist: "  ",
            album: "\n",
            isPlaying: false,
            playbackRate: nil,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertFalse(client.hasTrackMetadata)
        XCTAssertFalse(NowPlayingNativeTabs.shouldExpose(client: client))
    }

    func testExposesPlayingClientWithoutMetadata() {
        let client = NowPlayingClient(
            sourceIdentifier: "test.player#1",
            bundleIdentifier: "test.player",
            parentBundleIdentifier: nil,
            processIdentifier: 1,
            displayName: "Player",
            title: nil,
            artist: nil,
            album: nil,
            isPlaying: true,
            playbackRate: 1,
            duration: nil,
            elapsedTime: nil,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: nil,
            artworkFingerprint: nil
        )

        XCTAssertFalse(client.hasTrackMetadata)
        XCTAssertTrue(NowPlayingNativeTabs.shouldExpose(client: client))
    }

    func testCommandResultCodableRoundTrip() throws {
        let result = NowPlayingCommandResult(
            target: "test.player",
            command: 2,
            elected: true,
            sent: true,
            error: nil
        )
        let data = try JSONEncoder().encode(result)
        XCTAssertEqual(try JSONDecoder().decode(NowPlayingCommandResult.self, from: data), result)

        let capabilities = NowPlayingCapabilities(
            readClients: true,
            targetedCommands: true,
            supportedCommands: true,
            electionOverride: true
        )
        let capabilitiesData = Data(
            #"{"readClients":true,"targetedCommands":true,"supportedCommands":true,"electionOverride":true}"#.utf8
        )
        XCTAssertEqual(
            try JSONDecoder().decode(NowPlayingCapabilities.self, from: capabilitiesData),
            capabilities
        )
    }

    func testPauseOthersResultCodableRoundTrip() throws {
        let result = NowPlayingPauseOthersResult(paused: ["a"], failed: ["b"])
        let data = try JSONEncoder().encode(result)
        XCTAssertEqual(try JSONDecoder().decode(NowPlayingPauseOthersResult.self, from: data), result)
    }
}

final class NotificationArtworkTests: XCTestCase {

    func testAVIFArtworkIsConvertedToNotificationSafeJPEG() throws {
        let avif = try makeAVIFData()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("beardie-artwork-test-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }

        let output = try NotificationArtworkFile.prepareAttachmentImage(
            data: avif,
            sourceExtension: "avif",
            destinationDirectory: directory
        )

        XCTAssertEqual(output.pathExtension.lowercased(), "jpg")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertNotNil(CGImageSourceCreateWithURL(output as CFURL, nil))
    }

    func testNeedsImageRefreshForRemoteAndLocalURLs() {
        let remoteA = URL(string: "https://example.com/artwork-a.jpg")!
        let remoteB = URL(string: "https://example.com/artwork-b.jpg")!
        let local = URL(fileURLWithPath: "/tmp/beardie-test/notification_cover_cache.jpeg")

        // A different remote URL must refresh.
        XCTAssertTrue(
            NotificationArtworkFile.needsImageRefresh(cachedURL: remoteA, incomingURL: remoteB)
        )
        // The same remote URL must not refresh: the download cache stays
        // effective and the artwork is not re-downloaded per notification.
        XCTAssertFalse(
            NotificationArtworkFile.needsImageRefresh(cachedURL: remoteA, incomingURL: remoteA)
        )
        // The same LOCAL file URL must refresh: the NSImage (Sonos) path
        // rewrites one constant file URL, so equality alone would pin the
        // first artwork of the session forever.
        XCTAssertTrue(
            NotificationArtworkFile.needsImageRefresh(cachedURL: local, incomingURL: local)
        )
        // A missing cache always refreshes.
        XCTAssertTrue(
            NotificationArtworkFile.needsImageRefresh(cachedURL: nil, incomingURL: remoteA)
        )
        XCTAssertTrue(
            NotificationArtworkFile.needsImageRefresh(cachedURL: nil, incomingURL: local)
        )
    }

    private func makeAVIFData() throws -> Data {
        let width = 8
        let height = 8
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw XCTSkip("Could not create a test image context")
        }
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else {
            throw XCTSkip("Could not create a test image")
        }

        let data = NSMutableData()
        guard let avifType = UTType(filenameExtension: "avif"),
              let destination = CGImageDestinationCreateWithData(
                  data,
                  avifType.identifier as CFString,
                  1,
                  nil
              ) else {
            throw XCTSkip("AVIF encoding is unavailable on this system")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw XCTSkip("AVIF encoding failed on this system")
        }
        return data as Data
    }
}

/// Covers the artwork resolution fixes: bounded retry with degradation,
/// mixed-read prevention for MIME-only clients, track-scoped synthetic keys
/// and orphaned per-track cache cleanup.
final class NowPlayingArtworkResolutionTests: XCTestCase {

    // MARK: - Helpers

    private func makeClient(
        source: String = "app.navibeat.NaviBeatApp#42",
        bundle: String = "app.navibeat.NaviBeatApp",
        title: String? = "Song",
        artist: String? = "Artist",
        album: String? = "Album",
        artworkMimeType: String? = "image/jpeg",
        artworkFingerprint: String? = nil
    ) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: source,
            bundleIdentifier: bundle,
            parentBundleIdentifier: nil,
            processIdentifier: 42,
            displayName: "NaviBeat",
            title: title,
            artist: artist,
            album: album,
            isPlaying: true,
            playbackRate: 1,
            duration: 240,
            elapsedTime: 10,
            timestamp: nil,
            supportedCommands: [],
            artworkMimeType: artworkMimeType,
            artworkFingerprint: artworkFingerprint
        )
    }

    private func makeStore() throws -> (NowPlayingArtworkStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("beardie-artwork-resolution-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (NowPlayingArtworkStore(directory: directory), directory)
    }

    // MARK: - Track-scoped synthetic keys

    func testSyntheticKeyChangesWithEveryIdentityField() throws {
        let base = makeClient()
        let baseKey = try XCTUnwrap(base.artworkRequestIdentifier)
        XCTAssertTrue(NowPlayingClient.isSyntheticArtworkKey(baseKey))

        // Deterministic for the same identity.
        XCTAssertEqual(makeClient().artworkRequestIdentifier, baseKey)

        // Any identity field change produces a different key, so a cached
        // file can never be served for a different track.
        for changed in [
            makeClient(title: "Other Song"),
            makeClient(artist: "Other Artist"),
            makeClient(album: "Other Album")
        ] {
            let key = try XCTUnwrap(changed.artworkRequestIdentifier)
            XCTAssertNotEqual(key, baseKey)
            XCTAssertTrue(NowPlayingClient.isSyntheticArtworkKey(key))
        }
    }

    func testSyntheticKeyHelpersParseSourceAndRejectForeignKeys() throws {
        let key = try XCTUnwrap(makeClient().artworkRequestIdentifier)
        XCTAssertEqual(NowPlayingClient.syntheticArtworkSource(key), "app.navibeat.NaviBeatApp#42")

        XCTAssertFalse(NowPlayingClient.isSyntheticArtworkKey("abc123fingerprint"))
        XCTAssertNil(NowPlayingClient.syntheticArtworkSource("abc123fingerprint"))
        XCTAssertNil(NowPlayingClient.syntheticArtworkSource("request:missing-separator"))
        XCTAssertNil(NowPlayingClient.syntheticArtworkSource("request:|abc|image/jpeg"))

        // A fingerprint key never falls back to the synthetic format.
        let withBytes = makeClient(artworkFingerprint: "deadbeef")
        XCTAssertEqual(withBytes.artworkRequestIdentifier, "deadbeef")
        XCTAssertFalse(NowPlayingClient.isSyntheticArtworkKey(
            try XCTUnwrap(withBytes.artworkRequestIdentifier)
        ))
    }

    func testTrackIdentityKeyTrimsAndJoinsFields() {
        let client = makeClient(title: "  Song ", artist: "\nArtist", album: nil)
        XCTAssertEqual(client.trackIdentityKey, "Song\u{1F}Artist\u{1F}")

        let empty = makeClient(title: nil, artist: "  ", album: "\t")
        XCTAssertEqual(empty.trackIdentityKey, "\u{1F}\u{1F}")
    }

    // MARK: - Stale per-track files

    func testStaleSyntheticFileNotServedForNewTrack() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstTrack = makeClient(title: "First Track")
        let secondTrack = makeClient(title: "Second Track")
        let firstBytes = Data("first-track-artwork".utf8)
        let secondBytes = Data("second-track-artwork".utf8)

        let firstURL = try XCTUnwrap(store.store(data: firstBytes, for: firstTrack))
        XCTAssertEqual(store.cachedFileURL(for: firstTrack), firstURL)

        // The new track must not see the previous track's file.
        XCTAssertNil(store.cachedFileURL(for: secondTrack))

        let secondURL = try XCTUnwrap(store.store(data: secondBytes, for: secondTrack))
        XCTAssertNotEqual(firstURL, secondURL)
        XCTAssertEqual(try Data(contentsOf: secondURL), secondBytes)
        XCTAssertEqual(store.cachedFileURL(for: secondTrack), secondURL)
        // The first track's own lookup still works.
        XCTAssertEqual(store.cachedFileURL(for: firstTrack), firstURL)
    }

    func testSyntheticFilesArePrefixedAndPurgedBeyondBound() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        // 11 distinct tracks exceed the small synthetic-file bound; the
        // oldest files are orphaned once their track is gone.
        var newest: URL?
        for index in 0..<11 {
            let client = makeClient(title: "Track \(index)")
            let url = try XCTUnwrap(store.store(data: Data("bytes \(index)".utf8), for: client))
            newest = url
        }

        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let synthetic = entries.filter { $0.hasPrefix("synthetic-") }
        XCTAssertEqual(synthetic.count, 8, "synthetic files must stay within the bound")

        // The most recently stored file survives; the purge keeps the newest.
        let newestName = try XCTUnwrap(newest).lastPathComponent
        XCTAssertTrue(synthetic.contains(newestName))

        // Content-addressed fingerprint files are never purged.
        let fingerprintClient = makeClient(artworkFingerprint: "fingerprint-key-bytes")
        let fingerprintURL = try XCTUnwrap(
            store.store(data: Data("fingerprint-artwork".utf8), for: fingerprintClient)
        )
        XCTAssertFalse(fingerprintURL.lastPathComponent.hasPrefix("synthetic-"))

        var lastStored: URL?
        for index in 0..<11 {
            let client = makeClient(title: "Track \(index)")
            lastStored = try store.store(data: Data("bytes \(index)".utf8), for: client)
        }
        let afterEntries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(afterEntries.contains(fingerprintURL.lastPathComponent))
        XCTAssertEqual(
            afterEntries.filter { $0.hasPrefix("synthetic-") }.count,
            8,
            "fingerprint files must not count toward or be removed by the synthetic bound"
        )
        // The most recently stored file always survives the purge.
        XCTAssertTrue(afterEntries.contains(try XCTUnwrap(lastStored).lastPathComponent))
    }

    func testStoreTargetedArtworkRequiresMatchingTrackIdentity() throws {
        let (store, directory) = try makeStore()
        defer { try? FileManager.default.removeItem(at: directory) }

        let caller = makeClient(title: "Current Track")
        let mismatchedRead = makeClient(title: "Different Track")
        let artwork = Data("targeted-artwork-bytes".utf8)
        let fingerprint = "aa11bb22"

        // Identity mismatch: nothing is stored, no URL is returned.
        let mismatched = NowPlayingTargetedArtwork(client: mismatchedRead, artworkData: artwork)
        XCTAssertNil(store.storeTargetedArtwork(mismatched, for: caller))
        let entriesAfterMismatch = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertTrue(entriesAfterMismatch.isEmpty)

        // Matching identity with bytes: the bytes are cached under the
        // caller's request key and under the freshly read content fingerprint.
        let matchingRead = makeClient(title: "Current Track", artworkFingerprint: fingerprint)
        let matching = NowPlayingTargetedArtwork(client: matchingRead, artworkData: artwork)
        let url = try XCTUnwrap(store.storeTargetedArtwork(matching, for: caller))
        XCTAssertEqual(try Data(contentsOf: url), artwork)
        XCTAssertEqual(store.cachedFileURL(for: caller), url)

        let fingerprintURL = try XCTUnwrap(store.cachedFileURL(for: matchingRead))
        XCTAssertNotEqual(fingerprintURL, url)
        XCTAssertEqual(try Data(contentsOf: fingerprintURL), artwork)

        // A caller without any artwork key (the snapshot gap case) still gets
        // the file, cached under the read's fingerprint.
        let gapCaller = makeClient(
            title: "Current Track",
            artworkMimeType: nil,
            artworkFingerprint: nil
        )
        XCTAssertFalse(gapCaller.hasArtwork)
        let gapURL = try XCTUnwrap(store.storeTargetedArtwork(matching, for: gapCaller))
        XCTAssertEqual(gapURL, fingerprintURL)
    }

    func testTargetedArtworkPayloadCodableRoundTrip() throws {
        let payload = NowPlayingTargetedArtwork(
            client: makeClient(),
            artworkData: Data("payload-bytes".utf8)
        )
        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(NowPlayingTargetedArtwork.self, from: data)
        XCTAssertEqual(decoded, payload)
    }

    // MARK: - Mixed-read prevention

    func testMixedReadIsRejectedWhenBytesWereSeenUnderAnotherIdentity() throws {
        let observations = [
            NowPlayingArtworkObservation(
                trackIdentity: "Previous Track\u{1F}Artist\u{1F}Album",
                fingerprint: "prevbytes"
            )
        ]

        // The read pairs the new identity with bytes last observed under the
        // previous identity: a mixed read.
        XCTAssertTrue(NowPlayingSyntheticArtworkPolicy.isMixedRead(
            observations: observations,
            trackIdentity: "Current Track\u{1F}Artist\u{1F}Album",
            fingerprint: "prevbytes"
        ))

        let requesting = makeClient(title: "Current Track")
        let fetched = makeClient(title: "Current Track", artworkFingerprint: "prevbytes")
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: fetched,
            observations: observations
        ))
    }

    func testMixedReadDetectionSurvivesPollution() throws {
        // The poll that produced a mixed read is recorded before the check
        // runs, so the evidence map may already contain the mixed pair.
        // Comparing against the OTHER identities keeps the detection intact.
        let observations = [
            NowPlayingArtworkObservation(
                trackIdentity: "Previous Track\u{1F}Artist\u{1F}Album",
                fingerprint: "prevbytes"
            ),
            NowPlayingArtworkObservation(
                trackIdentity: "Current Track\u{1F}Artist\u{1F}Album",
                fingerprint: "prevbytes"
            )
        ]

        XCTAssertTrue(NowPlayingSyntheticArtworkPolicy.isMixedRead(
            observations: observations,
            trackIdentity: "Next Track\u{1F}Artist\u{1F}Album",
            fingerprint: "prevbytes"
        ))

        // A consistent read of the current track's own bytes is still
        // accepted: no other identity holds them.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.isMixedRead(
            observations: observations,
            trackIdentity: "Current Track\u{1F}Artist\u{1F}Album",
            fingerprint: "currentbytes"
        ))
    }

    func testTargetedReadAcceptedWhenIdentityAndBytesAreConsistent() throws {
        let observations = [
            NowPlayingArtworkObservation(
                trackIdentity: "Current Track\u{1F}Artist\u{1F}Album",
                fingerprint: "currentbytes"
            )
        ]

        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.isMixedRead(
            observations: observations,
            trackIdentity: "Current Track\u{1F}Artist\u{1F}Album",
            fingerprint: "currentbytes"
        ))

        let requesting = makeClient(title: "Current Track")
        let fetched = makeClient(title: "Current Track", artworkFingerprint: "currentbytes")
        XCTAssertTrue(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: fetched,
            observations: observations
        ))

        // An empty observation list (the source never reported bytes) cannot
        // prove a mixed read; the last-resort path still accepts a consistent
        // read.
        XCTAssertTrue(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: fetched,
            observations: []
        ))
    }

    func testTargetedReadRejectedWithoutBytesOrIdentityMatch() throws {
        let requesting = makeClient(title: "Current Track")

        // No read result at all.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: nil,
            observations: []
        ))

        // The read observed a different track.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: makeClient(title: "Other Track", artworkFingerprint: "bytes"),
            observations: []
        ))

        // The read observed a different client (source mismatch).
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: makeClient(source: "other.player#7", artworkFingerprint: "bytes"),
            observations: []
        ))

        // The read carried no bytes (still inside the MIME-only window).
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
            requesting: requesting,
            fetched: makeClient(artworkFingerprint: nil),
            observations: []
        ))
    }

    func testSnapshotArtworkAcceptedOnlyForSameTrackWithBytes() throws {
        let requesting = makeClient(title: "Current Track")
        let observations = [
            NowPlayingArtworkObservation(
                trackIdentity: "Previous Track\u{1F}Artist\u{1F}Album",
                fingerprint: "prevbytes"
            )
        ]

        let withBytes = makeClient(title: "Current Track", artworkFingerprint: "currentbytes")
        XCTAssertTrue(NowPlayingSyntheticArtworkPolicy.acceptsSnapshotArtwork(
            requesting: requesting,
            polled: withBytes,
            observations: observations
        ))

        // The track moved on while waiting: the bytes belong to another track.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsSnapshotArtwork(
            requesting: requesting,
            polled: makeClient(title: "Next Track", artworkFingerprint: "nextbytes"),
            observations: observations
        ))

        // Still MIME-only: no bytes to serve.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsSnapshotArtwork(
            requesting: requesting,
            polled: makeClient(artworkFingerprint: nil),
            observations: observations
        ))

        // The client restarted: a different source.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsSnapshotArtwork(
            requesting: requesting,
            polled: makeClient(
                source: "app.navibeat.NaviBeatApp#43",
                artworkFingerprint: "bytes"
            ),
            observations: observations
        ))

        // A mixed poll: the current identity paired with bytes last observed
        // under the previous identity.
        XCTAssertFalse(NowPlayingSyntheticArtworkPolicy.acceptsSnapshotArtwork(
            requesting: requesting,
            polled: makeClient(title: "Current Track", artworkFingerprint: "prevbytes"),
            observations: observations
        ))
    }

    // MARK: - Bounded retry and degradation

    func testArtworkResolverDegradesAfterExhaustingAttempts() {
        var attempts = 0
        var sleeps = 0
        let url = NowPlayingArtworkResolver.resolve(
            maxAttempts: 3,
            budget: 5,
            retryDelay: 0,
            sleep: { _ in sleeps += 1 }
        ) {
            attempts += 1
            return nil
        }

        XCTAssertNil(url, "an unresolved artwork read degrades to metadata-only")
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(sleeps, 2, "no sleep after the final attempt")
    }

    func testArtworkResolverReturnsFirstResolvedURL() throws {
        var attempts = 0
        let expected = URL(string: "file:///artwork.jpg")!
        let url = NowPlayingArtworkResolver.resolve(
            maxAttempts: 6,
            budget: 5,
            retryDelay: 0,
            sleep: { _ in }
        ) {
            attempts += 1
            return attempts == 3 ? expected : nil
        }

        XCTAssertEqual(url, expected)
        XCTAssertEqual(attempts, 3)
    }

    func testArtworkResolverStopsAtWallBudget() {
        var attempts = 0
        // The real sleep advances wall time: with a 0.2 s retry delay and a
        // 0.3 s budget, the loop can run at most two attempts (a third would
        // need 0.4 s of elapsed time plus delay), far below the 100 bound.
        let url = NowPlayingArtworkResolver.resolve(
            maxAttempts: 100,
            budget: 0.3,
            retryDelay: 0.2
        ) {
            attempts += 1
            return nil
        }

        XCTAssertNil(url)
        XCTAssertGreaterThanOrEqual(attempts, 1)
        XCTAssertLessThanOrEqual(attempts, 2, "the wall budget bounds the retry loop")
    }

    func testArtworkResolverRejectsNonPositiveAttemptBounds() {
        var attempts = 0
        let url = NowPlayingArtworkResolver.resolve(
            maxAttempts: 0,
            budget: 5,
            retryDelay: 0,
            sleep: { _ in }
        ) {
            attempts += 1
            return nil
        }

        XCTAssertNil(url)
        XCTAssertEqual(attempts, 1, "a non-positive bound still makes one attempt")
    }
}
