package server

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"maps"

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
			keys, err := readSessionResetKeys(ctx, tx)
			if err != nil {
				return err
			}
			result := sessionReadResult{SessionRevision: token, Snapshot: snapshot, ResetTerminals: keys}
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
