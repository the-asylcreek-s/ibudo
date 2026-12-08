package sshprofile

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"strings"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

type Draft struct {
	DisplayName       string   `json:"displayName"`
	Address           string   `json:"address"`
	Username          *string  `json:"username,omitempty"`
	Port              *uint16  `json:"port,omitempty"`
	IdentityFilePaths []string `json:"identityFilePaths"`
	Tags              []string `json:"tags"`
	Favorite          bool     `json:"isFavorite"`
	Options
}

type Mutation struct {
	ID               string `json:"id"`
	ExpectedRevision uint64 `json:"expectedRevision"`
	Draft            *Draft `json:"draft,omitempty"`
	Favorite         bool   `json:"isFavorite"`
}
type MutationResult struct {
	Outcome     string   `json:"outcome"`
	Profile     *Profile `json:"profile,omitempty"`
	NameChanged bool
}

func (draft Draft) Profile(previous *Profile) (Profile, error) {
	now := float64(time.Now().UnixNano())/1e9 - FoundationEpochOffset
	p := Profile{Revision: 1, CreatedAt: now, UpdatedAt: now, CredentialLinks: []CredentialLink{}}
	if previous != nil {
		p = *previous
		p.Revision++
		p.UpdatedAt = now
	} else {
		id, err := hostapi.NewUUID()
		if err != nil {
			return p, err
		}
		p.ID = id
	}
	p.DisplayName = draft.DisplayName
	p.Address = draft.Address
	p.Username = draft.Username
	p.Port = draft.Port
	p.IdentityFiles = []IdentityFile{}
	for _, path := range draft.IdentityFilePaths {
		p.IdentityFiles = append(p.IdentityFiles, IdentityFile(path))
	}
	p.AuthenticationMode = "agent_or_default"
	if len(p.IdentityFiles) == 1 {
		p.AuthenticationMode = "identity_file"
	} else if len(p.IdentityFiles) > 1 {
		p.AuthenticationMode = "interactive"
	}
	p.Tags = append([]string{}, draft.Tags...)
	p.Favorite = draft.Favorite
	p.Options = draft.Options
	if p.Options.SetEnv == nil {
		p.Options.SetEnv = []EnvironmentAssignment{}
	}
	if reason := Validate(p); reason != "" {
		return p, errors.New(reason)
	}
	if _, err := Arguments(p); err != nil {
		return p, err
	}
	return p, nil
}

func Mutate(ctx context.Context, db *sql.DB, method string, request Mutation) (MutationResult, error) {
	result := func(outcome string) MutationResult { return MutationResult{Outcome: outcome} }
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return result("unavailable"), err
	}
	defer tx.Rollback()
	request.ID = strings.ToUpper(request.ID)
	var previous *Profile
	if method != "create" {
		stored, err := Read(ctx, tx, request.ID)
		if err != nil {
			return result("unavailable"), err
		}
		if stored == nil {
			return result("missing"), nil
		}
		var revision int64
		if err = tx.QueryRowContext(ctx, "SELECT profile_revision FROM ssh_profiles WHERE id=?", request.ID).Scan(&revision); err != nil {
			return result("unavailable"), nil
		}
		if revision < 0 || uint64(revision) != request.ExpectedRevision {
			return result("stale"), nil
		}
		if stored.Valid == nil {
			return result("unavailable"), nil
		}
		previous = &stored.Valid.Value
	}
	var updated Profile
	switch method {
	case "create", "update":
		if previous != nil && previous.Revision >= math.MaxInt64 {
			return result("unavailable"), nil
		}
		if request.Draft == nil {
			return result("unavailable"), hostapi.FieldProblem("draft", "is required")
		}
		updated, err = request.Draft.Profile(previous)
	case "favorite":
		updated = *previous
		updated.Revision++
		updated.Favorite = request.Favorite
		updated.UpdatedAt = float64(time.Now().UnixNano())/1e9 - FoundationEpochOffset
		if reason := Validate(updated); reason != "" {
			return result("unavailable"), nil
		}
	case "duplicate":
		// Duplicate keeps editable values only, including inferred authentication mode.
		draft := Draft{DisplayName: previous.DisplayName, Address: previous.Address, Username: previous.Username, Port: previous.Port, Tags: previous.Tags, Favorite: previous.Favorite, Options: previous.Options}
		for _, identity := range previous.IdentityFiles {
			draft.IdentityFilePaths = append(draft.IdentityFilePaths, string(identity))
		}
		updated, err = draft.Profile(nil)
	case "delete":
		if len(previous.CredentialLinks) > 0 {
			return result("local_authentication_required"), nil
		}
		_, err = tx.ExecContext(ctx, "DELETE FROM ssh_profiles WHERE id=?", request.ID)
		if err != nil {
			return result("unavailable"), err
		}
		if err = tx.Commit(); err != nil {
			return result("unavailable"), err
		}
		return result("succeeded"), nil
	default:
		return result("unavailable"), errors.New("unsupported_method")
	}
	if err != nil {
		return result("unavailable"), err
	}
	if method == "favorite" {
		_, err = tx.ExecContext(ctx, "UPDATE ssh_profiles SET is_favorite=?,profile_revision=?,updated_at=? WHERE id=?", updated.Favorite, updated.Revision, updated.UpdatedAt+FoundationEpochOffset, updated.ID)
	} else {
		err = Write(ctx, tx, updated, method == "create" || method == "duplicate")
	}
	if err != nil {
		return result("unavailable"), err
	}
	if err = tx.Commit(); err != nil {
		return result("unavailable"), err
	}
	return MutationResult{Outcome: "succeeded", Profile: &updated,
		NameChanged: method == "update" && previous.DisplayName != updated.DisplayName}, nil
}
