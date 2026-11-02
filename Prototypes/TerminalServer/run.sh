#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MODE="${1:-run}"
STATE="$HOME/Library/Application Support/IbudoTerminalLab"
BUILD="$ROOT/.build/terminal-prototype"
APP="$BUILD/IbudoTerminalLab.app"
mkdir -p "$STATE" "$STATE/evidence" "$STATE/cache" "$STATE/config" "$STATE/data" "$STATE/tmp" "$BUILD"
chmod 700 "$STATE"
case "$MODE" in run|--verify|--verify-appearance|--verify-fidelity|--verify-fidelity-burst|--no-build|--build-only|--stop) ;; *) echo 'Usage: just terminal-prototype [--verify|--verify-appearance|--verify-fidelity|--verify-fidelity-burst|--no-build|--build-only|--stop]' >&2; exit 2;; esac

# Only the uniquely named lab application is stopped. The server survives viewer restarts.
if [[ "$MODE" != --build-only ]]; then
  /usr/bin/pkill -x IbudoTerminalLab 2>/dev/null || true
fi
if [[ "$MODE" == --stop ]]; then
  python3 "$ROOT/Prototypes/TerminalServer/service.py" stop "$STATE" "$ROOT/.build/terminal-server/terminal-server"
  exit
fi
if [[ "$MODE" != --no-build ]]; then
  "$ROOT/scripts/build-terminal-server.sh" > "$BUILD/server-build.log" 2>&1 || {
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
  xcodebuild build -project Ibudo.xcodeproj -scheme IbudoTerminalLab \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED_DATA" \
    ONLY_ACTIVE_ARCH=YES > "$BUILD/xcode-build.log" 2>&1 || {
      tail -70 "$BUILD/xcode-build.log" >&2; exit 1;
    }
  /usr/bin/ditto "$DERIVED_DATA/Build/Products/Debug/IbudoTerminalLab.app" "$APP"
fi
if [[ "$MODE" == --build-only ]]; then printf '%s\n' "$APP"; exit; fi
cp "$APP/Contents/Resources/appearance/appearance.json" "$STATE/appearance.json"
python3 "$ROOT/Prototypes/TerminalServer/service.py" start "$STATE" "$ROOT/.build/terminal-server/terminal-server"
ARGS=(--socket "$STATE/server.sock" --state-dir "$STATE")
if [[ "$MODE" == --verify ]]; then ARGS+=(--verify); fi
if [[ "$MODE" == --verify-appearance ]]; then ARGS+=(--verify-appearance); fi
if [[ "$MODE" == --verify-fidelity ]]; then ARGS+=(--verify-fidelity); fi
if [[ "$MODE" == --verify-fidelity-burst ]]; then ARGS+=(--verify-fidelity --burst-history); fi
/usr/bin/open -n "$APP" \
  --env "XDG_CONFIG_HOME=$STATE/config" --env "XDG_DATA_HOME=$STATE/data" \
  --env "XDG_CACHE_HOME=$STATE/cache" --env "TMPDIR=$STATE/tmp/" \
  --args "${ARGS[@]}"
printf 'App: %s\nState and evidence: %s\n' "$APP" "$STATE"
