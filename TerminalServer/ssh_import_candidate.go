package main

import (
	"encoding/hex"
	"github.com/rivo/uniseg"
	"strconv"
	"strings"
)

func (e *sshImporter) finish(block sshImportBlock) error {
	selectors := block.declaration.values
	span := block.declaration.span
	span.EndLine = block.end
	if len(selectors) == 0 || selectors[0] == "" {
		return e.reject(span, []string{"empty_host_selector"})
	}
	if sshUnsupportedSelector(selectors) {
		e.selectorDependency = true
		return e.reject(span, []string{"unsupported_option"})
	}
	selector := selectors[0]
	reasons := append([]string{}, block.reasons...)
	var host, user *string
	var port *uint16
	identities := []sshIdentityFile{}
	options := sshProfileOptions{SetEnv: []sshEnvironmentAssignment{}}
	seen := map[string]bool{}
	spans := []sshSourceSpan{}
	literal := func(values []string, reason string) *string {
		if len(values) != 1 || values[0] == "" || sshImportExpansion(values[0]) {
			reasons = append(reasons, reason)
			return nil
		}
		value := values[0]
		return &value
	}
	enum := func(values []string, allowed ...string) *string {
		if len(values) == 1 {
			value := strings.ToLower(values[0])
			if sshEnum(&value, allowed...) {
				return &value
			}
		}
		reasons = append(reasons, "unsupported_option")
		return nil
	}
	for _, line := range block.directives {
		if line.keyword == "include" {
			continue
		}
		spans = append(spans, line.span)
		additive := line.keyword == "identityfile" || line.keyword == "setenv"
		if !additive && seen[line.keyword] {
			reasons = append(reasons, "unsupported_option")
			continue
		}
		seen[line.keyword] = true
		switch line.keyword {
		case "hostname":
			host = literal(line.values, "invalid_address")
		case "user":
			user = literal(line.values, "invalid_user")
		case "port":
			if len(line.values) == 1 {
				value, err := strconv.ParseUint(strings.TrimPrefix(line.values[0], "+"), 10, 16)
				if err == nil && value > 0 {
					v := uint16(value)
					port = &v
					continue
				}
			}
			reasons = append(reasons, "invalid_port")
		case "identityfile":
			if len(line.values) == 1 && strings.ToLower(line.values[0]) != "none" && !sshImportExpansion(line.values[0]) {
				identities = append(identities, sshIdentityFile(line.values[0]))
			} else {
				reasons = append(reasons, "invalid_identity_file")
			}
		case "identitiesonly":
			options.IdentitiesOnly = enum(line.values, "yes", "no")
		case "addkeystoagent":
			options.AddKeysToAgent = enum(line.values, "yes", "no", "ask", "confirm")
		case "setenv":
			for _, value := range line.values {
				parts := strings.SplitN(value, "=", 2)
				if len(parts) != 2 || sshImportExpansion(value) {
					reasons = append(reasons, "invalid_set_env")
					continue
				}
				assignment := sshEnvironmentAssignment{parts[0], parts[1]}
				if validateSSHOptions(sshProfileOptions{SetEnv: []sshEnvironmentAssignment{assignment}}) != "" {
					reasons = append(reasons, "invalid_set_env")
					continue
				}
				options.SetEnv = append(options.SetEnv, assignment)
			}
		case "permitlocalcommand":
			options.PermitLocalCommand = enum(line.values, "yes", "no")
		case "localcommand":
			if line.remainder == "" || sshImportLocalExpansion(line.remainder) {
				reasons = append(reasons, "local_command_execution")
			} else {
				value := line.remainder
				options.LocalCommand = &value
			}
		case "proxycommand":
			if line.remainder == "" {
				reasons = append(reasons, "unsupported_option")
			} else {
				value := line.remainder
				options.ProxyCommand = &value
			}
		case "connecttimeout":
			if len(line.values) == 1 {
				value, err := strconv.ParseUint(strings.TrimPrefix(line.values[0], "+"), 10, 32)
				if err == nil && value <= 3600 {
					v := uint32(value)
					options.ConnectTimeout = &v
					continue
				}
			}
			reasons = append(reasons, "unsupported_option")
		case "stricthostkeychecking":
			value := enum(line.values, "yes", "no", "ask", "accept-new", "off", "true", "false")
			if value != nil {
				switch *value {
				case "true":
					*value = "yes"
				case "false":
					*value = "no"
				}
			}
			options.StrictHostKeyChecking = value
		case "userknownhostsfile":
			options.UserKnownHostsFile = literal(line.values, "unsupported_option")
		case "loglevel":
			options.LogLevel = enum(line.values, "quiet", "fatal", "error", "info", "verbose", "debug", "debug1", "debug2", "debug3")
		default:
			reasons = append(reasons, "unsupported_option")
		}
	}
	if options.LocalCommand != nil && (options.PermitLocalCommand == nil || *options.PermitLocalCommand != "yes") {
		reasons = append(reasons, "local_command_execution")
	}
	reasons = sshImportUnique(reasons)
	if len(reasons) > 0 {
		return e.reject(span, reasons)
	}
	reject := func() error { return e.reject(span, []string{"unsupported_option"}) }
	if validateSSHOptions(options) != "" {
		return reject()
	}
	provenance := sshSourceProvenance{SourceID: span.SourceID, HostSelector: selector, Declaration: span, ContributingSpans: spans, SourceKind: "openssh_config", ImporterVersion: 1}
	if validateSSHProvenance(provenance) != "" {
		return reject()
	}
	// Candidate validation precedes the preview ordinal and profile initializer.
	if !sshImportCandidateText(selector, 1024) || (host != nil && !sshImportCandidateText(*host, 1024)) || (user != nil && (!sshImportCandidateText(*user, 256) || strings.ContainsFunc(*user, sshWhitespace))) || len(identities) > 256 {
		return reject()
	}
	for _, identity := range identities {
		if !sshNonemptyText(string(identity), 4096) {
			return reject()
		}
	}
	e.ordinal++
	address := selector
	if host != nil {
		address = *host
	}
	authentication := "agent_or_default"
	if len(identities) == 1 {
		authentication = "identity_file"
	} else if len(identities) > 1 {
		authentication = "interactive"
	}
	profile := sshProfile{ID: sshImportStableID(provenance, e.ordinal), Revision: 1, DisplayName: selector, Address: address, Username: user, Port: port, AuthenticationMode: authentication, IdentityFiles: identities, Options: options, CredentialLinks: []sshCredentialLink{}, Tags: []string{}, Provenance: &provenance, CreatedAt: -foundationEpochOffset, UpdatedAt: -foundationEpochOffset}
	if validateSSHProfile(profile) != "" {
		return reject()
	}
	warnings := []string{}
	if options.LocalCommand != nil {
		warnings = append(warnings, "local_command_execution")
	}
	if options.ProxyCommand != nil {
		warnings = append(warnings, "proxy_command_execution")
	}
	if (options.StrictHostKeyChecking != nil && (*options.StrictHostKeyChecking == "no" || *options.StrictHostKeyChecking == "off")) ||
		(options.UserKnownHostsFile != nil && (*options.UserKnownHostsFile == "/dev/null" || strings.EqualFold(*options.UserKnownHostsFile, "none"))) {
		warnings = append(warnings, "weakened_host_key_verification")
	}
	candidate := sshImportCandidate{Profile: profile, Selected: len(warnings) == 0, Reasons: warnings}
	outcome := sshImportOutcome{}
	if len(warnings) == 0 {
		outcome.Accepted = &struct {
			Value sshImportCandidate `json:"_0"`
		}{candidate}
	} else {
		outcome.Warned = &struct {
			Value sshImportCandidate `json:"_0"`
		}{candidate}
	}
	e.outcomes = append(e.outcomes, outcome)
	return nil
}
func sshImportStableID(provenance sshSourceProvenance, ordinal uint64) string {
	var value [16]byte
	text := provenance.SourceID + "\x00" + provenance.HostSelector + "\x00" + strconv.FormatInt(provenance.Declaration.StartLine, 10) + "\x00" + strconv.FormatUint(ordinal, 10)
	for i, b := range []byte(text) {
		value[i%16] = value[i%16]*31 + b
	}
	raw := strings.ToUpper(hex.EncodeToString(value[:]))
	return raw[:8] + "-" + raw[8:12] + "-" + raw[12:16] + "-" + raw[16:20] + "-" + raw[20:]
}

// CandidateInput validates grapheme counts before consuming the preview ordinal;
// byte bounds belong to the later SSHProfile initializer.
func sshImportCandidateText(value string, limit int) bool {
	return sshTrimSpace(value) != "" && uniseg.GraphemeClusterCount(value) <= limit && !strings.ContainsFunc(value, sshControl)
}
