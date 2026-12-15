package remotefs

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"sync"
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
)

// Service executes the filesystem channel's requests: the index methods itself, and every other
// method as ExecuteContext does. It holds one Index per root a client asked for, least recently used
// out first. Nothing watches, so a client refreshes an index to bring it up to date.
type Service struct {
	options  IndexOptions
	home     string // where an index is scanned once and not kept; empty means the user's home folder
	maxRoots int
	idleTTL  time.Duration
	now      func() time.Time

	mu      sync.Mutex
	entries map[string]*serviceEntry
	pages   map[string]*pageSet
	next    uint64
}

type serviceEntry struct {
	index    *Index
	ready    chan struct{} // closed once the first scan has finished or failed
	failure  string        // set before ready closes
	lastUsed time.Time
}

type pageSet struct {
	root    string
	pages   [][]byte
	expires time.Time
}

func NewService(options IndexOptions) *Service {
	return &Service{
		options: options, maxRoots: serviceMaxRoots, idleTTL: serviceIdleTTL, now: time.Now,
		entries: map[string]*serviceEntry{}, pages: map[string]*pageSet{},
	}
}

type indexRequest struct {
	Method     string  `json:"method"`
	Root       string  `json:"root"`
	Token      string  `json:"token"`
	Page       *int    `json:"page"`
	Generation string  `json:"generation"`
	Cursor     *uint64 `json:"cursor"`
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
	if json.Unmarshal(payload, &head) != nil || !strings.HasPrefix(head.Method, "fs.index.") {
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
		value, code = s.open(ctx, request.Root)
	case "fs.index.page":
		return s.page(request)
	case "fs.index.refresh":
		value, code = s.refresh(ctx, request)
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
	switch request.Method {
	case "fs.index.open":
		return request, request.Token == "" && request.Page == nil && request.Generation == "" && request.Cursor == nil
	case "fs.index.page":
		return request, request.Token != "" && request.Page != nil && *request.Page >= 0 &&
			request.Generation == "" && request.Cursor == nil
	case "fs.index.refresh":
		return request, request.Generation != "" && request.Cursor != nil && request.Token == "" && request.Page == nil
	}
	return request, true // reported as unsupported
}

func (s *Service) open(ctx context.Context, root string) (any, string) {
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
	if s.isHome(path) {
		index, code := NewIndex(path, s.options)
		if code != "" {
			return nil, code
		}
		if err := index.Build(ctx); err != nil {
			return nil, scanCode(ctx, err)
		}
		return s.opened(root, index.Snapshot())
	}
	entry, created, code := s.acquire(path)
	if code != "" {
		return nil, code
	}
	if created {
		err := entry.index.Build(ctx)
		if err != nil {
			entry.failure = scanCode(ctx, err)
			s.drop(path, entry)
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
		// Nothing watches the root, so a reopened index must look at the disk again.
		if err := entry.index.Rebuild(ctx); err != nil {
			return nil, scanCode(ctx, err)
		}
	}
	return s.opened(root, entry.index.Snapshot())
}

func (s *Service) opened(root string, snapshot IndexSnapshot) (any, string) {
	token, pages, code := s.storePages(root, snapshot.Records)
	if code != "" {
		return nil, code
	}
	return indexOpened{
		Generation: snapshot.Generation, Cursor: snapshot.Cursor, Token: token, Pages: pages,
		Total: len(snapshot.Records), Limited: nonNilStrings(snapshot.Limited), Skipped: snapshot.Skipped,
		Depth: snapshot.Depth, Elapsed: snapshot.Elapsed.Milliseconds(),
	}, ""
}

// refresh rescans the root and returns what changed after the cursor. It answers reset, without
// scanning, when the generation is not the current one (the index was evicted, or the helper
// restarted), or when the cursor cannot be continued.
func (s *Service) refresh(ctx context.Context, request indexRequest) (any, string) {
	reset := indexRefreshed{Reset: true, Upserts: []IndexRecord{}, Removes: []string{}, Limited: []string{}}
	_, path, err := LocalPath(request.Root, request.Root)
	if err != nil {
		return nil, errorCode(err)
	}
	entry := s.hold(path)
	if entry == nil {
		return reset, ""
	}
	select {
	case <-entry.ready:
	default:
		return reset, ""
	}
	if entry.failure != "" || entry.index.Generation() != request.Generation {
		return reset, ""
	}
	if err := entry.index.Rebuild(ctx); err != nil {
		return nil, scanCode(ctx, err)
	}
	delta, _ := entry.index.Since(*request.Cursor)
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
	// Long names can make a delta of few entries too big to send: a fresh snapshot pages instead.
	if encoded, err := json.Marshal(reply); err != nil || len(encoded) > servicePageBytes {
		reply = indexRefreshed{
			Generation: delta.Generation, Cursor: delta.Cursor, Reset: true,
			Upserts: []IndexRecord{}, Removes: []string{}, Limited: reply.Limited,
		}
	}
	return reply, ""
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

// acquire returns the root's entry, starting one if there is none. The caller that gets created
// builds the index and closes ready.
func (s *Service) acquire(path string) (entry *serviceEntry, created bool, code string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireLocked()
	if entry := s.entries[path]; entry != nil {
		entry.lastUsed = s.now()
		return entry, false, ""
	}
	index, code := NewIndex(path, s.options)
	if code != "" {
		return nil, false, code
	}
	for len(s.entries) >= s.maxRoots {
		s.evictLocked(s.leastRecentLocked())
	}
	entry = &serviceEntry{index: index, ready: make(chan struct{}), lastUsed: s.now()}
	s.entries[path] = entry
	return entry, true, ""
}

// hold returns the root's entry if it is kept, and counts the request as use.
func (s *Service) hold(path string) *serviceEntry {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.expireLocked()
	entry := s.entries[path]
	if entry != nil {
		entry.lastUsed = s.now()
	}
	return entry
}

func (s *Service) drop(path string, entry *serviceEntry) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.entries[path] == entry {
		delete(s.entries, path)
	}
}

func (s *Service) expireLocked() {
	now := s.now()
	for path, entry := range s.entries {
		if now.Sub(entry.lastUsed) > s.idleTTL {
			delete(s.entries, path)
		}
	}
}

func (s *Service) leastRecentLocked() string {
	oldest := ""
	for path, entry := range s.entries {
		if oldest == "" || entry.lastUsed.Before(s.entries[oldest].lastUsed) {
			oldest = path
		}
	}
	return oldest
}

func (s *Service) evictLocked(path string) { delete(s.entries, path) }

func (s *Service) isHome(path string) bool {
	home := s.home
	if home == "" {
		var err error
		if home, err = os.UserHomeDir(); err != nil {
			return false
		}
	}
	_, resolved, err := LocalPath(home, home)
	return err == nil && resolved == path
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
