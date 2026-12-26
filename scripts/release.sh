#!/bin/bash
# Signs a Release build with Developer ID, notarizes and staples it, then packages it in .build/release.
#   release.sh server <Ibudo.app>   the server inside the build, as IbudoServer.zip
#   release.sh app <Ibudo.app>      the app, around the signed server already in .build/release, as Ibudo.dmg
#   release.sh feed <Ibudo.app>     appcast.xml, which offers that Ibudo.dmg to installed apps, and release-notes.md
# A running server restarts when its signature changes, and every signing changes it. So an app release
# embeds the published IbudoServer.app of its server version instead of signing that server again.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
USAGE="Usage: $0 server|app|feed <Ibudo.app>"
MODE="${1:?$USAGE}"
SOURCE="${2:?$USAGE}"
IDENTITY="Developer ID Application"
PROFILE="$ROOT/signing/Ibudo.provisionprofile"
OUTPUT="$ROOT/.build/release"
APP="$OUTPUT/Ibudo.app"
SERVER="$OUTPUT/IbudoServer.app"
DMG="$OUTPUT/Ibudo.dmg"
NOTARY=(--keychain-profile ibudo-notary)
# GitHub has no stored profile, only the key.
[[ -z "${NOTARY_KEY_FILE:-}" ]] || NOTARY=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")

version() { /usr/bin/plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist"; }

sign() { /usr/bin/codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"; }

# Apple can take hours. After a timeout, do not rerun this script: it would sign and submit a new
# build. Run `xcrun notarytool wait <id>` with the same credentials, then the rest of this function and
# the steps after the call that timed out.
notarize() {
  local item="$1" upload="$1"
  shift
  /usr/bin/codesign --verify --deep --strict "$item"
  # Apple takes disk images as they are, but bundles only in an archive.
  if [[ -d "$item" ]]; then
    upload="$OUTPUT/notarize.zip"
    ditto -c -k --keepParent "$item" "$upload"
  fi
  xcrun notarytool submit "$upload" "${NOTARY[@]}" --wait --timeout 30m
  rm -f "$OUTPUT/notarize.zip"
  xcrun stapler staple "$item"
  xcrun stapler validate "$item"
  /usr/sbin/spctl -a -vv "$@" "$item"
}

release_server() {
  local helpers="$SERVER/Contents/Resources/remote-helpers"
  rm -rf "$OUTPUT"
  mkdir -p "$OUTPUT"
  ditto "$SOURCE/Contents/Helpers/IbudoServer.app" "$SERVER"

  # SSH hosts check the helper against the manifest, so the manifest must describe the signed file.
  sign "$helpers/bin/ibudo-remote/darwin-arm64/ibudo-remote"
  /usr/bin/python3 - "$helpers" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
path = root / "helper-manifest.json"
manifest = json.loads(path.read_text())
for artifact in manifest["artifacts"]:
    data = (root / artifact["path"]).read_bytes()
    artifact["size"] = len(data)
    artifact["sha256"] = hashlib.sha256(data).hexdigest()
build_id = hashlib.sha256("".join(f"{a['sha256']}\n" for a in manifest["artifacts"]).encode()).hexdigest()[:12]
manifest["appVersion"] = f"{manifest['appVersion'].rsplit('-', 1)[0]}-{build_id}"
path.write_text(json.dumps(manifest, separators=(",", ":")) + "\n")
PY
  "$ROOT/scripts/verify-ibudo-remote-bundle.sh" "$helpers"

  sign "$SERVER/Contents/Resources/host-tool-helper" "$SERVER/Contents/Frameworks/"*.dylib
  sign --entitlements "$ROOT/TerminalServer/TerminalServer.entitlements" "$SERVER"
  notarize "$SERVER"
  ditto -c -k --keepParent "$SERVER" "$OUTPUT/IbudoServer.zip"
}

package_app() {
  local folder="$OUTPUT/dmg"
  rm -rf "$folder"
  mkdir "$folder"
  ditto "$APP" "$folder/Ibudo.app"
  ln -s /Applications "$folder/Applications"
  # The Finder window, made by design/build-dmg-window.sh. It finds the background by this path and volume name.
  mkdir "$folder/.background"
  cp "$ROOT/scripts/dmg-window.png" "$folder/.background/window.png"
  cp "$ROOT/scripts/dmg-window.DS_Store" "$folder/.DS_Store"
  # The format Sparkle recommends for quick updates.
  hdiutil create -volname "ibùdó" -srcfolder "$folder" -fs APFS -format ULFO "$DMG"
  rm -rf "$folder"
  /usr/bin/codesign --timestamp --sign "$IDENTITY" "$DMG"
  notarize "$DMG" -t open --context context:primary-signature
}

release_app() {
  local built="$SOURCE/Contents/Helpers/IbudoServer.app" helpers="$APP/Contents/Resources/remote-helpers"
  [[ -f "$PROFILE" ]] || { echo "Missing the Developer ID provisioning profile: $PROFILE" >&2; exit 1; }
  [[ -d "$SERVER" ]] || { echo "Missing the signed server: $SERVER" >&2; exit 1; }
  [[ "$(version "$SERVER")" == "$(version "$built")" ]] || { echo "The signed server is $(version "$SERVER"), but this build needs $(version "$built")." >&2; exit 1; }
  rm -rf "$APP" "$DMG"
  ditto "$SOURCE" "$APP"
  rm -rf "$APP/Contents/Helpers/IbudoServer.app" "$helpers"
  ditto "$SERVER" "$APP/Contents/Helpers/IbudoServer.app"
  ditto "$SERVER/Contents/Resources/remote-helpers" "$helpers"
  "$ROOT/scripts/verify-ibudo-remote-bundle.sh" "$helpers"

  # Sparkle's XPC services are only for sandboxed apps.
  local sparkle="$APP/Contents/Frameworks/Sparkle.framework"
  rm -rf "$sparkle/XPCServices" "$sparkle/Versions/B/XPCServices"
  sign "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app"
  sign "$sparkle"

  # Xcode embeds the profile and expands the entitlements when it signs; codesign does neither.
  cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
  local app_id entitlements="$OUTPUT/Ibudo.entitlements"
  app_id="$(/usr/bin/security cms -D -i "$PROFILE" | /usr/bin/plutil -extract 'Entitlements.com\.apple\.application-identifier' raw -o - -)"
  [[ "$app_id" == *.com.ibudo.app ]] || { echo "The provisioning profile is for $app_id, not com.ibudo.app." >&2; exit 1; }
  cp "$ROOT/Ibudo/Ibudo.entitlements" "$entitlements"
  /usr/bin/plutil -replace keychain-access-groups -json "[\"$app_id\"]" "$entitlements"
  /usr/bin/plutil -insert 'com\.apple\.application-identifier' -string "$app_id" "$entitlements"
  /usr/bin/plutil -insert 'com\.apple\.developer\.team-identifier' -string "${app_id%%.*}" "$entitlements"
  sign --entitlements "$entitlements" "$APP"
  # The app needs its own ticket: the one on the disk image does not go along when the app is copied out.
  notarize "$APP"
  package_app
  # Turns the addresses in this build's crash reports into source lines.
  ditto -c -k --keepParent "$SOURCE.dSYM" "$OUTPUT/Ibudo.app.dSYM.zip"
}

# Installed apps read this file to find a new release. It must be on the newest app release: they ask for
# releases/latest/download/appcast.xml.
release_feed() {
  local folder="$OUTPUT/feed" tools="${SOURCE%/Build/Products/*}/SourcePackages/artifacts/sparkle/Sparkle/bin"
  # GitHub has the key as a secret. Locally it is in the login keychain.
  local key=(--account com.ibudo.app)
  local changelog="https://github.com/the-asylcreek-s/ibudo/blob/main/CHANGELOG.md" server_note
  [[ -z "${UPDATE_KEY:-}" ]] || key=(--ed-key-file -)
  # generate_appcast reads it from stdin. No other command here should inherit it.
  export -n UPDATE_KEY
  rm -rf "$folder"
  mkdir "$folder"
  cp "$DMG" "$folder/Ibudo.dmg"
  server_note="Includes server $(version "$SERVER"). If yours is older, ibùdó then offers to restart it, which ends the shells in open terminals."
  # The release page shows this version, the update window every version since the installed one.
  "$ROOT/scripts/release-notes.sh" "$(version "$APP")" > "$OUTPUT/release-notes.md"
  printf '\n%s\n\nSkipped a version? See the [changelog](%s).\n' "$server_note" "$changelog" >> "$OUTPUT/release-notes.md"
  /usr/bin/python3 "$ROOT/scripts/update-notes.py" > "$folder/Ibudo.html"
  printf '<p>%s</p>\n<p><a href="%s">Full changelog</a></p>\n' "$server_note" "$changelog" >> "$folder/Ibudo.html"
  "$tools/generate_appcast" "${key[@]}" --embed-release-notes --full-release-notes-url "$changelog" --maximum-deltas 0 \
    --download-url-prefix "https://github.com/the-asylcreek-s/ibudo/releases/download/v$(version "$APP")/" \
    "$folder" <<< "${UPDATE_KEY:-}" 2>&1 | tee "$folder/log"
  # A key that does not match the app is only a warning, but no installed app would accept the update.
  ! grep -q SUPublicEDKey "$folder/log" || { echo "The update key does not match SUPublicEDKey in the app." >&2; exit 1; }
  mv "$folder/appcast.xml" "$OUTPUT/appcast.xml"
  rm -rf "$folder"
}

case "$MODE" in
  server) release_server ;;
  app) release_app ;;
  feed) release_feed ;;
  *) echo "$USAGE" >&2; exit 2 ;;
esac
