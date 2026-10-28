#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MODE="${1:-run}"
STATE="$HOME/Library/Application Support/IbudoServerLab"
BUILD="$ROOT/.build/terminal-server-app"
APP="$BUILD/IbudoServerLab.app"
BACKEND="$APP/Contents/Helpers/terminal-server"
case "$MODE" in run|--no-build|--build-only|--stop) ;; *) echo 'Usage: just terminal-server-app [--no-build|--build-only|--stop]' >&2; exit 2;; esac
mkdir -p "$STATE" "$STATE/server" "$STATE/config" "$STATE/cache" "$STATE/tmp" "$BUILD"
chmod 700 "$STATE" "$STATE/server"
if [[ "$MODE" == --stop ]]; then
  /usr/bin/pkill -x IbudoServerLab 2>/dev/null || true
  python3 "$ROOT/Prototypes/TerminalServer/service.py" stop "$STATE/server" "$BACKEND"
  exit
fi
if [[ "$MODE" != --no-build ]]; then
  "$ROOT/Prototypes/TerminalServer/build-native.sh" > "$BUILD/native-build.log" 2>&1 || {
    tail -60 "$BUILD/native-build.log" >&2; exit 1;
  }
  "$ROOT/Prototypes/TerminalServer/build-server.sh" > "$BUILD/server-build.log" 2>&1 || {
    tail -60 "$BUILD/server-build.log" >&2; exit 1;
  }
  cd "$ROOT"
  just generate > "$BUILD/generate.log" 2>&1
  DERIVED_DATA="$(python3 - "$ROOT/justfile" <<'PY'
import pathlib,re,sys
value=re.search(r'^derived_data := "([^"]+)"',pathlib.Path(sys.argv[1]).read_text(),re.M).group(1)
print(pathlib.Path(value).expanduser())
PY
)"
  xcodebuild build -project Ibudo.xcodeproj -scheme IbudoServerLab \
    -configuration Debug -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED_DATA" \
    -allowProvisioningUpdates ONLY_ACTIVE_ARCH=YES > "$BUILD/xcode-build.log" 2>&1 || {
      tail -70 "$BUILD/xcode-build.log" >&2; exit 1;
    }
  /usr/bin/ditto "$DERIVED_DATA/Build/Products/Debug/IbudoServerLab.app" "$APP"
fi
if [[ "$MODE" == --build-only ]]; then printf '%s\n' "$APP"; exit; fi
# Only ordinary settings are seeded. Database, credentials and layout start empty.
python3 - "$HOME/.config/ibudo" "$STATE/config" <<'PY'
from pathlib import Path
import sys
source, destination = map(Path, sys.argv[1:])
for name in ('config.toml', 'keymap.jsonc'):
    target = destination / name
    if target.is_symlink():
        raise SystemExit(f'Refusing linked lab settings: {target}')
    if not target.exists() and (source / name).is_file():
        with target.open('xb') as output:
            output.write((source / name).read_bytes())
PY

# Reuse an open viewer: force termination would bypass its persistence flush.
/usr/bin/open "$APP"
if [[ "$MODE" != --no-build ]] && /usr/bin/pgrep -x IbudoServerLab >/dev/null; then
  printf 'If the lab was already open during this build, quit it normally and reopen this app to use the new executable.\n'
fi
printf 'App: %s\nIsolated settings, database, server and logs: %s\n' "$APP" "$STATE"
