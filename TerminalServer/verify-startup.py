"""Exercise the packaged helper against disposable state, without touching the app's sessions."""
import concurrent.futures
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

helper = str(Path(sys.argv[1]).resolve())
# Scratch state outside every app's storage namespace; short enough for the 104-byte socket limit.
root = Path.home() / 'Library/Caches/ibudo-terminal-server-verification'
root.mkdir(parents=True, exist_ok=True)
checks = {}
with tempfile.TemporaryDirectory(prefix='start-', dir=root) as temp:
    # The helper installs beside the state directory, so keep that beside it inside temp.
    state = Path(temp) / 'state'
    state.mkdir()
    endpoint = str(state / 's')
    command = [helper, '--ensure', '--socket', endpoint, '--state-dir', str(state)]
    def ensure():
        return subprocess.run(command, capture_output=True, text=True, timeout=12)
    def request(payload):
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(3)
            client.connect(endpoint)
            client.sendall(json.dumps(payload).encode() + b'\n')
            return json.loads(client.makefile('rb').readline())
    pid = None
    try:
        with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(lambda _: ensure(), range(8)))
        assert all(r.returncode == 0 for r in results), [r.stderr for r in results]
        pid = request({'op':'hello'})['serverPID']
        assert (state/'server.log').read_text().count('listening on') == 1
        checks['eight_concurrent_launches_one_server'] = True
        assert ensure().returncode == 0
        assert request({'op':'hello'})['serverPID'] == pid
        checks['reuse_same_server'] = True
        restart = subprocess.run([helper, '--restart'] + command[2:], capture_output=True, text=True, timeout=12)
        assert restart.returncode == 0 and restart.stdout.split() == ensure().stdout.split(), restart
        assert request({'op':'hello'})['serverPID'] == pid
        checks['restart_keeps_current_server'] = True
        shell = request({'op':'attach', 'terminalID':'kept', 'backend':'ghostty', 'cols':80, 'rows':24})['pid']
        with socket.socket(socket.AF_UNIX) as client:
            client.settimeout(3)
            client.connect(endpoint)
            client.sendall(json.dumps({'op':'attach', 'terminalID':'done', 'backend':'ghostty', 'cols':80, 'rows':24}).encode() + b'\n')
            client.sendall(json.dumps({'op':'input', 'data':'ZXhpdCA0DQ=='}).encode() + b'\n')  # "exit 4\r"
            events = client.makefile('rb')
            while json.loads(events.readline())['type'] != 'exited': pass
        for _ in range(50):
            if '"exitCode":4' in (state/'terminals.json').read_text(): break
            time.sleep(.05)
        os.kill(pid, signal.SIGKILL)
        pid = None
        time.sleep(.2)
        try: os.kill(shell, signal.SIGKILL)
        except ProcessLookupError: pass
        assert ensure().returncode == 0
        pid = request({'op':'hello'})['serverPID']
        checks['stale_socket_recovered'] = True
        response = request({'op':'attach', 'terminalID':'kept', 'backend':'ghostty', 'cols':80, 'rows':24})
        assert response['type'] == 'lost', response
        assert request({'op':'list'}).get('terminals', []) == []
        checks['replacement_reports_lost_without_spawning'] = True
        response = request({'op':'attach', 'terminalID':'done', 'backend':'ghostty', 'cols':80, 'rows':24})
        assert response['type'] == 'exited' and response['exitCode'] == 4, response
        assert request({'op':'terminate', 'terminalID':'done'})['type'] == 'missing'
        assert request({'op':'list'}).get('terminals', []) == []
        # `done` is forgotten; `kept` stays, marked so its loss is recorded only once.
        assert json.loads((state/'terminals.json').read_text()) == [{'lost':True, 'id':'kept'}]
        checks['exit_before_restart_reported_then_forgotten'] = True
        os.kill(pid, signal.SIGTERM)
        pid = None
        for _ in range(50):
            if not Path(endpoint).exists(): break
            time.sleep(.05)
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(endpoint)
            listener.listen()
            def incompatible():
                conn, _ = listener.accept()
                with conn:
                    conn.recv(4096)
                    conn.sendall(b'{"type":"hello","protocolVersion":999,"serverPID":42}\n')
            thread = threading.Thread(target=incompatible)
            thread.start()
            result = ensure()
            thread.join(timeout=3)
            assert result.returncode == 3 and 'incompatible' in result.stderr
            assert Path(endpoint).exists()
            checks['incompatible_live_endpoint_preserved'] = True
        Path(endpoint).unlink()
        Path(endpoint).write_text('keep this file')
        assert ensure().returncode != 0
        assert Path(endpoint).read_text() == 'keep this file'
        checks['non_socket_file_preserved'] = True
    finally:
        if pid:
            os.kill(pid, signal.SIGTERM)
print(json.dumps(checks, indent=2))
