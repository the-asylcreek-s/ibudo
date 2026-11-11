#!/usr/bin/env python3
"""Exercise real PTYs and shell lifetime, without touching the user's tmux."""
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

def drain(sock, seconds=0.5):
    deadline = time.monotonic()+seconds
    data = b''
    while time.monotonic()<deadline:
        if select.select([sock], [], [], max(0, deadline-time.monotonic()))[0]:
            chunk = sock.recv(1000000)
            if not chunk: break
            data += chunk
    events = [json.loads(line) for line in data.splitlines()]
    errors = [e for e in events if e['type']=='error']
    assert not errors, errors
    return events

def attach(backend):
    sock = socket.socket(socket.AF_UNIX)
    sock.connect(str(path))
    send(sock, op='attach', backend=backend, terminalID=backend, cols=100, rows=30)
    events = drain(sock, 0.7)
    pid = next(e['pid'] for e in events if 'pid' in e)
    return sock, pid, events

def content(events):
    return b''.join(base64.b64decode(e.get('data','')) for e in events)

pids = []
try:
    for _ in range(100):
        if path.exists(): break
        if server.poll() is not None: raise RuntimeError(server.stderr.read().decode())
        time.sleep(.05)
    for backend in ['ghostty','tmux']:
        sock, pid, _ = attach(backend)
        pids.append(pid)
        command = "printf '\\nSHELL_PID=%s\\n' $$; (sleep 1; printf '\\nOFFLINE_%s\\n' '"+backend+"') &\r"
        send(sock, op='input', data=base64.b64encode(command.encode()).decode())
        drain(sock,.3)
        sock.close()
        time.sleep(1.3)
        sock, again, events = attach(backend)
        assert again == pid, (pid,again)
        assert f'OFFLINE_{backend}'.encode() in content(events), content(events)
        assert f'SHELL_PID={pid}'.encode() in content(events), content(events)
        if backend == 'ghostty':
            # Child writes more than the PTY output buffer before reading more
            # than its input buffer. Holding the parser lock during input
            # deadlocks this exchange.
            program = "import os,tty,time; tty.setraw(0); os.write(1,b'IO_READY'); time.sleep(.4); os.write(1,b'X'*262144); n=131072\nwhile n: n-=len(os.read(0,min(n,4096)))\nos.write(1,b'IO_DRAIN_DONE')"
            import shlex
            command = '/usr/bin/python3 -c '+shlex.quote(program)+'; stty sane\n'
            send(sock,op='input',data=base64.b64encode(command.encode()).decode())
            ready = content(drain(sock,.2))
            assert b'IO_READY' in ready, ready
            send(sock,op='input',data=base64.b64encode(b'a'*131072).decode())
            exchange = content(drain(sock,3))
            assert b'IO_DRAIN_DONE' in exchange, 'bidirectional PTY stalled'
            print('ghostty: large simultaneous PTY input/output drained', flush=True)
        send(sock,op='resize',cols=88,rows=22)
        status=drain(sock,.2)
        assert any(e.get('cols')==88 and e.get('rows')==22 for e in status)
        sock.close()
        print(f'{backend}: same shell pid={pid}; detached output restored; resize acknowledged', flush=True)
finally:
    server.terminate()
    server.wait(timeout=10)
    time.sleep(.3)
    for pid in pids:
        try: os.kill(pid,0)
        except ProcessLookupError: pass
        else: raise AssertionError(f'prototype shell {pid} survived server shutdown')
    assert not path.exists(), 'socket survived shutdown'
    shutil.rmtree(state)
print('shutdown: prototype shells and socket removed')
