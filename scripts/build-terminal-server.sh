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
REV=9f62873bf195e4d8a762d768a1405a5f2f7b1697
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
  { vt_fingerprint
    cd "$SERVER"
    find . -maxdepth 1 \( -name '*.go' ! -name '*_test.go' -o -name go.mod -o -name go.sum -o -name Info.plist \) | LC_ALL=C sort |
      while read -r file; do printf '%s\n' "$file"; cat "$file"; done
  } | shasum -a 256 | cut -d' ' -f1
}

if [[ "$MODE" == --check ]]; then
  # Both stamps: a failed Go build can leave an older server beside a newer libghostty-vt.
  if [[ ! -x "$BINARY" || "$(cat "$BUILD/terminal-server.fingerprint" 2>/dev/null)" != "$(server_fingerprint)" ||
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
  ZIG="$("$ROOT/scripts/zig-toolchain.sh")"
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
  python3 "$ROOT/scripts/zig-sdk-shim.py" "$BUILD"
  export ZIG_GLOBAL_CACHE_DIR="$BUILD/zig-global"
  # Zig's TLS client intermittently fails against deps.files.ghostty.org. Fetched
  # packages stay cached, so each attempt resumes where the previous one stopped.
  for attempt in 1 2 3 4 5; do
    (cd "$SOURCE" && "$ZIG" build --fetch=all) && break
    [[ $attempt -lt 5 ]] || exit 1
    sleep 2
  done
  rm -rf "$BUILD/vt" "$BUILD/vt.fingerprint"
  (cd "$SOURCE" && PATH="$BUILD/tool-bin:$PATH" \
    "$ZIG" build -Demit-lib-vt -Demit-xcframework=false -Doptimize=ReleaseFast -p "$BUILD/vt")
  printf '%s\n' "$VT_FINGERPRINT" > "$BUILD/vt.fingerprint"
fi

toolchain="$(awk '$1 == "toolchain" { print $2 }' "$SERVER/go.mod")"
[[ -n "$toolchain" ]]
SERVER_FINGERPRINT="$(server_fingerprint)"
# The fingerprint is the server's build identity: the app offers a restart when a running server reports another.
(cd "$SERVER" && go_env GOTOOLCHAIN="$toolchain" go build -trimpath -buildvcs=false \
  -ldflags "-X main.buildID=$SERVER_FINGERPRINT" -o "$BUILD/terminal-server.new" .)
mkdir -p "$APP/Contents/MacOS"
cp "$SERVER/Info.plist" "$APP/Contents/Info.plist"
mv "$BUILD/terminal-server.new" "$BINARY"
printf '%s\n' "$SERVER_FINGERPRINT" > "$BUILD/terminal-server.fingerprint"
printf '%s\n' "$BINARY"
