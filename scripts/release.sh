#!/bin/bash
# Signs a Release build with Developer ID, notarizes and staples it, then zips it into .build/release.
#   release.sh server <Ibudo.app>   the server inside the build, as its own bundle
#   release.sh app <Ibudo.app>      the app, around the signed server already in .build/release
# A running server restarts when its signature changes, and every signing changes it. So an app release
# embeds the published IbudoServer.app of its server version instead of signing that server again.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
USAGE="Usage: $0 server|app <Ibudo.app>"
MODE="${1:?$USAGE}"
SOURCE="${2:?$USAGE}"
IDENTITY="Developer ID Application"
PROFILE="$ROOT/signing/Ibudo.provisionprofile"
OUTPUT="$ROOT/.build/release"
APP="$OUTPUT/Ibudo.app"
SERVER="$OUTPUT/IbudoServer.app"
NOTARY=(--keychain-profile ibudo-notary)
# GitHub has no stored profile, only the key.
[[ -z "${NOTARY_KEY_FILE:-}" ]] || NOTARY=(--key "$NOTARY_KEY_FILE" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")

sign() { /usr/bin/codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"; }

# Apple can take hours. After a timeout, do not rerun this script: it would sign and submit a new
# build. Run `xcrun notarytool wait <id>` with the same credentials, then the lines below it.
notarize() {
  local bundle="$1" zip="${1%.app}.zip"
  /usr/bin/codesign --verify --deep --strict "$bundle"
  ditto -c -k --keepParent "$bundle" "$zip"
  xcrun notarytool submit "$zip" "${NOTARY[@]}" --wait --timeout 30m
  rm "$zip"
  xcrun stapler staple "$bundle"
  xcrun stapler validate "$bundle"
  /usr/sbin/spctl -a -vv "$bundle"
  ditto -c -k --keepParent "$bundle" "$zip"
  echo "$zip"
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
}

release_app() {
  local built="$SOURCE/Contents/Helpers/IbudoServer.app" helpers="$APP/Contents/Resources/remote-helpers"
  [[ -f "$PROFILE" ]] || { echo "Missing the Developer ID provisioning profile: $PROFILE" >&2; exit 1; }
  [[ -d "$SERVER" ]] || { echo "Missing the signed server: $SERVER" >&2; exit 1; }
  version() { /usr/bin/plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist"; }
  [[ "$(version "$SERVER")" == "$(version "$built")" ]] || { echo "The signed server is $(version "$SERVER"), but this build needs $(version "$built")." >&2; exit 1; }
  rm -rf "$APP" "$OUTPUT/Ibudo.zip"
  ditto "$SOURCE" "$APP"
  rm -rf "$APP/Contents/Helpers/IbudoServer.app" "$helpers"
  ditto "$SERVER" "$APP/Contents/Helpers/IbudoServer.app"
  ditto "$SERVER/Contents/Resources/remote-helpers" "$helpers"
  "$ROOT/scripts/verify-ibudo-remote-bundle.sh" "$helpers"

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
  notarize "$APP"
  # Turns the addresses in this build's crash reports into source lines.
  ditto -c -k --keepParent "$SOURCE.dSYM" "$OUTPUT/Ibudo.app.dSYM.zip"
}

case "$MODE" in
  server) release_server ;;
  app) release_app ;;
  *) echo "$USAGE" >&2; exit 2 ;;
esac
