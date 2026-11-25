package main

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

type remoteProbeFrames struct{ hello, info string }

type remoteProbeFixture struct {
	name, code string
	frames     remoteProbeFrames
}

func goodRemoteProbeFrames() remoteProbeFrames {
	return versionedRemoteProbeFrames(protocolVersion, hostProtocolVersion)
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
	{"terminal viewer lower", remoteViewerVersionLower, protocolVersion + 1, hostProtocolVersion},
	{"terminal remote lower", remoteServerVersionLower, protocolVersion - 1, hostProtocolVersion},
	{"host viewer lower", remoteViewerVersionLower, protocolVersion, hostProtocolVersion + 1},
	{"host remote lower", remoteServerVersionLower, protocolVersion, hostProtocolVersion - 1},
}

func TestRemoteServerProbe(t *testing.T) {
	good := goodRemoteProbeFrames()
	fixtures := []remoteProbeFixture{
		{"compatible", "", good},
		{"device kind", "", remoteProbeFrames{good.hello,
			strings.Replace(good.info, `"hostname":"fixture"`, `"hostname":"fixture","deviceKind":"studio"`, 1)}},
		{"terminal takes precedence", remoteServerVersionLower, versionedRemoteProbeFrames(protocolVersion-1, hostProtocolVersion+1)},
		{"host error envelope", remoteViewerVersionLower, remoteProbeFrames{good.hello, fmt.Sprintf(
			`{"type":"service","service":{"version":%d,"id":"remote-probe","error":{"code":"incompatible"}}}`+"\n", hostProtocolVersion+1)}},
		{"host wrong request with different version", "ssh_failed", remoteProbeFrames{good.hello,
			strings.Replace(versionedRemoteProbeFrames(protocolVersion, hostProtocolVersion+1).info, "remote-probe", "wrong", 1)}},
		{"missing host version", "ssh_failed", remoteProbeFrames{good.hello,
			strings.Replace(good.info, fmt.Sprintf(`"version":%d,`, hostProtocolVersion), "", 1)}},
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
			probe, code := probeRemoteServer(t.Context(), socket)
			if code != fixture.code {
				t.Fatalf("probe code = %q, want %q", code, fixture.code)
			}
			if code == "" && (probe.InstallationID != testRemoteInstallation || probe.Epoch != testRemoteEpoch ||
				probe.Hostname != "fixture" || probe.ProtocolVersion != protocolVersion || probe.Build != "fixture") {
				t.Fatalf("unexpected probe: %+v", probe)
			}
			if code == "" {
				wantKind := ""
				if fixture.name == "device kind" {
					wantKind = "studio"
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
					strings.Contains(line, fmt.Sprintf(`"version":%d,`, hostProtocolVersion)):
					_, _ = fmt.Fprint(conn, frames.info)
				}
			}()
		}
	}()
}
