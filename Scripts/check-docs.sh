#!/bin/bash
#
# Mechanical documentation consistency checks.
#
# Verifies:
# - required documentation files exist (including Scripts/README.md);
# - relative Markdown links in README, AGENTS, docs, skills and Scripts/README.md
#   resolve to real paths;
# - every document listed in the AGENTS "Documentation map" exists;
# - README still links to the developer architecture document;
# - required Xcode target names exist in the project;
# - the private team ID from a local .devconfig.xcconfig (when configured) is
#   not present in repository files (the value itself is never printed).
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
import os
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
    ".agents/skills/beardie-ui-testing/SKILL.md",
    ".agents/skills/beardie-safari-extension-testing/SKILL.md",
    "Scripts/README.md",
]

for relative in required:
    if not (root / relative).is_file():
        errors.append(f"required file is missing: {relative}")

markdown_files = [
    root / "README.md",
    root / "AGENTS.md",
    *sorted((root / "docs").rglob("*.md")),
    *sorted((root / ".agents" / "skills").rglob("*.md")),
    root / "Scripts" / "README.md",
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

# Privacy check: the private team ID from the local, gitignored
# .devconfig.xcconfig must not appear in repository files. Never print the
# value itself. Skip the check when the file is absent or uses a template
# placeholder.
devconfig = root / ".devconfig.xcconfig"
if devconfig.is_file():
    team_id = None
    for line in devconfig.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("//"):
            continue
        match = re.match(r"^BSC_TEAM\s*=\s*(.*?)\s*$", stripped)
        if not match:
            continue
        value = match.group(1).split("//", 1)[0].strip()
        if len(value) >= 2 and value[0] == '"' and value[-1] == '"':
            value = value[1:-1]
        team_id = value
        break
    if team_id and team_id not in {"Apple Development Team"}:
        excluded_dirs = {
            ".git",
            ".tmp",
            ".worktrees",
            "build",
            "Pods",
            "DerivedData",
            "xcuserdata",
        }
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames[:] = [name for name in dirnames if name not in excluded_dirs]
            for filename in filenames:
                path = Path(dirpath) / filename
                try:
                    relative = path.relative_to(root)
                except ValueError:
                    continue
                if relative.as_posix() == ".devconfig.xcconfig":
                    continue
                try:
                    data = path.read_bytes()
                except OSError:
                    continue
                # Skip binary files (including local Xcode/OS metadata).
                if b"\x00" in data[:8192]:
                    continue
                try:
                    text = data.decode("utf-8")
                except UnicodeDecodeError:
                    continue
                if team_id in text:
                    errors.append(
                        "private team ID from .devconfig.xcconfig appears in: "
                        f"{relative.as_posix()}"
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
