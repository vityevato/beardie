//
//  NowPlayingXPCClient.swift
//  Beardie
//
//  Copyright © 2026 GPL v3 http://www.gnu.org/licenses/gpl.html
//

import Foundation

enum NowPlayingXPCError: LocalizedError {
    case proxyUnavailable
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .proxyUnavailable:
            return "The controllers XPC proxy is unavailable"
        case .invalidPayload:
            return "The controllers XPC service returned an invalid payload"
        }
    }
}

/// Thin app-side client for the read-only Now Playing methods in the XPC service.
final class NowPlayingXPCClient {

    private let connection: NSXPCConnection

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    private var proxy: BeardedSpiceControllersProtocol? {
        connection.remoteObjectProxy as? BeardedSpiceControllersProtocol
    }

    /// Sends the native bundle identifiers excluded in Controllers. The XPC
    /// service skips them in pause-all.
    func setExcludedBundleIdentifiers(_ bundleIdentifiers: [String]) {
        proxy?.setExcludedNowPlayingBundleIdentifiers(bundleIdentifiers)
    }

    func fetchSnapshot(
        force: Bool = false,
        completion: @escaping (Result<NowPlayingSnapshot, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.getNowPlayingSnapshot(withForce: force) { data in
            guard
                let data,
                let snapshot = try? JSONDecoder().decode(NowPlayingSnapshot.self, from: data)
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(snapshot))
        }
    }

    func fetchHealth(completion: @escaping (Result<NowPlayingHealth, Error>) -> Void) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.getNowPlayingHealth { data in
            guard
                !data.isEmpty,
                let health = try? JSONDecoder().decode(NowPlayingHealth.self, from: data)
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(health))
        }
    }

    /// Fetches artwork bytes for a fingerprint carried by the snapshot.
    func fetchArtwork(
        fingerprint: String,
        completion: @escaping (Result<Data, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.getNowPlayingArtwork(withFingerprint: fingerprint) { data in
            guard let data, !data.isEmpty else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(data))
        }
    }

    /// Reads the artwork for one bundle through a targeted `get --bundle-id`
    /// read. The payload pairs the bytes with the client identity observed by
    /// the read, so the caller can verify the artwork belongs to the
    /// requested track before caching or showing it.
    func fetchTargetedArtwork(
        bundleIdentifier: String,
        completion: @escaping (Result<NowPlayingTargetedArtwork, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.getNowPlayingTargetedArtwork(withBundle: bundleIdentifier) { data in
            guard let data,
                  let payload = try? JSONDecoder().decode(
                      NowPlayingTargetedArtwork.self,
                      from: data
                  )
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(payload))
        }
    }

    func reset(completion: @escaping (Bool) -> Void) {
        guard let proxy else {
            completion(false)
            return
        }
        proxy.resetNowPlaying { success in
            completion(success)
        }
    }

    /// Runs a targeted MediaRemote command transaction in the XPC service.
    func sendCommand(
        _ command: Int,
        to bundleIdentifier: String,
        hold: TimeInterval,
        completion: @escaping (Result<NowPlayingCommandResult, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.sendNowPlayingCommand(command, toBundle: bundleIdentifier, hold: hold) { data in
            guard
                let data,
                let result = try? JSONDecoder().decode(NowPlayingCommandResult.self, from: data)
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(result))
        }
    }

    /// Pauses every other playing MediaRemote client through separate XPC
    /// transactions.
    func pauseOthers(
        exceptBundleIdentifier: String?,
        completion: @escaping (Result<NowPlayingPauseOthersResult, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.pauseOtherNowPlayingClientsExceptBundle(exceptBundleIdentifier) { data in
            guard
                !data.isEmpty,
                let result = try? JSONDecoder().decode(NowPlayingPauseOthersResult.self, from: data)
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(result))
        }
    }

    /// Starts or extends the XPC track-change watch window for one bundle.
    /// The completion reports the initial watch state.
    func startTrackWatch(
        bundleIdentifier: String,
        deadlineSeconds: TimeInterval,
        completion: @escaping (Result<NowPlayingTrackWatchState, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.startNowPlayingTrackWatch(
            forBundle: bundleIdentifier,
            deadlineSeconds: deadlineSeconds
        ) { data in
            guard
                !data.isEmpty,
                let state = try? JSONDecoder().decode(NowPlayingTrackWatchState.self, from: data)
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(state))
        }
    }

    /// Reads the cheap in-memory track-watch state for one bundle.
    func fetchTrackWatchState(
        bundleIdentifier: String,
        completion: @escaping (Result<NowPlayingTrackWatchState, Error>) -> Void
    ) {
        guard let proxy else {
            completion(.failure(NowPlayingXPCError.proxyUnavailable))
            return
        }

        proxy.nowPlayingTrackWatchState(forBundle: bundleIdentifier) { data in
            guard
                !data.isEmpty,
                let state = try? JSONDecoder().decode(NowPlayingTrackWatchState.self, from: data)
            else {
                completion(.failure(NowPlayingXPCError.invalidPayload))
                return
            }
            completion(.success(state))
        }
    }
}
