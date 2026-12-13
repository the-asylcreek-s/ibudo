package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/exchange"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

func sessionFixture(t testing.TB) *hostServices {
	t.Helper()
	storage, _ := storageFixture(t)
	h := &hostServices{storage: storage, identity: hostapi.Identity{ServerID: "owner", Epoch: "epoch"}, sessions: exchange.New(), changed: make(chan struct{}), sshRowWake: make(chan struct{}, 1)}

	return h
}

func sessionSQL(t *testing.T, h *hostServices, query string, args ...any) {
	t.Helper()
	// A direct write bypasses the cache the server keeps for its own commits.
	h.sessionMu.Lock()
	h.sessionCache = nil
	h.sessionMu.Unlock()
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec(query, args...)
		return err
	}); err != nil {
		t.Fatal(err)
	}
}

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

type failingSessionOutput struct{}

func (failingSessionOutput) Write([]byte) (int, error) { return 0, errors.New("result spool full") }

func seedSession(t testing.TB, h *hostServices, snapshot sessionSnapshot) {
	t.Helper()
	ctx := t.Context()
	_, code := h.writeSession(ctx, false, func(tx *sql.Tx, _ time.Time) (*sessionEffect, error) {
		previous, err := readSessionSnapshot(ctx, tx)
		if err != nil {
			return nil, err
		}
		if len(previous.Windows)+len(previous.Workspaces)+len(previous.WorkspaceTabs)+len(previous.PaneTabs)+len(previous.LayoutSnapshots) != 0 {
			t.Fatal("seedSession requires empty tables")
		}
		if err := insertSessionSnapshot(ctx, tx, snapshot); err != nil {
			return nil, err
		}
		stored, err := readSessionSnapshot(ctx, tx)
		if err != nil {
			return nil, err
		}
		return &sessionEffect{upserts: stored}, nil
	})
	if code != "" {
		t.Fatal(code)
	}
}

func insertSessionSnapshot(ctx context.Context, tx *sql.Tx, snapshot sessionSnapshot) error {
	for _, r := range snapshot.Windows {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_windows (id, selected_workspace_id, payload, updated_at) VALUES (?, ?, ?, ?)",
			r.ID, r.SelectedWorkspaceID, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.Workspaces {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_workspaces (id, window_id, position, payload, updated_at) VALUES (?, ?, ?, ?, ?)",
			r.ID, r.WindowID, *r.Position, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.WorkspaceTabs {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_workspace_tabs (id, window_id, workspace_id, position, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			r.ID, r.WindowID, r.WorkspaceID, *r.Position, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.PaneTabs {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES (?, ?, ?, ?, ?, ?)",
			r.ID, r.WorkspaceTabID, *r.Position, r.Kind, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	for _, r := range snapshot.LayoutSnapshots {
		if _, err := tx.ExecContext(ctx, "INSERT INTO session_layout_snapshots (workspace_tab_id, layout_version, payload, updated_at) VALUES (?, ?, ?, ?)",
			r.WorkspaceTabID, r.LayoutVersion, r.Payload, r.UpdatedAt); err != nil {
			return err
		}
	}
	return nil
}

func resetSession(t *testing.T, h *hostServices, revision string, keys ...string) (sessionResetResult, uint64, string) {
	t.Helper()
	if keys == nil {
		keys = []string{}
	}
	input, err := json.Marshal(sessionResetRequest{revision, sessionResetKeys{keys}})
	if err != nil {
		t.Fatal(err)
	}
	var output bytes.Buffer
	cursor, code := h.writeSessionOperation(t.Context(), "reset", bytes.NewReader(input), &output, "")
	var result sessionResetResult
	if code == "" {
		if err := json.Unmarshal(output.Bytes(), &result); err != nil {
			t.Fatal(err)
		}
	}
	return result, cursor, code
}

func bootstrapSession(t *testing.T, h *hostServices, id string) sessionCommandReply {
	t.Helper()
	result, code := runCommand(h, id, "session.bootstrap", "{}")
	if code != "" {
		t.Fatal(code)
	}
	return result
}

func TestSessionNativeInterop(t *testing.T) {
	t.Parallel()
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
	if _, code := runCommand(h, "native-rename", "pane.rename", renameArguments(reply.Snapshot.PaneTabs[1].ID, "Go browser title")); code != "" {
		t.Fatal(code)
	}
	if sessionRead(t, h).SessionRevision == reply.SessionRevision {
		t.Fatal("pane.rename did not write")
	}
	// Close the pooled WAL connections so SQLite checkpoints the write into the main database file before copying.
	if err := h.storage.Close(); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(h.storage.Path())
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(path+".session.sqlite", data, 0600); err != nil {
		t.Fatal(err)
	}
}

func TestSessionReadWithFailedStorageAndLegacyImportRejected(t *testing.T) {
	t.Parallel()
	h := &hostServices{storage: &storage.Store{}}
	h.storage.SetStartupError(storage.ErrUnavailable)
	for input, expected := range map[string]string{
		"{}": "storage_unavailable", "null": "invalid_request",
		`{"includeLegacyViewerState":true}`: "invalid_request",
	} {
		_, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader(input), &bytes.Buffer{}, "")
		if code != expected {
			t.Errorf("%s: %s, want %s", input, code, expected)
		}
	}
}

func TestSessionLargeReadThroughSharedExchange(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	payload := strings.Repeat("x", hostapi.PayloadLimit+1)
	sessionSQL(t, h, "INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base',?,'stored timestamp')", payload)
	call := func(operation string, request exchange.Request, owner bool) (any, string) {
		data, _ := json.Marshal(request)
		result, code, _ := h.sessions.Execute(operation, data, owner, []string{"read"}, h.writeSessionOperation)
		return result, code
	}
	mustCall := func(operation string, request exchange.Request) any {
		value, code := call(operation, request, false)
		if code != "" {
			t.Fatal(operation, code)
		}
		return value
	}
	digest := sha256.Sum256([]byte("{}"))
	receipt := mustCall("begin", exchange.Request{Method: "read", Size: 2, Digest: hex.EncodeToString(digest[:])}).(exchange.Receipt)
	request := exchange.Request{ID: receipt.ID}
	defer mustCall("release", request)
	if _, code := call("status", request, true); code != "missing_operation" {
		t.Fatal(code)
	}
	if _, code := call("submit", request, false); code != "invalid_request" {
		t.Fatal(code)
	}
	mustCall("append", exchange.Request{ID: receipt.ID, Data: []byte("{}")})
	mustCall("submit", request)
	deadline := time.Now().Add(3 * time.Second)
	for {
		receipt = mustCall("status", request).(exchange.Receipt)
		if receipt.State == "completed" {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("read timed out")
		}
		time.Sleep(time.Millisecond)
	}
	if receipt.Error != "" || receipt.Size <= hostapi.PayloadLimit {
		t.Fatal(receipt)
	}
	var result bytes.Buffer
	for offset := int64(0); offset < receipt.Size; {
		page := mustCall("page", exchange.Request{ID: receipt.ID, Offset: offset})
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

func TestSessionExchangeRejectsReplace(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	digest := sha256.Sum256([]byte("{}"))
	payload, err := json.Marshal(exchange.Request{Method: "replace", Size: 2, Digest: hex.EncodeToString(digest[:])})
	if err != nil {
		t.Fatal(err)
	}
	req := hostapi.Request{Version: 1, ID: "replace-exchange", Identity: &h.identity, Method: "session.exchange.begin", Payload: payload}
	reply := h.execute(t.Context(), req)
	if reply.Error == nil || reply.Error.Code != "invalid_request" || len(reply.Result) != 0 || h.sessions.Len() != 0 {
		h.sessions.Clear()
		t.Fatalf("replace exchange should fail before allocating a receipt: %+v", reply)
	}

	req.Method, req.Payload = "session.replace", json.RawMessage("{}")
	reply = h.execute(t.Context(), req)
	if reply.Error == nil || reply.Error.Code != "unsupported_method" {
		t.Fatalf("direct replace should be unsupported: %+v", reply)
	}
}
