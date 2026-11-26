package main

import (
	"context"
	"database/sql"
	"errors"
	"testing"
)

func TestHostStorageV15DropsLegacyClientTables(t *testing.T) {
	path := v14Fixture(t, 14)
	db, err := openHostDatabase(path, "rw")
	if err != nil {
		t.Fatal(err)
	}
	_, err = db.Exec(`INSERT INTO github_mutations
		(operation_id, checkout_root, github_host, repository, kind, request_fingerprint,
		 intent, phase, revision, created_at, updated_at)
		VALUES ('operation', '/repo', 'github.com', 'owner/repo', 'close', zeroblob(32),
		        '{}', 1, 1, '2026-01-01', '2026-01-01')`)
	if err := errors.Join(err, db.Close()); err != nil {
		t.Fatal(err)
	}

	storage := openHostStorage(path)
	if err := storage.startupFailure(); err != nil {
		t.Fatal(err)
	}
	if storage.generation != v14FixtureGeneration {
		t.Errorf("generation = %q, want %q", storage.generation, v14FixtureGeneration)
	}
	if err := storage.withDatabase(context.Background(), func(db *sql.DB) error {
		var version int
		var identifier string
		if err := db.QueryRow("SELECT version, identifier FROM schema_migrations ORDER BY version DESC LIMIT 1").Scan(&version, &identifier); err != nil {
			return err
		}
		if version != 15 || identifier != "015_drop_legacy_client_tables" {
			t.Errorf("latest migration = %d %q, want 15 015_drop_legacy_client_tables", version, identifier)
		}
		for query, want := range map[string]int{
			"SELECT COUNT(*) FROM sqlite_schema WHERE type = 'table' AND name IN ('command_usage', 'github_cache', 'file_tree_index', 'search_records', 'notification_records', 'recent_locations', 'git_repo_cache')": 0,
			"SELECT COUNT(*) FROM snippets WHERE id = 'snippet' AND body = 'host-data'":                            1,
			"SELECT COUNT(*) FROM github_mutations WHERE operation_id = 'operation' AND repository = 'owner/repo'": 1,
		} {
			var got int
			if err := db.QueryRow(query).Scan(&got); err != nil || got != want {
				t.Errorf("%s = %d, %v; want %d", query, got, err, want)
			}
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
}
