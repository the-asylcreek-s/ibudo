package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"os"
	"strings"
	"testing"
	"time"
)

func sessionRead(t *testing.T, h *hostServices) sessionReadResult {
	t.Helper()
	return sessionReadPayload(t, h, "{}")
}

func sessionReadPayload(t *testing.T, h *hostServices, payload string) sessionReadResult {
	t.Helper()
	var output bytes.Buffer
	if _, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader(payload), &output, ""); code != "" {
		t.Fatal(code)
	}
	var result sessionReadResult
	if err := json.Unmarshal(output.Bytes(), &result); err != nil {
		t.Fatal(err)
	}
	return result
}

func sessionReplace(t *testing.T, h *hostServices, previous string, snapshot sessionSnapshot) (sessionReplaceResult, uint64, string) {
	t.Helper()
	data, err := json.Marshal(sessionReplaceRequest{ExpectedSessionRevision: previous, Snapshot: snapshot})
	if err != nil {
		t.Fatal(err)
	}
	var output bytes.Buffer
	revision, code := h.writeSessionOperation(context.Background(), "replace", bytes.NewReader(data), &output, "")
	var result sessionReplaceResult
	if code == "" {
		if err := json.Unmarshal(output.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
	}
	return result, revision, code
}

type sessionWaitContext struct {
	context.Context
	waiting chan struct{}
}

func (c sessionWaitContext) Done() <-chan struct{} {
	close(c.waiting)
	return c.Context.Done()
}

func TestSessionConcurrentReplacementsPublishOnlyOneChange(t *testing.T) {
	h := sessionFixture(t)
	initial := sessionRead(t, h)
	h.invalidate() // Other services publish on the same host cursor.
	sessionSQL(t, h, "INSERT INTO session_reset_terminals VALUES ('preserve')")
	sessionSQL(t, h, "CREATE TABLE unrelated(id TEXT); INSERT INTO unrelated VALUES ('preserve')")
	input, _ := json.Marshal(sessionReplaceRequest{ExpectedSessionRevision: initial.SessionRevision, Snapshot: initial.Snapshot})
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	waiter := make(chan hostResponse, 1)
	waiting := make(chan struct{})
	go func() {
		waiter <- h.execute(sessionWaitContext{ctx, waiting}, hostRequest{Version: 1, ID: "wait", Identity: &h.identity, Method: "changes.wait", Payload: json.RawMessage(`{"after":1}`)})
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
			_, code := h.writeSessionOperation(ctx, "replace", bytes.NewReader(input), io.Discard, "")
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
		err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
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

type failingSessionOutput struct{}

func (failingSessionOutput) Write([]byte) (int, error) { return 0, errors.New("result spool full") }

func TestSessionReplaceRollbackRemovedTabsAndLegacyWrites(t *testing.T) {
	h := sessionFixture(t)
	sessionSQL(t, h, `INSERT INTO session_windows VALUES ('window','base','legacy','now');
 INSERT INTO session_workspaces VALUES ('base','window',1,'{}','now');
 INSERT INTO session_workspace_tabs VALUES ('removed','window','base',0,'{}','now');`)
	initial := sessionRead(t, h)
	next := initial.Snapshot
	next.WorkspaceTabs = []sessionWorkspaceTab{}
	sessionSQL(t, h, "CREATE TRIGGER reject_session_write BEFORE INSERT ON session_windows BEGIN SELECT RAISE(ABORT, 'fixture'); END;")
	if _, _, code := sessionReplace(t, h, initial.SessionRevision, next); code != "storage_unavailable" {
		t.Fatal(code)
	}
	sessionSQL(t, h, "DROP TRIGGER reject_session_write")
	input, _ := json.Marshal(sessionReplaceRequest{ExpectedSessionRevision: initial.SessionRevision, Snapshot: next})
	if _, code := h.writeSessionOperation(context.Background(), "replace", bytes.NewReader(input), failingSessionOutput{}, ""); code != "storage_unavailable" {
		t.Fatal(code)
	}
	if h.currentRevision() != 0 || sessionRead(t, h).SessionRevision != initial.SessionRevision {
		t.Fatal("failed write changed rows or cursor")
	}
	sessionSQL(t, h, "UPDATE session_windows SET payload='legacy edit'")
	if _, _, code := sessionReplace(t, h, initial.SessionRevision, next); code != "session_conflict" {
		t.Fatal(code)
	}
	current := sessionRead(t, h)
	next.Windows = current.Snapshot.Windows
	result, revision, code := sessionReplace(t, h, current.SessionRevision, next)
	if code != "" || revision != 1 || len(result.RemovedTabs) != 1 || result.RemovedTabs[0] != (sessionRemovedTab{"base", "removed"}) {
		t.Fatal(result, revision, code)
	}
	read := sessionRead(t, h)
	if read.SessionRevision != result.SessionRevision || read.Snapshot.Windows[0].Payload != "legacy edit" || len(read.Snapshot.WorkspaceTabs) != 0 {
		t.Fatal(read)
	}
}

func TestSessionRevisionExpiresWithEpochAndDatabaseGeneration(t *testing.T) {
	h := sessionFixture(t)
	const lineageRead = `{"includeLineage":true}`
	initial := sessionReadPayload(t, h, lineageRead)
	if initial.Lineage == nil || initial.Lineage.DatabaseGeneration != h.storage.binding.DatabaseGeneration || initial.Lineage.ResetCounter != 0 {
		t.Fatal(initial.Lineage)
	}
	restarted := &hostServices{identity: hostIdentity{h.identity.ServerID, "restarted"}, storage: h.storage, changed: make(chan struct{})}
	if _, _, code := sessionReplace(t, restarted, initial.SessionRevision, initial.Snapshot); code != "session_conflict" {
		t.Fatal(code)
	}
	// Bind another native database with the same empty rows.
	other := sessionFixture(t)
	generation := *other.storage.binding
	generation.DatabaseGeneration = "new-generation"
	data, _ := json.Marshal(generation)
	if err := os.WriteFile(generation.DatabasePath+".readiness.json", data, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(generation.DatabasePath+".generation", []byte(generation.DatabaseGeneration), 0600); err != nil {
		t.Fatal(err)
	}
	if err := h.storage.bind(context.Background(), generation); err != nil {
		t.Fatal(err)
	}
	if read := sessionReadPayload(t, h, lineageRead); read.Lineage == nil || read.Lineage.DatabaseGeneration != generation.DatabaseGeneration {
		t.Fatal(read.Lineage)
	}
	if _, _, code := sessionReplace(t, h, initial.SessionRevision, initial.Snapshot); code != "session_conflict" {
		t.Fatal(code)
	}
}

func TestSessionReplaceRejectsMissingArraysAndBrokenRelationships(t *testing.T) {
	h := sessionFixture(t)
	initial := sessionRead(t, h)
	for _, input := range []string{
		`{"snapshot":{}}`,
		`{"expectedSessionRevision":"token","snapshot":{"windows":[],"workspaces":[],"workspaceTabs":[],"paneTabs":[]}}`,
		`{"expectedSessionRevision":"token","snapshot":{"windows":[],"workspaces":[{"id":"base","windowID":"missing","position":1}],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]}}`,
		`{"expectedSessionRevision":"token","snapshot":{"windows":[{"id":"win","selectedWorkspaceID":"base"}],"workspaces":[{"id":"base","windowID":"win","position":1},{"id":"other","windowID":"win","position":1}],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]}}`,
		`{"expectedSessionRevision":"token","snapshot":{"windows":[{"id":"win","selectedWorkspaceID":"base"}],"workspaces":[{"id":"base","windowID":"win"}],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]}}`,
		`{"expectedSessionRevision":"token","snapshot":{"windows":[{"id":"win"},{"id":"win"}],"workspaces":[],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]}}`,
	} {
		if _, code := h.writeSessionOperation(context.Background(), "replace", strings.NewReader(input), io.Discard, ""); code != "invalid_request" {
			t.Error(input, code)
		}
	}
	if h.currentRevision() != 0 || sessionRead(t, h).SessionRevision != initial.SessionRevision {
		t.Fatal("invalid write changed layout")
	}
}

func TestSessionLargeReplaceThroughExchange(t *testing.T) {
	h := sessionFixture(t)
	initial := sessionRead(t, h)
	next := initial.Snapshot
	payload := strings.Repeat("opaque payload ", hostPayloadLimit/10)
	next.Windows = []sessionWindow{{"window", "base", sessionRow{payload, "now"}}}
	next.Workspaces = []sessionWorkspace{{"base", "window", new(1), sessionRow{"{}", "now"}}}
	input, err := json.Marshal(sessionReplaceRequest{ExpectedSessionRevision: initial.SessionRevision, Snapshot: next})
	if err != nil || len(input) <= hostPayloadLimit {
		t.Fatal("invalid large fixture", err)
	}
	call := func(operation string, request hostExchangeRequest) hostExchangeReceipt {
		wire, _ := json.Marshal(request)
		result, code := h.sessions.execute(operation, wire, false, []string{"replace"}, h.writeSessionOperation)
		if code != "" {
			t.Fatal(operation, code)
		}
		return result.(hostExchangeReceipt)
	}
	digest := sha256.Sum256(input)
	receipt := call("begin", hostExchangeRequest{Method: "replace", Size: int64(len(input)), Digest: hex.EncodeToString(digest[:])})
	request := hostExchangeRequest{ID: receipt.ID}
	defer call("release", request)
	for start := 0; start < len(input); start += hostExchangeChunkSize {
		call("append", hostExchangeRequest{ID: receipt.ID, Offset: int64(start), Data: input[start:min(start+hostExchangeChunkSize, len(input))]})
	}
	call("submit", request)
	deadline := time.Now().Add(3 * time.Second)
	for receipt = call("status", request); receipt.State != "completed"; receipt = call("status", request) {
		if time.Now().After(deadline) {
			t.Fatal("large write timed out")
		}
		time.Sleep(time.Millisecond)
	}
	if receipt.Error != "" || receipt.Revision != 1 {
		t.Fatal(receipt)
	}
	if read := sessionRead(t, h); len(read.Snapshot.Windows) != 1 || read.Snapshot.Windows[0].Payload != payload {
		t.Fatal("opaque payload changed")
	}
}
