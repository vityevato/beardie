# Chrome Web Store listing draft — Beardie Now Playing

Status: **draft, not submitted**. The Chrome Web Store item already exists, is
currently blocked on an older Manifest V2 version, and will remain **Unlisted
(link-only)**. This document prepares the MV3 update and review materials. It
does not authorize uploading, publishing, or committing any changes.

## 1. Existing-item identity (confirmed)

The user confirmed the existing Chrome Web Store item from the dashboard:

- **Item ID:** `kcbddjdbhggfejihipchloknandfnkgb`
- **Public key:** the dashboard PEM public key, converted to single-line
  base64 DER and stored in `BrowserExtensions/nowplaying/chrome/manifest.json`
  as `"key"`. The derived Chrome extension ID from that key is
  `kcbddjdbhggfejihipchloknandfnkgb` and matches the Item ID.
- The legacy MV2 extension used the same ID
  `kcbddjdbhggfejihipchloknandfnkgb` in `Config.xcconfig` before Stage 6
  removed it; its old manifest had no `key` field. The old app's
  native-messaging host also allowed this ID before Stage 6.

The manifest `key`, `Config.xcconfig`
`BS_CHROME_NOWPLAYING_EXTENSION_ID`, the app's native host `allowed_origins`,
and the GetExtensions store URL now all use
`kcbddjdbhggfejihipchloknandfnkgb`. The earlier manifest key and derived ID
were replaced for the existing-item update.

Still confirm in the dashboard before uploading:

- **Current published version**, review/blocked status, and visibility. The
  old local MV2 config was `BS_BUILD = 85`; the new package is version `86`,
  `version_name = 4.0.0`. Each update must have a larger version than the
  previous one. If the dashboard's current version is already `>= 86`, raise
  `BS_BUILD` before uploading.
- Whether the blocked MV2 item allows **Upload New Package** and a new review;
  if the dashboard refuses, check whether the item needs to be
  unpublished/re-published or an appeal/support request before the MV3 update
  can proceed.

For an existing-item update, Chrome Web Store treats `key` as optional, but if
present it must match the current item's public key (otherwise the upload is
rejected with `Key field value in the manifest doesn't match the current
item.`). The manifest key now matches the confirmed existing-item public key,
so it can remain in the package and keeps local/unpacked IDs aligned with the
store item.

## 2. Package build (verified from source)

Source is Manifest V3 in `BrowserExtensions/nowplaying/chrome/manifest.json`:

- `manifest_version`: `3`
- `name`: `Beardie Now Playing`, `short_name`: `Beardie`
- `version`: `${BS_BUILD}` -> `86`
- `version_name`: `${BS_VERSION}` -> `4.0.0`
- `background.service_worker`: `background.js`
- `permissions`: `tabs`, `nativeMessaging`, `storage`, `alarms`
- `host_permissions`: `<all_urls>`
- `content_scripts`: `<all_urls>` in `MAIN` world
  (`shared/mediasession-main.js`, `all_frames`) and isolated world
  (`shared/utils.js`, `shared/content.js`, `all_frames`)
- `action`: `default_title: Beardie Now Playing`; there is no popup page.
- `key`: present; matches the confirmed existing Chrome Web Store item public
  key and derives `kcbddjdbhggfejihipchloknandfnkgb` (see section 1).

The Xcode `Build Extensions` target (Release) runs the existing
`Scripts/prepare-extensions.sh` pipeline. It creates:

- Unpacked directory:
  `build/Release/web-extensions/Beardie-NowPlaying.chrome/`
- Upload zip:
  `build/Release/web-extensions/Beardie-NowPlaying.chrome.zip`

The current prepared zip (generated with the existing scripts, the confirmed
existing-item key, the 4.0.0/86 config, and the confirmed
`https://github.com/vityevato/beardie` homepage) is 57,140 bytes, SHA-256
`4f8e57daf092491415c27c5963b8c1541c783f55bf8afec3a5cb021351c6cbff`, and
contains 15 files with `manifest.json` at the zip root:

- `manifest.json`
- `constants.js`
- `background.js`
- `shared/background.js`, `shared/content.js`,
  `shared/mediasession-main.js`, `shared/utils.js`
- `icons/Icon-16.png`, `Icon-32.png`, `Icon-48.png`, `Icon-64.png`,
  `Icon-128.png`, `Icon.png`

All JavaScript files pass `node --check`. The package's manifest `key` matches
the confirmed existing-item public key, `manifest.json` is at the root, and
`version` (`86`) is greater than the legacy local build (`85`); confirm the
dashboard's current published version is lower than `86`. A plain ZIP is
sufficient; a CRX is not requested unless Verified CRX Uploads is enabled on
the item.

## 3. Store listing copy

- **Name/title:** `Beardie Now Playing` (manifest `name`)
- **Short name:** `Beardie`
- **Short description (manifest):** `Companion extension for Beardie Now Playing sources.` (52 characters, under the 132-character limit)
- **Proposed category:** Productivity (confirm against the dashboard's current
  category list)
- **Language:** English (`en`)
- **Homepage URL:** `https://github.com/vityevato/beardie` (confirmed
  canonical repository; manifest `BS_HOMEPAGE`)
- **Support URL:** `https://github.com/vityevato/beardie/issues` (confirmed
  canonical repository issue tracker)
- **Privacy policy URL:** `https://vityevato.github.io/beardie/distrib-support/privacy-policy.html`
  (draft page is `docs/distrib-support/privacy-policy.html`; not publicly
  reachable until the file is merged/deployed to `gh-pages`)
- **Visibility:** Unlisted (link-only; not shown in store search; same review
  and policy requirements as Public)
- **Mature content:** No
- **Pricing:** Free

### Detailed description (draft)

> Beardie Now Playing is the companion browser extension for the Beardie macOS app. It lets Beardie control media playing in Chrome tabs with the keyboard shortcuts and media keys you already use for other players.
>
> The extension detects audio and video media elements and Media Session metadata on web pages, sends the current tab and playback state to the locally running Beardie app over a loopback connection, and applies playback commands such as play, pause, next, previous, seek, and Raise/Hide from Beardie back in the browser tab. It works with sites that use HTML media elements or the Media Session API rather than a fixed list of supported sites.
>
> Beardie must be installed and running on the same Mac for the extension to connect. The extension has no account system, no developer server, no analytics, and no remote code. Tab and media information is processed locally on your computer.

## 4. Single-purpose statement

> Beardie Now Playing is the browser companion for the Beardie macOS app: it
> relays playback metadata and transport state from browser media tabs to the
> local Beardie app and applies playback and tab/window commands sent back by
> Beardie.

## 5. Permission justifications (Privacy practices tab)

- **`tabs`:** Reads tab titles, URLs, active/focused tab and window state so
  Beardie can identify tabs with media and target commands. Sends messages to
  the extension's content scripts in those tabs and activates/restores tabs and
  windows for Beardie's Raise/Hide feature. The extension does not read page
  content outside its own content scripts.
- **`nativeMessaging`:** Contacts the locally installed Beardie native
  messaging host (`com.calm_apps.mac.beardie.nm.connector`) to discover the
  local loopback bridge port and authentication token. It does not contact any
  external service.
- **`storage`:** Uses `chrome.storage.local` only for a random local instance
  ID and connection diagnostics/status (`BeardieNowPlayingInstanceId`,
  `BeardieNowPlayingBridgePort`, `BeardieNowPlayingBridgeResponse`,
  `BeardieNowPlayingStatus`, `BeardieNowPlayingLastError`). Data stays in the
  local browser profile and is not synced.
- **`alarms`:** Chrome MV3 service workers are non-persistent. A 30-second
  alarm refreshes state and reconnects the loopback bridge after the worker is
  suspended. Safari uses a persistent background page and does not receive
  alarms.
- **Host access (`host_permissions: <all_urls>` and content-script matches
  `<all_urls>`):** Media can play on any website, so the extension injects its
  content scripts into pages to discover HTML audio/video elements and Media
  Session metadata and to apply playback/seek commands. It scans all frames
  because media can be embedded in iframes. The scripts operate locally; the
  extension does not load remote code or send page data to external servers.
  All page data is relayed only to the local Beardie app.

No other Chrome permissions are requested; there is no `activeTab` or
`scripting` permission in the Chrome manifest.

## 6. Remote-code declaration

Select **No, I am not using remote code.**

All extension JavaScript is bundled in the uploaded package. The service
worker uses local `importScripts("constants.js", "shared/utils.js",
"shared/background.js")`; there are no remote script loads, `eval`, or
`new Function` calls. The only network connection is the loopback WebSocket
`ws://127.0.0.1:<port>/nowplaying?token=...` to the local Beardie bridge
obtained through native messaging. Artwork URLs found on a page are passed as
metadata to the local Beardie app; the extension itself does not fetch
external URLs.

## 7. Data-use disclosures (Privacy practices tab draft)

The extension reads and processes locally:

- Tab IDs, titles, URLs, and active/focused window/tab information.
- Page media metadata and state: media title, artist, album, artwork URLs,
  playback state, position, duration, and audio activity.
- Local instance ID and connection diagnostics in browser-local storage.
- Playback/tab commands received from the local Beardie app.

It does **not** collect or transmit this data to the developer or any external
server. The data is shared only with the locally running Beardie app on the
same computer through the native messaging host and loopback WebSocket. There
are no analytics, ads, telemetry, accounts, cookies, or data sales.

In the dashboard, select the data categories that match these actual flows
(proposed: **Web history** for tab URLs/titles, **Website content** for page
media metadata, and **User activity** if the dashboard defines playback/tab
activity that way; do not select unrelated categories). Certify the limited-use
statements truthfully (no sale, no unrelated use, no creditworthiness use, no
sharing beyond providing the local integration). These declarations must stay
consistent with the privacy policy and listing text; review them in the
dashboard before submitting.

## 8. Privacy policy draft and location

Draft content is in
[`privacy-policy.html`](privacy-policy.html), intended to be served at:

`https://vityevato.github.io/beardie/distrib-support/privacy-policy.html`

Proposed content covers: scope (the Chrome extension), data processed locally,
local-only use and storage, no developer collection/sharing/sale, permissions,
security/retention, children, changes, and contact through the project's
GitHub issues page. The page must be deployed to `gh-pages` and verified over
HTTPS before submitting the listing for review; it is only an uncommitted
draft in this worktree right now.

## 9. Store graphics and screenshots

Existing assets:

- `BrowserExtensions/nowplaying/icons/Icon-128.png`: 128x128 PNG, current
  extension icon (also used in the manifest). **User-approved store icon.**
- `mediaResources/icon128-chrome-web-store.png`: 128x128 PNG from the old 2020
  store asset set; visually older branding and different bytes. Not selected.
- Captured store screenshots are in `docs/distrib-support/cws-screenshots/`:
  - [`cws-screenshots/01-chrome-media-page.png`](cws-screenshots/01-chrome-media-page.png):
    **1280x800** RGB PNG, 329,772 bytes, SHA-256
    `6e5ec8ce0e726cd7c9a3782d2f7f1ac8168e3bc8f2e7338408207624f1a333e9`.
    Clean Chrome 159 profile (`--user-data-dir`, non-default) showing the local
    demo page `Beardie Sound — Midnight Drive` with audio playing and the unpacked
    Beardie Now Playing extension pinned/visible in the toolbar (bearded-face
    extension icon next to the star). No personal bookmarks, profile name, or
    unrelated tabs.
  - [`cws-screenshots/02-controllers-pane.png`](cws-screenshots/02-controllers-pane.png):
    **1280x800** RGB PNG, 313,372 bytes, SHA-256
    `700c95afe5ccf9d649b6edc2fb01a5eb6596490624cc969f3a839ac65d4b6a13`.
    Beardie Preferences -> Controllers (Apps + Web Players rows) captured with
    the UI capture harness over the same clean Chrome demo window. The rows come
    from the deterministic UI fixture (`Music`, `music.youtube.com`,
    `youtube.com`) and contain no personal data; the AX hierarchy is saved at
    `.tmp/cws-evidence/controllers-pane-ax.txt`.
- No 440x280 small promo tile or 1400x560 marquee image exists. The existing
  `images/*.png` README images are not valid store screenshot sizes
  (`bs.png` is 1147x779; the rest are about 652 pixels wide).

Required store assets:

1. Store icon: 128x128 PNG (`BrowserExtensions/nowplaying/icons/Icon-128.png`,
   approved).
2. At least 1 and up to 5 screenshots, each exactly **1280x800** (preferred) or
   **640x400** PNG/JPEG, square corners, full-bleed, no padding, showing the
   real extension experience. **Two 1280x800 screenshots are prepared and approved above.**

Suggested screenshot set:

1. **Chrome media page:** A clean Chrome window at 1280x800 showing a media
   page playing with the Beardie Now Playing extension installed/enabled; show
   the Chrome extensions menu or toolbar extension item. Use non-private media
   and hide bookmarks, profile names, email addresses, and unrelated tabs.
2. **Beardie Controllers pane:** Beardie Preferences -> Controllers showing
   the Web Players group with a discovered host such as `youtube.com` (or
   `music.youtube.com`) alongside the Apps group, proving the extension/
   companion integration. Capture the pane with the existing UI capture harness
   if possible, per `.agents/skills/beardie-ui-testing/SKILL.md`.
3. **Bridge/extension setup:** Beardie's Get Extensions sheet or status menu
   showing the browser bridge/extension state, or a Beardie media notification
   with artwork while the page is controlled. It must show actual product
   behavior, not only a logo.

Capture notes (actual capture method used):

1. Chrome 159 branded builds ignore `--load-extension`. The clean test profile
   was created under `.tmp/` and unpacked
   `build/Release/web-extensions/Beardie-NowPlaying.chrome` was loaded through
   CDP `Extensions.loadUnpacked` with `--remote-debugging-pipe` and
   `--enable-unsafe-extension-debugging`; the extension ID confirmed as
   `kcbddjdbhggfejihipchloknandfnkgb` and the extension was pinned.
2. Native messaging E2E used the rebuilt Debug worktree app and the clean
   Chrome profile with its own `NativeMessagingHosts` manifest. Verified:
   generated `ConfigConstants.h` has
   `BS_CHROME_NOWPLAYING_EXTENSION_ID = @"kcbddjdbhggfejihipchloknandfnkgb"`;
   the app-written global native manifest points to the worktree app's
   `beardie-nm-connector` with `allowed_origins` =
   `["chrome-extension://kcbddjdbhggfejihipchloknandfnkgb/"]`; the extension
   connected (`BeardieNowPlayingStatus=connected`, `lastError=""`); the app log
   recorded `BrowserBridgeService: hello com.google.Chrome ... pid=<Chrome PID>`
   and `state ... tabs=1 media=1 [Midnight Drive by The Night Owls]`. The user's
   global Chrome native manifest was restored to its original bytes afterward.
3. Screenshots were captured through the XCUITest UI capture harness (not
   `screencapture`, which lacks Screen Recording permission in this shell).
   `01-chrome-media-page.png` is the exact Chrome window screenshot (1280x800);
   `02-controllers-pane.png` is the 1280x800 crop of the clean Chrome window
   area from the full-screen UI capture with Preferences over it.
4. Optional but recommended: add a 440x280 small promo tile; 1400x560 marquee
   is optional. No text-heavy or misleading graphics; follow the program
   policies.

## 10. Upload and review steps for the existing item (when approved)

1. Confirm the existing item status/current published version, review/blocked
   state, and visibility in the dashboard. The Item ID
   (`kcbddjdbhggfejihipchloknandfnkgb`) and manifest public key are confirmed
   and aligned.
2. The Debug app rebuild and native-messaging verification with the updated
   item ID are complete (see section 9 capture notes); rebuild the extension
   package if any further manifest changes are made. Do not use "Add new item"
   unless the existing item cannot be recovered.
3. In the existing item's **Package** tab, use **Upload New Package** with
   `Beardie-NowPlaying.chrome.zip`. Check the manifest version is greater than
   the current store version.
4. Update **Store listing**: title/name, short and detailed descriptions,
   category, language, approved `Icon-128.png` store icon, screenshots from
   `docs/distrib-support/cws-screenshots/`, homepage/support URLs, and privacy
   policy URL.
5. Update **Privacy practices**: single-purpose statement, permission
   justifications, remote-code declaration (No), data-use certifications, and
   privacy policy URL.
6. Update **Distribution**: set Visibility to **Unlisted** (if the item is
   currently private/blocked, follow the dashboard's publish/unpublish path),
   all regions desired, free. Unlisted items still require review and all
   policy fields.
7. Click **Submit for Review**. Optionally use deferred publishing, noting that
   a staged review must be published within 30 days. Wait for review; do not
   make app 4.0 depend on approval; the packaged extension flow remains the
   fallback.
8. After approval, verify the direct link
   `https://chromewebstore.google.com/detail/<EXISTING_ITEM_ID>` installs in a
   fresh Chrome profile, confirm the native messaging connection works with
   the app ID, then update README/install text and `GetExtensions` link as
   needed. Record the final link-only URL and item ID in release notes.

## 11. Remaining user actions / blockers

- Confirm whether the blocked MV2 item can accept a new MV3 package through
  Upload New Package and what its current published version/status is.
- Homepage/support URLs are confirmed as `https://github.com/vityevato/beardie`
  and `https://github.com/vityevato/beardie/issues`. The store icon
  `BrowserExtensions/nowplaying/icons/Icon-128.png`, listing copy, privacy
  draft, and both 1280x800 screenshots in
  `docs/distrib-support/cws-screenshots/` are approved by the user.
- Optional: add a 440x280 promo tile (currently absent).
- Deploy the privacy policy page to the public URL before submitting; the
  worktree draft is not live (`https://vityevato.github.io/beardie/distrib-support/privacy-policy.html`).
- In the dashboard: existing item -> Package -> Upload New Package with
  `build/Release/web-extensions/Beardie-NowPlaying.chrome.zip`; update Store
  listing (including the two 1280x800 screenshots), Privacy practices, and
  Distribution (Unlisted); Submit for Review.
- After approval: verify the unlisted direct link
  `https://chromewebstore.google.com/detail/kcbddjdbhggfejihipchloknandfnkgb`
  and record it in README/release notes; update `GetExtensions` link only if
  the item URL differs.
- Upload, submit, and publish only after user approval; do not upload or
  publish from this worktree automatically.
