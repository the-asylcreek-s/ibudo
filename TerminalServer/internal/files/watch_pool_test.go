package files

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func watchRoot(t testing.TB) string {
	t.Helper()
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return root
}

// baselineCursor is the first wait, then every replayed event until the root is
// quiet, as the existing watch test drains.
func baselineCursor(t testing.TB, p *watchPool, root string) uint64 {
	t.Helper()
	result, code := p.wait(context.Background(), root, "", "", 0, nil, false)
	if code != "" || result.After == 0 || result.Changed {
		t.Fatalf("baseline: %+v %q", result, code)
	}
	return settle(t, p, root, result.After)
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
	wakeups := w.wakeups.Load()
	idle(t, p, root, after, 400*time.Millisecond)
	if got := w.wakeups.Load(); got != wakeups {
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

func TestWatchPoolAnOlderCursorGetsItsOwnReplayingStream(t *testing.T) {
	p := newWatchPool(time.Minute)
	defer p.close()
	root := watchRoot(t)
	old := baselineCursor(t, p, root)
	if err := os.WriteFile(filepath.Join(root, "before"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	moved, code := p.wait(ctx, root, "", "", old, nil, false)
	if code != "" || !moved.Changed {
		t.Fatalf("%+v %q", moved, code)
	}
	// Retire the stream, then let a poll from the newer cursor pool a new one.
	p.mu.Lock()
	p.evictLocked(p.entries[root])
	p.mu.Unlock()
	settled := settle(t, p, root, moved.After)
	p.mu.Lock()
	newer := p.entries[root]
	p.mu.Unlock()
	if newer == nil || newer.start != moved.After {
		t.Fatalf("pooled stream = %+v", newer)
	}
	// A client that last saw `old` is older than that stream and must still hear
	// of the change, from a stream of its own that replays it.
	_ = settled
	replay, code := p.wait(ctx, root, "", "", old, nil, false)
	if code != "" || !replay.Changed || replay.After < moved.After {
		t.Fatalf("replay from an older cursor: %+v %q", replay, code)
	}
	p.mu.Lock()
	pooled := p.entries[root]
	p.mu.Unlock()
	if pooled != newer || p.started.Load() != 3 {
		t.Fatalf("the replay replaced the pooled stream or reused it: started=%d", p.started.Load())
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
	removed, code := p.wait(ctx, root, "", "", after, nil, false)
	if code != "" || !removed.Changed {
		t.Fatalf("root replacement not reported: %+v %q", removed, code)
	}
	// The next poll rebuilds the stream and sees writes in the new directory.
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
