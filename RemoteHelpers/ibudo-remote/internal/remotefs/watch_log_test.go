package remotefs

import (
	"errors"
	"slices"
	"testing"
	"time"
)

func TestChangeLogReadsWhatCameAfterAPosition(t *testing.T) {
	t.Parallel()
	log := newChangeLog(100, 1<<20)
	log.add(watchChange{"a", changeFile})
	_, base, _, _ := log.read(0)
	if base != 1 {
		t.Fatalf("head %d", base)
	}
	log.add(watchChange{"b", changeFile})
	log.add(watchChange{"c", changeDirEntry})
	changes, head, rescan, _ := log.read(base)
	if rescan || head != 3 || len(changes) != 2 || changes[0].path != "b" || changes[1].kind != changeDirEntry {
		t.Fatalf("changes %+v head %d rescan %v", changes, head, rescan)
	}
	if changes, _, _, _ := log.read(head); len(changes) != 0 {
		t.Fatalf("nothing after the head: %+v", changes)
	}
}

func TestChangeLogWakesWaitersOnAdd(t *testing.T) {
	t.Parallel()
	log := newChangeLog(100, 1<<20)
	_, _, _, wake := log.read(0)
	select {
	case <-wake:
		t.Fatal("woken with nothing logged")
	default:
	}
	log.add(watchChange{"a", changeFile})
	select {
	case <-wake:
	case <-time.After(time.Second):
		t.Fatal("an add must wake a waiter")
	}
}

func TestChangeLogSaysRescanToAReaderItsEvictionPassed(t *testing.T) {
	t.Parallel()
	log := newChangeLog(3, 1<<20)
	for _, path := range []string{"a", "b", "c", "d", "e"} {
		log.add(watchChange{path, changeFile})
	}
	if _, _, rescan, _ := log.read(1); !rescan {
		t.Fatal("a reader behind the oldest entry kept must rescan")
	}
	changes, _, rescan, _ := log.read(2)
	if rescan || !slices.Equal(changePaths(changes), []string{"c", "d", "e"}) {
		t.Fatalf("a reader at the oldest kept entry continues: %v %v", changePaths(changes), rescan)
	}
}

func TestChangeLogByteCapEvicts(t *testing.T) {
	t.Parallel()
	log := newChangeLog(100, 10)
	log.add(watchChange{"aaaaaa", changeFile})
	log.add(watchChange{"bbbbbb", changeFile})
	if _, _, rescan, _ := log.read(0); !rescan {
		t.Fatal("the byte cap must have evicted the first entry")
	}
}

func TestChangeLogFailureIsStickyAndSignalled(t *testing.T) {
	t.Parallel()
	log := newChangeLog(100, 1<<20)
	log.fail(errWatchOverflow)
	log.fail(errWatchRootGone)
	select {
	case <-log.failed:
	default:
		t.Fatal("failed must be closed")
	}
	if !errors.Is(log.failure(), errWatchOverflow) {
		t.Fatalf("the first reason stands: %v", log.failure())
	}
	log.add(watchChange{"a", changeFile})
	if _, _, rescan, _ := log.read(0); !rescan {
		t.Fatal("a failed log answers rescan")
	}
}

func TestChangeLogPositionBeyondTheHeadIsARescan(t *testing.T) {
	t.Parallel()
	log := newChangeLog(100, 1<<20)
	log.add(watchChange{"a", changeFile})
	if _, _, rescan, _ := log.read(5); !rescan {
		t.Fatal("a position the log never reached must rescan")
	}
}

func TestWatchCursorCarriesTheEpoch(t *testing.T) {
	t.Parallel()
	cursor := watchCursor(7, 42)
	epoch, position := splitWatchCursor(cursor)
	if epoch != 7 || position != 42 || cursor == 0 {
		t.Fatalf("epoch %d position %d cursor %d", epoch, position, cursor)
	}
}

func TestTreeDirectoriesNameWhatToReload(t *testing.T) {
	t.Parallel()
	cases := []struct {
		name        string
		changes     []watchChange
		directories []string
		invalidated []string
	}{
		{"a file in a folder", []watchChange{{"src/a.go", changeFile}}, []string{"src"}, nil},
		{"a file at the root", []watchChange{{"a.go", changeFile}}, []string{"."}, nil},
		{"a created directory", []watchChange{{"src/new", changeDirEntry}}, []string{"src", "src/new"}, []string{"src/new"}},
		{"a directory's permissions", []watchChange{{"src", changeDirMeta}}, []string{"src"}, nil},
		{"the root's own permissions", []watchChange{{"", changeDirMeta}}, []string{"."}, nil},
		{"the same folder twice", []watchChange{{"src/a", changeFile}, {"src/b", changeFile}}, []string{"src"}, nil},
	}
	for _, tc := range cases {
		directories, invalidated, rescan := treeDirectories(tc.changes)
		if rescan || !slices.Equal(directories, tc.directories) || !slices.Equal(invalidated, tc.invalidated) {
			t.Errorf("%s: %q %q %v", tc.name, directories, invalidated, rescan)
		}
	}
}

func TestTreeDirectoriesAskForARescanPastTheCap(t *testing.T) {
	t.Parallel()
	var changes []watchChange
	for i := 0; i <= maxTreeDirectories; i++ {
		changes = append(changes, watchChange{string(rune('a'+i%26)) + string(rune('a'+i/26)) + "/f", changeFile})
	}
	if _, _, rescan := treeDirectories(changes); !rescan {
		t.Fatal("more directories than the cap must ask for a rescan")
	}
}

func TestSkippedWatchPaths(t *testing.T) {
	t.Parallel()
	cases := []struct {
		root, rel string
		skipped   bool
	}{
		{"/home/u/repo", "src/a.go", false},
		{"/home/u/repo", ".github/workflows", false},
		{"/home/u/repo", ".git", false},
		{"/home/u/repo", ".git/HEAD", false},
		{"/home/u/repo", ".git/refs/heads/main", false},
		{"/home/u/repo", ".git/objects", true},
		{"/home/u/repo", ".git/objects/ab/cdef", true},
		{"/home/u/repo", ".git/lfs/tmp", true},
		{"/home/u/repo", "node_modules/x/index.js", true},
		{"/home/u/repo", "pkg/target/debug", true},
		{"/home/u/repo/.git", "objects/ab", true},
		{"/home/u/repo/.git", "refs/heads/main", false},
		{"/home/u/repo", ".git/refs/heads/target/x", false}, // a branch may be named like noise
		{"/home/u/repo/.git", "refs/heads/target/x", false},
		{"/home/u/repo", "vendor/lib/.git/HEAD", true},
		{"/home/u/build/repo", "src/a.go", false}, // only the part below the root counts as noise
		{"/home/u/repo", "objects/a", false},      // an ordinary directory that happens to be called objects
	}
	for _, tc := range cases {
		if got := skippedWatchPath(tc.root, tc.rel, testNoise); got != tc.skipped {
			t.Errorf("%s + %s: %v, want %v", tc.root, tc.rel, got, tc.skipped)
		}
	}
}

func changePaths(changes []watchChange) []string {
	var list []string
	for _, change := range changes {
		list = append(list, change.path)
	}
	return list
}
