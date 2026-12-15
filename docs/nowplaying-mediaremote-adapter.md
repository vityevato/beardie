# Now Playing: MediaRemote adapter inside the XPC controller (Stage 1)

- Date: 2026-11-28; artwork fetch update: 2026-12-13; command options and
  preferred intervals update: 2026-12-13.
- Stage: 1 of the `beardie-nowplaying-transition-plan`.
- Scope: vendor the MediaRemote adapter, build it as a private framework, and
  expose read-only Now Playing data through the XPC controller. Commands, the
  election controller and UI changes are out of scope.
- Result: read-only Now Playing data, including on-demand artwork bytes, flows
  from MediaRemote to the app through the XPC service. The app never links
  against MediaRemote.

## Architecture

```text
Beardie.app (Swift)
  NowPlayingCoordinator
  NowPlayingXPCClient
      │ NSXPCConnection
BeardedSpiceControllers.xpc (Swift)
  NowPlayingService
  MediaRemoteAdapterRunner
      │ Process: /usr/bin/perl
  Contents/Resources/mediaremote-adapter.pl
  Contents/Frameworks/MediaRemoteAdapter.framework
      │ dlopen inside the Perl process
  /System/Library/PrivateFrameworks/MediaRemote.framework
```

The private framework is loaded only by `/usr/bin/perl`. Neither the app nor
the XPC service has a MediaRemote link dependency. This keeps MediaRemote
access working on macOS 15.4+ where apps can no longer use the framework
directly.

## Vendored adapter

- Upstream: https://github.com/ungive/mediaremote-adapter
- Pinned commit: `9e9dcbe`.
- License: BSD 3-Clause, kept in `Vendor/MediaRemoteAdapter/LICENSE`.
- Patch log: `Vendor/MediaRemoteAdapter/PATCHES.md`.
- Vendored tree: `Vendor/MediaRemoteAdapter` (`src`, `include`, `bin`,
  `LICENSE`, `README.md`, `PATCHES.md`).

Local additions:

- `clients` command: one JSON array with every registered MediaRemote client,
  including clients without a title or a readable player path.
- `reset` command: takes the override over, clears the overridden application,
  waits for the daemon and disables the override. A plain `enabled(false)` from
  a fresh process does not clear a target left behind by a dead helper.
- `transaction` command (Stage 4): points the election override at one bundle,
  waits for the election, sends one command, holds the override and clears it.
  See `docs/nowplaying-election-watchdog.md`.
- `capabilities` command (Stage 4): JSON self-test used by the XPC health gate.
- Targeted `MRMediaRemoteSetOverriddenNowPlayingApplication` is loaded only by
  the Perl process, like the rest of MediaRemote.

Existing upstream commands and payloads are unchanged.

## Build and embedding

- `MediaRemoteAdapter` is a framework target in `Beardie.xcodeproj`.
- It compiles the vendored sources with Objective-C ARC and
  `-fvisibility=default`; its headers are private to the vendor tree.
- The framework is embedded in `BeardedSpiceControllers.xpc`
  (`Contents/Frameworks`) with code signing on copy. It is not embedded in or
  linked by `Beardie.app`.
- `mediaremote-adapter.pl` is copied to the XPC service resources.
- `MediaRemoteAdapterRunner` resolves both paths from `Bundle.main` at runtime.

## XPC API

Added to `BeardedSpiceControllersProtocol`:

| Method | Payload |
|---|---|
| `getNowPlayingSnapshotWithForce:completion:` | JSON `NowPlayingSnapshot` or nil; `force` bypasses the one-second service cache |
| `getNowPlayingHealthWithCompletion:` | JSON `NowPlayingHealth`, always returned |
| `getNowPlayingArtworkWithFingerprint:completion:` | artwork `NSData` or nil |
| `resetNowPlayingWithCompletion:` | `BOOL` success; refreshes capabilities first |
| `sendNowPlayingCommand:toBundle:hold:completion:` | JSON `NowPlayingCommandResult` or nil |
| `pauseOtherNowPlayingClientsExceptBundle:completion:` | JSON `NowPlayingPauseOthersResult` |

`NowPlayingSnapshot` contains every normalized client:

- stable `sourceIdentifier` (normalized bundle + PID);
- own bundle, parent bundle, PID, display name;
- title/artist/album, playback state, rate, duration, elapsed time;
- supported commands with enabled flags and the raw command info `options`
  dictionary;
- preferred skip intervals in seconds from
  `kMRMediaRemoteCommandInfoPreferredIntervalsKey`;
- artwork MIME type and a SHA-256 fingerprint when the adapter returns bytes.
  The snapshot never embeds the artwork bytes.

`CommandRouter` requests forced snapshots immediately before and after browser
system commands. It needs the current browser client, not the one-second cache,
to detect a MediaRemote tab switch and to verify that a targeted toggle/pause
actually changed the selected tab.

The snapshot read no longer passes `--no-artwork`. Bytes are decoded into the
XPC service's LRU artwork cache (capacity 16) while parsing; the app fetches
only the matched client's image through the artwork method, playing or paused. `clients`
can omit bytes for some WebKit clients while still reporting the artwork MIME
type; in that case the service fetches the image with
`get --bundle-id=<effective bundle>` on demand and caches it under the requested
key. This keeps snapshots small and fetches artwork for one client, not all
clients.

`MediaRemoteAdapterRunner` drains stdout and stderr concurrently while the Perl
process runs. Large base64 artwork can exceed the OS pipe buffer; reading only
after termination would deadlock the child and time out every snapshot.

Command info `options` are parsed without narrowing them to a fixed schema. The
adapter reports the dictionary verbatim, so it can contain booleans, numbers,
strings, arrays and nested dictionaries. `NowPlayingCommand` keeps that payload
(`NowPlayingCommandOptionValue`) and exposes `preferredIntervals` /
`preferredInterval` for the skip command's
`kMRMediaRemoteCommandInfoPreferredIntervalsKey`. Current clients report the key
on `SkipForward` / `SkipBackward` as an array of seconds, for example
`{"kMRMediaRemoteCommandInfoPreferredIntervalsKey": [30]}`; the parser also
accepts a bare number and a dictionary keyed by command name or identifier.
`CommandRouter` uses the interval for the page seek fallback when a targeted
skip cannot run; without a reported interval the page fallback keeps the
15-second default.

`get`/`clients` normalization rules:

- `parentApplicationBundleIdentifier` wins over the helper bundle, so Safari
  is matched as `com.apple.Safari` while its MediaRemote client is
  `com.apple.WebKit.GPU`;
- a missing `displayName` falls back to `NSRunningApplication.localizedName`
  and then to the effective bundle;
- a client without a title or metadata is still reported, with `playing=false`
  when no playback state is available;
- `elapsedTimeNow` wins over `elapsedTime` when present.

The XPC service caches snapshots for 1 second and artwork in an LRU cache
(capacity 16). Missing artwork is not an error; the app falls back to page
artwork and the browser bridge remains the source of playback state.

## Targeted commands (Stage 4)

`ElectionController` turns the `transaction` command into the only override
writer in the process. A transaction is one Perl process:

```text
setOverriddenNowPlayingApplication(bundle)
  → poll getNowPlayingClient until the effective bundle matches (timeout, fail closed)
  → sendCommand(command)
  → hold
  → setOverriddenNowPlayingApplication(NULL)
```

The XPC service serializes transactions, gates them on `capabilities`, and runs
a `reset` after a failed or killed helper. `pauseOthers` sends `kMRPause` to
every playing client except the selected one, one transaction per client. The
app-side `CommandRouter` uses targeted transactions for matched browser tabs and
native players, trying the system client before the bridge page fallback. The
automatic pause-all pauses other playing clients one transaction at a time and
also covers unmatched browser tabs through the bridge and Sonos through its
adapter. Volume stays on the existing adapter protocol because MediaRemote has
no per-application volume command.

## Health gate

`NowPlayingHealth` now includes `targetedCommandsAvailable`. It is true only
after `capabilities` reports the targeted symbols, per-client reads and
supported-command enumeration. When it is false, targeted MediaRemote commands
are unavailable; the generic native player source cannot control them.

## Feature flag

`UseSystemNowPlaying` is registered as `YES` in `BeardedSpice/Defaults.plist`.
It is enabled permanently for the universal native player source:
`NowPlayingCoordinator` fetches a snapshot and the health payload after the XPC
connection is created, `NowPlayingNativeTabs` exposes the MediaRemote clients as
players, and `CommandRouter` serves targeted commands. The flag remains
available for local debugging and can still be passed explicitly:

```sh
open -n Beardie.app --args -UseSystemNowPlaying YES
```

The browser bridge is gated separately by `UseBrowserBridge` and does not
require `UseSystemNowPlaying` for page-level commands.

## Startup reset

`NowPlayingService.start()` runs `reset` before the first read. The adapter
runner serializes processes, so the reset completes before `clients` starts.
This clears an override left behind by a previous session.

## Deployment target

`MACOSX_DEPLOYMENT_TARGET` is now `27.0` for the project and all targets. The
README requirements were updated to macOS 27. The project no longer provides
compatibility fallbacks for macOS 13–26.

## Verification

- Debug and Release builds of `Beardie` and `BeardieControllers`: succeeded.
- Signed Debug build (`Apple Development`, team from `.devconfig.xcconfig` /
  `BSC_TEAM`): succeeded; the embedded framework is signed with the app.
- `MediaRemoteAdapter` is not linked by the XPC executable
  (`otool -L` confirms no MediaRemote dependency).
- Adapter checks:
  - `test` exits 0 with the upstream test client;
  - `get` returns the selected client or `null`;
  - `clients` returns all clients;
  - `get --bundle-id=PlayerB` returns only that client;
  - `reset` exits 0.
- Two test clients simultaneously: `clients` and the app snapshot both report
  two clients with distinct PIDs and titles.
- Startup reset: the controller log shows `NowPlaying startup reset completed`
  before the first snapshot.
- Healthy XPC: app log reports `adapter=true` and the normalized sources.
- Unhealthy XPC (framework removed from the bundle): health reports
  `adapter=false` with `MediaRemoteAdapter resources are missing`; the app
  reports an invalid payload instead of crashing.
- Unit tests: `NowPlayingTests` covers JSON parsing, Safari parent-bundle
  normalization, metadata-less clients, artwork fingerprint/cache, the
  single-client artwork fallback payload, snapshot TTL, command lookup by
  reported name, command options and preferred intervals, and invalid JSON;
  `NotificationArtworkTests` covers AVIF-to-JPEG conversion;
  `CommandRouterTests` covers the transport matrix, System First page fallback,
  preferred-interval page offsets, command-time live-client validation and
  automatic pause-all. The suite currently has 116 tests.
- The shared app-side `NowPlayingArtworkStore` is used by both
  `BrowserBridgeTabAdapter` and `NowPlayingNativeTabAdapter`; native playing
  clients are prefetched during tab refresh and a selected paused client fetches
  lazily in `trackInfo()`. A missing image leaves the notification image empty.
- Artwork E2E (macOS 27.2.1): `clients` reported the Safari artwork MIME type;
  the XPC service fetched 1,003,430 bytes of `image/tiff` artwork on demand;
  the app cached the file and the track-info notification converted it to
  JPEG (`source=tiff bytes=1003430 output=jpeg bytes=83255`) with no
  `UNErrorDomain` 101.

Stage 4 additions:

- `capabilities` reports `targetedCommands=true` on macOS 27.2.1.
- Transaction E2E with two stand-in Now Playing clients: command to a
  non-elected paused client reaches only that client; the elected application
  is restored afterwards; a missing target fails closed.
- `pauseOthers` paused the one playing client through its own transaction.
- App/XPC/Perl kill recovery is documented and verified in
  `docs/nowplaying-election-watchdog.md`.

## Known limitations

- `clients` can report an artwork MIME type without the bytes for some WebKit
  clients. The XPC service then runs `get --bundle-id=<effective bundle>` once
  on demand for the matched client, playing or paused. This is still one Perl process per
  artwork fetch, cached in memory and in the app Caches directory.
- The current snapshot method spawns one Perl process per read; the 1-second
  cache keeps usage cheap, but a streaming adapter is a possible later
  optimization.
- Notification artwork is flattened to a single JPEG frame; animated covers are
  not preserved. This is intentional for `UNNotificationAttachment` support.
- Targeted commands are limited to commands MediaRemote exposes: play, pause,
  toggle, next, previous, skip and like. Volume and site-specific actions stay
  on the adapter protocols.
- The vendored `transaction` command can send a command number but not a
  payload. `SeekToPlaybackPosition` requires a playback position, so a client
  whose only seek command is `SeekToPlaybackPosition` uses the page seek
  fallback. Clients that expose `SkipForward` / `SkipBackward` (with their
  preferred intervals) are handled entirely by MediaRemote.
- MediaRemote command numbers differ between releases. The router prefers the
  identifier reported by the client (for example `LikeTrack` is 21 on macOS
  27.2.1, not the legacy 0x6A).
