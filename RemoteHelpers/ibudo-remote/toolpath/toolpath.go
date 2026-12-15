// Package toolpath finds executables on the user's login-shell PATH, so tools installed
// after this process started are picked up without a restart.
package toolpath

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// ErrNotFound reports that no absolute PATH entry holds the executable.
var ErrNotFound = errors.New("toolpath: not found")

// Resolver resolves executable names against a PATH that is captured lazily and
// recaptured, at most once per Throttle, when a lookup misses. Misses are never cached.
type Resolver struct {
	// Path returns the base PATH. The default asks the user's login shell.
	Path func(ctx context.Context) (string, error)
	// Now defaults to time.Now.
	Now func() time.Time
	// Throttle is the minimum time between captures that a miss may trigger. Default 30s.
	Throttle time.Duration

	mu          sync.Mutex
	base        string
	captured    bool
	lastCapture time.Time
	inflight    *capture
	hits        map[string]string
}

type capture struct {
	done chan struct{}
	path string
}

// Default is shared by the whole process.
var Default = &Resolver{}

// Resolve returns the absolute path of the first executable called name.
func Resolve(ctx context.Context, name string) (string, error) {
	return Default.Resolve(ctx, name)
}

// Lookup scans a PATH list for name. Empty and relative entries are skipped, so a
// repository's working directory can never supply the executable.
func Lookup(name, pathList string) string {
	if name == "" || strings.ContainsRune(name, filepath.Separator) {
		return ""
	}
	for _, directory := range strings.Split(pathList, string(os.PathListSeparator)) {
		if !filepath.IsAbs(directory) {
			continue
		}
		if path := filepath.Join(directory, name); executable(path) {
			return path
		}
	}
	return ""
}

func executable(path string) bool {
	info, err := os.Stat(path)
	return err == nil && info.Mode().IsRegular() && info.Mode()&0111 != 0
}

func (r *Resolver) Resolve(ctx context.Context, name string) (string, error) {
	r.mu.Lock()
	hit := r.hits[name]
	r.mu.Unlock()
	if hit != "" {
		if executable(hit) {
			return hit, nil
		}
		r.Invalidate(name)
	}
	base, err := r.pathList(ctx, false)
	if err != nil {
		return "", err
	}
	if path := r.found(name, base); path != "" {
		return path, nil
	}
	base, err = r.pathList(ctx, true)
	if err != nil {
		return "", err
	}
	if path := r.found(name, base); path != "" {
		return path, nil
	}
	return "", ErrNotFound
}

// Refresh recaptures the base PATH unless the last capture is younger than Throttle, for
// callers that found a lookup's hit unusable and want directories added since to count.
func (r *Resolver) Refresh(ctx context.Context) {
	_, _ = r.pathList(ctx, true)
}

// Invalidate forgets the cached location of name.
func (r *Resolver) Invalidate(name string) {
	r.mu.Lock()
	delete(r.hits, name)
	r.mu.Unlock()
}

func (r *Resolver) found(name, base string) string {
	path := Lookup(name, base)
	if path == "" {
		return ""
	}
	r.mu.Lock()
	if r.hits == nil {
		r.hits = map[string]string{}
	}
	r.hits[name] = path
	r.mu.Unlock()
	return path
}

// pathList returns the base PATH, capturing it on first use. With recapture set it
// captures again unless the last capture is younger than Throttle; that case returns
// the stored PATH, which the caller has just scanned, so it reports a miss.
func (r *Resolver) pathList(ctx context.Context, recapture bool) (string, error) {
	r.mu.Lock()
	flight := r.inflight
	if flight == nil {
		if r.captured && (!recapture || r.now().Sub(r.lastCapture) < r.throttle()) {
			base := r.base
			r.mu.Unlock()
			return base, nil
		}
		flight = &capture{done: make(chan struct{})}
		r.inflight = flight
		// The capture outlives the caller that started it, so others can still use it.
		go r.capture(context.WithoutCancel(ctx), flight)
	}
	r.mu.Unlock()
	select {
	case <-flight.done:
		return flight.path, nil
	case <-ctx.Done():
		return "", ctx.Err()
	}
}

func (r *Resolver) capture(ctx context.Context, flight *capture) {
	source := r.Path
	if source == nil {
		source = loginShellPath
	}
	path, err := source(ctx)
	if err != nil || path == "" {
		path = fallbackPath(ctx)
	}
	r.mu.Lock()
	flight.path, r.base, r.captured, r.lastCapture, r.inflight = path, path, true, r.now(), nil
	r.mu.Unlock()
	close(flight.done)
}

func (r *Resolver) now() time.Time {
	if r.Now != nil {
		return r.Now()
	}
	return time.Now()
}

func (r *Resolver) throttle() time.Duration {
	if r.Throttle > 0 {
		return r.Throttle
	}
	return 30 * time.Second
}
