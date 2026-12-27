//
//  NowPlayingCoordinator.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import CryptoKit
import Foundation

/// App-side facade for the Now Playing service in the XPC controller.
///
/// The coordinator owns the current XPC client, the last health payload and
/// the last snapshot. CommandRouter uses the synchronous helpers below; they
/// must be called off the main queue (the app's working queue is the intended
/// caller).
@objc(NowPlayingCoordinator)
final class NowPlayingCoordinator: NSObject {

    private static let shared = NowPlayingCoordinator()

    private let lock = NSLock()
    private var client: NowPlayingXPCClient?
    private var health: NowPlayingHealth?
    private var healthDate: Date?
    private var snapshot: NowPlayingSnapshot?
    private var snapshotDate: Date?

    private static let healthTTL: TimeInterval = 2
    private static let snapshotTTL: TimeInterval = 2

    /// Posted on the main queue after a fresh snapshot is stored. The
    /// Controllers registry observes it and refreshes discovery without polling.
    @objc static let didUpdateSnapshotNotification = Notification.Name(
        "NowPlayingCoordinatorDidUpdateSnapshot"
    )

    // MARK: - Lifecycle

    /// Rebinds the coordinator to a new XPC connection. Called at launch and
    /// after the app reconnects to a restarted controller service.
    @objc(startWithConnection:)
    static func start(connection: NSXPCConnection) {
        guard UserDefaults.standard.bool(forKey: "UseSystemNowPlaying") else {
            DDLogDebug("UseSystemNowPlaying is disabled")
            return
        }

        let client = NowPlayingXPCClient(connection: connection)
        shared.lock.lock()
        shared.client = client
        shared.health = nil
        shared.healthDate = nil
        shared.snapshot = nil
        shared.snapshotDate = nil
        shared.lock.unlock()

        // The controller service outlives app reconnects. Re-send the current
        // Controllers exclusions before the startup reset and snapshot.
        client.setExcludedBundleIdentifiers(
            ControllerRegistry.shared.disabledAppBundleIDs.sorted()
        )

        // A reconnect can leave a stale election override behind. The reset
        // also refreshes the adapter capabilities in the service.
        client.reset { success in
            DDLogInfo("NowPlaying reset after connection: \(success ? "OK" : "failed")")
            shared.refresh()
        }
    }

    /// Sends the current Controllers exclusions to the controller service.
    /// Called on launch/reconnect and after every checkbox change.
    @objc static func sendExcludedBundleIdentifiers() {
        guard isEnabled, let client = currentClient() else {
            return
        }
        client.setExcludedBundleIdentifiers(
            ControllerRegistry.shared.disabledAppBundleIDs.sorted()
        )
    }

    /// Writes the current sources and health to the log (debug command).
    @objc(logCurrentState)
    static func logCurrentState() {
        guard let snapshot = snapshotSync(force: true) else {
            DDLogError("NowPlaying snapshot is unavailable")
            return
        }

        DDLogInfo("NowPlaying snapshot: \(snapshot.clients.count) clients")
        for nowPlayingClient in snapshot.clients {
            DDLogDebug(
                "NowPlaying source: \(nowPlayingClient.displayName ?? "unknown") "
                    + "bundle=\(nowPlayingClient.effectiveBundleIdentifier ?? "unknown") "
                    + "pid=\(nowPlayingClient.processIdentifier ?? 0) "
                    + "playing=\(nowPlayingClient.isPlaying) "
                    + "title=\(nowPlayingClient.title ?? "none")"
            )
        }

        if let health = healthSync(force: true) {
            DDLogInfo(
                "NowPlaying health: adapter=\(health.adapterAvailable), "
                    + "targeted=\(health.targetedCommandsAvailable), "
                    + "clients=\(health.clientCount), error=\(health.lastError ?? "none")"
            )
        }
    }

    /// Debug-only helper for local E2E runs. Never called from product code.
    @objc(debugSendCommandToBundle:command:hold:)
    static func debugSendCommand(to bundleIdentifier: String, command: Int, hold: Double) -> Bool {
        guard let result = sendCommand(
            command,
            to: bundleIdentifier,
            hold: hold,
            timeout: max(6, hold + 3)
        ) else {
            return false
        }
        return result.sent && result.elected
    }

    // MARK: - Asynchronous refresh

    private func refresh() {
        guard let client = currentClient() else {
            return
        }

        client.fetchHealth { result in
            switch result {
            case .success(let health):
                self.store(health: health)
                DDLogInfo(
                    "NowPlaying health: adapter=\(health.adapterAvailable), "
                        + "targeted=\(health.targetedCommandsAvailable), "
                        + "clients=\(health.clientCount), error=\(health.lastError ?? "none")"
                )
            case .failure(let error):
                DDLogError("NowPlaying health failed: \(error.localizedDescription)")
            }

            client.fetchSnapshot(force: false) { snapshotResult in
                switch snapshotResult {
                case .success(let snapshot):
                    self.store(snapshot: snapshot)
                    DDLogInfo("NowPlaying snapshot: \(snapshot.clients.count) clients")
                case .failure(let error):
                    DDLogError("NowPlaying snapshot failed: \(error.localizedDescription)")
                }
            }
        }
    }

    // MARK: - Synchronous helpers

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: "UseSystemNowPlaying")
    }

    /// Refreshes the MediaRemote client list before player selection. Player
    /// state changes without Beardie commands, so a cached snapshot would make
    /// `isPlaying` and frontmost selection stale.
    @objc static func refreshForSelection() {
        guard isEnabled else {
            return
        }
        _ = snapshotSync(force: true, timeout: 1.0)
    }

    /// Returns the last known health, refreshing it when it is older than the
    /// short TTL. Blocks the calling queue for at most `timeout`.
    static func healthSync(force: Bool = false, timeout: TimeInterval = 2) -> NowPlayingHealth? {
        let now = Date()
        shared.lock.lock()
        let cached = shared.health
        let cachedDate = shared.healthDate
        let client = shared.client
        shared.lock.unlock()

        if !force, let cached, let cachedDate, now.timeIntervalSince(cachedDate) <= healthTTL {
            return cached
        }
        guard let client else {
            return cached
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: NowPlayingHealth?
        client.fetchHealth { healthResult in
            if case .success(let health) = healthResult {
                result = health
                shared.store(health: health)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        return result ?? cached
    }

    /// Returns a snapshot, refreshing it when it is older than the short TTL.
    static func snapshotSync(force: Bool = false, timeout: TimeInterval = 3) -> NowPlayingSnapshot? {
        let now = Date()
        shared.lock.lock()
        let cached = shared.snapshot
        let cachedDate = shared.snapshotDate
        let client = shared.client
        shared.lock.unlock()

        if !force, let cached, let cachedDate, now.timeIntervalSince(cachedDate) <= snapshotTTL {
            return cached
        }
        guard let client else {
            return cached
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: NowPlayingSnapshot?
        client.fetchSnapshot(force: force) { snapshotResult in
            if case .success(let snapshot) = snapshotResult {
                result = snapshot
                shared.store(snapshot: snapshot)
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        return result ?? cached
    }

    /// Finds the MediaRemote client that represents a native application.
    /// Prefers a playing client, then the one with the most metadata.
    static func client(
        matching bundleIdentifier: String,
        forceRefresh: Bool = false
    ) -> NowPlayingClient? {
        guard isEnabled, let snapshot = snapshotSync(force: forceRefresh) else {
            return nil
        }
        let target = bundleIdentifier.lowercased()
        let matches = snapshot.clients.filter {
            ($0.effectiveBundleIdentifier ?? "").lowercased() == target
        }
        return matches.max { left, right in
            score(left) < score(right)
        }
    }

    /// Returns a local file URL with the artwork bytes for one client.
    ///
    /// The snapshot usually carries an artwork fingerprint (and sometimes the
    /// bytes); clients that only report a MIME type use a track-scoped request
    /// key and the XPC service fetches the image on demand. A single MediaRemote
    /// read can miss the artwork (one-shot reads intermittently drop the bytes
    /// and a snapshot right after a track change can be MIME-only), so a miss
    /// is not final: the resolution retries with a bounded budget, preferring
    /// the targeted `get --bundle-id` read, and degrades to `nil` (a
    /// metadata-only notification) when the budget expires. The shared
    /// `NowPlayingArtworkStore` caches the result for both browser and native
    /// adapters. Callers must use this only for the selected/playing client, not
    /// for every client in a snapshot.
    static func artworkFileURL(
        for client: NowPlayingClient,
        timeout: TimeInterval = 8
    ) -> URL? {
        guard isEnabled else {
            return nil
        }
        guard !Thread.isMainThread else {
            DDLogError("NowPlaying artwork fetch requested on the main thread")
            return nil
        }

        let store = NowPlayingArtworkStore.shared
        let hardDeadline = Date().addingTimeInterval(max(0, timeout))

        let url = NowPlayingArtworkResolver.resolve(
            maxAttempts: artworkRetryAttempts,
            budget: artworkRetryBudget,
            retryDelay: artworkRetryDelay
        ) {
            Self.resolveArtworkAttempt(
                client,
                store: store,
                hardDeadline: hardDeadline
            )
        }

        if url == nil {
            DDLogDebug(
                "NowPlaying artwork: unresolved bundle=\(client.effectiveBundleIdentifier ?? "unknown"); "
                    + "continuing without artwork"
            )
        }
        return url
    }

    /// One bounded artwork resolution attempt: the shared store cache, then
    /// the keyed XPC fetch, then the targeted `get --bundle-id` read.
    private static func resolveArtworkAttempt(
        _ client: NowPlayingClient,
        store: NowPlayingArtworkStore,
        hardDeadline: Date
    ) -> URL? {
        if let cached = store.cachedFileURL(for: client) {
            return cached
        }
        guard currentClient() != nil else {
            return nil
        }

        // Keyed fetch first: the XPC service serves fingerprint cache hits
        // without launching a process, and resolves track-scoped keys with
        // its own bounded wait plus verified targeted read.
        if client.hasArtwork,
           let fingerprint = client.artworkRequestIdentifier,
           let url = fetchAndStoreArtwork(
               fingerprint,
               for: client,
               store: store,
               timeout: min(artworkFetchTimeout, max(0.5, hardDeadline.timeIntervalSinceNow))
           ) {
            return url
        }

        // Targeted read: the reliable source across the transient gaps that
        // drop artwork from one-shot `clients` snapshots.
        return fetchTargetedArtwork(
            for: client,
            store: store,
            timeout: min(artworkFetchTimeout, max(0.5, hardDeadline.timeIntervalSinceNow))
        )
    }

    /// Fetches the artwork bytes for a request key through the XPC service and
    /// caches them for the client.
    private static func fetchAndStoreArtwork(
        _ fingerprint: String,
        for client: NowPlayingClient,
        store: NowPlayingArtworkStore,
        timeout: TimeInterval
    ) -> URL? {
        guard let xpcClient = currentClient() else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        var data: Data?
        xpcClient.fetchArtwork(fingerprint: fingerprint) { result in
            if case .success(let artwork) = result {
                data = artwork
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success,
              let data,
              !data.isEmpty,
              let url = store.store(data: data, for: client)
        else {
            return nil
        }

        DDLogDebug(
            "NowPlaying artwork: fingerprint=\(fingerprint.prefix(12)) "
                + "mime=\(client.artworkMimeType ?? "unknown") bytes=\(data.count) source=system"
        )
        return url
    }

    /// Reads the artwork for the client's bundle through the targeted XPC read
    /// and caches it only when the read observed the same track as the caller.
    private static func fetchTargetedArtwork(
        for client: NowPlayingClient,
        store: NowPlayingArtworkStore,
        timeout: TimeInterval
    ) -> URL? {
        guard let bundleIdentifier = client.effectiveBundleIdentifier ?? client.bundleIdentifier,
              !bundleIdentifier.isEmpty,
              let xpcClient = currentClient()
        else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        var payload: NowPlayingTargetedArtwork?
        xpcClient.fetchTargetedArtwork(bundleIdentifier: bundleIdentifier) { result in
            if case .success(let read) = result {
                payload = read
            }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) == .success,
              let payload,
              !payload.artworkData.isEmpty
        else {
            return nil
        }

        // The store enforces the identity rule: the bytes are cached only
        // when the targeted read observed the same track as the caller, so a
        // read taken during a track transition can never be paired with
        // another track's metadata.
        return store.storeTargetedArtwork(payload, for: client)
    }

    /// Bounded artwork retry shape. MediaRemote one-shot reads intermittently
    /// drop artworkData (about 0.1-1.5 s after a track change, plus isolated
    /// mid-track misses), so resolution retries a few times within a short
    /// wall budget instead of giving up on the first miss.
    private static let artworkRetryAttempts = 6
    private static let artworkRetryBudget: TimeInterval = 2.0
    private static let artworkRetryDelay: TimeInterval = 0.25
    private static let artworkFetchTimeout: TimeInterval = 4.0

    /// Returns the cached local artwork file URL without starting an XPC fetch.
    /// Native adapters use this from `trackInfo()` so a notification never
    /// blocks on artwork; the playing client is prefetched during tab refresh.
    static func cachedArtworkFileURL(for client: NowPlayingClient) -> URL? {
        guard isEnabled else {
            return nil
        }
        return NowPlayingArtworkStore.shared.cachedFileURL(for: client)
    }

    /// Sends a targeted command and waits for the XPC transaction. Returns
    /// `nil` when the service is unavailable or the transaction failed.
    static func sendCommand(
        _ command: Int,
        to bundleIdentifier: String,
        hold: TimeInterval = 0.25,
        timeout: TimeInterval = 6
    ) -> NowPlayingCommandResult? {
        guard isEnabled, let client = currentClient() else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: NowPlayingCommandResult?
        client.sendCommand(command, to: bundleIdentifier, hold: hold) { commandResult in
            if case .success(let value) = commandResult {
                result = value
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        return result
    }

    /// Pauses every other playing MediaRemote client through separate
    /// transactions. Returns `nil` when the service is unavailable.
    static func pauseOthers(
        exceptBundleIdentifier: String?,
        timeout: TimeInterval = 12
    ) -> NowPlayingPauseOthersResult? {
        guard isEnabled, let client = currentClient() else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: NowPlayingPauseOthersResult?
        client.pauseOthers(exceptBundleIdentifier: exceptBundleIdentifier) { pauseResult in
            if case .success(let value) = pauseResult {
                result = value
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        return result
    }

    static var targetedCommandsAvailable: Bool {
        guard isEnabled else {
            return false
        }
        return healthSync()?.targetedCommandsAvailable ?? false
    }

    // MARK: - Track watch

    /// Starts or extends the XPC track-change watch window for one bundle.
    ///
    /// Fire and forget from the caller's perspective: the XPC service runs
    /// the adapter stream and self-terminates at the deadline. The completion
    /// reports the initial state on a background queue and is optional. Used
    /// by `TrackChangeNotifier` after a delivered next/previous command.
    static func startTrackWatch(
        bundleIdentifier: String,
        deadlineSeconds: TimeInterval,
        completion: ((NowPlayingTrackWatchState) -> Void)? = nil
    ) {
        guard isEnabled, let client = currentClient() else {
            completion?(unstartedWatch(bundleIdentifier: bundleIdentifier))
            return
        }

        client.startTrackWatch(
            bundleIdentifier: bundleIdentifier,
            deadlineSeconds: deadlineSeconds
        ) { result in
            switch result {
            case .success(let state):
                completion?(state)
            case .failure(let error):
                DDLogError(
                    "NowPlaying track-watch start failed bundle=\(bundleIdentifier): "
                        + "\(error.localizedDescription)"
                )
                completion?(unstartedWatch(bundleIdentifier: bundleIdentifier))
            }
        }
    }

    /// Reads the cheap in-memory track-watch state for one bundle. Blocks the
    /// calling queue for at most `timeout`. Must not run on the main thread.
    static func trackWatchState(
        bundleIdentifier: String,
        timeout: TimeInterval = 1
    ) -> NowPlayingTrackWatchState? {
        guard isEnabled else {
            return nil
        }
        guard !Thread.isMainThread else {
            DDLogError("NowPlaying track-watch state requested on the main thread")
            return nil
        }
        guard let client = currentClient() else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        var result: NowPlayingTrackWatchState?
        client.fetchTrackWatchState(bundleIdentifier: bundleIdentifier) { watchResult in
            if case .success(let state) = watchResult {
                result = state
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + timeout)
        return result
    }

    private static func unstartedWatch(
        bundleIdentifier: String
    ) -> NowPlayingTrackWatchState {
        NowPlayingTrackWatchState(
            state: .notStarted,
            bundleIdentifier: bundleIdentifier,
            trackIdentity: nil,
            observedAt: nil,
            deadline: nil
        )
    }

    // MARK: - Private

    private func currentClient() -> NowPlayingXPCClient? {
        lock.lock()
        defer { lock.unlock() }
        return client
    }

    private func store(health: NowPlayingHealth) {
        lock.lock()
        self.health = health
        self.healthDate = Date()
        lock.unlock()
    }

    private func store(snapshot: NowPlayingSnapshot) {
        lock.lock()
        self.snapshot = snapshot
        self.snapshotDate = Date()
        lock.unlock()

        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: Self.didUpdateSnapshotNotification,
                object: nil
            )
        }
    }

    private static func currentClient() -> NowPlayingXPCClient? {
        shared.lock.lock()
        defer { shared.lock.unlock() }
        return shared.client
    }

    private static func score(_ client: NowPlayingClient) -> Int {
        var score = 0
        if client.isPlaying {
            score += 4
        }
        if client.title != nil {
            score += 2
        }
        if !client.supportedCommands.isEmpty {
            score += 1
        }
        return score
    }
}

/// Bounded retry loop for artwork resolution.
///
/// MediaRemote one-shot reads intermittently drop artwork bytes and a
/// snapshot right after a track change can be MIME-only, so a single miss is
/// not final. The loop calls `resolveAttempt` up to `maxAttempts` times
/// within `budget` seconds of wall time and returns `nil` when both bounds
/// expire, letting the caller degrade to a metadata-only notification. It
/// never loops unboundedly and sleeps between attempts, so it must run off
/// the main thread.
enum NowPlayingArtworkResolver {

    /// Runs the bounded resolution loop and returns the first resolved file
    /// URL, or `nil` when the attempt or wall budget expires.
    static func resolve(
        maxAttempts: Int = 6,
        budget: TimeInterval = 2.0,
        retryDelay: TimeInterval = 0.25,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        resolveAttempt: () -> URL?
    ) -> URL? {
        let attempts = max(1, maxAttempts)
        let start = Date()
        var attempt = 0
        while attempt < attempts {
            attempt += 1
            if let url = resolveAttempt() {
                return url
            }
            guard attempt < attempts else {
                break
            }
            guard Date().timeIntervalSince(start) + retryDelay < budget else {
                break
            }
            sleep(retryDelay)
        }
        return nil
    }
}

/// Shared on-disk and in-memory cache for MediaRemote artwork. Browser and
/// native adapters both resolve artwork through this single store.
final class NowPlayingArtworkStore {

    static let shared = NowPlayingArtworkStore()

    private let lock = NSLock()
    private let fileManager = FileManager.default
    private var memory: [String: URL] = [:]
    private var directoryOverride: URL?
    private var directory: URL?

    init(directory: URL? = nil) {
        self.directoryOverride = directory
    }

    /// Returns an existing artwork file for the client without fetching.
    func cachedFileURL(for client: NowPlayingClient) -> URL? {
        guard let key = client.artworkRequestIdentifier else {
            return nil
        }

        lock.lock()
        let cached = memory[key]
        lock.unlock()
        if let cached, fileManager.fileExists(atPath: cached.path) {
            return cached
        }

        guard let existing = fileURL(for: key, mimeType: client.artworkMimeType),
              fileManager.fileExists(atPath: existing.path)
        else {
            return nil
        }
        lock.lock()
        memory[key] = existing
        lock.unlock()
        return existing
    }

    /// Writes artwork bytes and returns the local file URL.
    func store(data: Data, for client: NowPlayingClient) -> URL? {
        guard !data.isEmpty, let key = client.artworkRequestIdentifier else {
            return nil
        }
        guard let directory = cacheDirectory() else {
            return nil
        }
        let url = directory
            .appendingPathComponent(fileName(for: key))
            .appendingPathExtension(fileExtension(for: client.artworkMimeType))
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            DDLogError("NowPlaying artwork write failed: \(error.localizedDescription)")
            return nil
        }
        lock.lock()
        memory[key] = url
        lock.unlock()
        if NowPlayingClient.isSyntheticArtworkKey(key) {
            purgeOrphanedSyntheticFiles()
        }
        return url
    }

    /// Stores the bytes of a targeted `get --bundle-id` read for a client.
    ///
    /// The read pairs the bytes with the client identity it observed. The
    /// bytes are cached only when that identity matches the caller's client,
    /// so a read taken during a track transition can never be paired with
    /// another track's metadata. The file is stored under the caller's request
    /// key (when it carries one) and under the freshly read content
    /// fingerprint, so later lookups with a fresh snapshot client hit the
    /// cache. Returns the URL for the caller's metadata, or `nil` when the
    /// identity check fails.
    func storeTargetedArtwork(
        _ payload: NowPlayingTargetedArtwork,
        for client: NowPlayingClient
    ) -> URL? {
        guard !payload.artworkData.isEmpty,
              payload.client.trackIdentityKey == client.trackIdentityKey
        else {
            DDLogDebug(
                "NowPlaying artwork: targeted read skipped, track identity mismatch "
                    + "bundle=\(client.effectiveBundleIdentifier ?? "unknown")"
            )
            return nil
        }

        var stored: URL?
        if client.hasArtwork,
           let url = store(data: payload.artworkData, for: client) {
            stored = url
        }
        if let fingerprint = payload.client.artworkFingerprint,
           fingerprint != client.artworkRequestIdentifier,
           let url = store(data: payload.artworkData, for: payload.client) {
            stored = stored ?? url
        }
        return stored
    }

    /// The number of track-scoped files kept in the cache directory. Files of
    /// tracks that are no longer playing are never served again; keeping a
    /// small bound lets recently played tracks stay warm.
    private static let maxSyntheticFiles = 8
    private static let syntheticFileNamePrefix = "synthetic-"

    private func fileURL(for key: String, mimeType: String?) -> URL? {
        guard let directory = cacheDirectory() else {
            return nil
        }
        return directory
            .appendingPathComponent(fileName(for: key))
            .appendingPathExtension(fileExtension(for: mimeType))
    }

    private func cacheDirectory() -> URL? {
        lock.lock()
        if let directory {
            lock.unlock()
            return directory
        }
        if let directoryOverride {
            directory = directoryOverride
            lock.unlock()
            return directoryOverride
        }
        lock.unlock()

        do {
            let base = try fileManager.url(
                for: .cachesDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let directory = base
                .appendingPathComponent(BS_BUNDLE_ID)
                .appendingPathComponent("nowplaying-artwork", isDirectory: true)
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            lock.lock()
            self.directory = directory
            lock.unlock()
            return directory
        } catch {
            DDLogError("NowPlaying artwork cache unavailable: \(error.localizedDescription)")
            return nil
        }
    }

    /// The artwork request identifier can contain bundle and MIME separators.
    /// Hash it so it cannot create nested paths or collide with another key.
    /// Track-scoped (synthetic) keys produce one file per track and are
    /// prefixed so orphaned per-track files can be purged without touching
    /// the content-addressed fingerprint files.
    private func fileName(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hashed = digest.map { String(format: "%02x", $0) }.joined()
        return NowPlayingClient.isSyntheticArtworkKey(key)
            ? Self.syntheticFileNamePrefix + hashed
            : hashed
    }

    /// Removes orphaned per-track files beyond a small bound.
    ///
    /// A synthetic request key produces one file per track; once the track is
    /// gone the file is never served again (the key changes with the track).
    /// Content-addressed fingerprint files are left untouched. Best effort:
    /// enumeration and removal failures are ignored.
    private func purgeOrphanedSyntheticFiles() {
        guard let directory = cacheDirectory() else {
            return
        }
        guard let entries = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let syntheticFiles = entries.filter {
            $0.lastPathComponent.hasPrefix(Self.syntheticFileNamePrefix)
        }
        guard syntheticFiles.count > Self.maxSyntheticFiles else {
            return
        }

        let ordered = syntheticFiles.sorted {
            modificationDate($0) > modificationDate($1)
        }
        for stale in ordered.dropFirst(Self.maxSyntheticFiles) {
            do {
                try fileManager.removeItem(at: stale)
            } catch {
                DDLogDebug(
                    "NowPlaying artwork purge failed: \(error.localizedDescription)"
                )
            }
        }
    }

    private func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    private func fileExtension(for mimeType: String?) -> String {
        switch mimeType?.lowercased() {
        case "image/jpeg", "image/jpg":
            return "jpg"
        case "image/png":
            return "png"
        case "image/avif":
            return "avif"
        case "image/gif":
            return "gif"
        case "image/webp":
            return "webp"
        case "image/heic", "image/heif":
            return "heic"
        case "image/tiff":
            return "tiff"
        case "image/bmp":
            return "bmp"
        default:
            return "img"
        }
    }
}
