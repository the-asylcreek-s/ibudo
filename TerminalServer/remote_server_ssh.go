package main

import (
	"context"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

const (
	defaultRemoteServerSocket = "Library/Application Support/Ibudo/server/server.sock"
	remoteUnixPathLimit       = 103
	remoteDiscoveryLimit      = 4096
	remoteDiscoveryMarker     = "ibudo-remote-server-v1"
	remoteSSHReadyPoll        = 50 * time.Millisecond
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

func remoteServerSocketRelative(localSocket, home string) string {
	if !filepath.IsAbs(home) {
		return defaultRemoteServerSocket
	}
	absolute, err := filepath.Abs(localSocket)
	if err != nil {
		return defaultRemoteServerSocket
	}
	rel, err := filepath.Rel(home, absolute)
	if err != nil || rel == "." || rel == ".." || strings.HasPrefix(rel, "../") {
		return defaultRemoteServerSocket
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
		"-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
		"-o", "ConnectTimeout="+strconv.Itoa(timeout))
	if localSocket == "" {
		args = append(args, "-o", "SessionType=default", "-o", "ClearAllForwardings=yes")
	}
	if localSocket != "" {
		// OpenSSH expands percent and environment tokens even in command-line -L paths.
		forward := strings.ReplaceAll(localSocket+":"+remoteSocket, "%", "%%")
		// Config forwards also open on this connection (IBD-148); "yes" would clear the -L.
		args = append(args, "-o", "ClearAllForwardings=no", "-o", "ExitOnForwardFailure=yes", "-o", "StreamLocalBindMask=0177", "-L", forward)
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

// Called after process.done closes. A running ProxyCommand can also write to stderr.
func remoteSSHExitFailure(process *remoteSSHProcess) string {
	stderr := process.stderr.text()
	code := remoteSSHFailure(stderr, "ssh_failed")
	if state := process.cmd.ProcessState; code != "ssh_failed" || state == nil || state.Success() {
		return code
	}
	// Ibudo requests a local Unix socket, so TCP listeners and remote forwards come from SSH config.
	for line := range strings.SplitSeq(stderr, "\n") {
		if strings.HasPrefix(line, "channel_setup_fwd_listener_tcpip: cannot listen to port: ") ||
			strings.HasPrefix(line, "Error: remote port forwarding failed for listen ") {
			return "ssh_config_forward_failed"
		}
	}
	return code
}

func connectRemoteSSH(ctx context.Context, executable, relativeSocket string, profile sshprofile.Profile) (*remoteServerLink, remoteServerFailure) {
	args, err := remoteSSHArguments(profile, "", "", relativeSocket)
	if err != nil {
		return nil, remoteServerFailure{"profile_missing", "connect"}
	}
	if !forwardableSocketPath(relativeSocket) {
		return nil, remoteServerFailure{"ssh_failed", "findServer"}
	}
	discovery, err := startRemoteSSH(ctx, executable, args, true)
	if err != nil {
		return nil, remoteServerFailure{"ssh_failed", "connect"}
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
		return nil, remoteServerFailure{remoteSSHFailure(discovery.stderr.text(), "ssh_failed"), phase}
	}
	remoteSocket, code := parseRemoteDiscovery(output, relativeSocket)
	if code != "" {
		return nil, remoteServerFailure{code, "findServer"}
	}
	return forwardRemoteSSH(ctx, executable, profile, remoteSocket)
}

func forwardRemoteSSH(ctx context.Context, executable string, profile sshprofile.Profile, remoteSocket string) (*remoteServerLink, remoteServerFailure) {
	directory, err := os.MkdirTemp("/tmp", "ibudo-forward-")
	if err != nil {
		return nil, remoteServerFailure{"ssh_failed", "connect"}
	}
	socket := filepath.Join(directory, "s")
	args, err := remoteSSHArguments(profile, socket, remoteSocket, "")
	if err != nil || len(socket) > remoteUnixPathLimit {
		_ = os.RemoveAll(directory)
		return nil, remoteServerFailure{"ssh_failed", "connect"}
	}
	process, err := startRemoteSSH(ctx, executable, args, false)
	if err != nil {
		_ = os.RemoveAll(directory)
		return nil, remoteServerFailure{"ssh_failed", "connect"}
	}
	closeLink := func() {
		process.stop()
		_ = os.RemoveAll(directory)
	}
	info, failure := waitForRemoteSSH(ctx, socket, process)
	if failure.code != "" {
		closeLink()
		return nil, failure
	}
	return &remoteServerLink{
		info: info, socketPath: socket, exited: process.done, close: closeLink,
		probe: func(ctx context.Context) (remoteServerProbe, string) {
			process.stderr.reset()
			info, code := probeRemoteServer(ctx, socket)
			switch code {
			case "", remoteViewerVersionLower, remoteServerVersionLower:
			case remoteProbeUnavailable:
				code = remoteSSHFailure(process.stderr.text(), "connection_lost")
			default:
				code = "connection_lost"
			}
			return info, code
		},
	}, remoteServerFailure{}
}

func waitForRemoteSSH(ctx context.Context, socket string, process *remoteSSHProcess) (remoteServerProbe, remoteServerFailure) {
	ticker := time.NewTicker(remoteSSHReadyPoll)
	defer ticker.Stop()
	phase := "connect"
	fail := func(code string) (remoteServerProbe, remoteServerFailure) {
		if code == "server_not_running" {
			return remoteServerProbe{}, remoteServerFailure{code, "findServer"}
		}
		return remoteServerProbe{}, remoteServerFailure{code, phase}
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
			info, code := probeRemoteServer(ctx, socket)
			switch code {
			case "":
				select {
				case <-process.done:
					return fail(remoteSSHExitFailure(process))
				default:
					return info, remoteServerFailure{}
				}
			case remoteProbeUnavailable, remoteProbeEpochChanged:
			default:
				return fail(code)
			}
		}
		select {
		case <-ctx.Done():
			return fail(remoteSSHFailure(process.stderr.text(), "ssh_failed"))
		case <-process.done:
			return fail(remoteSSHExitFailure(process))
		case <-ticker.C:
		}
	}
}
