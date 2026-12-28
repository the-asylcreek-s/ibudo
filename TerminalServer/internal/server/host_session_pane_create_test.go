package server

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"sync"
	"testing"

	"ibudo-terminal-server/internal/layout"
)

const paneCreateLaunchIdentity = `{"kind":"profile","profileID":"9AE01BE0-9527-4A9C-A1B1-EA9895319DE3","profileRevision":1,` +
	`"snapshot":{"address":"owner.example","authenticationMode":"agent_or_default","identityFileReferences":[],"supportedOptions":{"setEnv":[]}}}`

func pinSessionIDs(t *testing.T, h *hostServices, ids ...string) {
	t.Helper()
	previous := h.newSessionID
	t.Cleanup(func() { h.newSessionID = previous })
	h.newSessionID = func() (string, error) {
		if len(ids) == 0 {
			t.Error("more ids minted than pinned")
			return "UNPINNED", nil
		}
		id := ids[0]
		ids = ids[1:]
		return id, nil
	}
}

func createArguments(tab, source, placement, kind, location string) string {
	arguments := fmt.Sprintf(`{"workspaceTabID":%q,"sourcePaneID":%q,"placement":%q,"kind":%q`, tab, source, placement, kind)
	if location != "" {
		arguments += `,"location":` + location
	}
	return arguments + `}`
}

func pcTerminalRow(id, tab string, position int, cwd string) sessionPaneTab {
	context := ""
	if cwd != "" {
		context = fmt.Sprintf(`,"terminalContext":{"requestedCWD":%q}`, cwd)
	}
	return pcPaneRow(id, tab, position, "terminal",
		fmt.Sprintf(`{"generatedTitle":"Terminal 1","kind":"terminal","paneContentID":%q%s,"version":1,"workspaceTabID":%q}`, id, context, tab))
}

func pcSSHRow(id, tab string, position int) sessionPaneTab {
	return pcPaneRow(id, tab, position, "sshTerminal",
		fmt.Sprintf(`{"generatedTitle":"Terminal 1","kind":"sshTerminal","paneContentID":%q,"sshTerminalContext":{"launchIdentity":%s},"version":1,"workspaceTabID":%q}`,
			id, paneCreateLaunchIdentity, tab))
}

func pcPaneRow(id, tab string, position int, kind, payload string) sessionPaneTab {
	return sessionPaneTab{ID: id, WorkspaceTabID: tab, Position: &position, Kind: kind, sessionRow: sessionRow{Payload: payload, UpdatedAt: "t0"}}
}

func pcLayoutRow(tab string, root layout.Node, slots ...layout.Slot) sessionLayout {
	payload, err := layout.Payload{LayoutState: layout.State{Root: root, SlotRecords: slots, Version: 1}, Version: 1, WorkspaceTabID: tab}.Encode()
	if err != nil {
		panic(err)
	}
	return sessionLayout{WorkspaceTabID: tab, LayoutVersion: 1, sessionRow: sessionRow{Payload: payload, UpdatedAt: "t0"}}
}

// paneCreateSnapshot has three tabs:
//
//	t1: [s1: p1] | [s2: p2 p3], all terminals with a requested cwd
//	t2: [s1: ssh1 t2term], an SSH pane in front of a terminal
//	t3: [s1: ssh2], an SSH pane and no terminal
func paneCreateSnapshot() sessionSnapshot {
	snapshot := batchTestSnapshot()
	snapshot.WorkspaceTabs = append(snapshot.WorkspaceTabs[:1:1], snapshot.WorkspaceTabs[1])
	tab3Position := 2
	snapshot.WorkspaceTabs = append(snapshot.WorkspaceTabs, sessionWorkspaceTab{ID: "t3", WindowID: "w", WorkspaceID: "ws", Position: &tab3Position,
		sessionRow: sessionRow{Payload: "{}", UpdatedAt: "t0"}})
	snapshot.PaneTabs = []sessionPaneTab{
		pcTerminalRow("p1", "t1", 0, "/work/p1"), pcTerminalRow("p2", "t1", 1, "/work/p2"), pcTerminalRow("p3", "t1", 2, "/work/p3"),
		pcSSHRow("ssh1", "t2", 0), pcTerminalRow("t2term", "t2", 1, "/srv/t2"),
		pcSSHRow("ssh2", "t3", 0),
	}
	snapshot.LayoutSnapshots = []sessionLayout{
		pcLayoutRow("t1", layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			layoutTestSlot("s1", "p1"), layoutTestSlot("s2", "p2", "p3")),
		pcLayoutRow("t2", layoutTestLeaf("s1"), layoutTestSlot("s1", "ssh1", "t2term")),
		pcLayoutRow("t3", layoutTestLeaf("s1"), layoutTestSlot("s1", "ssh2")),
	}
	return snapshot
}

func paneCreateHost(t *testing.T, withOwner bool) *hostServices {
	t.Helper()
	h := sessionFixture(t)
	if withOwner {
		h = streamServer(t).host
	}
	seedSession(t, h, paneCreateSnapshot())
	return h
}

func setReportedCWD(h *hostServices, paneID, cwd string) {
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	if h.owner.terminalMetadata == nil {
		h.owner.terminalMetadata = make(map[string]terminalMetadata)
	}
	h.owner.terminalMetadata[paneID] = terminalMetadata{CWD: cwd}
}

func tabPositions(t *testing.T, h *hostServices, tab string) map[string]int {
	t.Helper()
	positions := map[string]int{}
	for _, pane := range sessionRead(t, h).Snapshot.PaneTabs {
		if pane.WorkspaceTabID == tab {
			positions[pane.ID] = *pane.Position
		}
	}
	return positions
}

func paneRowByID(t *testing.T, h *hostServices, id string) sessionPaneTab {
	t.Helper()
	for _, pane := range sessionRead(t, h).Snapshot.PaneTabs {
		if pane.ID == id {
			return pane
		}
	}
	t.Fatal("no pane", id)
	return sessionPaneTab{}
}

func storedLayout(t *testing.T, h *hostServices, tab string) layout.State {
	t.Helper()
	for _, row := range sessionRead(t, h).Snapshot.LayoutSnapshots {
		if row.WorkspaceTabID == tab {
			layout, err := layout.DecodePayload(row.Payload)
			if err != nil {
				t.Fatal(err)
			}
			state := layout.LayoutState
			for i := range state.SlotRecords {
				state.SlotRecords[i].CreatedAt, state.SlotRecords[i].UpdatedAt = "", ""
			}
			return state
		}
	}
	t.Fatal("no layout", tab)
	return layout.State{}
}

func maskedSlot(id string, panes ...string) layout.Slot {
	return layout.Slot{ContentIDs: panes, ID: id}
}

func terminalPayload(id, tab, title, cwd string) string {
	return fmt.Sprintf(`{"createdAt":"1970-01-01T00:00:00Z","generatedTitle":%q,"kind":"terminal","paneContentID":%q,`+
		`"sanitizedEnvironmentOverrides":{},"terminalContext":{"environmentOverrides":{},"requestedCWD":%q,`+
		`"shellIntegrationStatus":"requested","startupIntent":"local_shell","titleMetadata":{}},`+
		`"updatedAt":"1970-01-01T00:00:00Z","version":1,"workspaceTabID":%q}`, title, id, cwd, tab)
}

func previewPayload(id, tab, title, location string) string {
	return fmt.Sprintf(`{"createdAt":"1970-01-01T00:00:00Z","filePreviewContext":{"location":%s,"mode":"automatic",`+
		`"scroll":{"column":0,"line":0,"verticalOffset":0}},"generatedTitle":%q,"kind":"filePreview","paneContentID":%q,`+
		`"sanitizedEnvironmentOverrides":{},"updatedAt":"1970-01-01T00:00:00Z","version":1,"workspaceTabID":%q}`, location, title, id, tab)
}

const afterCurrentPolicy = `{"version":1,"newPanePosition":"after_current","newTabPosition":"after_current"}`

// setTerminalPolicy publishes policy as the owner's terminal policy; empty publishes none.
func setTerminalPolicy(t *testing.T, h *hostServices, policy string) {
	t.Helper()
	if policy == "" {
		return
	}
	h.terminalPolicyPath = filepath.Join(t.TempDir(), "terminal-policy.json")
	if err := saveTerminalPolicy(h.terminalPolicyPath, []byte(policy)); err != nil {
		t.Fatal(err)
	}
}

func TestSessionPaneCreatePlacements(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, source, placement string
		policy                  string
		root                    layout.Node
		slots                   []layout.Slot
		slotID                  string
		positions               map[string]int
		upserted                []string
	}{
		{
			name: "same slot", source: "p1", placement: "sameSlot", slotID: "s1",
			root:      layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layout.Slot{maskedSlot("s1", "p1", "N1"), maskedSlot("s2", "p2", "p3")},
			positions: map[string]int{"p1": 0, "N1": 1, "p2": 2, "p3": 3}, upserted: []string{"N1", "p2", "p3"},
		},
		{
			name: "same slot after the source", source: "p2", placement: "sameSlot", slotID: "s2", policy: afterCurrentPolicy,
			root:      layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layout.Slot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "N1", "p3")},
			positions: map[string]int{"p1": 0, "p2": 1, "N1": 2, "p3": 3}, upserted: []string{"N1", "p3"},
		},
		{
			name: "same slot after the last pane appends", source: "p3", placement: "sameSlot", slotID: "s2", policy: afterCurrentPolicy,
			root:      layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layout.Slot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "p3", "N1")},
			positions: map[string]int{"p1": 0, "p2": 1, "p3": 2, "N1": 3}, upserted: []string{"N1"},
		},
		{
			name: "same slot with the end policy appends", source: "p2", placement: "sameSlot", slotID: "s2", policy: `{"version":1,"newPanePosition":"end"}`,
			root:      layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layout.Slot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "p3", "N1")},
			positions: map[string]int{"p1": 0, "p2": 1, "p3": 2, "N1": 3}, upserted: []string{"N1"},
		},
		{
			name: "split right ignores the policy", source: "p1", placement: "splitRight", slotID: "S1", policy: afterCurrentPolicy,
			root: layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5,
				layoutTestSplitNode("B1", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("S1")), layoutTestLeaf("s2")),
			slots:     []layout.Slot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "p3"), maskedSlot("S1", "N1")},
			positions: map[string]int{"p1": 0, "N1": 1, "p2": 2, "p3": 3}, upserted: []string{"N1", "p2", "p3"},
		},
		{
			name: "split right", source: "p1", placement: "splitRight", slotID: "S1",
			root: layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5,
				layoutTestSplitNode("B1", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("S1")), layoutTestLeaf("s2")),
			slots:     []layout.Slot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "p3"), maskedSlot("S1", "N1")},
			positions: map[string]int{"p1": 0, "N1": 1, "p2": 2, "p3": 3}, upserted: []string{"N1", "p2", "p3"},
		},
		{
			name: "split below", source: "p3", placement: "splitBelow", slotID: "S1",
			root: layoutTestSplitNode("b0", layout.AxisHorizontal, 0.5, layoutTestLeaf("s1"),
				layoutTestSplitNode("B1", layout.AxisVertical, 0.5, layoutTestLeaf("s2"), layoutTestLeaf("S1"))),
			slots:     []layout.Slot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "p3"), maskedSlot("S1", "N1")},
			positions: map[string]int{"p1": 0, "p2": 1, "p3": 2, "N1": 3}, upserted: []string{"N1"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := paneCreateHost(t, false)
			setTerminalPolicy(t, h, tc.policy)
			before := sessionRead(t, h)
			pinSessionIDs(t, h, "N1", "S1", "B1")
			reply, code := runCommand(h, "c1", "pane.create", createArguments("t1", tc.source, tc.placement, "terminal", ""))
			if code != "" {
				t.Fatal(code)
			}
			if want := (map[string]string{"paneID": "N1", "slotID": tc.slotID, "outcome": "created"}); !reflect.DeepEqual(reply.Created, want) {
				t.Fatal(reply.Created)
			}

			batches, err := h.sessionBatchesAfter(1)
			if err != nil || len(batches) != 1 || reply.Sequence != batches[0].Sequence || batches[0].Sequence != 2 {
				t.Fatal(batches, err, reply)
			}
			batch, after := batches[0], sessionRead(t, h)
			var upserted []string
			for _, pane := range batch.Upserts.PaneTabs {
				upserted = append(upserted, pane.ID)
				if !reflect.DeepEqual(pane, paneRowByID(t, h, pane.ID)) {
					t.Fatal("batch row differs from the stored row", pane.ID)
				}
			}
			slices.Sort(upserted)
			if !slices.Equal(upserted, tc.upserted) || len(batch.Deletes) != 0 || len(batch.Upserts.LayoutSnapshots) != 1 ||
				batch.Upserts.LayoutSnapshots[0].WorkspaceTabID != "t1" ||
				len(batch.Upserts.Windows)+len(batch.Upserts.Workspaces)+len(batch.Upserts.WorkspaceTabs) != 0 {
				t.Fatal(batch)
			}
			// The batch names exactly the rows that changed.
			changed, deleted := diffSessionSnapshots(before.Snapshot, after.Snapshot)
			if len(deleted) != 0 || len(changed.PaneTabs) != len(batch.Upserts.PaneTabs) || len(changed.LayoutSnapshots) != 1 || len(changed.WorkspaceTabs) != 0 {
				t.Fatal(changed, deleted)
			}

			if got := paneRowByID(t, h, "N1"); got.Payload != terminalPayload("N1", "t1", "Terminal 4", "/work/"+tc.source) || got.Kind != "terminal" || got.WorkspaceTabID != "t1" {
				t.Fatal(got.Payload)
			}
			if got := tabPositions(t, h, "t1"); !reflect.DeepEqual(got, tc.positions) {
				t.Fatal(got)
			}
			if got, want := storedLayout(t, h, "t1"), (layout.State{Root: tc.root, SlotRecords: tc.slots, Version: 1}); !reflect.DeepEqual(got, want) {
				t.Fatalf("layout\n got %+v\nwant %+v", got, want)
			}
			if !reflect.DeepEqual(tabPositions(t, h, "t2"), map[string]int{"ssh1": 0, "t2term": 1}) {
				t.Fatal("another tab changed")
			}
		})
	}
}

func TestSessionPaneCreateCWDOrder(t *testing.T) {
	home := t.TempDir()
	for _, tc := range []struct {
		name, tab, source string
		reported          map[string]string
		want              string
	}{
		{"reported cwd of the first terminal for an SSH source", "t2", "ssh1", map[string]string{"t2term": "/live/t2"}, "/live/t2"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("HOME", home)
			h := paneCreateHost(t, true)
			for id, cwd := range tc.reported {
				setReportedCWD(h, id, cwd)
			}
			pinSessionIDs(t, h, "N1")
			reply, code := runCommand(h, "c1", "pane.create", createArguments(tc.tab, tc.source, "sameSlot", "terminal", ""))
			if code != "" {
				t.Fatal(code)
			}
			var payload struct{ TerminalContext struct{ RequestedCWD string } }
			if err := json.Unmarshal([]byte(paneRowByID(t, h, reply.Created["paneID"]).Payload), &payload); err != nil || payload.TerminalContext.RequestedCWD != tc.want {
				t.Fatal(payload, err)
			}
		})
	}

	t.Run("no home directory", func(t *testing.T) {
		t.Setenv("HOME", "")
		h := paneCreateHost(t, true)
		counter := h.sessionCounter
		if _, code := runCommand(h, "c1", "pane.create", createArguments("t3", "ssh2", "sameSlot", "terminal", "")); code != "cwd_unavailable" || h.sessionCounter != counter {
			t.Fatal(code)
		}
	})
}

func TestSessionPaneCreatePreviewPayloads(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, tab, source, location, stored, title string
	}{
		{"local with root", "t1", "p1", `{"path":"/work/src/a.go","rootPath":"/work"}`, `{"path":"/work/src/a.go","rootPath":"/work"}`, "Preview 4"},
		{"local without root", "t1", "p1", `{"path":"/work/src/a.go"}`, `{"path":"/work/src/a.go"}`, "Preview 4"},
		{"remote", "t2", "ssh1", `{"path":"/srv/a/b.txt","rootPath":"/srv/a","sshPaneID":"ssh1","sourceName":"Owner <1>"}`,
			`{"remote":{"launchIdentity":` + paneCreateLaunchIdentity + `,"path":"/srv/a/b.txt","rootPath":"/srv/a","sourceName":"Owner <1>","sourcePaneContentID":"ssh1"}}`, "Preview 3"},
		{"remote without source name", "t2", "t2term", `{"path":"/","rootPath":"/","sshPaneID":"ssh1"}`,
			`{"remote":{"launchIdentity":` + paneCreateLaunchIdentity + `,"path":"/","rootPath":"/","sourcePaneContentID":"ssh1"}}`, "Preview 3"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := paneCreateHost(t, false)
			pinSessionIDs(t, h, "N1")
			reply, code := runCommand(h, "c1", "pane.create", createArguments(tc.tab, tc.source, "sameSlot", "filePreview", tc.location))
			if code != "" || reply.Created["outcome"] != "created" {
				t.Fatal(code, reply)
			}
			got := paneRowByID(t, h, "N1")
			if want := previewPayload("N1", tc.tab, tc.title, tc.stored); got.Kind != "filePreview" || got.Payload != want {
				t.Fatalf("%s\n%s", got.Payload, want)
			}
		})
	}
}

func TestSessionPaneCreateReusesPreview(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	local := createArguments("t1", "p1", "splitRight", "filePreview", `{"path":"/work/a.txt","rootPath":"/work"}`)
	remote := createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/srv/a/b.txt","rootPath":"/srv/a","sshPaneID":"ssh1"}`)
	created := map[string]sessionCommandReply{}
	for _, tc := range []struct{ id, arguments string }{{"local", local}, {"remote", remote}} {
		reply, code := runCommand(h, tc.id, "pane.create", tc.arguments)
		if code != "" || reply.Created["outcome"] != "created" {
			t.Fatal(code, reply)
		}
		created[tc.id] = reply
	}
	counter, batches, rows := h.sessionCounter, batchCount(t, h), sessionRead(t, h)

	for _, tc := range []struct {
		name, id, arguments, want string
	}{
		{"same local path under another root", "again-local",
			createArguments("t1", "p2", "splitBelow", "filePreview", `{"path":"/work/a.txt","rootPath":"/"}`), "local"},
		{"same local path without a root", "again-no-root", createArguments("t1", "p3", "sameSlot", "filePreview", `{"path":"/work/a.txt"}`), "local"},
		{"same remote path under another root", "again-remote",
			createArguments("t2", "t2term", "splitRight", "filePreview", `{"path":"/srv/a/b.txt","rootPath":"/srv","sshPaneID":"ssh1","sourceName":"Other"}`), "remote"},
	} {
		reply, code := runCommand(h, tc.id, "pane.create", tc.arguments)
		first := created[tc.want]
		if code != "" || reply.Created["outcome"] != "reused" || reply.Created["paneID"] != first.Created["paneID"] ||
			reply.Created["slotID"] != first.Created["slotID"] || reply.Sequence != counter {
			t.Fatal(tc.name, reply, code)
		}
		// Its receipt replays the reuse.
		if again, code := runCommand(h, tc.id, "pane.create", tc.arguments); code != "" || !reflect.DeepEqual(again, reply) {
			t.Fatal(tc.name, again, code)
		}
	}
	// A repeated command id returns its receipt, which still says "created".
	if reply, code := runCommand(h, "local", "pane.create", local); code != "" || !reflect.DeepEqual(reply, created["local"]) {
		t.Fatal(reply, code)
	}
	if h.sessionCounter != counter || batchCount(t, h) != batches || !reflect.DeepEqual(sessionRead(t, h).Snapshot, rows.Snapshot) {
		t.Fatal("a reused preview wrote")
	}

	// A different file, or the same path from another source, is a new pane.
	for i, arguments := range []string{
		createArguments("t1", "p1", "sameSlot", "filePreview", `{"path":"/work/b.txt"}`),
		createArguments("t3", "ssh2", "sameSlot", "filePreview", `{"path":"/srv/a/b.txt","rootPath":"/srv/a","sshPaneID":"ssh2"}`),
		createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/work/a.txt"}`),
	} {
		if reply, code := runCommand(h, fmt.Sprint("new", i), "pane.create", arguments); code != "" || reply.Created["outcome"] != "created" {
			t.Fatal(arguments, reply, code)
		}
	}

	// The SSH pane now launches another host: its earlier preview of the path is not that file.
	sessionSQL(t, h, `UPDATE session_pane_tabs SET payload = replace(payload, 'owner.example', 'other.example') WHERE id = 'ssh1'`)
	if reply, code := runCommand(h, "relaunched", "pane.create", remote); code != "" || reply.Created["outcome"] != "created" {
		t.Fatal(reply, code)
	}
}

func TestSessionPaneCreateRefusals(t *testing.T) {
	t.Parallel()
	const local = `{"path":"/work/a.txt"}`
	for _, tc := range []struct{ name, arguments, code string }{
		{"unknown field", `{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":"terminal","id":"x"}`, "invalid_request"},
		{"missing tab", createArguments("", "p1", "sameSlot", "terminal", ""), "invalid_request"},
		{"unknown placement", createArguments("t1", "p1", "above", "terminal", ""), "invalid_request"},
		{"location on a terminal", createArguments("t1", "p1", "sameSlot", "terminal", local), "invalid_request"},
		{"preview without location", createArguments("t1", "p1", "sameSlot", "filePreview", ""), "invalid_request"},
		{"remote without root", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/a","sshPaneID":"ssh1"}`), "invalid_request"},
		{"ssh terminal", createArguments("t1", "p1", "sameSlot", "sshTerminal", ""), "unsupported_kind"},
		{"unknown kind", createArguments("t1", "p1", "sameSlot", "spreadsheet", ""), "unsupported_kind"},
		{"missing tab row", createArguments("nope", "p1", "sameSlot", "terminal", ""), "tab_not_found"},
		{"missing source pane", createArguments("t1", "nope", "sameSlot", "terminal", ""), "source_pane_not_found"},
		{"source pane of another tab", createArguments("t1", "ssh1", "sameSlot", "terminal", ""), "source_pane_not_in_tab"},
		{"relative path", createArguments("t1", "p1", "sameSlot", "filePreview", `{"path":"a.txt"}`), "invalid_location"},
		{"NUL in path", createArguments("t1", "p1", "sameSlot", "filePreview", `{"path":"/a\u0000b"}`), "invalid_location"},
		{"unclean path", createArguments("t1", "p1", "sameSlot", "filePreview", `{"path":"/a/../b"}`), "invalid_location"},
		{"root that is not a parent", createArguments("t1", "p1", "sameSlot", "filePreview", `{"path":"/a/b","rootPath":"/c"}`), "invalid_location"},
		{"root that is a name prefix", createArguments("t1", "p1", "sameSlot", "filePreview", `{"path":"/work/a.txt","rootPath":"/wor"}`), "invalid_location"},
		{"remote dot dot", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/a/../b","rootPath":"/a","sshPaneID":"ssh1"}`), "invalid_location"},
		{"remote control character", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/a/b\n","rootPath":"/a","sshPaneID":"ssh1"}`), "invalid_location"},
		{"remote path outside the root", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/b/c","rootPath":"/a","sshPaneID":"ssh1"}`), "invalid_location"},
		{"ssh pane that does not exist", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/a/b","rootPath":"/a","sshPaneID":"nope"}`), "invalid_location"},
		{"ssh pane that is a terminal", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/a/b","rootPath":"/a","sshPaneID":"t2term"}`), "invalid_location"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			h := paneCreateHost(t, false)
			assertCreateRefused(t, h, tc.arguments, tc.code)
		})
	}

	layoutCases := []struct{ name, sql, source string }{
		{"missing layout row", "DELETE FROM session_layout_snapshots WHERE workspace_tab_id = 't1'", "p1"},
		{"undecodable layout", "UPDATE session_layout_snapshots SET payload = '{' WHERE workspace_tab_id = 't1'", "p1"},
		{"layout that fails validation", `UPDATE session_layout_snapshots SET payload = replace(payload, '"ratio":0.5', '"ratio":2') WHERE workspace_tab_id = 't1'`, "p1"},
		{"leaf without a slot record", `UPDATE session_layout_snapshots SET payload = replace(payload, '"slotID":"s2"', '"slotID":"ghost"') WHERE workspace_tab_id = 't1'`, "p1"},
		{"layout naming a pane without a row", `UPDATE session_layout_snapshots SET payload = replace(payload, '"contentIDs":["p1"]', '"contentIDs":["p1","ghost"]') WHERE workspace_tab_id = 't1'`, "p1"},
		{"pane the layout does not hold", "INSERT INTO session_pane_tabs (id, workspace_tab_id, position, kind, payload, updated_at) VALUES ('orphan', 't1', 3, 'terminal', '{}', 't0')", "orphan"},
	}
	for _, tc := range layoutCases {
		t.Run(tc.name, func(t *testing.T) {
			h := paneCreateHost(t, false)
			sessionSQL(t, h, tc.sql)
			assertCreateRefused(t, h, createArguments("t1", tc.source, "sameSlot", "terminal", ""), "invalid_layout")
		})
	}
}

func assertCreateRefused(t *testing.T, h *hostServices, arguments, want string) {
	t.Helper()
	before, counter, batches := sessionRead(t, h), h.sessionCounter, batchCount(t, h)
	if _, code := runCommand(h, "c1", "pane.create", arguments); code != want {
		t.Fatalf("got %q, want %q", code, want)
	}
	if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) || h.sessionCounter != counter || batchCount(t, h) != batches {
		t.Fatal("a refusal wrote")
	}
	if _, ok := h.sessionReceipts.byID["c1"]; ok {
		t.Fatal("a refusal left a receipt")
	}
}

func TestSessionPaneCreateTitleNumberFollowsTheLargestDefaultTitle(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	for id, title := range map[string]string{"p2": "Terminal 7", "p3": "Preview 12", "p1": "zsh 99"} {
		sessionSQL(t, h, "UPDATE session_pane_tabs SET payload = replace(payload, '\"Terminal 1\"', ?) WHERE id = ?", fmt.Sprintf("%q", title), id)
	}
	pinSessionIDs(t, h, "N1", "N2")
	for _, id := range []string{"N1", "N2"} {
		if _, code := runCommand(h, id, "pane.create", createArguments("t1", "p1", "sameSlot", "terminal", "")); code != "" {
			t.Fatal(code)
		}
	}
	// The largest default title is "Preview 12"; "zsh 99" is not a default title.
	var first, second struct{ GeneratedTitle string }
	json.Unmarshal([]byte(paneRowByID(t, h, "N1").Payload), &first)
	json.Unmarshal([]byte(paneRowByID(t, h, "N2").Payload), &second)
	if first.GeneratedTitle != "Terminal 13" || second.GeneratedTitle != "Terminal 14" {
		t.Fatal(first, second)
	}
}

func TestSessionPaneCreateConcurrentCreates(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, true)
	const creates = 12
	replies := make([]sessionCommandReply, creates)
	codes := make([]string, creates)
	var wg sync.WaitGroup
	for i := range replies {
		wg.Add(1)
		go func() {
			defer wg.Done()
			placement := []string{"sameSlot", "splitRight", "splitBelow"}[i%3]
			replies[i], codes[i] = runCommand(h, fmt.Sprintf("c%d", i), "pane.create", createArguments("t1", "p1", placement, "terminal", ""))
		}()
	}
	wg.Wait()
	ids := map[string]bool{}
	for i, reply := range replies {
		if codes[i] != "" || reply.Created["outcome"] != "created" {
			t.Fatal(i, reply, codes[i])
		}
		ids[reply.Created["paneID"]] = true
	}
	if len(ids) != creates {
		t.Fatal("pane ids collided", ids)
	}
	positions := tabPositions(t, h, "t1")
	var got []int
	for _, position := range positions {
		got = append(got, position)
	}
	slices.Sort(got)
	if len(got) != 3+creates || got[0] != 0 || got[len(got)-1] != len(got)-1 || len(slices.Compact(got)) != len(got) {
		t.Fatal(got)
	}
	if batchCount(t, h) != 1+creates {
		t.Fatal(batchCount(t, h))
	}
}

// TestSessionPaneCreateExportFixtures writes the created rows for the Swift
// decoder test in IbudoTests/SessionPaneCreateFixtureTests.swift. Run with
// IBUDO_PANE_FIXTURE_DIR=$PWD/testdata/panes.
func TestSessionPaneCreateExportFixtures(t *testing.T) {
	t.Parallel()
	dir := os.Getenv("IBUDO_PANE_FIXTURE_DIR")
	if dir == "" {
		t.Skip("set IBUDO_PANE_FIXTURE_DIR to export the created pane rows")
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	h := paneCreateHost(t, false)
	for _, tc := range []struct{ name, id, arguments string }{
		{"terminal-split", "7B5C1E2A-0000-4000-8000-000000000001", createArguments("t1", "p1", "splitRight", "terminal", "")},
		{"preview-local", "7B5C1E2A-0000-4000-8000-000000000002", createArguments("t1", "p3", "sameSlot", "filePreview", `{"path":"/work/src/main.go","rootPath":"/work"}`)},
		{"preview-remote", "7B5C1E2A-0000-4000-8000-000000000003", createArguments("t2", "ssh1", "sameSlot", "filePreview", `{"path":"/srv/app/main.go","rootPath":"/srv/app","sshPaneID":"ssh1","sourceName":"Owner"}`)},
		{"browser", "7B5C1E2A-0000-4000-8000-000000000005", browserCreateArguments("t1", `{"url":"https://example.com/a?x=1","profileID":"default"}`)},
	} {
		pinSessionIDs(t, h, tc.id, "7B5C1E2A-0000-4000-8000-0000000000A1", "7B5C1E2A-0000-4000-8000-0000000000B1")
		if _, code := runCommand(h, tc.name, "pane.create", tc.arguments); code != "" {
			t.Fatal(tc.name, code)
		}
		row := paneRowByID(t, h, tc.id)
		row.UpdatedAt = "2027-01-15T09:00:00.000Z"
		data, err := json.MarshalIndent(row, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, tc.name+".json"), append(data, '\n'), 0o644); err != nil {
			t.Fatal(err)
		}
	}

	// The SSH row carries ids minted at random; pin them so the file is stable.
	sshHost, profile := sshConnectHost(t)
	pinSessionIDs(t, sshHost, "7B5C1E2A-0000-4000-8000-000000000004")
	if _, code := runCommand(sshHost, "ssh-profile", "ssh.connect_profile", sshConnectArguments(profile.ID, profile.Revision)); code != "" {
		t.Fatal(code)
	}
	row := paneRowByID(t, sshHost, "7B5C1E2A-0000-4000-8000-000000000004")
	resource := sshPaneResource(row.Payload)
	row.UpdatedAt = "2027-01-15T09:00:00.000Z"
	row.Payload = strings.NewReplacer(
		profile.ID, "9AE01BE0-9527-4A9C-A1B1-EA9895319DE3",
		resource.ConnectionID, "C0000000-0000-4000-8000-000000000002",
		resource.Generation, "A0000000-0000-4000-8000-000000000002",
	).Replace(row.Payload)
	data, err := json.MarshalIndent(row, "", "  ")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "ssh-profile.json"), append(data, '\n'), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestSessionPaneCreateInAFolder(t *testing.T) {
	t.Parallel()
	folder := t.TempDir()
	file := filepath.Join(folder, "file")
	if err := os.WriteFile(file, nil, 0600); err != nil {
		t.Fatal(err)
	}
	arguments := func(kind, cwd string) string {
		return fmt.Sprintf(`{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":%q,"cwd":%q}`, kind, cwd)
	}

	h := paneCreateHost(t, false)
	pinSessionIDs(t, h, "N1")
	if _, code := runCommand(h, "c1", "pane.create", arguments("terminal", folder)); code != "" {
		t.Fatal(code)
	}
	var payload struct{ TerminalContext struct{ RequestedCWD string } }
	if err := json.Unmarshal([]byte(paneRowByID(t, h, "N1").Payload), &payload); err != nil || payload.TerminalContext.RequestedCWD != folder {
		t.Fatal(payload, err)
	}

	for _, tc := range []struct{ name, arguments, code string }{
		{"missing folder", arguments("terminal", filepath.Join(folder, "gone")), "folder_missing"},
		{"a file", arguments("terminal", file), "folder_missing"},
		{"relative path", arguments("terminal", "work"), "invalid_location"},
		{"another kind", arguments("browser", folder), "invalid_request"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			assertCreateRefused(t, paneCreateHost(t, false), tc.arguments, tc.code)
		})
	}
}

// pane.create and tab.create take a program from the owner's policy, never a command line.
func TestSessionCreateRunsAProgram(t *testing.T) {
	t.Parallel()
	home := t.TempDir()
	if err := os.Mkdir(filepath.Join(home, "site"), 0700); err != nil {
		t.Fatal(err)
	}
	var programs []string
	for id, folder := range map[string]string{"here": "", "home": "~", "site": "~/site/", "full": filepath.Join(home, "site"),
		"gone": "~/gone", "relative": "site", "other": "~someone"} {
		programs = append(programs, fmt.Sprintf(`{"id":%q,"name":"N","command":"run","folder":%q,"openIn":"pane"}`, id, folder))
	}
	policy := `{"version":1,"programs":[` + strings.Join(programs, ",") + `]}`
	host := func(t *testing.T) *hostServices {
		h := paneCreateHost(t, true)
		h.homeForTesting = home
		setTerminalPolicy(t, h, policy)
		return h
	}
	create := map[string]func(program string) string{
		"pane.create": func(program string) string {
			return fmt.Sprintf(`{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":"terminal","program":%q}`, program)
		},
		"tab.create": func(program string) string { return fmt.Sprintf(`{"sourcePaneID":"p1","program":%q}`, program) },
	}
	for operation, arguments := range create {
		t.Run(operation, func(t *testing.T) {
			t.Parallel()
			for program, cwd := range map[string]string{"here": "/work/p1", "home": home,
				"site": filepath.Join(home, "site"), "full": filepath.Join(home, "site")} {
				h := host(t)
				reply, code := runCommand(h, "c1", operation, arguments(program))
				if code != "" {
					t.Fatal(program, code)
				}
				id := reply.Created["paneID"]
				if got := requestedCWD(t, h, id); got != cwd {
					t.Errorf("%s starts in %q, want %q", program, got, cwd)
				}
				if h.owner.pendingPrograms[id].Command != "run" {
					t.Errorf("%s is not waiting for its terminal", program)
				}
				// Closing the pane before its terminal starts forgets the program.
				if _, code := runCommand(h, "c2", "pane.close", fmt.Sprintf(`{"paneID":%q}`, id)); code != "" || len(h.owner.pendingPrograms) != 0 {
					t.Errorf("%s: close %q, pending %v", program, code, h.owner.pendingPrograms)
				}
			}
			for program, want := range map[string]string{"unknown": "program_not_found", "gone": "program_folder_missing",
				"relative": "program_folder_missing", "other": "program_folder_missing"} {
				h := host(t)
				before := sessionRead(t, h).Snapshot
				if _, code := runCommand(h, "c1", operation, arguments(program)); code != want {
					t.Errorf("%s: %q, want %q", program, code, want)
				}
				if !reflect.DeepEqual(sessionRead(t, h).Snapshot, before) || len(h.owner.pendingPrograms) != 0 {
					t.Errorf("%s: a refusal wrote", program)
				}
			}
		})
	}
	for name, arguments := range map[string]string{
		"with a folder":  `{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":"terminal","program":"here","cwd":"/work"}`,
		"not a terminal": `{"workspaceTabID":"t1","sourcePaneID":"p1","placement":"sameSlot","kind":"browser","program":"here"}`,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			assertCreateRefused(t, host(t), arguments, "invalid_request")
		})
	}
}

// A command that leaves the reader can be overtaken by the ones sent after it.
func TestOnlySlowChecksLeaveTheReader(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		operation, arguments string
		want                 bool
	}{
		{"pane.create", `{"kind":"terminal"}`, false},
		{"pane.create", `{"kind":"terminal","cwd":"/work"}`, true},
		{"pane.create", `{"kind":"terminal","program":"p"}`, true},
		{"tab.create", `{"sourcePaneID":"p1"}`, false},
		{"tab.create", `{"sourcePaneID":"p1","program":"p"}`, true},
		{"link.open", `{"text":"a.txt"}`, true},
		{"pane.close", `{}`, false},
	} {
		if got := runsOffReader(commandPayload("c", tc.operation, tc.arguments)); got != tc.want {
			t.Errorf("%s %s: %v", tc.operation, tc.arguments, got)
		}
	}
}
