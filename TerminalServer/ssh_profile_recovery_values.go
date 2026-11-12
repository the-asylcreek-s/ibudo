package main

import (
	"context"
	"database/sql"
	"strings"
	"unicode/utf8"
)

func recoverySSHStrings(ctx context.Context, tx *sql.Tx, id, table, column string, bytes int, field, reason string, values *sshRecoveryValues) (*[]string, error) {
	rows, err := readSSHRows(ctx, tx, "SELECT position,"+sshBoundedText(column, bytes)+" FROM "+table+" WHERE profile_id=? ORDER BY position,rowid LIMIT 257", id)
	if err != nil {
		return nil, err
	}
	if len(rows) > 256 {
		values.unavailable(field, "too_many_values")
		return nil, nil
	}
	for _, row := range rows {
		if _, ok := row.integer("position"); !ok {
			return nil, errSSHUnsafeRecovery
		}
	}
	result := []string{}
	for _, row := range rows {
		value := row.optionalText(column)
		if value == nil || strings.ContainsRune(*value, 0) || !utf8.ValidString(*value) {
			values.unavailable(field, reason)
			return nil, nil
		}
		result = append(result, *value)
	}
	return &result, nil
}

func recoverySSHEnvironment(ctx context.Context, tx *sql.Tx, id string, values *sshRecoveryValues) (*[]sshEnvironmentAssignment, error) {
	rows, err := readSSHRows(ctx, tx, "SELECT position,"+sshBoundedText("name", 1024)+","+sshBoundedText("value", 16384)+" FROM ssh_profile_set_env WHERE profile_id=? ORDER BY position,rowid LIMIT 257", id)
	if err != nil {
		return nil, err
	}
	if len(rows) > 256 {
		values.unavailable("set_env", "too_many_values")
		return nil, nil
	}
	for _, row := range rows {
		if _, ok := row.integer("position"); !ok {
			return nil, errSSHUnsafeRecovery
		}
	}
	result := []sshEnvironmentAssignment{}
	for _, row := range rows {
		name, value := row.optionalText("name"), row.optionalText("value")
		if name == nil || value == nil || strings.ContainsRune(*name, 0) || strings.ContainsRune(*value, 0) || !utf8.ValidString(*name) || !utf8.ValidString(*value) {
			values.unavailable("set_env", "invalid_environment_assignment")
			return nil, nil
		}
		if !sshText(*name, 256) || !sshText(*value, 4096) || strings.ContainsFunc(*name, sshControl) {
			return nil, errSSHUnsafeRecovery
		}
		result = append(result, sshEnvironmentAssignment{*name, *value})
	}
	return &result, nil
}

func (v *sshRecoveryValues) replaceUnavailable(field, reason string) {
	kept := v.Markers[:0]
	for _, marker := range v.Markers {
		if marker.Field != field {
			kept = append(kept, marker)
		}
	}
	v.Markers = kept
	v.unavailable(field, reason)
}
func (v *sshRecoveryValues) classify() {
	classifyText := func(value *string, field, reason string, valid func(string) bool) {
		if value != nil && !valid(*value) {
			v.mark(field, "invalid_value_available", reason)
		}
	}
	classifyStrings := func(values *[]string, field, reason string, valid func(string) bool) {
		if values == nil {
			return
		}
		for _, value := range *values {
			if !valid(value) {
				v.mark(field, "invalid_value_available", reason)
				return
			}
		}
	}
	nonempty := func(s string) bool { return sshTrimSpace(s) != "" }
	classifyText(v.DisplayName, "display_name", "empty_display_name", nonempty)
	classifyText(v.Address, "address", "empty_address", func(s string) bool { return nonempty(s) && sshTrimSpace(s) == s && !strings.HasPrefix(s, "-") })
	classifyText(v.Username, "username", "invalid_username", func(s string) bool {
		return s != "" && sshTrimSpace(s) == s && !strings.ContainsFunc(s, func(r rune) bool { return sshWhitespace(r) || sshControl(r) })
	})
	classifyStrings(v.IdentityFiles, "identity_file_paths", "invalid_identity_file_path", func(s string) bool { return nonempty(s) && !strings.ContainsRune(s, 0) })
	classifyStrings(v.Tags, "tags", "value_too_long", func(s string) bool { return s != "" && sshTrimSpace(s) == s && !strings.ContainsFunc(s, sshControl) })
	if v.SetEnv != nil && validateSSHOptions(sshProfileOptions{SetEnv: *v.SetEnv}) != "" {
		v.mark("set_env", "invalid_value_available", "invalid_environment_assignment")
	}
	classifyText(v.LocalCommand, "local_command", "invalid_local_command_policy", func(s string) bool {
		return v.PermitLocalCommand != nil && *v.PermitLocalCommand == "yes" && nonempty(s) && !strings.ContainsRune(s, 0)
	})
	classifyText(v.ProxyCommand, "proxy_command", "invalid_supported_option", func(s string) bool { return sshCleanText(s, 8192) })
	classifyText(v.UserKnownHostsFile, "user_known_hosts_file", "invalid_supported_option", func(s string) bool { return sshCleanText(s, 4096) })
	safeText := func(value **string, field, reason string, limit int, controls bool) {
		if *value == nil {
			return
		}
		if !sshText(**value, limit) {
			v.replaceUnavailable(field, "value_too_long")
			*value = nil
			return
		}
		if strings.ContainsRune(**value, 0) || (controls && strings.ContainsFunc(**value, sshControl)) {
			v.replaceUnavailable(field, reason)
			*value = nil
		}
	}
	safeStrings := func(values **[]string, field, reason string, limit int) {
		if *values == nil {
			return
		}
		for _, value := range **values {
			if !sshText(value, limit) {
				v.replaceUnavailable(field, "value_too_long")
				*values = nil
				return
			}
		}
		for _, value := range **values {
			if strings.ContainsFunc(value, sshControl) {
				v.replaceUnavailable(field, reason)
				*values = nil
				return
			}
		}
	}
	// Preserve the native final sanitization order, including marker replacement.
	safeText(&v.DisplayName, "display_name", "empty_display_name", 256, true)
	safeText(&v.Address, "address", "empty_address", 1024, true)
	safeText(&v.Username, "username", "invalid_username", 256, true)
	safeStrings(&v.IdentityFiles, "identity_file_paths", "invalid_identity_file_path", 4096)
	safeStrings(&v.Tags, "tags", "value_too_long", 256)
	safeText(&v.LocalCommand, "local_command", "invalid_local_command_policy", 8192, false)
	safeText(&v.ProxyCommand, "proxy_command", "invalid_supported_option", 8192, true)
	safeText(&v.UserKnownHostsFile, "user_known_hosts_file", "invalid_supported_option", 4096, true)
}
