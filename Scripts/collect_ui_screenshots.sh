#!/bin/bash
#
# Copies Beardie UI-test screenshots into the repository.
#
# The UI test runner writes screenshots to its temporary directory
# (`$TMPDIR/BeardieUITests/latest`) or, when sandboxed, into its container.
# This script collects them into `.tmp/ui-screenshots/<subfolder>/`, which is
# git-ignored.
#
# Usage:
#   Scripts/collect_ui_screenshots.sh [subfolder] [pane]
#
# Example:
#   Scripts/collect_ui_screenshots.sh before shortcuts-pane
#   Scripts/collect_ui_screenshots.sh controllers controllers-pane
#   Scripts/collect_ui_screenshots.sh controllers-sonos controllers-pane-sonos
#
# When the pane name is omitted, the historical shortcuts-pane.png preference
# is used. The fallback is any existing capture directory.

set -e

SUBDIR="${1:-latest}"
PANE="${2:-}"

case "$SUBDIR" in
    ""|.|..|*/*|*[!A-Za-z0-9._-]*)
        echo "Invalid subfolder name: $SUBDIR" >&2
        exit 1
        ;;
esac

REPO="$(cd "$(dirname "$0")/.." && pwd)"
CONTAINER=$(find "$HOME/Library/Containers" -maxdepth 1 -type d -iname "*beardie*uitests.xctrunner" 2>/dev/null | head -1)

CANDIDATES=("$REPO/.tmp/ui-screenshots/raw")
if [ -n "$CONTAINER" ]; then
    CANDIDATES+=("$CONTAINER/Data/tmp/BeardieUITests/latest")
fi
CANDIDATES+=("$TMPDIR/BeardieUITests/latest")

SRC=""
# Prefer a directory that actually contains the requested pane capture. A
# signed UI-test runner is sandboxed and writes into its container, while a
# stale temporary directory may contain only failure diagnostics. When no pane
# is requested, keep the historical shortcuts-pane.png preference.
for candidate in "${CANDIDATES[@]}"; do
    if [ -n "$PANE" ]; then
        if [ -f "$candidate/$PANE.png" ]; then
            SRC="$candidate"
            break
        fi
    elif [ -f "$candidate/shortcuts-pane.png" ]; then
        SRC="$candidate"
        break
    fi
done

if [ -z "$SRC" ]; then
    for candidate in "${CANDIDATES[@]}"; do
        if [ -d "$candidate" ]; then
            SRC="$candidate"
            break
        fi
    done
fi

if [ -z "$SRC" ]; then
    echo "Beardie UI-test screenshots were not found." >&2
    echo "Run the BeardieUITests scheme first." >&2
    exit 1
fi

DEST="$REPO/.tmp/ui-screenshots/$SUBDIR"
mkdir -p "$REPO/.tmp/ui-screenshots"
rm -rf "$DEST"
mkdir -p "$DEST"

# Failure diagnostics are useful for debugging, but stale failure files from
# earlier runs must not replace the current capture. With an explicit pane,
# copy only that pane (and its accessibility hierarchy) so older captures do
# not leak into the result.
if [ -n "$PANE" ]; then
    cp "$SRC/$PANE.png" "$DEST/"
    if [ -f "$SRC/$PANE-ax.txt" ]; then
        cp "$SRC/$PANE-ax.txt" "$DEST/"
    fi
else
    find "$SRC" -maxdepth 1 -type f -name "*.png" ! -name "failure-*" -exec cp {} "$DEST/" \;
    find "$SRC" -maxdepth 1 -type f -name "*-ax.txt" ! -name "failure-*" -exec cp {} "$DEST/" \;
fi
if [ -z "$(ls -A "$DEST")" ]; then
    cp -R "$SRC/." "$DEST/"
fi

echo "Screenshots copied to .tmp/ui-screenshots/$SUBDIR"
ls -1 "$DEST"
