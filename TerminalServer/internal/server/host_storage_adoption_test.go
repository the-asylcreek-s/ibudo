package server

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
	"testing"

	"ibudo-terminal-server/internal/storage"
)

func TestHostStorageAdoptsLegacyFilename(t *testing.T) {
	t.Parallel()
	for _, name := range []string{"original", "wal_already_moved", "main_already_moved"} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			dir := t.TempDir()
			legacy := filepath.Join(dir, "ibudo.sqlite")
			current := filepath.Join(dir, "server.sqlite")
			fixture := storage.Open(legacy)
			if err := fixture.StartupFailure(); err != nil {
				t.Fatal(err)
			}
			cmd := exec.Command(os.Args[0], "-test.run=^TestHostStorageInterruptedWriterProcess$")
			cmd.Env = append(os.Environ(), "IBUDO_HOT_JOURNAL_DB="+legacy,
				"IBUDO_TEST_ORPHAN_WAL=1",
				"IBUDO_HOT_JOURNAL_SQL=INSERT INTO snippets VALUES ('wal','Kept','content','2026-01-01','2026-01-01')")
			if output, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("WAL writer: %v\n%s", err, output)
			}
			if info, err := os.Stat(legacy + "-wal"); err != nil || info.Size() == 0 {
				t.Fatalf("fixture has no committed WAL: %v", err)
			}
			if name == "wal_already_moved" {
				if err := os.Rename(legacy+"-wal", current+"-wal"); err != nil {
					t.Fatal(err)
				}
			}
			companions := []string{".generation", ".readiness.json", ".access-lock", ".backup-fixture", "-wal.corrupt-fixture"}
			for _, suffix := range companions {
				if err := os.WriteFile(legacy+suffix, []byte(suffix), 0600); err != nil {
					t.Fatal(err)
				}
			}
			if name == "main_already_moved" {
				for _, suffix := range []string{"-wal", "-shm", ".generation", ".readiness.json", ".backup-fixture", "-wal.corrupt-fixture", ""} {
					if err := os.Rename(legacy+suffix, current+suffix); err != nil {
						t.Fatal(err)
					}
				}
			}
			lock, err := os.OpenFile(legacy+".access-lock", os.O_RDWR, 0)
			if err != nil {
				t.Fatal(err)
			}
			if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX); err != nil {
				lock.Close()
				t.Fatal(err)
			}
			blocked := storage.New(dir, false).StartupFailure()
			// A child another test is starting can briefly inherit the file, so closing alone may not unlock it.
			if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_UN); err != nil {
				t.Fatal(err)
			}
			if err := lock.Close(); err != nil {
				t.Fatal(err)
			}
			if blocked != storage.ErrBusy {
				t.Fatalf("startup under the legacy access lock = %v, want storage_busy", blocked)
			}
			for attempt := 0; attempt < 2; attempt++ {
				storage := storage.New(dir, false)
				if err := storage.StartupFailure(); err != nil {
					t.Fatalf("start %d: %v", attempt, err)
				}
				if filepath.Base(storage.Path()) != "server.sqlite" || storage.Generation() != fixture.Generation() {
					t.Fatalf("start %d: path %q, generation %q", attempt, storage.Path(), storage.Generation())
				}
				if err := storage.WithDatabase(context.Background(), func(db *sql.DB) error {
					var title string
					if err := db.QueryRow("SELECT title FROM snippets WHERE id='wal'").Scan(&title); err != nil {
						return err
					}
					if title != "Kept" {
						t.Errorf("WAL row title = %q", title)
					}
					return nil
				}); err != nil {
					t.Fatal(err)
				}
				if matches, err := filepath.Glob(legacy + "*"); err != nil || len(matches) != 0 {
					t.Fatalf("start %d: legacy files %v, %v", attempt, matches, err)
				}
				for _, suffix := range companions {
					if got := string(readStartupFile(t, current+suffix)); got != suffix {
						t.Errorf("start %d: %s contents %q", attempt, suffix, got)
					}
				}
			}
		})
	}
}

func TestHostStorageRefusesBothDatabaseFilenames(t *testing.T) {
	t.Parallel()
	dir := t.TempDir()
	for _, name := range []string{"ibudo.sqlite", "server.sqlite"} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(name), 0600); err != nil {
			t.Fatal(err)
		}
	}
	err := storage.New(dir, false).StartupFailure()
	var failure storage.Failure
	if !errors.As(err, &failure) || failure != "storage_filename_conflict" {
		t.Fatalf("startup failure = %v, want storage_filename_conflict", err)
	}
	for _, name := range []string{"ibudo.sqlite", "server.sqlite"} {
		if got := string(readStartupFile(t, filepath.Join(dir, name))); got != name {
			t.Errorf("%s contents = %q", name, got)
		}
	}
}
