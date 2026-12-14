package server

import (
	"cmp"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"slices"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

type sessionRow struct {
	Payload   string `json:"payload"`
	UpdatedAt string `json:"updatedAt"`
}

type sessionWindow struct {
	ID                  string `json:"id"`
	SelectedWorkspaceID string `json:"selectedWorkspaceID"`
	sessionRow
}

type sessionWorkspace struct {
	ID       string `json:"id"`
	WindowID string `json:"windowID"`
	Position *int   `json:"position"`
	sessionRow
}

type sessionWorkspaceTab struct {
	ID          string `json:"id"`
	WindowID    string `json:"windowID"`
	WorkspaceID string `json:"workspaceID"`
	Position    *int   `json:"position"`
	sessionRow
}

type sessionPaneTab struct {
	ID             string `json:"id"`
	WorkspaceTabID string `json:"workspaceTabID"`
	Position       *int   `json:"position"`
	Kind           string `json:"kind"`
	sessionRow
}

type sessionLayout struct {
	WorkspaceTabID string `json:"workspaceTabID"`
	LayoutVersion  int    `json:"layoutVersion"`
	sessionRow
}

type sessionSnapshot struct {
	Windows         []sessionWindow       `json:"windows"`
	Workspaces      []sessionWorkspace    `json:"workspaces"`
	WorkspaceTabs   []sessionWorkspaceTab `json:"workspaceTabs"`
	PaneTabs        []sessionPaneTab      `json:"paneTabs"`
	LayoutSnapshots []sessionLayout       `json:"layoutSnapshots"`
}

func sessionRows[T any](ctx context.Context, tx *sql.Tx, query string, columns func(*T) []any) ([]T, error) {
	rows, err := tx.QueryContext(ctx, query)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []T{}
	for rows.Next() {
		var row T
		if err := rows.Scan(columns(&row)...); err != nil {
			return nil, err
		}
		result = append(result, row)
	}
	return result, rows.Err()
}

func readSessionSnapshot(ctx context.Context, tx *sql.Tx) (snapshot sessionSnapshot, err error) {
	snapshot.Windows, err = sessionRows(ctx, tx,
		"SELECT id, selected_workspace_id, payload, updated_at FROM session_windows ORDER BY id",
		func(r *sessionWindow) []any { return []any{&r.ID, &r.SelectedWorkspaceID, &r.Payload, &r.UpdatedAt} })
	if err != nil {
		return snapshot, err
	}
	snapshot.Workspaces, err = sessionRows(ctx, tx,
		"SELECT id, window_id, position, payload, updated_at FROM session_workspaces ORDER BY window_id, position, id",
		func(r *sessionWorkspace) []any {
			return []any{&r.ID, &r.WindowID, &r.Position, &r.Payload, &r.UpdatedAt}
		})
	if err != nil {
		return snapshot, err
	}
	snapshot.WorkspaceTabs, err = sessionRows(ctx, tx,
		"SELECT id, window_id, workspace_id, position, payload, updated_at FROM session_workspace_tabs ORDER BY workspace_id, position, id",
		func(r *sessionWorkspaceTab) []any {
			return []any{&r.ID, &r.WindowID, &r.WorkspaceID, &r.Position, &r.Payload, &r.UpdatedAt}
		})
	if err != nil {
		return snapshot, err
	}
	snapshot.PaneTabs, err = sessionRows(ctx, tx,
		"SELECT id, workspace_tab_id, position, kind, payload, updated_at FROM session_pane_tabs ORDER BY workspace_tab_id, position, id",
		func(r *sessionPaneTab) []any {
			return []any{&r.ID, &r.WorkspaceTabID, &r.Position, &r.Kind, &r.Payload, &r.UpdatedAt}
		})
	if err != nil {
		return snapshot, err
	}
	snapshot.LayoutSnapshots, err = sessionRows(ctx, tx,
		"SELECT workspace_tab_id, layout_version, payload, updated_at FROM session_layout_snapshots ORDER BY workspace_tab_id",
		func(r *sessionLayout) []any {
			return []any{&r.WorkspaceTabID, &r.LayoutVersion, &r.Payload, &r.UpdatedAt}
		})
	return snapshot, err
}

// sessionCache holds the rows as of the last commit under one storage
// generation, so a command need not read every table back. Only this server
// writes them, through commitSession, which applies each effect here. Reads,
// resets and stream snapshots still read the database and refresh the cache,
// and a generation change or a reset drops it. Guarded by sessionMu.
type sessionCache struct {
	generation string
	snapshot   sessionSnapshot
}

// sessionCacheCheckForTesting, when set, receives the cache-derived rows and a
// fresh read of the same transaction after every cached commit.
var sessionCacheCheckForTesting func(cached, fresh sessionSnapshot)

// withEffect returns the rows after the effect, as the database orders them. It
// leaves the receiver unchanged, so a failed commit keeps the cache valid.
func (s sessionSnapshot) withEffect(upserts sessionSnapshot, deletes []sessionRowKey) sessionSnapshot {
	next := sessionSnapshot{
		Windows:         mergeSessionRows(s.Windows, upserts.Windows, deletes, sessionTableWindows, func(r sessionWindow) string { return r.ID }, compareSessionWindows),
		Workspaces:      mergeSessionRows(s.Workspaces, upserts.Workspaces, deletes, sessionTableWorkspaces, func(r sessionWorkspace) string { return r.ID }, compareSessionWorkspaces),
		WorkspaceTabs:   mergeSessionRows(s.WorkspaceTabs, upserts.WorkspaceTabs, deletes, sessionTableWorkspaceTabs, func(r sessionWorkspaceTab) string { return r.ID }, compareSessionWorkspaceTabs),
		PaneTabs:        mergeSessionRows(s.PaneTabs, upserts.PaneTabs, deletes, sessionTablePaneTabs, func(r sessionPaneTab) string { return r.ID }, compareSessionPaneTabs),
		LayoutSnapshots: mergeSessionRows(s.LayoutSnapshots, upserts.LayoutSnapshots, deletes, sessionTableLayouts, func(r sessionLayout) string { return r.WorkspaceTabID }, compareSessionLayouts),
	}
	return next
}

func mergeSessionRows[T any](rows, upserts []T, deletes []sessionRowKey, table sessionTable, key func(T) string, compare func(a, b T) int) []T {
	if len(upserts) == 0 && !slices.ContainsFunc(deletes, func(d sessionRowKey) bool { return d.Table == table }) {
		return rows
	}
	removed := make(map[string]bool, len(upserts)+len(deletes))
	for _, row := range upserts {
		removed[key(row)] = true
	}
	for _, d := range deletes {
		if d.Table == table {
			removed[d.ID] = true
		}
	}
	merged := make([]T, 0, len(rows)+len(upserts))
	for _, row := range rows {
		if !removed[key(row)] {
			merged = append(merged, row)
		}
	}
	merged = append(merged, upserts...)
	slices.SortStableFunc(merged, compare)
	return merged
}

// SQLite sorts NULL before any integer and text by bytes, as these do.
func comparePosition(a, b *int) int {
	switch {
	case a == nil && b == nil:
		return 0
	case a == nil:
		return -1
	case b == nil:
		return 1
	}
	return cmp.Compare(*a, *b)
}

func compareSessionWindows(a, b sessionWindow) int { return cmp.Compare(a.ID, b.ID) }

func compareSessionWorkspaces(a, b sessionWorkspace) int {
	return cmp.Or(cmp.Compare(a.WindowID, b.WindowID), comparePosition(a.Position, b.Position), cmp.Compare(a.ID, b.ID))
}

func compareSessionWorkspaceTabs(a, b sessionWorkspaceTab) int {
	return cmp.Or(cmp.Compare(a.WorkspaceID, b.WorkspaceID), comparePosition(a.Position, b.Position), cmp.Compare(a.ID, b.ID))
}

func compareSessionPaneTabs(a, b sessionPaneTab) int {
	return cmp.Or(cmp.Compare(a.WorkspaceTabID, b.WorkspaceTabID), comparePosition(a.Position, b.Position), cmp.Compare(a.ID, b.ID))
}

func compareSessionLayouts(a, b sessionLayout) int {
	return cmp.Compare(a.WorkspaceTabID, b.WorkspaceTabID)
}

func (h *hostServices) sessionRevision(generation string, snapshot sessionSnapshot, counter uint64) (string, error) {
	digest := sha256.New()
	err := json.NewEncoder(digest).Encode(struct {
		Identity   hostapi.Identity
		Generation string
		Counter    uint64
		Snapshot   sessionSnapshot
	}{h.identity, generation, counter, snapshot})
	return hex.EncodeToString(digest.Sum(nil)), err
}

type sessionReadResult struct {
	SessionRevision  string                           `json:"sessionRevision"`
	Sequence         uint64                           `json:"sequence"`
	Snapshot         sessionSnapshot                  `json:"snapshot"`
	ResetTerminals   []string                         `json:"resetTerminals"`
	Lineage          *sessionLineage                  `json:"lineage,omitempty"`
	TerminalMetadata map[string]terminalMetadata      `json:"terminalMetadata,omitempty"`
	ProgramStatus    map[string][]programStatusRecord `json:"programStatus,omitempty"`
}

type sessionLineage struct {
	DatabaseGeneration string `json:"databaseGeneration"`
	ResetCounter       uint64 `json:"resetCounter"`
}

type sessionReadRequest struct {
	IncludeLineage bool `json:"includeLineage"`
}

func decodeSessionRequest[T any](input io.Reader) *T {
	var request *T
	decoder := json.NewDecoder(input)
	decoder.DisallowUnknownFields()
	if decoder.Decode(&request) != nil || decoder.Decode(new(any)) != io.EOF {
		return nil
	}
	return request
}

// paneReports is what the server knows about panes' terminals, besides their output.
type paneReports struct {
	metadata      map[string]terminalMetadata
	programStatus map[string][]programStatusRecord
}

// metadataSources returns local terminals' reports by terminal id and ssh panes'
// by pane id. Both are zero without an owner. Takes owner.mu.
func (h *hostServices) metadataSources() (local, ssh paneReports) {
	if h.owner == nil {
		return paneReports{}, paneReports{}
	}
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	local.metadata, ssh.metadata = splitSSHPanes(h.owner, maps.Clone(h.owner.terminalMetadata))
	local.programStatus, ssh.programStatus = splitSSHPanes(h.owner, h.owner.programStatusSnapshotLocked())
	return local, ssh
}

// splitSSHPanes moves the entries of ssh terminals out of byTerminal into a map by pane id.
// Requires s.mu.
func splitSSHPanes[T any](s *server, byTerminal map[string]T) (local, ssh map[string]T) {
	ssh = make(map[string]T)
	for _, c := range s.sshConnections {
		id := c.snapshot.Resource.TerminalID
		if report, ok := byTerminal[id]; ok && !c.snapshot.Closed {
			ssh[c.snapshot.PaneID] = report
		}
		delete(byTerminal, id)
	}
	return byTerminal, ssh
}

// Requires sessionMu and owner.mu. Fence accepted launches before releasing owner.mu.
func (s *server) retireRemovedSSHBindingsLocked(panes []sessionPaneTab) []managedTerminalReference {
	var removed []managedTerminalReference
	for _, pane := range panes {
		if pane.Kind != "sshTerminal" {
			continue
		}
		if c := s.sshConnectionForPaneLocked(pane.ID); c != nil {
			c.snapshot.Closed = true
			r := c.snapshot.Resource
			removed = append(removed, managedTerminalReference{r.ConnectionID, r.Generation})
		}
	}
	return removed
}

// releaseRemovedTerminals closes the SSH connections and terminates the shells
// of panes a committed write removed. Call it after the commit, without
// sessionMu or owner.mu.
func (h *hostServices) releaseRemovedTerminals(removedSSH []managedTerminalReference, closed []*terminal) {
	for _, ref := range removedSSH {
		h.owner.applySSHConnectionMethod("ssh.close", ref, runSSHHelper)
	}
	for _, t := range closed {
		t.mu.Lock()
		t.terminateClosedLocked()
		t.mu.Unlock()
	}
}

func (h *hostServices) writeSessionOperation(ctx context.Context, method string, input io.Reader, output io.Writer, _ string) (uint64, string) {
	var read *sessionReadRequest
	var reset *sessionResetRequest
	var acknowledgement *sessionResetKeys
	switch method {
	case "read":
		read = decodeSessionRequest[sessionReadRequest](input)
		if read == nil {
			return 0, "invalid_request"
		}
	case "reset":
		reset = decodeSessionRequest[sessionResetRequest](input)
		if reset == nil || reset.ExpectedSessionRevision == "" || !reset.sessionResetKeys.valid() {
			return 0, "invalid_request"
		}
	case "acknowledgeReset":
		acknowledgement = decodeSessionRequest[sessionResetKeys](input)
		if acknowledgement == nil || acknowledgement.ResetTerminals == nil {
			return 0, "invalid_request"
		}
	default:
		return 0, "unsupported_method"
	}

	var released []managedTerminalReference
	h.sessionMu.Lock()
	defer func() {
		h.sessionMu.Unlock()
		// Closing a removed SSH pane can wait seconds on a remote cleanup.
		h.releaseRemovedTerminals(released, nil)
	}()
	if err := h.reconcilePendingSSHLedger(ctx); err != nil {
		if code := storage.FailureCode(err); code != "" {
			return 0, code
		}
		return 0, "storage_unavailable"
	}
	// Capture the cursor before the read. Any later invalidation can still wake a waiter.
	revision := h.currentRevision()
	var local, ssh paneReports
	if read != nil {
		local, ssh = h.metadataSources()
	}
	var removedSSH []managedTerminalReference
	var staged sessionStagedReset
	err := h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		generation := h.storage.Generation()
		if h.owner != nil && reset != nil {
			// Terminal creation can write activity to this database. Take the
			// creation lock before SQLite's write lock and hold it through fencing.
			h.owner.mu.Lock()
			defer h.owner.mu.Unlock()
		}
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: method == "read"})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if acknowledgement != nil {
			if err := acknowledgeSessionReset(ctx, tx, acknowledgement.ResetTerminals, output); err != nil {
				return err
			}
			return tx.Commit()
		}
		snapshot, err := readSessionSnapshot(ctx, tx)
		if err != nil {
			return err
		}
		token, err := h.sessionRevision(generation, snapshot, h.sessionCounter)
		if err != nil {
			return err
		}
		switch method {
		case "read":
			h.sessionCache = &sessionCache{generation, snapshot}
			keys, err := readSessionResetKeys(ctx, tx)
			if err != nil {
				return err
			}
			result := sessionReadResult{SessionRevision: token, Sequence: h.sessionCounter, Snapshot: snapshot, ResetTerminals: keys}
			if len(local.metadata)+len(ssh.metadata) != 0 {
				result.TerminalMetadata = make(map[string]terminalMetadata)
			}
			if len(local.programStatus)+len(ssh.programStatus) != 0 {
				result.ProgramStatus = make(map[string][]programStatusRecord)
			}
			for _, pane := range snapshot.PaneTabs {
				sources := local
				switch pane.Kind {
				case "terminal":
				case "sshTerminal":
					sources = ssh
				default:
					continue
				}
				if report, ok := sources.metadata[pane.ID]; ok && result.TerminalMetadata != nil {
					result.TerminalMetadata[pane.ID] = report
				}
				if records, ok := sources.programStatus[pane.ID]; ok && result.ProgramStatus != nil {
					result.ProgramStatus[pane.ID] = records
				}
			}
			if read.IncludeLineage {
				result.Lineage = &sessionLineage{generation, h.sessionResets}
			}
			return json.NewEncoder(output).Encode(result)
		case "reset":
			if token != reset.ExpectedSessionRevision {
				return errSessionConflict
			}
			if staged, err = h.resetSessionSnapshot(ctx, tx, generation, snapshot, reset.ResetTerminals, output); err != nil {
				return err
			}
		}
		if err := tx.Commit(); err != nil {
			return err
		}
		if h.owner != nil && reset != nil {
			removedSSH = h.owner.retireRemovedSSHBindingsLocked(snapshot.PaneTabs)
		}
		return nil
	})
	switch {
	case err == nil:
		if reset != nil {
			released = removedSSH
			h.sessionCache = nil
			h.sessionResets++
			h.pruneComposerTabs(nil)
			_, revision = h.recordSessionWrite(staged.revision, sessionSnapshot{}, staged.deletes, nil, true)
		}
		return revision, ""
	case errors.Is(err, errSessionConflict):
		return revision, "session_conflict"
	case storage.FailureCode(err) != "":
		return revision, storage.FailureCode(err)
	default:
		return revision, "storage_unavailable"
	}
}
