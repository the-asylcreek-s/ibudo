package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"net/url"
	"os"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	_ "github.com/mattn/go-sqlite3"
)

const hostStorageSchemaVersion = 12

var errStorageBootstrapRequired = errors.New("storage_bootstrap_required")
var errStorageUnavailable = errors.New("storage_unavailable")

type hostStorageBinding struct {
	DatabasePath       string `json:"databasePath"`
	InstallationID     string `json:"installationID"`
	SchemaVersion      int    `json:"schemaVersion"`
	DatabaseGeneration string `json:"databaseGeneration"`
}

type hostStorage struct {
	mu             sync.RWMutex
	statePath      string
	installationID string
	binding        *hostStorageBinding
}

func newHostStorage(dir, installationID string) *hostStorage {
	s := &hostStorage{statePath: filepath.Join(dir, "storage-binding.json"), installationID: installationID}
	data, err := os.ReadFile(s.statePath)
	var binding hostStorageBinding
	if err == nil && json.Unmarshal(data, &binding) == nil && s.validBinding(binding) {
		s.binding = &binding
	}
	return s
}

func (s *hostStorage) validBinding(b hostStorageBinding) bool {
	return filepath.IsAbs(b.DatabasePath) && filepath.Clean(b.DatabasePath) == b.DatabasePath && b.InstallationID == s.installationID && b.SchemaVersion == hostStorageSchemaVersion && b.DatabaseGeneration != ""
}

// Bind is called only after native bootstrap has completed. The readiness file
// is written under its exclusive lease, so replaced databases cannot inherit a
// stale binding from a previous server process.
func (s *hostStorage) bind(ctx context.Context, binding hostStorageBinding) error {
	if !s.validBinding(binding) {
		return errStorageBootstrapRequired
	}
	if err := s.withBinding(ctx, binding, false, func(*sql.DB) error { return nil }); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := json.Marshal(binding)
	if err != nil {
		return err
	}
	file, err := os.CreateTemp(filepath.Dir(s.statePath), ".storage-binding-*")
	if err != nil {
		return err
	}
	defer os.Remove(file.Name())
	if _, err = file.Write(data); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = os.Rename(file.Name(), s.statePath); err != nil {
		return err
	}
	s.binding = &binding
	return nil
}

func (s *hostStorage) withDatabase(ctx context.Context, operation func(*sql.DB) error) error {
	s.mu.RLock()
	if s.binding == nil {
		s.mu.RUnlock()
		return errStorageBootstrapRequired
	}
	binding := *s.binding
	s.mu.RUnlock()
	return s.withBinding(ctx, binding, false, operation)
}

func (s *hostStorage) withBinding(ctx context.Context, binding hostStorageBinding, readOnly bool, operation func(*sql.DB) error) error {
	// Do not create a database, lock, or directory before native bootstrap.
	lockMode := os.O_RDWR
	if readOnly {
		lockMode = os.O_RDONLY
	}
	lock, err := os.OpenFile(binding.DatabasePath+".access-lock", lockMode, 0)
	if err != nil {
		return errStorageBootstrapRequired
	}
	defer lock.Close()
	for {
		err = syscall.Flock(int(lock.Fd()), syscall.LOCK_SH|syscall.LOCK_NB)
		if err == syscall.EINTR {
			continue
		}
		if err != syscall.EWOULDBLOCK {
			break
		}
		timer := time.NewTimer(10 * time.Millisecond)
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
	if err != nil {
		return errStorageUnavailable
	}
	defer syscall.Flock(int(lock.Fd()), syscall.LOCK_UN)
	if ctx.Err() != nil {
		return ctx.Err()
	}
	data, err := os.ReadFile(binding.DatabasePath + ".readiness.json")
	var readiness hostStorageBinding
	if err != nil || json.Unmarshal(data, &readiness) != nil || readiness != binding {
		return errStorageBootstrapRequired
	}
	generation, err := os.ReadFile(binding.DatabasePath + ".generation")
	if err != nil || string(generation) != binding.DatabaseGeneration {
		return errStorageBootstrapRequired
	}
	uri := url.URL{Scheme: "file", Path: binding.DatabasePath}
	// Deferred transactions fail at once, without the busy wait, when the app
	// writes between this owner's read and its write.
	query := url.Values{"mode": {"rw"}, "_foreign_keys": {"on"}, "_busy_timeout": {"5000"}, "_txlock": {"immediate"}}
	if readOnly {
		query.Set("mode", "ro")
		query.Set("readonly_shm", "1")
		// A checkpointed WAL database can have no sidecars. Read the main file
		// in that case so SQLite does not create a WAL just to check the schema.
		// Native schema migrations hold the exclusive access lease.
		_, walErr := os.Stat(binding.DatabasePath + "-wal")
		_, journalErr := os.Stat(binding.DatabasePath + "-journal")
		if errors.Is(walErr, os.ErrNotExist) && errors.Is(journalErr, os.ErrNotExist) {
			query.Set("immutable", "1")
		}
	} else {
		// SQLite derives the permissions of new sidecars from the database.
		for _, suffix := range []string{"", "-wal", "-shm", "-journal"} {
			_ = os.Chmod(binding.DatabasePath+suffix, 0600)
		}
	}
	uri.RawQuery = query.Encode()
	db, err := sql.Open("sqlite3", uri.String())
	if err != nil {
		return errStorageUnavailable
	}
	// Closing inside the lease is essential: recovery may replace this inode.
	defer db.Close()
	db.SetMaxOpenConns(1)
	var version, minimum, count int
	if err = db.QueryRowContext(ctx, "SELECT COALESCE(MAX(version), 0), COALESCE(MIN(version), 0), COUNT(DISTINCT version) FROM schema_migrations").Scan(&version, &minimum, &count); err != nil {
		return errStorageUnavailable
	}
	if version != hostStorageSchemaVersion || minimum != 1 || count != hostStorageSchemaVersion {
		return errStorageBootstrapRequired
	}
	return operation(db)
}
