package remotegithub

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type cacheFixture struct {
	cache *environmentCache
	calls atomic.Int32
	now   atomic.Int64 // seconds past a fixed epoch
}

func newCacheFixture(capture func(context.Context, string) (map[string]string, error)) *cacheFixture {
	f := &cacheFixture{}
	epoch := time.Unix(1_000_000, 0)
	f.cache = newEnvironmentCache(func(ctx context.Context, root string) (map[string]string, error) {
		f.calls.Add(1)
		return capture(ctx, root)
	}, networkEnvironmentTTL)
	f.cache.now = func() time.Time { return epoch.Add(time.Duration(f.now.Load()) * time.Second) }
	return f
}

func TestEnvironmentCacheTTL(t *testing.T) {
	t.Parallel()
	f := newCacheFixture(func(context.Context, string) (map[string]string, error) {
		return map[string]string{"TOKEN": "a"}, nil
	})
	for range 2 {
		if env, err := f.cache.get(context.Background(), "/repo"); err != nil || env["TOKEN"] != "a" {
			t.Fatal(env, err)
		}
	}
	if f.calls.Load() != 1 {
		t.Fatalf("calls = %d, want 1 within the TTL", f.calls.Load())
	}
	f.now.Store(int64(networkEnvironmentTTL/time.Second) + 1)
	if _, err := f.cache.get(context.Background(), "/repo"); err != nil || f.calls.Load() != 2 {
		t.Fatalf("calls = %d, want 2 after the TTL", f.calls.Load())
	}
}

func TestEnvironmentCacheReturnsCopies(t *testing.T) {
	t.Parallel()
	f := newCacheFixture(func(context.Context, string) (map[string]string, error) {
		return map[string]string{"TOKEN": "a"}, nil
	})
	first, _ := f.cache.get(context.Background(), "/repo")
	first["TOKEN"] = "mutated"
	second, _ := f.cache.get(context.Background(), "/repo")
	if second["TOKEN"] != "a" {
		t.Fatal("caller mutation reached the cache")
	}
}

func TestEnvironmentCacheDeduplicatesInFlight(t *testing.T) {
	t.Parallel()
	release := make(chan struct{})
	f := newCacheFixture(func(context.Context, string) (map[string]string, error) {
		<-release
		return map[string]string{"TOKEN": "a"}, nil
	})
	var group sync.WaitGroup
	for range 5 {
		group.Add(1)
		go func() {
			defer group.Done()
			if env, err := f.cache.get(context.Background(), "/repo"); err != nil || env["TOKEN"] != "a" {
				t.Error(env, err)
			}
		}()
	}
	for f.calls.Load() == 0 {
		time.Sleep(2 * time.Millisecond)
	}
	close(release)
	group.Wait()
	if f.calls.Load() != 1 {
		t.Fatalf("calls = %d, want 1", f.calls.Load())
	}
}

func TestEnvironmentCacheDoesNotCacheFailures(t *testing.T) {
	t.Parallel()
	var fail atomic.Bool
	fail.Store(true)
	f := newCacheFixture(func(context.Context, string) (map[string]string, error) {
		if fail.Load() {
			return nil, errors.New("capture_failed")
		}
		return map[string]string{"TOKEN": "a"}, nil
	})
	if _, err := f.cache.get(context.Background(), "/repo"); err == nil {
		t.Fatal("expected failure")
	}
	fail.Store(false)
	if env, err := f.cache.get(context.Background(), "/repo"); err != nil || env["TOKEN"] != "a" || f.calls.Load() != 2 {
		t.Fatal("failure was cached", env, err)
	}
}

func TestEnvironmentCacheIsolatesRoots(t *testing.T) {
	t.Parallel()
	f := newCacheFixture(func(_ context.Context, root string) (map[string]string, error) {
		return map[string]string{"ROOT": root}, nil
	})
	for _, root := range []string{"/one", "/two", "/one"} {
		if env, _ := f.cache.get(context.Background(), root); env["ROOT"] != root {
			t.Fatalf("%s got %s", root, env["ROOT"])
		}
	}
	if f.calls.Load() != 2 {
		t.Fatalf("calls = %d, want one per root", f.calls.Load())
	}
}

func TestEnvironmentCacheWaiterHonoursCancellation(t *testing.T) {
	t.Parallel()
	release := make(chan struct{})
	defer close(release)
	f := newCacheFixture(func(context.Context, string) (map[string]string, error) {
		<-release
		return nil, errors.New("capture_failed")
	})
	go func() { _, _ = f.cache.get(context.Background(), "/repo") }()
	for f.calls.Load() == 0 {
		time.Sleep(2 * time.Millisecond)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := f.cache.get(ctx, "/repo"); !errors.Is(err, context.Canceled) {
		t.Fatalf("err = %v, want cancellation", err)
	}
}

func TestEnvironmentFailureCodeHasNoDetail(t *testing.T) {
	t.Parallel()
	for err, want := range map[error]string{
		context.DeadlineExceeded:            "timeout",
		context.Canceled:                    "cancelled",
		errors.New("unsupported_shell"):     "unsupported_shell",
		errors.New("/Users/someone/secret"): "capture_failed",
	} {
		if got := environmentFailureCode(err); got != want {
			t.Errorf("%v: got %s, want %s", err, got, want)
		}
	}
}
