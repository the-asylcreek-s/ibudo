package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"reflect"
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
	const seededAt = "2027-01-15T08:00:00.000Z"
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
	snapshot := reply.Snapshot
	if len(snapshot.Workspaces) != 2 || len(snapshot.PaneTabs) != 2 || snapshot.PaneTabs[1].UpdatedAt != seededAt {
		t.Fatalf("unexpected native rows: %+v", snapshot)
	}
	if reply.SessionRevision == "" || len(snapshot.Windows) != 1 || snapshot.Windows[0].SelectedWorkspaceID != "other" {
		t.Fatalf("unexpected native window: %+v", reply)
	}
	if got := []string{snapshot.Workspaces[0].ID, snapshot.Workspaces[1].ID}; !reflect.DeepEqual(got, []string{"base", "other"}) {
		t.Fatalf("workspace order = %v", got)
	}
	if len(snapshot.WorkspaceTabs) != 1 || snapshot.WorkspaceTabs[0].WorkspaceID != "other" {
		t.Fatalf("unexpected workspace tabs: %+v", snapshot.WorkspaceTabs)
	}
	if got := []string{snapshot.PaneTabs[0].Kind, snapshot.PaneTabs[1].Kind}; !reflect.DeepEqual(got, []string{"terminal", "browser"}) {
		t.Fatalf("pane kinds = %v", got)
	}
	if snapshot.PaneTabs[1].Payload != `{"url":"https://example.invalid"}` {
		t.Fatalf("browser payload = %s", snapshot.PaneTabs[1].Payload)
	}
	if len(snapshot.LayoutSnapshots) != 1 || snapshot.LayoutSnapshots[0].LayoutVersion != 2 {
		t.Fatalf("unexpected layout snapshots: %+v", snapshot.LayoutSnapshots)
	}
	browserID := snapshot.PaneTabs[1].ID
	if _, code := runCommand(h, "native-rename", "pane.rename", renameArguments(browserID, "Go browser title")); code != "" {
		t.Fatal(code)
	}
	if sessionRead(t, h).SessionRevision == reply.SessionRevision {
		t.Fatal("pane.rename did not write")
	}
	// Close the pooled WAL connections so SQLite checkpoints the write into the main database file before reading it back.
	if err := h.storage.Close(); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+h.storage.Path()+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	queryStrings := func(query string) []string {
		rows, err := db.Query(query)
		if err != nil {
			t.Fatal(err)
		}
		defer rows.Close()
		var values []string
		for rows.Next() {
			var value string
			if err := rows.Scan(&value); err != nil {
				t.Fatal(err)
			}
			values = append(values, value)
		}
		if err := rows.Err(); err != nil {
			t.Fatal(err)
		}
		return values
	}
	if got := queryStrings("SELECT selected_workspace_id FROM session_windows"); !reflect.DeepEqual(got, []string{"other"}) {
		t.Fatalf("selected workspace = %v", got)
	}
	if got := queryStrings("SELECT id FROM session_workspaces ORDER BY position"); !reflect.DeepEqual(got, []string{"base", "other"}) {
		t.Fatalf("stored workspace order = %v", got)
	}
	if got := queryStrings("SELECT kind FROM session_pane_tabs ORDER BY position"); !reflect.DeepEqual(got, []string{"terminal", "browser"}) {
		t.Fatalf("stored pane kinds = %v", got)
	}
	var payload, paneUpdatedAt string
	if err := db.QueryRow("SELECT payload, updated_at FROM session_pane_tabs WHERE id=?", browserID).Scan(&payload, &paneUpdatedAt); err != nil {
		t.Fatal(err)
	}
	var browser struct {
		URL           string `json:"url"`
		TitleOverride string `json:"titleOverride"`
	}
	if err := json.Unmarshal([]byte(payload), &browser); err != nil {
		t.Fatal(err)
	}
	if browser.URL != "https://example.invalid" || browser.TitleOverride != "Go browser title" {
		t.Fatalf("browser payload = %s", payload)
	}
	if paneUpdatedAt == seededAt {
		t.Fatal("pane.rename kept the seeded updated_at")
	}
	// Fixed-width UTC timestamps order lexicographically.
	want := max(seededAt, paneUpdatedAt)
	var latest string
	if err := db.QueryRow(`SELECT MAX(updated_at) FROM (
		SELECT updated_at FROM session_windows UNION ALL SELECT updated_at FROM session_workspaces
		UNION ALL SELECT updated_at FROM session_workspace_tabs UNION ALL SELECT updated_at FROM session_pane_tabs
		UNION ALL SELECT updated_at FROM session_layout_snapshots)`).Scan(&latest); err != nil {
		t.Fatal(err)
	}
	if latest != want {
		t.Fatalf("session updated_at = %s, want %s", latest, want)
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
