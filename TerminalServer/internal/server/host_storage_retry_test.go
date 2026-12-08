package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/activity"
	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

func TestHostStorageRetryKeepsServerAndTerminal(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.id = "storage-retry"
	path := filepath.Join(s.dir, "server.sqlite")
	if err := os.Mkdir(path, 0700); err != nil {
		t.Fatal(err)
	}
	h, err := newHostServices(s.dir, s.id)
	if err != nil {
		t.Fatal(err)
	}
	s.host, h.owner = h, s
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	req := hostapi.Request{Version: hostapi.Version, ID: "status", Identity: &h.identity, Method: "storage.status", Payload: json.RawMessage("{}")}
	if reply := h.execute(owner, req); reply.Error == nil || reply.Error.Code != "storage_unavailable" {
		t.Fatalf("initial status: %+v", reply)
	}

	terminal := connectTest(t, s)
	terminal.send(t, request{Op: "hello"})
	before := terminal.kind(t, "hello")
	id := "survives-storage-retry"
	terminal.send(t, request{Op: "attach", TerminalID: id, Backend: "ghostty", Command: &launchCommand{
		Kind: "direct", Arguments: []string{"/bin/sh", "-c", "read message; printf 'kept:%s\\n' \"$message\"; sleep 30"},
	}})
	attached := terminal.kind(t, "snapshot")

	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	// Put a valid DB back with evidence from the interrupted process.
	restored := storage.New(s.dir, false)
	oldActivity := activity.New(restored, hostapi.Identity{ServerID: h.identity.ServerID, Epoch: "previous-epoch"})
	if err := oldActivity.Write(context.Background(), activityEvent("interrupted-at-retry", "started")); err != nil {
		t.Fatal(err)
	}
	if _, code := h.writeSessionOperation(context.Background(), "read", strings.NewReader("{}"), io.Discard, ""); code != "storage_unavailable" {
		t.Errorf("peer layout before owner retry: %q", code)
	}
	reply := h.execute(owner, req)
	if reply.Error != nil {
		t.Errorf("retry status: %+v", reply.Error)
	} else {
		var status hostStorageStatus
		if err := json.Unmarshal(reply.Result, &status); err != nil || status.SchemaVersion != storage.SchemaVersion {
			t.Errorf("retry status: %s, %v", reply.Result, err)
		}
	}
	check := connectTest(t, s)
	check.send(t, request{Op: "hello"})
	after := check.kind(t, "hello")
	if before.ServerPID != after.ServerPID || before.ServerID != after.ServerID {
		t.Errorf("server changed: before %+v, after %+v", before, after)
	}
	check.send(t, request{Op: "attach", TerminalID: id, Backend: "ghostty"})
	reattached := check.kind(t, "snapshot")
	if attached.PID <= 0 || attached.PID != reattached.PID {
		t.Errorf("terminal changed: before %d, after %d", attached.PID, reattached.PID)
	}
	check.send(t, request{Op: "input", Data: []byte("alive\r")})
	check.output(t, "kept:alive")
	if err := h.storage.WithDatabase(context.Background(), func(db *sql.DB) error {
		var got string
		if err := db.QueryRow("SELECT status FROM activity_events WHERE id='interrupted-at-retry'").Scan(&got); err != nil {
			return err
		}
		if got != "blocked" {
			t.Errorf("interrupted activity status = %q, want blocked", got)
		}
		var count int
		err := db.QueryRow("SELECT COUNT(*) FROM activity_events WHERE event_type='terminal.created'").Scan(&count)
		if count != 1 {
			t.Errorf("buffered terminal creation count = %d, want 1", count)
		}
		return err
	}); err != nil {
		t.Error(err)
	}
	if pending := h.activity.Health().Pending; pending != 0 {
		t.Errorf("retry left %d activity events pending", pending)
	}
}
