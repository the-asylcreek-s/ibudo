package main

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"github.com/mattn/go-sqlite3"
)

const hostActivityRetryLimit = 6

func activityWriteRecoverable(err error) bool {
	var sqliteError sqlite3.Error
	return errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) ||
		errors.Is(err, errStorageBootstrapRequired) || errors.Is(err, errStorageUnavailable) ||
		(errors.As(err, &sqliteError) && (sqliteError.Code == sqlite3.ErrBusy || sqliteError.Code == sqlite3.ErrLocked))
}

// Call with a.mu held. Retries only persist sanitized evidence, never operations.
// After the bounded burst, evidence stays pending for the next write or binding.
func (a *hostActivity) scheduleRetry() {
	if len(a.pending) == 0 || a.retryTimer != nil || a.retryAttempt >= hostActivityRetryLimit {
		return
	}
	delay := 250 * time.Millisecond * time.Duration(1<<a.retryAttempt)
	a.retryTimer = time.AfterFunc(delay, func() {
		a.mu.Lock()
		defer a.mu.Unlock()
		a.retryTimer = nil
		if len(a.pending) == 0 {
			return
		}
		a.retryAttempt++
		ctx, cancel := context.WithTimeout(context.Background(), 250*time.Millisecond)
		defer cancel()
		err := a.storage.withDatabase(ctx, func(db *sql.DB) error { return a.flushPending(ctx, db) })
		if err != nil {
			a.recordFailure(err)
			if !errors.Is(err, errStorageBootstrapRequired) {
				a.scheduleRetry()
			}
		}
	})
}
