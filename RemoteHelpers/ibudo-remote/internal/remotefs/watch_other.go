//go:build !linux && !(darwin && cgo)

package remotefs

import "errors"

func defaultWatchBudget() int { return 0 }

// No watch on this platform: an index is scanned and refreshed, never followed.
func platformNotifier(string, *watchBudget, *batcher) (notifier, error) {
	return nil, errors.New("watching is not supported on this platform")
}
