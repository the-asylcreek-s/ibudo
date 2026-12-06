package main

import (
	"bytes"
	"context"
	"encoding/json"
	"os"
	"path/filepath"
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
	reply.Reset()
	if revision, code := run("acknowledgeReset", sessionResetKeys{final.ResetTerminals}, &reply); revision != 1 || code != "" {
		t.Fatal(revision, code)
	}
	bootstrapped := bootstrapSession(t, h, "after-reset")
	repopulated := sessionReadPayload(t, h, lineageRead)
	if bootstrapped.Sequence != 2 || len(repopulated.Snapshot.Windows) != 1 ||
		len(repopulated.Snapshot.PaneTabs) != 1 || repopulated.Snapshot.PaneTabs[0].ID != bootstrapped.Created["paneID"] ||
		len(repopulated.ResetTerminals) != 0 || !reflect.DeepEqual(repopulated.Lineage, after.Lineage) {
		t.Fatal(bootstrapped, repopulated)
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

func TestServerStartupDrainsSessionReset(t *testing.T) {
	dir := serverProcessTestDir(t)
	h, err := newHostServices(dir, "previous")
	if err != nil {
		t.Fatal(err)
	}

	ssh := testSSHConnectionSnapshot()
	ssh.Resource.Owner = h.identity
	ssh.Resource.TerminalID = "ssh-" + ssh.Resource.ConnectionID
	ssh.Resource.OperationID = "44444444-2222-3333-4444-555555555555"
	pendingKey := resetTestKey(managedResetIntent{
		Kind: "pendingSSH", PaneID: "ssh-pane", ServerID: h.identity.ServerID,
		Epoch: h.identity.Epoch, OperationID: ssh.Resource.OperationID,
	})
	managed := *ssh
	managed.Resource.ConnectionID = "55555555-2222-3333-4444-555555555555"
	managed.Resource.TerminalID = "ssh-" + managed.Resource.ConnectionID
	managed.Resource.OperationID = ""
	managedKey := resetTestKey(managedResetIntent{
		Kind: "managedSSH", PaneID: "other-ssh-pane", ServerID: h.identity.ServerID, Epoch: h.identity.Epoch,
		ConnectionID: managed.Resource.ConnectionID, TerminalID: managed.Resource.TerminalID, Generation: managed.Resource.Generation,
	})
	before := sessionRead(t, h)
	payload, err := json.Marshal(sessionResetRequest{
		before.SessionRevision, sessionResetKeys{[]string{"reset-pane", "adopted-pane", "missing-pane", pendingKey, managedKey}},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(payload), &bytes.Buffer{}, ""); code != "" {
		t.Fatal(code)
	}
	// A later layout can adopt a key before the reset is acknowledged.
	sessionSQL(t, h, `INSERT INTO session_windows (id,selected_workspace_id,payload,updated_at) VALUES ('window','base','{}','now');
 INSERT INTO session_workspaces VALUES ('base','window',1,'{}','now');
 INSERT INTO session_workspace_tabs (id,window_id,workspace_id,position,payload,updated_at) VALUES ('tab','window','base',0,'{}','now');
 INSERT INTO session_pane_tabs (id,workspace_tab_id,position,kind,payload,updated_at) VALUES ('adopted-pane','tab',0,'terminal','{}','now');`)
	ledgerPath := filepath.Join(dir, "terminals.json")
	ledger, err := json.Marshal([]ledgerEntry{
		{ID: "reset-pane"}, {ID: "adopted-pane"}, {ID: "unrelated-pane"},
		{ID: ssh.Resource.TerminalID, Managed: ssh}, {ID: managed.Resource.TerminalID, Managed: &managed},
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(ledgerPath, ledger, 0600); err != nil {
		t.Fatal(err)
	}

	startShutdownServer(t, filepath.Join(dir, "s"))

	entries, parseErr, readErr := readLedger(ledgerPath)
	if parseErr != nil || readErr != nil {
		t.Fatal(parseErr, readErr)
	}
	remaining := make(map[string]ledgerEntry)
	for _, entry := range entries {
		remaining[entry.ID] = entry
	}
	if _, ok := remaining["reset-pane"]; ok {
		t.Error("startup kept the reset terminal in the ledger")
	}
	for _, id := range []string{"adopted-pane", "unrelated-pane"} {
		if _, ok := remaining[id]; !ok {
			t.Errorf("startup removed %s", id)
		}
	}
	for _, id := range []string{ssh.Resource.TerminalID, managed.Resource.TerminalID} {
		if got := remaining[id].Managed; got != nil {
			t.Errorf("startup kept unreferenced reset SSH resource %s: %+v", id, got)
		}
	}
	if keys := sessionRead(t, h).ResetTerminals; len(keys) != 0 {
		t.Errorf("startup left reset keys: %q", keys)
	}
}
