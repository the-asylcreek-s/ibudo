import json
import os
from pathlib import Path
import signal
import socket
import sys
import threading
import time

import paramiko


root = Path(sys.argv[1]).resolve()
root.mkdir(parents=True, exist_ok=True, mode=0o700)
host_key = paramiko.RSAKey.generate(2048)
client_key = paramiko.RSAKey.generate(2048)
identity_file = root / 'encrypted_identity'
client_key.write_private_key_file(str(identity_file), password='ibudo-fixture-passphrase')
os.chmod(identity_file, 0o600)
listener = socket.socket()
listener.bind(('127.0.0.1', 0))
listener.listen()
listener.settimeout(0.2)
stopping = threading.Event()
lock = threading.Lock()
transports = []
counts = {'connections': 0, 'passwords': 0, 'publickeys': 0}


def count(name):
    with lock:
        counts[name] += 1
        temporary = root / 'counts.tmp'
        temporary.write_text(json.dumps(counts))
        temporary.replace(root / 'counts.json')


class Server(paramiko.ServerInterface):
    def get_allowed_auths(self, username):
        return 'publickey' if username == 'fixture-key' else 'password'

    def check_auth_publickey(self, username, key):
        count('publickeys')
        if username == 'fixture-key' and key == client_key:
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_auth_password(self, username, password):
        count('passwords')
        if username == 'fixture' and password == 'ibudo-fixture-password':
            return paramiko.AUTH_SUCCESSFUL
        return paramiko.AUTH_FAILED

    def check_channel_request(self, kind, channel_id):
        return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

    def check_channel_pty_request(self, *arguments):
        return True

    def check_channel_exec_request(self, channel, command):
        if command not in (b'fixture-session', b'fixture-helper', b'fixture-hold'):
            return False
        threading.Thread(target=serve_channel, args=(channel, command), daemon=True).start()
        return True


def serve_channel(channel, command):
    try:
        if command == b'fixture-helper':
            channel.sendall(b'HELPER_READY\n')
            channel.send_exit_status(0)
        elif command == b'fixture-hold':
            channel.sendall(b'HOLD_READY\n')
            while not stopping.is_set() and not channel.closed:
                time.sleep(0.05)
        else:
            channel.sendall(b'SESSION_READY\n')
            data = b''
            while b'\n' not in data and not channel.closed:
                chunk = channel.recv(1024)
                if not chunk:
                    return
                data += chunk
            channel.send_exit_status(7)
    except (EOFError, OSError):
        pass
    finally:
        channel.close()


def serve_connection(client):
    transport = paramiko.Transport(client)
    with lock:
        transports.append(transport)
    try:
        transport.add_server_key(host_key)
        transport.start_server(server=Server())
        channels = []
        while transport.is_active() and not stopping.is_set():
            channel = transport.accept(0.2)
            if channel is not None:
                channels.append(channel)
    except (EOFError, OSError, paramiko.SSHException):
        pass
    finally:
        transport.close()


for event in (signal.SIGINT, signal.SIGTERM):
    signal.signal(event, lambda *_: stopping.set())
(root / 'counts.json').write_text(json.dumps(counts))
(root / 'fixture.json').write_text(json.dumps({
    'port': listener.getsockname()[1], 'pid': os.getpid(),
    'root': str(root), 'hostKey': host_key.get_name() + ' ' + host_key.get_base64(),
    'identityFile': str(identity_file),
}))
print('Password-only loopback SSH fixture ready', flush=True)
try:
    while not stopping.is_set():
        try:
            client, _ = listener.accept()
        except socket.timeout:
            continue
        count('connections')
        threading.Thread(target=serve_connection, args=(client,), daemon=True).start()
finally:
    listener.close()
    for transport in transports:
        transport.close()
    identity_file.unlink(missing_ok=True)
