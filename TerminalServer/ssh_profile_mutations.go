package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"math"
	"strings"
	"time"
)

type sshProfileDraft struct {
	DisplayName       string   `json:"displayName"`
	Address           string   `json:"address"`
	Username          *string  `json:"username,omitempty"`
	Port              *uint16  `json:"port,omitempty"`
	IdentityFilePaths []string `json:"identityFilePaths"`
	Tags              []string `json:"tags"`
	Favorite          bool     `json:"isFavorite"`
	sshProfileOptions
}

type sshProfileMutation struct {
	ID               string           `json:"id"`
	ExpectedRevision uint64           `json:"expectedRevision"`
	Draft            *sshProfileDraft `json:"draft,omitempty"`
	Favorite         bool             `json:"isFavorite"`
}
type sshProfileMutationResult struct {
	Outcome     string      `json:"outcome"`
	Profile     *sshProfile `json:"profile,omitempty"`
	nameChanged bool
}

func sshNewUUID() (string, error) {
	var bytes [16]byte
	if _, err := rand.Read(bytes[:]); err != nil {
		return "", err
	}
	bytes[6] = (bytes[6] & 15) | 64
	bytes[8] = (bytes[8] & 63) | 128
	raw := strings.ToUpper(hex.EncodeToString(bytes[:]))
	return raw[:8] + "-" + raw[8:12] + "-" + raw[12:16] + "-" + raw[16:20] + "-" + raw[20:], nil
}
func (draft sshProfileDraft) profile(previous *sshProfile) (sshProfile, error) {
	now := float64(time.Now().UnixNano())/1e9 - foundationEpochOffset
	p := sshProfile{Revision: 1, CreatedAt: now, UpdatedAt: now, CredentialLinks: []sshCredentialLink{}}
	if previous != nil {
		p = *previous
		p.Revision++
		p.UpdatedAt = now
	} else {
		id, err := sshNewUUID()
		if err != nil {
			return p, err
		}
		p.ID = id
	}
	p.DisplayName = draft.DisplayName
	p.Address = draft.Address
	p.Username = draft.Username
	p.Port = draft.Port
	p.IdentityFiles = []sshIdentityFile{}
	for _, path := range draft.IdentityFilePaths {
		p.IdentityFiles = append(p.IdentityFiles, sshIdentityFile(path))
	}
	p.AuthenticationMode = "agent_or_default"
	if len(p.IdentityFiles) == 1 {
		p.AuthenticationMode = "identity_file"
	} else if len(p.IdentityFiles) > 1 {
		p.AuthenticationMode = "interactive"
	}
	p.Tags = append([]string{}, draft.Tags...)
	p.Favorite = draft.Favorite
	p.Options = draft.sshProfileOptions
	if p.Options.SetEnv == nil {
		p.Options.SetEnv = []sshEnvironmentAssignment{}
	}
	if reason := validateSSHProfile(p); reason != "" {
		return p, errors.New(reason)
	}
	if _, err := sshProfileArguments(p); err != nil {
		return p, err
	}
	return p, nil
}

func mutateSSHProfile(ctx context.Context, db *sql.DB, method string, request sshProfileMutation) (sshProfileMutationResult, error) {
	result := func(outcome string) sshProfileMutationResult { return sshProfileMutationResult{Outcome: outcome} }
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return result("unavailable"), err
	}
	defer tx.Rollback()
	request.ID = strings.ToUpper(request.ID)
	var previous *sshProfile
	if method != "create" {
		stored, err := readSSHProfile(ctx, tx, request.ID)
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
	var updated sshProfile
	switch method {
	case "create", "update":
		if previous != nil && previous.Revision >= math.MaxInt64 {
			return result("unavailable"), nil
		}
		if request.Draft == nil {
			return result("unavailable"), fieldProblem("draft", "is required")
		}
		updated, err = request.Draft.profile(previous)
	case "favorite":
		updated = *previous
		updated.Revision++
		updated.Favorite = request.Favorite
		updated.UpdatedAt = float64(time.Now().UnixNano())/1e9 - foundationEpochOffset
		if reason := validateSSHProfile(updated); reason != "" {
			return result("unavailable"), nil
		}
	case "duplicate":
		// Duplicate keeps editable values only, including inferred authentication mode.
		draft := sshProfileDraft{DisplayName: previous.DisplayName, Address: previous.Address, Username: previous.Username, Port: previous.Port, Tags: previous.Tags, Favorite: previous.Favorite, sshProfileOptions: previous.Options}
		for _, identity := range previous.IdentityFiles {
			draft.IdentityFilePaths = append(draft.IdentityFilePaths, string(identity))
		}
		updated, err = draft.profile(nil)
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
		_, err = tx.ExecContext(ctx, "UPDATE ssh_profiles SET is_favorite=?,profile_revision=?,updated_at=? WHERE id=?", updated.Favorite, updated.Revision, updated.UpdatedAt+foundationEpochOffset, updated.ID)
	} else {
		err = writeSSHProfile(ctx, tx, updated, method == "create" || method == "duplicate")
	}
	if err != nil {
		return result("unavailable"), err
	}
	if err = tx.Commit(); err != nil {
		return result("unavailable"), err
	}
	return sshProfileMutationResult{Outcome: "succeeded", Profile: &updated,
		nameChanged: method == "update" && previous.DisplayName != updated.DisplayName}, nil
}
