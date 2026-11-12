package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
)

// One JSON record per profile lets the viewer decode incrementally. Parent rows
// and children come from the same SQLite snapshot, including malformed records.
func (h *hostServices) writeSSHProfileList(ctx context.Context, payload json.RawMessage, writer io.Writer) string {
	var request struct{}
	if decodeSSHRequest(payload, &request) != nil {
		return "invalid_request"
	}
	if h.storage == nil {
		return "storage_bootstrap_required"
	}
	err := h.storage.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer tx.Rollback()
		encoder := json.NewEncoder(writer)
		for offset := 0; ; offset += 64 {
			rows, err := readSSHRows(ctx, tx, "SELECT "+sshProfileProjection()+" FROM ssh_profiles ORDER BY rowid LIMIT 64 OFFSET ?", offset)
			if err != nil {
				return err
			}
			for _, row := range rows {
				profile, err := decodeSSHProfile(ctx, tx, row, true)
				if err != nil {
					return err
				}
				if err = encoder.Encode(profile); err != nil {
					return err
				}
			}
			if len(rows) < 64 {
				return tx.Commit()
			}
		}
	})
	switch {
	case err == nil:
		return ""
	case errors.Is(err, errStorageBootstrapRequired):
		return "storage_bootstrap_required"
	case errors.Is(err, io.ErrShortWrite):
		return "too_large"
	case errors.Is(err, context.Canceled), errors.Is(err, context.DeadlineExceeded):
		return "cancelled"
	default:
		return "storage_unavailable"
	}
}
