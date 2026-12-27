// Package filesystem exposes the bounded filesystem operations shared by the
// managed SSH helper and the persistent host server.
package filesystem

import (
	"os"

	"ibudo-remote/internal/remotefs"
)

type Entry = remotefs.LocalEntry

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

// NoiseKey is the same for two lists of the same noise names: see remotefs.NoiseKey.
func NoiseKey(noise []string) string { return remotefs.NoiseKey(noise) }

func Read(payload []byte) ([]byte, string) { return remotefs.LocalRead(payload) }
func List(root, path string, showHidden bool, noise []string) ([]Entry, []string, bool, string) {
	return remotefs.LocalList(root, path, showHidden, noise)
}
func Resolve(root, path string) (string, string, error) { return remotefs.LocalPath(root, path) }
func PublishFree(root *os.Root, partial, name string) error {
	return remotefs.PublishFree(root, partial, name)
}
func Mkdir(path string) ([]byte, string) { return remotefs.Mkdir(path) }
