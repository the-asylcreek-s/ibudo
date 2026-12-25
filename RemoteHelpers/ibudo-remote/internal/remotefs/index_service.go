package remotefs

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

const (
	serviceMaxRoots = 4
	// serviceIdleTTL is how long a root's index outlives its last request. A client refreshes it once
	// per palette session, so a root in use stays; nothing keeps a root nobody asks for.
	serviceIdleTTL = 3 * time.Minute
	// A snapshot is served in pages that each stay well under the 1 MB frame limit.
	servicePageRecords = 2048
	servicePageBytes   = 256 * 1024
	// pageSetTTL and maxPageSets bound the snapshots held for clients that are still paging.
	pageSetTTL  = time.Minute
	maxPageSets = 4
	// serviceChangesWait is how long fs.index.changes waits for a change before it answers empty.
	serviceChangesWait = 20 * time.Second
	// serviceSweepEvery is how often a watched root checks its idle time; lazy expiry on the next
	// request would leave a watch running for a root nobody asks for.
	serviceSweepEvery = 30 * time.Second
)

// Service executes the filesystem channel's requests: the index methods itself, and every other
// method as ExecuteContext does. It holds one Index per root and noise list a client asked for, least
// recently used out first. A root is watched where the platform allows it and the watch budget has room: the
// client then follows its changes (fs.index.changes). A root that cannot be watched is scanned and
// refreshed on request.
type Service struct {
	options     IndexOptions
	maxRoots    int
	idleTTL     time.Duration
	now         func() time.Time
	newNotifier startNotifier
	budget      *watchBudget
	changesWait time.Duration // how long fs.index.changes waits for a change
	coalesce    time.Duration // how long a watch gathers a burst of events
	sweepEvery  time.Duration // how often a watched root checks whether it is idle
	startWatch  startTreeWatch
	watchTTL    time.Duration // how long an fs.watch watcher outlives its last poll
	home        string        // the canonical home folder, which is never watched

	mu         sync.Mutex
	entries    map[rootKey]*serviceEntry
	pages      map[string]*pageSet
	next       uint64
	watches    map[rootKey]*watchEntry // fs.watch's watchers
	watchEpoch uint64
}

// isHome says whether the path is the home folder. Nothing in it is watched: on Linux it would spend the shared
// inotify budget, and on macOS ~/Library changes all the time. It is indexed on request, as locally.
func (s *Service) isHome(path string) bool { return s.home != "" && path == s.home }

// rootKey is what an index or a watcher is shared by.
type rootKey struct {
	path  string
	noise string // NoiseKey of the names left out
}

type serviceEntry struct {
	index    *Index
	ready    chan struct{} // closed once the first scan has finished or failed
	failure  string        // set before ready closes
	lastUsed time.Time
	polling  int // fs.index.changes calls waiting; guarded by the service's mutex

	// watch is set before the entry is visible and cleared if the first scan could not be watched.
	watch    atomic.Pointer[indexWatch]
	gone     chan struct{} // closed when the entry is evicted or its watch fails
	goneOnce sync.Once
}

// stop ends the entry's watch and tells the clients waiting on it that it is gone. Safe to call twice.
func (e *serviceEntry) stop() {
	e.goneOnce.Do(func() { close(e.gone) })
	if w := e.watch.Load(); w != nil {
		w.stop()
	}
}

type pageSet struct {
	root    string
	pages   [][]byte
	expires time.Time
}

func NewService(options IndexOptions) *Service {
	return &Service{home: canonicalHome(),
		options: options, maxRoots: serviceMaxRoots, idleTTL: serviceIdleTTL, now: time.Now,
		newNotifier: platformNotifier, budget: &watchBudget{max: defaultWatchBudget()},
		changesWait: serviceChangesWait, coalesce: watchCoalesce, sweepEvery: serviceSweepEvery,
		startWatch: platformTreeWatch, watchTTL: watchIdleTTL,
		entries: map[rootKey]*serviceEntry{}, pages: map[string]*pageSet{}, watches: map[rootKey]*watchEntry{},
		// The first epoch is random: a cursor from a helper process that was replaced must not match a new
		// watcher of the same root. Index generations are random for the same reason.
		watchEpoch: randomWatchEpoch(),
	}
}

func canonicalHome() string {
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	if resolved, err := filepath.EvalSymlinks(home); err == nil {
		return resolved
	}
	return home
}

// Close evicts every root, which stops their watches and releases their descriptors.
func (s *Service) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	for key, entry := range s.entries {
		s.removeLocked(key, entry)
	}
	for key := range s.watches {
		s.removeWatchLocked(key)
	}
}

type indexRequest struct {
	Method     string  `json:"method"`
	Root       string  `json:"root"`
	Token      string  `json:"token"`
	Page       *int    `json:"page"`
	Generation string  `json:"generation"`
	Cursor     *uint64 `json:"cursor"`
	// Noise is fs.index.open's alone: the index keeps it.
	Noise []string `json:"noise"`
}

type indexOpened struct {
	Generation string   `json:"generation"`
	Cursor     uint64   `json:"cursor"`
	Token      string   `json:"token"`
	Pages      int      `json:"pages"`
	Total      int      `json:"total"`
	Limited    []string `json:"limited"`
	Skipped    int      `json:"skipped"`
	Depth      int      `json:"depth"`
	Elapsed    int64    `json:"elapsed"`
	// Watching says the index is kept current by a watch: the client follows it with fs.index.changes
	// instead of refreshing. False for a root that cannot be watched or whose watch gave out.
	Watching bool `json:"watching"`
}

type indexRefreshed struct {
	Generation string        `json:"generation"`
	Cursor     uint64        `json:"cursor"`
	Reset      bool          `json:"reset"`
	Upserts    []IndexRecord `json:"upserts"`
	Removes    []string      `json:"removes"`
	Limited    []string      `json:"limited"`
}

func (s *Service) Execute(ctx context.Context, payload []byte) ([]byte, string) {
	var head struct {
		Method string `json:"method"`
	}
	if json.Unmarshal(payload, &head) == nil && head.Method == "fs.watch" {
		request, ok := decodeWatchRequest(payload)
		if !ok {
			return nil, "invalid_path"
		}
		value, code := s.watch(ctx, request)
		if code != "" {
			return nil, code
		}
		encoded, err := json.Marshal(value)
		if err != nil {
			return nil, "internal_error"
		}
		return encoded, ""
	}
	if !strings.HasPrefix(head.Method, "fs.index.") {
		return ExecuteContext(ctx, payload)
	}
	request, ok := decodeIndexRequest(payload)
	if !ok {
		return nil, "invalid_path"
	}
	var value any
	var code string
	switch request.Method {
	case "fs.index.open":
		value, code = s.open(ctx, request.Root, request.Noise)
	case "fs.index.page":
		return s.page(request)
	case "fs.index.refresh":
		value, code = s.refresh(ctx, request)
	case "fs.index.changes":
		value, code = s.changes(ctx, request)
	default:
		return nil, "unsupported_method"
	}
	if code != "" {
		return nil, code
	}
	encoded, err := json.Marshal(value)
	if err != nil {
		return nil, "internal_error"
	}
	return encoded, ""
}

// decodeIndexRequest reads exactly the fields the method names, so a request carrying anything else
// is refused.
func decodeIndexRequest(payload []byte) (indexRequest, bool) {
	var request indexRequest
	if !utf8.Valid(payload) {
		return request, false
	}
	decoder := json.NewDecoder(bytes.NewReader(payload))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&request) != nil || !errors.Is(decoder.Decode(&struct{}{}), io.EOF) || !validPath(request.Root) {
		return request, false
	}
	if request.Noise != nil && request.Method != "fs.index.open" {
		return request, false
	}
	switch request.Method {
	case "fs.index.open":
		return request, request.Token == "" && request.Page == nil && request.Generation == "" && request.Cursor == nil
	case "fs.index.page":
		return request, request.Token != "" && request.Page != nil && *request.Page >= 0 &&
			request.Generation == "" && request.Cursor == nil
	case "fs.index.refresh", "fs.index.changes":
		return request, request.Generation != "" && request.Cursor != nil && request.Token == "" && request.Page == nil
	}
	return request, true // reported as unsupported
}

func (s *Service) open(ctx context.Context, root string, noise []string) (any, string) {
	if code := contextCode(ctx); code != "" {
		return nil, code
	}
	_, path, err := LocalPath(root, root)
	if err != nil {
		return nil, errorCode(err)
	}
	if path == "/" {
		return nil, "too_broad"
	}
	if info, err := os.Stat(path); err != nil {
		return nil, errorCode(err)
	} else if !info.IsDir() {
		return nil, "not_directory"
	}
	key := rootKey{path, NoiseKey(noise)}
	entry, created, code := s.acquire(key, noise)
	if code != "" {
		return nil, code
	}
	if created {
		err := entry.index.Build(ctx)
		if err != nil {
			entry.failure = scanCode(ctx, err)
			s.drop(key, entry)
		} else if w := entry.watch.Load(); w != nil {
			// A scan that ran out of time never listed (so never watched) some directories: the watch
			// cannot vouch for them, and the root is refreshed on request instead.
			if w.holds() && !entry.index.LimitedBy("elapsedTime") {
				go w.run(s.coalesce, s.sweepEvery, s.sweep, func() { s.drop(key, entry) })
			} else {
				// The scan could not watch everything: the root is kept, unwatched.
				entry.watch.Store(nil)
				w.stop()
			}
		}
		close(entry.ready)
		if err != nil {
			return nil, entry.failure
		}
	} else {
		select {
		case <-entry.ready:
		case <-ctx.Done():
			return nil, contextCode(ctx)
		}
		if entry.failure != "" {
			return nil, entry.failure
		}
		// A watched root is kept current; any other must look at the disk again.
		if w := entry.watch.Load(); w == nil || !w.holds() {
			if err := entry.index.Rebuild(ctx); err != nil {
				return nil, scanCode(ctx, err)
			}
		}
	}
	w := entry.watch.Load()
	return s.opened(root, entry.index.Snapshot(), w != nil && w.holds())
}

func (s *Service) opened(root string, snapshot IndexSnapshot, watching bool) (any, string) {
	token, pages, code := s.storePages(root, snapshot.Records)
	if code != "" {
		return nil, code
	}
	return indexOpened{
		Generation: snapshot.Generation, Cursor: snapshot.Cursor, Token: token, Pages: pages,
		Total: len(snapshot.Records), Limited: nonNilStrings(snapshot.Limited), Skipped: snapshot.Skipped,
		Depth: snapshot.Depth, Elapsed: snapshot.Elapsed.Milliseconds(), Watching: watching,
	}, ""
}

// refresh rescans the root (unless a watch keeps it current) and returns what changed after the cursor. It answers reset, without
// scanning, when the generation is not the current one (the index was evicted, or the helper
// restarted), or when the cursor cannot be continued.
func (s *Service) refresh(ctx context.Context, request indexRequest) (any, string) {
	reset := indexRefreshed{Reset: true, Upserts: []IndexRecord{}, Removes: []string{}, Limited: []string{}}
	_, path, err := LocalPath(request.Root, request.Root)
	if err != nil {
		return nil, errorCode(err)
	}
	entry := s.hold(path, request.Generation)
	if entry == nil {
		return reset, ""
	}
	select {
	case <-entry.ready:
	default:
		return reset, ""
	}
	if entry.failure != "" {
		return reset, ""
	}
	// A watched root is current already (the watch feeds the index, and a client that lets go of
	// the long poll catches up from its cursor); any other is scanned again.
	if w := entry.watch.Load(); w == nil || !w.holds() {
		if err := entry.index.Rebuild(ctx); err != nil {
			return nil, scanCode(ctx, err)
		}
	}
	delta, _ := entry.index.Since(*request.Cursor)
	return deltaReply(delta), ""
}

// deltaReply is the wire form of a delta. Long names can make a delta of few entries too big to send: a
// fresh snapshot pages instead, so it answers reset.
func deltaReply(delta IndexDelta) indexRefreshed {
	reply := indexRefreshed{
		Generation: delta.Generation, Cursor: delta.Cursor, Reset: delta.Reset, Upserts: delta.Upserts,
		Removes: delta.Removes, Limited: nonNilStrings(delta.Limited),
	}
	if reply.Upserts == nil {
		reply.Upserts = []IndexRecord{}
	}
	if reply.Removes == nil {
		reply.Removes = []string{}
	}
	if reply.Reset {
		reply.Upserts, reply.Removes = []IndexRecord{}, []string{}
	}
	if encoded, err := json.Marshal(reply); err != nil || len(encoded) > servicePageBytes {
		reply = indexRefreshed{
			Generation: delta.Generation, Cursor: delta.Cursor, Reset: true,
			Upserts: []IndexRecord{}, Removes: []string{}, Limited: reply.Limited,
		}
	}
	return reply
}

// changes waits up to changesWait for what changed in a watched root after the cursor, and answers
// it, or an empty delta at the end of the wait. It answers reset, without waiting, when the root is not
// watched, the generation is not the current one (evicted, or the helper restarted) or the cursor cannot be
// continued; and when the root is evicted or its watch fails while it waits.
func (s *Service) changes(ctx context.Context, request indexRequest) (any, string) {
	reset := indexRefreshed{Reset: true, Upserts: []IndexRecord{}, Removes: []string{}, Limited: []string{}}
	_, path, err := LocalPath(request.Root, request.Root)
	if err != nil {
		return nil, errorCode(err)
	}
	entry := s.beginPoll(path, request.Generation)
	if entry == nil {
		return reset, ""
	}
	defer s.endPoll(entry)
	select {
	case <-entry.ready:
	default:
		return reset, ""
	}
	if w := entry.watch.Load(); entry.failure != "" || w == nil || !w.holds() {
		return reset, ""
	}
	wait := time.NewTimer(s.changesWait)
	defer wait.Stop()
	for {
		delta, wake := entry.index.Since(*request.Cursor)
		if delta.Reset || len(delta.Upserts)+len(delta.Removes) > 0 {
			return deltaReply(delta), ""
		}
		select {
		case <-ctx.Done():
			return nil, contextCode(ctx)
		case <-wait.C:
			return deltaReply(delta), ""
		case <-entry.gone:
			return reset, ""
		case <-wake:
		}
	}
}

// page returns one stored page of a snapshot. The last page releases the set.
func (s *Service) page(request indexRequest) ([]byte, string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	set := s.pages[request.Token]
	if set == nil || set.root != request.Root || s.now().After(set.expires) || *request.Page >= len(set.pages) {
		return nil, "stale_cursor"
	}
	value := set.pages[*request.Page]
	if *request.Page == len(set.pages)-1 {
		delete(s.pages, request.Token)
	}
	return value, ""
}

// storePages cuts the records into pages and holds them for the client to read.
func (s *Service) storePages(root string, records []IndexRecord) (string, int, string) {
	if len(records) == 0 {
		return "", 0, ""
	}
	var pages [][]byte
	var add func(chunk []IndexRecord) bool
	add = func(chunk []IndexRecord) bool {
		data, err := json.Marshal(chunk)
		if err != nil {
			return false
		}
		if len(data) > servicePageBytes {
			if len(chunk) == 1 {
				return false
			}
			middle := len(chunk) / 2
			return add(chunk[:middle]) && add(chunk[middle:])
		}
		pages = append(pages, data)
		return true
	}
	for start := 0; start < len(records); start += servicePageRecords {
		if !add(records[start:min(start+servicePageRecords, len(records))]) {
			return "", 0, "too_large"
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	for token, set := range s.pages {
		if now.After(set.expires) {
			delete(s.pages, token)
		}
	}
	if len(s.pages) >= maxPageSets {
		return "", 0, "busy"
	}
	s.next++
	token := fmt.Sprint(s.next)
	s.pages[token] = &pageSet{root: root, pages: pages, expires: now.Add(pageSetTTL)}
	return token, len(pages), ""
}

// acquire returns the key's entry, starting one if there is none. The caller that gets created
// builds the index and closes ready.
func (s *Service) acquire(key rootKey, noise []string) (entry *serviceEntry, created bool, code string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireLocked()
	if entry := s.entries[key]; entry != nil {
		entry.lastUsed = s.now()
		return entry, false, ""
	}
	options := s.options
	options.Noise = noise
	index, code := NewIndex(key.path, options)
	if code != "" {
		return nil, false, code
	}
	for len(s.entries) >= s.maxRoots {
		s.evictLocked(s.leastRecentLocked())
	}
	entry = &serviceEntry{index: index, ready: make(chan struct{}), gone: make(chan struct{}), lastUsed: s.now()}
	if s.newNotifier != nil && !s.isHome(key.path) {
		// A root that cannot be watched is scanned and refreshed on request instead.
		if w, err := newIndexWatch(index, s.budget, s.newNotifier); err == nil {
			entry.watch.Store(w)
		}
	}
	s.entries[key] = entry
	return entry, true, ""
}

// findLocked returns the root's entry of that index generation, whatever its noise names.
func (s *Service) findLocked(path, generation string) *serviceEntry {
	for key, entry := range s.entries {
		if key.path == path && entry.index.Generation() == generation {
			return entry
		}
	}
	return nil
}

// hold returns the root's entry of that generation if it is kept, and counts the request as use.
func (s *Service) hold(path, generation string) *serviceEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireLocked()
	entry := s.findLocked(path, generation)
	if entry != nil {
		entry.lastUsed = s.now()
	}
	return entry
}

// beginPoll is hold for a long poll, which keeps the root from expiring while it waits.
func (s *Service) beginPoll(path, generation string) *serviceEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireLocked()
	entry := s.findLocked(path, generation)
	if entry != nil {
		entry.lastUsed = s.now()
		entry.polling++
	}
	return entry
}

func (s *Service) endPoll(entry *serviceEntry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	entry.polling--
	entry.lastUsed = s.now()
}

// drop removes a root: its failed first scan, or its failed watch. The next open scans it afresh, and
// watches it again if it can.
func (s *Service) drop(key rootKey, entry *serviceEntry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.removeLocked(key, entry)
}

// sweep expires idle roots; a watched root calls it on a timer, because lazy expiry on the next request
// would leave its watch running for as long as nobody asks.
func (s *Service) sweep() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireLocked()
}

// removeLocked forgets the entry and stops its watch, which releases its descriptors.
func (s *Service) removeLocked(key rootKey, entry *serviceEntry) {
	if s.entries[key] == entry {
		delete(s.entries, key)
	}
	entry.stop()
}

func (s *Service) expireLocked() {
	now := s.now()
	for key, entry := range s.entries {
		if entry.polling == 0 && now.Sub(entry.lastUsed) > s.idleTTL {
			s.removeLocked(key, entry)
		}
	}
}

func (s *Service) leastRecentLocked() rootKey {
	oldest := rootKey{}
	for key, entry := range s.entries {
		if oldest == (rootKey{}) || entry.lastUsed.Before(s.entries[oldest].lastUsed) {
			oldest = key
		}
	}
	return oldest
}

func (s *Service) evictLocked(key rootKey) { s.removeLocked(key, s.entries[key]) }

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

func scanCode(ctx context.Context, err error) string {
	if code := contextCode(ctx); code != "" {
		return code
	}
	return errorCode(err)
}

func nonNilStrings(values []string) []string {
	if values == nil {
		return []string{}
	}
	return values
}
