package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"maps"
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
		Identity   hostIdentity
		Generation string
		Counter    uint64
		Snapshot   sessionSnapshot
	}{h.identity, generation, counter, snapshot})
	return hex.EncodeToString(digest.Sum(nil)), err
}

type sessionReadResult struct {
	SessionRevision  string                      `json:"sessionRevision"`
	Snapshot         sessionSnapshot             `json:"snapshot"`
	ResetTerminals   []string                    `json:"resetTerminals"`
	Lineage          *sessionLineage             `json:"lineage,omitempty"`
	TerminalMetadata map[string]terminalMetadata `json:"terminalMetadata,omitempty"`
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

// metadataSources returns local terminal metadata by terminal id and ssh pane
// metadata by pane id. Both are nil without an owner. Takes owner.mu.
func (h *hostServices) metadataSources() (local, ssh map[string]terminalMetadata) {
	if h.owner == nil {
		return nil, nil
	}
	h.owner.mu.Lock()
	defer h.owner.mu.Unlock()
	local = maps.Clone(h.owner.terminalMetadata)
	ssh = make(map[string]terminalMetadata)
	for _, c := range h.owner.sshConnections {
		id := c.snapshot.Resource.TerminalID
		if report, ok := local[id]; ok && !c.snapshot.Closed {
			ssh[c.snapshot.PaneID] = report
		}
		delete(local, id)
	}
	return local, ssh
}

// releaseRemovedTerminals closes the SSH connections and terminates the shells
// of panes a committed write removed. Call it after the commit, without owner.mu.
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
	var replacement *sessionReplaceRequest
	var removedIDs map[string]bool
	var reset *sessionResetRequest
	var acknowledgement *sessionResetKeys
	switch method {
	case "read":
		read = decodeSessionRequest[sessionReadRequest](input)
		if read == nil {
			return 0, "invalid_request"
		}
	case "replace":
		replacement = decodeSessionRequest[sessionReplaceRequest](input)
		if replacement == nil || replacement.ExpectedSessionRevision == "" || !replacement.Snapshot.valid() {
			return 0, "invalid_request"
		}
		var valid bool
		removedIDs, valid = replacement.expectedRemovals()
		if !valid || (removedIDs != nil && h.owner == nil) {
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

	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	if err := h.reconcilePendingSSHLedger(ctx); err != nil {
		if code := storageFailureCode(err); code != "" {
			return 0, code
		}
		return 0, "storage_unavailable"
	}
	// Capture the cursor before the read. Any later invalidation can still wake a waiter.
	revision := h.currentRevision()
	var metadata map[string]terminalMetadata
	var sshMetadata map[string]terminalMetadata
	if read != nil {
		metadata, sshMetadata = h.metadataSources()
	}
	var closed []*terminal
	var removedSSH []managedTerminalReference
	var staged sessionStagedWrite
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		generation := h.storage.generation
		if h.owner != nil && (replacement != nil || reset != nil) {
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
			if len(metadata)+len(sshMetadata) != 0 {
				result.TerminalMetadata = make(map[string]terminalMetadata)
				for _, pane := range snapshot.PaneTabs {
					var report terminalMetadata
					var ok bool
					switch pane.Kind {
					case "terminal":
						report, ok = metadata[pane.ID]
					case "sshTerminal":
						report, ok = sshMetadata[pane.ID]
					}
					if ok {
						result.TerminalMetadata[pane.ID] = report
					}
				}
			}
			if read.IncludeLineage {
				result.Lineage = &sessionLineage{generation, h.sessionResets}
			}
			return json.NewEncoder(output).Encode(result)
		case "replace":
			if token != replacement.ExpectedSessionRevision {
				return errSessionConflict
			}
			if removedIDs != nil && !h.owner.matchesSessionRemovals(snapshot, replacement.Snapshot, removedIDs) {
				return errSessionRemovalMismatch
			}
			if staged, err = h.replaceSessionSnapshot(ctx, tx, generation, snapshot, replacement.Snapshot, output); err != nil {
				return err
			}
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
		if h.owner != nil {
			switch {
			case replacement != nil:
				removedSSH = h.owner.retireRemovedSSHBindingsLocked(snapshot.PaneTabs, replacement.Snapshot.PaneTabs)
			case reset != nil:
				removedSSH = h.owner.retireRemovedSSHBindingsLocked(snapshot.PaneTabs, nil)
			}
		}
		for id := range removedIDs {
			if t := h.owner.close(id); t != nil {
				closed = append(closed, t)
			}
		}
		return nil
	})
	switch {
	case err == nil:
		h.releaseRemovedTerminals(removedSSH, closed)
		if reset != nil {
			h.sessionResets++
			h.pruneComposerTabs(nil)
		} else if replacement != nil {
			h.pruneComposerTabs(replacement.Snapshot.WorkspaceTabs)
		}
		if replacement != nil || reset != nil {
			_, revision = h.recordSessionWrite(staged.revision, staged.upserts, staged.deletes, nil, reset != nil)
		}
		return revision, ""
	case errors.Is(err, errSessionConflict):
		return revision, "session_conflict"
	case errors.Is(err, errSessionRemovalMismatch):
		return revision, "session_removal_mismatch"
	case storageFailureCode(err) != "":
		return revision, storageFailureCode(err)
	default:
		return revision, "storage_unavailable"
	}
}
