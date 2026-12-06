package main

import (
	"context"
	"encoding/json"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"
)

// Swift-style pane payload: every key JSONEncoder writes, in byte-sorted order,
// with an escaped slash, an HTML character and a nested object.
const untitledPanePayload = `{"browserContext":{"url":"https:\/\/example.com\/a?x=1&y=<2>","history":[{"n":1.50}]},` +
	`"capturedPanelContext":{},"createdAt":770000000.123,"diffContext":{"base":"main"},` +
	`"filePreviewContext":{"path":"\/tmp\/a b.txt"},"generatedTitle":"zsh <build>","kind":"terminal",` +
	`"lastProgramTitle":"vim","paneContentID":"c1","sanitizedEnvironmentOverrides":{"A":"1"},` +
	`"sshTerminalContext":{"profile":"p"},"terminalContext":{"cwd":"\/Users\/me"},` +
	`"updatedAt":770000001.5,"version":1,"workspaceTabID":"t1"}`

func titledPanePayload(title string) string {
	return strings.Replace(untitledPanePayload, `"updatedAt"`, `"titleOverride":`+title+`,"updatedAt"`, 1)
}

func TestSessionPanePayloadKeysAreByteSorted(t *testing.T) {
	var fields map[string]json.RawMessage
	if err := json.Unmarshal([]byte(titledPanePayload(`"T"`)), &fields); err != nil {
		t.Fatal(err)
	}
	// Go sorts map keys by bytes. The fixture must already be in that order, or
	// editing a Swift-written payload would reorder it.
	var order []string
	dec := json.NewDecoder(strings.NewReader(titledPanePayload(`"T"`)))
	dec.Token()
	for dec.More() {
		key, _ := dec.Token()
		order = append(order, key.(string))
		var skip json.RawMessage
		dec.Decode(&skip)
	}
	if !slices.IsSorted(order) || len(order) != 16 {
		t.Fatal(order)
	}
}

func TestSessionPaneTitleOverrideEditsOnlyThatKey(t *testing.T) {
	str := func(s string) *string { return &s }
	titled := titledPanePayload(`"Old <b> & \"q\""`)
	for _, tc := range []struct {
		name    string
		payload string
		title   *string
		want    string
	}{
		{"rename adds the key", untitledPanePayload, str(`New`), titledPanePayload(`"New"`)},
		{"rename replaces the key", titledPanePayload(`"Old"`), str(`New`), titledPanePayload(`"New"`)},
		{"html and quotes stay unescaped", untitledPanePayload, str(`a<b>&"c"`), titledPanePayload(`"a<b>&\"c\""`)},
		{"clear removes the key", titledPanePayload(`"Old"`), nil, untitledPanePayload},
		{"clear on untitled changes nothing", untitledPanePayload, nil, untitledPanePayload},
		{"rename to the same title changes nothing", titled, str(`Old <b> & "q"`), titled},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := setTitleOverride(tc.payload, tc.title)
			if err != nil || got != tc.want {
				t.Fatalf("got %s (%v)\nwant %s", got, err, tc.want)
			}
		})
	}

	renamed, _ := setTitleOverride(untitledPanePayload, str("X"))
	if cleared, _ := setTitleOverride(renamed, nil); cleared != untitledPanePayload {
		t.Fatal(cleared)
	}
	for _, payload := range []string{`[]`, `"s"`, `null`, `{`} {
		if _, err := setTitleOverride(payload, str("X")); err == nil {
			t.Fatal(payload)
		}
	}
}

func commandPayload(id, operation, arguments string) json.RawMessage {
	data, _ := json.Marshal(map[string]any{"commandId": id, "operation": operation, "arguments": json.RawMessage(arguments)})
	return data
}

func runCommand(h *hostServices, id, operation, arguments string) (sessionCommandReply, string) {
	reply, _, code := h.runSessionCommand(context.Background(), commandPayload(id, operation, arguments))
	return reply, code
}

func renameArguments(pane, title string) string {
	data, _ := json.Marshal(paneRenameArguments{pane, title})
	return string(data)
}

// seededSessionHost holds the batchTestSnapshot rows with a realistic payload
// on pane p1, written through replace so its batch is sequence 1.
func seededSessionHost(t *testing.T) (*hostServices, sessionReadResult) {
	t.Helper()
	return seedSessionHost(t, sessionFixture(t))
}

func seedSessionHost(t *testing.T, h *hostServices) (*hostServices, sessionReadResult) {
	t.Helper()
	snapshot := batchTestSnapshot()
	snapshot.PaneTabs[0].Payload = untitledPanePayload
	if _, _, code := sessionReplace(t, h, sessionRead(t, h).SessionRevision, snapshot); code != "" {
		t.Fatal(code)
	}
	return h, sessionRead(t, h)
}

func paneTitleOverride(t *testing.T, h *hostServices, id string) string {
	t.Helper()
	for _, pane := range sessionRead(t, h).Snapshot.PaneTabs {
		if pane.ID == id {
			var payload struct{ TitleOverride string }
			if err := json.Unmarshal([]byte(pane.Payload), &payload); err != nil {
				t.Fatal(err)
			}
			return payload.TitleOverride
		}
	}
	t.Fatal("no pane", id)
	return ""
}

func batchCount(t *testing.T, h *hostServices) int {
	t.Helper()
	batches, err := h.sessionBatchesAfter(0)
	if err != nil {
		t.Fatal(err)
	}
	return len(batches)
}

func TestSessionCommandRenameWritesOneRow(t *testing.T) {
	h, before := seededSessionHost(t)
	reply, code := runCommand(h, "c1", "pane.rename", renameArguments("p1", "  Build  "))
	if code != "" {
		t.Fatal(code)
	}
	batches, err := h.sessionBatchesAfter(1)
	if err != nil || len(batches) != 1 {
		t.Fatal(batches, err)
	}
	batch := batches[0]
	after := sessionRead(t, h)
	if reply.CommandID != "c1" || reply.Sequence != batch.Sequence || batch.Sequence != 2 || batch.SessionRevision != after.SessionRevision {
		t.Fatal(reply, batch.Sequence, batch.SessionRevision, after.SessionRevision)
	}
	if len(batch.Upserts.PaneTabs) != 1 || len(batch.Deletes) != 0 ||
		len(batch.Upserts.Windows)+len(batch.Upserts.Workspaces)+len(batch.Upserts.WorkspaceTabs)+len(batch.Upserts.LayoutSnapshots) != 0 {
		t.Fatal(batch)
	}

	want := before.Snapshot
	want.PaneTabs = slices.Clone(want.PaneTabs)
	changed := &want.PaneTabs[slices.IndexFunc(want.PaneTabs, func(p sessionPaneTab) bool { return p.ID == "p1" })]
	changed.Payload = titledPanePayload(`"Build"`)
	changed.UpdatedAt = after.Snapshot.PaneTabs[slices.IndexFunc(after.Snapshot.PaneTabs, func(p sessionPaneTab) bool { return p.ID == "p1" })].UpdatedAt
	if changed.UpdatedAt == before.Snapshot.PaneTabs[0].UpdatedAt || !reflect.DeepEqual(after.Snapshot, want) {
		t.Fatal(after.Snapshot, want)
	}
	if !reflect.DeepEqual(batch.Upserts.PaneTabs[0], *changed) {
		t.Fatal(batch.Upserts.PaneTabs[0])
	}
}

func TestSessionCommandRetryReturnsOriginalReceipt(t *testing.T) {
	h, _ := seededSessionHost(t)
	first, code := runCommand(h, "id1", "pane.rename", renameArguments("p1", "A"))
	if code != "" {
		t.Fatal(code)
	}
	if _, code := runCommand(h, "id2", "pane.rename", renameArguments("p1", "B")); code != "" {
		t.Fatal(code)
	}
	counter, batches := h.sessionCounter, batchCount(t, h)

	retry, code := runCommand(h, "id1", "pane.rename", renameArguments("p1", "A"))
	if code != "" || !reflect.DeepEqual(retry, first) || retry.Sequence != 2 {
		t.Fatal(retry, first, code)
	}
	if title := paneTitleOverride(t, h, "p1"); title != "B" || h.sessionCounter != counter || batchCount(t, h) != batches {
		t.Fatal(title, h.sessionCounter, batchCount(t, h))
	}
}

func TestSessionCommandReusedIDWithOtherArgumentsIsRefused(t *testing.T) {
	h, _ := seededSessionHost(t)
	if _, code := runCommand(h, "id1", "pane.rename", renameArguments("p1", "A")); code != "" {
		t.Fatal(code)
	}
	counter := h.sessionCounter
	for _, tc := range []struct{ operation, arguments string }{
		{"pane.rename", renameArguments("p1", "B")},
		{"pane.clear_title", `{"paneID":"p1"}`},
	} {
		if _, code := runCommand(h, "id1", tc.operation, tc.arguments); code != "command_id_reused" {
			t.Fatal(tc.operation, code)
		}
	}
	if paneTitleOverride(t, h, "p1") != "A" || h.sessionCounter != counter {
		t.Fatal("a refused reuse wrote")
	}
}

func TestSessionCommandConcurrentRetriesRecordOneBatch(t *testing.T) {
	h, _ := seededSessionHost(t)
	replies := make([]sessionCommandReply, 8)
	codes := make([]string, 8)
	var wg sync.WaitGroup
	for i := range replies {
		wg.Add(1)
		go func() {
			defer wg.Done()
			replies[i], codes[i] = runCommand(h, "same", "pane.rename", renameArguments("p1", "A"))
		}()
	}
	wg.Wait()
	for i := range replies {
		if codes[i] != "" || !reflect.DeepEqual(replies[i], replies[0]) {
			t.Fatal(i, replies[i], codes[i])
		}
	}
	if batchCount(t, h) != 2 || replies[0].Sequence != 2 {
		t.Fatal(batchCount(t, h), replies[0])
	}
}

func TestSessionCommandNoChangeWritesNothingButIsRemembered(t *testing.T) {
	h, _ := seededSessionHost(t)
	runCommand(h, "set", "pane.rename", renameArguments("p1", "A"))
	counter := h.sessionCounter
	for _, tc := range []struct{ id, operation, arguments string }{
		{"same-title", "pane.rename", renameArguments("p1", " A ")},
		{"untitled", "pane.clear_title", `{"paneID":"p2"}`},
	} {
		reply, code := runCommand(h, tc.id, tc.operation, tc.arguments)
		if code != "" || reply.CommandID != tc.id || reply.Sequence != counter || h.sessionCounter != counter {
			t.Fatal(tc.id, reply, code)
		}
	}
	// A later write must not change what the earlier no-op reported.
	runCommand(h, "later", "pane.clear_title", `{"paneID":"p1"}`)
	if reply, _ := runCommand(h, "untitled", "pane.clear_title", `{"paneID":"p2"}`); reply.Sequence != counter {
		t.Fatal(reply)
	}
}

func TestSessionCommandRefusals(t *testing.T) {
	for _, tc := range []struct {
		name    string
		payload json.RawMessage
		code    string
	}{
		{"missing pane", commandPayload("c", "pane.rename", renameArguments("nope", "T")), "pane_not_found"},
		{"missing pane on clear", commandPayload("c", "pane.clear_title", `{"paneID":"nope"}`), "pane_not_found"},
		{"blank title", commandPayload("c", "pane.rename", renameArguments("p1", " \t\n ")), "invalid_pane_title"},
		{"missing tab", commandPayload("c", "tab.rename", `{"workspaceTabID":"nope","title":"T"}`), "tab_not_found"},
		{"blank tab title", commandPayload("c", "tab.rename", `{"workspaceTabID":"t1","title":" "}`), "invalid_tab_title"},
		{"missing tab id on clear", commandPayload("c", "tab.clear_title", `{}`), "invalid_request"},
		{"unknown tab argument", commandPayload("c", "tab.reorder", `{"workspaceTabID":"t1","extra":1}`), "invalid_request"},
		{"missing workspace", commandPayload("c", "workspace.rename", `{"workspaceID":"nope","name":"N"}`), "workspace_not_found"},
		{"unknown operation", commandPayload("c", "pane.explode", `{}`), "unsupported_operation"},
		{"unknown argument field", commandPayload("c", "pane.rename", `{"paneID":"p1","title":"T","extra":1}`), "invalid_request"},
		{"missing pane id", commandPayload("c", "pane.rename", `{"title":"T"}`), "invalid_request"},
		{"arguments not an object", commandPayload("c", "pane.clear_title", `[]`), "invalid_request"},
		{"missing arguments", json.RawMessage(`{"commandId":"c","operation":"pane.rename"}`), "invalid_request"},
		{"missing command id", commandPayload("", "pane.rename", renameArguments("p1", "T")), "invalid_request"},
		{"long command id", commandPayload(strings.Repeat("x", 129), "pane.rename", renameArguments("p1", "T")), "invalid_request"},
		{"unknown envelope field", json.RawMessage(`{"commandId":"c","operation":"pane.rename","arguments":{},"extra":1}`), "invalid_request"},
		{"not an object", json.RawMessage(`[]`), "invalid_request"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h, _ := seededSessionHost(t)
			counter := h.sessionCounter
			if _, _, code := h.runSessionCommand(context.Background(), tc.payload); code != tc.code {
				t.Fatal(code)
			}
			if h.sessionCounter != counter || paneTitleOverride(t, h, "p1") != "" {
				t.Fatal("a refusal wrote")
			}
		})
	}

	// A refusal is not remembered, so the same id can be retried.
	h, _ := seededSessionHost(t)
	if _, code := runCommand(h, "retry", "pane.rename", renameArguments("nope", "T")); code != "pane_not_found" {
		t.Fatal(code)
	}
	if _, code := runCommand(h, "retry", "pane.rename", renameArguments("p1", "T")); code != "" {
		t.Fatal(code)
	}
}

func TestSessionCommandRefusesPayloadThatIsNotAnObject(t *testing.T) {
	h, _ := seededSessionHost(t)
	sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = '[]' WHERE id = 'p2'")
	counter := h.sessionCounter
	if _, code := runCommand(h, "c", "pane.rename", renameArguments("p2", "T")); code != "internal_error" {
		t.Fatal(code)
	}
	if h.sessionCounter != counter {
		t.Fatal("a refusal wrote")
	}
}

func TestSessionReplaceBesideCommands(t *testing.T) {
	h, _ := seededSessionHost(t)
	stale := sessionRead(t, h).SessionRevision
	if _, code := runCommand(h, "c1", "pane.rename", renameArguments("p1", "Mine")); code != "" {
		t.Fatal(code)
	}
	counter, batches := h.sessionCounter, batchCount(t, h)

	// A client that read before the command is told to reread, and nothing moves.
	if _, _, code := sessionReplace(t, h, stale, batchTestSnapshot()); code != "session_conflict" {
		t.Fatal(code)
	}
	if paneTitleOverride(t, h, "p1") != "Mine" || h.sessionCounter != counter || batchCount(t, h) != batches {
		t.Fatal("a conflicted replace changed state")
	}

	// The command's batch revision is a valid replace token, and commands continue on top.
	current := sessionRead(t, h)
	last, _ := h.sessionBatchesAfter(counter - 1)
	if last[0].SessionRevision != current.SessionRevision {
		t.Fatal(last[0].SessionRevision, current.SessionRevision)
	}
	next := current.Snapshot
	next.WorkspaceTabs = slices.Clone(next.WorkspaceTabs)
	next.WorkspaceTabs[0].Payload = `{"edited":true}`
	if _, _, code := sessionReplace(t, h, last[0].SessionRevision, next); code != "" {
		t.Fatal(code)
	}
	if _, code := runCommand(h, "c2", "pane.rename", renameArguments("p1", "Again")); code != "" {
		t.Fatal(code)
	}
	if paneTitleOverride(t, h, "p1") != "Again" || h.sessionCounter != counter+2 {
		t.Fatal(paneTitleOverride(t, h, "p1"), h.sessionCounter)
	}
}

func (c *streamClient) command(id, operation, arguments string) {
	c.t.Helper()
	c.send(hostRequest{Version: 1, ID: id, Identity: &c.h.identity, Method: "session.command", Payload: commandPayload("cmd-"+id, operation, arguments)})
}

func commandResult(t *testing.T, frame streamFrame) sessionCommandReply {
	t.Helper()
	if frame.Type != "service" || frame.Service.Error != nil {
		t.Fatal(frame.raw)
	}
	var reply sessionCommandReply
	if err := json.Unmarshal(frame.Service.Result, &reply); err != nil {
		t.Fatal(err)
	}
	return reply
}

func TestSessionStreamCommandBatchPrecedesReply(t *testing.T) {
	s := streamServer(t)
	h, _ := seedSessionHost(t, s.host)
	caller, other := dialStream(t, s), dialStream(t, s)
	for _, c := range []*streamClient{caller, other} {
		c.subscribe("s", nil)
		c.expect("session.snapshot")
	}

	caller.command("r1", "pane.rename", renameArguments("p1", "Streamed"))
	batch := caller.expect("session.batch")
	reply := caller.expect("service")
	result := commandResult(t, reply)
	if reply.Service.ID != "r1" || result.CommandID != "cmd-r1" || result.Sequence != batch.Sequence || batch.Sequence != 2 ||
		reply.Service.Revision != h.currentRevision() || len(batch.Upserts.PaneTabs) != 1 || batch.Upserts.PaneTabs[0].ID != "p1" {
		t.Fatal(batch.raw, reply.raw)
	}
	if mirrored := other.expect("session.batch"); mirrored.Sequence != batch.Sequence || mirrored.SessionRevision != batch.SessionRevision ||
		!reflect.DeepEqual(mirrored.Upserts, batch.Upserts) {
		t.Fatal(mirrored.raw)
	}

	// A command that changes nothing replies without a batch on either connection.
	caller.command("r2", "pane.rename", renameArguments("p1", "Streamed"))
	noop := commandResult(t, caller.expect("service"))
	if noop.Sequence != 2 {
		t.Fatal(noop)
	}
	caller.expectOnlyReply("probe")
	other.expectOnlyReply("probe")
}

func TestSessionStreamCommandErrorKeepsConnection(t *testing.T) {
	s := streamServer(t)
	seedSessionHost(t, s.host)
	c := dialStream(t, s)
	c.subscribe("s", nil)
	c.expect("session.snapshot")

	c.command("e1", "pane.explode", `{}`)
	if reply := c.expect("service"); reply.Service.ID != "e1" || reply.Service.Error == nil ||
		reply.Service.Error.Code != "unsupported_operation" || reply.Service.Error.Message != "Session command: unsupported_operation" {
		t.Fatal(reply.raw)
	}
	c.command("e2", "pane.rename", renameArguments("p1", "Still works"))
	c.expect("session.batch")
	if result := commandResult(t, c.expect("service")); result.CommandID != "cmd-e2" {
		t.Fatal(result)
	}
}
