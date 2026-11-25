package main

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/mattn/go-sqlite3"
)

func TestHostStorageHotJournal(t *testing.T) {
	for _, tc := range []struct {
		name, committedLedger, uncommittedLedger, failure string
	}{
		{name: "v13"},
		{name: "newer", committedLedger: "INSERT INTO schema_migrations VALUES (14,'future','2026-01-01')",
			uncommittedLedger: "DELETE FROM schema_migrations WHERE version=14", failure: "storage_schema_too_new"},
		{name: "below_12", committedLedger: "DELETE FROM schema_migrations WHERE version>=12",
			uncommittedLedger: "INSERT INTO schema_migrations VALUES (12,'012_session_reset_cleanup','2026-01-01')", failure: "storage_schema_too_old"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			path := filepath.Join(dir, "ibudo.sqlite")
			storage := newHostStorage(dir, false)
			if err := storage.withDatabase(context.Background(), func(db *sql.DB) error {
				if _, err := db.Exec(`WITH RECURSIVE n(i) AS (VALUES(0) UNION ALL SELECT i+1 FROM n WHERE i<63)
					INSERT INTO snippets SELECT printf('fixture-%d',i),'committed',hex(zeroblob(4096)),
					'2026-01-01T00:00:00Z','2026-01-01T00:00:00Z' FROM n`); err != nil {
					return err
				}
				if tc.committedLedger != "" {
					_, err := db.Exec(tc.committedLedger)
					return err
				}
				return nil
			}); err != nil {
				t.Fatal(err)
			}
			cmd := exec.Command(os.Args[0], "-test.run=^TestHostStorageInterruptedWriterProcess$")
			cmd.Env = append(os.Environ(), "IBUDO_HOT_JOURNAL_DB="+path, "IBUDO_HOT_JOURNAL_SQL="+tc.uncommittedLedger)
			if output, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("interrupted writer: %v\n%s", err, output)
			}
			before := readStartupFile(t, path)
			journal := readStartupFile(t, path+"-journal")
			db, err := openHostDatabase(path, "ro")
			if err != nil {
				t.Fatal(err)
			}
			var count int
			err = db.QueryRow("SELECT COUNT(*) FROM snippets").Scan(&count)
			db.Close()
			var sqliteError sqlite3.Error
			if !errors.As(err, &sqliteError) || sqliteError.ExtendedCode != sqlite3.ErrReadonlyRollback {
				t.Fatalf("fixture has no hot journal: %v", err)
			}
			h, err := newHostServices(dir, "restart")
			if err != nil {
				t.Fatal(err)
			}
			var out bytes.Buffer
			_, code := h.writeSnippetOperation(context.Background(), "read", strings.NewReader(`{"id":"fixture-0"}`), &out)
			if tc.failure != "" {
				if _, code = h.writeSessionOperation(context.Background(), "read", strings.NewReader("{}"), &out, ""); code != tc.failure {
					t.Errorf("layout failure = %q, want %q", code, tc.failure)
				}
				if !bytes.Equal(before, readStartupFile(t, path)) ||
					!bytes.Equal(journal, readStartupFile(t, path+"-journal")) {
					t.Error("refusal changed live database or journal bytes")
				}
				return
			}
			if code != "" || !strings.Contains(out.String(), `"title":"committed"`) {
				t.Errorf("read after crash = %q, %s", code, out.String())
			}
			if _, err := os.Stat(path + "-journal"); !os.IsNotExist(err) {
				t.Errorf("live journal still exists: %v", err)
			}
		})
	}
}

func TestHostStorageInterruptedWriterProcess(t *testing.T) {
	path := os.Getenv("IBUDO_HOT_JOURNAL_DB")
	if path == "" {
		t.Skip("only used to leave a real hot journal")
	}
	db, err := openHostDatabase(path, "rw")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec("PRAGMA journal_mode=DELETE; PRAGMA cache_size=4"); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if change := os.Getenv("IBUDO_HOT_JOURNAL_SQL"); change != "" {
		if _, err := tx.Exec(change); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := tx.Exec("UPDATE snippets SET title='uncommitted', body=hex(zeroblob(4096))"); err != nil {
		t.Fatal(err)
	}
	os.Exit(0) // Leave the dirty pages and journal as an interrupted process would.
}
