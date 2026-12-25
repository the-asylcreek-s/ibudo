package remotefs

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"testing"
	"time"
)

// fakeTreeWatch stands in for the platform watch: it records what the service started and stopped, and
// hands the test each watcher's log to write into.
type fakeTreeWatch struct {
	mu    sync.Mutex
	roots []string
	logs  []*changeLog
	stops int
	err   error
}

func (f *fakeTreeWatch) start(_ context.Context, root string, _ []string, _ *watchBudget, log *changeLog) (func(), error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.err != nil {
		return nil, f.err
	}
	f.roots = append(f.roots, root)
	f.logs = append(f.logs, log)
	return func() {
		f.mu.Lock()
		defer f.mu.Unlock()
		f.stops++
	}, nil
}

func (f *fakeTreeWatch) started() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.logs)
}

func (f *fakeTreeWatch) stopped() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.stops
}

func (f *fakeTreeWatch) log(i int) *changeLog {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.logs[i]
}

type fsWatchFixture struct {
	t       *testing.T
	service *Service
	fake    *fakeTreeWatch
	mu      sync.Mutex
	clock   time.Time
}

func newFSWatchFixture(t *testing.T) *fsWatchFixture {
	t.Helper()
	f := &fsWatchFixture{t: t, fake: &fakeTreeWatch{}, clock: time.Unix(1_000_000, 0)}
	f.service = NewService(IndexOptions{GlobalExcludes: filepath.Join(t.TempDir(), "global-ignore")})
	f.service.startWatch = f.fake.start
	f.service.now = func() time.Time {
		f.mu.Lock()
		defer f.mu.Unlock()
		return f.clock
	}
	f.service.changesWait = 30 * time.Millisecond
	f.service.sweepEvery = 2 * time.Millisecond
	t.Cleanup(f.service.Close)
	return f
}

func (f *fsWatchFixture) advance(d time.Duration) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.clock = f.clock.Add(d)
}

func (f *fsWatchFixture) root() string {
	f.t.Helper()
	root, err := filepath.EvalSymlinks(f.t.TempDir())
	if err != nil {
		f.t.Fatal(err)
	}
	return root
}

func (f *fsWatchFixture) watch(ctx context.Context, root, view string, after uint64) (treeWatchReply, pathsWatchReply, string) {
	f.t.Helper()
	payload, _ := json.Marshal(map[string]any{"method": "fs.watch", "root": root, "after": after, "view": view})
	data, code := f.service.Execute(ctx, payload)
	if code != "" {
		return treeWatchReply{}, pathsWatchReply{}, code
	}
	var tree treeWatchReply
	var paths pathsWatchReply
	if view == watchViewTree {
		if err := json.Unmarshal(data, &tree); err != nil {
			f.t.Fatal(err)
		}
	} else if err := json.Unmarshal(data, &paths); err != nil {
		f.t.Fatal(err)
	}
	return tree, paths, ""
}

func (f *fsWatchFixture) tree(root string, after uint64) treeWatchReply {
	f.t.Helper()
	reply, _, code := f.watch(context.Background(), root, watchViewTree, after)
	if code != "" {
		f.t.Fatalf("watch: %s", code)
	}
	return reply
}

func (f *fsWatchFixture) paths(root string, after uint64) pathsWatchReply {
	f.t.Helper()
	_, reply, code := f.watch(context.Background(), root, watchViewPaths, after)
	if code != "" {
		f.t.Fatalf("watch: %s", code)
	}
	return reply
}

func TestWatchBaselineStartsTheWatcherAndAnswersItsCursor(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	reply := f.tree(root, 0)
	if !reply.Watching || reply.Changed || reply.After == 0 || reply.Directories == nil || len(reply.Directories) != 0 {
		t.Fatalf("baseline %+v", reply)
	}
	if f.fake.started() != 1 || f.fake.roots[0] != root {
		t.Fatalf("started %d for %q", f.fake.started(), f.fake.roots)
	}
	if again := f.tree(root, 0); f.fake.started() != 1 || again.After != reply.After {
		t.Fatalf("a second baseline shares the watcher: %+v started %d", again, f.fake.started())
	}
}

func TestWatchAnswersTheTreeDirectoriesThatChanged(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	baseline := f.tree(root, 0)
	f.fake.log(0).add(watchChange{"src/a.go", changeFile})
	f.fake.log(0).add(watchChange{"src/new", changeDirEntry})
	reply := f.tree(root, baseline.After)
	if !reply.Changed || reply.Rescan || !slices.Equal(reply.Directories, []string{"src", "src/new"}) ||
		!slices.Equal(reply.InvalidatedDirectories, []string{"src/new"}) || reply.After <= baseline.After {
		t.Fatalf("reply %+v", reply)
	}
	if quiet := f.tree(root, reply.After); quiet.Changed || quiet.After != reply.After || len(quiet.Directories) != 0 {
		t.Fatalf("nothing changed since: %+v", quiet)
	}
}

func TestWatchAnswersTheDistinctPathsThatChanged(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	baseline := f.paths(root, 0)
	for _, path := range []string{".git/HEAD", ".git/refs/heads/main", ".git/HEAD", "a.go"} {
		f.fake.log(0).add(watchChange{path, changeFile})
	}
	reply := f.paths(root, baseline.After)
	if !reply.Changed || !slices.Equal(reply.Paths, []string{".git/HEAD", ".git/refs/heads/main", "a.go"}) {
		t.Fatalf("reply %+v", reply)
	}
}

func TestWatchWaitsForAChangeThatArrivesDuringThePoll(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.changesWait = 5 * time.Second
	root := f.root()
	baseline := f.paths(root, 0)
	go func() {
		time.Sleep(20 * time.Millisecond)
		f.fake.log(0).add(watchChange{"late.txt", changeFile})
	}()
	start := time.Now()
	reply := f.paths(root, baseline.After)
	if !slices.Equal(reply.Paths, []string{"late.txt"}) || time.Since(start) > 3*time.Second {
		t.Fatalf("reply %+v after %v", reply, time.Since(start))
	}
}

func TestWatchRescanForACursorThatIsNotTheLiveWatchers(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	baseline := f.tree(root, 0)
	for name, after := range map[string]uint64{
		"another epoch": watchCursor(99, 3),
		"no such watch": baseline.After + 1<<watchCursorPositionBits,
		"ahead of head": watchCursor(1, 500),
	} {
		reply := f.tree(root, after)
		if !reply.Changed || !reply.Rescan || reply.After != 0 || reply.Directories != nil || !reply.Watching {
			t.Errorf("%s: %+v", name, reply)
		}
	}
	other := f.root()
	if reply := f.tree(other, baseline.After); !reply.Rescan || reply.After != 0 {
		t.Errorf("a root with no watcher: %+v", reply)
	}
	if f.fake.started() != 1 {
		t.Fatalf("a poll never starts a watcher: %d", f.fake.started())
	}
}

func TestWatchSaysNotWatchingWhenTheWatchCannotStart(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.fake.err = errWatchLimit
	root := f.root()
	reply := f.tree(root, 0)
	if reply.Watching || reply.Changed || reply.After != 0 {
		t.Fatalf("reply %+v", reply)
	}
	f.fake.mu.Lock()
	f.fake.err = nil
	f.fake.mu.Unlock()
	if retried := f.tree(root, 0); !retried.Watching || f.fake.started() != 1 {
		t.Fatalf("an unwatched root is not remembered: %+v", retried)
	}
}

func TestWatchSaysNotWatchingWhereThePlatformHasNoWatch(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.startWatch = nil
	if reply := f.paths(f.root(), 0); reply.Watching {
		t.Fatalf("reply %+v", reply)
	}
}

func TestWatchFailureEvictsTheWatcherAndTheNextBaselineStartsAFreshOne(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.changesWait = 5 * time.Second
	root := f.root()
	baseline := f.tree(root, 0)
	go func() {
		time.Sleep(20 * time.Millisecond)
		f.fake.log(0).fail(errWatchOverflow)
	}()
	reply := f.tree(root, baseline.After)
	if !reply.Changed || !reply.Rescan || reply.After != 0 {
		t.Fatalf("a poll that was waiting must be told to rescan: %+v", reply)
	}
	eventually(t, "the failed watcher to be stopped", func() bool { return f.fake.stopped() == 1 })
	fresh := f.tree(root, 0)
	if !fresh.Watching || f.fake.started() != 2 || splitEpoch(fresh.After) == splitEpoch(baseline.After) {
		t.Fatalf("fresh %+v started %d", fresh, f.fake.started())
	}
	if late := f.tree(root, baseline.After); !late.Rescan {
		t.Fatalf("the old cursor is no longer any watcher's: %+v", late)
	}
}

func splitEpoch(cursor uint64) uint64 {
	epoch, _ := splitWatchCursor(cursor)
	return epoch
}

func TestWatchHoldsAtMostEightRootsLeastRecentlyUsedOut(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	var roots []string
	for i := 0; i < serviceMaxWatches; i++ {
		roots = append(roots, f.root())
		f.advance(time.Second)
		f.tree(roots[i], 0)
	}
	f.advance(time.Second)
	f.tree(roots[0], 0) // the oldest is used again
	f.advance(time.Second)
	f.tree(f.root(), 0)
	if f.fake.stopped() != 1 {
		t.Fatalf("stopped %d", f.fake.stopped())
	}
	f.fake.mu.Lock()
	evicted := f.fake.roots[1]
	f.fake.mu.Unlock()
	if reply := f.tree(roots[1], 1<<watchCursorPositionBits+1); !reply.Rescan {
		t.Fatalf("%s should have been evicted: %+v", evicted, reply)
	}
}

func TestWatchIdleWatcherIsStoppedAfterTheTTL(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	f.tree(root, 0)
	f.advance(watchIdleTTL - time.Second)
	time.Sleep(20 * time.Millisecond)
	if f.fake.stopped() != 0 {
		t.Fatal("a watcher within its TTL stays")
	}
	f.advance(2 * time.Second)
	eventually(t, "the idle watcher to be stopped by its own sweep", func() bool { return f.fake.stopped() == 1 })
}

func TestWatchPollInFlightKeepsTheWatcherPastTheTTL(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.changesWait = time.Minute // the poll ends on the change below, not on its own timer
	root, idleRoot := f.root(), f.root()
	baseline := f.tree(root, 0)
	f.tree(idleRoot, 0)
	done := make(chan treeWatchReply, 1)
	go func() { done <- f.tree(root, baseline.After) }()
	eventually(t, "the poll to be waiting", func() bool {
		f.service.mu.Lock()
		defer f.service.mu.Unlock()
		return f.service.watches[rootKey{root, NoiseKey(nil)}].polling == 1
	})
	f.advance(2 * watchIdleTTL)
	// Each watcher sweeps on its own ticker: the idle one's stop shows the clock moved, and the
	// explicit pass checks every watcher against it, whenever the polled one's ticker runs.
	eventually(t, "the idle watcher to be swept", func() bool { return f.fake.stopped() > 0 })
	f.service.mu.Lock()
	f.service.expireWatchesLocked()
	f.service.mu.Unlock()
	if f.fake.stopped() != 1 {
		t.Fatal("a watcher with a poll waiting is in use")
	}
	f.fake.log(0).add(watchChange{"a.go", changeFile})
	if reply := <-done; reply.Rescan {
		t.Fatalf("the poll ends normally: %+v", reply)
	}
}

func TestWatchCloseStopsEveryWatcher(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.tree(f.root(), 0)
	f.paths(f.root(), 0)
	f.service.Close()
	if f.fake.stopped() != 2 {
		t.Fatalf("stopped %d", f.fake.stopped())
	}
}

func TestWatchPollCanBeCancelled(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.changesWait = 5 * time.Second
	root := f.root()
	baseline := f.tree(root, 0)
	ctx, cancel := context.WithCancel(context.Background())
	result := make(chan string)
	go func() {
		_, _, code := f.watch(ctx, root, watchViewTree, baseline.After)
		result <- code
	}()
	time.Sleep(20 * time.Millisecond)
	cancel()
	select {
	case code := <-result:
		if code != "cancelled" {
			t.Fatalf("code %q", code)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("cancel must end the wait")
	}
}

func TestWatchTwoReadersShareOneWatcher(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	first := f.paths(root, 0)
	second := f.paths(root, 0)
	f.fake.log(0).add(watchChange{"a", changeFile})
	if a, b := f.paths(root, first.After), f.paths(root, second.After); !slices.Equal(a.Paths, []string{"a"}) || !slices.Equal(b.Paths, []string{"a"}) {
		t.Fatalf("each reader has its own position: %+v %+v", a, b)
	}
	if f.fake.started() != 1 {
		t.Fatalf("started %d", f.fake.started())
	}
}

func TestWatchRefusesBadRequests(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	file := filepath.Join(root, "f")
	if err := os.WriteFile(file, nil, 0o600); err != nil {
		t.Fatal(err)
	}
	cases := map[string]struct {
		payload string
		code    string
	}{
		"no cursor":      {fmt.Sprintf(`{"method":"fs.watch","root":%q,"view":"tree"}`, root), "invalid_path"},
		"no view":        {fmt.Sprintf(`{"method":"fs.watch","root":%q,"after":0}`, root), "invalid_path"},
		"an unknown one": {fmt.Sprintf(`{"method":"fs.watch","root":%q,"after":0,"view":"all"}`, root), "invalid_path"},
		"extra fields":   {fmt.Sprintf(`{"method":"fs.watch","root":%q,"after":0,"view":"tree","x":1}`, root), "invalid_path"},
		"a relative one": {`{"method":"fs.watch","root":"a/b","after":0,"view":"tree"}`, "invalid_path"},
		"the whole disk": {`{"method":"fs.watch","root":"/","after":0,"view":"tree"}`, "too_broad"},
		"a missing root": {fmt.Sprintf(`{"method":"fs.watch","root":%q,"after":0,"view":"tree"}`, filepath.Join(root, "nope")), "not_found"},
		"a file":         {fmt.Sprintf(`{"method":"fs.watch","root":%q,"after":0,"view":"tree"}`, file), "not_directory"},
	}
	for name, tc := range cases {
		if _, code := f.service.Execute(context.Background(), []byte(tc.payload)); code != tc.code {
			t.Errorf("%s: %q, want %q", name, code, tc.code)
		}
	}
	if f.fake.started() != 0 {
		t.Fatalf("a refused request starts nothing: %d", f.fake.started())
	}
}

func TestWatchRescanWhenTooManyDirectoriesChanged(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	baseline := f.tree(root, 0)
	for i := 0; i <= maxTreeDirectories; i++ {
		f.fake.log(0).add(watchChange{fmt.Sprintf("d%d/f", i), changeFile})
	}
	if reply := f.tree(root, baseline.After); !reply.Changed || !reply.Rescan || reply.Directories != nil {
		t.Fatalf("reply %+v", reply)
	}
}

func TestWatchContextEndedBeforeTheStartIsReported(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.fake.err = errors.New("walk interrupted")
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, _, code := f.watch(ctx, f.root(), watchViewTree, 0); code != "cancelled" {
		t.Fatalf("code %q", code)
	}
}

func TestWatchPollsInFlightAreNotEvictedByAnotherBaseline(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.changesWait = 2 * time.Second
	type result struct {
		root  string
		reply treeWatchReply
	}
	done := make(chan result, serviceMaxWatches)
	for i := 0; i < serviceMaxWatches; i++ {
		root := f.root()
		baseline := f.tree(root, 0)
		go func() { done <- result{root, f.tree(root, baseline.After)} }()
	}
	eventually(t, "every watcher to have a poll in flight", func() bool {
		f.service.mu.Lock()
		defer f.service.mu.Unlock()
		polling := 0
		for _, entry := range f.service.watches {
			polling += entry.polling
		}
		return polling == serviceMaxWatches
	})
	if reply := f.tree(f.root(), 0); reply.Watching || reply.After != 0 || f.fake.started() != serviceMaxWatches {
		t.Fatalf("with every watcher polled the baseline starts nothing: %+v started %d", reply, f.fake.started())
	}
	select {
	case r := <-done:
		t.Fatalf("a poll was woken early: %+v", r)
	case <-time.After(50 * time.Millisecond):
	}
	if f.fake.stopped() != 0 {
		t.Fatalf("stopped %d", f.fake.stopped())
	}
	for i := 0; i < serviceMaxWatches; i++ {
		f.service.mu.Lock()
		for _, entry := range f.service.watches {
			entry.log.fail(errWatchOverflow) // ends the polls so the test does not wait out the long poll
		}
		f.service.mu.Unlock()
	}
}

func TestWatchCursorFromAnotherServiceIsAnsweredRescan(t *testing.T) {
	t.Parallel()
	first, second := newFSWatchFixture(t), newFSWatchFixture(t)
	root := first.root()
	baseline := first.tree(root, 0)
	other := second.tree(root, 0)
	if splitEpoch(baseline.After) == splitEpoch(other.After) {
		t.Fatalf("two helper processes share an epoch: %x", splitEpoch(baseline.After))
	}
	reply := second.tree(root, baseline.After)
	if !reply.Rescan || reply.After != 0 {
		t.Fatalf("a cursor from the old helper process must rescan: %+v", reply)
	}
}

func TestWatchEpochStaysNonZeroAndWithinTheCursor(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	f.service.watchEpoch = watchMaxEpoch
	for i := 0; i < 3; i++ {
		f.tree(f.root(), 0)
		for _, entry := range f.service.watches {
			if entry.epoch == 0 || entry.epoch > watchMaxEpoch {
				t.Fatalf("epoch %d", entry.epoch)
			}
		}
	}
}

func TestWatchSaysNotWatchingForTheHomeFolder(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	home := f.root()
	f.service.home = home
	for _, view := range []string{watchViewTree, watchViewPaths} {
		_, _, code := f.watch(context.Background(), home, view, 0)
		if code != "" {
			t.Fatalf("%s: %s", view, code)
		}
	}
	if reply := f.tree(home, 0); reply.Watching || reply.After != 0 || f.fake.started() != 0 {
		t.Fatalf("home is never watched: %+v started %d", reply, f.fake.started())
	}
	if reply := f.tree(f.root(), 0); !reply.Watching {
		t.Fatalf("another root is: %+v", reply)
	}
}

func TestWatchOfAChangedNoiseListAnswersRescan(t *testing.T) {
	t.Parallel()
	f := newFSWatchFixture(t)
	root := f.root()
	watch := func(after uint64, noise ...string) (reply treeWatchReply) {
		t.Helper()
		payload, _ := json.Marshal(map[string]any{"method": "fs.watch", "root": root, "after": after, "view": watchViewTree, "noise": noise})
		data, code := f.service.Execute(context.Background(), payload)
		if code != "" || json.Unmarshal(data, &reply) != nil {
			t.Fatalf("watch: %s %s", code, data)
		}
		return reply
	}
	baseline := watch(0, "a", "b")
	if same := watch(baseline.After, "b", "a", "b"); same.Rescan || same.After != baseline.After {
		t.Fatalf("the same names: %+v", same)
	}
	// Another view still waiting on the old watcher must not keep it: together with the new list's it
	// could exceed the watch budget.
	f.service.changesWait = 30 * time.Second
	waiting := make(chan treeWatchReply, 1)
	go func() { waiting <- watch(baseline.After, "a", "b") }()
	eventually(t, "the poll to wait", func() bool {
		f.service.mu.Lock()
		defer f.service.mu.Unlock()
		return f.service.watches[rootKey{root, NoiseKey([]string{"a", "b"})}].polling == 1
	})
	if changed := watch(baseline.After, "a"); !changed.Rescan || changed.After != 0 {
		t.Fatalf("another list: %+v", changed)
	}
	if other := <-waiting; !other.Rescan || f.fake.stopped() != 1 {
		t.Fatalf("the old watcher goes on: %+v, %d stopped", other, f.fake.stopped())
	}
}
