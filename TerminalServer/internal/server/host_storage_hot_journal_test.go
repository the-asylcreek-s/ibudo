package server

import (
	"bufio"
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/mattn/go-sqlite3"

	"ibudo-terminal-server/internal/hostapi"
	"ibudo-terminal-server/internal/storage"
)

func TestHostStorageHotJournal(t *testing.T) {
	t.Parallel()
	for _, tc := range []struct {
		name, committedLedger, uncommittedLedger, failure string
	}{
		{name: "current"},
		{name: "newer", committedLedger: "INSERT INTO schema_migrations VALUES (999,'future','2026-01-01')",
			uncommittedLedger: "DELETE FROM schema_migrations WHERE version=999", failure: "storage_schema_too_new"},
		{name: "below_12", committedLedger: "DELETE FROM schema_migrations WHERE version>=12",
			uncommittedLedger: "INSERT INTO schema_migrations VALUES (12,'012_session_reset_cleanup','2026-01-01')", failure: "storage_schema_too_old"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			dir := t.TempDir()
			path := filepath.Join(dir, "server.sqlite")
			store := storage.New(dir, false)
			if err := store.WithDatabase(context.Background(), func(db *sql.DB) error {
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
			// The previous server is gone. A database left in WAL mode cannot hold a
			// rollback journal, so give the writer process a rollback-mode file.
			if err := store.Close(); err != nil {
				t.Fatal(err)
			}
			rollback, err := storage.OpenDatabase(path, "rw")
			if err != nil {
				t.Fatal(err)
			}
			_, err = rollback.Exec("PRAGMA journal_mode=DELETE")
			rollback.Close()
			if err != nil {
				t.Fatal(err)
			}
			committed := readStartupFile(t, path)
			cmd := exec.Command(os.Args[0], "-test.run=^TestHostStorageInterruptedWriterProcess$")
			cmd.Env = append(os.Environ(), "IBUDO_HOT_JOURNAL_DB="+path, "IBUDO_HOT_JOURNAL_SQL="+tc.uncommittedLedger)
			if output, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("interrupted writer: %v\n%s", err, output)
			}
			db, err := storage.OpenDatabase(path, "ro")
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
				if !bytes.Equal(committed, readStartupFile(t, path)) {
					t.Error("refused database differs from the committed bytes after rollback")
				}
				if inventory, err := filepath.Glob(path + ".*"); err != nil || len(inventory) != 0 {
					t.Fatalf("refused database artifacts: %v, %v", inventory, err)
				}
			} else if code != "" || !strings.Contains(out.String(), `"title":"committed"`) {
				t.Errorf("read after crash = %q, %s", code, out.String())
			}
			if _, err := os.Stat(path + "-journal"); !os.IsNotExist(err) {
				t.Errorf("live journal still exists: %v", err)
			}
		})
	}
}

func TestHostStorageWaitsForLiveRollbackJournalWriter(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	path := filepath.Join(dir, "server.sqlite")
	if store := storage.New(dir, false); store.StartupFailure() != nil {
		t.Fatal(store.StartupFailure())
	}
	cmd := exec.Command(os.Args[0], "-test.run=^TestHostStorageInterruptedWriterProcess$")
	cmd.Env = append(os.Environ(), "IBUDO_HOT_JOURNAL_DB="+path, "IBUDO_HOT_JOURNAL_HOLD=1")
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	waited := false
	defer func() {
		if !waited {
			stdin.Close()
			if err := cmd.Wait(); err != nil {
				t.Error(err)
			}
		}
	}()
	if line, err := bufio.NewReader(stdout).ReadString('\n'); err != nil || line != "writer ready\n" {
		t.Fatalf("writer failed to start: %q, %v", line, err)
	}
	main := readStartupFile(t, path)
	journal := readStartupFile(t, path+"-journal")
	h, err := newHostServices(dir, "live-writer")
	if err != nil {
		t.Fatal(err)
	}
	if code := storage.FailureCode(h.storage.StartupFailure()); code != "storage_busy" {
		t.Errorf("startup while writer still holds the lock: %q, want storage_busy", code)
	}
	if inventory, err := filepath.Glob(path + "*.corrupt-*"); err != nil || len(inventory) != 0 {
		t.Fatalf("quarantine inventory: %v, %v", inventory, err)
	}
	if !bytes.Equal(main, readStartupFile(t, path)) || !bytes.Equal(journal, readStartupFile(t, path+"-journal")) {
		t.Error("startup changed database or journal while the writer was active")
	}
	stdin.Close()
	err = cmd.Wait()
	waited = true
	if err != nil {
		t.Fatal(err)
	}
	owner := context.WithValue(context.Background(), hostPeerKey{}, hostPeerAuthorization{directOwnerGUI: true})
	req := hostapi.Request{Version: hostapi.Version, ID: "retry", Identity: &h.identity, Method: "storage.status", Payload: json.RawMessage("{}")}
	reply := h.execute(owner, req)
	var status hostStorageStatus
	if err := json.Unmarshal(reply.Result, &status); reply.Error != nil || err != nil || status.SchemaVersion != storage.SchemaVersion {
		t.Fatalf("retry after writer rolled back: %s, %+v, %v", reply.Result, reply.Error, err)
	}
}

func TestHostStorageInterruptedWriterProcess(t *testing.T) {
	path := os.Getenv("IBUDO_HOT_JOURNAL_DB")
	if path == "" {
		t.Skip("only used to leave a real hot journal")
	}
	db, err := storage.OpenDatabase(path, "rw")
	if err != nil {
		t.Fatal(err)
	}
	if os.Getenv("IBUDO_TEST_ORPHAN_WAL") != "" {
		change := os.Getenv("IBUDO_HOT_JOURNAL_SQL")
		if change == "" {
			change = "INSERT INTO schema_migrations VALUES (999,'future','2026-01-01')"
		}
		if _, err := db.Exec("PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; " + change); err != nil {
			t.Fatal(err)
		}
		os.Exit(0) // Leave committed WAL frames without a writer connection.
	}
	if _, err := db.Exec("PRAGMA journal_mode=DELETE; PRAGMA cache_size=4"); err != nil {
		t.Fatal(err)
	}
	tx, err := db.Begin()
	if err != nil {
		t.Fatal(err)
	}
	if os.Getenv("IBUDO_HOT_JOURNAL_HOLD") != "" {
		if _, err := tx.Exec("INSERT INTO schema_migrations VALUES (?,'pending','2026-01-01')", storage.SchemaVersion+1); err != nil {
			t.Fatal(err)
		}
		fmt.Println("writer ready")
		if _, err := io.Copy(io.Discard, os.Stdin); err != nil {
			t.Fatal(err)
		}
		if err := tx.Rollback(); err != nil {
			t.Fatal(err)
		}
		return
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
