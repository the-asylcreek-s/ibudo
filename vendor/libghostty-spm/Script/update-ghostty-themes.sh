#!/bin/bash
# Refreshes Sources/GhosttyTerminal/Resources/Ghostty/themes from the iterm2_themes
# package that the pinned Ghostty (REV in scripts/build-ghosttykit.sh) fetches.
# Reads the URL and hash from that revision's build.zig.zon, verifies the download
# against the hash, and replaces the themes directory. Safe to re-run.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
THEMES="$ROOT/vendor/libghostty-spm/Sources/GhosttyTerminal/Resources/Ghostty/themes"
REV="$(sed -n 's/^REV=//p' "$ROOT/scripts/build-ghosttykit.sh")"
[[ -n "$REV" ]] || { echo "Could not read REV from scripts/build-ghosttykit.sh" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

curl -fsSL "https://raw.githubusercontent.com/ghostty-org/ghostty/$REV/build.zig.zon" -o "$WORK/build.zig.zon"
field() { awk -v key="$1" '/\.iterm2_themes = /{in_dep=1} in_dep && $1 == key {gsub(/[",]/, "", $3); print $3; exit}' "$WORK/build.zig.zon"; }
URL="$(field .url)"
HASH="$(field .hash)"
[[ -n "$URL" && -n "$HASH" ]] || { echo "Could not read iterm2_themes from build.zig.zon at $REV" >&2; exit 1; }

curl -fsSL --connect-timeout 15 "$URL" -o "$WORK/themes.tgz"
mkdir "$WORK/extracted"
tar -xzf "$WORK/themes.tgz" -C "$WORK/extracted"
# Zig's package hash covers the extracted tree, so a match proves the content is what Ghostty ships.
ZIG="${ZIG:-$("$ROOT/scripts/zig-toolchain.sh")}"
ACTUAL="$(ZIG_GLOBAL_CACHE_DIR="$WORK/zig-cache" "$ZIG" fetch "$WORK"/extracted/*/)"
[[ "$ACTUAL" == "$HASH" ]] || { echo "Themes hash mismatch: expected $HASH, got $ACTUAL" >&2; exit 1; }

mkdir -p "$THEMES"
# Ghostty's own install step skips *.md files.
rsync -a --delete --exclude='*.md' "$WORK"/extracted/*/ "$THEMES/"
echo "Ghostty themes at $HASH: $(find "$THEMES" -type f | wc -l | tr -d ' ') files"
