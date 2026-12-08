package server

import (
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestSSHProtectedListenerPreservesExistingPathsAndUsesPrivateSocket(t *testing.T) {
	t.Parallel()
	directory, err := os.MkdirTemp("", "ibudo-protected-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(directory) })
	path := filepath.Join(directory, "protected.sock")
	s := &server{}
	if err := os.WriteFile(path, []byte("preserve"), 0600); err != nil {
		t.Fatal(err)
	}
	if listener, err := s.listenSSHProtected(path); err == nil {
		listener.Close()
		t.Fatal("replaced regular file")
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "preserve" {
		t.Fatalf("existing file changed: %v", err)
	}
	os.Remove(path)
	stale, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	stale.SetUnlinkOnClose(false)
	stale.Close()
	listener, err := s.listenSSHProtected(path)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm() != 0600 {
		t.Fatalf("private mode: %v %v", info, err)
	}
	if other, err := s.listenSSHProtected(path); err == nil {
		other.Close()
		t.Fatal("replaced active protected listener")
	}
	if _, err := os.Stat(path); err != nil {
		t.Fatal("removed active listener")
	}
}
