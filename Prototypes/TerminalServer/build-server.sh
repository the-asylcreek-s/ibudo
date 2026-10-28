#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD="$ROOT/.build/terminal-prototype"
REV=9f62873bf195e4d8a762d768a1405a5f2f7b1697
mkdir -p "$BUILD"
if [[ ! -d "$BUILD/ghostty/.git" ]]; then
  git clone --filter=blob:none --no-checkout https://github.com/ghostty-org/ghostty.git "$BUILD/ghostty"
fi
if [[ "$(git -C "$BUILD/ghostty" rev-parse HEAD)" != "$REV" ]]; then
  git -C "$BUILD/ghostty" fetch --depth=1 origin "$REV"
  git -C "$BUILD/ghostty" checkout --detach "$REV"
fi
if [[ ! -x "$BUILD/zig/zig" ]]; then
  mkdir -p "$BUILD/zig"
  ARCH="$(uname -m)"; [[ "$ARCH" != arm64 ]] || ARCH=aarch64
  curl -fsSL "https://ziglang.org/download/0.15.2/zig-${ARCH}-macos-0.15.2.tar.xz" | tar -xJ --strip-components=1 -C "$BUILD/zig"
fi
python3 "$ROOT/Prototypes/TerminalServer/server/prepare-sdk.py" "$BUILD"
python3 "$ROOT/Prototypes/TerminalServer/server/patch-formatter.py" "$BUILD/ghostty"
python3 "$ROOT/Prototypes/TerminalServer/server/patch-queries.py" "$BUILD/ghostty"
export PATH="$BUILD/tool-bin:$PATH"
(cd "$BUILD/ghostty" && "$BUILD/zig/zig" build -Demit-lib-vt -Demit-xcframework=false -Doptimize=ReleaseFast -p "$BUILD/vt")
cd "$ROOT/Prototypes/TerminalServer/server"
CGO_ENABLED=1 CGO_CFLAGS="-I$BUILD/vt/include" CGO_LDFLAGS="-L$BUILD/vt/lib -lghostty-vt -Wl,-rpath,$BUILD/vt/lib" go build -mod=mod -o "$BUILD/terminal-server" .
printf '%s\n' "$BUILD/terminal-server"
