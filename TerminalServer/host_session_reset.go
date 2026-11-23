package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"io"
)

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

func (h *hostServices) resetSessionSnapshot(ctx context.Context, tx *sql.Tx, binding hostStorageBinding, previous sessionSnapshot, keys []string, output io.Writer) error {
	if err := deleteSessionSnapshot(ctx, tx); err != nil {
		return err
	}
	for _, key := range keys {
		if _, err := tx.ExecContext(ctx, "INSERT OR IGNORE INTO session_reset_terminals (id) VALUES (?)", key); err != nil {
			return err
		}
	}
	return h.stageSessionMutation(ctx, tx, binding, previous, sessionSnapshot{}, output)
}

func acknowledgeSessionReset(ctx context.Context, tx *sql.Tx, keys []string, output io.Writer) error {
	for _, key := range keys {
		if _, err := tx.ExecContext(ctx, "DELETE FROM session_reset_terminals WHERE id = ?", key); err != nil {
			return err
		}
	}
	return json.NewEncoder(output).Encode(struct{}{})
}
