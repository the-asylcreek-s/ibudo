package main

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
)

func storageFixture(t *testing.T) (*hostStorage, string) {
	t.Helper()
	s := newHostStorage(t.TempDir(), false)
	if s.startupError != nil {
		t.Fatal(s.startupError)
	}
	return s, s.databasePath
}

func TestStorageNativeSchemaInterop(t *testing.T) {
	s := nativeSSHHost(t).storage
	err := s.withDatabase(context.Background(), func(db *sql.DB) error {
		const id = "11111111-2222-3333-4444-555555555555"
		var revision int
		if err := db.QueryRow("SELECT profile_revision FROM ssh_profiles WHERE id=?", id).Scan(&revision); err != nil {
			return err
		}
		if revision != 7 {
			t.Fatalf("revision = %d", revision)
		}
		var first, second string
		if err := db.QueryRow("SELECT path FROM ssh_profile_identity_files WHERE profile_id=? AND position=0", id).Scan(&first); err != nil {
			return err
		}
		if err := db.QueryRow("SELECT path FROM ssh_profile_identity_files WHERE profile_id=? AND position=1", id).Scan(&second); err != nil {
			return err
		}
		if first != "~/.ssh/second" || second != "~/.ssh/first" {
			t.Fatal("child order changed")
		}
		if _, err := db.Exec("UPDATE ssh_profiles SET is_favorite=1, profile_revision=8 WHERE id=?", id); err != nil {
			return err
		}
		var invalidRevision int
		if err := db.QueryRow("SELECT profile_revision FROM ssh_profiles WHERE id='AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE'").Scan(&invalidRevision); err != nil {
			return err
		}
		if invalidRevision != 0 {
			t.Fatal("invalid profile changed")
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	if output := os.Getenv("IBUDO_STORAGE_INTEROP_MUTATION"); output != "" {
		data, err := os.ReadFile(s.databasePath)
		if err != nil {
			t.Fatal(err)
		}
		if err = os.WriteFile(output, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestStorageCreatesRollbackJournalOwnerOnly(t *testing.T) {
	s, path := storageFixture(t)
	ctx := context.Background()
	if err := s.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if _, err := tx.ExecContext(ctx, "CREATE TABLE example (id INTEGER)"); err != nil {
			return err
		}
		assertStorageFileOwnerOnly(t, path+"-journal")
		return tx.Commit()
	}); err != nil {
		t.Fatal(err)
	}
}

func assertStorageFileOwnerOnly(t *testing.T, path string) {
	t.Helper()
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if mode := info.Mode().Perm(); mode != 0600 {
		t.Errorf("%s mode = %04o, want 0600", filepath.Base(path), mode)
	}
}
