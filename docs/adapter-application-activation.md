# Application activation and tab adapters

- Date: 2026-11-29.
- Scope: how Beardie raises and hides an application behind a player, which
  layer owns that behavior, and what a tab adapter must and must not implement.
- Applies to native applications, Sonos, legacy web tabs and the Now Playing
  browser bridge.

## Why this document exists

The Now Playing browser bridge originally bypassed Beardie's shared
application-activation path. It implemented its own activation with a 0.6-second
poll of `NSWorkspace.frontmostApplication` and kept only a browser bundle
identifier to restore the previous application. That produced:

- false `raise result=true` while the browser stayed behind another app;
- repeated Raise instead of Hide because the tab was marked raised but was not
  actually frontmost;
- no restoration of the exact window that was focused before Raise.

The common mechanism already existed and was used by native applications,
Sonos and the legacy web adapters. The bridge adapter must use it too. This
document records the model so a later adapter does not repeat the mistake.

## The rules

1. **Application activation and hiding belong to the common layer**
   (`TabAdapter` + `runningSBApplication`), not to individual adapters.
2. **An adapter owns only its app-specific behavior**: tab/window switching,
   media commands, menu actions, strategy lookups and similar.
3. **`activateWithOptions` return value is not proof of activation.** It only
   means that the request was sent. The truth is the KVO change of
   `NSRunningApplication.isActive`.
4. **Do not poll `NSWorkspace.frontmostApplication` to confirm activation.**
   It is a global snapshot and can lag. Observe the per-process `isActive`
   property instead.
5. **If activation confirmation times out on a new macOS version, fix the
   common layer once.** Every adapter should benefit from the fix; do not add a
   browser-only or adapter-only workaround.

During the Now Playing transition the legacy site-specific web adapters and the
old per-application native adapters remain in the source tree for reference but
are not registered as player sources. The active sources are the browser
bridge, the generic MediaRemote native players (`NowPlayingNativeTabs`) and
Sonos.

## The shared mechanism

Class hierarchy:

```text
BSNativeAppTabAdapter ───┐
SonosTabAdapter ─────────┤
BSWebTabAdapter ─────────┤
BrowserBridgeTabAdapter ─┘
          │ inherit
          v
       TabAdapter
          │ uses
          v
 runningSBApplication
          │ wraps
          v
 NSRunningApplication
          │ observe
          v
   KVO on isActive
```

`BSWebTabSafariAdapter` and `BSWebTabChromeAdapter` inherit `BSWebTabAdapter`;
all other adapters listed above inherit `TabAdapter` directly.

`TabAdapter` requires an `application` object:

```objc
@property (readonly) runningSBApplication *application;
```

The base implementation of Raise/Hide uses it:

```objc
- (BOOL)activateAppWithHoldFrontmost:(BOOL)hold;
- (BOOL)deactivateApp;
```

Adapters that do not implement `application` cannot use the common path. The
Now Playing bridge adapter originally returned `false` from both methods and
never provided `application`; that is how the shared behavior was lost.

### Raise

```text
TabAdapter.activateAppWithHoldFrontmost:YES
  -> runningSBApplication.activateWithHoldFrontmost:
     -> holdCurrentFrontmost
        save the current frontmost application
        save its focused AX window
     -> NSRunningApplication.activateWithOptions(.activateAllWindows)
     -> observe NSRunningApplication.isActive through KVO
     -> wait up to COMMAND_TIMEOUT (3 seconds)
     -> return the actual isActive value
```

The saved previous application and its focused AX window are what make Hide
return to the exact window the user worked in, not just to the application.

### Hide

```text
TabAdapter.deactivateApp
  -> only when application.wasActivated && application is frontmost
     -> runningSBApplication.hide
        -> repairFrontmost
           activate the saved previous application
           AXRaise its saved focused AX window
```

`wasActivated` is set by `activateWithHoldFrontmost` to the real `isActive`
value. If the browser was already frontmost before Raise, `wasActivated` stays
false and Hide does not switch applications; it only restores the tab/window.

### Why KVO on `isActive`

Apple documents `NSRunningApplication.isActive` as:

> Indicates whether the application is currently frontmost.
> This is observable through KVO.

The API documentation for activation says the opposite of "the return value is
the result":

> You shouldn't assume the app will be active immediately after sending this
> message. The framework also does not guarantee that the app will be activated
> at all.

Therefore the only reliable confirmation is the KVO change of `isActive`.
`runningSBApplication` already implements this with a 3-second timeout.

## The adapter contract

When adding a new adapter, follow these rules.

### 1. Provide `application`

For a native application or a known bundle identifier, return a shared
`runningSBApplication`:

```swift
override var application: runningSBApplication! {
    runningSBApplication.sharedApplication(forBundleIdentifier: bundleId)
}
```

For a web tab, obtain the browser bundle identifier from the extension first,
then create the shared object. `BSWebTabAdapter` does this through its
`bundleId` message.

### 2. Delegate application activation and hiding

Do not reimplement activation. It is acceptable to override the methods only to
call `super` or to log:

```objc
- (BOOL)activateAppWithHoldFrontmost:(BOOL)hold {
    return [super activateAppWithHoldFrontmost:hold];
}

- (BOOL)deactivateApp {
    return [super deactivateApp];
}
```

### 3. Keep `toggleTab` browser/tab-specific

The legacy web adapter uses this sequence:

```objc
BOOL result = [self deactivateTab];   // restore the tab/window first
if (result) {
    [self deactivateApp];             // then restore the previous application
}
if (!result) {
    [self activateAppWithHoldFrontmost:YES]; // bring the browser forward
    [self activateTab];                      // then switch the tab/window
}
```

The exact live-active checks can differ (the bridge uses a live `isActive`
query to support several browser windows), but the order is important:

1. Activate the application.
2. Wait until the application is actually active.
3. Switch the tab/window.

Safari can restore its last active tab when it becomes active. Switching the
tab before activation can therefore be undone.

### 4. Do not replace app activation with tab activation

- `activateApp` means "bring the application forward".
- `activateTab` means "switch the tab/window inside the application".

They are different layers. A successful tab switch does not prove that the
application is frontmost, and an application activation does not switch the
desired tab.

## The legacy browser adapters are the reference

The old Chrome and Safari adapters are not a different activation model. They
are `BSWebTabAdapter` subclasses, and `BSWebTabAdapter` is a `TabAdapter`:

```text
BSWebTabSafariAdapter  ─┐
BSWebTabChromeAdapter  ─┴→ BSWebTabAdapter → TabAdapter
```

`BSWebTabAdapter` delegates application behavior to the base class and
implements only the browser parts:

- `application` — obtains the browser bundle identifier from the extension;
- `activateTab` — sends `activate` to the extension;
- `deactivateTab` — sends `hide` to the extension;
- `toggleTab` — the tab/app sequence above;
- `frontmost` — application frontmost plus the extension's active-tab answer.

`BSWebTabChromeAdapter` adds PWA/standalone handling. `BSWebTabSafariAdapter`
adds one Safari-specific workaround: after the extension activates a tab, the
app finds the containing Safari window by its Accessibility identifier and
performs `AXRaise`. This is needed because `SFSafariTab.activate` activates the
tab but does not raise a non-front Safari window.

That AXRaise is **not** an application-activation mechanism and must not be used
to compensate for a browser that is not frontmost. It is a tab/window-level
detail of the old Safari App Extension. The current WebExtension bridge uses
`windows.update` for the same layer and does not need that workaround for the
single-window case.

## The Now Playing bridge after the fix

`BrowserBridgeTabAdapter` now follows the same model:

- `application` returns the shared `runningSBApplication` for the bridge
  instance's browser bundle identifier;
- Raise calls `super.activateApp(withHoldFrontmost: true)` and only then sends
  `activateTab` to the extension;
- Hide sends `restoreTab` to the extension and then calls `deactivateApp`, which
  runs `repairFrontmost`;
- `activateTab()` implements the tab-level `TabAdapter` contract through
  `BrowserBridgeService.activateTab`. It is used by
  `BSActiveTab.updateActiveTab` for Set Active Player Window, player
  next/previous and menu selection, not only by `toggleTab`. A successful
  activate marks the tab raised;
- `deactivateTab()` restores the tab/window through
  `BrowserBridgeService.restoreTab` when the tab is raised and frontmost, and
  clears the raised state. This is the tab-level half of Hide; `deactivateApp`
  is the application half;
- `frontmost` checks `NSRunningApplication.isActive` for the bridge instance PID
  and then asks the extension whether the player tab is the active tab of the
  last focused browser window;
- a tab is marked raised only when the extension ack succeeds and the browser
  process is active. A Raise that does not bring the browser forward is logged
  as a failure and stays unraised;
- there is no separate `previousApps` state and no custom activation timer.

The bridge remains responsible only for:

- the loopback WebSocket and native-messaging endpoint;
- passing the tab/window identifiers to the extension;
- the live active-tab query;
- media command routing.

## macOS 14+ cooperative activation

`NSApplicationActivateIgnoringOtherApps` is deprecated in macOS 14 and has no
effect. Activation from a background application is a request, not a command;
the system may honor it or not. This is not a reason to bypass the common
mechanism.

The correct behavior on timeout is:

1. `activateWithHoldFrontmost` waits for `isActive` up to 3 seconds.
2. If `isActive` never changes, the caller must not pretend that the raise
   succeeded.
3. If a fallback is needed on a particular macOS version, add it inside
   `runningSBApplication` (for example, a LaunchServices activation fallback),
   so native applications, Sonos, legacy web tabs and the browser bridge all
   receive it.

The KVO wait tells us whether the application actually became active. Polling
`NSWorkspace.frontmostApplication` and trusting an extension acknowledgment does
not.

## Diagnostics

The common layer logs the confirmed activation:

```text
Was activated: <NSRunningApplication ...>
```

The bridge logs the app-level result and the browser state:

```text
BrowserBridgeTabAdapter: raise tab ... previousApp=... activated=... browserActive=...
BrowserBridgeTabAdapter: raise result=true/false ...
BrowserBridgeTabAdapter: restore previous app result=true/false
```

Interpretation:

- `activated=false` and `browserActive=true`: the browser was already frontmost;
  the raise only needed to switch the tab.
- `activated=false` and `browserActive=false`: the KVO wait did not confirm
  activation. Do not mark the tab raised. Investigate the common layer.
- `raise result=false`: the extension ack failed or the application was not
  active; the tab remains unraised and the next Raise retries.
- `restore previous app result=false`: the tab was restored, but there was no
  held previous application to reactivate (the browser was already frontmost
  before Raise).

## Checklist for a new adapter

- [ ] `application` returns a shared `runningSBApplication` for the target app.
- [ ] `activateAppWithHoldFrontmost` and `deactivateApp` delegate to `super`.
- [ ] `toggleTab` activates the app, waits for actual activation, then switches
      the tab/window on Raise; it restores the tab/window first on Hide.
- [ ] App-specific overrides do not replace the common activation/hide path.
- [ ] Activation success uses `NSRunningApplication.isActive` (KVO), not
      `activateWithOptions` return value or `NSWorkspace.frontmostApplication`
      polling.
- [ ] If the app is already frontmost, Raise still switches the tab and Hide does
      not switch to an unrelated application.
- [ ] Manual check: Raise from another application after idle, Hide, repeat.

## References

- `BeardedSpice/TabAdapter.h`, `BeardedSpice/TabAdapter.m`
- `BeardedSpice/runningSBApplication.h`, `BeardedSpice/runningSBApplication.m`
- `BeardedSpice/WebApps/BSWebTabAdapter.m`
- `BeardedSpice/WebApps/Tabs/BSWebTabSafariAdapter.m`
- `BeardedSpice/WebApps/Tabs/BSWebTabChromeAdapter.m`
- `BeardedSpice/NativeApps/BSNativeAppTabAdapter.m`
- `BeardedSpice/Sonos/SonosTabAdapter.swift`
- `BeardedSpice/Services/BrowserBridgeTabAdapter.swift`
- `BeardedSpice/Services/NowPlayingNativeTabAdapter.swift`
- Apple AppKit `NSRunningApplication.h`: `isActive` is KVO-observable and means
  "frontmost"; `activateWithOptions` does not guarantee activation.
- Apple AppKit `NSApplication.h`: cooperative activation and
  `yieldActivationToApplication:`.
