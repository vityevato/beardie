//
//  NowPlayingService.swift
//  BeardedSpiceControllers
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import Foundation

/// Read-only Now Playing service that lives in the XPC controller.
///
/// It owns the adapter runner, the client snapshot cache and the artwork
/// cache. Commands are not sent from this service yet; Stage 4 adds the
/// election and transaction layer.
final class NowPlayingService {

    private let queue = DispatchQueue(label: BS_BUNDLE_ID + ".nowplaying")
    private let runner: MediaRemoteAdapterRunning?
    private let snapshotCache = NowPlayingSnapshotCache(ttl: 1.0)
    private let artworkCache = ArtworkCache(capacity: 16)
    private let electionController: ElectionController
    private let exclusionLock = NSLock()
    private var excludedBundleIdentifiers = Set<String>()

    /// The identity-aware track-change watch. It owns the long-lived adapter
    /// stream (a separate process slot from the one-shot runner above) and
    /// the watch state the app polls after a next/previous command.
    private let trackWatchController: NowPlayingTrackWatchController

    /// Last track-scoped (synthetic) artwork key resolved per source. When a
    /// new key arrives for the same source, the previous key belongs to a
    /// different track and its cache entry is stale. Accessed on `queue`.
    private var lastSyntheticKeyBySource: [String: String] = [:]

    /// Last artwork observations per source, used to detect mixed reads
    /// (previous track's bytes paired with the current track's metadata).
    /// Bounded per source: only the most recent identities are kept.
    /// Accessed on `queue`.
    private var artworkObservationsBySource: [String: [NowPlayingArtworkObservation]] = [:]

    private var lastError: String?
    private var lastRefreshAt: Date?
    private var lastSnapshot: NowPlayingSnapshot?

    init(
        runner: MediaRemoteAdapterRunning? = MediaRemoteAdapterRunner(),
        streamRunner: MediaRemoteStreamRunning? = MediaRemoteStreamRunner()
    ) {
        self.runner = runner
        self.electionController = ElectionController(runner: runner)
        let trackWatch = NowPlayingTrackWatchController(streamRunner: streamRunner)
        self.trackWatchController = trackWatch
        if runner == nil {
            lastError = MediaRemoteAdapterError.resourcesMissing.localizedDescription
        }
        // `self` is fully initialized here, so the seed read can capture it.
        trackWatch.seedClient = { [weak self] bundleIdentifier, completion in
            self?.seedTrackWatchIdentity(bundleIdentifier, completion: completion)
        }
    }

    /// Clears a stale MediaRemote election override before the first read.
    func start() {
        guard let runner else {
            DDLogError("NowPlayingService started without MediaRemoteAdapter")
            return
        }

        runner.run(arguments: ["reset"], timeout: 5) { result in
            self.queue.async {
                switch result {
                case .success:
                    DDLogInfo("NowPlaying startup reset completed")
                case .failure(let error):
                    self.lastError = error.localizedDescription
                    DDLogError("NowPlaying startup reset failed: \(error.localizedDescription)")
                }
                self.electionController.refreshCapabilities()
            }
        }
    }

    func snapshot(force: Bool = false, completion: @escaping (Result<NowPlayingSnapshot, Error>) -> Void) {
        queue.async {
            if !force, let cached = self.snapshotCache.value() {
                completion(.success(cached))
                return
            }

            guard let runner = self.runner else {
                let error = MediaRemoteAdapterError.resourcesMissing
                self.lastError = error.localizedDescription
                completion(.failure(error))
                return
            }

            runner.run(arguments: ["clients", "--now"], timeout: 5) { result in
                self.queue.async {
                    switch result {
                    case .success(let data):
                        do {
                            let clients = try NowPlayingParser.parseClients(
                                from: data,
                                artworkCache: self.artworkCache
                            )
                            let snapshot = NowPlayingSnapshot(
                                clients: clients,
                                refreshedAt: Date(),
                                adapterAvailable: true,
                                error: nil
                            )
                            self.snapshotCache.store(snapshot)
                            self.lastSnapshot = snapshot
                            self.lastRefreshAt = snapshot.refreshedAt
                            self.lastError = nil
                            for client in clients {
                                self.recordHealthyArtwork(client)
                            }
                            completion(.success(snapshot))
                        } catch {
                            self.lastError = error.localizedDescription
                            completion(.failure(error))
                        }
                    case .failure(let error):
                        self.lastError = error.localizedDescription
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    func health(completion: @escaping (NowPlayingHealth) -> Void) {
        queue.async {
            let capabilities = self.electionController.capabilities
            let health = NowPlayingHealth(
                adapterAvailable: self.runner != nil,
                lastRefreshAt: self.lastRefreshAt,
                lastError: self.lastError ?? self.electionController.lastError,
                clientCount: self.lastSnapshot?.clients.count ?? 0,
                resetSupported: self.runner != nil,
                targetedCommandsAvailable: capabilities.targetedCommands
            )
            completion(health)
        }
    }

    /// Returns the artwork bytes for one client. The snapshot normally carries
    /// the artwork bytes (and thus a content fingerprint); when a client only
    /// reports the artwork MIME type, the service resolves the image through a
    /// bounded wait plus a verified targeted `get --bundle-id` read. Only the
    /// selected/playing client is requested this way.
    func artwork(fingerprint: String, completion: @escaping (Data?) -> Void) {
        queue.async {
            // Mixed-read guard for fingerprint keys: a `clients` read taken
            // at the track-transition boundary can pair the new track's
            // metadata with the previous track's bytes, handing the app a
            // client whose fingerprint belongs to another track. The
            // requesting client recorded in the last snapshot exposes that
            // pairing, so reject the request before the cache can serve the
            // stale bytes.
            if !NowPlayingClient.isSyntheticArtworkKey(fingerprint),
               let requester = self.lastSnapshot?.clients.first(where: {
                   $0.artworkRequestIdentifier == fingerprint
               }),
               self.isMixedRead(
                   source: requester.sourceIdentifier,
                   identity: requester.trackIdentityKey,
                   fingerprint: fingerprint
               ) {
                DDLogDebug(
                    "NowPlaying artwork: fingerprint request rejected as mixed read "
                        + "key=\(fingerprint.prefix(12))"
                )
                completion(nil)
                return
            }

            if let artwork = self.artworkCache.data(for: fingerprint) {
                completion(artwork)
                return
            }

            guard
                let client = self.lastSnapshot?.clients.first(where: {
                    $0.artworkRequestIdentifier == fingerprint
                }),
                let bundleIdentifier = client.effectiveBundleIdentifier ?? client.bundleIdentifier,
                let runner = self.runner
            else {
                completion(nil)
                return
            }

            if NowPlayingClient.isSyntheticArtworkKey(fingerprint) {
                self.resolveSyntheticArtwork(
                    requesting: client,
                    bundleIdentifier: bundleIdentifier,
                    key: fingerprint,
                    completion: completion
                )
            } else {
                self.refetchArtwork(
                    fingerprint: fingerprint,
                    bundleIdentifier: bundleIdentifier,
                    completion: completion
                )
            }
        }
    }

    /// Refetches the bytes of a content fingerprint whose cache entry was
    /// evicted. The targeted read must report the same fingerprint, which
    /// pins the content: a mixed read produces a different fingerprint and
    /// is rejected by the equality check.
    private func refetchArtwork(
        fingerprint: String,
        bundleIdentifier: String,
        completion: @escaping (Data?) -> Void
    ) {
        guard let runner else {
            completion(nil)
            return
        }
        runner.run(
            arguments: ["get", "--bundle-id=\(bundleIdentifier)"],
            timeout: 8
        ) { result in
            self.queue.async {
                guard case .success(let data) = result else {
                    completion(nil)
                    return
                }
                do {
                    let clients = try NowPlayingParser.parseClientList(
                        from: data,
                        artworkCache: self.artworkCache
                    )
                    guard
                        clients.contains(where: { $0.artworkFingerprint == fingerprint }),
                        let artwork = self.artworkCache.data(for: fingerprint)
                    else {
                        completion(nil)
                        return
                    }
                    DDLogDebug(
                        "NowPlaying artwork: refetched bundle=\(bundleIdentifier) "
                            + "bytes=\(artwork.count) key=\(fingerprint.prefix(12))"
                    )
                    completion(artwork)
                } catch {
                    DDLogError(
                        "NowPlaying artwork fetch failed: \(error.localizedDescription)"
                    )
                    completion(nil)
                }
            }
        }
    }

    /// Resolves artwork for a client that reports only an artwork MIME type.
    ///
    /// The triggering snapshot carries no bytes for that client, and a
    /// targeted read taken during the MIME-only window after a track change
    /// can return a mixed read (new metadata, previous track's bytes). The
    /// service therefore never stores bytes from a read taken while the
    /// triggering snapshot had no artworkData: it first waits (bounded) for
    /// the source to report the current track's bytes, and only then falls
    /// back to a single verified targeted read.
    private func resolveSyntheticArtwork(
        requesting client: NowPlayingClient,
        bundleIdentifier: String,
        key: String,
        completion: @escaping (Data?) -> Void
    ) {
        // When the track identity changed, the previous key's entry belongs
        // to another track; drop it so it can never be served again.
        if let source = NowPlayingClient.syntheticArtworkSource(key) {
            if let stale = lastSyntheticKeyBySource[source], stale != key {
                artworkCache.remove(fingerprint: stale)
            }
            lastSyntheticKeyBySource[source] = key
        }

        waitForArtworkData(
            requesting: client,
            bundleIdentifier: bundleIdentifier,
            key: key,
            attempt: 0,
            deadline: Date().addingTimeInterval(Self.syntheticArtworkWaitBudget),
            completion: completion
        )
    }

    /// Polls fresh snapshots until the source reports the requesting track's
    /// artwork bytes, within a bounded budget. Bytes that arrive through a
    /// snapshot read are safe to serve: they were decoded for the current
    /// track identity and cached under their content fingerprint while
    /// parsing.
    private func waitForArtworkData(
        requesting client: NowPlayingClient,
        bundleIdentifier: String,
        key: String,
        attempt: Int,
        deadline: Date,
        completion: @escaping (Data?) -> Void
    ) {
        snapshot(force: true) { result in
            self.queue.async {
                if case .success(let snapshot) = result,
                   let polled = snapshot.clients.first(where: {
                       $0.sourceIdentifier == client.sourceIdentifier
                   }),
                   NowPlayingSyntheticArtworkPolicy.acceptsSnapshotArtwork(
                       requesting: client,
                       polled: polled,
                       observations: self.artworkObservationsBySource[client.sourceIdentifier] ?? []
                   ),
                   let fingerprint = polled.artworkFingerprint,
                   let artwork = self.artworkCache.data(for: fingerprint)
                {
                    self.artworkCache.store(artwork, fingerprint: key)
                    DDLogDebug(
                        "NowPlaying artwork: waited for bytes bundle=\(bundleIdentifier) "
                            + "key=\(key.prefix(12)) bytes=\(artwork.count)"
                    )
                    completion(artwork)
                    return
                }

                if attempt + 1 < Self.syntheticArtworkWaitAttempts, Date() < deadline {
                    self.queue.asyncAfter(deadline: .now() + Self.syntheticArtworkWaitInterval) {
                        self.waitForArtworkData(
                            requesting: client,
                            bundleIdentifier: bundleIdentifier,
                            key: key,
                            attempt: attempt + 1,
                            deadline: deadline,
                            completion: completion
                        )
                    }
                } else {
                    self.probeSyntheticArtwork(
                        requesting: client,
                        bundleIdentifier: bundleIdentifier,
                        key: key,
                        completion: completion
                    )
                }
            }
        }
    }

    /// Last resort for clients that never report artwork bytes (WebKit-style
    /// steady state): one targeted `get --bundle-id` read, accepted only
    /// after the synthetic artwork policy checks pass. Rejected reads are
    /// never cached.
    private func probeSyntheticArtwork(
        requesting client: NowPlayingClient,
        bundleIdentifier: String,
        key: String,
        completion: @escaping (Data?) -> Void
    ) {
        guard let runner else {
            completion(nil)
            return
        }
        runner.run(
            arguments: ["get", "--bundle-id=\(bundleIdentifier)"],
            timeout: 8
        ) { result in
            self.queue.async {
                guard case .success(let data) = result else {
                    completion(nil)
                    return
                }
                do {
                    let clients = try NowPlayingParser.parseClientList(
                        from: data,
                        artworkCache: self.artworkCache
                    )
                    let fetched = clients.first(where: {
                        $0.sourceIdentifier == client.sourceIdentifier
                    })
                    guard
                        let fetched,
                        let fingerprint = fetched.artworkFingerprint,
                        NowPlayingSyntheticArtworkPolicy.acceptsTargetedRead(
                            requesting: client,
                            fetched: fetched,
                            observations: self.artworkObservationsBySource[client.sourceIdentifier] ?? []
                        ),
                        let artwork = self.artworkCache.data(for: fingerprint)
                    else {
                        DDLogDebug(
                            "NowPlaying artwork: synthetic probe rejected "
                                + "bundle=\(bundleIdentifier) key=\(key.prefix(12))"
                        )
                        completion(nil)
                        return
                    }
                    self.artworkCache.store(artwork, fingerprint: key)
                    self.recordHealthyArtwork(fetched)
                    DDLogDebug(
                        "NowPlaying artwork: fetched bundle=\(bundleIdentifier) "
                            + "bytes=\(artwork.count) key=\(key.prefix(12))"
                    )
                    completion(artwork)
                } catch {
                    DDLogError(
                        "NowPlaying artwork fetch failed: \(error.localizedDescription)"
                    )
                    completion(nil)
                }
            }
        }
    }

    /// Reads the artwork for one bundle through a targeted `get --bundle-id`
    /// read. One-shot `clients` reads intermittently drop artworkData while
    /// keeping the track metadata; the targeted read is the reliable source
    /// for those gaps. The payload pairs the bytes with the client identity
    /// observed by the read so the app can verify the artwork belongs to the
    /// requested track before caching or showing it. Bytes previously
    /// observed under a different track identity are rejected as mixed reads.
    func targetedArtwork(bundleIdentifier: String, completion: @escaping (Data?) -> Void) {
        queue.async {
            guard let runner = self.runner else {
                completion(nil)
                return
            }
            runner.run(
                arguments: ["get", "--bundle-id=\(bundleIdentifier)"],
                timeout: 8
            ) { result in
                self.queue.async {
                    guard case .success(let data) = result else {
                        completion(nil)
                        return
                    }
                    do {
                        let clients = try NowPlayingParser.parseClientList(
                            from: data,
                            artworkCache: self.artworkCache
                        )
                        let target = bundleIdentifier.lowercased()
                        let matches = clients.filter {
                            ($0.effectiveBundleIdentifier ?? "").lowercased() == target
                                || ($0.bundleIdentifier ?? "").lowercased() == target
                        }
                        guard
                            let client = matches.max(by: {
                                Self.targetedArtworkScore($0) < Self.targetedArtworkScore($1)
                            }),
                            let fingerprint = client.artworkFingerprint,
                            let artwork = self.artworkCache.data(for: fingerprint),
                            !self.isMixedRead(
                                source: client.sourceIdentifier,
                                identity: client.trackIdentityKey,
                                fingerprint: fingerprint
                            )
                        else {
                            completion(nil)
                            return
                        }
                        self.recordHealthyArtwork(client)
                        let payload = NowPlayingTargetedArtwork(
                            client: client,
                            artworkData: artwork
                        )
                        DDLogDebug(
                            "NowPlaying artwork: targeted read bundle=\(bundleIdentifier) "
                                + "bytes=\(artwork.count) fingerprint=\(fingerprint.prefix(12))"
                        )
                        completion(try? JSONEncoder().encode(payload))
                    } catch {
                        DDLogError(
                            "NowPlaying targeted artwork read failed: \(error.localizedDescription)"
                        )
                        completion(nil)
                    }
                }
            }
        }
    }

    private static func targetedArtworkScore(_ client: NowPlayingClient) -> Int {
        var score = 0
        if client.isPlaying {
            score += 4
        }
        if client.title != nil {
            score += 2
        }
        return score
    }

    /// Records an artwork observation for mixed-read detection. Mixed reads
    /// are never recorded, so a polluted observation cannot destroy the
    /// evidence; reads without bytes (the MIME-only window) keep the previous
    /// observations.
    private func recordHealthyArtwork(_ client: NowPlayingClient) {
        guard let fingerprint = client.artworkFingerprint else {
            return
        }
        let identity = client.trackIdentityKey
        guard !isMixedRead(
            source: client.sourceIdentifier,
            identity: identity,
            fingerprint: fingerprint
        ) else {
            return
        }

        var observations = artworkObservationsBySource[client.sourceIdentifier] ?? []
        if let index = observations.firstIndex(where: { $0.trackIdentity == identity }) {
            observations[index] = NowPlayingArtworkObservation(
                trackIdentity: identity,
                fingerprint: fingerprint
            )
        } else {
            observations.append(
                NowPlayingArtworkObservation(
                    trackIdentity: identity,
                    fingerprint: fingerprint
                )
            )
        }
        if observations.count > Self.maxArtworkObservationsPerSource {
            observations.removeFirst(observations.count - Self.maxArtworkObservationsPerSource)
        }
        artworkObservationsBySource[client.sourceIdentifier] = observations
    }

    private func isMixedRead(
        source: String,
        identity: String,
        fingerprint: String
    ) -> Bool {
        NowPlayingSyntheticArtworkPolicy.isMixedRead(
            observations: artworkObservationsBySource[source] ?? [],
            trackIdentity: identity,
            fingerprint: fingerprint
        )
    }

    private static let maxArtworkObservationsPerSource = 4

    /// Bounded wait for the source to report artworkData for a MIME-only
    /// client, aligned with the app-side artwork retry budget.
    private static let syntheticArtworkWaitBudget: TimeInterval = 2.0
    private static let syntheticArtworkWaitAttempts: Int = 5
    private static let syntheticArtworkWaitInterval: TimeInterval = 0.25

    // MARK: - Targeted commands

    func sendCommand(
        _ command: Int,
        to bundleIdentifier: String,
        hold: TimeInterval,
        completion: @escaping (Result<NowPlayingCommandResult, Error>) -> Void
    ) {
        electionController.send(command: command, to: bundleIdentifier, hold: hold, completion: completion)
    }

    /// Pauses every playing MediaRemote client except the given bundle through
    /// separate transactions.
    func pauseOthers(
        exceptBundleIdentifier excludedBundleIdentifier: String?,
        completion: @escaping (NowPlayingPauseOthersResult) -> Void
    ) {
        snapshot(force: true) { result in
            switch result {
            case .success(let snapshot):
                let targets = NowPlayingPauseOthersPolicy.targets(
                    clients: snapshot.clients,
                    excludingBundleIdentifier: excludedBundleIdentifier,
                    excludedBundleIdentifiers: self.excludedBundleIdentifiersSnapshot()
                )

                if targets.isEmpty {
                    completion(NowPlayingPauseOthersResult(paused: [], failed: []))
                    return
                }
                self.electionController.pauseOthers(targets: targets, completion: completion)
            case .failure(let error):
                DDLogError("NowPlaying pauseOthers snapshot failed: \(error.localizedDescription)")
                completion(NowPlayingPauseOthersResult(paused: [], failed: []))
            }
        }
    }

    /// Stores the native bundle identifiers excluded in Controllers. The set is
    /// replaced atomically; pause-all reads it under the same lock.
    func setExcludedBundleIdentifiers(_ bundleIdentifiers: [String]) {
        let normalized = Set(
            bundleIdentifiers
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        exclusionLock.lock()
        excludedBundleIdentifiers = normalized
        exclusionLock.unlock()
        DDLogInfo(
            "NowPlaying excluded bundles=\(normalized.count) "
                + "[\(normalized.sorted().joined(separator: " | "))]"
        )
    }

    private func excludedBundleIdentifiersSnapshot() -> Set<String> {
        exclusionLock.lock()
        let value = excludedBundleIdentifiers
        exclusionLock.unlock()
        return value
    }

    /// Cancels a running transaction and clears a possible election override.
    /// Called when the last host connection goes away.
    func cancelActiveTransaction(completion: (() -> Void)? = nil) {
        electionController.cancelActiveTransaction(completion: completion)
    }

    // MARK: - Track watch

    /// Starts or extends the identity-aware track-change watch window for one
    /// bundle. The XPC service runs the adapter stream as a separate process
    /// and records the watched bundle's track identity until the deadline.
    func startTrackWatch(
        bundleIdentifier: String,
        deadlineSeconds: TimeInterval,
        completion: ((NowPlayingTrackWatchState) -> Void)? = nil
    ) {
        trackWatchController.start(
            bundleIdentifier: bundleIdentifier,
            deadlineSeconds: deadlineSeconds,
            completion: completion
        )
    }

    /// The cheap in-memory watch state for one bundle. A bundle that is not
    /// watched reads as `notStarted`.
    func trackWatchState(bundleIdentifier: String) -> NowPlayingTrackWatchState {
        trackWatchController.currentState(bundleIdentifier: bundleIdentifier)
    }

    /// Stops the watch and its stream. Called when the last host connection
    /// goes away.
    func stopTrackWatch() {
        trackWatchController.stop()
    }

    /// One targeted `get --bundle-id` read used to seed the watch baseline.
    /// The stream does not reliably emit the current state at start (an app
    /// that is not elected produces an empty payload), so the watch needs the
    /// pre-command identity from a one-shot read. Best effort: a failed read
    /// leaves the identity nil and the stream observations take over.
    private func seedTrackWatchIdentity(
        _ bundleIdentifier: String,
        completion: @escaping (NowPlayingClient?) -> Void
    ) {
        guard let runner else {
            completion(nil)
            return
        }
        runner.run(
            arguments: ["get", "--bundle-id=\(bundleIdentifier)"],
            timeout: 8
        ) { result in
            guard case .success(let data) = result,
                  let clients = try? NowPlayingParser.parseClientList(from: data)
            else {
                completion(nil)
                return
            }
            let target = bundleIdentifier.lowercased()
            let matches = clients.filter {
                ($0.effectiveBundleIdentifier ?? "").lowercased() == target
                    || ($0.bundleIdentifier ?? "").lowercased() == target
            }
            completion(matches.max {
                Self.targetedArtworkScore($0) < Self.targetedArtworkScore($1)
            })
        }
    }

    func reset(completion: @escaping (Bool) -> Void) {
        guard let runner else {
            completion(false)
            return
        }

        queue.async {
            runner.run(arguments: ["reset"], timeout: 5) { result in
                self.queue.async {
                    switch result {
                    case .success:
                        self.snapshotCache.invalidate()
                        self.lastError = nil
                        self.electionController.refreshCapabilities {
                            completion(true)
                        }
                    case .failure(let error):
                        self.lastError = error.localizedDescription
                        DDLogError("NowPlaying reset failed: \(error.localizedDescription)")
                        completion(false)
                    }
                }
            }
        }
    }
}
