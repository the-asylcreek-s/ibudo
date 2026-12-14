#!/usr/bin/python3 -I
"""Collect Ibudo latency and resource numbers for one mode (IBD-640).

    measure-ibudo.py --out DIR start <label>
    measure-ibudo.py --out DIR snapshot <label> --gui PID --server PID [--server PID ...]
                     --server-log PATH [--server-host HOST]
    measure-ibudo.py --out DIR stop <label>

Notes:
  * Run `start` before launching the app, so launch timings are captured.
  * The label carries the mode (local, forwarded, ssh, ssh-on-forwarded); the GUI only
    distinguishes local from forwarded.
  * Type at an idle prompt while the stream runs to collect echo samples.
  * `snapshot` records footprint and open files per process, and asks each server for a
    stats line with SIGUSR1. With --server-host the server side runs over ssh.
  * `stop` prints nearest-rank p50/p95/p99 per rpc method and transport, per echo
    transport, and the launch steps.
"""

import argparse
import glob
import json
import math
import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import time

# Test hosts (xctest) log the same lines, so only the app's own process counts.
PREDICATE = 'subsystem == "com.ibudo.app" AND category == "timing" AND process BEGINSWITH "Ibudo"'
FIELD = re.compile(r"(\w+)=(\S+)")


def label_dir(out, label):
    return os.path.join(out, label)


def cmd_start(args):
    directory = label_dir(args.out, args.label)
    os.makedirs(directory, exist_ok=True)
    with open(os.path.join(directory, "timing.ndjson"), "wb") as sink:
        stream = subprocess.Popen(
            ["/usr/bin/log", "stream", "--level", "debug", "--style", "ndjson",
             "--predicate", PREDICATE],
            stdout=sink, stderr=subprocess.DEVNULL, start_new_session=True)
    with open(os.path.join(directory, "stream.pid"), "w") as f:
        f.write(str(stream.pid))
    print(f"log stream pid={stream.pid} -> {directory}/timing.ndjson")


class Runner:
    """Runs commands here, or on `host` over ssh."""

    def __init__(self, host=None):
        self.host = host

    def run(self, argv, shell=False):
        if self.host:
            remote = argv if shell else shlex.join(argv)
            argv = ["ssh", "-o", "BatchMode=yes", self.host, remote]
        elif shell:
            argv = ["/bin/sh", "-c", argv]
        done = subprocess.run(argv, capture_output=True, text=True)
        return done.returncode, done.stdout


def process_stats(runner, pid):
    result = {"pid": pid}
    _, raw = runner.run(
        f'D=$(mktemp -d) && footprint -p {pid} -j "$D/f.json" >/dev/null 2>&1; '
        f'cat "$D/f.json"; rm -rf "$D"', shell=True)
    try:
        process = json.loads(raw)["processes"][0]
        auxiliary = process.get("auxiliary", {})
        result["phys_footprint"] = auxiliary.get("phys_footprint")
        result["phys_footprint_peak"] = auxiliary.get("phys_footprint_peak")
        result["categories"] = {
            name: values for name, values in process.get("categories", {}).items()
            if "IOAccelerator" in name or "IOSurface" in name}
    except (ValueError, KeyError, IndexError):
        result["footprint_error"] = raw[:200]
    code, listing = runner.run(["lsof", "-p", str(pid)])
    result["open_files"] = max(len(listing.splitlines()) - 1, 0)
    return result


def log_size(runner, path):
    _, size = runner.run(["stat", "-f", "%z", path])
    return int(size.strip() or 0)


def new_stats_lines(runner, path, offset):
    _, text = runner.run(["tail", "-c", f"+{offset + 1}", path])
    return [line for line in text.splitlines() if "stats " in line]


def cmd_snapshot(args):
    gui, server = Runner(), Runner(args.server_host)
    offset = log_size(server, args.server_log)
    for pid in args.server:
        server.run(["kill", "-USR1", str(pid)])
    stats = []
    deadline = time.time() + 2
    while time.time() < deadline:
        stats = new_stats_lines(server, args.server_log, offset)
        if len(stats) >= len(args.server):
            break
        time.sleep(0.1)
    snapshot = {
        "gui": process_stats(gui, args.gui),
        "servers": [process_stats(server, pid) for pid in args.server],
        "server_stats": stats,
    }
    directory = label_dir(args.out, args.label)
    os.makedirs(directory, exist_ok=True)
    n = len(glob.glob(os.path.join(directory, "snapshot-*.json"))) + 1
    path = os.path.join(directory, f"snapshot-{n}.json")
    with open(path, "w") as f:
        json.dump(snapshot, f, indent=2)
    print(path)
    if not stats:
        print("warning: no stats line appeared in the server log", file=sys.stderr)


def percentile(sorted_values, p):
    return sorted_values[max(math.ceil(p / 100 * len(sorted_values)) - 1, 0)]


def summarize(title, values):
    values = sorted(values)
    p50, p95, p99 = (percentile(values, p) for p in (50, 95, 99))
    print(f"{title}: n={len(values)} p50={p50:g} p95={p95:g} p99={p99:g}")


def cmd_stop(args):
    directory = label_dir(args.out, args.label)
    pid_file = os.path.join(directory, "stream.pid")
    try:
        with open(pid_file) as f:
            os.kill(int(f.read()), signal.SIGTERM)
        time.sleep(0.5)
    except (OSError, ValueError) as error:
        print(f"stream not stopped: {error}", file=sys.stderr)
    rpc, echo, launch = {}, {}, {}
    with open(os.path.join(directory, "timing.ndjson")) as f:
        for line in f:
            try:
                entry = json.loads(line)
                message = entry["eventMessage"]
            except (ValueError, KeyError, TypeError):
                continue
            if not os.path.basename(entry.get("processImagePath", "")).startswith("Ibudo"):
                continue
            kind, _, rest = message.partition(" ")
            fields = dict(FIELD.findall(rest))
            try:
                ms = float(fields["ms"])
                if kind == "rpc":
                    rpc.setdefault((fields["method"], fields["transport"]), []).append(ms)
                elif kind == "echo":
                    echo.setdefault(fields["transport"], []).append(ms)
                elif kind == "launch":
                    launch.setdefault(fields["step"], []).append(ms)
            except (KeyError, ValueError):
                continue
    for (method, transport), values in sorted(rpc.items()):
        summarize(f"rpc {method} [{transport}] ms", values)
    for transport, values in sorted(echo.items()):
        summarize(f"echo [{transport}] ms", values)
    for step, values in sorted(launch.items()):
        print(f"launch {step}: n={len(values)} ms={' '.join(f'{v:g}' for v in values)}")
    if not (rpc or echo or launch):
        print("no timing lines found")


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--out", required=True, help="directory for per-label results")
    sub = parser.add_subparsers(dest="command", required=True)
    for name, handler in (("start", cmd_start), ("snapshot", cmd_snapshot), ("stop", cmd_stop)):
        p = sub.add_parser(name)
        p.add_argument("label")
        p.set_defaults(handler=handler)
        if name == "snapshot":
            p.add_argument("--gui", type=int, required=True)
            p.add_argument("--server", type=int, action="append", required=True)
            p.add_argument("--server-log", required=True)
            p.add_argument("--server-host")
    args = parser.parse_args()
    args.handler(args)


if __name__ == "__main__":
    main()
