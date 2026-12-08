package server

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

// The socket lives outside t.TempDir, whose path can exceed the sun_path limit.
func resetTestSocket(t *testing.T, s *server) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "ib-reset-managed-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	socket := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", socket)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { listener.Close() })
	go func() {
		for {
			conn, err := listener.Accept()
			if err != nil {
				return
			}
			go s.handle(conn)
		}
	}()
	return socket
}

func resetTestKey(intent managedResetIntent) string {
	data, _ := json.Marshal(intent)
	return managedResetPrefix + string(data)
}

func TestManagedResetUsesExactResourceAndAcknowledgesRepeatedClose(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.host = &hostServices{owner: s, identity: hostapi.Identity{ServerID: "installation", Epoch: "epoch"}, changed: make(chan struct{}), sshExchanges: newSSHExchanges()}
	snapshot := testSSHConnectionSnapshot()
	snapshot.Resource.TerminalID = "ssh-" + snapshot.Resource.ConnectionID
	snapshot.State = sshDisconnected
	snapshot.Resource.OperationID = "44444444-2222-3333-4444-555555555555"
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: {snapshot: snapshot}}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	socket := resetTestSocket(t, s)
	intent := managedResetIntent{Kind: "managedSSH", PaneID: "pane", ServerID: "installation", Epoch: "epoch", ConnectionID: snapshot.Resource.ConnectionID, Generation: snapshot.Resource.Generation, TerminalID: snapshot.Resource.TerminalID}
	key := resetTestKey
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
	stagedID := sshExchangeStage(t, s.host, "ssh.close", []byte(`{}`))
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

// A reset that can never succeed blocks every later app launch, so cleanup of
// a resource this owner no longer holds must be acknowledged.
func TestManagedResetClosesRetiredRecordAndAcknowledgesAbsentResources(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.host = &hostServices{owner: s, identity: hostapi.Identity{ServerID: "installation", Epoch: "current"}, changed: make(chan struct{}), sshExchanges: newSSHExchanges()}
	snapshot := testSSHConnectionSnapshot()
	snapshot.Resource.TerminalID = "ssh-" + snapshot.Resource.ConnectionID
	snapshot.State = sshLost
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: {snapshot: snapshot}}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	socket := resetTestSocket(t, s)
	retired := managedResetIntent{Kind: "managedSSH", PaneID: "pane", ServerID: "installation", Epoch: "epoch", ConnectionID: snapshot.Resource.ConnectionID, Generation: snapshot.Resource.Generation, TerminalID: snapshot.Resource.TerminalID}
	if err := closeResetTerminals(socket, []string{resetTestKey(retired)}); err != nil {
		t.Fatal(err)
	}
	s.mu.Lock()
	closed := snapshot.Closed
	s.mu.Unlock()
	if !closed {
		t.Fatal("reset left a retired run's record open")
	}
	s.host.sshExchanges.mu.Lock()
	slots := len(s.host.sshExchanges.entries)
	s.host.sshExchanges.mu.Unlock()
	if slots != 0 {
		t.Fatal("reset left its exchange slot held")
	}
	unknown := retired
	unknown.ConnectionID = "99999999-2222-3333-4444-555555555555"
	unknown.TerminalID = "ssh-" + unknown.ConnectionID
	foreign := retired
	foreign.ServerID = "replaced-installation"
	pending := managedResetIntent{Kind: "pendingSSH", PaneID: "pane", ServerID: "replaced-installation", Epoch: "epoch", OperationID: "88888888-2222-3333-4444-555555555555"}
	for name, intent := range map[string]managedResetIntent{"unknown connection": unknown, "another installation": foreign, "another installation's pending connect": pending} {
		if err := closeResetTerminals(socket, []string{resetTestKey(intent)}); err != nil {
			t.Fatalf("%s: %v", name, err)
		}
	}
}

func TestManagedResetRejectsUnknownOrMalformedTaggedIntentBeforeDial(t *testing.T) {
	t.Parallel()
	for _, key := range []string{"\nibudo-reset-v2:{}", managedResetPrefix + `{"kind":"managedSSH"}`} {
		if err := closeResetTerminals(filepath.Join(t.TempDir(), "missing"), []string{key}); err == nil {
			t.Fatal("malformed intent acknowledged as absent")
		}
	}
}
