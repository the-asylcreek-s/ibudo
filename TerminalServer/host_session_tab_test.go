package main

import (
	"encoding/json"
	"reflect"
	"slices"
	"testing"
)

// Unknown top-level keys and a nested object that is not in sorted order must
// survive a rename byte for byte.
const (
	tabFixturePayload       = `{"generatedTitle":"G","nested":{"b":[1.50,2],"a":1},"unknown":"u","version":1}`
	workspaceFixturePayload = `{"isDefault":false,"name":"Work","nested":{"b":1.50,"a":[1]},"unknown":"u","version":1}`
	baseFixturePayload      = `{"isDefault":true,"name":"Base","version":1}`
)

// seededTabHost holds workspace ws with tabs t1..t4 (positions 0..3) and the
// default workspace base with tabs b1 and b2, each tab with a pane and a layout.
func seededTabHost(t *testing.T) *hostServices {
	t.Helper()
	h := sessionFixture(t)
	position := func(i int) *int { return &i }
	row := func(payload string) sessionRow { return sessionRow{Payload: payload, UpdatedAt: "t0"} }
	snapshot := sessionSnapshot{
		Windows: []sessionWindow{{ID: "w", SelectedWorkspaceID: "ws", sessionRow: row("{}")}},
		Workspaces: []sessionWorkspace{
			{ID: "ws", WindowID: "w", Position: position(0), sessionRow: row(workspaceFixturePayload)},
			{ID: "base", WindowID: "w", Position: position(1), sessionRow: row(baseFixturePayload)},
		},
	}
	for i, id := range []string{"t1", "t2", "t3", "t4"} {
		snapshot.WorkspaceTabs = append(snapshot.WorkspaceTabs,
			sessionWorkspaceTab{ID: id, WindowID: "w", WorkspaceID: "ws", Position: position(i), sessionRow: row(tabFixturePayload)})
	}
	for i, id := range []string{"b1", "b2"} {
		snapshot.WorkspaceTabs = append(snapshot.WorkspaceTabs,
			sessionWorkspaceTab{ID: id, WindowID: "w", WorkspaceID: "base", Position: position(i), sessionRow: row(tabFixturePayload)})
	}
	for _, tab := range snapshot.WorkspaceTabs {
		snapshot.PaneTabs = append(snapshot.PaneTabs,
			sessionPaneTab{ID: "p-" + tab.ID, WorkspaceTabID: tab.ID, Position: position(0), Kind: "terminal", sessionRow: row("{}")})
		snapshot.LayoutSnapshots = append(snapshot.LayoutSnapshots, sessionLayout{WorkspaceTabID: tab.ID, LayoutVersion: 1, sessionRow: row("{}")})
	}
	if _, _, code := sessionReplace(t, h, sessionRead(t, h).SessionRevision, snapshot); code != "" {
		t.Fatal(code)
	}
	return h
}

func tabOrder(t *testing.T, h *hostServices, workspaceID string) []string {
	t.Helper()
	tabs := slices.Clone(sessionRead(t, h).Snapshot.WorkspaceTabs)
	tabs = slices.DeleteFunc(tabs, func(tab sessionWorkspaceTab) bool { return tab.WorkspaceID != workspaceID })
	slices.SortFunc(tabs, func(a, b sessionWorkspaceTab) int { return *a.Position - *b.Position })
	ids := make([]string, len(tabs))
	for i, tab := range tabs {
		ids[i] = tab.ID
	}
	return ids
}

func lastBatch(t *testing.T, h *hostServices) sessionBatch {
	t.Helper()
	batches, err := h.sessionBatchesAfter(h.sessionCounter - 1)
	if err != nil || len(batches) != 1 {
		t.Fatal(batches, err)
	}
	return batches[0]
}

func payloadFields(t *testing.T, payload string) map[string]json.RawMessage {
	t.Helper()
	var fields map[string]json.RawMessage
	if err := json.Unmarshal([]byte(payload), &fields); err != nil {
		t.Fatal(err)
	}
	return fields
}

func tabRow(t *testing.T, snapshot sessionSnapshot, id string) sessionWorkspaceTab {
	t.Helper()
	i := slices.IndexFunc(snapshot.WorkspaceTabs, func(tab sessionWorkspaceTab) bool { return tab.ID == id })
	if i < 0 {
		t.Fatal("no tab", id)
	}
	return snapshot.WorkspaceTabs[i]
}

func TestTabRenameAndClearWriteOneRow(t *testing.T) {
	h := seededTabHost(t)
	before := sessionRead(t, h).Snapshot
	if _, code := runCommand(h, "c1", "tab.rename", `{"workspaceTabID":"t2","title":"  Build  "}`); code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h)
	after := sessionRead(t, h).Snapshot
	if len(batch.Upserts.WorkspaceTabs) != 1 || len(batch.Deletes) != 0 ||
		len(batch.Upserts.Windows)+len(batch.Upserts.Workspaces)+len(batch.Upserts.PaneTabs)+len(batch.Upserts.LayoutSnapshots) != 0 {
		t.Fatal(batch)
	}
	want := before
	want.WorkspaceTabs = slices.Clone(before.WorkspaceTabs)
	renamed := &want.WorkspaceTabs[slices.IndexFunc(want.WorkspaceTabs, func(tab sessionWorkspaceTab) bool { return tab.ID == "t2" })]
	renamed.Payload = `{"generatedTitle":"G","nested":{"b":[1.50,2],"a":1},"titleOverride":"Build","unknown":"u","version":1}`
	renamed.UpdatedAt = tabRow(t, after, "t2").UpdatedAt
	if renamed.UpdatedAt == "t0" || !reflect.DeepEqual(after, want) || !reflect.DeepEqual(batch.Upserts.WorkspaceTabs[0], *renamed) {
		t.Fatal(after, want)
	}

	if _, code := runCommand(h, "c2", "tab.clear_title", `{"workspaceTabID":"t2"}`); code != "" {
		t.Fatal(code)
	}
	if got := tabRow(t, sessionRead(t, h).Snapshot, "t2").Payload; got != tabFixturePayload || len(lastBatch(t, h).Upserts.WorkspaceTabs) != 1 {
		t.Fatal(got)
	}
}

func TestPayloadFieldKeepsUnknownFields(t *testing.T) {
	h := seededTabHost(t)
	for _, tc := range []struct {
		operation, arguments, key, before string
		payload                           func(sessionSnapshot) string
	}{
		{"tab.rename", `{"workspaceTabID":"t1","title":"X"}`, "titleOverride", tabFixturePayload,
			func(s sessionSnapshot) string { return tabRow(t, s, "t1").Payload }},
		{"workspace.rename", `{"workspaceID":"ws","name":"X"}`, "name", workspaceFixturePayload,
			func(s sessionSnapshot) string {
				return s.Workspaces[slices.IndexFunc(s.Workspaces, func(w sessionWorkspace) bool { return w.ID == "ws" })].Payload
			}},
	} {
		if _, code := runCommand(h, tc.operation, tc.operation, tc.arguments); code != "" {
			t.Fatal(tc.operation, code)
		}
		got, want := payloadFields(t, tc.payload(sessionRead(t, h).Snapshot)), payloadFields(t, tc.before)
		if string(got[tc.key]) != `"X"` {
			t.Fatal(tc.operation, got)
		}
		delete(got, tc.key)
		delete(want, tc.key)
		if !reflect.DeepEqual(got, want) {
			t.Fatal(tc.operation, got, want)
		}
	}
}

func TestTabTitleUnchangedWritesNothing(t *testing.T) {
	h := seededTabHost(t)
	if _, code := runCommand(h, "set", "tab.rename", `{"workspaceTabID":"t2","title":"A"}`); code != "" {
		t.Fatal(code)
	}
	counter, batches := h.sessionCounter, batchCount(t, h)
	for _, tc := range []struct{ id, operation, arguments string }{
		{"same-title", "tab.rename", `{"workspaceTabID":"t2","title":" A "}`},
		{"untitled", "tab.clear_title", `{"workspaceTabID":"t1"}`},
	} {
		reply, code := runCommand(h, tc.id, tc.operation, tc.arguments)
		if code != "" || reply.CommandID != tc.id || reply.Sequence != counter || h.sessionCounter != counter || batchCount(t, h) != batches {
			t.Fatal(tc.id, reply, code)
		}
	}
}

func TestTabReorderWritesOnlyMovedRows(t *testing.T) {
	h := seededTabHost(t)
	before := sessionRead(t, h).Snapshot

	// An adjacent swap writes the two tabs that trade places.
	if _, code := runCommand(h, "swap", "tab.reorder", `{"workspaceTabID":"t3","beforeWorkspaceTabID":"t2"}`); code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h)
	if len(batch.Upserts.WorkspaceTabs) != 2 || len(batch.Deletes) != 0 ||
		len(batch.Upserts.Windows)+len(batch.Upserts.Workspaces)+len(batch.Upserts.PaneTabs)+len(batch.Upserts.LayoutSnapshots) != 0 {
		t.Fatal(batch)
	}
	if got := tabOrder(t, h, "ws"); !slices.Equal(got, []string{"t1", "t3", "t2", "t4"}) {
		t.Fatal(got)
	}

	// The last tab to the front shifts every other tab of the workspace.
	if _, code := runCommand(h, "front", "tab.reorder", `{"workspaceTabID":"t4","beforeWorkspaceTabID":"t1"}`); code != "" {
		t.Fatal(code)
	}
	if got := len(lastBatch(t, h).Upserts.WorkspaceTabs); got != 4 {
		t.Fatal(got)
	}
	if got := tabOrder(t, h, "ws"); !slices.Equal(got, []string{"t4", "t1", "t3", "t2"}) {
		t.Fatal(got)
	}

	// Omitting before moves the tab to the end.
	if _, code := runCommand(h, "end", "tab.reorder", `{"workspaceTabID":"t4"}`); code != "" {
		t.Fatal(code)
	}
	if got := tabOrder(t, h, "ws"); !slices.Equal(got, []string{"t1", "t3", "t2", "t4"}) {
		t.Fatal(got)
	}

	// Nothing outside the workspace's tab rows changed.
	after := sessionRead(t, h).Snapshot
	after.WorkspaceTabs = slices.DeleteFunc(slices.Clone(after.WorkspaceTabs), func(tab sessionWorkspaceTab) bool { return tab.WorkspaceID == "ws" })
	untouched := before
	untouched.WorkspaceTabs = slices.DeleteFunc(slices.Clone(before.WorkspaceTabs), func(tab sessionWorkspaceTab) bool { return tab.WorkspaceID == "ws" })
	if !reflect.DeepEqual(after, untouched) {
		t.Fatal(after, untouched)
	}
}

func TestTabReorderRenumbersPositionGaps(t *testing.T) {
	h := seededTabHost(t)
	for tab, position := range map[string]int{"t1": 0, "t2": 5, "t3": 9, "t4": 20} {
		sessionSQL(t, h, "UPDATE session_workspace_tabs SET position = ? WHERE id = ?", position, tab)
	}
	if _, code := runCommand(h, "swap", "tab.reorder", `{"workspaceTabID":"t3","beforeWorkspaceTabID":"t2"}`); code != "" {
		t.Fatal(code)
	}
	positions := map[string]int{}
	for _, tab := range sessionRead(t, h).Snapshot.WorkspaceTabs {
		positions[tab.ID] = *tab.Position
	}
	if positions["t1"] != 0 || positions["t3"] != 1 || positions["t2"] != 2 || positions["t4"] != 3 || len(lastBatch(t, h).Upserts.WorkspaceTabs) != 3 {
		t.Fatal(positions)
	}
}

func TestTabReorderNoOp(t *testing.T) {
	h := seededTabHost(t)
	counter, batches := h.sessionCounter, batchCount(t, h)
	for _, tc := range []struct{ id, arguments string }{
		{"itself", `{"workspaceTabID":"t2","beforeWorkspaceTabID":"t2"}`},
		{"last stays last", `{"workspaceTabID":"t4"}`},
		{"already before", `{"workspaceTabID":"t2","beforeWorkspaceTabID":"t3"}`},
	} {
		reply, code := runCommand(h, tc.id, "tab.reorder", tc.arguments)
		if code != "" || reply.Sequence != counter || h.sessionCounter != counter || batchCount(t, h) != batches {
			t.Fatal(tc.id, reply, code)
		}
	}
}

func TestTabReorderRefusals(t *testing.T) {
	for _, tc := range []struct{ name, arguments, code string }{
		{"unknown tab", `{"workspaceTabID":"nope"}`, "tab_not_found"},
		{"unknown before", `{"workspaceTabID":"t1","beforeWorkspaceTabID":"nope"}`, "tab_not_found"},
		{"before in another workspace", `{"workspaceTabID":"t1","beforeWorkspaceTabID":"b1"}`, "tab_not_found"},
		{"missing tab id", `{"beforeWorkspaceTabID":"t2"}`, "invalid_request"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := seededTabHost(t)
			counter := h.sessionCounter
			if _, code := runCommand(h, "c", "tab.reorder", tc.arguments); code != tc.code || h.sessionCounter != counter {
				t.Fatal(code)
			}
		})
	}
}

func TestWorkspaceRenameOneRowAndRefusals(t *testing.T) {
	h := seededTabHost(t)
	before := sessionRead(t, h).Snapshot
	if _, code := runCommand(h, "c1", "workspace.rename", `{"workspaceID":"ws","name":"  Dev  "}`); code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h)
	if len(batch.Upserts.Workspaces) != 1 || len(batch.Deletes) != 0 ||
		len(batch.Upserts.Windows)+len(batch.Upserts.WorkspaceTabs)+len(batch.Upserts.PaneTabs)+len(batch.Upserts.LayoutSnapshots) != 0 {
		t.Fatal(batch)
	}
	after := sessionRead(t, h).Snapshot
	want := before
	want.Workspaces = slices.Clone(before.Workspaces)
	want.Workspaces[0].Payload = `{"isDefault":false,"name":"Dev","nested":{"b":1.50,"a":[1]},"unknown":"u","version":1}`
	want.Workspaces[0].UpdatedAt = after.Workspaces[0].UpdatedAt
	if want.Workspaces[0].UpdatedAt == "t0" || !reflect.DeepEqual(after, want) || !reflect.DeepEqual(batch.Upserts.Workspaces[0], want.Workspaces[0]) {
		t.Fatal(after, want)
	}

	counter := h.sessionCounter
	if reply, code := runCommand(h, "same", "workspace.rename", `{"workspaceID":"ws","name":"Dev"}`); code != "" || reply.Sequence != counter || h.sessionCounter != counter {
		t.Fatal(reply, code)
	}
	sessionSQL(t, h, "UPDATE session_workspaces SET payload = '[]' WHERE id = 'base'")
	for _, tc := range []struct{ name, arguments, code string }{
		{"payload not an object", `{"workspaceID":"base","name":"X"}`, "internal_error"},
		{"blank name", `{"workspaceID":"ws","name":" \t "}`, "invalid_workspace_name"},
		{"unknown workspace", `{"workspaceID":"nope","name":"X"}`, "workspace_not_found"},
		{"missing id", `{"name":"X"}`, "invalid_request"},
	} {
		if _, code := runCommand(h, tc.name, "workspace.rename", tc.arguments); code != tc.code || h.sessionCounter != counter {
			t.Fatal(tc.name, code)
		}
	}
	sessionSQL(t, h, "UPDATE session_workspaces SET payload = ? WHERE id = 'base'", baseFixturePayload)
	if _, code := runCommand(h, "default", "workspace.rename", `{"workspaceID":"base","name":"X"}`); code != "protected_default_workspace" || h.sessionCounter != counter {
		t.Fatal(code)
	}
}
