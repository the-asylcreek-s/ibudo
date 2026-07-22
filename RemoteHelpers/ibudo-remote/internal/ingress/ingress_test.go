package ingress

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"testing"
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
			removed, err := cleanupStaleWithProbe(base, 8, func(string) error { return test.probeError })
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

func TestCleanupOnlyRecognizedStaleEntriesAndIsBounded(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "ibudo-cleanup-bound-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	for i := 0; i < 10; i++ {
		directory := filepath.Join(base, fmt.Sprintf("ibudo-ingress-%032x", i))
		os.Mkdir(directory, 0700)
		makeStaleSocket(t, filepath.Join(directory, socketName))
	}
	os.Mkdir(filepath.Join(base, "unrelated"), 0700)
	removed, err := CleanupStale(base, 8)
	if err != nil || removed != 8 {
		t.Fatalf("removed=%d err=%v", removed, err)
	}
	if _, err := os.Stat(filepath.Join(base, "unrelated")); err != nil {
		t.Fatal("removed unrelated entry")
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
