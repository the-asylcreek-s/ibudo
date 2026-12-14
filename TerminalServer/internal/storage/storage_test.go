package storage

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func storageFixture(t *testing.T) (*Store, string) {
	t.Helper()
	s := New(t.TempDir(), false)
	if s.startupError != nil {
		t.Fatal(s.startupError)
	}
	return s, s.databasePath
}

func TestStorageCreatesWALOwnerOnly(t *testing.T) {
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
		assertStorageFileOwnerOnly(t, path+"-wal")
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

func TestStoragePoolIsReusedAndUsesWAL(t *testing.T) {
	s, path := storageFixture(t)
	ctx := context.Background()
	var first *sql.DB
	for range 3 {
		if err := s.WithDatabase(ctx, func(db *sql.DB) error {
			if first == nil {
				first = db
			} else if db != first {
				t.Error("a new database handle was opened")
			}
			var mode string
			var synchronous int
			if err := db.QueryRow("PRAGMA journal_mode").Scan(&mode); err != nil {
				return err
			}
			if err := db.QueryRow("PRAGMA synchronous").Scan(&synchronous); err != nil {
				return err
			}
			if mode != "wal" || synchronous != 1 {
				t.Errorf("journal_mode=%s synchronous=%d, want wal and NORMAL(1)", mode, synchronous)
			}
			var foreignKeys int
			if err := db.QueryRow("PRAGMA foreign_keys").Scan(&foreignKeys); err != nil || foreignKeys != 1 {
				t.Errorf("foreign_keys=%d (%v)", foreignKeys, err)
			}
			return nil
		}); err != nil {
			t.Fatal(err)
		}
	}
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}
	// The last connection's close checkpoints and removes the log.
	if _, err := os.Stat(path + "-wal"); !os.IsNotExist(err) {
		t.Fatalf("WAL left after Close: %v", err)
	}
	if err := s.WithDatabase(ctx, func(*sql.DB) error { return nil }); FailureCode(err) != string(ErrUnavailable) {
		t.Fatalf("a closed store served a request: %v", err)
	}
}

func TestStorageCommitsSurviveReopenWithoutClose(t *testing.T) {
	dir := t.TempDir()
	first := New(dir, false)
	ctx := context.Background()
	if err := first.WithDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec("INSERT INTO snippets VALUES ('kept','Kept','content','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	// A crash leaves the WAL and the pooled connection behind.
	second := New(dir, false)
	if err := second.StartupFailure(); err != nil {
		t.Fatal(err)
	}
	if err := second.WithDatabase(ctx, func(db *sql.DB) error {
		var title string
		return db.QueryRow("SELECT title FROM snippets WHERE id='kept'").Scan(&title)
	}); err != nil {
		t.Fatalf("the committed row was lost: %v", err)
	}
}

func TestPublishStartupReopensThePoolOnTheNewDatabase(t *testing.T) {
	ctx := context.Background()
	current, _ := storageFixture(t)
	replacement, _ := storageFixture(t)
	if err := replacement.WithDatabase(ctx, func(db *sql.DB) error {
		_, err := db.Exec("INSERT INTO snippets VALUES ('replacement','R','content','2026-01-01T00:00:00Z','2026-01-01T00:00:00Z')")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	var old *sql.DB
	if err := current.WithDatabase(ctx, func(db *sql.DB) error { old = db; return nil }); err != nil {
		t.Fatal(err)
	}
	current.PublishStartup(replacement)
	if err := current.WithDatabase(ctx, func(db *sql.DB) error {
		if db == old {
			t.Error("the pool still points at the previous file")
		}
		var count int
		if err := db.QueryRow("SELECT COUNT(*) FROM snippets WHERE id='replacement'").Scan(&count); err != nil {
			return err
		}
		if count != 1 {
			t.Errorf("published database not in use: %d rows", count)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func TestBusyTimeoutChangeReopensThePool(t *testing.T) {
	s, _ := storageFixture(t)
	ctx := context.Background()
	var first *sql.DB
	if err := s.WithDatabase(ctx, func(db *sql.DB) error { first = db; return nil }); err != nil {
		t.Fatal(err)
	}
	s.BusyTimeout = 50 * time.Millisecond
	if err := s.WithDatabase(ctx, func(db *sql.DB) error {
		var timeout int
		if err := db.QueryRow("PRAGMA busy_timeout").Scan(&timeout); err != nil {
			return err
		}
		if db == first || timeout != 50 {
			t.Errorf("busy_timeout=%d on the old handle=%v", timeout, db == first)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}

func TestReadPoolIgnoresWriteReservationAndRejectsWrites(t *testing.T) {
	s, _ := storageFixture(t)
	ctx := context.Background()
	if err := s.WithDatabase(ctx, func(db *sql.DB) error {
		_, err := db.ExecContext(ctx, "CREATE TABLE example (id INTEGER)")
		return err
	}); err != nil {
		t.Fatal(err)
	}
	s.BusyTimeout = 50 * time.Millisecond
	// go-sqlite3 ignores TxOptions.ReadOnly, so only the read pool can pass a held write reservation.
	writer, err := s.database()
	if err != nil {
		t.Fatal(err)
	}
	tx, err := writer.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback()
	if _, err := tx.ExecContext(ctx, "INSERT INTO example VALUES (1)"); err != nil {
		t.Fatal(err)
	}
	if err := s.WithReadDatabase(ctx, func(db *sql.DB) error {
		read, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return err
		}
		defer read.Rollback()
		var count int
		if err := read.QueryRowContext(ctx, "SELECT COUNT(*) FROM example").Scan(&count); err != nil || count != 0 {
			t.Errorf("read while writer holds the reservation: count=%d err=%v", count, err)
		}
		if _, err := read.ExecContext(ctx, "INSERT INTO example VALUES (2)"); err == nil {
			t.Error("read pool accepted a write")
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}
