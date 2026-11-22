package main

import (
	"context"
	"database/sql"
	"fmt"
	"strings"
)

func sshBoundedText(column string, bytes int) string {
	return fmt.Sprintf("CASE WHEN typeof(%s)='text' AND length(CAST(%s AS BLOB))<=%d THEN %s ELSE NULL END AS %s", column, column, bytes, column, column)
}

func readSSHProfileChildren(ctx context.Context, tx *sql.Tx, id string, p *sshProfile, listing bool) (string, error) {
	retainedLimit := 256
	if listing {
		retainedLimit = 257
	}
	for _, child := range []struct {
		table, column string
		bytes         int
		reason        string
	}{
		{"ssh_profile_identity_files", "path", 16384, "invalid_identity_file_path"},
		{"ssh_profile_tags", "tag", 1024, "value_too_long"},
	} {
		rows, err := readSSHRows(ctx, tx, "SELECT position,"+sshBoundedText(child.column, child.bytes)+" FROM "+child.table+" WHERE profile_id=? ORDER BY position LIMIT 258", id)
		if err != nil {
			return "", err
		}
		tooMany := len(rows) > retainedLimit
		for _, row := range rows[:min(len(rows), retainedLimit)] {
			if _, ok := row.integer("position"); !ok {
				return child.reason, nil
			}
			value := row.optionalText(child.column)
			if value == nil {
				return child.reason, nil
			}
			if child.column == "path" {
				p.IdentityFiles = append(p.IdentityFiles, sshIdentityFile(*value))
			} else {
				p.Tags = append(p.Tags, *value)
			}
		}
		if tooMany {
			return "too_many_values", nil
		}
	}
	if reason, err := readSSHCredentialChildren(ctx, tx, id, p, retainedLimit); reason != "" || err != nil {
		return reason, err
	}
	environment, err := readSSHRows(ctx, tx, "SELECT position,"+sshBoundedText("name", 1024)+","+sshBoundedText("value", 16384)+" FROM ssh_profile_set_env WHERE profile_id=? ORDER BY position LIMIT 258", id)
	if err != nil {
		return "", err
	}
	if !listing && len(environment) > retainedLimit {
		return "too_many_values", nil
	}
	for _, row := range environment[:min(len(environment), retainedLimit)] {
		if _, ok := row.integer("position"); !ok {
			return "invalid_environment_assignment", nil
		}
		if row.optionalText("name") == nil || row.optionalText("value") == nil {
			return "invalid_environment_assignment", nil
		}
		p.Options.SetEnv = append(p.Options.SetEnv, sshEnvironmentAssignment{row.text("name"), row.text("value")})
	}
	if len(environment) > retainedLimit {
		return "too_many_values", nil
	}
	return readSSHProvenanceChildren(ctx, tx, id, p, retainedLimit, listing)
}

func readSSHCredentialChildren(ctx context.Context, tx *sql.Tx, id string, p *sshProfile, retainedLimit int) (string, error) {
	var legacy bool
	if err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM ssh_profile_credential_links_legacy_invalid WHERE profile_id=?)", id).Scan(&legacy); err != nil {
		return "", err
	}
	if legacy {
		return "invalid_credential_link", nil
	}
	links, err := readSSHRows(ctx, tx, `SELECT `+sshBoundedText("purpose", 64)+","+sshBoundedText("credential_id", 36)+`,
 EXISTS(SELECT 1 FROM ssh_credentials c WHERE c.id=l.credential_id
 AND typeof(c.created_at) IN ('real','integer') AND typeof(c.updated_at) IN ('real','integer')
 AND c.created_at > -1.7976931348623157e308 AND c.created_at < 1.7976931348623157e308
 AND c.updated_at > -1.7976931348623157e308 AND c.updated_at < 1.7976931348623157e308
 AND c.updated_at >= c.created_at) AS owns_metadata
 FROM ssh_profile_credential_links l WHERE profile_id=?
 ORDER BY CASE purpose WHEN 'login_password' THEN 0 WHEN 'private_key_passphrase' THEN 1 WHEN 'administrator_password' THEN 2 ELSE 3 END LIMIT 258`, id)
	if err != nil {
		return "", err
	}
	tooManyLinks := len(links) > retainedLimit
	for _, link := range links[:min(len(links), retainedLimit)] {
		owns, _ := link.integer("owns_metadata")
		if owns != 1 || link.optionalText("purpose") == nil || link.optionalText("credential_id") == nil {
			return "invalid_credential_link", nil
		}
		p.CredentialLinks = append(p.CredentialLinks, sshCredentialLink{link.text("purpose"), sshCredentialID{strings.ToUpper(link.text("credential_id"))}})
	}
	if tooManyLinks {
		return "too_many_values", nil
	}
	return "", nil
}

func readSSHProvenanceChildren(ctx context.Context, tx *sql.Tx, id string, p *sshProfile, retainedLimit int, listing bool) (string, error) {
	spans, err := readSSHRows(ctx, tx, "SELECT position,"+sshBoundedText("source_id", 4096)+",start_line,end_line FROM ssh_profile_provenance_spans WHERE profile_id=? ORDER BY position LIMIT 258", id)
	if err != nil {
		return "", err
	}
	if !listing && len(spans) > retainedLimit {
		return "too_many_contributing_spans", nil
	}
	if len(spans) > 0 {
		p.Provenance = &sshSourceProvenance{ContributingSpans: []sshSourceSpan{}}
	}
	for _, row := range spans[:min(len(spans), retainedLimit)] {
		start, startOK := row.integer("start_line")
		end, endOK := row.integer("end_line")
		_, positionOK := row.integer("position")
		if !positionOK || !startOK || !endOK || row.optionalText("source_id") == nil {
			return "invalid_source_provenance", nil
		}
		p.Provenance.ContributingSpans = append(p.Provenance.ContributingSpans, sshSourceSpan{row.text("source_id"), start, end})
	}
	if len(spans) > retainedLimit {
		return "too_many_contributing_spans", nil
	}
	return "", nil
}

func readSSHProvenance(row sshRow, p *sshProfile) string {
	absent := true
	for _, key := range []string{"source_id", "source_host_selector", "source_declaration_start_line", "source_declaration_end_line", "source_kind", "source_importer_version"} {
		if row[key] != nil {
			absent = false
		}
	}
	if absent && p.Provenance == nil {
		return ""
	}
	source, selector, kind := row.optionalText("source_id"), row.optionalText("source_host_selector"), row.optionalText("source_kind")
	start, startOK := row.integer("source_declaration_start_line")
	end, endOK := row.integer("source_declaration_end_line")
	version, versionOK := row.integer("source_importer_version")
	if source == nil || selector == nil || kind == nil || !startOK || !endOK || !versionOK {
		return "invalid_source_provenance"
	}
	if start < 0 || end < 0 {
		return "invalid_source_span"
	}
	spans := []sshSourceSpan{}
	if p.Provenance != nil {
		spans = p.Provenance.ContributingSpans
	}
	p.Provenance = &sshSourceProvenance{*source, *selector, sshSourceSpan{*source, start, end}, spans, *kind, version}
	return ""
}
