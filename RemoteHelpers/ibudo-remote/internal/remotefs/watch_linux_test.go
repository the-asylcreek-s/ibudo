//go:build linux

package remotefs

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"syscall"
	"testing"
	"time"
)

func startedInotify(t *testing.T, root string, budget *watchBudget) (*inotifier, *batcher) {
	t.Helper()
	out := newBatcher()
	n, err := platformNotifier(root, budget, out)
	if err != nil {
		t.Skipf("inotify is not available here: %v", err)
	}
	t.Cleanup(n.close)
	return n.(*inotifier), out
}

func TestInotifyBudgetLimitsWatchesAndReleasesThem(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	budget := &watchBudget{max: 2}
	n, _ := startedInotify(t, root, budget)
	if err := n.watch(""); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"a", "b"} {
		if err := os.Mkdir(filepath.Join(root, name), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	if err := n.watch("a"); err != nil {
		t.Fatal(err)
	}
	if err := n.watch("b"); !errors.Is(err, errWatchLimit) {
		t.Fatalf("a third watch past the budget: %v", err)
	}
	// Watching a directory again takes nothing more.
	if err := n.watch("a"); err != nil {
		t.Fatal(err)
	}
	if budget.inUse() != 2 {
		t.Fatalf("in use %d", budget.inUse())
	}
	n.close()
	n.close()
	if budget.inUse() != 0 {
		t.Fatalf("close must give every watch back: %d", budget.inUse())
	}
	if err := n.watch(""); err == nil {
		t.Fatal("a closed notifier takes no watches")
	}
}

func TestInotifyMapsEventsToIndexChanges(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	n, out := startedInotify(t, root, &watchBudget{max: 10})
	if err := n.watch(""); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(root, "src"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := n.watch("src"); err != nil {
		t.Fatal(err)
	}
	// The kernel reports the mkdir above on its own; let that event arrive before the cases feed events by hand,
	// or it lands in one of their batches.
	eventually(t, "the kernel to report the new directory", func() bool {
		got, _, err := out.take()
		return err == nil && sameChanges(got, IndexChanges{Rescan: []string{"src"}})
	})
	wd := watchDescriptor(n, "src")
	cases := []struct {
		name string
		wd   int
		mask uint32
		file string
		want IndexChanges
	}{
		{"a file created", wd, syscall.IN_CREATE, "a.go", IndexChanges{Reconcile: []string{"src/a.go"}}},
		{"a file moved in", wd, syscall.IN_MOVED_TO, "b.go", IndexChanges{Reconcile: []string{"src/b.go"}}},
		{"a file removed", wd, syscall.IN_DELETE, "c.go", IndexChanges{Reconcile: []string{"src/c.go"}}},
		{"a directory created", wd, syscall.IN_CREATE | syscall.IN_ISDIR, "d", IndexChanges{Rescan: []string{"src/d"}}},
		{"a directory moved away", wd, syscall.IN_MOVED_FROM | syscall.IN_ISDIR, "e", IndexChanges{Rescan: []string{"src/e"}}},
		{"a directory's permissions", wd, syscall.IN_ATTRIB | syscall.IN_ISDIR, "f", IndexChanges{Reread: []string{"src/f"}}},
		{"the watched directory's permissions", wd, syscall.IN_ATTRIB, "", IndexChanges{Reread: []string{"src"}}},
		{".gitignore written", wd, syscall.IN_CLOSE_WRITE, ".gitignore", IndexChanges{Rescan: []string{"src"}}},
		{"a repository appears", wd, syscall.IN_CREATE | syscall.IN_ISDIR, ".git", IndexChanges{Rescan: []string{"src"}}},
		{"a file is only edited", wd, syscall.IN_CLOSE_WRITE, "a.go", IndexChanges{}},
		{"a file's permissions", wd, syscall.IN_ATTRIB, "a.go", IndexChanges{}},
		{"an unknown watch", 9999, syscall.IN_CREATE, "x", IndexChanges{}},
	}
	for _, tc := range cases {
		n.handle(tc.wd, tc.mask, tc.file)
		got, _, err := out.take()
		if err != nil {
			t.Fatalf("%s: %v", tc.name, err)
		}
		if !sameChanges(got, tc.want) {
			t.Errorf("%s: %+v, want %+v", tc.name, got, tc.want)
		}
	}
}

func sameChanges(a, b IndexChanges) bool {
	return equalStrings(a.Reconcile, b.Reconcile) && equalStrings(a.Rescan, b.Rescan) &&
		equalStrings(a.Reread, b.Reread) && equalStrings(a.Relist, b.Relist)
}

func equalStrings(a, b []string) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func TestInotifyDegradesOnOverflowAndWhenTheRootGoes(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	n, out := startedInotify(t, root, &watchBudget{max: 10})
	if err := n.watch(""); err != nil {
		t.Fatal(err)
	}
	n.handle(-1, syscall.IN_Q_OVERFLOW, "")
	if _, _, err := out.take(); !errors.Is(err, errWatchOverflow) {
		t.Fatalf("overflow: %v", err)
	}

	root2 := t.TempDir()
	n2, out2 := startedInotify(t, root2, &watchBudget{max: 10})
	if err := n2.watch(""); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(root2); err != nil {
		t.Fatal(err)
	}
	eventually(t, "the removed root to fail the watch", func() bool {
		_, _, err := out2.take()
		return errors.Is(err, errWatchRootGone)
	})
}

func TestInotifyForgetsADirectoryThatLeftTheTree(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	outside := t.TempDir()
	budget := &watchBudget{max: 10}
	n, _ := startedInotify(t, root, budget)
	// "moved-on" shares a prefix with "moved" and stays; "moved/deep/er" goes with its parent.
	for _, rel := range []string{"moved/deep/er", "moved-on"} {
		if err := os.MkdirAll(filepath.Join(root, rel), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	for _, rel := range []string{"", "moved", "moved/deep", "moved/deep/er", "moved-on"} {
		if err := n.watch(rel); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Rename(filepath.Join(root, "moved"), filepath.Join(outside, "moved")); err != nil {
		t.Fatal(err)
	}
	eventually(t, "the orphaned watches to be released", func() bool { return budget.inUse() == 2 })
	n.mu.Lock()
	siblingKept := watchDescriptor(n, "moved-on") != 0
	n.mu.Unlock()
	if !siblingKept {
		t.Fatal("a directory whose name only starts like the moved one keeps its watch")
	}
}

func TestInotifyRenamedDirectoryKeepsItsWatchUnderTheNewPath(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	budget := &watchBudget{max: 10}
	n, _ := startedInotify(t, root, budget)
	if err := os.Mkdir(filepath.Join(root, "old"), 0o700); err != nil {
		t.Fatal(err)
	}
	for _, rel := range []string{"", "old"} {
		if err := n.watch(rel); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Rename(filepath.Join(root, "old"), filepath.Join(root, "new")); err != nil {
		t.Fatal(err)
	}
	if err := n.watch("new"); err != nil { // the index reads the new path and announces it
		t.Fatal(err)
	}
	n.mu.Lock()
	oldKept := watchDescriptor(n, "old") != 0
	newKept := watchDescriptor(n, "new") != 0
	n.mu.Unlock()
	if oldKept || !newKept || budget.inUse() != 2 {
		t.Fatalf("old %v new %v in use %d", oldKept, newKept, budget.inUse())
	}
}

func TestServiceBudgetCapDegradesToAnUnwatchedIndexAndFreesTheWatches(t *testing.T) {
	t.Parallel()
	f := newServiceFixture(t)
	f.service.newNotifier = platformNotifier
	f.service.budget = &watchBudget{max: 2}
	root := f.root("a/f.go", "b/f.go", "c/f.go")
	opened := f.open(root)
	if opened.Watching || opened.Total != 6 {
		t.Fatalf("opened %+v", opened)
	}
	if f.service.budget.inUse() != 0 {
		t.Fatalf("a degraded watch holds %d", f.service.budget.inUse())
	}

	watched := newServiceFixture(t)
	watched.service.newNotifier = platformNotifier
	watched.service.budget = &watchBudget{max: 100}
	wroot := watched.root("a/f.go", "b/f.go")
	if opened := watched.open(wroot); !opened.Watching {
		t.Fatalf("opened %+v", opened)
	}
	if watched.service.budget.inUse() != 3 {
		t.Fatalf("root, a and b: %d", watched.service.budget.inUse())
	}
	watched.service.Close()
	eventually(t, "Close to give every watch back", func() bool { return watched.service.budget.inUse() == 0 })
}

// recordingSink notes what a notifier reports, in order.
type recordingSink struct {
	mu     sync.Mutex
	events []string
	err    error
}

func (r *recordingSink) note(kind, rel string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.events = append(r.events, kind+" "+rel)
}
func (r *recordingSink) addReconcile(rel string) { r.note("file", rel) }
func (r *recordingSink) addRescan(rel string)    { r.note("dir", rel) }
func (r *recordingSink) addReread(rel string)    { r.note("meta", rel) }
func (r *recordingSink) fail(err error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.err = err
}

func (r *recordingSink) take() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	events := r.events
	r.events = nil
	return events
}

func TestInotifyRawModeReportsEveryNameAsItIs(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	sink := &recordingSink{}
	n, err := newInotifier(root, &watchBudget{max: 10}, sink, true)
	if err != nil {
		t.Skipf("inotify is not available here: %v", err)
	}
	t.Cleanup(n.close)
	if err := n.watch(""); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(root, "src"), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := n.watch("src"); err != nil {
		t.Fatal(err)
	}
	// The kernel reports the mkdir on its own; drain it before the cases feed events by hand.
	eventually(t, "the kernel to report the new directory", func() bool {
		return slices.Contains(sink.take(), "dir src")
	})
	wd := watchDescriptor(n, "src")
	cases := []struct {
		name string
		mask uint32
		file string
		want string
	}{
		{"a file created", syscall.IN_CREATE, "a.go", "file src/a.go"},
		{"a file edited", syscall.IN_CLOSE_WRITE, "a.go", "file src/a.go"},
		{"a file's permissions", syscall.IN_ATTRIB, "a.go", "file src/a.go"},
		{"a file removed", syscall.IN_DELETE, "a.go", "file src/a.go"},
		{".gitignore written", syscall.IN_CLOSE_WRITE, ".gitignore", "file src/.gitignore"},
		{"a directory created", syscall.IN_CREATE | syscall.IN_ISDIR, "d", "dir src/d"},
		{"a repository appears", syscall.IN_CREATE | syscall.IN_ISDIR, ".git", "dir src/.git"},
		{"a directory moved away", syscall.IN_MOVED_FROM | syscall.IN_ISDIR, "e", "dir src/e"},
		{"a directory's permissions", syscall.IN_ATTRIB | syscall.IN_ISDIR, "f", "meta src/f"},
		{"the watched directory's permissions", syscall.IN_ATTRIB, "", "meta src"},
	}
	for _, tc := range cases {
		n.handle(wd, tc.mask, tc.file)
		if got := sink.take(); !slices.Equal(got, []string{tc.want}) {
			t.Errorf("%s: %q, want %q", tc.name, got, tc.want)
		}
	}
	n.handle(-1, syscall.IN_Q_OVERFLOW, "")
	if !errors.Is(sink.err, errWatchOverflow) {
		t.Fatalf("overflow: %v", sink.err)
	}
}

func TestTreeWatchOverTheBudgetFailsTheStartAndGivesTheWatchesBack(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	for _, rel := range []string{"a/x", "b", "c"} {
		if err := os.MkdirAll(filepath.Join(root, rel), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	budget := &watchBudget{max: 3}
	if _, err := platformTreeWatch(context.Background(), root, testNoise, budget, newChangeLog(10, 1024)); !errors.Is(err, errWatchLimit) {
		t.Fatalf("a tree of five directories against a budget of three: %v", err)
	}
	if budget.inUse() != 0 {
		t.Fatalf("a failed start holds %d", budget.inUse())
	}
}

func TestTreeWatchFailsTheLogWhenNewDirectoriesExceedTheBudget(t *testing.T) {
	t.Parallel()
	root := t.TempDir()
	budget := &watchBudget{max: 3}
	log := newChangeLog(100, 4096)
	stop, err := platformTreeWatch(context.Background(), root, testNoise, budget, log)
	if err != nil {
		t.Skipf("inotify is not available here: %v", err)
	}
	t.Cleanup(stop)
	for _, rel := range []string{"a/b/c/d", "e"} {
		if err := os.MkdirAll(filepath.Join(root, rel), 0o700); err != nil {
			t.Fatal(err)
		}
	}
	select {
	case <-log.failed:
	case <-time.After(10 * time.Second):
		t.Fatal("directories past the budget must fail the watch")
	}
	if !errors.Is(log.failure(), errWatchLimit) {
		t.Fatalf("failure %v", log.failure())
	}
	stop()
	if budget.inUse() != 0 {
		t.Fatalf("stopping gives every watch back: %d", budget.inUse())
	}
}

// watchDescriptor is the descriptor watching the directory, or 0 (inotify descriptors start at 1). The caller holds n.mu, or
// no events are in flight.
func watchDescriptor(n *inotifier, rel string) int {
	for wd, dir := range n.byWD {
		if dir == rel {
			return wd
		}
	}
	return 0
}
