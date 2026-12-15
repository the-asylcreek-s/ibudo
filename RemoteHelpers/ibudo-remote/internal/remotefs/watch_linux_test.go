//go:build linux

package remotefs

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"testing"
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
	wd := n.byRel["src"]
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
	_, siblingKept := n.byRel["moved-on"]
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
	_, oldKept := n.byRel["old"]
	_, newKept := n.byRel["new"]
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
