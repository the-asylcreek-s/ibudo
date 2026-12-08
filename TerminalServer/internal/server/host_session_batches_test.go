package server

import (
	"errors"
	"reflect"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func batchTestSnapshot() sessionSnapshot {
	position := func(i int) *int { return &i }
	stamp := sessionRow{Payload: "{}", UpdatedAt: "t0"}
	pane := func(id, tab string, index int) sessionPaneTab {
		return sessionPaneTab{ID: id, WorkspaceTabID: tab, Position: position(index), Kind: "terminal", sessionRow: stamp}
	}
	return sessionSnapshot{
		Windows:    []sessionWindow{{ID: "w", SelectedWorkspaceID: "ws", sessionRow: stamp}},
		Workspaces: []sessionWorkspace{{ID: "ws", WindowID: "w", Position: position(0), sessionRow: stamp}},
		WorkspaceTabs: []sessionWorkspaceTab{
			{ID: "t1", WindowID: "w", WorkspaceID: "ws", Position: position(0), sessionRow: stamp},
			{ID: "t2", WindowID: "w", WorkspaceID: "ws", Position: position(1), sessionRow: stamp},
		},
		PaneTabs: []sessionPaneTab{pane("p1", "t1", 0), pane("p2", "t2", 0), pane("p3", "t2", 1)},
		LayoutSnapshots: []sessionLayout{
			{WorkspaceTabID: "t1", LayoutVersion: 1, sessionRow: stamp},
			{WorkspaceTabID: "t2", LayoutVersion: 1, sessionRow: stamp},
		},
	}
}

func (r *sessionRow) clearStamp() { r.UpdatedAt = "" }

// diffSessionTable compares row contents without timestamps.
func diffSessionTable[T any, P interface {
	*T
	clearStamp()
}](table sessionTable, previous, next []T, id func(T) string) (upserts []T, deletes []sessionRowKey) {
	blank := func(row T) T {
		P(&row).clearStamp()
		return row
	}
	before := make(map[string]T, len(previous))
	for _, row := range previous {
		before[id(row)] = blank(row)
	}
	upserts = []T{}
	kept := make(map[string]bool, len(next))
	for _, row := range next {
		kept[id(row)] = true
		if old, ok := before[id(row)]; !ok || !reflect.DeepEqual(old, blank(row)) {
			upserts = append(upserts, row)
		}
	}
	for _, row := range previous {
		if !kept[id(row)] {
			deletes = append(deletes, sessionRowKey{table, id(row)})
		}
	}
	return upserts, deletes
}

func diffSessionSnapshots(previous, next sessionSnapshot) (sessionSnapshot, []sessionRowKey) {
	var upserts sessionSnapshot
	deletes := []sessionRowKey{}
	var removed []sessionRowKey
	upserts.Windows, removed = diffSessionTable(sessionTableWindows, previous.Windows, next.Windows,
		func(r sessionWindow) string { return r.ID })
	deletes = append(deletes, removed...)
	upserts.Workspaces, removed = diffSessionTable(sessionTableWorkspaces, previous.Workspaces, next.Workspaces,
		func(r sessionWorkspace) string { return r.ID })
	deletes = append(deletes, removed...)
	upserts.WorkspaceTabs, removed = diffSessionTable(sessionTableWorkspaceTabs, previous.WorkspaceTabs, next.WorkspaceTabs,
		func(r sessionWorkspaceTab) string { return r.ID })
	deletes = append(deletes, removed...)
	upserts.PaneTabs, removed = diffSessionTable(sessionTablePaneTabs, previous.PaneTabs, next.PaneTabs,
		func(r sessionPaneTab) string { return r.ID })
	deletes = append(deletes, removed...)
	upserts.LayoutSnapshots, removed = diffSessionTable(sessionTableLayouts, previous.LayoutSnapshots, next.LayoutSnapshots,
		func(r sessionLayout) string { return r.WorkspaceTabID })
	deletes = append(deletes, removed...)
	return upserts, deletes
}

func TestSessionDiffReportsOnlyChangedRows(t *testing.T) {
	t.Parallel()
	previous := batchTestSnapshot()

	next := batchTestSnapshot()
	next.PaneTabs[0].Payload = `{"title":"changed"}`
	next.LayoutSnapshots[0].Payload = `{"layout":"changed"}`
	// A row that differs only in UpdatedAt is not a change.
	next.Windows[0].UpdatedAt = "t1"
	next.PaneTabs[1].UpdatedAt = "t1"
	upserts, deletes := diffSessionSnapshots(previous, next)
	if len(deletes) != 0 || len(upserts.Windows)+len(upserts.Workspaces)+len(upserts.WorkspaceTabs) != 0 ||
		len(upserts.PaneTabs) != 1 || upserts.PaneTabs[0].ID != "p1" ||
		len(upserts.LayoutSnapshots) != 1 || upserts.LayoutSnapshots[0].WorkspaceTabID != "t1" {
		t.Fatal(upserts, deletes)
	}

	// Position is compared by value.
	moved := batchTestSnapshot()
	*moved.PaneTabs[2].Position = 5
	if upserts, _ := diffSessionSnapshots(previous, moved); len(upserts.PaneTabs) != 1 || upserts.PaneTabs[0].ID != "p3" {
		t.Fatal(upserts)
	}

	removed := batchTestSnapshot()
	removed.WorkspaceTabs = removed.WorkspaceTabs[:1]
	removed.PaneTabs = removed.PaneTabs[:1]
	removed.LayoutSnapshots = removed.LayoutSnapshots[:1]
	upserts, deletes = diffSessionSnapshots(previous, removed)
	want := []sessionRowKey{{sessionTableWorkspaceTabs, "t2"}, {sessionTablePaneTabs, "p2"}, {sessionTablePaneTabs, "p3"}, {sessionTableLayouts, "t2"}}
	if !reflect.DeepEqual(deletes, want) || len(upserts.WorkspaceTabs)+len(upserts.PaneTabs)+len(upserts.LayoutSnapshots) != 0 {
		t.Fatal(upserts, deletes)
	}
}

func TestSessionCommandsAndResetRecordBatchAndSequence(t *testing.T) {
	t.Parallel()
	h := sessionFixture(t)
	first := bootstrapSession(t, h, "bootstrap")
	initial := sessionRead(t, h)
	batches, err := h.sessionBatchesAfter(0)
	paneID := first.Created["paneID"]
	if err != nil || len(batches) != 1 || first.Sequence != 1 || h.currentRevision() != 1 ||
		batches[0].Sequence != 1 || batches[0].SessionRevision != initial.SessionRevision ||
		len(batches[0].Upserts.PaneTabs) != 1 || batches[0].Upserts.PaneTabs[0].ID != paneID || len(batches[0].Deletes) != 0 {
		t.Fatal(first, batches, err)
	}

	second, code := runCommand(h, "rename", "pane.rename", renameArguments(paneID, "changed"))
	current := sessionRead(t, h)
	batches, err = h.sessionBatchesAfter(1)
	if code != "" || err != nil || len(batches) != 1 || second.Sequence != 2 ||
		batches[0].Sequence != 2 || batches[0].SessionRevision != current.SessionRevision ||
		len(batches[0].Upserts.PaneTabs) != 1 || batches[0].Upserts.PaneTabs[0].ID != paneID ||
		len(batches[0].Upserts.Windows) != 0 || len(batches[0].Deletes) != 0 {
		t.Fatal(second, code, batches, err)
	}

	if _, _, code := resetSession(t, h, initial.SessionRevision); code != "session_conflict" {
		t.Fatal(code)
	}
	if noop := bootstrapSession(t, h, "already-initialized"); noop.Sequence != 2 {
		t.Fatal(noop)
	}
	if batches, err := h.sessionBatchesAfter(2); err != nil || len(batches) != 0 {
		t.Fatal(batches, err)
	}
	if _, _, relevant := h.changeWaitState(0, []hostapi.Domain{hostapi.DomainSession}); !relevant {
		t.Fatal("no session change reported")
	}

	reset, cursor, code := resetSession(t, h, current.SessionRevision)
	batches, err = h.sessionBatchesAfter(2)
	want := []sessionRowKey{
		{sessionTableWindows, first.Created["windowID"]},
		{sessionTableWorkspaces, first.Created["workspaceID"]},
		{sessionTableWorkspaceTabs, first.Created["tabID"]},
		{sessionTablePaneTabs, paneID},
		{sessionTableLayouts, first.Created["tabID"]},
	}
	if code != "" || cursor != 3 || err != nil || len(batches) != 1 ||
		batches[0].Sequence != 3 || batches[0].SessionRevision != reset.SessionRevision ||
		len(batches[0].Upserts.Windows)+len(batches[0].Upserts.PaneTabs) != 0 || !reflect.DeepEqual(batches[0].Deletes, want) {
		t.Fatal(reset, cursor, code, batches, err)
	}
}

func TestSessionBatchesAfterRequiresSnapshotWhenCursorTooOld(t *testing.T) {
	t.Parallel()
	h := &hostServices{changed: make(chan struct{})}
	if batches, err := h.sessionBatchesAfter(0); err != nil || len(batches) != 0 {
		t.Fatal(batches, err)
	}
	if _, err := h.sessionBatchesAfter(1); !errors.Is(err, errSessionSnapshotRequired) {
		t.Fatal(err)
	}
	for range sessionBatchLimit + 1 {
		h.recordSessionBatch("revision", sessionSnapshot{}, nil, nil)
	}
	for _, after := range []uint64{0, 258} {
		if _, err := h.sessionBatchesAfter(after); !errors.Is(err, errSessionSnapshotRequired) {
			t.Fatal(after, err)
		}
	}
	// The ring holds 2...257, so cursor 1 still has every batch it needs.
	if batches, err := h.sessionBatchesAfter(1); err != nil || len(batches) != 256 || batches[0].Sequence != 2 {
		t.Fatal(len(batches), err)
	}
	if batches, err := h.sessionBatchesAfter(2); err != nil || len(batches) != 255 || batches[0].Sequence != 3 {
		t.Fatal(len(batches), err)
	}
	if batches, err := h.sessionBatchesAfter(257); err != nil || len(batches) != 0 {
		t.Fatal(batches, err)
	}
}
