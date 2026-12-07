package main

import (
	"context"
	"database/sql"
	"errors"
	"strings"
	"unicode/utf8"

	"ibudo-terminal-server/internal/hostapi"
)

type sshRecoveryMarker struct {
	Field       string   `json:"field"`
	Disposition string   `json:"disposition"`
	Reasons     []string `json:"reasonCodes"`
}
type sshRecoveryValues struct {
	DisplayName           *string                     `json:"displayName,omitempty"`
	Address               *string                     `json:"address,omitempty"`
	Username              *string                     `json:"username,omitempty"`
	Port                  *uint16                     `json:"port,omitempty"`
	IdentityFiles         *[]string                   `json:"identityFilePaths,omitempty"`
	Tags                  *[]string                   `json:"tags,omitempty"`
	Favorite              *bool                       `json:"isFavorite,omitempty"`
	IdentitiesOnly        *string                     `json:"identitiesOnly,omitempty"`
	AddKeysToAgent        *string                     `json:"addKeysToAgent,omitempty"`
	SetEnv                *[]sshEnvironmentAssignment `json:"setEnv,omitempty"`
	PermitLocalCommand    *string                     `json:"permitLocalCommand,omitempty"`
	LocalCommand          *string                     `json:"localCommand,omitempty"`
	ProxyCommand          *string                     `json:"proxyCommand,omitempty"`
	ConnectTimeout        *uint32                     `json:"connectTimeout,omitempty"`
	StrictHostKeyChecking *string                     `json:"strictHostKeyChecking,omitempty"`
	UserKnownHostsFile    *string                     `json:"userKnownHostsFile,omitempty"`
	LogLevel              *string                     `json:"logLevel,omitempty"`
	Markers               []sshRecoveryMarker         `json:"fieldMarkers"`
}
type sshRecoveryCandidate struct {
	Outcome    string               `json:"outcome"`
	Values     *sshRecoveryValues   `json:"values,omitempty"`
	Provenance *sshSourceProvenance `json:"sourceProvenance,omitempty"`
	preserved  *sshProfile
}

var errSSHUnsafeRecovery = errors.New("unsafe_recovery_values")

func (v *sshRecoveryValues) mark(field, disposition, reason string) {
	for _, marker := range v.Markers {
		if marker.Field == field {
			return
		}
	}
	v.Markers = append(v.Markers, sshRecoveryMarker{field, disposition, []string{reason}})
}
func (v *sshRecoveryValues) unavailable(field, reason string) { v.mark(field, "unavailable", reason) }

func readSSHRecoveryCandidate(ctx context.Context, tx *sql.Tx, id string) (sshRecoveryCandidate, error) {
	unavailable := sshRecoveryCandidate{Outcome: "unavailable"}
	if err := hostapi.UUIDFieldProblem("id", id); err != nil {
		return unavailable, err
	}
	id = strings.ToUpper(id)
	projection := sshProfileProjection()
	for _, column := range sshProfileTextColumns {
		projection += ",typeof(" + column.name + ") AS " + column.name + "__type,length(CAST(" + column.name + " AS BLOB)) AS " + column.name + "__bytes"
	}
	rows, err := readSSHRows(ctx, tx, "SELECT "+projection+" FROM ssh_profiles WHERE id=?", id)
	if err != nil {
		return unavailable, err
	}
	if len(rows) == 0 {
		return sshRecoveryCandidate{Outcome: "missing"}, nil
	}
	row := rows[0]
	current, err := decodeSSHProfile(ctx, tx, row, false)
	if err != nil {
		return unavailable, err
	}
	preserved, err := readSSHPreservedValues(ctx, tx, id, row)
	if errors.Is(err, errSSHUnsafeRecovery) {
		return unavailable, nil
	}
	if err != nil {
		return unavailable, err
	}
	values := sshRecoveryValues{Markers: []sshRecoveryMarker{}}
	text := func(column, field, reason string, required bool, target **string) {
		if row.text(column+"__type") == "null" {
			if required {
				values.unavailable(field, reason)
			}
			return
		}
		if row.text(column+"__type") != "text" {
			values.unavailable(field, reason)
			return
		}
		valid, _ := row.integer(column + "__valid")
		if valid != 1 {
			values.unavailable(field, "value_too_long")
			return
		}
		value := row.rawText(column)
		if strings.ContainsRune(value, 0) || !utf8.ValidString(value) {
			values.unavailable(field, reason)
			return
		}
		*target = &value
	}
	text("display_name", "display_name", "empty_display_name", true, &values.DisplayName)
	text("address", "address", "empty_address", true, &values.Address)
	text("username", "username", "invalid_username", false, &values.Username)
	if row["port"] != nil {
		port, ok := row.integer("port")
		if !ok || port < 1 || port > 65535 {
			values.unavailable("port", "invalid_port")
		} else {
			value := uint16(port)
			values.Port = &value
		}
	}
	values.IdentityFiles, err = recoverySSHStrings(ctx, tx, id, "ssh_profile_identity_files", "path", 16384, "identity_file_paths", "invalid_identity_file_path", &values)
	if err != nil {
		return unavailable, recoverySSHError(err)
	}
	values.Tags, err = recoverySSHStrings(ctx, tx, id, "ssh_profile_tags", "tag", 1024, "tags", "value_too_long", &values)
	if err != nil {
		return unavailable, recoverySSHError(err)
	}
	if favorite, ok := row.integer("is_favorite"); !ok || (favorite != 0 && favorite != 1) {
		values.unavailable("is_favorite", "invalid_supported_option")
	} else {
		value := favorite == 1
		values.Favorite = &value
	}
	enum := func(column string, target **string, allowed ...string) {
		if row.text(column+"__type") == "null" {
			return
		}
		value := row.optionalText(column)
		if value == nil || !sshEnum(value, allowed...) {
			values.unavailable(column, "invalid_supported_option")
			return
		}
		*target = value
	}
	enum("identities_only", &values.IdentitiesOnly, "yes", "no")
	enum("add_keys_to_agent", &values.AddKeysToAgent, "yes", "no", "ask", "confirm")
	values.SetEnv, err = recoverySSHEnvironment(ctx, tx, id, &values)
	if err != nil {
		return unavailable, recoverySSHError(err)
	}
	enum("permit_local_command", &values.PermitLocalCommand, "yes", "no")
	text("local_command", "local_command", "invalid_local_command_policy", false, &values.LocalCommand)
	text("proxy_command", "proxy_command", "invalid_supported_option", false, &values.ProxyCommand)
	if row["connect_timeout"] != nil {
		timeout, ok := row.integer("connect_timeout")
		if !ok || timeout < 0 || timeout > 3600 {
			values.unavailable("connect_timeout", "invalid_supported_option")
		} else {
			value := uint32(timeout)
			values.ConnectTimeout = &value
		}
	}
	enum("strict_host_key_checking", &values.StrictHostKeyChecking, "yes", "no", "ask", "accept-new", "off")
	text("user_known_hosts_file", "user_known_hosts_file", "invalid_supported_option", false, &values.UserKnownHostsFile)
	enum("log_level", &values.LogLevel, "quiet", "fatal", "error", "info", "verbose", "debug", "debug1", "debug2", "debug3")
	auth := row.optionalText("authentication_mode")
	if auth == nil || !sshEnum(auth, "agent_or_default", "identity_file", "interactive") {
		found := false
		for i := range values.Markers {
			if values.Markers[i].Field == "identity_file_paths" {
				values.Markers[i].Reasons = append(values.Markers[i].Reasons, "invalid_authentication_mode")
				found = true
				break
			}
		}
		if !found {
			values.mark("identity_file_paths", "invalid_value_available", "invalid_authentication_mode")
		}
	}
	if current.Valid != nil && len(values.Markers) == 0 {
		return sshRecoveryCandidate{Outcome: "valid"}, nil
	}
	values.classify()
	count := 0
	for _, marker := range values.Markers {
		count += len(marker.Reasons)
	}
	if len(values.Markers) > 16 || count > 16 {
		return unavailable, nil
	}
	return sshRecoveryCandidate{Outcome: "available", Values: &values, Provenance: preserved.Provenance, preserved: &preserved}, nil
}
func recoverySSHError(err error) error {
	if errors.Is(err, errSSHUnsafeRecovery) {
		return nil
	}
	return err
}

func readSSHPreservedValues(ctx context.Context, tx *sql.Tx, id string, row sshRow) (sshProfile, error) {
	p := sshProfile{ID: id, DisplayName: "preserved", Address: "preserved", AuthenticationMode: "agent_or_default", IdentityFiles: []sshIdentityFile{}, CredentialLinks: []sshCredentialLink{}, Tags: []string{}, Options: sshProfileOptions{SetEnv: []sshEnvironmentAssignment{}}}
	revision, ok := row.integer("profile_revision")
	if !ok || revision < 1 {
		return p, errSSHUnsafeRecovery
	}
	p.Revision = uint64(revision)
	for _, column := range []string{"created_at", "updated_at", "last_successful_connection_at", "last_launch_attempt_at"} {
		if row[column] == nil && (column == "last_successful_connection_at" || column == "last_launch_attempt_at") {
			continue
		}
		value, ok := row.number(column)
		if !ok || !sshFinite(value) {
			return p, errSSHUnsafeRecovery
		}
	}
	p.CreatedAt = *row.date("created_at")
	p.UpdatedAt = *row.date("updated_at")
	p.LastSuccessfulConnectionAt = row.date("last_successful_connection_at")
	p.LastLaunchAttemptAt = row.date("last_launch_attempt_at")
	if reason, err := readSSHCredentialChildren(ctx, tx, id, &p, 256); err != nil {
		return p, err
	} else if reason != "" {
		return p, errSSHUnsafeRecovery
	}
	for _, column := range []string{"source_id", "source_host_selector", "source_kind"} {
		if valid, _ := row.integer(column + "__valid"); valid != 1 {
			return p, errSSHUnsafeRecovery
		}
	}
	if reason, err := readSSHProvenanceChildren(ctx, tx, id, &p, 256, false); err != nil {
		return p, err
	} else if reason != "" {
		return p, errSSHUnsafeRecovery
	}
	if reason := readSSHProvenance(row, &p); reason != "" {
		return p, errSSHUnsafeRecovery
	}
	if reason := validateSSHProfile(p); reason != "" {
		return p, errSSHUnsafeRecovery
	}
	return p, nil
}
