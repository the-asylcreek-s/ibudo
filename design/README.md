# Design sources

The icon and the DMG window are drawn in Maple Mono Italic.

- `glyphs.js`: the letter outlines, written by `glyphs.py` from the installed font.
- `letters.js`: the letters `ibùdó`, the short mark `ió_`, and the animation between them.
- `export-wordmark.mjs`: after changing the letters, run it with node to update the About window's copy.
- `icon.html`: the icon. After changing it, run `build-icon.sh`, which writes the layers in `Ibudo/AppIcon.icon`
  and `ibudo.gif`.
- `dmg-window.html`: the DMG window's animation. After changing it, run `build-dmg-window.sh`, which writes the two
  `scripts/dmg-window.*` files that `release.sh` puts into the DMG. `dmg-window.gif` is a recording of the result.
- `earlier/`: the page and settings of the first, hand-drawn version of the mark.
