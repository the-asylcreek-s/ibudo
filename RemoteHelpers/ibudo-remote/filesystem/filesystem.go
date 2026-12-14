// Package filesystem exposes the bounded filesystem operations shared by the
// managed SSH helper and the persistent host server.
package filesystem

import (
	"context"
	"ibudo-remote/internal/remotefs"
)

type Entry = remotefs.LocalEntry
type SearchResult = remotefs.LocalSearchResult

func Read(payload []byte) ([]byte, string) { return remotefs.LocalRead(payload) }
func List(root, path string, showHidden, showNoise bool) ([]Entry, bool, string) {
	return remotefs.LocalList(root, path, showHidden, showNoise)
}
func Search(ctx context.Context, path string, count, depth, milliseconds int) (SearchResult, string) {
	return remotefs.LocalSearch(ctx, path, count, depth, milliseconds)
}
func Resolve(root, path string) (string, string, error) { return remotefs.LocalPath(root, path) }
func NoiseName(name string) bool                        { return remotefs.LocalNoiseName(name) }
