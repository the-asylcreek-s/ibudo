package server

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"ibudo-remote/internal/protocol"
	"ibudo-remote/internal/remotecwd"
	"ibudo-remote/internal/remotetool"
	"io"
	"net"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

// ptySpawn runs its arguments on a pseudo-terminal. Ending the copy loop at end-of-file keeps
// Xcode's Python 3.9, the stock python3 on macOS, from blocking forever in select([]).
const ptySpawn = `import os, pty, sys
def read(fd):
    data = os.read(fd, 1024)
    if not data:
        raise OSError
    return data
pty.spawn(sys.argv[1:], read)`

func TestToolIngressAuthenticatesPublishesAndRejectsRawRelay(t *testing.T) {
	t.Parallel()
	base, err := os.MkdirTemp("/tmp", "ibudo-tool-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	home := t.TempDir()
	input, writer := io.Pipe()
	output, reader := io.Pipe()
	defer writer.Close()
	defer output.Close()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(reader, input, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, RemoteCWDNamespace: remotecwd.DefaultNamespace(home), IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, writer)
	stdio := bufio.NewReader(output)
	stdio.ReadBytes('\n')
	socket := <-ready
	channel := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	send := func(id string, payload any) {
		data, _ := json.Marshal(payload)
		line, _ := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: id, MessageKind: protocol.RequestKind, Payload: data})
		if _, err := writer.Write(line); err != nil {
			t.Fatal(err)
		}
	}
	send("cwd", map[string]any{"method": "control.configure_remote_cwd", "channel": channel})
	stdio.ReadBytes('\n')
	send("tools", remotetool.Configuration{Method: "control.configure_remote_tools", Address: remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"}, Channel: channel})
	for i := 0; i < 2; i++ {
		if _, err := stdio.ReadBytes('\n'); err != nil {
			t.Fatal(err)
		}
	}
	stalled := []net.Conn{}
	parsed, _ := remotecwd.ParseChannel(channel)
	for i := 0; i < maximumIngressConnections; i++ {
		c, err := net.Dial("unix", socket)
		if err != nil {
			t.Fatal(err)
		}
		json.NewEncoder(c).Encode(remotetool.Hello{ProtocolVersion: 1, ToolBridge: true, Locator: parsed.LocatorHex(), ClientChallenge: make([]byte, 32)})
		c.SetReadDeadline(time.Now().Add(2 * time.Second))
		if _, err := bufio.NewReader(c).ReadBytes('\n'); err != nil {
			t.Fatal(err)
		}
		stalled = append(stalled, c)
	}
	for _, c := range stalled {
		if _, err := c.Read(make([]byte, 1)); err == nil {
			t.Fatal("stalled authenticated submission survived")
		}
		c.Close()
	}
	raw, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	json.NewEncoder(raw).Encode(map[string]any{"protocolVersion": 1, "channel": "remote_tool"})
	raw.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := raw.Read(make([]byte, 1)); err == nil {
		t.Fatal("raw ingress accepted")
	}
	raw.Close()
	derived, _ := remotetool.DeriveChannel(channel)
	cwd := "/remote"
	request := remotetool.Request{Method: "tool.register", Address: remotetool.Address{ToolKind: "nvim", ToolInstanceID: "instance", ToolGeneration: 1}, CWD: &cwd, RPCPath: "/tmp/nvim.sock", ProcessID: os.Getpid()}
	receipt := make(chan error, 1)
	go func() { _, err := remotetool.Send(home, derived, request); receipt <- err }()
	line, err := stdio.ReadBytes('\n')
	if err != nil || !bytes.Contains(line, []byte("tool-snapshot-")) {
		t.Fatalf("snapshot missing: %s %v", line, err)
	}
	if err := <-receipt; err != nil {
		t.Fatal(err)
	}
	shutdownPrimary(t, writer, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(socket); !os.IsNotExist(err) {
		t.Fatal("socket survived shutdown")
	}
}
func TestToolSnapshotFloodLeavesCWDAdmission(t *testing.T) {
	t.Parallel()
	scheduler := &outboundScheduler{queues: map[protocol.Channel]*itemRing{}, frames: map[protocol.Channel]int{}, bytes: map[protocol.Channel]int{}, wake: make(chan struct{}, 1)}
	for i := 0; i < 1000; i++ {
		_, err := scheduler.enqueueToolSnapshot(protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "snapshot", MessageKind: protocol.EventKind, Payload: []byte(`{}`)})
		if err != nil {
			t.Fatal(err)
		}
	}
	if scheduler.totalFrames != 1 {
		t.Fatalf("unbounded snapshots %d", scheduler.totalFrames)
	}
	_, err := scheduler.enqueueCWD(protocol.Frame{ProtocolVersion: 1, Channel: protocol.RemoteToolChannel, RequestID: "cwd", MessageKind: protocol.EventKind, Payload: []byte(`{}`)}, 1)
	if err != nil {
		t.Fatal(err)
	}
}

func TestSilentIngressFloodReleasesCapacity(t *testing.T) {
	t.Parallel()
	base, err := os.MkdirTemp("/tmp", "ibudo-tool-deadline-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	input, writer := io.Pipe()
	output, reader := io.Pipe()
	defer writer.Close()
	defer output.Close()
	ready := make(chan string, 1)
	done := make(chan error, 1)
	go func() {
		done <- Serve(reader, input, Options{Transport: protocol.Primary, Platform: "darwin-arm64", BuildDigest: strings.Repeat("a", 64), IngressBase: base, IngressHandshakeTimeout: 25 * time.Millisecond, IngressReady: func(path string) { ready <- path }})
	}()
	writeClientHello(t, writer)
	stdio := bufio.NewReader(output)
	stdio.ReadBytes('\n')
	socket := <-ready
	connections := []net.Conn{}
	for i := 0; i < maximumIngressConnections; i++ {
		c, err := net.Dial("unix", socket)
		if err != nil {
			t.Fatal(err)
		}
		connections = append(connections, c)
	}
	for _, c := range connections {
		c.SetReadDeadline(time.Now().Add(time.Second))
		if _, err := c.Read(make([]byte, 1)); err == nil {
			t.Fatal("silent handshake survived")
		}
		c.Close()
	}
	fresh, err := net.Dial("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer fresh.Close()
	fresh.SetReadDeadline(time.Now().Add(time.Second))
	json.NewEncoder(fresh).Encode(map[string]any{"protocolVersion": 1, "channel": "remote_tool"})
	if _, err := fresh.Read(make([]byte, 1)); err == nil {
		t.Fatal("raw ingress survived")
	}
	shutdownPrimary(t, writer, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestToolSnapshotRedeliveredAfterQueueDrains(t *testing.T) {
	t.Parallel()
	output := newGatedWriter()
	writer := newOutboundScheduler(output)
	defer writer.close()
	for i := 0; i < maximumOutboundFramesPerChannel; i++ { // the first is held in the blocked write
		if _, err := writer.enqueue(testOutboundFrame("fill-"+strconv.Itoa(i), protocol.RemoteToolChannel)); err != nil {
			t.Fatal(err)
		}
	}
	bridge := &ingressBridge{writer: writer}
	service := remotetool.New(bridge.enqueueRemoteToolSnapshot)
	defer service.Close()
	address := remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"}
	channel := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	if err := service.Configure(remotetool.Configuration{Address: address, Channel: channel}); err != nil {
		t.Fatal(err)
	}
	if _, err := service.RegisterOwned(remotetool.Request{Method: "tool.register", Address: remotetool.Address{SessionAddress: address, ToolKind: "nvim", ToolInstanceID: "editor", ToolGeneration: 1}, ProcessID: os.Getpid(), RPCPath: "/remote/nvim.sock"}, nil); err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(output.bytes(), []byte("tool-snapshot-")) {
		t.Fatal("snapshot written past a full queue")
	}
	want, _ := service.Observation()
	if len(want.Registrations) != 1 {
		t.Fatalf("full queue dropped the registration: %+v", want)
	}
	close(output.release)
	deadline := time.Now().Add(2 * time.Second)
	for time.Now().Before(deadline) {
		for _, line := range bytes.Split(output.bytes(), []byte{'\n'}) {
			frame, err := protocol.DecodeFrameLine(append(line, '\n'), protocol.Primary)
			var snapshot remotetool.Snapshot
			if err == nil && strings.HasPrefix(frame.RequestID, "tool-snapshot-") && json.Unmarshal(frame.Payload, &snapshot) == nil && snapshot.Revision == want.Revision {
				return
			}
		}
		time.Sleep(2 * time.Millisecond)
	}
	t.Fatalf("latest snapshot never delivered: %s", output.bytes())
}
