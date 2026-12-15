// Package filesystem exposes the bounded filesystem operations shared by the
// managed SSH helper and the persistent host server.
package filesystem

import (
	"context"
	"ibudo-remote/internal/remotefs"
)

type Entry = remotefs.LocalEntry
type SearchResult = remotefs.LocalSearchResult

// The incremental search index: see remotefs.Index.
type (
	Index         = remotefs.Index
	IndexOptions  = remotefs.IndexOptions
	IndexLimits   = remotefs.IndexLimits
	IndexRecord   = remotefs.IndexRecord
	IndexChanges  = remotefs.IndexChanges
	IndexSnapshot = remotefs.IndexSnapshot
	IndexDelta    = remotefs.IndexDelta
)

const MaxIndexDelta = remotefs.MaxIndexDelta

var DefaultIndexLimits = remotefs.DefaultIndexLimits

func NewIndex(root string, options IndexOptions) (*Index, string) {
	return remotefs.NewIndex(root, options)
}

// NoiseName reports whether searches leave out a file or folder of this name, such as node_modules.
func NoiseName(name string) bool { return remotefs.LocalNoiseName(name) }

func Read(payload []byte) ([]byte, string) { return remotefs.LocalRead(payload) }
func List(root, path string, showHidden, showNoise bool) ([]Entry, bool, string) {
	return remotefs.LocalList(root, path, showHidden, showNoise)
}
func Search(ctx context.Context, path string, count, depth, milliseconds int) (SearchResult, string) {
	return remotefs.LocalSearch(ctx, path, count, depth, milliseconds)
}
func Resolve(root, path string) (string, string, error) { return remotefs.LocalPath(root, path) }
