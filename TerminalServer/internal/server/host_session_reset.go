package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"log"
	"slices"

	"ibudo-terminal-server/internal/hostapi"
)

var errSessionConflict = errors.New("session_conflict")

type sessionRemovedTab struct {
	WorkspaceID string `json:"workspaceID"`
	TabID       string `json:"tabID"`
}

type sessionResetResult struct {
	SessionRevision string              `json:"sessionRevision"`
	RemovedTabs     []sessionRemovedTab `json:"removedTabs"`
}

type sessionStagedReset struct {
	revision string
	deletes  []sessionRowKey
}

type sessionResetKeys struct {
	ResetTerminals []string `json:"resetTerminals"`
}

type sessionResetRequest struct {
	ExpectedSessionRevision string `json:"expectedSessionRevision"`
	sessionResetKeys
}

func (r sessionResetKeys) valid() bool {
	if r.ResetTerminals == nil {
		return false
	}
	// The client encodes managed and pending SSH keys, which may start with a newline.
	for _, key := range r.ResetTerminals {
		if len(key) == 0 || len(key) > 4096 {
			return false
		}
	}
	return true
}

func (h *hostServices) resetSessionSnapshot(ctx context.Context, tx *sql.Tx, generation string, previous sessionSnapshot, keys []string, output io.Writer) (sessionStagedReset, error) {
	if err := deleteSessionSnapshot(ctx, tx); err != nil {
		return sessionStagedReset{}, err
	}
	for _, key := range keys {
		if _, err := tx.ExecContext(ctx, "INSERT OR IGNORE INTO session_reset_terminals (id) VALUES (?)", key); err != nil {
			return sessionStagedReset{}, err
		}
	}
	stored, err := readSessionSnapshot(ctx, tx)
	if err != nil {
		return sessionStagedReset{}, err
	}
	token, err := h.sessionRevision(generation, stored, h.sessionCounter+1)
	if err != nil {
		return sessionStagedReset{}, err
	}

	removed := make([]sessionRemovedTab, 0, len(previous.WorkspaceTabs))
	deletes := make([]sessionRowKey, 0, len(previous.Windows)+len(previous.Workspaces)+
		len(previous.WorkspaceTabs)+len(previous.PaneTabs)+len(previous.LayoutSnapshots))
	for _, row := range previous.Windows {
		deletes = append(deletes, sessionRowKey{sessionTableWindows, row.ID})
	}
	for _, row := range previous.Workspaces {
		deletes = append(deletes, sessionRowKey{sessionTableWorkspaces, row.ID})
	}
	for _, row := range previous.WorkspaceTabs {
		removed = append(removed, sessionRemovedTab{row.WorkspaceID, row.ID})
		deletes = append(deletes, sessionRowKey{sessionTableWorkspaceTabs, row.ID})
	}
	for _, row := range previous.PaneTabs {
		deletes = append(deletes, sessionRowKey{sessionTablePaneTabs, row.ID})
	}
	for _, row := range previous.LayoutSnapshots {
		deletes = append(deletes, sessionRowKey{sessionTableLayouts, row.WorkspaceTabID})
	}
	// A failed reply write rolls back both the layout and the reset keys.
	return sessionStagedReset{token, deletes}, json.NewEncoder(output).Encode(sessionResetResult{token, removed})
}

func deleteSessionSnapshot(ctx context.Context, tx *sql.Tx) error {
	for _, table := range []string{"session_layout_snapshots", "session_pane_tabs", "session_workspace_tabs", "session_workspaces", "session_windows"} {
		if _, err := tx.ExecContext(ctx, "DELETE FROM "+table); err != nil {
			return err
		}
	}
	return nil
}

func acknowledgeSessionReset(ctx context.Context, tx *sql.Tx, keys []string, output io.Writer) error {
	for _, key := range keys {
		if _, err := tx.ExecContext(ctx, "DELETE FROM session_reset_terminals WHERE id = ?", key); err != nil {
			return err
		}
	}
	return json.NewEncoder(output).Encode(struct{}{})
}

func readSessionResetKeys(ctx context.Context, tx *sql.Tx) ([]string, error) {
	return sessionRows(ctx, tx, "SELECT id FROM session_reset_terminals ORDER BY id",
		func(key *string) []any { return []any{key} })
}

type sessionResetSSHContext struct {
	ServerResource          *sshConnectionResource `json:"serverResource"`
	PendingServerConnection *struct {
		Owner       hostapi.Identity `json:"owner"`
		OperationID string           `json:"operationID"`
	} `json:"pendingServerConnection"`
}

func (c sessionResetSSHContext) adopts(intent *managedResetIntent) bool {
	if c.ServerResource != nil {
		return intent.matchesResource(*c.ServerResource)
	}
	pending := c.PendingServerConnection
	return intent.Kind == "pendingSSH" && pending != nil &&
		pending.Owner == (hostapi.Identity{ServerID: intent.ServerID, Epoch: intent.Epoch}) && pending.OperationID == intent.OperationID
}

func (h *hostServices) drainSessionResetAtStartup(ctx context.Context) error {
	h.sessionMu.Lock()
	defer h.sessionMu.Unlock()
	return h.storage.WithDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		keys, err := readSessionResetKeys(ctx, tx)
		if err != nil || len(keys) == 0 {
			return err
		}
		panes, err := sessionRows(ctx, tx,
			"SELECT id, kind, payload FROM session_pane_tabs WHERE kind IN ('terminal', 'sshTerminal')",
			func(p *sessionPaneTab) []any { return []any{&p.ID, &p.Kind, &p.Payload} })
		if err != nil {
			return err
		}
		// Closing a terminal can write activity. Release the SQLite transaction
		// before closing, while sessionMu still excludes layout mutations.
		if err := tx.Commit(); err != nil {
			return err
		}

		// A persisted pane can already own a resource named by a queued key.
		local := make(map[string]bool)
		var ssh []sessionResetSSHContext
		for _, pane := range panes {
			if pane.Kind == "terminal" {
				local[pane.ID] = true
			} else {
				var payload struct {
					Context sessionResetSSHContext `json:"sshTerminalContext"`
				}
				if err := json.Unmarshal([]byte(pane.Payload), &payload); err != nil {
					return err
				}
				ssh = append(ssh, payload.Context)
			}
		}
		acknowledged := make([]string, 0, len(keys))
		for _, key := range keys {
			if hostapi.ValidTerminalID(key) {
				if !local[key] {
					h.owner.terminateUnattachedTerminal(key)
				}
			} else {
				intent, err := decodeManagedReset(key)
				if err != nil {
					continue
				}
				adopted := slices.ContainsFunc(ssh, func(c sessionResetSSHContext) bool { return c.adopts(intent) })
				if !adopted && !h.owner.closeStartupManagedReset(intent) {
					continue
				}
			}
			acknowledged = append(acknowledged, key)
		}
		if remaining := len(keys) - len(acknowledged); remaining > 0 {
			log.Printf("session reset startup cleanup left %d unresolved keys", remaining)
		}
		if len(acknowledged) == 0 {
			return nil
		}
		ack, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer ack.Rollback()
		if err := acknowledgeSessionReset(ctx, ack, acknowledged, io.Discard); err != nil {
			return err
		}
		return ack.Commit()
	})
}
