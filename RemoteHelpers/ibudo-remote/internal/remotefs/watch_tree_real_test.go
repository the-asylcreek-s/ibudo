//go:build linux || (darwin && cgo)

package remotefs

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// These run the platform's real watch for fs.watch (inotify on Linux, FSEvents on macOS) on temp
// directories. A test never feeds the log by hand next to the real watch: it settles the watch first (a
// marker file it waits to hear), then looks only at what follows.

type realTree struct {
	t    *testing.T
	root string
	log  *changeLog
	stop func()
	seq  int
}

func startRealTree(t *testing.T, budget *watchBudget, prepare func(root string)) *realTree {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	if prepare != nil {
		prepare(root)
	}
	log := newChangeLog(changeLogMaxEntries, changeLogMaxBytes)
	// The request that started a watch ends once its reply is sent; the watch must outlive it.
	startCtx, endRequest := context.WithCancel(context.Background())
	stop, err := platformTreeWatch(startCtx, root, testNoise, budget, log)
	endRequest()
	if err != nil {
		t.Fatalf("the platform watch did not start: %v", err)
	}
	f := &realTree{t: t, root: root, log: log, stop: stop}
	t.Cleanup(stop)
	f.settle()
	return f
}

func (f *realTree) write(rel string) {
	f.t.Helper()
	path := filepath.Join(f.root, rel)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		f.t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(fmt.Sprint(time.Now().UnixNano())), 0o600); err != nil {
		f.t.Fatal(err)
	}
}

// settle returns once a marker written now has been heard, which is after every earlier event.
func (f *realTree) settle() uint64 {
	f.t.Helper()
	f.seq++
	marker := fmt.Sprintf("settle-%d", f.seq)
	f.write(marker)
	_, head := f.waitFor("the marker "+marker, 0, func(changes []watchChange) bool { return hasPath(changes, marker) })
	return head
}

// waitFor reads the log from position until done is satisfied by everything read, within a bound that
// covers FSEvents' latency. It returns everything read and the position to continue from.
func (f *realTree) waitFor(what string, position uint64, done func([]watchChange) bool) ([]watchChange, uint64) {
	f.t.Helper()
	var all []watchChange
	deadline := time.After(15 * time.Second)
	for {
		changes, head, rescan, wake := f.log.read(position)
		if rescan {
			f.t.Fatalf("the log asked for a rescan while waiting for %s: %v", what, f.log.failure())
		}
		all, position = append(all, changes...), head
		if done(all) {
			return all, head
		}
		select {
		case <-wake:
		case <-deadline:
			f.t.Fatalf("timed out waiting for %s; heard %v", what, all)
		}
	}
}

func hasPath(changes []watchChange, path string) bool {
	return slices.ContainsFunc(changes, func(c watchChange) bool { return c.path == path })
}

func hasChange(changes []watchChange, path string, kind changeKind) bool {
	return slices.Contains(changes, watchChange{path, kind})
}

func TestRealTreeWatchHearsFilesBeingMadeEditedMovedAndRemoved(t *testing.T) {
	t.Parallel()
	f := startRealTree(t, &watchBudget{max: 1000}, func(root string) {
		for _, rel := range []string{"keep.txt", "src/old.go"} {
			if err := os.MkdirAll(filepath.Join(root, filepath.Dir(rel)), 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(root, rel), []byte("x"), 0o600); err != nil {
				t.Fatal(err)
			}
		}
	})
	position := f.settle()
	f.write("src/new.go")
	_, position = f.waitFor("a created file", position, func(c []watchChange) bool { return hasChange(c, "src/new.go", changeFile) })
	f.write("keep.txt")
	_, position = f.waitFor("an edited file", position, func(c []watchChange) bool { return hasChange(c, "keep.txt", changeFile) })
	if err := os.Rename(filepath.Join(f.root, "src", "old.go"), filepath.Join(f.root, "src", "renamed.go")); err != nil {
		t.Fatal(err)
	}
	_, position = f.waitFor("a moved file", position, func(c []watchChange) bool {
		return hasPath(c, "src/old.go") && hasPath(c, "src/renamed.go")
	})
	if err := os.Remove(filepath.Join(f.root, "src", "new.go")); err != nil {
		t.Fatal(err)
	}
	f.waitFor("a removed file", position, func(c []watchChange) bool { return hasChange(c, "src/new.go", changeFile) })
}

func TestRealTreeWatchHearsADirectoryMadeWithFilesInItAndThenChangesInsideIt(t *testing.T) {
	t.Parallel()
	f := startRealTree(t, &watchBudget{max: 1000}, nil)
	position := f.settle()
	f.write("a/b/c/first.txt")
	_, position = f.waitFor("the new tree", position, func(c []watchChange) bool {
		return hasChange(c, "a", changeDirEntry) && hasPath(c, "a/b/c/first.txt")
	})
	// The directories that appeared are watched themselves.
	f.write("a/b/c/second.txt")
	f.waitFor("a file in the new directory", position, func(c []watchChange) bool { return hasPath(c, "a/b/c/second.txt") })
}

func TestRealTreeWatchHearsGitsOwnFilesAndHiddenDirectories(t *testing.T) {
	t.Parallel()
	f := startRealTree(t, &watchBudget{max: 1000}, func(root string) {
		for _, rel := range []string{".git/refs/heads", ".git/objects/pack", ".github"} {
			if err := os.MkdirAll(filepath.Join(root, rel), 0o700); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.WriteFile(filepath.Join(root, ".git", "HEAD"), []byte("ref: refs/heads/main\n"), 0o600); err != nil {
			t.Fatal(err)
		}
	})
	position := f.settle()
	// Git replaces HEAD and the index by renaming a lock file over them.
	if err := os.WriteFile(filepath.Join(f.root, ".git", "HEAD.lock"), []byte("ref: refs/heads/other\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(f.root, ".git", "HEAD.lock"), filepath.Join(f.root, ".git", "HEAD")); err != nil {
		t.Fatal(err)
	}
	f.write(".git/refs/heads/main")
	f.write(".github/workflow.yml")
	f.waitFor("git's files and a hidden folder", position, func(c []watchChange) bool {
		return hasPath(c, ".git/HEAD") && hasPath(c, ".git/refs/heads/main") && hasPath(c, ".github/workflow.yml")
	})
}

func TestRealTreeWatchDoesNotHearNoiseDirectoriesOrGitsObjectStore(t *testing.T) {
	t.Parallel()
	f := startRealTree(t, &watchBudget{max: 1000}, func(root string) {
		for _, rel := range []string{"node_modules/pkg", ".git/objects/ab", "target"} {
			if err := os.MkdirAll(filepath.Join(root, rel), 0o700); err != nil {
				t.Fatal(err)
			}
		}
	})
	position := f.settle()
	f.write("node_modules/pkg/index.js")
	f.write(".git/objects/ab/cdef")
	f.write("target/out.bin")
	f.write("real.txt")
	f.waitFor("the one file that counts", position, func(c []watchChange) bool { return hasPath(c, "real.txt") })
	f.settle() // everything written before this marker has been delivered by now
	heard, _ := f.waitFor("the whole burst", position, func([]watchChange) bool { return true })
	for _, change := range heard {
		if strings.HasPrefix(change.path, "node_modules/") || strings.HasPrefix(change.path, ".git/objects/") ||
			strings.HasPrefix(change.path, "target/") {
			t.Errorf("heard %v from a directory the watch leaves out", change)
		}
	}
}

func TestRealTreeWatchStopIsIdempotent(t *testing.T) {
	t.Parallel()
	f := startRealTree(t, &watchBudget{max: 1000}, nil)
	f.stop()
	f.stop()
}

func TestRealTreeWatchFailsTheLogWhenTheRootIsRemoved(t *testing.T) {
	t.Parallel()
	f := startRealTree(t, &watchBudget{max: 1000}, nil)
	if err := os.RemoveAll(f.root); err != nil {
		t.Fatal(err)
	}
	select {
	case <-f.log.failed:
	case <-time.After(15 * time.Second):
		t.Fatal("a removed root must fail the watch")
	}
	if _, _, rescan, _ := f.log.read(0); !rescan {
		t.Fatal("a failed log answers rescan")
	}
}
