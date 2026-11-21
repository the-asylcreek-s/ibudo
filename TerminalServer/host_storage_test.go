package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func storageFixture(t *testing.T) (*hostStorage, hostStorageBinding) {
	t.Helper()
	dir := t.TempDir()
	binding := hostStorageBinding{filepath.Join(dir, "ibudo.sqlite"), "owner", 12, "generation-one"}
	db, err := sql.Open("sqlite3", binding.DatabasePath)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = db.Exec("CREATE TABLE schema_migrations(version INTEGER PRIMARY KEY)"); err != nil {
		t.Fatal(err)
	}
	for version := 1; version <= 12; version++ {
		if _, err = db.Exec("INSERT INTO schema_migrations VALUES (?)", version); err != nil {
			t.Fatal(err)
		}
	}
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	data, _ := json.Marshal(binding)
	for suffix, contents := range map[string][]byte{".access-lock": {}, ".readiness.json": data, ".generation": []byte(binding.DatabaseGeneration)} {
		if err = os.WriteFile(binding.DatabasePath+suffix, contents, 0600); err != nil {
			t.Fatal(err)
		}
	}
	s := newHostStorage(dir, "owner")
	if err = s.bind(context.Background(), binding); err != nil {
		t.Fatal(err)
	}
	return s, binding
}

func TestStorageBindingSurvivesRestart(t *testing.T) {
	s, b := storageFixture(t)
	s = newHostStorage(filepath.Dir(s.statePath), "owner")
	if err := s.withDatabase(context.Background(), func(db *sql.DB) error {
		_, err := db.Exec("CREATE TABLE sentinel(value TEXT)")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	// The persisted binding is installation-bound.
	other := newHostStorage(filepath.Dir(s.statePath), "other")
	if err := other.withDatabase(context.Background(), func(*sql.DB) error { return nil }); !errors.Is(err, errStorageBootstrapRequired) {
		t.Fatal(err)
	}
	if err := os.WriteFile(b.DatabasePath+".generation", []byte("replacement"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := s.withDatabase(context.Background(), func(*sql.DB) error { t.Fatal("stale database was opened"); return nil }); !errors.Is(err, errStorageBootstrapRequired) {
		t.Fatal(err)
	}
}

func TestStorageMissingDatabaseIsNeverCreated(t *testing.T) {
	s, b := storageFixture(t)
	if err := os.Remove(b.DatabasePath); err != nil {
		t.Fatal(err)
	}
	if err := s.withDatabase(context.Background(), func(*sql.DB) error { t.Fatal("missing database opened"); return nil }); !errors.Is(err, errStorageUnavailable) {
		t.Fatal(err)
	}
	if _, err := os.Stat(b.DatabasePath); !os.IsNotExist(err) {
		t.Fatal("created missing database", err)
	}
}

func TestStorageLeaseCoversOperationAndClosesBeforeRecovery(t *testing.T) {
	s, b := storageFixture(t)
	entered, release, done := make(chan struct{}), make(chan struct{}), make(chan error, 1)
	go func() {
		done <- s.withDatabase(context.Background(), func(db *sql.DB) error { close(entered); <-release; return db.Ping() })
	}()
	<-entered
	lock, err := os.OpenFile(b.DatabasePath+".access-lock", os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err == nil {
		t.Fatal("exclusive recovery lease overlapped database operation")
	}
	close(release)
	select {
	case err = <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("operation blocked")
	}
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		t.Fatal(err)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	if err = os.Rename(b.DatabasePath, b.DatabasePath+".old"); err != nil {
		t.Fatal(err)
	}
}

func TestStorageLeaseWaitHonorsCancellation(t *testing.T) {
	s, b := storageFixture(t)
	lock, err := os.OpenFile(b.DatabasePath+".access-lock", os.O_RDWR, 0)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
		t.Fatal(err)
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if err = s.withDatabase(ctx, func(*sql.DB) error { t.Fatal("opened during recovery"); return nil }); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
}

// The app writes this database too. A transaction that read before taking the
// write lock fails its own write at once if the app wrote in between, so the
// owner holds the lock from the start and the app's busy wait orders the two.
func TestStorageTransactionHoldsTheWriteLockBeforeReading(t *testing.T) {
	s, b := storageFixture(t)
	app, err := sql.Open("sqlite3", "file:"+b.DatabasePath+"?_busy_timeout=0")
	if err != nil {
		t.Fatal(err)
	}
	defer app.Close()
	if _, err = app.Exec("CREATE TABLE counter(value INTEGER)"); err != nil {
		t.Fatal(err)
	}
	err = s.withDatabase(context.Background(), func(db *sql.DB) error {
		tx, err := db.Begin()
		if err != nil {
			return err
		}
		defer tx.Rollback()
		var count int
		if err := tx.QueryRow("SELECT COUNT(*) FROM counter").Scan(&count); err != nil {
			return err
		}
		if _, err := app.Exec("BEGIN IMMEDIATE"); err == nil {
			t.Fatal("app began a write between the owner's read and write")
		}
		if _, err := tx.Exec("INSERT INTO counter VALUES (2)"); err != nil {
			return err
		}
		return tx.Commit()
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err = app.Exec("INSERT INTO counter VALUES (1)"); err != nil {
		t.Fatal(err)
	}
}

func TestStorageRejectsUnsupportedAndCorruptSchema(t *testing.T) {
	for _, change := range []string{"DELETE FROM schema_migrations WHERE version=7", "INSERT INTO schema_migrations VALUES(13)", "DROP TABLE schema_migrations"} {
		t.Run(change, func(t *testing.T) {
			s, b := storageFixture(t)
			db, err := sql.Open("sqlite3", b.DatabasePath)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = db.Exec(change); err != nil {
				t.Fatal(err)
			}
			db.Close()
			if err = s.withDatabase(context.Background(), func(*sql.DB) error { t.Fatal("unsupported schema opened"); return nil }); err == nil {
				t.Fatal("accepted unsupported schema")
			}
		})
	}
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
		data, err := os.ReadFile(s.binding.DatabasePath)
		if err != nil {
			t.Fatal(err)
		}
		if err = os.WriteFile(output, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
}

func TestStorageTightensLegacyDatabaseAndWAL(t *testing.T) {
	s, b := storageFixture(t)
	legacy, err := sql.Open("sqlite3", b.DatabasePath)
	if err != nil {
		t.Fatal(err)
	}
	defer legacy.Close()
	legacy.SetMaxOpenConns(1)
	if _, err := legacy.Exec("PRAGMA journal_mode=WAL; CREATE TABLE legacy (id INTEGER)"); err != nil {
		t.Fatal(err)
	}
	for _, suffix := range []string{"", "-wal", "-shm"} {
		if err := os.Chmod(b.DatabasePath+suffix, 0644); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.withDatabase(context.Background(), func(*sql.DB) error {
		for _, suffix := range []string{"", "-wal", "-shm"} {
			assertStorageFileOwnerOnly(t, b.DatabasePath+suffix)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func TestStorageCreatesRollbackJournalOwnerOnly(t *testing.T) {
	s, b := storageFixture(t)
	ctx := context.Background()
	if err := os.Chmod(b.DatabasePath, 0644); err != nil {
		t.Fatal(err)
	}
	if err := s.withDatabase(ctx, func(db *sql.DB) error {
		tx, err := db.BeginTx(ctx, nil)
		if err != nil {
			return err
		}
		defer tx.Rollback()
		if _, err := tx.ExecContext(ctx, "CREATE TABLE example (id INTEGER)"); err != nil {
			return err
		}
		assertStorageFileOwnerOnly(t, b.DatabasePath+"-journal")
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

func TestSelfCheckValidatesBoundStorageWithoutWriting(t *testing.T) {
	storage, binding := storageFixture(t)
	dir := filepath.Dir(storage.statePath)
	id, err := loadHostIdentity(dir)
	if err != nil {
		t.Fatal(err)
	}
	binding.InstallationID = id
	data, err := json.Marshal(binding)
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{storage.statePath, binding.DatabasePath + ".readiness.json"} {
		if err := os.WriteFile(path, data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	db, err := sql.Open("sqlite3", binding.DatabasePath)
	if err != nil {
		t.Fatal(err)
	}
	defer db.Close()
	if _, err := db.Exec("PRAGMA journal_mode=WAL"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("DELETE FROM schema_migrations WHERE version = 12"); err != nil {
		t.Fatal(err)
	}
	if err := checkServerState(dir); !errors.Is(err, errStorageBootstrapRequired) {
		t.Fatalf("invalid schema check = %v", err)
	}
	if _, err := db.Exec("INSERT INTO schema_migrations VALUES (12)"); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(binding.DatabasePath, 0640); err != nil {
		t.Fatal(err)
	}
	if err := checkServerState(dir); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(binding.DatabasePath)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0640 {
		t.Fatalf("preflight changed database permissions to %v", info.Mode().Perm())
	}
	if err := db.Close(); err != nil {
		t.Fatal(err)
	}
	if err := checkServerState(dir); err != nil {
		t.Fatalf("preflight on a closed WAL database: %v", err)
	}
	for _, suffix := range []string{"-wal", "-shm"} {
		if _, err := os.Stat(binding.DatabasePath + suffix); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("preflight left %s: %v", suffix, err)
		}
	}

}
