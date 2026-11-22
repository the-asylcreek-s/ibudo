#!/usr/bin/env python3
"""Give Zig 0.15's linker arm64 aliases for new SDK arm64e-only stubs.
Only copies link metadata inside the given build directory.
"""
from pathlib import Path
import subprocess
import sys
build = Path(sys.argv[1]).resolve()
source = Path(subprocess.check_output(['/usr/bin/xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip())
# Prefer the smaller supported-target list when Command Line Tools has it.
older = Path('/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk')
if older.exists():
    source = older
# Later documents in the file describe re-exported libraries; only libSystem's own counts.
libsystem_targets = next(line for line in (source/'usr/lib/libSystem.tbd').read_text().splitlines() if line.startswith('targets:'))
if 'arm64-macos' in libsystem_targets:
    sys.exit(0)
dest = build/'sdk'
dest.mkdir(exist_ok=True)
for item in source.iterdir():
    if item.name != 'usr' and not (dest/item.name).exists():
        (dest/item.name).symlink_to(item)
(dest/'usr').mkdir(exist_ok=True)
for item in (source/'usr').iterdir():
    if item.name != 'lib' and not (dest/'usr'/item.name).exists():
        (dest/'usr'/item.name).symlink_to(item)
for item in (source/'usr/lib').rglob('*.tbd'):
    target = dest/item.relative_to(source)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(item.read_text().replace('arm64e-macos', 'arm64-macos').replace('arm64e-maccatalyst', 'arm64-maccatalyst'))
bin_dir = build/'tool-bin'
bin_dir.mkdir(exist_ok=True)
shim = bin_dir/'xcrun'
shim.write_text('#!/bin/bash\nif [[ "$*" == "--sdk macosx --show-sdk-path" ]]; then\n printf "%s\\n" "'+str(dest)+'"\nelse\n exec /usr/bin/xcrun "$@"\nfi\n')
shim.chmod(0o755)
