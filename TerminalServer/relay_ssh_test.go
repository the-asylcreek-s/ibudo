package main

import (
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

func writeRelaySSHShim(t *testing.T, script string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "ssh-shim")
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"+script+"\n"), 0o700); err != nil {
		t.Fatal(err)
	}
	return path
}

func pinRelaySSH(t *testing.T, script string, grace time.Duration) {
	t.Helper()
	prevExec, prevGrace := relaySSHExecutable, relaySSHGrace
	t.Cleanup(func() {
		relaySSHExecutable = prevExec
		relaySSHGrace = prevGrace
	})
	relaySSHExecutable = writeRelaySSHShim(t, script)
	relaySSHGrace = grace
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
		profile:   sshProfile{Address: "fake.example"},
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
	pinRelaySSH(t, `printf '%s\n' "$@" > `+sshShellQuote(capture)+`
printf '%s' "${SSH_AUTH_SOCK:-}" > `+sshShellQuote(envCapture)+`
exec cat`, 50*time.Millisecond)

	s := testServer(t)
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

func TestRelaySSHCarriesBytes(t *testing.T) {
	pinRelaySSH(t, `exec cat`, 50*time.Millisecond)
	s := testServer(t)
	addConnectedSSHPane(t, s, "ssh-pane-1")

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("ssh-pane-1", "localhost", 3000))
	c.kind(t, "relay")
	c.conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := c.conn.Write([]byte("hello-ssh-relay")); err != nil {
		t.Fatal(err)
	}
	got := make([]byte, len("hello-ssh-relay"))
	if _, err := io.ReadFull(c.conn, got); err != nil || string(got) != "hello-ssh-relay" {
		t.Fatalf("echo = %q, %v", got, err)
	}
}

func TestRelaySSHRefused(t *testing.T) {
	pinRelaySSH(t, `echo "Master refused stdio forwarding request: secret-stderr" >&2; exit 255`, 2*time.Second)
	s := testServer(t)
	addConnectedSSHPane(t, s, "ssh-pane-1")

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("ssh-pane-1", "localhost", 3000))
	c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var e event
	if err := c.decoder.Decode(&e); err != nil {
		t.Fatal(err)
	}
	if e.Type != "error" || e.Code != "relay_forward_failed" || e.Message == "" {
		t.Fatalf("reply = %+v, want relay_forward_failed", e)
	}
	if strings.Contains(e.Message, "secret-stderr") || strings.Contains(e.Message, "Master refused") {
		t.Fatalf("stderr leaked into error message: %q", e.Message)
	}
	expectClosed(t, c)
}

func TestRelaySSHClosesWhenSSHEnds(t *testing.T) {
	pinRelaySSH(t, `sleep 0.15`, 50*time.Millisecond)
	s := testServer(t)
	addConnectedSSHPane(t, s, "ssh-pane-1")

	c := connectTest(t, s)
	c.send(t, sshRelayRequest("ssh-pane-1", "127.0.0.1", 3000))
	c.kind(t, "relay")
	expectClosed(t, c)
}

func TestRelaySSHRefusesStaleTargets(t *testing.T) {
	pinRelaySSH(t, `exec cat`, 50*time.Millisecond)
	s := testServer(t)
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
	pinRelaySSH(t, `exec cat`, 50*time.Millisecond)
	s := testServer(t)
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

func TestRelaySSHOpenedPortSkipsGrace(t *testing.T) {
	const grace = 300 * time.Millisecond
	pinRelaySSH(t, `exec cat`, grace)
	s := testServer(t)
	addConnectedSSHPane(t, s, "ssh-pane-1")

	start1 := time.Now()
	c1 := connectTest(t, s)
	c1.send(t, sshRelayRequest("ssh-pane-1", "127.0.0.1", 3000))
	c1.kind(t, "relay")
	firstElapsed := time.Since(start1)
	c1.conn.Close()
	if firstElapsed < grace-20*time.Millisecond {
		t.Fatalf("first stream did not wait grace: %v < %v", firstElapsed, grace)
	}

	start2 := time.Now()
	c2 := connectTest(t, s)
	c2.send(t, sshRelayRequest("ssh-pane-1", "127.0.0.1", 3000))
	c2.kind(t, "relay")
	secondElapsed := time.Since(start2)
	c2.conn.Close()
	if secondElapsed >= grace/2 {
		t.Fatalf("second stream waited grace: %v >= %v", secondElapsed, grace/2)
	}
}

func TestRelaySSHEmptyCachedOpenRestoresGrace(t *testing.T) {
	refused := sshShellQuote(filepath.Join(t.TempDir(), "refused"))
	pinRelaySSH(t, `[ ! -f `+refused+` ] || exit 255
read -r input || exit 0
if [ "$input" = refuse ]; then
	: > `+refused+`
	exit 255
fi
printf 'ok'`, 300*time.Millisecond)
	s := testServer(t)
	pane, _ := addConnectedSSHPane(t, s, "ssh-pane-1")
	const port = 3000

	open := func() *wireClient {
		c := connectTest(t, s)
		c.conn.SetDeadline(time.Now().Add(5 * time.Second))
		c.send(t, sshRelayRequest("ssh-pane-1", "localhost", port))
		return c
	}
	for range 2 {
		c := open()
		c.kind(t, "relay")
		if _, err := io.WriteString(c.conn, "echo\n"); err != nil {
			t.Fatal(err)
		}
		got := make([]byte, 2)
		if _, err := io.ReadFull(c.conn, got); err != nil || string(got) != "ok" {
			t.Fatalf("output = %q, %v", got, err)
		}
		expectClosed(t, c)
		c.conn.Close()
		s.mu.Lock()
		cached := pane.relayOpened[port]
		s.mu.Unlock()
		if !cached {
			t.Fatal("relay that carried bytes cleared the cached port")
		}
	}

	// A browser's unused connection: the client leaves first and nothing comes back.
	unused := open()
	unused.kind(t, "relay")
	unused.conn.Close()
	for deadline := time.Now().Add(5 * time.Second); ; time.Sleep(5 * time.Millisecond) {
		s.mu.Lock()
		running, cached := pane.relays, pane.relayOpened[port]
		s.mu.Unlock()
		if running == 0 {
			if !cached {
				t.Fatal("an unused connection cleared the cached port")
			}
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("the unused relay did not end")
		}
	}

	c := open()
	c.kind(t, "relay")
	if _, err := io.WriteString(c.conn, "refuse\n"); err != nil {
		t.Fatal(err)
	}
	expectClosed(t, c)
	c.conn.Close()

	var failed event
	if err := open().decoder.Decode(&failed); err != nil {
		t.Fatal(err)
	}
	if failed.Type != "error" || failed.Code != "relay_forward_failed" {
		t.Fatalf("reply = %+v, want relay_forward_failed", failed)
	}
}
