package remotefs

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"time"
)

var (
	// errWatchLimit: the watch budget, or the system's inotify or file descriptor limit, is used up.
	errWatchLimit = errors.New("watch limit reached")
	// errWatchOverflow: events were lost (the kernel's queue overflowed, or the batch grew too big).
	errWatchOverflow = errors.New("watch events lost")
	errWatchRootGone = errors.New("watched root removed or moved")
	errWatchClosed   = errors.New("watch closed")
)

const (
	// A batch holds at most this many paths; a bigger one is an overflow, and the index starts over.
	watchMaxPending = 8192
	// How long a batch gathers events after its first one, so a bulk change is one Apply.
	watchCoalesce = 50 * time.Millisecond
)

// watchBudget bounds the watches (inotify watches, or kqueue file descriptors) of every root of one
// Service, so a few indexed roots cannot use up what the user's other programs need.
type watchBudget struct {
	mu   sync.Mutex
	used int
	max  int
}

func (b *watchBudget) take() bool {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.used >= b.max {
		return false
	}
	b.used++
	return true
}

func (b *watchBudget) give() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.used--
}

func (b *watchBudget) inUse() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.used
}

// notifier is the platform's directory watch. The index tells it each directory it is about to list
// (watch); it reports what changed into a batcher, from a goroutine of its own. close releases
// every descriptor and watch, is safe to call twice, and never blocks on the index.
type notifier interface {
	watch(rel string) error
	close()
}

// startNotifier makes the platform's notifier for root, drawing on budget and reporting to out.
type startNotifier func(root string, budget *watchBudget, out *batcher) (notifier, error)

// batcher collects what a notifier reports until the index takes it. Reports are hints, so a path
// named twice is one. When the batch outgrows watchMaxPending the watch has lost events: it fails.
type batcher struct {
	mu        sync.Mutex
	reconcile map[string]struct{}
	rescan    map[string]struct{}
	reread    map[string]struct{}
	relist    map[string]struct{}
	pending   int
	rebuild   bool
	failure   error
	signal    chan struct{} // holds one token while a batch or a failure is waiting
	max       int
	noise     []string // the index's, for a notifier that maps events itself
}

func newBatcher() *batcher {
	b := &batcher{signal: make(chan struct{}, 1), max: watchMaxPending}
	b.clear()
	return b
}

func (b *batcher) clear() {
	b.reconcile, b.rescan = map[string]struct{}{}, map[string]struct{}{}
	b.reread, b.relist = map[string]struct{}{}, map[string]struct{}{}
	b.pending = 0
	b.rebuild = false
}

func (b *batcher) addReconcile(rel string) { b.addChanges(IndexChanges{Reconcile: []string{rel}}) }
func (b *batcher) addRescan(rel string)    { b.addChanges(IndexChanges{Rescan: []string{rel}}) }
func (b *batcher) addReread(rel string)    { b.addChanges(IndexChanges{Reread: []string{rel}}) }
func (b *batcher) addRelist(rel string)    { b.addChanges(IndexChanges{Relist: []string{rel}}) }

// requestRebuild asks for the whole root to be scanned again: a change no single path describes.
func (b *batcher) requestRebuild() {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.rebuild = b.failure == nil
	b.wake()
}

func (b *batcher) addChanges(changes IndexChanges) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.failure != nil {
		return
	}
	for set, list := range map[*map[string]struct{}][]string{
		&b.reconcile: changes.Reconcile, &b.rescan: changes.Rescan, &b.reread: changes.Reread, &b.relist: changes.Relist,
	} {
		for _, rel := range list {
			if _, seen := (*set)[rel]; seen {
				continue
			}
			if b.pending >= b.max {
				b.failLocked(errWatchOverflow)
				return
			}
			(*set)[rel] = struct{}{}
			b.pending++
		}
	}
	b.wake()
}

// fail records why the watch can no longer be trusted. The first reason stands.
func (b *batcher) fail(err error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.failLocked(err)
}

func (b *batcher) failLocked(err error) {
	if b.failure == nil {
		b.failure = err
		b.clear()
	}
	b.wake()
}

func (b *batcher) wake() {
	select {
	case b.signal <- struct{}{}:
	default:
	}
}

// take returns what gathered since the last call, or the failure.
func (b *batcher) take() (changes IndexChanges, rebuild bool, err error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if b.failure != nil {
		return IndexChanges{}, false, b.failure
	}
	changes = IndexChanges{
		Reconcile: keys(b.reconcile), Rescan: keys(b.rescan), Reread: keys(b.reread), Relist: keys(b.relist),
	}
	rebuild = b.rebuild
	b.clear()
	return changes, rebuild, nil
}

func keys(set map[string]struct{}) []string {
	if len(set) == 0 {
		return nil
	}
	list := make([]string, 0, len(set))
	for key := range set {
		list = append(list, key)
	}
	return list
}

// indexWatch keeps one Index current from a notifier's reports.
type indexWatch struct {
	index    *Index
	notifier notifier
	batches  *batcher
	failed   atomic.Bool
	stopped  chan struct{}
	stopOnce sync.Once
}

// newIndexWatch starts the platform watch of the index's root and makes the index announce each
// directory it is about to list. A directory that cannot be watched ends the watch: the first scan
// goes on, unwatched. The caller builds the index, then calls run if the watch still holds.
func newIndexWatch(index *Index, budget *watchBudget, start startNotifier) (*indexWatch, error) {
	w := &indexWatch{index: index, batches: newBatcher(), stopped: make(chan struct{})}
	w.batches.noise = index.noise
	n, err := start(index.Root(), budget, w.batches)
	if err != nil {
		return nil, err
	}
	w.notifier = n
	index.SetDirectoryHook(func(rel string) {
		if w.failed.Load() {
			return
		}
		if err := n.watch(rel); err != nil {
			w.fail(err)
		}
	})
	return w, nil
}

// fail marks the watch as no longer trusted and releases what it holds.
func (w *indexWatch) fail(err error) {
	w.failed.Store(true)
	w.batches.fail(err)
	w.notifier.close()
}

// holds reports whether the watch has seen everything so far.
func (w *indexWatch) holds() bool { return !w.failed.Load() }

// stop releases the watch's descriptors and ends run. Safe to call twice, from any goroutine.
func (w *indexWatch) stop() {
	w.stopOnce.Do(func() {
		w.failed.Store(true)
		w.notifier.close()
		close(w.stopped)
	})
}

// run applies the notifier's batches to the index until stop, or until the watch fails: then onFail
// is called (once) and run returns. tick is called every `every` for the service's idle sweep.
func (w *indexWatch) run(coalesce, every time.Duration, tick func(), onFail func()) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	go func() {
		<-w.stopped
		cancel()
	}()
	ticker := time.NewTicker(every)
	defer ticker.Stop()
	for ctx.Err() == nil {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			tick()
			// An exclude file outside the root has no events.
			if w.index.ExcludeFilesChanged() {
				_ = w.index.Rebuild(ctx)
			}
			continue
		case <-w.batches.signal:
		}
		// Let a burst of events finish, so it costs one Apply.
		select {
		case <-ctx.Done():
			return
		case <-time.After(coalesce):
		}
		changes, rebuild, err := w.batches.take()
		if err != nil {
			w.fail(err)
			onFail()
			return
		}
		if rebuild {
			_ = w.index.Rebuild(ctx)
		}
		w.index.Apply(ctx, changes)
		if w.index.RefillNeeded() {
			_ = w.index.Rebuild(ctx) // deletions made room for what the record cap turned away
		}
	}
}
