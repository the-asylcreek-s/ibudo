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

func goodRemoteProbeFrames() remoteProbeFrames {
	return remoteProbeFrames{
		hello: fmt.Sprintf(`{"type":"hello","protocolVersion":%d,"serverID":"%s","build":"fixture"}`, protocolVersion, testRemoteEpoch) + "\n",
		info: `{"type":"service","service":{"version":1,"id":"remote-probe","identity":{"serverID":"` + testRemoteInstallation +
			`","epoch":"` + testRemoteEpoch + `"},"result":{"hostname":"fixture","os":"darwin","methods":["server.info"],"directOwnerGUI":false}}}` + "\n",
	}
}

func TestRemoteServerProbe(t *testing.T) {
	good := goodRemoteProbeFrames()
	for _, fixture := range []struct {
		name, code string
		frames     remoteProbeFrames
	}{
		{"compatible", "", good},
		{"terminal version", "version_mismatch", remoteProbeFrames{strings.Replace(good.hello, fmt.Sprintf(":%d,", protocolVersion), ":999,", 1), good.info}},
		{"changed epoch", remoteProbeEpochChanged, remoteProbeFrames{good.hello, strings.Replace(good.info, testRemoteEpoch, strings.Repeat("f", 32), 1)}},
		{"direct owner", "ssh_failed", remoteProbeFrames{good.hello, strings.Replace(good.info, ":false", ":true", 1)}},
		{"wrong request", "ssh_failed", remoteProbeFrames{good.hello, strings.Replace(good.info, "remote-probe", "other-request", 1)}},
		{"not a Mac", "ssh_failed", remoteProbeFrames{good.hello, strings.Replace(good.info, "darwin", "linux", 1)}},
		{"unframed hello", "ssh_failed", remoteProbeFrames{strings.TrimSuffix(good.hello, "\n"), good.info}},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			dir, err := os.MkdirTemp("/tmp", "ibudo-probe-")
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { _ = os.RemoveAll(dir) })
			socket := filepath.Join(dir, "s")
			serveFakeRemoteProbe(t, socket, func() bool { return true }, fixture.frames)
			probe, code := probeRemoteServer(t.Context(), socket)
			if code != fixture.code {
				t.Fatalf("probe code = %q, want %q", code, fixture.code)
			}
			if code == "" && (probe.InstallationID != testRemoteInstallation || probe.Epoch != testRemoteEpoch ||
				probe.Hostname != "fixture" || probe.ProtocolVersion != protocolVersion || probe.Build != "fixture") {
				t.Fatalf("unexpected probe: %+v", probe)
			}
		})
	}
}

func serveFakeRemoteProbe(t *testing.T, socket string, active func() bool, frames remoteProbeFrames) {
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
				if err != nil || !active() {
					return
				}
				switch {
				case line == "{\"op\":\"hello\"}\n":
					_, _ = fmt.Fprint(conn, frames.hello)
				case strings.Contains(line, `"method":"server.info"`):
					_, _ = fmt.Fprint(conn, frames.info)
				}
			}()
		}
	}()
}
