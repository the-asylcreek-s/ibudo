#!/bin/bash
# Rebuilds the release DMG's Finder window from dmg-window.html:
#   scripts/dmg-window.png        the background, an animated PNG that plays once
#   scripts/dmg-window.DS_Store   the window size, the icon positions and the link to the background
# Needs agent-browser, ffmpeg and uv. release.sh only copies the results.
set -euo pipefail
cd "$(dirname "$0")"
OUT="$PWD/../scripts"
WORK="$(mktemp -d)"
export AGENT_BROWSER_SESSION="ibudo-dmg-window-$$"
cleanup() {
  agent-browser close >/dev/null 2>&1 || true
  hdiutil detach -quiet "/Volumes/ibùdó" 2>/dev/null || true
  rm -rf "$WORK"
}
[[ ! -e "/Volumes/ibùdó" ]] || { echo "Eject the mounted ibùdó disk first." >&2; exit 1; }
trap cleanup EXIT

agent-browser --allow-file-access open "file://$PWD/dmg-window.html" >/dev/null
for start in 0 30 60 90 120; do
  agent-browser eval "Array.from({length: 30}, (_, i) => i + $start).filter(n => n <= END * 30).map(n => render(n / 30, 2)).join('|')" > "$WORK/$start.txt"
done
python3 - "$WORK" <<'PY'
import base64, sys
from pathlib import Path
work, count = Path(sys.argv[1]), 0
for start in (0, 30, 60, 90, 120):
    for url in (work / f"{start}.txt").read_text().strip().strip('"').split("|"):
        (work / f"{count:03d}.png").write_bytes(base64.b64decode(url.split(",")[1]))
        count += 1
PY
ffmpeg -y -v error -framerate 30 -i "$WORK/%03d.png" -plays 1 -f apng -pix_fmt rgb24 "$WORK/raw.png"
# Marks the picture as 144 dpi, so Finder draws its 1280 pixels across the 640-point window.
python3 - "$WORK/raw.png" "$OUT/dmg-window.png" <<'PY'
import struct, sys, zlib
data, end_of_header = open(sys.argv[1], "rb").read(), 8 + 25
chunk = b"pHYs" + struct.pack(">IIB", 5669, 5669, 1)
with open(sys.argv[2], "wb") as out:
    out.write(data[:end_of_header] + struct.pack(">I", 9) + chunk + struct.pack(">I", zlib.crc32(chunk)) + data[end_of_header:])
PY

# Finder finds the background through an alias, which needs the volume name and path of the real DMG.
mkdir -p "$WORK/root/.background"
cp "$OUT/dmg-window.png" "$WORK/root/.background/window.png"
hdiutil create -quiet -volname "ibùdó" -srcfolder "$WORK/root" -fs APFS -format UDRW "$WORK/layout.dmg"
hdiutil attach -quiet -nobrowse "$WORK/layout.dmg"
uv run --quiet --no-project --with ds_store==1.3.4 --with mac_alias==2.2.4 python - "/Volumes/ibùdó" <<'PY'
import sys
from ds_store import DSStore
from mac_alias import Alias
volume = sys.argv[1]
with DSStore.open(f"{volume}/.DS_Store", "w+") as store:
    store["."]["bwsp"] = {
        "ShowStatusBar": False, "ShowToolbar": False, "ShowTabView": False, "ShowPathbar": False,
        "ShowSidebar": False, "WindowBounds": "{{300, 300}, {640, 428}}",
    }
    store["."]["icvp"] = {
        "viewOptionsVersion": 1, "arrangeBy": "none", "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        "gridSpacing": 100.0, "iconSize": 120.0, "textSize": 13.0, "labelOnBottom": True,
        "showIconPreview": False, "showItemInfo": False, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
        "backgroundType": 2, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "backgroundImageAlias": Alias.for_file(f"{volume}/.background/window.png").to_bytes(),
    }
    store["."]["vSrn"] = ("long", 1)
    store["Ibudo.app"]["Iloc"] = (170, 250)
    store["Applications"]["Iloc"] = (470, 250)
PY
cp "/Volumes/ibùdó/.DS_Store" "$OUT/dmg-window.DS_Store"
