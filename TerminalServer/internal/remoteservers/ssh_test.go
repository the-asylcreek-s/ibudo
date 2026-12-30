package remoteservers

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

func TestRemoteSSHArguments(t *testing.T) {
	t.Parallel()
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
		"-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=3",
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
		{"-nNT", "/tmp/private path/s", "/Users/é%h/s", []string{"-o", "ClearAllForwardings=no", "-o", "ExitOnForwardFailure=no", "-o", "StreamLocalBindMask=0177", "-L", "/tmp/private path/s:/Users/é%%h/s"}},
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
	t.Parallel()
	const home = "/Users/owner"
	const debug = "Library/Application Support/IbudoDebug/server/server.sock"
	if got := SocketRelative(filepath.Join(home, debug), home); got != debug {
		t.Fatalf("debug path: %q", got)
	}
	if got := SocketRelative("/Users/owner-test/server.sock", home); got != DefaultSocket {
		t.Fatalf("disposable path: %q", got)
	}
}

func TestRemoteDiscovery(t *testing.T) {
	t.Parallel()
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
  : > ` + sshprofile.ShellQuote(filepath.Join(dir, "discovered")) + `
  printf '%s\n' 'ibudo-remote-server-v1' 'found' '/Users/fixture'
  exit
fi
printf '%s' ` + sshprofile.ShellQuote(forwardStderr) + ` >&2
while [ "$1" != "-L" ]; do shift; done
case "${2#*:}" in *stale*)
  printf '%s\r\n' 'channel 2: open failed: connect failed: No such file or directory' >&2
  exec sleep 30 ;;
esac
socket="${2%%:*}"
printf '%s %s\n' "$$" "${socket##*/}" >> ` + sshprofile.ShellQuote(filepath.Join(dir, "starts")) + `
if [ "${socket##*/}" = bulk ]; then
  [ ! -e ` + sshprofile.ShellQuote(filepath.Join(dir, "bulk-hangs")) + ` ] || exec sleep 30
  [ ! -e ` + sshprofile.ShellQuote(filepath.Join(dir, "bulk-fails")) + ` ] || exit 1
fi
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
	t.Parallel()
	fake, inactive, versions := fakeRemoteSSH(t, "")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := Connect(ctx, fake, DefaultSocket, sshprofile.Profile{Address: "fake"}, "")
	if failure.Code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.Close)
	if link.Info.InstallationID != testRemoteInstallation {
		t.Fatalf("unexpected pin: %+v", link.Info)
	}
	if link.provision == nil {
		t.Fatal("an SSH link cannot ask for a network route")
	}
	if _, code := probeRemoteServer(ctx, dialUnix(link.SocketPath)); code != "" {
		t.Fatalf("app socket does not reach the server: %q", code)
	}
	for _, fixture := range remoteVersionFixtures {
		if err := os.WriteFile(versions, fmt.Appendf(nil, "%d %d", fixture.terminal, fixture.host), 0600); err != nil {
			t.Fatal(err)
		}
		if _, code := checkRemoteServer(ctx, link); code != fixture.code {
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
	case <-link.Exited:
		t.Fatal("fake SSH exited before cleanup")
	default:
	}
	link.Close()
	select {
	case <-link.Exited:
	default:
		t.Fatal("cleanup returned before SSH was reaped")
	}
	if _, err := os.Stat(filepath.Dir(link.SocketPath)); !os.IsNotExist(err) {
		t.Fatalf("forward directory still exists: %v", err)
	}
}

func TestRemoteSSHConnectsWithForwardDiagnosticFromRunningProcess(t *testing.T) {
	t.Parallel()
	fake, _, _ := fakeRemoteSSH(t, "channel_setup_fwd_listener_tcpip: cannot listen to port: 18080\r\n")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := Connect(ctx, fake, DefaultSocket, sshprofile.Profile{Address: "fake"}, "")
	if failure.Code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.Close)
	if link.Info.InstallationID != testRemoteInstallation {
		t.Fatalf("unexpected pin: %+v", link.Info)
	}
}

// sshStarts returns the process of every forward the fake ssh started under name.
func sshStarts(t *testing.T, fake, name string) []int {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(filepath.Dir(fake), "starts"))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	var pids []int
	for line := range strings.Lines(string(data)) {
		var pid int
		var started string
		if _, err := fmt.Sscan(line, &pid, &started); err == nil && started == name {
			pids = append(pids, pid)
		}
	}
	return pids
}

// carriedBy returns the name of the forward that carries a large transfer.
func carriedBy(t *testing.T, link *Link) string {
	t.Helper()
	app, reader := dialTestFront(t, link.SocketPath, `{"op":"service","service":{"method":"files.read"}}`+"\n")
	defer app.Close()
	name, err := reader.ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	return strings.TrimSuffix(name, "\n")
}

func expectProcessesGone(t *testing.T, pids []int) {
	t.Helper()
	for _, pid := range pids {
		if err := syscall.Kill(pid, 0); err != syscall.ESRCH {
			t.Fatalf("ssh %d outlived the link: %v", pid, err)
		}
	}
}

func TestRemoteSSHBulkForwardComesBack(t *testing.T) {
	t.Parallel()
	fake, _, _ := fakeRemoteSSH(t, "")
	fails := filepath.Join(filepath.Dir(fake), "bulk-fails")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := connect(ctx, fake, DefaultSocket, sshprofile.Profile{Address: "fake"}, "", 10*time.Millisecond)
	if failure.Code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.Close)
	eventually(t, func() bool { return carriedBy(t, link) == "bulk" })

	endBulk := func() {
		t.Helper()
		starts := sshStarts(t, fake, "bulk")
		if err := syscall.Kill(starts[len(starts)-1], syscall.SIGKILL); err != nil {
			t.Fatal(err)
		}
		eventually(t, func() bool { return len(sshStarts(t, fake, "bulk")) > len(starts) })
	}
	// The killed ssh leaves its socket behind.
	endBulk()
	eventually(t, func() bool { return carriedBy(t, link) == "bulk" })
	if err := os.WriteFile(fails, nil, 0600); err != nil {
		t.Fatal(err)
	}
	endBulk()
	if name := carriedBy(t, link); name != "ssh" {
		t.Fatalf("carried by %q without the second ssh", name)
	}
	select {
	case <-link.Exited:
		t.Fatal("the second ssh ended the link")
	default:
	}

	link.Close()
	expectProcessesGone(t, append(sshStarts(t, fake, "ssh"), sshStarts(t, fake, "bulk")...))
	if _, err := os.Stat(filepath.Dir(link.SocketPath)); !os.IsNotExist(err) {
		t.Fatalf("forward directory still exists: %v", err)
	}
}

func TestRemoteSSHDoesNotWaitForTheBulkForward(t *testing.T) {
	t.Parallel()
	fake, _, _ := fakeRemoteSSH(t, "")
	if err := os.WriteFile(filepath.Join(filepath.Dir(fake), "bulk-hangs"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := Connect(ctx, fake, DefaultSocket, sshprofile.Profile{Address: "fake"}, "")
	if failure.Code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.Close)
	eventually(t, func() bool { return len(sshStarts(t, fake, "bulk")) == 1 })
	if name := carriedBy(t, link); name != "ssh" {
		t.Fatalf("carried by %q", name)
	}
	link.Close()
	expectProcessesGone(t, append(sshStarts(t, fake, "ssh"), sshStarts(t, fake, "bulk")...))
}

func TestRemoteSSHBulkForwardThatCannotConnectIsNotRetried(t *testing.T) {
	t.Parallel()
	for _, fixture := range []struct {
		name, epoch string
		fails       bool
	}{
		{"ssh fails", testRemoteEpoch, true},
		{"another server run", strings.Repeat("f", 32), false},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			t.Parallel()
			fake, _, _ := fakeRemoteSSH(t, "")
			if fixture.fails {
				if err := os.WriteFile(filepath.Join(filepath.Dir(fake), "bulk-fails"), nil, 0600); err != nil {
					t.Fatal(err)
				}
			}
			dir, err := os.MkdirTemp("/tmp", "ibudo-bulk-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(dir) })
			socket := filepath.Join(dir, "bulk")
			args, err := remoteSSHArguments(sshprofile.Profile{Address: "fake"}, socket, "/Users/fixture/"+DefaultSocket, "")
			if err != nil {
				t.Fatal(err)
			}
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			first := Probe{InstallationID: testRemoteInstallation, Epoch: fixture.epoch}
			// Using this forward would last until the deadline.
			keepBulk(&route{ctx: ctx, stock: ctx}, fake, args, socket, first, time.Millisecond)
			starts := sshStarts(t, fake, "bulk")
			if ctx.Err() != nil || len(starts) != 1 {
				t.Fatalf("starts = %d, %v", len(starts), ctx.Err())
			}
			expectProcessesGone(t, starts)
		})
	}
}

func TestProbeLinkTakesArrivingDataAsAlive(t *testing.T) {
	t.Parallel()
	good := goodRemoteProbeFrames()
	pinned := Probe{InstallationID: testRemoteInstallation, Epoch: testRemoteEpoch}
	moved := strings.Replace(good.info, testRemoteEpoch, strings.Repeat("f", 32), 1)
	for _, fixture := range []struct {
		name, code  string
		hello, info string
		data        bool
		ends        bool
		stderr      string
	}{
		{name: "silent", code: "connection_lost"},
		{name: "no answer while data arrives", data: true},
		{name: "cut-off answer while data arrives", hello: good.hello[:10], data: true},
		{name: "refused at once while data arrives", code: "connection_lost", data: true, ends: true},
		{name: "explained failure", code: "server_not_running", data: true, ends: true,
			stderr: "channel 2: open failed: connect failed: Connection refused\r\n"},
		{name: "another server run", code: "connection_lost", hello: good.hello, info: moved, data: true},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			t.Parallel()
			listener, _ := frontTestListener(t)
			stderr := &remoteSSHOutput{limit: 8192}
			var received atomic.Uint64
			var served sync.WaitGroup
			t.Cleanup(served.Wait)
			t.Cleanup(func() { _ = listener.Close() })
			served.Go(func() {
				for {
					conn, err := listener.Accept()
					if err != nil {
						return
					}
					served.Go(func() {
						defer conn.Close()
						line, err := bufio.NewReader(conn).ReadString('\n')
						if err != nil {
							return
						}
						if fixture.data {
							received.Add(1)
						}
						if fixture.ends {
							_, _ = stderr.Write([]byte(fixture.stderr))
							_ = conn.(*net.UnixConn).CloseWrite()
							return
						}
						reply := fixture.hello
						if line != helloLine {
							reply = fixture.info
						}
						_, _ = io.WriteString(conn, reply)
						_, _ = io.Copy(io.Discard, conn)
					})
				}
			})
			ctx, cancel := context.WithTimeout(t.Context(), 200*time.Millisecond)
			defer cancel()
			explain := func() string { return remoteSSHFailure(stderr.text(), "") }
			info, code := probeLink(ctx, dialUnix(listener.Addr().String()), explain, &received, pinned)
			if code != fixture.code || code == "" && info != pinned {
				t.Fatalf("probe = %+v %q, want %q", info, code, fixture.code)
			}
		})
	}
}

func TestRemoteSSHListenerFixture(t *testing.T) {
	t.Parallel()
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
	t.Parallel()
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
			link, failure := Connect(t.Context(), executable, DefaultSocket, sshprofile.Profile{Address: "fake"}, "")
			if link != nil || failure != (Failure{fixture.code, fixture.phase}) {
				t.Fatalf("unexpected failure: %+v", failure)
			}
		})
	}
}

func TestRemoteSSHCachedSocketSkipsDiscovery(t *testing.T) {
	t.Parallel()
	fake, _, _ := fakeRemoteSSH(t, "")
	discovered := filepath.Join(filepath.Dir(fake), "discovered")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	cached := "/Users/fixture/" + DefaultSocket
	link, failure := Connect(ctx, fake, DefaultSocket, sshprofile.Profile{Address: "fake"}, cached)
	if failure.Code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.Close)
	if _, err := os.Stat(discovered); !os.IsNotExist(err) {
		t.Fatalf("discovery ran with a cached socket: %v", err)
	}
	if link.RemoteSocket != cached {
		t.Fatalf("remote socket = %q, want %q", link.RemoteSocket, cached)
	}
}

func TestRemoteSSHStaleCachedSocketFallsBackToDiscovery(t *testing.T) {
	t.Parallel()
	fake, _, _ := fakeRemoteSSH(t, "")
	discovered := filepath.Join(filepath.Dir(fake), "discovered")
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	link, failure := Connect(ctx, fake, DefaultSocket, sshprofile.Profile{Address: "fake"}, "/Users/stale/"+DefaultSocket)
	if failure.Code != "" {
		t.Fatal(failure)
	}
	t.Cleanup(link.Close)
	if _, err := os.Stat(discovered); err != nil {
		t.Fatalf("stale cached socket did not fall back to discovery: %v", err)
	}
	if want := "/Users/fixture/" + DefaultSocket; link.RemoteSocket != want {
		t.Fatalf("remote socket = %q, want %q", link.RemoteSocket, want)
	}
}
