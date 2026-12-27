# Intro

Beardie is a utility that allows you to control various media players with your keyboard. It is a fork of the [BeardedSpice project](https://github.com/beardedspice/beardedspice).

It can control media playing in Chrome/Chromium and Safari through the Beardie Now Playing browser extension, native applications that publish information through the macOS Now Playing system, and Sonos systems. Beardie "understands" which player is active at the moment, so it can keep several players open and route a shortcut to the right one. It also allows you to switch between running (open) players.

# Development

Requirements: macOS 27 or greater and a compatible Xcode.

Dependencies are managed with Swift Package Manager. Open `Beardie.xcodeproj`, let Xcode resolve the packages, and build the `Beardie` scheme. CocoaPods and `pod install` are no longer used.

For the source map, targets, key classes and dependency rules, start with [docs/developer-architecture.md](docs/developer-architecture.md). Detailed Now Playing and adapter documentation is in [docs/](docs/).

Local builds read signing settings from `.devconfig.xcconfig`; copy `.devconfig.xcconfig.template` and set `BSC_SIGN` and `BSC_TEAM`. Run `./build-release.sh <tag>` from the repository root for the full release pipeline (archive, Developer ID export, verification, notarization, stapling, `publish/` artifacts, feed commit and tag); use a tag such as `v4.0.0` for a stable release or `v4.0.0-beta.1` for a beta, and add `--no-notarize` to skip notarization. See [docs/release.md](docs/release.md) for the release process and artifacts. Script usage is summarized in [Scripts/README.md](Scripts/README.md).

# Users Guide

[![Beardie](images/bs.png)](images/bs.png)

## Install

**macOS 27 or greater required.**

You can download the [latest release here](https://github.com/vityevato/beardie/releases/latest), or find a full list of all our [previously released binaries here](https://github.com/vityevato/beardie/releases).

To control media in a browser, install the **Beardie Now Playing** extension:

- **Chrome/Chromium:** install the packaged `Beardie-NowPlaying.chrome` extension. The release archive contains the unpacked extension and its zip next to the app.
- **Safari:** the Now Playing Safari extension is delivered and installed with Beardie. Enable it in Safari settings.

The `General` tab of the Beardie Preferences has a **Get Extensions...** button that opens the extension installation sheet and the browser's extension settings.

![Get Extensions](images/get_exts.png)

The browser bridge is controlled by the `UseBrowserBridge` preference and is enabled by default. No certificate or manual WebSocket configuration is required.

## Features

### Supports media keys

Beardie supports player control with the standard media keys of Apple keyboards.

### Smart Mode

Beardie tries to automatically guess which *player* it should control for you. When you press any Beardie shortcut or media key, it will automatically control the player currently playing media. If no player is playing, it will try to control the frontmost player or the player selected in the menu.

When several players are playing, a play/pause action pauses the other players and leaves the selected player as the target of the toggle. Matched players are paused through the macOS Now Playing system; unmatched browser tabs and Sonos rooms use their own adapters.

### Controllers

The `Controllers` pane in Preferences lists players that Beardie has discovered automatically, in three groups:

- **Apps** — native applications exposed through the macOS Now Playing system.
- **Web Players** — browser sites that publish media through the Beardie Now Playing extension. One row represents the exact site host, for example `youtube.com` or `music.youtube.com`.
- **Sonos** — rooms discovered on the local network.

Each native or web row has a checkbox and a trash button. Unchecking the checkbox excludes the controller from player selection, media keys, automatic pause-all, the status menu and player switching; Beardie does not pause the excluded player, and if it was active the next eligible player is selected. The state is saved between launches. The trash button forgets a controller after confirmation; if Beardie discovers it again, it returns to its alphabetical place. Sonos rooms are live, have only the existing enable checkbox, and never show a trash button.

The **Filter** field above the list searches controller names and subtitles case-insensitively. Empty groups are hidden, and the filter itself is not saved.

### Keyboard Shortcuts

Beardie comes with a handy list of Keyboard Shortcuts that can be configured under the `Shortcuts` tab of the Beardie Preferences. Here is a default setting:

![Keyboard Shortcuts](images/keys.png)

A useful command is **Raise/Hide Active Player Window**. For example, you are working with a document and want to change the playlist playing in a browser tab. Press the combination and Beardie brings up the browser window and switches to the player tab. Change the playlist and press the combination again. Beardie takes you back to the document window and restores the previous browser window and tab.

There are also **Players Switching Shortcuts** for switching between open players. Execute **Raise/Hide Active Player Window** to raise the current player, switch to another player, and use the command again to return to work.

If the smart mode does not work properly, you can force the player to be active with the **Set Active Player Window** command.

### Automatic Updates

Beardie will automatically notify you when a new release is available.

### Supported browser players

- **Chrome/Chromium** and browsers based on Chromium that support Chrome extensions.
- **Safari**.

The Now Playing extension uses the page's HTML media elements and the Media Session API, so it is not limited to a fixed list of sites. Media Session-only players such as SoundCloud are supported as well. For a browser track with a confident macOS Now Playing match, playing or paused, Beardie prefers the system metadata, cover art and command transport and falls back to the page when no confident match exists. Next/Previous use the macOS skip interval when the system player reports one. Notification covers are normalized to JPEG, so AVIF and TIFF artwork are supported. Play and pause commands that were in flight when the extension reconnects are retried once; other page commands are not duplicated.

### Supported native players

Native applications are discovered through the macOS Now Playing system. They appear in Beardie when the application is playing or publishes track metadata (title, artist or album) and has a regular running application. Their system cover art is used for track notifications. Applications that do not register with the Now Playing system are not exposed.

After Next/Previous, Beardie waits for the player to publish the new track before showing the track notification (up to 20 seconds for slow players), so the notification shows the track that is actually playing instead of the previous one.

### Supported Sonos players

Beardie supports [Sonos](https://www.sonos.com/) players detected on the local network. In the `Controllers` preferences tab you can enable or disable individual Sonos rooms.

When a discovered Sonos room is unreachable, player selection and pause-all poll the room with a 500 ms bound: the room is treated as not playing for pause-all, title/auto-select reads fall back to cached or neutral values, and control stays responsive instead of waiting on the Sonos network request.
