# Release build, signing, notarization and publishing

Release builds are produced by `./build-release.sh` from the repository root,
a thin wrapper that execs `Scripts/build-release.sh` (the single implementation;
it can also be invoked directly). With no arguments the script runs the complete
release pipeline: clean archive, Developer ID export, full verification,
notarization with the `beardie-notary` keychain profile, stapling, Gatekeeper
assessment, final app zip, and the ready-to-publish `publish/` directory. No
signing secret is stored in the repository. For a reference of every script
in `Scripts/`, see [Scripts/README.md](../Scripts/README.md); this document
covers the release pipeline in detail.

## Configuration

Local signing settings live in `.devconfig.xcconfig` (gitignored):

```xcconfig
BSC_SIGN = Sign Identifier
BSC_TEAM = Apple Development Team
```

Create `.devconfig.xcconfig` locally by copying `.devconfig.xcconfig.template`
(gitignored); keep the template placeholders unchanged. The real team ID and
signing identity are private local values: do not commit them and do not
duplicate them in documentation, scripts or other repository files.
`BSC_SIGN` may be the certificate type (`Developer ID Application`) or a full
certificate common name. The script resolves the full identity from the login
keychain and fails with a clear error when `.devconfig.xcconfig`, the
placeholder values or the certificate are missing.

`Config.xcconfig` defines the version (`BS_VERSION = 4.0.0`,
`BS_BUILD = 86`) and all identifiers:

| Setting | Value |
|---|---|
| `BS_ORG_ID` | `land.calm.mac` |
| `BS_BUNDLE_ID` | `land.calm.mac.beardie` |
| `BS_CONTROLLER_BUNDLE_ID` | `land.calm.mac.beardie.controllers` |
| `BS_LAUNCHER_BUNDLE_ID` | `land.calm.mac.beardie.launcher` |
| `BS_RESTARTER_BUNDLE_ID` | `land.calm.mac.beardie.restarter` |
| `BS_NOWPLAYING_SAFARI_EXTENSION_BUNDLE_ID` | `land.calm.mac.beardie.nowplaying.safari` |
| `BS_UITESTS_BUNDLE_ID` | `land.calm.mac.beardie.uitests` |
| `BS_GROUP` | `$(DEVELOPMENT_TEAM).$(BS_BUNDLE_ID)` |

The Chrome extension native messaging host name
`com.calm-apps.mac.beardie` (`BrowserExtensions/nowplaying/shared/background.js`)
and `BS_B_NATIVE_MESSAGING_CONNECTOR_BUNDLE_ID`
(`com.calm_apps.mac.beardie.nm.connector`) are intentionally **not** derived
from `BS_ORG_ID`. They are protocol/host identifiers kept unchanged for the
Chrome Web Store extension already in review. Do not change them without
shipping a new extension, and do not edit `BrowserExtensions/nowplaying/**`
for a release-only change.

## Prerequisites

- macOS 27 or later and a compatible Xcode.
- A `Developer ID Application` certificate in the login keychain for the team
  in `.devconfig.xcconfig`.
- A notarization keychain profile named `beardie-notary` (created once by the
  release owner, for example with `xcrun notarytool store-credentials
  beardie-notary ...`). `NOTARY_PROFILE` can override the profile name for a
  one-off run.
- A Sparkle EdDSA key for account `beardie` in the login keychain.
  `SPARKLE_ACCOUNT` can override the account name. If macOS blocks Keychain
  access for `sign_update`, unlock the login keychain and allow access; the
  script exits with a clear error instead of producing an unsigned appcast.

## Usage

Run from the repository root:

```sh
./build-release.sh
```

This is the default **full** release pipeline: archive → Developer ID export →
verify → notarize (`beardie-notary`, `--wait`) → staple/validate → re-verify
signatures → `spctl --assess` → final `Beardie.app.zip` → `publish/` artifacts.
It is the main mode for a human release run. `--notarize` is accepted as an
alias for the same full mode.

Skip notarization (build/export/verify plus the ordinary app zip only):

```sh
./build-release.sh --no-notarize
```

`--no-notarize` does not run notarization, stapling, `spctl`, Sparkle signing
or `publish/`; it removes any stale `publish/` directory and prints a clear
notice that the artifacts are **not ready for publication**.

Other modes:

```sh
./build-release.sh --notarize-only  # notarize already exported app, then publish/
./build-release.sh --verify-only    # verify already exported app only
./build-release.sh --help
```

All modes are safe to rerun. Full and `--no-notarize` modes replace
`.tmp/release-4.0/Beardie.xcarchive` and `.tmp/release-4.0/export` with fresh
output. `Scripts/build-release.sh` accepts the same flags as the root wrapper.

## Artifacts

Artifacts for 4.0 are kept under `.tmp/release-4.0/` (local, gitignored):

- `Beardie.xcarchive` — Release archive with dSYMs and
  `Products/web-extensions/Beardie-NowPlaying.chrome.zip`;
- `export/Beardie.app` — exported Developer ID app (notarized and stapled by
  the full pipeline);
- `Beardie.app.zip` — zip created with `ditto -c -k --keepParent` for Sparkle
  and GitHub Releases (recreated from the stapled app after notarization);
- `tools/sign_update` — Sparkle 2.2.2 tool preserved from the SPM artifact
  while the temporary DerivedData exists;
- `logs/` — `archive.log`, `export.log`, `verify.log`, `notarize.log`;
- `publish/` — created only after successful notarization/stapling by the full
  pipeline or `--notarize-only`. It contains exactly the ready-to-upload files:
  - `Beardie.app.zip` — final notarized and stapled app zip;
  - `Beardie-NowPlaying.chrome.zip` — Release Chrome extension zip copied from
    the archive (matches the CWS submission contents when the optional baseline
    zip is available);
  - `release-notes-4.0.md` — copy of
    `docs/distrib-support/release-notes-4.0.md`;
  - `appcast-4.xml` — ready-to-deploy Sparkle feed with an active item for
    Beardie 4.0.0 (build 86): title, link from `BS_HOMEPAGE`, release notes
    link derived from `BS_UPDATE_APPCAST`, RFC 822 `pubDate` from the run,
    `sparkle:version` 86, `sparkle:shortVersionString` 4.0.0,
    `sparkle:minimumSystemVersion` 27.0, enclosure URL
    `https://github.com/vityevato/beardie/releases/download/v4.0.0.86.Release/Beardie.app.zip`
    (derived from `BS_HOMEPAGE`), the exact final zip byte length and the
    Sparkle EdDSA signature produced by `sign_update --account beardie` (and
    verified with `sign_update --verify`); validated with `xmllint`;
  - `SHA256SUMS.txt` — SHA-256 hashes of the four publishable files above,
    verified with `shasum -a 256 -c`.

The tracked `docs/distrib-support/appcast-4.xml` remains the inactive feed
template and is not modified by the script. `publish/appcast-4.xml` is the
local deploy artifact; the script never publishes to GitHub Releases or
`gh-pages`.

The archive post-action runs `Scripts/post-archive.sh`, which copies the
Release `build/Release/web-extensions/Beardie-NowPlaying.chrome.zip` to
`Beardie.xcarchive/Products/web-extensions/`. The script checks that the zip
is present, has no AppleDouble metadata entries and prints its path, size and
SHA-256. `Scripts/prepare-extensions.sh` strips extended attributes so local
checkout quarantine data cannot add `._` files.

## Verification performed by the script

The setup archive is exported with a temporary `ExportOptions.plist`
(`method = developer-id`, manual signing, team and certificate from the local
config). The exported app is then checked as a whole:

- every Mach-O file under `Beardie.app` has a `Developer ID Application`
  authority, the configured `TeamIdentifier`, hardened runtime, a secure
  timestamp, and no ad-hoc signature;
- `codesign --verify --deep --strict` passes for the app and
  `codesign --verify --strict` passes for every bundle/component;
- no component contains `com.apple.security.get-task-allow`;
- expected bundle identifiers match `Config.xcconfig` (app, XPC service,
  Safari appex, login helper, Sparkle framework and its helpers, and the
  MediaRemote adapter framework); standalone helpers keep their target names;
- app groups and the restarter application identifier contain the configured
  team and `land.calm.mac.beardie` bundle ID;
- `CFBundleShortVersionString` and `CFBundleVersion` match `Config.xcconfig`.

Components checked explicitly include `BeardieControllers.xpc`,
`NowPlayingSafari.appex`, `BeardieLaunchAtLogin.app`, `beardie_restarter`,
`beardie-nm-connector`, `MediaRemoteAdapter.framework`, `Sparkle.framework`,
`Autoupdate`, `Updater.app`, `Installer.xpc` and `Downloader.xpc`.

The full pipeline runs the same verification again after stapling. When an
optional CWS baseline zip exists (by default
`.worktrees/release-prep/build/Release/web-extensions/Beardie-NowPlaying.chrome.zip`,
override with `CWS_BASELINE_ZIP`), `publish_release` compares the Release
Chrome zip with it file-by-file; zip timestamps may differ but extracted file
contents must be identical.

Sparkle 2.2.2 may leave its nested helpers ad-hoc in some build paths.
`xcodebuild -exportArchive` normally re-signs them with Developer ID. If the
exported helpers are still ad-hoc or fail the signature checks, the script
re-signs inside-out without `--deep`: `Downloader.xpc` and `Installer.xpc`
with `--preserve-metadata=entitlements`, `Updater.app`, `Autoupdate`, then
`Sparkle.framework`, then `Beardie.app` with its exported entitlements. The
full verification then runs again.

## Notarization, Sparkle signing and publishing

The notarization stage first checks the keychain profile
(`xcrun notarytool history --keychain-profile beardie-notary`), then submits a
temporary zip with `xcrun notarytool submit --keychain-profile beardie-notary
--wait`, staples and validates the app (`xcrun stapler staple/validate`),
re-verifies signatures, runs `spctl --assess --type execute --verbose=4`, and
recreates the final app zip with `ditto`. The raw notarization profile is
stored only in the login keychain by `notarytool`; the repository contains no
credentials.

`publish_release` then copies the notarized app zip, Chrome zip and release
notes into `publish/`, signs the app zip with Sparkle `sign_update --account
beardie`, generates and XML-validates `appcast-4.xml`, and writes and checks
`SHA256SUMS.txt`. It does not upload anything.

## After the build

1. Upload the files from `.tmp/release-4.0/publish/`:
   `Beardie.app.zip` and `Beardie-NowPlaying.chrome.zip` to the GitHub release
   for tag `v4.0.0.86.Release`; use `release-notes-4.0.md` as the release body.
2. Deploy `publish/appcast-4.xml` to
   `docs/distrib-support/appcast-4.xml` on `gh-pages` when the release is
   published. The tracked repository file is only the template until then.
3. Publish the release and verify `SHA256SUMS.txt` against the uploaded files.

## Build hygiene

The full and `--no-notarize` modes remove their temporary
`.tmp/release-4.0/DerivedData` after a successful archive/export; `sign_update`
is copied to `.tmp/release-4.0/tools/` before that cleanup so Sparkle signing
still works. Keep the archive, exported app, final zip, `publish/` and logs
under `.tmp/release-4.0/` as release evidence until the release is published.
Do not leave extra DerivedData worktrees or duplicate debug Safari appex copies
behind.
