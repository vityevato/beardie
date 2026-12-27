# Now Playing: MediaRemote adapter inside the XPC controller (Stage 1)

- Date: 2026-11-28; artwork fetch update: 2026-12-13; command options and
  preferred intervals update: 2026-12-13; track-scoped artwork resolution and
  bounded retry update: 2026-12-26; streaming track watch update: 2026-12-26.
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
| `getNowPlayingTargetedArtworkWithBundle:completion:` | JSON `NowPlayingTargetedArtwork` (client identity + bytes) or nil; targeted `get --bundle-id` read |
| `resetNowPlayingWithCompletion:` | `BOOL` success; refreshes capabilities first |
| `sendNowPlayingCommand:toBundle:hold:completion:` | JSON `NowPlayingCommandResult` or nil |
| `pauseOtherNowPlayingClientsExceptBundle:completion:` | JSON `NowPlayingPauseOthersResult` |
| `startNowPlayingTrackWatchForBundle:deadlineSeconds:completion:` | JSON `NowPlayingTrackWatchState`; starts or extends the stream watch window |
| `nowPlayingTrackWatchStateForBundle:completion:` | JSON `NowPlayingTrackWatchState`, always returned; cheap in-memory read |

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
type, and every client emits a short MIME-only window after a track change;
this keeps snapshots small and fetches artwork for one client, not all
clients.

Artwork resolution for MIME-only clients is track-scoped and verified:

- The fallback request key is `request:<source>|<sha16(title/artist/album)>|<mime>`.
  The identity hash makes the key change with the track, so a file cached for
  an earlier track can never be served under a later track's metadata. The
  identity fields mirror the vendored adapter's `isSameItemIdentity`
  (`Vendor/MediaRemoteAdapter/src/adapter/stream.m`).
- The service never stores bytes from a read taken while the triggering
  snapshot had no `artworkData`: a read during the MIME-only window after a
  track change can return a mixed read (new metadata paired with the previous
  track's bytes), and both `clients` and targeted `get --bundle-id` reads were
  observed mixing on real players. It first waits up to about 2 s (5 polls,
  0.25 s apart) for fresh `clients` reads to report the current track's bytes;
  each polled pair is checked against the evidence map before it is served.
- The evidence map records the last fingerprint observed for each track
  identity of a source (bounded to the most recent identities). A read whose
  fingerprint was observed under a different identity is a mixed read and is
  rejected everywhere it can appear: the wait loop, the last-resort probe,
  the targeted bundle read and fingerprint-key requests (a client recorded
  with a fingerprint observed under another identity is rejected before the
  cache can serve the stale bytes). Mixed observations are never recorded, so
  a polluted pair cannot destroy the evidence. Rejected reads are never
  cached.
- Only when the source never reports bytes (WebKit-style steady state) does
  the service run a single last-resort targeted read. It is accepted only
  after `NowPlayingSyntheticArtworkPolicy` checks pass: the read must observe
  the same source and track identity, carry bytes, and not be a mixed read.
  Rejected reads are never cached.
- When a new track-scoped key arrives for a source whose previous key resolved
  to different artwork, the stale key's cache entry is removed.
- The app side adds a targeted `getNowPlayingTargetedArtworkWithBundle:`
  read: one-shot `clients` reads intermittently drop `artworkData` (about
  0.1-1.5 s after a track change plus isolated mid-track misses) while a
  targeted bundle read keeps it. The payload pairs the bytes with the client
  identity observed by the read; the app caches them only when that identity
  matches the requesting client's, so a read taken during a track transition
  can never be paired with another track's metadata.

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
(capacity 16). Missing artwork is not an error: the app retries the resolution
with a bounded budget (6 attempts within about 2 s, preferring the targeted
bundle read), then falls back to page artwork or a metadata-only notification.
The browser bridge remains the source of playback state.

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

## Streaming track watch

After a delivered next/previous command the app may wait for the player to
publish the NEW track before showing the track-change notification (slow
players such as NaviBeat publish seconds later; a fixed delay would show the
OLD track). The XPC service owns the watch; see
[docs/nowplaying-target-resolver.md](nowplaying-target-resolver.md) for the
app-side flow.

- `startNowPlayingTrackWatchForBundle:deadlineSeconds:completion:` starts or
  extends a watch window for one bundle. Repeating it for the same bundle
  moves the deadline and keeps the stream; a different bundle replaces the
  watch. The service terminates the stream at the deadline and on connection
  teardown (`BSCService.removeConnection`).
- `nowPlayingTrackWatchStateForBundle:completion:` returns the cheap
  in-memory `NowPlayingTrackWatchState`: `running` / `dead` / `mismatch` /
  `notStarted`, the last observed track identity and its observation time.
- `MediaRemoteStreamRunner` runs the adapter `stream` command
  (`stream --no-diff --no-artwork --debounce=200`) as a long-lived Perl
  process and delivers stdout line by line. It is a SEPARATE process slot
  from the one-shot `MediaRemoteAdapterRunner` and never occupies its serial
  launch queue; targeted transactions run concurrently with the stream by
  design (verified 2026-12-26).
- Each stream line is the `{"type":"data","diff":false,"payload":{...}}`
  envelope; the payload uses the same keys as the `clients` snapshot and is
  decoded with `NowPlayingParser`. The identity is
  `NowPlayingClient.trackIdentityKey` (trimmed title/artist/album joined with
  U+1F).
- Bundle-match guard: the stream tracks the ELECTED now playing application,
  not an arbitrary bundle (`stream` has no `--bundle-id` filter). Only
  payloads whose effective bundle (`parentBundleIdentifier` wins) matches the
  watched bundle case-insensitively are recorded; payloads for other bundles
  set `mismatch`; an unexpected process death sets `dead`. Transient empty
  payloads (election transitions, an app that is not elected) are not
  observations.
- The stream does not reliably emit the current state at start (an app that
  is not elected produces an empty payload), so the watch seeds the baseline
  identity with one targeted `get --bundle-id` read at start.
- A missing adapter framework reports `dead` at start so the app falls back
  to polling forced snapshots.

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
  `NowPlayingArtworkResolutionTests` covers the track-scoped synthetic key
  (identity hash changes with title/artist/album, source parsing), stale
  per-track files never being served for a new track, synthetic-file naming
  and the bounded orphan purge, targeted-read identity verification on the
  store, mixed-read rejection (`NowPlayingSyntheticArtworkPolicy`), snapshot
  artwork acceptance rules and the bounded artwork retry loop
  (`NowPlayingArtworkResolver`);
  `NotificationArtworkTests` covers AVIF-to-JPEG conversion;
  `CommandRouterTests` covers the transport matrix, System First page fallback,
  preferred-interval page offsets, command-time live-client validation,
  automatic pause-all and the identity-aware track-change routing (`.track`
  deliveries schedule the watch, seek/page/failed deliveries keep the
  fixed-delay path, Sonos next/previous route through the adapter);
  `NowPlayingTrackWatchTests` covers the stream line evaluation (envelope
  unwrap, case-insensitive bundle guard, parent-bundle match, empty/invalid
  lines) and the watch state machine (seed, extend, replace, mismatch
  recovery, dead, deadline, teardown);
  `TrackChangeNotifierTests` covers the debounce, the watch-change path with
  the adapter refresh, the deadline show, the snapshot fallback on a dead or
  unavailable watch, rapid-press generation cancellation and the Sonos
  strategy. The suite currently has 217 tests.
- The shared app-side `NowPlayingArtworkStore` is used by both
  `BrowserBridgeTabAdapter` and `NowPlayingNativeTabAdapter`; native playing
  clients are prefetched during tab refresh and a selected paused client fetches
  lazily in `trackInfo()`. Resolution retries are bounded (6 attempts within
  about 2 s, preferring the targeted bundle read); when the budget expires the
  image stays empty instead of failing the notification. Track-scoped files
  are stored under `synthetic-` prefixed names and purged beyond a small
  bound; content-addressed fingerprint files are never purged.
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

Stream watch spike (2026-12-26, host, NaviBeat `app.navibeat.NaviBeatApp`):

- Schema: every stream line is
  `{"type":"data","diff":false,"payload":{...}}`; the payload uses the same
  keys as the `clients` snapshot (`bundleIdentifier`,
  `parentApplicationBundleIdentifier`, `processIdentifier`, `title`,
  `artist`, `album`, `playing`, `duration`, `elapsedTime`, `timestamp`,
  `supportedCommands`) and decodes with `NowPlayingParser`. `--no-artwork`
  omits the artwork keys.
- First emission: with an elected playing app the stream emits the current
  state at start (`bundle=app.navibeat.NaviBeatApp title=Far Away
  playing=True`); with a paused, non-elected app it emits one empty payload
  `{"type":"data","diff":false,"payload":{}}`. The watch therefore seeds the
  baseline with one targeted `get --bundle-id` read.
- Concurrency: `clients --now`, `get --bundle-id` and full `transaction`
  commands ran while the stream process was up; the stream kept emitting and
  exited 0 on SIGTERM. Empty payloads appeared during election transitions
  and are ignored as non-observations.
- `--debounce=200`: bursty changes coalesce; playback-state flips emit extra
  lines with the same identity, so only the identity (title/artist/album) is
  compared. A NextTrack published the new track within ~0.8 s in this
  session; the watch window bounds slower players.

## Known limitations

- `clients` can report an artwork MIME type without the bytes for some WebKit
  clients, and every client has a short MIME-only window after a track change.
  The XPC service waits up to about 2 s for the source to report bytes and
  only then runs one verified targeted `get --bundle-id=<effective bundle>`
  read as a last resort. This is still one Perl process per snapshot read and
  per targeted read, cached in memory and in the app Caches directory.
- Mixed-read detection for the synthetic path is best effort: it rejects bytes
  observed under a different track identity of the same source. A source that
  never reports bytes anywhere (so no observation exists) cannot be proven to
  have returned a mixed read; such a read is accepted when its identity and
  bytes are self-consistent.
- The evidence map is bounded per source (most recent identities), so a mixed
  read whose evidence was evicted cannot be detected. In practice the mixed
  pair belongs to the immediately preceding track, which is always within the
  bound.
- The current snapshot method spawns one Perl process per read; the 1-second
  cache keeps usage cheap. The track watch runs one additional long-lived
  stream process per watch window (bounded by the window deadline); it is not
  used for ordinary snapshot reads.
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
