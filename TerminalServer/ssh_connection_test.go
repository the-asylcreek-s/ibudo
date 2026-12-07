package main

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func testSSHConnectionSnapshot() *sshConnectionSnapshot {
	return &sshConnectionSnapshot{Resource: sshConnectionResource{
		Owner: hostapi.Identity{ServerID: "installation", Epoch: "epoch"}, ConnectionID: "11111111-2222-3333-4444-555555555555", Generation: "22222222-2222-3333-4444-555555555555", TerminalID: "ssh-test", ProfileID: "33333333-2222-3333-4444-555555555555", ProfileRevision: 7,
	}, State: sshAuthenticating}
}

func sshConnectionRequest(t *testing.T, h *hostServices, method string, ref managedTerminalReference) (sshConnectionSnapshot, string) {
	t.Helper()
	payload, _ := json.Marshal(ref)
	result, code := h.executeSSHConnections(context.Background(), method, payload)
	if code != "" {
		return sshConnectionSnapshot{}, code
	}
	return result.(sshConnectionSnapshot), ""
}

func waitSSHState(t *testing.T, h *hostServices, ref managedTerminalReference, state sshConnectionState) sshConnectionSnapshot {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for {
		snapshot, code := sshConnectionRequest(t, h, "ssh.connections.read", ref)
		if code != "" {
			t.Fatal(code)
		}
		if snapshot.State == state {
			return snapshot
		}
		if time.Now().After(deadline) {
			t.Fatalf("wanted %s, got %+v", state, snapshot)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func TestSSHOwnedPTYSurvivesZeroViewersAndDisconnectsExactGeneration(t *testing.T) {
	s := testServer(t)
	s.host = &hostServices{owner: s, identity: hostapi.Identity{ServerID: "installation", Epoch: "epoch"}, changed: make(chan struct{})}
	directory, err := os.MkdirTemp("/tmp", "ibudo-ssh-test-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(directory) })
	fake := filepath.Join(t.TempDir(), "ssh")
	// A controlled executable exercises the production owner script and real
	// PTY without contacting a host or replacing the production SSH executable.
	if err := os.WriteFile(fake, []byte(`#!/usr/bin/python3
import os, signal, socket, sys, time
args = sys.argv[1:]
if '-M' in args:
    print('AUTHENTICATE', flush=True)
    if sys.stdin.readline().strip() != 'authenticate': sys.exit(7)
    path = args[args.index('-S')+1]
    sock = socket.socket(socket.AF_UNIX)
    sock.bind(path)
    while True: time.sleep(1)
elif '-O' in args:
    sys.exit(0)
else:
    print('SESSION_READY', flush=True)
    for line in sys.stdin:
        if line.strip() == 'quit': break
        print('REPLY:'+line.strip(), flush=True)
`), 0700); err != nil {
		t.Fatal(err)
	}
	snapshot := testSSHConnectionSnapshot()
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	c := &sshConnection{snapshot: snapshot, directory: directory, cancel: cancel}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	s.sshConnections = map[string]*sshConnection{ref.ConnectionID: c}
	cmd := sshOwnerScript(fake, []string{"example.invalid"}, directory)
	cmd.Env, cmd.Dir, err = sshOwnerEnvironment()
	if err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	term, err := s.startTerminalLocked(request{TerminalID: snapshot.Resource.TerminalID}, 80, 24, cmd, &ref, nil)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	go s.observeSSHAuthentication(ctx, c, directory)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: snapshot.Resource.TerminalID, Managed: &ref}
	first, second := connectTest(t, s), connectTest(t, s)
	first.send(t, attach)
	first.kind(t, "snapshot")
	second.send(t, attach)
	second.kind(t, "snapshot")
	first.send(t, request{Op: "input", Data: []byte("authenticate\r")})
	first.output(t, "SESSION_READY")
	waitSSHState(t, s.host, ref, sshConnected)
	first.conn.Close()
	second.conn.Close()
	time.Sleep(100 * time.Millisecond)
	if err := syscall.Kill(term.pid, 0); err != nil {
		t.Fatal("owner died with viewers", err)
	}
	third := connectTest(t, s)
	third.send(t, attach)
	state := third.kind(t, "snapshot")
	if state.PID != term.pid {
		t.Fatal("new process on reattach")
	}
	third.send(t, request{Op: "input", Data: []byte("still-owned\r")})
	third.output(t, "REPLY:still-owned")
	stale := ref
	stale.Generation = "44444444-2222-3333-4444-555555555555"
	if _, code := sshConnectionRequest(t, s.host, "ssh.disconnect", stale); code != "stale_generation" {
		t.Fatal(code)
	}
	if _, code := sshConnectionRequest(t, s.host, "ssh.disconnect", ref); code != "" {
		t.Fatal(code)
	}
	waitSSHState(t, s.host, ref, sshDisconnected)
	if _, err := os.Stat(directory); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("private mux directory survived", err)
	}
	if _, code := sshConnectionRequest(t, s.host, "ssh.disconnect", ref); code != "" {
		t.Fatal("repeat disconnect failed", code)
	}
	term.mu.Lock()
	retained := term.emu != nil
	term.mu.Unlock()
	if !retained {
		t.Fatal("disconnect discarded terminal replay")
	}
	if _, code := sshConnectionRequest(t, s.host, "ssh.close", stale); code != "stale_generation" {
		t.Fatal(code)
	}
	if _, code := sshConnectionRequest(t, s.host, "ssh.close", ref); code != "" {
		t.Fatal(code)
	}
	term.mu.Lock()
	released := term.emu == nil && term.closed
	term.mu.Unlock()
	s.mu.Lock()
	retainedTombstone := s.managedLedger[term.id] != nil && s.terminals[term.id] == nil
	s.mu.Unlock()
	if !released || !retainedTombstone {
		t.Fatal("explicit close failed to release replay or preserve tombstone")
	}
	if _, code := sshConnectionRequest(t, s.host, "ssh.close", ref); code != "" {
		t.Fatal("repeat final close", code)
	}

}

func TestSSHManagedLedgerNeverRecreatesAfterRestart(t *testing.T) {
	s := testServer(t)
	snapshot := testSSHConnectionSnapshot()
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	if err := s.remember(snapshot.Resource.TerminalID); err != nil {
		t.Fatal(err)
	}
	replacement := &server{dir: s.dir, terminals: map[string]*terminal{}}
	if err := replacement.loadLedger(); err != nil {
		t.Fatal(err)
	}
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	for _, managed := range []*managedTerminalReference{nil, &ref} {
		if _, err := replacement.get(request{Backend: "ghostty", TerminalID: snapshot.Resource.TerminalID, Managed: managed, Recreate: true}, 80, 24); !errors.Is(err, errManagedTerminalUnavailable) {
			t.Fatal(err)
		}
	}
	if replacement.sshConnections[ref.ConnectionID].snapshot.State != sshLost || len(replacement.terminals) != 0 {
		t.Fatal("lost managed resource recreated")
	}
	client := connectTest(t, replacement)
	client.send(t, request{Op: "terminate", TerminalID: snapshot.Resource.TerminalID})
	client.kind(t, "missing")
	if replacement.managedLedger[snapshot.Resource.TerminalID] == nil || len(replacement.ledger) != 1 {
		t.Fatal("generic close removed managed tombstone")
	}
}

func TestSSHManagedLedgerDropsClosedRecordsAtRestart(t *testing.T) {
	s := testServer(t)
	open, closed := testSSHConnectionSnapshot(), testSSHConnectionSnapshot()
	closed.Resource.ConnectionID, closed.Resource.TerminalID = "99999999-2222-3333-4444-555555555555", "ssh-closed"
	closed.State, closed.Closed = sshDisconnected, true
	s.managedLedger = map[string]*sshConnectionSnapshot{open.Resource.TerminalID: open, closed.Resource.TerminalID: closed}
	for id := range s.managedLedger {
		if err := s.remember(id); err != nil {
			t.Fatal(err)
		}
	}
	replacement := &server{dir: s.dir, terminals: map[string]*terminal{}}
	if err := replacement.loadLedger(); err != nil {
		t.Fatal(err)
	}
	if len(replacement.ledger) != 1 || len(replacement.sshConnections) != 1 || replacement.managedLedger[open.Resource.TerminalID] == nil {
		t.Fatal("restart kept a closed record or dropped an open one")
	}
	data, err := os.ReadFile(replacement.ledgerPath())
	if err != nil || strings.Contains(string(data), closed.Resource.ConnectionID) {
		t.Fatal("closed record survived in the stored ledger", err)
	}
	// The dropped ID still names a managed resource, never a local shell.
	if _, err := replacement.get(request{Backend: "ghostty", TerminalID: closed.Resource.TerminalID, Recreate: true}, 80, 24); !errors.Is(err, errManagedTerminalUnavailable) {
		t.Fatal(err)
	}
}

func TestSSHSlaveAndOwnerEnvironmentCannotUseViewerLaunchSettings(t *testing.T) {
	t.Setenv("IBUDO_REMOTE_CWD_CHANNEL", "private")
	t.Setenv("SSH_ASKPASS", "/evil")
	t.Setenv("SSH_AUTH_SOCK", "/owner/agent")
	env, home, err := sshOwnerEnvironment()
	if err != nil || home == "" {
		t.Fatal(err)
	}
	joined := strings.Join(env, "\n")
	if strings.Contains(joined, "IBUDO_REMOTE_CWD_CHANNEL") || strings.Contains(joined, "/evil") || !strings.Contains(joined, "SSH_AUTH_SOCK=/owner/agent") {
		t.Fatal(joined)
	}
	args := sshSlaveArguments([]string{"-i", "/key", "-F", "/config", "-o", "ProxyCommand=unexpected", "host"}, "/private/s", true)
	joined = strings.Join(args, " ")
	if strings.Contains(joined, "/key") || strings.Contains(joined, "/config") || !strings.HasPrefix(joined, "-F /dev/null") || !strings.Contains(joined, "ClearAllForwardings=yes") || strings.Index(joined, "ProxyCommand=/usr/bin/false") > strings.Index(joined, "ProxyCommand=unexpected") {
		t.Fatal(args)
	}
}

// The helper bootstrap runs beside the session, so the remote launcher must
// know which ibudo.session builds are current.
func TestSSHOwnerCommandCarriesBundledHelperDigests(t *testing.T) {
	digests := sshHelperDigests("../Ibudo/remote-helpers")
	if len(digests) == 0 {
		t.Fatal("bundled helper catalog has no digests")
	}
	cmd, directory, err := sshOwnerCommand(sshProfile{Address: "example.invalid"}, "locator", digests)
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(directory)
	script := strings.Join(cmd.Args, " ")
	for _, digest := range digests {
		if !strings.Contains(script, digest) {
			t.Fatalf("owner command lacks digest %s: %s", digest, script)
		}
	}
	if sshHelperDigests("") != nil || sshHelperDigests(t.TempDir()) != nil {
		t.Fatal("missing catalog produced digests")
	}
}
