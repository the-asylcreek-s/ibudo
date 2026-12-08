package server

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

// Copied from internal/remoteservers: the SSH fixture re-executes this test binary.

const testRemoteProfileID = "D644173E-436D-4202-AC5B-12314CBD29E4"

const testRemoteInstallation = "11111111111111111111111111111111"

const testRemoteEpoch = "22222222222222222222222222222222"

const (
	remoteViewerVersionLower = "viewer_version_lower"
	remoteServerVersionLower = "remote_version_lower"
)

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

type remoteProbeFrames struct{ hello, info string }

func goodRemoteProbeFrames() remoteProbeFrames {
	return versionedRemoteProbeFrames(hostapi.TerminalProtocolVersion, hostapi.Version)
}

func versionedRemoteProbeFrames(terminal, host int) remoteProbeFrames {
	return remoteProbeFrames{
		hello: fmt.Sprintf(`{"type":"hello","protocolVersion":%d,"serverID":"%s","build":"fixture"}`, terminal, testRemoteEpoch) + "\n",
		info: fmt.Sprintf(`{"type":"service","service":{"version":%d,"id":"remote-probe","identity":{"serverID":%q,"epoch":%q},"result":{"hostname":"fixture","os":"darwin","methods":["server.info"],"directOwnerGUI":false}}}`,
			host, testRemoteInstallation, testRemoteEpoch) + "\n",
	}
}

var remoteVersionFixtures = []struct {
	name, code     string
	terminal, host int
}{
	{"terminal viewer lower", remoteViewerVersionLower, hostapi.TerminalProtocolVersion + 1, hostapi.Version},
	{"terminal remote lower", remoteServerVersionLower, hostapi.TerminalProtocolVersion - 1, hostapi.Version},
	{"host viewer lower", remoteViewerVersionLower, hostapi.TerminalProtocolVersion, hostapi.Version + 1},
	{"host remote lower", remoteServerVersionLower, hostapi.TerminalProtocolVersion, hostapi.Version - 1},
}

func serveFakeRemoteProbe(t *testing.T, socket string, reply func() remoteProbeFrames) {
	t.Helper()
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	if err := os.Chmod(socket, 0600); err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			func() {
				defer conn.Close()
				_ = conn.SetDeadline(time.Now().Add(time.Second))
				line, err := bufio.NewReader(conn).ReadString('\n')
				if err != nil {
					return
				}
				frames := reply()
				switch {
				case line == "{\"op\":\"hello\"}\n":
					_, _ = fmt.Fprint(conn, frames.hello)
				case strings.Contains(line, `"method":"server.info"`) &&
					strings.Contains(line, fmt.Sprintf(`"version":%d,`, hostapi.Version)):
					_, _ = fmt.Fprint(conn, frames.info)
				}
			}()
		}
	}()
}
