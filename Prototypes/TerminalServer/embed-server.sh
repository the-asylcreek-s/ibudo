#!/bin/bash
set -euo pipefail
ROOT="${SRCROOT:?}"
SOURCE="$ROOT/.build/terminal-prototype"
HELPERS="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
mkdir -p "$HELPERS/vt/lib"
cp "$SOURCE/terminal-server" "$HELPERS/terminal-server"
cp -L "$SOURCE/vt/lib/"*.dylib "$HELPERS/vt/lib/"
/usr/bin/install_name_tool -delete_rpath "$SOURCE/vt/lib" \
  -add_rpath '@executable_path/vt/lib' "$HELPERS/terminal-server"
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
[[ -n "$IDENTITY" ]] || IDENTITY=-
for library in "$HELPERS/vt/lib/"*.dylib; do
  /usr/bin/codesign --force --sign "$IDENTITY" "$library"
done
/usr/bin/codesign --force --sign "$IDENTITY" "$HELPERS/terminal-server"
