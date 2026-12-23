#!/bin/bash
#
# Thin wrapper around Scripts/build-release.sh.
# Run from the repository root: ./build-release.sh <tag> [options]
# See ./build-release.sh --help for modes and flags.

set -euo pipefail
REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
exec "$REPO_ROOT/Scripts/build-release.sh" "$@"
