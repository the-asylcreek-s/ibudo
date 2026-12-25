package files

import (
	"context"
	"os"
	"sync"
	"time"

	"ibudo-remote/filesystem"
	"ibudo-remote/fsevents"
)

const (
	indexMaxRoots = 4
	// indexIdleTTL is how long a root's index outlives its last request. A client polls every
	// watchWaitBudget, so a root in use never reaches it.
	indexIdleTTL = 3 * time.Minute
	// A full rebuild waits indexBackoffMin after the event that asked for it, and twice as long
	// each time another follows within indexBackoffMax of the last, up to that.
	indexBackoffMin = time.Second
	indexBackoffMax = 30 * time.Second
	// indexCheckEvery is how often a quiet index looks for a change to an exclude file.
	indexCheckEvery = 30 * time.Second
)

// IndexRegistry holds the search index of each root and noise list a client asked for, up to
// indexMaxRoots, least recently used out first. Each index holds one reference on the root's pooled watch stream
// for as long as it lives, and gives it back when it is evicted.
//
// The pool may stop idle streams to make room, but never one the index holds, so a few
// indexed roots do not starve the git and tree watches of their streams: those are the idle ones.
type IndexRegistry struct {
	pool       *watchPool
	maxRoots   int
	idleTTL    time.Duration
	backoffMin time.Duration
	backoffMax time.Duration
	sleep      func(context.Context, time.Duration) // tests record or skip the waits; nil sleeps for real
	checkEvery time.Duration
	options    filesystem.IndexOptions
	// home is where an index is built once and not watched. Empty means the user's home folder.
	home string

	mu      sync.Mutex
	entries map[indexKey]*indexEntry
	closed  bool
}

var defaultIndexRegistry = NewIndexRegistry(defaultWatchPool)

func NewIndexRegistry(pool *watchPool) *IndexRegistry {
	return &IndexRegistry{
		pool: pool, maxRoots: indexMaxRoots, idleTTL: indexIdleTTL,
		backoffMin: indexBackoffMin, backoffMax: indexBackoffMax, checkEvery: indexCheckEvery,
		entries: map[indexKey]*indexEntry{},
	}
}

// OpenIndex and IndexChanges serve the default registry; CloseIndexes stops it.
func OpenIndex(ctx context.Context, root string, noise, exclusions []string) (IndexOpening, string) {
	return defaultIndexRegistry.Open(ctx, root, noise, exclusions)
}

func IndexChanges(ctx context.Context, root, generation string, cursor uint64) (filesystem.IndexDelta, string) {
	return defaultIndexRegistry.Changes(ctx, root, generation, cursor)
}

func CloseIndexes() { defaultIndexRegistry.Close() }

// indexKey is what an index is shared by.
type indexKey struct {
	root  string
	noise string // filesystem.NoiseKey of the names left out
}

type indexEntry struct {
	key        indexKey
	diskRoot   string
	exclusions []string
	index      *filesystem.Index
	ready      chan struct{} // closed once the first scan is published, or has failed
	failure    string        // set before ready closes
	cancel     context.CancelFunc
	done       chan struct{} // closed when the goroutine has let go of its stream

	// Guarded by the registry's mutex.
	refs     int
	lastUsed time.Time
	timer    *time.Timer
	timerGen uint64
}

// IndexOpening is what Open returns. Watching is false for a root that is scanned but not
// followed, which the client must rescan to refresh.
type IndexOpening struct {
	Snapshot filesystem.IndexSnapshot
	Watching bool
}

// Open returns the root's index, building it first if no client has asked for it lately.
// noise names what it leaves out; exclusions are directories whose events it ignores (Ibudo's own state).
//
// The root is refused when it is the whole disk. The home folder is scanned once, within the
// usual caps, and not kept or watched: its churn is not worth a stream.
func (r *IndexRegistry) Open(ctx context.Context, root string, noise, exclusions []string) (IndexOpening, string) {
	if code := contextCode(ctx); code != "" {
		return IndexOpening{}, code
	}
	_, path, err := filesystem.Resolve(root, root)
	if err != nil {
		return IndexOpening{}, ResolveCode(err)
	}
	if path == "/" {
		return IndexOpening{}, "too_broad"
	}
	if r.isHome(path) {
		index, code := r.newIndex(path, noise)
		if code != "" {
			return IndexOpening{}, code
		}
		if err := index.Build(ctx); err != nil {
			if code := contextCode(ctx); code != "" {
				return IndexOpening{}, code
			}
			return IndexOpening{}, ResolveCode(err)
		}
		return IndexOpening{Snapshot: index.Snapshot()}, ""
	}
	entry, code := r.acquire(path, noise, exclusions)
	if code != "" {
		return IndexOpening{}, code
	}
	defer r.release(entry)
	select {
	case <-entry.ready:
	case <-ctx.Done():
		return IndexOpening{}, contextCode(ctx)
	}
	if entry.failure != "" {
		return IndexOpening{}, entry.failure
	}
	return IndexOpening{Snapshot: entry.index.Snapshot(), Watching: true}, ""
}

// contextCode is the error code of a request whose context ended, or "" while it is live.
func contextCode(ctx context.Context) string {
	switch ctx.Err() {
	case context.Canceled:
		return "cancelled"
	case context.DeadlineExceeded:
		return "timeout"
	}
	return ""
}

// Changes waits for what changed in the root's index after cursor, for up to watchWaitBudget. It
// answers reset when the generation is not the current one (the index was evicted or the server
// restarted) or the cursor cannot be continued; the client then opens the index again.
func (r *IndexRegistry) Changes(ctx context.Context, root, generation string, cursor uint64) (filesystem.IndexDelta, string) {
	reset := filesystem.IndexDelta{Reset: true}
	_, path, err := filesystem.Resolve(root, root)
	if err != nil {
		return reset, ResolveCode(err)
	}
	entry := r.hold(path, generation)
	if entry == nil {
		return reset, ""
	}
	defer r.release(entry)
	select {
	case <-entry.ready:
	default:
		return reset, ""
	}
	if entry.failure != "" {
		return reset, ""
	}
	budget := time.NewTimer(watchWaitBudget)
	defer budget.Stop()
	for {
		delta, wake := entry.index.Since(cursor)
		if delta.Reset || len(delta.Upserts)+len(delta.Removes) > 0 {
			return delta, ""
		}
		select {
		case <-ctx.Done():
			return reset, "cancelled"
		case <-budget.C:
			return delta, ""
		case <-entry.done:
			return reset, "" // evicted while waiting
		case <-wake:
		}
	}
}

// Close stops every index and gives back its stream.
func (r *IndexRegistry) Close() {
	r.mu.Lock()
	r.closed = true
	for _, entry := range r.entries {
		r.evictLocked(entry)
	}
	r.mu.Unlock()
}

func (r *IndexRegistry) isHome(path string) bool {
	home := r.home
	if home == "" {
		var err error
		if home, err = os.UserHomeDir(); err != nil {
			return false
		}
	}
	_, resolved, err := filesystem.Resolve(home, home)
	return err == nil && resolved == path
}

func (r *IndexRegistry) newIndex(path string, noise []string) (*filesystem.Index, string) {
	options := r.options
	options.Noise = noise
	return filesystem.NewIndex(path, options)
}

// acquire returns the entry of the root and noise names with a reference held, starting one if there
// is none.
func (r *IndexRegistry) acquire(path string, noise, exclusions []string) (*indexEntry, string) {
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.closed {
		return nil, "unavailable"
	}
	key := indexKey{path, filesystem.NoiseKey(noise)}
	if entry := r.entries[key]; entry != nil {
		r.holdLocked(entry)
		return entry, ""
	}
	index, code := r.newIndex(path, noise)
	if code != "" {
		return nil, code
	}
	for len(r.entries) >= r.maxRoots {
		r.evictLocked(r.leastRecentLocked())
	}
	ctx, cancel := context.WithCancel(context.Background())
	entry := &indexEntry{
		key: key, diskRoot: fsevents.DiskPath(path), index: index, ready: make(chan struct{}),
		cancel: cancel, done: make(chan struct{}),
	}
	for _, exclusion := range exclusions {
		entry.exclusions = append(entry.exclusions, fsevents.DiskPath(exclusion))
	}
	r.entries[key] = entry
	r.holdLocked(entry)
	go r.run(ctx, entry)
	return entry, ""
}

// hold returns the root's entry of that index generation with a reference held, or nil.
func (r *IndexRegistry) hold(path, generation string) *indexEntry {
	r.mu.Lock()
	defer r.mu.Unlock()
	for key, entry := range r.entries {
		if key.root == path && entry.index.Generation() == generation {
			r.holdLocked(entry)
			return entry
		}
	}
	return nil
}

func (r *IndexRegistry) holdLocked(entry *indexEntry) {
	entry.refs++
	entry.lastUsed = time.Now()
	if entry.timer != nil {
		entry.timer.Stop()
	}
}

func (r *IndexRegistry) release(entry *indexEntry) {
	r.mu.Lock()
	defer r.mu.Unlock()
	entry.refs--
	entry.lastUsed = time.Now()
	if entry.refs > 0 || r.entries[entry.key] != entry {
		return
	}
	entry.timerGen++
	generation := entry.timerGen
	entry.timer = time.AfterFunc(r.idleTTL, func() {
		r.mu.Lock()
		defer r.mu.Unlock()
		if entry.timerGen == generation && entry.refs == 0 && r.entries[entry.key] == entry {
			r.evictLocked(entry)
		}
	})
}

// leastRecentLocked prefers an entry nobody is using, then the one used longest ago.
func (r *IndexRegistry) leastRecentLocked() *indexEntry {
	var oldest *indexEntry
	for _, entry := range r.entries {
		switch {
		case oldest == nil:
			oldest = entry
		case (entry.refs == 0) != (oldest.refs == 0):
			if entry.refs == 0 {
				oldest = entry
			}
		case entry.lastUsed.Before(oldest.lastUsed):
			oldest = entry
		}
	}
	return oldest
}

func (r *IndexRegistry) evictLocked(entry *indexEntry) {
	delete(r.entries, entry.key)
	if entry.timer != nil {
		entry.timer.Stop()
	}
	entry.cancel()
}

// run keeps one index current: stream first, then scan, then the events since. When the events
// cannot be trusted any more it starts over from a new stream, and the clients' cursors stay valid
// because a rebuild is published as a delta. The last good snapshot serves meanwhile.
func (r *IndexRegistry) run(ctx context.Context, entry *indexEntry) {
	defer func() {
		select {
		case <-entry.ready:
		default: // stopped before the first scan finished: nobody may wait for it any longer
			entry.failure = "unavailable"
			close(entry.ready)
		}
		close(entry.done)
	}()
	var lastRebuild time.Time
	delay := r.backoffMin
	for first := true; ctx.Err() == nil; first = false {
		stream, code := r.pool.openStream(entry.key.root)
		if code != "" {
			if first {
				r.fail(entry, code)
				return
			}
			r.wait(ctx, delay)
			delay = min(delay*2, r.backoffMax)
			continue
		}
		cursor := stream.start()
		var err error
		if first {
			err = entry.index.Build(ctx)
		} else {
			err = entry.index.Rebuild(ctx)
		}
		if err != nil {
			stream.close()
			if first {
				r.fail(entry, ResolveCode(err))
				return
			}
			r.wait(ctx, delay)
			delay = min(delay*2, r.backoffMax)
			continue
		}
		if first {
			close(entry.ready)
		}
		r.follow(ctx, entry, stream, cursor)
		stream.close()
		if ctx.Err() != nil {
			return
		}
		if time.Since(lastRebuild) < r.backoffMax {
			delay = min(delay*2, r.backoffMax)
		} else {
			delay = r.backoffMin
		}
		r.wait(ctx, delay)
		lastRebuild = time.Now()
	}
}

func (r *IndexRegistry) wait(ctx context.Context, d time.Duration) {
	if r.sleep != nil {
		r.sleep(ctx, d)
		return
	}
	sleepContext(ctx, d)
}

// fail ends an entry whose first scan failed, and forgets it so the next request tries again.
func (r *IndexRegistry) fail(entry *indexEntry, code string) {
	entry.failure = code
	close(entry.ready)
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.entries[entry.key] == entry {
		r.evictLocked(entry)
	}
}

// follow applies the stream's events until the log is poisoned, overflows, or the index must be
// rebuilt for another reason, and returns then.
func (r *IndexRegistry) follow(ctx context.Context, entry *indexEntry, stream *indexStream, cursor uint64) {
	ticker := time.NewTicker(r.checkEvery)
	defer ticker.Stop()
	for ctx.Err() == nil {
		events, head, rescan, wake := stream.read(cursor)
		if rescan {
			return
		}
		if len(events) > 0 {
			changes, rebuild := filesystem.MapFSEvents(events, entry.diskRoot, entry.exclusions, entry.index.Noise())
			if rebuild {
				return
			}
			entry.index.Apply(ctx, changes)
		}
		cursor = head
		if entry.index.RefillNeeded() {
			return // deletions made room for what the record cap turned away
		}
		// An exclude file outside the root has no events.
		if entry.index.ExcludeFilesChanged() {
			return
		}
		select {
		case <-ctx.Done():
		case <-wake:
		case <-ticker.C:
		}
	}
}

func sleepContext(ctx context.Context, d time.Duration) {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
	case <-timer.C:
	}
}

// indexStream is one reference on a pooled watch stream, read as the log of its events.
type indexStream struct {
	pool *watchPool
	w    *watcher
}

func (p *watchPool) openStream(path string) (*indexStream, string) {
	w, code := p.acquire(path)
	if code != "" {
		return nil, code
	}
	return &indexStream{pool: p, w: w}, ""
}

// start is the cursor to take before scanning: every event after it is replayed to the scan's
// result. A pooled stream may have been running for a while; what it logged earlier the scan sees.
// A cursor is a position in the log, not an event id: see eventLog.position.
func (s *indexStream) start() uint64 { return s.w.FollowPosition() }

// read returns the events after the cursor, the cursor that continues from them, and the channel
// that closes at the next event, together. rescan says the log has a hole.
func (s *indexStream) read(after uint64) (events []WatchEvent, head uint64, rescan bool, wake <-chan struct{}) {
	return s.w.Follow(after)
}

func (s *indexStream) close() { s.pool.release(s.w) }
