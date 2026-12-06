package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

// exitSnapshot has two workspaces:
//
//	ws:  t1 [s1: p1] (title "Terminal 7", override "mine"), t2 [s1: a pv] (pv is a file preview),
//	     t3 [s1: c]
//	ws2: u1 [s1: only]
func exitSnapshot() sessionSnapshot {
	snapshot := batchTestSnapshot()
	stamp := sessionRow{Payload: "{}", UpdatedAt: "t0"}
	tab := func(id, workspace string, position int) sessionWorkspaceTab {
		return sessionWorkspaceTab{ID: id, WindowID: "w", WorkspaceID: workspace, Position: &position, sessionRow: stamp}
	}
	second := 1
	snapshot.Workspaces = append(snapshot.Workspaces, sessionWorkspace{ID: "ws2", WindowID: "w", Position: &second, sessionRow: stamp})
	snapshot.WorkspaceTabs = []sessionWorkspaceTab{tab("t1", "ws", 0), tab("t2", "ws", 1), tab("t3", "ws", 2), tab("u1", "ws2", 0)}
	snapshot.PaneTabs = []sessionPaneTab{
		pcPaneRow("p1", "t1", 0, "terminal", `{"generatedTitle":"Terminal 7","kind":"terminal","paneContentID":"p1",`+
			`"terminalContext":{"requestedCWD":"/work/p1"},"titleOverride":"mine","version":1,"workspaceTabID":"t1"}`),
		pcTerminalRow("a", "t2", 0, "/work/a"),
		pcPaneRow("pv", "t2", 1, "filePreview", `{"kind":"filePreview","paneContentID":"pv","version":1,"workspaceTabID":"t2"}`),
		pcTerminalRow("c", "t3", 0, "/work/c"),
		pcTerminalRow("only", "u1", 0, "/work/only"),
	}
	snapshot.LayoutSnapshots = []sessionLayout{
		pcLayoutRow("t1", layoutTestLeaf("s1"), layoutTestSlot("s1", "p1")),
		pcLayoutRow("t2", layoutTestLeaf("s1"), layoutTestSlot("s1", "a", "pv")),
		pcLayoutRow("t3", layoutTestLeaf("s1"), layoutTestSlot("s1", "c")),
		pcLayoutRow("u1", layoutTestLeaf("s1"), layoutTestSlot("s1", "only")),
	}
	return snapshot
}

func exitServer(t *testing.T, policy string, snapshot sessionSnapshot) *server {
	t.Helper()
	s := streamServer(t)
	s.host.terminalPolicyPath = filepath.Join(s.dir, "terminal-policy.json")
	if policy != "" {
		data := fmt.Sprintf(`{"version":1,"whenLastPaneExits":%q}`, policy)
		if err := saveTerminalPolicy(s.host.terminalPolicyPath, []byte(data)); err != nil {
			t.Fatal(err)
		}
	}
	if _, _, code := sessionReplace(t, s.host, sessionRead(t, s.host).SessionRevision, snapshot); code != "" {
		t.Fatal(code)
	}
	return s
}

// startExitingShell starts the pane's terminal; its shell reports cwd, if any,
// and exits with code.
func startExitingShell(t *testing.T, s *server, id string, code int, cwd string) {
	t.Helper()
	script := fmt.Sprintf("exit %d", code)
	if cwd != "" {
		script = fmt.Sprintf(`printf '\033]7;file://localhost%s\007'; `, cwd) + script
	}
	req := request{Backend: "ghostty", TerminalID: id, Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sh", "-c", script}}}
	if _, err := s.get(req, 80, 24); err != nil {
		t.Fatal(err)
	}
}

func waitForSession(t *testing.T, h *hostServices, what string, done func(sessionSnapshot) bool) sessionSnapshot {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		snapshot := sessionRead(t, h).Snapshot
		if done(snapshot) {
			return snapshot
		}
		if time.Now().After(deadline) {
			t.Fatal("timed out waiting for", what)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func exitPane(snapshot sessionSnapshot, id string) *sessionPaneTab {
	for i := range snapshot.PaneTabs {
		if snapshot.PaneTabs[i].ID == id {
			return &snapshot.PaneTabs[i]
		}
	}
	return nil
}

func exitLayout(t *testing.T, snapshot sessionSnapshot, tab string) *layoutState {
	t.Helper()
	for _, row := range snapshot.LayoutSnapshots {
		if row.WorkspaceTabID == tab {
			layout, err := decodeLayoutPayload(row.Payload)
			if err != nil {
				t.Fatal(err)
			}
			return &layout.LayoutState
		}
	}
	return nil
}

func exitTabPositions(snapshot sessionSnapshot, workspace string) map[string]int {
	positions := map[string]int{}
	for _, tab := range snapshot.WorkspaceTabs {
		if tab.WorkspaceID == workspace {
			positions[tab.ID] = *tab.Position
		}
	}
	return positions
}

func exitTerminalForgotten(s *server, id string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	_, inLedger := s.ledger[id]
	return s.terminals[id] == nil && !inLedger
}

func TestTerminalExitPolicy(t *testing.T) {
	replaced := func(newID string, tab, cwd string, title string) func(*testing.T, *server, sessionSnapshot) {
		return func(t *testing.T, s *server, snapshot sessionSnapshot) {
			row := exitPane(snapshot, newID)
			if row == nil || row.WorkspaceTabID != tab || *row.Position != 0 || row.Kind != "terminal" {
				t.Fatalf("replacement row = %+v", row)
			}
			var payload struct {
				GeneratedTitle  string
				PaneContentID   string
				TitleOverride   *string
				TerminalContext struct{ RequestedCWD string }
			}
			if err := json.Unmarshal([]byte(row.Payload), &payload); err != nil {
				t.Fatal(err)
			}
			if payload.PaneContentID != newID || payload.TerminalContext.RequestedCWD != cwd || payload.GeneratedTitle != title {
				t.Fatalf("replacement payload = %s", row.Payload)
			}
			if slot := exitLayout(t, snapshot, tab).slot("s1"); !slices.Equal(slot.ContentIDs, []string{newID}) {
				t.Fatalf("layout slot = %+v", slot)
			}
		}
	}
	tests := []struct {
		name, policy, pane, cwd string
		gone                    func(sessionSnapshot) bool
		check                   func(*testing.T, *server, sessionSnapshot)
	}{
		{
			name: "new_terminal replaces the only pane", policy: "new_terminal", pane: "p1", cwd: "/tmp",
			gone: func(s sessionSnapshot) bool { return exitPane(s, "p1") == nil },
			check: func(t *testing.T, s *server, snapshot sessionSnapshot) {
				replaced("n1", "t1", "/tmp", "Terminal 7")(t, s, snapshot)
				if len(snapshot.WorkspaceTabs) != 4 {
					t.Fatalf("tabs = %+v", snapshot.WorkspaceTabs)
				}
				var payload struct{ TitleOverride string }
				if json.Unmarshal([]byte(exitPane(snapshot, "n1").Payload), &payload); payload.TitleOverride != "mine" {
					t.Fatalf("title override lost: %s", exitPane(snapshot, "n1").Payload)
				}
			},
		},
		{
			name: "close_workspace_tab closes a tab with one pane", policy: "close_workspace_tab", pane: "p1",
			gone: func(s sessionSnapshot) bool { return exitPane(s, "p1") == nil },
			check: func(t *testing.T, s *server, snapshot sessionSnapshot) {
				if exitLayout(t, snapshot, "t1") != nil {
					t.Fatal("layout row of the closed tab survived")
				}
				if got := exitTabPositions(snapshot, "ws"); len(got) != 2 || got["t2"] != 0 || got["t3"] != 1 {
					t.Fatalf("workspace tabs = %v", got)
				}
				if got := exitTabPositions(snapshot, "ws2"); len(got) != 1 || got["u1"] != 0 {
					t.Fatalf("other workspace changed: %v", got)
				}
			},
		},
		{
			name: "two panes under new_terminal lose only the exited one", policy: "new_terminal", pane: "a",
			gone: func(s sessionSnapshot) bool { return exitPane(s, "a") == nil },
			check: func(t *testing.T, s *server, snapshot sessionSnapshot) {
				if pv := exitPane(snapshot, "pv"); pv == nil || *pv.Position != 0 || len(snapshot.WorkspaceTabs) != 4 {
					t.Fatalf("pv = %+v, tabs = %d", pv, len(snapshot.WorkspaceTabs))
				}
				if slot := exitLayout(t, snapshot, "t2").slot("s1"); !slices.Equal(slot.ContentIDs, []string{"pv"}) {
					t.Fatalf("slot = %+v", slot)
				}
			},
		},
		{
			name: "two panes under close_workspace_tab lose only the exited one", policy: "close_workspace_tab", pane: "a",
			gone: func(s sessionSnapshot) bool { return exitPane(s, "a") == nil },
			check: func(t *testing.T, s *server, snapshot sessionSnapshot) {
				if pv := exitPane(snapshot, "pv"); pv == nil || *pv.Position != 0 || len(snapshot.WorkspaceTabs) != 4 {
					t.Fatalf("pv = %+v, tabs = %d", pv, len(snapshot.WorkspaceTabs))
				}
			},
		},
		{
			name: "close_workspace_tab keeps the workspace's only tab", policy: "close_workspace_tab", pane: "only",
			gone: func(s sessionSnapshot) bool { return exitPane(s, "only") == nil },
			check: func(t *testing.T, s *server, snapshot sessionSnapshot) {
				replaced("n1", "u1", "/work/only", "Terminal 1")(t, s, snapshot)
				if len(snapshot.WorkspaceTabs) != 4 {
					t.Fatalf("tabs = %+v", snapshot.WorkspaceTabs)
				}
			},
		},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			pinSessionIDs(t, "n1")
			s := exitServer(t, tc.policy, exitSnapshot())
			startExitingShell(t, s, tc.pane, 3, tc.cwd)
			snapshot := waitForSession(t, s.host, "the exit policy", tc.gone)
			tc.check(t, s, snapshot)
			if !exitTerminalForgotten(s, tc.pane) {
				t.Fatal("the exited terminal is still in the server's terminals or ledger")
			}
		})
	}
}

func TestTerminalExitTwoSubscribersOneBatch(t *testing.T) {
	pinSessionIDs(t, "n1")
	s := exitServer(t, "new_terminal", exitSnapshot())
	clients := []*streamClient{dialStream(t, s), dialStream(t, s)}
	for i, c := range clients {
		c.subscribe(fmt.Sprintf("s-%d", i), nil)
		c.expect("session.snapshot")
	}
	startExitingShell(t, s, "p1", 0, "")
	first, second := clients[0].expect("session.batch"), clients[1].expect("session.batch")
	if first.Sequence != second.Sequence || first.SessionRevision != second.SessionRevision {
		t.Fatalf("subscribers saw different batches: %s and %s", first.raw, second.raw)
	}
	for i, c := range clients {
		c.expectOnlyReply(fmt.Sprintf("probe-%d", i))
	}
	s.host.sessionMu.Lock()
	defer s.host.sessionMu.Unlock()
	if s.host.sessionCounter != first.Sequence {
		t.Fatalf("counter %d, batch %d", s.host.sessionCounter, first.Sequence)
	}
}

func TestTerminalExitIntentionalCloseChangesNothing(t *testing.T) {
	pinSessionIDs(t, "n1")
	s := exitServer(t, "new_terminal", exitSnapshot())
	sleeper := request{Backend: "ghostty", TerminalID: "a", Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}}}
	if _, err := s.get(sleeper, 80, 24); err != nil {
		t.Fatal(err)
	}
	// The app closes pane a through replace, naming its terminal.
	before := sessionRead(t, s.host)
	next := before.Snapshot
	next.PaneTabs = slices.DeleteFunc(slices.Clone(next.PaneTabs), func(p sessionPaneTab) bool { return p.ID == "a" })
	input := sessionCleanupInput(t, before.SessionRevision, next, `["a"]`)
	if _, code := s.host.writeSessionOperation(t.Context(), "replace", bytes.NewReader(input), &bytes.Buffer{}, ""); code != "" {
		t.Fatal(code)
	}
	// Wait for its shell to exit on the hangup, then let another pane exit on its
	// own: the only batches are the close and that exit.
	waitForShells(t, s)
	exitBarrier(t, s)
	// One batch for the initial snapshot, one for the close, one for the barrier.
	if counter := exitCounter(s); counter != 3 {
		t.Fatalf("session counter = %d, want 3", counter)
	}
}

// waitForShells waits until every shell the server started has exited.
func waitForShells(t *testing.T, s *server) {
	t.Helper()
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		s.mu.Lock()
		running := len(s.children)
		s.mu.Unlock()
		if running == 0 {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("a shell did not exit")
		}
	}
}

// exitBarrier lets pane p1 exit on its own and waits for its write, which
// queues behind any write an earlier exit started.
func exitBarrier(t *testing.T, s *server) sessionSnapshot {
	t.Helper()
	startExitingShell(t, s, "p1", 0, "")
	return waitForSession(t, s.host, "the barrier exit", func(s sessionSnapshot) bool { return exitPane(s, "p1") == nil })
}

func exitCounter(s *server) uint64 {
	s.host.sessionMu.Lock()
	defer s.host.sessionMu.Unlock()
	return s.host.sessionCounter
}

// The app closes a pane by terminating its shell first; the row goes in a later
// write. Only the exit being intentional keeps the policy away from that row.
func TestTerminalExitAfterTerminateLeavesTheRow(t *testing.T) {
	s := exitServer(t, "new_terminal", exitSnapshot())
	sleeper := request{Backend: "ghostty", TerminalID: "c", Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}}}
	if _, err := s.get(sleeper, 80, 24); err != nil {
		t.Fatal(err)
	}
	if reply := s.terminateUnattachedTerminal("c"); reply.Type != "terminated" {
		t.Fatalf("terminate replied %q", reply.Type)
	}
	waitForShells(t, s)
	snapshot := exitBarrier(t, s)
	// One batch for the initial snapshot and one for the barrier.
	if counter := exitCounter(s); counter != 2 || exitPane(snapshot, "c") == nil {
		t.Fatalf("a terminated shell's exit changed the session (counter %d)", counter)
	}
}

func TestTerminalExitManagedSSH(t *testing.T) {
	start := func(t *testing.T, code int) (*server, *sshConnectionSnapshot, managedTerminalReference) {
		snapshot := exitSnapshot()
		snapshot.PaneTabs[3] = pcSSHRow("c", "t3", 0)
		s := exitServer(t, "new_terminal", snapshot)
		connection := testSSHConnectionSnapshot()
		connection.PaneID = "c"
		connection.Resource.Owner = s.host.identity
		resource := connection.Resource
		ref := managedTerminalReference{resource.ConnectionID, resource.Generation}
		s.sshConnections = map[string]*sshConnection{ref.ConnectionID: {snapshot: connection}}
		s.managedLedger = map[string]*sshConnectionSnapshot{resource.TerminalID: connection}
		cmd := exec.Command("/bin/sh", "-c", fmt.Sprintf("exit %d", code))
		s.mu.Lock()
		_, err := s.startTerminalLocked(request{TerminalID: resource.TerminalID}, 80, 24, cmd, &ref, nil)
		s.mu.Unlock()
		if err != nil {
			t.Fatal(err)
		}
		return s, connection, ref
	}

	t.Run("exit 0 applies the policy and retires the binding", func(t *testing.T) {
		pinSessionIDs(t, "n1")
		s, connection, _ := start(t, 0)
		snapshot := waitForSession(t, s.host, "the SSH pane to be replaced", func(s sessionSnapshot) bool { return exitPane(s, "c") == nil })
		home, _ := os.UserHomeDir()
		row := exitPane(snapshot, "n1")
		if row == nil || row.Kind != "terminal" || row.WorkspaceTabID != "t3" || *row.Position != 0 {
			t.Fatalf("replacement row = %+v", row)
		}
		var payload struct{ TerminalContext struct{ RequestedCWD string } }
		if json.Unmarshal([]byte(row.Payload), &payload); payload.TerminalContext.RequestedCWD != home {
			t.Fatalf("replacement started in %q, want home", payload.TerminalContext.RequestedCWD)
		}
		s.mu.Lock()
		closed := connection.Closed
		s.mu.Unlock()
		if !closed {
			t.Fatal("the SSH binding was not retired")
		}
	})

	t.Run("exit 255 leaves the pane", func(t *testing.T) {
		s, connection, ref := start(t, 255)
		waitSSHState(t, s.host, ref, sshFailed)
		snapshot := exitBarrier(t, s)
		// One batch for the initial snapshot and one for the barrier.
		if counter := exitCounter(s); counter != 2 || exitPane(snapshot, "c") == nil {
			t.Fatalf("a failed SSH exit changed the session (counter %d)", counter)
		}
		s.mu.Lock()
		closed := connection.Closed
		s.mu.Unlock()
		if closed {
			t.Fatal("a failed SSH exit retired the binding")
		}
	})
}
