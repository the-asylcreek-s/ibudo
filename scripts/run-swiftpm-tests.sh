#!/usr/bin/env sh
# Runs all SwiftPM test targets declared in Package.swift (XCTest + Swift Testing) using one build
# and 2 parallel lanes so SwiftPM's .build lock is avoided while the two heavy process-spawning
# bundles (IbudoServicesSwiftPMTests and IbudoTerminalRuntimeSwiftPMTests) never starve each other.
set -eu

skip_build=0
if [ "${1:-}" = "--skip-build" ]; then
  skip_build=1
  shift
fi

if [ "$#" -gt 0 ]; then
  if [ "$skip_build" -eq 1 ]; then
    exec swift test --skip-build "$@"
  fi
  exec swift test "$@"
fi

if [ "$skip_build" -eq 0 ]; then
  swift build --build-tests
fi

dev="${DEVELOPER_DIR:-$(xcode-select -p)}"
helper="$dev/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"
fw="$dev/Platforms/MacOSX.platform/Developer/Library/Frameworks"
lib="$dev/Platforms/MacOSX.platform/Developer/usr/lib"

tmpdir="$(mktemp -d "${TMPDIR:-/tmp}/ibudo-swiftpm-test.XXXXXX")"
trap 'rm -rf "$tmpdir"' EXIT HUP INT TERM

# Query SwiftPM directly for the active products directory and evaluated test targets.
swift build --show-bin-path > "$tmpdir/bin-path" 2>/dev/null &
meta_p1=$!
swift package dump-package > "$tmpdir/package.json" 2>/dev/null &
meta_p2=$!
meta_rc=0
wait "$meta_p1" || meta_rc=1
wait "$meta_p2" || meta_rc=1

bin=""
targets=""
if [ "$meta_rc" -eq 0 ]; then
  bin="$(cat "$tmpdir/bin-path")"
  targets="$(python3 -c '
import json, sys
data = json.load(open(sys.argv[1]))
for target in data.get("targets", []):
    if target.get("type") == "test" and isinstance(target.get("name"), str):
        print(target["name"])
' "$tmpdir/package.json" 2>/dev/null || true)"
fi

# Fallback to standard swift test if the toolchain layout or manifest metadata cannot be verified.
if [ ! -x "$helper" ] || [ -z "$bin" ] || [ ! -d "$bin" ] || [ -z "$targets" ]; then
  exec swift test --skip-build
fi

for name in $targets; do
  if [ ! -d "$bin/$name.xctest" ]; then
    exec swift test --skip-build
  fi
done

# Some tests hold a thread while they wait for another task. Swift has one such thread per core, so
# running tests at the same time can block them all on a small machine.
serial=""
if [ "$(sysctl -n hw.ncpu)" -lt 4 ]; then
  serial="--no-parallel"
fi

run_swift_testing() {
  name="$1"
  bundle="$bin/$name.xctest"
  if ! DYLD_FRAMEWORK_PATH="$fw" DYLD_LIBRARY_PATH="$lib" \
    "$helper" --test-bundle-path "$bundle/Contents/MacOS/$name" --testing-library swift-testing $serial \
    > "$tmpdir/$name.log" 2>&1; then
    : > "$tmpdir/$name.fail"
    return 1
  fi
  return 0
}

# Lane 1: Heavy process-spawning Swift Testing bundles run sequentially to avoid kernel posix_spawn
# contention and timer starvation across their 188 concurrent suites.
(
  lane_rc=0
  for heavy in IbudoServicesSwiftPMTests IbudoTerminalRuntimeSwiftPMTests; do
    for name in $targets; do
      if [ "$name" = "$heavy" ]; then
        run_swift_testing "$name" || lane_rc=1
      fi
    done
  done
  exit "$lane_rc"
) &
p1=$!

# Lane 2: All XCTest suites + every remaining declared Swift Testing target.
(
  lane_rc=0
  if ! swift test --skip-build --enable-xctest --disable-swift-testing > "$tmpdir/00-xctest.log" 2>&1; then
    : > "$tmpdir/00-xctest.fail"
    lane_rc=1
  fi
  for name in $targets; do
    case "$name" in
      IbudoServicesSwiftPMTests|IbudoTerminalRuntimeSwiftPMTests) continue ;;
    esac
    run_swift_testing "$name" || lane_rc=1
  done
  exit "$lane_rc"
) &
p2=$!

rc=0
wait "$p1" || rc=1
wait "$p2" || rc=1

for log in "$tmpdir"/*.log; do
  name="$(basename "$log" .log)"
  summary="$(grep -E 'Executed [0-9]+ tests?|Test run with ' "$log" | tail -n 1 || true)"
  if [ -n "$summary" ]; then
    printf '%s: %s\n' "$name" "$summary"
  fi
done

if [ "$rc" -ne 0 ]; then
  for fail in "$tmpdir"/*.fail; do
    [ -e "$fail" ] || continue
    name="$(basename "$fail" .fail)"
    printf '\n=== FAILED: %s ===\n' "$name" >&2
    cat "$tmpdir/$name.log" >&2
  done
fi

exit "$rc"
