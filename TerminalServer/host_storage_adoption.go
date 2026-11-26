package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"syscall"
)

const legacyHostDatabaseFileName = "ibudo.sqlite"

// The serving process holds owner.lock across startup and all retries.
func adoptLegacyHostDatabase(path string) error {
	dir := filepath.Dir(path)
	legacy := filepath.Join(dir, legacyHostDatabaseFileName)
	_, err := os.Lstat(legacy)
	if errors.Is(err, os.ErrNotExist) {
		// The database was published before the legacy access lock was moved.
		if _, err := os.Lstat(path); errors.Is(err, os.ErrNotExist) {
			return nil
		} else if err != nil {
			return err
		}
		return withLegacyAccessLock(legacy, false, func() error {
			directory, err := os.Open(dir)
			if err != nil {
				return err
			}
			defer directory.Close()
			return moveLegacyAccessLock(directory, legacy, path)
		})
	}
	if err != nil {
		return err
	}
	if err := requireUnusedDatabasePath(path); err != nil {
		return fmt.Errorf("cannot adopt %s: %w", legacy, err)
	}
	return withLegacyAccessLock(legacy, true, func() error {
		// Older GUI bootstraps take the access lock briefly. Their open SQLite
		// connections can outlive it, so also exclude SQLite readers and writers.
		info, err := os.Stat(legacy)
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("legacy database is not a regular file: %s", legacy)
		}
		file, err := os.OpenFile(legacy, os.O_RDWR, 0)
		if err != nil {
			return err
		}
		defer file.Close()
		if err := lockHostDatabaseFile(file); err != nil {
			return err
		}
		if err := requireUnusedDatabasePath(path + ".access-lock"); err != nil {
			return err
		}

		directory, err := os.Open(dir)
		if err != nil {
			return err
		}
		defer directory.Close()
		entries, err := directory.ReadDir(-1)
		if err != nil {
			return err
		}
		for _, entry := range entries {
			suffix, ok := strings.CutPrefix(entry.Name(), legacyHostDatabaseFileName)
			if ok && isHostDatabaseCompanion(suffix) {
				if err := moveHostDatabaseArtifact(legacy+suffix, path+suffix); err != nil {
					return err
				}
			}
		}
		// Persist the sidecar names before publishing the database name. A
		// restart sees either the remaining old names or the complete new set.
		if err := directory.Sync(); err != nil {
			return err
		}
		if err := moveHostDatabaseArtifact(legacy, path); err != nil {
			return err
		}
		// Keep the legacy lock reachable until the database has moved.
		if err := directory.Sync(); err != nil {
			return err
		}
		return moveLegacyAccessLock(directory, legacy, path)
	})
}

func moveLegacyAccessLock(directory *os.File, legacy, path string) error {
	if err := moveHostDatabaseArtifact(legacy+".access-lock", path+".access-lock"); err != nil {
		return err
	}
	return directory.Sync()
}

func withLegacyAccessLock(legacy string, create bool, operation func() error) error {
	flags := os.O_RDWR
	if create {
		flags |= os.O_CREATE
	}
	lock, err := os.OpenFile(legacy+".access-lock", flags, 0600)
	if !create && errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer lock.Close()
	if err := syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		if errors.Is(err, syscall.EWOULDBLOCK) {
			return errStorageBusy
		}
		return err
	}
	return operation()
}

func isHostDatabaseCompanion(suffix string) bool {
	switch suffix {
	case ".generation", ".readiness.json", "-wal", "-shm", "-journal":
		return true
	}
	for _, prefix := range []string{".backup-", ".corrupt-", "-wal.corrupt-", "-shm.corrupt-", "-journal.corrupt-"} {
		if strings.HasPrefix(suffix, prefix) {
			return true
		}
	}
	return false
}

func moveHostDatabaseArtifact(source, destination string) error {
	if err := requireUnusedDatabasePath(destination); err != nil {
		return err
	}
	return os.Rename(source, destination)
}

func requireUnusedDatabasePath(path string) error {
	_, err := os.Lstat(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	return fmt.Errorf("%w: %s already exists", errStorageFilenameConflict, path)
}
