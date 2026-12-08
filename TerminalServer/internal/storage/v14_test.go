package storage

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

const v14FixtureGeneration = "11111111-2222-3333-4444-555555555555"

func TestHostStorageMigratesToV14(t *testing.T) {
	for _, version := range []int{0, 12, 13} {
		t.Run(fmt.Sprint(version), func(t *testing.T) {
			path := v14Fixture(t, version)
			s := Open(path)
			if err := s.StartupFailure(); err != nil {
				t.Fatal(err)
			}
			if !hostapi.ValidUUID(s.generation) || (version != 0 && s.generation != v14FixtureGeneration) {
				t.Fatalf("generation = %q", s.generation)
			}
			if err := s.WithDatabase(context.Background(), func(db *sql.DB) error {
				var identifier string
				if err := db.QueryRow("SELECT identifier FROM schema_migrations WHERE version = 14").Scan(&identifier); err != nil {
					return err
				}
				if identifier != "014_github_mutation_journal" {
					t.Errorf("migration 14 = %q", identifier)
				}
				var count int
				if err := db.QueryRow("SELECT COUNT(*) FROM github_mutations").Scan(&count); err != nil || count != 0 {
					t.Errorf("journal count = %d, %v", count, err)
				}
				if version != 0 {
					var body string
					if err := db.QueryRow("SELECT body FROM snippets WHERE id = 'snippet'").Scan(&body); err != nil || body != "host-data" {
						t.Errorf("fixture snippet = %q, %v", body, err)
					}
				}
				return nil
			}); err != nil {
				t.Fatal(err)
			}
			reopened := Open(path)
			if reopened.generation != s.generation || reopened.StartupFailure() != nil {
				t.Fatalf("reopen = %q, %v", reopened.generation, reopened.StartupFailure())
			}
		})
	}
}

func TestHostStorageV14LedgerFailureRollsBack(t *testing.T) {
	for _, version := range []int{12, 13} {
		t.Run(fmt.Sprint(version), func(t *testing.T) {
			path := v14Fixture(t, version)
			db, err := OpenDatabase(path, "rw")
			if err != nil {
				t.Fatal(err)
			}
			defer db.Close()
			if _, err := db.Exec(`CREATE TRIGGER reject_v14 BEFORE INSERT ON schema_migrations
				WHEN NEW.version = 14 BEGIN SELECT RAISE(ABORT, 'injected ledger failure'); END`); err != nil {
				t.Fatal(err)
			}
			s := Open(path)
			if s.StartupFailure() != ErrUnavailable {
				t.Fatalf("startup failure = %v", s.StartupFailure())
			}
			var gotVersion, journal, metadata int
			if err := db.QueryRow(`SELECT MAX(version),
				(SELECT COUNT(*) FROM sqlite_schema WHERE tbl_name = 'github_mutations'),
				(SELECT COUNT(*) FROM sqlite_schema WHERE name = 'host_storage_metadata')
				FROM schema_migrations`).Scan(&gotVersion, &journal, &metadata); err != nil {
				t.Fatal(err)
			}
			if gotVersion != version || journal != 0 || metadata != version-12 {
				t.Fatalf("after rollback: version %d, journal objects %d, metadata tables %d", gotVersion, journal, metadata)
			}
			checkV14FixtureData(t, db)
			if _, err := db.Exec("DROP TRIGGER reject_v14"); err != nil {
				t.Fatal(err)
			}
			s = Open(path)
			if s.StartupFailure() != nil || s.generation != v14FixtureGeneration {
				t.Fatalf("retry = %q, %v", s.generation, s.StartupFailure())
			}
		})
	}
}

func v14Fixture(t *testing.T, version int) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "server.sqlite")
	if version == 0 {
		return path
	}
	if err := os.WriteFile(path, nil, 0600); err != nil {
		t.Fatal(err)
	}
	db, err := OpenDatabase(path, "rw")
	if err != nil {
		t.Fatal(err)
	}
	const timestamp = "2026-01-01T00:00:00Z"
	err = withHostMigration(db, func(tx *sql.Tx) error {
		if _, err := tx.Exec(hostSchemaV12); err != nil {
			return err
		}
		for i, id := range hostV12MigrationIDs {
			if _, err := tx.Exec("INSERT INTO schema_migrations VALUES (?, ?, ?)", i+1, id, timestamp); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(`INSERT INTO github_cache VALUES ('pr', 'viewer-data', ?, ?);
			INSERT INTO snippets VALUES ('snippet', 'Kept', 'host-data', ?, ?);
			INSERT INTO command_usage VALUES ('command', 7, ?)`, timestamp, timestamp, timestamp, timestamp, timestamp); err != nil {
			return err
		}
		if version >= 13 {
			if err := applyHostV13(tx, v14FixtureGeneration, timestamp); err != nil {
				return err
			}
		}
		if version >= 14 {
			return applyHostV14(tx, timestamp)
		}
		return nil
	})
	if err := errors.Join(err, db.Close()); err != nil {
		t.Fatal(err)
	}
	if version == 12 {
		if err := os.WriteFile(path+".generation", []byte(v14FixtureGeneration), 0600); err != nil {
			t.Fatal(err)
		}
	}
	return path
}

func checkV14FixtureData(t *testing.T, db *sql.DB) {
	t.Helper()
	var viewer, host string
	var usage int
	err := db.QueryRow(`SELECT
		(SELECT payload FROM github_cache WHERE cache_key = 'pr'),
		(SELECT body FROM snippets WHERE id = 'snippet'),
		(SELECT use_count FROM command_usage WHERE action_id = 'command')`).Scan(&viewer, &host, &usage)
	if err != nil || viewer != "viewer-data" || host != "host-data" || usage != 7 {
		t.Fatalf("fixture data = %q, %q, %d, %v", viewer, host, usage, err)
	}
}

func TestHostStorageRefusesMismatchedServerLedgerIdentifiers(t *testing.T) {
	for _, version := range []int{13, 14, 15} {
		t.Run(fmt.Sprint(version), func(t *testing.T) {
			path := v14Fixture(t, min(version, 14))
			if version == 15 {
				if err := Open(path).StartupFailure(); err != nil {
					t.Fatal(err)
				}
			}
			db, err := OpenDatabase(path, "rw")
			if err != nil {
				t.Fatal(err)
			}
			_, writeErr := db.Exec("UPDATE schema_migrations SET identifier = 'wrong' WHERE version = ?", version)
			if err := errors.Join(writeErr, db.Close()); err != nil {
				t.Fatal(err)
			}
			before := readStartupFile(t, path)
			if err := Open(path).StartupFailure(); err != errStorageInvalidLedger {
				t.Fatalf("startup failure = %v", err)
			}
			if !bytes.Equal(before, readStartupFile(t, path)) {
				t.Fatal("refused database changed")
			}
		})
	}
}

func readStartupFile(t *testing.T, path string) []byte {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return data
}
