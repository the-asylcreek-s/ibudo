package main

import (
	"fmt"
	"testing"
	"time"
)

func workspaceDeleteArgs(workspace string, acknowledged bool) string {
	return fmt.Sprintf(`{"workspaceID":%q,"acknowledged":%t}`, workspace, acknowledged)
}

func TestWorkspaceDeleteRemovesEveryRow(t *testing.T) {
	s := exitServer(t, "new_terminal", exitSnapshot())
	// Idle terminals in two of the workspace's tabs, and one in the other workspace.
	startIdleShell(t, s, "a")
	startIdleShell(t, s, "c")
	startIdleShell(t, s, "only")
	before := sessionRead(t, s.host)
	counter := s.host.sessionCounter

	reply, code := runCommand(s.host, "c1", "workspace.delete", workspaceDeleteArgs("ws", false))
	if code != "" {
		t.Fatal(code)
	}
	if reply.Created != nil || reply.Sequence != counter+1 {
		t.Fatalf("reply = %+v", reply)
	}
	// One batch: 4 panes, 3 layouts, 3 tabs and the workspace.
	if batch := lastBatch(t, s.host, counter); len(batch.Deletes) != 11 {
		t.Fatalf("deletes = %v", batch.Deletes)
	}
	snapshot := sessionRead(t, s.host).Snapshot
	if len(snapshot.Workspaces) != 1 || snapshot.Workspaces[0].ID != "ws2" || len(snapshot.WorkspaceTabs) != 1 ||
		len(snapshot.PaneTabs) != 1 || len(snapshot.LayoutSnapshots) != 1 {
		t.Fatalf("rows left: %+v", snapshot)
	}
	if upserts, deleted := diffSessionSnapshots(before.Snapshot, snapshot); len(deleted) != 11 ||
		len(upserts.Windows)+len(upserts.Workspaces)+len(upserts.WorkspaceTabs)+len(upserts.PaneTabs)+len(upserts.LayoutSnapshots) != 0 {
		t.Fatalf("upserts = %+v, deletes = %v", upserts, deleted)
	}
	for deadline := time.Now().Add(10 * time.Second); !exitTerminalForgotten(s, "a") || !exitTerminalForgotten(s, "c"); time.Sleep(10 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the deleted workspace's terminals were not retired")
		}
	}
	if exitTerminalForgotten(s, "only") {
		t.Fatal("another workspace's terminal was retired")
	}
	requireWorkspacesHaveTabs(t, s.host)
}

func TestWorkspaceDeleteConfirmation(t *testing.T) {
	s := exitServer(t, "new_terminal", exitSnapshot())
	startBusyShell(t, s, "a")
	counter := s.host.sessionCounter
	if _, code := runCommand(s.host, "c1", "workspace.delete", workspaceDeleteArgs("ws", false)); code != "requires_confirmation" {
		t.Fatalf("code = %q", code)
	}
	if s.host.sessionCounter != counter || len(sessionRead(t, s.host).Snapshot.Workspaces) != 2 {
		t.Fatal("a refused delete wrote")
	}
	if _, code := runCommand(s.host, "c2", "workspace.delete", workspaceDeleteArgs("ws", true)); code != "" {
		t.Fatal(code)
	}
	if exitPane(sessionRead(t, s.host).Snapshot, "a") != nil {
		t.Fatal("the acknowledged delete left the row")
	}
	waitForShells(t, s)
}

func TestWorkspaceDeleteSSHRetiresBinding(t *testing.T) {
	snapshot := exitSnapshot()
	snapshot.PaneTabs[4] = pcSSHRow("only", "u1", 0)
	s := exitServer(t, "new_terminal", snapshot)
	connection := startManagedSSHTerminal(t, s, "only")

	if _, code := runCommand(s.host, "c1", "workspace.delete", workspaceDeleteArgs("ws2", false)); code != "requires_confirmation" {
		t.Fatalf("code = %q", code)
	}
	if _, code := runCommand(s.host, "c2", "workspace.delete", workspaceDeleteArgs("ws2", true)); code != "" {
		t.Fatal(code)
	}
	s.mu.Lock()
	closed, state := connection.Closed, connection.State
	s.mu.Unlock()
	if !closed || state == sshConnected {
		t.Fatalf("binding closed = %t, state = %s", closed, state)
	}
	if exitPane(sessionRead(t, s.host).Snapshot, "only") != nil {
		t.Fatal("the SSH pane row survived")
	}
}

func TestWorkspaceDeleteRefusals(t *testing.T) {
	snapshot := exitSnapshot()
	snapshot.Workspaces[1].Payload = baseFixturePayload
	s := exitServer(t, "new_terminal", snapshot)
	counter := s.host.sessionCounter
	for _, tc := range []struct{ arguments, want string }{
		{workspaceDeleteArgs("ws2", true), "protected_default_workspace"},
		{workspaceDeleteArgs("nope", true), "workspace_not_found"},
		{`{}`, "invalid_request"},
	} {
		if _, code := runCommand(s.host, "c-"+tc.arguments, "workspace.delete", tc.arguments); code != tc.want {
			t.Fatalf("%s: code = %q, want %q", tc.arguments, code, tc.want)
		}
	}
	if s.host.sessionCounter != counter || len(sessionRead(t, s.host).Snapshot.Workspaces) != 2 {
		t.Fatal("a refused delete wrote")
	}
}
