#!/bin/bash
#
# Mechanical documentation consistency checks.
#
# Verifies:
# - required documentation files exist;
# - relative Markdown links in README, AGENTS and docs resolve to real paths;
# - every document listed in the AGENTS "Documentation map" exists;
# - README still links to the developer architecture document.
#
# Semantic checks (does the prose match current behavior?) remain manual. See
# AGENTS.md -> Documentation maintenance.
#
# Usage:
#   Scripts/check-docs.sh

set -euo pipefail

REPO="$(cd "$(dirname "$0")/.." && pwd)"

python3 - "$REPO" <<'PY'
from pathlib import Path
from urllib.parse import unquote
import re
import sys

root = Path(sys.argv[1]).resolve()
errors: list[str] = []
checked_links = 0
checked_files = 0

required = [
    "README.md",
    "AGENTS.md",
    "docs/developer-architecture.md",
    "docs/nowplaying-target-resolver.md",
    "docs/nowplaying-browser-bridge.md",
    "docs/nowplaying-mediaremote-adapter.md",
    "docs/nowplaying-controller-xpc.md",
    "docs/nowplaying-election-watchdog.md",
    "docs/adapter-application-activation.md",
    "docs/developers-guide-web.md",
    "docs/supported-strategies.md",
    "docs/apple-music-app-issue.md",
    ".agents/skills/beardie-ui-testing/SKILL.md",
    ".agents/skills/beardie-safari-extension-testing/SKILL.md",
]

for relative in required:
    if not (root / relative).is_file():
        errors.append(f"required file is missing: {relative}")

markdown_files = [
    root / "README.md",
    root / "AGENTS.md",
    *sorted((root / "docs").rglob("*.md")),
    *sorted((root / ".agents" / "skills").rglob("*.md")),
]

link_pattern = re.compile(r"\]\(([^)]+)\)")

def is_external(link: str) -> bool:
    link = link.strip()
    return (
        not link
        or link.startswith("#")
        or link.startswith("http://")
        or link.startswith("https://")
        or link.startswith("mailto:")
        or link.startswith("tel:")
        or link.startswith("{{")
        or link.startswith("<")
    )

for source in markdown_files:
    if not source.is_file():
        continue

    checked_files += 1
    text = source.read_text(encoding="utf-8")

    for raw_link in link_pattern.findall(text):
        if is_external(raw_link):
            continue

        # Drop an optional Markdown title and an anchor. This repository does
        # not use titled links, but supporting them avoids false positives.
        link = raw_link.strip().split()[0]
        link = link.split("#", 1)[0].strip()
        if not link:
            continue

        link = unquote(link)
        target = (source.parent / link).resolve()
        checked_links += 1

        try:
            target.relative_to(root)
        except ValueError:
            errors.append(
                f"{source.relative_to(root)}: link escapes the repository: {raw_link}"
            )
            continue

        if not target.exists():
            errors.append(
                f"{source.relative_to(root)}: missing target: {raw_link}"
            )

# The documentation map is the agent-facing index. Every doc it names must be
# present, even if the row is a code span rather than a Markdown link.
agents = (root / "AGENTS.md").read_text(encoding="utf-8")
map_match = re.search(
    r"^## Documentation map\s*$(.*?)^## ",
    agents,
    flags=re.MULTILINE | re.DOTALL,
)
if not map_match:
    errors.append("AGENTS.md: '## Documentation map' section is missing")
else:
    map_text = map_match.group(1)
    references = re.findall(r"\]\(([^)]+\.md)(?:#[^)]*)?\)", map_text)
    references += re.findall(r"`([^`]+\.md)`", map_text)
    for relative in references:
        relative = relative.split("#", 1)[0]
        if relative.startswith(("http://", "https://")):
            continue
        if not (root / relative).is_file():
            errors.append(
                f"AGENTS.md documentation map points to a missing file: {relative}"
            )

# The architecture document names project targets. Catch a target rename or
# removal without requiring a full xcodebuild package resolution.
project = root / "Beardie.xcodeproj" / "project.pbxproj"
if not project.is_file():
    errors.append("Beardie.xcodeproj/project.pbxproj is missing")
else:
    pbxproj = project.read_text(encoding="utf-8")
    targets = [
        "Beardie",
        "BeardieControllers",
        "BeardieTests",
        "BeardieUITests",
        "BeardieLaunchAtLogin",
        "restarter",
        "beardie-nm-connector",
        "BS-Extension",
        "NowPlayingSafari",
        "MediaRemoteAdapter",
        "Prepare Extensions",
        "Build Extensions",
        "prepare-build",
    ]
    for target in targets:
        pattern = rf'name = "?{re.escape(target)}"?;'
        if not re.search(pattern, pbxproj):
            errors.append(
                f"Beardie.xcodeproj: target is missing or renamed: {target}"
            )

readme = (root / "README.md").read_text(encoding="utf-8")
if "docs/developer-architecture.md" not in readme:
    errors.append(
        "README.md: developer architecture link is missing "
        "(docs/developer-architecture.md)"
    )

if errors:
    print("Documentation check failed:\n", file=sys.stderr)
    for error in errors:
        print(f"- {error}", file=sys.stderr)
    sys.exit(1)

print(
    f"Documentation check passed: {checked_files} files, "
    f"{checked_links} local links."
)
PY
