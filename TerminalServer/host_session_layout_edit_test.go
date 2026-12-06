package main

import (
	"fmt"
	"reflect"
	"slices"
	"testing"
)

// The fixture is paneCreateSnapshot's t1: b0 (horizontal, 0.5) of [s1: p1] and
// [s2: p2 p3], with positions p1:0 p2:1 p3:2.

type layoutEditCase struct {
	name, operation, arguments string
	ids                        []string // pinned ids, minted slot first
	root                       layoutNode
	slots                      []layoutSlot
	positions                  map[string]int
	upserted                   []string // pane rows in the batch
}

func layoutEditHost(t *testing.T) *hostServices {
	t.Helper()
	h := paneCreateHost(t, false)
	if h.sessionCounter != 1 {
		t.Fatal("counter", h.sessionCounter)
	}
	return h
}

func checkLayoutEdit(t *testing.T, tc layoutEditCase) {
	t.Helper()
	h := layoutEditHost(t)
	before := sessionRead(t, h)
	pinSessionIDs(t, tc.ids...)
	reply, code := runCommand(h, "c1", tc.operation, tc.arguments)
	if code != "" {
		t.Fatal(code)
	}
	batch := lastBatch(t, h, 1)
	if reply.Sequence != batch.Sequence || batch.Sequence != 2 || reply.Created != nil {
		t.Fatalf("reply %+v, batch %d", reply, batch.Sequence)
	}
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
	changed, deleted := diffSessionSnapshots(before.Snapshot, sessionRead(t, h).Snapshot)
	if len(deleted) != 0 || len(changed.PaneTabs) != len(tc.upserted) || len(changed.LayoutSnapshots) != 1 || len(changed.WorkspaceTabs) != 0 {
		t.Fatal(changed, deleted)
	}
	if got := tabPositions(t, h, "t1"); !reflect.DeepEqual(got, tc.positions) {
		t.Fatal(got)
	}
	if got, want := storedLayout(t, h, "t1"), (layoutState{Root: tc.root, SlotRecords: tc.slots, Version: 1}); !reflect.DeepEqual(got, want) {
		t.Fatalf("layout\n got %+v\nwant %+v", got, want)
	}
	if !reflect.DeepEqual(tabPositions(t, h, "t2"), map[string]int{"ssh1": 0, "t2term": 1}) {
		t.Fatal("another tab changed")
	}
}

// checkLayoutNoop runs a command that changes nothing: no row, no batch, and a
// receipt that answers a retry.
func checkLayoutNoop(t *testing.T, operation, arguments string) {
	t.Helper()
	h := layoutEditHost(t)
	before, batches := sessionRead(t, h), batchCount(t, h)
	reply, code := runCommand(h, "c1", operation, arguments)
	if code != "" {
		t.Fatal(code)
	}
	if h.sessionCounter != 1 || reply.Sequence != 1 || batchCount(t, h) != batches || !reflect.DeepEqual(sessionRead(t, h).Snapshot, before.Snapshot) {
		t.Fatalf("a no-op wrote: reply %+v, counter %d", reply, h.sessionCounter)
	}
	if _, stored := h.sessionReceipts.byID["c1"]; !stored {
		t.Fatal("no receipt")
	}
}

func moveArguments(pane, slot string, index *int) string {
	if index == nil {
		return fmt.Sprintf(`{"paneID":%q,"targetSlotID":%q}`, pane, slot)
	}
	return fmt.Sprintf(`{"paneID":%q,"targetSlotID":%q,"targetIndex":%d}`, pane, slot, *index)
}

func reorderArguments(pane string, index int) string {
	return fmt.Sprintf(`{"paneID":%q,"targetIndex":%d}`, pane, index)
}

func splitArguments(pane, slot, edge string) string {
	return fmt.Sprintf(`{"paneID":%q,"targetSlotID":%q,"edge":%q}`, pane, slot, edge)
}

func ratioArguments(branch string, ratio float64) string {
	return fmt.Sprintf(`{"workspaceTabID":"t1","branchID":%q,"ratio":%v}`, branch, ratio)
}

func fixtureRoot(first, second layoutNode) layoutNode {
	return layoutTestSplitNode("b0", layoutAxisHorizontal, 0.5, first, second)
}

func TestSessionMoveToSlot(t *testing.T) {
	at := func(i int) *int { return &i }
	for _, tc := range []layoutEditCase{
		{
			name:      "into another slot at an index, emptying and collapsing the source",
			operation: "pane.move_to_slot", arguments: moveArguments("p1", "s2", at(1)),
			root: layoutTestLeaf("s2"), slots: []layoutSlot{maskedSlot("s2", "p2", "p1", "p3")},
			positions: map[string]int{"p2": 0, "p1": 1, "p3": 2}, upserted: []string{"p1", "p2"},
		},
		{
			name: "to the end of another slot", operation: "pane.move_to_slot", arguments: moveArguments("p3", "s1", nil),
			root:      fixtureRoot(layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layoutSlot{maskedSlot("s1", "p1", "p3"), maskedSlot("s2", "p2")},
			positions: map[string]int{"p1": 0, "p3": 1, "p2": 2}, upserted: []string{"p2", "p3"},
		},
		{
			name: "to the front of another slot", operation: "pane.move_to_slot", arguments: moveArguments("p3", "s1", at(0)),
			root:      fixtureRoot(layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layoutSlot{maskedSlot("s1", "p3", "p1"), maskedSlot("s2", "p2")},
			positions: map[string]int{"p3": 0, "p1": 1, "p2": 2}, upserted: []string{"p1", "p2", "p3"},
		},
		{
			name: "onto its own slot is a reorder", operation: "pane.move_to_slot", arguments: moveArguments("p3", "s2", at(0)),
			root:      fixtureRoot(layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p3", "p2")},
			positions: map[string]int{"p1": 0, "p3": 1, "p2": 2}, upserted: []string{"p2", "p3"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) { checkLayoutEdit(t, tc) })
	}
	t.Run("onto its own slot without a change", func(t *testing.T) {
		checkLayoutNoop(t, "pane.move_to_slot", moveArguments("p2", "s2", at(0)))
	})
}

func TestSessionReorderInSlot(t *testing.T) {
	for _, tc := range []layoutEditCase{
		{
			name: "to the end", operation: "pane.reorder_in_slot", arguments: reorderArguments("p2", 2),
			root:      fixtureRoot(layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p3", "p2")},
			positions: map[string]int{"p1": 0, "p3": 1, "p2": 2}, upserted: []string{"p2", "p3"},
		},
		{
			name: "an index past the end is clamped", operation: "pane.reorder_in_slot", arguments: reorderArguments("p2", 99),
			root:      fixtureRoot(layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p3", "p2")},
			positions: map[string]int{"p1": 0, "p3": 1, "p2": 2}, upserted: []string{"p2", "p3"},
		},
		{
			name: "to the front", operation: "pane.reorder_in_slot", arguments: reorderArguments("p3", 0),
			root:      fixtureRoot(layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p3", "p2")},
			positions: map[string]int{"p1": 0, "p3": 1, "p2": 2}, upserted: []string{"p2", "p3"},
		},
	} {
		t.Run(tc.name, func(t *testing.T) { checkLayoutEdit(t, tc) })
	}
	for _, tc := range []struct {
		name, pane string
		index      int
	}{
		{"onto its own index", "p2", 0},
		{"just after itself", "p2", 1},
		{"the only pane in its slot", "p1", 0},
	} {
		t.Run(tc.name, func(t *testing.T) { checkLayoutNoop(t, "pane.reorder_in_slot", reorderArguments(tc.pane, tc.index)) })
	}
}

func TestSessionSplitWithPane(t *testing.T) {
	split := func(axis string, first, second layoutNode) layoutNode {
		return layoutTestSplitNode("B1", axis, 0.5, first, second)
	}
	s1, s2, new1 := layoutTestLeaf("s1"), layoutTestLeaf("s2"), layoutTestLeaf("S1")
	for _, tc := range []layoutEditCase{
		{
			name:      "right of a slot, emptying and collapsing the source",
			operation: "pane.split_with_pane", arguments: splitArguments("p1", "s2", "right"), ids: []string{"S1", "B1"},
			root:      split(layoutAxisHorizontal, s2, new1),
			slots:     []layoutSlot{maskedSlot("s2", "p2", "p3"), maskedSlot("S1", "p1")},
			positions: map[string]int{"p2": 0, "p3": 1, "p1": 2}, upserted: []string{"p1", "p2", "p3"},
		},
		{
			name: "left of a slot", operation: "pane.split_with_pane", arguments: splitArguments("p3", "s1", "left"), ids: []string{"S1", "B1"},
			root:      fixtureRoot(split(layoutAxisHorizontal, new1, s1), s2),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2"), maskedSlot("S1", "p3")},
			positions: map[string]int{"p3": 0, "p1": 1, "p2": 2}, upserted: []string{"p1", "p2", "p3"},
		},
		{
			name: "above its own slot", operation: "pane.split_with_pane", arguments: splitArguments("p2", "s2", "up"), ids: []string{"S1", "B1"},
			root:      fixtureRoot(s1, split(layoutAxisVertical, new1, s2)),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p3"), maskedSlot("S1", "p2")},
			positions: map[string]int{"p1": 0, "p2": 1, "p3": 2},
		},
		{
			name: "below a slot", operation: "pane.split_with_pane", arguments: splitArguments("p2", "s1", "down"), ids: []string{"S1", "B1"},
			root:      fixtureRoot(split(layoutAxisVertical, s1, new1), s2),
			slots:     []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p3"), maskedSlot("S1", "p2")},
			positions: map[string]int{"p1": 0, "p2": 1, "p3": 2},
		},
	} {
		t.Run(tc.name, func(t *testing.T) { checkLayoutEdit(t, tc) })
	}
	t.Run("a lone pane beside its own slot", func(t *testing.T) {
		h := layoutEditHost(t)
		if _, code := runCommand(h, "c1", "pane.split_with_pane", splitArguments("p1", "s1", "right")); code != "invalid_layout" || h.sessionCounter != 1 {
			t.Fatalf("code %q, counter %d", code, h.sessionCounter)
		}
	})
}

func TestSessionSetRatio(t *testing.T) {
	ratioRoot := func(ratio float64) layoutNode {
		return layoutTestSplitNode("b0", layoutAxisHorizontal, ratio, layoutTestLeaf("s1"), layoutTestLeaf("s2"))
	}
	slots := []layoutSlot{maskedSlot("s1", "p1"), maskedSlot("s2", "p2", "p3")}
	positions := map[string]int{"p1": 0, "p2": 1, "p3": 2}
	for _, tc := range []layoutEditCase{
		{name: "set", operation: "layout.set_ratio", arguments: ratioArguments("b0", 0.3), root: ratioRoot(0.3), slots: slots, positions: positions},
		{name: "high", operation: "layout.set_ratio", arguments: ratioArguments("b0", 0.95), root: ratioRoot(0.95), slots: slots, positions: positions},
		{name: "low", operation: "layout.set_ratio", arguments: ratioArguments("b0", 0.05), root: ratioRoot(0.05), slots: slots, positions: positions},
	} {
		t.Run(tc.name, func(t *testing.T) { checkLayoutEdit(t, tc) })
	}
	t.Run("the same ratio", func(t *testing.T) { checkLayoutNoop(t, "layout.set_ratio", ratioArguments("b0", 0.5)) })
	t.Run("a branch the collapse removed", func(t *testing.T) {
		h := layoutEditHost(t)
		if _, code := runCommand(h, "c1", "pane.move_to_slot", moveArguments("p1", "s2", nil)); code != "" {
			t.Fatal(code)
		}
		if _, code := runCommand(h, "c2", "layout.set_ratio", ratioArguments("b0", 0.3)); code != "branch_not_found" || h.sessionCounter != 2 {
			t.Fatalf("code %q, counter %d", code, h.sessionCounter)
		}
	})
	t.Run("a tab with no pane rows", func(t *testing.T) {
		h := layoutEditHost(t)
		sessionSQL(t, h, "DELETE FROM session_pane_tabs WHERE workspace_tab_id = ?", "t1")
		if _, code := runCommand(h, "c1", "layout.set_ratio", ratioArguments("b0", 0.3)); code != "invalid_layout" || h.sessionCounter != 1 {
			t.Fatalf("code %q, counter %d", code, h.sessionCounter)
		}
	})
}

func TestSessionLayoutEditRefusals(t *testing.T) {
	h := layoutEditHost(t)
	// Give t2 a slot id t1 does not have.
	snapshot := sessionRead(t, h).Snapshot
	snapshot.LayoutSnapshots[1] = pcLayoutRow("t2", layoutTestLeaf("x1"), layoutTestSlot("x1", "ssh1", "t2term"))
	if _, _, code := sessionReplace(t, h, sessionRead(t, h).SessionRevision, snapshot); code != "" {
		t.Fatal(code)
	}
	counter, rows := h.sessionCounter, sessionRead(t, h).Snapshot
	for _, tc := range []struct{ name, operation, arguments, code string }{
		{"move: unknown pane", "pane.move_to_slot", moveArguments("nope", "s1", nil), "pane_not_found"},
		{"move: unknown slot", "pane.move_to_slot", moveArguments("p1", "nope", nil), "slot_not_found"},
		{"move: a slot of another tab", "pane.move_to_slot", moveArguments("p1", "x1", nil), "slot_not_found"},
		{"move: no slot", "pane.move_to_slot", `{"paneID":"p1"}`, "invalid_request"},
		{"move: not an object", "pane.move_to_slot", `[]`, "invalid_request"},
		{"reorder: unknown pane", "pane.reorder_in_slot", reorderArguments("nope", 0), "pane_not_found"},
		{"reorder: no index", "pane.reorder_in_slot", `{"paneID":"p2"}`, "invalid_request"},
		{"split: unknown pane", "pane.split_with_pane", splitArguments("nope", "s1", "left"), "pane_not_found"},
		{"split: unknown slot", "pane.split_with_pane", splitArguments("p1", "nope", "left"), "slot_not_found"},
		{"split: a slot of another tab", "pane.split_with_pane", splitArguments("p1", "x1", "left"), "slot_not_found"},
		{"split: bad edge", "pane.split_with_pane", splitArguments("p1", "s2", "diagonal"), "invalid_request"},
		{"ratio: unknown tab", "layout.set_ratio", `{"workspaceTabID":"nope","branchID":"b0","ratio":0.3}`, "tab_not_found"},
		{"ratio: unknown branch", "layout.set_ratio", ratioArguments("nope", 0.3), "branch_not_found"},
		{"ratio: a branch of another tab", "layout.set_ratio", `{"workspaceTabID":"t2","branchID":"b0","ratio":0.3}`, "branch_not_found"},
		{"ratio: no ratio", "layout.set_ratio", `{"workspaceTabID":"t1","branchID":"b0"}`, "invalid_request"},
		{"ratio: zero", "layout.set_ratio", ratioArguments("b0", 0), "invalid_layout"},
		{"ratio: one", "layout.set_ratio", ratioArguments("b0", 1), "invalid_layout"},
		{"ratio: negative", "layout.set_ratio", ratioArguments("b0", -0.2), "invalid_layout"},
		{"ratio: above one", "layout.set_ratio", ratioArguments("b0", 1.2), "invalid_layout"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if _, code := runCommand(h, "c-"+tc.name, tc.operation, tc.arguments); code != tc.code {
				t.Fatalf("code = %q", code)
			}
			if h.sessionCounter != counter || !reflect.DeepEqual(sessionRead(t, h).Snapshot, rows) {
				t.Fatal("a refusal wrote")
			}
		})
	}
}
