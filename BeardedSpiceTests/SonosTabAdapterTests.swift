//
//  SonosTabAdapterTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import RxSonosLib
import RxSwift
import XCTest

@testable import Beardie

final class SonosTabAdapterTests: XCTestCase {

    private struct FakeTrack: Track {
        let queueItem: Int = 0
        let duration: UInt = 180
        let uri: String = "track://test"
        let description: [TrackDescription: String]
        let contentType: TrackContentType
        let progress: GroupProgress? = nil

        init(
            title: String?,
            artist: String? = nil,
            album: String? = nil,
            contentType: TrackContentType = .musicTrack
        ) {
            var description: [TrackDescription: String] = [:]
            if let title = title {
                description[.title] = title
            }
            if let artist = artist {
                description[.artist] = artist
            }
            if let album = album {
                description[.album] = album
            }
            self.description = description
            self.contentType = contentType
        }
    }

    private enum TestError: Error {
        case offline
    }

    private final class Backend {
        var trackCalls = 0
        var transportCalls = 0
        var getTransportStateCalls = 0
        var setTransportCalls: [TransportState] = []
        var imageCalls = 0
        var nextTrackCalls = 0
        var previousTrackCalls = 0

        var track: Single<Track?> = .just(nil)
        var image: Maybe<Data> = .never()
        var transport: Single<TransportState> = .just(.stopped)
        var getTransportState: Observable<TransportState> = .just(.stopped)
        var setTransport: Completable = .empty()
        var nextTrack: Completable = .never()
        var previousTrack: Completable = .never()

        func operations() -> SonosTabAdapter.Operations {
            SonosTabAdapter.Operations(
                singleTrack: { [weak self] in
                    guard let self = self else {
                        return .never()
                    }
                    self.trackCalls += 1
                    return self.track
                },
                singleImage: { [weak self] _ in
                    guard let self = self else {
                        return .never()
                    }
                    self.imageCalls += 1
                    return self.image
                },
                singleTransportState: { [weak self] in
                    guard let self = self else {
                        return .never()
                    }
                    self.transportCalls += 1
                    return self.transport
                },
                getTransportState: { [weak self] in
                    guard let self = self else {
                        return .never()
                    }
                    self.getTransportStateCalls += 1
                    return self.getTransportState
                },
                setTransport: { [weak self] state in
                    guard let self = self else {
                        return .empty()
                    }
                    self.setTransportCalls.append(state)
                    return self.setTransport
                },
                setNextTrack: { [weak self] in
                    guard let self = self else {
                        return .never()
                    }
                    self.nextTrackCalls += 1
                    return self.nextTrack
                },
                setPreviousTrack: { [weak self] in
                    guard let self = self else {
                        return .never()
                    }
                    self.previousTrackCalls += 1
                    return self.previousTrack
                }
            )
        }
    }

    private func makeAdapter(
        _ backend: Backend,
        name: String = "Test Room"
    ) -> SonosTabAdapter {
        SonosTabAdapter(displayName: name, operations: backend.operations())
    }

    private func measureElapsed(_ body: () -> Void) -> TimeInterval {
        let start = ProcessInfo.processInfo.systemUptime
        body()
        return ProcessInfo.processInfo.systemUptime - start
    }

    func testBoundedTimeoutIs500ms() {
        XCTAssertEqual(SonosTabAdapter.boundedRequestTimeout, 0.5, accuracy: 0.0001)
    }

    func testOnlineTitleAndAutoSelectablePollNetworkAndKeepLiveBehavior() {
        let backend = Backend()
        backend.track = .just(FakeTrack(title: "Song"))
        let adapter = makeAdapter(backend)

        XCTAssertEqual(adapter.title(), "Test Room Sonos | Song")
        XCTAssertTrue(adapter.autoSelectable())
        XCTAssertEqual(backend.trackCalls, 2)

        backend.track = .just(nil)
        XCTAssertEqual(adapter.title(), "Test Room Sonos")
        XCTAssertTrue(adapter.autoSelectable())
        XCTAssertEqual(backend.trackCalls, 4)

        backend.track = .just(FakeTrack(title: "TV", contentType: .lineInHomeTheater))
        XCTAssertFalse(adapter.autoSelectable())
        XCTAssertEqual(backend.trackCalls, 5)
        XCTAssertTrue(adapter.title().hasPrefix("Test Room Sonos | "))
    }

    func testTitleFallsBackToCachedValueOnTimeoutAndError() {
        let backend = Backend()
        backend.track = .just(FakeTrack(title: "Cached Song"))
        let adapter = makeAdapter(backend)
        XCTAssertEqual(adapter.title(), "Test Room Sonos | Cached Song")
        XCTAssertEqual(backend.trackCalls, 1)

        backend.track = .never()
        var timedOutTitle: String?
        let elapsed = measureElapsed {
            timedOutTitle = adapter.title()
        }
        XCTAssertEqual(timedOutTitle, "Test Room Sonos | Cached Song")
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)
        XCTAssertEqual(backend.trackCalls, 2)

        backend.track = .error(TestError.offline)
        XCTAssertEqual(adapter.title(), "Test Room Sonos | Cached Song")
        XCTAssertEqual(backend.trackCalls, 3)
    }

    func testTitleUsesNeutralDefaultWithoutCacheOnTimeoutAndError() {
        let backend = Backend()
        backend.track = .never()
        let adapter = makeAdapter(backend)

        var timedOutTitle: String?
        let elapsed = measureElapsed {
            timedOutTitle = adapter.title()
        }
        XCTAssertEqual(timedOutTitle, "Test Room Sonos")
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)

        backend.track = .error(TestError.offline)
        XCTAssertEqual(adapter.title(), "Test Room Sonos")
        XCTAssertEqual(backend.trackCalls, 2)
    }

    func testAutoSelectableFallsBackToCachedValueOnTimeoutAndError() {
        let backend = Backend()
        backend.track = .just(FakeTrack(title: "Music"))
        let adapter = makeAdapter(backend)
        XCTAssertTrue(adapter.autoSelectable())

        backend.track = .never()
        var timedOutValue: Bool?
        let elapsed = measureElapsed {
            timedOutValue = adapter.autoSelectable()
        }
        XCTAssertEqual(timedOutValue, true)
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)

        backend.track = .error(TestError.offline)
        XCTAssertTrue(adapter.autoSelectable())
        XCTAssertEqual(backend.trackCalls, 3)
    }

    func testAutoSelectableUsesNeutralDefaultFalseWithoutCache() {
        let backend = Backend()
        backend.track = .never()
        let adapter = makeAdapter(backend)

        var timedOutValue: Bool?
        let elapsed = measureElapsed {
            timedOutValue = adapter.autoSelectable()
        }
        XCTAssertEqual(timedOutValue, false)
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)

        backend.track = .error(TestError.offline)
        XCTAssertFalse(adapter.autoSelectable())
        XCTAssertEqual(backend.trackCalls, 2)
    }

    func testIsPlayingReturnsLiveTransportStateOnSuccess() {
        let backend = Backend()
        let adapter = makeAdapter(backend)

        backend.transport = .just(.playing)
        XCTAssertTrue(adapter.isPlaying())

        backend.transport = .just(.transitioning)
        XCTAssertTrue(adapter.isPlaying())

        backend.transport = .just(.paused)
        XCTAssertFalse(adapter.isPlaying())

        backend.transport = .just(.stopped)
        XCTAssertFalse(adapter.isPlaying())
        XCTAssertEqual(backend.transportCalls, 4)
    }

    func testIsPlayingReturnsFalseOnTimeoutAndErrorWithoutCachedFallback() {
        let backend = Backend()
        let adapter = makeAdapter(backend)
        backend.transport = .just(.playing)
        XCTAssertTrue(adapter.isPlaying())

        backend.transport = .never()
        var timedOutValue: Bool?
        let elapsed = measureElapsed {
            timedOutValue = adapter.isPlaying()
        }
        XCTAssertEqual(timedOutValue, false)
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)

        backend.transport = .error(TestError.offline)
        XCTAssertFalse(adapter.isPlaying())
        XCTAssertEqual(backend.transportCalls, 3)
    }

    func testSwitchStateIsBoundedOnTimeoutAndDoesNotWrite() {
        let backend = Backend()
        backend.getTransportState = .never()
        let adapter = makeAdapter(backend)

        var result = true
        let elapsed = measureElapsed {
            result = adapter.toggle()
        }
        XCTAssertFalse(result)
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)
        XCTAssertEqual(backend.getTransportStateCalls, 1)
        XCTAssertTrue(backend.setTransportCalls.isEmpty)
    }

    func testSwitchStateTimeoutDoesNotSendDelayedSetAfterDeadline() {
        let backend = Backend()
        backend.getTransportState = Observable<TransportState>.create { observer in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.9) {
                observer.onNext(.playing)
                observer.onCompleted()
            }
            return Disposables.create()
        }
        let adapter = makeAdapter(backend)

        var result = true
        let elapsed = measureElapsed {
            result = adapter.pause()
        }
        XCTAssertFalse(result)
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.boundedRequestTimeout * 0.8)
        XCTAssertLessThan(elapsed, 2.0)

        let waitForLateEvent = expectation(description: "wait past delayed response")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) {
            waitForLateEvent.fulfill()
        }
        wait(for: [waitForLateEvent], timeout: 2.0)
        XCTAssertTrue(backend.setTransportCalls.isEmpty)
    }

    func testSwitchStateKeepsOnlineBehavior() {
        let backend = Backend()
        let adapter = makeAdapter(backend)

        backend.getTransportState = .just(.playing)
        XCTAssertTrue(adapter.toggle())
        XCTAssertEqual(backend.setTransportCalls, [.paused])

        backend.getTransportState = .just(.stopped)
        XCTAssertTrue(adapter.toggle())
        XCTAssertEqual(backend.setTransportCalls, [.paused, .playing])

        backend.getTransportState = .just(.playing)
        XCTAssertTrue(adapter.pause())
        XCTAssertEqual(backend.setTransportCalls, [.paused, .playing, .paused])

        backend.getTransportState = .just(.paused)
        XCTAssertTrue(adapter.pause())
        XCTAssertEqual(backend.setTransportCalls, [.paused, .playing, .paused])
    }

    // MARK: - Track-change watch identity read

    func testTrackIdentityJoinsTrimmedFieldsWithUnitSeparator() {
        let backend = Backend()
        backend.track = .just(
            FakeTrack(title: " Song ", artist: " Artist ", album: " Album ")
        )
        let adapter = makeAdapter(backend)

        // The same trim + unit-separator identity as
        // NowPlayingClient.trackIdentityKey.
        XCTAssertEqual(adapter.trackIdentity(), "Song\u{1F}Artist\u{1F}Album")
        XCTAssertEqual(backend.trackCalls, 1)
    }

    func testTrackIdentityTreatsMissingFieldsAsEmpty() {
        let backend = Backend()
        backend.track = .just(FakeTrack(title: "Song"))
        let adapter = makeAdapter(backend)

        XCTAssertEqual(adapter.trackIdentity(), "Song\u{1F}\u{1F}")
    }

    func testTrackIdentityNilWhenRoomReportsNoTrack() {
        let backend = Backend()
        backend.track = .just(nil)
        let adapter = makeAdapter(backend)

        XCTAssertNil(adapter.trackIdentity())
        XCTAssertEqual(backend.trackCalls, 1)
    }

    func testTrackIdentityIsBoundedOnHangingEndpoint() {
        let backend = Backend()
        // The hanging-endpoint pattern: the endpoint never answers.
        backend.track = .never()
        let adapter = makeAdapter(backend)

        var identity: String? = "sentinel"
        let elapsed = measureElapsed {
            identity = adapter.trackIdentity()
        }
        XCTAssertNil(identity)
        XCTAssertGreaterThanOrEqual(
            elapsed,
            SonosTabAdapter.boundedRequestTimeout * 0.8
        )
        XCTAssertLessThan(elapsed, 2.0)
    }

    func testTrackIdentityNilOnError() {
        let backend = Backend()
        backend.track = .error(TestError.offline)
        let adapter = makeAdapter(backend)

        XCTAssertNil(adapter.trackIdentity())
        XCTAssertEqual(backend.trackCalls, 1)
    }

    // MARK: Track command path (seek vs track-change)

    func testNextSeekPathSetsTheSeekFlagAndSkipsSetNextTrack() {
        UserDefaults.standard.set(
            true,
            forKey: UserDefaultsKeys.SonosSeekOnPodcast
        )
        defer {
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnPodcast)
        }
        let backend = Backend()
        backend.nextTrack = .empty()
        let adapter = makeAdapter(backend)
        // A seeded seek session makes next() take the seek path without
        // any network access.
        adapter.seekSubject = BehaviorSubject(value: (pos: 60, duration: 300))

        XCTAssertTrue(adapter.next())
        XCTAssertTrue(adapter.lastTrackCommandSeeked)
        XCTAssertEqual(backend.nextTrackCalls, 0)
    }

    func testNextTrackPathClearsTheSeekFlag() {
        // Defaults.plist registers the seek options as true; the track path
        // must be exercised with them explicitly off.
        UserDefaults.standard.set(false, forKey: UserDefaultsKeys.SonosSeekOnPodcast)
        UserDefaults.standard.set(false, forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
        defer {
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnPodcast)
            UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.SonosSeekOnLongTrack)
        }
        let backend = Backend()
        backend.nextTrack = .empty()
        let adapter = makeAdapter(backend)
        adapter.seekSubject = BehaviorSubject(value: (pos: 60, duration: 300))

        XCTAssertTrue(adapter.next())
        XCTAssertFalse(adapter.lastTrackCommandSeeked)
        XCTAssertEqual(backend.nextTrackCalls, 1)
    }

    // MARK: Bounded trackInfo

    func testTrackInfoBoundedOnHangingImage() {
        let backend = Backend()
        backend.track = .just(FakeTrack(title: "Song", artist: "Artist", album: nil))
        backend.image = .never()
        let adapter = makeAdapter(backend)

        var info: BSTrack?
        let elapsed = measureElapsed {
            info = adapter.trackInfo()
        }

        // The track data arrives; the artwork never completes, so the bound
        // returns the partial result instead of blocking forever.
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.track, "Song")
        XCTAssertNil(info?.image)
        XCTAssertGreaterThanOrEqual(elapsed, SonosTabAdapter.trackInfoTimeout - 0.5)
        XCTAssertLessThan(elapsed, SonosTabAdapter.trackInfoTimeout + 2)
    }
}

/// Covers the Sonos artwork loader: visible failures (URL + status), the
/// RxSonosLib result semantics (200/204 with a non-empty body), the local
/// cache and the reflection fallback. All tests stay offline via the
/// injected fetch seam.
final class SonosArtworkLoaderTests: XCTestCase {

    private struct ArtworkTrack: Track {
        let queueItem: Int = 0
        let duration: UInt = 180
        let uri: String
        let description: [TrackDescription: String]
        let contentType: TrackContentType = .musicTrack
        let progress: GroupProgress? = nil
        let imageUri: URL

        init(uri: String = "track://test", imageUri: URL) {
            self.uri = uri
            self.imageUri = imageUri
            self.description = [.title: "Song"]
        }
    }

    private struct ArtworkTrackWithoutImage: Track {
        let queueItem: Int = 0
        let duration: UInt = 180
        let uri: String
        let description: [TrackDescription: String] = [:]
        let contentType: TrackContentType = .musicTrack
        let progress: GroupProgress? = nil

        init() {
            self.uri = "track://no-image"
        }
    }

    private final class FakeFetcher: SonosArtworkLoader.Fetching {
        var outcomes: [SonosArtworkLoader.Outcome] = []
        private(set) var requested: [URL] = []

        func fetch(_ url: URL) async -> SonosArtworkLoader.Outcome {
            requested.append(url)
            guard !outcomes.isEmpty else {
                return SonosArtworkLoader.Outcome(
                    data: Data(),
                    statusCode: 200,
                    mimeType: "image/jpeg",
                    errorDescription: nil,
                    cancelled: false
                )
            }
            return outcomes.removeFirst()
        }
    }

    private final class MaybeResultBox {
        private let lock = NSLock()
        private var data: Data?
        private var didComplete = false
        private var failed = false

        func markSuccess(_ value: Data) {
            lock.lock()
            data = value
            lock.unlock()
        }

        func markCompleted() {
            lock.lock()
            didComplete = true
            lock.unlock()
        }

        func markFailed() {
            lock.lock()
            failed = true
            lock.unlock()
        }

        var value: Data? {
            lock.lock()
            defer { lock.unlock() }
            return data
        }

        var isCompleted: Bool {
            lock.lock()
            defer { lock.unlock() }
            return didComplete
        }

        var isFailed: Bool {
            lock.lock()
            defer { lock.unlock() }
            return failed
        }
    }

    private func makeDiskDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("beardie-artwork-loader-\(UUID().uuidString)", isDirectory: true)
    }

    private func awaitMaybe(
        _ maybe: Maybe<Data>,
        timeout: TimeInterval = 3
    ) -> MaybeResultBox {
        let box = MaybeResultBox()
        let resolved = expectation(description: "maybe resolved")
        maybe.subscribe(
            onSuccess: { value in
                box.markSuccess(value)
                resolved.fulfill()
            },
            onError: { _ in
                box.markFailed()
                resolved.fulfill()
            },
            onCompleted: {
                box.markCompleted()
                resolved.fulfill()
            }
        )
        wait(for: [resolved], timeout: timeout)
        return box
    }

    func testLoaderReturnsDataFor200AndCachesIt() {
        let directory = makeDiskDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let payload = Data("cover-bytes".utf8)
        let fetcher = FakeFetcher()
        fetcher.outcomes = [
            SonosArtworkLoader.Outcome(
                data: payload,
                statusCode: 200,
                mimeType: "image/jpeg",
                errorDescription: nil,
                cancelled: false
            ),
        ]
        let loader = SonosArtworkLoader(fetcher: fetcher, diskCacheDirectory: directory)
        let track = ArtworkTrack(imageUri: URL(string: "https://example.com/cover.jpg")!)

        let first = awaitMaybe(loader.singleImage(for: track))
        XCTAssertEqual(first.value, payload)
        XCTAssertEqual(fetcher.requested.count, 1)

        // The second call must be an instant cache hit without a request.
        let second = awaitMaybe(loader.singleImage(for: track), timeout: 1)
        XCTAssertEqual(second.value, payload)
        XCTAssertEqual(fetcher.requested.count, 1)

        // A fresh loader over the same disk directory hits the disk cache.
        let reloadFetcher = FakeFetcher()
        let reloaded = SonosArtworkLoader(
            fetcher: reloadFetcher,
            diskCacheDirectory: directory
        )
        let third = awaitMaybe(reloaded.singleImage(for: track), timeout: 1)
        XCTAssertEqual(third.value, payload)
        XCTAssertEqual(reloadFetcher.requested.isEmpty, true)
    }

    func testLoaderEmptyOn404AndReportsStatus() {
        let directory = makeDiskDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = URL(string: "https://getaa.example.com/missing.jpg")!
        let fetcher = FakeFetcher()
        fetcher.outcomes = [
            SonosArtworkLoader.Outcome(
                data: Data(),
                statusCode: 404,
                mimeType: nil,
                errorDescription: nil,
                cancelled: false
            ),
        ]
        let loader = SonosArtworkLoader(fetcher: fetcher, diskCacheDirectory: directory)
        var observedURL: URL?
        var observedStatus: Int?
        loader.outcomeObserver = { outcomeURL, outcome in
            observedURL = outcomeURL
            observedStatus = outcome.statusCode
        }

        let result = awaitMaybe(loader.singleImage(for: ArtworkTrack(imageUri: url)))
        XCTAssertTrue(result.isCompleted)
        XCTAssertNil(result.value)
        XCTAssertEqual(observedURL, url)
        XCTAssertEqual(observedStatus, 404)
        XCTAssertEqual(fetcher.requested, [url])
    }

    func testLoaderEmptyOnTransportError() {
        let directory = makeDiskDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fetcher = FakeFetcher()
        fetcher.outcomes = [
            SonosArtworkLoader.Outcome(
                data: nil,
                statusCode: nil,
                mimeType: nil,
                errorDescription: "network down",
                cancelled: false
            ),
        ]
        let loader = SonosArtworkLoader(fetcher: fetcher, diskCacheDirectory: directory)
        var observedError: String?
        loader.outcomeObserver = { _, outcome in
            observedError = outcome.errorDescription
        }

        let result = awaitMaybe(
            loader.singleImage(for: ArtworkTrack(imageUri: URL(string: "https://example.com/c.jpg")!))
        )
        XCTAssertTrue(result.isCompleted)
        XCTAssertNil(result.value)
        XCTAssertEqual(observedError, "network down")
    }

    func testLoaderEmptyOnEmptyBody() {
        let directory = makeDiskDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        // 204 with an empty body and 200 with an empty body both degrade to
        // empty, matching the RxSonosLib result semantics.
        for (index, status) in [204, 200].enumerated() {
            let fetcher = FakeFetcher()
            fetcher.outcomes = [
                SonosArtworkLoader.Outcome(
                    data: Data(),
                    statusCode: status,
                    mimeType: nil,
                    errorDescription: nil,
                    cancelled: false
                ),
            ]
            let loader = SonosArtworkLoader(
                fetcher: fetcher,
                diskCacheDirectory: directory.appendingPathComponent("case-\(index)")
            )
            let result = awaitMaybe(
                loader.singleImage(for: ArtworkTrack(
                    imageUri: URL(string: "https://example.com/empty-\(index).jpg")!
                ))
            )
            XCTAssertTrue(result.isCompleted, "status \(status) with an empty body must be empty")
            XCTAssertNil(result.value)
        }
    }

    func testLoaderFallsBackToInteractorWithoutImageUri() {
        let directory = makeDiskDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fetcher = FakeFetcher()
        let loader = SonosArtworkLoader(fetcher: fetcher, diskCacheDirectory: directory)

        // A track without the internal imageUri property degrades to the
        // original SonosInteractor path: no loader request at all, and the
        // interactor yields empty for tracks that are not TrackImage.
        let result = awaitMaybe(loader.singleImage(for: ArtworkTrackWithoutImage()), timeout: 1)
        XCTAssertTrue(result.isCompleted)
        XCTAssertNil(result.value)
        XCTAssertEqual(fetcher.requested.isEmpty, true)
    }

    func testArtworkURLReflectionFindsStoredImageUri() {
        let url = URL(string: "https://example.com/reflect.jpg")!
        XCTAssertEqual(SonosArtworkLoader.artworkURL(for: ArtworkTrack(imageUri: url)), url)
        XCTAssertNil(SonosArtworkLoader.artworkURL(for: ArtworkTrackWithoutImage()))
    }
}
