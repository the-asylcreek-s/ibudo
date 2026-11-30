#!/usr/bin/env sh
set -eu

repo_root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
compare_shipping=0
if [ "${1:-}" = "--compare-shipping" ]; then
  compare_shipping=1
  shift
fi
test "$#" -le 1
root="${1:-$repo_root/Ibudo/remote-helpers}"
app_version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$repo_root/Ibudo/Info.plist")"

/usr/bin/python3 - "$root" "$app_version" <<'PY'
import hashlib
import json
import os
import stat
import sys

root = os.path.abspath(sys.argv[1])
app_version = sys.argv[2]
platforms = ("linux-amd64", "linux-arm64", "darwin-arm64")
expected_directories = {
    ".",
    "bin",
    "bin/ibudo-remote",
    *(f"bin/ibudo-remote/{platform}" for platform in platforms),
}
expected_files = {
    "helper-manifest.json",
    *(f"bin/ibudo-remote/{platform}/ibudo-remote" for platform in platforms),
}

actual_directories = set()
actual_files = set()
stack = [(root, ".")]
while stack:
    absolute, relative = stack.pop()
    info = os.lstat(absolute)
    if not stat.S_ISDIR(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o755:
        raise SystemExit(f"invalid directory node or mode: {relative}")
    actual_directories.add(relative)
    for name in os.listdir(absolute):
        child_absolute = os.path.join(absolute, name)
        child_relative = name if relative == "." else f"{relative}/{name}"
        child_info = os.lstat(child_absolute)
        if stat.S_ISDIR(child_info.st_mode):
            stack.append((child_absolute, child_relative))
        elif stat.S_ISREG(child_info.st_mode):
            actual_files.add(child_relative)
        else:
            raise SystemExit(f"unexpected non-regular node: {child_relative}")

if actual_directories != expected_directories:
    raise SystemExit(f"directory set mismatch: {sorted(actual_directories)}")
if actual_files != expected_files:
    raise SystemExit(f"file set mismatch: {sorted(actual_files)}")

manifest_path = os.path.join(root, "helper-manifest.json")
manifest_info = os.lstat(manifest_path)
if stat.S_IMODE(manifest_info.st_mode) != 0o644 or manifest_info.st_size > 256 * 1024:
    raise SystemExit("invalid manifest mode or size")
with open(manifest_path, "rb") as handle:
    manifest_bytes = handle.read()
manifest = json.loads(manifest_bytes)
if set(manifest) != {"format", "appVersion", "helperVersion", "protocolVersion", "artifacts"}:
    raise SystemExit("invalid manifest keys")
if len(manifest["artifacts"]) != len(platforms):
    raise SystemExit("invalid artifact count")
build_id = hashlib.sha256("".join(f"{artifact['sha256']}\n" for artifact in manifest["artifacts"]).encode()).hexdigest()[:12]
if (manifest["format"], manifest["appVersion"], manifest["helperVersion"], manifest["protocolVersion"]) != (1, f"{app_version}-{build_id}", "0.3.0", 1):
    raise SystemExit("invalid manifest identity")

for artifact, platform in zip(manifest["artifacts"], platforms):
    relative = f"bin/ibudo-remote/{platform}/ibudo-remote"
    expected_keys = {"platform", "path", "size", "sha256", "executable", "capabilities"}
    if set(artifact) != expected_keys or artifact["platform"] != platform or artifact["path"] != relative:
        raise SystemExit(f"invalid artifact declaration: {platform}")
    if artifact["capabilities"] != ["control", "filesystem.transport", "remote_tool.ingress","git.transport","github.http","terminal.tmux_notifications"] or artifact["executable"] is not True:
        raise SystemExit(f"invalid artifact capabilities: {platform}")
    absolute = os.path.join(root, *relative.split("/"))
    if os.path.commonpath((root, absolute)) != root:
        raise SystemExit("artifact path escapes root")
    info = os.lstat(absolute)
    if not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o755:
        raise SystemExit(f"invalid artifact node or mode: {platform}")
    if not 0 < info.st_size <= 64 * 1024 * 1024 or artifact["size"] != info.st_size:
        raise SystemExit(f"invalid artifact size: {platform}")
    with open(absolute, "rb") as handle:
        digest = hashlib.sha256(handle.read()).hexdigest()
    if artifact["sha256"] != digest:
        raise SystemExit(f"invalid artifact digest: {platform}")
PY

for platform in linux-amd64 linux-arm64 darwin-arm64; do
  artifact="$root/bin/ibudo-remote/$platform/ibudo-remote"
  case "$platform" in
    linux-amd64) file "$artifact" | grep -q 'ELF 64-bit.*x86-64' ;;
    linux-arm64) file "$artifact" | grep -q 'ELF 64-bit.*ARM aarch64' ;;
    darwin-arm64) file "$artifact" | grep -q 'Mach-O 64-bit executable arm64' ;;
  esac
done

if [ "$compare_shipping" = 1 ]; then
  if ! diff -rq "$repo_root/Ibudo/remote-helpers" "$root"; then
    echo "Packaged remote helpers differ from the shipping bundle. Rebuild the app." >&2
    exit 1
  fi
fi
