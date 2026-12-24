//go:build darwin && cgo

package filesystem

import (
	"ibudo-remote/fsevents"
	"ibudo-remote/internal/remotefs"
)

// MapFSEvents turns FSEvents entries into what the search index must re-read: see remotefs.MapFSEvents.
func MapFSEvents(events []fsevents.WatchEvent, diskRoot string, exclusions, noise []string) (IndexChanges, bool) {
	return remotefs.MapFSEvents(events, diskRoot, exclusions, noise)
}
