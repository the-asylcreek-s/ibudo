package server

import (
	"encoding/json"
	"fmt"
	"reflect"
	"slices"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/layout"
)

func moveToTabArguments(pane, target, placement string) string {
	return fmt.Sprintf(`{"paneID":%q,"targetPaneID":%q,"placement":%q}`, pane, target, placement)
}

// moveToTab runs a move that succeeds and checks that its one batch names
// exactly the rows it changed.
func moveToTab(t *testing.T, h *hostServices, pane, target, placement string) sessionBatch {
	t.Helper()
	before, counter := sessionRead(t, h).Snapshot, h.sessionCounter
	reply, code := runCommand(h, "c1", "pane.move_to_tab", moveToTabArguments(pane, target, placement))
	if code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h, counter)
	if reply.Sequence != batch.Sequence || reply.Created != nil {
		t.Fatalf("reply %+v, batch %d", reply, batch.Sequence)
	}
	after := sessionRead(t, h).Snapshot
	changed, deleted := diffSessionSnapshots(before, after)
	if replayed := before.withEffect(batch.Upserts, batch.Deletes); !reflect.DeepEqual(replayed, after) ||
		len(batch.Upserts.PaneTabs) != len(changed.PaneTabs) || len(batch.Upserts.WorkspaceTabs) != len(changed.WorkspaceTabs) ||
		len(batch.Upserts.LayoutSnapshots) != len(changed.LayoutSnapshots) || len(batch.Deletes) != len(deleted) {
		t.Fatalf("batch = %+v\nchanged %+v, deleted %+v", batch, changed, deleted)
	}
	requireWorkspacesHaveTabs(t, h)
	return batch
}

// p1 is alone in t1, so the move empties its tab.
func TestSessionMoveToTabKeepsTheTerminal(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "", exitSnapshot())
	startIdleShell(t, s, "p1")
	s.mu.Lock()
	term := s.terminals["p1"]
	s.addPendingProgramLocked("p1", hostapi.Program{Command: "run"})
	s.mu.Unlock()
	old := paneRowByID(t, s.host, "p1")

	batch := moveToTab(t, s.host, "p1", "a", "sameSlot")

	if want := []sessionRowKey{{sessionTableLayouts, "t1"}, {sessionTableWorkspaceTabs, "t1"}}; !slices.Equal(batch.Deletes, want) {
		t.Fatalf("deletes = %v", batch.Deletes)
	}
	snapshot := sessionRead(t, s.host).Snapshot
	if got, want := exitTabPositions(snapshot, "ws"), map[string]int{"t2": 0, "t3": 1}; !reflect.DeepEqual(got, want) {
		t.Fatalf("tabs = %v", got)
	}
	row := paneRowByID(t, s.host, "p1")
	if want := strings.Replace(old.Payload, `"workspaceTabID":"t1"`, `"workspaceTabID":"t2"`, 1); row.WorkspaceTabID != "t2" || *row.Position != 2 || row.Payload != want {
		t.Fatalf("row = %+v", row)
	}
	if got, want := storedLayout(t, s.host, "t2"), (layout.State{Root: layoutTestLeaf("s1"), SlotRecords: []layout.Slot{maskedSlot("s1", "a", "pv", "p1")}, Version: 1}); !reflect.DeepEqual(got, want) {
		t.Fatalf("layout = %+v", got)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	term.mu.Lock()
	defer term.mu.Unlock()
	if s.terminals["p1"] != term || term.exited || s.pendingPrograms["p1"].Command != "run" {
		t.Fatal("the move touched the pane's terminal")
	}
}

// The floating pane's comments go with it when it is docked in another tab.
func TestSessionMoveToTabKeepsTheEmptiedTabsComments(t *testing.T) {
	t.Parallel()
	s := exitServer(t, "", exitSnapshot())
	var comment composerComment
	if err := json.Unmarshal([]byte(composerOwnerFixture), &comment); err != nil {
		t.Fatal(err)
	}
	for id, tab := range map[string]string{"theirs": "t2", "moved": "t1"} {
		comment.ID = id
		if changed, code := s.host.appendComposerComment(tab, comment); !changed || code != "" {
			t.Fatal(id, changed, code)
		}
	}

	moveToTab(t, s.host, "p1", "a", "sameSlot")

	var ids []string
	for _, entry := range s.host.composerTabs["t2"].entries {
		ids = append(ids, entry.id)
	}
	if !slices.Equal(ids, []string{"theirs", "moved"}) || s.host.composerTabs["t1"] != nil {
		t.Fatal(ids, s.host.composerTabs["t1"])
	}
}

func TestSessionMoveToTabSplits(t *testing.T) {
	t.Parallel()
	for placement, axis := range map[string]string{"splitRight": layout.AxisHorizontal, "splitBelow": layout.AxisVertical} {
		t.Run(placement, func(t *testing.T) {
			t.Parallel()
			s := exitServer(t, "", exitSnapshot())
			pinSessionIDs(t, s.host, "S1", "B1")
			moveToTab(t, s.host, "c", "a", placement)
			want := layout.State{
				Root:        layoutTestSplitNode("B1", axis, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("S1")),
				SlotRecords: []layout.Slot{maskedSlot("s1", "a", "pv"), maskedSlot("S1", "c")}, Version: 1,
			}
			if got := storedLayout(t, s.host, "t2"); !reflect.DeepEqual(got, want) {
				t.Fatalf("layout\n got %+v\nwant %+v", got, want)
			}
			if got := tabPositions(t, s.host, "t2"); !reflect.DeepEqual(got, map[string]int{"a": 0, "pv": 1, "c": 2}) {
				t.Fatal(got)
			}
		})
	}
}

// t2 holds a then pv. pv keeps position 1 in t3, so its row changes only in its tab.
func TestSessionMoveToTabLeavesTheOtherPanes(t *testing.T) {
	t.Parallel()
	for moved, stays := range map[string]string{"a": "pv", "pv": "a"} {
		t.Run(moved, func(t *testing.T) {
			t.Parallel()
			s := exitServer(t, "", exitSnapshot())
			moveToTab(t, s.host, moved, "c", "sameSlot")
			if got := tabPositions(t, s.host, "t2"); !reflect.DeepEqual(got, map[string]int{stays: 0}) {
				t.Fatal(got)
			}
			if got := tabPositions(t, s.host, "t3"); !reflect.DeepEqual(got, map[string]int{"c": 0, moved: 1}) {
				t.Fatal(got)
			}
		})
	}
}

func TestSessionMoveToTabFollowsNewPanePosition(t *testing.T) {
	t.Parallel()
	h := paneCreateHost(t, false)
	setTerminalPolicy(t, h, afterCurrentPolicy)
	moveToTab(t, h, "ssh2", "p2", "sameSlot")
	state := storedLayout(t, h, "t1")
	if got := state.Slot("s2").ContentIDs; !slices.Equal(got, []string{"p2", "ssh2", "p3"}) {
		t.Fatal(got)
	}
}

func TestSessionMoveToTabRefusals(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct{ name, setup, arguments, code string }{
		{"no pane id", "", `{"targetPaneID":"c","placement":"sameSlot"}`, "invalid_request"},
		{"no target id", "", `{"paneID":"a","placement":"sameSlot"}`, "invalid_request"},
		{"unknown placement", "", moveToTabArguments("a", "c", "splitLeft"), "invalid_request"},
		{"same tab", "", moveToTabArguments("a", "pv", "splitRight"), "invalid_request"},
		{"another workspace", "", moveToTabArguments("a", "only", "sameSlot"), "invalid_request"},
		{"unknown pane", "", moveToTabArguments("nope", "c", "sameSlot"), "pane_not_found"},
		{"unknown target", "", moveToTabArguments("a", "nope", "sameSlot"), "pane_not_found"},
		{"a diff pane", "UPDATE session_pane_tabs SET kind = 'diff' WHERE id = 'pv'", moveToTabArguments("pv", "c", "sameSlot"), "invalid_request"},
		// Refused after the pane's row was written, so this one needs the rollback.
		{"source tab without a layout", "DELETE FROM session_layout_snapshots WHERE workspace_tab_id = 't2'", moveToTabArguments("a", "c", "sameSlot"), "invalid_layout"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			s := exitServer(t, "", exitSnapshot())
			if tc.setup != "" {
				sessionSQL(t, s.host, tc.setup)
			}
			counter, rows := s.host.sessionCounter, sessionRead(t, s.host).Snapshot
			if _, code := runCommand(s.host, "c1", "pane.move_to_tab", tc.arguments); code != tc.code {
				t.Fatalf("code = %q", code)
			}
			if s.host.sessionCounter != counter || !reflect.DeepEqual(sessionRead(t, s.host).Snapshot, rows) {
				t.Fatal("a refusal wrote")
			}
		})
	}
}
