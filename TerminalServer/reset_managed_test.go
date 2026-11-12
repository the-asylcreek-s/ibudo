package main

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestManagedResetUsesExactResourceAndAcknowledgesRepeatedClose(t *testing.T) {
	s := testServer(t)
	s.host = &hostServices{owner: s, identity: hostIdentity{"installation", "epoch"}, changed: make(chan struct{}), sshExchanges: newSSHExchanges()}
	snapshot := testSSHConnectionSnapshot()
	snapshot.Resource.TerminalID = "ssh-" + snapshot.Resource.ConnectionID
	snapshot.State = sshDisconnected
	snapshot.Resource.OperationID = "44444444-2222-3333-4444-555555555555"
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: {snapshot: snapshot}}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	dir, err := os.MkdirTemp("", "ib-reset-managed-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go s.handle(conn)
		}
	}()
	intent := managedResetIntent{Kind: "managedSSH", PaneID: "pane", ServerID: "installation", Epoch: "epoch", ConnectionID: snapshot.Resource.ConnectionID, Generation: snapshot.Resource.Generation, TerminalID: snapshot.Resource.TerminalID}
	key := func(value managedResetIntent) string {
		data, _ := json.Marshal(value)
		return managedResetPrefix + string(data)
	}
	wrong := intent
	wrong.Generation = "99999999-2222-3333-4444-555555555555"
	if err := closeResetTerminals(socket, []string{key(wrong)}); err == nil {
		t.Fatal("stale generation closed resource")
	}
	wrong = intent
	wrong.Epoch = "replacement"
	if err := closeResetTerminals(socket, []string{key(wrong)}); err == nil {
		t.Fatal("wrong epoch closed resource")
	}
	s.mu.Lock()
	closed := snapshot.Closed
	s.mu.Unlock()
	if closed {
		t.Fatal("invalid intent mutated resource")
	}
	pending := managedResetIntent{Kind: "pendingSSH", PaneID: "pane", ServerID: "installation", Epoch: "epoch", OperationID: snapshot.Resource.OperationID}
	for _, cleanup := range []managedResetIntent{pending, intent, pending} {
		if err := closeResetTerminals(socket, []string{key(cleanup)}); err != nil {
			t.Fatal(err)
		}
	}
	s.mu.Lock()
	closed = snapshot.Closed
	s.mu.Unlock()
	if !closed {
		t.Fatal("reset left disconnected replay resource open")
	}
	stagedID := sshExchangeStage(t, s.host, "ssh.connect", []byte(`{}`))
	pending.OperationID = stagedID
	if err := closeResetTerminals(socket, []string{key(pending)}); err != nil {
		t.Fatal(err)
	}
	if reply := sshExchangeCall(t, s.host, "status", sshExchangeRequest{ID: stagedID}); reply.Error == nil {
		t.Fatal("reset left staged connect available for submit")
	}

	for _, epoch := range []string{"epoch", "previous"} {
		pending.Epoch = epoch
		pending.OperationID = "88888888-2222-3333-4444-555555555555"
		if err := closeResetTerminals(socket, []string{key(pending)}); err != nil {
			t.Fatalf("absent operation in %s: %v", epoch, err)
		}
	}
}

func TestManagedResetRejectsUnknownOrMalformedTaggedIntentBeforeDial(t *testing.T) {
	for _, key := range []string{"\nibudo-reset-v2:{}", managedResetPrefix + `{"kind":"managedSSH"}`} {
		if err := closeResetTerminals(filepath.Join(t.TempDir(), "missing"), []string{key}); err == nil {
			t.Fatal("malformed intent acknowledged as absent")
		}
	}
}
