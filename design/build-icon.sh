#!/bin/bash
# Rebuilds the app icon's layers in Ibudo/AppIcon.icon, and ibudo.gif, from icon.html.
# Needs agent-browser and ffmpeg.
set -euo pipefail
cd "$(dirname "$0")"
WORK="$(mktemp -d)"
export AGENT_BROWSER_SESSION="ibudo-icon-$$"
trap 'agent-browser close >/dev/null 2>&1 || true; rm -rf "$WORK"' EXIT

agent-browser --allow-file-access open "file://$PWD/icon.html" >/dev/null
# The clear and tinted styles use the marks in the letters' colour, so that they are as bright.
agent-browser eval "[['letters', INK], ['marks', KEY], ['marks', INK]].map(([only, key]) => draw(1024, {only, key}).toDataURL()).join('|')" > "$WORK/layers.txt"
for start in 0 15 30; do
  agent-browser eval "Array.from({length: 15}, (_, i) => gifFrame(i + $start).toDataURL()).join('|')" > "$WORK/$start.txt"
done
python3 - "$WORK" ../Ibudo/AppIcon.icon/Assets <<'PY'
import base64, sys
from pathlib import Path
work, assets = Path(sys.argv[1]), Path(sys.argv[2])
def images(name):
    return [base64.b64decode(url.split(",")[1]) for url in (work / f"{name}.txt").read_text().strip().strip('"').split("|")]
for name, data in zip(("letters", "marks", "marks-clear"), images("layers"), strict=True):
    (assets / f"{name}.png").write_bytes(data)
frames = images(0) + images(15) + images(30)
on, off = [43] * 18, [44] * 14  # the cursor blinks
order = [0] * 33 + list(range(1, 43)) + on + off + on + off + on + off + on + [round(43 - 43 * i / 35) for i in range(1, 35)]
for i, n in enumerate(order):
    (work / f"{i:03d}.png").write_bytes(frames[n])
PY
ffmpeg -y -v error -framerate 100/3 -i "$WORK/%03d.png" -vf "split[a][b];[a]palettegen=stats_mode=full[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle" -loop 0 ibudo.gif
