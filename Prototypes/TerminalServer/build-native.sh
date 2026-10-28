#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BUILD="$ROOT/.build/terminal-prototype"
SOURCE="$BUILD/ghostty-native"
VENDOR="$ROOT/vendor/libghostty-spm"
REV=332b2aefc6e72d363aa93ab6ecfc86eeeeb5ed28
ARTIFACT="$VENDOR/BinaryTarget/GhosttyKit.xcframework"
mkdir -p "$BUILD" "$VENDOR/BinaryTarget"
if [[ ! -d "$SOURCE/.git" ]]; then
  git init "$SOURCE"
  git -C "$SOURCE" remote add origin https://github.com/ghostty-org/ghostty.git
  git -C "$SOURCE" fetch --depth=1 origin "$REV"
  git -C "$SOURCE" checkout --detach "$REV"
fi
if [[ "$(git -C "$SOURCE" rev-parse HEAD)" != "$REV" ]]; then
  echo "Unexpected native source revision; use a clean ghostty-native checkout." >&2
  exit 1
fi
if [[ ! -x "$BUILD/zig/zig" ]]; then
  mkdir -p "$BUILD/zig"
  curl -fsSL https://ziglang.org/download/0.15.2/zig-aarch64-macos-0.15.2.tar.xz | tar -xJ --strip-components=1 -C "$BUILD/zig"
fi
[[ "$("$BUILD/zig/zig" version)" == 0.15.2 ]]
FINGERPRINT="$(cat "$0" "$VENDOR"/Patches/ghostty/* "$VENDOR/Script/build-ghostty.sh" | shasum -a 256 | cut -d' ' -f1)"
if [[ -d "$ARTIFACT" && -f "$BUILD/native-fingerprint" && "$(cat "$BUILD/native-fingerprint")" == "$FINGERPRINT" ]]; then
  printf '%s\n' "$ARTIFACT"
  exit 0
fi
# These pinned upstream archives avoid the Ghostty mirror for native-only dependencies.
# Zig validates their content-addressed package hashes before use.
export ZIG_GLOBAL_CACHE_DIR="$BUILD/native-cache/zig-global"
fetch_package() {
  local name="$1" expected="$2" url="$3"
  [[ ! -d "$ZIG_GLOBAL_CACHE_DIR/p/$expected" ]] || return 0
  mkdir -p "$BUILD/native-downloads"
  local archive="$BUILD/native-downloads/$name"
  curl -fL --connect-timeout 15 --max-time 180 "$url" -o "$archive"
  local actual
  actual="$("$BUILD/zig/zig" fetch "$archive")"
  [[ "$actual" == "$expected" ]] || { echo "Unexpected package hash for $name" >&2; return 1; }
}
fetch_package libxev.tar.gz libxev-0.0.0-86vtcwE9EwB942iWRnaNMXHv3n0BeLAs_tVhrs5cT8cQ https://codeload.github.com/mitchellh/libxev/tar.gz/7e7d2f2ab4700544657f8ec268715c8ef320d839
fetch_package harfbuzz.tar.xz N-V-__8AAG02ugUcWec-Ndp-i7JTsJ0dgF8nnJRUInkGLG7G https://github.com/harfbuzz/harfbuzz/releases/download/11.0.0/harfbuzz-11.0.0.tar.xz
fetch_package utfcpp.tar.gz N-V-__8AAHffAgDU0YQmynL8K35WzkcnMUmBVQHQ0jlcKpjH https://codeload.github.com/nemtrif/utfcpp/tar.gz/refs/tags/v4.0.5
# Later patches overlap earlier contexts, so each rebuild starts from the pinned source.
# This checkout is disposable and owned exclusively by this script.
git -C "$SOURCE" reset --hard "$REV"
git -C "$SOURCE" clean -fd
python3 "$ROOT/Prototypes/TerminalServer/server/prepare-sdk.py" "$BUILD"
# Apple's libtool can discard Zig archive members whose offsets are not 8-byte
# aligned. LLVM ar merges the same inputs without dropping those objects.
mkdir -p "$BUILD/native-tool-bin"
cat > "$BUILD/native-tool-bin/libtool" <<'LIBTOOL'
#!/bin/bash
set -euo pipefail
if [[ "${1:-}" != -static || "${2:-}" != -o ]]; then
  exec /usr/bin/libtool "$@"
fi
output="$3"
shift 3
zig="$(cd "$(dirname "$0")/../zig" && pwd)/zig"
{
  printf 'CREATE "%s"\n' "$output"
  for archive in "$@"; do printf 'ADDLIB "%s"\n' "$archive"; done
  printf 'SAVE\nEND\n'
} | "$zig" ar --format=darwin -M
LIBTOOL
chmod +x "$BUILD/native-tool-bin/libtool"
export PATH="$BUILD/native-tool-bin:$BUILD/tool-bin:$BUILD/zig:$PATH"
ZIG_BUILD_EXTRA_ARGS="-Demit-themes=false" BUILD_CACHE_ROOT="$BUILD/native-cache" "$VENDOR/Script/build-ghostty.sh" "$SOURCE" aarch64-macos "$BUILD/native-output"
rm -rf "$BUILD/GhosttyKit.xcframework"
xcodebuild -create-xcframework -library "$BUILD/native-output/lib/libghostty.a" -headers "$BUILD/native-output/include" -output "$BUILD/GhosttyKit.xcframework"
rm -rf "$ARTIFACT"
mv "$BUILD/GhosttyKit.xcframework" "$ARTIFACT"
printf '%s\n' "$FINGERPRINT" > "$BUILD/native-fingerprint"
printf '%s\n' "$ARTIFACT"
