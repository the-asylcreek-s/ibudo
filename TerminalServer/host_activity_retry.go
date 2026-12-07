package main

import (
	"context"
	"database/sql"
	"errors"
	"time"

	"ibudo-terminal-server/internal/storage"
)

const hostActivityRetryLimit = 6

func activityWriteRecoverable(err error) bool {
	return errors.Is(err, context.DeadlineExceeded) || errors.Is(err, context.Canceled) ||
		errors.Is(err, storage.ErrUnavailable) || errors.Is(err, storage.ErrBusy) ||
		storage.SQLiteBusy(err)
}

// Call with a.mu held. Retries only persist sanitized evidence, never operations.
// After the bounded burst, evidence stays pending for the next write or successful storage startup.
func (a *hostActivity) scheduleRetry() {
	if len(a.pending) == 0 || a.retryTimer != nil || a.retryAttempt >= hostActivityRetryLimit {
		return
	}
	base := a.retryBaseDelay
	if base <= 0 {
		base = 250 * time.Millisecond
	}
	delay := base * time.Duration(1<<a.retryAttempt)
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
		err := a.storage.WithDatabase(ctx, func(db *sql.DB) error { return a.flushPending(ctx, db) })
		if err != nil {
			a.recordFailure(err)
			if a.storage.StartupFailure() == nil {
				a.scheduleRetry()
			}
		}
	})
}
