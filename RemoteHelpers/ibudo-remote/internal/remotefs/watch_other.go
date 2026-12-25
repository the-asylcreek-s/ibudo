//go:build !linux && !(darwin && cgo)

package remotefs

import (
	"context"
	"errors"
)

func defaultWatchBudget() int { return 0 }

// No watch on this platform: an index is scanned and refreshed, never followed.
func platformNotifier(string, *watchBudget, *batcher) (notifier, error) {
	return nil, errors.New("watching is not supported on this platform")
}

// Nor is a root followed by fs.watch: it answers watching:false.
func platformTreeWatch(context.Context, string, []string, *watchBudget, *changeLog) (func(), error) {
	return nil, errors.New("watching is not supported on this platform")
}
