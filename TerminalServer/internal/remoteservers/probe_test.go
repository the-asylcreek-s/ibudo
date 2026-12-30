package remoteservers

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

type remoteProbeFrames struct{ hello, info string }

type remoteProbeFixture struct {
	name, code string
	frames     remoteProbeFrames
}

func goodRemoteProbeFrames() remoteProbeFrames {
	return versionedRemoteProbeFrames(hostapi.TerminalProtocolVersion, hostapi.Version)
}

func versionedRemoteProbeFrames(terminal, host int) remoteProbeFrames {
	return remoteProbeFrames{
		hello: fmt.Sprintf(`{"type":"hello","protocolVersion":%d,"serverID":"%s","build":"fixture","serverVersion":"0.1.0"}`, terminal, testRemoteEpoch) + "\n",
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

func TestRemoteServerProbe(t *testing.T) {
	t.Parallel()
	good := goodRemoteProbeFrames()
	fixtures := []remoteProbeFixture{
		{"compatible", "", good},
		{"device kind", "", remoteProbeFrames{good.hello,
			strings.Replace(good.info, `"hostname":"fixture"`, `"hostname":"fixture","deviceKind":"studio"`, 1)}},
		{"server without a version", "", remoteProbeFrames{strings.Replace(good.hello, `,"serverVersion":"0.1.0"`, "", 1), good.info}},
		{"terminal takes precedence", remoteServerVersionLower, versionedRemoteProbeFrames(hostapi.TerminalProtocolVersion-1, hostapi.Version+1)},
		{"host error envelope", remoteViewerVersionLower, remoteProbeFrames{good.hello, fmt.Sprintf(
			`{"type":"service","service":{"version":%d,"id":"remote-probe","error":{"code":"incompatible"}}}`+"\n", hostapi.Version+1)}},
		{"host wrong request with different version", "ssh_failed", remoteProbeFrames{good.hello,
			strings.Replace(versionedRemoteProbeFrames(hostapi.TerminalProtocolVersion, hostapi.Version+1).info, "remote-probe", "wrong", 1)}},
		{"missing host version", "ssh_failed", remoteProbeFrames{good.hello,
			strings.Replace(good.info, fmt.Sprintf(`"version":%d,`, hostapi.Version), "", 1)}},
		{"silent host reply", remoteProbeUnavailable, remoteProbeFrames{good.hello, ""}},
		{"changed epoch", remoteProbeEpochChanged, remoteProbeFrames{good.hello, strings.Replace(good.info, testRemoteEpoch, strings.Repeat("f", 32), 1)}},
		{"direct owner", "ssh_failed", remoteProbeFrames{good.hello, strings.Replace(good.info, ":false", ":true", 1)}},
		{"wrong request", "ssh_failed", remoteProbeFrames{good.hello, strings.Replace(good.info, "remote-probe", "other-request", 1)}},
		{"not a Mac", "ssh_failed", remoteProbeFrames{good.hello, strings.Replace(good.info, "darwin", "linux", 1)}},
		{"unframed hello", "ssh_failed", remoteProbeFrames{strings.TrimSuffix(good.hello, "\n"), good.info}},
	}
	for _, mismatch := range remoteVersionFixtures {
		fixtures = append(fixtures, remoteProbeFixture{mismatch.name, mismatch.code, versionedRemoteProbeFrames(mismatch.terminal, mismatch.host)})
	}
	for _, fixture := range fixtures {
		t.Run(fixture.name, func(t *testing.T) {
			dir, err := os.MkdirTemp("/tmp", "ibudo-probe-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(dir) })
			socket := filepath.Join(dir, "s")
			serveFakeRemoteProbe(t, socket, func() remoteProbeFrames { return fixture.frames })
			probe, code := probeRemoteServer(t.Context(), remoteProbeDeadline, dialUnix(socket))
			if code != fixture.code {
				t.Fatalf("probe code = %q, want %q", code, fixture.code)
			}
			if code == "" && (probe.InstallationID != testRemoteInstallation || probe.Epoch != testRemoteEpoch ||
				probe.Hostname != "fixture" || probe.ProtocolVersion != hostapi.TerminalProtocolVersion || probe.Build != "fixture") {
				t.Fatalf("unexpected probe: %+v", probe)
			}
			if code == "" {
				wantKind := ""
				if fixture.name == "device kind" {
					wantKind = "studio"
				}
				wantVersion := "0.1.0"
				if fixture.name == "server without a version" {
					wantVersion = ""
				}
				if probe.ServerVersion != wantVersion {
					t.Fatalf("server version = %q, want %q", probe.ServerVersion, wantVersion)
				}
				if probe.DeviceKind != wantKind {
					t.Fatalf("device kind = %q, want %q", probe.DeviceKind, wantKind)
				}
			}
		})
	}
}

func serveFakeRemoteProbe(t *testing.T, socket string, reply func() remoteProbeFrames) {
	t.Helper()
	// ssh creates its socket with the right mode, so this one is only seen once it has it.
	hidden := socket + "~"
	listener, err := net.Listen("unix", hidden)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = listener.Close()
		_ = os.Remove(socket)
	})
	if err := os.Chmod(hidden, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(hidden, socket); err != nil {
		t.Fatal(err)
	}
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			// Idle connections wait, as the front holds channels open ahead of time.
			go func() {
				// Close alone is not seen while a process another test is spawning
				// still holds the descriptor.
				defer func() {
					_ = conn.(*net.UnixConn).CloseWrite()
					_ = conn.Close()
				}()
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
				default:
					// Any other request learns which forward carried it.
					_, _ = fmt.Fprintln(conn, filepath.Base(socket))
				}
			}()
		}
	}()
}

func TestRemoteServerProbeProtocolRange(t *testing.T) {
	t.Parallel()
	local := hostapi.TerminalProtocolVersion
	for _, fixture := range []struct {
		name         string
		hello        string
		code         string
		minimum, top int
	}{
		{"newer server keeps our version", fmt.Sprintf(`"protocolVersion":%d,"minimumProtocolVersion":%d`, local+2, local), "", local, local + 2},
		{"older minimum", fmt.Sprintf(`"protocolVersion":%d,"minimumProtocolVersion":1`, local), "", 1, local},
		{"omitted minimum is current", fmt.Sprintf(`"protocolVersion":%d`, local), "", local, local},
		{"viewer lower", fmt.Sprintf(`"protocolVersion":%d,"minimumProtocolVersion":%d`, local+3, local+1), remoteViewerVersionLower, 0, 0},
		{"remote lower", fmt.Sprintf(`"protocolVersion":%d,"minimumProtocolVersion":1`, local-1), remoteServerVersionLower, 0, 0},
		{"minimum above current", fmt.Sprintf(`"protocolVersion":%d,"minimumProtocolVersion":%d`, local, local+1), "ssh_failed", 0, 0},
		{"negative minimum", fmt.Sprintf(`"protocolVersion":%d,"minimumProtocolVersion":-1`, local), "ssh_failed", 0, 0},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			t.Parallel()
			frames := goodRemoteProbeFrames()
			frames.hello = fmt.Sprintf(`{"type":"hello",%s,"serverID":"%s","build":"fixture"}`, fixture.hello, testRemoteEpoch) + "\n"
			dir, err := os.MkdirTemp("/tmp", "ibudo-probe-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(dir) })
			socket := filepath.Join(dir, "s")
			serveFakeRemoteProbe(t, socket, func() remoteProbeFrames { return frames })
			probe, code := probeRemoteServer(t.Context(), remoteProbeDeadline, dialUnix(socket))
			if code != fixture.code {
				t.Fatalf("probe code = %q, want %q", code, fixture.code)
			}
			if code != "" {
				if probe != (Probe{}) {
					t.Fatalf("failed probe returned %+v", probe)
				}
				return
			}
			if probe.MinimumProtocolVersion != fixture.minimum || probe.ProtocolVersion != fixture.top {
				t.Fatalf("range = [%d, %d], want [%d, %d]", probe.MinimumProtocolVersion, probe.ProtocolVersion, fixture.minimum, fixture.top)
			}
		})
	}
}
