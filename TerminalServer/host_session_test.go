package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"os"
	"strings"
	"testing"
	"time"
)

func sessionFixture(t *testing.T) *hostServices {
	t.Helper()
	storage, _ := storageFixture(t)
	h := &hostServices{storage: storage, identity: hostIdentity{"owner", "epoch"}, sessions: newHostExchanges(), changed: make(chan struct{})}
	sessionSQL(t, h, `
 CREATE TABLE session_windows(id TEXT PRIMARY KEY, selected_workspace_id TEXT NOT NULL, payload TEXT NOT NULL, updated_at TEXT NOT NULL);
 CREATE TABLE session_workspaces(id TEXT PRIMARY KEY, window_id TEXT NOT NULL, position INTEGER NOT NULL, payload TEXT NOT NULL, updated_at TEXT NOT NULL);
 CREATE TABLE session_workspace_tabs(id TEXT PRIMARY KEY, window_id TEXT NOT NULL, workspace_id TEXT NOT NULL, position INTEGER NOT NULL, payload TEXT NOT NULL, updated_at TEXT NOT NULL);
 CREATE TABLE session_pane_tabs(id TEXT PRIMARY KEY, workspace_tab_id TEXT NOT NULL, position INTEGER NOT NULL, kind TEXT NOT NULL, payload TEXT NOT NULL, updated_at TEXT NOT NULL);
 CREATE TABLE session_layout_snapshots(workspace_tab_id TEXT PRIMARY KEY, layout_version INTEGER NOT NULL, payload TEXT NOT NULL, updated_at TEXT NOT NULL);
 CREATE TABLE session_reset_terminals(id TEXT PRIMARY KEY NOT NULL);`)
	return h
}

func sessionSQL(t *testing.T, h *hostServices, query string, args ...any) {
	t.Helper()
	if err := h.storage.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec(query, args...)
		return err
	}); err != nil {
		t.Fatal(err)
	}
}

func TestSessionNativeInterop(t *testing.T) {
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native session fixture")
	}
	h := nativeSSHHost(t)
	var output bytes.Buffer
	_, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader("{}"), &output, "")
	if code != "" {
		t.Fatal(code)
	}
	var reply sessionReadResult
	if err := json.Unmarshal(output.Bytes(), &reply); err != nil {
		t.Fatal(err)
	}
	if len(reply.Snapshot.Workspaces) != 2 || len(reply.Snapshot.PaneTabs) != 2 ||
		reply.Snapshot.PaneTabs[1].UpdatedAt != "2027-01-15T08:00:00.000Z" {
		t.Fatalf("unexpected native rows: %+v", reply.Snapshot)
	}
	if err := os.WriteFile(path+".session.json", output.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	reply.Snapshot.PaneTabs[1].Payload = `{"url":"https://changed.invalid"}`
	result, _, code := sessionReplace(t, h, reply.SessionRevision, reply.Snapshot)
	if code != "" || result.SessionRevision == reply.SessionRevision {
		t.Fatal(result, code)
	}
	data, err := os.ReadFile(h.storage.binding.DatabasePath)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(path+".session.sqlite", data, 0600); err != nil {
		t.Fatal(err)
	}
}

func TestSessionReadUnboundAndLegacyImportRejected(t *testing.T) {
	h := &hostServices{storage: newHostStorage(t.TempDir(), "owner")}
	for input, expected := range map[string]string{
		"{}": "storage_bootstrap_required", "null": "invalid_request",
		`{"includeLegacyViewerState":true}`: "invalid_request",
	} {
		_, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader(input), &bytes.Buffer{}, "")
		if code != expected {
			t.Errorf("%s: %s, want %s", input, code, expected)
		}
	}
}

func TestSessionLargeReadThroughSharedExchange(t *testing.T) {
	h := sessionFixture(t)
	payload := strings.Repeat("x", hostPayloadLimit+1)
	sessionSQL(t, h, "INSERT INTO session_windows VALUES ('window','base',?,'stored timestamp')", payload)
	call := func(operation string, request hostExchangeRequest, owner bool) (any, string) {
		data, _ := json.Marshal(request)
		return h.sessions.execute(operation, data, owner, []string{"read"}, h.writeSessionOperation)
	}
	mustCall := func(operation string, request hostExchangeRequest) any {
		value, code := call(operation, request, false)
		if code != "" {
			t.Fatal(operation, code)
		}
		return value
	}
	digest := sha256.Sum256([]byte("{}"))
	receipt := mustCall("begin", hostExchangeRequest{Method: "read", Size: 2, Digest: hex.EncodeToString(digest[:])}).(hostExchangeReceipt)
	request := hostExchangeRequest{ID: receipt.ID}
	defer mustCall("release", request)
	if _, code := call("status", request, true); code != "missing_operation" {
		t.Fatal(code)
	}
	if _, code := call("submit", request, false); code != "invalid_request" {
		t.Fatal(code)
	}
	mustCall("append", hostExchangeRequest{ID: receipt.ID, Data: []byte("{}")})
	mustCall("submit", request)
	deadline := time.Now().Add(3 * time.Second)
	for {
		receipt = mustCall("status", request).(hostExchangeReceipt)
		if receipt.State == "completed" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("read timed out")
		}
		time.Sleep(time.Millisecond)
	}
	if receipt.Error != "" || receipt.Size <= hostPayloadLimit {
		t.Fatal(receipt)
	}
	var result bytes.Buffer
	for offset := int64(0); offset < receipt.Size; {
		page := mustCall("page", hostExchangeRequest{ID: receipt.ID, Offset: offset})
		data, _ := json.Marshal(page)
		var decoded struct {
			Data   []byte
			Offset int64
		}
		if err := json.Unmarshal(data, &decoded); err != nil || decoded.Offset != offset || len(decoded.Data) == 0 {
			t.Fatal("invalid page", err)
		}
		result.Write(decoded.Data)
		offset += int64(len(decoded.Data))
	}
	var reply sessionReadResult
	if err := json.Unmarshal(result.Bytes(), &reply); err != nil {
		t.Fatal(err)
	}
	if reply.Snapshot.Windows[0].Payload != payload || reply.Snapshot.Windows[0].UpdatedAt != "stored timestamp" {
		t.Fatal("row changed")
	}
}
