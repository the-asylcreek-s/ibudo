package remoteservers

import (
	"cmp"
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

const (
	DefaultSocket         = "Library/Application Support/Ibudo/server/server.sock"
	remoteUnixPathLimit   = 103
	remoteDiscoveryLimit  = 4096
	remoteDiscoveryMarker = "ibudo-remote-server-v1"
	remoteSSHReadyPoll    = 50 * time.Millisecond
	bulkRestartPause      = 5 * time.Second
)

const remoteDiscoveryScript = `set -eu
printf '%s\n' '` + remoteDiscoveryMarker + `'
[ "$(/usr/bin/uname -s)" = Darwin ] || exit 1
case "$HOME" in /*) ;; *) exit 1 ;; esac
socket="$HOME/$1"
directory="${socket%/*}"
if [ -d "$directory" ] && [ ! -x "$directory" ]; then
  exit 1
fi
status=missing
if [ -S "$socket" ]; then
  status=found
fi
printf '%s\n%s\n' "$status" "$HOME"
`

func SocketRelative(localSocket, home string) string {
	if !filepath.IsAbs(home) {
		return DefaultSocket
	}
	absolute, err := filepath.Abs(localSocket)
	if err != nil {
		return DefaultSocket
	}
	rel, err := filepath.Rel(home, absolute)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, "../") {
		return DefaultSocket
	}
	return rel
}

func remoteSSHArguments(profile sshprofile.Profile, localSocket, remoteSocket, relativeSocket string) ([]string, error) {
	if err := sshprofile.ValidateAddress(profile.Address); err != nil {
		return nil, err
	}
	args := []string{"-nT"}
	if localSocket != "" {
		args[0] = "-nNT"
	}
	timeout := 10
	if profile.Options.ConnectTimeout != nil {
		timeout = int(max(1, min(*profile.Options.ConnectTimeout, 10)))
	}
	args = append(args, "-o", "BatchMode=yes", "-o", "ControlMaster=no", "-o", "ControlPath=none",
		"-o", "ForkAfterAuthentication=no", "-o", "PermitLocalCommand=no", "-o", "ForwardAgent=no",
		"-o", "ForwardX11=no", "-o", "RemoteCommand=none",
		// Nothing else watches the second ssh. This ends it about 20 s after the other
		// side goes silent; a slow transfer is not silence, as every packet counts.
		"-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
		"-o", "ConnectTimeout="+strconv.Itoa(timeout))
	if localSocket == "" {
		args = append(args, "-o", "SessionType=default", "-o", "ClearAllForwardings=yes")
	}
	if localSocket != "" {
		// OpenSSH expands percent and environment tokens even in command-line -L paths.
		forward := strings.ReplaceAll(localSocket+":"+remoteSocket, "%", "%%")
		// Config forwards also open on this connection (IBD-148); "yes" would clear the -L.
		// A config forward that cannot bind (busy port) must not take the tunnel down.
		args = append(args, "-o", "ClearAllForwardings=no", "-o", "ExitOnForwardFailure=no", "-o", "StreamLocalBindMask=0177", "-L", forward)
	}
	args = sshprofile.AppendDestination(args, profile)
	args = sshprofile.AppendOption(args, "IdentitiesOnly", profile.Options.IdentitiesOnly)
	args = sshprofile.AppendOption(args, "ProxyCommand", profile.Options.ProxyCommand)
	args = sshprofile.AppendOption(args, "StrictHostKeyChecking", profile.Options.StrictHostKeyChecking)
	args = sshprofile.AppendKnownHosts(args, profile.Options.UserKnownHostsFile)
	args = append(args, "--", profile.Address)
	if localSocket == "" {
		args = append(args, sshprofile.ShellCommand("/bin/sh", []string{"-c", remoteDiscoveryScript, "ibudo-discover", relativeSocket}))
	}
	return args, nil
}

func parseRemoteDiscovery(output, relativeSocket string) (string, string) {
	lines := strings.Split(output, "\n")
	if len(output) > remoteDiscoveryLimit || len(lines) != 4 || lines[0] != remoteDiscoveryMarker ||
		lines[3] != "" || (lines[1] != "found" && lines[1] != "missing") || !filepath.IsAbs(lines[2]) {
		return "", "ssh_failed"
	}
	// Match the shell's spelling of the path, including symlink-sensitive components.
	socket := lines[2] + "/" + relativeSocket
	if !forwardableSocketPath(socket) {
		return "", "ssh_failed"
	}
	if lines[1] == "missing" {
		return "", "server_not_running"
	}
	return socket, ""
}

// OpenSSH splits -L on colons, consumes backslashes and expands ${VAR}.
func forwardableSocketPath(path string) bool {
	return validRemoteText(path, remoteUnixPathLimit) && !strings.ContainsAny(path, ":\\") && !strings.Contains(path, "${")
}

func remoteSSHFailure(stderr, fallback string) string {
	switch {
	case strings.Contains(stderr, "REMOTE HOST IDENTIFICATION HAS CHANGED"),
		strings.Contains(stderr, "Host key verification failed"),
		strings.Contains(stderr, "No matching host key fingerprint found"):
		return "host_key"
	case strings.Contains(stderr, "Permission denied ("),
		strings.Contains(stderr, "No more authentication methods"):
		return "key_login_required"
	case strings.Contains(stderr, "open failed: connect failed: Connection refused"),
		strings.Contains(stderr, "open failed: connect failed: No such file or directory"):
		return "server_not_running"
	}
	return fallback
}

// Connect reaches the other Mac's server. A non-empty remoteSocket from an earlier
// link skips discovery, which costs a second ssh handshake.
func Connect(ctx context.Context, executable, relativeSocket string, profile sshprofile.Profile, remoteSocket string) (*Link, Failure) {
	return connect(ctx, executable, relativeSocket, profile, remoteSocket, bulkRestartPause)
}

func connect(ctx context.Context, executable, relativeSocket string, profile sshprofile.Profile, remoteSocket string, bulkPause time.Duration) (*Link, Failure) {
	args, err := remoteSSHArguments(profile, "", "", relativeSocket)
	if err != nil {
		return nil, Failure{"profile_missing", "connect"}
	}
	if !forwardableSocketPath(relativeSocket) {
		return nil, Failure{"ssh_failed", "findServer"}
	}
	if remoteSocket != "" {
		link, failure := forwardRemoteSSH(ctx, executable, profile, remoteSocket, bulkPause)
		if failure.Code != "server_not_running" {
			return link, failure
		}
	}
	discovery, err := startRemoteSSH(ctx, executable, args, true)
	if err != nil {
		return nil, Failure{"ssh_failed", "connect"}
	}
	select {
	case <-ctx.Done():
		discovery.stop()
	case <-discovery.done:
	}
	output := discovery.stdout.text()
	if discovery.err != nil || ctx.Err() != nil {
		phase := "connect"
		if strings.HasPrefix(output, remoteDiscoveryMarker+"\n") {
			phase = "findServer"
		}
		return nil, Failure{remoteSSHFailure(discovery.stderr.text(), "ssh_failed"), phase}
	}
	remoteSocket, code := parseRemoteDiscovery(output, relativeSocket)
	if code != "" {
		return nil, Failure{code, "findServer"}
	}
	return forwardRemoteSSH(ctx, executable, profile, remoteSocket, bulkPause)
}

func forwardRemoteSSH(ctx context.Context, executable string, profile sshprofile.Profile, remoteSocket string, bulkPause time.Duration) (*Link, Failure) {
	directory, err := os.MkdirTemp("/tmp", "ibudo-forward-")
	if err != nil {
		return nil, Failure{"ssh_failed", "connect"}
	}
	socket, sshSocket := filepath.Join(directory, "s"), filepath.Join(directory, "ssh")
	bulkSocket := filepath.Join(directory, "bulk")
	args, err := remoteSSHArguments(profile, sshSocket, remoteSocket, "")
	bulkArgs, bulkErr := remoteSSHArguments(profile, bulkSocket, remoteSocket, "")
	if err != nil || bulkErr != nil || len(bulkSocket) > remoteUnixPathLimit {
		_ = os.RemoveAll(directory)
		return nil, Failure{"ssh_failed", "connect"}
	}
	process, err := startRemoteSSH(ctx, executable, args, false)
	if err != nil {
		_ = os.RemoveAll(directory)
		return nil, Failure{"ssh_failed", "connect"}
	}
	closeLink := func() {
		process.stop()
		_ = os.RemoveAll(directory)
	}
	info, failure := waitForRemoteSSH(ctx, sshSocket, process)
	if failure.Code != "" {
		closeLink()
		return nil, failure
	}
	// ctx bounds this connect attempt only; the second ssh lives as long as the route.
	rt := &route{dial: dialUnix(sshSocket), end: process.stop, beside: func(rt *route) {
		keepBulk(rt, executable, bulkArgs, bulkSocket, info, bulkPause)
	}}
	f, err := startFront(socket, rt)
	if err != nil {
		closeLink()
		return nil, Failure{"ssh_failed", "connect"}
	}
	return &Link{
		Info: info, SocketPath: socket, RemoteSocket: remoteSocket, Exited: process.done,
		Close: func() {
			f.stop()
			_ = os.RemoveAll(directory)
		},
		// The health check dials ssh itself: it must show that a new channel still opens.
		probe: func(ctx context.Context) (Probe, string) {
			process.stderr.reset()
			return probeLink(ctx, remoteProbeDeadline, rt.dial, func() string {
				return remoteSSHFailure(process.stderr.text(), "")
			}, &rt.typing.received, info, nil)
		},
	}, Failure{}
}

// probeLink checks a connection. Its answer can wait behind a large transfer
// past the deadline, so data still arriving there also shows that it is alive.
// explain names the reason for a failed check, if it is known. A check over new connections also
// takes old, which says how a connection as old as those in use answered.
func probeLink(ctx context.Context, limit time.Duration, dial dialFunc, explain func() string, received *atomic.Uint64, pinned Probe, old func() string) (Probe, string) {
	before := received.Load()
	info, code := probeRemoteServer(ctx, limit, dial)
	// A failure that the new connections already explain does not wait for the old one.
	if old != nil && (code == "" || code == remoteProbeTimedOut) {
		code = cmp.Or(old(), code)
	}
	switch code {
	case "", remoteViewerVersionLower, remoteServerVersionLower:
	case remoteProbeUnavailable, remoteProbeTimedOut:
		explained := explain()
		if explained == "" && code == remoteProbeTimedOut && received.Load() != before {
			// What the first check found about the addresses may be out of date by now.
			pinned.Network = nil
			return pinned, ""
		}
		code = cmp.Or(explained, "connection_lost")
	default:
		code = "connection_lost"
	}
	return info, code
}

// keepBulk runs the second ssh and starts it again when it ends. One that cannot
// connect is left alone until the next link: some key agents ask the user for every login.
func keepBulk(rt *route, executable string, args []string, socket string, first Probe, bulkPause time.Duration) {
	for {
		// A killed ssh leaves its socket behind, and the next one cannot bind over it.
		_ = os.Remove(socket)
		process, err := startRemoteSSH(rt.ctx, executable, args, false)
		if err != nil {
			return
		}
		ready, cancel := context.WithTimeout(rt.ctx, remoteAddTimeout)
		info, failure := waitForRemoteSSH(ready, socket, process)
		cancel()
		works := failure.Code == "" && info.InstallationID == first.InstallationID && info.Epoch == first.Epoch
		if works {
			rt.useBulk(dialUnix(socket), process.done)
		}
		process.stop()
		if !works {
			return
		}
		select {
		case <-rt.ctx.Done():
			return
		case <-time.After(bulkPause):
		}
	}
}

func waitForRemoteSSH(ctx context.Context, socket string, process *remoteSSHProcess) (Probe, Failure) {
	ticker := time.NewTicker(remoteSSHReadyPoll)
	defer ticker.Stop()
	phase := "connect"
	fail := func(code string) (Probe, Failure) {
		if code == "server_not_running" {
			return Probe{}, Failure{code, "findServer"}
		}
		return Probe{}, Failure{code, phase}
	}
	for {
		if code := remoteSSHFailure(process.stderr.text(), ""); code != "" {
			return fail(code)
		}
		if info, err := os.Lstat(socket); err == nil {
			if info.Mode()&os.ModeSocket == 0 || info.Mode().Perm() != 0600 {
				return fail("ssh_failed")
			}
			phase = "checkVersion"
			info, code := probeRemoteServer(ctx, remoteProbeDeadline, dialUnix(socket))
			switch code {
			case "":
				select {
				case <-process.done:
					return fail(remoteSSHFailure(process.stderr.text(), "ssh_failed"))
				default:
					return info, Failure{}
				}
			case remoteProbeUnavailable, remoteProbeTimedOut, remoteProbeEpochChanged:
			default:
				return fail(code)
			}
		}
		select {
		case <-ctx.Done():
			return fail(remoteSSHFailure(process.stderr.text(), "ssh_failed"))
		case <-process.done:
			return fail(remoteSSHFailure(process.stderr.text(), "ssh_failed"))
		case <-ticker.C:
		}
	}
}
