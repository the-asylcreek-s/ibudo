"""Launch only the disposable lab server; never register a system service."""
import os
import hashlib
import json
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time

mode, state_path, binary_path = sys.argv[1:]
state = Path(state_path)
binary = str(Path(binary_path).resolve())
pid_file = state / "server.pid"
socket_path = state / "server.sock"
build_file = state / "server-build.json"


def build_identity():
    paths = [Path(binary), *sorted((Path(binary).parent / "vt/lib").glob("*.dylib"))]
    if (state / "appearance.json").exists():
        paths.append(state / "appearance.json")
    return {str(path): hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}


def owned_pid():
    try:
        pid = int(pid_file.read_text())
        command = subprocess.check_output(["ps", "-p", str(pid), "-o", "command="], text=True).strip()
        return pid if command.startswith(binary + " ") else None
    except (OSError, ValueError, subprocess.CalledProcessError):
        return None


pid = owned_pid()
if mode == "stop":
    if pid:
        os.kill(pid, signal.SIGTERM)
        for _ in range(50):
            if not owned_pid():
                break
            time.sleep(0.1)
        else:
            raise SystemExit("Lab server did not stop; leaving its files intact")
    pid_file.unlink(missing_ok=True)
    build_file.unlink(missing_ok=True)
    print("Lab server stopped; evidence retained")
elif mode == "start":
    if pid:
        recorded = json.loads(build_file.read_text()) if build_file.exists() else None
        if recorded != build_identity():
            raise SystemExit("Running lab server differs from this build (or has no build record). "
                             "Its sessions were preserved. Run just terminal-prototype --stop, "
                             "then launch again to test the new build.")
        print(f"Reusing lab server PID {pid}")
    else:
        # An answering untracked socket may be a manually started lab server. Do not unlink it.
        if socket_path.exists():
            with socket.socket(socket.AF_UNIX) as probe:
                try:
                    probe.connect(str(socket_path))
                except ConnectionRefusedError:
                    socket_path.unlink()
                else:
                    raise SystemExit("Untracked live lab server; stop it explicitly before launching")
        with (state / "server.log").open("ab") as log:
            args = [binary, "--socket", str(socket_path), "--state-dir", str(state)]
            if (state / "appearance.json").exists():
                args += ["--appearance", str(state / "appearance.json")]
            process = subprocess.Popen(args,
                                       stdout=log, stderr=log, start_new_session=True)
        pid_file.write_text(str(process.pid))
        build_file.write_text(json.dumps(build_identity(), indent=2) + "\n")
        for _ in range(50):
            if process.poll() is not None:
                raise SystemExit("Lab server exited; inspect server.log")
            if socket_path.exists():
                print(f"Started lab server PID {process.pid}")
                break
            time.sleep(0.1)
        else:
            raise SystemExit("Lab server startup timed out; inspect server.log")
else:
    raise SystemExit("Expected start or stop")
