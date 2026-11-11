#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
"$ROOT/scripts/build-terminal-server.sh" --check
BUILD="$ROOT/.build/terminal-server"
mkdir -p "$BUILD/experiments"
clang -std=c11 -Wall -Wextra -Werror -O2 \
  -I"$BUILD/vt/include" -L"$BUILD/vt/lib" -Wl,-rpath,"$BUILD/vt/lib" \
  "$ROOT/TerminalServer/Experiments/vt1-probe.c" -lghostty-vt \
  -o "$BUILD/experiments/vt1-probe"
"$BUILD/experiments/vt1-probe"
