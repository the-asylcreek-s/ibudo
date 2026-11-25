package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"log"
	"net/url"
	"os"
	"path/filepath"
	"sync"

	"github.com/mattn/go-sqlite3"
)

const hostStorageSchemaVersion = 13

type storageFailure string

func (f storageFailure) Error() string { return string(f) }

const (
	errStorageUnavailable   storageFailure = "storage_unavailable"
	errStorageSchemaTooOld  storageFailure = "storage_schema_too_old"
	errStorageSchemaTooNew  storageFailure = "storage_schema_too_new"
	errStorageInvalidLedger storageFailure = "storage_invalid_ledger"
)

func storageFailureCode(err error) string {
	var failure storageFailure
	if errors.As(err, &failure) {
		return string(failure)
	}
	return ""
}

type hostStorage struct {
	readinessMu  sync.RWMutex
	databasePath string
	generation   string
	recovered    bool
	startupError error
}

func hostDatabasePath(stateDir string, macStorage bool) string {
	if macStorage {
		stateDir = filepath.Dir(stateDir)
	}
	return filepath.Join(stateDir, "ibudo.sqlite")
}

func newHostStorage(dir string, macStorage bool) *hostStorage {
	return openHostStorage(hostDatabasePath(dir, macStorage))
}

func openHostStorage(path string) *hostStorage {
	s := &hostStorage{databasePath: path}
	if err := s.start(); err != nil {
		log.Printf("host storage startup: %v", err)
		s.startupError = errStorageUnavailable
		if storageFailureCode(err) != "" {
			s.startupError = err
		}
	}
	return s
}

func (s *hostStorage) startupFailure() error {
	if s == nil {
		return errStorageUnavailable
	}
	s.readinessMu.RLock()
	defer s.readinessMu.RUnlock()
	return s.startupError
}

// The retry publishes once preparation is over. Path and generation stay
// immutable after storage is ready, so ordinary requests only need the gate.
func (s *hostStorage) publishStartup(opened *hostStorage) {
	s.readinessMu.Lock()
	defer s.readinessMu.Unlock()
	s.databasePath = opened.databasePath
	s.generation = opened.generation
	s.recovered = s.recovered || opened.recovered
	s.startupError = opened.startupError
}

func (s *hostStorage) withDatabase(ctx context.Context, operation func(*sql.DB) error) error {
	if err := s.startupFailure(); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	db, err := openHostDatabase(s.databasePath, "rw")
	if err != nil {
		return errStorageUnavailable
	}
	defer db.Close()
	if err = db.PingContext(ctx); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return errStorageUnavailable
	}
	return operation(db)
}

func openHostDatabase(path, mode string) (*sql.DB, error) {
	uri := url.URL{Scheme: "file", Path: path}
	query := url.Values{
		"mode": {mode}, "_foreign_keys": {"on"}, "_busy_timeout": {"5000"}, "_txlock": {"immediate"},
	}
	if mode == "immutable" {
		query.Set("mode", "ro")
		query.Set("immutable", "1")
	}
	uri.RawQuery = query.Encode()
	db, err := sql.Open("sqlite3", uri.String())
	if err == nil {
		db.SetMaxOpenConns(1)
	}
	return db, err
}

func (s *hostStorage) start() error {
	info, err := os.Stat(s.databasePath)
	if errors.Is(err, os.ErrNotExist) {
		return s.create("")
	}
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return errStorageUnavailable
	}
	path, err := filepath.EvalSymlinks(s.databasePath)
	if err != nil {
		return err
	}
	s.databasePath = path
	version, generation, err := inspectHostDatabase(path)
	if err != nil {
		var sqliteError sqlite3.Error
		if errors.As(err, &sqliteError) && (sqliteError.Code == sqlite3.ErrCorrupt || sqliteError.Code == sqlite3.ErrNotADB) {
			moved, moveErr := quarantineHostDatabase(s.databasePath)
			if moveErr != nil {
				return moveErr
			}
			return s.create(moved)
		}
		return err
	}
	file, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	if _, err := os.Stat(path + "-journal"); err == nil {
		if err := rollBackHostJournal(path); err != nil {
			return err
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if version == 12 {
		generation, err = upgradeV12(s.databasePath)
		if err != nil {
			return err
		}
	}
	s.generation = generation
	return nil
}

// Let SQLite inspect committed state on private copies when it may need to
// roll back a hot journal or update a WAL read mark.
func hostLedgerPath(path string) (string, string, error) {
	suffixes := []string{""}
	for _, suffix := range []string{"-wal", "-journal"} {
		info, err := os.Stat(path + suffix)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil {
			return "", "", err
		}
		if suffix == "-journal" || info.Size() != 0 {
			suffixes = append(suffixes, suffix)
		}
	}
	if len(suffixes) == 1 {
		return path, "", nil
	}
	dir, err := os.MkdirTemp(filepath.Dir(path), ".ibudo-inspect-*")
	if err != nil {
		return "", "", err
	}
	copyPath := filepath.Join(dir, "ibudo.sqlite")
	for _, suffix := range suffixes {
		if err := copyHostLedgerFile(path+suffix, copyPath+suffix); err != nil {
			os.RemoveAll(dir)
			return "", "", err
		}
	}
	return copyPath, dir, nil
}

func rollBackHostJournal(path string) error {
	db, err := openHostDatabase(path, "rw")
	if err != nil {
		return err
	}
	// The first schema read triggers SQLite's rollback on this connection.
	var version int
	err = db.QueryRow("PRAGMA schema_version").Scan(&version)
	return errors.Join(err, db.Close())
}

func copyHostLedgerFile(sourcePath, copyPath string) error {
	source, err := os.Open(sourcePath)
	if err != nil {
		return err
	}
	defer source.Close()
	destination, err := os.OpenFile(copyPath, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	_, err = io.Copy(destination, source)
	return errors.Join(err, destination.Close())
}

func inspectHostDatabase(path string) (int, string, error) {
	ledger, dir, err := hostLedgerPath(path)
	if err != nil {
		return 0, "", err
	}
	mode := "immutable"
	if dir != "" {
		defer os.RemoveAll(dir)
		mode = "rw"
	}
	db, err := openHostDatabase(ledger, mode)
	if err != nil {
		return 0, "", err
	}
	defer db.Close()
	var hasLedger bool
	if err := db.QueryRow("SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name='schema_migrations')").Scan(&hasLedger); err != nil {
		return 0, "", err
	}
	if !hasLedger {
		return 0, "", errStorageInvalidLedger
	}
	var version int
	if err := db.QueryRow("SELECT COALESCE(MAX(version),0) FROM schema_migrations").Scan(&version); err != nil {
		return 0, "", ledgerError(err)
	}
	if version > hostStorageSchemaVersion {
		return 0, "", errStorageSchemaTooNew
	}
	var minimum, count int
	if err := db.QueryRow("SELECT COALESCE(MIN(version),0), COUNT(*) FROM schema_migrations").Scan(&minimum, &count); err != nil {
		return 0, "", ledgerError(err)
	}
	if count == 0 || minimum != 1 || count != version {
		return 0, "", errStorageInvalidLedger
	}
	if version < 12 {
		return 0, "", errStorageSchemaTooOld
	}
	if err := validateHostLedger(db, version); err != nil {
		return 0, "", err
	}
	if version == 12 {
		return version, "", nil
	}
	var generation string
	if err := db.QueryRow("SELECT generation FROM host_storage_metadata WHERE id=1").Scan(&generation); err != nil {
		return 0, "", ledgerError(err)
	}
	if !sshUUID(generation) {
		return 0, "", errStorageInvalidLedger
	}
	return version, generation, nil
}

func ledgerError(err error) error {
	var sqliteError sqlite3.Error
	if errors.Is(err, sql.ErrNoRows) || errors.As(err, &sqliteError) && sqliteError.Code == sqlite3.ErrError {
		return fmt.Errorf("%w: %v", errStorageInvalidLedger, err)
	}
	return err
}

func validateHostLedger(db *sql.DB, version int) error {
	rows, err := db.Query("SELECT version, identifier FROM schema_migrations ORDER BY version")
	if err != nil {
		return ledgerError(err)
	}
	defer rows.Close()
	for expected := 1; rows.Next(); expected++ {
		var actual int
		var identifier string
		if err := rows.Scan(&actual, &identifier); err != nil {
			return fmt.Errorf("%w: %v", errStorageInvalidLedger, err)
		}
		if actual != expected || expected > version ||
			(expected <= 12 && identifier != hostV12MigrationIDs[expected-1]) ||
			(expected == 13 && identifier != hostV13MigrationID) {
			return errStorageInvalidLedger
		}
	}
	return rows.Err()
}
