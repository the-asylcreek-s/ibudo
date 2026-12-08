package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

type sshCredentialCursor struct {
	CreatedAt    float64                 `json:"createdAt"`
	CredentialID sshprofile.CredentialID `json:"credentialID"`
}

func executeSSHPendingCredentials(ctx context.Context, tx *sql.Tx, operation string, payload json.RawMessage) (any, error) {
	switch operation {
	case "pending.upperBound":
		if hostapi.Decode(payload, &struct{}{}) != nil {
			return nil, errInvalidCredentialRequest
		}
		cursor, err := pendingSSHCredentialUpperBound(ctx, tx)
		return struct {
			Cursor *sshCredentialCursor `json:"cursor"`
		}{cursor}, err
	case "pending.page":
		var request struct {
			After   *sshCredentialCursor `json:"after,omitempty"`
			Through *sshCredentialCursor `json:"through"`
		}
		if hostapi.Decode(payload, &request) != nil || request.Through == nil ||
			!request.Through.valid() || (request.After != nil && !request.After.valid()) {
			return nil, errInvalidCredentialRequest
		}
		return pendingSSHCredentialPage(ctx, tx, request.After, *request.Through)
	}
	var request struct {
		CredentialID sshprofile.CredentialID `json:"credentialID"`
	}
	if hostapi.Decode(payload, &request) != nil || !hostapi.ValidUUID(request.CredentialID.RawValue) {
		return nil, errInvalidCredentialRequest
	}
	id := strings.ToUpper(request.CredentialID.RawValue)
	switch operation {
	case "pending.record":
		return struct{}{}, recordPendingSSHCredential(ctx, tx, id, sshCredentialTimestamp())
	case "pending.discard":
		return struct{}{}, discardPendingSSHCredential(ctx, tx, id)
	case "pending.prepare":
		disposition, err := preparePendingSSHCredential(ctx, tx, id)
		return struct {
			Disposition string `json:"disposition"`
		}{disposition}, err
	case "pending.complete":
		return struct{}{}, completePendingSSHCredential(ctx, tx, id)
	case "advanceUpdatedAt":
		now := sshCredentialTimestamp()
		result, err := tx.ExecContext(ctx, "UPDATE ssh_credentials SET updated_at=? WHERE id=? AND updated_at<? AND id IN (SELECT c.id FROM ssh_credentials c WHERE c.id=? AND "+validSSHCredentialMetadata+")", now, id, now, id)
		if err != nil {
			return nil, err
		}
		count, err := result.RowsAffected()
		if err == nil && count != 1 {
			err = errSSHCredentialMetadata
		}
		return struct{}{}, err
	default:
		return nil, errInvalidCredentialRequest
	}
}

func hasPendingSSHCredential(ctx context.Context, tx *sql.Tx, id string) (bool, error) {
	var exists bool
	err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM ssh_credential_pending_deletions WHERE credential_id=?)", id).Scan(&exists)
	return exists, err
}

func hasSSHCredentialLinks(ctx context.Context, tx *sql.Tx, id string) (bool, error) {
	var exists bool
	err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM ssh_profile_credential_links WHERE credential_id=?)", id).Scan(&exists)
	return exists, err
}

func preparePendingSSHCredential(ctx context.Context, tx *sql.Tx, id string) (string, error) {
	pending, err := hasPendingSSHCredential(ctx, tx, id)
	if err != nil || !pending {
		return "missing", err
	}
	linked, err := hasSSHCredentialLinks(ctx, tx, id)
	if err != nil {
		return "", err
	}
	if linked {
		return "preserveReferencedItem", discardPendingSSHCredential(ctx, tx, id)
	}
	return "deleteItem", nil
}

func completePendingSSHCredential(ctx context.Context, tx *sql.Tx, id string) error {
	if _, err := tx.ExecContext(ctx, `DELETE FROM ssh_credentials WHERE id=?
		AND EXISTS(SELECT 1 FROM ssh_credential_pending_deletions WHERE credential_id=?)
		AND NOT EXISTS(SELECT 1 FROM ssh_profile_credential_links WHERE credential_id=?)`, id, id, id); err != nil {
		return err
	}
	return discardPendingSSHCredential(ctx, tx, id)
}

func recordPendingSSHCredential(ctx context.Context, tx *sql.Tx, id string, now float64) error {
	_, err := tx.ExecContext(ctx, "INSERT INTO ssh_credential_pending_deletions(credential_id,created_at) VALUES(?,?) ON CONFLICT(credential_id) DO NOTHING", id, now)
	return err
}

func discardPendingSSHCredential(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, "DELETE FROM ssh_credential_pending_deletions WHERE credential_id=?", id)
	return err
}

const sshCredentialPendingProjection = `SELECT ` +
	`CASE WHEN typeof(created_at) IN ('real','integer') THEN CAST(created_at AS REAL) END,` +
	`CASE WHEN typeof(credential_id)='text' AND length(CAST(credential_id AS BLOB))=36 THEN credential_id END
	FROM ssh_credential_pending_deletions`

func (c *sshCredentialCursor) valid() bool {
	return sshprofile.Finite(c.CreatedAt) && hostapi.ValidUUID(c.CredentialID.RawValue)
}

func pendingSSHCredentialUpperBound(ctx context.Context, tx *sql.Tx) (*sshCredentialCursor, error) {
	var cursor sshCredentialCursor
	err := tx.QueryRowContext(ctx, sshCredentialPendingProjection+" ORDER BY created_at DESC, credential_id DESC LIMIT 1").Scan(&cursor.CreatedAt, &cursor.CredentialID.RawValue)
	if err == sql.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if !cursor.valid() {
		return nil, errSSHCredentialMetadata
	}
	return &cursor, nil
}

func pendingSSHCredentialPage(ctx context.Context, tx *sql.Tx, after *sshCredentialCursor, through sshCredentialCursor) (any, error) {
	query := sshCredentialPendingProjection + " WHERE (created_at, credential_id) <= (?, ?)"
	args := []any{through.CreatedAt, through.CredentialID.RawValue}
	if after != nil {
		query += " AND (created_at, credential_id) > (?, ?)"
		args = append(args, after.CreatedAt, after.CredentialID.RawValue)
	}
	rows, err := tx.QueryContext(ctx, query+" ORDER BY created_at, credential_id LIMIT 3", args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	reply := struct {
		Work sshCredentialCleanupWork `json:"work"`
		Next *sshCredentialCursor     `json:"nextCursor"`
	}{Work: sshCredentialCleanupWork{CredentialIDs: []sshprofile.CredentialID{}}}
	for rows.Next() {
		var cursor sshCredentialCursor
		if err := rows.Scan(&cursor.CreatedAt, &cursor.CredentialID.RawValue); err != nil {
			return nil, err
		}
		if !cursor.valid() {
			return nil, errSSHCredentialMetadata
		}
		reply.Work.CredentialIDs = append(reply.Work.CredentialIDs, cursor.CredentialID)
		reply.Next = &cursor
	}
	return reply, rows.Err()
}
