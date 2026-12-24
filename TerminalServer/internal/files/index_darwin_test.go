package files

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"

	"ibudo-remote/filesystem"
	"ibudo-remote/fsevents"
)

// newTestRegistry is a registry on its own pool, with short timers and no way to reach the
// owner's home folder or git excludes.
func newTestRegistry(t *testing.T) *IndexRegistry {
	t.Helper()
	pool := newWatchPool(time.Minute)
	r := NewIndexRegistry(pool)
	r.backoffMin, r.backoffMax, r.checkEvery = 20*time.Millisecond, 100*time.Millisecond, 50*time.Millisecond
	r.options = filesystem.IndexOptions{GlobalExcludes: filepath.Join(t.TempDir(), "global-ignore")}
	r.home = watchRoot(t)
	t.Cleanup(func() {
		r.Close()
		pool.close()
	})
	return r
}

func write(t *testing.T, root, rel, content string) {
	t.Helper()
	path := filepath.Join(root, rel)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

// replica is a client of the index: one snapshot, then deltas, and a snapshot again on a reset.
type replica struct {
	t          *testing.T
	registry   *IndexRegistry
	root       string
	noise      []string
	generation string
	cursor     uint64
	records    map[string]filesystem.IndexRecord
	opens      int
}

func newReplica(t *testing.T, r *IndexRegistry, root string) *replica {
	rep := &replica{t: t, registry: r, root: root}
	rep.open()
	return rep
}

func (r *replica) open() {
	r.t.Helper()
	opening, code := r.registry.Open(context.Background(), r.root, r.noise, nil)
	if code != "" {
		r.t.Fatalf("open %s: %s", r.root, code)
	}
	r.opens++
	r.generation, r.cursor = opening.Snapshot.Generation, opening.Snapshot.Cursor
	r.records = map[string]filesystem.IndexRecord{}
	for _, record := range opening.Snapshot.Records {
		r.records[record.Path] = record
	}
}

// poll asks for changes for up to d and reports whether any came.
func (r *replica) poll(d time.Duration) bool {
	r.t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), d)
	defer cancel()
	delta, code := r.registry.Changes(ctx, r.root, r.generation, r.cursor)
	if code != "" && code != "cancelled" {
		r.t.Fatalf("changes: %s", code)
	}
	if delta.Reset && code == "" {
		r.open()
		return true
	}
	for _, path := range delta.Removes {
		delete(r.records, path)
	}
	for _, record := range delta.Upserts {
		r.records[record.Path] = record
	}
	if code == "" {
		r.cursor = delta.Cursor
	}
	return len(delta.Removes)+len(delta.Upserts) > 0
}

// converge polls until the replica matches a fresh scan of the root.
func (r *replica) converge() {
	r.t.Helper()
	var problem string
	for deadline := time.Now().Add(15 * time.Second); time.Now().Before(deadline); {
		if problem = r.difference(); problem == "" {
			return
		}
		r.poll(150 * time.Millisecond)
	}
	r.t.Fatalf("replica did not converge: %s", problem)
}

func (r *replica) difference() string {
	options := r.registry.options
	options.Noise = r.noise
	index, code := filesystem.NewIndex(r.root, options)
	if code != "" {
		r.t.Fatal(code)
	}
	if err := index.Build(context.Background()); err != nil {
		r.t.Fatal(err)
	}
	want := map[string]filesystem.IndexRecord{}
	for _, record := range index.Snapshot().Records {
		want[record.Path] = record
	}
	var problems []string
	for path, expected := range want {
		got, ok := r.records[path]
		switch {
		case !ok:
			problems = append(problems, "missing "+path)
		case got.Kind != expected.Kind || expected.Kind == "file" && got != expected:
			problems = append(problems, fmt.Sprintf("%s is %+v, want %+v", path, got, expected))
		}
	}
	for path := range r.records {
		if _, ok := want[path]; !ok {
			problems = append(problems, "extra "+path)
		}
	}
	slices.Sort(problems)
	if len(problems) > 8 {
		problems = append(problems[:8], fmt.Sprintf("… %d in all", len(problems)))
	}
	return strings.Join(problems, "; ")
}

func (r *replica) has(path string) bool { _, ok := r.records[path]; return ok }

func TestIndexRegistryServesASnapshotThenDeltas(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	write(t, root, "a.txt", "1")
	write(t, root, "dir/b.txt", "2")
	rep := newReplica(t, r, root)
	if !rep.has("a.txt") || !rep.has("dir/b.txt") || rep.has("missing") {
		t.Fatalf("snapshot %v", rep.records)
	}

	write(t, root, "dir/new.txt", "n")
	for i := 0; i < 50 && !rep.has("dir/new.txt"); i++ {
		rep.poll(200 * time.Millisecond)
	}
	if !rep.has("dir/new.txt") || rep.opens != 1 {
		t.Fatalf("a created file should arrive as a delta (opens %d): %v", rep.opens, rep.records)
	}
	if err := os.Remove(filepath.Join(root, "a.txt")); err != nil {
		t.Fatal(err)
	}
	write(t, root, "dir/b.txt", "longer")
	rep.converge()
	if rep.has("a.txt") || rep.records["dir/b.txt"].Size != 6 || rep.opens != 1 {
		t.Fatalf("records %v, opens %d", rep.records, rep.opens)
	}
}

func TestIndexRegistryFolderRename(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	for i := 0; i < 300; i++ {
		write(t, root, fmt.Sprintf("old/d%d/f%d.txt", i%5, i), "x")
	}
	rep := newReplica(t, r, root)
	if err := os.Rename(filepath.Join(root, "old"), filepath.Join(root, "renamed")); err != nil {
		t.Fatal(err)
	}
	rep.converge()
	if rep.has("old") || !rep.has("renamed/d1/f1.txt") {
		t.Fatal("rename not applied")
	}
	if rep.opens != 1 {
		t.Fatalf("a rename of 300 files should be a delta, reopened %d times", rep.opens-1)
	}
}

func TestIndexRegistryGitignoreEdit(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	if err := os.Mkdir(filepath.Join(root, ".git"), 0o700); err != nil {
		t.Fatal(err)
	}
	write(t, root, "keep.txt", "x")
	write(t, root, "drop.log", "x")
	write(t, root, "pkg/inner.log", "x")
	rep := newReplica(t, r, root)
	if !rep.has("drop.log") {
		t.Fatal("nothing ignores drop.log yet")
	}
	write(t, root, ".gitignore", "*.log\n")
	rep.converge()
	if rep.has("drop.log") || rep.has("pkg/inner.log") || !rep.has("keep.txt") {
		t.Fatalf("records %v", rep.records)
	}
	write(t, root, ".gitignore", "")
	rep.converge()
	if !rep.has("drop.log") || rep.opens != 1 {
		t.Fatalf("emptying .gitignore: records %v, opens %d", rep.records, rep.opens)
	}
}

func TestIndexRegistryLinkedWorktree(t *testing.T) {
	t.Parallel()
	git, err := exec.LookPath("xcrun")
	if err != nil {
		t.Skip("no xcrun")
	}
	out, err := exec.Command(git, "--find", "git").Output()
	if err != nil {
		t.Skip("no git")
	}
	gitPath := strings.TrimSpace(string(out))
	base := watchRoot(t)
	run := func(dir string, args ...string) {
		t.Helper()
		command := exec.Command(gitPath, args...)
		command.Dir = dir
		command.Env = []string{"PATH=/usr/bin:/bin", "HOME=" + t.TempDir(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null",
			"GIT_AUTHOR_NAME=t", "GIT_AUTHOR_EMAIL=t@example.com", "GIT_COMMITTER_NAME=t", "GIT_COMMITTER_EMAIL=t@example.com"}
		if output, err := command.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, output)
		}
	}
	main := filepath.Join(base, "main")
	if err := os.Mkdir(main, 0o700); err != nil {
		t.Fatal(err)
	}
	run(main, "init", "-q", "-b", "main")
	write(t, main, "tracked.txt", "x")
	write(t, main, ".gitignore", "*.out\n")
	run(main, "add", ".")
	run(main, "commit", "-q", "-m", "init")
	worktree := filepath.Join(base, "wt")
	run(main, "worktree", "add", "-q", worktree)

	r := newTestRegistry(t)
	rep := newReplica(t, r, worktree)
	write(t, worktree, "new.txt", "x")
	write(t, worktree, "build.out", "x")
	write(t, worktree, "sub/inner.txt", "x")
	rep.converge()
	if !rep.has("new.txt") || rep.has("build.out") || !rep.has("sub/inner.txt") {
		t.Fatalf("records %v", rep.records)
	}
	// A checkout in the worktree rewrites files and its .git file's neighbours.
	run(worktree, "checkout", "-q", "-b", "other")
	write(t, worktree, "after-checkout.txt", "x")
	rep.converge()
}

func TestIndexRegistryCheckoutStorm(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	write(t, root, "keep.txt", "x")
	rep := newReplica(t, r, root)
	for i := 0; i < 6000; i++ {
		write(t, root, fmt.Sprintf("storm/d%d/f%d.txt", i%40, i), "x")
	}
	rep.converge()
	if !rep.has("storm/d39/f5999.txt") {
		t.Fatal("storm files missing")
	}
	// Whatever the storm cost, the index is on deltas again afterwards.
	write(t, root, "after.txt", "x")
	opens := rep.opens
	rep.converge()
	if !rep.has("after.txt") || rep.opens != opens {
		t.Fatalf("after.txt arrived with %d extra opens", rep.opens-opens)
	}
}

// A poisoned log (overflow, dropped events) rebuilds on a new stream, serves the last snapshot
// meanwhile, and keeps clients' cursors valid.
func TestIndexRegistryRebuildsAfterOverflow(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	r.backoffMin, r.backoffMax = 300*time.Millisecond, 300*time.Millisecond
	root := watchRoot(t)
	write(t, root, "a.txt", "x")
	rep := newReplica(t, r, root)
	startedBefore := r.pool.started.Load()

	r.pool.mu.Lock()
	watcher := r.pool.entries[root]
	r.pool.mu.Unlock()
	if watcher == nil {
		t.Fatal("the index should hold a pooled stream")
	}
	watcher.Apply(nil, true) // the C callback's overflow report

	// During the backoff the last good snapshot still serves.
	opening, code := r.Open(context.Background(), root, nil, nil)
	if code != "" || opening.Snapshot.Generation != rep.generation || len(opening.Snapshot.Records) != 1 {
		t.Fatalf("during the backoff: %+v %q", opening, code)
	}
	write(t, root, "unreported.txt", "x") // may land while no stream watches
	waitForPool(t, "a new stream for the rebuild", func() bool { return r.pool.started.Load() > startedBefore })
	rep.converge()
	if !rep.has("unreported.txt") || rep.opens != 1 {
		t.Fatalf("records %v, opens %d", rep.records, rep.opens)
	}
}

func TestIndexRegistryGlobalExcludesChange(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	if err := os.Mkdir(filepath.Join(root, ".git"), 0o700); err != nil {
		t.Fatal(err)
	}
	write(t, root, "a.tmp", "x")
	write(t, root, "a.txt", "x")
	rep := newReplica(t, r, root)
	if !rep.has("a.tmp") {
		t.Fatal("nothing ignores a.tmp yet")
	}
	if err := os.WriteFile(r.options.GlobalExcludes, []byte("*.tmp\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	rep.converge()
	if rep.has("a.tmp") || rep.opens != 1 {
		t.Fatalf("records %v, opens %d", rep.records, rep.opens)
	}
}

func TestIndexRegistryIgnoresExcludedDirectories(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	state := filepath.Join(root, "state")
	if err := os.Mkdir(state, 0o700); err != nil {
		t.Fatal(err)
	}
	write(t, root, "a.txt", "x")
	opening, code := r.Open(context.Background(), root, nil, []string{state})
	if code != "" {
		t.Fatal(code)
	}
	rep := &replica{t: t, registry: r, root: root, generation: opening.Snapshot.Generation, cursor: opening.Snapshot.Cursor, records: map[string]filesystem.IndexRecord{}}
	for _, record := range opening.Snapshot.Records {
		rep.records[record.Path] = record
	}
	// Settle what the fixture itself did, then write into the excluded directory.
	for rep.poll(400 * time.Millisecond) {
	}
	write(t, state, "trace.ndjson", "x")
	if rep.poll(600 * time.Millisecond) {
		t.Fatalf("a write under an excluded directory woke the index: %v", rep.records)
	}
	write(t, root, "b.txt", "x")
	for i := 0; i < 50 && !rep.has("b.txt"); i++ {
		rep.poll(200 * time.Millisecond)
	}
	if !rep.has("b.txt") || rep.has("state/trace.ndjson") {
		t.Fatalf("records %v", rep.records)
	}
}

func TestIndexRegistryRestartAndUnknownCursorsReset(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	write(t, root, "a.txt", "x")
	rep := newReplica(t, r, root)

	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	for name, got := range map[string]func() (filesystem.IndexDelta, string){
		"a wrong generation": func() (filesystem.IndexDelta, string) { return r.Changes(ctx, root, "nope", rep.cursor) },
		"a cursor ahead":     func() (filesystem.IndexDelta, string) { return r.Changes(ctx, root, rep.generation, rep.cursor+99) },
		"a root never opened": func() (filesystem.IndexDelta, string) {
			return r.Changes(ctx, watchRoot(t), rep.generation, rep.cursor)
		},
		"after a restart": func() (filesystem.IndexDelta, string) {
			return newTestRegistry(t).Changes(ctx, root, rep.generation, rep.cursor)
		},
	} {
		if delta, code := got(); code != "" || !delta.Reset {
			t.Fatalf("%s: %+v %q", name, delta, code)
		}
	}
	// A restarted server builds a new generation.
	restarted := newTestRegistry(t)
	opening, code := restarted.Open(context.Background(), root, nil, nil)
	if code != "" || opening.Snapshot.Generation == rep.generation {
		t.Fatalf("restarted generation %q vs %q (%s)", opening.Snapshot.Generation, rep.generation, code)
	}
}

func TestIndexRegistryRefusesBroadRoots(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	if _, code := r.Open(context.Background(), "/", nil, nil); code != "too_broad" {
		t.Fatalf("/ gave %q", code)
	}
	if _, code := r.Open(context.Background(), filepath.Join(t.TempDir(), "missing"), nil, nil); code == "" {
		t.Fatal("a missing root should fail")
	}
	// The home folder is scanned once: no index kept, no stream, and the client is told.
	write(t, r.home, "doc.txt", "x")
	opening, code := r.Open(context.Background(), r.home, nil, nil)
	if code != "" || opening.Watching || len(opening.Snapshot.Records) != 1 {
		t.Fatalf("home: %+v %q", opening, code)
	}
	r.mu.Lock()
	kept := len(r.entries)
	r.mu.Unlock()
	if kept != 0 || r.pool.started.Load() != 0 {
		t.Fatalf("home kept %d indexes and started %d streams", kept, r.pool.started.Load())
	}
}

func TestIndexRegistryEvictsLeastRecentlyUsedRoot(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	r.maxRoots = 2
	roots := []string{watchRoot(t), watchRoot(t), watchRoot(t)}
	reps := make([]*replica, 3)
	for i, root := range roots {
		write(t, root, "f.txt", "x")
		reps[i] = newReplica(t, r, root)
		if i == 1 {
			reps[0].poll(10 * time.Millisecond) // use the first again, so the second is the oldest
		}
	}
	r.mu.Lock()
	_, firstKept := r.entries[indexKey{roots[0], filesystem.NoiseKey(nil)}]
	_, secondKept := r.entries[indexKey{roots[1], filesystem.NoiseKey(nil)}]
	count := len(r.entries)
	r.mu.Unlock()
	if count != 2 || !firstKept || secondKept {
		t.Fatalf("kept %d roots, first %v second %v", count, firstKept, secondKept)
	}
	if delta, code := r.Changes(context.Background(), roots[1], reps[1].generation, reps[1].cursor); code != "" || !delta.Reset {
		t.Fatalf("an evicted root should reset: %+v %q", delta, code)
	}
	waitForPool(t, "the evicted index to give its stream back", func() bool { return r.pool.stopped.Load() >= 1 || streamRefs(r.pool, roots[1]) == 0 })
}

func streamRefs(p *watchPool, path string) int {
	p.mu.Lock()
	defer p.mu.Unlock()
	if w := p.entries[path]; w != nil {
		return w.refs
	}
	return 0
}

// The index holds a stream while it lives, and gives it back after the idle TTL.
func TestIndexRegistryHoldsAndReleasesItsPoolStream(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	r.idleTTL = 60 * time.Millisecond
	r.pool.idleTTL = 40 * time.Millisecond
	root := watchRoot(t)
	rep := newReplica(t, r, root)
	if refs := streamRefs(r.pool, root); refs != 1 {
		t.Fatalf("an index should hold one reference, has %d", refs)
	}
	// A client's polling keeps it alive past the TTL.
	for range 4 {
		rep.poll(30 * time.Millisecond)
	}
	if refs := streamRefs(r.pool, root); refs != 1 {
		t.Fatalf("the index lost its stream while in use: %d", refs)
	}
	waitForPool(t, "the idle index to expire", func() bool {
		r.mu.Lock()
		defer r.mu.Unlock()
		return len(r.entries) == 0
	})
	waitForPool(t, "its stream to stop", func() bool { return r.pool.stopped.Load() == 1 })
	r.pool.mu.Lock()
	live := r.pool.live
	r.pool.mu.Unlock()
	if live != 0 {
		t.Fatalf("%d streams still live", live)
	}
}

// Held streams never block the pool from stopping idle ones, such as a git or tree watch's.
func TestIndexRegistryStreamsDoNotStarveIdleWatches(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	r.pool.maxStreams = 2
	indexed, watched, another := watchRoot(t), watchRoot(t), watchRoot(t)
	newReplica(t, r, indexed)
	baselineCursor(t, r.pool, watched) // a tree watch's pooled stream, idle between polls
	if got := r.pool.started.Load(); got != 2 {
		t.Fatalf("started %d streams", got)
	}
	newReplica(t, r, another) // needs a third stream: the idle watch makes room
	r.pool.mu.Lock()
	_, watchedKept := r.pool.entries[watched]
	_, indexedKept := r.pool.entries[indexed]
	_, anotherKept := r.pool.entries[another]
	r.pool.mu.Unlock()
	if watchedKept || !indexedKept || !anotherKept {
		t.Fatalf("pool kept: idle watch %v, index %v, second index %v", watchedKept, indexedKept, anotherKept)
	}
	if refs := streamRefs(r.pool, indexed); refs != 1 {
		t.Fatalf("the first index lost its reference: %d", refs)
	}
}

func TestIndexRegistryOpensOneBuildForConcurrentRequests(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	for i := 0; i < 200; i++ {
		write(t, root, fmt.Sprintf("d%d/f.txt", i), "x")
	}
	var wg sync.WaitGroup
	generations := make([]string, 6)
	for i := range generations {
		wg.Add(1)
		go func() {
			defer wg.Done()
			opening, code := r.Open(context.Background(), root, nil, nil)
			if code != "" {
				t.Error(code)
				return
			}
			generations[i] = opening.Snapshot.Generation
		}()
	}
	wg.Wait()
	for _, generation := range generations {
		if generation == "" || generation != generations[0] {
			t.Fatalf("generations %v", generations)
		}
	}
	if started := r.pool.started.Load(); started != 1 {
		t.Fatalf("%d streams for one root", started)
	}
}

func TestIndexRegistryKeepsOneIndexPerNoiseList(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	write(t, root, "src/a.go", "x")
	all := newReplica(t, r, root)
	some := &replica{t: t, registry: r, root: root, noise: []string{"src", "x"}}
	some.open()
	if len(all.records) != 2 || len(some.records) != 0 || all.generation == some.generation {
		t.Fatalf("all %v, some %v", all.records, some.records)
	}
	again, code := r.Open(context.Background(), root, []string{"x", "src", "x"}, nil)
	if code != "" || again.Snapshot.Generation != some.generation {
		t.Fatalf("the same names made another index: %q", code)
	}

	write(t, root, "src/new.go", "x")
	write(t, root, "new.txt", "x")
	all.converge()
	some.converge()
	if all.opens != 1 || some.opens != 1 {
		t.Fatalf("changes reset: %d and %d opens", all.opens, some.opens)
	}
}

func TestIndexRegistryClosePendingPollsReset(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	rep := newReplica(t, r, root)
	done := make(chan filesystem.IndexDelta, 1)
	go func() {
		delta, _ := r.Changes(context.Background(), root, rep.generation, rep.cursor)
		done <- delta
	}()
	waitForPool(t, "the poll to hold the index", func() bool {
		r.mu.Lock()
		defer r.mu.Unlock()
		entry := r.entries[indexKey{root, filesystem.NoiseKey(nil)}]
		return entry != nil && entry.refs == 1
	})
	r.Close()
	select {
	case delta := <-done:
		if !delta.Reset {
			t.Fatalf("a poll on a closed registry should reset: %+v", delta)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("a pending poll outlived Close")
	}
}

// Eviction or Close may cancel an entry before its goroutine has scanned anything; a request
// waiting for that scan must be answered, not left hanging.
func TestIndexRegistryOpenReturnsWhenStoppedBeforeTheFirstScan(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	root := watchRoot(t)
	index, code := filesystem.NewIndex(root, r.options)
	if code != "" {
		t.Fatal(code)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	key := indexKey{root, filesystem.NoiseKey(nil)}
	entry := &indexEntry{key: key, diskRoot: root, index: index, ready: make(chan struct{}), cancel: cancel, done: make(chan struct{})}
	r.mu.Lock()
	r.entries[key] = entry
	r.mu.Unlock()
	go r.run(ctx, entry)
	answered := make(chan string, 1)
	go func() {
		_, code := r.Open(context.Background(), root, nil, nil)
		answered <- code
	}()
	select {
	case code := <-answered:
		if code != "unavailable" {
			t.Fatalf("code %q", code)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Open never returned")
	}
}

// A root that is gone fails every rebuild; the retries must slow down instead of repeating at the
// shortest delay until the idle TTL.
func TestIndexRegistryBacksOffWhileTheRootIsGone(t *testing.T) {
	t.Parallel()
	r := newTestRegistry(t)
	r.backoffMin, r.backoffMax = 20*time.Millisecond, 160*time.Millisecond
	delays := make(chan time.Duration, 64)
	r.sleep = func(ctx context.Context, d time.Duration) {
		select {
		case delays <- d:
		default:
		}
		select { // a short real pause keeps the loop from spinning
		case <-ctx.Done():
		case <-time.After(time.Millisecond):
		}
	}
	root := watchRoot(t)
	write(t, root, "a.txt", "x")
	newReplica(t, r, root)
	if err := os.RemoveAll(root); err != nil {
		t.Fatal(err)
	}
	var seen []time.Duration
	deadline := time.After(10 * time.Second)
	for len(seen) < 8 {
		select {
		case d := <-delays:
			seen = append(seen, d)
		case <-deadline:
			t.Fatalf("only %v waits recorded", seen)
		}
	}
	last := seen[len(seen)-1]
	if last != r.backoffMax || !slices.IsSorted(seen[len(seen)-4:]) {
		t.Fatalf("waits %v should grow to %v and stay there", seen, r.backoffMax)
	}
}

// FSEvents does not deliver ids in order, and gives several events one id. A follower must still see
// every event that reaches the log after its cursor.
func TestIndexStreamSeesEveryEventWhateverItsID(t *testing.T) {
	t.Parallel()
	w := &watcher{Stream: fsevents.NewDetachedStream(100, 1<<20)}
	stream := &indexStream{w: w}
	cursor := stream.start()
	read := func() []string {
		events, next, rescan, _ := stream.read(cursor)
		if rescan {
			t.Fatal("unexpected rescan")
		}
		cursor = next
		var paths []string
		for _, event := range events {
			paths = append(paths, event.Path)
		}
		return paths
	}
	w.Apply([]fsevents.WatchEvent{{ID: 900, Flags: fsevents.FlagItemCreated, Path: "/r/a.txt"}}, false)
	if got := read(); !slices.Equal(got, []string{"/r/a.txt"}) {
		t.Fatalf("first read: %v", got)
	}
	// Lower than an id already read, and the same as one.
	w.Apply([]fsevents.WatchEvent{{ID: 40, Flags: fsevents.FlagItemCreated, Path: "/r/b.txt"}, {ID: 900, Flags: fsevents.FlagItemCreated, Path: "/r/c.txt"}}, false)
	if got := read(); !slices.Equal(got, []string{"/r/b.txt", "/r/c.txt"}) {
		t.Fatalf("second read: %v", got)
	}
	if got := read(); len(got) != 0 {
		t.Fatalf("nothing new, but read %v", got)
	}
}

func TestIndexStreamAsksForARescanWhenTheLogForgotEvents(t *testing.T) {
	t.Parallel()
	w := &watcher{Stream: fsevents.NewDetachedStream(2, 1<<20)}
	stream := &indexStream{w: w}
	cursor := stream.start()
	w.Apply([]fsevents.WatchEvent{
		{ID: 1, Path: "/r/a"}, {ID: 2, Path: "/r/b"}, {ID: 3, Path: "/r/c"},
	}, false)
	if _, _, rescan, _ := stream.read(cursor); !rescan {
		t.Fatal("a follower that missed evicted events must rescan")
	}
}
