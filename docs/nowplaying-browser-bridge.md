# Now Playing browser bridge (Stage 2)

- Date: 2026-11-28.
- Stage: 2 of the `beardie-nowplaying-transition-plan`; Stage 6 update:
  2026-12-10; System First metadata update: 2026-12-13; System First artwork
  update: 2026-12-13; System First commands and preferred-interval page seek
  update: 2026-12-13; web controller discovery update: 2026-12-14;
  bridge retry update: 2026-12-14; track-scoped system artwork update:
  2026-12-26.
- Scope: add a separate `BrowserBridgeService` and new Chrome MV3 / Safari Web
  Extension sources. Stage 6 removed the legacy web-strategy bridge and
  extensions.
- Result: Chrome MV3 connects through native messaging and a loopback
  WebSocket, and publishes tab/media state. The Safari Web Extension target is
  built, embedded and registered; Safari end-to-end is blocked by Safari's
  signing requirements (see below).
- Update 2026-11-29: the legacy web-strategy bridge is disabled as a player
  source; `UseBrowserBridge` is enabled by default and the browser bridge is
  the only browser player source.
- Update 2026-12-10: the legacy web-strategy runtime and extension were removed
  together with the `BS-Extension` target.

## Architecture

```text
Google Chrome / Chromium (MV3 extension)
  MAIN-world script: Media Session action handlers + metadata publisher
  content script: DOM media state, prefers MAIN-world Media Session metadata
  service worker: native messaging discovery + WebSocket client
      │ chrome.runtime.sendNativeMessage("bridge")
beardie-nm-connector
      │ reads app-group defaults: port, token, protocol version
      │ returns browser bundle, PID, endpoint
      │ ws://127.0.0.1:<port>/nowplaying?token=<token>
Beardie.app
  BrowserBridgeService
      │ PSWebSocketServer (loopback only)
      │ hello / state / ack
  app group defaults

Safari Web Extension
  MAIN-world script registered by the background: same metadata publisher
  event page: same shared JavaScript core
      │ browser.runtime.sendNativeMessage("com.calm-apps.mac.beardie")
  NowPlayingSafari.appex (SFSafariWebExtensionHandler)
      │ returns port/token/Safari PID
      └─ same WebSocket bridge
```

The browser bridge has its own loopback WebSocket server. The legacy
`BSStrategyWebSocketServer` and its extension were removed in Stage 6.
`com.calm-apps.mac.beardie` in the diagram is the **native messaging host
name** spoken by the Chrome extension, and
`BS_B_NATIVE_MESSAGING_CONNECTOR_BUNDLE_ID`
(`com.calm_apps.mac.beardie.nm.connector`) is the matching native host bundle
identifier. Both are kept unchanged for compatibility with the Chrome Web
Store extension already in review. They are protocol/host identifiers, not app
bundle identifiers, and do not follow `BS_ORG_ID` (`land.calm.mac` in 4.0).

## App-side service

`BeardedSpice/Services/BrowserBridgeService.swift`:

- listens on `127.0.0.1` only, on a free port;
- generates a random 32-byte token per launch;
- publishes `BrowserBridgePort`, `BrowserBridgeToken` and
  `BrowserBridgeProtocolVersion` in the shared app-group defaults;
- validates the token and `/nowplaying` path before accepting a WebSocket;
- tracks instances by `instanceId`, closes the previous connection when a new
  one arrives, and removes the instance on disconnect;
- handles `hello`, `state`, `ack` and `diagnostic`;
- keeps pending requests until their original 3-second deadline when a socket
  closes or fails, and retries idempotent `play`/`pause` page commands once on
  a reconnect of the same `instanceId` (see
  [Pending request retry](#pending-request-retry));
- exposes `activeInstances`, the Stage 3 `activateTab` / `restoreTab`
  request/ack API and the live `isActive` query;
- sends `configure` with the debug flag after `helloAck`; diagnostics are only
  sent when that flag is true;
- exposes active bridge tabs as `BrowserBridgeTabAdapter` players through
  `NowPlayingBrowserTabs`; see the Stage 3 section below;
- clears the published endpoint on stop and on app termination;
- runs when `UseBrowserBridge` is enabled (default `YES` in
  `BeardedSpice/Defaults.plist`; the flag remains for local debugging).

The bridge is the only browser player source. For local debugging the flag can
still be passed explicitly:

```sh
open -n Beardie.app --args -UseBrowserBridge YES
```

## Stage 3 players

`NowPlayingBrowserTabs` converts every bridge tab with media metadata into a
`BrowserBridgeTabAdapter`, and `AppDelegate.refreshTabs` /
`setActiveTabShortcut` include those adapters next to the generic native
players and Sonos rooms. The existing `autoSelectTabWithForceFocused` /
`BSActiveTab` selection therefore chooses bridge tabs like any other player.
The old per-application native adapters were removed in Stage 5 and the legacy
web strategies in Stage 6.

The adapter implements `toggleTab` around a live `isActive` query. Hide runs
only when the browser process is active and the player tab is the active tab of
the last focused browser window; otherwise the shortcut raises the player again.
Application activation and hiding are delegated to `TabAdapter` /
`runningSBApplication`, the same path used by native applications and Sonos:
Raise holds the current frontmost application and its focused window, waits for
the `NSRunningApplication.isActive` KVO change (up to 3 seconds), and only then
switches the tab/window. Hide restores the target tab,
focuses the previous Safari window when it differs, and returns to the held
application and focused window. The extension re-captures the previous window
and the target window's previous tab on every Raise, so a Raise that started in
the browser replaces stale context. Playing or paused state is not a condition
for Raise/Hide; it only contributes to selection through `isPlaying`. The full
flow, paused behaviour and selection/matching split are described in
`docs/nowplaying-target-resolver.md`.

The shared application-activation model and the adapter contract are documented
in `docs/adapter-application-activation.md`.

The service installs the native messaging manifest for
`BS_CHROME_NOWPLAYING_EXTENSION_ID`; Safari uses the app extension instead of a
Chrome native messaging manifest.

## Web player discovery and the Controllers registry

`ControllerRegistry` discovers web players from
`BrowserBridgeService.activeInstances` on every `state` message, when the
Controllers pane opens and when `AppDelegate.refreshTabs` runs. Only tabs with
`mediaTitle != nil` create records, matching the player-source rule.

- Identity is the exact host from `tab.url`: lower-case, no leading `www.`,
  Unicode IDN and a non-standard port when present. Browsers are not part of the
  identity, so the same site in Chrome and Safari is one row.
- The row name is the host. The subtitle is the last observed page `title`;
  when the latest observation has no title the row uses `Web player`.
- Tabs without a URL/host are not registered and log a debug line.
- A tab that is not currently playing still creates or updates its controller;
  the enabled/disabled flag is independent of playback.
- Excluding a host in Controllers removes all tabs of that host from player
  selection, the status menu, pause-all and player switching. The registry does
  not stop the page and does not send a browser command when the exclusion is
  applied.
- The browser bridge protocol and extension JavaScript are unchanged. Discovery
  is app-side; disabled hosts are filtered by `NowPlayingBrowserTabs` and
  `CommandRouter`.

## WebSocket protocol

Client to server:

- `{"type":"hello","protocolVersion":1,"instanceId":"...","browser":"...",
  "bundleId":"...","processIdentifier":123}`
- `{"type":"state","instanceId":"...","tabs":[...]}` with per-tab title, URL,
  media metadata, playback state, position, duration and artwork URLs;
- `{"type":"ack","requestId":"...","success":true}`;
- `{"type":"diagnostic","event":"activate","message":"..."}` — debug only,
  sent after `configure` enables diagnostics.

Server to client:

- `helloAck`;
- `configure` with a `debug` flag; diagnostics are off by default;
- `getState` with a request id;
- `isActive` with tab/window ids; the ack result is true only when this tab is
  the active tab of the last focused browser window;
- `activateTab` / `restoreTab` with tab/window ids (used by the Stage 3
  Raise/Hide flow; see `docs/nowplaying-target-resolver.md`);
- `command` for play/pause/toggle/seek/next/previous in the content script.
  The background sends it to the frame that reported the effective media, so
  an empty iframe cannot answer `no-media-element` before the playing frame.
  `next`/`previous` go through a MAIN-world Media Session shim
  (`shared/mediasession-main.js`) that wraps the page's
  `navigator.mediaSession.setActionHandler`; the isolated content script and the
  shim exchange DOM CustomEvents. `play`/`pause`/`toggle` first use the
  MAIN-world audio command channel so detached media elements and Web Audio
  sources are controlled too (see
  [MAIN-world audio command channel](#main-world-audio-command-channel)). The
  same shim publishes Media Session metadata to the isolated world through
  `window.postMessage` (see
  [Page metadata and the Safari MAIN-world bridge](#page-metadata-and-the-safari-main-world-bridge)).
  `command` may carry `offset`, the system client's preferred skip interval in
  seconds. If the page has no `nexttrack`/`previoustrack` handler, the content
  script tries the `seekforward`/`seekbackward` handler with that offset, then
  seeks the audio/video element (offset, otherwise the existing 15 seconds).
  The page command is a fallback only: the app targets the matched MediaRemote
  client first and never uses a browser-wide MediaRemote fallback.

Timestamps in tab state are JavaScript epoch milliseconds; the Swift decoder
uses `.millisecondsSince1970`.

## Pending request retry

A page command sent just before the extension socket closes can be lost while
the extension reconnects. The app keeps pending requests until their original
3-second deadline instead of failing them as soon as the WebSocket closes or
reports an error:

- on `didClose` / `didFailWithError`, pending requests for that socket are
  marked orphaned and stay pending until the original deadline;
- on `hello` for the same `instanceId`, if the pending request has not expired
  and is retry-safe, the app resends the exact original payload once to the new
  socket and sets `retried = true`; the request is then resolved by the normal
  `ack` path;
- `play` and `pause` are the only retry-safe page commands because applying
  them twice is idempotent. `toggle`, `next`, `previous`, `seek` and the
  tab/state requests (`activateTab`, `restoreTab`, `isActive`) are never
  resent automatically; if their ack is lost, they fail as `timeout` at the
  deadline and the user can issue the action again;
- a request is retried at most once per reconnect, and a later reconnect of
  the same instance does not resend it again;
- expiry fails the request as `timeout`; stopping the service fails all
  pending requests. No pending request survives its deadline.

The retry is app-side only. The extension JavaScript, message types, payload
fields and wire protocol are unchanged; the extension receives the same
`command` message with the same `requestId` and answers with the normal `ack`.
Debug logs report `orphaned` and `retrying request ... on reconnect` lines.

A tab can be exposed through `navigator.mediaSession.metadata` even when the
page has no audio/video element. This covers players such as SoundCloud that
use the Media Session API without a DOM media element; commands for such a tab
go through the Media Session shim (`toggle` maps to `play`/`pause` based on
`playbackState`).

State is event-driven. A content script publishes `mediaState` once when it
loads, then on media and visibility events (`play`, `pause`, `ended`,
`loadedmetadata`, `durationchange`, `seeked`, `ratechange`, `volumechange`);
there is no periodic page-state polling. The background also publishes on tab
and window changes and on an explicit `getState`. The app refreshes the bridge
before every player selection and when the status menu opens, so a
Media Session-only player that does not emit DOM events is still discovered at
the moment the user acts, not on a timer.

Recovery after the background page or service worker is unloaded uses
`requestState`: on background load and on `getState` the background asks every
content script for its current state, refills the in-memory media cache and
only then publishes `state`. Content scripts stay event-driven and are never
polled on a timer. When a content-script message arrives while the WebSocket is
closed, the background calls `connect()` instead of waiting for the next
reconnect timer.

## Page metadata and the Safari MAIN-world bridge

The content script is the page metadata source, but it runs in an isolated
world. Safari's isolated world cannot read `navigator.mediaSession.metadata`, so
`shared/mediasession-main.js` reads it in the page world and posts it to the
same window with `window.postMessage`:

```js
{
  source: "beardie-nowplaying",
  type: "mediaSessionMetadata",
  metadata: {
    title,
    artist,
    album,
    artworkURLs,
    playbackState: "playing" | "paused" | "none" | null
  }
}
```

The content script prefers this message, then direct
`navigator.mediaSession.metadata`, then `document.title`. Each field falls back
independently, so a missing system artist does not discard a page title.

`playbackState` is now bridged for the same reason: Safari's isolated content
script does not see the page's Media Session state. The shim reads
`navigator.mediaSession.playbackState`; the signature and poll include it.
When the content script has no usable `<audio>/<video>` element, it uses this
bridged state instead of the isolated world's `navigator.mediaSession`; an
explicit bridged `playing` also wins over a stale paused element. When an
element is available, the element's `paused`/`ended` state remains the normal
path after the viability guard.

The MAIN shim also tracks actual audio activity at document start:

- wraps `HTMLMediaElement.prototype.play`/`pause` and attaches
  `playing`/`pause`/`ended`/`emptied` listeners, so detached `new Audio()`
  elements are visible even when they are not in the document;
- wraps `AudioContext.prototype.createBufferSource` and tracks active
  `AudioBufferSourceNode.start`/`stop`/`ended` and context state, so Web Audio
  playback is visible even without a media element;
- publishes `audioActivity: { playing, mediaCount, webAudioCount,
  contextStates }` with metadata. The content script treats an explicit
  `playing` or active audio activity as playing, but ignores elements with
  `readyState < 2`, no duration and `currentTime === 0` (the hidden unloaded
  element case).

Update mechanics:

- the MAIN-world script wraps the `metadata` setter when the `MediaSession`
  object exposes one and posts after each assignment;
- a 1.5-second poll posts only when the metadata signature changes, covering
  pages that lock, replace or mutate metadata outside the setter;
- the content script asks for a snapshot on load through the
  `beardie-nowplaying-metadata-request` DOM event, so metadata set before the
  content script started is not lost;
- messages whose `event.source` is another window are ignored;
- a metadata or playback-state change schedules the normal `mediaState`
  publish, so the bridge state refreshes without waiting for a media element
  event;
- `content.js` recursively scans open shadow roots for `audio`/`video` elements
  and attaches the media event listeners inside discovered roots. Closed
  shadow roots remain inaccessible; they must not be guessed or traversed.

### MAIN-world audio command channel

Safari's isolated content script cannot pause a detached `Audio` object or a
Web Audio source. For `play`, `pause` and `toggle`, the content script therefore
asks the MAIN-world shim first:

- it dispatches `beardie-nowplaying-audio-hello`; the shim answers with
  `beardie-nowplaying-audio-result` carrying a nonce;
- it sends `beardie-nowplaying-audio-command` with
  `{ requestId, nonce, command }`; the shim answers on
  `beardie-nowplaying-audio-result` with `{ success, reason, before, after,
  pausedMedia, resumedContexts, clickedPlayControl, errors, nonce }`.

The shim pauses every tracked attached or detached media element, calls
`Howler.pause()` when present, and suspends running Web Audio contexts. `play`
resumes suspended contexts, restarts the last active media element, resumes
Howler and clicks a visible Play control only when activity is still absent.
The nonce rotates after every accepted command; an invalid nonce is rejected
without touching page audio. The content script falls back to the page element
or Media Session handler only when the shim is unavailable or rejects the
command, and reports `transport: "main-audio"` on success.

The app's bridge command goes to the frame that reported the effective media.
A successful page toggle therefore exercises this channel from the app, not
only from a direct page probe. On 2026-12-13 the app logged
`transport=page command=toggle ... result=true` and the MAIN result reported
`command=pause`, `reason=paused`, `before.playing=true`, `after.playing=false`
for Koel while YouTube stayed independent.

Chrome declares the MAIN-world script in `chrome/manifest.json`. Safari
registers the same file from the background with
`browser.scripting.registerContentScripts`, because the manifest V2 Safari
extension cannot declare `world: "MAIN"`. When registration is unavailable, the
content script still uses its direct Media Session view and `document.title`.
No page without a media element or Media Session metadata is exposed, so the
`document.title` fallback alone does not create a player for every tab. An
`audioActivity` object with `playing: false`, `mediaCount: 0` and
`webAudioCount: 0` is normalized to absent, so the MAIN-world shim's periodic
empty snapshot cannot turn a static page into a player.

The app-side System First merge is described in
[Now Playing target resolver and player sources](nowplaying-target-resolver.md#system-first-browser-metadata).
Page metadata remains the fallback when the system match is absent or
ambiguous, or for fields the system client does not provide.

## Artwork precedence and notification covers

For a browser tab with a matched MediaRemote client, playing or paused, the app
fetches the system artwork file on demand from the XPC service and prefers it in
`BrowserBridgeTabAdapter.trackInfo()`. Page `artworkURLs.first` is the fallback.
The snapshot carries only artwork fingerprints/MIME types; the app caches the
fetched bytes in its Caches directory and in memory, and only requests artwork
for the matched playing client. A debug line reports
`artwork=system|page|none` next to the metadata source.

Browser clients are the common case for MIME-only snapshots, so the system
artwork key is track-scoped (`request:<source>|<sha16(title/artist/album)>|<mime>`):
the key changes with the track, a file cached for an earlier track can never be
served under a later track's metadata, and the XPC service verifies every
targeted read against the requesting track before caching it. Artwork misses
are retried with a bounded budget (see
[MediaRemote adapter](nowplaying-mediaremote-adapter.md)) before the page
artwork fallback or a metadata-only notification wins.

Both system artwork (for example `image/tiff`) and page artwork (for example
AVIF) are decoded with ImageIO and re-encoded to JPEG before the notification
attachment is created. This removes the former
`UNErrorDomain Code=101 "Unrecognized attachment file type"` failure for Koel's
AVIF cover. Animated artwork is flattened to one frame.

The browser bridge state itself remains page-owned; artwork from the system
client is merged in the app, not sent back to the extension.

## Chrome MV3 extension

Source: `BrowserExtensions/nowplaying/`.

- `chrome/manifest.json`: MV3, service worker, `nativeMessaging`, `tabs`,
  `storage`, `alarms`, `<all_urls>` host access.
- `chrome/background.js` imports the shared core.
- `shared/content.js` publishes Media Session and media-element state from all
  frames; `shared/background.js` handles discovery, WebSocket, tab snapshots
  and commands.
- MV3 service workers are non-persistent. The 30-second `alarms` timer is the
  only wake-up and reconnect mechanism; there is no app-side ping or second
  keepalive. When the worker is woken after being stopped, `connect()` plus
  `requestState` restore the socket and the media snapshot.
- The manifest uses the existing Chrome Web Store item's public key as its
  fixed `key` so the extension ID is stable:
  `kcbddjdbhggfejihipchloknandfnkgb`. The matching
  `BS_CHROME_NOWPLAYING_EXTENSION_ID` is in `Config.xcconfig` and is included
  in the native host allowed origins.
- `Scripts/prepare-extensions.sh` produces `Beardie-NowPlaying.chrome` and its
  zip; this is the only browser extension packaged by the build.

For a custom Chromium `--user-data-dir`, the native host manifest must also be
copied to `<user-data-dir>/NativeMessagingHosts/`. The normal user profile uses
`~/Library/Application Support/Chromium/NativeMessagingHosts/` and
`~/Library/Application Support/Google/Chrome/NativeMessagingHosts/`.

## Safari Web Extension

Target: `NowPlayingSafari` (`com.apple.Safari.web-extension` appex), embedded
in `Beardie.app/Contents/PlugIns`.

- `BrowserExtensions/nowplaying/safari/manifest.json` uses a persistent
  background page: `background.scripts` + `persistent: true`. macOS-only: iOS
  and iPadOS require non-persistent background pages. The Safari manifest has
  no `alarms` permission; with a persistent background page a second keepalive
  would be redundant.
- `NowPlayingSafariHandler` implements `NSExtensionRequestHandling`, reads the
  shared app-group defaults and returns port/token/protocol version plus the
  running Safari PID (the app-extension process itself is not Safari).
- The app-group constant is generated by `prepare-build` from the effective
  `DEVELOPMENT_TEAM` (`BSC_TEAM` in `.devconfig.xcconfig`) and `BS_BUNDLE_ID`
  from `Config.xcconfig`; `BS_GROUP` expands to `<team>.<bundle-id>`
  (`<team>.land.calm.mac.beardie` with the 4.0 config). The app, XPC service,
  Safari appex, native messaging connector and restarter share that app group.
- The Safari appex bundle identifier comes from
  `BS_NOWPLAYING_SAFARI_EXTENSION_BUNDLE_ID`
  (`$(BS_BUNDLE_ID).nowplaying.safari`); use the built appex Info.plist when
  registering or inspecting it with `pluginkit`.
- Resources are copied into the appex by a target shell-script phase:
  `manifest.json`, `shared/*.js`, `icons/*.png`. The phase declares every
  input and output path so Xcode re-runs it when shared JavaScript changes and
  re-signs the appex afterwards; otherwise an incremental build changes the
  sealed resources without updating `_CodeSignature`, Safari rejects the appex
  signature, and the extension never starts.
- Entitlements: sandbox + `$(BS_GROUP)`.

Safari signing caveat: on macOS 27.2.1, Safari rejects Apple Development or
unnotarized Developer ID extensions unless **Allow Unsigned Extensions** is
enabled for the current Safari session. The E2E check was completed with an
ad-hoc build and that session flag; release still requires Developer ID +
notarization. The flag resets when Safari quits, so it must be enabled again
for each dev session.

## Verification

- Debug and signed Debug builds of `Beardie` (including the Safari appex):
  succeeded.
- `BeardieTests`: all tests pass, including 5 `BrowserBridgeTests` for
  hello/state/ack parsing, invalid messages and `getState` encoding.
- Node WebSocket smoke against the service:
  - valid hello/state accepted;
  - invalid token rejected with a close frame;
  - duplicate `instanceId` closes the old connection;
  - state count and media count logged.
- Chrome E2E with Chromium 138:
  - unpacked MV3 extension loaded with the fixed ID;
  - native messaging `bridge` returned port/token/PID;
  - WebSocket hello arrived with `org.chromium.Chromium` and the Chromium PID;
  - `state` messages reported one media tab during the test.
- Native messaging connector smoke:
  - `{"msg":"bridge"}` returns `port`, `token`, `protocolVersion`, `browser`,
    `bundleId`, `pid`.
- Safari E2E (ad-hoc build, session-scoped **Allow Unsigned Extensions**):
  - native messaging `bridge` returned `port`, `token`, `protocolVersion`;
  - WebSocket hello arrived with `com.apple.Safari`;
  - `state` messages reported one media tab with `Safari Test Track` by
    `Safari Test Artist`.
  - Diagnostic keys in `browser.storage.local`:
    `BeardieNowPlayingStatus=connected`, `BeardieNowPlayingBridgePort`,
    `BeardieNowPlayingLastError=""`.
- Safari appex: built, signed, embedded and registered (`pluginkit`).
- Stage 4 bridge command E2E (Chromium 138, packaged extension, local media
  page):
  - the bridge reported one media tab with `Bridge Test Track`;
  - `CommandRouter: bridge next` invoked the page's `nexttrack` handler through
    the MAIN-world shim;
  - `previous` invoked `previoustrack`;
  - `toggle` paused and resumed the media element.
- Stage 4.1 Chrome background recovery (Chromium 138, clean profile):
  - the MV3 service worker was stopped through the DevTools
    `ServiceWorker.stopWorker` command while the media tab was playing and the
    bridge was connected (content scripts stay alive, as in a normal idle
    stop);
  - the app logged `instance ... disconnected`;
  - the 30-second alarm restarted the worker; the bridge reconnected
    (`hello org.chromium.Chromium`) and the `state` sent immediately after
    hello already reported the media tab again (`requestState` recovery);
  - no app-side ping or second keepalive is installed.
- Stage 4.1 Safari background lifecycle (macOS 27.2.1, signed Debug build,
  session-scoped **Allow Unsigned Extensions**):
  - `hello com.apple.Safari` and `state` with `Bridge Test Track` were
    reported after enabling the extension;
  - the Safari tab played for more than 60 seconds without Web Inspector and
    the bridge stayed connected (no `instance ... disconnected`);
  - restarting the app changed the bridge port; the persistent background
    reconnected on its own within five seconds and published `state` again;
  - after selecting the Safari tab in the Beardie menu, `next` and `previous`
    produced `CommandRouter: bridge next/previous` and the page logged
    `nexttrack` / `previoustrack` through the dynamically registered
    MAIN-world shim.
- Chrome uses `alarms` only; the Safari manifest has no `alarms` permission and
  creates no alarms. There is exactly one wake-up mechanism per browser.
- Stage 4 command routing on YouTube/Safari:
  - MediaRemote reports `SkipForward` (17) and `SkipBackward` (18);
  - the name-first resolver prefers `NextTrack`/`PreviousTrack`, then
    `SkipForward`/`SkipBackward`, then numeric fallbacks;
  - next/previous hotkeys seek the video by 15 seconds.
- Raise/Hide lifecycle (Safari, two windows and a different frontmost app):
  - `isActive` is queried live; Hide runs only when the player tab is the
    active tab of the last focused browser window;
  - Raise activates the browser before switching tabs; every Raise re-captures
    the previous window and the target window's previous tab;
  - Hide restores the target tab, focuses the previous Safari window when it
    differs, and re-activates the previous app unless it is the browser itself.
- Chromium multi-player E2E (two windows, YouTube and SoundCloud, both playing):
  - `state` reported both media tabs, including the Media Session-only
    SoundCloud tab;
  - focusing each window and pressing toggle affected only that window's
    player;
  - next on the frontmost SoundCloud changed only the SoundCloud track;
  - next/previous on the frontmost YouTube seeked the video by 15 seconds and
    left SoundCloud untouched;
  - no browser-wide MediaRemote fallback was used with two media tabs.
- Stage 6 (2026-12-10): the legacy web-strategy runtime, extension and
  `BS-Extension` target were removed. `BeardieTests`: 54 tests pass, including
  command-router skip fallbacks, `isActive`/`configure` encoding and diagnostic
  parsing.
- System First metadata and artwork (2026-12-13): clean Debug build of
  `Beardie`; `BeardieTests` 80/80 (59 baseline + 9 Phase 1 + 12 Phase 2). The
  MAIN-world metadata publisher and isolated-world listener pass `node --check`.
  Chrome E2E was not run because no Chromium build is installed in this
  environment. Safari E2E with the Koel page verified
  `metadata=system ... artwork=system`, fetched 1,003,430 bytes of
  `image/tiff` system artwork on demand and converted it to JPEG for the
  notification (`source=tiff bytes=1003430 output=jpeg bytes=83255`) with no
  `UNErrorDomain` 101. Paused System First matching is covered by unit tests;
  live paused verification is pending the user shortcut on the current build.
- System First commands (2026-12-13): `BeardieTests` 116/116. The command
  router now tries the matched system client before the bridge for toggle,
  play/pause, next/previous and favorite, in any playback state. The
  `offset` field carries the client's preferred skip interval to the page
  seek fallback. The router also re-reads a forced MediaRemote snapshot before
  a browser system command and skips it with `reason=client-mismatch` when the
  live browser client no longer corresponds to the selected tab. Toggle/pause/
  resume are verified afterwards; an unchanged state gets one page retry.
- Live Safari System First commands (2026-12-13, macOS 27.2.1, signed worktree
  Debug build): `hello com.apple.Safari` and `state ... media=3` arrived. The
  matched Koel tab used `transport=system` for `next` (`NextTrack id=4`),
  `previous` (`PreviousTrack id=5`), `toggle` (`Pause id=1`), a paused
  `next` (`NextTrack id=4` while `playing=false`) and resume (`Play id=0`).
  No bridge `transport=page` command was emitted for those matched operations.
  The Safari client exposed no `LikeTrack`, so favorite reported
  `reason=unsupported` without a page fallback, and no skip interval was
  exposed, so track switching won. A live pause-all case with the paused Koel
  bridge tab, its playing Safari client and a playing NaviBeat logged
  `pause-all playing=2 clients=1/0 tabs=0/0 sonos=0/0` and paused NaviBeat; the
  selected tab was excluded. That proves a matched system client counts even
  when the bridge tab says paused.
- Browser multi-tab (2026-12-13, same session): Koel `#10739` and YouTube
  `#10743` were both playing. With Koel matched at pause-all time and YouTube
  page-owned, `pause-all` logged
  `playing=2 clients=0/0 tabs=1/0 sonos=0/0`, page-paused YouTube, excluded
  Koel, and sent the selected Koel system `Pause` successfully. The bridge after
  pause-all reported Koel playing and YouTube paused, so the other player was
  paused and the selected player was not paused by pause-all. MediaRemote
  health stayed `error=none`. The immediate selected toggle returned success
  but `logState` still reported Safari `playing=true`; MediaRemote switched its
  browser client to YouTube during the sequence. A subsequent toggle on Koel
  alone paused it. This is a browser multi-tab election race, not a pause-all
  inventory failure: the target transaction elects Safari but cannot guarantee
  the same playing tab when two tabs are active in one browser. Command-time
  live-client validation and post-command state verification were added in
  response. Single-tab live validation passed:
  `client-check ... result=match`, system `Play`/`Pause`, and
  `post-check ... playing=true/false result=match` with no page retry. A
  multi-tab attempt with both tabs playing showed the client flapping: a
  selected YouTube toggle logged
  `transport=system skipped reason=client-mismatch ...; trying page` and the
  page toggle changed the selected tab, with health `error=none`. The same
  sequence logged `pause-all skipped playing=1` before the selected toggle, so
  the full two-playing-tab pause-all check remains pending. The validation path
  is unit-tested (116 tests).
- Browser playback-state bridge (2026-12-13): `node --test
  BrowserExtensions/nowplaying/tests/playback-state.test.js` passes 11/11:
  bridged `playbackState=playing` with no element, hidden unloaded element
  handling, page audio activity, the runtime toggle invoking the MAIN audio
  channel (app-path invocation), open shadow-root media, MAIN-world shim
  playbackState, detached media activity, Web Audio buffer sources, the audio
  command channel pause/resume with nonce rotation, invalid-nonce rejection and
  Web Audio suspend/resume.
  After reloading Koel with the rebuilt appex, the bridge reported
  `state ... media=2 [YouTube | Sicker by Niniola]`; Koel tab `#6063` had
  `playbackState = "playing"`, `position = 1.1597012906607354`,
  `duration = 200.09795918367348`; its page showed
  `mediaSession.playbackState = "playing"` and the hidden `audio#audio-player`
  was `paused=false`, `currentTime > 0`, `duration > 0`, `readyState=4`,
  `volume=1`.
- Live multi-tab pause-all attempt after the playback fix: with Koel
  `#6063` and YouTube `#6061` both playing, the selected Koel toggle logged
  `pause-all playing=2 clients=0/0 tabs=1/0 sonos=0/0`; the other YouTube tab
  was page-paused and the selected Koel tab was excluded. The selected toggle
  then logged
  `transport=system skipped reason=client-mismatch selected=...#6063 ...
  current=...#6061|YouTube...|playing=false; trying page`, followed by
  `transport=page command=toggle target=...#6063 offset=default result=false`.
  Koel remained playing while YouTube was paused; the page-toggle transport
  could not reach the selected tab. This is a command-transport limitation,
  not a playback-state classification failure.
- MAIN audio command channel live check (2026-12-13, Koel `#10862` and YouTube
  `#10860`): the earlier failure was a stale injected content script after the
  extension update. Relaunching the signed worktree app restarted the Safari
  extension process (appex PID changed) and loaded the updated content script;
  both tabs were then playing. The selected toggle logged
  `pause-all playing=2 clients=0/0 tabs=1/0 sonos=0/0`, then
  `transport=system command=toggle result=unavailable
  reason=no-confident-match; trying page`, `bridge toggle sent to tab 10862`,
  and `transport=page command=toggle ... result=true`. The MAIN result was
  `command=pause`, `success=true`, `reason=paused`, `before.playing=true`,
  `after.playing=false`, with the detached Koel audio listed; YouTube was
  paused by pause-all and the selected Koel tab was excluded. The immediate
  toggle used the same page transport and returned a MAIN `command=play`,
  `success=true`, `reason=playing`, `resumedContexts=1`; bridge
  `isPlaying=YES`. A further toggle paused through the system path with
  `post-check ... playing=false result=match`. `logState` ended with
  `NowPlaying health: adapter=true, targeted=true, clients=2, error=none`.

- Web controller discovery (2026-12-14): `BeardieTests` covers exact host
  identity across browsers, `www.` removal, case/IDN/port normalization,
  `music.youtube.com` versus `youtube.com`, tabs without a host, disabled-host
  filtering in `NowPlayingBrowserTabs` and pause-all, and the Controllers UI
  fixture. The extension JavaScript and wire protocol are unchanged.
- Bridge pending retry (2026-12-14): Debug build of `Beardie`; `BeardieTests`
  144/144, including five new `BrowserBridgeRetryTests`:
  `testPauseIsRetriedOnceAfterReconnectAndAcknowledged`,
  `testNextTogglePreviousAndSeekAreNotRetriedAfterReconnect`,
  `testOrphanedPauseTimesOutAtOriginalDeadline`,
  `testPendingRequestsAreRemovedAfterAckTimeoutAndStop` and
  `testNormalPlayPauseNextAndPreviousAreDeliveredAndAcknowledged`. They cover
  retry-safe classification, one retry with the original payload, no resend for
  non-idempotent commands, expiry as `timeout`, pending-map cleanup after ack,
  timeout and stop, and normal play/pause/next/previous delivery.
- Live Chrome E2E (2026-12-14, Chrome for Testing 159.0.8154.59, packaged
  `Beardie-NowPlaying.chrome`, local audio page, Debug build): the branded
  Google Chrome 159 ignores `--load-extension`, so Chrome for Testing was used.
  With the extension service worker paused on the `command` dispatch before
  the page received it, `ServiceWorker.stopWorker` stopped the worker and a
  content-script media event woke a new worker. The app logged the `pause`
  request orphaned on disconnect, then the same `instanceId` hello and
  `retrying request ... command=pause ... on reconnect`; the completion
  returned ack `true` without a timeout, and the page ended paused with one
  `pause` event. The reconnect-free regression sent `pause`, `play`, `next`
  and `previous`; each returned ack `true` with the expected page state and
  no orphan or retry log. Evidence is under `.tmp/e2e/evidence/`.

## Known limitations

- Stage 4.2 (player switching with `playerNext`/`playerPrevious`) is not
  implemented yet; see `docs/nowplaying-target-resolver.md` and the transition
  plan. Switching players to/from a bridge tab does not use the Raise/Hide
  lifecycle yet.
- Stage 2 collected state only. Stage 3 exposes bridge tabs as
  `BrowserBridgeTabAdapter` players and adds Raise/Hide, including paused tabs;
  see `docs/nowplaying-target-resolver.md`.
- Content-script commands: play/pause/toggle/seek operate on the primary media
  element; next/previous invoke the page's Media Session handlers through the
  MAIN-world shim, then `seekforward`/`seekbackward` with the system client's
  preferred interval, then seek the primary media element. Site-specific
  actions that are not exposed as Media Session handlers are not reachable
  generically. The page path runs only when the selected tab has no confident
  system match or the targeted MediaRemote command is unavailable.
- Safari supports `world: "MAIN"` only for dynamically registered content
  scripts, not for the MV2 manifest used here. The background registers
  `shared/mediasession-main.js` through `browser.scripting`; Safari E2E
  verified `nexttrack` / `previoustrack` through that registration. If
  registration is unavailable, next/previous fall back to a targeted
  MediaRemote command to the browser and page metadata uses the direct Media
  Session view and `document.title`.
- The MAIN-world metadata publisher polls `navigator.mediaSession.metadata`
  every 1.5 seconds as a fallback for pages that lock or replace the property.
  It posts only when the metadata signature changes; content scripts themselves
  remain event-driven.
- Artwork URLs are published and system artwork is preferred for playing
  browser tabs. The app fetches system artwork on demand and normalizes
  AVIF/TIFF to JPEG for notifications; animated covers are flattened to one
  frame.
- `BrowserTargetResolver` remains a matcher and does not select the current
  player. It is used for System First metadata enrichment and remains available
  for Stage 4 command routing. Same-track ambiguity fails closed when the
  resolver is used; command routing follows the existing menu/frontmost
  selection.
- The legacy web-strategy bridge and extensions were removed in Stage 6.
