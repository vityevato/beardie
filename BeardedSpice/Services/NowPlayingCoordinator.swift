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
    /// bytes); clients that only report a MIME type use a stable request key
    /// and the XPC service fetches the image on demand. The shared
    /// `NowPlayingArtworkStore` caches the result for both browser and native
    /// adapters. Callers must use this only for the selected/playing client, not
    /// for every client in a snapshot.
    static func artworkFileURL(
        for client: NowPlayingClient,
        timeout: TimeInterval = 8
    ) -> URL? {
        guard isEnabled,
              client.hasArtwork,
              let fingerprint = client.artworkRequestIdentifier
        else {
            return nil
        }
        guard !Thread.isMainThread else {
            DDLogError("NowPlaying artwork fetch requested on the main thread")
            return nil
        }

        let store = NowPlayingArtworkStore.shared
        if let cached = store.cachedFileURL(for: client) {
            return cached
        }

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
            DDLogDebug(
                "NowPlaying artwork: fingerprint=\(fingerprint.prefix(12)) unavailable"
            )
            return nil
        }

        DDLogDebug(
            "NowPlaying artwork: fingerprint=\(fingerprint.prefix(12)) "
                + "mime=\(client.artworkMimeType ?? "unknown") bytes=\(data.count) source=system"
        )
        return url
    }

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
        return url
    }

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
    private func fileName(for key: String) -> String {
        let digest = SHA256.hash(data: Data(key.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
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
