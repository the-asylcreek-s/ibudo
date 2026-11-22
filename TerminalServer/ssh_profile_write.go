package main

import (
	"context"
	"database/sql"
	"strings"
)

func writeSSHProfile(ctx context.Context, tx *sql.Tx, p sshProfile, insert bool) error {
	columns := []string{"profile_revision", "display_name", "address", "username", "port", "authentication_mode", "identities_only", "add_keys_to_agent", "permit_local_command", "local_command", "proxy_command", "connect_timeout", "strict_host_key_checking", "user_known_hosts_file", "log_level", "is_favorite", "updated_at"}
	o := p.Options
	values := []any{p.Revision, p.DisplayName, p.Address, p.Username, p.Port, p.AuthenticationMode, o.IdentitiesOnly, o.AddKeysToAgent, o.PermitLocalCommand, o.LocalCommand, o.ProxyCommand, o.ConnectTimeout, o.StrictHostKeyChecking, o.UserKnownHostsFile, o.LogLevel, p.Favorite, p.UpdatedAt + foundationEpochOffset}
	var err error
	if insert {
		columns = append(columns, "id", "created_at")
		values = append(values, p.ID, p.CreatedAt+foundationEpochOffset)
		if p.Provenance != nil {
			source := p.Provenance
			columns = append(columns, "source_id", "source_host_selector", "source_declaration_start_line", "source_declaration_end_line", "source_kind", "source_importer_version")
			values = append(values, source.SourceID, source.HostSelector, source.Declaration.StartLine, source.Declaration.EndLine, source.SourceKind, source.ImporterVersion)
		}
		_, err = tx.ExecContext(ctx, "INSERT INTO ssh_profiles ("+strings.Join(columns, ",")+") VALUES ("+strings.TrimSuffix(strings.Repeat("?,", len(values)), ",")+")", values...)
	} else {
		assignments := make([]string, len(columns))
		for i, column := range columns {
			assignments[i] = column + "=?"
		}
		values = append(values, p.ID)
		_, err = tx.ExecContext(ctx, "UPDATE ssh_profiles SET "+strings.Join(assignments, ",")+" WHERE id=?", values...)
	}
	if err != nil {
		return err
	}
	for _, table := range []string{"ssh_profile_identity_files", "ssh_profile_tags", "ssh_profile_set_env"} {
		if _, err = tx.ExecContext(ctx, "DELETE FROM "+table+" WHERE profile_id=?", p.ID); err != nil {
			return err
		}
	}
	for position, identity := range p.IdentityFiles {
		if _, err = tx.ExecContext(ctx, "INSERT INTO ssh_profile_identity_files (profile_id,position,path) VALUES (?,?,?)", p.ID, position, string(identity)); err != nil {
			return err
		}
	}
	for position, tag := range p.Tags {
		if _, err = tx.ExecContext(ctx, "INSERT INTO ssh_profile_tags (profile_id,position,tag) VALUES (?,?,?)", p.ID, position, tag); err != nil {
			return err
		}
	}
	for position, entry := range o.SetEnv {
		if _, err = tx.ExecContext(ctx, "INSERT INTO ssh_profile_set_env (profile_id,position,name,value) VALUES (?,?,?,?)", p.ID, position, entry.Name, entry.Value); err != nil {
			return err
		}
	}
	if insert && p.Provenance != nil {
		for position, span := range p.Provenance.ContributingSpans {
			if _, err = tx.ExecContext(ctx, "INSERT INTO ssh_profile_provenance_spans (profile_id,position,source_id,start_line,end_line) VALUES (?,?,?,?,?)", p.ID, position, span.SourceID, span.StartLine, span.EndLine); err != nil {
				return err
			}
		}
	}
	return nil
}
