//
//  BeardedSpiceControllersProtocol.h
//  BeardedSpiceControllers
//
//  Created by Roman Sokolov on 05.03.16.
//  Copyright (c) 2015-2016 GPL v3 http://www.gnu.org/licenses/gpl.html
//

#import <Foundation/Foundation.h>

// The protocol that this service will vend as its API. This header file will also need to be visible to the process hosting the service.
@protocol BeardedSpiceControllersProtocol

/// Shortcuts are serialized as `{action: {keyCode, carbonModifiers}}` so the
/// payload contains only property-list types.
- (void)setShortcuts:(NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *)shortcuts;

/// Temporarily disables global shortcut registration while the app records a
/// new shortcut. The XPC service registers the same Carbon hot keys as the
/// app, so it must release them during recording.
- (void)setShortcutsRegistrationEnabled:(BOOL)enabled;

- (void)setMediaKeysSupportedApps:(NSArray <NSString *>*)bundleIds;

- (void)setPhoneUnplugActionEnabled:(BOOL)enabled;

/// Returns a JSON-encoded `NowPlayingSnapshot` with every MediaRemote client.
/// The payload is nil when the adapter failed and no cached snapshot exists.
/// `force` bypasses the service's one-second snapshot cache; command routing
/// uses it to validate the browser's live MediaRemote client immediately
/// before and after a targeted command.
- (void)getNowPlayingSnapshotWithForce:(BOOL)force
                            completion:(void (^)(NSData * _Nullable snapshotJSON))completion;

/// Returns a JSON-encoded `NowPlayingHealth` payload. Always returns data.
- (void)getNowPlayingHealthWithCompletion:(void (^)(NSData * _Nonnull healthJSON))completion;

/// Returns the artwork bytes for one fingerprint decoded from the last
/// snapshot. The snapshot only contains the fingerprint, so artwork is
/// fetched and cached on demand for the playing/selected client. Returns nil
/// when the fingerprint is unknown or the artwork has been evicted.
- (void)getNowPlayingArtworkWithFingerprint:(NSString *)fingerprint
                                 completion:(void (^)(NSData * _Nullable artworkData))completion;

/// Returns a JSON-encoded `NowPlayingTargetedArtwork` for the MediaRemote
/// client of one bundle, read with a targeted `get --bundle-id` call, or nil
/// when the client is unknown or reports no artwork bytes. One-shot snapshot
/// reads intermittently drop artwork while keeping the track metadata; the
/// targeted read is the reliable source for those gaps. The payload pairs the
/// bytes with the client identity observed by the read so the caller can
/// verify the artwork belongs to the requested track.
- (void)getNowPlayingTargetedArtworkWithBundle:(NSString *)bundleIdentifier
                                   completion:(void (^)(NSData * _Nullable artworkJSON))completion;

/// Clears a stale MediaRemote election override and invalidates the cache.
- (void)resetNowPlayingWithCompletion:(void (^)(BOOL success))completion;

/// Sends a MediaRemote command to one application through a short-lived
/// election override transaction. Returns a JSON-encoded
/// `NowPlayingCommandResult`, or nil when the transaction failed.
- (void)sendNowPlayingCommand:(NSInteger)command
                    toBundle:(NSString *)bundleIdentifier
                        hold:(double)holdSeconds
                  completion:(void (^)(NSData * _Nullable resultJSON))completion;

/// Pauses every playing MediaRemote client except the given bundle, one
/// transaction per client. Returns a JSON-encoded
/// `NowPlayingPauseOthersResult`.
- (void)pauseOtherNowPlayingClientsExceptBundle:(NSString * _Nullable)bundleIdentifier
                                    completion:(void (^)(NSData * _Nonnull resultJSON))completion;

/// Replaces the native bundle identifiers excluded in the Controllers pane.
/// The controller service skips them in `pauseOtherNowPlayingClients...`.
- (void)setExcludedNowPlayingBundleIdentifiers:(NSArray<NSString *> * _Nonnull)bundleIdentifiers;

/// Starts or extends a MediaRemote stream track watch for one bundle.
///
/// The service runs the adapter `stream` command as a separate long-lived
/// process (never the one-shot runner's serial slot) and records the track
/// identity of the elected now playing application while the window is
/// open. Calling it again for the same bundle extends `deadlineSeconds`;
/// calling it for a different bundle replaces the watch. The service
/// terminates the stream at the deadline and on connection teardown. The
/// completion returns a JSON-encoded `NowPlayingTrackWatchState`.
- (void)startNowPlayingTrackWatchForBundle:(NSString *)bundleIdentifier
                           deadlineSeconds:(double)deadlineSeconds
                                completion:(void (^)(NSData * _Nonnull stateJSON))completion;

/// Returns a JSON-encoded `NowPlayingTrackWatchState` for one bundle: the
/// cheap in-memory watch state (running/dead/mismatch/notStarted, the last
/// observed track identity and its observation time). Always returns data;
/// a bundle that is not watched reads as `notStarted`.
- (void)nowPlayingTrackWatchStateForBundle:(NSString *)bundleIdentifier
                                completion:(void (^)(NSData * _Nonnull stateJSON))completion;

- (void)prepareForClosingConnectionWithCompletion:(void (^)(void))completion;

@end

/*
 To use the service from an application or other process, use NSXPCConnection to establish a connection to the service by doing something like this:

     _connectionToService = [[NSXPCConnection alloc] initWithServiceName:BS_CONTROLLER_BUNDLE_ID];
     _connectionToService.remoteObjectInterface = [NSXPCInterface interfaceWithProtocol:@protocol(StringModifing)];
     [_connectionToService resume];

Once you have a connection to the service, you can use it like this:

     [[_connectionToService remoteObjectProxy] upperCaseString:@"hello" withReply:^(NSString *aString) {
         // We have received a response. Update our text field, but do it on the main thread.
         DDLogDebug(@"Result string was: %@", aString);
     }];

 And, when you are finished with the service, clean up the connection like this:

     [_connectionToService invalidate];
*/
