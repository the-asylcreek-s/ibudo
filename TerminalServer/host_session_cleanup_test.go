package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"io"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func sessionCleanupFixture(t *testing.T) (*server, sessionReadResult, sessionSnapshot) {
	t.Helper()
	s := testServer(t)
	s.host = sessionFixture(t)
	s.host.owner = s
	sessionSQL(t, s.host, `
INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base','{}','now');
INSERT INTO session_workspaces VALUES ('base','window',0,'{}','now');
INSERT INTO session_workspace_tabs (id,window_id,workspace_id,position,payload,updated_at) VALUES ('tab','window','base',0,'{}','now');
INSERT INTO session_pane_tabs VALUES ('kept','tab',0,'terminal','{}','now');
INSERT INTO session_pane_tabs VALUES ('managed','tab',1,'terminal','{}','now');
INSERT INTO session_pane_tabs VALUES ('removed','tab',2,'terminal','{}','now');
INSERT INTO session_pane_tabs VALUES ('ssh-pane','tab',3,'sshTerminal','{}','now');`)
	before := sessionRead(t, s.host)
	next := before.Snapshot
	next.PaneTabs = next.PaneTabs[:1]
	return s, before, next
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

func sessionCleanupInput(t *testing.T, token string, snapshot sessionSnapshot, removals string) []byte {
	t.Helper()
	input, err := json.Marshal(sessionReplaceRequest{
		ExpectedSessionRevision: token, Snapshot: snapshot, RemovedTerminalIDs: json.RawMessage(removals),
	})
	if err != nil {
		t.Fatal(err)
	}
	return input
}

func TestSessionCleanupRefusalLeavesTerminalRunning(t *testing.T) {
	s, before, next := sessionCleanupFixture(t)
	term := startSessionCleanupTerminal(t, s, "removed")
	for _, tc := range []struct {
		name, token, removals, code string
		out                         io.Writer
	}{
		{"stale", "stale", `["removed","managed"]`, "session_conflict", io.Discard},
		{"missing", before.SessionRevision, `["removed"]`, "session_removal_mismatch", io.Discard},
		{"extra", before.SessionRevision, `["removed","managed","kept"]`, "session_removal_mismatch", io.Discard},
		{"null", before.SessionRevision, `null`, "invalid_request", io.Discard},
		{"duplicate", before.SessionRevision, `["removed","removed"]`, "invalid_request", io.Discard},
		{"staging failure", before.SessionRevision, `["removed","managed"]`, "storage_unavailable", failingSessionOutput{}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			input := sessionCleanupInput(t, tc.token, next, tc.removals)
			if _, code := s.host.writeSessionOperation(context.Background(), "replace", bytes.NewReader(input), tc.out, ""); code != tc.code {
				t.Fatalf("got %q, want %q", code, tc.code)
			}
			if got := startSessionCleanupTerminal(t, s, "removed"); got != term || syscall.Kill(term.pid, 0) != nil || s.host.currentRevision() != 0 ||
				sessionRead(t, s.host).SessionRevision != before.SessionRevision {
				t.Fatal("refusal changed the terminal or committed layout")
			}
		})
	}
	if _, _, code := sessionReplace(t, s.host, before.SessionRevision, next); code != "" {
		t.Fatal(code)
	}
	if got := startSessionCleanupTerminal(t, s, "removed"); got != term || syscall.Kill(term.pid, 0) != nil {
		t.Fatal("legacy replace closed the removed terminal")
	}
}

func TestSessionExitActivityIsDeliveredOnlyAfterCommitToOwner(t *testing.T) {
	s, before, next := sessionCleanupFixture(t)
	s.exitContexts = map[string]*terminalExitContext{"removed": {}}
	paneID, tabID, kind := "removed", "tab", "terminal"
	record := hostActivityRecord{
		ID: "exit", OccurredAt: time.Now().UTC().Format(time.RFC3339Nano),
		Category: "terminal", EventType: "terminal.process_exit.closed_pane",
		Severity: "info", Status: "succeeded", Summary: "Terminal process exit closed pane", AttentionState: "none",
		Context: hostActivityContext{PaneID: &paneID, WorkspaceTabID: &tabID, PaneKind: &kind},
	}
	ssh := testSSHConnectionSnapshot()
	ssh.PaneID = "ssh-pane"
	zero := 0
	ssh.State, ssh.ExitCode = sshDisconnected, &zero
	s.sshConnections = map[string]*sshConnection{ssh.Resource.ConnectionID: {snapshot: ssh}}
	sshRecord, sshKind := record, "sshTerminal"
	sshRecord.ID, sshRecord.Category = "ssh-exit", "ssh"
	sshRecord.Context.PaneID, sshRecord.Context.PaneKind = &ssh.PaneID, &sshKind
	peer := context.Background()
	owner := context.WithValue(peer, hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	read := func(ctx context.Context, payload string) sessionReadResult {
		t.Helper()
		var output bytes.Buffer
		if _, code := s.host.writeSessionOperation(ctx, "read", bytes.NewBufferString(payload), &output, ""); code != "" {
			t.Fatal(code)
		}
		var result sessionReadResult
		if err := json.Unmarshal(output.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
		return result
	}
	replace := func(revision string) string {
		t.Helper()
		input, err := json.Marshal(sessionReplaceRequest{
			ExpectedSessionRevision: revision, Snapshot: next,
			RemovedTerminalIDs: json.RawMessage(`["managed","removed"]`),
			ExitActivity:       []hostActivityRecord{record, record, sshRecord},
		})
		if err != nil {
			t.Fatal(err)
		}
		_, code := s.host.writeSessionOperation(peer, "replace", bytes.NewReader(input), io.Discard, "")
		return code
	}
	if code := replace("stale"); code != "session_conflict" || len(read(owner, `{"afterExitActivity":0}`).ExitActivity) != 0 {
		t.Fatal("uncommitted exit was published", code)
	}
	if code := replace(before.SessionRevision); code != "" {
		t.Fatal(code)
	}
	if got := read(peer, `{"afterExitActivity":0}`); got.ExitActivityCursor != nil || len(got.ExitActivity) != 0 {
		t.Fatal("forwarded peer received the owner delivery", got.ExitActivity)
	}
	if got := read(owner, "{}"); got.ExitActivityCursor == nil || *got.ExitActivityCursor != 1 || len(got.ExitActivity) != 0 {
		t.Fatal("new owner observer did not start at the current cursor", got.ExitActivity)
	}
	for range 2 {
		got := read(owner, `{"afterExitActivity":0}`)
		if len(got.ExitActivity) != 2 || got.ExitActivity[0].ID != record.ID || got.ExitActivity[1].ID != sshRecord.ID {
			t.Fatal("owner did not receive one committed outcome per exit", got.ExitActivity)
		}
	}
	if got := read(owner, `{"afterExitActivity":1}`); len(got.ExitActivity) != 0 {
		t.Fatal("acknowledged outcome was redelivered", got.ExitActivity)
	}
}

func TestSessionCleanupLostReplyRecoversCommittedRemoval(t *testing.T) {
	s, before, next := sessionCleanupFixture(t)
	removed := startSessionCleanupTerminal(t, s, "removed")
	kept := startSessionCleanupTerminal(t, s, "kept")
	managed := startSessionCleanupTerminal(t, s, "managed")
	// Exercise the runtime managed exclusion even if the persisted kind is wrong.
	s.mu.Lock()
	s.managedLedger = map[string]*sshConnectionSnapshot{"managed": {}}
	s.mu.Unlock()

	info := hostExchange(t, s, hostRequest{Version: 1, ID: "info", Method: "server.info"})
	var capabilities hostInfo
	if err := json.Unmarshal(info.Result, &capabilities); err != nil || !capabilities.SessionCleanup {
		t.Fatalf("server.info did not advertise sessionLayoutCleanup: %s", info.Result)
	}
	input := sessionCleanupInput(t, before.SessionRevision, next, `["removed"]`)
	exchange := func(op string, body hostExchangeRequest) hostRequest {
		wire, _ := json.Marshal(body)
		return hostRequest{Version: 1, ID: op, Identity: &s.host.identity, Method: "session.exchange." + op, Payload: wire}
	}
	call := func(op string, body hostExchangeRequest) hostExchangeReceipt {
		reply := hostExchange(t, s, exchange(op, body))
		var receipt hostExchangeReceipt
		if err := json.Unmarshal(reply.Result, &receipt); reply.Error != nil || err != nil {
			t.Fatalf("%s: %v (%v)", op, reply.Error, err)
		}
		return receipt
	}
	digest := sha256.Sum256(input)
	start := call("begin", hostExchangeRequest{Method: "replace", Size: int64(len(input)), Digest: hex.EncodeToString(digest[:])})
	handle := hostExchangeRequest{ID: start.ID}
	defer call("release", handle)
	call("append", hostExchangeRequest{ID: handle.ID, Data: input})
	client := connectTest(t, s)
	submit := exchange("submit", handle)
	client.send(t, request{Op: "service", Service: &submit})
	client.conn.Close()

	deadline := time.Now().Add(5 * time.Second)
	receipt := call("status", handle)
	for receipt.State != "completed" {
		if time.Now().After(deadline) {
			t.Fatal(receipt)
		}
		time.Sleep(time.Millisecond)
		receipt = call("status", handle)
	}
	if receipt.Error != "" || receipt.Revision != 1 || call("submit", handle) != receipt || s.host.currentRevision() != 1 {
		t.Fatalf("unexpected commit or replay: %+v", receipt)
	}
	assertSessionCleanupFenced(t, s, "removed")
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

func TestSessionCleanupClosesTerminalWhosePaneChangesKind(t *testing.T) {
	s, before, _ := sessionCleanupFixture(t)
	term := startSessionCleanupTerminal(t, s, "removed")
	next := before.Snapshot
	next.PaneTabs = append([]sessionPaneTab(nil), next.PaneTabs...)
	for i := range next.PaneTabs {
		if next.PaneTabs[i].ID == "removed" {
			next.PaneTabs[i].Kind = "browser"
		}
	}
	replace := func(removals string) string {
		input := sessionCleanupInput(t, before.SessionRevision, next, removals)
		_, code := s.host.writeSessionOperation(context.Background(), "replace", bytes.NewReader(input), io.Discard, "")
		return code
	}
	if code := replace(`[]`); code != "session_removal_mismatch" || syscall.Kill(term.pid, 0) != nil {
		t.Fatalf("a kind change kept the shell without naming it: %q", code)
	}
	if code := replace(`["removed"]`); code != "" {
		t.Fatal(code)
	}
	assertSessionCleanupFenced(t, s, "removed")
}

func assertSessionCleanupFenced(t *testing.T, s *server, id string) {
	t.Helper()
	req := sessionCleanupRequest(id)
	req.Recreate = true
	if _, err := s.get(req, 80, 24); err == nil || err.Error() != "terminal closed" {
		t.Fatalf("closed ID accepted attach: %v", err)
	}
}

type sessionCleanupCommitGate struct {
	staged, proceed chan struct{}
}

func (g sessionCleanupCommitGate) Write(data []byte) (int, error) {
	close(g.staged)
	<-g.proceed
	return len(data), nil
}

func TestSessionCleanupFencesFirstAttachDuringCommit(t *testing.T) {
	s, before, next := sessionCleanupFixture(t)
	input := sessionCleanupInput(t, before.SessionRevision, next, `["removed","managed"]`)
	gate := sessionCleanupCommitGate{make(chan struct{}), make(chan struct{})}
	committed := make(chan string, 1)
	go func() {
		_, code := s.host.writeSessionOperation(context.Background(), "replace", bytes.NewReader(input), gate, "")
		committed <- code
	}()
	select {
	case <-gate.staged:
	case code := <-committed:
		t.Fatalf("replace finished before staging: %q", code)
	case <-time.After(5 * time.Second):
		close(gate.proceed)
		t.Fatal("replace did not stage")
	}
	if s.mu.TryLock() {
		s.mu.Unlock()
		close(gate.proceed)
		t.Fatal("attach is not locked out during commit")
	}
	attached := make(chan error, 1)
	go func() {
		_, err := s.get(sessionCleanupRequest("removed"), 80, 24)
		attached <- err
	}()
	close(gate.proceed)
	if code := <-committed; code != "" {
		t.Fatal(code)
	}
	if err := <-attached; err == nil || err.Error() != "terminal closed" {
		t.Fatalf("racing attach was not fenced: %v", err)
	}
}

func TestSSHSessionRemovalRetiresBinding(t *testing.T) {
	s, before, next := sessionCleanupFixture(t)
	snapshot := testSSHConnectionSnapshot()
	snapshot.PaneID = "ssh-pane"
	s.sshConnections = map[string]*sshConnection{snapshot.Resource.ConnectionID: {snapshot: snapshot}}
	if _, _, code := sessionReplace(t, s.host, "stale", next); code != "session_conflict" || snapshot.Closed {
		t.Fatal("uncommitted removal affected the process", code)
	}
	if _, _, code := sessionReplace(t, s.host, before.SessionRevision, next); code != "" {
		t.Fatal(code)
	}
	if !snapshot.Closed || len(s.listSSHConnections().Connections) != 0 {
		t.Fatal("committed removal left an open binding")
	}
}

func TestSSHCommittedRemovalFencesPendingLaunchDuringCleanup(t *testing.T) {
	s, _, _ := sessionCleanupFixture(t)
	sessionSQL(t, s.host, "INSERT INTO session_pane_tabs VALUES ('pending', 'tab', 4, 'sshTerminal', '{}', 'now')")
	before := sessionRead(t, s.host)
	next := before.Snapshot
	next.PaneTabs = next.PaneTabs[:1]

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
	request := sessionReplaceRequest{ExpectedSessionRevision: before.SessionRevision, Snapshot: next}
	input, _ := json.Marshal(request)
	replaced := make(chan string, 1)
	go func() {
		_, code := s.host.writeSessionOperation(context.Background(), "replace", bytes.NewReader(input), io.Discard, "")
		replaced <- code
	}()
	defer func() {
		close(cleanup)
		if code := <-replaced; code != "" {
			t.Error(code)
		}
	}()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	for {
		var count int
		err := s.host.storage.withDatabase(ctx, func(db *sql.DB) error {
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

func TestCommittedOrdinaryRemovalClearsExitTombstone(t *testing.T) {
	s, initial, next := sessionCleanupFixture(t)
	s.host.terminalPolicyPath = filepath.Join(s.dir, "terminal-policy.json")
	if err := saveTerminalPolicy(s.host.terminalPolicyPath, []byte(`{"version":1,"whenLastPaneExits":"close_workspace_tab"}`)); err != nil {
		t.Fatal(err)
	}
	attach := request{Op: "attach", Backend: "ghostty", TerminalID: "removed", Command: &launchCommand{
		Kind: "direct", Arguments: []string{"/bin/sh", "-c", `printf '\033]7;file://localhost/tmp\007'; exit 17`},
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
		var wire map[string]json.RawMessage
		encoded, _ := json.Marshal(exit)
		if err := json.Unmarshal(encoded, &wire); err != nil {
			t.Fatal(err)
		}
		var ownerContext map[string]string
		if err := json.Unmarshal(wire["exitContext"], &ownerContext); err != nil {
			t.Fatalf("exit did not include owner inputs: %s", encoded)
		}
		if ownerContext["cwd"] != "/tmp" || ownerContext["policy"] != "close_workspace_tab" {
			t.Fatalf("exit changed owner inputs: %+v", ownerContext)
		}
	}
	restarted := &server{dir: s.dir, terminals: make(map[string]*terminal)}
	if err := restarted.loadLedger(); err != nil {
		t.Fatal(err)
	}
	afterRestart := restarted.observeContext(attach)
	if afterRestart.Type != "exited" || afterRestart.ExitContext == nil ||
		afterRestart.ExitContext.CWD != "/tmp" || afterRestart.ExitContext.Policy != "close_workspace_tab" {
		t.Fatalf("restart lost the exit context: %+v", afterRestart)
	}
	input := sessionCleanupInput(t, initial.SessionRevision, next, `["removed","managed"]`)
	if _, code := s.host.writeSessionOperation(context.Background(), "replace", bytes.NewReader(input), io.Discard, ""); code != "" {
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
