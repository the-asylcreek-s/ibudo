#!/bin/bash
# Builds Ghostty 4344d66f (the libghostty-spm 2.2.2026113001 pin) with the vendor patches into vendor/libghostty-spm/BinaryTarget.
#   build-ghosttykit.sh          build (skipped when the artifact matches its inputs)
#   build-ghosttykit.sh --check  fail unless the local artifact matches its inputs
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build/ghosttykit"
SOURCE="$BUILD/ghostty"
VENDOR="$ROOT/vendor/libghostty-spm"
REV=4344d66ff2b8c9d865bc648d5ae4f96abed3757a
ARTIFACT="$VENDOR/BinaryTarget/GhosttyKit.xcframework"
STAMP="$VENDOR/BinaryTarget/GhosttyKit.fingerprint"
MODE="${1:-build}"
case "$MODE" in build|--check) [[ $# -le 1 ]] ;; *) echo "Usage: $0 [--check]" >&2; exit 2 ;; esac

FINGERPRINT="$({ printf '%s\n' "$REV"
  cat "$ROOT/scripts/build-ghosttykit.sh" "$ROOT/scripts/zig-toolchain.sh" "$ROOT/scripts/zig-sdk-shim.py" \
    "$VENDOR"/Patches/ghostty/* "$VENDOR/Script/build-ghostty.sh" "$VENDOR/Script/apply-patches.sh"
} | shasum -a 256 | cut -d' ' -f1)"
if [[ -d "$ARTIFACT" && "$(cat "$STAMP" 2>/dev/null)" == "$FINGERPRINT" ]]; then
  if [[ "$MODE" == --check ]]; then echo "Local GhosttyKit matches its patches."; else printf '%s\n' "$ARTIFACT"; fi
  exit 0
fi
if [[ "$MODE" == --check ]]; then
  echo "The local GhosttyKit (Ibudo patches 0024–0028) is missing or stale. Run just ghosttykit-build." >&2
  exit 1
fi

xcrun metal --version >/dev/null 2>&1 || {
  echo "Xcode's Metal Toolchain is missing. Run: xcodebuild -downloadComponent MetalToolchain && xcrun --kill-cache" >&2
  exit 1
}
ZIG="$("$ROOT/scripts/zig-toolchain.sh")"
mkdir -p "$BUILD" "$VENDOR/BinaryTarget"
# Concurrent builds share the checkout below and wipe each other's tree.
LOCK="$BUILD/build.lock"
mkdir "$LOCK" 2>/dev/null || {
  echo "Another GhosttyKit build is running in this checkout. If none is, remove $LOCK." >&2
  exit 1
}
trap 'rmdir "$LOCK"' EXIT
# The pinned commit hash verifies the fetched tree. Later patches overlap earlier
# contexts, so each rebuild starts from it; this checkout is owned by this script.
if [[ ! -d "$SOURCE/.git" ]]; then
  git init -q "$SOURCE"
  git -C "$SOURCE" remote add origin https://github.com/ghostty-org/ghostty.git
fi
if ! git -C "$SOURCE" cat-file -e "$REV^{commit}" 2>/dev/null; then
  git -C "$SOURCE" fetch -q --depth=1 origin "$REV"
fi
git -C "$SOURCE" checkout -q --detach --force "$REV"
git -C "$SOURCE" clean -fdq
[[ "$(git -C "$SOURCE" rev-parse HEAD)" == "$REV" ]]

# These pinned upstream archives avoid the Ghostty mirror for native-only dependencies.
# Zig validates their content-addressed package hashes before use.
export ZIG_GLOBAL_CACHE_DIR="$BUILD/cache/zig-global"
fetch_package() {
  local name="$1" expected="$2" url="$3"
  [[ ! -e "$ZIG_GLOBAL_CACHE_DIR/p/$expected.tar.gz" ]] || return 0
  mkdir -p "$BUILD/downloads"
  local archive="$BUILD/downloads/$name"
  # Abort stalled transfers rather than capping total time; harfbuzz is 17 MB.
  curl -fsSL --connect-timeout 15 --speed-limit 1024 --speed-time 60 "$url" -o "$archive"
  # Zig 0.17.1 caches a fetched archive file with its top-level directory, which
  # `zig build` then unpacks unstripped and rejects; fetching the extracted
  # directory caches it the way `zig build` expects.
  local extracted="$BUILD/downloads/${name%%.*}"
  rm -rf "$extracted" && mkdir -p "$extracted"
  tar -xf "$archive" -C "$extracted"
  local actual
  actual="$("$ZIG" fetch "$extracted"/*/)"
  rm -rf "$extracted"
  [[ "$actual" == "$expected" ]] || { echo "Unexpected package hash for $name" >&2; return 1; }
}
fetch_package libxev.tar.gz libxev-0.0.0-86vtc8QQFACz0sVc7U-VDiDIgH-XfBuEY5JpABLjHNpn https://codeload.github.com/mitchellh/libxev/tar.gz/819ffa180ca20e31c7eded74e2e1aceb1eab557f
fetch_package harfbuzz.tar.xz N-V-__8AAG02ugUcWec-Ndp-i7JTsJ0dgF8nnJRUInkGLG7G https://github.com/harfbuzz/harfbuzz/releases/download/11.0.0/harfbuzz-11.0.0.tar.xz
# Zig's TLS client intermittently fails against deps.files.ghostty.org. Fetched
# packages stay cached, so each attempt resumes where the previous one stopped.
for attempt in 1 2 3 4 5; do
  (cd "$SOURCE" && "$ZIG" build --fetch=all) && break
  [[ $attempt -lt 5 ]] || exit 1
  sleep 2
done

python3 "$ROOT/scripts/zig-sdk-shim.py" "$BUILD"
# Apple's libtool can discard Zig archive members whose offsets are not 8-byte
# aligned. LLVM ar merges the same inputs without dropping those objects.
mkdir -p "$BUILD/libtool-bin"
cat > "$BUILD/libtool-bin/libtool" <<LIBTOOL
#!/bin/bash
set -euo pipefail
if [[ "\${1:-}" != -static || "\${2:-}" != -o ]]; then
  exec /usr/bin/libtool "\$@"
fi
output="\$3"
shift 3
{
  printf 'CREATE "%s"\n' "\$output"
  for archive in "\$@"; do printf 'ADDLIB "%s"\n' "\$archive"; done
  printf 'SAVE\nEND\n'
} | "$ZIG" ar --format=darwin -M
LIBTOOL
chmod +x "$BUILD/libtool-bin/libtool"
# The fingerprint doesn't cover build-ghostty.sh's environment overrides, so pin them.
PATH="$BUILD/libtool-bin:$BUILD/tool-bin:$(dirname "$ZIG"):$PATH" \
  ZIG_OPTIMIZE=ReleaseFast ZIG_CPU= ZIG_BUILD_EXTRA_ARGS="-Demit-themes=false" BUILD_CACHE_ROOT="$BUILD/cache" \
  "$VENDOR/Script/build-ghostty.sh" "$SOURCE" aarch64-macos "$BUILD/output"
rm -rf "$BUILD/GhosttyKit.xcframework" "$STAMP"
xcodebuild -create-xcframework -library "$BUILD/output/lib/libghostty.a" -headers "$BUILD/output/include" -output "$BUILD/GhosttyKit.xcframework"
rm -rf "$ARTIFACT"
mv "$BUILD/GhosttyKit.xcframework" "$ARTIFACT"
printf '%s\n' "$FINGERPRINT" > "$STAMP"
printf '%s\n' "$ARTIFACT"
