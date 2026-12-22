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
# Named after the app (IbudoServer, IbudoDebugServer) so Activity Monitor tells them apart.
NAME="${EXECUTABLE_NAME}Server"
SERVER="$HELPERS/$NAME.app"
SERVER_BINARY=terminal-server
[[ "$NAME" != IbudoDebugServer ]] || SERVER_BINARY=terminal-server-debug
AGENTS="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Library/LaunchAgents"
LABEL="$PRODUCT_BUNDLE_IDENTIFIER.server-at-login"
AGENT="$AGENTS/$LABEL.plist"
PROGRAM="Contents/Helpers/$NAME.app/Contents/MacOS/$NAME"
NAMESPACE="${IBUDO_STORAGE_NAMESPACE:?The login agent needs the app storage namespace}"
if [[ "$NAMESPACE" != *[![:space:]]* || "$NAMESPACE" == */* || "$NAMESPACE" == "." || "$NAMESPACE" == ".." ]]; then
  echo "error: IBUDO_STORAGE_NAMESPACE must be a storage directory name." >&2
  exit 1
fi
mkdir -p "$AGENTS"
AGENT_DRAFT="$TARGET_TEMP_DIR/$LABEL.plist"
cat > "$AGENT_DRAFT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>BundleProgram</key>
  <string>$PROGRAM</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PROGRAM</string>
    <string>--ensure-at-login</string>
    <string>--storage-namespace</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
</dict>
</plist>
EOF
/usr/bin/plutil -insert ProgramArguments.3 -string "$NAMESPACE" "$AGENT_DRAFT"
if ! cmp -s "$AGENT_DRAFT" "$AGENT"; then
  cp "$AGENT_DRAFT" "$AGENT"
fi

IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[[ -n "$IDENTITY" ]] || IDENTITY=-
APP_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
ICON="$APP_RESOURCES/AppIcon.icns"
# macOS holds the server responsible for the programs in its terminals. Under the hardened runtime
# they are refused the microphone, camera and similar without a prompt unless it has these.
ENTITLEMENTS="$ROOT/TerminalServer/TerminalServer.entitlements"
# A server installed outside the app reads these from its own bundle. The app's resources
# phase has already copied them.
RESOURCE_FOLDERS=(remote-helpers shell-integration tool-integrations)
RESOURCE_PATHS=("${RESOURCE_FOLDERS[@]/#/$APP_RESOURCES/}" "$ROOT/TerminalServer/THIRD-PARTY-NOTICES.txt")
# Read by the signed server to decide whether its owner must run with the hardened runtime.
HARDENED=false
[[ "${ENABLE_HARDENED_RUNTIME:-}" != YES ]] || HARDENED=true
# Recopying replaces the file a running server was launched from, so that server then reads
# as outdated and must be restarted. Keep the helper while nothing it is made from changed.
STAMP="$TARGET_TEMP_DIR/embedded-terminal-server.stamp"
INPUTS="$IDENTITY $PRODUCT_BUNDLE_IDENTIFIER $NAME $HARDENED $(find -L "$SOURCE/IbudoTerminalServer.app/Contents/MacOS" "$SOURCE/IbudoTerminalServer.app/Contents/Info.plist" "$SOURCE/IbudoTerminalServer.app/Contents/Resources/host-tool-helper" "$SOURCE/vt/lib" "$ICON" "$ENTITLEMENTS" "${RESOURCE_PATHS[@]}" "$0" -type f -print0 | sort -z | xargs -0 shasum | shasum)"
if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$INPUTS" ]] && /usr/bin/codesign --verify --strict "$SERVER" 2>/dev/null; then
  exit 0
fi
rm -f "$STAMP"
rm -rf "$HELPERS"
mkdir -p "$SERVER/Contents/MacOS" "$SERVER/Contents/Frameworks" "$SERVER/Contents/Resources"
cp "$SOURCE/IbudoTerminalServer.app/Contents/MacOS/$SERVER_BINARY" "$SERVER/Contents/MacOS/$NAME"
cp "$SOURCE/IbudoTerminalServer.app/Contents/Info.plist" "$SERVER/Contents/Info.plist"
cp -L "$SOURCE/vt/lib/"*.dylib "$SERVER/Contents/Frameworks/"
cp "$ICON" "$SOURCE/IbudoTerminalServer.app/Contents/Resources/host-tool-helper" "$SERVER/Contents/Resources/"
cp -R "${RESOURCE_PATHS[@]}" "$SERVER/Contents/Resources/"
PLIST="$SERVER/Contents/Info.plist"
/usr/bin/plutil -replace IbudoOwnerRequiresHardenedRuntime -bool "$HARDENED" "$PLIST"
/usr/bin/plutil -replace CFBundleIdentifier -string "$PRODUCT_BUNDLE_IDENTIFIER.terminal-server" "$PLIST"
/usr/bin/plutil -replace CFBundleExecutable -string "$NAME" "$PLIST"
/usr/bin/plutil -replace CFBundleName -string "$NAME" "$PLIST"
/usr/bin/plutil -replace CFBundleIconFile -string AppIcon "$PLIST"
/usr/bin/install_name_tool -delete_rpath "$SOURCE/vt/lib" \
  -add_rpath '@executable_path/../Frameworks' "$SERVER/Contents/MacOS/$NAME"
# Library validation rejects ad-hoc dylibs (no Team ID), so ad-hoc test builds skip the runtime.
SIGN=(--force --sign "$IDENTITY")
[[ "$IDENTITY" == "-" ]] || SIGN+=(--options runtime)
for library in "$SERVER/Contents/Frameworks/"*.dylib; do
  /usr/bin/codesign "${SIGN[@]}" "$library"
done
/usr/bin/codesign "${SIGN[@]}" --entitlements "$ENTITLEMENTS" "$SERVER"
printf '%s\n' "$INPUTS" > "$STAMP"
