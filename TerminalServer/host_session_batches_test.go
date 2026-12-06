package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"reflect"
	"testing"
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

func TestSessionDiffReportsOnlyChangedRows(t *testing.T) {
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

func TestSessionReplaceRecordsBatchAndSequence(t *testing.T) {
	h := sessionFixture(t)
	initial := sessionRead(t, h)
	first, revision, code := sessionReplace(t, h, initial.SessionRevision, batchTestSnapshot())
	if code != "" || revision != 1 {
		t.Fatal(revision, code)
	}
	batches, err := h.sessionBatchesAfter(0)
	if err != nil || len(batches) != 1 || batches[0].Sequence != 1 || batches[0].SessionRevision != first.SessionRevision ||
		len(batches[0].Upserts.PaneTabs) != 3 || len(batches[0].Deletes) != 0 {
		t.Fatal(batches, err)
	}

	next := batchTestSnapshot()
	next.PaneTabs[1].Payload = `{"title":"changed"}`
	next.Windows[0].UpdatedAt = "t1"
	second, _, code := sessionReplace(t, h, first.SessionRevision, next)
	if code != "" {
		t.Fatal(code)
	}
	batches, err = h.sessionBatchesAfter(1)
	if err != nil || len(batches) != 1 || batches[0].Sequence != 2 || batches[0].SessionRevision != second.SessionRevision ||
		len(batches[0].Upserts.PaneTabs) != 1 || batches[0].Upserts.PaneTabs[0].ID != "p2" ||
		len(batches[0].Upserts.Windows) != 0 || len(batches[0].Deletes) != 0 {
		t.Fatal(batches, err)
	}

	// A rejected write records nothing.
	if _, _, code := sessionReplace(t, h, first.SessionRevision, next); code != "session_conflict" {
		t.Fatal(code)
	}
	// A write that changes nothing still takes the next sequence.
	third, _, code := sessionReplace(t, h, second.SessionRevision, next)
	if code != "" {
		t.Fatal(code)
	}
	all, err := h.sessionBatchesAfter(0)
	if err != nil || len(all) != 3 || all[2].Sequence != 3 || all[2].SessionRevision != third.SessionRevision ||
		len(all[2].Upserts.PaneTabs) != 0 || all[2].Deletes == nil || len(all[2].Deletes) != 0 {
		t.Fatal(all, err)
	}

	// The batch is readable as soon as the session domain reports a change.
	if _, _, relevant := h.changeWaitState(0, []hostChangeDomain{hostDomainSession}); !relevant {
		t.Fatal("no session change reported")
	}

	data, _ := json.Marshal(sessionResetRequest{ExpectedSessionRevision: third.SessionRevision, sessionResetKeys: sessionResetKeys{ResetTerminals: []string{}}})
	var output bytes.Buffer
	if _, code := h.writeSessionOperation(context.Background(), "reset", bytes.NewReader(data), &output, ""); code != "" {
		t.Fatal(code)
	}
	var reset sessionReplaceResult
	if err := json.Unmarshal(output.Bytes(), &reset); err != nil {
		t.Fatal(err)
	}
	all, err = h.sessionBatchesAfter(3)
	if err != nil || len(all) != 1 || all[0].Sequence != 4 || all[0].SessionRevision != reset.SessionRevision ||
		len(all[0].Upserts.Windows)+len(all[0].Upserts.PaneTabs) != 0 || len(all[0].Deletes) != 1+1+2+3+2 {
		t.Fatal(all, err)
	}
}

func TestSessionBatchesAfterRequiresSnapshotWhenCursorTooOld(t *testing.T) {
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
