package main

import (
	"context"
	"net"
	"os"
	"strconv"
	"strings"
	"testing"
)

func TestHostPortsDiscoverOwnedListener(t *testing.T) {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	result := scanHostPorts(context.Background())
	if result.Listeners.ExitCode != 0 {
		t.Fatalf("lsof failed: %d", result.Listeners.ExitCode)
	}
	port := strconv.Itoa(listener.Addr().(*net.TCPAddr).Port)
	if !strings.Contains(string(result.Listeners.Stdout), "n127.0.0.1:"+port+"\n") {
		t.Fatal("listener missing")
	}
	if !strings.Contains(string(result.Processes.Stdout), strconv.Itoa(os.Getpid())) {
		t.Fatal("listener process metadata missing")
	}
}

func TestHostListenerPIDsAreValidatedAndDeduplicated(t *testing.T) {
	pids := hostListenerPIDs([]byte("p12\np3\np12\np-1\np0\np3,4\np3;echo bad\ncnothing\n"))
	if strings.Join(pids, ",") != "3,12" {
		t.Fatalf("unexpected PIDs: %v", pids)
	}
}
