#!/bin/bash
# Prints the path of the pinned Zig compiler, downloading and verifying it on first use.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:-0.17.1}"
# From https://ziglang.org/download/index.json. Ghostty 4344d66f requires at least 0.17.0; 0.17.1 is pinned.
case "$VERSION" in
  0.15.2) SHA256=3cc2bab367e185cdfb27501c4b30b1b0653c28d9f73df8dc91488e66ece5fa6b ;;
  0.17.0) SHA256=b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a ;;
  0.17.1) SHA256=75f1bc7a1e9852f17ec9a0c1895f767c4ec56d46bc8a834920eece1d0359dd8d ;;
  *) echo "Unsupported Zig version: $VERSION" >&2; exit 1 ;;
esac
DEST="$ROOT/.build/zig/$VERSION"
[[ "$(uname -m)" == arm64 ]] || { echo "Only arm64 macOS is supported." >&2; exit 1; }
if [[ ! -x "$DEST/zig" ]]; then
  mkdir -p "$ROOT/.build/zig"
  download="$(mktemp -d "$ROOT/.build/zig/download.XXXXXX")"
  trap 'rm -rf "$download"' EXIT
  curl -fsSL --connect-timeout 15 --speed-limit 1024 --speed-time 60 -o "$download/zig.tar.xz" \
    "https://ziglang.org/download/$VERSION/zig-aarch64-macos-$VERSION.tar.xz"
  echo "$SHA256  $download/zig.tar.xz" | shasum -a 256 -c --status ||
    { echo "Zig $VERSION checksum mismatch." >&2; exit 1; }
  mkdir "$download/zig"
  tar -xJf "$download/zig.tar.xz" --strip-components=1 -C "$download/zig"
  rm -rf "$DEST"
  mv "$download/zig" "$DEST"
fi
[[ "$("$DEST/zig" version)" == "$VERSION" ]]
printf '%s\n' "$DEST/zig"
