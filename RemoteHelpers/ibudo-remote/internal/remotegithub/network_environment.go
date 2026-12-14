package remotegithub

import (
	"context"
	"errors"
	"sync"
	"time"
)

const (
	networkEnvironmentTTL     = 30 * time.Second
	networkEnvironmentTimeout = 15 * time.Second
)

// NetworkEnvironment captures the owner's repository shell environment for
// network git commands. Captures are cached briefly per root because one
// action can run several commands. Errors carry a fixed code only.
func (s *Service) NetworkEnvironment(ctx context.Context, root string) (map[string]string, error) {
	return s.network.get(ctx, root)
}

func (s *Service) captureNetworkEnvironment(ctx context.Context, root string) (map[string]string, error) {
	ctx, cancel := context.WithTimeout(ctx, networkEnvironmentTimeout)
	defer cancel()
	env, err := s.captureOwnerEnvironment(ctx, root)
	if err != nil {
		return nil, errors.New(environmentFailureCode(err))
	}
	return env, nil
}

// environmentFailureCode maps a capture error to a code that is safe to log.
func environmentFailureCode(err error) string {
	switch {
	case errors.Is(err, context.DeadlineExceeded):
		return "timeout"
	case errors.Is(err, context.Canceled):
		return "cancelled"
	}
	switch err.Error() {
	case "process_failed", "too_large", "capture_failed", "account_shell", "unsupported_shell", "invalid_environment", "unsupported_host":
		return err.Error()
	}
	return "capture_failed"
}

type environmentEntry struct {
	values   map[string]string
	expires  time.Time
	inFlight chan struct{} // non-nil while a capture runs
}

// environmentCache keeps successful captures for ttl and shares one in-flight
// capture per root. Failures are never cached.
type environmentCache struct {
	capture func(context.Context, string) (map[string]string, error)
	ttl     time.Duration
	now     func() time.Time
	mu      sync.Mutex
	entries map[string]*environmentEntry
}

func newEnvironmentCache(capture func(context.Context, string) (map[string]string, error), ttl time.Duration) *environmentCache {
	return &environmentCache{capture: capture, ttl: ttl, now: time.Now, entries: map[string]*environmentEntry{}}
}

func (c *environmentCache) get(ctx context.Context, root string) (map[string]string, error) {
	for {
		c.mu.Lock()
		entry := c.entries[root]
		if entry == nil {
			for key, other := range c.entries {
				if other.inFlight == nil && !c.now().Before(other.expires) {
					delete(c.entries, key)
				}
			}
			entry = &environmentEntry{inFlight: make(chan struct{})}
			c.entries[root] = entry
			c.mu.Unlock()
			return c.lead(ctx, root, entry)
		}
		if entry.inFlight == nil {
			if c.now().Before(entry.expires) {
				values := copyEnvironment(entry.values)
				c.mu.Unlock()
				return values, nil
			}
			delete(c.entries, root)
			c.mu.Unlock()
			continue
		}
		wait := entry.inFlight
		c.mu.Unlock()
		select {
		case <-wait:
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
}

// invalidate drops a stored capture for root. A capture in flight finishes for its callers
// but is not kept.
func (c *environmentCache) invalidate(root string) {
	c.mu.Lock()
	defer c.mu.Unlock()
	delete(c.entries, root)
}

func (c *environmentCache) clear() {
	c.mu.Lock()
	defer c.mu.Unlock()
	clear(c.entries)
}

func (c *environmentCache) lead(ctx context.Context, root string, entry *environmentEntry) (map[string]string, error) {
	values, err := c.capture(ctx, root)
	c.mu.Lock()
	defer c.mu.Unlock()
	done := entry.inFlight
	entry.inFlight = nil
	if err != nil {
		if c.entries[root] == entry {
			delete(c.entries, root)
		}
	} else if c.entries[root] == entry {
		entry.values, entry.expires = copyEnvironment(values), c.now().Add(c.ttl)
	}
	close(done)
	return values, err
}
