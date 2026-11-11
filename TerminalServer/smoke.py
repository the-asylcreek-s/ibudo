#!/usr/bin/env python3
"""Exercise reconnect, bidirectional PTY traffic, and shell lifetime in disposable state."""
import base64
import json
import os
from pathlib import Path
import select
import shutil
import socket
import subprocess
import time

root = Path(__file__).resolve().parents[1]
state = root / '.build' / ('ts-smoke-' + str(os.getpid()))
state.mkdir(mode=0o700)
path = state / 's'
server = subprocess.Popen([str(root/'.build/terminal-server/IbudoTerminalServer.app/Contents/MacOS/terminal-server'), '--socket', str(path), '--state-dir', str(state)], stderr=subprocess.PIPE)

def send(sock, **value):
    sock.sendall(json.dumps(value).encode()+b'\n')

pending = {}

def drain(sock, seconds=0.5):
    deadline = time.monotonic()+seconds
    data = pending.pop(sock, b'')
    while time.monotonic()<deadline:
        if select.select([sock], [], [], max(0, deadline-time.monotonic()))[0]:
            chunk = sock.recv(1000000)
            if not chunk: break
            data += chunk
    lines = data.split(b'\n')
    pending[sock] = lines.pop()
    events = [json.loads(line) for line in lines]
    errors = [e for e in events if e['type']=='error']
    assert not errors, errors
    return events

def attach():
    sock = socket.socket(socket.AF_UNIX)
    sock.connect(str(path))
    send(sock, op='attach', backend='ghostty', terminalID='smoke', cols=100, rows=30)
    events = drain(sock, 0.7)
    pid = next(e['pid'] for e in events if 'pid' in e)
    return sock, pid, events

def content(events):
    return b''.join(base64.b64decode(e.get('data','')) for e in events)

def wait_output(sock, marker, seconds=10):
    deadline = time.monotonic() + seconds
    output = b''
    while marker not in output and time.monotonic() < deadline:
        output += content(drain(sock, min(.2, deadline - time.monotonic())))
    assert marker in output, f'timed out waiting for {marker!r}; tail={output[-200:]!r}'

pids = []
try:
    for _ in range(100):
        if path.exists(): break
        if server.poll() is not None: raise RuntimeError(server.stderr.read().decode())
        time.sleep(.05)
    sock, pid, _ = attach()
    pids.append(pid)
    command = "printf '\\nSHELL_PID=%s\\n' $$; (sleep 1; printf '\\nOFFLINE_%s\\n' 'ghostty') &\r"
    send(sock, op='input', data=base64.b64encode(command.encode()).decode())
    drain(sock,.3)
    sock.close()
    time.sleep(1.3)
    sock, again, events = attach()
    assert again == pid, (pid,again)
    assert 'OFFLINE_ghostty'.encode() in content(events), content(events)
    assert f'SHELL_PID={pid}'.encode() in content(events), content(events)
    # Child writes more than the PTY output buffer before reading more
    # than its input buffer. Holding the parser lock during input
    # deadlocks this exchange.
    # Split markers so the shell's command echo cannot satisfy the readiness checks.
    program = "import os,tty,time; tty.setraw(0); os.write(1,b'IO_'+b'READY'); time.sleep(.4); os.write(1,b'X'*262144); n=131072\nwhile n: n-=len(os.read(0,min(n,4096)))\nos.write(1,b'IO_'+b'DRAIN_DONE')"
    import shlex
    command = '/usr/bin/python3 -c '+shlex.quote(program)+'; stty sane\n'
    send(sock,op='input',data=base64.b64encode(command.encode()).decode())
    wait_output(sock, b'IO_READY')
    send(sock,op='input',data=base64.b64encode(b'a'*131072).decode())
    wait_output(sock, b'IO_DRAIN_DONE')
    print('ghostty: large simultaneous PTY input/output drained', flush=True)
    send(sock,op='resize',cols=88,rows=22)
    status=drain(sock,.2)
    assert any(e.get('cols')==88 and e.get('rows')==22 for e in status)
    sock.close()
    print(f'ghostty: same shell pid={pid}; detached output restored; resize acknowledged', flush=True)
finally:
    server.terminate()
    server.wait(timeout=10)
    time.sleep(.3)
    for pid in pids:
        try: os.kill(pid,0)
        except ProcessLookupError: pass
        else: raise AssertionError(f'smoke-test shell {pid} survived server shutdown')
    assert not path.exists(), 'socket survived shutdown'
    shutil.rmtree(state)
print('shutdown: smoke-test shells and socket removed')
