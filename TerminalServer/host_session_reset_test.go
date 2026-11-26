package main

import (
	"bytes"
	"context"
	"encoding/json"
	"reflect"
	"strings"
	"testing"
)

func TestSessionResetAndAcknowledgeKeepOpaqueKeys(t *testing.T) {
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
	var reset sessionReplaceResult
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
	if _, _, code := sessionReplace(t, h, final.SessionRevision, before.Snapshot); code != "" {
		t.Fatal(code)
	}
	repopulated := sessionReadPayload(t, h, lineageRead)
	if !reflect.DeepEqual(repopulated.Snapshot, before.Snapshot) || !reflect.DeepEqual(repopulated.Lineage, after.Lineage) {
		t.Fatal(repopulated)
	}
}

func TestSessionResetRollsBackWhenResultCannotBeStaged(t *testing.T) {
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
