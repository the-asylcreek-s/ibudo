#!/bin/bash
# Builds the headless libghostty-vt and the terminal server into .build/terminal-server.
# The server is an application bundle: it is started through LaunchServices.
#   build-terminal-server.sh            build (incremental)
#   build-terminal-server.sh --check    fail unless the build matches the current sources
#   build-terminal-server.sh go <args>  run go in TerminalServer with the libghostty-vt cgo flags
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SERVER="$ROOT/TerminalServer"
BUILD="$ROOT/.build/terminal-server"
SOURCE="$BUILD/ghostty"
APP="$BUILD/IbudoTerminalServer.app"
BINARY="$APP/Contents/MacOS/terminal-server"
DEBUG_BINARY="$APP/Contents/MacOS/terminal-server-debug"
HOST_HELPER="$APP/Contents/Resources/host-tool-helper"
REV=573c4a21e02311ae87844af26b6a7a179f82858e # libghostty-vt 1.0.2
MODE="${1:-build}"
case "$MODE" in build|--check) [[ $# -le 1 ]] ;; go) ;; *) echo "Usage: $0 [--check | go <args>]" >&2; exit 2 ;; esac

go_env() {
  env CGO_ENABLED=1 CGO_CFLAGS="-I$BUILD/vt/include" \
    CGO_LDFLAGS="-L$BUILD/vt/lib -lghostty-vt -Wl,-rpath,$BUILD/vt/lib" "$@"
}
if [[ "$MODE" == go ]]; then
  shift
  cd "$SERVER"
  go_env go "$@"
  exit
fi

vt_fingerprint() {
  { printf '%s\n' "$REV"
    cat "$ROOT/scripts/build-terminal-server.sh" "$ROOT/scripts/zig-toolchain.sh" "$ROOT/scripts/zig-sdk-shim.py" "$SERVER"/Patches/ghostty-vt/*.patch
  } | shasum -a 256 | cut -d' ' -f1
}
server_fingerprint() {
  # Relative paths: the same sources built from another checkout are the same build.
  { (cd "$ROOT/RemoteHelpers/ibudo-remote" && find . -type f \( -name '*.go' ! -name '*_test.go' -o -name '*.sh' -o -name go.mod -o -name go.sum \) | LC_ALL=C sort | xargs shasum -a 256)
    vt_fingerprint
    cd "$SERVER"
    # Every package in the module. testdata and dot-directories are not built; '.?*' leaves '.' itself.
    find . \( -name testdata -o -name '.?*' \) -prune -o -type f \
      \( -name '*.go' ! -name '*_test.go' -o -name go.mod -o -name go.sum -o -name Info.plist \) -print | LC_ALL=C sort |
      while read -r file; do printf '%s\n' "$file"; cat "$file"; done
  } | shasum -a 256 | cut -d' ' -f1
}

if [[ "$MODE" == --check ]]; then
  # Both stamps: a failed Go build can leave an older server beside a newer libghostty-vt.
  if [[ ! -x "$BINARY" || ! -x "$DEBUG_BINARY" || ! -x "$HOST_HELPER" || "$(cat "$BUILD/terminal-server.fingerprint" 2>/dev/null)" != "$(server_fingerprint)" ||
        ! -f "$BUILD/vt/lib/libghostty-vt.dylib" || "$(cat "$BUILD/vt.fingerprint" 2>/dev/null)" != "$(vt_fingerprint)" ]]; then
    echo "The terminal server build is missing or stale. Run just terminal-server-build." >&2
    exit 1
  fi
  echo "Terminal server build matches source."
  exit
fi

mkdir -p "$BUILD"
VT_FINGERPRINT="$(vt_fingerprint)"
if [[ ! -f "$BUILD/vt/lib/libghostty-vt.dylib" || "$(cat "$BUILD/vt.fingerprint" 2>/dev/null)" != "$VT_FINGERPRINT" ]]; then
  ZIG="$("$ROOT/scripts/zig-toolchain.sh" 0.17.1)"
  # The pinned commit hash verifies the fetched tree; patches always start from it.
  if [[ ! -d "$SOURCE/.git" ]]; then
    git init -q "$SOURCE"
    git -C "$SOURCE" remote add origin https://github.com/ghostty-org/ghostty.git
  fi
  if ! git -C "$SOURCE" cat-file -e "$REV^{commit}" 2>/dev/null; then
    git -C "$SOURCE" fetch -q --depth=1 origin "$REV"
  fi
  git -C "$SOURCE" checkout -q --detach --force "$REV"
  git -C "$SOURCE" clean -fdq
  [[ "$(git -C "$SOURCE" rev-parse HEAD)" == "$REV" ]]
  for patch in "$SERVER"/Patches/ghostty-vt/*.patch; do
    git -C "$SOURCE" apply "$patch"
  done
  # Keep package downloads apart from the compiler cache (required by Zig 0.17).
  # Fetch only the headless library's dependencies, using upstream's verified list.
  for attempt in 1 2 3 4 5; do
    (cd "$SOURCE" && PATH="$(dirname "$ZIG"):$PATH" TMPDIR="$BUILD" \
      ZIG_GLOBAL_CACHE_DIR="$BUILD/vt-packages" \
      ./nix/build-support/fetch-zig-cache.sh deps/libghostty-vt.txt) && break
    [[ $attempt -lt 5 ]] || exit 1
    sleep 2
  done
  rm -rf "$BUILD/vt" "$BUILD/vt.fingerprint"
  (cd "$SOURCE" && ZIG_GLOBAL_CACHE_DIR="$BUILD/zig-0.17-global" \
    "$ZIG" build --system "$BUILD/vt-packages/p" \
    -Demit-lib-vt -Demit-xcframework=false -Doptimize=ReleaseFast -p "$BUILD/vt")
  printf '%s\n' "$VT_FINGERPRINT" > "$BUILD/vt.fingerprint"
fi

toolchain="$(awk '$1 == "toolchain" { print $2 }' "$SERVER/go.mod")"
[[ -n "$toolchain" ]]
SERVER_FINGERPRINT="$(server_fingerprint)"
if [[ -x "$BINARY" && -x "$DEBUG_BINARY" && -x "$HOST_HELPER" && -f "$APP/Contents/Info.plist" &&
      "$(cat "$BUILD/terminal-server.fingerprint" 2>/dev/null)" == "$SERVER_FINGERPRINT" ]]; then
  mkdir -p "$APP/Contents/Resources"
  rsync -a --delete "$ROOT/Ibudo/tool-integrations/" "$APP/Contents/Resources/tool-integrations/"
  printf '%s\n' "$BINARY"
  exit 0
fi
# The fingerprint is the server's build identity: the app offers a restart when a running server reports another.
(cd "$SERVER" && go_env GOTOOLCHAIN="$toolchain" go build -trimpath -buildvcs=false \
  -ldflags "-X ibudo-terminal-server/internal/server.buildID=$SERVER_FINGERPRINT" -o "$BUILD/terminal-server.new" ./cmd/terminal-server)
(cd "$SERVER" && go_env GOTOOLCHAIN="$toolchain" go build -trimpath -buildvcs=false -tags ibudo_debug \
  -ldflags "-X ibudo-terminal-server/internal/server.buildID=$SERVER_FINGERPRINT" -o "$BUILD/terminal-server-debug.new" ./cmd/terminal-server)
mkdir -p "$APP/Contents/MacOS"
cp "$SERVER/Info.plist" "$APP/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleShortVersionString -string "$("$BUILD/terminal-server.new" --version)" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
rsync -a --delete "$ROOT/Ibudo/tool-integrations/" "$APP/Contents/Resources/tool-integrations/"
# Build the native tool client from the same Go sources as the server ingress.
(cd "$ROOT/RemoteHelpers/ibudo-remote" && CGO_ENABLED=0 GOTOOLCHAIN="$toolchain" \
  go build -trimpath -buildvcs=false -ldflags=-buildid= -o "$BUILD/host-tool-helper.new" ./cmd/ibudo-remote)
chmod 0755 "$BUILD/host-tool-helper.new"
mv "$BUILD/host-tool-helper.new" "$HOST_HELPER"
mv "$BUILD/terminal-server.new" "$BINARY"
mv "$BUILD/terminal-server-debug.new" "$DEBUG_BINARY"
printf '%s\n' "$SERVER_FINGERPRINT" > "$BUILD/terminal-server.fingerprint"
printf '%s\n' "$BINARY"
