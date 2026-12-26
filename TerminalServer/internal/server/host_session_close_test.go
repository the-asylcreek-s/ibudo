package server

import (
	"fmt"
	"os/exec"
	"slices"
	"testing"
	"time"
)

func closePaneArguments(pane string, acknowledged bool) string {
	return fmt.Sprintf(`{"paneID":%q,"acknowledged":%t}`, pane, acknowledged)
}

func closeTabArguments(tab string, acknowledged bool) string {
	return fmt.Sprintf(`{"workspaceTabID":%q,"acknowledged":%t}`, tab, acknowledged)
}

// startBusyShell starts a pane's terminal running sleep in the foreground of a
// job-control shell, so the terminal is busy once the job has started.
func startBusyShell(t *testing.T, s *server, id string) {
	t.Helper()
	req := request{Backend: "ghostty", TerminalID: id, Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", "set -m; sleep 60; true"}}}
	if _, err := s.get(req, 80, 24); err != nil {
		t.Fatal(err)
	}
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		s.mu.Lock()
		term := s.terminals[id]
		term.mu.Lock()
		busy := term.busy()
		term.mu.Unlock()
		s.mu.Unlock()
		if busy {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("terminal never became busy")
		}
	}
}

func startIdleShell(t *testing.T, s *server, id string) {
	t.Helper()
	req := request{Backend: "ghostty", TerminalID: id, Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}}}
	if _, err := s.get(req, 80, 24); err != nil {
		t.Fatal(err)
	}
}

func TestPaneCloseIdle(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "new_terminal", exitSnapshot())
	startIdleShell(t, s, "a")
	before := exitCounter(s)
	reply, code := runCommand(s.host, "c1", "pane.close", closePaneArguments("a", false))
	if code != "" {
		t.Fatal(code)
	}
	if reply.Sequence != before+1 || reply.Created != nil || exitCounter(s) != before+1 {
		t.Fatalf("reply = %+v, counter %d -> %d", reply, before, exitCounter(s))
	}
	snapshot := sessionRead(t, s.host).Snapshot
	if exitPane(snapshot, "a") != nil {
		t.Fatal("pane row survived")
	}
	if pv := exitPane(snapshot, "pv"); pv == nil || *pv.Position != 0 {
		t.Fatalf("pv = %+v", pv)
	}
	if slot := exitLayout(t, snapshot, "t2").Slot("s1"); !slices.Equal(slot.ContentIDs, []string{"pv"}) {
		t.Fatalf("slot = %+v", slot)
	}
	waitForShells(t, s)
	if !exitTerminalForgotten(s, "a") {
		t.Fatal("the closed terminal is still registered")
	}
}

func TestPaneCloseBusyNeedsConfirmation(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "new_terminal", exitSnapshot())
	startBusyShell(t, s, "a")
	before := exitCounter(s)
	if _, code := runCommand(s.host, "c1", "pane.close", closePaneArguments("a", false)); code != "requires_confirmation" {
		t.Fatalf("code = %q", code)
	}
	if exitCounter(s) != before || exitPane(sessionRead(t, s.host).Snapshot, "a") == nil {
		t.Fatal("a refused close wrote")
	}
	if _, code := runCommand(s.host, "c2", "pane.close", closePaneArguments("a", true)); code != "" {
		t.Fatal(code)
	}
	if exitPane(sessionRead(t, s.host).Snapshot, "a") != nil {
		t.Fatal("the acknowledged close left the row")
	}
	waitForShells(t, s)
}

func TestPaneCloseLastPaneClosesTab(t *testing.T) {
	t.Parallel()
	for name, policy := range map[string]string{"close_workspace_tab policy": "close_workspace_tab", "no policy file": ""} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			s := exitServer(t, policy, exitSnapshot())
			startIdleShell(t, s, "p1")
			if _, code := runCommand(s.host, "c1", "pane.close", closePaneArguments("p1", false)); code != "" {
				t.Fatal(code)
			}
			snapshot := sessionRead(t, s.host).Snapshot
			if exitPane(snapshot, "p1") != nil || exitLayout(t, snapshot, "t1") != nil {
				t.Fatal("the tab's rows survived")
			}
			if got := exitTabPositions(snapshot, "ws"); len(got) != 2 || got["t2"] != 0 || got["t3"] != 1 {
				t.Fatalf("workspace tabs = %v", got)
			}
			waitForShells(t, s)
		})
	}
}

func TestPaneCloseLastPaneRules(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ name, policy, pane string }{
		{"new_terminal policy", "new_terminal", "p1"},
		{"the workspace's only tab", "close_workspace_tab", "only"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s := exitServer(t, tc.policy, exitSnapshot())
			before := exitCounter(s)
			if _, code := runCommand(s.host, "c1", "pane.close", closePaneArguments(tc.pane, false)); code != "last_pane_rejected" {
				t.Fatalf("code = %q", code)
			}
			if exitCounter(s) != before || exitPane(sessionRead(t, s.host).Snapshot, tc.pane) == nil {
				t.Fatal("a refused close wrote")
			}
		})
	}
	s := exitServer(t, "new_terminal", exitSnapshot())
	for operation, arguments := range map[string]string{
		"pane.close": `{"paneID":"nope"}`, "tab.close": `{"workspaceTabID":"nope"}`,
	} {
		want := map[string]string{"pane.close": "pane_not_found", "tab.close": "tab_not_found"}[operation]
		if _, code := runCommand(s.host, "m-"+operation, operation, arguments); code != want {
			t.Fatalf("%s: code = %q, want %q", operation, code, want)
		}
	}
	if _, code := runCommand(s.host, "bad", "pane.close", `{}`); code != "invalid_request" {
		t.Fatalf("code = %q", code)
	}
}

func TestTabCloseRules(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "new_terminal", exitSnapshot())
	if _, code := runCommand(s.host, "c1", "tab.close", closeTabArguments("u1", false)); code != "last_workspace_tab" {
		t.Fatalf("code = %q", code)
	}
	if _, code := runCommand(s.host, "c2", "tab.close", closeTabArguments("nope", false)); code != "tab_not_found" {
		t.Fatalf("code = %q", code)
	}
	startIdleShell(t, s, "a")
	startIdleShell(t, s, "c")
	if _, code := runCommand(s.host, "c3", "tab.close", closeTabArguments("t2", false)); code != "" {
		t.Fatal(code)
	}
	snapshot := sessionRead(t, s.host).Snapshot
	if exitPane(snapshot, "a") != nil || exitPane(snapshot, "pv") != nil || exitLayout(t, snapshot, "t2") != nil {
		t.Fatal("the tab's rows survived")
	}
	if got := exitTabPositions(snapshot, "ws"); len(got) != 2 || got["t1"] != 0 || got["t3"] != 1 {
		t.Fatalf("workspace tabs = %v", got)
	}
	// Only the closed tab's terminal ends.
	deadline := time.Now().Add(10 * time.Second)
	for !exitTerminalForgotten(s, "a") {
		if time.Now().After(deadline) {
			t.Fatal("the closed tab's terminal was not retired")
		}
		time.Sleep(10 * time.Millisecond)
	}
	if exitTerminalForgotten(s, "c") {
		t.Fatal("another tab's terminal was retired")
	}
}

func TestTabCloseBusyNeedsConfirmation(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "new_terminal", exitSnapshot())
	startBusyShell(t, s, "a")
	if _, code := runCommand(s.host, "c1", "tab.close", closeTabArguments("t2", false)); code != "requires_confirmation" {
		t.Fatalf("code = %q", code)
	}
	if _, code := runCommand(s.host, "c2", "tab.close", closeTabArguments("t2", true)); code != "" {
		t.Fatal(code)
	}
	waitForShells(t, s)
}

// startManagedSSHTerminal binds a connected managed SSH connection to the pane
// and starts its terminal.
func startManagedSSHTerminal(t *testing.T, s *server, paneID string) *sshConnectionSnapshot {
	t.Helper()
	connection := testSSHConnectionSnapshot()
	connection.PaneID, connection.State = paneID, sshConnected
	connection.Resource.Owner = s.host.identity
	resource := connection.Resource
	ref := managedTerminalReference{resource.ConnectionID, resource.Generation}
	s.sshConnections = map[string]*sshConnection{ref.ConnectionID: {snapshot: connection}}
	s.managedLedger = map[string]*sshConnectionSnapshot{resource.TerminalID: connection}
	s.mu.Lock()
	_, err := s.startTerminalLocked(request{TerminalID: resource.TerminalID}, 80, 24, exec.Command("/bin/sleep", "60"), &ref, nil)
	s.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	return connection
}

func TestCloseSSHPaneRetiresBinding(t *testing.T) {
	t.Parallel()
	snapshot := exitSnapshot()
	snapshot.PaneTabs[3] = pcSSHRow("c", "t3", 0)
	s := exitServer(t, "new_terminal", snapshot)
	connection := startManagedSSHTerminal(t, s, "c")

	if _, code := runCommand(s.host, "c1", "tab.close", closeTabArguments("t3", false)); code != "requires_confirmation" {
		t.Fatalf("code = %q", code)
	}
	if _, code := runCommand(s.host, "c2", "tab.close", closeTabArguments("t3", true)); code != "" {
		t.Fatal(code)
	}
	s.mu.Lock()
	closed, state := connection.Closed, connection.State
	s.mu.Unlock()
	if !closed || state == sshConnected {
		t.Fatalf("binding closed = %t, state = %s", closed, state)
	}
	if exitPane(sessionRead(t, s.host).Snapshot, "c") != nil {
		t.Fatal("the SSH pane row survived")
	}
}

func TestCloseNonTerminalNoConfirmation(t *testing.T) {
	t.Parallel()
	snapshot := exitSnapshot()
	snapshot.PaneTabs = append(snapshot.PaneTabs,
		pcPaneRow("dv", "t2", 2, "diff", `{"kind":"diff","paneContentID":"dv","version":1,"workspaceTabID":"t2"}`),
		pcPaneRow("bv", "t2", 3, "browser", `{"kind":"browser","paneContentID":"bv","version":1,"workspaceTabID":"t2"}`))
	snapshot.LayoutSnapshots[1] = pcLayoutRow("t2", layoutTestLeaf("s1"), layoutTestSlot("s1", "a", "pv", "dv", "bv"))
	s := exitServer(t, "new_terminal", snapshot)
	// A busy sibling does not make closing the other panes ask.
	startBusyShell(t, s, "a")
	for _, id := range []string{"pv", "dv", "bv"} {
		if _, code := runCommand(s.host, "c-"+id, "pane.close", closePaneArguments(id, false)); code != "" {
			t.Fatalf("%s: code = %q", id, code)
		}
	}
	if a := exitPane(sessionRead(t, s.host).Snapshot, "a"); a == nil {
		t.Fatal("the terminal was closed with them")
	}
}

// A close the server made must not look like an exit the policy applies to.
func TestCloseDoesNotTriggerExitPolicy(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "new_terminal", exitSnapshot())
	startIdleShell(t, s, "a")
	if _, code := runCommand(s.host, "c1", "pane.close", closePaneArguments("a", false)); code != "" {
		t.Fatal(code)
	}
	waitForShells(t, s)
	exitBarrier(t, s)
	// One batch for the initial snapshot, one for the close, one for the barrier.
	if counter := exitCounter(s); counter != 3 {
		t.Fatalf("session counter = %d, want 3", counter)
	}
}
