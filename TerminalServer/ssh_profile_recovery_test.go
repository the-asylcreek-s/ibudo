package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"reflect"
	"testing"
	"time"
)

func TestSSHRecoveryMatchesNativeMatrix(t *testing.T) {
	path := os.Getenv("IBUDO_STORAGE_INTEROP_FIXTURE")
	if path == "" {
		t.Skip("requires native recovery fixtures")
	}
	data, err := os.ReadFile(path + ".recoveries.json")
	if err != nil {
		t.Fatal(err)
	}
	var expected map[string]sshRecoveryCandidate
	if err = json.Unmarshal(data, &expected); err != nil {
		t.Fatal(err)
	}
	db, err := sql.Open("sqlite3", "file:"+path+"?mode=ro")
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	tx, err := db.BeginTx(context.Background(), &sql.TxOptions{ReadOnly: true})
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	for id, want := range expected {
		actual, err := readSSHRecoveryCandidate(context.Background(), tx, id)
		if err != nil {
			t.Fatal(err)
		}
		actual.preserved = nil
		if !reflect.DeepEqual(actual, want) {
			actualJSON, _ := json.Marshal(actual)
			expectedJSON, _ := json.Marshal(want)
			t.Errorf("native recovery %s differs\nactual %s\nexpected %s", id, actualJSON, expectedJSON)
		}
	}
}

func TestSSHRecoveryUsesExactTokenAndPreservesProfile(t *testing.T) {
	db := nativeSSHDatabase(t)
	const id = "11111111-2222-3333-4444-555555555555"
	ctx := context.Background()
	now := float64(time.Now().Unix()) - 100
	if _, err := db.Exec("UPDATE ssh_profiles SET display_name='',created_at=?,updated_at=? WHERE id=?", now, now, id); err != nil {
		t.Fatal(err)
	}
	intent, err := readSSHRecovery(ctx, db, id, false)
	if err != nil || intent.Outcome != "available" || intent.Values == nil {
		t.Fatal(intent, err)
	}
	if _, err = db.Exec("UPDATE ssh_profile_tags SET tag='changed' WHERE profile_id=? AND position=0", id); err != nil {
		t.Fatal(err)
	}
	draft := &sshProfileDraft{DisplayName: "Recovered", Address: "example.invalid", Tags: []string{"preserved"}}
	stale, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token, Draft: draft}, false)
	if err != nil || stale.Outcome != "stale" {
		t.Fatal(stale, err)
	}
	intent, err = readSSHRecovery(ctx, db, id, false)
	if err != nil {
		t.Fatal(err)
	}
	result, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token, Draft: draft}, false)
	if err != nil || result.Outcome != "succeeded" || result.Profile == nil {
		t.Fatal(result, err)
	}
	if result.Profile.ID != id || result.Profile.Revision != 8 || result.Profile.CreatedAt != now-foundationEpochOffset {
		t.Fatal("recovery replaced immutable metadata")
	}
	repeated, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token, Draft: draft}, false)
	if err != nil || repeated.Outcome != "stale" {
		t.Fatal(repeated, err)
	}
}

func TestSSHInvalidProfileDeletionRequiresTokenAndLocalCredentialOwner(t *testing.T) {
	db := nativeSSHDatabase(t)
	ctx := context.Background()
	const id = "11111111-2222-3333-4444-555555555555"
	const credentialID = "CCCCCCCC-1111-2222-3333-444444444444"
	if _, err := db.Exec("UPDATE ssh_profiles SET display_name='' WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO ssh_credentials VALUES(?,1,1)", credentialID); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("INSERT INTO ssh_profile_credential_links VALUES(?,'login_password',?)", id, credentialID); err != nil {
		t.Fatal(err)
	}
	intent, err := readSSHRecovery(ctx, db, id, true)
	if err != nil || intent.Outcome != "available" {
		t.Fatal(intent, err)
	}
	denied, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token}, true)
	if err != nil || denied.Outcome != "local_authentication_required" {
		t.Fatal(denied, err)
	}
	// Simulate the explicitly local credential adapter removing its link.
	if _, err = db.Exec("DELETE FROM ssh_profile_credential_links WHERE profile_id=?", id); err != nil {
		t.Fatal(err)
	}
	stale, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token}, true)
	if err != nil || stale.Outcome != "stale" {
		t.Fatal(stale, err)
	}
	intent, err = readSSHRecovery(ctx, db, id, true)
	if err != nil {
		t.Fatal(err)
	}
	deleted, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token}, true)
	if err != nil || deleted.Outcome != "succeeded" {
		t.Fatal(deleted, err)
	}
}

func TestSSHProfileRevisionExhaustionIsUnavailable(t *testing.T) {
	db := nativeSSHDatabase(t)
	ctx := context.Background()
	const id = "11111111-2222-3333-4444-555555555555"
	if _, err := db.Exec("UPDATE ssh_profiles SET profile_revision=9223372036854775807 WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
	draft := &sshProfileDraft{DisplayName: "Changed", Address: "host"}
	update, err := mutateSSHProfile(ctx, db, "update", sshProfileMutation{ID: id, ExpectedRevision: 9223372036854775807, Draft: draft})
	if err != nil || update.Outcome != "unavailable" {
		t.Fatal(update, err)
	}
	if _, err = db.Exec("UPDATE ssh_profiles SET display_name='' WHERE id=?", id); err != nil {
		t.Fatal(err)
	}
	intent, err := readSSHRecovery(ctx, db, id, false)
	if err != nil || intent.Outcome != "available" {
		t.Fatal(intent, err)
	}
	recovered, err := mutateSSHRecovery(ctx, db, sshRecoveryRequest{ID: id, Token: intent.Token, Draft: draft}, false)
	if err != nil || recovered.Outcome != "unavailable" {
		t.Fatal(recovered, err)
	}
}
