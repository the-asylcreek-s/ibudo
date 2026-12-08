#!/bin/bash
# Builds the Go credential-owner test fixture incrementally and optionally copies it into a test bundle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build/terminal-server"
OUTPUT="$BUILD/credential-owner-fixture"
STAMP="$BUILD/credential-owner-fixture.fingerprint"
DEST="${1:-}"

fingerprint() {
  {
    cat "$ROOT/scripts/build-terminal-server.sh" "$BUILD/vt.fingerprint" 2>/dev/null || true
    (cd "$ROOT/RemoteHelpers/ibudo-remote" && find . -type f \( -name '*.go' ! -name '*_test.go' -o -name '*.sh' -o -name go.mod -o -name go.sum \) | LC_ALL=C sort | xargs shasum -a 256)
    cd "$ROOT/TerminalServer"
    find . \( -name testdata -o -name '.?*' \) -prune -o -type f \
      \( -name '*.go' -o -name go.mod -o -name go.sum \) -print | LC_ALL=C sort |
      xargs shasum -a 256
  } | shasum -a 256 | cut -d' ' -f1
}

mkdir -p "$BUILD"
TMP_OUTPUT="$OUTPUT.new.$$"
TMP_STAMP="$STAMP.new.$$"
TMP_DEST=""
TMP_DEST_STAMP=""
cleanup() {
  rm -f "$TMP_OUTPUT" "$TMP_STAMP" ${TMP_DEST:+"$TMP_DEST"} ${TMP_DEST_STAMP:+"$TMP_DEST_STAMP"}
}
trap cleanup EXIT HUP INT TERM

CURRENT="$(fingerprint)"
if [[ ! -x "$OUTPUT" || "$(cat "$STAMP" 2>/dev/null)" != "$CURRENT" ]]; then
  PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" \
    "$ROOT/scripts/build-terminal-server.sh" go test -c -o "$TMP_OUTPUT" ./internal/server
  chmod 0755 "$TMP_OUTPUT"
  mv -f "$TMP_OUTPUT" "$OUTPUT"
  printf '%s\n' "$CURRENT" > "$TMP_STAMP"
  mv -f "$TMP_STAMP" "$STAMP"
fi

if [[ -n "$DEST" ]]; then
  DEST_DIR="$(dirname "$DEST")"
  mkdir -p "$DEST_DIR"
  DYLIB_SRC="$BUILD/vt/lib/libghostty-vt.1.dylib"
  DYLIB_DST="$DEST_DIR/libghostty-vt.1.dylib"
  [[ -f "$DYLIB_SRC" ]] || { echo "Missing $DYLIB_SRC" >&2; exit 1; }
  if [[ ! -f "$DYLIB_DST" ]] || ! cmp -s "$DYLIB_SRC" "$DYLIB_DST"; then
    cp -f "$DYLIB_SRC" "$DYLIB_DST"
  fi
  if [[ ! -x "$DEST" || "$(cat "$DEST.fingerprint" 2>/dev/null)" != "$CURRENT" ]]; then
    TMP_DEST="$DEST.new.$$"
    TMP_DEST_STAMP="$DEST.fingerprint.new.$$"
    cp -f "$OUTPUT" "$TMP_DEST"
    chmod 0755 "$TMP_DEST"
    install_name_tool -rpath "$BUILD/vt/lib" "@executable_path" "$TMP_DEST"
    codesign --force --sign - "$TMP_DEST" >/dev/null
    mv -f "$TMP_DEST" "$DEST"
    printf '%s\n' "$CURRENT" > "$TMP_DEST_STAMP"
    mv -f "$TMP_DEST_STAMP" "$DEST.fingerprint"
  fi
fi
