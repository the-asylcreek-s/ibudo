import json
import os
from pathlib import Path
import pty
import select
import signal
import subprocess
import sys
import time


configuration = json.load(sys.stdin)
before = json.loads(Path(configuration['counts']).read_text())
child, master = pty.fork()
if child == 0:
    os.execve(configuration['invocation']['executable'],
              [configuration['invocation']['executable']] + configuration['invocation']['arguments'],
              {'HOME': configuration['home'], 'PATH': '/usr/bin:/bin', 'TERM': 'dumb', 'SSH_ASKPASS_REQUIRE': 'never'})

output = bytearray()
hold = None
reaped = False


def wait_text(expected, timeout=10):
    deadline = time.monotonic() + timeout
    while expected not in output and time.monotonic() < deadline:
        if select.select([master], [], [], 0.1)[0]:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            output.extend(chunk)
    assert expected in output, 'Expected prompt or marker was not received'


def run_helper(command):
    invocation = configuration['helper']
    return subprocess.run([invocation['executable']] + invocation['arguments'] + [command],
                          capture_output=True, timeout=5,
                          env={'HOME': configuration['home'], 'PATH': '/usr/bin:/bin', 'SSH_ASKPASS_REQUIRE': 'never'})


def drain_and_reap():
    global reaped
    deadline = time.monotonic() + 8
    while time.monotonic() < deadline:
        if select.select([master], [], [], 0.1)[0]:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            output.extend(chunk)
    else:
        raise AssertionError('PTY did not close')
    _, result = os.waitpid(child, 0)
    reaped = True
    return os.waitstatus_to_exitcode(result)


try:
    wait_text(b'Are you sure you want to continue connecting')
    assert run_helper('fixture-helper').returncode == 255
    if configuration['mode'] in ('cancel', 'reject'):
        if configuration['mode'] == 'cancel':
            os.kill(child, signal.SIGTERM)
        else:
            os.write(master, b'no\n')
        assert drain_and_reap() != 0
        print('PASS: cancellation or rejected trust closes the owned connection')
    else:
        os.write(master, b'yes\n')
        passphrase = configuration['mode'] == 'passphrase'
        wait_text(b'Enter passphrase for key' if passphrase else b'password:')
        if configuration['mode'] == 'password':
            time.sleep(16)
        assert not Path(configuration['socket']).exists()
        assert run_helper('fixture-helper').returncode == 255
        if configuration['mode'] == 'cancel_password':
            os.kill(child, signal.SIGTERM)
            assert drain_and_reap() != 0
            assert not Path(configuration['directory']).exists()
            print('PASS: cancellation during password prompt closes the owned connection')
            sys.exit(0)
        credential = b'ibudo-fixture-passphrase' if passphrase else b'ibudo-fixture-password'
        os.write(master, credential + b'\n')
        wait_text(b'SESSION_READY')
        helper = run_helper('fixture-helper')
        assert helper.returncode == 0 and helper.stdout == b'HELPER_READY\n'
        invocation = configuration['helper']
        hold = subprocess.Popen([invocation['executable']] + invocation['arguments'] + ['fixture-hold'],
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        assert select.select([hold.stdout], [], [], 5)[0]
        assert hold.stdout.readline() == b'HOLD_READY\n'
        if configuration['mode'] == 'hangup':
            os.close(master)
            master = -1
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                waited, status = os.waitpid(child, os.WNOHANG)
                if waited:
                    reaped = True
                    break
                time.sleep(0.05)
            assert reaped, 'PTY hangup did not terminate wrapper'
        else:
            os.write(master, b'exit\n')
            assert drain_and_reap() == 7
        assert hold.wait(timeout=5) == 255
        assert credential not in output
        after = json.loads(Path(configuration['counts']).read_text())
        assert after['connections'] - before['connections'] == 1
        if passphrase:
            assert after['publickeys'] > before['publickeys']
            assert after['passwords'] == before['passwords']
        else:
            assert after['passwords'] - before['passwords'] == 1
        assert run_helper('fixture-helper').returncode == 255
        final = json.loads(Path(configuration['counts']).read_text())
        assert final == after
        print('PASS: password login authenticates once, helpers reuse it, logout or PTY hangup kills helpers, no fallback')
    deadline = time.monotonic() + 3
    while Path(configuration['directory']).exists() and time.monotonic() < deadline:
        time.sleep(0.05)
    assert not Path(configuration['directory']).exists()
finally:
    if master >= 0:
        os.close(master)
    if not reaped:
        try:
            os.killpg(child, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os.waitpid(child, 0)
    if hold is not None and hold.poll() is None:
        hold.kill()
        hold.wait()
