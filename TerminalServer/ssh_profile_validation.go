package main

import (
	"encoding/hex"
	"math"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/rivo/uniseg"
)

func sshUUID(value string) bool {
	if len(value) != 36 || value[8] != '-' || value[13] != '-' || value[18] != '-' || value[23] != '-' {
		return false
	}
	decoded, err := hex.DecodeString(strings.ReplaceAll(value, "-", ""))
	return err == nil && len(decoded) == 16
}
func sshText(value string, limit int) bool {
	return utf8.ValidString(value) && len(value) <= limit*4 && uniseg.GraphemeClusterCount(value) <= limit
}
func sshWhitespace(r rune) bool        { return unicode.IsSpace(r) || r == '\u200b' }
func sshTrimSpace(value string) string { return strings.TrimFunc(value, sshWhitespace) }
func sshNonemptyText(value string, limit int) bool {
	return sshText(value, limit) && sshTrimSpace(value) != "" && !strings.ContainsRune(value, 0)
}
func sshControl(r rune) bool {
	return unicode.IsControl(r) || unicode.In(r, unicode.Cf)
}
func sshCleanText(value string, limit int) bool {
	return sshNonemptyText(value, limit) && !strings.ContainsFunc(value, sshControl)
}
func sshEnum(value *string, allowed ...string) bool {
	if value == nil {
		return true
	}
	for _, candidate := range allowed {
		if *value == candidate {
			return true
		}
	}
	return false
}
func sshFinite(value float64) bool { return !math.IsNaN(value) && !math.IsInf(value, 0) }

func validateSSHProfile(p sshProfile) string {
	if !sshUUID(p.ID) {
		return "invalid_source_identity"
	}
	if p.Revision == 0 || p.Revision > math.MaxInt64 {
		return "invalid_revision"
	}
	if !sshNonemptyText(p.DisplayName, 256) {
		return "empty_display_name"
	}
	if !sshNonemptyText(p.Address, 1024) {
		return "empty_address"
	}
	if p.Username != nil && (!sshCleanText(*p.Username, 256) || strings.ContainsFunc(*p.Username, sshWhitespace)) {
		return "invalid_username"
	}
	if p.Port != nil && *p.Port == 0 {
		return "invalid_port"
	}
	if p.AuthenticationMode != "agent_or_default" && p.AuthenticationMode != "identity_file" && p.AuthenticationMode != "interactive" {
		return "invalid_authentication_mode"
	}
	if len(p.IdentityFiles) > 256 || len(p.Tags) > 256 || len(p.CredentialLinks) > 256 {
		return "too_many_values"
	}
	for _, identity := range p.IdentityFiles {
		if !sshNonemptyText(string(identity), 4096) {
			return "invalid_identity_file_path"
		}
	}

	if reason := validateSSHOptions(p.Options); reason != "" {
		return reason
	}
	purposes := map[string]bool{}
	credentials := map[string][]string{}
	for _, link := range p.CredentialLinks {
		purpose := link.Purpose
		if purposes[purpose] || (purpose != "login_password" && purpose != "private_key_passphrase" && purpose != "administrator_password") || !sshUUID(link.CredentialID.RawValue) {
			return "invalid_credential_link"
		}
		purposes[purpose] = true
		key := strings.ToUpper(link.CredentialID.RawValue)
		credentials[key] = append(credentials[key], purpose)
	}
	for _, shared := range credentials {
		if len(shared) > 1 && (len(shared) != 2 || shared[0] == "private_key_passphrase" || shared[1] == "private_key_passphrase") {
			return "invalid_credential_link"
		}
	}
	for _, tag := range p.Tags {
		if !sshCleanText(tag, 256) || sshTrimSpace(tag) != tag {
			return "value_too_long"
		}
	}
	if !sshFinite(p.CreatedAt) || !sshFinite(p.UpdatedAt) || p.UpdatedAt < p.CreatedAt {
		return "invalid_timestamp_order"
	}
	for _, date := range []*float64{p.LastSuccessfulConnectionAt, p.LastLaunchAttemptAt} {
		if date != nil && !sshFinite(*date) {
			return "invalid_timestamp_order"
		}
	}
	if p.Provenance != nil {
		return validateSSHProvenance(*p.Provenance)
	}
	return ""
}

func validateSSHOptions(o sshProfileOptions) string {
	if !sshEnum(o.IdentitiesOnly, "yes", "no") || !sshEnum(o.AddKeysToAgent, "yes", "no", "ask", "confirm") {
		return "invalid_supported_option"
	}
	for _, entry := range o.SetEnv {
		if !sshText(entry.Name, 256) || !sshText(entry.Value, 4096) || strings.ContainsRune(entry.Value, 0) {
			return "invalid_environment_assignment"
		}
		first := true
		clusters := uniseg.NewGraphemes(entry.Name)
		for clusters.Next() {
			r, _ := utf8.DecodeRuneInString(clusters.Str())
			if !(unicode.IsLetter(r) || r == '_' || !first && unicode.IsNumber(r)) {
				return "invalid_environment_assignment"
			}
			first = false
		}
		if first {
			return "invalid_environment_assignment"
		}
	}
	if !sshEnum(o.PermitLocalCommand, "yes", "no") || (o.ConnectTimeout != nil && *o.ConnectTimeout > 3600) || !sshEnum(o.StrictHostKeyChecking, "yes", "no", "ask", "accept-new", "off") || !sshEnum(o.LogLevel, "quiet", "fatal", "error", "info", "verbose", "debug", "debug1", "debug2", "debug3") {
		return "invalid_supported_option"
	}
	if o.LocalCommand != nil && (o.PermitLocalCommand == nil || *o.PermitLocalCommand != "yes" || !sshNonemptyText(*o.LocalCommand, 8192)) {
		return "invalid_local_command_policy"
	}
	if (o.ProxyCommand != nil && !sshCleanText(*o.ProxyCommand, 8192)) || (o.UserKnownHostsFile != nil && !sshCleanText(*o.UserKnownHostsFile, 4096)) {
		return "invalid_supported_option"
	}
	if len(o.SetEnv) > 256 {
		return "too_many_values"
	}
	return ""
}

func validateSSHProvenance(p sshSourceProvenance) string {
	validSource := func(s string) bool { return sshCleanText(s, 1024) && sshTrimSpace(s) == s }
	for _, span := range append([]sshSourceSpan{p.Declaration}, p.ContributingSpans...) {
		if span.StartLine < 0 || span.EndLine < 0 {
			return "invalid_source_span"
		}
		if !validSource(span.SourceID) {
			return "invalid_source_identity"
		}
		if span.StartLine == 0 || span.EndLine < span.StartLine || span.EndLine > 1000000000 {
			return "invalid_source_span"
		}
	}
	if !validSource(p.SourceID) || p.Declaration.SourceID != p.SourceID || !sshCleanText(p.HostSelector, 1024) || p.SourceKind != "openssh_config" || p.ImporterVersion <= 0 || p.ImporterVersion > 1000000 {
		return "invalid_source_provenance"
	}
	if len(p.ContributingSpans) > 256 {
		return "too_many_contributing_spans"
	}

	return ""
}
