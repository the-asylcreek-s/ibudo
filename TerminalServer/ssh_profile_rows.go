package main

import (
	"context"
	"database/sql"
	"fmt"
	"golang.org/x/text/encoding/unicode"
	"strings"

	"ibudo-terminal-server/internal/hostapi"
)

const foundationEpochOffset = 978307200

type sshProfileTextColumn struct {
	name     string
	bytes    int
	nullable bool
	reason   string
}

var sshProfileTextColumns = []sshProfileTextColumn{
	{"id", 36, false, "invalid_source_identity"},
	{"display_name", 1024, false, "value_too_long"},
	{"address", 4096, false, "value_too_long"},
	{"username", 1024, true, "invalid_username"},
	{"authentication_mode", 64, false, "invalid_authentication_mode"},
	{"identities_only", 64, true, "invalid_supported_option"},
	{"add_keys_to_agent", 64, true, "invalid_supported_option"},
	{"permit_local_command", 64, true, "invalid_supported_option"},
	{"local_command", 32768, true, "invalid_local_command_policy"},
	{"proxy_command", 32768, true, "invalid_supported_option"},
	{"strict_host_key_checking", 64, true, "invalid_supported_option"},
	{"user_known_hosts_file", 16384, true, "invalid_supported_option"},
	{"log_level", 64, true, "invalid_supported_option"},
	{"source_id", 4096, true, "invalid_source_provenance"},
	{"source_host_selector", 4096, true, "invalid_source_provenance"},
	{"source_kind", 64, true, "invalid_source_provenance"},
}

func sshProfileProjection() string {
	columns := []string{"rowid", "profile_revision", "port", "is_favorite", "source_declaration_start_line", "source_declaration_end_line", "source_importer_version", "created_at", "updated_at", "last_successful_connection_at", "last_launch_attempt_at", "connect_timeout"}
	for _, column := range sshProfileTextColumns {
		valid := fmt.Sprintf("typeof(%s)='text' AND length(CAST(%s AS BLOB))<=%d", column.name, column.name, column.bytes)
		columns = append(columns, fmt.Sprintf("CASE WHEN %s THEN %s ELSE NULL END AS %s", valid, column.name, column.name))
		if column.nullable {
			valid = "(" + valid + ") OR " + column.name + " IS NULL"
		}
		columns = append(columns, "("+valid+") AS "+column.name+"__valid")
	}
	return strings.Join(columns, ",")
}

type sshRow map[string]any

func readSSHRows(ctx context.Context, tx *sql.Tx, query string, args ...any) ([]sshRow, error) {
	rows, err := tx.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	columns, err := rows.Columns()
	if err != nil {
		return nil, err
	}
	result := []sshRow{}
	for rows.Next() {
		values := make([]any, len(columns))
		pointers := make([]any, len(columns))
		for i := range values {
			pointers[i] = &values[i]
		}
		if err = rows.Scan(pointers...); err != nil {
			return nil, err
		}
		row := sshRow{}
		for i, name := range columns {
			row[name] = values[i]
		}
		result = append(result, row)
	}
	return result, rows.Err()
}
func (r sshRow) rawText(key string) string { value, _ := r[key].(string); return value }

// GRDB repairs malformed UTF-8 when SQLite TEXT is read as a String. Recovery
// scalar readers use rawText because their native path decodes Data strictly.
func (r sshRow) text(key string) string {
	value, _ := unicode.UTF8.NewDecoder().String(r.rawText(key))
	return value
}
func (r sshRow) optionalText(key string) *string {
	value, ok := r[key].(string)
	if !ok {
		return nil
	}
	value, _ = unicode.UTF8.NewDecoder().String(value)
	return &value
}
func (r sshRow) integer(key string) (int64, bool) { value, ok := r[key].(int64); return value, ok }
func (r sshRow) number(key string) (float64, bool) {
	switch value := r[key].(type) {
	case int64:
		return float64(value), true
	case float64:
		return value, true
	}
	return 0, false
}
func (r sshRow) date(key string) *float64 {
	value, ok := r.number(key)
	if !ok {
		return nil
	}
	value -= foundationEpochOffset
	return &value
}

type sshProfileReadResult struct {
	Valid *struct {
		Value sshProfile `json:"_0"`
	} `json:"valid,omitempty"`
	Invalid *struct {
		Value sshInvalidProfile `json:"_0"`
	} `json:"invalid,omitempty"`
}
type sshInvalidProfile struct {
	ProfileID   *string  `json:"profileID,omitempty"`
	ReasonCodes []string `json:"reasonCodes"`
}

func invalidSSHProfile(id, reason string) sshProfileReadResult {
	invalid := sshInvalidProfile{ReasonCodes: []string{reason}}
	if hostapi.ValidUUID(id) {
		canonical := strings.ToUpper(id)
		invalid.ProfileID = &canonical
	}
	return sshProfileReadResult{Invalid: &struct {
		Value sshInvalidProfile `json:"_0"`
	}{invalid}}
}

func decodeSSHProfile(ctx context.Context, tx *sql.Tx, row sshRow, listing bool) (sshProfileReadResult, error) {
	id := row.text("id")
	if !hostapi.ValidUUID(id) {
		return invalidSSHProfile(id, "invalid_source_identity"), nil
	}
	for _, column := range sshProfileTextColumns {
		if valid, _ := row.integer(column.name + "__valid"); valid != 1 {
			return invalidSSHProfile(id, column.reason), nil
		}
	}
	if reason := parentSSHStorageReason(row); reason != "" {
		return invalidSSHProfile(id, reason), nil
	}
	revision, ok := row.integer("profile_revision")
	if !ok {
		return invalidSSHProfile(id, "invalid_revision"), nil
	}
	p := sshProfile{ID: strings.ToUpper(id), Revision: uint64(revision), DisplayName: row.text("display_name"), Address: row.text("address"), Username: row.optionalText("username"), AuthenticationMode: row.text("authentication_mode"), IdentityFiles: []sshIdentityFile{}, Tags: []string{}, CredentialLinks: []sshCredentialLink{}}
	if row["port"] != nil {
		port, ok := row.integer("port")
		if !ok {
			return invalidSSHProfile(id, "invalid_port"), nil
		}
		value := uint16(port)
		if port < 1 || port > 65535 {
			value = 0
		}
		p.Port = &value
	}
	favorite, ok := row.integer("is_favorite")
	if !ok || (favorite != 0 && favorite != 1) {
		return invalidSSHProfile(id, "invalid_supported_option"), nil
	}
	p.Favorite = favorite == 1
	for _, key := range []string{"source_declaration_start_line", "source_declaration_end_line", "source_importer_version"} {
		if row[key] != nil {
			if _, ok := row.integer(key); !ok {
				return invalidSSHProfile(id, "invalid_source_provenance"), nil
			}
		}
	}
	for _, key := range []string{"created_at", "updated_at", "last_successful_connection_at", "last_launch_attempt_at"} {
		if row[key] == nil && (key == "last_successful_connection_at" || key == "last_launch_attempt_at") {
			continue
		}
		if _, ok := row.number(key); !ok {
			return invalidSSHProfile(id, "invalid_timestamp_order"), nil
		}
	}
	p.CreatedAt = *row.date("created_at")
	p.UpdatedAt = *row.date("updated_at")
	p.LastSuccessfulConnectionAt = row.date("last_successful_connection_at")
	p.LastLaunchAttemptAt = row.date("last_launch_attempt_at")
	p.Options = sshProfileOptions{IdentitiesOnly: row.optionalText("identities_only"), AddKeysToAgent: row.optionalText("add_keys_to_agent"), PermitLocalCommand: row.optionalText("permit_local_command"), LocalCommand: row.optionalText("local_command"), ProxyCommand: row.optionalText("proxy_command"), StrictHostKeyChecking: row.optionalText("strict_host_key_checking"), UserKnownHostsFile: row.optionalText("user_known_hosts_file"), LogLevel: row.optionalText("log_level"), SetEnv: []sshEnvironmentAssignment{}}
	if row["connect_timeout"] != nil {
		timeout, ok := row.integer("connect_timeout")
		if !ok {
			return invalidSSHProfile(id, "invalid_supported_option"), nil
		}
		value := uint32(timeout)
		if timeout < 0 || timeout > 3600 {
			value = ^uint32(0)
		}
		p.Options.ConnectTimeout = &value
	}
	reason, err := readSSHProfileChildren(ctx, tx, id, &p, listing)
	if err != nil {
		return sshProfileReadResult{}, err
	}
	if reason != "" {
		return invalidSSHProfile(id, reason), nil
	}
	// Native row decoding validates nested values before the profile initializer.
	if reason = validateSSHOptions(p.Options); reason != "" {
		return invalidSSHProfile(id, reason), nil
	}
	if revision < 0 {
		return invalidSSHProfile(id, "invalid_revision"), nil
	}
	if p.Port != nil && *p.Port == 0 {
		return invalidSSHProfile(id, "invalid_port"), nil
	}
	if p.AuthenticationMode != "agent_or_default" && p.AuthenticationMode != "identity_file" && p.AuthenticationMode != "interactive" {
		return invalidSSHProfile(id, "invalid_authentication_mode"), nil
	}
	for _, identity := range p.IdentityFiles {
		if !sshNonemptyText(string(identity), 4096) {
			return invalidSSHProfile(id, "invalid_identity_file_path"), nil
		}
	}
	for _, link := range p.CredentialLinks {
		if !hostapi.ValidUUID(link.CredentialID.RawValue) || !sshEnum(&link.Purpose, "login_password", "private_key_passphrase", "administrator_password") {
			return invalidSSHProfile(id, "invalid_credential_link"), nil
		}
	}
	if reason = readSSHProvenance(row, &p); reason != "" {
		return invalidSSHProfile(id, reason), nil
	}
	if p.Provenance != nil {
		if reason = validateSSHProvenance(*p.Provenance); reason != "" {
			return invalidSSHProfile(id, reason), nil
		}
	}
	if reason = validateSSHProfile(p); reason != "" {
		return invalidSSHProfile(id, reason), nil
	}
	return sshProfileReadResult{Valid: &struct {
		Value sshProfile `json:"_0"`
	}{p}}, nil
}

// Match the native codec's phases: parent storage classes, child structure,
// nested value construction, then the profile's cross-field invariants.
func parentSSHStorageReason(row sshRow) string {
	if _, ok := row.integer("profile_revision"); !ok {
		return "invalid_revision"
	}
	if row["port"] != nil {
		if _, ok := row.integer("port"); !ok {
			return "invalid_port"
		}
	}
	favorite, ok := row.integer("is_favorite")
	if !ok || (favorite != 0 && favorite != 1) {
		return "invalid_supported_option"
	}
	for _, key := range []string{"source_declaration_start_line", "source_declaration_end_line", "source_importer_version"} {
		if row[key] != nil {
			if _, ok := row.integer(key); !ok {
				return "invalid_source_provenance"
			}
		}
	}
	for _, key := range []string{"created_at", "updated_at"} {
		if _, ok := row.number(key); !ok {
			return "invalid_timestamp_order"
		}
	}
	if row["connect_timeout"] != nil {
		if _, ok := row.integer("connect_timeout"); !ok {
			return "invalid_supported_option"
		}
	}
	for _, key := range []string{"last_successful_connection_at", "last_launch_attempt_at"} {
		if row[key] != nil {
			if _, ok := row.number(key); !ok {
				return "invalid_timestamp_order"
			}
		}
	}
	return ""
}
