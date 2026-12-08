package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func sessionCleanupFixture(t *testing.T) *server {
	t.Helper()
	s := streamServer(t)
	seedSession(t, s.host, sessionCleanupRows())
	return s
}

func sessionCleanupRows() sessionSnapshot {
	rows := batchTestSnapshot()
	rows.PaneTabs = []sessionPaneTab{
		pcTerminalRow("kept", "t1", 0, "/tmp"),
		pcTerminalRow("managed", "t1", 1, "/tmp"),
		pcTerminalRow("removed", "t2", 0, "/tmp"),
		pcPaneRow("ssh-pane", "t2", 1, "sshTerminal", "{}"),
		pcPaneRow("pending", "t2", 2, "sshTerminal", "{}"),
	}
	rows.LayoutSnapshots = []sessionLayout{
		pcLayoutRow("t1", layoutTestLeaf("s1"), layoutTestSlot("s1", "kept", "managed")),
		pcLayoutRow("t2", layoutTestLeaf("s2"), layoutTestSlot("s2", "removed", "ssh-pane", "pending")),
	}
	return rows
}

func sessionCleanupRequest(id string) request {
	return request{Backend: "ghostty", TerminalID: id, Command: &launchCommand{
		Kind: "direct", Arguments: []string{"/bin/sleep", "60"},
	}}
}

func startSessionCleanupTerminal(t *testing.T, s *server, id string) *terminal {
	t.Helper()
	term, err := s.get(sessionCleanupRequest(id), 80, 24)
	if err != nil {
		t.Fatal(err)
	}
	return term
}

func TestSessionCleanupRefusalLeavesTerminalRunning(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	startBusyShell(t, s, "removed")
	term := startSessionCleanupTerminal(t, s, "removed")
	before := sessionRead(t, s.host)
	cursor, counter := s.host.currentRevision(), exitCounter(s)
	if _, code := runCommand(s.host, "refused-close", "pane.close", closePaneArguments("removed", false)); code != "requires_confirmation" {
		t.Fatal(code)
	}
	if got := startSessionCleanupTerminal(t, s, "removed"); got != term || syscall.Kill(term.pid, 0) != nil ||
		s.host.currentRevision() != cursor || exitCounter(s) != counter || sessionRead(t, s.host).SessionRevision != before.SessionRevision {
		t.Fatal("refusal changed the terminal or committed layout")
	}
}

func TestSessionCleanupLostReplyRecoversCommittedRemoval(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	removed := startSessionCleanupTerminal(t, s, "removed")
	kept := startSessionCleanupTerminal(t, s, "kept")
	managed := startSessionCleanupTerminal(t, s, "managed")
	s.mu.Lock()
	s.managedLedger = map[string]*sshConnectionSnapshot{"managed": {}}
	s.mu.Unlock()

	info := hostExchange(t, s, hostapi.Request{Version: 1, ID: "info", Method: "server.info"})
	var capabilities hostapi.Info
	if err := json.Unmarshal(info.Result, &capabilities); err != nil || !capabilities.SessionCleanup {
		t.Fatalf("server.info did not advertise sessionLayoutCleanup: %s", info.Result)
	}
	const id = "close-after-disconnect"
	arguments := closePaneArguments("removed", true)
	before := exitCounter(s)
	client := dialStream(t, s)
	client.subscribe("cleanup", nil)
	client.expect("session.snapshot")
	closeRequest := hostapi.Request{Version: 1, ID: id, Identity: &s.host.identity, Method: "session.command",
		Payload: commandPayload(id, "pane.close", arguments)}
	client.send(closeRequest)
	client.conn.Close()

	waitForSession(t, s.host, "close from disconnected client", func(snapshot sessionSnapshot) bool {
		return exitPane(snapshot, "removed") == nil
	})
	receipt, code := runCommand(s.host, id, "pane.close", arguments)
	if code != "" || receipt.CommandID != id || receipt.Sequence != before+1 || exitCounter(s) != before+1 {
		t.Fatalf("unexpected commit or replay: %+v (%q)", receipt, code)
	}
	assertSessionCleanupFenced(t, s, "removed")
	deadline := time.Now().Add(5 * time.Second)
	for syscall.Kill(removed.pid, 0) == nil {
		if time.Now().After(deadline) {
			t.Fatal("removed terminal process did not exit")
		}
		time.Sleep(10 * time.Millisecond)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, term := range []*terminal{kept, managed} {
		if s.terminals[term.id] != term || s.cancelledIDs[term.id] || syscall.Kill(term.pid, 0) != nil {
			t.Fatalf("unaffected terminal %s was closed", term.id)
		}
	}
}

func assertSessionCleanupFenced(t *testing.T, s *server, id string) {
	t.Helper()
	req := sessionCleanupRequest(id)
	req.Recreate = true
	if _, err := s.get(req, 80, 24); err == nil || err.Error() != "terminal closed" {
		t.Fatalf("closed ID accepted attach: %v", err)
	}
}

func TestSessionCleanupFencesFirstAttachDuringCommit(t *testing.T) {
	s := sessionCleanupFixture(t)
	staged, proceed := make(chan struct{}), make(chan struct{})
	original := sessionCommands["pane.close"]
	gated := original
	gated.run = func(ctx context.Context, h *hostServices, tx *sql.Tx, arguments json.RawMessage, now time.Time) (*sessionEffect, error) {
		effect, err := original.run(ctx, h, tx, arguments, now)
		close(staged)
		<-proceed
		return effect, err
	}
	sessionCommands["pane.close"] = gated
	defer func() { sessionCommands["pane.close"] = original }()
	committed := make(chan string, 1)
	go func() {
		_, code := runCommand(s.host, "gated-close", "pane.close", closePaneArguments("removed", true))
		committed <- code
	}()
	released := false
	defer func() {
		if !released {
			close(proceed)
			<-committed
		}
	}()
	select {
	case <-staged:
	case code := <-committed:
		close(proceed)
		released = true
		t.Fatalf("close finished before staging: %q", code)
	case <-time.After(5 * time.Second):
		t.Fatal("close did not stage")
	}
	if s.mu.TryLock() {
		s.mu.Unlock()
		t.Fatal("attach is not locked out during commit")
	}
	attached := make(chan error, 1)
	go func() {
		_, err := s.get(sessionCleanupRequest("removed"), 80, 24)
		attached <- err
	}()
	close(proceed)
	released = true
	if code := <-committed; code != "" {
		t.Fatal(code)
	}
	if err := <-attached; err == nil || err.Error() != "terminal closed" {
		t.Fatalf("racing attach was not fenced: %v", err)
	}
}

func TestSSHSessionRemovalRetiresBinding(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	before := sessionRead(t, s.host)
	snapshot := testSSHConnectionSnapshot()
	snapshot.PaneID = "ssh-pane"
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: {snapshot: snapshot}}
	if _, _, code := resetSession(t, s.host, "stale"); code != "session_conflict" || snapshot.Closed {
		t.Fatal("uncommitted removal affected the process", code)
	}
	if _, _, code := resetSession(t, s.host, before.SessionRevision); code != "" {
		t.Fatal(code)
	}
	if !snapshot.Closed || len(s.listSSHConnections().Connections) != 0 {
		t.Fatal("committed removal left an open binding")
	}
}

func TestSSHCommittedRemovalFencesPendingLaunchDuringCleanup(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)

	active := testSSHConnectionSnapshot()
	active.PaneID, active.State = "ssh-pane", sshConnected
	cleanup := make(chan struct{})
	pending := testSSHConnectionSnapshot()
	pending.PaneID, pending.State = "pending", sshAccepted
	pending.Resource.ConnectionID = "aaaaaaaa-2222-3333-4444-555555555555"
	pending.Resource.TerminalID = "ssh-pending"
	connection := &sshConnection{snapshot: pending}
	s.sshConnections = map[string]*sshConnection{
		active.Resource.ConnectionID:  {snapshot: active, pasteCleanupDone: cleanup},
		pending.Resource.ConnectionID: connection,
	}
	closed := make(chan string, 1)
	go func() {
		_, code := runCommand(s.host, "close-ssh-tab", "tab.close", closeTabArguments("t2", true))
		closed <- code
	}()
	defer func() {
		close(cleanup)
		if code := <-closed; code != "" {
			t.Error(code)
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	for {
		var count int
		err := s.host.storage.WithDatabase(ctx, func(db *sql.DB) error {
			return db.QueryRowContext(ctx, "SELECT COUNT(*) FROM session_pane_tabs WHERE id = 'pending'").Scan(&count)
		})
		if err != nil {
			t.Fatal(err)
		}
		if count == 0 {
			break
		}
		time.Sleep(time.Millisecond)
	}
	s.launchSSHConnection(connection, 80, 24)
	s.mu.Lock()
	defer s.mu.Unlock()
	if pending.State == sshStarting || pending.State == sshAuthenticating || pending.State == sshFailed ||
		s.terminals[pending.Resource.TerminalID] != nil {
		t.Fatalf("launch ran after commit: %s", pending.State)
	}
}

func TestSlowSSHTeardownDoesNotHoldTheSessionLock(t *testing.T) {
	t.Parallel()
	s := sessionCleanupFixture(t)
	active := testSSHConnectionSnapshot()
	active.PaneID, active.State = "ssh-pane", sshConnected
	// The close waits here, as it does on a remote cleanup of pasted files.
	cleanup := make(chan struct{})
	s.sshConnections = map[string]*sshConnection{
		active.Resource.ConnectionID: {snapshot: active, pasteCleanupDone: cleanup},
	}
	closed := make(chan string, 1)
	go func() {
		_, code := runCommand(s.host, "close-ssh-tab", "tab.close", closeTabArguments("t2", true))
		closed <- code
	}()
	defer func() {
		close(cleanup)
		if code := <-closed; code != "" {
			t.Error(code)
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	for {
		var count int
		err := s.host.storage.WithDatabase(ctx, func(db *sql.DB) error {
			return db.QueryRowContext(ctx, "SELECT COUNT(*) FROM session_pane_tabs WHERE id = 'ssh-pane'").Scan(&count)
		})
		if err != nil {
			t.Fatal(err)
		}
		if count == 0 {
			break
		}
		time.Sleep(time.Millisecond)
	}
	free := make(chan struct{})
	go func() {
		s.host.sessionMu.Lock()
		s.host.sessionMu.Unlock()
		close(free)
	}()
	select {
	case <-free:
	case <-time.After(2 * time.Second):
		t.Fatal("the session lock was held across the SSH teardown")
	}
}

func TestCommittedOrdinaryRemovalClearsExitTombstone(t *testing.T) {
	t.Parallel()
	// Start with a process ledger from before session services were attached.
	s := testServer(t)
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "removed", Command: &launchCommand{
		Kind: "direct", Arguments: []string{"/bin/sh", "-c", "exit 17"},
	}}
	first := connectTest(t, s)
	first.send(t, attach)
	firstExit := first.kind(t, "exited")
	first.conn.Close()

	second := connectTest(t, s)
	second.send(t, attach)
	lateExit := second.kind(t, "exited")
	for _, exit := range []event{firstExit, lateExit} {
		if exit.ExitCode == nil || *exit.ExitCode != 17 {
			t.Fatalf("viewer lost the exit status: %+v", exit)
		}
	}
	restarted := &server{dir: s.dir, terminals: make(map[string]*terminal)}
	if err := restarted.loadLedger(); err != nil {
		t.Fatal(err)
	}
	afterRestart := restarted.observeContext(attach)
	if afterRestart.Type != "exited" || afterRestart.ExitCode == nil || *afterRestart.ExitCode != 17 {
		t.Fatalf("restart lost the exit: %+v", afterRestart)
	}
	waitForShells(t, s)
	s.host = sessionFixture(t)
	s.host.owner = s
	seedSession(t, s.host, sessionCleanupRows())
	if _, code := runCommand(s.host, "close-exited-pane", "pane.close", closePaneArguments("removed", true)); code != "" {
		t.Fatal(code)
	}
	s.mu.Lock()
	_, kept := s.ledger["removed"]
	s.mu.Unlock()
	if kept {
		t.Fatal("committed removal kept the exit tombstone")
	}
	second.send(t, attach)
	var reply event
	if err := second.decoder.Decode(&reply); err != nil || reply.Type != "error" || reply.Message != "terminal closed" {
		t.Fatalf("expected removed ID to be fenced, got %+v (%v)", reply, err)
	}
}
