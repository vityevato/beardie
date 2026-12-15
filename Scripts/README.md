# Scripts reference

All command examples below run from the repository root unless noted.
Scripts are Bash (and one Python 3 utility); macOS and Xcode provide the
project toolchain. The root [`build-release.sh`](../build-release.sh) is a
thin wrapper that `exec`s [`Scripts/build-release.sh`](build-release.sh), so
the release logic lives in one place. The detailed release procedure is in
[`docs/release.md`](../docs/release.md).

## build-release.sh

Builds, verifies, notarizes, and prepares publishable Beardie release
artifacts. The root wrapper accepts the same arguments:

```sh
./build-release.sh                  # default full release
./build-release.sh --no-notarize
./build-release.sh --notarize-only
./build-release.sh --verify-only
./build-release.sh --help
```

Modes and flags:

- **default (no arguments)** — full release pipeline: clean `xcodebuild
  archive` (includes `Scripts/post-archive.sh`) → Developer ID
  `xcodebuild -exportArchive` → signature/entitlement/bundle-ID verification
  → `xcrun notarytool submit --keychain-profile beardie-notary --wait` →
  `xcrun stapler staple/validate` → re-verification after stapling →
  `spctl --assess --type execute --verbose=4` → final `Beardie.app.zip` with
  `ditto` → Sparkle EdDSA signing → `publish/` artifacts.
- **`--no-notarize`** — archive, export, verification, and the ordinary app
  zip only. It skips notarization, stapling, `spctl`, Sparkle signing and
  `publish/`, removes any stale `publish/`, and prints a notice that the
  artifacts are not ready for publication.
- **`--notarize-only`** — verifies the already exported app, notarizes,
  staples, re-verifies, runs `spctl`, creates the final zip, and builds
  `publish/` without rebuilding the archive.
- **`--verify-only`** — verifies the already exported app without changing
  artifacts.
- **`--notarize`** — alias for the default full mode.
- **`--help`** — prints usage. Unknown options and conflicting mode flags fail
  immediately.

Inputs and overrides:

- `.devconfig.xcconfig` (gitignored) is local signing configuration copied
  from `.devconfig.xcconfig.template`; it must provide `BSC_SIGN` and
  `BSC_TEAM`. Real values are private and are never stored in the repository.
- `Config.xcconfig` provides version/build, bundle IDs, app group, native
  connector identifiers, Chrome extension ID, homepage, and appcast URL.
- `NOTARY_PROFILE` overrides the notary keychain profile name (default
  `beardie-notary`).
- `SPARKLE_ACCOUNT` overrides the Sparkle EdDSA keychain account name
  (default `beardie`).
- `CWS_BASELINE_ZIP` overrides the optional CWS baseline Chrome zip used for a
  file-by-file content comparison (default
  `.worktrees/release-prep/build/Release/web-extensions/Beardie-NowPlaying.chrome.zip`).

Artifacts are written under `.tmp/release-<major>.<minor>/` (for 4.0:
`.tmp/release-4.0/`):

- `Beardie.xcarchive` — Release archive with dSYMs and
  `Products/web-extensions/Beardie-NowPlaying.chrome.zip`;
- `export/Beardie.app` — exported Developer ID app (stapled by the full
  pipeline);
- `Beardie.app.zip` — final app zip;
- `tools/sign_update` — Sparkle 2.2.2 signing tool copied from the SPM
  artifact before temporary DerivedData is removed;
- `logs/` — `archive.log`, `export.log`, `verify.log`, `notarize.log` (and
  `ConfigConstants.h` when checked);
- `publish/` (only after successful notarization or `--notarize-only`) —
  `Beardie.app.zip`, `Beardie-NowPlaying.chrome.zip`,
  `release-notes-<major>.<minor>.md`, `appcast-<major>.xml`, and
  `SHA256SUMS.txt`.

The script never publishes to GitHub Releases or `gh-pages`. It uses
`Scripts/prepare-extensions.sh` and `Scripts/post-archive.sh` through the
Xcode build; see [`docs/release.md`](../docs/release.md) for the full contract,
verification list, and Sparkle fallback behavior.

## prepare-build.sh

Xcode build target `prepare-build` (invoked as
`$(SRCROOT)/Scripts/prepare-build.sh $(ACTION)` with build settings passed in
the environment). Generates two files from the build environment:

- `$(OBJROOT)/ConfigConstants.h` — all environment variables whose names
  start with `BS_` become Objective-C string defines:
  `#define BS_NAME    @"value"`. These are imported by bridging headers and
  prefix headers for Swift and Objective-C code.
- `$(OBJROOT)/constants.js` — all environment variables starting with `BS_B_`
  become entries in the JavaScript object `const BSConstants = { ... };`.
  This file is later copied into the packaged Chrome extension.

Relevant environment variables come from `Config.xcconfig`:
`XC_CONSTANT_HEADER_FILE`, `XC_PREFIX_FOR_CONSTANTS`,
`XC_CONSTANT_JS_FILE`, and `XC_PREFIX_FOR_BROWSER_CONSTANTS`. The script has
no positional arguments.

## build-extensions.sh

Xcode build target `Build Extensions`. Prints a banner, resolves its own
directory, and runs `prepare-extensions.sh build` with `/bin/bash`. The
`build` argument suppresses the Finder reveal in `prepare-extensions.sh`.

## prepare-extensions.sh

Stages the Chrome/Chromium Now Playing browser extension package:

- Reads `SRCROOT` (repository root), `EXTENSIONS_BUILD_DIR` (from
  `Config.xcconfig`: `build/<configuration>/web-extensions`), and
  `XC_CONSTANT_JS_FILE` (the generated `constants.js`).
- Recreates `$EXTENSIONS_BUILD_DIR/Beardie-NowPlaying.chrome/`, copies
  `BrowserExtensions/nowplaying/chrome/` to its root, and copies `shared/` and
  `icons/`.
- Expands `${...}` placeholders in the copied `manifest.json` with the build
  environment (for example `BS_BUILD`, `BS_VERSION`, `BS_HOMEPAGE`).
- Copies the generated `constants.js` into the package.
- Strips extended attributes (`xattr -cr`) and creates the zip with
  `ditto -c -k --norsrc --noextattr`, avoiding AppleDouble `._*` metadata
  entries from the local checkout.

The script produces `$EXTENSIONS_BUILD_DIR/Beardie-NowPlaying.chrome.zip`.
Safari appex resources are copied separately by the `NowPlayingSafari` target
shell-script build phase, not by this script.

When the first argument is not `build` (for example a direct invocation or
the Xcode `Prepare Extensions` target), it prints a banner and opens the
output folder in Finder with `osascript`. Passing `build` suppresses both the
banner and Finder reveal. It has no other flags.

## post-archive.sh

Archive post-action for the `Beardie` scheme. The scheme creates `.tmp`,
redirects action output to `.tmp/xcode-run-script.log`, and runs
`/bin/bash Scripts/post-archive.sh`. Using Xcode's environment:

- `ARCHIVE_PATH` — the created `.xcarchive`;
- `EXTENSION_BUILD_NAME` — `web-extensions` from `Config.xcconfig`;
- `EXTENSIONS_BUILD_DIR` — the staged extension output directory.

It creates `${ARCHIVE_PATH}/Products/${EXTENSION_BUILD_NAME}` and copies
`${EXTENSIONS_BUILD_DIR}/*.zip` into it (failing if the copy fails), then
touches the archive path. It is normally run by `xcodebuild archive`, not
manually.

## check-docs.sh

Mechanical documentation and repository consistency check. It uses an
embedded Python 3 script and exits non-zero on any failure:

- verifies required documentation files exist (`README.md`, `AGENTS.md`,
  feature docs, agent skills, and this `Scripts/README.md`);
- resolves relative Markdown links in `README.md`, `AGENTS.md`, `docs/**`,
  `.agents/skills/**` and `Scripts/README.md`, ensuring targets exist and do
  not escape the repository;
- extracts document references from the `AGENTS.md` Documentation map and
  verifies every referenced `.md` file exists;
- verifies required Xcode target names still exist in
  `Beardie.xcodeproj/project.pbxproj`;
- verifies `README.md` still links to `docs/developer-architecture.md`;
- privacy check: when a local `.devconfig.xcconfig` exists and `BSC_TEAM` is
  not a template placeholder, scans repository text files (tracked and
  untracked, excluding `.devconfig.xcconfig`, `.git`, `.tmp`, `.worktrees`,
  `build`, `Pods`, and binary files) and fails if the private team ID appears
  anywhere. Failure messages report only the offending path, never the value.

Usage:

```sh
Scripts/check-docs.sh
```

## collect_ui_screenshots.sh

Copies Beardie UI-test screenshots from the runner output into the
gitignored `.tmp/ui-screenshots/<subfolder>/` directory.

```sh
Scripts/collect_ui_screenshots.sh [subfolder] [pane]
```

- `subfolder` defaults to `latest`; names containing `/` or unexpected
  characters are rejected.
- If `pane` is given, copies only `<pane>.png` and, if present,
  `<pane>-ax.txt`.
- If `pane` is omitted, copies top-level `*.png` and `*-ax.txt` files while
  skipping `failure-*` diagnostics; if nothing matches, it copies the whole
  source directory.
- Candidate sources are `.tmp/ui-screenshots/raw`, a sandboxed runner's
  `~/Library/Containers/*beardie*uitests.xctrunner/Data/tmp/BeardieUITests/latest`,
  and `$TMPDIR/BeardieUITests/latest`; a candidate containing the requested
  pane (or `shortcuts-pane.png` by default) is preferred.

Examples:

```sh
Scripts/collect_ui_screenshots.sh before shortcuts-pane
Scripts/collect_ui_screenshots.sh controllers controllers-pane
Scripts/collect_ui_screenshots.sh controllers-sonos controllers-pane-sonos
```

See [`.agents/skills/beardie-ui-testing/SKILL.md`](../.agents/skills/beardie-ui-testing/SKILL.md)
for the UI-test and capture workflow.

## diff_ui_screenshots.py

Python 3 pixel comparator for two screenshots, using Pillow:

```sh
python3 Scripts/diff_ui_screenshots.py BEFORE.png AFTER.png
```

It converts both images to RGB (so an all-zero alpha channel does not hide
changes), compares dimensions, and computes the changed pixel count and
bounding box. Exit codes: `0` — identical; `1` — images differ (prints
changed pixels and bbox); `2` — usage error, unreadable image, size mismatch,
or Pillow is not installed.
