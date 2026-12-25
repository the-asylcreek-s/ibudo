package remotefs

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"sync"
	"time"
	"unicode/utf8"
)

const (
	// serviceMaxWatches is how many roots fs.watch holds watchers for, least recently used out first.
	serviceMaxWatches = 8
	// watchIdleTTL is how long a watcher outlives its last poll. A client polls again at once, so a root in
	// use stays; nothing keeps a root nobody asks for.
	watchIdleTTL = time.Minute

	watchViewTree  = "tree"
	watchViewPaths = "paths"
)

// A watcher is what fs.watch follows: one root less its noise names, the log of what changed in it, and the platform watch
// that fills the log. Watchers share the Service's watch budget with the indexes' watches.
type watchEntry struct {
	epoch uint64
	log   *changeLog
	ready chan struct{} // closed once the watch has started or failed
	stop  func()        // set before ready closes

	// Guarded by the service's mutex.
	lastUsed time.Time
	polling  int

	gone      chan struct{} // closed when the watcher is evicted or failed
	goneOnce  sync.Once
	unwatched bool // the watch could not start; set before ready closes
}

// closeLocked ends the watcher: its pollers are told it is gone and its watch stops. The service's mutex is
// held, which is what keeps this from racing the start that is still setting stop.
func (e *watchEntry) closeLocked() {
	e.goneOnce.Do(func() { close(e.gone) })
	if stop := e.stop; stop != nil {
		e.stop = nil
		stop()
	}
}

type watchRequest struct {
	Method string  `json:"method"`
	Root   string  `json:"root"`
	After  *uint64 `json:"after"`
	View   string  `json:"view"`
	// Noise names what the watch leaves out. It comes with every poll: a changed list misses its watcher.
	Noise []string `json:"noise"`
}

// treeWatchReply is fs.watch's answer for the tree view, in the shape of the server's files.watch.
type treeWatchReply struct {
	After                  uint64   `json:"after"`
	Changed                bool     `json:"changed"`
	Watching               bool     `json:"watching"`
	Rescan                 bool     `json:"rescan,omitempty"`
	Directories            []string `json:"directories"`
	InvalidatedDirectories []string `json:"invalidatedDirectories,omitempty"`
}

// pathsWatchReply is fs.watch's answer for the paths view.
type pathsWatchReply struct {
	After    uint64   `json:"after"`
	Changed  bool     `json:"changed"`
	Watching bool     `json:"watching"`
	Rescan   bool     `json:"rescan,omitempty"`
	Paths    []string `json:"paths"`
}

func decodeWatchRequest(payload []byte) (watchRequest, bool) {
	var request watchRequest
	if !utf8.Valid(payload) {
		return request, false
	}
	decoder := json.NewDecoder(bytes.NewReader(payload))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&request) != nil || !errors.Is(decoder.Decode(&struct{}{}), io.EOF) {
		return request, false
	}
	ok := validPath(request.Root) && request.After != nil &&
		(request.View == watchViewTree || request.View == watchViewPaths)
	return request, ok
}

// watch answers fs.watch: the baseline cursor for after 0, else what changed after the cursor, waiting up to
// changesWait for something. A cursor that is not the live watcher's (it was evicted, failed, the helper
// restarted, or the noise names changed) answers rescan with cursor 0, so the client refreshes everything and asks for a baseline.
func (s *Service) watch(ctx context.Context, request watchRequest) (any, string) {
	if code := contextCode(ctx); code != "" {
		return nil, code
	}
	_, path, err := LocalPath(request.Root, request.Root)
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
	key := rootKey{path, NoiseKey(request.Noise)}
	if *request.After == 0 {
		if s.isHome(path) {
			return watchAnswer(request.View, 0, false, false, false, nil), ""
		}
		entry, code := s.watcher(ctx, key, request.Noise)
		if code != "" {
			return nil, code
		}
		if entry == nil {
			return watchAnswer(request.View, 0, false, false, false, nil), ""
		}
		return watchAnswer(request.View, watchCursor(entry.epoch, entry.log.position()), false, false, true, nil), ""
	}
	epoch, position := splitWatchCursor(*request.After)
	entry := s.beginWatchPoll(key, epoch)
	if entry == nil {
		return watchAnswer(request.View, 0, true, true, true, nil), ""
	}
	defer s.endWatchPoll(entry)
	select {
	case <-entry.ready:
	default:
		return watchAnswer(request.View, 0, true, true, true, nil), ""
	}
	if entry.unwatched || epoch != entry.epoch {
		return watchAnswer(request.View, 0, true, true, true, nil), ""
	}
	wait := time.NewTimer(s.changesWait)
	defer wait.Stop()
	for {
		changes, head, rescan, wake := entry.log.read(position)
		switch {
		case rescan:
			return watchAnswer(request.View, 0, true, true, true, nil), ""
		case len(changes) > 0:
			return watchAnswer(request.View, watchCursor(entry.epoch, head), true, false, true, changes), ""
		}
		select {
		case <-ctx.Done():
			return nil, contextCode(ctx)
		case <-wait.C:
			return watchAnswer(request.View, watchCursor(entry.epoch, head), false, false, true, nil), ""
		case <-entry.gone:
			return watchAnswer(request.View, 0, true, true, true, nil), ""
		case <-wake:
		}
	}
}

// watchAnswer shapes a reply for the view. A rescan carries no detail: the client reloads everything.
func watchAnswer(view string, after uint64, changed, rescan, watching bool, changes []watchChange) any {
	if view == watchViewPaths {
		reply := pathsWatchReply{After: after, Changed: changed, Watching: watching, Rescan: rescan, Paths: []string{}}
		seen := map[string]bool{}
		for _, change := range changes {
			if !seen[change.path] {
				seen[change.path] = true
				reply.Paths = append(reply.Paths, change.path)
			}
		}
		return reply
	}
	reply := treeWatchReply{After: after, Changed: changed, Watching: watching, Rescan: rescan, Directories: []string{}}
	if rescan {
		reply.Directories = nil
		return reply
	}
	directories, invalidated, tooMany := treeDirectories(changes)
	if tooMany {
		reply.Rescan, reply.Directories = true, nil
		return reply
	}
	if directories != nil {
		reply.Directories = directories
	}
	reply.InvalidatedDirectories = invalidated
	return reply
}

// watcher returns the root's live watcher, starting one if there is none, or nil when the root cannot be
// watched. A start that fails leaves nothing behind.
func (s *Service) watcher(ctx context.Context, key rootKey, noise []string) (*watchEntry, string) {
	s.mu.Lock()
	s.expireWatchesLocked()
	if entry := s.watches[key]; entry != nil {
		entry.lastUsed = s.now()
		s.mu.Unlock()
		select {
		case <-entry.ready:
		case <-ctx.Done():
			return nil, contextCode(ctx)
		}
		if entry.unwatched {
			return nil, ""
		}
		return entry, ""
	}
	for len(s.watches) >= serviceMaxWatches {
		// A watcher with a poll in flight is in use: evicting it would send the poller a rescan, whose
		// baseline would evict the next one, and so on.
		idle := s.leastRecentIdleWatchLocked()
		if idle == (rootKey{}) {
			s.mu.Unlock()
			return nil, ""
		}
		s.removeWatchLocked(idle)
	}
	s.watchEpoch = nextWatchEpoch(s.watchEpoch)
	entry := &watchEntry{
		epoch: s.watchEpoch, log: newChangeLog(changeLogMaxEntries, changeLogMaxBytes),
		ready: make(chan struct{}), gone: make(chan struct{}), lastUsed: s.now(),
	}
	s.watches[key] = entry
	start := s.startWatch
	s.mu.Unlock()

	var stop func()
	err := errors.New("watching is not supported on this platform")
	if start != nil {
		stop, err = start(ctx, key.path, noise, s.budget, entry.log)
	}
	s.mu.Lock()
	evicted := false
	select {
	case <-entry.gone: // evicted while it started
		evicted = true
	default:
	}
	switch {
	case err != nil || evicted:
		entry.unwatched = true
		if s.watches[key] == entry {
			delete(s.watches, key)
		}
	default:
		entry.stop = stop
	}
	close(entry.ready)
	s.mu.Unlock()
	if err != nil || evicted {
		entry.goneOnce.Do(func() { close(entry.gone) })
		if err == nil {
			stop()
		}
		if code := contextCode(ctx); code != "" {
			return nil, code
		}
		return nil, ""
	}
	go s.superviseWatch(key, entry)
	return entry, ""
}

// superviseWatch ends a watcher that failed or sat idle. Lazy expiry on the next request alone would leave
// the watch, and its descriptors, running for a root nobody asks for.
func (s *Service) superviseWatch(key rootKey, entry *watchEntry) {
	ticker := time.NewTicker(s.sweepEvery)
	defer ticker.Stop()
	for {
		select {
		case <-entry.gone:
			return
		case <-entry.log.failed:
			s.mu.Lock()
			if s.watches[key] == entry {
				s.removeWatchLocked(key)
			}
			s.mu.Unlock()
			return
		case <-ticker.C:
			s.mu.Lock()
			if entry.polling == 0 && s.now().Sub(entry.lastUsed) > s.watchTTL && s.watches[key] == entry {
				s.removeWatchLocked(key)
			}
			s.mu.Unlock()
		}
	}
}

// beginWatchPoll returns the key's watcher with a poll counted, or nil. epoch is the client's cursor's: a
// client whose noise names changed ends the watcher it used, so the next one finds the budget free. Any
// other poll on that watcher rescans.
func (s *Service) beginWatchPoll(key rootKey, epoch uint64) *watchEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireWatchesLocked()
	for other, entry := range s.watches {
		if entry.epoch == epoch && other != key {
			s.removeWatchLocked(other)
		}
	}
	entry := s.watches[key]
	if entry != nil {
		entry.lastUsed = s.now()
		entry.polling++
	}
	return entry
}

func (s *Service) endWatchPoll(entry *watchEntry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	entry.polling--
	entry.lastUsed = s.now()
}

func (s *Service) expireWatchesLocked() {
	now := s.now()
	for key, entry := range s.watches {
		if entry.polling == 0 && now.Sub(entry.lastUsed) > s.watchTTL {
			s.removeWatchLocked(key)
		}
	}
}

// leastRecentIdleWatchLocked is the least recently used watcher no poll is waiting on, or the zero key if
// every one is polled.
func (s *Service) leastRecentIdleWatchLocked() rootKey {
	oldest := rootKey{}
	for key, entry := range s.watches {
		if entry.polling > 0 {
			continue
		}
		if oldest == (rootKey{}) || entry.lastUsed.Before(s.watches[oldest].lastUsed) {
			oldest = key
		}
	}
	return oldest
}

// removeWatchLocked forgets the watcher and stops its watch, which gives the budget back.
func (s *Service) removeWatchLocked(key rootKey) {
	entry := s.watches[key]
	delete(s.watches, key)
	if entry != nil {
		entry.closeLocked()
	}
}
