package server

import (
	"context"
	"database/sql"
	"math"
	"slices"
	"strings"
	"time"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/sshprofile"
)

type sshCredentialCleanupWork struct {
	CredentialIDs []sshprofile.CredentialID `json:"credentialIDs"`
}
type sshCredentialMutationResult struct {
	Outcome     string                    `json:"outcome"`
	Profile     *sshprofile.Profile       `json:"profile,omitempty"`
	CleanupWork *sshCredentialCleanupWork `json:"cleanupWork,omitempty"`
	nameChanged bool
}

func (r sshCredentialProfileRequest) valid(operation string) bool {
	if len(r.Links) > 3 {
		return false
	}
	switch operation {
	case "create":
		return r.ID == "" && r.ExpectedRevision == 0 && r.Draft != nil && r.Purpose == "" && r.Token == ""
	case "update":
		return hostapi.ValidUUID(r.ID) && r.ExpectedRevision > 0 && r.Draft != nil && r.Purpose == "" && r.Token == ""
	case "unlink":
		return hostapi.ValidUUID(r.ID) && r.ExpectedRevision > 0 && r.Draft == nil && len(r.Links) == 0 && validSSHCredentialPurpose(r.Purpose) && r.Token == ""
	case "delete":
		return hostapi.ValidUUID(r.ID) && r.ExpectedRevision > 0 && r.Draft == nil && len(r.Links) == 0 && r.Purpose == "" && r.Token == ""
	case "deleteInvalid":
		return hostapi.ValidUUID(r.ID) && r.ExpectedRevision == 0 && r.Draft == nil && len(r.Links) == 0 && r.Purpose == "" && r.Token != "" && len(r.Token) <= 1024
	}
	return false
}

func loadCredentialMutationProfile(ctx context.Context, tx *sql.Tx, id string, expectedRevision uint64) (*sshprofile.Profile, string, error) {
	var revision sql.NullInt64
	err := tx.QueryRowContext(ctx, "SELECT profile_revision FROM ssh_profiles WHERE id=?", id).Scan(&revision)
	if err == sql.ErrNoRows {
		return nil, "missing", nil
	}
	if err != nil || !revision.Valid {
		return nil, "unavailable", err
	}
	if revision.Int64 < 0 || uint64(revision.Int64) != expectedRevision {
		return nil, "stale", nil
	}
	stored, err := sshprofile.Read(ctx, tx, id)
	if err != nil || stored == nil || stored.Valid == nil {
		return nil, "unavailable", err
	}
	return &stored.Valid.Value, "available", nil
}

func mutateOwnerSSHCredentials(ctx context.Context, tx *sql.Tx, operation string, r sshCredentialProfileRequest) (sshCredentialMutationResult, error) {
	id := strings.ToUpper(r.ID)
	unavailable := sshCredentialMutationResult{Outcome: "unavailable"}
	if operation == "deleteInvalid" {
		return deleteInvalidOwnerSSHProfile(ctx, tx, id, r.Token)
	}
	var previous *sshprofile.Profile
	if operation != "create" {
		var outcome string
		var err error
		previous, outcome, err = loadCredentialMutationProfile(ctx, tx, id, r.ExpectedRevision)
		if previous == nil {
			return sshCredentialMutationResult{Outcome: outcome}, err
		}
	}
	var oldLinks []sshprofile.CredentialLink
	if previous != nil {
		oldLinks = previous.CredentialLinks
	}
	now := sshCredentialTimestamp()
	if operation == "delete" {
		return deleteOwnerSSHProfile(ctx, tx, id, credentialLinkIDs(oldLinks), now)
	}
	if previous != nil && previous.Revision >= math.MaxInt64 {
		return unavailable, nil
	}
	var profile sshprofile.Profile
	var err error
	links := r.Links
	if operation == "unlink" {
		links = make([]sshprofile.CredentialLink, 0, len(oldLinks))
		for _, link := range oldLinks {
			if link.Purpose != r.Purpose {
				links = append(links, link)
			}
		}
		if len(links) == len(oldLinks) {
			return sshCredentialMutationResult{Outcome: "missing"}, nil
		}
		profile = *previous
		profile.Revision++
	} else {
		profile, err = r.Draft.Profile(previous)
		if err != nil {
			return unavailable, nil
		}
	}
	profile.UpdatedAt = now - sshprofile.FoundationEpochOffset
	if previous == nil {
		profile.CreatedAt = profile.UpdatedAt
	}
	if links == nil {
		links = []sshprofile.CredentialLink{}
	}
	for i := range links {
		links[i].CredentialID.RawValue = strings.ToUpper(links[i].CredentialID.RawValue)
	}
	slices.SortFunc(links, func(a, b sshprofile.CredentialLink) int {
		order := func(p string) int {
			switch p {
			case "login_password":
				return 0
			case "private_key_passphrase":
				return 1
			default:
				return 2
			}
		}
		return order(a.Purpose) - order(b.Purpose)
	})
	profile.CredentialLinks = links
	if sshprofile.Validate(profile) != "" {
		return unavailable, nil
	}
	oldIDs, newIDs := credentialLinkIDs(oldLinks), credentialLinkIDs(links)
	for credentialID := range newIDs {
		ok, err := attachSSHCredential(ctx, tx, profile.ID, credentialID, oldIDs[credentialID], now)
		if err != nil || !ok {
			return unavailable, err
		}
	}
	if operation == "unlink" {
		_, err = tx.ExecContext(ctx, "UPDATE ssh_profiles SET profile_revision=?, updated_at=? WHERE id=?", profile.Revision, now, id)
	} else {
		err = sshprofile.Write(ctx, tx, profile, operation == "create")
	}
	if err != nil {
		return unavailable, err
	}
	if _, err = tx.ExecContext(ctx, "DELETE FROM ssh_profile_credential_links WHERE profile_id=?", profile.ID); err != nil {
		return unavailable, err
	}
	for _, link := range links {
		if _, err = tx.ExecContext(ctx, "INSERT INTO ssh_profile_credential_links(profile_id,purpose,credential_id) VALUES(?,?,?)", profile.ID, link.Purpose, link.CredentialID.RawValue); err != nil {
			return unavailable, err
		}
	}
	for key := range newIDs {
		delete(oldIDs, key)
	}
	work, err := queueOrphanedSSHCredentials(ctx, tx, oldIDs, now)
	if err != nil {
		return unavailable, err
	}
	return sshCredentialMutationResult{Outcome: "succeeded", Profile: &profile, CleanupWork: &work,
		nameChanged: operation == "update" && previous.DisplayName != profile.DisplayName}, nil
}

func credentialLinkIDs(links []sshprofile.CredentialLink) map[string]bool {
	ids := make(map[string]bool, len(links))
	for _, link := range links {
		ids[link.CredentialID.RawValue] = true
	}
	return ids
}

func attachSSHCredential(ctx context.Context, tx *sql.Tx, profileID, id string, wasLinked bool, now float64) (bool, error) {
	if !wasLinked {
		var linkedElsewhere bool
		if err := tx.QueryRowContext(ctx, "SELECT EXISTS(SELECT 1 FROM ssh_profile_credential_links WHERE credential_id=? AND profile_id<>?)", id, profileID).Scan(&linkedElsewhere); err != nil || linkedElsewhere {
			return false, err
		}
	}
	var valid bool
	err := tx.QueryRowContext(ctx, "SELECT "+validSSHCredentialMetadata+" FROM ssh_credentials c WHERE c.id=?", id).Scan(&valid)
	if err != sql.ErrNoRows {
		return valid, err
	}
	pending, err := hasPendingSSHCredential(ctx, tx, id)
	if err != nil || !pending {
		return false, err
	}
	if _, err := tx.ExecContext(ctx, "INSERT INTO ssh_credentials(id,created_at,updated_at) VALUES(?,?,?)", id, now, now); err != nil {
		return false, err
	}
	return true, discardPendingSSHCredential(ctx, tx, id)
}

func deleteInvalidOwnerSSHProfile(ctx context.Context, tx *sql.Tx, id, expectedToken string) (sshCredentialMutationResult, error) {
	token, err := sshprofile.ExactFingerprint(ctx, tx, id)
	if err != nil {
		return sshCredentialMutationResult{}, err
	}
	if token == nil {
		return sshCredentialMutationResult{Outcome: "missing"}, nil
	}
	if *token != expectedToken {
		return sshCredentialMutationResult{Outcome: "stale"}, nil
	}
	candidate, err := sshprofile.ReadRecoveryCandidate(ctx, tx, id)
	if err != nil {
		return sshCredentialMutationResult{}, err
	}
	if candidate.Outcome == "valid" {
		return sshCredentialMutationResult{Outcome: "unavailable"}, nil
	}
	rows, err := readSSHCredentialReferenceRows(ctx, tx, id)
	if err != nil {
		return sshCredentialMutationResult{}, err
	}
	ids := map[string]bool{}
	if len(rows) <= 256 {
		for _, row := range rows {
			if link, ok := decodeSSHCredentialReference(row); ok {
				ids[link.Reference.ID.RawValue] = true
			}
		}
	}
	return deleteOwnerSSHProfile(ctx, tx, id, ids, sshCredentialTimestamp())
}

func deleteOwnerSSHProfile(ctx context.Context, tx *sql.Tx, id string, ids map[string]bool, now float64) (sshCredentialMutationResult, error) {
	if _, err := tx.ExecContext(ctx, "DELETE FROM ssh_profiles WHERE id=?", id); err != nil {
		return sshCredentialMutationResult{}, err
	}
	work, err := queueOrphanedSSHCredentials(ctx, tx, ids, now)
	return sshCredentialMutationResult{Outcome: "succeeded", CleanupWork: &work}, err
}

func queueOrphanedSSHCredentials(ctx context.Context, tx *sql.Tx, ids map[string]bool, now float64) (sshCredentialCleanupWork, error) {
	work := sshCredentialCleanupWork{CredentialIDs: []sshprofile.CredentialID{}}
	keys := make([]string, 0, len(ids))
	for id := range ids {
		keys = append(keys, id)
	}
	slices.Sort(keys)
	for _, id := range keys {
		linked, err := hasSSHCredentialLinks(ctx, tx, id)
		if err != nil {
			return work, err
		}
		if linked {
			continue
		}
		if _, err = tx.ExecContext(ctx, "DELETE FROM ssh_credentials WHERE id=?", id); err != nil {
			return work, err
		}
		if err = recordPendingSSHCredential(ctx, tx, id, now); err != nil {
			return work, err
		}
		work.CredentialIDs = append(work.CredentialIDs, sshprofile.CredentialID{RawValue: id})
	}
	if len(work.CredentialIDs) > 3 {
		return work, errSSHCredentialMetadata
	}
	return work, nil
}

func sshCredentialTimestamp() float64 { return float64(time.Now().UnixNano()) / 1e9 }
