# Beardie developer architecture

This document is the entry point for navigating the Beardie source tree. It
maps targets, directories, key classes, runtime flows and dependency rules. It
is not a replacement for the feature documents in `docs/`: use this map to find
the right file, then read the focused document for behavior and invariants.

Detailed documents:

- [Now Playing target resolver and player sources](nowplaying-target-resolver.md)
- [Browser bridge protocol and extensions](nowplaying-browser-bridge.md)
- [MediaRemote adapter inside the XPC controller](nowplaying-mediaremote-adapter.md)
- [XPC controller structure and lifecycle](nowplaying-controller-xpc.md)
- [Election transactions and recovery](nowplaying-election-watchdog.md)
- [Application activation and tab adapters](adapter-application-activation.md)
- [Release build, signing, notarization and publishing](release.md)

## How to use this document

- Need to find a target or a source directory? Start with
  [Targets and processes](#targets-and-processes) and
  [Source tree](#source-tree).
- Need to understand which object owns a behavior? Use
  [Key classes and dependencies](#key-classes-and-dependencies).
- Need to make a change and find every affected area? Use
  [Change impact matrix](#change-impact-matrix).
- Need to find the document that must be updated? Use
  [Documentation map](#documentation-map).

This map is deliberately about ownership and dependency direction, not about
every method. If a class is described incorrectly here, update this document in
the same change that changes the class.

## Targets and processes

| Target | Kind | Responsibility |
|---|---|---|
| `Beardie` | Main application (`LSUIElement`) | Status menu, Preferences, player selection, browser bridge, Sonos, XPC client |
| `BeardieControllers` | XPC service | Media keys, global shortcuts, volume, headphone events, Now Playing/MediaRemote execution |
| `BeardieTests` | Unit-test bundle | Tests in `BeardedSpiceTests/` for bridge, routing and Now Playing |
| `BeardieUITests` | XCUITest bundle | Local-only UI tests and screenshot capture for Preferences |
| `BeardieLaunchAtLogin` | Login item helper | Registers and launches Beardie at login |
| `restarter` | Helper executable | Relaunches the application during update/restart flows |
| `beardie-nm-connector` | Native messaging host | Chrome/Chromium native messaging bridge for the browser extension |
| `NowPlayingSafari` | Safari Web Extension appex | Modern Now Playing extension for Safari |
| `MediaRemoteAdapter` | Framework target | Vendored MediaRemote helper built from `Vendor/MediaRemoteAdapter` |
| `Prepare Extensions`, `Build Extensions`, `prepare-build` | Build/tooling targets | Generate constants, stage and embed browser extension resources |

Process boundaries:

```text
Beardie.app
  ├─ status menu, Preferences, player selection
  ├─ BrowserBridgeService ◀── WebSocket/native messaging ── Chrome / Safari extension
  ├─ SonosRoomsController ── SSDP/RxSonosLib ── Sonos speakers
  └─ NowPlayingXPCClient ── XPC ── BeardieControllers.xpc
                                        ├─ NowPlayingService ── MediaRemoteAdapterRunner ── perl ── MediaRemote
                                        │     └─ track watch ── MediaRemoteStreamRunner ── perl (stream)
                                        ├─ ElectionController
                                        └─ media keys, shortcuts, volume, headphone listener
```

Swift Package Manager dependencies include `RxSonosLib`, `RxSSDP`, `RxSwift`,
`CocoaLumberjack`, `Sparkle`, `MASPreferences`, `KeyboardShortcuts`, `AEXML`
and `swift-log`. The private MediaRemote framework is not linked into `Beardie`;
it is loaded only by the XPC-side adapter runner.

## Source tree

| Path | Responsibility |
|---|---|
| [`BeardedSpice/AppDelegate.swift`](../BeardedSpice/AppDelegate.swift) | Application lifecycle, status menu, player-source composition, `refreshTabs`, `autoSelectTabWithForceFocused`, XPC connection |
| [`BeardedSpice/BSActiveTab.m`](../BeardedSpice/BSActiveTab.m) | The currently selected player and command dispatch through `CommandRouter`/`TabAdapter` |
| [`BeardedSpice/TabAdapter.h`](../BeardedSpice/TabAdapter.h) | Base adapter contract for tabs, native apps, Sonos and bridge tabs |
| [`BeardedSpice/runningSBApplication.m`](../BeardedSpice/runningSBApplication.m) | Shared application activation/hide and frontmost-window handling |
| [`BeardedSpice/Services/`](../BeardedSpice/Services) | Browser bridge, player adapters, command routing, Now Playing XPC facade, shortcuts and updater |
| [`BeardedSpice/Sonos/`](../BeardedSpice/Sonos) | SSDP discovery, room/group state and Sonos player adapter |
| [`BeardedSpice/UI/Preferences/`](../BeardedSpice/UI/Preferences) | Preferences window and General/Controllers/Shortcuts panes |
| [`BeardedSpice/BrowserExtensionsController/`](../BeardedSpice/BrowserExtensionsController) | Extension install sheet and native messaging manifest |
| [`BeardedSpiceControllers/`](../BeardedSpiceControllers) | XPC service: protocol implementation, media keys, shortcuts, volume, headphone, MediaRemote and election controller |
| [`SharedComponents/`](../SharedComponents) | XPC protocols, shared resources, browser bridge models, Now Playing models/parser/caches |
| [`BrowserExtensions/nowplaying/`](../BrowserExtensions/nowplaying) | Modern Chrome/Safari extension: page media discovery, Media Session, bridge state and commands |
| [`BeardedSpiceTests/`](../BeardedSpiceTests) | Unit tests for browser bridge, command routing and Now Playing |
| [`BeardieUITests/`](../BeardieUITests) | Local UI capture tests and Preferences smoke tests |
| [`BeardieLaunchAtLogin/`](../BeardieLaunchAtLogin), [`restarter/`](../restarter), [`beardie-nm-connector/`](../beardie-nm-connector) | Login helper, relaunch helper and Chrome native messaging host |
| [`Utils/`](../Utils) | Generic Objective-C helpers shared inside the app |
| [`Scripts/`](../Scripts) | Build, extension, release and documentation-check scripts; see [`Scripts/README.md`](../Scripts/README.md). Root [`build-release.sh`](../build-release.sh) execs `Scripts/build-release.sh` with a release/beta tag for the full release, notarization, feed and publish pipeline (`--no-notarize` skips notarization) |
| [`Vendor/`](../Vendor), [`submodules/`](../submodules) | Vendored MediaRemote adapter and PocketSocket |
| `build/`, `DerivedData/`, `CompilationCache.noindex/`, `.tmp/` | Generated or local artifacts; not source of truth |

## Key classes and dependencies

| Component | Responsibility | Key dependencies | Used by |
|---|---|---|---|
| [`AppDelegate`](../BeardedSpice/AppDelegate.swift) | App lifecycle, status menu, composing `playerTabs`, player selection and command entry points | `BSActiveTab`, `TabAdapter`, `NowPlayingCoordinator`, `BrowserBridgeService`, `SonosRoomsController`, Preferences controllers | Application runtime, AppleScript support |
| [`BSActiveTab`](../BeardedSpice/BSActiveTab.m) | Stores the selected adapter, dispatches toggle/next/previous/favorite, shows notifications | `TabAdapter`, `CommandRouter`, `BSVolumeControlProtocol` | `AppDelegate` |
| [`TabAdapter`](../BeardedSpice/TabAdapter.h) | Common player contract: metadata, playback state, activation, tab toggle and volume hooks | `runningSBApplication`, `BSTrack` | All player adapters |
| [`runningSBApplication`](../BeardedSpice/runningSBApplication.m) | Activation/deactivation of the owning application, KVO on `isActive`, previous-app restore | AppKit, `NSRunningApplication` | `TabAdapter` and bridge/native players |
| [`CommandRouter`](../BeardedSpice/Services/CommandRouter.swift) | System First command routing: live-client validation, targeted MediaRemote for a matched client, bridge page fallback, post-command state verification, automatic pause-all on play/pause, Sonos next/previous through the adapter and identity-aware track-change watch scheduling | `BrowserBridgeService`, `NowPlayingCoordinator`, `NowPlayingRouting`, `BrowserTargetResolver`, `TrackChangeNotifier` | `BSActiveTab`, bridge/native adapters, Sonos |
| [`BrowserBridgeService`](../BeardedSpice/Services/BrowserBridgeService.swift) | Loopback WebSocket server, native messaging manifest, connected instances/tabs, state and command acknowledgements, one retry of orphaned `play`/`pause` page commands on reconnect | `BrowserBridgeModels`, PocketSocket, shared defaults | `BrowserBridgeTabAdapter`, `NowPlayingNativeTabs`, resolver |
| [`BrowserBridgeTabAdapter`](../BeardedSpice/Services/BrowserBridgeTabAdapter.swift) | One bridge tab as a player; System First metadata/artwork merge, Raise/Hide, toggle, next/previous, favorite | `BrowserBridgeService`, `CommandRouter`, `TabAdapter` | AppDelegate selection, `CommandRouter` |
| `NowPlayingBrowserTabs` | Builds/caches bridge adapters from `BrowserBridgeService.activeInstances` and merges the matched MediaRemote metadata and artwork (System First) | `BrowserBridgeService`, `NowPlayingCoordinator`, `BrowserTargetResolver`, `BrowserBridgeTabAdapter` | `AppDelegate.playerTabs` |
| [`BrowserTargetResolver`](../BeardedSpice/Services/BrowserTargetResolver.swift) | Scores MediaRemote clients against bridge tabs by bundle, metadata, state and freshness; reverse matching enriches browser metadata, artwork and command routing from the system client | Shared Now Playing and bridge models | `NowPlayingBrowserTabs`, `CommandRouter`, unit tests |
| [`NowPlayingCoordinator`](../BeardedSpice/Services/NowPlayingCoordinator.swift) | App-side XPC facade and cache for health, snapshots, artwork files (bounded retry, targeted-read fallback, track-scoped cache with orphan purge) and synchronous command helpers | `NowPlayingXPCClient`, shared Now Playing models, app Caches | `CommandRouter`, `AppDelegate`, `NowPlayingNativeTabs`, `NowPlayingBrowserTabs` |
| [`NowPlayingNativeTabs`](../BeardedSpice/Services/NowPlayingNativeTabAdapter.swift) | Builds generic native players from the MediaRemote snapshot and prefetches playing clients' artwork; filters browsers, Sonos, system agents, helpers and controllers disabled in Preferences | `NowPlayingCoordinator`, `ControllerRegistry`, `CommandRouter` | `AppDelegate.playerTabs` |
| [`ControllerRegistry`](../BeardedSpice/Services/ControllerRegistry.swift) | Persistent native/web controller list, JSON storage, discovery from the raw MediaRemote snapshot and browser bridge state, enabled flags, forget, filtering, `ControllerRegistryDidChange` and exclusion sets | `NowPlayingNativeTabs`, `BrowserBridgeService`, `NowPlayingCoordinator`, app-group storage | `NowPlayingNativeTabs`, `NowPlayingBrowserTabs`, `CommandRouter`, Controllers pane, `AppDelegate` |
| [`ControllerExclusion`](../BeardedSpice/Services/ControllerRegistry.swift) | Checks the selected `TabAdapter` against the registry and clears an excluded active player without pausing it before re-election | `ControllerRegistry`, `BSActiveTab`, native/bridge adapters | `AppDelegate` |
| [`NowPlayingNativeTabAdapter`](../BeardedSpice/Services/NowPlayingNativeTabAdapter.swift) | Generic native player backed by a targeted MediaRemote client; System First artwork, playback and commands | `TabAdapter`, `CommandRouter`, `NowPlayingCoordinator`, `runningSBApplication` | `NowPlayingNativeTabs` |
| [`NowPlayingXPCClient`](../BeardedSpice/Services/NowPlayingXPCClient.swift) | Typed wrapper around `BeardedSpiceControllersProtocol` Now Playing methods | XPC protocols, shared models | `NowPlayingCoordinator` |
| [`TrackChangeNotifier`](../BeardedSpice/Services/TrackChangeNotifier.swift) | Identity-aware track-change notification: 2 s debounce, XPC stream watch (MediaRemote) or bounded identity polling (Sonos), adapter refresh on the observed change, 20 s show-on-timeout window, generation cancellation on rapid presses | `NowPlayingCoordinator`, `TrackChangeServices`, `SonosTabAdapter`, `BSActiveTab` | `CommandRouter` |
| [`SonosRoomsController`](../BeardedSpice/Sonos/SonosRoomsController.swift) | SSDP discovery, room/group state, Local Network probing, `SonosRoomsChanged` notifications and retry | RxSonosLib, `UserDefaults`, `NSNotification` | `AppDelegate`, Controllers preferences |
| [`SonosTabAdapter`](../BeardedSpice/Sonos/SonosTabAdapter.swift) | Sonos group as a tab: playback, metadata, volume and progress; selection/pause status reads poll with a 500 ms bound and cached/safe fallbacks; lightweight `trackIdentity()` read for the track-change watch | RxSonosLib, `TabAdapter`, `BSVolumeControlProtocol` | `SonosRoomsController.tabs`, `CommandRouter` |
| [`BeardedSpiceControllers`](../BeardedSpiceControllers/BeardedSpiceControllers.swift) | XPC protocol object; forwards shortcuts, media keys and Now Playing requests | `BSCService`, `NowPlayingService`, XPC protocols | `BeardieControllers` service |
| [`BSCService`](../BeardedSpiceControllers/BSCService.swift) | Media keys, shortcut registration, volume, headphone listener and connection lifecycle | `SPMediaKeyTap`, `DDHidLib`, `BSShortcutEventTap`, `BSHeadphoneStatusListener` | XPC protocol object |
| [`NowPlayingService`](../BeardedSpiceControllers/NowPlayingService.swift) | MediaRemote client snapshots, artwork fetch/cache (bounded wait plus verified targeted read for MIME-only clients, mixed-read rejection, stale track-scoped entry removal), health, command execution and the identity-aware track watch (stream window, bundle guard, seeded baseline) | `MediaRemoteAdapterRunner`, `MediaRemoteStreamRunner`, `ElectionController`, `NowPlayingTrackWatchController`, shared Now Playing models, `ArtworkCache` | XPC protocol object |
| [`ElectionController`](../BeardedSpiceControllers/ElectionController.swift) | Serialized election override transactions, targeted commands, pause-others and recovery | `MediaRemoteAdapterRunner`, shared models | `NowPlayingService` |
| [`MediaRemoteAdapterRunner`](../BeardedSpiceControllers/MediaRemoteAdapterRunner.swift) | Runs the vendored Perl/MediaRemote adapter process with concurrent stdout/stderr reads and a timeout | `perl`, `MediaRemoteAdapter` resources | `NowPlayingService`, `ElectionController` |
| [`MediaRemoteStreamRunner`](../BeardedSpiceControllers/MediaRemoteStreamRunner.swift) | Runs the adapter `stream` command as a separate long-lived process and delivers stdout line by line; never occupies the one-shot runner's serial slot | `perl`, `MediaRemoteAdapter` resources | `NowPlayingTrackWatchController` |
| [`BSBrowserExtensionsController`](../BeardedSpice/BrowserExtensionsController/BSBrowserExtensionsController.swift) | Opens the browser-extension install sheet | `GetExtensions`, Preferences window | General Preferences |
| `AppTabKeyEventTap`, `BSShortcuts`, `AppUpdater`, `UserNotifications` | Support services: recorder Tab interception, shortcut serialization, Sparkle updates and user notifications | CoreGraphics, KeyboardShortcuts, Sparkle, UserNotifications | AppDelegate, Preferences, Shortcuts pane |
| [`BSStrategiesPreferencesViewController`](../BeardedSpice/UI/Preferences/BSStrategiesPreferencesViewController.swift) | MASPreferences host for the SwiftUI Controllers pane: Apps/Web Players/Sonos groups, filter, enable toggles, forget confirmation | `ControllersStore`, `ControllerRegistry`, `SonosRoomsController` | Preferences window |
| [`BSPreferencesWindowController`](../BeardedSpice/UI/Preferences/BSPreferencesWindowController.m) | Preferences window, toolbar tabs and controller selection | General/Controllers/Shortcuts controllers | `AppDelegate` |
| [`ShortcutsPreferencesViewController`](../BeardedSpice/UI/Preferences/ShortcutsPreferencesViewController.m) | Shortcut recorders and shortcut validation UI | `BSShortcuts`, `KeyboardShortcuts` | Preferences window |

Shared components:

| Component | Responsibility |
|---|---|
| [`BeardedSpiceControllersProtocol`](../SharedComponents/BeardedSpiceControllersProtocol.h) | App → XPC API: shortcuts, media-key app list, Now Playing snapshot/health/commands/track watch, connection close |
| [`BeardedSpiceHostAppProtocol`](../SharedComponents/BeardedSpiceHostAppProtocol.h) | XPC → app callbacks for media keys, shortcuts, volume and headphone events |
| [`BrowserBridgeModels`](../SharedComponents/BrowserBridge/BrowserBridgeModels.swift) | Wire types and protocol constants for the browser bridge |
| [`NowPlayingModels`](../SharedComponents/NowPlaying/NowPlayingModels.swift), [`NowPlayingParser`](../SharedComponents/NowPlaying/NowPlayingParser.swift), [`NowPlayingSnapshotCache`](../SharedComponents/NowPlaying/NowPlayingSnapshotCache.swift), [`ArtworkCache`](../SharedComponents/NowPlaying/ArtworkCache.swift), [`NowPlayingTrackWatch`](../SharedComponents/NowPlaying/NowPlayingTrackWatch.swift) | MediaRemote payload parsing, model types, caches and the track-watch state machine/line evaluation |
| [`BSSharedResources`](../SharedComponents/BSSharedResources.m), [`SharedResources`](../SharedComponents/SharedResources.swift), [`BSShortcuts`](../SharedComponents/BSShortcuts.swift) | App-group defaults, shared resources and shortcut types |

Additional support classes:

| Class | Responsibility |
|---|---|
| `BSTrack` | Normalized track metadata used by adapters and notifications |
| `BSVolumeControlProtocol` | Optional volume interface implemented by adapters that support it |
| `BSAppleScriptSupport` | AppleScript command surface for the app |
| `BSLaunchAtLogin` | Login-item registration and status |
| `BSShortcutRecorderView`, `EHVerticalCenteredTextField` | Preferences controls and recorder views |
| `GetExtensions`, `ExtensionsMaintenance` | Extension install sheet and native messaging manifests |
| `BSHeadphoneStatusListener`, `BSShortcutEventTap` | XPC-side headphone and shortcut event helpers |

## Dependency rules

1. `Beardie` does not link the private MediaRemote framework and does not run
   `perl`. All MediaRemote access goes through XPC and
   `BeardedSpiceControllersProtocol`.
2. `SharedComponents` is the boundary shared by the app and the XPC service. It
   must not import AppKit/UI code from the main application.
3. Browser page/media logic belongs to the extension JavaScript. The app owns
   only the bridge transport, tab model, selection and Raise/Hide.
4. Sonos access belongs to `SonosRoomsController`/`SonosTabAdapter` through
   RxSonosLib. Do not add a second SSDP path.
5. Player sources are composed in `AppDelegate.playerTabs`. `BSActiveTab` stores
   the selection and dispatches commands; it must not select a player itself.
6. Player sources are the browser bridge, `NowPlayingNativeTabs` and Sonos.
   The legacy web strategies, their runtime and the legacy browser extension
   were removed in Stage 6. The per-application native adapters were removed in
   Stage 5.
7. A new player type must implement `TabAdapter`, be added to the source
   composition, route its commands through `CommandRouter` where possible, and
   add selection/command tests and documentation.
8. New UI must use stable accessibility identifiers and a UI capture test when
   agents need to inspect that pane.
9. Native/web exclusions are owned by `ControllerRegistry` and applied by
   `NowPlayingNativeTabs`, `NowPlayingBrowserTabs`, `CommandRouter` and the XPC
   controller. Sonos rooms keep their existing `SonosRoom.enabled` /
   `DisabledSonosRooms` path and are never stored in the registry.

## Runtime flows

### Player selection

```text
hotkey / media key / menu action
  → AppDelegate action
  → autoSelectTabWithForceFocused:
      → refresh bridge state and MediaRemote snapshot
      → refreshTabs:
          playerTabs = filtered bridge tabs + filtered generic native tabs + Sonos tabs
          playingTabs = auto-selectable playing tabs
      → choose: one playing / frontmost / active / menu selection
  → BSActiveTab.updateActiveTab:
      → selected TabAdapter
```

`playerTabs` is the single composition point. It contains bridge tabs,
generic native players from the MediaRemote client list and Sonos rooms.
Native and web players disabled in the Controllers pane are removed from both
source lists, so selection, the status menu, media keys, pause-all and player
switching never see them. Sonos keeps its existing `SonosRoom.enabled` path.

### Working queue and status menu

`AppDelegate` serializes player actions, selection and command dispatch on the
`com.beardedspice.working.serial` queue. AppKit and the status menu stay on the
main queue. The two queues never wait on each other synchronously:

- system sleep/wake and session notifications enqueue work on the working queue
  asynchronously instead of `dispatch_sync` from the main queue;
- `refreshTabs` builds the ordered player list and `playingTabs` on the working
  queue, then applies status-menu item changes on the main queue asynchronously;
- player selection and player rotation read the working-queue-owned
  `orderedPlayerTabs` snapshot instead of the `NSMenu`, and status checkmarks are
  updated on main from a selection snapshot;
- registry changes and menu actions update the status menu on the next main-queue
  turn without waiting for main from the working queue.

This matters because selection and command dispatch call activation, bridge and
AppKit helpers that synchronously require the main queue. A synchronous wait from
main into the working queue (for example during a sleep notification while a tab
refresh is in progress) would deadlock both queues.

### Command routing

```text
BSActiveTab.toggle / next / previous / favorite
  → CommandRouter (System First)
      ├─ matched MediaRemote client → targeted XPC transaction
      ├─ BrowserBridgeTabAdapter without a usable match → bridge `command` → extension
      ├─ NowPlayingNativeTabAdapter → targeted MediaRemote XPC transaction
      └─ TabAdapter method (fallback, Sonos)

play/pause toggle
  → CommandRouter.pauseOtherPlayingPlayers(excluding: selected)
      ├─ other matched / native clients → targeted pause
      ├─ unmatched browser tabs → bridge `pause`
      └─ playing Sonos rooms → TabAdapter.pause()
  → selected player's command
```

The router never changes `activeApp.activeTab`; it only delivers the command for
the selection that was already made. A bridge tab with a confident MediaRemote
match never uses the page transport first. See
[Now Playing target resolver and player sources](nowplaying-target-resolver.md).

### Browser bridge

```text
extension starts
  → reads port/token from native messaging / shared defaults
  → connects to BrowserBridgeService over loopback WebSocket
  → hello + state (tabs, metadata, playback state)
  → app caches BrowserBridgeInstance/BrowserBridgeTab
  → command (play/pause/toggle/next/previous/activate/restore) → ack
  → disconnected play/pause retried once on same-instance hello before deadline
```

The page side lives in `BrowserExtensions/nowplaying/`; the app side lives in
`BrowserBridgeService` and `BrowserBridgeTabAdapter`. See
[Browser bridge protocol and extensions](nowplaying-browser-bridge.md).

### MediaRemote and XPC

```text
NowPlayingCoordinator
  → NowPlayingXPCClient
  → BeardieControllers.xpc
      → NowPlayingService
          ├─ MediaRemoteAdapterRunner (clients/health)
          └─ ElectionController (targeted command transaction)
```

The app never sees the private framework directly. The XPC API and health gate
are documented in [MediaRemote adapter inside the XPC controller](nowplaying-mediaremote-adapter.md)
and [Election transactions and recovery](nowplaying-election-watchdog.md).

### Sonos discovery

```text
SonosRoomsController
  → RxSonosLib SSDP scan
  → rooms/groups
  → SonosTabAdapter per group
  → SonosRoomsChanged only when the group list changes
  → AppDelegate.playerTabs / Controllers preferences
```

Local Network permission is required by macOS. The detailed behavior, retry and
permission caveats are in
[Now Playing target resolver and player sources](nowplaying-target-resolver.md#sonos-discovery).

### Preferences and Controllers

```text
Preferences toolbar
  → General / Controllers / Shortcuts controller
ControllersPreferencesViewController.loadView
  → NSHostingView(ControllersPaneView)
Controllers viewWillAppear
  → SonosRoomsController.refresh
  → ControllerRegistry.refreshDiscovery
  → ControllersStore rebuilds Apps / Web Players / Sonos groups
```

`ControllersPreferencesViewController` remains the MASPreferences controller
(`viewIdentifier`, `toolbarItemImage`, `toolbarItemLabel`, `initialKeyView`) and
hosts SwiftUI content. The pane edits the persistent native/web registry and the
existing Sonos room membership; the player selection reads the resulting
sources.

`ControllerRegistry` stores only native and web records in
`Controllers/registry.json` in the app-group container. Discovery runs from the
raw MediaRemote snapshot and `BrowserBridgeService.activeInstances` with
`mediaTitle != nil`, without polling: panel opening, `AppDelegate.refreshTabs`,
bridge `state` messages and stored Now Playing snapshots trigger it. Visible
changes post `ControllerRegistryDidChange`; `lastSeen`-only updates do not, to
avoid a discovery feedback loop. The registry always keeps `lastSeen` current
for disabled controllers.

Checkbox changes send `setExcludedNowPlayingBundleIdentifiers:` to the XPC
controller and, when the active player became excluded,
`ControllerExclusion.dropExcludedActiveTab` clears it **without** calling
`pause`, then normal selection picks the next eligible player. An empty result
leaves no active player. Forget removes a record; it does not stop playback.

## Change impact matrix

| Change | Likely source files | Required docs/tests |
|---|---|---|
| Player selection or frontmost rules | `AppDelegate.swift`, `NowPlayingCoordinator.swift` | `docs/nowplaying-target-resolver.md`, selection tests |
| Command routing or capabilities | `CommandRouter.swift`, `BSActiveTab.m` | `docs/nowplaying-target-resolver.md`, `CommandRouterTests` |
| Browser player metadata or system matching | `BrowserBridgeTabAdapter.swift`, `NowPlayingNativeTabAdapter.swift`, `BrowserTargetResolver.swift`, `NowPlayingBrowserTabs`, `NowPlayingCoordinator.swift`, `UserNotifications.swift` | `docs/nowplaying-target-resolver.md`, `docs/nowplaying-browser-bridge.md`, `BrowserBridgeTests`, `NowPlayingTests`, `NowPlayingArtworkResolutionTests`, `NotificationArtworkTests` |
| Browser bridge protocol/state | `SharedComponents/BrowserBridge/`, `BrowserBridgeService.swift`, `BrowserExtensions/nowplaying/` | `docs/nowplaying-browser-bridge.md`, `BrowserBridgeTests` |
| XPC API or MediaRemote behavior | `SharedComponents/*Protocol.h`, `BeardedSpiceControllers/`, `NowPlayingXPCClient.swift`, `NowPlayingCoordinator.swift` | `docs/nowplaying-mediaremote-adapter.md`, `docs/nowplaying-controller-xpc.md`, `NowPlayingTests` |
| Election/health/recovery | `ElectionController.swift`, `NowPlayingService.swift` | `docs/nowplaying-election-watchdog.md`, `NowPlayingTests` |
| Adapter activation or Raise/Hide | `TabAdapter.h`, `runningSBApplication.m`, `BrowserBridgeTabAdapter.swift`, NowPlaying native/Sonos adapters | `docs/adapter-application-activation.md`, bridge tests |
| Sonos discovery or room state | `SonosRoomsController.swift`, `SonosTabAdapter.swift`, Controllers UI | `docs/nowplaying-target-resolver.md`, Sonos checks |
| Preferences UI or Controllers pane | `BeardedSpice/UI/Preferences/`, `ControllerRegistry.swift` | UI capture tests, `.agents/skills/beardie-ui-testing/SKILL.md` |
| Controller identity, exclusions or pause-all filtering | `ControllerRegistry.swift`, `NowPlayingNativeTabAdapter.swift`, `BrowserBridgeTabAdapter.swift`, `CommandRouter.swift`, `NowPlayingService.swift` | `docs/nowplaying-target-resolver.md`, `docs/nowplaying-controller-xpc.md`, `ControllerRegistryTests` |
| Build targets, scripts or source layout | `Beardie.xcodeproj`, `Scripts/`, top-level directories | this document, `README.md`, `AGENTS.md` |

## Documentation map

`AGENTS.md` is the compact agent-facing index. This table is the
developer-facing version with update triggers.

| Document | Read when | Update when |
|---|---|---|
| [`README.md`](../README.md) | User-visible features, install, build requirements | User-visible behavior, requirements, supported players or build steps change |
| [`AGENTS.md`](../AGENTS.md) | Agent workflow, commands, repository rules | Rules, targets, commands or agent workflow change |
| [Developer architecture](developer-architecture.md) | Finding targets, directories, classes or dependencies | This map becomes inaccurate |
| [Now Playing target resolver and player sources](nowplaying-target-resolver.md) | Selection, command routing, browser/native/Sonos players | Selection, routing, source composition or Sonos behavior changes |
| [Browser bridge protocol and extensions](nowplaying-browser-bridge.md) | Bridge messages, Chrome/Safari extension lifecycle | Wire protocol, extension behavior or bridge state changes |
| [MediaRemote adapter inside the XPC controller](nowplaying-mediaremote-adapter.md) | MediaRemote snapshot, commands, XPC adapter | Adapter, XPC Now Playing API or health gate changes |
| [XPC controller structure and lifecycle](nowplaying-controller-xpc.md) | XPC service files, connections, migration state | Controller structure or lifecycle changes |
| [Election transactions and recovery](nowplaying-election-watchdog.md) | Override transactions, targeted commands, recovery | Election, health or recovery behavior changes |
| [Application activation and tab adapters](adapter-application-activation.md) | Raise/Hide, app activation, adding an adapter | `TabAdapter`, `runningSBApplication` or activation rules change |
| [`.agents/skills/beardie-ui-testing/SKILL.md`](../.agents/skills/beardie-ui-testing/SKILL.md) | UI capture, Preferences screenshots, UI tests | UI test harness, panes, identifiers or commands change |
| [`.agents/skills/beardie-safari-extension-testing/SKILL.md`](../.agents/skills/beardie-safari-extension-testing/SKILL.md) | Safari Web Extension E2E | Safari permission flow or E2E steps change |
| [Release build, signing, notarization and publishing](release.md) | Release archive/export, signing verification, notarization, Sparkle signing, publish artifacts | Signing, bundle IDs, release script, verification, notarization or publish steps change |
| [Scripts reference](../Scripts/README.md) | Need to run or change a script under `Scripts/` | Script arguments, modes, environment variables, outputs or workflows change |

## Known gaps

- `BrowserTargetResolver` has unit tests and is used by
  `NowPlayingBrowserTabs` for System First metadata and artwork enrichment, but
  it is not wired into the live `CommandRouter` path yet. Do not describe it as
  the active selector.
- The per-application native adapters were removed in Stage 5; native players
  come only from `NowPlayingNativeTabs`. Applications that do not register with
  MediaRemote are not exposed.

## Maintenance checklist

Before editing source:

1. Identify the affected layer and classes in this document.
2. Read the linked feature document for that layer.
3. Note which documents and tests the change is expected to touch.

After editing source:

1. Update the source tree or class table if ownership or dependencies changed.
2. Update the affected feature documents in the same iteration.
3. Check `README.md` and `AGENTS.md` for contradictions: features, defaults,
   supported players, build/test commands, target names, paths, test counts and
   disabled/legacy behavior.
4. Run `Scripts/check-docs.sh` to verify local links and required paths.
5. If no documentation needed a change, state that explicitly and why.
