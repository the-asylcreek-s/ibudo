package main

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

func TestRemoteSSHArguments(t *testing.T) {
	user, port, identities, proxy, keys, strict, timeout, yes, local := "owner", uint16(2222), "yes", "proxy %h %p", "/one/known hosts", "yes", uint32(30), "yes", "touch /tmp/never"
	profile := sshprofile.Profile{
		Address: "mini-alias", Username: &user, Port: &port, IdentityFiles: []sshprofile.IdentityFile{"one", "two"},
		Options: sshprofile.Options{
			IdentitiesOnly: &identities, ProxyCommand: &proxy, UserKnownHostsFile: &keys,
			StrictHostKeyChecking: &strict, ConnectTimeout: &timeout, PermitLocalCommand: &yes,
			LocalCommand: &local, SetEnv: []sshprofile.EnvironmentAssignment{{Name: "TEST", Value: "ignored"}},
		},
	}
	common := []string{
		"-o", "BatchMode=yes", "-o", "ControlMaster=no", "-o", "ControlPath=none",
		"-o", "ForkAfterAuthentication=no", "-o", "PermitLocalCommand=no", "-o", "ForwardAgent=no",
		"-o", "ForwardX11=no", "-o", "RemoteCommand=none",
		"-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
		"-o", "ConnectTimeout=10",
	}
	destination := []string{"-l", "owner", "-p", "2222", "-i", "one", "-i", "two", "-o", "IdentitiesOnly=yes",
		"-o", "ProxyCommand=proxy %h %p", "-o", "StrictHostKeyChecking=yes", "-o", `UserKnownHostsFile="/one/known hosts"`,
		"--", "mini-alias",
	}
	relative := "Library/Application Support/Owner's Ibudo/server.sock"
	for _, fixture := range []struct {
		mode, local, remote string
		tail                []string
	}{
		{mode: "-nT", tail: []string{"-o", "SessionType=default", "-o", "ClearAllForwardings=yes"}},
		{"-nNT", "/tmp/private path/s", "/Users/é%h/s", []string{"-o", "ClearAllForwardings=no", "-o", "ExitOnForwardFailure=yes", "-o", "StreamLocalBindMask=0177", "-L", "/tmp/private path/s:/Users/é%%h/s"}},
	} {
		args, err := remoteSSHArguments(profile, fixture.local, fixture.remote, relative)
		if err != nil {
			t.Fatal(err)
		}
		want := slices.Concat([]string{fixture.mode}, common, fixture.tail, destination)
		if fixture.mode == "-nT" {
			command := args[len(args)-1]
			if !strings.HasSuffix(command, ` 'ibudo-discover' 'Library/Application Support/Owner'"'"'s Ibudo/server.sock'`) {
				t.Fatalf("relative socket was not passed as a quoted argument: %q", command)
			}
			args = args[:len(args)-1]
		}
		if !slices.Equal(args, want) {
			t.Fatalf("argv:\n%q\nwant:\n%q", args, want)
		}
	}
}

func TestRemoteServerSocketMirrorsNamespace(t *testing.T) {
	const home = "/Users/owner"
	const debug = "Library/Application Support/IbudoDebug/server/server.sock"
	if got := remoteServerSocketRelative(filepath.Join(home, debug), home); got != debug {
		t.Fatalf("debug path: %q", got)
	}
	if got := remoteServerSocketRelative("/Users/owner-test/server.sock", home); got != defaultRemoteServerSocket {
		t.Fatalf("disposable path: %q", got)
	}
}

func TestRemoteDiscovery(t *testing.T) {
	relative := "Library/Application Support/IbudoDebug/server/server.sock"
	for _, fixture := range []struct{ name, output, path, code string }{
		{"found", "found\n/Users/é space\n", "/Users/é space/" + relative, ""},
		{"missing", "missing\n/Users/mini\n", "", "server_not_running"},
		{"extra output", "found\n/Users/mini\nbanner\n", "", "ssh_failed"},
		{"relative home", "found\nUsers/mini\n", "", "ssh_failed"},
		{"delimiter", "found\n/Users/mini:22\n", "", "ssh_failed"},
		{"environment expansion", "found\n/Users/${MINI}\n", "", "ssh_failed"},
		{"backslash", "found\n/Users/mi\\ni\n", "", "ssh_failed"},
		{"too many path bytes", "found\n/Users/" + strings.Repeat("é", 25) + "\n", "", "ssh_failed"},
		{"control", "found\n/Users/mini\r\n", "", "ssh_failed"},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			path, code := parseRemoteDiscovery("ibudo-remote-server-v1\n"+fixture.output, relative)
			if path != fixture.path || code != fixture.code {
				t.Fatalf("discovery = %q %q", path, code)
			}
		})
	}
}

func fakeRemoteSSH(t *testing.T, forwardStderr string) (executablePath, inactiveFile, versionsFile string) {
	t.Helper()
	dir := t.TempDir()
	executable, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	fake := filepath.Join(dir, "ssh")
	inactive := filepath.Join(dir, "remote-stopped")
	versions := filepath.Join(dir, "versions")
	script := `#!/bin/sh
set -eu
if [ "$1" = -nT ]; then
  printf '%s\n' 'ibudo-remote-server-v1' 'found' '/Users/fixture'
  exit
fi
printf '%s' ` + sshprofile.ShellQuote(forwardStderr) + ` >&2
while [ "$1" != "-L" ]; do shift; done
socket="${2%%:*}"
export IBUDO_FAKE_SSH_SOCKET="$socket"
export IBUDO_FAKE_SSH_INACTIVE=` + sshprofile.ShellQuote(inactive) + `
export IBUDO_FAKE_SSH_VERSIONS=` + sshprofile.ShellQuote(versions) + `
exec ` + sshprofile.ShellQuote(executable) + ` -test.run='^TestRemoteSSHListenerFixture$'
`
	if err := os.WriteFile(fake, []byte(script), 0700); err != nil {
		t.Fatal(err)
	}
	return fake, inactive, versions
}

func TestRemoteSSHForwardLifecycle(t *testing.T) {
	fake, inactive, versions := fakeRemoteSSH(t, "")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := connectRemoteSSH(ctx, fake, defaultRemoteServerSocket, sshprofile.Profile{Address: "fake"})
	if failure.code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.close)
	if link.info.InstallationID != testRemoteInstallation {
		t.Fatalf("unexpected pin: %+v", link.info)
	}
	for _, fixture := range remoteVersionFixtures {
		if err := os.WriteFile(versions, fmt.Appendf(nil, "%d %d", fixture.terminal, fixture.host), 0600); err != nil {
			t.Fatal(err)
		}
		if code := checkRemoteServer(ctx, link); code != fixture.code {
			t.Fatalf("live probe %s returned %q, want %q", fixture.name, code, fixture.code)
		}
	}
	if err := os.WriteFile(inactive, nil, 0600); err != nil {
		t.Fatal(err)
	}
	if _, code := link.probe(ctx); code != "connection_lost" {
		t.Fatalf("failed app socket mapped to %q", code)
	}
	select {
	case <-link.exited:
		t.Fatal("fake SSH exited before cleanup")
	default:
	}
	link.close()
	select {
	case <-link.exited:
	default:
		t.Fatal("cleanup returned before SSH was reaped")
	}
	if _, err := os.Stat(filepath.Dir(link.socketPath)); !os.IsNotExist(err) {
		t.Fatalf("forward directory still exists: %v", err)
	}
}

func TestRemoteSSHConnectsWithForwardDiagnosticFromRunningProcess(t *testing.T) {
	fake, _, _ := fakeRemoteSSH(t, "channel_setup_fwd_listener_tcpip: cannot listen to port: 18080\r\n")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := connectRemoteSSH(ctx, fake, defaultRemoteServerSocket, sshprofile.Profile{Address: "fake"})
	if failure.code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.close)
	if link.info.InstallationID != testRemoteInstallation {
		t.Fatalf("unexpected pin: %+v", link.info)
	}
}

func TestRemoteSSHListenerFixture(t *testing.T) {
	socket := os.Getenv("IBUDO_FAKE_SSH_SOCKET")
	if socket == "" {
		t.Skip("subprocess fixture only")
	}
	serveFakeRemoteProbe(t, socket, func() remoteProbeFrames {
		if _, err := os.Stat(os.Getenv("IBUDO_FAKE_SSH_INACTIVE")); err == nil {
			return remoteProbeFrames{}
		}
		if data, err := os.ReadFile(os.Getenv("IBUDO_FAKE_SSH_VERSIONS")); err == nil {
			var terminal, host int
			if _, err := fmt.Sscanf(string(data), "%d %d", &terminal, &host); err == nil {
				return versionedRemoteProbeFrames(terminal, host)
			}
		}
		return goodRemoteProbeFrames()
	})
	<-make(chan struct{})
}

func TestRemoteSSHReportsSafeDiscoveryFailures(t *testing.T) {
	for _, fixture := range []struct{ name, stdout, stderr, code, phase string }{
		{"host key", "", "Host key verification failed.", "host_key", "connect"},
		{"key login", "", "fake: Permission denied (publickey,password).", "key_login_required", "connect"},
		{"remote script", "ibudo-remote-server-v1", "private diagnostic", "ssh_failed", "findServer"},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			script := "#!/bin/sh\nprintf '%s\\n' " + sshprofile.ShellQuote(fixture.stdout) +
				"\nprintf '%s\\n' " + sshprofile.ShellQuote(fixture.stderr) + " >&2\nexit 1\n"
			executable := filepath.Join(t.TempDir(), "ssh")
			if err := os.WriteFile(executable, []byte(script), 0700); err != nil {
				t.Fatal(err)
			}
			link, failure := connectRemoteSSH(t.Context(), executable, defaultRemoteServerSocket, sshprofile.Profile{Address: "fake"})
			if link != nil || failure != (remoteServerFailure{fixture.code, fixture.phase}) {
				t.Fatalf("unexpected failure: %+v", failure)
			}
		})
	}
}

func TestRemoteSSHReportsConfigForwardFailure(t *testing.T) {
	for _, fixture := range []struct{ name, stderr, code string }{
		{"busy local port", "bind [127.0.0.1]:18080: Address already in use\r\n" +
			"channel_setup_fwd_listener_tcpip: cannot listen to port: 18080\r\n" +
			"Could not request local forwarding.\r\n", "ssh_config_forward_failed"},
		{"refused remote port", "Error: remote port forwarding failed for listen port 18080\r\n", "ssh_config_forward_failed"},
		{"Ibudo socket", "unix_listener: cannot bind to path $SOCKET: Address already in use\r\n" +
			"Could not request local forwarding.\r\n", "ssh_failed"},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			directory := t.TempDir()
			socket := filepath.Join(directory, "s")
			executable := filepath.Join(directory, "ssh")
			stderr := strings.ReplaceAll(fixture.stderr, "$SOCKET", socket)
			script := "#!/bin/sh\nprintf '%s' " + sshprofile.ShellQuote(stderr) + " >&2\nexit 255\n"
			if err := os.WriteFile(executable, []byte(script), 0700); err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			process, err := startRemoteSSH(ctx, executable, nil, false)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(process.stop)
			_, failure := waitForRemoteSSH(ctx, socket, process)
			if want := (remoteServerFailure{fixture.code, "connect"}); failure != want {
				t.Fatalf("got %+v, want %+v", failure, want)
			}
		})
	}
}
