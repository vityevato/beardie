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
        XCTAssertEqual(
            client.artworkRequestIdentifier,
            "request:com.apple.Safari#999|image/tiff"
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
