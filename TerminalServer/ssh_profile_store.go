package main

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
)

func listSSHProfiles(ctx context.Context, db *sql.DB) ([]sshProfileReadResult, error) {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer tx.Rollback()
	rows, err := readSSHRows(ctx, tx, "SELECT "+sshProfileProjection()+" FROM ssh_profiles ORDER BY rowid LIMIT 10001")
	if err != nil {
		return nil, err
	}
	if len(rows) > 10000 {
		return nil, errors.New("too_large")
	}
	result := make([]sshProfileReadResult, 0, len(rows))
	for _, row := range rows {
		profile, err := decodeSSHProfile(ctx, tx, row, true)
		if err != nil {
			return nil, err
		}
		result = append(result, profile)
	}
	return result, tx.Commit()
}

func readSSHProfile(ctx context.Context, tx *sql.Tx, id string) (*sshProfileReadResult, error) {
	if err := hostapi.UUIDFieldProblem("id", id); err != nil {
		return nil, err
	}
	id = strings.ToUpper(id)
	rows, err := readSSHRows(ctx, tx, "SELECT "+sshProfileProjection()+" FROM ssh_profiles WHERE id=?", id)
	if err != nil {
		return nil, err
	}
	if len(rows) == 0 {
		return nil, nil
	}
	result, err := decodeSSHProfile(ctx, tx, rows[0], false)
	return &result, err
}
