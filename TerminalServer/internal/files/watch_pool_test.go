package files

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"testing"
	"time"

	"ibudo-remote/fsevents"
)

func watchRoot(t testing.TB) string {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return root
}

// baselineCursor is the first wait, then every event until the root is quiet.
// FSEvents can deliver the root's own creation after the stream starts, late
// under load, so it first waits for a marker written after the stream began:
// anything that happened before it arrives no later than the marker does.
func baselineCursor(t testing.TB, p *watchPool, root string) uint64 {
	t.Helper()
	result, code := p.wait(context.Background(), root, "", "", 0, nil, false)
	if code != "" || result.After == 0 || result.Changed {
		t.Fatalf("baseline: %+v %q", result, code)
	}
	if err := os.WriteFile(filepath.Join(root, ".baseline"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	marked, code := p.wait(ctx, root, "", "", result.After, nil, false)
	if code != "" || !marked.Changed {
		t.Fatalf("baseline marker: %+v %q", marked, code)
	}
	return settle(t, p, root, marked.After)
}

// settle follows the cursor until a poll finds nothing for a moment.
func settle(t testing.TB, p *watchPool, root string, after uint64) uint64 {
	t.Helper()
	for {
		ctx, cancel := context.WithTimeout(context.Background(), 400*time.Millisecond)
		result, code := p.wait(ctx, root, "", "", after, nil, false)
		cancel()
		if code == "cancelled" {
			return after
		}
		if code != "" || result.After <= after {
			t.Fatalf("settle: %+v %q", result, code)
		}
		after = result.After
	}
}

// idle waits for the cursor with a deadline, as a git watch poll that sees nothing.
func idle(t testing.TB, p *watchPool, root string, after uint64, d time.Duration) {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), d)
	defer cancel()
	if _, code := p.wait(ctx, root, "", "", after, nil, false); code != "cancelled" {
		t.Fatalf("idle wait ended with %q", code)
	}
}

func waitForPool(t testing.TB, what string, condition func() bool) {
	t.Helper()
	for deadline := time.Now().Add(5 * time.Second); !condition(); time.Sleep(2 * time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("timed out waiting for", what)
		}
	}
}

func openDescriptors(t testing.TB) int {
	t.Helper()
	entries, err := os.ReadDir("/dev/fd")
	if err != nil {
		t.Skip("no /dev/fd")
	}
	return len(entries)
}

func TestWatchPoolReusesTheStreamBetweenPolls(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	after := baselineCursor(t, p, root)
	for range 3 {
		idle(t, p, root, after, 20*time.Millisecond)
	}
	if started := p.started.Load(); started != 1 {
		t.Fatalf("%d streams started for 4 polls of one root", started)
	}
}

func TestWatchPoolStopsIdleStreamsAfterTheTTL(t *testing.T) {
	p := newWatchPool(30 * time.Millisecond)
	root := watchRoot(t)
	baselineCursor(t, p, root)
	waitForPool(t, "idle stream to expire", func() bool {
		p.mu.Lock()
		defer p.mu.Unlock()
		return len(p.entries) == 0
	})
	if p.stopped.Load() != 1 {
		t.Fatalf("stopped = %d", p.stopped.Load())
	}
	// A poll after expiry starts a stream from its own cursor and still sees changes.
	after := uint64(0)
	result, _ := p.wait(context.Background(), root, "", "", after, nil, false)
	if err := os.WriteFile(filepath.Join(root, "after-expiry"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	next, code := p.wait(ctx, root, "", "", result.After, nil, false)
	if code != "" || !next.Changed || next.After <= result.After {
		t.Fatalf("change after expiry missed: %+v %q", next, code)
	}
	p.close()
}

func TestWatchWakesOnTheFirstChangeAndIdlesWithoutWakeups(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	after := baselineCursor(t, p, root)
	p.mu.Lock()
	w := p.entries[root]
	p.mu.Unlock()
	if w == nil {
		t.Fatal("no pooled stream")
	}
	wakeups := w.Wakeups()
	idle(t, p, root, after, 400*time.Millisecond)
	if got := w.Wakeups(); got != wakeups {
		t.Fatalf("an idle stream woke its waiters %d times", got-wakeups)
	}

	done := make(chan WatchResult, 1)
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		result, _ := p.wait(ctx, root, "", "", after, nil, false)
		done <- result
	}()
	time.Sleep(50 * time.Millisecond) // let the poll start waiting
	wrote := time.Now()
	if err := os.WriteFile(filepath.Join(root, "changed"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	select {
	case result := <-done:
		if !result.Changed || result.After <= after {
			t.Fatalf("result = %+v", result)
		}
		// FSEvents coalesces for 150 ms before it calls back.
		t.Logf("wake latency %s", time.Since(wrote))
		if latency := time.Since(wrote); latency > 2*time.Second {
			t.Fatalf("wake took %s", latency)
		}
	case <-time.After(10 * time.Second):
		t.Fatal("the change never woke the waiter")
	}
}

func TestWatchPoolSharesOneStreamAmongConcurrentPolls(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	after := baselineCursor(t, p, root)
	done := make(chan WatchResult, 3)
	for range 3 {
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			result, _ := p.wait(ctx, root, "", "", after, nil, false)
			done <- result
		}()
	}
	time.Sleep(50 * time.Millisecond)
	if err := os.WriteFile(filepath.Join(root, "changed"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	for range 3 {
		if result := <-done; !result.Changed {
			t.Fatalf("a poll missed the change: %+v", result)
		}
	}
	if started := p.started.Load(); started != 1 {
		t.Fatalf("%d streams for 3 concurrent polls", started)
	}
}

// A reader behind a re-pooled stream (its stream was evicted) used to get a replay stream on every
// poll, because a quiet poll never moved its cursor. Now the first poll answers with a rescan and
// the cursor of the pooled stream, and the later polls share it.
func TestWatchPoolACursorFromAnEvictedStreamRescansOnceThenShares(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	old := baselineCursor(t, p, root)
	p.mu.Lock()
	p.evictLocked(p.entries[root])
	p.mu.Unlock()
	// Another reader pools a new stream.
	if _, code := p.wait(context.Background(), root, "", "", 0, nil, false); code != "" {
		t.Fatal(code)
	}
	cursor := old
	var started []int64
	for i := range 3 {
		ctx, cancel := context.WithTimeout(context.Background(), 100*time.Millisecond)
		result, code := p.wait(ctx, root, "", "", cursor, nil, false)
		cancel()
		if i == 0 {
			if code != "" || !result.Changed || !result.Rescan || result.After <= old {
				t.Fatalf("the first poll from the old stream: %+v %q", result, code)
			}
			cursor = result.After
		} else if code != "cancelled" {
			t.Fatalf("poll %d: %+v %q", i, result, code)
		}
		started = append(started, p.started.Load())
	}
	if started[0] != 2 || started[2] != 2 {
		t.Fatalf("streams started after each poll = %v, want the two pooled ones and no more", started)
	}
}

func TestWatchPoolRootRemovedAndRecreated(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	parent := watchRoot(t)
	root := filepath.Join(parent, "repo")
	if err := os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	after := baselineCursor(t, p, root)
	if err := os.RemoveAll(root); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(root, 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	// FSEvents usually flags the root change (a rescan), but sometimes reports only the removal and
	// creation as plain events. Either way the reader learns that the root changed.
	removed, code := p.wait(ctx, root, "", "", after, nil, false)
	if code != "" || !removed.Changed {
		t.Fatalf("root replacement not reported: %+v %q", removed, code)
	}
	// A write in the new directory is reported either way: by the rebuilt stream's event, by the
	// rescan its newer epoch asks for, or by the same stream when no root change was flagged.
	if err := os.WriteFile(filepath.Join(root, "new"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	next, code := p.wait(ctx, root, "", "", removed.After, nil, false)
	if code != "" || !next.Changed {
		t.Fatalf("write in the recreated root missed: %+v %q", next, code)
	}
}

func TestWatchCancellationAndCloseLeakNoDescriptors(t *testing.T) {
	root := watchRoot(t)
	// Warm the runtime's own descriptors (kqueue, the /dev/fd listing).
	warm := newWatchPool(time.Millisecond)
	idle(t, warm, root, baselineCursor(t, warm, root), 10*time.Millisecond)
	warm.close()
	time.Sleep(50 * time.Millisecond)
	before := openDescriptors(t)

	p := newWatchPool(time.Minute)
	after := baselineCursor(t, p, root)
	for range 20 {
		idle(t, p, root, after, 2*time.Millisecond) // pooled, cancelled
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Millisecond)
		// A watch with directories has a stream of its own, stopped on cancel.
		if _, code := p.wait(ctx, root, root, "", after, nil, true); code != "cancelled" {
			t.Fatal(code)
		}
		cancel()
	}
	if open := openDescriptors(t); open <= before {
		t.Fatalf("expected the pooled stream to hold descriptors: before=%d during=%d", before, open)
	}
	p.close()
	waitForPool(t, "descriptors to close", func() bool { return openDescriptors(t) == before })
	if p.started.Load() != p.stopped.Load() {
		t.Fatalf("started %d streams, stopped %d", p.started.Load(), p.stopped.Load())
	}
}

func TestWatchPoolCloseStopsAStreamInUseWhenItsWaitReturns(t *testing.T) {
	p := newWatchPool(time.Minute)
	root := watchRoot(t)
	after := baselineCursor(t, p, root)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan string, 1)
	go func() {
		_, code := p.wait(ctx, root, "", "", after, nil, false)
		done <- code
	}()
	time.Sleep(50 * time.Millisecond)
	p.close()
	if p.stopped.Load() != 0 {
		t.Fatal("a stream was stopped under a waiter")
	}
	cancel()
	if code := <-done; code != "cancelled" {
		t.Fatal(code)
	}
	if p.stopped.Load() != 1 {
		t.Fatalf("stopped = %d after the last waiter left a closed pool", p.stopped.Load())
	}
}

func TestWatchPoolServesEveryKindOfWaitFromOneStream(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	after := baselineCursor(t, p, root)
	short := func(target string, collect bool, exclusions []string) {
		t.Helper()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Millisecond)
		defer cancel()
		if _, code := p.wait(ctx, root, target, "", after, exclusions, collect); code != "cancelled" {
			t.Fatalf("wait ended with %q", code)
		}
	}
	for range 3 {
		short("", true, []string{filepath.Join(root, "state")})
	}
	short(filepath.Join(root, "file"), false, nil)
	short("", false, nil)
	if started := p.started.Load(); started != 1 {
		t.Fatalf("%d streams for tree, preview and git waits of one root", started)
	}
}

func TestWatchPoolReadersKeepTheirOwnCursors(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	preview := filepath.Join(root, "a.txt")
	for _, name := range []string{"a.txt", "b.txt"} {
		if err := os.WriteFile(filepath.Join(root, name), []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	older := baselineCursor(t, p, root)
	if err := os.WriteFile(filepath.Join(root, "early"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	moved, code := p.wait(ctx, root, "", "", older, nil, false)
	if code != "" || !moved.Changed {
		t.Fatalf("%+v %q", moved, code)
	}
	newer := settle(t, p, root, moved.After)

	type answer struct {
		result WatchResult
		code   string
	}
	// ask follows its cursor until the answer satisfies done: a late event from the
	// fixture may wake a reader before the write it waits for.
	ask := func(timeout time.Duration, target string, collect bool, cursor uint64, done func(WatchResult) bool) <-chan answer {
		out := make(chan answer, 1)
		go func() {
			ctx, cancel := context.WithTimeout(context.Background(), timeout)
			defer cancel()
			for {
				result, code := p.wait(ctx, root, target, "", cursor, nil, collect)
				if code != "" || done(result) {
					out <- answer{result, code}
					return
				}
				cursor = result.After
			}
		}()
		return out
	}
	changed := func(result WatchResult) bool { return result.Changed }
	tree := ask(10*time.Second, "", true, newer, func(result WatchResult) bool { return slices.Contains(result.Directories, ".") })
	git := ask(10*time.Second, "", false, newer, changed)
	// Previews keep cursors of their own: one at the shared cursor for another
	// file, one at the older cursor for the file that changes.
	unrelated := ask(400*time.Millisecond, preview, false, newer, changed)
	related := ask(10*time.Second, filepath.Join(root, "b.txt"), false, older, changed)
	time.Sleep(50 * time.Millisecond)
	if err := os.WriteFile(filepath.Join(root, "b.txt"), []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	if got := <-tree; got.code != "" || !got.result.Changed {
		t.Fatalf("tree: %+v", got)
	}
	if got := <-git; got.code != "" || !got.result.Changed || got.result.Directories != nil {
		t.Fatalf("git: %+v", got)
	}
	if got := <-unrelated; got.code != "cancelled" {
		t.Fatalf("a preview of another file was woken: %+v", got)
	}
	if got := <-related; got.code != "" || !got.result.Changed || got.result.Directories != nil {
		t.Fatalf("preview of the changed file: %+v", got)
	}
	if started := p.started.Load(); started != 1 {
		t.Fatalf("%d streams for four readers", started)
	}
}

func TestWatchPoolLogOverflowAsksForARescan(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	p.logEntries = 4
	root := watchRoot(t)
	after := baselineCursor(t, p, root)
	p.mu.Lock()
	w := p.entries[root]
	p.mu.Unlock()
	for i := range 30 {
		if err := os.WriteFile(filepath.Join(root, fmt.Sprint("f", i)), []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	waitForPool(t, "the log to evict past the cursor", func() bool {
		return w.Evicted() > after&(1<<fsevents.CursorPositionBits-1)
	})
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	result, code := p.wait(ctx, root, "", "", after, nil, true)
	if code != "" || !result.Changed || !result.Rescan || result.Directories != nil || result.After <= after {
		t.Fatalf("%+v %q", result, code)
	}
	// A cursor the log still covers gets no rescan.
	current := settle(t, p, root, result.After)
	short, stop := context.WithTimeout(context.Background(), 100*time.Millisecond)
	defer stop()
	if result, code := p.wait(short, root, "", "", current, nil, true); code != "cancelled" {
		t.Fatalf("%+v %q", result, code)
	}
}

func TestWatchPoolCapEvictsTheOldestIdleStream(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	p.maxStreams = 2
	first, second, third := watchRoot(t), watchRoot(t), watchRoot(t)
	baselineCursor(t, p, first)
	baselineCursor(t, p, second)
	baselineCursor(t, p, third)
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.entries[first] != nil || p.entries[second] == nil || p.entries[third] == nil || p.live != 2 || p.stopped.Load() != 1 {
		t.Fatalf("entries = %v, live = %d, stopped = %d", p.entries, p.live, p.stopped.Load())
	}
}

// A client whose wait is refused ends its watch (the git watch does not retry a
// "busy" reply), so a pool whose streams are all held exceeds the cap.
func TestWatchPoolCapNeverRefusesAWaitWhenEveryStreamIsHeld(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	p.maxStreams = 2
	first, second, third := watchRoot(t), watchRoot(t), watchRoot(t)
	var held []*watcher
	for _, root := range []string{first, second} {
		w, code := p.acquire(root)
		if code != "" {
			t.Fatal(code)
		}
		held = append(held, w)
	}
	result, code := p.wait(context.Background(), third, "", "", 0, nil, false)
	if code != "" || result.After == 0 {
		t.Fatalf("%+v %q", result, code)
	}
	p.mu.Lock()
	live := p.live
	p.mu.Unlock()
	if live != 3 {
		t.Fatalf("live = %d", live)
	}
	for _, w := range held {
		p.release(w)
	}
}

// BenchmarkWatchPoll is one poll that finds nothing, as a git watch makes every
// 24 seconds: before pooling each built and tore down a stream.
func BenchmarkWatchPoll(b *testing.B) {
	root := watchRoot(b)
	after := baselineCursor(b, defaultWatchPool, root)
	b.ResetTimer()
	for range b.N {
		ctx, cancel := context.WithTimeout(context.Background(), time.Millisecond)
		Wait(ctx, root, after)
		cancel()
	}
	b.StopTimer()
	CloseWatchPool()
}
