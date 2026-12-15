#!/usr/bin/env sh
set -eu

mode="${1:-sync}"
case "$mode" in
  sync|--check) test "$#" -le 1 ;;
  --test-swap) test "$#" -eq 3 ;;
  *) echo "Usage: $0 [--check]" >&2; exit 1 ;;
esac

repo_root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
module_root="$repo_root/RemoteHelpers/ibudo-remote"
destination="$repo_root/Ibudo/remote-helpers"
app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$repo_root/Ibudo/Info.plist")"
stage_root="$(mktemp -d "$repo_root/Ibudo/.remote-helpers-stage.XXXXXX")"
repeat_root="$(mktemp -d "$repo_root/Ibudo/.remote-helpers-repeat.XXXXXX")"
pids=""
cleanup() {
  for pid in $pids; do
    kill "$pid" 2>/dev/null || true
  done
  for pid in $pids; do
    wait "$pid" 2>/dev/null || true
  done
  rm -rf "$stage_root" "$repeat_root"
}
trap cleanup EXIT HUP INT TERM

atomic_swap() {
  old="$1"
  new="$2"
  if [ "${IBUDO_REMOTE_SWAP_FAIL:-0}" = 1 ]; then
    echo "Injected remote-helper swap failure" >&2
    return 1
  fi
  if [ ! -e "$old" ]; then
    mv "$new" "$old"
    return
  fi
  /usr/bin/python3 - "$old" "$new" <<'PY'
import ctypes
import os
import sys

old, new = (os.fsencode(path) for path in sys.argv[1:])
libc = ctypes.CDLL(None, use_errno=True)
renamex_np = libc.renamex_np
renamex_np.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
renamex_np.restype = ctypes.c_int
if renamex_np(old, new, 0x00000002) != 0:
    errno = ctypes.get_errno()
    raise OSError(errno, os.strerror(errno))
PY
}

if [ "${1:-}" = "--test-swap" ]; then
  test "$#" -eq 3
  atomic_swap "$2" "$3"
  exit
fi

toolchain="$(awk '$1 == "toolchain" { print $2 }' "$module_root/go.mod")"
test -n "$toolchain"

build_platform() {
  output_root="$1"
  platform="$2"
  goos="${platform%-*}"
  goarch="${platform#*-}"
  output="$output_root/bin/ibudo-remote/$platform/ibudo-remote"
  mkdir -p "$(dirname "$output")"
  # Only the macOS helper uses cgo (FSEvents, to follow a folder's changes). Its deployment target is pinned so
  # the same sources and toolchain give the same bytes, and the linker drops its debug map (-Wl,-S): ld derives
  # LC_UUID from it, and it names the cgo objects' temporary build folders, so the UUID differed between
  # builds. The Linux helpers stay static and cgo-free. The macOS bytes also depend on the Xcode/SDK version: after an
  # Xcode update `--check` reports the bundle stale, and `just remote-helper-sync` must run again.
  cgo=0
  ldflags="-buildid="
  if [ "$platform" = darwin-arm64 ]; then
    cgo=1
    ldflags="-buildid= -extldflags=-Wl,-S"
  fi
  (cd "$module_root" && GOTOOLCHAIN="$toolchain" CGO_ENABLED="$cgo" MACOSX_DEPLOYMENT_TARGET=12.0 GOOS="$goos" GOARCH="$goarch" go build -trimpath -buildvcs=false -ldflags="$ldflags" -o "$output" ./cmd/ibudo-remote)
  chmod 0755 "$output"
}

pids=""
for platform in linux-amd64 linux-arm64 darwin-arm64; do
  (
    build_platform "$stage_root" "$platform"
    if [ "$mode" != "--check" ]; then
      build_platform "$repeat_root" "$platform"
      cmp "$stage_root/bin/ibudo-remote/$platform/ibudo-remote" "$repeat_root/bin/ibudo-remote/$platform/ibudo-remote"
    fi
  ) &
  pids="$pids $!"
done
build_rc=0
for pid in $pids; do
  wait "$pid" || build_rc=1
done
pids=""
if [ "$build_rc" -ne 0 ]; then
  exit "$build_rc"
fi
find "$stage_root" "$repeat_root" -type d -exec chmod 0755 {} +

# The install folder on SSH hosts is named after appVersion, so it must change with
# the helper bytes; otherwise builds sharing a marketing version overwrite each other.
build_id="$(for platform in linux-amd64 linux-arm64 darwin-arm64; do
  shasum -a 256 "$stage_root/bin/ibudo-remote/$platform/ibudo-remote" | awk '{print $1}'
done | shasum -a 256 | cut -c1-12)"

manifest="$stage_root/helper-manifest.json"
{
  printf '{"format":1,"appVersion":"%s-%s","helperVersion":"0.3.0","protocolVersion":1,"artifacts":[' "$app_version" "$build_id"
  separator=""
  for platform in linux-amd64 linux-arm64 darwin-arm64; do
    artifact="$stage_root/bin/ibudo-remote/$platform/ibudo-remote"
    size="$(stat -f %z "$artifact")"
    digest="$(shasum -a 256 "$artifact" | awk '{print $1}')"
    printf '%s{"platform":"%s","path":"bin/ibudo-remote/%s/ibudo-remote","size":%s,"sha256":"%s","executable":true,"capabilities":["control","filesystem.transport","remote_tool.ingress","git.transport","github.http","terminal.tmux_notifications"]}' "$separator" "$platform" "$platform" "$size" "$digest"
    separator=,
  done
  printf ']}\n'
} > "$manifest"
chmod 0644 "$manifest"

"$repo_root/scripts/verify-ibudo-remote-bundle.sh" "$stage_root"
if [ "$mode" = "--check" ]; then
  "$repo_root/scripts/verify-ibudo-remote-bundle.sh" "$destination"
  if ! diff -rq "$stage_root" "$destination"; then
    echo "Bundled remote helpers are stale. Run just remote-helper-sync." >&2
    exit 1
  fi
  echo "Bundled remote helpers match source ($toolchain)."
  exit
fi
atomic_swap "$destination" "$stage_root"
rm -rf "$stage_root"
trap 'rm -rf "$repeat_root"' EXIT HUP INT TERM
