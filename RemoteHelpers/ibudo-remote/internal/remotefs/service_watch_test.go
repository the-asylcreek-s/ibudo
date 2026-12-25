package remotefs

import (
	"context"
	"encoding/json"
	"errors"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"
)

// fakeNotifier is a notifier the test drives: it records what the index asked it to watch, can refuse
// a directory, and reports into the service's batcher when told to.
type fakeNotifier struct {
	mu      sync.Mutex
	watched []string
	refuse  map[string]error
	closed  int
	out     *batcher
}

func (n *fakeNotifier) watch(rel string) error {
	n.mu.Lock()
	defer n.mu.Unlock()
	if err := n.refuse[rel]; err != nil {
		return err
	}
	n.watched = append(n.watched, rel)
	return nil
}

func (n *fakeNotifier) close() {
	n.mu.Lock()
	defer n.mu.Unlock()
	n.closed++
}

func (n *fakeNotifier) closedCount() int {
	n.mu.Lock()
	defer n.mu.Unlock()
	return n.closed
}

func (n *fakeNotifier) watchedDirectories() []string {
	n.mu.Lock()
	defer n.mu.Unlock()
	return slices.Clone(n.watched)
}

// watchedFixture is a service whose watches are fakeNotifiers, with a short wait and burst window.
type watchedFixture struct {
	*serviceFixture
	clockMu   sync.Mutex
	mu        sync.Mutex
	notifiers []*fakeNotifier
	refuse    map[string]error
}

func newWatchedFixture(t *testing.T) *watchedFixture {
	t.Helper()
	f := &watchedFixture{serviceFixture: newServiceFixture(t), refuse: map[string]error{}}
	f.service.newNotifier = func(_ string, _ *watchBudget, out *batcher) (notifier, error) {
		f.mu.Lock()
		defer f.mu.Unlock()
		n := &fakeNotifier{out: out, refuse: f.refuse}
		f.notifiers = append(f.notifiers, n)
		return n, nil
	}
	// The watch's own goroutine reads the clock, so it is guarded.
	f.service.now = func() time.Time {
		f.clockMu.Lock()
		defer f.clockMu.Unlock()
		return f.clock
	}
	f.service.changesWait = 30 * time.Millisecond
	f.service.coalesce = time.Millisecond
	f.service.sweepEvery = 2 * time.Millisecond
	return f
}

func (f *watchedFixture) advance(d time.Duration) {
	f.clockMu.Lock()
	defer f.clockMu.Unlock()
	f.clock = f.clock.Add(d)
}

func (f *watchedFixture) notifier(i int) *fakeNotifier {
	f.mu.Lock()
	defer f.mu.Unlock()
	if i >= len(f.notifiers) {
		f.t.Fatalf("no notifier %d (have %d)", i, len(f.notifiers))
	}
	return f.notifiers[i]
}

func (f *watchedFixture) changes(root string, generation string, cursor uint64) (indexRefreshed, string) {
	f.t.Helper()
	data, code := f.call(map[string]any{"method": "fs.index.changes", "root": root, "generation": generation, "cursor": cursor})
	if code != "" {
		return indexRefreshed{}, code
	}
	var reply indexRefreshed
	if err := json.Unmarshal(data, &reply); err != nil {
		f.t.Fatal(err)
	}
	return reply, ""
}

func eventually(t *testing.T, what string, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatalf("timed out waiting for %s", what)
		}
		time.Sleep(2 * time.Millisecond)
	}
}

func TestWatchedOpenWatchesEveryCoveredDirectoryAndFollowsChanges(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	root := f.root("a.txt", "src/b.go", "node_modules/skip.js", ".hidden/x")
	opened := f.open(root)
	if !opened.Watching {
		t.Fatalf("opened %+v", opened)
	}
	n := f.notifier(0)
	watched := n.watchedDirectories()
	slices.Sort(watched)
	if want := []string{"", "src"}; !slices.Equal(watched, want) {
		t.Fatalf("watched %q, want %q (hidden and noise directories are not covered)", watched, want)
	}

	writeSearchFile(t, filepath.Join(root, "src", "new.go"))
	n.out.addReconcile("src/new.go")
	f.service.changesWait = 5 * time.Second // returns when the watch reports, however loaded the machine
	reply, code := f.changes(root, opened.Generation, opened.Cursor)
	f.service.changesWait = 30 * time.Millisecond
	if code != "" || reply.Reset || len(reply.Upserts) != 1 || reply.Upserts[0].Path != "src/new.go" || reply.Cursor == opened.Cursor {
		t.Fatalf("changes %+v %q", reply, code)
	}

	// A refresh of a watched root serves what the watch fed: it does not scan the disk again.
	writeSearchFile(t, filepath.Join(root, "unreported.go"))
	if refreshed := f.refresh(root, opened); refreshed.Reset || len(refreshed.Upserts) != 1 || refreshed.Upserts[0].Path != "src/new.go" {
		t.Fatalf("refresh %+v", refreshed)
	}

	// The wait ends empty when nothing changes, with the same cursor to ask again from.
	quiet, code := f.changes(root, opened.Generation, reply.Cursor)
	if code != "" || quiet.Reset || len(quiet.Upserts)+len(quiet.Removes) != 0 || quiet.Cursor != reply.Cursor {
		t.Fatalf("quiet %+v %q", quiet, code)
	}
}

func TestChangesWakesAsSoonAsTheWatchReports(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.changesWait = time.Minute
	root := f.root("src/b.go")
	opened := f.open(root)
	n := f.notifier(0)
	done := make(chan indexRefreshed, 1)
	go func() {
		reply, _ := f.changes(root, opened.Generation, opened.Cursor)
		done <- reply
	}()
	time.Sleep(10 * time.Millisecond) // the poll is waiting (the test does not need it to be: either order must deliver)
	writeSearchFile(t, filepath.Join(root, "src", "late.go"))
	n.out.addReconcile("src/late.go")
	select {
	case reply := <-done:
		if len(reply.Upserts) != 1 || reply.Upserts[0].Path != "src/late.go" {
			t.Fatalf("reply %+v", reply)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a change did not end the wait")
	}
}

func TestChangesAnswersResetWhenItCannotFollow(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	root := f.root("a.txt")
	opened := f.open(root)
	for name, tc := range map[string]struct {
		root, generation string
	}{
		"another generation": {root, "other"},
		"an unopened root":   {f.root("b.txt"), opened.Generation},
	} {
		if reply, code := f.changes(tc.root, tc.generation, 0); code != "" || !reply.Reset {
			t.Errorf("%s: %+v %q", name, reply, code)
		}
	}
}

func TestAnUnwatchedRootHasNothingToFollow(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.newNotifier = nil // a platform with no watch
	root := f.root("c.txt")
	opened := f.open(root)
	if opened.Watching {
		t.Fatalf("a root with no notifier is not watched: %+v", opened)
	}
	if reply, code := f.changes(root, opened.Generation, opened.Cursor); code != "" || !reply.Reset {
		t.Errorf("unwatched: %+v %q", reply, code)
	}
}

func TestChangesCancelsWithItsContext(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.changesWait = time.Minute
	root := f.root("a.txt")
	opened := f.open(root)
	ctx, cancel := context.WithCancel(context.Background())
	payload, _ := json.Marshal(map[string]any{"method": "fs.index.changes", "root": root, "generation": opened.Generation, "cursor": opened.Cursor})
	code := make(chan string, 1)
	go func() {
		_, c := f.service.Execute(ctx, payload)
		code <- c
	}()
	time.Sleep(5 * time.Millisecond)
	cancel()
	select {
	case got := <-code:
		if got != "cancelled" {
			t.Fatalf("code %q", got)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("cancel did not end the wait")
	}
}

func TestCapHitDuringTheFirstScanLeavesAnUnwatchedIndex(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.refuse["src"] = errWatchLimit
	root := f.root("a.txt", "src/b.go")
	opened := f.open(root)
	if opened.Watching || opened.Total != 3 {
		t.Fatalf("a root that cannot be fully watched is served unwatched: %+v", opened)
	}
	if f.notifier(0).closedCount() == 0 {
		t.Fatal("the watch must release what it holds")
	}
	// Refresh-on-open still works, and the root still answers reset to a long poll.
	writeSearchFile(t, filepath.Join(root, "new.go"))
	refreshed := f.refresh(root, opened)
	if refreshed.Reset || len(refreshed.Upserts) != 1 {
		t.Fatalf("refresh %+v", refreshed)
	}
	if reply, code := f.changes(root, opened.Generation, refreshed.Cursor); code != "" || !reply.Reset {
		t.Fatalf("changes of an unwatched root: %+v %q", reply, code)
	}
	again := f.open(root)
	if again.Watching || again.Generation != opened.Generation || again.Total != 4 {
		t.Fatalf("a reopen of an unwatched root rescans it: %+v", again)
	}
}

func TestAWatchThatGivesOutEvictsTheRootAndResetsFollowers(t *testing.T) {
	t.Parallel()
	for name, failure := range map[string]error{
		"events lost":  errWatchOverflow,
		"root removed": errWatchRootGone,
		"limit":        errWatchLimit,
	} {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			f := newWatchedFixture(t)
			f.service.changesWait = time.Minute
			root := f.root("a.txt")
			opened := f.open(root)
			n := f.notifier(0)
			done := make(chan indexRefreshed, 1)
			go func() {
				reply, _ := f.changes(root, opened.Generation, opened.Cursor)
				done <- reply
			}()
			time.Sleep(5 * time.Millisecond)
			n.out.fail(failure)
			select {
			case reply := <-done:
				if !reply.Reset {
					t.Fatalf("a waiting follower must be reset: %+v", reply)
				}
			case <-time.After(5 * time.Second):
				t.Fatal("the failure did not end the wait")
			}
			eventually(t, "the watch to be released", func() bool { return n.closedCount() > 0 })
			// The next open builds a fresh, watched index.
			again := f.open(root)
			if !again.Watching || again.Generation == opened.Generation {
				t.Fatalf("reopen %+v", again)
			}
			if reply, code := f.changes(root, opened.Generation, opened.Cursor); code != "" || !reply.Reset {
				t.Fatalf("the old generation must reset: %+v %q", reply, code)
			}
		})
	}
}

func TestEvictionExpiryAndCloseStopTheWatch(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.maxRoots = 1
	first := f.root("a.txt")
	f.open(first)
	second := f.root("b.txt")
	f.open(second) // the least recently used root makes room
	if f.notifier(0).closedCount() == 0 {
		t.Fatal("an evicted root must stop its watch")
	}

	// The watched root notices its own idleness: nobody has to ask for it to expire.
	f.advance(serviceIdleTTL + time.Second)
	eventually(t, "the idle root's watch to stop", func() bool { return f.notifier(1).closedCount() > 0 })
	f.service.mu.Lock()
	kept := len(f.service.entries)
	f.service.mu.Unlock()
	if kept != 0 {
		t.Fatalf("%d roots kept after the idle TTL", kept)
	}

	third := f.root("c.txt")
	f.open(third)
	f.service.Close()
	eventually(t, "Close to stop the watch", func() bool { return f.notifier(2).closedCount() > 0 })
}

func TestAnIdleRootIsKeptWhileAFollowerWaits(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.changesWait = time.Minute // the wait ends on the change below, not on its own timer
	root := f.root("a.txt")
	opened := f.open(root)
	f.open(f.root("b.txt"))
	done := make(chan struct{})
	go func() {
		defer close(done)
		f.changes(root, opened.Generation, opened.Cursor)
	}()
	eventually(t, "the follower to be waiting", func() bool {
		f.service.mu.Lock()
		defer f.service.mu.Unlock()
		return f.service.entries[rootKey{root, NoiseKey(testNoise)}].polling == 1
	})
	f.advance(serviceIdleTTL + time.Second)
	// The idle root expires in the same sweep, so by then the sweep has seen the advanced clock.
	eventually(t, "the idle root to expire", func() bool { return f.notifier(1).closedCount() > 0 })
	if f.notifier(0).closedCount() != 0 {
		t.Fatal("a root a client is waiting on must not expire")
	}
	writeSearchFile(t, filepath.Join(root, "late.txt"))
	f.notifier(0).out.addReconcile("late.txt")
	<-done
}

func TestBatcherDedupesAndFailsPastItsCap(t *testing.T) {
	t.Parallel()
	b := newBatcher()
	b.max = 3
	b.addReconcile("a")
	b.addReconcile("a")
	b.addRescan("a")
	b.addRelist("d")
	changes, rebuild, err := b.take()
	if err != nil || rebuild || len(changes.Reconcile) != 1 || len(changes.Rescan) != 1 || len(changes.Relist) != 1 {
		t.Fatalf("%+v %v %v", changes, rebuild, err)
	}
	for _, rel := range []string{"1", "2", "3", "4"} {
		b.addReconcile(rel)
	}
	if _, _, err := b.take(); !errors.Is(err, errWatchOverflow) {
		t.Fatalf("a batch past its cap must fail: %v", err)
	}
	b.addReconcile("late")
	if _, _, err := b.take(); !errors.Is(err, errWatchOverflow) {
		t.Fatalf("the failure is sticky: %v", err)
	}
}

func TestWatchBudgetCountsAndReleases(t *testing.T) {
	t.Parallel()
	b := &watchBudget{max: 2}
	if !b.take() || !b.take() || b.take() {
		t.Fatal("the budget allows exactly max watches")
	}
	b.give()
	if !b.take() || b.inUse() != 2 {
		t.Fatalf("inUse %d", b.inUse())
	}
}

func decodeRefreshed(t *testing.T, data []byte) indexRefreshed {
	t.Helper()
	var reply indexRefreshed
	if err := json.Unmarshal(data, &reply); err != nil {
		t.Fatal(err)
	}
	return reply
}

func TestWatchedRootWhoseFirstScanRanOutOfTimeIsNotTrustedAsComplete(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.options.Limits.Scan = time.Nanosecond
	root := f.root("top.go", "src/a.go", "src/deep/b.go")
	opened := f.open(root)
	if !slices.Contains(opened.Limited, "elapsedTime") {
		t.Fatalf("the first scan should have run out of time: %v", opened.Limited)
	}

	f.service.mu.Lock()
	f.service.entries[rootKey{root, NoiseKey(testNoise)}].index.limits.Scan = time.Minute
	f.service.mu.Unlock()
	// The directories the first scan never listed carry no watch, so the watch cannot vouch for them:
	// the refresh scans again, and the root is not reported as watched.
	refreshed := f.refresh(root, opened)
	var added []string
	for _, record := range refreshed.Upserts {
		added = append(added, record.Path)
	}
	slices.Sort(added)
	want := []string{"src", "src/a.go", "src/deep", "src/deep/b.go", "top.go"}
	if !slices.Equal(added, want) {
		t.Fatalf("refresh upserts %v, want %v", added, want)
	}
	if opened.Watching {
		t.Fatal("an incomplete watch must not be reported as watching")
	}
}

func TestTheHomeFolderIsIndexedOnRequestAndNeverWatched(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	home := f.root("notes.txt")
	f.service.home = home
	opened := f.open(home)
	if opened.Watching || opened.Total != 1 {
		t.Fatalf("home opens unwatched: %+v", opened)
	}
	f.mu.Lock()
	started := len(f.notifiers)
	f.mu.Unlock()
	if started != 0 {
		t.Fatalf("home started %d watches", started)
	}
	if reply, code := f.changes(home, opened.Generation, opened.Cursor); code != "" || !reply.Reset {
		t.Fatalf("home has nothing to follow: %+v %q", reply, code)
	}
	if got := f.refresh(home, opened); got.Reset {
		t.Fatalf("home is kept, so a refresh answers a delta: %+v", got)
	}
	if other := f.open(f.root("a.txt")); !other.Watching {
		t.Fatalf("another root is watched: %+v", other)
	}
}

func TestServiceKeepsOneIndexPerNoiseList(t *testing.T) {
	t.Parallel()
	f := newWatchedFixture(t)
	f.service.changesWait = 5 * time.Second // returns when the watch reports, however loaded the machine
	root := f.root("a.txt", "src/b.go")
	open := func(noise ...string) (opened indexOpened) {
		t.Helper()
		data, code := f.call(map[string]any{"method": "fs.index.open", "root": root, "noise": noise})
		if code != "" || json.Unmarshal(data, &opened) != nil {
			t.Fatalf("open: %s %s", code, data)
		}
		return opened
	}
	all, some := open(), open("src", "x")
	if all.Total != 3 || some.Total != 1 || all.Generation == some.Generation {
		t.Fatalf("all %+v some %+v", all, some)
	}
	if again := open("x", "src", "x"); again.Generation != some.Generation {
		t.Fatalf("the same names made another index: %+v", again)
	}

	writeSearchFile(t, filepath.Join(root, "src", "new.go"))
	writeSearchFile(t, filepath.Join(root, "new.txt"))
	for i := range 2 {
		f.notifier(i).out.addChanges(IndexChanges{Reconcile: []string{"new.txt", "src/new.go"}})
	}
	for _, tc := range []struct {
		opened indexOpened
		want   []string
	}{{all, []string{"new.txt", "src/new.go"}}, {some, []string{"new.txt"}}} {
		changed, code := f.changes(root, tc.opened.Generation, tc.opened.Cursor)
		if code != "" || changed.Reset || !slices.Equal(recordPaths(changed.Upserts), tc.want) {
			t.Fatalf("changes %q %+v, want %v", code, changed, tc.want)
		}
		if refreshed := f.refresh(root, tc.opened); refreshed.Reset || !slices.Equal(recordPaths(refreshed.Upserts), tc.want) {
			t.Fatalf("refresh %+v, want %v", refreshed, tc.want)
		}
	}
}
