package server

import (
	"context"
	"encoding/json"
	"reflect"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/layout"
)

func TestSessionBootstrapCreatesOnce(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	req := hostapi.Request{Version: hostapi.Version, ID: "r", Identity: &h.identity, Method: "session.command"}
	req.Payload = commandPayload("bootstrap", "session.bootstrap", "{}")
	response := h.execute(context.Background(), req)
	var reply sessionCommandReply
	if response.Error != nil || json.Unmarshal(response.Result, &reply) != nil || reply.Sequence != 1 || len(reply.Created) != 5 {
		t.Fatalf("bad bootstrap receipt: %+v", response)
	}
	stored := sessionRead(t, h)
	rows := stored.Snapshot
	if len(rows.Windows) != 1 || len(rows.Workspaces) != 1 || len(rows.WorkspaceTabs) != 1 ||
		len(rows.PaneTabs) != 1 || len(rows.LayoutSnapshots) != 1 {
		t.Fatal("expected one row of each type")
	}
	window, workspace, tab, pane := rows.Windows[0], rows.Workspaces[0], rows.WorkspaceTabs[0], rows.PaneTabs[0]
	layout, err := layout.DecodePayload(rows.LayoutSnapshots[0].Payload)
	if err != nil {
		t.Fatal(err)
	}
	if window.ID != "main-window" || window.SelectedWorkspaceID != "base" || workspace.ID != "base" ||
		window.ID != reply.Created["windowID"] || workspace.ID != reply.Created["workspaceID"] ||
		tab.ID != reply.Created["tabID"] || pane.ID != reply.Created["paneID"] ||
		layout.LayoutState.SelectedSlotID == nil || *layout.LayoutState.SelectedSlotID != reply.Created["slotID"] ||
		layout.LayoutState.SlotRecords[0].SelectedContentID == nil || *layout.LayoutState.SlotRecords[0].SelectedContentID != pane.ID {
		t.Fatal("unexpected bootstrap IDs or selection")
	}
	if batch := lastBatch(t, h, 0); !reflect.DeepEqual(rows, batch.Upserts) {
		t.Fatal("bootstrap should publish all five rows together")
	}
	if replay, code := runCommand(h, "bootstrap", "session.bootstrap", "{}"); code != "" || !reflect.DeepEqual(reply, replay) {
		t.Fatalf("stream did not share the one-shot receipt: %s", code)
	}
	if next, code := runCommand(h, "another", "session.bootstrap", "{}"); code != "" || next.Sequence != reply.Sequence || next.Created != nil {
		t.Fatalf("bootstrap on existing rows: %s, %+v", code, next)
	}
	if batchCount(t, h) != 1 || sessionRead(t, h).SessionRevision != stored.SessionRevision {
		t.Fatal("second bootstrap changed the session")
	}
	req.Payload = commandPayload("other-op", "pane.rename", renameArguments(pane.ID, "renamed"))
	if response := h.execute(context.Background(), req); response.Error == nil || response.Error.Code != "unsupported_operation" {
		t.Fatal("one-shot command must only allow bootstrap")
	}
	stale := hostapi.Identity{ServerID: "owner", Epoch: "previous"}
	req.Identity = &stale
	req.Payload = commandPayload("other", "session.bootstrap", "{}")
	if response := h.execute(context.Background(), req); response.Error == nil || response.Error.Code != "stale_identity" {
		t.Fatal("one-shot command must validate identity")
	}
}

func TestSessionBootstrapRefusals(t *testing.T) {
	h := sessionFixture(t)
	before := sessionRead(t, h)
	for _, arguments := range []string{`null`, `[]`, `{"unknown":true}`} {
		if _, code := runCommand(h, "bootstrap", "session.bootstrap", arguments); code != "invalid_request" {
			t.Fatalf("malformed arguments: %s", code)
		}
	}
	t.Setenv("HOME", "")
	if _, code := runCommand(h, "bootstrap", "session.bootstrap", "{}"); code != "cwd_unavailable" {
		t.Fatalf("no home: %s", code)
	}
	sessionSQL(t, h, "INSERT INTO session_reset_terminals (id) VALUES ('pending')")
	if _, code := runCommand(h, "bootstrap", "session.bootstrap", "{}"); code != "owner_reset_pending" {
		t.Fatalf("pending reset: %s", code)
	}
	after := sessionRead(t, h)
	if batchCount(t, h) != 0 || !reflect.DeepEqual(before.Snapshot, after.Snapshot) || !reflect.DeepEqual(after.ResetTerminals, []string{"pending"}) {
		t.Fatal("refusal changed rows, batches or reset keys")
	}
}
