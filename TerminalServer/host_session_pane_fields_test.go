package main

import (
	"fmt"
	"reflect"
	"strings"
	"testing"
)

const sharedPreviewPayload = `{"future":{"ratio" : 1.50},"filePreviewContext":{"future":"\/x","location":{"remote":{"sourcePaneContentID":"old","path":"/work/a","rootPath":"/work"}},"metadata":{"detectedType":"text","displayName":"a"},"scroll":{"offset" : 5},"selection":{"start":1}}}`

func seedPaneFields(t *testing.T, h *hostServices) {
	t.Helper()
	rows := batchTestSnapshot()
	rows.PaneTabs[0].Kind, rows.PaneTabs[0].Payload = "filePreview", sharedPreviewPayload
	rows.PaneTabs[1].Kind, rows.PaneTabs[1].Payload = "sshTerminal", `{"sshTerminalContext":{"launchIdentity":{"profileID":"from-row"}}}`
	rows.PaneTabs[2].Kind, rows.PaneTabs[2].Payload = "diff", `{"diffContext":{"capturedSource":{"kind":"uncommitted"},"selectedFile":"a","fileRailState":{"isVisible":true}}}`
	if _, _, code := sessionReplace(t, h, sessionRead(t, h).SessionRevision, rows); code != "" {
		t.Fatal(code)
	}
}

func TestPreviewSetMetadataWritesOnlyThatKey(t *testing.T) {
	h := sessionFixture(t)
	seedPaneFields(t, h)
	reply, code := runCommand(h, "metadata", "file_preview.set_metadata", `{"paneID":"p1","metadata":{"detectedType":"binary","displayName":"a","byteCount":5}}`)
	batch := lastBatch(t, h, 1)
	want := `{"filePreviewContext":{"future":"\/x","location":{"remote":{"sourcePaneContentID":"old","path":"/work/a","rootPath":"/work"}},"metadata":{"detectedType":"binary","displayName":"a","byteCount":5},"scroll":{"offset" : 5},"selection":{"start":1}},"future":{"ratio" : 1.50}}`
	if code != "" || reply.Sequence != batch.Sequence || len(batch.Upserts.PaneTabs) != 1 ||
		len(batch.Deletes)+len(batch.Upserts.WorkspaceTabs)+len(batch.Upserts.LayoutSnapshots)+len(batch.Upserts.Workspaces)+len(batch.Upserts.Windows) != 0 ||
		batch.Upserts.PaneTabs[0].ID != "p1" || batch.Upserts.PaneTabs[0].Payload != want {
		t.Fatal(code, reply, batch)
	}
}

func TestPreviewSetMetadataUnchangedWritesNothing(t *testing.T) {
	h := sessionFixture(t)
	seedPaneFields(t, h)
	before := paneRowByID(t, h, "p1")
	const args = `{"paneID":"p1","metadata":{"displayName":"\u0061","detectedType":"text"}}`
	first, code := runCommand(h, "noop", "file_preview.set_metadata", args)
	if code != "" || first.CommandID != "noop" || first.Sequence != 1 || batchCount(t, h) != 1 ||
		!reflect.DeepEqual(before, paneRowByID(t, h, "p1")) {
		t.Fatal(first, code)
	}
	if _, code := runCommand(h, "edit", "file_preview.set_metadata", `{"paneID":"p1","metadata":{"displayName":"b","detectedType":"binary"}}`); code != "" {
		t.Fatal(code)
	}
	retry, code := runCommand(h, "noop", "file_preview.set_metadata", args)
	if code != "" || !reflect.DeepEqual(first, retry) || batchCount(t, h) != 2 {
		t.Fatal(first, retry, code)
	}
}

func TestPreviewSetLocationRecovers(t *testing.T) {
	h := sessionFixture(t)
	seedPaneFields(t, h)
	args := func(path, ssh string) string {
		return fmt.Sprintf(`{"paneID":"p1","expectedSSHPaneID":"old","location":{"path":%q,"rootPath":"/work","sshPaneID":%q}}`, path, ssh)
	}
	for _, arguments := range []string{args("/work/other", "p2"), args("/work/a", ""), args("/outside/a", "p2")} {
		if _, code := runCommand(h, "location", "file_preview.set_location", arguments); code != "invalid_location" {
			t.Fatal(arguments, code)
		}
	}
	reply, code := runCommand(h, "location", "file_preview.set_location", args("/work/a", "p2"))
	batch := lastBatch(t, h, 1)
	if code != "" || reply.Sequence != batch.Sequence || len(batch.Upserts.PaneTabs) != 1 ||
		!strings.Contains(batch.Upserts.PaneTabs[0].Payload, `"location":{"remote":{"launchIdentity":{"profileID":"from-row"},"path":"/work/a","rootPath":"/work","sourcePaneContentID":"p2"}}`) {
		t.Fatal(reply, code, batch)
	}
	if _, code := runCommand(h, "stale", "file_preview.set_location", args("/work/a", "p2")); code != "stale_context" || batchCount(t, h) != 2 {
		t.Fatal(code)
	}
}

func TestDiffSetSourceWritesOnlyCapturedSource(t *testing.T) {
	h := sessionFixture(t)
	seedPaneFields(t, h)
	for _, source := range []string{
		`{"kind":"uncommitted","base":"refs/heads/main"}`, `{"kind":"commit"}`,
		`{"kind":"stash","ref":"stash@{0}"}`, `{"kind":"branch","ref":"unexpected"}`,
		`{"kind":"uncommitted","ref":""}`,
	} {
		if _, code := runCommand(h, "invalid", "diff.set_source", `{"paneID":"p3","source":`+source+`}`); code != "invalid_diff_source" {
			t.Fatal(source, code)
		}
	}
	const args = `{"paneID":"p3","source":{"kind":"branch","against":"refs/heads/main"}}`
	reply, code := runCommand(h, "source", "diff.set_source", args)
	if code != "" || reply.Sequence != 2 ||
		paneRowByID(t, h, "p3").Payload != `{"diffContext":{"capturedSource":{"kind":"branch","against":"refs/heads/main"},"fileRailState":{"isVisible":true},"selectedFile":"a"}}` {
		t.Fatal(reply, code, paneRowByID(t, h, "p3"))
	}
	if _, code := runCommand(h, "same", "diff.set_source", args); code != "" || batchCount(t, h) != 2 {
		t.Fatal(code)
	}
}

func TestPaneFieldRefusals(t *testing.T) {
	h := sessionFixture(t)
	seedPaneFields(t, h)
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = '{"changesContext":{}}' WHERE id = 'p3'`)
	for _, tc := range []struct{ op, args, code string }{
		{"file_preview.set_metadata", `{"metadata":{}}`, "invalid_request"},
		{"file_preview.set_metadata", `{"paneID":"p1","metadata":{"displayName":"","detectedType":"text"}}`, "invalid_preview_metadata"},
		{"file_preview.set_metadata", `{"paneID":"missing","metadata":{"displayName":"a","detectedType":"text"}}`, "pane_not_found"},
		{"file_preview.set_metadata", `{"paneID":"p2","metadata":{"displayName":"a","detectedType":"text"}}`, "invalid_pane_kind"},
		{"diff.set_source", `{"paneID":"p3","source":{"kind":"uncommitted"}}`, "invalid_pane_kind"},
		{"diff.set_source", `{"paneID":"p1","source":{"kind":"uncommitted"}}`, "invalid_pane_kind"},
		{"diff.set_source", `{"paneID":"p3","source":{"kind":"commit"}}`, "invalid_diff_source"},
		{"file_preview.set_location", `{"paneID":"p2","expectedSSHPaneID":"old","location":{"path":"/work/a","rootPath":"/work","sshPaneID":"p2"}}`, "invalid_pane_kind"},
	} {
		if _, code := runCommand(h, "refusal", tc.op, tc.args); code != tc.code {
			t.Fatal(tc, code)
		}
	}
	// A preview of a local file has no SSH pane to recover.
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = '{"filePreviewContext":{"location":{"local":{"path":"/work/a"}}}}' WHERE id = 'p1'`)
	if _, code := runCommand(h, "local", "file_preview.set_location", `{"paneID":"p1","expectedSSHPaneID":"old","location":{"path":"/work/a","rootPath":"/work","sshPaneID":"p2"}}`); code != "invalid_location" {
		t.Fatal(code)
	}
	if batchCount(t, h) != 1 {
		t.Fatal("refusal wrote a batch")
	}
}

func TestPaneFieldBatchReachesPeerStream(t *testing.T) {
	server := streamServer(t)
	seedPaneFields(t, server.host)
	caller, peer := dialStream(t, server), dialStream(t, server)
	for _, client := range []*streamClient{caller, peer} {
		client.subscribe("s", nil)
		client.expect("session.snapshot")
	}
	caller.command("r1", "file_preview.set_metadata", `{"paneID":"p1","metadata":{"displayName":"b","detectedType":"binary"}}`)
	batch := caller.expect("session.batch")
	reply := commandResult(t, caller.expect("service"))
	mirrored := peer.expect("session.batch")
	if reply.Sequence != batch.Sequence || mirrored.Sequence != batch.Sequence ||
		len(mirrored.Upserts.PaneTabs) != 1 || mirrored.Upserts.PaneTabs[0].ID != "p1" ||
		!reflect.DeepEqual(mirrored.Upserts, batch.Upserts) {
		t.Fatal(reply, batch.raw, mirrored.raw)
	}
}
