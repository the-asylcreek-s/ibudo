package main

import (
	"errors"
	"reflect"
	"sync"
)

type sessionTable string

const (
	sessionTableWindows       sessionTable = "windows"
	sessionTableWorkspaces    sessionTable = "workspaces"
	sessionTableWorkspaceTabs sessionTable = "workspaceTabs"
	sessionTablePaneTabs      sessionTable = "paneTabs"
	sessionTableLayouts       sessionTable = "layouts"
)

type sessionRowKey struct {
	Table sessionTable `json:"table"`
	ID    string       `json:"id"` // layouts: ID = workspace_tab_id
}

// sessionBatch lists the rows one session write changed. Its sequence is the
// session counter, so it restarts with the process; h.identity.Epoch scopes it.
type sessionBatch struct {
	Sequence        uint64          `json:"sequence"`
	SessionRevision string          `json:"sessionRevision"`
	Upserts         sessionSnapshot `json:"upserts"`
	Deletes         []sessionRowKey `json:"deletes"`
	// Reveal is set by writes the server starts for a tool. A batch with no rows
	// and a reveal still takes a sequence, so clients see no gap.
	Reveal *sessionReveal `json:"reveal,omitempty"`
	// reset marks a batch recorded by reset. Streams send a snapshot for it.
	reset bool
}

// sessionReveal asks the Macs that follow the stream to bring a pane forward: a
// Mac whose keyboard is on SourcePaneID selects and focuses PaneID.
type sessionReveal struct {
	PaneID       string `json:"paneID"`
	SourcePaneID string `json:"sourcePaneID"`
}

const sessionBatchLimit = 256

// sessionBatchLog keeps the newest batches, oldest first. Its own mutex lets
// readers skip sessionMu.
type sessionBatchLog struct {
	mu      sync.Mutex
	batches []sessionBatch
}

var errSessionSnapshotRequired = errors.New("session_snapshot_required")

// sessionStagedWrite is what a committed replace or reset changed.
type sessionStagedWrite struct {
	revision string
	upserts  sessionSnapshot
	deletes  []sessionRowKey
}

func (r *sessionRow) clearStamp() { r.UpdatedAt = "" }

// diffSessionTable ignores UpdatedAt: the client stamps every row on every save.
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

// Requires sessionMu; call after the SQLite commit. The counter, the ring and the
// invalidation move together, so a woken waiter always finds its batch.
func (h *hostServices) recordSessionBatch(sessionRevision string, upserts sessionSnapshot, deletes []sessionRowKey, reveal *sessionReveal) (sessionBatch, uint64) {
	return h.recordSessionWrite(sessionRevision, upserts, deletes, reveal, false)
}

func (h *hostServices) recordSessionWrite(sessionRevision string, upserts sessionSnapshot, deletes []sessionRowKey, reveal *sessionReveal, reset bool) (sessionBatch, uint64) {
	if upserts.Windows == nil {
		upserts.Windows = []sessionWindow{}
	}
	if upserts.Workspaces == nil {
		upserts.Workspaces = []sessionWorkspace{}
	}
	if upserts.WorkspaceTabs == nil {
		upserts.WorkspaceTabs = []sessionWorkspaceTab{}
	}
	if upserts.PaneTabs == nil {
		upserts.PaneTabs = []sessionPaneTab{}
	}
	if upserts.LayoutSnapshots == nil {
		upserts.LayoutSnapshots = []sessionLayout{}
	}
	if deletes == nil {
		deletes = []sessionRowKey{}
	}
	h.sessionCounter++
	batch := sessionBatch{h.sessionCounter, sessionRevision, upserts, deletes, reveal, reset}
	h.sessionLog.mu.Lock()
	h.sessionLog.batches = append(h.sessionLog.batches, batch)
	if len(h.sessionLog.batches) > sessionBatchLimit {
		h.sessionLog.batches = h.sessionLog.batches[1:]
	}
	h.sessionLog.mu.Unlock()
	return batch, h.invalidate(hostDomainSession)
}

// Cursor 0 is the rows as loaded at process start. The returned batches share
// their rows with the log, so callers must not modify them.
func (h *hostServices) sessionBatchesAfter(after uint64) ([]sessionBatch, error) {
	h.sessionLog.mu.Lock()
	defer h.sessionLog.mu.Unlock()
	batches := h.sessionLog.batches
	if len(batches) == 0 {
		if after == 0 {
			return nil, nil
		}
		return nil, errSessionSnapshotRequired
	}
	oldest, last := batches[0].Sequence, batches[len(batches)-1].Sequence
	if after+1 < oldest || after > last {
		return nil, errSessionSnapshotRequired
	}
	return append([]sessionBatch{}, batches[after+1-oldest:]...), nil
}
