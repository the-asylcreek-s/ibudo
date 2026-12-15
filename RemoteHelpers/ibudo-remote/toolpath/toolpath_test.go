package toolpath

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func writeTool(t *testing.T, directory, name string) string {
	t.Helper()
	path := filepath.Join(directory, name)
	if err := os.WriteFile(path, []byte("#!/bin/sh\n"), 0700); err != nil {
		t.Fatal(err)
	}
	return path
}

type fixture struct {
	resolver *Resolver
	captures atomic.Int32
	now      atomic.Int64 // seconds past a fixed origin
	path     atomic.Value // string
}

func newFixture(base string) *fixture {
	f := &fixture{}
	f.path.Store(base)
	f.resolver = &Resolver{
		Path: func(context.Context) (string, error) {
			f.captures.Add(1)
			return f.path.Load().(string), nil
		},
		Now:      func() time.Time { return time.Unix(1_000_000+f.now.Load(), 0) },
		Throttle: 30 * time.Second,
	}
	return f
}

func TestLookupSkipsEmptyAndRelativeEntries(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	writeTool(t, directory, "git")
	cwd, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	// Name resolved against the working directory would be found by a naive lookup.
	writeTool(t, cwd, "toolpath-cwd-probe")
	t.Cleanup(func() { os.Remove(filepath.Join(cwd, "toolpath-cwd-probe")) })
	for _, list := range []string{"", ".", ":", ":/missing", "relative/bin", "./bin", "bin:"} {
		if got := Lookup("toolpath-cwd-probe", list); got != "" {
			t.Errorf("Lookup in %q = %q", list, got)
		}
	}
	if got := Lookup("git", "."+string(os.PathListSeparator)+directory); got != filepath.Join(directory, "git") {
		t.Fatalf("absolute entry after a relative one: %q", got)
	}
}

func TestLookupRequiresExecutableFile(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	if err := os.WriteFile(filepath.Join(directory, "plain"), nil, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(directory, "folder"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"plain", "folder", "missing", "", "../plain", "a/b"} {
		if got := Lookup(name, directory); got != "" {
			t.Errorf("Lookup(%q) = %q", name, got)
		}
	}
}

func TestNewPathDirectoryNeedsRecaptureAfterThrottle(t *testing.T) {
	t.Parallel()
	f := newFixture(t.TempDir())
	if _, err := f.resolver.Resolve(context.Background(), "git"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("empty dir: %v", err)
	}
	// The login shell would now report a directory the first capture did not have.
	installed := t.TempDir()
	want := writeTool(t, installed, "git")
	f.path.Store(installed)
	f.now.Store(5)
	if _, err := f.resolver.Resolve(context.Background(), "git"); !errors.Is(err, ErrNotFound) {
		t.Fatalf("within throttle: %v", err)
	}
	if f.captures.Load() != 1 {
		t.Fatalf("captures = %d, want 1", f.captures.Load())
	}
	f.now.Store(31)
	got, err := f.resolver.Resolve(context.Background(), "git")
	if err != nil || got != want || f.captures.Load() != 2 {
		t.Fatalf("after throttle: %q %v captures=%d", got, err, f.captures.Load())
	}
}

func TestBinaryAddedToKnownDirectoryNeedsNoRecapture(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	f := newFixture(directory)
	if _, err := f.resolver.Resolve(context.Background(), "other"); !errors.Is(err, ErrNotFound) {
		t.Fatal(err)
	}
	want := writeTool(t, directory, "git")
	got, err := f.resolver.Resolve(context.Background(), "git")
	if err != nil || got != want || f.captures.Load() != 1 {
		t.Fatalf("%q %v captures=%d", got, err, f.captures.Load())
	}
}

func TestDeletedHitResolvesAgain(t *testing.T) {
	t.Parallel()
	first, second := t.TempDir(), t.TempDir()
	f := newFixture(first + ":" + second)
	path := writeTool(t, first, "git")
	if got, err := f.resolver.Resolve(context.Background(), "git"); err != nil || got != path {
		t.Fatalf("%q %v", got, err)
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	want := writeTool(t, second, "git")
	if got, err := f.resolver.Resolve(context.Background(), "git"); err != nil || got != want {
		t.Fatalf("after delete: %q %v", got, err)
	}
}

func TestInvalidateDropsHit(t *testing.T) {
	t.Parallel()
	first, second := t.TempDir(), t.TempDir()
	f := newFixture(first + ":" + second)
	writeTool(t, first, "git")
	want := writeTool(t, second, "git")
	if _, err := f.resolver.Resolve(context.Background(), "git"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(filepath.Join(first, "git")); err != nil {
		t.Fatal(err)
	}
	f.resolver.Invalidate("git")
	if got, err := f.resolver.Resolve(context.Background(), "git"); err != nil || got != want {
		t.Fatalf("%q %v", got, err)
	}
}

func TestConcurrentFirstCaptureRunsOnce(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	writeTool(t, directory, "git")
	release := make(chan struct{})
	var calls atomic.Int32
	resolver := &Resolver{Path: func(context.Context) (string, error) {
		calls.Add(1)
		<-release
		return directory, nil
	}}
	var group sync.WaitGroup
	errs := make(chan error, 8)
	for range 8 {
		group.Add(1)
		go func() {
			defer group.Done()
			if _, err := resolver.Resolve(context.Background(), "git"); err != nil {
				errs <- err
			}
		}()
	}
	for calls.Load() == 0 {
		time.Sleep(time.Millisecond)
	}
	close(release)
	group.Wait()
	close(errs)
	for err := range errs {
		t.Error(err)
	}
	if calls.Load() != 1 {
		t.Fatalf("capture ran %d times", calls.Load())
	}
}

func TestWaiterHonoursItsOwnContext(t *testing.T) {
	t.Parallel()
	directory := t.TempDir()
	writeTool(t, directory, "git")
	release := make(chan struct{})
	resolver := &Resolver{Path: func(context.Context) (string, error) {
		<-release
		return directory, nil
	}}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Millisecond)
	defer cancel()
	if _, err := resolver.Resolve(ctx, "git"); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("got %v", err)
	}
	close(release)
	// The abandoned capture still completes for the next caller.
	if _, err := resolver.Resolve(context.Background(), "git"); err != nil {
		t.Fatal(err)
	}
}

func TestMissesWithinThrottleRecaptureOnce(t *testing.T) {
	t.Parallel()
	f := newFixture(t.TempDir())
	ctx := context.Background()
	f.resolver.Resolve(ctx, "git")
	f.now.Store(31)
	f.resolver.Resolve(ctx, "git")
	f.resolver.Resolve(ctx, "git")
	f.now.Store(40)
	f.resolver.Resolve(ctx, "git")
	if f.captures.Load() != 2 {
		t.Fatalf("captures = %d, want 2", f.captures.Load())
	}
}

func TestFailedCaptureFallsBackToProcessPath(t *testing.T) {
	t.Parallel()
	var calls atomic.Int32
	resolver := &Resolver{Path: func(context.Context) (string, error) {
		calls.Add(1)
		return "", errors.New("no shell")
	}}
	got, err := resolver.Resolve(context.Background(), "sh")
	if err != nil || !filepath.IsAbs(got) || filepath.Base(got) != "sh" {
		t.Fatalf("%q %v", got, err)
	}
	if calls.Load() != 1 {
		t.Fatalf("calls = %d", calls.Load())
	}
}

func TestParseMarkedSurvivesShellNoise(t *testing.T) {
	t.Parallel()
	for name, test := range map[string]struct {
		output string
		want   string
		ok     bool
	}{
		"clean":      {"\x00IBUDO_PATH\x00/a:/b\x00", "/a:/b", true},
		"banner":     {"welcome\r\nmotd\n\x00IBUDO_PATH\x00/a:/b\x00trailing\n", "/a:/b", true},
		"escape":     {"\x1b]0;title\x07\x00IBUDO_PATH\x00/usr/bin\x00\x1b[0m", "/usr/bin", true},
		"no marker":  {"/usr/bin\n", "", false},
		"unfinished": {"\x00IBUDO_PATH\x00/a:/b", "", false},
		"empty":      {"\x00IBUDO_PATH\x00\x00", "", false},
		"newline in": {"x\x00IBUDO_PATH\x00/a\n:/b\x00", "/a\n:/b", true},
	} {
		got, ok := parseMarked([]byte(test.output))
		if got != test.want || ok != test.ok {
			t.Errorf("%s: %q %v", name, got, ok)
		}
	}
}

func TestLimitedBufferKeepsPrefix(t *testing.T) {
	t.Parallel()
	buffer := &limitedBuffer{limit: 4}
	for _, chunk := range []string{"ab", "cdef", "gh"} {
		if n, err := buffer.Write([]byte(chunk)); n != len(chunk) || err != nil {
			t.Fatal(n, err)
		}
	}
	if got := buffer.String(); got != "abcd" {
		t.Fatal(got)
	}
	if strings.Contains(buffer.String(), "e") {
		t.Fatal("overflow kept")
	}
}

func TestJoinPathsKeepsShellOrderAndAppendsNewEntries(t *testing.T) {
	t.Parallel()
	if got, want := joinPaths("/a:/b", "/b:/c::/a"), "/a:/b:/c"; got != want {
		t.Fatalf("joinPaths = %q, want %q", got, want)
	}
}
