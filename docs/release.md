# Release build, signing, notarization and publishing

Release builds are produced by `./build-release.sh <tag>` from the repository
root, a thin wrapper that execs `Scripts/build-release.sh` (the single
implementation; it can also be invoked directly). The tag is the single source
of truth for the version, Xcode configuration and distribution channel. With a
valid tag the script runs the complete release pipeline: clean archive,
Developer ID export, full verification, notarization with the `beardie-notary`
keychain profile, stapling, Gatekeeper assessment, final app zip, the
ready-to-publish `publish/` directory, an updated tracked Sparkle feed, a
release commit and an annotated tag (pushed together to `origin` by default).
No signing secret is stored in the repository. For a reference of every script
in `Scripts/`, see [Scripts/README.md](../Scripts/README.md); this document
covers the release pipeline in detail.

## Tag format and build configuration

The positional `<tag>` argument selects everything release-related:

| Tag | Xcode configuration | Channel | Sparkle feed |
|---|---|---|---|
| `v<major>.<minor>.<patch>` (for example `v4.0.0`) | `Release` (`Config.xcconfig`) | stable, empty `BS_CHANNEL` | `docs/distrib-support/appcast-4.xml` |
| `v<major>.<minor>.<patch>-beta.<n>` (for example `v4.0.0-beta.1`) | `Beta` (`Config-Beta.xcconfig`) | beta, `BS_CHANNEL = Beta` | `docs/distrib-support/appcast-4-beta.xml` |

The script validates the tag format, derives `BS_VERSION` from it and passes
`BS_VERSION` and `BS_BUILD` to `xcodebuild` as command-line overrides.
`BS_BUILD` is the Git commit count of the tagged release commit: for the build
it is `git rev-list --count HEAD` plus one (the subsequent feed commit), and
for `--verify-only`/tag-inspection it is `git rev-list --count <tag>`. No real
version or build number is stored in `Config.xcconfig`; both are numeric
placeholders that keep local Xcode Debug/Beta builds and the Chrome manifest
valid:

```xcconfig
BS_VERSION = 0.0.0
BS_BUILD = 1
```

`Config-Beta.xcconfig` includes `Config.xcconfig` and overrides `BS_CHANNEL`
and `BS_UPDATE_APPCAST` to use `appcast-4-beta.xml`; `Config-Debug.xcconfig`
also points to the beta feed for local debug builds. `Config.xcconfig` keeps
the stable feed URL `appcast-4.xml`. Beta release notes use the same
`release-notes-<major>.<minor>.md` source as releases.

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

`Config.xcconfig` defines all shared identifiers (version and build number are
the placeholders described above):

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

Run from the repository root with a release or beta tag:

```sh
./build-release.sh v4.0.0        # stable release (Release configuration)
./build-release.sh v4.0.0-beta.1 # beta release (Beta configuration)
```

This is the default **full** release pipeline: archive → Developer ID export →
verify → notarize (`beardie-notary`, `--wait`) → staple/validate → re-verify
signatures → `spctl --assess` → final `Beardie.app.zip` → `publish/` artifacts
→ update tracked feed → commit feed and create annotated tag → push branch and
tag to `origin`. Full mode requires a clean working tree and (unless
`--no-push` is passed) the `master` branch, because `update-gh-pages.yml`
merges `master` into `gh-pages` after the GitHub release is published.
`--notarize` is accepted as an alias for the same full mode.

Skip notarization (build/export/verify plus the ordinary app zip only):

```sh
./build-release.sh v4.0.0 --no-notarize
```

`--no-notarize` does not run notarization, stapling, `spctl`, Sparkle signing,
`publish/`, the feed update, the release commit or tag; it removes any stale
`publish/` directory and prints a clear notice that the artifacts are **not
ready for publication**.

Other modes:

```sh
./build-release.sh v4.0.0 --notarize-only  # notarize already exported app, publish, commit/tag
./build-release.sh v4.0.0 --verify-only    # verify already exported app only
./build-release.sh v4.0.0 --no-push        # commit feed and tag locally, skip push
./build-release.sh --help
```

Build modes are safe to rerun while `<tag>` does not exist yet; full and
`--no-notarize` modes replace `.tmp/release-4.0/Beardie.xcarchive` and
`.tmp/release-4.0/export` with fresh output. `Scripts/build-release.sh` accepts
the same flags as the root wrapper.

## Artifacts

Artifacts for 4.0 are kept under `.tmp/release-4.0/` (local, gitignored):

- `Beardie.xcarchive` — selected-configuration archive with dSYMs and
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
  - `Beardie-NowPlaying.chrome.zip` — selected-configuration Chrome extension
    zip copied from the archive (matches the CWS submission contents when the
    optional baseline zip is available);
  - `release-notes-4.0.md` — copy of
    `docs/distrib-support/release-notes-4.0.md`;
  - `appcast-4.xml` (release) or `appcast-4-beta.xml` (beta) — signed Sparkle
    feed with an active item for the requested tag: title and
    `sparkle:shortVersionString` from the app display version (`4.0.0` or
    `4.0.0 Beta`), link from `BS_HOMEPAGE`, release notes link derived from
    `BS_UPDATE_APPCAST` directory (`release-notes.html` for stable,
    `release-notes-pre.html` for beta), RFC 822 `pubDate` from the run,
    `sparkle:version`
    equal to the Git-derived build number, `sparkle:minimumSystemVersion` from
    the app (`LSMinimumSystemVersion`), enclosure URL derived from
    `BS_HOMEPAGE` and the tag (for example
    `https://github.com/vityevato/beardie/releases/download/v4.0.0/Beardie.app.zip`
    or `.../v4.0.0-beta.1/Beardie.app.zip`), the exact final zip byte length
    and the Sparkle EdDSA signature produced by `sign_update --account
    beardie` (and verified with `sign_update --verify`); validated with
    `xmllint`;
  - `SHA256SUMS.txt` — SHA-256 hashes of the four publishable files above,
    verified with `shasum -a 256 -c`.

In full and `--notarize-only` modes the script copies the generated feed to the
tracked `docs/distrib-support/appcast-4.xml` (release) or
`docs/distrib-support/appcast-4-beta.xml` (beta), validates it and includes it
in the release commit; `finalize_release_git` commits only that feed change,
creates an annotated tag named after `<tag>` and pushes the branch and tag to
`origin` unless `--no-push` was given. The script never uploads assets to a
GitHub Release or publishes the release; it also never pushes directly to
`gh-pages`.

The archive post-action runs `Scripts/post-archive.sh`, which copies the
selected-configuration
`build/<Release|Beta>/web-extensions/Beardie-NowPlaying.chrome.zip` to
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
- `CFBundleShortVersionString` matches the version from `<tag>` plus the
  configuration channel (`4.0.0` for release, `4.0.0 Beta` for beta) and
  `CFBundleVersion` matches the Git-derived build number.

Components checked explicitly include `BeardieControllers.xpc`,
`NowPlayingSafari.appex`, `BeardieLaunchAtLogin.app`, `beardie_restarter`,
`beardie-nm-connector`, `MediaRemoteAdapter.framework`, `Sparkle.framework`,
`Autoupdate`, `Updater.app`, `Installer.xpc` and `Downloader.xpc`.

The full pipeline runs the same verification again after stapling. When an
optional CWS baseline zip exists (by default
`.worktrees/release-prep/build/Release/web-extensions/Beardie-NowPlaying.chrome.zip`,
override with `CWS_BASELINE_ZIP`), `publish_release` compares the selected
Chrome zip with it file-by-file; zip timestamps and the manifest `version`
field (which reflects the Git-derived build number) may differ, but all other
extracted file contents must be identical.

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
beardie`, generates and XML-validates the feed for the selected channel, writes
and checks `SHA256SUMS.txt`, and updates and validates the tracked feed under
`docs/distrib-support/`. `finalize_release_git` then commits only that feed,
creates the annotated tag `<tag>` and pushes branch plus tag (unless
`--no-push`). The push triggers `create-release-draft.yml`, which creates a
draft GitHub release for the tag. Nothing is uploaded to the release and the
release is not published by the script.

## After the build

1. Open the draft GitHub release created for `<tag>`. `create-release-draft.yml`
   marks the draft as **prerelease** automatically when the tag contains
   `-beta.`. Upload the files from `.tmp/release-4.0/publish/`:
   `Beardie.app.zip` and `Beardie-NowPlaying.chrome.zip`; use
   `release-notes-4.0.md` as the release body.
2. Publish the release. `update-gh-pages.yml` then merges `master` into
   `gh-pages`, which deploys the committed `appcast-4.xml` or
   `appcast-4-beta.xml` to GitHub Pages. Verify `SHA256SUMS.txt` against the
   uploaded files.

If `--no-push` was used, push the branch and tag manually
(`git push origin master refs/tags/<tag>`) to trigger the draft-release
workflow. If the `gh-pages` merge conflicts, resolve it on `gh-pages` or align
the conflicting file before publishing the next release.

## Build hygiene

The full and `--no-notarize` modes remove their temporary
`.tmp/release-4.0/DerivedData` after a successful archive/export; `sign_update`
is copied to `.tmp/release-4.0/tools/` before that cleanup so Sparkle signing
still works. Keep the archive, exported app, final zip, `publish/` and logs
under `.tmp/release-4.0/` as release evidence until the release is published.
Do not leave extra DerivedData worktrees or duplicate debug Safari appex copies
behind.

## Known deployment caveat

The `gh-pages` branch still contains its own older commit adding the initial
`docs/distrib-support/appcast-4.xml` template on top of an old `master`
snapshot. Because `master` also added that file independently, the first
`update-gh-pages.yml` merge after a release updates `appcast-4.xml` on
`master` can report an add/add conflict. Resolve or align that file on
`gh-pages` once before relying on the automatic merge; `appcast-4-beta.xml`
is new on `master` and does not have this conflict.
