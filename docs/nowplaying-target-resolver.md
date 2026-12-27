# Now Playing browser players and Raise/Hide

- Date: 2026-11-28; Stage 5 update: 2026-12-09; Stage 6 update: 2026-12-10;
  phantom-player visibility update: 2026-12-12; System First metadata update:
  2026-12-13; System First artwork update: 2026-12-13; System First commands
  and automatic pause-all update: 2026-12-13; Controller exclusions update:
  2026-12-14; bounded artwork resolution update: 2026-12-26; identity-aware
  track-change notification update: 2026-12-26.
- Stage: 3 baseline for player selection and Raise/Hide; Stage 4 adds command
  routing; Stage 5 removes the legacy native adapters; Stage 6 removes the
  legacy web strategies and extension. The System First updates make browser
  players prefer the matched macOS Now Playing metadata, artwork and commands
  while keeping the page path as fallback.
- Scope: make tabs reported by the Stage 2 browser bridge first-class players in
  the existing player selection, and use the existing **Raise/Hide Active
  Player Window** shortcut on the selected tab, whether it is playing or
  paused.

## Core rule: selection first, matching second

Stage 3 does not introduce a second player selector. The app already has one:

- `autoSelectTabWithForceFocused:` decides the current player before every
  action:
  - exactly one playing player → it;
  - otherwise the frontmost player;
  - otherwise the current `activeTab`;
  - otherwise the player selected in the menu.
- `BSActiveTab` stores that choice in `activeApp.activeTab` and performs the
  action.

`isPlaying` is a signal for **selection**. It is not a condition for Raise/Hide.
Once the mechanism has selected a browser tab, the shortcut must raise and
restore it even if it is paused. It is also not a gate for System First matching:
whenever the current tab is confidently identified with a MediaRemote client,
that client's metadata and artwork are preferred even when the tab is paused or
stopped. Page data only fills missing fields or is used when no confident,
unambiguous match exists.

`BrowserTargetResolver` is a matcher, not a selector. It associates a
`NowPlayingClient` with a bridge tab by bundle and metadata, and it never
filters clients by `isPlaying` and never overrides `activeApp.activeTab`.
Raise/Hide works from the selected `TabAdapter`. The reverse direction
(`resolveClient`) matches a bridge tab to a MediaRemote client regardless of
playback state for System First metadata, artwork and commands, and also never
selects a player. `CommandRouter` uses the cached match on the selected
`BrowserBridgeTabAdapter`; the same matching rules therefore decide both the
metadata source and the command transport.

## System First browser metadata

Page metadata remains the fallback. For a bridge tab with a confident
MediaRemote match, playing or paused, the adapter prefers the system metadata
and artwork per field:

| Field | Confident system match (any playback state) | No confident match |
|---|---|---|
| title | system title, else page `mediaTitle`, else page `title` | page `mediaTitle`, else page `title` |
| artist | system artist, else page artist | page artist |
| album | system album, else page album | page album |
| progress | system elapsed/duration when both are usable, else page position/duration | page position/duration |
| artwork | system artwork file URL when available, else page `artworkURLs.first` | page `artworkURLs.first` |
| playback and selection | bridge `playbackState` (now from an element, or the bridged page Media Session when no element) | bridge `playbackState` (same sources) |

Matching rules:

- the client's effective bundle, parent bundle or stripped helper bundle must
  match the bridge instance bundle;
- the bridge tab and the client may be in any playback state; playback state
  only contributes to the score as a tiebreaker, never as a hard filter;
- paused tabs use the bridge instance lifetime (120 seconds) instead of the
  15-second playing-data freshness gate;
- when the instance has exactly one media tab and exactly one matching client,
  the pair is accepted directly, again regardless of playback state. This is
  the Safari case: the isolated content script only reports `document.title`,
  so text scoring cannot find the system track;
- otherwise the shared title/artist/album/playback/duration/position scoring is
  applied from tab to client;
- a low score, a close score between two clients, or a close score between two
  media tabs returns `nil`, and the adapter keeps page metadata. Ambiguity
  fails closed in both directions.

`NowPlayingBrowserTabs.tabs()` reads `NowPlayingCoordinator.snapshotSync()`
(player selection already refreshes it), matches each exposed media tab
(playing or paused) and stores the client in the cached
`BrowserBridgeTabAdapter` snapshot. `title()` and `trackInfo()` merge the
fields; `isPlaying()`, `frontmost()`, Raise/Hide and command routing still use
only the bridge. Artwork bytes are fetched and cached on demand for the matched
client (memory plus the app Caches directory); playing tabs prefetch during the
refresh and a selected paused tab fetches lazily in `trackInfo()`. Artwork is
never embedded in every snapshot. A debug log line per browser player reports
`metadata=system|page|mixed` and `artwork=system|page|none`, so this class of
mismatch is visible without opening the menu.

The system artwork file and the page artwork URL both flow through the same
notification attachment path. The notification service decodes ImageIO-readable
formats and re-encodes to JPEG before creating `UNNotificationAttachment`, so
AVIF/TIFF covers are not rejected with `UNErrorDomain` 101.

The Safari page fallback is documented in
[Browser bridge protocol and extensions](nowplaying-browser-bridge.md): the
MAIN-world script publishes `navigator.mediaSession.metadata` to the isolated
content script. Page metadata is therefore still collected correctly when the
system match is unavailable.

## Stage 4 command routing

`CommandRouter` sits between the existing selection and the transports. It
receives `BSActiveTab` after `autoSelectTabWithForceFocused:` has already
chosen the player and returns `true` only when it delivered the command.
Otherwise the caller runs the adapter method.

| Selected player | toggle | next / previous | favorite | volume |
|---|---|---|---|---|
| `BrowserBridgeTabAdapter` | matched client targeted `TogglePlayPause` (or `Play`/`Pause`); page `toggle` fallback | matched client `NextTrack` / `PreviousTrack`, else the client's preferred-interval skip/seek; page `next` / `previous` fallback | matched client `LikeTrack`; there is no page favorite | none |
| `NowPlayingNativeTabAdapter` | targeted MediaRemote `TogglePlayPause` (or `Play`/`Pause`) | targeted `NextTrack` / `PreviousTrack`, else skip/seek | targeted `LikeTrack` | none / system |
| Sonos | `TabAdapter` methods | `TabAdapter` methods | `TabAdapter` methods | `BSVolumeControlProtocol` |

System First routing conditions:

- a bridge tab or native player with a confident MediaRemote match uses a
  targeted MediaRemote transaction first, **for every command and in every
  playback state** (playing, paused or stopped);
- the bridge page command is only a fallback when there is no confident match,
  the match is ambiguous, `UseSystemNowPlaying` or the XPC health gate is
  unavailable, the client reports the command as disabled/unsupported, or the
  targeted transaction fails;
- targeted MediaRemote commands require `UseSystemNowPlaying` (enabled by
  default), healthy XPC, a matching client and an enabled supported command;
- page commands require `UseBrowserBridge` (enabled by default) and a connected
  instance;
- the router never changes `activeApp.activeTab` and never asks
  `autoSelectTabWithForceFocused:` to select again;
- commands target the specific matched client's bundle. There is no
  browser-wide "last media tab" fallback, so several media tabs in one browser
  cannot make the selected tab control another tab's player;
- before a browser system command, the router reads a forced MediaRemote
  snapshot, re-resolves the selected tab through `BrowserTargetResolver`, and
  requires both the resolver result and the browser's currently exposed client
  to match the cached client. A missing or different live client skips the
  system command and logs
  `transport=system skipped reason=client-mismatch ...; trying page`;
- after a system toggle/pause/resume, the router verifies the selected tab's
  resulting playing state from another forced snapshot. A successful
  MediaRemote transaction alone is not treated as proof; an unchanged state
  triggers one page retry (`transport=page-retry`), and a failed page retry is
  returned honestly;
- MediaRemote command numbers are taken from the client's reported
  `supportedCommands` when available (for example `LikeTrack = 21` on macOS
  27.2.1, `SeekToPlaybackPosition = 24`);
- every routed command logs `transport=system` or `transport=page` at debug
  level together with the target and the fallback reason.

Next/Previous semantics for a matched client:

1. `NextTrack` / `PreviousTrack` enabled → switch tracks.
2. Otherwise, if `SkipForward` / `SkipBackward` / `SkipFifteenSeconds` /
   `GoBackFifteenSeconds` / `SeekToPlaybackPosition` is available → seek.
   `SkipForward` / `SkipBackward` use the client's own interval; the page
   fallback carries the client's preferred interval reported in
   `options.kMRMediaRemoteCommandInfoPreferredIntervalsKey`.
3. If both track switching and skip/seek are available, track switching wins.
4. If no usable system command, the page fallback runs: the Media Session
   `nexttrack` / `previoustrack` handler, then a `seekforward` /
   `seekbackward` handler with the preferred offset, then the media element
   seek (preferred offset, otherwise the existing 15 seconds).

`SeekToPlaybackPosition` is recognized as a system seek command, but the
vendored targeted transaction can only send a command number, not the playback
position payload. For a client whose only seek command is
`SeekToPlaybackPosition`, the router therefore uses the page seek fallback with
the preferred interval (or 15 seconds). Clients that expose `SkipForward` /
`SkipBackward` are handled entirely by MediaRemote.

The command UI does not change. The status menu keeps only the player list and
the existing application items; commands are triggered by hotkeys and media
keys. There is no separate seek shortcut: seek is the Next/Previous fallback.

## Identity-aware track-change notification

After next/previous is delivered, the old path showed the track notification
with a fixed 2-second delay (`CHANGE_TRACK_DELAY` in `BSActiveTab.h`). Slow
players publish the new track to MediaRemote later (observed ~15 s on
NaviBeat), and the native adapter only refreshed its cached client on tab
refresh, so the notification could show the OLD track. Covered commands now
wait for the observed identity change and refresh the selected adapter's data
before showing. The mechanism is a hybrid watch; see
[docs/nowplaying-mediaremote-adapter.md](nowplaying-mediaremote-adapter.md)
for the XPC stream watch.

Scope (decided):

- Covered: confirmed `.track` MediaRemote commands — native players and
  browser tabs with a confident system client match — plus Sonos next/previous
  delivered via the router.
- NOT covered (keep the fixed 2 s behavior): seek plans (`.skip` /
  `.seekToPlaybackPosition`), page-fallback commands, page-only (unmatched)
  browser tabs, favorite, toggle, the track-info shortcut, and Sonos SEEK
  deliveries (podcast/long-track seek settings move the position inside the
  same track, so the identity never changes). The rare Sonos retry path
  (router fails → `BSActiveTab.next` retry succeeds) keeps the old 2 s
  notification.

Flow (`TrackChangeNotifier`):

1. The router captures the baseline track identity BEFORE routing (native:
   the current client; matched bridge tab: the cached system client; Sonos:
   the bounded lightweight read before the command, ≤500 ms).
2. After successful delivery of a covered command the router applies the
   existing gates (`showNotifications() && alwaysShowNotification() &&
   !frontmost()`) and schedules the watch instead of
   `showNotificationDelayed(usingFallback: false)`. The router classifies the
   delivery internally (`.trackChange` / `.other` / `.failed`); the public
   Bool API is unchanged.
3. The notifier restarts a 2 s debounce (the `CHANGE_TRACK_DELAY` value) and
   starts or extends the XPC stream watch window (MediaRemote strategy,
   bounded at 20 s from the last schedule), or nothing for Sonos (the adapter
   is polled directly).
4. When the debounce fires, the current identity is read with the strategy's
   fresh reader (forced MediaRemote snapshot / lightweight Sonos read).
   Changed → refresh the adapter data and show the notification. Unchanged →
   wait until the deadline: MediaRemote polls the watch state (~0.5 s) and
   falls back to forced snapshots (~1 s) when the stream is dead, mismatched
   or unavailable; Sonos polls the lightweight identity read (~1 s,
   `sonosPollInterval`).
5. The first observed change wins (no stability wait — decided). The adapter
   is refreshed before showing: native takes the fresh client
   (`update(client:)`); a matched bridge tab is re-resolved through the
   existing `BrowserTargetResolver` path and updated with
   `update(systemClient:)`; Sonos `trackInfo` is live. Artwork relies on the
   existing bounded resolution inside `trackInfo`
   (`NowPlayingArtworkResolver`).
6. On the deadline → show with the current data (show-on-timeout is decided
   behavior).

Rapid successive presses: each press bumps the generation (stale debounce
items and wait loops exit silently at their next check), restarts the
debounce and extends the watch window.

Sonos via the router: when the selected tab is a `SonosTabAdapter`, the
router calls `tab.next()`/`tab.previous()` itself, preserving the call order
of the old `BSActiveTab` path (adapter command first). The adapter records
which path the command took (`lastTrackCommandSeeked`, confined to
`AppDelegate.workingQueue` like every player command path):

- Seek delivery (podcast / long-track seek settings move the position inside
  the SAME track): the identity never changes, so an identity watch would
  always run into the deadline. The router uses the old ~2 s fixed-delay
  notification (`showNotificationDelayed(usingFallback: false)`), which reads
  `trackInfo` at show time and therefore carries the NEW position. No watch.
- Track-change delivery: the notifier schedules the watch with the Sonos
  strategy as described above.
- Failure: the router returns `false` and the caller runs the adapter
  fallback path (old 2 s notification).

Notification policy for delivered Sonos track commands: always notify unless
the `BeardedSpiceAlwaysShowNotification` setting is off or the PLAYER app is
frontmost. `SonosTabAdapter.frontmost()` means the player app (not Beardie)
is the frontmost application and the tab was activated from Beardie; a
frontmost player needs no notification. The old `needNoti` /
`showNotifications()` gate is intentionally NOT part of this branch — it
suppressed delivered commands whenever the room was playing and the Sonos
controller app was present — it stays on the fallback path only. A closed
gate still returns `true` (delivered), logs the reason, and never fails
silently.

Logging: the Sonos branch logs at debug level the command (next/previous),
the delivery result, the mode (`seek` / `track-change`), the gate values
(`alwaysShow`, `playerFrontmost`, `needNoti` for reference), the chosen path
(watch / fixed-delay / none + reason) and the measured durations of the
`trackIdentity()` and `next()`/`previous()` calls in milliseconds. The
DDLogInfo "delivered" summary line carries the mode.

The Sonos baseline uses `SonosTabAdapter.trackIdentity()`: a singleTrack
request WITHOUT the artwork/image fetch (`trackInfo` fetches the image on
every call), bounded by `boundedRequestTimeout` (500 ms), returning the same
trimmed title/artist/album identity (unit separator U+1F) as
`NowPlayingClient.trackIdentityKey`; nil on timeout or error.

`SonosTabAdapter.trackInfo()` is bounded by `trackInfoTimeout` (6 s): a
stalled artwork fetch (observed 5.38 s) returns the partial track data
(image nil) instead of blocking the serial notification queue, which would
stall every pending notification. The `next()`/`previous()`/`seek()` waits
stay unbounded by decision (command semantics; the duration logs above
cover the evidence need). The Sonos identity poll inside the watch window
uses `sonosPollInterval` (1.0 s), half the MediaRemote watch poll: fewer
requests for a struggling device, +0.5 s detection latency inside the 20 s
window.

Logs follow the existing DDLog style: `CommandRouter: track-delivery
result=track-change target=... baseline=...` and
`TrackChangeNotifier: watch scheduled/change/timeout ... baseline=...
current=...`.

## Automatic pause-all

`CommandRouter.performToggle(with:)` is the single trigger for automatic
pause-all because every play/pause entry point (media key, shortcut, adapter
fallback) goes through it. It runs before the selected player's toggle, uses the
pre-action playing state, excludes the selected player, and does nothing unless
at least two players are playing.

The playing-player count combines:

- bridge tabs that report `playbackState = playing`, or that are matched to a
  MediaRemote client that reports playing; either source is enough, so a
  stale page state cannot hide a player that the system says is playing;
- native MediaRemote clients that are playing and are not browsers, helpers or
  Sonos;
- Sonos rooms that report playing.

When the count is greater than one, the router pauses every other playing
player:

| Other player | Transport |
|---|---|
| matched bridge tab / native MediaRemote client | targeted MediaRemote `Pause` (or `TogglePlayPause` when `Pause` is not exposed) |
| unmatched bridge tab | bridge `pause` in that tab (page JavaScript) |
| Sonos room | its `TabAdapter.pause()` |

The selected player remains the target of the requested play/pause toggle and
is never included in pause-all. If the selected bridge tab has no confident
match, clients of its browser bundle are conservatively excluded from targeted
pause and any other playing tab in that browser is paused through the bridge
instead. The old MediaRemote-only `pauseOthers` remains available as a debug
command, but automatic pause-all uses the extended inventory above.

## Controller exclusions (Beardie 4.0)

`ControllerRegistry` is the persistent list of native and web controllers shown
in the Controllers preferences pane. Sonos is not stored there; it remains live
from `SonosRoomsController` and `DisabledSonosRooms`.

Native identity is the effective bundle identifier (`app:<bundle>`); web
identity is the exact normalized host (`web:<host>`), for example
`youtube.com` and `music.youtube.com` are separate rows. The registry records
the localized app name or host, the bundle ID or last page title, the enabled
flag and first/last-seen timestamps. Discovery uses the same base rules as the
native player source and the bridge's `mediaTitle != nil` rule, but runs before
the exclusion filters so a disabled controller keeps its name and `lastSeen`
current.

Exclusions are applied at every source:

- `NowPlayingNativeTabs.tabs()` removes disabled native bundle IDs;
- `NowPlayingBrowserTabs.tabs()` and `CommandRouter.makeBrowserPlayers` remove
  tabs whose host is disabled;
- `AppDelegate.playerTabs` therefore composes only eligible native/web players
  plus Sonos, and the status menu and player switching inherit the same list;
- `CommandRouter.pauseOtherPlayingPlayers` does not count or pause excluded
  native clients or excluded web hosts;
- the XPC `pauseOthers` method receives the excluded native bundle IDs through
  `setExcludedNowPlayingBundleIdentifiers:` and skips them as well;
- `getNowPlayingSnapshot` stays unfiltered, because the Controllers pane must
  still see disabled applications.

When the active native app or web host becomes excluded, `AppDelegate` clears
the active tab without calling `pause`, then re-elects normally. The excluded
player keeps playing; if no eligible player remains, the active tab is `nil` and
media keys do nothing. Removing a record with the trash button (forget) only
removes the registry entry; it does not pause or change the active player.
Sonos exclusion continues to use the existing `SonosRoom.enabled` checkbox and
is not routed through the registry.

## Stage 5 and Stage 6: legacy sources removed

Stage 5 (2026-12-09) deleted `BeardedSpice/NativeApps`: `NativeAppTabsRegistry`,
`BSNativeAppTabsController`, `BSNativeAppTabAdapter` and the per-application
adapters under `NativeApps/Tabs`. Native players now come only from
`NowPlayingNativeTabs`, and `CommandRouter` has no legacy native branch.

Stage 6 (2026-12-10) deleted the legacy web-strategy runtime
(`BeardedSpice/WebApps`, `BeardedSpice/MediaStrategies`,
`BSPredicateToJS`), the legacy extension and the `BS-Extension` target.
`playerTabs` is composed of bridge tabs, generic native players and Sonos rooms.

## Bridge tabs as players

`BrowserBridgeTabAdapter` is a `TabAdapter` for one `instanceId#tabId`:

- `title` and `trackInfo` come from the System First merged metadata: system
  title/artist/album/progress/artwork when a tab is confidently matched (playing
  or paused), page values otherwise. `URL` and `key` come from the bridge tab;
- `isPlaying` comes from `playbackState`; the system match never changes it;
- `frontmost` is true when the browser process is active
  (`NSRunningApplication.isActive` for the bridge instance PID) and the
  extension reports this tab as the active tab of the **last focused browser
  window**. The check is live (`isActive`), because `tab.active` is true for the
  active tab of every window and cannot distinguish two media windows;
- `toggleTab` raises the tab on the first call and restores the previously
  active tab on the next call;
- application activation and hiding are delegated to `TabAdapter` through
  `runningSBApplication`, the same path used by native applications and Sonos.
  The bridge adapter only owns the browser-specific tab/window switching;
- `toggle`, `next`, `previous`, `favorite` and volume are routed through
  `CommandRouter`; see the table above.

`activateTab` and `deactivateTab` also implement the tab-level `TabAdapter`
contract used by `BSActiveTab.updateActiveTab` for Set Active Player Window,
player next/previous and menu selection. A successful activate marks the tab
raised; a successful restore clears it.

The shared application-activation model and the adapter contract are documented
in `docs/adapter-application-activation.md`.

`NowPlayingBrowserTabs` builds and caches adapters from
`BrowserBridgeService.activeInstances` on every `refreshTabs` call. It also
reads the current MediaRemote client list through
`NowPlayingCoordinator.snapshotSync()` and caches the matched client with each
adapter. Cached identity keeps `BSActiveTab` and the raise state stable across
menu refreshes. Tabs without media metadata are not exposed.

## Generic native players

`NowPlayingNativeTabs` exposes native applications from the MediaRemote client
snapshot as `NowPlayingNativeTabAdapter` players. The adapter implements the same
`TabAdapter` contract as the bridge and uses `runningSBApplication` for
activation and hiding. Media commands are targeted MediaRemote transactions
through `CommandRouter`.

`NowPlayingNativeTabAdapter.trackInfo()` now uses the shared
`NowPlayingArtworkStore`: the playing native clients' artwork is prefetched
during `NowPlayingNativeTabs.tabs()` (working queue, cached by fingerprint), and
a selected paused native client fetches its artwork lazily from `trackInfo()`.
A single MediaRemote read can miss the artwork (one-shot `clients` reads drop
bytes intermittently, and a snapshot right after a track change can be
MIME-only), so resolution is not one-shot: `NowPlayingCoordinator` retries
through `NowPlayingArtworkResolver` with a bounded budget (6 attempts within
about 2 s), preferring the targeted `get --bundle-id` read over waiting for a
fresh snapshot. When the budget expires the image stays empty instead of
failing the notification, and the notification is posted metadata-only.
Targeted-read bytes are cached only when the read observed the same track
identity as the requesting client, so a read taken during a track transition
can never be paired with another track's metadata. The same notification
conversion that handles browser AVIF/TIFF artwork handles native artwork. The
track-info notification path now shows the track data for a paused player that
has metadata; the default notification is reserved for a player with no track
data.

The source excludes:

- browser clients and browser helpers; browsers are handled by the bridge;
- Sonos; the Sonos adapter owns the living-room players;
- Beardie itself, system UI agents and background-only processes;
- clients without a running regular activation-policy application;
- clients that are not playing and have no track metadata: `title`,
  `artist` and `album` are all missing or whitespace-only.

A registered MediaRemote client alone does not mean the application is a
player. Some applications, such as Telegram, keep a client registered while
paused with no track and with Play/Pause/Toggle disabled; macOS Control Center
does not treat them as Now Playing either. Exposing every registered client
adds phantom players and lets player selection target an application that
cannot respond to playback commands. The visibility rule is therefore
`isPlaying || hasTrackMetadata`; a paused real player with a track (for example
Spotify or Apple Music) stays in the menu, and a playing client without
metadata stays visible. Clients hidden by the rule are dropped before the
per-bundle dedup and are removed from the adapter cache on the next refresh.

One adapter is exposed per effective bundle, even when MediaRemote reports
several clients for the same application. Applications that do not register a
MediaRemote client are intentionally not exposed; that limitation is accepted
for the transition. `UseSystemNowPlaying` is enabled by default and is required
for this source.

`AppDelegate.refreshTabs` and `setActiveTabShortcut` include the bridge adapters
next to the generic native players and Sonos rooms, so they appear in the status
menu and participate in the normal frontmost/menu selection. The old
per-application native adapters were removed in Stage 5; the legacy web
strategies were removed in Stage 6.

Before a player is selected, `AppDelegate.autoSelectTabWithForceFocused:`
refreshes every connected bridge and the MediaRemote client list. Media
Session-only players such as SoundCloud do not emit DOM media events, and native
player state changes without Beardie commands, so a cached snapshot would make
`isPlaying` and frontmost selection stale. `nextTrack`, `previousTrack` and
`favorite` keep the pre-transition `forceFocused: NO`; `playPauseToggle` keeps
`forceFocused: YES`.

`activatePlayingTab` is back to the existing path:

```text
autoSelectTabWithForceFocused:NO
  → activeApp.activeTab (bridge or generic native adapter)
  → activatePlayingTab
  → toggleTab
```

There is no separate `NowPlayingBrowserTargets.toggle` selection path anymore.

## Raise/Hide lifecycle

`toggleTab` decides between Raise and Hide with a live `isActive` query:

- the browser process must be active (`NSRunningApplication.isActive` for the
  bridge instance PID), and
- the extension must report that the player tab is the active tab of the last
  focused browser window.

If the tab is not active or the browser is not active, the shortcut raises:

1. Application-level Raise is delegated to `TabAdapter` /
   `runningSBApplication`: it records the current frontmost application and
   its focused AX window, sends the activation request, and waits for the
   `NSRunningApplication.isActive` KVO change (up to 3 seconds).
2. The extension captures the last focused Safari window and the active tab of
   the target window.
3. The extension switches to the player tab and focuses its window.
4. The tab is marked raised only when the extension ack succeeds **and** the
   browser process is active. A Raise that does not bring the browser forward is
   logged as a failure and stays unraised.

When the tab is already raised and active, the shortcut hides:

1. The extension restores the tab that was active in the target window before
   the Raise.
2. The extension focuses the previous Safari window when it differs from the
   target window.
3. The app calls `deactivateApp`, which uses `runningSBApplication` to
   re-activate the application that was frontmost before Raise and raise its
   saved focused AX window (unless the browser itself was frontmost).
4. A successful ack clears the raised flag; a failed restore keeps it for a
   retry.

The extension re-captures its window/tab context on **every** Raise. A Raise
that starts after a manual tab/window switch therefore replaces stale context
and Hide will not restore a state from an earlier Raise.

`BrowserBridgeService` resolves `ack` by `requestId`, enforces a 3-second
deadline, and delivers completions on the main queue. A socket close or failure
does not fail pending requests immediately: they stay pending until their
original deadline, and `play`/`pause` page commands are resent once to a
reconnect of the same `instanceId`. `toggle`, `next`, `previous` and `seek`
are never retried automatically; lost acks fail as `timeout` at the deadline.
Service stop fails all pending requests. Requests arriving after a timeout are
ignored.

## Gating

Raise/Hide for browser tabs depends only on `UseBrowserBridge`, because the
bridge already reports playback state. `UseSystemNowPlaying` is required for the
System First command transport, the generic native player source and targeted
pause-all. When it is off, matched browser tabs still exist, but every command
uses the bridge page fallback and automatic pause-all can only pause bridge tabs
and Sonos.

When `UseBrowserBridge` is off, no bridge browser players exist; generic native
players and Sonos remain.

## Sonos discovery

Sonos rooms are discovered over SSDP and therefore require macOS Local Network
permission. The app declares `NSLocalNetworkUsageDescription` in
`BeardedSpice/Beardie-Info.plist`; the first SSDP probe triggers the system
prompt.

RxSonosLib is configured to scan SSDP every 10 seconds. `SonosRoomsController`
adds an explicit SSDP probe on launch, on its 10-second empty-room retry, and
when the app becomes active, wakes from sleep, or the Controllers preferences
are opened.
Refresh calls are throttled to once per 2 seconds and do not recreate an active
group subscription, so activation and opening Controllers cannot pile up
subscriptions.

The controller posts `SonosRoomsChanged` only when the group list actually
changes. Re-subscribing to the RxSonosLib `BehaviorSubject` re-emits the current
value; that repeat must not reload the Controllers list, or a notification loop
can spin at millisecond intervals. Room enable/disable changes rebuild the room
adapters even when the group list is unchanged.

Local Network permission on current macOS versions is not managed by TCC, so
`tccutil reset LocalNetwork` cannot reset it. It can also get stuck after an app
rebuild or reboot: Settings may show Beardie as allowed while the process still
gets `EHOSTUNREACH`. If the Controllers list and the player menu contain no Sonos
items:

1. Check System Settings → Privacy & Security → Local Network and allow every
   Beardie entry; toggle the permission off and on.
2. When developing, run the app from one stable path. Stale entries for an old
   `/Applications/Beardie.app` and the current DerivedData build can coexist and
   make the permission unreliable.
3. If toggling does not help, log out and back in or reboot; a known workaround
   is briefly disabling and re-enabling the network interface.

## Bounded Sonos selection reads

Player selection (`refreshTabs`), automatic pause-all and pausing a previous
Sonos room during `updateActiveTab` call `SonosTabAdapter` synchronously. Those
reads still poll the Sonos HTTP endpoint on every call, but each synchronous
wait is bounded by `SonosTabAdapter.boundedRequestTimeout` (500 ms) so an
unreachable room cannot block player selection or dispatch:

- `isPlaying()` uses the live transport state when it arrives within 500 ms
  (`playing` or `transitioning` counts as playing). On timeout or error it
  returns `false` and logs a debug message; pause-all therefore does not count
  that room as playing and sends it no pause command. There is no cached
  fallback for `isPlaying()`.
- `title()` always polls the track endpoint. A successful result updates the
  cached track title. On timeout or error it falls back to the last known title,
  or to the neutral display name without a track suffix when there is no cached
  value, and logs a debug message.
- `autoSelectable()` always polls the track endpoint. A successful result is
  cached (`false` for a line-in home-theater source, `true` otherwise). On
  timeout or error it falls back to the cached value, or to `false` when no
  cached value exists, and logs a debug message.
- `switchState()` (used by toggle/pause, including pausing the previous Sonos
  room when switching away) bounds its wait to 500 ms, logs a debug message and
  returns `false` on timeout. A transport state or write that arrives after the
  deadline is ignored/cancelled, so selection returns promptly.

The 500 ms bound applies to the synchronous selection/pause waits; the
underlying Sonos URLSession request timeout remains 2 seconds in
`SonosRoomsController`. Sonos discovery, `DisabledSonosRooms`, storage and room
order are unchanged.

## Verification

- System First metadata and artwork (2026-12-13): clean Debug build of
  `Beardie`; `BeardieTests` 80/80 (59 baseline + 9 Phase 1 + 12 Phase 2). New
  Phase 2 tests cover system artwork precedence for playing and paused tabs,
  page artwork fallback, artwork request identity, the single-client artwork
  fallback parser, AVIF-to-JPEG notification conversion, native `trackInfo()`
  artwork present/missing, the shared native artwork cache path, paused tab ↔
  paused client matching, paused no-match and ambiguity fallback, and paused
  tabs within the 120-second instance lifetime. Existing resolver and
  command-routing tests pass.
- Paused System First live verification: pending the user pausing Koel/NaviBeat
  and pressing the track-info shortcut on the current build. The expected log is
  `metadata=system` and `artwork=system`, `image: exists`, and no
  `UNErrorDomain` 101.
- Safari System First artwork E2E (macOS 27.2.1): a playing Koel tab logged
  `metadata=system ... artwork=system`; the app fetched 1,003,430 bytes of
  `image/tiff` artwork and the track-info notification converted it to JPEG
  (`source=tiff bytes=1003430 output=jpeg bytes=83255`) with no
  `UNErrorDomain` 101. Paused system-first matching is covered by unit tests;
  live paused verification is pending the user shortcut on the current build.
- Sonos: with Local Network permission allowed, the app discovered
  `groups=2 rooms=2 tabs=1 [Зал | Кухня]`; opening Controllers repeatedly
  produced at most one SSDP probe per opening and no repeated group
  notifications.
- Sonos selection timeout fix (2026-12-14): clean Debug build; `BeardieTests`
  151/151 including new `SonosTabAdapterTests` for 500 ms online/timeout/error
  behavior of `title()`, `autoSelectable()`, `isPlaying()` and `switchState()`,
  plus a pause-all test proving a timed-out Sonos room is not counted and gets
  no pause command. Re-running the 4-condition / 10-command latency measurement
  (online/offline discovered Sonos x connected/disconnected Chrome, mock
  hanging AVTransport endpoint, no Sonos playback commands) reduced offline
  p95 command→CommandRouter from 11,424 ms to 1,363 ms (max 1,363 ms) and
  command→selected dispatch from 11,424 ms to 1,867 ms; online p95 is 386 ms
  (baseline 411 ms). Sonos discovery, `DisabledSonosRooms` and room order were
  not changed.
- `BeardieTests`: 62 tests pass, including:
  - `BrowserTargetResolverTests`: paused player resolves, playing/paused
    selection, bundle/helper matching, conflicting artist, ambiguous metadata,
    stale data, paused tab state;
  - `BrowserBridgeTests`: `activateTab` / `restoreTab` / `isActive` /
    `configure` encoding, hello/state/ack/diagnostic parsing;
  - `CommandRouterTests`: MediaRemote skip fallbacks (`SkipForward`/
    `SkipBackward` by name and by numeric id), reported-name command selection,
    unsupported-command fallback, plain-adapter pass-through and `pauseOthers`
    selection exclusion.
- Debug and Release builds of `Beardie` succeed.
- Stage 5 (2026-12-09): clean Debug build of `Beardie`; `BeardieTests` 62/62;
  Controllers capture without Sonos passed with the `Native` group absent;
  Sonos-enabled Controllers capture passed with the `Sonos` group present.
- Stage 6 (2026-12-10): clean Debug build of `Beardie`; `BeardieTests` 54/54
  after removing the eight legacy strategy, predicate and WebSocket tests;
  Controllers and General capture tests cover the no-Web state.
  `rg` finds the removed legacy names only in historical notes.
- Chromium 138.0.7204.49 E2E with a custom profile and the packaged
  `Beardie-NowPlaying.chrome` (`UseBrowserBridge` only):
  - bridge `state` reported one media tab and one blank tab;
  - paused media tab selected through `updateActiveTab:` (the same path as the
    menu) was raised with `BrowserBridgeTabAdapter: raise tab` and restored on
    the next invocation;
  - playing media tab was selected by `autoSelectTabWithForceFocused` and
    raised/restored the same way;
  - `chrome.tabs.query` confirmed the active tab changed to the media tab and
    back to the blank tab;
  - `BSActiveTab.displayName` returned `Chromium` for the bridge adapter.
- Stage 4 bridge E2E: Chromium toggle/next/previous reached the page; see
  `docs/nowplaying-browser-bridge.md`.
- Chromium multi-player E2E with YouTube and SoundCloud in separate windows,
  both playing:
  - bridge `state` reported two media tabs, including the Media Session-only
    SoundCloud tab;
  - focusing SoundCloud and pressing toggle paused only SoundCloud; focusing
    YouTube and pressing toggle paused only YouTube;
  - focusing SoundCloud and pressing next changed only the SoundCloud track;
  - focusing YouTube and pressing next/previous seeked only the YouTube video;
  - no browser-wide MediaRemote fallback was used while two media tabs were
    present.
- Safari Raise/Hide E2E with two windows and a different frontmost app:
  - `isActive` is queried live before Hide;
  - Raise activates Safari before the tab/window switch;
  - the extension re-captures the previous window and the target window's
    previous tab on every Raise;
  - Hide restores the target tab and the previous Safari window; the
    previous-app reset when the last Raise started in Safari is pending final
    manual verification.
- YouTube/Safari: next/previous use `SkipForward` (17) / `SkipBackward` (18)
  and seek by 15 seconds.
- System First commands and automatic pause-all (2026-12-13): clean Debug build
  of `Beardie`; `BeardieTests` 116/116. New tests cover the options payload and
  preferred intervals, bridge toggle/play/pause/next/previous/favorite through
  the matched client, page fallback on no match, ambiguous/no healthy XPC or a
  failed transaction, preferred-interval page seek offsets, several media tabs
  in one browser, paused-client play, and pause-all for matched clients,
  unmatched tabs, failed client pause and Sonos.
- Command-time browser validation (2026-12-13): six new tests cover a matched
  live client → system command, a mismatched live client → page with no system
  call, a missing live client → page, an unchanged post-toggle state → one page
  retry, an unchanged page result → `false`, and an unchanged post-pause state
  → page pause. The suite is 116 tests.
- Browser playback-state bridge (2026-12-13): `node --test
  BrowserExtensions/nowplaying/tests/playback-state.test.js` passes 11/11:
  bridged playing with no element, hidden unloaded elements, page activity, the
  app-path runtime toggle invoking the MAIN audio channel, open shadow-root
  media, shim playbackState, detached media, Web Audio buffer sources, command
  channel pause/resume with nonce rotation, invalid-nonce rejection and Web
  Audio suspend/resume. Swift tests remain 116/116.
- Live playback-state verification (2026-12-13, Koel reloaded with the rebuilt
  appex): after the visibility/activity fix, Koel tab `#6063` reported
  `playbackState = "playing"`, `position = 1.1597012906607354`,
  `duration = 200.09795918367348`; the page showed
  `navigator.mediaSession.playbackState = "playing"` and its hidden audio
  element was `paused=false`, `currentTime > 0`, `duration > 0`,
  `readyState=4`, `volume=1`.
- Live multi-tab pause-all (2026-12-13): with Koel `#6063` and YouTube `#6061`
  both playing, `pause-all playing=2 clients=0/0 tabs=1/0 sonos=0/0`; the
  other YouTube tab was page-paused and the selected Koel tab was excluded.
  The selected toggle then logged
  `transport=system skipped reason=client-mismatch selected=...#6063 ...
  current=...#6061|YouTube...|playing=false; trying page`, followed by
  `transport=page command=toggle target=...#6063 offset=default result=false`.
  Koel remained playing while YouTube paused. The playback-state fix passed;
  the page-command transport to the selected tab failed. No cleanup was
  performed.
- Live MAIN audio command channel (2026-12-13, Koel `#10862` and YouTube
  `#10860`): the earlier page-toggle failure came from a stale injected content
  script after the extension update, not from the command protocol. Relaunching
  the signed worktree app restarted the Safari extension process (appex PID
  changed) and loaded the updated content script. With both tabs playing, the
  selected toggle logged `pause-all playing=2 clients=0/0 tabs=1/0 sonos=0/0`,
  `transport=system ... no-confident-match; trying page`,
  `bridge toggle sent to tab 10862`, and
  `transport=page ... result=true`. The MAIN shim result was `command=pause`,
  `success=true`, `reason=paused`, `before.playing=true`, `after.playing=false`
  for the detached Koel audio; YouTube was paused by pause-all and Koel was
  still playing when the selected toggle ran. The immediate toggle used the
  page transport and returned MAIN `command=play`, `success=true`,
  `reason=playing`, `resumedContexts=1`; bridge `isPlaying=YES`. A further
  toggle paused through the system path with `post-check ... result=match`.
  `logState` ended
  `NowPlaying health: adapter=true, targeted=true, clients=2, error=none`.
- Live command-time validation (2026-12-13, one media tab): after rebuilding
  and re-registering the signed worktree appex, the Koel tab logged
  `client-check selected=...#13050|com.apple.Safari#82537 current=...
  result=match`, system `Play`/`Pause`, and
  `post-check command=toggle expected=true/false ... playing=true/false
  result=match`. No page retry was needed.
- Live multi-tab command-time validation (2026-12-13): both tabs were playing
  at the start (`#13050` Koel, `#13053` YouTube), but the MediaRemote browser
  client kept switching between them on each bridge refresh. A selected
  YouTube toggle logged
  `transport=system skipped reason=client-mismatch
  selected=...#13053|com.apple.Safari#82537 resolved=none
  current=com.apple.Safari#82537|Summer Connection|playing=true; trying page`,
  then `transport=page command=toggle target=...#13053 ... result=true`. The
  selected tab's state changed and health stayed `error=none`. However, the
  same sequence logged `pause-all skipped playing=1` and
  `transport=page command=pause target=...#13050 result=false`: the
  both-playing pause-all precondition was already lost by the time pause-all
  ran, and the unmatched Koel page pause failed. The full multi-tab pause-all
  check is therefore still pending a stable two-playing-tab state.
- Live Safari System First commands (2026-12-13, macOS 27.2.1, signed worktree
  Debug build): the Koel tab `b28d3abc-...#7624` was confidently matched to the
  Safari client. Logs:
  - `next` → `transport=system command=next target=com.apple.Safari
    action=NextTrack id=4 interval=none result=success`;
  - `previous` → `transport=system ... action=PreviousTrack id=5 ...`;
  - `toggle` → `transport=system command=pause ... action=Pause id=1`;
  - after `NowPlaying source: Safari ... playing=false`, `next` still used
    `transport=system ... NextTrack id=4`;
  - the next `toggle` → `transport=system ... action=Play id=0`;
  - no `transport=page` line was emitted for the matched tab in this sequence.

  The Safari client exposed `0:Play, 1:Pause, 3:Stop, 4:NextTrack,
  5:PreviousTrack, 24:SeekToPlaybackPosition` and no `LikeTrack`, so favorite
  correctly reported `reason=unsupported` with no page fallback. It also
  exposed no `SkipForward`/`SkipBackward` or preferred interval, so track
  switching won and the live preferred-interval skip path was not exercised.
  The browser multi-tab check was skipped: the bridge reported
  three media tabs, but every bridge adapter returned `isPlaying=NO` while
  MediaRemote reported one Safari client playing, so the both-playing
  precondition was not met. This stale-state case is now covered by the
  pause-all inventory (a matched system client that reports playing counts
  even when the bridge tab says paused) and by
  `testPauseAllCountsMatchedSystemClientWhenBridgeTabIsPaused` and
  `testPauseAllSkipsWhenOnlyMatchedSystemClientIsPlaying`.
- Live browser multi-tab (2026-12-13, same Safari session): bridge tabs
  `#10739` (Koel) and `#10743` (YouTube) were both playing. `#10739` was the
  matched system tab at pause-all time and `#10743` was the page tab.
  `pause-all` logged `playing=2 clients=0/0 tabs=1/0 sonos=0/0`, page-paused
  `#10743`, and then sent the selected `#10739` system `Pause` successfully.
  The bridge after pause-all reported `#10739` playing and `#10743` paused, so
  the other player was paused and the selected player was not paused by
  pause-all. MediaRemote health stayed `error=none`.
  The immediate selected toggle returned success but `logState` still reported
  Safari `playing=true`; MediaRemote switched its browser client to `#10743`
  during the sequence. A subsequent toggle, when only `#10739` was playing,
  paused it (`playing=false`). This exposed a browser multi-tab election race:
  the targeted transaction elects Safari but cannot guarantee the same playing
  tab when two tabs are active in one browser. The inventory/matcher was
  correct at pause-all time; the immediate selected system command was not
  applied to the selected tab. Command-time live-client validation and
  post-command state verification were added in response. Unit tests cover a
  mismatched live client, a missing client, an unchanged system toggle with a
  page retry, an unchanged page result and a pause retry. Live multi-tab retest
  is pending because the current Safari bridge reports one media tab.
- Live pause-all inventory fix (2026-12-13, same Safari session): the selected
  Koel tab reported `playbackState=paused`, its matched Safari client reported
  `playing=true`, and NaviBeat was also playing. The router logged
  `pause-all playing=2 clients=1/0 tabs=0/0 sonos=0/0`, paused NaviBeat with a
  targeted MediaRemote `Pause`, and did not page-pause the selected tab. This
  proves the matched system client now contributes to the pause-all inventory
  despite the stale bridge state. The selected tab's own `Pause` then failed
  because MediaRemote remained elected to NaviBeat
  (`The target application was not elected within 1000 milliseconds (elected:
  app.navibeat.NaviBeatApp)`), and the page fallback returned false; that is a
  session election limitation after a manual targeted NaviBeat play, not a
  pause-all inventory failure. The full browser multi-tab check still needs a
  second actually-playing browser tab.

- Controllers exclusions (2026-12-14): Debug build of `Beardie`; `BeardieTests`
  139/139, including registry identity/order/persistence/filter, host
  normalization (www/case/IDN/port), native/web exclusion filtering, active
  exclusion re-election without pause, XPC pause policy and the Sonos boundary.
  Controllers UI tests pass for the empty state, deterministic Apps/Web
  fixture, live discovery, filter/no-match, checkbox persistence, forget
  confirmation and repeated open; the signed Sonos capture shows `SONOS` rooms
  with checkboxes and no trash buttons. Screenshots and accessibility
  hierarchies are under `.tmp/ui-screenshots/`.
- Live Controllers discovery (2026-12-14, signed Debug): the real registry
  showed Apps (`NaviBeat`), Web Players (`koel.calm.land:8081`,
  `youtube.com`) and Sonos (`Зал`, `Кухня`) rows. Disabling `NaviBeat` updated
  the live pane, logged `setExcludedNowPlayingBundleIdentifiers: 1` and
  `NowPlaying excluded bundles=1 [app.navibeat.navibeatapp]`, and the native
  player source became empty while web/Sonos stayed. With both `NaviBeat` and
  Chrome playing, the XPC `pauseOthers` debug path paused Chrome only; the
  excluded `NaviBeat` remained playing. Both were then paused. Removing the
  `youtube.com` record and reopening Controllers re-discovered it as a new
  enabled record. Live filter typing in the signed UI runner did not enter text
  (XCUITest focus/keystroke issue); the deterministic fixture filter test
  passes. Live active-exclusion re-election was not reproduced without a test
  hook; `testDroppingExcludedActiveTabDoesNotPause` covers the no-pause path.
  Sonos was verified visually only; no Sonos playback command was sent.

## Known limitations

- Stage 4.2 (player switching with `playerNext`/`playerPrevious`) is in
  progress: `BrowserBridgeTabAdapter` now implements
  `activateTab`/`deactivateTab` and uses the common
  `TabAdapter`/`runningSBApplication` activation path. The cross-player matrix
  (browser ↔ native ↔ Sonos, browser tab A ↔ browser tab B) still needs manual
  verification.
- The per-application native adapters were removed in Stage 5 and the legacy
  web strategies in Stage 6. Browser players come from the bridge, native
  players from MediaRemote clients. Native applications that do not register
  with MediaRemote are not exposed.
- Two tabs with identical metadata are still resolved fail-closed when the
  resolver is used; Raise/Hide follows the existing selection, so the user can
  explicitly choose one in the menu.
- Browser playback state is still page-sourced. `mediasession-main.js` now
  bridges `navigator.mediaSession.playbackState` and `content.js` scans open
  shadow roots, but a page that hides its element in a closed shadow root and
  does not publish a usable Media Session playback state remains unobservable.
  A system-first playback-state fallback is not implemented yet; live evidence
  showed the matched Safari client also reported paused in that case.
- System First metadata, artwork and commands apply whenever the current
  browser tab or native player is confidently identified with a MediaRemote
  client, regardless of whether it is playing, paused or stopped. Paused
  browser tabs use the 120-second bridge instance lifetime; ambiguous or
  missing matches keep page data and page commands. Artwork is fetched only for
  the matched client and cached locally; a missing or unreadable system image
  falls back to page artwork.
- Notification covers are decoded with ImageIO and re-encoded to JPEG. This
  supports AVIF/TIFF sources without `UNErrorDomain` 101, but animated artwork
  is flattened to a single frame.
- Bridge `next`/`previous` use the matched system client first. The page
  fallback prefers the Media Session `nexttrack`/`previoustrack` handlers, then
  `seekforward`/`seekbackward` with the system client's preferred interval,
  then the media element seek (preferred interval, otherwise 15 seconds).
  There is no browser-wide MediaRemote fallback.
- `SeekToPlaybackPosition` cannot be sent with its playback position through
  the current vendored targeted transaction. When it is the client's only seek
  command, Next/Previous use the page seek with the preferred interval instead.
- Automatic pause-all excludes the selected player. If the selected bridge tab
  has no confident match, clients of its browser bundle are excluded from
  targeted pause as a conservative guard; playing tabs in that browser are
  paused through the bridge page command instead.
- Bridge favorite is available only when MediaRemote reports a `LikeTrack`
  command for the browser; there is no generic page-level favorite.
- Volume for bridge and native players stays on `BSVolumeControlProtocol`;
  MediaRemote has no per-application volume command.
- The status menu now includes bridge tabs with media metadata. This is the
  intended way to select a paused player.
- A tab that briefly disappears from a bridge `state` loses its cached adapter
  and raised flag.
- Safari release still needs Developer ID and notarization; session-scoped
  **Allow Unsigned Extensions** is only for development.
