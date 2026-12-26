package remotegithub

import (
	"context"
	"maps"
	"sync"
	"time"

	"ibudo-remote/internal/remotegit"
)

const (
	readContextTTL      = 30 * time.Second
	maximumReadContexts = 16
)

// readContext is what consecutive reads of one checkout share: the owner environment,
// the tokens resolved from it, one HTTP transport (so reads reuse a TLS connection) and
// the remotes. One pull-request panel load issues several reads, and each used to spend a
// login-shell capture, several git processes and a TLS handshake on this.
type readContext struct {
	w       *workflow
	remotes map[string]remotegit.GitHubRepository
	base    remotegit.GitHubRepository
	expires time.Time
	ready   chan struct{} // closed once loading finished, successfully or not
}

type readCache struct {
	mu      sync.Mutex
	entries map[string]*readContext
	ttl     time.Duration
	now     func() time.Time
}

func newReadCache() *readCache {
	return &readCache{entries: map[string]*readContext{}, ttl: readContextTTL, now: time.Now}
}

// The checkout binding is validated by the caller on every read, so a rebound checkout
// never reaches a stale entry. The key still names both parts so entries never cross
// checkouts.
func readKey(request ReadRequest) string { return request.Root + "\x00" + request.Repository }

// readContext returns the shared context for the request's checkout, loading it once even
// for concurrent reads. Failures are never cached. Entries live for readContextTTL, which
// bounds how long an environment or remote change goes unseen; reads that fail because of
// such a change evict the entry at once (see evictStale), and asking for the repository
// updates its remotes (see currentContext).
func (s *Service) readContext(ctx context.Context, request ReadRequest) (*readContext, string) {
	key := readKey(request)
	c := s.reads
	for {
		c.mu.Lock()
		entry := c.entries[key]
		switch {
		case entry == nil:
			c.evictLocked()
			entry = &readContext{ready: make(chan struct{})}
			c.entries[key] = entry
			c.mu.Unlock()
			return s.loadReadContext(ctx, key, request, entry)
		case !entry.isReady():
			wait := entry.ready
			c.mu.Unlock()
			select {
			case <-wait:
			case <-ctx.Done():
				return nil, contextFailure(ctx)
			}
		case !c.now().Before(entry.expires):
			c.dropLocked(key, entry)
			c.mu.Unlock()
		default:
			c.mu.Unlock()
			return entry, ""
		}
	}
}

// currentContext returns the shared context with the remotes as they are now, for the read
// that asks which repository the checkout belongs to. The login and connection stay shared.
func (s *Service) currentContext(ctx context.Context, request ReadRequest) (*readContext, string) {
	key, c := readKey(request), s.reads
	c.mu.Lock()
	_, isHeld := c.entries[key]
	c.mu.Unlock()
	held, code := s.readContext(ctx, request)
	if code != "" || !isHeld {
		return held, code
	}
	remotes, base, code := s.readRepositories(ctx, held.w)
	if code != "" {
		s.evictStale(ctx, request, held, code)
		return nil, code
	}
	if base == held.base && maps.Equal(remotes, held.remotes) {
		return held, ""
	}
	// Other reads may still be using held, so it is replaced and not changed.
	current := &readContext{w: held.w, remotes: remotes, base: base, expires: held.expires, ready: held.ready}
	c.mu.Lock()
	if c.entries[key] == held {
		c.entries[key] = current
	}
	c.mu.Unlock()
	return current, ""
}

func (e *readContext) isReady() bool {
	select {
	case <-e.ready:
		return true
	default:
		return false
	}
}

func (s *Service) loadReadContext(ctx context.Context, key string, request ReadRequest, entry *readContext) (*readContext, string) {
	c := s.reads
	fail := func(code string) (*readContext, string) {
		c.mu.Lock()
		c.dropLocked(key, entry)
		c.mu.Unlock()
		close(entry.ready)
		return nil, code
	}
	env, err := s.ownerEnvironment(ctx, request.Root)
	if err != nil {
		return fail("environmentUnavailable")
	}
	w := &workflow{root: request.Root, repository: request.Repository, environment: env, tokens: map[string]string{}}
	remotes, base, code := s.readRepositories(ctx, w)
	if code != "" {
		w.closeConnections()
		return fail(code)
	}
	c.mu.Lock()
	entry.w, entry.remotes, entry.base = w, remotes, base
	entry.expires = c.now().Add(c.ttl)
	c.mu.Unlock()
	close(entry.ready)
	return entry, ""
}

// evictStale drops the entry after a failure that a changed environment, token or remote
// could cause, so the next read starts from fresh inputs. A read that was cancelled or ran out
// of time says nothing about them.
func (s *Service) evictStale(ctx context.Context, request ReadRequest, entry *readContext, code string) {
	if ctx.Err() != nil {
		return
	}
	switch code {
	case "authenticationRequired", "credentialExecutableMissing", "unsupportedNetworkConfiguration",
		"environmentUnavailable", "repositoryUnresolved", "repositoryAmbiguous":
		c := s.reads
		c.mu.Lock()
		c.dropLocked(readKey(request), entry)
		c.mu.Unlock()
		s.network.invalidate(request.Root)
	}
}

// dropLocked removes entry if it is still the one stored under key and closes its idle
// connections. Requests already using the transport finish normally.
func (c *readCache) dropLocked(key string, entry *readContext) {
	if c.entries[key] == entry {
		delete(c.entries, key)
	}
	if entry.w != nil {
		entry.w.closeConnections()
	}
}

// evictLocked makes room for one more entry: expired ones go first, then the oldest.
func (c *readCache) evictLocked() {
	var oldestKey string
	var oldest *readContext
	for key, entry := range c.entries {
		if !entry.isReady() {
			continue
		}
		if !c.now().Before(entry.expires) {
			c.dropLocked(key, entry)
			continue
		}
		if oldest == nil || entry.expires.Before(oldest.expires) {
			oldestKey, oldest = key, entry
		}
	}
	if len(c.entries) >= maximumReadContexts && oldest != nil {
		c.dropLocked(oldestKey, oldest)
	}
}

// dropWorkflow evicts the entries built on w, after a failure that its environment, token
// or remotes could cause.
func (c *readCache) dropWorkflow(w *workflow) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for key, entry := range c.entries {
		if entry.w == w {
			c.dropLocked(key, entry)
		}
	}
}

func (c *readCache) closeAll() {
	c.mu.Lock()
	defer c.mu.Unlock()
	for key, entry := range c.entries {
		c.dropLocked(key, entry)
	}
}
