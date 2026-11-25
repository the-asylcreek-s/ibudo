package main

import (
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"time"
)

const hostV13MigrationID = "013_server_owned_storage"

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

func (s *hostStorage) create(movedPath string) error {
	generation, err := sshNewUUID()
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
	if legacy, err := os.ReadFile(path + ".generation"); err == nil && sshUUID(string(legacy)) {
		generation = string(legacy)
	} else {
		generation, err = sshNewUUID()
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
