package storage

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
)

func storageFixture(t *testing.T) (*Store, string) {
	t.Helper()
	s := New(t.TempDir(), false)
	if s.startupError != nil {
		t.Fatal(s.startupError)
	}
	return s, s.databasePath
}

func TestStorageCreatesRollbackJournalOwnerOnly(t *testing.T) {
	s, path := storageFixture(t)
	ctx := context.Background()
	if err := s.WithDatabase(ctx, func(db *sql.DB) error {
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
