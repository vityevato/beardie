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
- [Writing legacy web strategies](developers-guide-web.md)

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
| `Beardie` | Main application (`LSUIElement`) | Status menu, Preferences, player selection, browser bridge, Sonos, legacy strategy runtime, XPC client |
| `BeardieControllers` | XPC service | Media keys, global shortcuts, volume, headphone events, Now Playing/MediaRemote execution |
| `BeardieTests` | Unit-test bundle | Tests in `BeardedSpiceTests/` for strategies, bridge, routing and Now Playing |
| `BeardieUITests` | XCUITest bundle | Local-only UI tests and screenshot capture for Preferences |
| `BeardieLaunchAtLogin` | Login item helper | Registers and launches Beardie at login |
| `restarter` | Helper executable | Relaunches the application during update/restart flows |
| `beardie-nm-connector` | Native messaging host | Chrome/Chromium native messaging bridge for the browser extension |
| `BS-Extension` | Legacy browser-extension target | Legacy web-strategy extension resources |
| `NowPlayingSafari` | Safari Web Extension appex | Modern Now Playing extension for Safari |
| `MediaRemoteAdapter` | Framework target | Vendored MediaRemote helper built from `Vendor/MediaRemoteAdapter` |
| `Prepare Extensions`, `Build Extensions`, `prepare-build` | Build/tooling targets | Generate constants, stage and embed browser extension resources |

Process boundaries:

```text
Beardie.app
  ├─ status menu, Preferences, player selection
  ├─ BrowserBridgeService ◀── WebSocket/native messaging ── Chrome / Safari extension
  ├─ SonosRoomsController ── SSDP/RxSonosLib ── Sonos speakers
  ├─ legacy strategy runtime (disabled as a player source)
  └─ NowPlayingXPCClient ── XPC ── BeardieControllers.xpc
                                        ├─ NowPlayingService ── MediaRemoteAdapterRunner ── perl ── MediaRemote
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
| [`BeardedSpice/AppDelegate.m`](../BeardedSpice/AppDelegate.m) | Application lifecycle, status menu, player-source composition, `refreshTabs`, `autoSelectTabWithForceFocused`, XPC connection |
| [`BeardedSpice/BSActiveTab.m`](../BeardedSpice/BSActiveTab.m) | The currently selected player and command dispatch through `CommandRouter`/`TabAdapter` |
| [`BeardedSpice/TabAdapter.h`](../BeardedSpice/TabAdapter.h) | Base adapter contract for tabs, native apps, Sonos and bridge tabs |
| [`BeardedSpice/runningSBApplication.m`](../BeardedSpice/runningSBApplication.m) | Shared application activation/hide and frontmost-window handling |
| [`BeardedSpice/Services/`](../BeardedSpice/Services) | Browser bridge, browser/native adapters, command routing, Now Playing XPC facade, shortcuts and updater |
| [`BeardedSpice/Sonos/`](../BeardedSpice/Sonos) | SSDP discovery, room/group state and Sonos player adapter |
| [`BeardedSpice/UI/Preferences/`](../BeardedSpice/UI/Preferences) | Preferences window and General/Controllers/Shortcuts panes |
| [`BeardedSpice/BrowserExtensionsController/`](../BeardedSpice/BrowserExtensionsController) | Extension install/status UI, native messaging manifest and legacy strategy WebSocket lifecycle |
| [`BeardedSpice/NativeApps/`](../BeardedSpice/NativeApps) | Legacy per-application adapters and registry; kept for reference, not player sources |
| [`BeardedSpice/WebApps/`](../BeardedSpice/WebApps) | Legacy web strategies, strategy cache/registry and legacy browser tab adapters; kept for reference |
| [`BeardedSpice/MediaStrategies/`](../BeardedSpice/MediaStrategies) | Bundled legacy JavaScript strategies |
| [`BeardedSpiceControllers/`](../BeardedSpiceControllers) | XPC service: protocol implementation, media keys, shortcuts, volume, headphone, MediaRemote and election controller |
| [`SharedComponents/`](../SharedComponents) | XPC protocols, shared resources, browser bridge models, Now Playing models/parser/caches |
| [`BrowserExtensions/nowplaying/`](../BrowserExtensions/nowplaying) | Modern Chrome/Safari extension: page media discovery, Media Session, bridge state and commands |
| [`BrowserExtensions/chrome/`](../BrowserExtensions/chrome), [`BrowserExtensions/sharedFiles/`](../BrowserExtensions/sharedFiles) | Legacy web-strategy extension resources |
| [`BeardedSpiceTests/`](../BeardedSpiceTests) | Unit tests for strategies, browser bridge, command routing and Now Playing |
| [`BeardieUITests/`](../BeardieUITests) | Local UI capture tests and Preferences smoke tests |
| [`BeardieLaunchAtLogin/`](../BeardieLaunchAtLogin), [`restarter/`](../restarter), [`beardie-nm-connector/`](../beardie-nm-connector) | Login helper, relaunch helper and Chrome native messaging host |
| [`Utils/`](../Utils) | Generic Objective-C helpers shared inside the app |
| [`Scripts/`](../Scripts) | Build, extension, release and documentation-check scripts |
| [`Vendor/`](../Vendor), [`submodules/`](../submodules) | Vendored MediaRemote adapter and PocketSocket |
| `build/`, `DerivedData/`, `CompilationCache.noindex/`, `.tmp/` | Generated or local artifacts; not source of truth |

## Key classes and dependencies

| Component | Responsibility | Key dependencies | Used by |
|---|---|---|---|
| [`AppDelegate`](../BeardedSpice/AppDelegate.m) | App lifecycle, status menu, composing `playerTabs`, player selection and command entry points | `BSActiveTab`, `TabAdapter`, `NowPlayingCoordinator`, `BrowserBridgeService`, `SonosRoomsController`, Preferences registries | Application runtime, AppleScript support |
| [`BSActiveTab`](../BeardedSpice/BSActiveTab.m) | Stores the selected adapter, dispatches toggle/next/previous/favorite, shows notifications | `TabAdapter`, `CommandRouter`, `MediaStrategyRegistry`, `BSVolumeControlProtocol` | `AppDelegate` |
| [`TabAdapter`](../BeardedSpice/TabAdapter.h) | Common player contract: metadata, playback state, activation, tab toggle and volume hooks | `runningSBApplication`, `BSTrack` | All player adapters |
| [`runningSBApplication`](../BeardedSpice/runningSBApplication.m) | Activation/deactivation of the owning application, KVO on `isActive`, previous-app restore | AppKit, `NSRunningApplication` | `TabAdapter` and bridge/native players |
| [`CommandRouter`](../BeardedSpice/Services/CommandRouter.swift) | Routes a command to the bridge, a targeted MediaRemote transaction, or the legacy adapter path | `BrowserBridgeService`, `NowPlayingCoordinator`, `NowPlayingRouting` | `BSActiveTab`, bridge/native adapters |
| [`BrowserBridgeService`](../BeardedSpice/Services/BrowserBridgeService.swift) | Loopback WebSocket server, native messaging manifest, connected instances/tabs, state and command acknowledgements | `BrowserBridgeModels`, PocketSocket, shared defaults | `BrowserBridgeTabAdapter`, `NowPlayingNativeTabs`, resolver |
| [`BrowserBridgeTabAdapter`](../BeardedSpice/Services/BrowserBridgeTabAdapter.swift) | One bridge tab as a player; Raise/Hide, toggle, next/previous, favorite | `BrowserBridgeService`, `CommandRouter`, `TabAdapter` | AppDelegate selection, `CommandRouter` |
| `NowPlayingBrowserTabs` | Builds/caches bridge adapters from `BrowserBridgeService.activeInstances` | `BrowserBridgeService`, `BrowserBridgeTabAdapter` | `AppDelegate.playerTabs` |
| [`BrowserTargetResolver`](../BeardedSpice/Services/BrowserTargetResolver.swift) | Scores MediaRemote clients against bridge tabs by bundle, metadata, state and freshness | Shared Now Playing and bridge models | Unit tests; currently not wired into the live routing path |
| [`NowPlayingCoordinator`](../BeardedSpice/Services/NowPlayingCoordinator.swift) | App-side XPC facade and cache for health, snapshots and synchronous command helpers | `NowPlayingXPCClient`, shared Now Playing models | `CommandRouter`, `AppDelegate`, `NowPlayingNativeTabs` |
| [`NowPlayingNativeTabs`](../BeardedSpice/Services/NowPlayingNativeTabAdapter.swift) | Builds generic native players from the MediaRemote snapshot; filters browsers, Sonos, system agents and helpers | `NowPlayingCoordinator`, `CommandRouter` | `AppDelegate.playerTabs` |
| [`NowPlayingNativeTabAdapter`](../BeardedSpice/Services/NowPlayingNativeTabAdapter.swift) | Generic native player backed by a targeted MediaRemote client | `TabAdapter`, `CommandRouter`, `runningSBApplication` | `NowPlayingNativeTabs` |
| [`NowPlayingXPCClient`](../BeardedSpice/Services/NowPlayingXPCClient.swift) | Typed wrapper around `BeardedSpiceControllersProtocol` Now Playing methods | XPC protocols, shared models | `NowPlayingCoordinator` |
| [`SonosRoomsController`](../BeardedSpice/Sonos/SonosRoomsController.swift) | SSDP discovery, room/group state, Local Network probing, `SonosRoomsChanged` notifications and retry | RxSonosLib, `UserDefaults`, `NSNotification` | `AppDelegate`, Controllers preferences |
| [`SonosTabAdapter`](../BeardedSpice/Sonos/SonosTabAdapter.swift) | Sonos group as a tab: playback, metadata, volume and progress | RxSonosLib, `TabAdapter`, `BSVolumeControlProtocol` | `SonosRoomsController.tabs` |
| [`BeardedSpiceControllers`](../BeardedSpiceControllers/BeardedSpiceControllers.swift) | XPC protocol object; forwards shortcuts, media keys and Now Playing requests | `BSCService`, `NowPlayingService`, XPC protocols | `BeardieControllers` service |
| [`BSCService`](../BeardedSpiceControllers/BSCService.swift) | Media keys, shortcut registration, volume, headphone listener and connection lifecycle | `SPMediaKeyTap`, `DDHidLib`, `BSShortcutEventTap`, `BSHeadphoneStatusListener` | XPC protocol object |
| [`NowPlayingService`](../BeardedSpiceControllers/NowPlayingService.swift) | MediaRemote client snapshots, health, command execution and caches | `MediaRemoteAdapterRunner`, `ElectionController`, shared Now Playing models | XPC protocol object |
| [`ElectionController`](../BeardedSpiceControllers/ElectionController.swift) | Serialized election override transactions, targeted commands, pause-others and recovery | `MediaRemoteAdapterRunner`, shared models | `NowPlayingService` |
| [`MediaRemoteAdapterRunner`](../BeardedSpiceControllers/MediaRemoteAdapterRunner.swift) | Runs the vendored Perl/MediaRemote adapter process with a timeout | `perl`, `MediaRemoteAdapter` resources | `NowPlayingService`, `ElectionController` |
| [`BSBrowserExtensionsController`](../BeardedSpice/BrowserExtensionsController/BSBrowserExtensionsController.m) | Extension install/status UI and legacy strategy WebSocket lifecycle | Legacy `BSStrategyWebSocketServer`, WebKit/Safari services | `AppDelegate`, Preferences |
| `BSStrategyWebSocketServer`, `MediaStrategyRegistry`, `BSStrategyCache`, `BSMediaStrategy` | Load, validate, store and enable bundled/custom legacy web strategies; serve the legacy extension bridge | JavaScript strategy files, `BSPredicateToJS`, defaults | Controllers UI, legacy web tabs |
| `NativeAppTabsRegistry`, `BSNativeAppTabsController`, `BSNativeAppTabAdapter`, `NativeApps/Tabs/*` | Legacy native adapter registry, source and per-application adapters; disabled as player sources | AppKit, AppleScript/NSRunningApplication adapters | Controllers UI; not `playerTabs` while the legacy flag is `NO` |
| `AppTabKeyEventTap`, `BSShortcuts`, `AppUpdater`, `UserNotifications` | Support services: recorder Tab interception, shortcut serialization, Sparkle updates and user notifications | CoreGraphics, KeyboardShortcuts, Sparkle, UserNotifications | AppDelegate, Preferences, Shortcuts pane |
| [`BSStrategiesPreferencesViewController`](../BeardedSpice/UI/Preferences/BSStrategiesPreferencesViewController.m) | Controllers table: Sonos rooms, native/web legacy registries, import/export and enable toggles | `SonosRoomsController`, `NativeAppTabsRegistry`, `MediaStrategyRegistry`, `BSStrategyCache` | Preferences window |
| [`BSPreferencesWindowController`](../BeardedSpice/UI/Preferences/BSPreferencesWindowController.m) | Preferences window, toolbar tabs and controller selection | General/Controllers/Shortcuts controllers | `AppDelegate` |
| [`ShortcutsPreferencesViewController`](../BeardedSpice/UI/Preferences/ShortcutsPreferencesViewController.m) | Shortcut recorders and shortcut validation UI | `BSShortcuts`, `KeyboardShortcuts` | Preferences window |
| [`MediaControllerObject`](../BeardedSpice/UI/Preferences/MediaControllerObject.m) | Row model for the Controllers table | Legacy strategy/native classes, Sonos room protocol | Controllers table |

Shared components:

| Component | Responsibility |
|---|---|
| [`BeardedSpiceControllersProtocol`](../SharedComponents/BeardedSpiceControllersProtocol.h) | App → XPC API: shortcuts, media-key app list, Now Playing snapshot/health/commands, connection close |
| [`BeardedSpiceHostAppProtocol`](../SharedComponents/BeardedSpiceHostAppProtocol.h) | XPC → app callbacks for media keys, shortcuts, volume and headphone events |
| [`BrowserBridgeModels`](../SharedComponents/BrowserBridge/BrowserBridgeModels.swift) | Wire types and protocol constants for the browser bridge |
| [`NowPlayingModels`](../SharedComponents/NowPlaying/NowPlayingModels.swift), [`NowPlayingParser`](../SharedComponents/NowPlaying/NowPlayingParser.swift), [`NowPlayingSnapshotCache`](../SharedComponents/NowPlaying/NowPlayingSnapshotCache.swift), [`ArtworkCache`](../SharedComponents/NowPlaying/ArtworkCache.swift) | MediaRemote payload parsing, model types and caches |
| [`BSSharedResources`](../SharedComponents/BSSharedResources.m), [`SharedResources`](../SharedComponents/SharedResources.swift), [`BSShortcuts`](../SharedComponents/BSShortcuts.swift) | App-group defaults, shared resources and shortcut types |

Additional support classes:

| Class | Responsibility |
|---|---|
| `BSTrack` | Normalized track metadata used by adapters and notifications |
| `BSVolumeControlProtocol` | Optional volume interface implemented by adapters that support it |
| `BSAppleScriptSupport` | AppleScript command surface for the app |
| `BSLaunchAtLogin` | Login-item registration and status |
| `BSMediaStrategyEnableButton`, `BSShortcutRecorderView`, `EHVerticalCenteredTextField` | Preferences controls and recorder views |
| `GetExtensions`, `ExtensionsMaintenance` | Extension install/status helpers and native messaging manifests |
| `BSCustomStrategyManager`, `BSStrategyVersionManager` | Legacy custom-strategy import/export and compatibility updates |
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
6. The legacy web and native sources are disabled as player sources:
   `LegacyPlayerSourcesEnabled = NO` in `AppDelegate.m`. Their code remains for
   reference and for the legacy Controllers UI; do not add new production
   dependencies on those adapters.
7. A new player type must implement `TabAdapter`, be added to the source
   composition, route its commands through `CommandRouter` where possible, and
   add selection/command tests and documentation.
8. New UI must use stable accessibility identifiers and a UI capture test when
   agents need to inspect that pane.

## Runtime flows

### Player selection

```text
hotkey / media key / menu action
  → AppDelegate action
  → autoSelectTabWithForceFocused:
      → refresh bridge state and MediaRemote snapshot
      → refreshTabs:
          playerTabs = bridge tabs + generic native tabs + Sonos tabs
          playingTabs = auto-selectable playing tabs
      → choose: one playing / frontmost / active / menu selection
  → BSActiveTab.updateActiveTab:
      → selected TabAdapter
```

`playerTabs` is the single composition point. Legacy web/native sources are not
part of it while `LegacyPlayerSourcesEnabled` is `NO`.

### Command routing

```text
BSActiveTab.toggle / next / previous / favorite
  → CommandRouter
      ├─ BrowserBridgeTabAdapter → bridge `command` message → extension
      ├─ NowPlayingNativeTabAdapter → targeted MediaRemote XPC transaction
      └─ legacy adapter method (fallback)
```

The router never changes `activeApp.activeTab`; it only delivers the command for
the selection that was already made. See
[Now Playing target resolver and player sources](nowplaying-target-resolver.md).

### Browser bridge

```text
extension starts
  → reads port/token from native messaging / shared defaults
  → connects to BrowserBridgeService over loopback WebSocket
  → hello + state (tabs, metadata, playback state)
  → app caches BrowserBridgeInstance/BrowserBridgeTab
  → command (toggle/next/previous/activate/restore) → ack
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
Controllers.viewWillAppear
  → SonosRoomsController.refresh
  → loadMediaControllerObjects
  → NSTableView rows (Sonos / Native / Web)
```

The Controllers table does not drive playback. It edits enable/disable state and
Sonos room membership; the player selection reads the resulting sources.

## Change impact matrix

| Change | Likely source files | Required docs/tests |
|---|---|---|
| Player selection or frontmost rules | `AppDelegate.m`, `NowPlayingCoordinator.swift` | `docs/nowplaying-target-resolver.md`, selection tests |
| Command routing or capabilities | `CommandRouter.swift`, `BSActiveTab.m` | `docs/nowplaying-target-resolver.md`, `CommandRouterTests` |
| Browser bridge protocol/state | `SharedComponents/BrowserBridge/`, `BrowserBridgeService.swift`, `BrowserExtensions/nowplaying/` | `docs/nowplaying-browser-bridge.md`, `BrowserBridgeTests` |
| XPC API or MediaRemote behavior | `SharedComponents/*Protocol.h`, `BeardedSpiceControllers/`, `NowPlayingXPCClient.swift`, `NowPlayingCoordinator.swift` | `docs/nowplaying-mediaremote-adapter.md`, `docs/nowplaying-controller-xpc.md`, `NowPlayingTests` |
| Election/health/recovery | `ElectionController.swift`, `NowPlayingService.swift` | `docs/nowplaying-election-watchdog.md`, `NowPlayingTests` |
| Adapter activation or Raise/Hide | `TabAdapter.h`, `runningSBApplication.m`, `BrowserBridgeTabAdapter.swift`, native/Sonos adapters | `docs/adapter-application-activation.md`, bridge tests |
| Sonos discovery or room state | `SonosRoomsController.swift`, `SonosTabAdapter.swift`, Controllers UI | `docs/nowplaying-target-resolver.md`, Sonos checks |
| Preferences UI or Controllers table | `BeardedSpice/UI/Preferences/` | UI capture tests, `.agents/skills/beardie-ui-testing/SKILL.md` |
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
| [Writing legacy web strategies](developers-guide-web.md) | Legacy strategy format and scripts | Strategy format or legacy runtime changes |
| [Supported web media players](supported-strategies.md) | Legacy strategy inventory | Legacy strategies are added/removed |
| [Apple Music app issue](apple-music-app-issue.md) | Apple Music playback/AppleScript issue context | The issue is fixed or the workaround changes |
| [`.agents/skills/beardie-ui-testing/SKILL.md`](../.agents/skills/beardie-ui-testing/SKILL.md) | UI capture, Preferences screenshots, UI tests | UI test harness, panes, identifiers or commands change |
| [`.agents/skills/beardie-safari-extension-testing/SKILL.md`](../.agents/skills/beardie-safari-extension-testing/SKILL.md) | Safari Web Extension E2E | Safari permission flow or E2E steps change |

## Known gaps

- `BrowserTargetResolver` has unit tests but is not wired into the live
  `CommandRouter` path yet. Do not describe it as the active selector.
- Legacy web and native sources are still present in the tree and in the
  Controllers UI, but they are not player sources while
  `LegacyPlayerSourcesEnabled = NO`.
- `README.md` still contains user-facing descriptions written before the
  MediaRemote/browser-bridge transition. The cleanup is intentionally deferred
  until the legacy implementations are removed; until then, the feature docs
  above are authoritative for the current behavior.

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
