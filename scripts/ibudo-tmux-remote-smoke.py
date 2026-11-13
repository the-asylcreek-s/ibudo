#!/usr/bin/env python3
"""Exercise remote monitor startup with no Ruby on PATH."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest


PLUGIN = Path(__file__).resolve().parents[1] / "Ibudo/tool-integrations/ibudo-tmux/ibudo.tmux"


class RemoteTmuxStartupTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="ibudo-tmux-remote-")
        self.addCleanup(self.temporary.cleanup)
        self.home = Path(self.temporary.name)
        self.root = self.home / ".ibudo"
        self.root.mkdir(mode=0o700)
        self.helper = self.root / "tool-helper"
        self.helper.write_text('#!/bin/sh\nprintf "%s\\n" "$@" > "$CAPTURE"\n')
        self.helper.chmod(0o755)
        self.capture = self.home / "capture"
        binaries = self.home / "bin"
        binaries.mkdir()
        for name in ("dirname", "id", "find", "printf"):
            (binaries / name).symlink_to(shutil.which(name))
        tmux = binaries / "tmux"
        tmux.write_text('''#!/bin/sh
if [ "$1" = display-message ]; then
  printf '/tmp/fixture-tmux/default\\n'
else
  printf '/dev/pts/1\\n'
fi
''')
        tmux.chmod(0o755)
        self.environment = dict(os.environ, HOME=str(self.home), PATH=str(binaries),
                                CAPTURE=str(self.capture))
        self.environment.pop("IBUDO_TMUX_SOCKET_PATH", None)

    def run_plugin(self, expected):
        result = subprocess.run(["/bin/sh", str(PLUGIN), "__remote"],
                                env=self.environment, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        if expected:
            deadline = time.monotonic() + 2
            while not self.capture.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            self.assertTrue(self.capture.exists(), "remote monitor did not start without Ruby")
            self.assertEqual(self.capture.read_text().splitlines(),
                             ["internal-tmux-monitor", "/tmp/fixture-tmux/default", "/dev/pts/1"])
        else:
            self.assertFalse(self.capture.exists(), "unsafe helper was executed")

    def test_regular_helper_starts_without_ruby(self):
        self.run_plugin(True)

    def test_deployed_helper_symlink_starts_without_ruby(self):
        target = self.root / "versioned-helper"
        self.helper.rename(target)
        self.helper.symlink_to(target)
        self.run_plugin(True)

    def test_each_public_root_permission_rejects_startup(self):
        for bit in (0o040, 0o020, 0o010, 0o004, 0o002, 0o001):
            with self.subTest(bit=oct(bit)):
                self.root.chmod(0o700 | bit)
                self.run_plugin(False)
        self.root.chmod(0o700)

    def test_writable_helper_target_rejects_startup(self):
        target = self.root / "versioned-helper"
        self.helper.rename(target)
        self.helper.symlink_to(target)
        for bit in (0o020, 0o002):
            with self.subTest(bit=oct(bit)):
                target.chmod(0o755 | bit)
                self.run_plugin(False)

    def test_symlinked_root_rejects_startup(self):
        target = self.home / "real-root"
        self.root.rename(target)
        self.root.symlink_to(target, target_is_directory=True)
        self.run_plugin(False)

    def test_directory_helper_rejects_startup(self):
        self.helper.unlink()
        self.helper.mkdir(mode=0o755)
        self.run_plugin(False)


if __name__ == "__main__":
    unittest.main()
