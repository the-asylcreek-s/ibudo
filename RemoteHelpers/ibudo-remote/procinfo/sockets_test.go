package procinfo

import (
	"net"
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestChildrenFindsSleeper(t *testing.T) {
	t.Parallel()
	child := startSleeper(t)
	eventually(t, "child in Children", func() bool {
		pids, err := Children(os.Getpid())
		return err == nil && slices.Contains(pids, child.Process.Pid)
	})
	pids, err := Children(child.Process.Pid)
	if err != nil || len(pids) != 0 {
		t.Fatalf("sleeper has children %v (%v)", pids, err)
	}
	if _, err := Children(0); err == nil {
		t.Fatal("pid 0 accepted")
	}
}

func TestSocketPathsListenerVersusConnected(t *testing.T) {
	t.Parallel()
	dir, err := os.MkdirTemp("/tmp", "ibd-736-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	listening := filepath.Join(dir, "listen")
	unconnected := filepath.Join(dir, "bound")
	listener, err := net.Listen("unix", listening)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	accepted := make(chan net.Conn, 1)
	go func() {
		if c, err := listener.Accept(); err == nil {
			accepted <- c
		}
	}()
	client, err := net.Dial("unix", listening)
	if err != nil {
		t.Fatal(err)
	}
	defer client.Close()
	server := <-accepted
	defer server.Close()
	// A bound but not listening socket must not be reported either.
	bound, err := net.ListenUnixgram("unixgram", &net.UnixAddr{Name: unconnected, Net: "unixgram"})
	if err != nil {
		t.Fatal(err)
	}
	defer bound.Close()

	paths, err := SocketPaths(os.Getpid())
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(paths, listening) {
		t.Fatalf("listener %s missing from %v", listening, paths)
	}
	if slices.Contains(paths, unconnected) {
		t.Fatalf("non-listening socket reported: %v", paths)
	}
	// The connected pair carries the listener's path on the accepted side and no path on the
	// dialing side; neither may appear a second time.
	count := 0
	for _, p := range paths {
		if p == listening {
			count++
		}
	}
	if count != 1 {
		t.Fatalf("listener reported %d times: %v", count, paths)
	}
}

func TestSocketPathsOfAnotherProcessAndMissing(t *testing.T) {
	t.Parallel()
	child := startSleeper(t)
	if paths, err := SocketPaths(child.Process.Pid); err != nil || len(paths) != 0 {
		t.Fatalf("sleeper sockets %v (%v)", paths, err)
	}
	if _, err := SocketPaths(0); err == nil {
		t.Fatal("pid 0 accepted")
	}
}

func TestListeningUnixPaths(t *testing.T) {
	t.Parallel()
	table := `Num       RefCount Protocol Flags    Type St Inode Path
ffff0001: 00000002 00000000 00010000 0001 01 111 /run/user/1000/nvim.1.0
ffff0002: 00000002 00000000 00010000 0001 01 112 @abstract
ffff0003: 00000003 00000000 00000000 0001 03 113 /run/connected
ffff0004: 00000002 00000000 00010000 0001 01 114 /run/other owner
ffff0005: 00000002 00000000 00010000 0001 01 115
ffff0006: 00000002 00000000 00010000 0001 01 116 /with space/sock
`
	got := listeningUnixPaths(table, map[string]bool{"111": true, "112": true, "113": true, "115": true, "116": true})
	want := []string{"/run/user/1000/nvim.1.0", "/with space/sock"}
	if !slices.Equal(got, want) {
		t.Fatalf("got %v, want %v", got, want)
	}
}
