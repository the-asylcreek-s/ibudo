package server

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/sshprofile"
)

func writeRelaySSHShim(t *testing.T, script string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "ssh-shim")
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"+script+"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	return path
}

func pinRelaySSH(t *testing.T, s *server, script string) {
	t.Helper()
	s.relaySSHExecutable = writeRelaySSHShim(t, script)
}

func addConnectedSSHPane(t *testing.T, s *server, paneID string) (*sshConnection, string) {
	t.Helper()
	dir := t.TempDir()
	c := &sshConnection{
		snapshot: &sshConnectionSnapshot{
			PaneID: paneID,
			State:  sshConnected,
			Resource: sshConnectionResource{
				ConnectionID: "conn-" + paneID,
				TerminalID:   "term-" + paneID,
			},
		},
		profile:   sshprofile.Profile{Address: "fake.example"},
		directory: dir,
	}
	s.mu.Lock()
	if s.sshConnections == nil {
		s.sshConnections = make(map[string]*sshConnection)
	}
	s.sshConnections[c.snapshot.Resource.ConnectionID] = c
	s.mu.Unlock()
	return c, dir
}

func sshRelayRequest(paneID, host string, port int) request {
	return request{Op: "relay", Target: &relayTarget{Kind: "ssh", PaneID: paneID, Host: host, Port: port}}
}

func TestRelaySSHArgv(t *testing.T) {
	capture := filepath.Join(t.TempDir(), "argv")
	envCapture := filepath.Join(t.TempDir(), "env")
	t.Setenv("SSH_AUTH_SOCK", "/tmp/must-not-leak.sock")
	s := testServer(t)
	pinRelaySSH(t, s, `printf '%s\n' "$@" > `+sshprofile.ShellQuote(capture)+`
printf '%s' "${SSH_AUTH_SOCK:-}" > `+sshprofile.ShellQuote(envCapture)+`
exec cat`)
	_, dir := addConnectedSSHPane(t, s, "ssh-pane-1")

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("ssh-pane-1", "127.0.0.1", 4321))
	c.kind(t, "relay")
	c.conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := c.conn.Write([]byte("ok")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, 2)
	if _, err := io.ReadFull(c.conn, got); err != nil || string(got) != "ok" {
		t.Fatalf("echo = %q, %v", got, err)
	}
	c.conn.Close()

	argvRaw, err := os.ReadFile(capture)
	if err != nil {
		t.Fatal(err)
	}
	args := strings.Split(strings.TrimSpace(string(argvRaw)), "\n")
	wantSubseqs := [][]string{
		{"-W", "127.0.0.1:4321"},
		{"-o", "ControlPath=" + filepath.Join(dir, "s")},
		{"-o", "BatchMode=yes"},
		{"-o", "LogLevel=ERROR"},
	}
	for _, pair := range wantSubseqs {
		found := false
		for i := 0; i+1 < len(args); i++ {
			if args[i] == pair[0] && args[i+1] == pair[1] {
				found = true
				break
			}
		}
		if !found {
			t.Fatalf("missing %v in argv %v", pair, args)
		}
	}
	if !slices.Contains(args, "-T") {
		t.Fatalf("missing -T in argv %v", args)
	}
	envRaw, err := os.ReadFile(envCapture)
	if err != nil {
		t.Fatal(err)
	}
	if len(envRaw) != 0 {
		t.Fatalf("SSH_AUTH_SOCK leaked: %q", envRaw)
	}
}

func TestRelaySSHRefused(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	pinRelaySSH(t, s, `echo "Master refused stdio forwarding request: secret-stderr" >&2; exit 255`)
	addConnectedSSHPane(t, s, "ssh-pane-1")

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("ssh-pane-1", "localhost", 3000))
	c.kind(t, "relay")
	c.conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.WriteString(c.conn, "GET / HTTP/1.1\r\n\r\n"); err != nil {
		t.Fatal(err)
	}
	expectBadGateway(t, c.conn, 3000)
}

// expectBadGateway reads conn to its end and requires exactly the whole 502.
func expectBadGateway(t *testing.T, conn io.Reader, port int) {
	t.Helper()
	reply, err := io.ReadAll(conn)
	if err != nil {
		t.Fatalf("read %q: %v", reply, err)
	}
	var want bytes.Buffer
	writeRelaySSHBadGateway(&want, port)
	if string(reply) != want.String() {
		t.Fatalf("reply = %q", reply)
	}
}

// net.Pipe cannot half-close or buffer, so these two run over a real Unix socket.
func openRelaySSHSocket(t *testing.T, script string) (*net.UnixConn, *bufio.Reader) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "relay")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	listener, err := net.Listen("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	s := testServer(t)
	pinRelaySSH(t, s, script)
	addConnectedSSHPane(t, s, "ssh-pane-1")
	go func() {
		if conn, err := listener.Accept(); err == nil {
			s.handle(conn)
		}
	}()
	client, err := net.Dial("unix", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	client.SetDeadline(time.Now().Add(5 * time.Second))
	if err := json.NewEncoder(client).Encode(sshRelayRequest("ssh-pane-1", "localhost", 3000)); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(client)
	var reply event
	if line, err := reader.ReadBytes('\n'); err != nil || json.Unmarshal(line, &reply) != nil || reply.Type != "relay" {
		t.Fatalf("reply = %q, %v", line, err)
	}
	return client.(*net.UnixConn), reader
}

func TestRelaySSHUnusedConnectionGetsNoReply(t *testing.T) {
	t.Parallel()
	client, reader := openRelaySSHSocket(t, `exit 255`)
	client.CloseWrite()
	if got, err := io.ReadAll(reader); err != nil || len(got) != 0 {
		t.Fatalf("read %q, %v", got, err)
	}
}

func TestRelaySSHRefusedWhileClientStillSending(t *testing.T) {
	t.Parallel()
	client, reader := openRelaySSHSocket(t, `exit 255`)
	sending := make(chan struct{})
	go func() {
		defer close(sending)
		chunk := make([]byte, 64<<10)
		for {
			if _, err := client.Write(chunk); err != nil {
				return
			}
		}
	}()
	expectBadGateway(t, reader, 3000)
	client.Close()
	<-sending
}

func TestRelaySSHClosesWhenSSHEnds(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	pinRelaySSH(t, s, `sleep 0.15`)
	addConnectedSSHPane(t, s, "ssh-pane-1")

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("ssh-pane-1", "127.0.0.1", 3000))
	c.kind(t, "relay")
	c.conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := c.conn.Write([]byte("x")); err != nil {
		t.Fatal(err)
	}
	if _, err := io.ReadAll(c.conn); err != nil {
		t.Fatalf("connection not closed: %v", err)
	}
}

// pumpEndedSSH relays a client to a process that runs script and has already exited.
func pumpEndedSSH(t *testing.T, script string, drain time.Duration) (client net.Conn, pumped chan struct{}) {
	t.Helper()
	dir, err := os.MkdirTemp("/tmp", "relay")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	listener, err := net.Listen("unix", filepath.Join(dir, "s"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	client, err = net.Dial("unix", listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { client.Close() })
	client.SetDeadline(time.Now().Add(5 * time.Second))
	conn, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	p, err := startSSHHelperCommand(context.Background(), exec.Command("/bin/sh", "-c", script))
	if err != nil {
		t.Fatal(err)
	}
	pumped = make(chan struct{})
	go func() {
		defer close(pumped)
		pumpProcess(conn, p, 3000, drain)
	}()
	<-p.done
	return client, pumped
}

func TestRelaySSHEndsAfterSSHWhateverTheClientDoes(t *testing.T) {
	t.Parallel()
	for _, sending := range []bool{false, true} {
		t.Run(fmt.Sprintf("sending=%t", sending), func(t *testing.T) {
			t.Parallel()
			client, pumped := pumpEndedSSH(t, "printf hi", 20*time.Millisecond)
			reply, err := io.ReadAll(client)
			if err != nil || string(reply) != "hi" {
				t.Fatalf("read %q, %v", reply, err)
			}
			for sending && err == nil {
				_, err = client.Write([]byte("more"))
			}
			select {
			case <-pumped:
			case <-time.After(5 * time.Second):
				t.Fatal("the relay stayed open after ssh ended")
			}
		})
	}
}

func TestRelaySSHDeliversEverythingToASlowReader(t *testing.T) {
	t.Parallel()
	const size = 60_000 // fits the output pipe, so the process exits before the client reads
	drain := 20 * time.Millisecond
	client, pumped := pumpEndedSSH(t, fmt.Sprintf("printf %%0%dd 0", size), drain)
	if _, err := client.Write([]byte("more")); err != nil {
		t.Fatal(err)
	}
	time.Sleep(3 * drain)
	if reply, err := io.ReadAll(client); err != nil || len(reply) != size {
		t.Fatalf("read %d of %d bytes, %v", len(reply), size, err)
	}
	<-pumped
}

func TestRelaySSHRefusesStaleTargets(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	pinRelaySSH(t, s, `exec cat`)
	addConnectedSSHPane(t, s, "connected")

	disconnected, _ := addConnectedSSHPane(t, s, "disconnected")
	disconnected.snapshot.State = sshDisconnected

	closedConn, _ := addConnectedSSHPane(t, s, "closed")
	closedConn.snapshot.Closed = true

	noDir, _ := addConnectedSSHPane(t, s, "no-dir")
	noDir.directory = ""

	for _, tc := range []struct {
		name string
		req  request
		code string
	}{
		{"empty paneID", sshRelayRequest("", "localhost", 3000), "relay_invalid"},
		{"no connection", sshRelayRequest("missing", "localhost", 3000), "relay_no_connection"},
		{"not connected", sshRelayRequest("disconnected", "localhost", 3000), "relay_no_connection"},
		{"closed pane", sshRelayRequest("closed", "localhost", 3000), "relay_no_connection"},
		{"no directory", sshRelayRequest("no-dir", "localhost", 3000), "relay_no_connection"},
		{"bad host", sshRelayRequest("connected", "example.com", 3000), "relay_refused"},
		{"bad port zero", sshRelayRequest("connected", "localhost", 0), "relay_invalid"},
		{"bad port high", sshRelayRequest("connected", "localhost", 70000), "relay_invalid"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			c := connectTest(t, s)
			c.send(t, tc.req)
			c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
			var e event
			if err := c.decoder.Decode(&e); err != nil {
				t.Fatal(err)
			}
			if e.Type != "error" || e.Code != tc.code || e.Message == "" {
				t.Fatalf("reply = %+v, want error %s", e, tc.code)
			}
			expectClosed(t, c)
		})
	}
}

func TestRelaySSHBusy(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	pinRelaySSH(t, s, `exec cat`)
	conn, _ := addConnectedSSHPane(t, s, "busy-pane")
	s.mu.Lock()
	conn.relays = relaySSHMaxPerConnection
	s.mu.Unlock()

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("busy-pane", "127.0.0.1", 3000))
	c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var e event
	if err := c.decoder.Decode(&e); err != nil {
		t.Fatal(err)
	}
	if e.Type != "error" || e.Code != "relay_busy" {
		t.Fatalf("reply = %+v, want relay_busy", e)
	}
	expectClosed(t, c)
}
