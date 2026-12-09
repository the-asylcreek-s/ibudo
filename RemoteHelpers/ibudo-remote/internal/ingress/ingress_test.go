package ingress

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"
)

func TestCreateOwnerOnlyAndCloseRemovesGeneration(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-ingress-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	entry, err := Create(base)
	if err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(entry.Directory)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0700 {
		t.Fatalf("directory mode %o", info.Mode().Perm())
	}
	socket, err := os.Lstat(entry.Path)
	if err != nil {
		t.Fatal(err)
	}
	if socket.Mode()&os.ModeSocket == 0 || socket.Mode().Perm() != 0600 {
		t.Fatalf("socket mode %v", socket.Mode())
	}
	if err := entry.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Lstat(entry.Directory); !os.IsNotExist(err) {
		t.Fatalf("generation remains: %v", err)
	}
}

func TestCleanupOnlyRemovesConfirmedInactiveSocketErrors(t *testing.T) {
	tests := []struct {
		name       string
		probeError error
		removed    int
	}{
		{"connection refused", syscall.ECONNREFUSED, 1},
		{"timeout", &timeoutError{}, 0},
		{"resource exhaustion", syscall.EAGAIN, 0},
		{"permission", syscall.EACCES, 0},
		{"unknown", errors.New("unknown"), 0},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			base, err := os.MkdirTemp("/tmp", "ibudo-probe-test-")
			if err != nil {
				t.Fatal(err)
			}
			defer os.RemoveAll(base)
			directory := filepath.Join(base, "ibudo-ingress-eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")
			if err := os.Mkdir(directory, 0700); err != nil {
				t.Fatal(err)
			}
			makeStaleSocket(t, filepath.Join(directory, socketName))
			removed, err := cleanupStaleWithProbe(base, 8, time.Minute, func(string) error { return test.probeError })
			if err != nil || removed != test.removed {
				t.Fatalf("removed=%d err=%v", removed, err)
			}
			_, statError := os.Lstat(directory)
			if (test.removed == 1) != os.IsNotExist(statError) {
				t.Fatalf("directory state err=%v", statError)
			}
		})
	}
}

type timeoutError struct{}

func (*timeoutError) Error() string   { return "timeout" }
func (*timeoutError) Timeout() bool   { return true }
func (*timeoutError) Temporary() bool { return true }

func TestListenRefusesStalePath(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "ibudo-ingress-00000000000000000000000000000000")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "remote-tool-v1.sock")
	if err := os.WriteFile(path, []byte("stale"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := listen(path); err == nil {
		t.Fatal("stale pathname reused")
	}
}

// cleanupBase returns a short directory: unix socket paths are limited to 104 bytes on macOS.
func cleanupBase(t *testing.T) string {
	t.Helper()
	base, err := os.MkdirTemp("/tmp", "ibudo-cl-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(base) })
	return base
}

func ingressName(i int) string { return fmt.Sprintf("ibudo-ingress-%032x", i) }

func makeStaleDirectory(t *testing.T, base string, i int) string {
	t.Helper()
	directory := filepath.Join(base, ingressName(i))
	if err := os.Mkdir(directory, 0700); err != nil {
		t.Fatal(err)
	}
	makeStaleSocket(t, filepath.Join(directory, socketName))
	return directory
}

func makeEmptyDirectory(t *testing.T, base string, i int, mode os.FileMode, age time.Duration) string {
	t.Helper()
	directory := filepath.Join(base, ingressName(i))
	if err := os.Mkdir(directory, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(directory, mode); err != nil {
		t.Fatal(err)
	}
	then := time.Now().Add(-age)
	if err := os.Chtimes(directory, then, then); err != nil {
		t.Fatal(err)
	}
	return directory
}

func countingProbe(result func(call int) error) (func(string) error, *int) {
	calls := 0
	return func(string) error {
		calls++
		return result(calls)
	}, &calls
}

func refused(int) error { return syscall.ECONNREFUSED }

func TestCleanupOnlyRecognizedStaleEntriesAndIsBounded(t *testing.T) {
	t.Parallel()
	base := cleanupBase(t)
	for i := 0; i < 10; i++ {
		makeStaleDirectory(t, base, i)
	}
	if err := os.Mkdir(filepath.Join(base, "unrelated"), 0700); err != nil {
		t.Fatal(err)
	}
	probe, probes := countingProbe(refused)
	removed, err := cleanupStaleWithProbe(base, 8, time.Minute, probe)
	if err != nil || removed != 8 || *probes != 8 {
		t.Fatalf("removed=%d probes=%d err=%v", removed, *probes, err)
	}
	if _, err := os.Stat(filepath.Join(base, "unrelated")); err != nil {
		t.Fatal("removed unrelated entry")
	}
}

func TestCleanupSkippedDirectoriesDoNotUseTheLimit(t *testing.T) {
	t.Parallel()
	base := cleanupBase(t)
	for i := 0; i < 8; i++ {
		directory := filepath.Join(base, ingressName(i))
		if err := os.Mkdir(directory, 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(directory, "other"), []byte("x"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	dead := makeStaleDirectory(t, base, 8)
	probe, probes := countingProbe(refused)
	removed, err := cleanupStaleWithProbe(base, 8, time.Minute, probe)
	if err != nil || removed != 1 || *probes != 1 {
		t.Fatalf("removed=%d probes=%d err=%v", removed, *probes, err)
	}
	if _, err := os.Lstat(dead); !os.IsNotExist(err) {
		t.Fatalf("dead directory remains: %v", err)
	}
}

func TestCleanupReachesDeadDirectoryBehindLiveOnes(t *testing.T) {
	t.Parallel()
	base := cleanupBase(t)
	for i := 0; i < 8; i++ {
		makeStaleDirectory(t, base, i)
	}
	dead := makeStaleDirectory(t, base, 8)
	probe, probes := countingProbe(func(call int) error {
		if call <= 8 {
			return nil // live
		}
		return syscall.ECONNREFUSED
	})
	removed, err := cleanupStaleWithProbe(base, MaxCleanupProbes, time.Minute, probe)
	if err != nil || removed != 1 || *probes != 9 {
		t.Fatalf("removed=%d probes=%d err=%v", removed, *probes, err)
	}
	if _, err := os.Lstat(dead); !os.IsNotExist(err) {
		t.Fatalf("dead directory remains: %v", err)
	}
}

func TestCleanupRejectsLimitAboveMaximum(t *testing.T) {
	t.Parallel()
	if _, err := CleanupStale(cleanupBase(t), MaxCleanupProbes+1); err == nil {
		t.Fatal("limit above maximum accepted")
	}
}

func TestCleanupRemovesOnlyOldEmptyDirectories(t *testing.T) {
	t.Parallel()
	base := cleanupBase(t)
	old := makeEmptyDirectory(t, base, 0, 0700, 2*time.Minute)
	fresh := makeEmptyDirectory(t, base, 1, 0700, 0)
	oldInsecure := makeEmptyDirectory(t, base, 2, 0755, 2*time.Minute)
	probe, probes := countingProbe(refused)
	removed, err := cleanupStaleWithProbe(base, 8, time.Minute, probe)
	if err != nil || removed != 1 || *probes != 0 {
		t.Fatalf("removed=%d probes=%d err=%v", removed, *probes, err)
	}
	if _, err := os.Lstat(old); !os.IsNotExist(err) {
		t.Fatalf("old empty directory remains: %v", err)
	}
	for _, kept := range []string{fresh, oldInsecure} {
		if _, err := os.Lstat(kept); err != nil {
			t.Fatalf("removed %s: %v", kept, err)
		}
	}
}

func makeStaleSocket(t *testing.T, path string) {
	t.Helper()
	listener, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	listener.SetUnlinkOnClose(false)
	if err := os.Chmod(path, 0600); err != nil {
		t.Fatal(err)
	}
	if err := listener.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestCleanupSkipsActiveUnexpectedAndSymlinkEntries(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-cleanup-test-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	activeDirectory := filepath.Join(base, "ibudo-ingress-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
	if err := os.Mkdir(activeDirectory, 0700); err != nil {
		t.Fatal(err)
	}
	active, err := net.ListenUnix("unix", &net.UnixAddr{Name: filepath.Join(activeDirectory, socketName), Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	defer active.Close()
	unexpected := filepath.Join(base, "ibudo-ingress-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
	if err := os.Mkdir(unexpected, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(unexpected, "other"), []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	outside := t.TempDir()
	if err := os.Symlink(outside, filepath.Join(base, "ibudo-ingress-cccccccccccccccccccccccccccccccc")); err != nil {
		t.Fatal(err)
	}
	removed, err := CleanupStale(base, 8)
	if err != nil || removed != 0 {
		t.Fatalf("removed=%d err=%v", removed, err)
	}
	for _, path := range []string{activeDirectory, unexpected, outside} {
		if _, err := os.Lstat(path); err != nil {
			t.Fatalf("removed %s: %v", path, err)
		}
	}
}

var _ net.Listener
