package main

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"
)

// sshRowPass runs one writer pass and fails the test on an error.
func sshRowPass(t *testing.T, h *hostServices) {
	t.Helper()
	if code := h.writeSSHRows(context.Background()); code != "" {
		t.Fatal(code)
	}
}

// rowConnection is the resource and state a pane row shows.
func rowConnection(t *testing.T, h *hostServices, paneID string) (*sshConnectionResource, *sshRowConnection) {
	t.Helper()
	payload := paneRowByID(t, h, paneID).Payload
	var row struct {
		Context struct {
			Connection *sshRowConnection `json:"connection"`
		} `json:"sshTerminalContext"`
	}
	if err := json.Unmarshal([]byte(payload), &row); err != nil {
		t.Fatal(err)
	}
	return sshPaneResource(payload), row.Context.Connection
}

func assertRowState(t *testing.T, h *hostServices, paneID string, state sshConnectionState, errorCode string) *sshConnectionResource {
	t.Helper()
	resource, connection := rowConnection(t, h, paneID)
	if resource == nil || connection == nil || connection.State != state || connection.Error != errorCode {
		t.Fatalf("pane %s shows %+v, %+v; want %s %q", paneID, resource, connection, state, errorCode)
	}
	return resource
}

// waitConnectionState waits for the pane's open connection to reach state.
func waitConnectionState(t *testing.T, h *hostServices, paneID string, state sshConnectionState) *sshConnection {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(10 * time.Millisecond) {
		h.owner.mu.Lock()
		c := h.owner.sshConnectionForPaneLocked(paneID)
		reached := c != nil && c.snapshot.State == state
		h.owner.mu.Unlock()
		if reached {
			return c
		}
	}
	t.Fatalf("pane %s never reached %s", paneID, state)
	return nil
}

// bindSSHConnection puts a connection in the ledger for a pane without starting
// a process, so a test can drive its transitions.
func bindSSHConnection(t *testing.T, h *hostServices, paneID string, state sshConnectionState) *sshConnection {
	t.Helper()
	connectionID, err := sshNewUUID()
	if err != nil {
		t.Fatal(err)
	}
	generation, err := sshNewUUID()
	if err != nil {
		t.Fatal(err)
	}
	resource := sshConnectionResource{Owner: h.identity, ConnectionID: connectionID, Generation: generation,
		TerminalID: "ssh-" + connectionID, ProfileID: "9AE01BE0-9527-4A9C-A1B1-EA9895319DE3", ProfileRevision: 1}
	c := &sshConnection{snapshot: &sshConnectionSnapshot{PaneID: paneID, Resource: resource, State: state}}
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	if h.owner.sshConnections == nil {
		h.owner.sshConnections = map[string]*sshConnection{}
		h.owner.managedLedger = map[string]*sshConnectionSnapshot{}
	}
	h.owner.sshConnections[connectionID] = c
	h.owner.managedLedger[resource.TerminalID] = c.snapshot
	return c
}

// changeSSHConnection applies a transition the way the server does.
func changeSSHConnection(h *hostServices, c *sshConnection, mutate func(*sshConnectionSnapshot)) {
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	mutate(c.snapshot)
	h.owner.sshChangedLocked(c)
}

func TestSSHRowWriterWritesLifecycleStates(t *testing.T) {
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, "N1")
	if _, code := runCommand(h, "c1", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
		t.Fatal(code)
	}
	resource := assertRowState(t, h, "N1", sshAccepted, "")

	// pass writes the pending change and checks it was one batch of one row.
	pass := func(state sshConnectionState, errorCode string) {
		t.Helper()
		counter := h.sessionCounter
		sshRowPass(t, h)
		if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "N1" {
			t.Fatalf("batch = %+v", batch)
		}
		assertRowState(t, h, "N1", state, errorCode)
	}
	c := waitConnectionState(t, h, "N1", sshAuthenticating)
	pass(sshAuthenticating, "")

	h.owner.mu.Lock()
	directory := c.directory
	h.owner.mu.Unlock()
	if err := os.WriteFile(filepath.Join(directory, "authenticated"), nil, 0o600); err != nil {
		t.Fatal(err)
	}
	waitConnectionState(t, h, "N1", sshConnected)
	pass(sshConnected, "")

	h.owner.mu.Lock()
	pid := h.owner.terminals[resource.TerminalID].pid
	h.owner.mu.Unlock()
	if err := syscall.Kill(pid, syscall.SIGKILL); err != nil {
		t.Fatal(err)
	}
	waitConnectionState(t, h, "N1", sshFailed)
	pass(sshFailed, "process_exited")
	if _, connection := rowConnection(t, h, "N1"); connection.ExitCode == nil {
		t.Fatal("a failed row has no exit code")
	}

	counter := h.sessionCounter
	sshRowPass(t, h)
	if h.sessionCounter != counter {
		t.Fatal("a pass with nothing changed recorded a batch")
	}
}

func TestSSHRowWriterIgnoresMilestonesAndHelper(t *testing.T) {
	h := paneCreateHost(t, true)
	c := bindSSHConnection(t, h, "ssh1", sshAccepted)
	sshRowPass(t, h)
	assertRowState(t, h, "ssh1", sshAccepted, "")

	counter := h.sessionCounter
	for _, mutate := range []func(*sshConnectionSnapshot){
		func(s *sshConnectionSnapshot) { s.State = sshStarting; s.recordStartupMilestone("connecting") },
		func(s *sshConnectionSnapshot) { s.StartedAt = 5; s.recordStartupMilestone("authenticating") },
		func(s *sshConnectionSnapshot) {
			s.Helper = &sshHelperSnapshot{State: "bootstrapping", Diagnostic: "free text"}
		},
		func(s *sshConnectionSnapshot) { s.Helper.State = "ready"; s.EndedAt = 9 },
	} {
		changeSSHConnection(h, c, mutate)
		if dirty, _ := h.owner.dirtySSHRows(false); len(dirty) != 0 {
			t.Fatal("a change the row does not show made it dirty")
		}
		sshRowPass(t, h)
	}
	if h.sessionCounter != counter {
		t.Fatalf("milestones and helper state recorded %d batches", h.sessionCounter-counter)
	}

	// The row never shows a disconnect that has not finished.
	changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State = sshConnected })
	sshRowPass(t, h)
	counter = h.sessionCounter
	changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State = sshDisconnecting })
	sshRowPass(t, h)
	if h.sessionCounter != counter {
		t.Fatal("disconnecting was written")
	}
	assertRowState(t, h, "ssh1", sshConnected, "")
}

func TestSSHRowWriterCoalescesOneBatch(t *testing.T) {
	h := paneCreateHost(t, true)
	first, second := bindSSHConnection(t, h, "ssh1", sshAccepted), bindSSHConnection(t, h, "ssh2", sshAccepted)
	sshRowPass(t, h)

	counter := h.sessionCounter
	for range 5 {
		changeSSHConnection(h, first, func(s *sshConnectionSnapshot) { s.State = sshAuthenticating })
		changeSSHConnection(h, second, func(s *sshConnectionSnapshot) { s.State = sshAuthenticating })
	}
	if len(h.sshRowWake) != 1 {
		t.Fatalf("pending wakes = %d, want 1", len(h.sshRowWake))
	}
	sshRowPass(t, h)
	if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) != 2 {
		t.Fatalf("batch = %+v", batch)
	}
	assertRowState(t, h, "ssh1", sshAuthenticating, "")
	assertRowState(t, h, "ssh2", sshAuthenticating, "")
}

// beforeStorageContext runs a hook the first time the writer uses its context
// after copying what changed, which is when it opens the transaction.
type beforeStorageContext struct {
	context.Context
	once sync.Once
	hook func()
}

func (c *beforeStorageContext) Err() error {
	c.once.Do(c.hook)
	return c.Context.Err()
}

func TestSSHRowWriterKeepsAChangeBetweenCopyAndCommitDirty(t *testing.T) {
	h := paneCreateHost(t, true)
	c := bindSSHConnection(t, h, "ssh1", sshAccepted)
	changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State = sshAuthenticating })

	ctx := &beforeStorageContext{Context: context.Background(), hook: func() {
		changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State = sshConnected })
	}}
	if code := h.writeSSHRows(ctx); code != "" {
		t.Fatal(code)
	}
	assertRowState(t, h, "ssh1", sshAuthenticating, "")

	counter := h.sessionCounter
	sshRowPass(t, h)
	lastBatch(t, h, counter)
	assertRowState(t, h, "ssh1", sshConnected, "")
}

func TestSSHRowWriterSkipsRemovedPane(t *testing.T) {
	closeArguments := func(paneID string) string {
		data, _ := json.Marshal(paneCloseArguments{PaneID: paneID, Acknowledged: true})
		return string(data)
	}
	for _, tc := range []struct {
		name   string
		remove func(*testing.T, *hostServices)
	}{
		{"pane.close", func(t *testing.T, h *hostServices) {
			if _, code := runCommand(h, "close", "pane.close", closeArguments("ssh1")); code != "" {
				t.Fatal(code)
			}
		}},
		{"tab.close", func(t *testing.T, h *hostServices) {
			if _, code := runCommand(h, "close", "tab.close", `{"workspaceTabID":"t2","acknowledged":true}`); code != "" {
				t.Fatal(code)
			}
		}},
		{"policy exit", func(t *testing.T, h *hostServices) { h.applyTerminalExit(context.Background(), "ssh1") }},
		{"row deleted under an open connection", func(t *testing.T, h *hostServices) {
			sessionSQL(t, h, "DELETE FROM session_pane_tabs WHERE id = 'ssh1'")
		}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := paneCreateHost(t, true)
			c := bindSSHConnection(t, h, "ssh1", sshAccepted)
			sshRowPass(t, h)
			tc.remove(t, h)
			counter := h.sessionCounter
			changeSSHConnection(h, c, func(s *sshConnectionSnapshot) { s.State = sshFailed; s.Error = "process_exited" })
			sshRowPass(t, h)
			if h.sessionCounter != counter {
				t.Fatal("the writer recorded a batch for a removed pane")
			}
			for _, pane := range sessionRead(t, h).Snapshot.PaneTabs {
				if pane.ID == "ssh1" {
					t.Fatal("the writer brought the row back")
				}
			}
		})
	}
}

func TestSSHRowWriterSkipsReplacedGeneration(t *testing.T) {
	h := paneCreateHost(t, true)
	old, current := bindSSHConnection(t, h, "ssh1", sshAccepted), bindSSHConnection(t, h, "ssh1", sshAccepted)
	// The row already belongs to the newer connection.
	payload, err := setSSHConnection(paneRowByID(t, h, "ssh1").Payload, current.snapshot.Resource, sshRowConnection{State: sshConnected})
	if err != nil {
		t.Fatal(err)
	}
	sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = ? WHERE id = 'ssh1'", payload)
	h.owner.mu.Lock()
	current.rowWritten, _ = current.snapshot.rowProjection()
	h.owner.mu.Unlock()
	counter := h.sessionCounter

	changeSSHConnection(h, old, func(s *sshConnectionSnapshot) { s.State = sshFailed; s.Error = "process_exited" })
	sshRowPass(t, h)
	if h.sessionCounter != counter {
		t.Fatal("a replaced connection wrote the row")
	}
	if resource := assertRowState(t, h, "ssh1", sshConnected, ""); resource.ConnectionID != current.snapshot.Resource.ConnectionID {
		t.Fatalf("row resource = %+v", resource)
	}
}

func TestSSHRowStartupMarksLostAndMigratesResource(t *testing.T) {
	h := paneCreateHost(t, true)
	s := h.owner
	// ssh1's row has no resource (an existing install); ssh2's shows a live
	// connection of the previous server.
	previous := hostIdentity{h.identity.ServerID, "retired"}
	one, two := bindSSHConnection(t, h, "ssh1", sshConnected).snapshot, bindSSHConnection(t, h, "ssh2", sshConnected).snapshot
	one.Resource.Owner, two.Resource.Owner = previous, previous
	s.mu.Lock()
	s.ledger = map[string]*int{one.Resource.TerminalID: nil, two.Resource.TerminalID: nil}
	s.mu.Unlock()
	payload, err := setSSHConnection(paneRowByID(t, h, "ssh2").Payload, two.Resource, sshRowConnection{State: sshConnected})
	if err != nil {
		t.Fatal(err)
	}
	sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = ? WHERE id = 'ssh2'", payload)
	s.mu.Lock()
	if err := s.saveLedger(); err != nil {
		t.Fatal(err)
	}
	s.mu.Unlock()

	restarted := &server{dir: s.dir, terminals: map[string]*terminal{}, host: h}
	h.owner = restarted
	if err := restarted.loadLedger(); err != nil {
		t.Fatal(err)
	}
	counter := h.sessionCounter
	h.writeSSHRowsAtStartup(context.Background())
	if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) != 2 {
		t.Fatalf("batch = %+v", batch)
	}
	for id, snapshot := range map[string]*sshConnectionSnapshot{"ssh1": one, "ssh2": two} {
		if resource := assertRowState(t, h, id, sshLost, "server_restarted"); resource.ConnectionID != snapshot.Resource.ConnectionID {
			t.Fatalf("%s row resource = %+v", id, resource)
		}
	}
}

func TestSSHRowStartupSweepMarksOrphanRowsLostOnce(t *testing.T) {
	// (a) A row with a resource and accepted, with no connection in the owner,
	// becomes lost/server_restarted after the startup pass and ssh.reconnect applies.
	t.Run("orphan row becomes lost and reconnect applies", func(t *testing.T) {
		h, profile := sshConnectHost(t)
		sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, '9AE01BE0-9527-4A9C-A1B1-EA9895319DE3', ?) WHERE id = 'ssh1'`, profile.ID)
		connID, err := sshNewUUID()
		if err != nil {
			t.Fatal(err)
		}
		generation, err := sshNewUUID()
		if err != nil {
			t.Fatal(err)
		}
		resource := sshConnectionResource{
			Owner: h.identity, ConnectionID: connID, Generation: generation,
			TerminalID: "ssh-" + connID, ProfileID: profile.ID, ProfileRevision: profile.Revision,
		}
		payload, err := setSSHConnection(paneRowByID(t, h, "ssh1").Payload, resource, sshRowConnection{State: sshAccepted})
		if err != nil {
			t.Fatal(err)
		}
		sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = ? WHERE id = 'ssh1'", payload)

		counter := h.sessionCounter
		h.writeSSHRowsAtStartup(context.Background())
		if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "ssh1" {
			t.Fatalf("batch = %+v", batch)
		}
		got := assertRowState(t, h, "ssh1", sshLost, "server_restarted")
		if got.ConnectionID != connID || got.Generation != generation {
			t.Fatalf("resource changed: %+v", got)
		}

		counter = h.sessionCounter
		if _, code := runCommand(h, "reconnect-orphan", "ssh.reconnect", sshReconnectArgumentsJSON("ssh1", &generation)); code != "" {
			t.Fatal(code)
		}
		if batch := lastBatch(t, h, counter); len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "ssh1" {
			t.Fatalf("reconnect batch = %+v", batch)
		}
		reconnected := assertRowState(t, h, "ssh1", sshAccepted, "")
		if reconnected.Generation == generation {
			t.Fatalf("reconnect kept old generation: %+v", reconnected)
		}
	})

	// (b) A row already failed is not rewritten; (c) a row whose connection the
	// owner has is written from the connection, not marked lost; (d) the sweep
	// does not run again on a later pass.
	t.Run("preserves failed, writes known, and sweeps only once", func(t *testing.T) {
		h := paneCreateHost(t, true)
		failedConnID, err := sshNewUUID()
		if err != nil {
			t.Fatal(err)
		}
		failedGen, err := sshNewUUID()
		if err != nil {
			t.Fatal(err)
		}
		failedRes := sshConnectionResource{
			Owner: h.identity, ConnectionID: failedConnID, Generation: failedGen,
			TerminalID: "ssh-" + failedConnID, ProfileID: "9AE01BE0-9527-4A9C-A1B1-EA9895319DE3", ProfileRevision: 1,
		}
		failedPayload, err := setSSHConnection(paneRowByID(t, h, "ssh1").Payload, failedRes, sshRowConnection{State: sshFailed, Error: "process_exited"})
		if err != nil {
			t.Fatal(err)
		}
		sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = ? WHERE id = 'ssh1'", failedPayload)

		known := bindSSHConnection(t, h, "ssh2", sshConnected)

		counter := h.sessionCounter
		h.writeSSHRowsAtStartup(context.Background())
		batch := lastBatch(t, h, counter)
		if len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "ssh2" {
			t.Fatalf("batch = %+v, want only ssh2", batch)
		}
		assertRowState(t, h, "ssh1", sshFailed, "process_exited")
		if got := assertRowState(t, h, "ssh2", sshConnected, ""); got.ConnectionID != known.snapshot.Resource.ConnectionID {
			t.Fatalf("ssh2 resource = %+v", got)
		}

		// Make ssh2 an orphan after the startup sweep has already succeeded.
		h.owner.mu.Lock()
		delete(h.owner.sshConnections, known.snapshot.Resource.ConnectionID)
		h.owner.mu.Unlock()

		counter = h.sessionCounter
		sshRowPass(t, h)
		if h.sessionCounter != counter {
			t.Fatal("startup sweep ran again on a later pass")
		}
		assertRowState(t, h, "ssh2", sshConnected, "")
	})
}

func TestSessionReplaceKeepsSSHServerKeys(t *testing.T) {
	h := paneCreateHost(t, true)
	c := bindSSHConnection(t, h, "ssh1", sshConnected)
	sshRowPass(t, h)
	stored := paneRowByID(t, h, "ssh1").Payload
	counter := h.sessionCounter

	replaceWith := func(edit func(snapshot *sessionSnapshot)) {
		t.Helper()
		read := sessionRead(t, h)
		edit(&read.Snapshot)
		if _, _, code := sessionReplace(t, h, read.SessionRevision, read.Snapshot); code != "" {
			t.Fatal(code)
		}
	}
	editPane := func(id string, edit func(map[string]json.RawMessage)) func(*sessionSnapshot) {
		return func(snapshot *sessionSnapshot) {
			for i, pane := range snapshot.PaneTabs {
				if pane.ID != id {
					continue
				}
				payload, err := editSSHContext(pane.Payload, func(fields map[string]json.RawMessage) (bool, error) {
					edit(fields)
					return true, nil
				})
				if err != nil {
					t.Fatal(err)
				}
				snapshot.PaneTabs[i].Payload = payload
			}
		}
	}

	// An app that no longer encodes the keys.
	replaceWith(editPane("ssh1", func(fields map[string]json.RawMessage) {
		delete(fields, "serverResource")
		delete(fields, "connection")
	}))
	if got := paneRowByID(t, h, "ssh1").Payload; got != stored {
		t.Fatalf("replace without the keys changed the row:\n%s\n%s", got, stored)
	}

	// An app holding an older generation and state.
	older := c.snapshot.Resource
	older.Generation = "11111111-2222-3333-4444-555555555555"
	replaceWith(editPane("ssh1", func(fields map[string]json.RawMessage) {
		fields["serverResource"], _ = encodeJSON(older)
		fields["connection"], _ = encodeJSON(sshRowConnection{State: sshAccepted})
	}))
	if got := paneRowByID(t, h, "ssh1").Payload; got != stored {
		t.Fatalf("replace with older keys changed the row:\n%s\n%s", got, stored)
	}
	if h.sessionCounter == counter {
		t.Fatal("the replaces recorded no batch")
	}

	// A new SSH pane gets none, whatever the app sent.
	replaceWith(func(snapshot *sessionSnapshot) {
		fresh := pcSSHRow("fresh", "t3", 1)
		fresh.Payload = strings.Replace(fresh.Payload, `"sshTerminalContext":{`,
			`"sshTerminalContext":{"connection":{"state":"connected"},"serverResource":{"connectionID":"X"},`, 1)
		snapshot.PaneTabs = append(snapshot.PaneTabs, fresh)
		for i, layout := range snapshot.LayoutSnapshots {
			if layout.WorkspaceTabID != "t3" {
				continue
			}
			state, err := decodeLayoutPayload(layout.Payload)
			if err != nil {
				t.Fatal(err)
			}
			slot := &state.LayoutState.SlotRecords[0]
			slot.ContentIDs = append(slot.ContentIDs, "fresh")
			if snapshot.LayoutSnapshots[i].Payload, err = state.encode(); err != nil {
				t.Fatal(err)
			}
		}
	})
	if resource, connection := rowConnection(t, h, "fresh"); resource != nil || connection != nil {
		t.Fatalf("a new pane got %+v, %+v", resource, connection)
	}
	assertRowState(t, h, "ssh1", sshConnected, "")

	// A stored payload that does not parse must not let app-sent server keys through.
	sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = 'not-json' WHERE id = 'ssh2'")
	replaceWith(func(snapshot *sessionSnapshot) {
		for i, pane := range snapshot.PaneTabs {
			if pane.ID != "ssh2" {
				continue
			}
			replacement := pcSSHRow("ssh2", pane.WorkspaceTabID, 1)
			replacement.Payload = strings.Replace(replacement.Payload, `"sshTerminalContext":{`,
				`"sshTerminalContext":{"connection":{"state":"connected"},"serverResource":{"connectionID":"X"},`, 1)
			snapshot.PaneTabs[i].Payload = replacement.Payload
		}
	})
	if resource, connection := rowConnection(t, h, "ssh2"); resource != nil || connection != nil {
		t.Fatalf("corrupt stored row let app-sent keys through: %+v, %+v", resource, connection)
	}
}

// appReplaceWithoutServerKeys writes the whole session back the way the app does: the pane row
// without the keys the server owns.
func appReplaceWithoutServerKeys(t *testing.T, h *hostServices, paneID string) {
	t.Helper()
	read := sessionRead(t, h)
	for i, pane := range read.Snapshot.PaneTabs {
		if pane.ID != paneID {
			continue
		}
		payload, err := editSSHContext(pane.Payload, func(fields map[string]json.RawMessage) (bool, error) {
			delete(fields, "serverResource")
			delete(fields, "connection")
			return true, nil
		})
		if err != nil {
			t.Fatal(err)
		}
		read.Snapshot.PaneTabs[i].Payload = payload
	}
	if _, _, code := sessionReplace(t, h, read.SessionRevision, read.Snapshot); code != "" {
		t.Fatal(code)
	}
}

// Tool comments and tools.open find the SSH pane by the terminal id in its row.
func TestSSHToolPaneIsFoundAfterAppReplace(t *testing.T) {
	f := newLinkFixture(t)
	h, connection := sshLinkHost(t, f.root)
	pinSessionIDs(t, "N1")
	terminalID := connection.snapshot.Resource.TerminalID
	appReplaceWithoutServerKeys(t, h, "ssh1")

	h.sessionMu.Lock()
	pane, code := h.committedToolPane(context.Background(), "sshTerminal", terminalID)
	h.sessionMu.Unlock()
	if code != "" || pane.id != "ssh1" {
		t.Fatalf("tool comment lookup after the replace: %q, %+v", code, pane)
	}
	if code := openSSH(h, connection, filepath.Join(f.root, "a.txt"), f.root); code != "" {
		t.Fatalf("tools.open from the SSH pane after the replace: %q", code)
	}
}

func TestSSHLinkOpenWorksAfterAppReplace(t *testing.T) {
	f := newLinkFixture(t)
	helper, session := sshLinkHelper(t, f.root)
	h, profile := sshConnectHost(t)
	pinSessionIDs(t, "N1", "N2")
	if _, code := runCommand(h, "connect", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
		t.Fatal(code)
	}
	c := waitConnectionState(t, h, "N1", sshAuthenticating)
	h.owner.mu.Lock()
	c.snapshot.State, c.snapshot.Helper, c.helper = sshConnected, helper, session
	h.owner.mu.Unlock()

	appReplaceWithoutServerKeys(t, h, "N1")

	reply, code := runCommand(h, "link", "link.open", linkArguments("t1", "N1", filepath.Join(f.root, "a.txt"), ""))
	if code != "" || reply.Created["outcome"] != "created" {
		t.Fatalf("link.open from the SSH pane: %q, %v", code, reply.Created)
	}
}

func TestSSHRowWriterUnderConcurrentTransitionsAndCommands(t *testing.T) {
	h, profile := sshConnectHost(t)
	ctx, cancel := context.WithCancel(context.Background())
	stopped := make(chan struct{})
	go func() { h.runSSHRowWriter(ctx); close(stopped) }()
	t.Cleanup(func() { cancel(); <-stopped })

	first, second := bindSSHConnection(t, h, "ssh1", sshAccepted), bindSSHConnection(t, h, "ssh2", sshAccepted)
	h.wakeSSHRows()
	pinSessionIDs(t, "N1", "N2")
	failure := 1
	transitions := []func(*sshConnectionSnapshot){
		func(s *sshConnectionSnapshot) { s.State = sshStarting },
		func(s *sshConnectionSnapshot) { s.State = sshAuthenticating },
		func(s *sshConnectionSnapshot) { s.State = sshConnected },
		func(s *sshConnectionSnapshot) { s.State = sshDisconnecting },
		func(s *sshConnectionSnapshot) { s.State, s.Error, s.ExitCode = sshFailed, "process_exited", &failure },
	}
	var wg sync.WaitGroup
	for _, c := range []*sshConnection{first, second} {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for _, step := range transitions {
				changeSSHConnection(h, c, step)
				time.Sleep(2 * time.Millisecond)
			}
		}()
	}
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := range 30 {
			id := "rename" + string(rune('a'+i))
			if _, code := runCommand(h, id, "pane.rename", renameArguments("p1", "title "+id)); code != "" {
				t.Error(code)
			}
		}
	}()
	wg.Add(1)
	go func() {
		defer wg.Done()
		// Connect, then close the pane while its connection is still moving.
		if _, code := runCommand(h, "connect", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
			t.Error(code)
			return
		}
		closeArguments, _ := json.Marshal(paneCloseArguments{PaneID: "N1", Acknowledged: true})
		if _, code := runCommand(h, "close", "pane.close", string(closeArguments)); code != "" {
			t.Error(code)
		}
	}()
	finished := make(chan struct{})
	go func() { wg.Wait(); close(finished) }()
	select {
	case <-finished:
	case <-time.After(30 * time.Second):
		t.Fatal("deadlock: transitions and commands did not finish")
	}

	// No final state was lost.
	for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(10 * time.Millisecond) {
		_, one := rowConnection(t, h, "ssh1")
		_, two := rowConnection(t, h, "ssh2")
		if one != nil && two != nil && one.State == sshFailed && two.State == sshFailed {
			break
		}
		if time.Now().After(deadline) {
			t.Fatalf("rows end at %+v and %+v", one, two)
		}
	}
	assertRowState(t, h, "ssh1", sshFailed, "process_exited")
	assertRowState(t, h, "ssh2", sshFailed, "process_exited")
}

// TestSSHConnectionRowExportFixtures writes SSH pane rows in each connection
// state for the Swift decoder test in IbudoTests/SessionPaneCreateFixtureTests.swift.
// Run with IBUDO_PANE_FIXTURE_DIR=$PWD/testdata/panes.
func TestSSHConnectionRowExportFixtures(t *testing.T) {
	dir := os.Getenv("IBUDO_PANE_FIXTURE_DIR")
	if dir == "" {
		t.Skip("set IBUDO_PANE_FIXTURE_DIR to export the SSH pane rows")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	exitCode := 255
	for i, tc := range []struct {
		name   string
		change func(*sshConnectionSnapshot)
	}{
		{"ssh-profile-connected", func(s *sshConnectionSnapshot) { s.State = sshConnected }},
		{"ssh-profile-failed", func(s *sshConnectionSnapshot) { s.State, s.Error, s.ExitCode = sshFailed, "process_exited", &exitCode }},
		{"ssh-profile-lost", func(s *sshConnectionSnapshot) { s.State, s.Error = sshLost, "server_restarted" }},
	} {
		h, profile := sshConnectHost(t)
		paneID := "7B5C1E2A-0000-4000-8000-00000000010" + string(rune('1'+i))
		pinSessionIDs(t, paneID)
		if _, code := runCommand(h, tc.name, "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
			t.Fatal(code)
		}
		changeSSHConnection(h, waitConnectionState(t, h, paneID, sshAuthenticating), tc.change)
		sshRowPass(t, h)
		exportSSHRow(t, h, dir, tc.name, paneID, profile.ID, i+1)
	}

	// A reconnect puts a new attempt, accepted, in the failed one's place.
	h, profile := sshConnectHost(t)
	const paneID = "7B5C1E2A-0000-4000-8000-000000000104"
	pinSessionIDs(t, paneID)
	if _, code := runCommand(h, "connect", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
		t.Fatal(code)
	}
	failed := waitConnectionState(t, h, paneID, sshAuthenticating)
	generation := failed.snapshot.Resource.Generation
	changeSSHConnection(h, failed, func(s *sshConnectionSnapshot) { s.State, s.Error, s.ExitCode = sshFailed, "process_exited", &exitCode })
	sshRowPass(t, h)
	if _, code := runCommand(h, "reconnect", "ssh.reconnect", sshReconnectArgumentsJSON(paneID, &generation)); code != "" {
		t.Fatal(code)
	}
	exportSSHRow(t, h, dir, "ssh-profile-reconnected", paneID, profile.ID, 4)
}

// exportSSHRow writes the pane's row with its random ids replaced by fixed ones.
func exportSSHRow(t *testing.T, h *hostServices, dir, name, paneID, profileID string, number int) {
	t.Helper()
	row := paneRowByID(t, h, paneID)
	resource := sshPaneResource(row.Payload)
	row.UpdatedAt = "2027-01-15T09:00:00.000Z"
	row.Payload = strings.NewReplacer(
		profileID, "9AE01BE0-9527-4A9C-A1B1-EA9895319DE3",
		resource.ConnectionID, fmt.Sprintf("C0000000-0000-4000-8000-00000000010%d", number),
		resource.Generation, fmt.Sprintf("A0000000-0000-4000-8000-00000000010%d", number),
	).Replace(row.Payload)
	data, err := json.MarshalIndent(row, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, name+".json"), append(data, '\n'), 0o644); err != nil {
		t.Fatal(err)
	}
}
