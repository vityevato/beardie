//
//  NowPlayingTrackWatchTests.swift
//  BeardieTests
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Darwin
import XCTest

@testable import Beardie

/// Unit tests for the MediaRemote track watch: stream line evaluation
/// (schema unwrap, bundle guard, identity) and the watch state machine
/// (start/extend/replace, running/dead/mismatch, deadline, teardown).
final class NowPlayingTrackWatchTests: XCTestCase {

    // MARK: - Fakes

    private final class FakeStreamRunner: MediaRemoteStreamRunning {
        var isRunning = false
        private(set) var startCount = 0
        private(set) var stopCount = 0
        private var lineHandler: ((Data) -> Void)?
        private var terminationHandler: ((MediaRemoteStreamTermination) -> Void)?

        func start(
            lineHandler: @escaping (Data) -> Void,
            terminationHandler: @escaping (MediaRemoteStreamTermination) -> Void
        ) {
            startCount += 1
            isRunning = true
            self.lineHandler = lineHandler
            self.terminationHandler = terminationHandler
        }

        func stop() {
            stopCount += 1
            isRunning = false
        }

        func deliver(_ line: Data) {
            lineHandler?(line)
        }

        func die(status: Int32 = 1) {
            isRunning = false
            terminationHandler?(
                MediaRemoteStreamTermination(status: status, errorMessage: nil)
            )
        }
    }

    private let watchedBundle = "test.player"

    private func makeController(
        streamRunner: FakeStreamRunner,
        seed: NowPlayingClient? = nil
    ) -> NowPlayingTrackWatchController {
        let controller = NowPlayingTrackWatchController(streamRunner: streamRunner)
        controller.seedClient = { _, completion in
            completion(seed)
        }
        return controller
    }

    /// Builds one adapter stream line: the `{"type":"data","diff":false,
    /// "payload":{...}}` envelope with the same keys as the `clients`
    /// snapshot.
    private func streamLine(
        bundle: String? = "test.player",
        parentBundle: String? = nil,
        title: String? = "Song",
        artist: String? = "Artist",
        album: String? = nil,
        processIdentifier: Int32? = 42,
        empty: Bool = false
    ) -> Data {
        var payload: [String: Any] = [:]
        if !empty {
            if let processIdentifier {
                payload["processIdentifier"] = processIdentifier
            }
            payload["playing"] = true
            if let bundle {
                payload["bundleIdentifier"] = bundle
            }
            if let parentBundle {
                payload["parentApplicationBundleIdentifier"] = parentBundle
            }
            if let title {
                payload["title"] = title
            }
            if let artist {
                payload["artist"] = artist
            }
            if let album {
                payload["album"] = album
            }
        }
        let envelope: [String: Any] = [
            "type": "data",
            "diff": false,
            "payload": payload,
        ]
        return (try? JSONSerialization.data(withJSONObject: envelope)) ?? Data()
    }

    private func makeClient(
        bundle: String = "test.player",
        parentBundle: String? = nil,
        title: String = "Song",
        artist: String = "Artist",
        album: String? = nil
    ) -> NowPlayingClient {
        NowPlayingClient(
            sourceIdentifier: "\(bundle)#42",
            bundleIdentifier: bundle,
            parentBundleIdentifier: parentBundle,
            processIdentifier: 42,
            displayName: "Player",
            title: title,
            artist: artist,
            album: album,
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

    private func waitForState(
        _ controller: NowPlayingTrackWatchController,
        bundle: String,
        timeout: TimeInterval = 2,
        _ predicate: (NowPlayingTrackWatchState) -> Bool
    ) -> NowPlayingTrackWatchState {
        let deadline = Date().addingTimeInterval(timeout)
        var state = controller.currentState(bundleIdentifier: bundle)
        while !predicate(state), Date() < deadline {
            usleep(20_000)
            state = controller.currentState(bundleIdentifier: bundle)
        }
        return state
    }

    // MARK: - Line evaluation

    func testObservationUnwrapsStreamEnvelopeAndMatchesWatchedBundle() throws {
        let line = streamLine(title: "New Song", artist: "New Artist")
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: line,
            watchedBundleKey: watchedBundle
        )
        guard case .match(let client) = observation else {
            return XCTFail("expected .match, got \(observation)")
        }
        XCTAssertEqual(client.effectiveBundleIdentifier, watchedBundle)
        XCTAssertEqual(client.trackIdentityKey, "New Song\u{1F}New Artist\u{1F}")
    }

    func testObservationBundleMatchIsCaseInsensitive() {
        let line = streamLine(bundle: "TEST.PLAYER")
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: line,
            watchedBundleKey: watchedBundle
        )
        guard case .match = observation else {
            return XCTFail("expected .match for a case-insensitive bundle")
        }
    }

    func testObservationPrefersParentBundleLikeClientsSnapshot() {
        // The WebKit case: the client is com.apple.WebKit.GPU but the parent
        // is the watched browser. The watched key arrives lowercased from
        // the controller.
        let line = streamLine(bundle: "com.apple.WebKit.GPU", parentBundle: "com.apple.Safari")
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: line,
            watchedBundleKey: "com.apple.safari"
        )
        guard case .match = observation else {
            return XCTFail("expected the parent bundle to match")
        }
    }

    func testObservationOtherBundleIsMismatch() {
        let line = streamLine(bundle: "other.player")
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: line,
            watchedBundleKey: watchedBundle
        )
        guard case .mismatch(let bundle) = observation else {
            return XCTFail("expected .mismatch, got \(observation)")
        }
        XCTAssertEqual(bundle, "other.player")
    }

    func testObservationEmptyPayloadIsNotAnObservation() {
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: streamLine(empty: true),
            watchedBundleKey: watchedBundle
        )
        guard case .empty = observation else {
            return XCTFail("expected .empty for an empty payload")
        }
    }

    func testObservationPayloadWithoutBundleIsNotAnObservation() {
        let line = streamLine(bundle: nil, processIdentifier: 42)
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: line,
            watchedBundleKey: watchedBundle
        )
        guard case .empty = observation else {
            return XCTFail("expected .empty for a payload without a bundle")
        }
    }

    func testObservationInvalidLineIsNotAnObservation() {
        let observation = NowPlayingTrackWatchObservation.evaluate(
            line: Data("not json".utf8),
            watchedBundleKey: watchedBundle
        )
        guard case .empty = observation else {
            return XCTFail("expected .empty for an invalid line")
        }
    }

    // MARK: - State machine

    func testStartSeedsIdentityAndReportsRunning() {
        let runner = FakeStreamRunner()
        let seed = makeClient(title: "Seed Song")
        let controller = makeController(streamRunner: runner, seed: seed)

        let expectation = XCTestExpectation(description: "start completion")
        var started: NowPlayingTrackWatchState?
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { state in
            started = state
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)

        XCTAssertEqual(started?.state, .running)
        XCTAssertEqual(started?.bundleIdentifier, watchedBundle)
        XCTAssertEqual(runner.startCount, 1)

        let seeded = waitForState(controller, bundle: watchedBundle) {
            $0.trackIdentity != nil
        }
        XCTAssertEqual(seeded.trackIdentity, seed.trackIdentityKey)
        XCTAssertNotNil(seeded.observedAt)
        XCTAssertNotNil(seeded.deadline)
    }

    func testSameBundleStartExtendsWindowWithoutRestartingStream() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let first = XCTestExpectation(description: "first start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 5) { _ in
            first.fulfill()
        }
        wait(for: [first], timeout: 2)
        let deadlineAfterFirst = controller.currentState(
            bundleIdentifier: watchedBundle
        ).deadline

        let second = XCTestExpectation(description: "extension")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            second.fulfill()
        }
        wait(for: [second], timeout: 2)

        XCTAssertEqual(runner.startCount, 1)
        XCTAssertEqual(runner.stopCount, 0)
        let state = controller.currentState(bundleIdentifier: watchedBundle)
        XCTAssertEqual(state.state, .running)
        let deadlineAfterSecond = try! XCTUnwrap(state.deadline)
        let deadlineFirst = try! XCTUnwrap(deadlineAfterFirst)
        XCTAssertGreaterThan(deadlineAfterSecond, deadlineFirst)
    }

    func testDifferentBundleStartReplacesTheWatch() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let first = XCTestExpectation(description: "first start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            first.fulfill()
        }
        wait(for: [first], timeout: 2)
        runner.deliver(streamLine(title: "Old Bundle Song"))

        let replaced = XCTestExpectation(description: "replacement")
        controller.start(bundleIdentifier: "other.player", deadlineSeconds: 30) { _ in
            replaced.fulfill()
        }
        wait(for: [replaced], timeout: 2)

        XCTAssertEqual(runner.stopCount, 1)
        XCTAssertEqual(runner.startCount, 2)

        // The old bundle reads as not started; the new one runs with a reset
        // identity (no seed configured).
        let oldState = controller.currentState(bundleIdentifier: watchedBundle)
        XCTAssertEqual(oldState.state, .notStarted)
        let newState = controller.currentState(bundleIdentifier: "other.player")
        XCTAssertEqual(newState.state, .running)
        XCTAssertNil(newState.trackIdentity)
    }

    func testMatchingPayloadUpdatesIdentityAndKeepsRunning() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        runner.deliver(streamLine(title: "First", artist: "Track"))
        let first = waitForState(controller, bundle: watchedBundle) {
            $0.trackIdentity?.hasPrefix("First") == true
        }
        XCTAssertEqual(first.state, .running)
        XCTAssertEqual(first.trackIdentity, "First\u{1F}Track\u{1F}")

        runner.deliver(streamLine(title: "Second", artist: "Track"))
        let second = waitForState(controller, bundle: watchedBundle) {
            $0.trackIdentity?.hasPrefix("Second") == true
        }
        XCTAssertEqual(second.state, .running)
        XCTAssertEqual(second.trackIdentity, "Second\u{1F}Track\u{1F}")
    }

    func testEmptyPayloadKeepsTheObservedIdentity() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        runner.deliver(streamLine(title: "Stable", artist: "Track"))
        waitForState(controller, bundle: watchedBundle) {
            $0.trackIdentity?.hasPrefix("Stable") == true
        }

        // Election transitions emit empty payloads; they must not clear the
        // observed identity.
        runner.deliver(streamLine(empty: true))
        usleep(100_000)
        let state = controller.currentState(bundleIdentifier: watchedBundle)
        XCTAssertEqual(state.state, .running)
        XCTAssertEqual(state.trackIdentity, "Stable\u{1F}Track\u{1F}")
    }

    func testMismatchPayloadSetsMismatchAndMatchingPayloadRecovers() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        runner.deliver(streamLine(bundle: "other.player"))
        let mismatched = waitForState(controller, bundle: watchedBundle) {
            $0.state == .mismatch
        }
        XCTAssertEqual(mismatched.state, .mismatch)

        // The election can return to the watched bundle; the watch recovers.
        runner.deliver(streamLine(title: "Back", artist: "Track"))
        let recovered = waitForState(controller, bundle: watchedBundle) {
            $0.state == .running
        }
        XCTAssertEqual(recovered.state, .running)
        XCTAssertEqual(recovered.trackIdentity, "Back\u{1F}Track\u{1F}")
    }

    func testUnexpectedProcessDeathSetsDead() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        runner.die(status: 1)
        let dead = waitForState(controller, bundle: watchedBundle) {
            $0.state == .dead
        }
        XCTAssertEqual(dead.state, .dead)
    }

    func testDeadlineStopsStreamAndClosesWindow() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 0.2) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        let closed = waitForState(controller, bundle: watchedBundle, timeout: 3) {
            $0.state == .notStarted
        }
        XCTAssertEqual(closed.state, .notStarted)
        XCTAssertEqual(runner.stopCount, 1)

        // A termination arriving after the intentional stop must not mark
        // the closed window as dead.
        runner.die(status: 0)
        usleep(100_000)
        let afterDeath = controller.currentState(bundleIdentifier: watchedBundle)
        XCTAssertEqual(afterDeath.state, .notStarted)
    }

    func testTeardownStopsStreamAndResetsState() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        controller.stop()
        usleep(100_000)

        XCTAssertEqual(runner.stopCount, 1)
        let state = controller.currentState(bundleIdentifier: watchedBundle)
        XCTAssertEqual(state.state, .notStarted)
        XCTAssertNil(state.trackIdentity)
    }

    func testStateForUnwatchedBundleReadsNotStarted() {
        let runner = FakeStreamRunner()
        let controller = makeController(streamRunner: runner)

        let started = XCTestExpectation(description: "start")
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { _ in
            started.fulfill()
        }
        wait(for: [started], timeout: 2)

        let other = controller.currentState(bundleIdentifier: "unwatched.player")
        XCTAssertEqual(other.state, .notStarted)
        XCTAssertEqual(other.bundleIdentifier, "unwatched.player")
        XCTAssertNil(other.trackIdentity)
    }

    func testMissingStreamRunnerStartsDeadForSnapshotFallback() {
        let controller = NowPlayingTrackWatchController(streamRunner: nil)

        let expectation = XCTestExpectation(description: "start completion")
        var state: NowPlayingTrackWatchState?
        controller.start(bundleIdentifier: watchedBundle, deadlineSeconds: 30) { started in
            state = started
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2)

        XCTAssertEqual(state?.state, .dead)
    }
}
