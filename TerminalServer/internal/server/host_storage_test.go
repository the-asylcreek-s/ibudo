package server

import (
	"context"
	"database/sql"
	"os"
	"testing"

	"ibudo-terminal-server/internal/storage"
)

func storageFixture(t testing.TB) (*storage.Store, string) {
	t.Helper()
	s := storage.New(t.TempDir(), false)
	if s.StartupFailure() != nil {
		t.Fatal(s.StartupFailure())
	}
	return s, s.Path()
}

func TestStorageNativeSchemaInterop(t *testing.T) {
	t.Parallel()
	s := nativeSSHHost(t).storage
	err := s.WithDatabase(context.Background(), func(db *sql.DB) error {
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
		data, err := os.ReadFile(s.Path())
		if err != nil {
			t.Fatal(err)
		}
		if err = os.WriteFile(output, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
}
