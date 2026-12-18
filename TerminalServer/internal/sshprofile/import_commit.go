package sshprofile

import (
	"context"
	"database/sql"
	"strings"
)

type importQuerier interface {
	QueryContext(ctx context.Context, query string, args ...any) (*sql.Rows, error)
}

// ExistingAliasKeys returns the lowercased addresses and host selectors of all
// saved profiles, the keys a previewed alias is compared against.
func ExistingAliasKeys(ctx context.Context, q importQuerier) (map[string]bool, error) {
	rows, err := q.QueryContext(ctx, "SELECT address, source_host_selector FROM ssh_profiles")
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	keys := map[string]bool{}
	for rows.Next() {
		var address, selector sql.NullString
		if err = rows.Scan(&address, &selector); err != nil {
			return nil, err
		}
		for _, value := range []string{address.String, selector.String} {
			if value != "" {
				keys[strings.ToLower(value)] = true
			}
		}
	}
	return keys, rows.Err()
}

// ImportedProfile is an alias-backed row: only the address is set, so OpenSSH
// applies ~/.ssh/config itself when the profile connects.
func ImportedProfile(a ImportAlias, id string, timestamp float64) Profile {
	return Profile{
		ID: id, Revision: 1, DisplayName: a.Alias, Address: a.Alias,
		AuthenticationMode: "agent_or_default",
		IdentityFiles:      []IdentityFile{},
		Options:            Options{SetEnv: []EnvironmentAssignment{}},
		CredentialLinks:    []CredentialLink{}, Tags: []string{},
		Provenance: &sshSourceProvenance{
			SourceID: a.SourceFile, HostSelector: a.Alias,
			Declaration:       sshSourceSpan{SourceID: a.SourceFile, StartLine: a.Line, EndLine: a.Line},
			ContributingSpans: []sshSourceSpan{}, SourceKind: "openssh_config", ImporterVersion: 2,
		},
		CreatedAt: timestamp, UpdatedAt: timestamp,
	}
}
