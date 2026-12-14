---
name: beardie-ui-testing
description: Use when writing or running Beardie UI tests, capturing or inspecting any Beardie UI (Preferences panes, screenshots, accessibility hierarchy), debugging what the app displays, or changing UI that the tests cover.
---

# Beardie UI tests

## Layout

- `BeardieUITests/` — XCUITest target.
- `BeardieUITests` — shared scheme; UI tests are intentionally not part of the normal unit-test scheme or CI.
- `BeardieUITestCase.swift` — deterministic launch arguments, opening Preferences through the status bar item, selecting a Preferences tab, screenshot and accessibility-hierarchy helpers.
- `ShortcutsPreferencesUITests.swift` — smoke test for the nine shortcut recorders, a record/clear test for `Play/Pause`, two Tab-navigation tests (keyboard navigation off/on), and the Shortcuts-pane screenshot capture.
- `ControllersPreferencesUITests.swift` — Controllers-pane captures for the empty state, a deterministic Apps/Web fixture, a live discovery capture, filter/no-match, checkbox persistence, forget confirmation, the Sonos-enabled capture, and a repeated-open smoke test. The live capture only reads discovered rows; it does not start or stop playback.
- `GeneralPreferencesUITests.swift` — General-pane capture and checks for the extension button and removed legacy options.

## Inspecting UI (agent feedback loop)

Use this workflow whenever the question is "what does the app show?", not only
when changing the UI:

1. Pick the capture test for the pane. If the pane has no capture test yet, add
   one using `ControllersPreferencesUITests` as the pattern.
2. Run only that test; never run the whole UI plan.
3. Collect the PNG and read the accessibility hierarchy text file.
4. Read the PNG with the image-reading tool and inspect labels, rows, clipping,
   focus and layout.
5. Report separately what was verified visually and what was verified only from
   logs or backend state.

Do not use lldb, AppleScript/System Events or synthesized clicks as a substitute
for this loop when the question is visual. Those tools are for non-visual state
and for reaching a state the UI harness cannot reach.

## Running

UI tests need an unlocked GUI session. Most smoke/capture/record tests can run with an unsigned local build. The Tab-navigation test needs the **signed** app and a valid Accessibility permission for it, because Beardie uses a small CGEventTap to intercept Tab/Shift-Tab before `RecorderCocoa`'s local monitors. The Sonos-enabled Controllers capture also uses the signed app so the existing Local Network permission applies.

Run selectively, never a whole UI plan.

Unsigned smoke/capture/record tests:

```sh
TEST_RUNNER_UI_SCREENSHOT_DIR="$PWD/.tmp/ui-screenshots/raw" \
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath .tmp/ui-tests/DerivedData \
  -only-testing:BeardieUITests/ShortcutsPreferencesUITests/testShortcutsPaneShowsAllRecorders \
  CODE_SIGNING_ALLOWED=NO \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

Signed Tab-navigation test:

```sh
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath DerivedData \
  -only-testing:BeardieUITests/ShortcutsPreferencesUITests/testTabNavigation \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

Why the flags:

- `CODE_SIGNING_ALLOWED=NO` — local Debug builds are unsigned; the UI test runner still launches the app.
- `GCC_PRECOMPILE_PREFIX_HEADER=NO` and `SWIFT_PRECOMPILE_BRIDGING_HEADER=NO` — `ConfigConstants.h` is generated during the build and otherwise produces `ConfigConstants.h has been modified since the precompiled header` errors. If that error appears, remove the DerivedData `.pch` files and rerun with these flags.
- `TEST_RUNNER_UI_SCREENSHOT_DIR` — makes an unsigned runner write screenshots to `.tmp/ui-screenshots/raw` instead of its temporary directory. A signed runner is sandboxed: it writes to its container, and `collect_ui_screenshots.sh` finds that container. The Tab test is normally run without this variable.

## Controllers pane

`ControllersPreferencesUITests` opens Preferences, selects the Controllers tab
and saves `controllers-pane-*.png` plus `controllers-pane-*-ax.txt`. The pane is
SwiftUI hosted in the MASPreferences controller and contains three groups:

- **Apps** — persistent native controllers;
- **Web Players** — persistent browser sites identified by exact host;
- **Sonos** — live rooms from `SonosRoomsController`.

Groups are hidden when empty. Native/web rows have a Manage checkbox, an icon,
a name/subtitle and a trash button; Sonos rows have only the existing checkbox
and no trash button. The empty and no-match states are different texts.

The capture tests pass a JSON fixture through
`-ControllersRegistryFixture <path>`, which also disables live discovery so the
Apps/Web rows are deterministic. The fixture path is created under
`.tmp/ui-fixtures/`. `testCaptureLiveControllersPane` uses no fixture and
captures whatever native/web/Sonos rows are currently discoverable; it skips
when none exist. It never starts, stops, pauses, resumes or changes volume on a
player. The Sonos capture uses an empty fixture plus `-SonosSupport YES`.

The old NSTableView identifiers (`controllers.group`, `controllers.name`) are
gone. Use the identifiers below; the `controllers.table` element is a SwiftUI
scroll view, not an NSTableView.

## General pane

`GeneralPreferencesUITests` opens Preferences, selects the General tab and
saves `general-pane.png` plus `general-pane-ax.txt`. It checks that the
`Get Extensions...` button is present and that the legacy Enable Browser
Extensions and Compatibility Updates toggles are gone.

```sh
TEST_RUNNER_UI_SCREENSHOT_DIR="$PWD/.tmp/ui-screenshots/raw" \
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath .tmp/ui-tests/DerivedData \
  -only-testing:BeardieUITests/GeneralPreferencesUITests/testCaptureGeneralPane \
  CODE_SIGNING_ALLOWED=NO \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

Unsigned empty-state capture with Sonos disabled:

```sh
TEST_RUNNER_UI_SCREENSHOT_DIR="$PWD/.tmp/ui-screenshots/raw" \
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath .tmp/ui-tests/DerivedData \
  -only-testing:BeardieUITests/ControllersPreferencesUITests/testCaptureEmptyControllersPaneWithoutSonos \
  CODE_SIGNING_ALLOWED=NO \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

Unsigned deterministic Apps/Web fixture capture:

```sh
TEST_RUNNER_UI_SCREENSHOT_DIR="$PWD/.tmp/ui-screenshots/raw" \
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath .tmp/ui-tests/DerivedData \
  -only-testing:BeardieUITests/ControllersPreferencesUITests/testCaptureControllersPaneWithFixture \
  CODE_SIGNING_ALLOWED=NO \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

Signed live discovery capture (visual only; no playback control):

```sh
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath .tmp/ui-sonos/DerivedData \
  -only-testing:BeardieUITests/ControllersPreferencesUITests/testCaptureLiveControllersPane \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

Signed capture with Sonos enabled (needs Local Network permission for Beardie):

```sh
xcodebuild test -project Beardie.xcodeproj -scheme BeardieUITests \
  -configuration Debug -destination 'platform=OS X,arch=arm64' \
  -derivedDataPath DerivedData \
  -only-testing:BeardieUITests/ControllersPreferencesUITests/testCaptureControllersPaneWithSonos \
  GCC_PRECOMPILE_PREFIX_HEADER=NO \
  SWIFT_PRECOMPILE_BRIDGING_HEADER=NO
```

The Sonos test waits for the `controllers.group.sonos` element and skips when no
Sonos devices are discoverable; a skip is not a layout failure. Use the
empty/fixture captures for deterministic pane-structure screenshots. If macOS
shows a Local Network prompt on the first Sonos-enabled run, allow it manually:
the UI test cannot dismiss a system permission dialog.

## Screenshots

A capture test saves `<pane>.png` into `UI_SCREENSHOT_DIR` (unsigned runner) or the runner container (signed runner). Collect it into the repository:

```sh
Scripts/collect_ui_screenshots.sh before shortcuts-pane
Scripts/collect_ui_screenshots.sh controllers-empty controllers-pane-empty
Scripts/collect_ui_screenshots.sh controllers-fixture controllers-pane-fixture
Scripts/collect_ui_screenshots.sh controllers-live controllers-pane-live
Scripts/collect_ui_screenshots.sh controllers-filter controllers-pane-filter
Scripts/collect_ui_screenshots.sh controllers-no-matches controllers-pane-no-matches
Scripts/collect_ui_screenshots.sh controllers-forget-alert controllers-forget-alert
Scripts/collect_ui_screenshots.sh controllers-sonos controllers-pane-sonos
Scripts/collect_ui_screenshots.sh general general-pane
```

The second argument is the pane capture name; when omitted, the collector keeps its historical `shortcuts-pane.png` preference. The result is in `.tmp/ui-screenshots/<subfolder>/`. With an explicit pane it copies only that PNG and its `-ax.txt` hierarchy; without one it copies regular capture files. Stale `failure-*` artifacts from earlier runs are ignored; failure diagnostics stay in the runner container/temp for inspection.

Read the PNG with the image-reading tool. When the test saved an accessibility hierarchy (`controllers-pane-ax.txt`), read it too: it lists labels, identifiers, values and the row structure. Screenshots are for inspecting layout, clipping, labels, focus and visual state. They are **not** a pixel-perfect acceptance test: a new control may look different by design, and that is allowed.

A pixel diff is an optional diagnostic:

```sh
Scripts/diff_ui_screenshots.py \
  .tmp/ui-screenshots/before/shortcuts-pane.png \
  .tmp/ui-screenshots/after/shortcuts-pane.png
```

It exits 0 for identical images and 1 for a pixel difference. Treat the result as information, not as a pass/fail criterion. Check the before/after images for:

- grid alignment and control sizes;
- clipped or overlapping labels;
- the shortcut text and clear button;
- focus/recording state;
- light and dark appearance.

If local reference captures exist, the historical MASShortcut baseline is `.tmp/ui-screenshots/before/shortcuts-pane.png` and the current `RecorderCocoa` UI is in `.tmp/ui-screenshots/after/shortcuts-pane.png`. These are local artifacts and may be absent; when they are missing, capture the current pane and use it as the reference. They are not pixel-perfect targets.

Once the screenshots and accessibility files are collected, delete the temporary UI-test DerivedData so the build does not leave another Safari extension copy:

```sh
rm -rf .tmp/ui-tests/DerivedData
```

Use the current `-derivedDataPath` when it differs. Keep `.tmp/ui-screenshots/` only while the captures are evidence for the task.

## Accessibility identifiers

The Shortcuts recorders expose stable identifiers:

- `shortcut.playPause`
- `shortcut.nextTrack`
- `shortcut.previousTrack`
- `shortcut.setActiveTab`
- `shortcut.favorite`
- `shortcut.notification`
- `shortcut.activatePlayingTab`
- `shortcut.playerNext`
- `shortcut.playerPrevious`

The status item is `statusItem`, and the status-menu Preferences item is `menu.preferences`. The Controllers pane uses:

- `controllers.table` — the SwiftUI scroll view that contains the groups;
- `controllers.search` — the `NSSearchField` Filter;
- `controllers.group.apps`, `controllers.group.web`, `controllers.group.sonos` — group headers; the accessibility label includes the visible count;
- `controllers.row.<id>` — one native/web row (`app:<bundle>` or `web:<host>`) or a Sonos row;
- `controllers.enabled.<id>` — the Manage checkbox of a native/web row (and the Sonos checkbox);
- `controllers.delete.<id>` — the trash button on native/web rows only;
- `controllers.empty` — the empty or no-match message.

Keep these identifiers stable; update the UI tests when a control is intentionally renamed. The fixture row IDs are `app:com.example.beardie.alpha`, `app:com.example.beardie.zulu`, `web:example.com` and `web:music.youtube.com`. Sonos rows use `sonos:<room name>`.

The General pane uses `general.getExtensions` for the extension install button.

## Notes

- Beardie is an accessory application (`LSUIElement`); Preferences are opened through the status bar item, not the main menu.
- UI tests are local only. Do not add them to CI.
- The `Play/Pause` record/clear test uses synthesized key events into the recorder and passes locally. If it becomes flaky, check focus first; the recorder must be first responder.
- The Tab tests read the focused control from `app.debugDescription` (`Keyboard Focused` plus `identifier: 'shortcut.*'`). The order is: Player Control Shortcuts (Play/Pause, Next, Previous) → Players Switching Shortcuts (Next, Previous) → Set Active Player Window → Raise/Hide Active Player Window → Toggle Favorite → Show Track Info.
- When macOS “Keyboard navigation” is **off** (`AppleKeyboardUIMode=0`, `NSApp.isFullKeyboardAccessEnabled == false`), Tab/Shift-Tab only move inside the recorder loop and wrap: last → first and first → last. They do **not** jump to the toolbar; the toolbar is treated as if it did not exist. This is what `testTabNavigation` checks.
- When keyboard navigation is **on**, Tab from the last recorder goes to the **first toolbar button** (General), Shift-Tab from the first goes to the **last toolbar button** (Controllers). This is what `testTabNavigationWithFullKeyboardAccess` checks.
- The tests force the mode with the test-only launch argument `-BSForceFullKeyboardAccess NO|YES`, so they do not depend on or change the user's system setting. In normal builds the app uses `NSApp.isFullKeyboardAccessEnabled`.
- The toolbar exit is explicit (`makeFirstResponder:`) because `RecorderCocoa` consumes Tab and the recorder fields are not naturally linked to the toolbar in AppKit's key-view loop. When keyboard navigation is off, that explicit toolbar path is not used at all.
- If explicit toolbar focus fails while keyboard navigation is on, the code falls back to `selectNextKeyView:`/`selectPreviousKeyView:`; this is a safety net for future macOS changes.
- The Tab test and the app's Tab event tap need the **signed** app with Accessibility permission. Do not add `CODE_SIGNING_ALLOWED=NO` to the Tab test command; otherwise the event tap cannot be created and Shift-Tab may fall back to the unreliable `RecorderCocoa` local monitors.
- The Tab test takes about 1.5–2 minutes because it walks all nine recorders in both directions.
- `testRecordsAndClearsPlayPauseShortcut` records F19 with no modifier flags, then clears it. Using a no-modifier function key avoids leaving Command/Option/Control flags in the test runner, which previously leaked into the following Tab test and recorded Control-Tab into the next recorder.
- A global hotkey press cannot be synthesized by the test runner on this machine: `CGPreflightPostEventAccess()` is `false`. Verify actual global triggering manually, or grant the runner Accessibility/Input Monitoring and add a separate test.
- Controllers tests pass `-ControllersRegistryFixture <path>`; the fixture mode disables live native/web discovery, so captures do not depend on the machine's running players. Recreate the fixture file before each run; the app writes checkbox/forget changes back to that path.
- Base launch arguments are network-neutral. Shortcuts tests add `-SonosSupport NO` to avoid the local-network prompt; Controllers tests opt into `-SonosSupport YES` or `NO` explicitly. Do not put a global Sonos off switch back into the shared base.
- The test base class saves a full-screen screenshot and the accessibility hierarchy on assertion failures. Capture tests also save the PNG and AX hierarchy on success via `saveScreenshot` / `saveAccessibilityHierarchy`. Warnings and performance issues do not create failure artifacts.
