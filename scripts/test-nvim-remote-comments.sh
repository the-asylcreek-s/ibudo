#!/bin/sh
set -eu
repo_root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
stage="$HOME/Library/Developer/Xcode/DerivedData/ibudo-dev/nvim-comment-acceptance-resources"
# Stage only generated helpers and bundled integrations. XCTest may lack Documents access.
python3 - "$repo_root/Ibudo" "$stage" <<'PY'
from pathlib import Path
import hashlib
import shutil
import sys
source, stage = map(Path, sys.argv[1:])
for name in ('remote-helpers', 'tool-integrations'):
    destination = stage / name
    if destination.exists(): shutil.rmtree(destination)
    shutil.copytree(source / name, destination)
def digest(root):
    value = hashlib.sha256()
    for name in ('remote-helpers', 'tool-integrations'):
        for path in sorted((root / name).rglob('*')):
            if path.is_file():
                value.update(str(path.relative_to(root)).encode() + b'\0')
                value.update(path.read_bytes())
    return value.hexdigest()
assert digest(source) == digest(stage), 'staged resources differ from current source'
(stage / 'resource-digest').write_text(digest(source))
PY
export IBUDO_NVIM_COMMENT_RESOURCE_ROOT="$stage"
export IBUDO_NVIM_COMMENT_RESOURCE_DIGEST="$(cat "$stage/resource-digest")"
export IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE=1
cd "$repo_root"
just focused-test IbudoEnvironmentTests IbudoEnvironmentTests/NvimRemoteSourceCommentAcceptanceTests
