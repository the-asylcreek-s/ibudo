package server

import (
	"context"
	"encoding/json"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func TestSSHDisconnectAcceptedResourcePreventsLaunch(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	h := &hostServices{owner: s, changed: make(chan struct{})}
	s.host = h
	snapshot := testSSHConnectionSnapshot()
	snapshot.State = sshAccepted
	c := &sshConnection{snapshot: snapshot}
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: c}
	s.managedLedger = map[string]*sshConnectionSnapshot{snapshot.Resource.TerminalID: snapshot}
	if err := s.remember(snapshot.Resource.TerminalID); err != nil {
		t.Fatal(err)
	}
	ref := managedTerminalReference{snapshot.Resource.ConnectionID, snapshot.Resource.Generation}
	if _, code := sshConnectionRequest(t, h, "ssh.disconnect", ref); code != "" {
		t.Fatal(code)
	}
	s.launchSSHConnection(c, 80, 24)
	if len(s.terminals) != 0 || snapshot.State != sshDisconnected {
		t.Fatal("cancelled accepted launch spawned")
	}
}

func TestSSHConnectionsListReturnsUnclosedReferences(t *testing.T) {
	t.Parallel()
	if _, code := (&hostServices{}).executeSSHConnections(context.Background(), "ssh.connections.list", json.RawMessage(`{}`)); code != "unavailable" {
		t.Fatal(code)
	}
	s := testServer(t)
	h := &hostServices{owner: s, changed: make(chan struct{})}
	open := testSSHConnectionSnapshot()
	closed := testSSHConnectionSnapshot()
	closed.Resource.ConnectionID, closed.Resource.TerminalID, closed.Closed = "44444444-2222-3333-4444-555555555555", "ssh-closed", true
	s.sshConnections = map[string]*sshConnection{
		open.Resource.ConnectionID:   {snapshot: open},
		closed.Resource.ConnectionID: {snapshot: closed},
	}
	result, code := h.executeSSHConnections(context.Background(), "ssh.connections.list", json.RawMessage(`{}`))
	if code != "" {
		t.Fatal(code)
	}
	list := result.(sshConnectionList).Connections
	if len(list) != 1 || list[0].Resource != open.Resource || list[0].State != sshAuthenticating {
		t.Fatalf("%+v", list)
	}
	// The listed reference is sufficient for the generation-checked read.
	ref := managedTerminalReference{list[0].Resource.ConnectionID, list[0].Resource.Generation}
	if _, code := sshConnectionRequest(t, h, "ssh.connections.read", ref); code != "" {
		t.Fatal(code)
	}
}

func TestSSHStartupMigratesAndPrunesLedger(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	bound := testSSHConnectionSnapshot()
	bound.Resource.Owner = hostapi.Identity{ServerID: s.host.identity.ServerID, Epoch: "retired"}
	data, _ := json.Marshal(map[string]any{"sshTerminalContext": map[string]any{"serverResource": bound.Resource}})
	sessionSQL(t, s.host, "UPDATE session_pane_tabs SET payload = ? WHERE id = 'ssh-pane'", string(data))
	orphan := *bound
	orphan.Resource.ConnectionID = "aaaaaaaa-2222-3333-4444-555555555555"
	orphan.Resource.TerminalID = "ssh-orphan"
	orphan.State = sshFailed
	s.ledger = map[string]*int{bound.Resource.TerminalID: nil, orphan.Resource.TerminalID: nil}
	s.managedLedger = map[string]*sshConnectionSnapshot{bound.Resource.TerminalID: bound, orphan.Resource.TerminalID: &orphan}
	if err := s.saveLedger(); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := s.loadLedger(); err != nil {
			t.Fatal(err)
		}
		got := s.listSSHConnections().Connections
		if len(got) != 1 || got[0].PaneID != "ssh-pane" || got[0].State != sshLost {
			t.Fatalf("migration or pruning failed: %+v", got)
		}
	}
}
