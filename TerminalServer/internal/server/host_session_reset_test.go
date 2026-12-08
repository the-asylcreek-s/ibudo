package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func TestSessionResetAndAcknowledgeKeepOpaqueKeys(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	sessionSQL(t, h, `INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base','not JSON','now');
 INSERT INTO session_workspaces VALUES ('base','window',1,'{}','now');
 INSERT INTO session_workspace_tabs (id,window_id,workspace_id,position,payload,updated_at) VALUES ('tab','window','base',0,'{}','now');
 INSERT INTO session_reset_terminals VALUES ('previous');`)
	if legacy := sessionRead(t, h); legacy.Lineage != nil {
		t.Fatal("legacy read included lineage")
	}
	const lineageRead = `{"includeLineage":true}`
	before := sessionReadPayload(t, h, lineageRead)
	if before.Lineage == nil || before.Lineage.ResetCounter != 0 {
		t.Fatal(before.Lineage)
	}
	key := "\nibudo-reset-v1:opaque payload"
	var reply bytes.Buffer
	run := func(method string, request any, out *bytes.Buffer) (uint64, string) {
		t.Helper()
		data, err := json.Marshal(request)
		if err != nil {
			t.Fatal(err)
		}
		return h.writeSessionOperation(context.Background(), method, bytes.NewReader(data), out, "")
	}
	req := sessionResetRequest{"stale", sessionResetKeys{[]string{key, key, "local"}}}
	if _, code := run("reset", req, &reply); code != "session_conflict" {
		t.Fatal(code)
	}
	unchanged := sessionReadPayload(t, h, lineageRead)
	if !reflect.DeepEqual(unchanged, before) || h.currentRevision() != 0 {
		t.Fatal("stale reset changed state")
	}
	req.ExpectedSessionRevision = before.SessionRevision
	if revision, code := run("reset", req, &reply); revision != 1 || code != "" {
		t.Fatal(revision, code)
	}
	var reset sessionResetResult
	if err := json.Unmarshal(reply.Bytes(), &reset); err != nil {
		t.Fatal(err)
	}
	after := sessionReadPayload(t, h, lineageRead)
	if after.SessionRevision != reset.SessionRevision || after.SessionRevision == before.SessionRevision ||
		!reflect.DeepEqual(reset.RemovedTabs, []sessionRemovedTab{{"base", "tab"}}) || len(after.Snapshot.Windows) != 0 ||
		!reflect.DeepEqual(after.ResetTerminals, []string{key, "local", "previous"}) {
		t.Fatal(reset, after)
	}
	if after.Lineage == nil || after.Lineage.ResetCounter != 1 || after.Lineage.DatabaseGeneration != before.Lineage.DatabaseGeneration {
		t.Fatal(after.Lineage)
	}
	reply.Reset()
	if revision, code := run("acknowledgeReset", sessionResetKeys{[]string{key, "already gone", key}}, &reply); revision != 1 || code != "" {
		t.Fatal(revision, code)
	}
	final := sessionReadPayload(t, h, lineageRead)
	if final.SessionRevision != after.SessionRevision || h.currentRevision() != 1 ||
		!reflect.DeepEqual(final.Lineage, after.Lineage) ||
		!reflect.DeepEqual(final.ResetTerminals, []string{"local", "previous"}) {
		t.Fatal(final)
	}
	reply.Reset()
	if revision, code := run("acknowledgeReset", sessionResetKeys{final.ResetTerminals}, &reply); revision != 1 || code != "" {
		t.Fatal(revision, code)
	}
	bootstrapped := bootstrapSession(t, h, "after-reset")
	repopulated := sessionReadPayload(t, h, lineageRead)
	if bootstrapped.Sequence != 2 || len(repopulated.Snapshot.Windows) != 1 ||
		len(repopulated.Snapshot.PaneTabs) != 1 || repopulated.Snapshot.PaneTabs[0].ID != bootstrapped.Created["paneID"] ||
		len(repopulated.ResetTerminals) != 0 || !reflect.DeepEqual(repopulated.Lineage, after.Lineage) {
		t.Fatal(bootstrapped, repopulated)
	}
}

func TestSessionResetRollsBackWhenResultCannotBeStaged(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	sessionSQL(t, h, "INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base','payload','now')")
	const lineageRead = `{"includeLineage":true}`
	before := sessionReadPayload(t, h, lineageRead)
	data, _ := json.Marshal(sessionResetRequest{before.SessionRevision, sessionResetKeys{[]string{"key"}}})
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(data), failingSessionOutput{}, ""); code != "storage_unavailable" {
		t.Fatal(code)
	}
	if !reflect.DeepEqual(sessionReadPayload(t, h, lineageRead), before) || h.currentRevision() != 0 {
		t.Fatal("failed reset changed state")
	}
	for _, input := range []string{`{"expectedSessionRevision":"token"}`, `{"expectedSessionRevision":"token","resetTerminals":[""]}`} {
		if _, code := h.writeSessionOperation(context.Background(), "reset", strings.NewReader(input), &bytes.Buffer{}, ""); code != "invalid_request" {
			t.Fatal(code)
		}
	}
}

func TestServerStartupDrainsSessionReset(t *testing.T) {
	t.Parallel()
	dir := serverProcessTestDir(t)
	h, err := newHostServices(dir, "previous")
	if err != nil {
		t.Fatal(err)
	}

	ssh := testSSHConnectionSnapshot()
	ssh.Resource.Owner = h.identity
	ssh.Resource.TerminalID = "ssh-" + ssh.Resource.ConnectionID
	ssh.Resource.OperationID = "44444444-2222-3333-4444-555555555555"
	pendingKey := resetTestKey(managedResetIntent{
		Kind: "pendingSSH", PaneID: "ssh-pane", ServerID: h.identity.ServerID,
		Epoch: h.identity.Epoch, OperationID: ssh.Resource.OperationID,
	})
	managed := *ssh
	managed.Resource.ConnectionID = "55555555-2222-3333-4444-555555555555"
	managed.Resource.TerminalID = "ssh-" + managed.Resource.ConnectionID
	managed.Resource.OperationID = ""
	managedKey := resetTestKey(managedResetIntent{
		Kind: "managedSSH", PaneID: "other-ssh-pane", ServerID: h.identity.ServerID, Epoch: h.identity.Epoch,
		ConnectionID: managed.Resource.ConnectionID, TerminalID: managed.Resource.TerminalID, Generation: managed.Resource.Generation,
	})
	before := sessionRead(t, h)
	payload, err := json.Marshal(sessionResetRequest{
		before.SessionRevision, sessionResetKeys{[]string{"reset-pane", "adopted-pane", "missing-pane", pendingKey, managedKey}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(payload), &bytes.Buffer{}, ""); code != "" {
		t.Fatal(code)
	}
	// A later layout can adopt a key before the reset is acknowledged.
	sessionSQL(t, h, `INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base','{}','now');
 INSERT INTO session_workspaces VALUES ('base','window',1,'{}','now');
 INSERT INTO session_workspace_tabs (id,window_id,workspace_id,position,payload,updated_at) VALUES ('tab','window','base',0,'{}','now');
 INSERT INTO session_pane_tabs (id,workspace_tab_id,position,kind,payload,updated_at) VALUES ('adopted-pane','tab',0,'terminal','{}','now');`)
	ledgerPath := filepath.Join(dir, "terminals.json")
	ledger, err := json.Marshal([]ledgerEntry{
		{ID: "reset-pane"}, {ID: "adopted-pane"}, {ID: "unrelated-pane"},
		{ID: ssh.Resource.TerminalID, Managed: ssh}, {ID: managed.Resource.TerminalID, Managed: &managed},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(ledgerPath, ledger, 0600); err != nil {
		t.Fatal(err)
	}

	startShutdownServer(t, filepath.Join(dir, "s"))

	entries, parseErr, readErr := readLedger(ledgerPath)
	if parseErr != nil || readErr != nil {
		t.Fatal(parseErr, readErr)
	}
	remaining := make(map[string]ledgerEntry)
	for _, entry := range entries {
		remaining[entry.ID] = entry
	}
	if _, ok := remaining["reset-pane"]; ok {
		t.Error("startup kept the reset terminal in the ledger")
	}
	for _, id := range []string{"adopted-pane", "unrelated-pane"} {
		if _, ok := remaining[id]; !ok {
			t.Errorf("startup removed %s", id)
		}
	}
	for _, id := range []string{ssh.Resource.TerminalID, managed.Resource.TerminalID} {
		if got := remaining[id].Managed; got != nil {
			t.Errorf("startup kept unreferenced reset SSH resource %s: %+v", id, got)
		}
	}
	if keys := sessionRead(t, h).ResetTerminals; len(keys) != 0 {
		t.Errorf("startup left reset keys: %q", keys)
	}
}

type sessionWaitContext struct {
	context.Context
	waiting chan struct{}
}

func (c sessionWaitContext) Done() <-chan struct{} {
	close(c.waiting)
	return c.Context.Done()
}

func TestSessionConcurrentResetsPublishOnlyOneChange(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	initial := sessionRead(t, h)
	h.invalidate(hostapi.DomainActivity) // Other services publish on the same host cursor.
	sessionSQL(t, h, "INSERT INTO session_reset_terminals VALUES ('preserve')")
	sessionSQL(t, h, "CREATE TABLE unrelated(id TEXT); INSERT INTO unrelated VALUES ('preserve')")
	input, _ := json.Marshal(sessionResetRequest{initial.SessionRevision, sessionResetKeys{[]string{}}})
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	waiter := make(chan hostapi.Response, 1)
	waiting := make(chan struct{})
	go func() {
		waiter <- h.execute(sessionWaitContext{ctx, waiting}, hostapi.Request{Version: 1, ID: "wait", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":1}`)})
	}()
	select {
	case <-waiting:
	case reply := <-waiter:
		t.Fatalf("wait returned before a change: %+v", reply)
	case <-ctx.Done():
		t.Fatal("waiter never reached changes.wait")
	}
	codes := make(chan string, 2)
	for range 2 {
		go func() {
			_, code := h.writeSessionOperation(ctx, "reset", bytes.NewReader(input), io.Discard, "")
			codes <- code
		}()
	}
	first, second := <-codes, <-codes
	if !((first == "" && second == "session_conflict") || (first == "session_conflict" && second == "")) {
		t.Fatal(first, second)
	}
	if reply := <-waiter; reply.Error != nil || reply.Revision != 2 {
		t.Fatalf("wait reply: %+v", reply)
	}
	if h.currentRevision() != 2 {
		t.Fatal("losing writer invalidated")
	}
	secondRead := sessionRead(t, h)
	if secondRead.SessionRevision == initial.SessionRevision {
		t.Fatal("same-content commit reused token")
	}
	for _, table := range []string{"session_reset_terminals", "unrelated"} {
		err := h.storage.WithDatabase(ctx, func(db *sql.DB) error {
			var id string
			if err := db.QueryRow("SELECT id FROM " + table).Scan(&id); err != nil {
				return err
			}
			if id != "preserve" {
				return errors.New("unrelated row changed")
			}
			return nil
		})
		if err != nil {
			t.Fatal(table, err)
		}
	}
}

func TestSessionResetRollbackAndRemovedTabs(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	sessionSQL(t, h, `INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base','legacy','now');
 INSERT INTO session_workspaces VALUES ('base','window',1,'{}','now');
 INSERT INTO session_workspace_tabs (id,window_id,workspace_id,position,payload,updated_at) VALUES ('removed','window','base',0,'{}','now');`)
	initial := sessionRead(t, h)
	sessionSQL(t, h, "CREATE TRIGGER reject_session_write BEFORE DELETE ON session_windows BEGIN SELECT RAISE(ABORT, 'fixture'); END;")
	if _, _, code := resetSession(t, h, initial.SessionRevision, "failed-key"); code != "storage_unavailable" {
		t.Fatal(code)
	}
	sessionSQL(t, h, "DROP TRIGGER reject_session_write")
	input, _ := json.Marshal(sessionResetRequest{initial.SessionRevision, sessionResetKeys{[]string{"failed-key"}}})
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(input), failingSessionOutput{}, ""); code != "storage_unavailable" {
		t.Fatal(code)
	}
	if h.currentRevision() != 0 || sessionRead(t, h).SessionRevision != initial.SessionRevision || len(sessionRead(t, h).ResetTerminals) != 0 {
		t.Fatal("failed write changed rows or cursor")
	}
	sessionSQL(t, h, "UPDATE session_windows SET payload='legacy edit'")
	if _, _, code := resetSession(t, h, initial.SessionRevision, "failed-key"); code != "session_conflict" {
		t.Fatal(code)
	}
	current := sessionRead(t, h)
	result, revision, code := resetSession(t, h, current.SessionRevision, "committed-key")
	if code != "" || revision != 1 || len(result.RemovedTabs) != 1 || result.RemovedTabs[0] != (sessionRemovedTab{"base", "removed"}) {
		t.Fatal(result, revision, code)
	}
	read := sessionRead(t, h)
	if read.SessionRevision != result.SessionRevision || len(read.Snapshot.Windows) != 0 || !slices.Equal(read.ResetTerminals, []string{"committed-key"}) || len(read.Snapshot.WorkspaceTabs) != 0 {
		t.Fatal(read)
	}
}

func TestSessionRevisionExpiresWithEpochAndDatabaseGeneration(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	const lineageRead = `{"includeLineage":true}`
	initial := sessionReadPayload(t, h, lineageRead)
	if initial.Lineage == nil || initial.Lineage.DatabaseGeneration != h.storage.Generation() || initial.Lineage.ResetCounter != 0 {
		t.Fatal(initial.Lineage)
	}
	restarted := &hostServices{identity: hostapi.Identity{ServerID: h.identity.ServerID, Epoch: "restarted"}, storage: h.storage, changed: make(chan struct{})}
	if _, _, code := resetSession(t, restarted, initial.SessionRevision); code != "session_conflict" {
		t.Fatal(code)
	}
	// Replace storage with a fresh database with the same empty rows.
	h.storage = sessionFixture(t).storage
	if read := sessionReadPayload(t, h, lineageRead); read.Lineage == nil || read.Lineage.DatabaseGeneration != h.storage.Generation() {
		t.Fatal(read.Lineage)
	}
	if _, _, code := resetSession(t, h, initial.SessionRevision); code != "session_conflict" {
		t.Fatal(code)
	}
}
