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
	sessionSQL(t, h, `INSERT INTO session_windows VALUES ('window','base','not JSON','now');
 INSERT INTO session_workspaces VALUES ('base','window',1,'{}','now');
 INSERT INTO session_workspace_tabs VALUES ('tab','window','base',0,'{}','now');
 INSERT INTO session_reset_terminals VALUES ('previous');`)
	before := sessionRead(t, h)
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
	unchanged := sessionRead(t, h)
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
	after := sessionRead(t, h)
	if after.SessionRevision != reset.SessionRevision || after.SessionRevision == before.SessionRevision ||
		!reflect.DeepEqual(reset.RemovedTabs, []sessionRemovedTab{{"base", "tab"}}) || len(after.Snapshot.Windows) != 0 ||
		!reflect.DeepEqual(after.ResetTerminals, []string{key, "local", "previous"}) {
		t.Fatal(reset, after)
	}
	reply.Reset()
	if revision, code := run("acknowledgeReset", sessionResetKeys{[]string{key, "already gone", key}}, &reply); revision != 1 || code != "" {
		t.Fatal(revision, code)
	}
	final := sessionRead(t, h)
	if final.SessionRevision != after.SessionRevision || h.currentRevision() != 1 ||
		!reflect.DeepEqual(final.ResetTerminals, []string{"local", "previous"}) {
		t.Fatal(final)
	}
}

func TestSessionResetRollsBackWhenResultCannotBeStaged(t *testing.T) {
	h := sessionFixture(t)
	sessionSQL(t, h, "INSERT INTO session_windows VALUES ('window','base','payload','now')")
	before := sessionRead(t, h)
	data, _ := json.Marshal(sessionResetRequest{before.SessionRevision, sessionResetKeys{[]string{"key"}}})
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(data), failingSessionOutput{}, ""); code != "storage_unavailable" {
		t.Fatal(code)
	}
	if !reflect.DeepEqual(sessionRead(t, h), before) || h.currentRevision() != 0 {
		t.Fatal("failed reset changed state")
	}
	for _, input := range []string{`{"expectedSessionRevision":"token"}`, `{"expectedSessionRevision":"token","resetTerminals":[""]}`} {
		if _, code := h.writeSessionOperation(context.Background(), "reset", strings.NewReader(input), &bytes.Buffer{}, ""); code != "invalid_request" {
			t.Fatal(code)
		}
	}
}
