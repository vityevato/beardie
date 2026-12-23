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

        init(title: String?, contentType: TrackContentType = .musicTrack) {
            var description: [TrackDescription: String] = [:]
            if let title = title {
                description[.title] = title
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

        var track: Single<Track?> = .just(nil)
        var transport: Single<TransportState> = .just(.stopped)
        var getTransportState: Observable<TransportState> = .just(.stopped)
        var setTransport: Completable = .empty()

        func operations() -> SonosTabAdapter.Operations {
            SonosTabAdapter.Operations(
                singleTrack: { [weak self] in
                    guard let self = self else {
                        return .never()
                    }
                    self.trackCalls += 1
                    return self.track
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
}
