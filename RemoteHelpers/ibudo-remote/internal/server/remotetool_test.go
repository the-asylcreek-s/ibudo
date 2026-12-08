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
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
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
	scheduler := &outboundScheduler{queues: map[protocol.Channel][]outboundItem{}, frames: map[protocol.Channel]int{}, bytes: map[protocol.Channel]int{}, wake: make(chan struct{}, 1)}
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

func TestCanonicalNvimPluginRegistersThroughRemoteAdapter(t *testing.T) {
	if _, err := exec.LookPath("nvim"); err != nil {
		t.Skip("nvim unavailable")
	}
	binary := filepath.Join(t.TempDir(), "helper")
	build := exec.Command("go", "build", "-o", binary, "../../cmd/ibudo-remote")
	if output, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build: %s %v", output, err)
	}
	t.Run("headless", func(t *testing.T) { testCanonicalNvimPlugin(t, binary, false) })
	t.Run("terminal_ui", func(t *testing.T) { testCanonicalNvimPlugin(t, binary, true) })
}
func testCanonicalNvimPlugin(t *testing.T, binary string, terminalUI bool) {
	base, err := os.MkdirTemp("/tmp", "ibudo-adapter-live-")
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
	<-ready
	channel := "v1." + base64.RawURLEncoding.EncodeToString(make([]byte, 32)) + "." + base64.RawURLEncoding.EncodeToString(make([]byte, 16))
	send := func(id string, value any) {
		data, _ := json.Marshal(value)
		line, _ := protocol.EncodeFrameLine(protocol.Frame{ProtocolVersion: 1, Channel: protocol.ControlChannel, RequestID: id, MessageKind: protocol.RequestKind, Payload: data})
		writer.Write(line)
	}
	send("cwd", map[string]any{"method": "control.configure_remote_cwd", "channel": channel})
	stdio.ReadBytes('\n')
	send("tools", remotetool.Configuration{Method: "control.configure_remote_tools", Address: remotetool.SessionAddress{RemoteCapabilitySessionID: "session", PaneContentID: "pane", ConnectionGeneration: "generation"}, Channel: channel})
	stdio.ReadBytes('\n')
	stdio.ReadBytes('\n')
	derived, _ := remotetool.DeriveChannel(channel)
	channelFile, err := remotetool.PublishChannelFile(home, derived)
	if err != nil {
		t.Fatal(err)
	}
	plugin, _ := filepath.Abs("../../../../Ibudo/tool-integrations/ibudo.nvim")
	nvim := exec.Command("nvim", "--headless", "--clean", "--cmd", "lua vim.opt.rtp:append(vim.env.IBUDO_TEST_PLUGIN)")
	// The headless fixture must not inherit the runner's foreground terminal.
	nvim.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if terminalUI {
		if _, err := exec.LookPath("python3"); err != nil {
			t.Skip("python3 unavailable")
		}
		nvim = exec.Command("python3", "-c", ptySpawn, "nvim", "--clean", "--cmd", "lua vim.opt.rtp:append(vim.env.IBUDO_TEST_PLUGIN)")
	}

	nvim.Env = append(os.Environ(), "HOME="+home, "IBUDO_REMOTE_TOOL_HELPER="+binary, "IBUDO_REMOTE_TOOL_CHANNEL=", "IBUDO_REMOTE_TOOL_CHANNEL_FILE="+channelFile, "IBUDO_TEST_PLUGIN="+plugin, "TERM=xterm-256color", "IBUDO_SOCKET_PATH=/invalid-local-socket", "TMUX_PANE=")
	stdin, _ := nvim.StdinPipe()
	if err := nvim.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if terminalUI {
			stdin.Write([]byte("\x1b:qa!\r"))
		}
		stdin.Close()
		done := make(chan error, 1)
		go func() { done <- nvim.Wait() }()
		select {
		case <-done:
		case <-time.After(time.Second):
			nvim.Process.Kill()
			<-done
		}
	}()
	snapshotLine := make(chan []byte, 1)
	go func() { line, _ := stdio.ReadBytes('\n'); snapshotLine <- line }()
	select {
	case line := <-snapshotLine:
		frame, err := protocol.DecodeFrameLine(line, protocol.Primary)
		if err != nil {
			t.Fatal(err)
		}
		var snapshot remotetool.Snapshot
		if json.Unmarshal(frame.Payload, &snapshot) != nil || len(snapshot.Registrations) != 1 || snapshot.Registrations[0].Address.ToolKind != "nvim" {
			t.Fatalf("missing registration: %s", frame.Payload)
		}
		if snapshot.Registrations[0].IsCurrent != terminalUI {
			t.Fatalf("foreground mismatch: terminal=%v current=%v", terminalUI, snapshot.Registrations[0].IsCurrent)
		}

	case <-time.After(10 * time.Second):
		t.Fatal("remote plugin did not register")
	}
	shutdownPrimary(t, writer, stdio)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}
