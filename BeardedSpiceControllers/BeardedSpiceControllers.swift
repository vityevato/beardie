//
//  BeardedSpiceControllers.swift
//  BeardedSpiceControllers
//
//  Created by Roman Sokolov on 05.03.16.
//  Copyright © 2016  GPL v3 http://www.gnu.org/licenses/gpl.html
//

import CocoaLumberjackSwift
import Foundation

/// This object implements the protocol which we have defined. It provides the actual behavior for the service. It is 'exported' by the service to make it available to the process hosting the service over an NSXPCConnection.
@objc(BeardedSpiceControllers)
final class BeardedSpiceControllers: NSObject, BeardedSpiceControllersProtocol {

    weak var connection: NSXPCConnection?

    @objc(setShortcuts:)
    func setShortcuts(_ shortcuts: [String: [String: NSNumber]]!) {
        DDLogInfo("setShortcuts: \(shortcuts?.count ?? 0) actions")

        BSCService.shared.setShortcuts(shortcuts)
    }

    @objc(setShortcutsRegistrationEnabled:)
    func setShortcutsRegistrationEnabled(_ enabled: Bool) {
        DDLogInfo("setShortcutsRegistrationEnabled: \(enabled ? "YES" : "NO")")

        BSCService.shared.setShortcutsRegistrationEnabled(enabled)
    }

    @objc(setMediaKeysSupportedApps:)
    func setMediaKeysSupportedApps(_ bundleIds: [String]!) {
        DDLogInfo("setMediaKeysSupportedApps")

        BSCService.shared.setMediaKeysSupportedApps(bundleIds)
    }

    @objc(setPhoneUnplugActionEnabled:)
    func setPhoneUnplugActionEnabled(_ enabled: Bool) {
        DDLogInfo("setPhoneUnplugActionEnabled")

        BSCService.shared.setPhoneUnplugActionEnabled(enabled)
    }

    @objc(getNowPlayingSnapshotWithForce:completion:)
    func getNowPlayingSnapshot(withForce force: Bool, completion: @escaping (Data?) -> Void) {
        BSCService.shared.nowPlayingService.snapshot(force: force) { result in
            switch result {
            case .success(let snapshot):
                completion(try? JSONEncoder().encode(snapshot))
            case .failure(let error):
                DDLogError("NowPlaying snapshot failed: \(error.localizedDescription)")
                completion(nil)
            }
        }
    }

    @objc(getNowPlayingHealthWithCompletion:)
    func getNowPlayingHealth(completion: @escaping (Data) -> Void) {
        BSCService.shared.nowPlayingService.health { health in
            completion((try? JSONEncoder().encode(health)) ?? Data())
        }
    }

    @objc(getNowPlayingArtworkWithFingerprint:completion:)
    func getNowPlayingArtwork(
        withFingerprint fingerprint: String,
        completion: @escaping (Data?) -> Void
    ) {
        BSCService.shared.nowPlayingService.artwork(fingerprint: fingerprint, completion: completion)
    }

    @objc(getNowPlayingTargetedArtworkWithBundle:completion:)
    func getNowPlayingTargetedArtwork(
        withBundle bundleIdentifier: String,
        completion: @escaping (Data?) -> Void
    ) {
        BSCService.shared.nowPlayingService.targetedArtwork(
            bundleIdentifier: bundleIdentifier,
            completion: completion
        )
    }

    @objc(resetNowPlayingWithCompletion:)
    func resetNowPlaying(completion: @escaping (Bool) -> Void) {
        BSCService.shared.nowPlayingService.reset { success in
            completion(success)
        }
    }

    @objc(sendNowPlayingCommand:toBundle:hold:completion:)
    func sendNowPlayingCommand(
        _ command: Int,
        toBundle bundleIdentifier: String,
        hold holdSeconds: Double,
        completion: @escaping (Data?) -> Void
    ) {
        DDLogInfo(
            "NowPlaying targeted command \(command) to \(bundleIdentifier), hold=\(holdSeconds)s"
        )
        BSCService.shared.nowPlayingService.sendCommand(
            command,
            to: bundleIdentifier,
            hold: holdSeconds
        ) { result in
            switch result {
            case .success(let commandResult):
                completion(try? JSONEncoder().encode(commandResult))
            case .failure(let error):
                DDLogError(
                    "NowPlaying targeted command \(command) to \(bundleIdentifier) failed: "
                        + "\(error.localizedDescription)"
                )
                completion(nil)
            }
        }
    }

    @objc(pauseOtherNowPlayingClientsExceptBundle:completion:)
    func pauseOtherNowPlayingClientsExceptBundle(
        _ bundleIdentifier: String?,
        completion: ((Data) -> Void)?
    ) {
        BSCService.shared.nowPlayingService.pauseOthers(exceptBundleIdentifier: bundleIdentifier) { result in
            DDLogInfo(
                "NowPlaying pauseOthers paused=\(result.paused.count) failed=\(result.failed.count)"
            )
            completion?((try? JSONEncoder().encode(result)) ?? Data())
        }
    }

    @objc(setExcludedNowPlayingBundleIdentifiers:)
    func setExcludedNowPlayingBundleIdentifiers(_ bundleIdentifiers: [String]) {
        DDLogInfo(
            "setExcludedNowPlayingBundleIdentifiers: \(bundleIdentifiers.count)"
        )
        BSCService.shared.nowPlayingService.setExcludedBundleIdentifiers(
            bundleIdentifiers
        )
    }

    @objc(startNowPlayingTrackWatchForBundle:deadlineSeconds:completion:)
    func startNowPlayingTrackWatch(
        forBundle bundleIdentifier: String,
        deadlineSeconds: Double,
        completion: @escaping (Data) -> Void
    ) {
        DDLogInfo(
            "startNowPlayingTrackWatch bundle=\(bundleIdentifier) "
                + "deadline=\(deadlineSeconds)s"
        )
        BSCService.shared.nowPlayingService.startTrackWatch(
            bundleIdentifier: bundleIdentifier,
            deadlineSeconds: deadlineSeconds
        ) { state in
            completion((try? JSONEncoder().encode(state)) ?? Data())
        }
    }

    @objc(nowPlayingTrackWatchStateForBundle:completion:)
    func nowPlayingTrackWatchState(
        forBundle bundleIdentifier: String,
        completion: @escaping (Data) -> Void
    ) {
        let state = BSCService.shared.nowPlayingService.trackWatchState(
            bundleIdentifier: bundleIdentifier
        )
        completion((try? JSONEncoder().encode(state)) ?? Data())
    }

    @objc(prepareForClosingConnectionWithCompletion:)
    func prepareForClosingConnection(completion: @escaping () -> Void) {

        BSCService.shared.removeConnection(connection)

        completion()
    }
}
