package storage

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

const SchemaVersion = 15
const hostDatabaseFileName = "server.sqlite"

type Failure string

func (f Failure) Error() string { return string(f) }

const (
	ErrUnavailable             Failure = "storage_unavailable"
	ErrBusy                    Failure = "storage_busy"
	ErrSchemaTooOld            Failure = "storage_schema_too_old"
	ErrSchemaTooNew            Failure = "storage_schema_too_new"
	errStorageInvalidLedger    Failure = "storage_invalid_ledger"
	errStorageFilenameConflict Failure = "storage_filename_conflict"
)

func FailureCode(err error) string {
	var failure Failure
	if errors.As(err, &failure) {
		return string(failure)
	}
	return ""
}

// ErrorCode maps a storage error to its wire code.
func ErrorCode(err error) string {
	switch {
	case err == nil:
		return ""
	case FailureCode(err) != "":
		return FailureCode(err)
	case errors.Is(err, context.Canceled):
		return "cancelled"
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	default:
		return "storage_unavailable"
	}
}

type Store struct {
	readinessMu         sync.RWMutex
	databasePath        string
	generation          string
	recovered           bool
	startupError        error
	beforeCreatePublish func() error
	BusyTimeout         time.Duration

	// The pools are opened on first use, after startup has migrated or recovered
	// the file, and closed by Close or when a retry publishes another database.
	// The read pool is query-only and takes no write reservation, so reads do
	// not queue behind writers.
	poolMu     sync.Mutex
	pool       pooledHandle
	readPool   pooledHandle
	poolClosed bool
}

type pooledHandle struct {
	db      *sql.DB
	timeout time.Duration
}

// close reports the error of the pool it drops, if any.
func (h *pooledHandle) close() error {
	db := h.db
	h.db = nil
	if db == nil {
		return nil
	}
	return db.Close()
}

// poolMaxConns bounds concurrent transactions. SQLite still serializes writers.
const poolMaxConns = 4

func hostDatabasePath(stateDir string, macStorage bool) string {
	if macStorage {
		stateDir = filepath.Dir(stateDir)
	}
	return filepath.Join(stateDir, hostDatabaseFileName)
}

func New(dir string, macStorage bool) *Store {
	return Open(hostDatabasePath(dir, macStorage))
}

func Open(path string) *Store {
	s := &Store{databasePath: path}
	if err := s.start(); err != nil {
		log.Printf("host storage startup: %v", err)
		s.startupError = ErrUnavailable
		if FailureCode(err) != "" {
			s.startupError = err
		}
	}
	return s
}

func (s *Store) StartupFailure() error {
	if s == nil {
		return ErrUnavailable
	}
	s.readinessMu.RLock()
	defer s.readinessMu.RUnlock()
	return s.startupError
}

// The retry publishes once preparation is over. Path and generation stay
// immutable after storage is ready, so ordinary requests only need the gate.
func (s *Store) PublishStartup(opened *Store) {
	s.readinessMu.Lock()
	defer s.readinessMu.Unlock()
	s.databasePath = opened.databasePath
	s.generation = opened.generation
	s.recovered = s.recovered || opened.recovered
	s.startupError = opened.startupError
	// The retry may have moved or replaced the file the pool was opened on.
	s.closePool(false)
}

// Close releases the pooled connections. SQLite checkpoints and removes the WAL
// when the last one closes. The store refuses further work.
func (s *Store) Close() error {
	return s.closePool(true)
}

func (s *Store) closePool(final bool) error {
	s.poolMu.Lock()
	defer s.poolMu.Unlock()
	s.poolClosed = s.poolClosed || final
	readErr := s.readPool.close()
	if err := s.pool.close(); err != nil {
		return err
	}
	return readErr
}

func (s *Store) database() (*sql.DB, error) {
	return s.pooled(&s.pool, false)
}

func (s *Store) readDatabase() (*sql.DB, error) {
	return s.pooled(&s.readPool, true)
}

func (s *Store) pooled(handle *pooledHandle, readOnly bool) (*sql.DB, error) {
	s.poolMu.Lock()
	defer s.poolMu.Unlock()
	if s.poolClosed {
		return nil, ErrUnavailable
	}
	if handle.db != nil && handle.timeout == s.BusyTimeout {
		return handle.db, nil
	}
	handle.close()
	db, err := openHostDatabaseWithBusyTimeout(s.databasePath, "rw", s.BusyTimeout, true, readOnly)
	if err != nil {
		return nil, err
	}
	handle.db, handle.timeout = db, s.BusyTimeout
	return db, nil
}

func (s *Store) SetStartupError(err error) {
	s.readinessMu.Lock()
	s.startupError = err
	s.readinessMu.Unlock()
}

// Path, Generation and Recovered are unguarded, as their existing readers are.
func (s *Store) Path() string       { return s.databasePath }
func (s *Store) Generation() string { return s.generation }
func (s *Store) Recovered() bool    { return s.recovered }

func (s *Store) WithDatabase(ctx context.Context, operation func(*sql.DB) error) error {
	return s.with(ctx, s.database, operation)
}

// WithReadDatabase is WithDatabase on a query-only pool. Use it for read-only
// transactions: go-sqlite3 ignores TxOptions.ReadOnly, so on the read-write pool
// every transaction takes the write reservation.
func (s *Store) WithReadDatabase(ctx context.Context, operation func(*sql.DB) error) error {
	return s.with(ctx, s.readDatabase, operation)
}

func (s *Store) with(ctx context.Context, open func() (*sql.DB, error), operation func(*sql.DB) error) error {
	if err := s.StartupFailure(); err != nil {
		return err
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	db, err := open()
	if err != nil {
		return ErrUnavailable
	}
	if err = db.PingContext(ctx); err != nil {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		return ErrUnavailable
	}
	return operation(db)
}

func OpenDatabase(path, mode string) (*sql.DB, error) {
	return openHostDatabaseWithBusyTimeout(path, mode, 0, false, false)
}

// pooled opens the long-lived handle behind Store.WithDatabase. Its database is
// in WAL mode (see enableWAL), where NORMAL syncs only checkpoints.
func openHostDatabaseWithBusyTimeout(path, mode string, busyTimeout time.Duration, pooled, readOnly bool) (*sql.DB, error) {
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
	if readOnly {
		// Stays mode=rw: a WAL reader still needs the shared-memory file.
		query.Set("_query_only", "1")
	} else if query.Get("mode") == "rw" {
		query.Set("_txlock", "immediate")
	}
	if pooled {
		query.Set("_synchronous", "NORMAL")
	}
	uri.RawQuery = query.Encode()
	db, err := sql.Open("sqlite3", uri.String())
	if err != nil {
		return db, err
	}
	if pooled {
		db.SetMaxOpenConns(poolMaxConns)
		db.SetMaxIdleConns(poolMaxConns)
		// Bounds the descriptors of a store nobody closed.
		db.SetConnMaxIdleTime(time.Minute)
	} else {
		db.SetMaxOpenConns(1)
	}
	return db, nil
}

// enableWAL runs once per startup, after the probe has resolved any hot
// rollback journal. Switching modes needs the database to itself, so another
// process holding it surfaces as busy here rather than on a later write.
func (s *Store) enableWAL() error {
	db, err := OpenDatabase(s.databasePath, "rw")
	if err != nil {
		return err
	}
	defer db.Close()
	var mode string
	return db.QueryRow("PRAGMA journal_mode = WAL").Scan(&mode)
}

func (s *Store) start() error {
	err := s.openOrCreate()
	if err == nil {
		err = s.enableWAL()
	}
	if SQLiteBusy(err) {
		return ErrBusy
	}
	return err
}

func (s *Store) openOrCreate() error {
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
		return ErrUnavailable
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
	if SQLiteBusy(err) {
		return ErrBusy
	}
	return err
}

func (s *Store) probe(original os.FileInfo) error {
	db, err := OpenDatabase(s.databasePath, "probe")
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

func SQLiteBusy(err error) bool {
	var sqliteError sqlite3.Error
	return errors.As(err, &sqliteError) && (sqliteError.Code == sqlite3.ErrBusy || sqliteError.Code == sqlite3.ErrLocked)
}

func sqliteCorrupt(err error) bool {
	var sqliteError sqlite3.Error
	return errors.As(err, &sqliteError) && (sqliteError.Code == sqlite3.ErrCorrupt || sqliteError.Code == sqlite3.ErrNotADB)
}

func (s *Store) recoverCorrupt() error {
	moved, err := quarantineHostDatabase(s.databasePath)
	if err != nil {
		return err
	}
	return s.create(moved)
}

// A corrupt header can prevent SQLite from entering the transaction. Take
// SQLite's Unix file lock bytes before renaming, and abandon the diagnosis
// if the file changed since the live probe.
func (s *Store) recoverBeforeTransaction(original os.FileInfo) error {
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
		return ErrBusy
	}
	return s.recoverCorrupt()
}

func lockHostDatabaseFile(file *os.File) error {
	const pendingByte = 0x40000000
	const lockBytes = 512 // pending byte, reserved byte, and 510 shared bytes
	lock := syscall.Flock_t{Type: syscall.F_WRLCK, Whence: 0, Start: pendingByte, Len: lockBytes}
	err := syscall.FcntlFlock(file.Fd(), syscall.F_SETLK, &lock)
	if errors.Is(err, syscall.EACCES) || errors.Is(err, syscall.EAGAIN) {
		return ErrBusy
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
	if version > SchemaVersion {
		return 0, "", ErrSchemaTooNew
	}
	var minimum, count int
	if err := tx.QueryRow("SELECT COALESCE(MIN(version),0), COUNT(*) FROM schema_migrations").Scan(&minimum, &count); err != nil {
		return 0, "", ledgerError(err)
	}
	if count == 0 || minimum != 1 || count != version {
		return 0, "", errStorageInvalidLedger
	}
	if version < 12 {
		return 0, "", ErrSchemaTooOld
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
