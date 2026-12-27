//
//  NowPlayingTrackWatch.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import Foundation

/// Lifecycle state of a MediaRemote stream track watch.
enum NowPlayingTrackWatchStateKind: String, Codable, Equatable {
    /// No watch is running for the bundle (never started, window closed or
    /// replaced by a watch for another bundle).
    case notStarted
    /// The adapter stream is running for the bundle and observations apply.
    case running
    /// The stream process died inside the watch window.
    case dead
    /// The stream reported a payload for a different bundle: the stream
    /// tracks the elected now playing application, so the watched bundle is
    /// not the one MediaRemote currently follows.
    case mismatch
}

/// Cheap in-memory watch state read over XPC while a track-change watch runs.
///
/// The XPC service owns one watch at a time. `trackIdentity` is the last
/// observed track identity of the watched bundle, computed exactly like
/// `NowPlayingClient.trackIdentityKey` (trimmed title/artist/album joined
/// with the unit separator U+1F). `observedAt` is when that identity was
/// observed; the seed read and every matching stream payload update it.
struct NowPlayingTrackWatchState: Codable, Equatable {
    let state: NowPlayingTrackWatchStateKind
    let bundleIdentifier: String
    let trackIdentity: String?
    let observedAt: Date?
    let deadline: Date?
}

/// One stream termination report.
struct MediaRemoteStreamTermination {
    let status: Int32
    let errorMessage: String?
}

/// Protocol for the long-running MediaRemote `stream` process.
///
/// The live implementation (`MediaRemoteStreamRunner` in the XPC service)
/// runs `/usr/bin/perl mediaremote-adapter.pl ... stream` and delivers its
/// stdout line by line. The stream is a SEPARATE process slot from the
/// one-shot `MediaRemoteAdapterRunner`: it must never occupy the serial
/// launch queue that guarantees non-overlap of one-shot runs.
protocol MediaRemoteStreamRunning {
    /// Starts the stream. `lineHandler` is called once per complete stdout
    /// line; `terminationHandler` is called exactly once when the process
    /// exits (including launch failures).
    func start(
        lineHandler: @escaping (Data) -> Void,
        terminationHandler: @escaping (MediaRemoteStreamTermination) -> Void
    )

    /// Stops the stream process, if one is running.
    func stop()

    /// True while the stream process runs.
    var isRunning: Bool { get }
}

/// The outcome of evaluating one stream line against the watched bundle.
enum NowPlayingTrackWatchObservation {
    /// The line carried no usable client (empty payload, invalid JSON or a
    /// payload without a bundle). Transient empty payloads appear during
    /// election transitions and are not observations.
    case empty
    /// The payload belongs to the watched bundle (case-insensitive on the
    /// effective bundle: parent bundle wins, like `clients`).
    case match(NowPlayingClient)
    /// The payload belongs to a different bundle.
    case mismatch(String)

    /// Evaluates one `{"type":"data","diff":...,"payload":{...}}` line.
    ///
    /// The stream payload uses the same keys as the `clients` snapshot, so
    /// `NowPlayingParser` decodes it. A payload without an effective bundle
    /// cannot be attributed to the watched player and reads as `.empty`.
    static func evaluate(line: Data, watchedBundleKey: String) -> NowPlayingTrackWatchObservation {
        guard
            let envelope = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let payload = envelope["payload"] as? [String: Any],
            !payload.isEmpty,
            let payloadData = try? JSONSerialization.data(withJSONObject: payload)
        else {
            return .empty
        }

        guard
            let client = (try? NowPlayingParser.parseClientList(from: payloadData))?.first
        else {
            return .empty
        }

        guard
            let effectiveBundle = client.effectiveBundleIdentifier?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
            !effectiveBundle.isEmpty
        else {
            return .empty
        }

        if effectiveBundle == watchedBundleKey {
            return .match(client)
        }
        return .mismatch(effectiveBundle)
    }
}

/// State machine of the MediaRemote track watch owned by the XPC service.
///
/// One watch at a time:
///
/// - `start` for the watched bundle extends the window (the stream keeps
///   running and the observed identity is kept);
/// - `start` for a different bundle replaces the stream and resets the state;
/// - the service stops the stream at the deadline and on connection teardown;
/// - an unexpected process death inside the window sets `dead` so the app
///   falls back to polling forced snapshots.
///
/// All transitions run on the controller's serial queue; state reads are
/// lock-guarded. The stream line handler and the seed read are injected, so
/// the state machine is unit-testable without a live MediaRemote process.
final class NowPlayingTrackWatchController {

    private let queue = DispatchQueue(label: BS_BUNDLE_ID + ".nowplaying.track-watch")
    private let lock = NSLock()

    private let streamRunner: MediaRemoteStreamRunning?

    /// The seed read used to establish the baseline identity at watch start.
    /// A settable property instead of an init parameter: the owner cannot
    /// capture itself in an escaping closure before its initialization
    /// completes, so the owner assigns this after init.
    var seedClient: (String, @escaping (NowPlayingClient?) -> Void) -> Void = { _, completion in
        completion(nil)
    }

    // State below is guarded by `lock` and mutated on `queue`.
    private var watchedBundleIdentifier: String?
    private var watchedBundleKey: String?
    private var state: NowPlayingTrackWatchStateKind = .notStarted
    private var lastTrackIdentity: String?
    private var lastObservedAt: Date?
    private var deadline: Date?
    private var generation = 0
    private var deadlineWorkItem: DispatchWorkItem?
    private var stopping = false

    init(streamRunner: MediaRemoteStreamRunning?) {
        self.streamRunner = streamRunner
    }

    /// Starts or extends the watch window for one bundle.
    ///
    /// `deadlineSeconds` is the window length from now. Repeated calls for
    /// the same bundle move the deadline and keep the stream; a call for a
    /// different bundle replaces it. The completion reports the state right
    /// after the transition.
    func start(
        bundleIdentifier: String,
        deadlineSeconds: TimeInterval,
        completion: ((NowPlayingTrackWatchState) -> Void)? = nil
    ) {
        queue.async {
            let bundleKey = bundleIdentifier.lowercased()
            let deadlineDate = Date().addingTimeInterval(max(0, deadlineSeconds))

            let sameBundle = self.watchedBundleKey == bundleKey
            let streamAlive = self.streamRunner?.isRunning ?? false
            if sameBundle, streamAlive {
                // Extend: keep the stream and the observed identity, move
                // the deadline.
                self.lock.lock()
                self.deadline = deadlineDate
                self.armDeadlineWorkItemLocked(deadline: deadlineDate)
                let snapshot = self.makeStateLocked()
                self.lock.unlock()
                DDLogInfo(
                    "NowPlaying track-watch: extended bundle=\(bundleIdentifier) "
                        + "deadline=\(Self.describeDate(deadlineDate))"
                )
                completion?(snapshot)
                return
            }

            // New watch or a different bundle: replace the previous stream.
            self.generation += 1
            let generation = self.generation
            self.cancelDeadlineWorkItemLocked()
            self.stopping = false
            if self.streamRunner?.isRunning == true {
                self.stopping = true
                self.streamRunner?.stop()
            }
            self.watchedBundleIdentifier = bundleIdentifier
            self.watchedBundleKey = bundleKey
            self.state = self.streamRunner == nil ? .dead : .running
            self.lastTrackIdentity = nil
            self.lastObservedAt = nil
            self.deadline = deadlineDate
            self.armDeadlineWorkItemLocked(deadline: deadlineDate)
            let snapshot = self.makeStateLocked()
            self.lock.unlock()

            DDLogInfo(
                "NowPlaying track-watch: start bundle=\(bundleIdentifier) "
                    + "deadline=\(Self.describeDate(deadlineDate)) "
                    + "replaced=\(sameBundle ? "dead-stream" : "previous-watch")"
            )

            guard let streamRunner = self.streamRunner else {
                // No adapter resources: report dead so the app falls back to
                // polling forced snapshots.
                completion?(snapshot)
                return
            }

            streamRunner.start(
                lineHandler: { [weak self] line in
                    self?.handleLine(line, generation: generation)
                },
                terminationHandler: { [weak self] termination in
                    self?.handleTermination(termination, generation: generation)
                }
            )

            // Seed the baseline identity with one targeted `get --bundle-id`
            // read: the stream does not reliably emit the current state at
            // start (an app that is not elected produces an empty payload),
            // and the watch must know the pre-command identity.
            self.seedClient(bundleIdentifier) { [weak self] client in
                guard let self, let client else {
                    return
                }
                self.queue.async {
                    self.lock.lock()
                    guard self.generation == generation else {
                        self.lock.unlock()
                        return
                    }
                    self.lastTrackIdentity = client.trackIdentityKey
                    self.lastObservedAt = Date()
                    self.lock.unlock()
                    DDLogDebug(
                        "NowPlaying track-watch: seeded bundle=\(bundleIdentifier) "
                            + "identity=\(Self.describeIdentity(client.trackIdentityKey))"
                    )
                }
            }

            completion?(snapshot)
        }
    }

    /// Stops the watch and the stream. Called on connection teardown.
    func stop() {
        queue.async {
            self.lock.lock()
            let hadWatch = self.watchedBundleKey != nil || self.streamRunner?.isRunning == true
            guard hadWatch else {
                self.lock.unlock()
                return
            }
            self.generation += 1
            self.cancelDeadlineWorkItemLocked()
            self.stopping = true
            self.streamRunner?.stop()
            self.watchedBundleIdentifier = nil
            self.watchedBundleKey = nil
            self.state = .notStarted
            self.lastTrackIdentity = nil
            self.lastObservedAt = nil
            self.deadline = nil
            self.lock.unlock()
            DDLogInfo("NowPlaying track-watch: stopped (connection teardown)")
        }
    }

    /// The in-memory state for one bundle. A bundle that is not watched (or
    /// no longer watched) reads as `notStarted`.
    func currentState(bundleIdentifier: String) -> NowPlayingTrackWatchState {
        lock.lock()
        let snapshot: NowPlayingTrackWatchState
        if watchedBundleKey == bundleIdentifier.lowercased() {
            snapshot = makeStateLocked()
        } else {
            snapshot = NowPlayingTrackWatchState(
                state: .notStarted,
                bundleIdentifier: bundleIdentifier,
                trackIdentity: nil,
                observedAt: nil,
                deadline: nil
            )
        }
        lock.unlock()
        return snapshot
    }

    // MARK: - Private

    private func handleLine(_ line: Data, generation: Int) {
        queue.async {
            self.lock.lock()
            guard self.generation == generation, let bundleKey = self.watchedBundleKey else {
                self.lock.unlock()
                return
            }
            let observation = NowPlayingTrackWatchObservation.evaluate(
                line: line,
                watchedBundleKey: bundleKey
            )
            switch observation {
            case .empty:
                // A transient empty payload (election transition, no now
                // playing app). Not an observation; keep the current state.
                self.lock.unlock()
            case .match(let client):
                let identity = client.trackIdentityKey
                self.state = .running
                self.lastTrackIdentity = identity
                self.lastObservedAt = Date()
                self.lock.unlock()
                DDLogDebug(
                    "NowPlaying track-watch: observed identity=\(Self.describeIdentity(identity))"
                )
            case .mismatch(let bundle):
                self.state = .mismatch
                self.lock.unlock()
                DDLogDebug(
                    "NowPlaying track-watch: mismatch watched bundle is not the elected "
                        + "now playing application (\(bundle))"
                )
            }
        }
    }

    private func handleTermination(
        _ termination: MediaRemoteStreamTermination,
        generation: Int
    ) {
        queue.async {
            self.lock.lock()
            guard self.generation == generation else {
                self.lock.unlock()
                return
            }
            if self.stopping {
                // Stopped by the deadline, a replacement or teardown; the
                // state belongs to that path.
                self.lock.unlock()
                return
            }
            self.state = .dead
            self.lock.unlock()
            DDLogError(
                "NowPlaying track-watch: stream died status=\(termination.status) "
                    + "error=\(termination.errorMessage ?? "none")"
            )
        }
    }

    /// Arms the deadline work item. Caller holds `lock` and runs on `queue`.
    private func armDeadlineWorkItemLocked(deadline: Date) {
        cancelDeadlineWorkItemLocked()
        let generation = self.generation
        let item = DispatchWorkItem { [weak self] in
            guard let self else {
                return
            }
            self.queue.async {
                self.lock.lock()
                guard self.generation == generation else {
                    self.lock.unlock()
                    return
                }
                self.stopping = true
                self.streamRunner?.stop()
                self.state = .notStarted
                self.deadlineWorkItem = nil
                let bundle = self.watchedBundleIdentifier ?? "?"
                self.lock.unlock()
                DDLogInfo(
                    "NowPlaying track-watch: deadline reached bundle=\(bundle); "
                        + "stream stopped"
                )
            }
        }
        deadlineWorkItem = item
        let delay = max(0, deadline.timeIntervalSinceNow)
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Caller holds `lock` and runs on `queue`.
    private func cancelDeadlineWorkItemLocked() {
        deadlineWorkItem?.cancel()
        deadlineWorkItem = nil
    }

    /// Caller holds `lock`.
    private func makeStateLocked() -> NowPlayingTrackWatchState {
        NowPlayingTrackWatchState(
            state: state,
            bundleIdentifier: watchedBundleIdentifier ?? "",
            trackIdentity: lastTrackIdentity,
            observedAt: lastObservedAt,
            deadline: deadline
        )
    }

    /// Renders an identity for logs: the unit separators are not readable.
    static func describeIdentity(_ identity: String?) -> String {
        guard let identity else {
            return "none"
        }
        let readable = identity.replacingOccurrences(of: "\u{1F}", with: "|")
        return readable.count > 80 ? "\(readable.prefix(80))..." : readable
    }

    static func describeDate(_ date: Date?) -> String {
        guard let date else {
            return "none"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: date)
    }
}
