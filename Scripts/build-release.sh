#!/bin/bash
#
# Build, export, verify, notarize and publish a Beardie release.
#
# Usage (from repository root):
#   ./build-release.sh <tag>                  full release for <tag>: archive,
#                                             export, verify, notarize, staple,
#                                             Gatekeeper, final zip, publish/
#                                             artifacts, feed commit and tag
#                                             (default)
#   ./build-release.sh <tag> --no-notarize    archive, export, verify and app
#                                             zip only; skips notarization,
#                                             stapling, spctl, publish/, commit
#                                             and tag (not ready for publication)
#   ./build-release.sh <tag> --notarize-only  notarize the already exported app,
#                                             create publish/ artifacts and
#                                             commit/tag the feed
#   ./build-release.sh <tag> --verify-only    verify the already exported app
#   ./build-release.sh <tag> --no-push        do not push the release branch and
#                                             tag to origin
#   ./build-release.sh --help
#
# <tag> is the single source of truth for version, configuration and channel:
#   v<major>.<minor>.<patch>             Release configuration, stable feed
#   v<major>.<minor>.<patch>-beta.<n>    Beta configuration, beta feed
#
# Signing identity and team are read from .devconfig.xcconfig (BSC_SIGN and
# BSC_TEAM). Version and build number are not stored in Config.xcconfig:
# build-release.sh derives BS_VERSION from <tag>, passes BS_VERSION, BS_BUILD
# (the Git commit count of the tagged release commit) and, for beta tags,
# BS_CHANNEL (the channel word plus the tag's beta number, e.g. " Beta 3") to
# xcodebuild as overrides, and reads the remaining settings from the
# configuration file selected by <tag> (Config.xcconfig or Config-Beta.xcconfig).
# Artifacts are kept under .tmp/release-<major>.<minor>/ (for 4.0:
# .tmp/release-4.0/). Notarization uses keychain profile "beardie-notary"
# (NOTARY_PROFILE override). Sparkle signing uses EdDSA account "beardie"
# (SPARKLE_ACCOUNT override). No secrets are stored in the repository.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEVCONFIG="$REPO_ROOT/.devconfig.xcconfig"
NOTARY_PROFILE="${NOTARY_PROFILE:-beardie-notary}"
SPARKLE_ACCOUNT="${SPARKLE_ACCOUNT:-beardie}"
MODE="full"
ARG_MODE_FLAG=""
PUSH=1
RELEASE_TAG=""

usage() {
    cat <<'EOF'
Build, export, verify, notarize and publish a Beardie release.

Usage (from repository root):
  ./build-release.sh <tag>                  full release: archive, export,
                                            verify, notarize, staple, Gatekeeper,
                                            final zip, publish/ artifacts, feed
                                            commit and tag (default)
  ./build-release.sh <tag> --no-notarize    archive, export, verify and app zip
                                            only; skips notarization, stapling,
                                            spctl, publish/, commit and tag
                                            (not ready for publication)
  ./build-release.sh <tag> --notarize-only  notarize the already exported app,
                                            create publish/ artifacts and
                                            commit/tag the feed
  ./build-release.sh <tag> --verify-only    verify the already exported app
  ./build-release.sh <tag> --no-push        commit and tag locally, do not push
                                            the release branch and tag
  ./build-release.sh --help                 show this help

<tag> formats:
  v<major>.<minor>.<patch>                  Release configuration, stable feed
                                            (Config.xcconfig, appcast-<major>.xml)
  v<major>.<minor>.<patch>-beta.<n>         Beta configuration, beta feed
                                            (Config-Beta.xcconfig, appcast-<major>-beta.xml)

The tag determines the app version, Xcode configuration and distribution
channel. Beta tags append their <n> to the channel word, so the app version
reads e.g. "4.0.0 Beta 3". The build number (BS_BUILD) is the Git commit
count of the tagged release commit. Full and --notarize-only modes require
a clean working tree, update the tracked feed under
docs/distrib-support/, commit only that feed, create an annotated tag named
<tag>, and push the current branch (master) and tag unless --no-push is used.

Signing identity and team are read from .devconfig.xcconfig (BSC_SIGN and
BSC_TEAM). Remaining settings (bundle IDs, app group, homepage, feed URL) are
read from the configuration file selected by <tag>. Artifacts are kept under
.tmp/release-<major>.<minor>/ (for 4.0: .tmp/release-4.0/). Notarization uses
keychain profile "beardie-notary" (NOTARY_PROFILE override). Sparkle signing
uses EdDSA account "beardie" (SPARKLE_ACCOUNT override). No secrets are stored
in the repository.

--notarize is accepted as an alias for the default full mode.
EOF
}

fail() {
    echo "error: $*" >&2
    exit 1
}

log() {
    printf '%s\n' "$*"
}

read_xcconfig_value() {
    local key="$1"
    local file="$2"
    awk -v key="$key" '
        /^[[:space:]]*\/\// { next }
        {
            line = $0
            sub(/^[[:space:]]+/, "", line)
            eq = index(line, "=")
            if (eq == 0) {
                next
            }
            k = substr(line, 1, eq - 1)
            v = substr(line, eq + 1)
            sub(/[[:space:]]+$/, "", k)
            if (k != key) {
                next
            }
            sub(/^[[:space:]]+/, "", v)
            sub(/[[:space:]]+$/, "", v)
            sub(/[[:space:]]*\/\/.*$/, "", v)
            if (length(v) >= 2 && substr(v, 1, 1) == "\"" && substr(v, length(v), 1) == "\"") {
                v = substr(v, 2, length(v) - 2)
            }
            print v
            found = 1
            exit
        }
        END {
            if (!found) {
                exit 1
            }
        }
    ' "$file"
}

config_value() {
    local key="$1"
    local file value
    for file in "${CONFIG_FILES[@]}"; do
        if value="$(read_xcconfig_value "$key" "$file")"; then
            printf '%s' "$value"
            return 0
        fi
    done
    return 1
}

require_config_value() {
    local key="$1"
    local value
    if ! value="$(config_value "$key")"; then
        fail "$key is missing in ${CONFIG_FILES[*]}"
    fi
    [[ -n "$value" ]] || fail "$key is empty in ${CONFIG_FILES[*]}"
    printf '%s' "$value"
}

set_mode() {
    local flag="$1"
    local mode="$2"
    if [[ -n "$ARG_MODE_FLAG" && "$ARG_MODE_FLAG" != "$flag" ]]; then
        fail "conflicting options: $ARG_MODE_FLAG and $flag (use --help)"
    fi
    ARG_MODE_FLAG="$flag"
    MODE="$mode"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-notarize)
            set_mode "$1" "build"
            ;;
        --notarize)
            set_mode "$1" "full"
            ;;
        --notarize-only)
            set_mode "$1" "notarize-only"
            ;;
        --verify-only)
            set_mode "$1" "verify-only"
            ;;
        --no-push)
            PUSH=0
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        -*)
            fail "unknown option: $1 (use --help)"
            ;;
        *)
            if [[ -n "$RELEASE_TAG" ]]; then
                fail "unexpected extra argument: $1 (use --help)"
            fi
            RELEASE_TAG="$1"
            ;;
    esac
    shift
done

if [[ -z "$RELEASE_TAG" ]]; then
    fail "missing release tag (use --help)"
fi

if [[ "$RELEASE_TAG" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)-beta\.([1-9][0-9]*)$ ]]; then
    BS_VERSION="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}"
    BETA_NUMBER="${BASH_REMATCH[4]}"
    DISTRIBUTION="beta"
    XCODE_CONFIGURATION="Beta"
    CONFIG_FILES=("$REPO_ROOT/Config-Beta.xcconfig" "$REPO_ROOT/Config.xcconfig")
elif [[ "$RELEASE_TAG" =~ ^v([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    BS_VERSION="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}.${BASH_REMATCH[3]}"
    BETA_NUMBER=""
    DISTRIBUTION="release"
    XCODE_CONFIGURATION="Release"
    CONFIG_FILES=("$REPO_ROOT/Config.xcconfig")
else
    fail "invalid release tag \"$RELEASE_TAG\": expected v<major>.<minor>.<patch> or v<major>.<minor>.<patch>-beta.<n>"
fi

if [[ ! -f "$DEVCONFIG" ]]; then
    fail "missing $DEVCONFIG; copy .devconfig.xcconfig.template to .devconfig.xcconfig and set BSC_SIGN and BSC_TEAM"
fi
for config_file in "${CONFIG_FILES[@]}"; do
    [[ -f "$config_file" ]] || fail "missing $config_file"
done

BSC_SIGN="$(read_xcconfig_value BSC_SIGN "$DEVCONFIG" || true)"
BSC_TEAM="$(read_xcconfig_value BSC_TEAM "$DEVCONFIG" || true)"
[[ -n "$BSC_SIGN" ]] || fail "BSC_SIGN is missing in $DEVCONFIG"
[[ -n "$BSC_TEAM" ]] || fail "BSC_TEAM is missing in $DEVCONFIG"
if [[ "$BSC_SIGN" == "Sign Identifier" || "$BSC_TEAM" == "Apple Development Team" ]]; then
    fail "replace placeholder BSC_SIGN/BSC_TEAM values in $DEVCONFIG"
fi

BS_ORG_ID="$(require_config_value BS_ORG_ID)"
BS_RESTARTER_NAME="$(require_config_value BS_RESTARTER_NAME)"
BS_NM_NAME="$(require_config_value BS_NATIVE_MESSAGING_CONNECTOR_NAME)"
BS_NM_BUNDLE_ID="$(require_config_value BS_B_NATIVE_MESSAGING_CONNECTOR_BUNDLE_ID)"
BS_HOMEPAGE_RAW="$(require_config_value BS_HOMEPAGE)"
BS_UPDATE_APPCAST_RAW="$(require_config_value BS_UPDATE_APPCAST)"
BS_CHANNEL_RAW="$(config_value BS_CHANNEL || true)"
BS_HOMEPAGE="$(printf '%s' "$BS_HOMEPAGE_RAW" | sed 's|\$(XC_SPL)|/|g')"
BS_UPDATE_APPCAST="$(printf '%s' "$BS_UPDATE_APPCAST_RAW" | sed 's|\$(XC_SPL)|/|g')"
[[ -n "$BS_HOMEPAGE" && -n "$BS_UPDATE_APPCAST" ]] || fail "BS_HOMEPAGE or BS_UPDATE_APPCAST is empty in ${CONFIG_FILES[*]}"
BS_CHANNEL_DISPLAY="$(printf '%s' "$BS_CHANNEL_RAW" | sed 's/\$()//g')"
# Beta tags carry their number in the tag (v4.0.0-beta.3 -> BETA_NUMBER=3);
# append it to the channel so the app version reads "4.0.0 Beta 3".
BS_CHANNEL_EFFECTIVE="${BS_CHANNEL_DISPLAY}${BETA_NUMBER:+ $BETA_NUMBER}"
APP_VERSION_EXPECTED="${BS_VERSION}${BS_CHANNEL_EFFECTIVE}"

APP_BUNDLE_ID="${BS_ORG_ID}.beardie"
CONTROLLER_BUNDLE_ID="${APP_BUNDLE_ID}.controllers"
LAUNCHER_BUNDLE_ID="${APP_BUNDLE_ID}.launcher"
RESTARTER_BUNDLE_ID="${APP_BUNDLE_ID}.restarter"
SAFARI_BUNDLE_ID="${APP_BUNDLE_ID}.nowplaying.safari"
UITESTS_BUNDLE_ID="${APP_BUNDLE_ID}.uitests"
APP_GROUP="${BSC_TEAM}.${APP_BUNDLE_ID}"

if [[ "$MODE" == "full" || "$MODE" == "build" || "$MODE" == "notarize-only" ]]; then
    if git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/${RELEASE_TAG}" >/dev/null 2>&1; then
        fail "tag $RELEASE_TAG already exists"
    fi
    if [[ -n "$(git -C "$REPO_ROOT" status --porcelain)" ]]; then
        fail "working tree is not clean; commit or stash changes before building a release"
    fi
fi

CURRENT_BRANCH="$(git -C "$REPO_ROOT" rev-parse --abbrev-ref HEAD)"
if [[ "$MODE" == "full" || "$MODE" == "notarize-only" ]]; then
    if [[ "$PUSH" -eq 1 && "$CURRENT_BRANCH" != "master" ]]; then
        fail "release commit, tag and push must run on master (current branch: $CURRENT_BRANCH); switch to master or use --no-push"
    fi
fi

if git -C "$REPO_ROOT" rev-parse -q --verify "refs/tags/${RELEASE_TAG}" >/dev/null 2>&1; then
    BS_BUILD="$(git -C "$REPO_ROOT" rev-list --count "$RELEASE_TAG")"
else
    BS_BUILD=$(( $(git -C "$REPO_ROOT" rev-list --count HEAD) + 1 ))
fi

# Resolve the signing identity to a full common name when the config only
# names the certificate type (for example "Developer ID Application").
SIGNING_IDENTITY="$BSC_SIGN"
if [[ "$BSC_SIGN" != *:* ]]; then
    identity_line="$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -F "$BSC_SIGN:" \
        | grep -F "($BSC_TEAM)" \
        | head -n 1 || true)"
    if [[ -z "$identity_line" ]]; then
        fail "no code signing identity matching \"$BSC_SIGN\" for team $BSC_TEAM in the keychain"
    fi
    SIGNING_IDENTITY="$(printf '%s\n' "$identity_line" | sed -E 's/^[[:space:]]*[0-9]+\)[[:space:]]*[0-9A-Fa-f]+[[:space:]]*"([^"]+)".*$/\1/')"
    [[ -n "$SIGNING_IDENTITY" ]] || fail "could not parse signing identity from: $identity_line"
fi

RELEASE_MAJOR_MINOR="${BS_VERSION%.*}"
RELEASE_DIR="$REPO_ROOT/.tmp/release-${RELEASE_MAJOR_MINOR}"
ARCHIVE_PATH="$RELEASE_DIR/Beardie.xcarchive"
EXPORT_DIR="$RELEASE_DIR/export"
APP_PATH="$EXPORT_DIR/Beardie.app"
DERIVED_DATA="$RELEASE_DIR/DerivedData"
LOG_DIR="$RELEASE_DIR/logs"
VERIFY_LOG="$LOG_DIR/verify.log"
CHROME_ZIP_ARCHIVE="$ARCHIVE_PATH/Products/web-extensions/Beardie-NowPlaying.chrome.zip"
CHROME_ZIP_BUILD="$REPO_ROOT/build/${XCODE_CONFIGURATION}/web-extensions/Beardie-NowPlaying.chrome.zip"
CWS_BASELINE_ZIP="${CWS_BASELINE_ZIP:-$REPO_ROOT/.worktrees/release-prep/build/Release/web-extensions/Beardie-NowPlaying.chrome.zip}"
APP_ZIP="$RELEASE_DIR/Beardie.app.zip"
SPARKLE_FRAMEWORK="$APP_PATH/Contents/Frameworks/Sparkle.framework"
SPARKLE_BIN="$SPARKLE_FRAMEWORK/Versions/B"
TOOLS_DIR="$RELEASE_DIR/tools"
SIGN_UPDATE_BIN="$TOOLS_DIR/sign_update"
PUBLISH_DIR="$RELEASE_DIR/publish"
PUBLISH_APP_ZIP="$PUBLISH_DIR/Beardie.app.zip"
PUBLISH_CHROME_ZIP="$PUBLISH_DIR/Beardie-NowPlaying.chrome.zip"
RELEASE_NOTES_SRC="$REPO_ROOT/docs/distrib-support/release-notes-${RELEASE_MAJOR_MINOR}.md"
RELEASE_NOTES_NAME="release-notes-${RELEASE_MAJOR_MINOR}.md"
APPCAST_NAME="${BS_UPDATE_APPCAST##*/}"
[[ "$APPCAST_NAME" == appcast-*.xml ]] || fail "unexpected appcast URL in ${CONFIG_FILES[*]}: $BS_UPDATE_APPCAST"
TRACKED_APPCAST="$REPO_ROOT/docs/distrib-support/$APPCAST_NAME"
[[ -f "$TRACKED_APPCAST" ]] || fail "tracked appcast template is missing: $TRACKED_APPCAST"
PUBLISH_APPCAST="$PUBLISH_DIR/$APPCAST_NAME"
PUBLISH_SUMS="$PUBLISH_DIR/SHA256SUMS.txt"
RELEASE_ASSET_NAME="Beardie.app.zip"
RELEASE_ASSET_URL="${BS_HOMEPAGE}/releases/download/${RELEASE_TAG}/${RELEASE_ASSET_NAME}"
if [[ "$DISTRIBUTION" == "beta" ]]; then
    RELEASE_NOTES_PAGE="release-notes-pre.html"
else
    RELEASE_NOTES_PAGE="release-notes.html"
fi
RELEASE_NOTES_URL="${BS_UPDATE_APPCAST%/*}/${RELEASE_NOTES_PAGE}"

EXPORT_OPTIONS_PLIST=""
RESIGN_ENTITLEMENTS_TMP=""
cleanup() {
    if [[ -n "$EXPORT_OPTIONS_PLIST" ]]; then
        rm -f "$EXPORT_OPTIONS_PLIST"
    fi
    if [[ -n "$RESIGN_ENTITLEMENTS_TMP" ]]; then
        rm -f "$RESIGN_ENTITLEMENTS_TMP"
    fi
    return 0
}
trap cleanup EXIT

file_size() {
    stat -f '%z' "$1"
}

file_sha256() {
    shasum -a 256 "$1" | awk '{print $1}'
}

check_identity_exists() {
    if [[ "$BSC_SIGN" == *:* ]]; then
        security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$BSC_SIGN\"" \
            || fail "signing identity \"$BSC_SIGN\" is not available in the keychain"
    else
        security find-identity -v -p codesigning 2>/dev/null | grep -F "$BSC_SIGN:" | grep -Fq "($BSC_TEAM)" \
            || fail "no code signing identity matching \"$BSC_SIGN\" for team $BSC_TEAM in the keychain"
    fi
}

archive_release() {
    check_identity_exists
    mkdir -p "$LOG_DIR" "$RELEASE_DIR"
    rm -rf "$ARCHIVE_PATH" "$EXPORT_DIR" "$DERIVED_DATA" "$PUBLISH_DIR"
    rm -f "$APP_ZIP" "$SIGN_UPDATE_BIN" "$LOG_DIR/notarize.log"
    mkdir -p "$EXPORT_DIR"

    log "==> Archiving Beardie ${APP_VERSION_EXPECTED} ($BS_BUILD) ${XCODE_CONFIGURATION}..."
    if ! xcodebuild \
        -project "$REPO_ROOT/Beardie.xcodeproj" \
        -scheme Beardie \
        -configuration "$XCODE_CONFIGURATION" \
        -archivePath "$ARCHIVE_PATH" \
        -derivedDataPath "$DERIVED_DATA" \
        archive \
        BS_VERSION="$BS_VERSION" \
        BS_BUILD="$BS_BUILD" \
        BS_CHANNEL="$BS_CHANNEL_EFFECTIVE" \
        > "$LOG_DIR/archive.log" 2>&1; then
        echo "error: xcodebuild archive failed; last lines of $LOG_DIR/archive.log:" >&2
        tail -n 80 "$LOG_DIR/archive.log" >&2
        exit 1
    fi
    [[ -d "$ARCHIVE_PATH" ]] || fail "archive was not created at $ARCHIVE_PATH"

    if [[ ! -f "$CHROME_ZIP_ARCHIVE" ]]; then
        fail "archive post-action (Scripts/post-archive.sh) did not copy the ${XCODE_CONFIGURATION} Chrome extension zip to $CHROME_ZIP_ARCHIVE"
    fi
    if unzip -Z1 "$CHROME_ZIP_ARCHIVE" | grep -qE '(^|/)\._'; then
        fail "Chrome extension zip contains AppleDouble metadata entries: $CHROME_ZIP_ARCHIVE"
    fi
    log "Chrome extension zip in archive: $CHROME_ZIP_ARCHIVE"
    log "  size: $(file_size "$CHROME_ZIP_ARCHIVE") bytes, sha256: $(file_sha256 "$CHROME_ZIP_ARCHIVE")"
    if [[ -f "$CHROME_ZIP_BUILD" ]]; then
        log "Chrome extension build zip: $CHROME_ZIP_BUILD"
        log "  size: $(file_size "$CHROME_ZIP_BUILD") bytes, sha256: $(file_sha256 "$CHROME_ZIP_BUILD")"
    fi
}

export_archive() {
    log "==> Exporting Developer ID app..."
    EXPORT_OPTIONS_PLIST="$(mktemp "$RELEASE_DIR/ExportOptions.XXXXXX")"
    cat > "$EXPORT_OPTIONS_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>developer-id</string>
	<key>signingStyle</key>
	<string>manual</string>
	<key>teamID</key>
	<string>${BSC_TEAM}</string>
	<key>signingCertificate</key>
	<string>${BSC_SIGN}</string>
</dict>
</plist>
EOF
    plutil -lint "$EXPORT_OPTIONS_PLIST" >/dev/null || fail "generated ExportOptions.plist is invalid"

    if ! xcodebuild \
        -project "$REPO_ROOT/Beardie.xcodeproj" \
        -archivePath "$ARCHIVE_PATH" \
        -exportArchive \
        -exportPath "$EXPORT_DIR" \
        -exportOptionsPlist "$EXPORT_OPTIONS_PLIST" \
        > "$LOG_DIR/export.log" 2>&1; then
        echo "error: xcodebuild -exportArchive failed; last lines of $LOG_DIR/export.log:" >&2
        tail -n 80 "$LOG_DIR/export.log" >&2
        exit 1
    fi
    [[ -d "$APP_PATH" ]] || fail "exported app was not created at $APP_PATH"
    rm -f "$EXPORT_OPTIONS_PLIST"
    EXPORT_OPTIONS_PLIST=""
}

capture_sparkle_sign_update() {
    mkdir -p "$TOOLS_DIR"
    local found=""
    if [[ -d "$DERIVED_DATA" ]]; then
        found="$(find "$DERIVED_DATA" -type f -path '*/Sparkle/bin/sign_update' -perm -111 2>/dev/null | head -n 1 || true)"
    fi
    if [[ -z "$found" ]]; then
        local d
        for d in "$HOME"/Library/Developer/Xcode/DerivedData/Beardie-*; do
            if [[ -x "$d/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update" ]]; then
                found="$d/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
                break
            fi
        done
    fi
    if [[ -z "$found" ]]; then
        if [[ -x "$SIGN_UPDATE_BIN" ]]; then
            log "Sparkle sign_update tool already preserved: $SIGN_UPDATE_BIN"
            return 0
        fi
        fail "could not find Sparkle sign_update in the build DerivedData or Xcode DerivedData artifacts; build a release archive once or restore Sparkle 2.2.2 artifacts"
    fi
    cp -f "$found" "$SIGN_UPDATE_BIN" || fail "failed to copy Sparkle sign_update from $found"
    chmod +x "$SIGN_UPDATE_BIN"
    log "Sparkle sign_update tool preserved: $SIGN_UPDATE_BIN"
}

codesign_info() {
    codesign -dvvv "$1" 2>&1 || true
}

signature_is_valid() {
    local path="$1"
    local info="$2"
    local team="$3"
    [[ -n "$info" ]] || return 1
    if printf '%s\n' "$info" | grep -q '^Signature=adhoc'; then
        return 1
    fi
    local authority
    authority="$(printf '%s\n' "$info" | grep '^Authority=' | head -n 1 || true)"
    if [[ "$BSC_SIGN" == *:* ]]; then
        [[ "$authority" == "Authority=$BSC_SIGN" ]] || return 1
    else
        [[ "$authority" == "Authority=$BSC_SIGN:"* && "$authority" == *"($team)" ]] || return 1
    fi
    printf '%s\n' "$info" | grep -q "^TeamIdentifier=${team}$" || return 1
    printf '%s\n' "$info" | grep -qE '^CodeDirectory .*flags=0x[0-9a-fA-F]+\(runtime\)' || return 1
    printf '%s\n' "$info" | grep -qE '^Timestamp=[0-9]' || return 1
    return 0
}

collect_macho_files() {
    local root="$1"
    local out="$2"
    : > "$out"
    local file
    while IFS= read -r -d '' file; do
        if file -b "$file" 2>/dev/null | grep -q 'Mach-O'; then
            printf '%s\n' "$file" >> "$out"
        fi
    done < <(find "$root" -type f -print0)
    sort -o "$out" "$out"
}

verify_macho_tree() {
    local app="$1"
    local macho_list="$LOG_DIR/mach-o.txt"
    collect_macho_files "$app" "$macho_list"
    local count
    count="$(wc -l < "$macho_list" | tr -d ' ')"
    [[ "$count" -gt 0 ]] || fail "no Mach-O files found in $app"

    local failures=0
    local file rel info ident verify_out ent
    while IFS= read -r file; do
        rel="${file#$app/}"
        info="$(codesign_info "$file")"
        ident="$(printf '%s\n' "$info" | sed -n 's/^Identifier=//p' | head -n 1)"
        local component_ok=1
        local reason=""

        if printf '%s\n' "$info" | grep -q '^Signature=adhoc'; then
            component_ok=0
            reason="ad-hoc signature"
        elif ! signature_is_valid "$file" "$info" "$BSC_TEAM"; then
            component_ok=0
            reason="signature must have Authority=$BSC_SIGN, TeamIdentifier=$BSC_TEAM, hardened runtime and secure timestamp"
        fi

        if ! verify_out="$(codesign --verify --strict --verbose=2 "$file" 2>&1)"; then
            component_ok=0
            reason="${reason:+$reason; }codesign --verify failed: $(printf '%s' "$verify_out" | tr '\n' ' ')"
        fi

        ent="$(codesign -d --entitlements :- "$file" 2>/dev/null || true)"
        if printf '%s\n' "$ent" | grep -q 'com.apple.security.get-task-allow'; then
            component_ok=0
            reason="${reason:+$reason; }contains com.apple.security.get-task-allow"
        fi

        if [[ "$component_ok" -eq 1 ]]; then
            printf '  OK   %s (%s)\n' "$rel" "${ident:-<no identifier>}" | tee -a "$VERIFY_LOG"
        else
            printf '  FAIL %s: %s\n' "$rel" "$reason" | tee -a "$VERIFY_LOG" >&2
            failures=$((failures + 1))
        fi
    done < "$macho_list"

    if [[ "$failures" -ne 0 ]]; then
        fail "$failures Mach-O component(s) failed signature/entitlement verification"
    fi
    log "  Verified $count Mach-O files in Beardie.app"
}

verify_bundle_id() {
    local bundle="$1"
    local expected="$2"
    [[ -e "$bundle" ]] || fail "missing component: ${bundle#$APP_PATH/}"
    local plist=""
    if [[ -f "$bundle/Contents/Info.plist" ]]; then
        plist="$bundle/Contents/Info.plist"
    elif [[ -f "$bundle/Resources/Info.plist" ]]; then
        plist="$bundle/Resources/Info.plist"
    else
        fail "missing Info.plist in ${bundle#$APP_PATH/}"
    fi
    local actual
    actual="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist" 2>/dev/null || true)"
    local label="${bundle#$APP_PATH/}"
    if [[ "$label" == "$bundle" ]]; then
        label="Beardie.app"
    fi
    [[ "$actual" == "$expected" ]] || fail "$label: expected bundle ID $expected, got ${actual:-<empty>}"
    local info ident
    info="$(codesign_info "$bundle")"
    ident="$(printf '%s\n' "$info" | sed -n 's/^Identifier=//p' | head -n 1)"
    [[ "$ident" == "$expected" ]] || fail "$label: expected codesign Identifier $expected, got ${ident:-<empty>}"
    if ! codesign --verify --strict --verbose=2 "$bundle" >/dev/null 2>&1; then
        fail "$label: codesign --verify --strict failed"
    fi
    printf '  OK   bundle ID %s (%s)\n' "$label" "$actual" | tee -a "$VERIFY_LOG"
}

verify_bare_identifier() {
    local path="$1"
    local expected="$2"
    [[ -f "$path" ]] || fail "missing executable: ${path#$APP_PATH/}"
    local info ident
    info="$(codesign_info "$path")"
    ident="$(printf '%s\n' "$info" | sed -n 's/^Identifier=//p' | head -n 1)"
    [[ "$ident" == "$expected" ]] || fail "${path#$APP_PATH/}: expected codesign Identifier $expected, got ${ident:-<empty>}"
    printf '  OK   executable %s (%s)\n' "${path#$APP_PATH/}" "$ident" | tee -a "$VERIFY_LOG"
}

verify_entitlements_group() {
    local path="$1"
    local expected_group="$2"
    local ent
    ent="$(codesign -d --entitlements :- "$path" 2>/dev/null || true)"
    printf '%s\n' "$ent" | grep -Fq "<string>$expected_group</string>" \
        || fail "${path#$APP_PATH/}: entitlements do not contain application group $expected_group"
    printf '  OK   app group %s in %s\n' "$expected_group" "${path#$APP_PATH/}" | tee -a "$VERIFY_LOG"
}

verify_release_app() {
    [[ -d "$APP_PATH" ]] || fail "exported app not found at $APP_PATH (run ./build-release.sh first)"
    mkdir -p "$LOG_DIR"
    : > "$VERIFY_LOG"

    log "==> Verifying signatures and entitlements..."
    log "  App group: $APP_GROUP"

    # Expected components that must exist as signed Mach-O code.
    local required_macho=(
        "$APP_PATH/Contents/MacOS/Beardie"
        "$APP_PATH/Contents/XPCServices/BeardieControllers.xpc/Contents/MacOS/BeardieControllers"
        "$APP_PATH/Contents/PlugIns/NowPlayingSafari.appex/Contents/MacOS/NowPlayingSafari"
        "$APP_PATH/Contents/Library/LoginItems/BeardieLaunchAtLogin.app/Contents/MacOS/BeardieLaunchAtLogin"
        "$APP_PATH/Contents/PlugIns/$BS_RESTARTER_NAME"
        "$APP_PATH/Contents/MacOS/$BS_NM_NAME"
        "$APP_PATH/Contents/XPCServices/BeardieControllers.xpc/Contents/Frameworks/MediaRemoteAdapter.framework/Versions/A/MediaRemoteAdapter"
        "$SPARKLE_FRAMEWORK/Versions/B/Sparkle"
        "$SPARKLE_BIN/Autoupdate"
        "$SPARKLE_BIN/Updater.app/Contents/MacOS/Updater"
        "$SPARKLE_BIN/XPCServices/Installer.xpc/Contents/MacOS/Installer"
        "$SPARKLE_BIN/XPCServices/Downloader.xpc/Contents/MacOS/Downloader"
    )
    local p
    for p in "${required_macho[@]}"; do
        [[ -f "$p" ]] || fail "missing required component: ${p#$APP_PATH/}"
    done

    verify_macho_tree "$APP_PATH"

    # Check the whole tree and every expected bundle ID.
    log "  Checking bundle IDs..."
    verify_bundle_id "$APP_PATH" "$APP_BUNDLE_ID"
    verify_bundle_id "$APP_PATH/Contents/XPCServices/BeardieControllers.xpc" "$CONTROLLER_BUNDLE_ID"
    verify_bundle_id "$APP_PATH/Contents/PlugIns/NowPlayingSafari.appex" "$SAFARI_BUNDLE_ID"
    verify_bundle_id "$APP_PATH/Contents/Library/LoginItems/BeardieLaunchAtLogin.app" "$LAUNCHER_BUNDLE_ID"
    verify_bundle_id "$SPARKLE_FRAMEWORK" "org.sparkle-project.Sparkle"
    verify_bundle_id "$SPARKLE_BIN/Updater.app" "org.sparkle-project.Sparkle.Updater"
    verify_bundle_id "$SPARKLE_BIN/XPCServices/Installer.xpc" "org.sparkle-project.InstallerLauncher"
    verify_bundle_id "$SPARKLE_BIN/XPCServices/Downloader.xpc" "org.sparkle-project.Downloader"
    verify_bundle_id "$APP_PATH/Contents/XPCServices/BeardieControllers.xpc/Contents/Frameworks/MediaRemoteAdapter.framework" "com.vandenbe.MediaRemoteAdapter"
    verify_bare_identifier "$APP_PATH/Contents/PlugIns/$BS_RESTARTER_NAME" "$BS_RESTARTER_NAME"
    verify_bare_identifier "$APP_PATH/Contents/MacOS/$BS_NM_NAME" "$BS_NM_NAME"
    log "  Native messaging connector bundle id in Config.xcconfig: $BS_NM_BUNDLE_ID (frozen host protocol ID)"
    log "  UITests bundle id in Config.xcconfig: $UITESTS_BUNDLE_ID"

    log "  Checking entitlements..."
    verify_entitlements_group "$APP_PATH" "$APP_GROUP"
    verify_entitlements_group "$APP_PATH/Contents/XPCServices/BeardieControllers.xpc" "$APP_GROUP"
    verify_entitlements_group "$APP_PATH/Contents/PlugIns/NowPlayingSafari.appex" "$APP_GROUP"
    verify_entitlements_group "$APP_PATH/Contents/MacOS/$BS_NM_NAME" "$APP_GROUP"
    local restarter_ent
    restarter_ent="$(codesign -d --entitlements :- "$APP_PATH/Contents/PlugIns/$BS_RESTARTER_NAME" 2>/dev/null || true)"
    if printf '%s\n' "$restarter_ent" | grep -q 'com.apple.application-identifier'; then
        printf '%s\n' "$restarter_ent" | grep -Fq "<string>${BSC_TEAM}.${RESTARTER_BUNDLE_ID}</string>" \
            || fail "$BS_RESTARTER_NAME: unexpected com.apple.application-identifier"
        printf '  OK   restarter application identifier %s\n' "${BSC_TEAM}.${RESTARTER_BUNDLE_ID}" | tee -a "$VERIFY_LOG"
    fi

    # Verify the app's version/build metadata and that no get-task-allow is
    # present anywhere in the exported tree.
    local app_version app_build
    app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist")"
    app_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PATH/Contents/Info.plist")"
    [[ "$app_version" == "$APP_VERSION_EXPECTED" ]] || fail "app CFBundleShortVersionString is $app_version, expected $APP_VERSION_EXPECTED"
    [[ "$app_build" == "$BS_BUILD" ]] || fail "app CFBundleVersion is $app_build, expected $BS_BUILD"

    log "  Running codesign --verify --deep --strict..."
    local deep_log
    if ! deep_log="$(codesign --verify --deep --strict --verbose=2 "$APP_PATH" 2>&1)"; then
        fail "codesign --verify --deep --strict failed: $deep_log"
    fi
    printf '%s\n' "$deep_log" >> "$VERIFY_LOG"
    log "  OK   deep strict verification passed"

    # Entitlements across every Mach-O (already checked per file, but keep an
    # explicit summary line for the report).
    local file ent
    while IFS= read -r file; do
        ent="$(codesign -d --entitlements :- "$file" 2>/dev/null || true)"
        if printf '%s\n' "$ent" | grep -q 'com.apple.security.get-task-allow'; then
            fail "com.apple.security.get-task-allow found in ${file#$APP_PATH/}"
        fi
    done < "$LOG_DIR/mach-o.txt"
    log "  OK   no com.apple.security.get-task-allow in any component"
    log "Verification report: $VERIFY_LOG"
}

sparkle_needs_resign() {
    [[ -d "$SPARKLE_FRAMEWORK" ]] || return 1
    local helpers=(
        "$SPARKLE_BIN/Autoupdate"
        "$SPARKLE_BIN/Updater.app"
        "$SPARKLE_BIN/XPCServices/Installer.xpc"
        "$SPARKLE_BIN/XPCServices/Downloader.xpc"
    )
    local h info
    for h in "${helpers[@]}"; do
        [[ -e "$h" ]] || continue
        info="$(codesign_info "$h")"
        if printf '%s\n' "$info" | grep -q '^Signature=adhoc'; then
            return 0
        fi
        if ! signature_is_valid "$h" "$info" "$BSC_TEAM"; then
            return 0
        fi
    done
    return 1
}

resign_sparkle_and_app() {
    [[ -d "$SPARKLE_FRAMEWORK" ]] || fail "Sparkle.framework not found in $APP_PATH"
    log "==> Sparkle helpers need Developer ID signing; re-signing inside-out (no --deep)..."
    RESIGN_ENTITLEMENTS_TMP="$(mktemp "$RELEASE_DIR/app-entitlements.XXXXXX")"
    if ! codesign -d --entitlements :- "$APP_PATH" > "$RESIGN_ENTITLEMENTS_TMP" 2>/dev/null; then
        fail "could not read exported app entitlements before re-signing"
    fi
    grep -q '<dict>' "$RESIGN_ENTITLEMENTS_TMP" || fail "exported app entitlements could not be read before re-signing"
    if grep -q 'com.apple.security.get-task-allow' "$RESIGN_ENTITLEMENTS_TMP"; then
        fail "exported ${XCODE_CONFIGURATION} app still contains com.apple.security.get-task-allow"
    fi

    local opts=(--force --sign "$SIGNING_IDENTITY" --options runtime --timestamp)
    codesign "${opts[@]}" --preserve-metadata=entitlements "$SPARKLE_BIN/XPCServices/Downloader.xpc"
    codesign "${opts[@]}" --preserve-metadata=entitlements "$SPARKLE_BIN/XPCServices/Installer.xpc"
    codesign "${opts[@]}" "$SPARKLE_BIN/Updater.app"
    codesign "${opts[@]}" "$SPARKLE_BIN/Autoupdate"
    codesign "${opts[@]}" "$SPARKLE_FRAMEWORK"
    codesign "${opts[@]}" --entitlements "$RESIGN_ENTITLEMENTS_TMP" "$APP_PATH"

    rm -f "$RESIGN_ENTITLEMENTS_TMP"
    RESIGN_ENTITLEMENTS_TMP=""
    log "  Sparkle helpers, Sparkle.framework and Beardie.app re-signed"
}

create_app_zip() {
    log "==> Creating app zip..."
    rm -f "$APP_ZIP"
    /usr/bin/ditto -c -k --keepParent "$APP_PATH" "$APP_ZIP"
    [[ -f "$APP_ZIP" ]] || fail "failed to create $APP_ZIP"
    unzip -tq "$APP_ZIP" >/dev/null || fail "zip integrity check failed: $APP_ZIP"
    log "App zip: $APP_ZIP"
    log "  size: $(file_size "$APP_ZIP") bytes, sha256: $(file_sha256 "$APP_ZIP")"
}

notarize_release() {
    [[ -d "$APP_PATH" ]] || fail "exported app not found at $APP_PATH"
    local submit_zip="$RELEASE_DIR/notarization-submit.zip"
    local notarize_log="$LOG_DIR/notarize.log"
    rm -f "$submit_zip"

    log "==> Checking notarization keychain profile \"$NOTARY_PROFILE\"..."
    if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
        fail "notarization keychain profile \"$NOTARY_PROFILE\" is missing or unavailable; unlock the macOS session (synced keychain items are unavailable while the screen is locked) and check the profile, or create it with: xcrun notarytool store-credentials \"$NOTARY_PROFILE\" --apple-id <apple-id> --team-id <team-id> --password <app-specific-password>"
    fi

    log "==> Creating submission zip..."
    /usr/bin/ditto -c -k --keepParent "$APP_PATH" "$submit_zip"

    log "==> Submitting to Apple notary service (keychain profile: $NOTARY_PROFILE)..."
    local submit_status=0
    if ! xcrun notarytool submit "$submit_zip" \
        --keychain-profile "$NOTARY_PROFILE" \
        --wait 2>&1 | tee "$notarize_log"; then
        submit_status=1
    fi
    rm -f "$submit_zip"
    if [[ "$submit_status" -ne 0 ]] || ! grep -q 'status: Accepted' "$notarize_log"; then
        echo "error: notarization failed or was not accepted (see $notarize_log)" >&2
        echo "hint: check the keychain profile \"$NOTARY_PROFILE\" with 'xcrun notarytool history --keychain-profile $NOTARY_PROFILE' or recreate it with 'xcrun notarytool store-credentials $NOTARY_PROFILE ...'" >&2
        exit 1
    fi

    log "==> Stapling notarization ticket..."
    xcrun stapler staple "$APP_PATH"
    xcrun stapler validate "$APP_PATH"

    log "==> Re-verifying signatures after stapling..."
    verify_release_app

    log "==> Running Gatekeeper assessment..."
    spctl --assess --type execute --verbose=4 "$APP_PATH"

    create_app_zip
    log "Notarized and stapled app: $APP_PATH"
}

verify_chrome_against_baseline() {
    local archive_zip="$1"
    if [[ ! -f "$CWS_BASELINE_ZIP" ]]; then
        log "  CWS baseline zip not found at $CWS_BASELINE_ZIP; skipping optional per-file content comparison"
        return 0
    fi
    local check_dir
    check_dir="$(mktemp -d "$RELEASE_DIR/chrome-check.XXXXXX")"
    mkdir -p "$check_dir/baseline" "$check_dir/release"
    if ! unzip -q "$CWS_BASELINE_ZIP" -d "$check_dir/baseline"; then
        rm -rf "$check_dir"
        fail "could not extract CWS baseline zip: $CWS_BASELINE_ZIP"
    fi
    if ! unzip -q "$archive_zip" -d "$check_dir/release"; then
        rm -rf "$check_dir"
        fail "could not extract archive Chrome zip: $archive_zip"
    fi
    if [[ ! -f "$check_dir/baseline/manifest.json" || ! -f "$check_dir/release/manifest.json" ]]; then
        rm -rf "$check_dir"
        fail "Chrome zip is missing manifest.json while comparing with CWS baseline"
    fi
    # The manifest "version" is derived from the release build number, which
    # changes with every release commit; ignore only that field in the diff.
    sed -i '' '/^[[:space:]]*"version"[[:space:]]*:/d' \
        "$check_dir/baseline/manifest.json" "$check_dir/release/manifest.json"
    if ! diff -ru "$check_dir/baseline" "$check_dir/release" >/dev/null; then
        rm -rf "$check_dir"
        fail "${XCODE_CONFIGURATION} Chrome zip content differs from CWS baseline $CWS_BASELINE_ZIP"
    fi
    rm -rf "$check_dir"
    log "  Chrome extension zip content matches CWS baseline file-by-file except manifest version ($CWS_BASELINE_ZIP)"
}

publish_release() {
    [[ -d "$APP_PATH" ]] || fail "exported app not found at $APP_PATH"
    [[ -f "$APP_ZIP" ]] || fail "final app zip is missing; notarization and stapling must complete before publish"
    [[ -f "$CHROME_ZIP_ARCHIVE" ]] || fail "archive Chrome extension zip is missing: $CHROME_ZIP_ARCHIVE"
    [[ -f "$RELEASE_NOTES_SRC" ]] || fail "release notes source is missing: $RELEASE_NOTES_SRC"

    capture_sparkle_sign_update

    log "==> Creating publish artifacts..."
    rm -rf "$PUBLISH_DIR"
    mkdir -p "$PUBLISH_DIR"

    /usr/bin/ditto "$APP_ZIP" "$PUBLISH_APP_ZIP" || fail "failed to copy final app zip into $PUBLISH_DIR"
    cp -p "$CHROME_ZIP_ARCHIVE" "$PUBLISH_CHROME_ZIP" || fail "failed to copy Chrome extension zip into $PUBLISH_DIR"
    cp -p "$RELEASE_NOTES_SRC" "$PUBLISH_DIR/$RELEASE_NOTES_NAME" || fail "failed to copy release notes into $PUBLISH_DIR"

    if unzip -Z1 "$PUBLISH_CHROME_ZIP" | grep -qE '(^|/)\._'; then
        fail "published Chrome zip contains AppleDouble metadata entries"
    fi
    verify_chrome_against_baseline "$PUBLISH_CHROME_ZIP"

    log "  Signing final app zip with Sparkle sign_update (account: $SPARKLE_ACCOUNT)..."
    local sign_output ed_signature reported_length zip_size
    if ! sign_output="$("$SIGN_UPDATE_BIN" --account "$SPARKLE_ACCOUNT" "$PUBLISH_APP_ZIP" 2>&1)"; then
        printf '%s\n' "$sign_output" >&2
        fail "Sparkle sign_update failed for account \"$SPARKLE_ACCOUNT\"; unlock the login keychain and allow sign_update access to the Sparkle EdDSA key (account \"$SPARKLE_ACCOUNT\"), then rerun"
    fi
    if printf '%s\n' "$sign_output" | grep -qE 'ERROR!|ABORTED!'; then
        printf '%s\n' "$sign_output" >&2
        fail "Sparkle sign_update could not access the EdDSA key for account \"$SPARKLE_ACCOUNT\"; unlock the login keychain and allow access, then rerun"
    fi
    ed_signature="$(printf '%s\n' "$sign_output" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')"
    reported_length="$(printf '%s\n' "$sign_output" | sed -n 's/.*length="\([0-9]*\)".*/\1/p')"
    [[ -n "$ed_signature" ]] || fail "could not parse sparkle:edSignature from sign_update output: $sign_output"
    zip_size="$(file_size "$PUBLISH_APP_ZIP")"
    if [[ -n "$reported_length" && "$reported_length" != "$zip_size" ]]; then
        fail "sign_update reported length $reported_length but final zip size is $zip_size"
    fi
    if ! "$SIGN_UPDATE_BIN" --account "$SPARKLE_ACCOUNT" --verify "$PUBLISH_APP_ZIP" "$ed_signature" >/dev/null 2>&1; then
        fail "Sparkle EdDSA signature verification failed for $PUBLISH_APP_ZIP"
    fi
    log "  EdDSA signature: $ed_signature"

    local min_os pub_date
    min_os="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP_PATH/Contents/Info.plist" 2>/dev/null || true)"
    [[ -n "$min_os" ]] || fail "could not read LSMinimumSystemVersion from $APP_PATH/Contents/Info.plist"
    pub_date="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

    cat > "$PUBLISH_APPCAST" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<!--
    Beardie ${BS_VERSION%%.*}.x ${DISTRIBUTION} Sparkle feed (ready-to-deploy publish artifact).
    Generated by build-release.sh for tag ${RELEASE_TAG}.
-->
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
    <channel>
        <title>Beardie</title>
        <description>Most recent changes with links to updates.</description>
        <language>en</language>
        <item>
            <title>Beardie ${APP_VERSION_EXPECTED}</title>
            <link>${BS_HOMEPAGE}</link>
            <sparkle:releaseNotesLink>${RELEASE_NOTES_URL}</sparkle:releaseNotesLink>
            <pubDate>${pub_date}</pubDate>
            <sparkle:version>${BS_BUILD}</sparkle:version>
            <sparkle:shortVersionString>${APP_VERSION_EXPECTED}</sparkle:shortVersionString>
            <sparkle:minimumSystemVersion>${min_os}</sparkle:minimumSystemVersion>
            <enclosure url="${RELEASE_ASSET_URL}" length="${zip_size}" type="application/octet-stream" sparkle:edSignature="${ed_signature}" />
        </item>
    </channel>
</rss>
EOF
    xmllint --noout "$PUBLISH_APPCAST" || fail "generated appcast is not valid XML: $PUBLISH_APPCAST"
    log "  Appcast: $PUBLISH_APPCAST"
    log "    enclosure url: $RELEASE_ASSET_URL"
    log "    enclosure length: $zip_size"
    log "    pubDate: $pub_date"

    (
        cd "$PUBLISH_DIR"
        shasum -a 256 "$PUBLISH_APP_ZIP" "$PUBLISH_CHROME_ZIP" "$PUBLISH_APPCAST" "$PUBLISH_DIR/$RELEASE_NOTES_NAME" | sed "s|$PUBLISH_DIR/||" > "$PUBLISH_SUMS"
        shasum -a 256 -c "$PUBLISH_SUMS" >/dev/null
    ) || fail "failed to create or verify $PUBLISH_SUMS"

    local publish_count
    publish_count="$(find "$PUBLISH_DIR" -mindepth 1 -maxdepth 1 -type f | wc -l | tr -d ' ')"
    [[ "$publish_count" -eq 5 ]] || fail "unexpected number of files in $PUBLISH_DIR: $publish_count (expected 5)"

    cp -f "$PUBLISH_APPCAST" "$TRACKED_APPCAST" || fail "failed to update tracked appcast: $TRACKED_APPCAST"
    xmllint --noout "$TRACKED_APPCAST" || fail "tracked appcast is not valid XML: $TRACKED_APPCAST"
    log "  Tracked appcast updated: $TRACKED_APPCAST"

    log "Publish artifacts ready: $PUBLISH_DIR"
    ls -lh "$PUBLISH_DIR"
}

finalize_release_git() {
    [[ -f "$TRACKED_APPCAST" ]] || fail "tracked appcast is missing: $TRACKED_APPCAST"
    local expected_rel="docs/distrib-support/$APPCAST_NAME"
    local changed line rel
    changed="$(git -C "$REPO_ROOT" status --porcelain)" || fail "git status failed in $REPO_ROOT"
    [[ -n "$changed" ]] || fail "no tracked appcast changes to commit for $RELEASE_TAG"
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        rel="${line:3}"
        if [[ "$rel" != "$expected_rel" ]]; then
            fail "unexpected working tree change before release commit: $rel (only $expected_rel should change)"
        fi
    done <<< "$changed"

    log "==> Committing updated feed and creating tag $RELEASE_TAG..."
    git -C "$REPO_ROOT" add -- "$TRACKED_APPCAST" || fail "git add failed for $TRACKED_APPCAST"
    git -C "$REPO_ROOT" commit -m "Release ${RELEASE_TAG}" -- "$TRACKED_APPCAST" >/dev/null || fail "git commit failed for $RELEASE_TAG"
    local head_build
    head_build="$(git -C "$REPO_ROOT" rev-list --count HEAD)"
    [[ "$head_build" == "$BS_BUILD" ]] || fail "release commit count $head_build does not match expected build number $BS_BUILD"
    git -C "$REPO_ROOT" tag -a "$RELEASE_TAG" -m "Beardie ${RELEASE_TAG}" || fail "git tag failed for $RELEASE_TAG"
    log "  Commit: $(git -C "$REPO_ROOT" rev-parse --short HEAD)"
    log "  Tag:    $RELEASE_TAG"

    if [[ "$PUSH" -eq 1 ]]; then
        log "==> Pushing branch ${CURRENT_BRANCH} and tag ${RELEASE_TAG} to origin..."
        if ! git -C "$REPO_ROOT" push --atomic origin "HEAD:refs/heads/${CURRENT_BRANCH}" "refs/tags/${RELEASE_TAG}"; then
            fail "failed to push branch and tag; push manually: git push origin ${CURRENT_BRANCH} refs/tags/${RELEASE_TAG}"
        fi
        log "  Pushed branch and tag."
    else
        log "  Push skipped (--no-push). Next step: git push origin ${CURRENT_BRANCH} refs/tags/${RELEASE_TAG}"
    fi
}

cleanup_derived_data() {
    if [[ -d "$DERIVED_DATA" ]]; then
        rm -rf "$DERIVED_DATA"
        log "Removed temporary DerivedData: $DERIVED_DATA"
    fi
}

report_artifacts() {
    log ""
    log "Release: $RELEASE_TAG ($XCODE_CONFIGURATION, build $BS_BUILD, channel $DISTRIBUTION)"
    log "  feed:      $TRACKED_APPCAST"
    log "Artifacts:"
    log "  xcarchive: $ARCHIVE_PATH"
    log "  app:       $APP_PATH"
    if [[ -f "$APP_ZIP" ]]; then
        log "  app zip:   $APP_ZIP ($(file_size "$APP_ZIP") bytes, sha256 $(file_sha256 "$APP_ZIP"))"
    fi
    if [[ -f "$CHROME_ZIP_ARCHIVE" ]]; then
        log "  chrome zip (archive): $CHROME_ZIP_ARCHIVE"
        log "    $(file_size "$CHROME_ZIP_ARCHIVE") bytes, sha256 $(file_sha256 "$CHROME_ZIP_ARCHIVE")"
    fi
    if [[ -d "$PUBLISH_DIR" ]]; then
        log "  publish/:   $PUBLISH_DIR"
        local f
        for f in "$PUBLISH_APP_ZIP" "$PUBLISH_CHROME_ZIP" "$PUBLISH_DIR/$RELEASE_NOTES_NAME" "$PUBLISH_APPCAST" "$PUBLISH_SUMS"; do
            if [[ -f "$f" ]]; then
                log "    $f ($(file_size "$f") bytes, sha256 $(file_sha256 "$f"))"
            fi
        done
    fi
    log "  logs:      $LOG_DIR"
}

case "$MODE" in
    full)
        archive_release
        export_archive
        capture_sparkle_sign_update
        cleanup_derived_data
        if sparkle_needs_resign; then
            resign_sparkle_and_app
        fi
        verify_release_app
        notarize_release
        publish_release
        finalize_release_git
        report_artifacts
        ;;
    build)
        archive_release
        export_archive
        capture_sparkle_sign_update
        cleanup_derived_data
        if sparkle_needs_resign; then
            resign_sparkle_and_app
        fi
        verify_release_app
        create_app_zip
        log ""
        log "NOTICE: --no-notarize was used; notarization, stapling, Gatekeeper assessment and publish/ were skipped."
        log "Artifacts under $RELEASE_DIR are NOT ready for publication."
        report_artifacts
        ;;
    notarize-only)
        verify_release_app
        notarize_release
        publish_release
        finalize_release_git
        report_artifacts
        ;;
    verify-only)
        verify_release_app
        ;;
esac
