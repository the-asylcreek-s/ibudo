package server

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"regexp"
	"slices"
	"testing"

	"ibudo-terminal-server/internal/layout"
)

func workspaceCreateArgs(name string) string {
	data, _ := json.Marshal(workspaceCreateArguments{Name: name})
	return string(data)
}

func tabCreateArgs(source string) string {
	return fmt.Sprintf(`{"sourcePaneID":%q}`, source)
}

// requestedCWD is the folder a stored terminal pane was created to start in.
func requestedCWD(t *testing.T, h *hostServices, paneID string) string {
	t.Helper()
	var payload struct{ TerminalContext struct{ RequestedCWD string } }
	if err := json.Unmarshal([]byte(paneRowByID(t, h, paneID).Payload), &payload); err != nil {
		t.Fatal(err)
	}
	return payload.TerminalContext.RequestedCWD
}

// requireWorkspacesHaveTabs checks the shape every create and delete must keep:
// each workspace has a tab, and each tab has a pane and a layout that holds it.
func requireWorkspacesHaveTabs(t *testing.T, h *hostServices) {
	t.Helper()
	snapshot := sessionRead(t, h).Snapshot
	for _, workspace := range snapshot.Workspaces {
		if !slices.ContainsFunc(snapshot.WorkspaceTabs, func(tab sessionWorkspaceTab) bool { return tab.WorkspaceID == workspace.ID }) {
			t.Fatalf("workspace %s has no tab", workspace.ID)
		}
	}
	for _, tab := range snapshot.WorkspaceTabs {
		panes := slices.DeleteFunc(slices.Clone(snapshot.PaneTabs), func(p sessionPaneTab) bool { return p.WorkspaceTabID != tab.ID })
		if len(panes) == 0 {
			t.Fatalf("tab %s has no pane", tab.ID)
		}
		ids := make([]string, len(panes))
		for i, pane := range panes {
			ids[i] = pane.ID
		}
		if layout := exitLayout(t, snapshot, tab.ID); layout == nil || layout.Validate(ids) != nil {
			t.Fatalf("tab %s has no valid layout", tab.ID)
		}
	}
}

func TestTabCreateRows(t *testing.T) {
	home := t.TempDir()
	for _, tc := range []struct {
		name, source string
		reported     map[string]string
		want         string
	}{
		{"reported cwd of the source", "p1", map[string]string{"p1": "/live/p1"}, "/live/p1"},
		{"requested cwd of the source", "p2", map[string]string{"p1": "/live/p1"}, "/work/p2"},
		{"first terminal for an SSH source", "ssh1", nil, "/srv/t2"},
		{"home when the tab has no terminal", "ssh2", nil, home},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("HOME", home)
			h := paneCreateHost(t, true)
			for id, cwd := range tc.reported {
				setReportedCWD(h, id, cwd)
			}
			pinSessionIDs(t, h, "NT", "NP", "NS")
			after := h.sessionCounter
			reply, code := runCommand(h, "c1", "tab.create", tabCreateArgs(tc.source))
			if code != "" {
				t.Fatal(code)
			}
			if want := map[string]string{"tabID": "NT", "paneID": "NP", "slotID": "NS"}; !reflect.DeepEqual(reply.Created, want) {
				t.Fatal(reply.Created)
			}
			batch := lastBatch(t, h, after)
			if len(batch.Deletes) != 0 || len(batch.Upserts.WorkspaceTabs) != 1 || len(batch.Upserts.PaneTabs) != 1 || len(batch.Upserts.LayoutSnapshots) != 1 ||
				len(batch.Upserts.Windows)+len(batch.Upserts.Workspaces) != 0 {
				t.Fatalf("batch = %+v", batch)
			}
			tab := batch.Upserts.WorkspaceTabs[0]
			var payload struct {
				GeneratedTitle string `json:"generatedTitle"`
				WorkspaceID    string `json:"workspaceID"`
			}
			if err := json.Unmarshal([]byte(tab.Payload), &payload); err != nil {
				t.Fatal(err)
			}
			// ws holds t1..t3 at positions 0..2.
			if tab.WorkspaceID != "ws" || tab.WindowID != "w" || *tab.Position != 3 || payload.GeneratedTitle != "Tab 4" || payload.WorkspaceID != "ws" {
				t.Fatalf("tab = %+v, payload %+v", tab, payload)
			}
			if pane := paneRowByID(t, h, "NP"); pane.WorkspaceTabID != "NT" || *pane.Position != 0 || pane.Kind != "terminal" ||
				pane.Payload != terminalPayload("NP", "NT", "Terminal 1", tc.want) {
				t.Fatalf("pane = %+v", pane)
			}
			if got, want := storedLayout(t, h, "NT"), (layout.State{Root: layoutTestLeaf("NS"), SlotRecords: []layout.Slot{maskedSlot("NS", "NP")}, Version: 1}); !reflect.DeepEqual(got, want) {
				t.Fatalf("layout\n got %+v\nwant %+v", got, want)
			}
			requireWorkspacesHaveTabs(t, h)
		})
	}
}

func TestTabCreatePositions(t *testing.T) {
	home := t.TempDir()
	// ws holds t1, t2 and t3 at positions 0..2.
	for _, tc := range []struct {
		name, policy, source string
		positions            map[string]int
		upserted             []string
	}{
		{"after the first tab", afterCurrentPolicy, "p1",
			map[string]int{"t1": 0, "NT": 1, "t2": 2, "t3": 3}, []string{"NT", "t2", "t3"}},
		{"after a middle tab", afterCurrentPolicy, "t2term",
			map[string]int{"t1": 0, "t2": 1, "NT": 2, "t3": 3}, []string{"NT", "t3"}},
		{"after the last tab", afterCurrentPolicy, "ssh2",
			map[string]int{"t1": 0, "t2": 1, "t3": 2, "NT": 3}, []string{"NT"}},
		{"end policy", `{"version":1,"newTabPosition":"end"}`, "p1",
			map[string]int{"t1": 0, "t2": 1, "t3": 2, "NT": 3}, []string{"NT"}},
		{"no policy", "", "p1",
			map[string]int{"t1": 0, "t2": 1, "t3": 2, "NT": 3}, []string{"NT"}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("HOME", home)
			h := paneCreateHost(t, true)
			setTerminalPolicy(t, h, tc.policy)
			pinSessionIDs(t, h, "NT", "NP", "NS")
			after := h.sessionCounter
			if _, code := runCommand(h, "c1", "tab.create", tabCreateArgs(tc.source)); code != "" {
				t.Fatal(code)
			}
			batch := lastBatch(t, h, after)
			var upserted []string
			for _, tab := range batch.Upserts.WorkspaceTabs {
				upserted = append(upserted, tab.ID)
			}
			slices.Sort(upserted)
			if !slices.Equal(upserted, tc.upserted) || len(batch.Deletes) != 0 || len(batch.Upserts.PaneTabs) != 1 || len(batch.Upserts.LayoutSnapshots) != 1 {
				t.Fatalf("batch = %+v", batch)
			}
			positions := map[string]int{}
			for _, tab := range sessionRead(t, h).Snapshot.WorkspaceTabs {
				positions[tab.ID] = *tab.Position
			}
			if !reflect.DeepEqual(positions, tc.positions) {
				t.Fatal(positions)
			}
			for _, tab := range batch.Upserts.WorkspaceTabs {
				if *tab.Position != tc.positions[tab.ID] {
					t.Fatalf("batch row %s at %d", tab.ID, *tab.Position)
				}
			}
			requireWorkspacesHaveTabs(t, h)
		})
	}
}

func TestTabCreateRefusals(t *testing.T) {
	h := paneCreateHost(t, true)
	counter := h.sessionCounter
	for arguments, want := range map[string]string{
		`{}`:                          "invalid_request",
		tabCreateArgs("nope"):         "source_pane_not_found",
		`{"sourcePaneID":"p1","x":1}`: "invalid_request",
	} {
		if _, code := runCommand(h, "c-"+arguments, "tab.create", arguments); code != want {
			t.Fatalf("%s: code = %q, want %q", arguments, code, want)
		}
	}
	t.Setenv("HOME", "")
	if _, code := runCommand(h, "c-home", "tab.create", tabCreateArgs("ssh2")); code != "cwd_unavailable" {
		t.Fatalf("code = %q", code)
	}
	if h.sessionCounter != counter {
		t.Fatal("a refused create wrote")
	}
}

func TestTabCreateClientTabID(t *testing.T) {
	t.Parallel()
	const id = "7B5C1E2A-0000-4000-8000-0000000000E1"
	arguments := func(tabID string) string { return fmt.Sprintf(`{"sourcePaneID":"p1","tabID":%q}`, tabID) }
	h := paneCreateHost(t, true)
	pinSessionIDs(t, h, "NT", "NP", "NS")
	reply, code := runCommand(h, "c1", "tab.create", arguments(id))
	if want := map[string]string{"tabID": id, "paneID": "NP", "slotID": "NS"}; code != "" || !reflect.DeepEqual(reply.Created, want) {
		t.Fatal(code, reply.Created)
	}
	if pane := paneRowByID(t, h, "NP"); pane.WorkspaceTabID != id {
		t.Fatalf("pane = %+v", pane)
	}
	requireWorkspacesHaveTabs(t, h)

	counter := h.sessionCounter
	// A retry answers from the receipt, although the id is taken by now.
	if retry, code := runCommand(h, "c1", "tab.create", arguments(id)); code != "" || !reflect.DeepEqual(retry, reply) {
		t.Fatal(code, retry)
	}
	for name, tabID := range map[string]string{
		"taken": id, "lower case": "7b5c1e2a-0000-4000-8000-0000000000e2", "not a UUID": "t9",
	} {
		if _, code := runCommand(h, "c-"+name, "tab.create", arguments(tabID)); code != "invalid_request" {
			t.Errorf("%s: code = %q", name, code)
		}
	}
	if h.sessionCounter != counter {
		t.Fatal("a retry or refusal wrote")
	}
}

func TestWorkspaceCreateRows(t *testing.T) {
	home := t.TempDir()
	for _, tc := range []struct{ name, argument, want string }{
		{"blank name", "", "Workspace 3"},
		{"trimmed name", "  Build  ", "Build"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("HOME", home)
			s := exitServer(t, "", exitSnapshot())
			pinSessionIDs(t, s.host, "NW", "NT", "NP", "NS")
			before := sessionRead(t, s.host)
			counter := s.host.sessionCounter
			reply, code := runCommand(s.host, "c1", "workspace.create", workspaceCreateArgs(tc.argument))
			if code != "" {
				t.Fatal(code)
			}
			if want := (map[string]string{"workspaceID": "NW", "tabID": "NT", "paneID": "NP", "slotID": "NS"}); !reflect.DeepEqual(reply.Created, want) {
				t.Fatal(reply.Created)
			}
			batch := lastBatch(t, s.host, counter)
			if len(batch.Deletes) != 0 || len(batch.Upserts.Workspaces) != 1 || len(batch.Upserts.WorkspaceTabs) != 1 ||
				len(batch.Upserts.PaneTabs) != 1 || len(batch.Upserts.LayoutSnapshots) != 1 || len(batch.Upserts.Windows) != 0 {
				t.Fatalf("batch = %+v", batch)
			}
			workspace := batch.Upserts.Workspaces[0]
			var payload struct {
				Name                   string `json:"name"`
				IsDefault              bool   `json:"isDefault"`
				SelectedWorkspaceTabID string `json:"selectedWorkspaceTabID"`
			}
			if err := json.Unmarshal([]byte(workspace.Payload), &payload); err != nil {
				t.Fatal(err)
			}
			// ws and ws2 sit at positions 0 and 1.
			if workspace.WindowID != "w" || *workspace.Position != 2 || payload.Name != tc.want || payload.IsDefault || payload.SelectedWorkspaceTabID != "NT" {
				t.Fatalf("workspace = %+v, payload %+v", workspace, payload)
			}
			tab := batch.Upserts.WorkspaceTabs[0]
			if tab.WorkspaceID != "NW" || *tab.Position != 0 || requestedCWD(t, s.host, "NP") != home {
				t.Fatalf("tab = %+v", tab)
			}
			after := sessionRead(t, s.host)
			if !reflect.DeepEqual(after.Snapshot.Windows, before.Snapshot.Windows) {
				t.Fatal("the window row changed")
			}
			if _, deleted := diffSessionSnapshots(before.Snapshot, after.Snapshot); len(deleted) != 0 {
				t.Fatal(deleted)
			}
			requireWorkspacesHaveTabs(t, s.host)
		})
	}
}

func TestWorkspaceCreateRefusals(t *testing.T) {
	h := sessionFixture(t)
	if _, code := runCommand(h, "c1", "workspace.create", workspaceCreateArgs("")); code != "window_not_found" {
		t.Fatalf("code = %q", code)
	}
	h = paneCreateHost(t, false)
	t.Setenv("HOME", "")
	counter := h.sessionCounter
	if _, code := runCommand(h, "c2", "workspace.create", workspaceCreateArgs("")); code != "cwd_unavailable" || h.sessionCounter != counter {
		t.Fatalf("code = %q", code)
	}
}

var payloadStamp = regexp.MustCompile(`\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ`)

// pinStamps replaces every clock-dependent stamp so an exported file does not
// change between runs.
func pinStamps(s *sessionSnapshot) {
	const updated = "2027-01-15T09:00:00.000Z"
	payload := func(row *sessionRow) {
		row.Payload, row.UpdatedAt = payloadStamp.ReplaceAllString(row.Payload, "2027-01-15T09:00:00Z"), updated
	}
	for i := range s.Workspaces {
		payload(&s.Workspaces[i].sessionRow)
	}
	for i := range s.WorkspaceTabs {
		payload(&s.WorkspaceTabs[i].sessionRow)
	}
	for i := range s.PaneTabs {
		payload(&s.PaneTabs[i].sessionRow)
	}
	for i := range s.LayoutSnapshots {
		payload(&s.LayoutSnapshots[i].sessionRow)
	}
}

// TestSessionCreateExportFixtures writes the created rows for the Swift decoder
// test in IbudoTests/SessionCreateFixtureTests.swift. Run with
// IBUDO_CREATE_FIXTURE_DIR=$PWD/testdata/creates.
func TestSessionCreateExportFixtures(t *testing.T) {
	dir := os.Getenv("IBUDO_CREATE_FIXTURE_DIR")
	if dir == "" {
		t.Skip("set IBUDO_CREATE_FIXTURE_DIR to export the created rows")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", "/Users/fixture")
	h := paneCreateHost(t, true)
	for _, tc := range []struct {
		name, id, operation, arguments string
		ids                            []string
	}{
		{"tab-create", "7B5C1E2A-0000-4000-8000-000000000011", "tab.create", tabCreateArgs("p1"),
			[]string{"7B5C1E2A-0000-4000-8000-0000000000C1", "7B5C1E2A-0000-4000-8000-0000000000C2", "7B5C1E2A-0000-4000-8000-0000000000C3"}},
		{"workspace-create", "7B5C1E2A-0000-4000-8000-000000000012", "workspace.create", workspaceCreateArgs(""),
			[]string{"7B5C1E2A-0000-4000-8000-0000000000D1", "7B5C1E2A-0000-4000-8000-0000000000D2", "7B5C1E2A-0000-4000-8000-0000000000D3", "7B5C1E2A-0000-4000-8000-0000000000D4"}},
	} {
		pinSessionIDs(t, h, tc.ids...)
		counter := h.sessionCounter
		if _, code := runCommand(h, tc.id, tc.operation, tc.arguments); code != "" {
			t.Fatal(tc.name, code)
		}
		upserts := lastBatch(t, h, counter).Upserts
		pinStamps(&upserts)
		data, err := json.MarshalIndent(upserts, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, tc.name+".json"), append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
	}
}
