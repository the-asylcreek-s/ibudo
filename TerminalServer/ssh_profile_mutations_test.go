package main

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func nativeSSHDatabase(t *testing.T) *sql.DB {
	t.Helper()
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native profile fixture")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	copyPath := filepath.Join(t.TempDir(), "profiles.sqlite")
	if err = os.WriteFile(copyPath, data, 0600); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+copyPath+"?mode=rw&_foreign_keys=on")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { db.Close() })
	return db
}

func TestSSHProfileMutationsPreserveOwnerMetadata(t *testing.T) {
	db := nativeSSHDatabase(t)
	ctx := context.Background()
	const id = "11111111-2222-3333-4444-555555555555"
	const credentialID = "22222222-2222-3333-4444-555555555555"
	now := float64(time.Now().Unix()) - 100
	for _, statement := range []struct {
		sql  string
		args []any
	}{
		{"UPDATE ssh_profiles SET created_at=?,updated_at=? WHERE id=?", []any{now, now, id}},
		{"INSERT INTO ssh_credentials(id,created_at,updated_at) VALUES(?,?,?)", []any{credentialID, now, now}},
		{"INSERT INTO ssh_profile_credential_links(profile_id,purpose,credential_id) VALUES(?,'login_password',?)", []any{id, credentialID}},
		{"UPDATE ssh_profiles SET source_id='/fixture/config',source_host_selector='fixture',source_declaration_start_line=1,source_declaration_end_line=3,source_kind='openssh_config',source_importer_version=1 WHERE id=?", []any{id}},
		{"INSERT INTO ssh_profile_provenance_spans(profile_id,position,source_id,start_line,end_line) VALUES(?,0,'/fixture/config',2,2)", []any{id}},
	} {
		if _, err := db.Exec(statement.sql, statement.args...); err != nil {
			t.Fatal(err)
		}
	}
	draft := &sshProfileDraft{DisplayName: "Changed", Address: "changed.invalid", IdentityFilePaths: []string{"second", "first"}, Tags: []string{"ordered", "tags"}}
	result, err := mutateSSHProfile(ctx, db, "update", sshProfileMutation{ID: id, ExpectedRevision: 7, Draft: draft})
	if err != nil || result.Outcome != "succeeded" {
		t.Fatal(result, err)
	}
	p := result.Profile
	if p.ID != id || p.Revision != 8 || len(p.CredentialLinks) != 1 || p.CredentialLinks[0].CredentialID.RawValue != credentialID || p.Provenance == nil || len(p.Provenance.ContributingSpans) != 1 || p.CreatedAt != now-foundationEpochOffset {
		t.Fatal("owner metadata changed", p)
	}
	stale, err := mutateSSHProfile(ctx, db, "update", sshProfileMutation{ID: id, ExpectedRevision: 7, Draft: draft})
	if err != nil || stale.Outcome != "stale" {
		t.Fatal(stale, err)
	}
	denied, err := mutateSSHProfile(ctx, db, "delete", sshProfileMutation{ID: id, ExpectedRevision: 8})
	if err != nil || denied.Outcome != "local_authentication_required" {
		t.Fatal(denied, err)
	}
	duplicate, err := mutateSSHProfile(ctx, db, "duplicate", sshProfileMutation{ID: id, ExpectedRevision: 8})
	if err != nil || duplicate.Outcome != "succeeded" {
		t.Fatal(duplicate, err)
	}
	if duplicate.Profile.ID == id || duplicate.Profile.Revision != 1 || len(duplicate.Profile.CredentialLinks) != 0 || duplicate.Profile.Provenance != nil {
		t.Fatal("duplicate inherited ownership", duplicate)
	}
	deleted, err := mutateSSHProfile(ctx, db, "delete", sshProfileMutation{ID: duplicate.Profile.ID, ExpectedRevision: 1})
	if err != nil || deleted.Outcome != "succeeded" {
		t.Fatal(deleted, err)
	}
	var invalidRevision int
	if err = db.QueryRow("SELECT profile_revision FROM ssh_profiles WHERE id='AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE'").Scan(&invalidRevision); err != nil || invalidRevision != 0 {
		t.Fatal("invalid row changed", err)
	}
}

func TestSSHFavoritePreservesChildPositions(t *testing.T) {
	db := nativeSSHDatabase(t)
	const id = "11111111-2222-3333-4444-555555555555"
	if _, err := db.Exec("UPDATE ssh_profiles SET created_at=1,updated_at=1 WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("UPDATE ssh_profile_identity_files SET position=position+10 WHERE profile_id=?", id); err != nil {
		t.Fatal(err)
	}
	result, err := mutateSSHProfile(context.Background(), db, "favorite", sshProfileMutation{ID: id, ExpectedRevision: 7, Favorite: true})
	if err != nil || result.Outcome != "succeeded" {
		t.Fatal(result, err)
	}
	var minimum int
	if err = db.QueryRow("SELECT MIN(position) FROM ssh_profile_identity_files WHERE profile_id=?", id).Scan(&minimum); err != nil || minimum != 10 {
		t.Fatal("favorite rewrote children", minimum, err)
	}
}
