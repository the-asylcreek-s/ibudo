//go:build linux || (darwin && cgo)

package remotefs

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"
)

// These tests run the platform's real watch (inotify on Linux, FSEvents on macOS) against temp
// directories: a client that follows the root by deltas must converge on what is on the disk.

type realFixture struct {
	*serviceFixture
	root    string
	opened  indexOpened
	records map[string]IndexRecord
	cursor  uint64
}

func newRealFixture(t *testing.T, files ...string) *realFixture {
	t.Helper()
	f := &realFixture{serviceFixture: newServiceFixture(t)}
	f.service.newNotifier = platformNotifier
	f.service.changesWait = 100 * time.Millisecond
	t.Cleanup(f.service.Close)
	f.root = f.serviceFixture.root(files...)
	f.opened = f.open(f.root)
	if !f.opened.Watching {
		t.Fatalf("the platform watch did not start: %+v", f.opened)
	}
	f.records = recordMap(f.pages(f.root, f.opened))
	f.cursor = f.opened.Cursor
	return f
}

// follow asks for changes until the client's view satisfies done, or fails after a bound that
// covers FSEvents' latency.
func (f *realFixture) follow(what string, done func(paths []string) bool) {
	f.t.Helper()
	deadline := time.Now().Add(15 * time.Second)
	for {
		if paths := f.paths(); done(paths) {
			return
		}
		if time.Now().After(deadline) {
			f.t.Fatalf("timed out waiting for %s; the client has %q", what, f.paths())
		}
		data, code := f.call(map[string]any{
			"method": "fs.index.changes", "root": f.root, "generation": f.opened.Generation, "cursor": f.cursor,
		})
		if code != "" {
			f.t.Fatalf("changes: %s", code)
		}
		reply := decodeRefreshed(f.t, data)
		if reply.Reset {
			f.t.Fatalf("unexpected reset while waiting for %s", what)
		}
		for _, path := range reply.Removes {
			delete(f.records, path)
		}
		for _, record := range reply.Upserts {
			f.records[record.Path] = record
		}
		f.cursor = reply.Cursor
	}
}

func (f *realFixture) paths() []string {
	result := make([]string, 0, len(f.records))
	for path := range f.records {
		result = append(result, path)
	}
	slices.Sort(result)
	return result
}

func has(paths []string, wanted ...string) bool {
	for _, path := range wanted {
		if !slices.Contains(paths, path) {
			return false
		}
	}
	return true
}

func lacks(paths []string, unwanted ...string) bool {
	for _, path := range unwanted {
		if slices.Contains(paths, path) {
			return false
		}
	}
	return true
}

func TestRealWatchFollowsCreatedRemovedAndRenamedFiles(t *testing.T) {
	t.Parallel()
	f := newRealFixture(t, "a.txt", "src/b.go")
	writeSearchFile(t, filepath.Join(f.root, "src", "new.go"))
	f.follow("a created file", func(p []string) bool { return has(p, "src/new.go") })

	if err := os.Remove(filepath.Join(f.root, "a.txt")); err != nil {
		t.Fatal(err)
	}
	f.follow("a removed file", func(p []string) bool { return lacks(p, "a.txt") })

	if err := os.Rename(filepath.Join(f.root, "src", "b.go"), filepath.Join(f.root, "renamed.go")); err != nil {
		t.Fatal(err)
	}
	f.follow("a renamed file", func(p []string) bool { return has(p, "renamed.go") && lacks(p, "src/b.go") })
}

func TestRealWatchCoversDirectoriesCreatedAfterTheScan(t *testing.T) {
	t.Parallel()
	f := newRealFixture(t, "a.txt")
	// A directory with files appears at once: the files are in the listing or reported.
	writeSearchFile(t, filepath.Join(f.root, "x", "y", "first.go"))
	f.follow("a new directory tree", func(p []string) bool { return has(p, "x", "x/y", "x/y/first.go") })
	// And the new directories are watched themselves.
	writeSearchFile(t, filepath.Join(f.root, "x", "y", "second.go"))
	f.follow("a file in a directory created after the scan", func(p []string) bool { return has(p, "x/y/second.go") })
}

func TestRealWatchFollowsARenamedDirectoryAndItsNewContents(t *testing.T) {
	t.Parallel()
	f := newRealFixture(t, "old/inner/f.go", "keep.txt")
	if err := os.Rename(filepath.Join(f.root, "old"), filepath.Join(f.root, "new")); err != nil {
		t.Fatal(err)
	}
	f.follow("a renamed directory", func(p []string) bool {
		return has(p, "new", "new/inner", "new/inner/f.go") && lacks(p, "old", "old/inner/f.go")
	})
	writeSearchFile(t, filepath.Join(f.root, "new", "inner", "later.go"))
	f.follow("a file under the renamed directory", func(p []string) bool { return has(p, "new/inner/later.go") })
}

func TestRealWatchLeavesIgnoredAndHiddenDirectoriesAlone(t *testing.T) {
	t.Parallel()
	f := newRealFixture(t, "a.txt", "node_modules/p/x.js", ".hidden/y")
	writeSearchFile(t, filepath.Join(f.root, "node_modules", "p", "z.js"))
	writeSearchFile(t, filepath.Join(f.root, ".hidden", "w"))
	writeSearchFile(t, filepath.Join(f.root, "marker.txt"))
	f.follow("the marker", func(p []string) bool { return has(p, "marker.txt") })
	for _, path := range f.paths() {
		if path != "a.txt" && path != "marker.txt" {
			t.Errorf("unexpected record %q", path)
		}
	}
}

func TestRealWatchAnswersResetWhenTheRootIsRemoved(t *testing.T) {
	t.Parallel()
	f := newRealFixture(t, "a.txt", "src/b.go")
	if err := os.RemoveAll(f.root); err != nil {
		t.Fatal(err)
	}
	eventually(t, "the removed root to reset its follower", func() bool {
		data, code := f.call(map[string]any{
			"method": "fs.index.changes", "root": f.root, "generation": f.opened.Generation, "cursor": f.cursor,
		})
		if code != "" {
			// The root is gone: resolving it fails once the entry is evicted.
			return code == "not_found"
		}
		return decodeRefreshed(t, data).Reset
	})
}
