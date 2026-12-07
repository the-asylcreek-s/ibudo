package main

import (
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

const hostV13MigrationID = "013_server_owned_storage"
const hostV14MigrationID = "014_github_mutation_journal"
const hostV15MigrationID = "015_drop_legacy_client_tables"

const hostSchemaV13 = `
CREATE TABLE host_storage_metadata (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  generation TEXT NOT NULL
);
`

func applyHostV13(tx *sql.Tx, generation, timestamp string) error {
	if _, err := tx.Exec(hostSchemaV13); err != nil {
		return err
	}
	if _, err := tx.Exec("INSERT INTO host_storage_metadata VALUES (1, ?)", generation); err != nil {
		return err
	}
	_, err := tx.Exec("INSERT INTO schema_migrations VALUES (13, ?, ?)", hostV13MigrationID, timestamp)
	return err
}

const hostSchemaV14 = `
CREATE TABLE github_mutations (
  operation_id TEXT PRIMARY KEY NOT NULL,
  checkout_root TEXT NOT NULL,
  github_host TEXT NOT NULL,
  repository TEXT NOT NULL,
  kind TEXT NOT NULL,
  request_fingerprint BLOB NOT NULL CHECK (length(request_fingerprint) = 32),
  intent TEXT,
  phase INTEGER NOT NULL,
  revision INTEGER NOT NULL,
  published INTEGER NOT NULL DEFAULT 0 CHECK (published IN (0, 1)),
  cleanup_completed INTEGER NOT NULL DEFAULT 0,
  result TEXT,
  created_at TEXT NOT NULL,
  updated_at TEXT NOT NULL,
  finished_at TEXT,
  CHECK ((finished_at IS NULL AND intent IS NOT NULL AND result IS NULL)
      OR (finished_at IS NOT NULL AND intent IS NULL AND result IS NOT NULL))
);
CREATE UNIQUE INDEX idx_github_mutations_unfinished_repo
  ON github_mutations (github_host, repository) WHERE finished_at IS NULL;
`

func applyHostV14(tx *sql.Tx, timestamp string) error {
	if _, err := tx.Exec(hostSchemaV14); err != nil {
		return err
	}
	_, err := tx.Exec("INSERT INTO schema_migrations VALUES (14, ?, ?)", hostV14MigrationID, timestamp)
	return err
}

const hostSchemaV15 = `
DROP TABLE command_usage;
DROP TABLE github_cache;
DROP TABLE file_tree_index;
DROP TABLE search_records;
DROP TABLE notification_records;
DROP TABLE recent_locations;
DROP TABLE git_repo_cache;
`

func applyHostV15(tx *sql.Tx, timestamp string) error {
	if _, err := tx.Exec(hostSchemaV15); err != nil {
		return err
	}
	_, err := tx.Exec("INSERT INTO schema_migrations VALUES (15, ?, ?)", hostV15MigrationID, timestamp)
	return err
}

func (s *hostStorage) create(movedPath string) error {
	generation, err := hostapi.NewUUID()
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(s.databasePath), ".ibudo-create-*")
	if err != nil {
		return err
	}
	tempPath := file.Name()
	defer os.Remove(tempPath)
	if err := file.Close(); err != nil {
		return err
	}
	db, err := openHostDatabase(tempPath, "rw")
	if err != nil {
		return err
	}
	now := time.Now().UTC().Format(time.RFC3339)
	err = withHostMigration(db, func(tx *sql.Tx) error {
		if _, err := tx.Exec(hostSchemaV12); err != nil {
			return err
		}
		for index, id := range hostV12MigrationIDs {
			if _, err := tx.Exec("INSERT INTO schema_migrations VALUES (?, ?, ?)", index+1, id, now); err != nil {
				return err
			}
		}
		if err := applyHostV13(tx, generation, now); err != nil {
			return err
		}
		if err := applyHostV14(tx, now); err != nil {
			return err
		}
		if err := applyHostV15(tx, now); err != nil {
			return err
		}
		if movedPath == "" {
			return nil
		}
		_, err := tx.Exec(`INSERT INTO storage_recovery_events
			(id,original_path,moved_path,reason,metadata_path,created_at)
			VALUES (?, ?, ?, 'SQLite corruption at open', '', ?)`,
			generation, s.databasePath, movedPath, now)
		return err
	})
	if err := errors.Join(err, db.Close()); err != nil {
		return err
	}
	if s.beforeCreatePublish != nil {
		if err := s.beforeCreatePublish(); err != nil {
			return err
		}
	}
	if err := os.Link(tempPath, s.databasePath); err != nil {
		return err
	}
	s.generation = generation
	s.recovered = movedPath != ""
	return nil
}

func upgradeV12(path string, tx *sql.Tx) (string, error) {
	generation := ""
	if legacy, err := os.ReadFile(path + ".generation"); err == nil && hostapi.ValidUUID(string(legacy)) {
		generation = string(legacy)
	} else {
		generation, err = hostapi.NewUUID()
		if err != nil {
			return "", err
		}
	}
	// VACUUM INTO needs its own connection. The migration transaction keeps
	// the committed snapshot stable by holding the SQLite writer lock.
	reader, err := openHostDatabase(path, "ro")
	if err != nil {
		return "", err
	}
	defer reader.Close()
	now := time.Now().UTC()
	if err := backupHostDatabase(reader, path, now); err != nil {
		return "", err
	}
	return generation, applyHostV13(tx, generation, now.Format(time.RFC3339))
}

func withHostMigration(db *sql.DB, migrate func(*sql.Tx) error) error {
	tx, err := db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	if err := migrate(tx); err != nil {
		return err
	}
	return tx.Commit()
}

func backupHostDatabase(db *sql.DB, path string, now time.Time) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".ibudo-backup-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	defer file.Close()
	if _, err := db.Exec("VACUUM INTO ?", file.Name()); err != nil {
		return err
	}
	if err := file.Sync(); err != nil {
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	if err := os.Rename(file.Name(), path+".backup-"+storageTimestamp(now)); err != nil {
		return err
	}
	dir, err := os.Open(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return dir.Sync()
}

func quarantineHostDatabase(path string) (string, error) {
	suffix := ".corrupt-" + storageTimestamp(time.Now().UTC())
	var moved []string
	for _, companion := range []string{"", "-wal", "-shm", "-journal"} {
		source := path + companion
		err := os.Rename(source, source+suffix)
		if companion != "" && errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			for _, file := range moved {
				err = errors.Join(err, os.Rename(file+suffix, file))
			}
			return "", err
		}
		moved = append(moved, source)
	}
	return path + suffix, nil
}

func storageTimestamp(now time.Time) string {
	return now.Format("2006-01-02T150405.000000000Z")
}
