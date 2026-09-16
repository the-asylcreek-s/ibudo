import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


repository = Path(__file__).resolve().parents[2]
build = repository / '.build'
build.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory(prefix='ssh-first-auth-', dir=build) as directory:
    root = Path(directory)
    with (root / 'server.log').open('w') as log:
        server = subprocess.Popen([sys.executable, str(Path(__file__).with_name('server.py')), directory],
                                  stdout=log, stderr=log)
        try:
            descriptor = root / 'fixture.json'
            deadline = time.monotonic() + 10
            while not descriptor.exists() and time.monotonic() < deadline and server.poll() is None:
                time.sleep(0.05)
            if not descriptor.exists():
                raise RuntimeError('SSH authentication fixture did not start')
            environment = dict(os.environ, IBUDO_SSH_FIRST_AUTH_FIXTURE=str(descriptor))
            result = subprocess.run(['swift', 'test', '--filter', 'SSHOwnedConnectionAuthenticationSwiftPMTests'],
                                    cwd=repository, env=environment, timeout=180)
            if result.returncode:
                print((root / 'server.log').read_text(), file=sys.stderr)
            raise SystemExit(result.returncode)
        finally:
            server.terminate()
            try:
                server.wait(timeout=5)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait()
