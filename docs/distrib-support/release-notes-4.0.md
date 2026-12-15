# Beardie 4.0.0

Beardie 4.0 is a new foundation for controlling media players from the keyboard.
It replaces the per-site and per-application adapters with the macOS Now Playing
system, a new browser bridge, and a unified Controllers list.

## Highlights

- **Native players through macOS Now Playing.** Native applications that
  publish media information through the macOS Now Playing system now appear as
  Beardie players automatically. MediaRemote access runs in the XPC controller,
  with targeted commands and an election watchdog for reliable control.
- **New Beardie Now Playing browser extension.** The Chrome MV3 and Safari Web
  Extension share one bridge core. They discover media from page media elements
  and the Media Session API instead of a fixed list of supported sites, support
  multiple media tabs, and provide Raise/Hide, transport controls and
  play/pause retry after a reconnect.
- **System First metadata, artwork and commands.** When a browser tab or native
  player matches a macOS Now Playing client, Beardie prefers the system
  metadata, cover art and targeted transport commands, and falls back to the
  page or generic adapter when there is no confident match.
- **Stateful Controllers preferences.** The Controllers pane lists Apps, Web
  Players and Sonos rooms, supports filtering, keeps native/web exclusions and
  forgotten controllers across launches, and does not pause a controller when
  it is excluded.
- **Automatic pause-all.** Play/Pause pauses other playing players across
  matched/native clients, unmatched browser tabs and Sonos rooms while keeping
  the selected player as the target of the toggle.
- **Better notifications.** System and page artwork (including AVIF and TIFF)
  is normalized to JPEG before creating notification attachments, and
  animated covers are flattened to a single frame.
- **Sonos reliability.** Player selection and pause-all bound unreachable Sonos
  room probes to 500 ms and fall back to cached or neutral state.

## Requirements and compatibility

- macOS 27 or later is required.
- Beardie 4.0 uses the bundle identifier `land.calm.mac.beardie` (with
  `.controllers`, `.launcher`, `.restarter` and `.nowplaying.safari` for the
  embedded components).
- Install the updated **Beardie Now Playing** Chrome extension (version 4.0.0,
  build 86). The native messaging host name `com.calm-apps.mac.beardie` and
  connector identifier `com.calm_apps.mac.beardie.nm.connector` are intentionally
  unchanged to remain compatible with the existing Chrome Web Store item.
- The Safari Now Playing extension is bundled with the app and must be enabled
  in Safari settings.

## Under the hood

- The XPC controller and its media-key, headphone and volume services were
  migrated to Swift while keeping the Objective-C and XPC interfaces stable.
- Dependencies moved to Swift Package Manager: RxSwift/RxSonosLib, Sparkle 2,
  MASPreferences, KeyboardShortcuts, CocoaLumberjack, AEXML and swift-log.
- The legacy per-application native adapters, legacy web strategies and the
  legacy web extension were removed.
- Release builds are signed with a Developer ID certificate and notarized by
  Apple.
