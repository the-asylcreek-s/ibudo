package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

// TestSessionStreamExportFixtures writes one real line of each frame the session
// stream sends to testdata/session-stream, for the Swift decoder test in
// SwiftPMTests/IbudoServicesSwiftPMTests. Run with
// IBUDO_SESSION_STREAM_FIXTURE_DIR=$PWD/testdata/session-stream.
func TestSessionStreamExportFixtures(t *testing.T) {
	t.Parallel()
	dir := os.Getenv("IBUDO_SESSION_STREAM_FIXTURE_DIR")
	if dir == "" {
		t.Skip("set IBUDO_SESSION_STREAM_FIXTURE_DIR to export the session stream fixtures")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	write := func(name string, frame streamFrame) {
		t.Helper()
		if err := os.WriteFile(filepath.Join(dir, name+".json"), []byte(frame.raw), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	s := streamServer(t)
	h := s.host
	// Pin the generation so the exported lineage is stable: write it, then reopen.
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec("UPDATE host_storage_metadata SET generation = ?", "8978E691-0B91-4881-BD98-6990FC2217CB")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	h.storage.PublishStartup(storage.Open(h.storage.Path()))
	rows := batchTestSnapshot()
	rows.PaneTabs[0].Payload = `{"title":"a/b"}`
	seedSession(t, h, rows)
	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"p1": {CWD: "/tmp", Title: "shell"}}
	s.mu.Unlock()
	setProgramStatus := func(state string, progress int) {
		var set programStatusSet
		event := statusReport(state, "")
		event.Progress, event.App, event.Message = progress, "make", "Built"
		set.apply(event, 1000)
		s.mu.Lock()
		s.programStatus = map[string]*programStatusSet{"p1": &set}
		s.mu.Unlock()
	}
	setProgramStatus("working", 40)

	c := dialStream(t, s)
	write("subscribe-ack", c.subscribe("s-1", nil))
	write("snapshot", c.expect("session.snapshot"))

	ctx := t.Context()
	changed := rows.PaneTabs[0]
	changed.Payload = `{"title":"changed"}`
	if _, code := h.writeSession(ctx, false, func(tx *sql.Tx, _ time.Time) (*sessionEffect, error) {
		if _, err := tx.ExecContext(ctx, "UPDATE session_pane_tabs SET payload = ? WHERE id = ?", changed.Payload, changed.ID); err != nil {
			return nil, err
		}
		if _, err := tx.ExecContext(ctx, "DELETE FROM session_pane_tabs WHERE id = 'p3'"); err != nil {
			return nil, err
		}
		return &sessionEffect{
			upserts: sessionSnapshot{PaneTabs: []sessionPaneTab{changed}},
			deletes: []sessionRowKey{{sessionTablePaneTabs, "p3"}},
		}, nil
	}); code != "" {
		t.Fatal(code)
	}
	write("batch", c.expect("session.batch"))

	s.mu.Lock()
	s.terminalMetadata = map[string]terminalMetadata{"p1": {CWD: "/var", Title: "vim"}}
	s.mu.Unlock()
	setProgramStatus("done", -1)
	// The writer sends changed metadata before it answers a request.
	c.send(hostapi.Request{Version: 1, ID: "probe", Identity: &h.identity, Method: "session.nope", Payload: json.RawMessage(`{}`)})
	write("metadata", c.expect("session.metadata"))

	stale := dialStream(t, s)
	stale.send(hostapi.Request{Version: 1, ID: "s-1", Identity: &hostapi.Identity{ServerID: "owner", Epoch: "other"}, Method: "session.subscribe", Payload: json.RawMessage(`{}`)})
	write("stale-identity", stale.next())

	exportCommandFixtures(t, write)
}

// exportCommandFixtures writes a `link.open` reply with `created` and a refused one.
func exportCommandFixtures(t *testing.T, write func(string, streamFrame)) {
	t.Helper()
	f := newLinkFixture(t)
	s := streamServer(t)
	h := linkHost(t, f)
	pinSessionIDs(t, h, "C4798DA6-B9BE-4B7D-AFAB-578BEB513E19")
	s.host = h
	h.owner = s
	c := dialStream(t, s)
	c.subscribe("s-1", nil)
	c.expect("session.snapshot")

	c.command("c-1", "link.open", linkArguments("t1", "p1", "a.txt:12", f.root))
	c.expect("session.batch")
	write("command-reply", c.expect("service"))

	c.command("c-2", "link.open", linkArguments("t1", "p1", "nowhere.txt", f.root))
	write("command-error", c.expect("service"))
}
