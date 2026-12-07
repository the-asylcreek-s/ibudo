package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/mattn/go-sqlite3"

	"ibudo-terminal-server/internal/hostapi"
)

const hostStorageSchemaVersion = 15
const hostDatabaseFileName = "server.sqlite"

type storageFailure string

func (f storageFailure) Error() string { return string(f) }

const (
	errStorageUnavailable      storageFailure = "storage_unavailable"
	errStorageBusy             storageFailure = "storage_busy"
	errStorageSchemaTooOld     storageFailure = "storage_schema_too_old"
	errStorageSchemaTooNew     storageFailure = "storage_schema_too_new"
	errStorageInvalidLedger    storageFailure = "storage_invalid_ledger"
	errStorageFilenameConflict storageFailure = "storage_filename_conflict"
)

func storageFailureCode(err error) string {
	var failure storageFailure
	if errors.As(err, &failure) {
		return string(failure)
	}
	return ""
}

type hostStorage struct {
	readinessMu         sync.RWMutex
	databasePath        string
	generation          string
	recovered           bool
	startupError        error
	beforeCreatePublish func() error
	busyTimeout         time.Duration
}

func hostDatabasePath(stateDir string, macStorage bool) string {
	if macStorage {
		stateDir = filepath.Dir(stateDir)
	}
	return filepath.Join(stateDir, hostDatabaseFileName)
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
	db, err := openHostDatabaseWithBusyTimeout(s.databasePath, "rw", s.busyTimeout)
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
	return openHostDatabaseWithBusyTimeout(path, mode, 0)
}

func openHostDatabaseWithBusyTimeout(path, mode string, busyTimeout time.Duration) (*sql.DB, error) {
	uri := url.URL{Scheme: "file", Path: path}
	query := url.Values{
		"mode": {mode}, "_foreign_keys": {"on"}, "_busy_timeout": {"5000"},
	}
	if busyTimeout > 0 && mode != "probe" {
		query.Set("_busy_timeout", strconv.FormatInt(busyTimeout.Milliseconds(), 10))
	}
	if mode == "probe" {
		if hostStorageProbeRegistration != 0 {
			return nil, fmt.Errorf("register SQLite probe settings: code %d", hostStorageProbeRegistration)
		}
		query.Set("mode", "rw")
		// Leave time to return storage_busy within the GUI's RPC deadline.
		query.Set("_busy_timeout", "1000")
		query.Set("ibudo_storage_probe", "1")
	}
	if query.Get("mode") == "rw" {
		query.Set("_txlock", "immediate")
	}
	uri.RawQuery = query.Encode()
	db, err := sql.Open("sqlite3", uri.String())
	if err == nil {
		db.SetMaxOpenConns(1)
	}
	return db, err
}

func (s *hostStorage) start() error {
	if filepath.Base(s.databasePath) == hostDatabaseFileName {
		if err := adoptLegacyHostDatabase(s.databasePath); err != nil {
			return err
		}
	}
	info, err := os.Stat(s.databasePath)
	if errors.Is(err, os.ErrNotExist) {
		if err := s.create(""); !errors.Is(err, os.ErrExist) {
			return err
		}
		info, err = os.Stat(s.databasePath)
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
	// SQLite can fall back to opening a read-only file even with mode=rw.
	// Reject it before any backup is published.
	file, err := os.OpenFile(path, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	if err := file.Close(); err != nil {
		return err
	}
	err = s.probe(info)
	if sqliteBusy(err) {
		return errStorageBusy
	}
	return err
}

func (s *hostStorage) probe(original os.FileInfo) error {
	db, err := openHostDatabase(s.databasePath, "probe")
	if err != nil {
		return err
	}
	defer db.Close()
	// The DSN makes Begin issue BEGIN IMMEDIATE. SQLite resolves hot journals
	// here, and the transaction excludes other SQLite writers through commit.
	tx, err := db.Begin()
	if err != nil {
		if sqliteCorrupt(err) {
			if err := db.Close(); err != nil {
				return err
			}
			return s.recoverBeforeTransaction(original)
		}
		return err
	}
	defer tx.Rollback()

	version, generation, err := inspectHostDatabase(tx)
	if err != nil {
		if sqliteCorrupt(err) {
			if err := errors.Join(tx.Rollback(), db.Close()); err != nil {
				return err
			}
			return s.recoverCorrupt()
		}
		return err
	}
	if version == 12 {
		generation, err = upgradeV12(s.databasePath, tx)
		if err != nil {
			return err
		}
	}
	if version < 14 {
		if err := applyHostV14(tx, time.Now().UTC().Format(time.RFC3339)); err != nil {
			return err
		}
	}
	if version < 15 {
		if err := applyHostV15(tx, time.Now().UTC().Format(time.RFC3339)); err != nil {
			return err
		}
		if err := tx.Commit(); err != nil {
			return err
		}
	}
	s.generation = generation
	return nil
}

func sqliteBusy(err error) bool {
	var sqliteError sqlite3.Error
	return errors.As(err, &sqliteError) && (sqliteError.Code == sqlite3.ErrBusy || sqliteError.Code == sqlite3.ErrLocked)
}

func sqliteCorrupt(err error) bool {
	var sqliteError sqlite3.Error
	return errors.As(err, &sqliteError) && (sqliteError.Code == sqlite3.ErrCorrupt || sqliteError.Code == sqlite3.ErrNotADB)
}

func (s *hostStorage) recoverCorrupt() error {
	moved, err := quarantineHostDatabase(s.databasePath)
	if err != nil {
		return err
	}
	return s.create(moved)
}

// A corrupt header can prevent SQLite from entering the transaction. Take
// SQLite's Unix file lock bytes before renaming, and abandon the diagnosis
// if the file changed since the live probe.
func (s *hostStorage) recoverBeforeTransaction(original os.FileInfo) error {
	file, err := os.OpenFile(s.databasePath, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	defer file.Close()
	if err := lockHostDatabaseFile(file); err != nil {
		return err
	}
	locked, err := file.Stat()
	if err != nil {
		return err
	}
	named, err := os.Stat(s.databasePath)
	if err != nil {
		return err
	}
	if !os.SameFile(locked, original) || !os.SameFile(locked, named) ||
		locked.Size() != original.Size() || !locked.ModTime().Equal(original.ModTime()) {
		return errStorageBusy
	}
	return s.recoverCorrupt()
}

func lockHostDatabaseFile(file *os.File) error {
	const pendingByte = 0x40000000
	const lockBytes = 512 // pending byte, reserved byte, and 510 shared bytes
	lock := syscall.Flock_t{Type: syscall.F_WRLCK, Whence: 0, Start: pendingByte, Len: lockBytes}
	err := syscall.FcntlFlock(file.Fd(), syscall.F_SETLK, &lock)
	if errors.Is(err, syscall.EACCES) || errors.Is(err, syscall.EAGAIN) {
		return errStorageBusy
	}
	return err
}

func inspectHostDatabase(tx *sql.Tx) (int, string, error) {
	var hasLedger bool
	if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name='schema_migrations')").Scan(&hasLedger); err != nil {
		return 0, "", err
	}
	if !hasLedger {
		return 0, "", errStorageInvalidLedger
	}
	var version int
	if err := tx.QueryRow("SELECT COALESCE(MAX(version),0) FROM schema_migrations").Scan(&version); err != nil {
		return 0, "", ledgerError(err)
	}
	if version > hostStorageSchemaVersion {
		return 0, "", errStorageSchemaTooNew
	}
	var minimum, count int
	if err := tx.QueryRow("SELECT COALESCE(MIN(version),0), COUNT(*) FROM schema_migrations").Scan(&minimum, &count); err != nil {
		return 0, "", ledgerError(err)
	}
	if count == 0 || minimum != 1 || count != version {
		return 0, "", errStorageInvalidLedger
	}
	if version < 12 {
		return 0, "", errStorageSchemaTooOld
	}
	if err := validateHostLedger(tx, version); err != nil {
		return 0, "", err
	}
	if version == 12 {
		return version, "", nil
	}
	var generation string
	if err := tx.QueryRow("SELECT generation FROM host_storage_metadata WHERE id=1").Scan(&generation); err != nil {
		return 0, "", ledgerError(err)
	}
	if !hostapi.ValidUUID(generation) {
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

func validateHostLedger(tx *sql.Tx, version int) error {
	rows, err := tx.Query("SELECT version, identifier FROM schema_migrations ORDER BY version")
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
			(expected == 13 && identifier != hostV13MigrationID) ||
			(expected == 14 && identifier != hostV14MigrationID) ||
			(expected == 15 && identifier != hostV15MigrationID) {
			return errStorageInvalidLedger
		}
	}
	return rows.Err()
}
