#!/bin/bash
# App post-build: require the patched GhosttyKit, then embed the terminal server.
set -euo pipefail
ROOT="${SRCROOT:?}"
SOURCE="$ROOT/.build/terminal-server"
"$ROOT/scripts/build-ghosttykit.sh" --check
"$ROOT/scripts/build-terminal-server.sh" --check
# Without the local framework, SwiftPM silently links the unpatched upstream GhosttyKit.
# Only the patched build exports this symbol, and the app calls it.
EXECUTABLE="$TARGET_BUILD_DIR/$EXECUTABLE_PATH"
[[ ! -f "$EXECUTABLE.debug.dylib" ]] || EXECUTABLE="$EXECUTABLE.debug.dylib"
GHOSTTY_BINARIES=("$EXECUTABLE")
# Test builds link GhosttyTerminal as a dynamic package framework instead of into the app.
# Check only the framework the app links; a stale one from an earlier build must not count.
FRAMEWORK=$(/usr/bin/otool -L "$EXECUTABLE" | awk '$1 ~ /^@rpath\/GhosttyTerminal_.*_PackageProduct\.framework\// { print $1 }')
[[ -z "$FRAMEWORK" ]] || GHOSTTY_BINARIES+=("$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Frameworks/${FRAMEWORK#@rpath/}")
# grep must read all of nm's output; an early exit fails the pipeline with SIGPIPE.
if ! /usr/bin/nm "${GHOSTTY_BINARIES[@]}" | grep ' T _ghostty_config_host_configuration$' >/dev/null; then
  echo "error: $EXECUTABLE_NAME links the unpatched GhosttyKit. Run just ghosttykit-build, then rebuild (reset package caches if this persists)." >&2
  exit 1
fi
HELPERS="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
SERVER="$HELPERS/IbudoTerminalServer.app"
rm -rf "$SERVER"
mkdir -p "$HELPERS"
cp -R "$SOURCE/IbudoTerminalServer.app" "$SERVER"
mkdir "$SERVER/Contents/Frameworks"
cp -L "$SOURCE/vt/lib/"*.dylib "$SERVER/Contents/Frameworks/"
/usr/bin/plutil -replace CFBundleIdentifier -string "$PRODUCT_BUNDLE_IDENTIFIER.terminal-server" "$SERVER/Contents/Info.plist"
/usr/bin/install_name_tool -delete_rpath "$SOURCE/vt/lib" \
  -add_rpath '@executable_path/../Frameworks' "$SERVER/Contents/MacOS/terminal-server"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[[ -n "$IDENTITY" ]] || IDENTITY=-
# Library validation rejects ad-hoc dylibs (no Team ID), so ad-hoc test builds skip the runtime.
SIGN=(--force --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || SIGN+=(--options runtime)
for library in "$SERVER/Contents/Frameworks/"*.dylib; do
  /usr/bin/codesign "${SIGN[@]}" "$library"
done
/usr/bin/codesign "${SIGN[@]}" "$SERVER"
