package main

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"errors"
	"hash"
	"math"
	"strconv"
)

var sshFingerprintParentColumns = []string{"id", "profile_revision", "display_name", "address", "username", "port", "authentication_mode", "identities_only", "add_keys_to_agent", "permit_local_command", "local_command", "proxy_command", "connect_timeout", "strict_host_key_checking", "user_known_hosts_file", "log_level", "is_favorite", "source_id", "source_host_selector", "source_declaration_start_line", "source_declaration_end_line", "source_kind", "source_importer_version", "created_at", "updated_at", "last_successful_connection_at", "last_launch_attempt_at"}
var sshFingerprintChildren = []struct {
	table   string
	columns []string
	order   string
}{
	{"ssh_profile_identity_files", []string{"profile_id", "position", "path"}, "position,rowid"},
	{"ssh_profile_tags", []string{"profile_id", "position", "tag"}, "position,rowid"},
	{"ssh_profile_credential_links", []string{"profile_id", "purpose", "credential_id"}, "purpose,rowid"},
	{"ssh_profile_credential_links_legacy_invalid", []string{"profile_id", "position", "credential_id"}, "position,rowid"},
	{"ssh_profile_set_env", []string{"profile_id", "position", "name", "value"}, "position,rowid"},
	{"ssh_profile_provenance_spans", []string{"profile_id", "position", "source_id", "start_line", "end_line"}, "position,rowid"},
}

type sshFingerprint struct {
	ctx  context.Context
	tx   *sql.Tx
	hash hash.Hash
}

func (f *sshFingerprint) append(data []byte) {
	f.hash.Write([]byte(strconv.Itoa(len(data)) + ":"))
	f.hash.Write(data)
}
func (f *sshFingerprint) text(value string) { f.append([]byte(value)) }

// Chunk framing and ordering deliberately match SSHProfileExactFingerprint.
// Tokens cover malformed fields and every child, without loading large values.
func exactSSHProfileFingerprint(ctx context.Context, tx *sql.Tx, id string) (*string, error) {
	var exists bool
	if err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM ssh_profiles WHERE id=?)", id).Scan(&exists); err != nil {
		return nil, err
	}
	if !exists {
		return nil, nil
	}
	f := sshFingerprint{ctx, tx, sha256.New()}
	if err := f.row("ssh_profiles", "id=?", id, sshFingerprintParentColumns); err != nil {
		return nil, err
	}
	for _, child := range sshFingerprintChildren {
		f.text(child.table)
		rows, err := tx.QueryContext(ctx, "SELECT rowid FROM "+child.table+" WHERE profile_id=? ORDER BY "+child.order, id)
		if err != nil {
			return nil, err
		}
		count := 0
		for rows.Next() {
			var rowID int64
			if err = rows.Scan(&rowID); err != nil {
				rows.Close()
				return nil, err
			}
			f.text("row")
			if err = f.row(child.table, "rowid=?", rowID, child.columns); err != nil {
				rows.Close()
				return nil, err
			}
			count++
		}
		err = rows.Err()
		rows.Close()
		if err != nil {
			return nil, err
		}
		f.text("count")
		f.text(strconv.Itoa(count))
	}
	value := base64.StdEncoding.EncodeToString(f.hash.Sum(nil))
	return &value, nil
}
func (f *sshFingerprint) row(table, predicate string, key any, columns []string) error {
	for _, column := range columns {
		f.text(column)
		var storage string
		var length sql.NullInt64
		suffix := " FROM " + table + " WHERE " + predicate
		if err := f.tx.QueryRowContext(f.ctx, "SELECT typeof("+column+"),length(CAST("+column+" AS BLOB))"+suffix, key).Scan(&storage, &length); err != nil {
			return err
		}
		f.text(storage)
		count := int64(-1)
		if length.Valid {
			count = length.Int64
		}
		f.text(strconv.FormatInt(count, 10))
		switch storage {
		case "null":
			continue
		case "integer":
			var value int64
			if err := f.tx.QueryRowContext(f.ctx, "SELECT "+column+suffix, key).Scan(&value); err != nil {
				return err
			}
			f.text(strconv.FormatInt(value, 10))
		case "real":
			var value float64
			if err := f.tx.QueryRowContext(f.ctx, "SELECT "+column+suffix, key).Scan(&value); err != nil {
				return err
			}
			f.text(strconv.FormatUint(math.Float64bits(value), 10))
		case "text", "blob":
			if !length.Valid {
				return errors.New("invalid_fingerprint_length")
			}
			for offset := int64(1); offset <= count; {
				var chunk []byte
				if err := f.tx.QueryRowContext(f.ctx, "SELECT substr(CAST("+column+" AS BLOB),?,?)"+suffix, offset, 4096, key).Scan(&chunk); err != nil {
					return err
				}
				if len(chunk) == 0 {
					return errors.New("incomplete_fingerprint")
				}
				f.append(chunk)
				offset += int64(len(chunk))
			}
		default:
			return errors.New("invalid_fingerprint_storage")
		}
	}
	return nil
}
