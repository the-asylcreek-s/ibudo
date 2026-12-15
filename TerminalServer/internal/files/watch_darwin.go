package files

import (
	"context"
	"log"
	"sync"
	"sync/atomic"
	"time"

	"ibudo-remote/fsevents"
)

// The stream and its event log live in the ibudo-remote module, where the SSH helper follows them too.
type (
	WatchEvent  = fsevents.WatchEvent
	WatchResult = fsevents.WatchResult
)

// DiskPath spells path the way FSEvents reports it (the case on disk). It keeps
// symlink components, so resolve them first.
func DiskPath(path string) string { return fsevents.DiskPath(path) }

// watcher is a pooled stream: the stream, and the pool's bookkeeping of who holds it.
type watcher struct {
	*fsevents.Stream

	// Guarded by the pool's mutex.
	path      string
	refs      int
	pooled    bool
	idle      *time.Timer
	idleGen   uint64
	idleSince time.Time
}

const (
	watchWaitBudget = 24 * time.Second
	// A git watch asks again as soon as it is answered, so a stream outlives its
	// answer by this long instead of being rebuilt for the next poll.
	watchPoolIdleTTL = 45 * time.Second
	// Idle streams are evicted past this many live ones; busy ones are never
	// stopped, so the count can exceed it.
	watchPoolMaxStreams = 32
)

func Wait(ctx context.Context, path string, after uint64) (WatchResult, string) {
	return defaultWatchPool.wait(ctx, path, "", "", after, nil, false)
}

// WaitEvents is Wait that also returns every event after the cursor.
func WaitEvents(ctx context.Context, path string, after uint64) (WatchResult, string) {
	return defaultWatchPool.waitView(ctx, path, fsevents.View{Events: true}, after)
}

func WaitTarget(ctx context.Context, path, target, alias string, after uint64, exclusions []string, collectDirectories bool) (any, string) {
	result, code := defaultWatchPool.wait(ctx, path, target, alias, after, exclusions, collectDirectories)
	if code != "" {
		return nil, code
	}
	return result, ""
}

// CloseWatchPool stops every pooled stream. Streams a wait still holds stop when
// it returns.
func CloseWatchPool() { defaultWatchPool.close() }

// watchPool shares one stream per root among every reader of that root and keeps
// it through the gap between two polls.
type watchPool struct {
	idleTTL    time.Duration
	maxStreams int
	logEntries int
	logBytes   int

	mu      sync.Mutex
	entries map[string]*watcher
	live    int // streams not yet destroyed, pooled or not
	closed  bool
	started atomic.Int64 // streams started, for tests
	stopped atomic.Int64
	epochs  atomic.Uint64
}

var defaultWatchPool = newWatchPool(watchPoolIdleTTL)

func newWatchPool(idleTTL time.Duration) *watchPool {
	return &watchPool{
		idleTTL:    idleTTL,
		maxStreams: watchPoolMaxStreams,
		logEntries: fsevents.LogMaxEntries,
		logBytes:   fsevents.LogMaxBytes,
		entries:    make(map[string]*watcher),
	}
}

func (p *watchPool) wait(ctx context.Context, path, target, alias string, after uint64, exclusions []string, collect bool) (WatchResult, string) {
	v := fsevents.View{Collect: collect, Target: fsevents.DiskPath(target), Alias: fsevents.DiskPath(alias)}
	if collect {
		v.Root = fsevents.DiskPath(path)
		for _, exclusion := range exclusions {
			v.Exclusions = append(v.Exclusions, fsevents.DiskPath(exclusion))
		}
	}
	return p.waitView(ctx, path, v, after)
}

func (p *watchPool) waitView(ctx context.Context, path string, v fsevents.View, after uint64) (WatchResult, string) {
	w, code := p.acquire(path)
	if code != "" {
		return WatchResult{}, code
	}
	defer p.release(w)
	// First wait returns the baseline immediately. The pool keeps the stream through the gap
	// between polls, so the next wait finds every change since.
	if after == 0 {
		baseline := WatchResult{After: w.CurrentCursor()}
		if v.Collect {
			baseline.Directories = []string{}
		}
		return baseline, ""
	}
	deadline := time.NewTimer(watchWaitBudget)
	defer deadline.Stop()
	for {
		result, wake := w.Read(v, after)
		if result.Changed {
			return result, ""
		}
		select {
		case <-ctx.Done():
			return WatchResult{}, "cancelled"
		case <-deadline.C:
			result, _ = w.Read(v, after)
			return result, ""
		case <-wake:
		}
	}
}

// acquire returns the root's pooled stream with a reference held, starting one if there is none.
// A closed pool hands out a stream of its own, stopped by release.
func (p *watchPool) acquire(path string) (*watcher, string) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if !p.closed {
		if w := p.entries[path]; w != nil && w.IsPoisoned() {
			delete(p.entries, path)
			w.pooled = false
			if w.refs == 0 {
				p.destroyLocked(w)
			}
		}
		if w := p.entries[path]; w != nil {
			w.refs++
			if w.idle != nil {
				w.idle.Stop()
			}
			return w, ""
		}
	}
	w, code := p.startLocked(path)
	if code != "" {
		return nil, code
	}
	w.refs = 1
	if !p.closed {
		w.pooled = true
		p.entries[path] = w
	}
	return w, ""
}

// startLocked starts under the lock, which only delays other starts: FSEvents
// setup is brief.
func (p *watchPool) startLocked(path string) (*watcher, string) {
	p.makeRoomLocked()
	stream, code := fsevents.StartStream(path, p.logEntries, p.logBytes)
	if code != "" {
		return nil, code
	}
	w := &watcher{Stream: stream, path: path}
	w.Epoch = p.epochs.Add(1)
	p.started.Add(1)
	p.live++
	return w, ""
}

// makeRoomLocked stops the longest idle pooled streams until there is room for
// one more. A stream a wait holds is never stopped, and refusing the wait would
// end a client's watch (the git watch does not retry a "busy" reply), so when
// every stream is held the pool exceeds its limit and says so.
func (p *watchPool) makeRoomLocked() {
	for p.live >= p.maxStreams {
		var oldest *watcher
		for _, w := range p.entries {
			if w.refs == 0 && (oldest == nil || w.idleSince.Before(oldest.idleSince)) {
				oldest = w
			}
		}
		if oldest == nil {
			log.Printf("files watch pool: %d streams are all in use, exceeding the limit of %d", p.live, p.maxStreams)
			return
		}
		p.evictLocked(oldest)
	}
}

func (p *watchPool) release(w *watcher) {
	p.mu.Lock()
	defer p.mu.Unlock()
	w.refs--
	if w.refs > 0 {
		return
	}
	if !w.pooled {
		p.destroyLocked(w)
		return
	}
	if p.closed || w.IsPoisoned() {
		// The stream has reported what it knows; the next poll starts afresh.
		p.evictLocked(w)
		return
	}
	w.idleSince = time.Now()
	w.idleGen++
	generation := w.idleGen
	w.idle = time.AfterFunc(p.idleTTL, func() { p.expire(w, generation) })
}

func (p *watchPool) expire(w *watcher, generation uint64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	if w.pooled && w.refs == 0 && w.idleGen == generation {
		p.evictLocked(w)
	}
}

func (p *watchPool) evictLocked(w *watcher) {
	if p.entries[w.path] == w {
		delete(p.entries, w.path)
	}
	w.pooled = false
	p.destroyLocked(w)
}

func (p *watchPool) destroyLocked(w *watcher) {
	w.Destroy()
	p.stopped.Add(1)
	p.live--
}

// close stops idle streams now and the rest as their waits return.
func (p *watchPool) close() {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.closed = true
	for _, w := range p.entries {
		if w.refs == 0 {
			p.evictLocked(w)
		}
	}
}
