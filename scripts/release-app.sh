#!/bin/bash
# Signs a Release build with Developer ID, notarizes and staples it, then zips it into .build/release.
#   release-app.sh <Ibudo.app>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?Usage: $0 <Ibudo.app>}"
IDENTITY="Developer ID Application"
NOTARY_PROFILE=ibudo-notary
PROFILE="$ROOT/signing/Ibudo.provisionprofile"
OUTPUT="$ROOT/.build/release"
APP="$OUTPUT/Ibudo.app"
SERVER="$APP/Contents/Helpers/IbudoServer.app"
HELPERS="$APP/Contents/Resources/remote-helpers"

[[ -f "$PROFILE" ]] || { echo "Missing the Developer ID provisioning profile: $PROFILE" >&2; exit 1; }
rm -rf "$OUTPUT"
mkdir -p "$OUTPUT"
ditto "$SOURCE" "$APP"

sign() { /usr/bin/codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"; }

# SSH hosts check the helper against the manifest, so the manifest must describe the signed file.
sign "$HELPERS/bin/ibudo-remote/darwin-arm64/ibudo-remote"
/usr/bin/python3 - "$HELPERS" <<'PY'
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
"$ROOT/scripts/verify-ibudo-remote-bundle.sh" "$HELPERS"
rm -rf "$SERVER/Contents/Resources/remote-helpers"
ditto "$HELPERS" "$SERVER/Contents/Resources/remote-helpers"

sign "$SERVER/Contents/Resources/host-tool-helper" "$SERVER/Contents/Frameworks/"*.dylib
sign --entitlements "$ROOT/TerminalServer/TerminalServer.entitlements" "$SERVER"

# Xcode embeds the profile and expands the entitlements when it signs; codesign does neither.
cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
APP_ID="$(/usr/bin/security cms -D -i "$PROFILE" | /usr/bin/plutil -extract 'Entitlements.com\.apple\.application-identifier' raw -o - -)"
[[ "$APP_ID" == *.com.ibudo.app ]] || { echo "The provisioning profile is for $APP_ID, not com.ibudo.app." >&2; exit 1; }
ENTITLEMENTS="$OUTPUT/Ibudo.entitlements"
cp "$ROOT/Ibudo/Ibudo.entitlements" "$ENTITLEMENTS"
/usr/bin/plutil -replace keychain-access-groups -json "[\"$APP_ID\"]" "$ENTITLEMENTS"
/usr/bin/plutil -insert 'com\.apple\.application-identifier' -string "$APP_ID" "$ENTITLEMENTS"
/usr/bin/plutil -insert 'com\.apple\.developer\.team-identifier' -string "${APP_ID%%.*}" "$ENTITLEMENTS"
sign --entitlements "$ENTITLEMENTS" "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"

# Apple can take hours. If the wait is interrupted, do not rerun this script: it would sign and submit
# a new build. Run `xcrun notarytool wait <id> --keychain-profile ibudo-notary`, then the lines below it.
UPLOAD="$OUTPUT/notarize.zip"
ditto -c -k --keepParent "$APP" "$UPLOAD"
xcrun notarytool submit "$UPLOAD" --keychain-profile "$NOTARY_PROFILE" --wait
rm "$UPLOAD"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
/usr/sbin/spctl -a -vv "$APP"
ditto -c -k --keepParent "$APP" "$OUTPUT/Ibudo.zip"
echo "$OUTPUT/Ibudo.zip"
