package server

import (
	"testing"
	"time"
)

func TestServerPushesStatusWhenBusyFlipsWithoutPolling(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.busyPollInterval = 10 * time.Millisecond
	client := connectTest(t, s)
	env := map[string]string{"PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "ready> "}
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "busy-push", Cols: 80, Rows: 24, Environment: env})
	client.kind(t, "snapshot")
	if idle := client.kind(t, "status"); idle.Busy {
		t.Fatalf("a fresh shell is idle: %+v", idle)
	}

	// A foreground job makes the shell busy; the server pushes it, no status request is sent.
	client.send(t, request{Op: "input", Data: []byte("sleep 1\r")})
	if busy := client.until(t, func(e event) bool { return e.Type == "status" && e.Busy }); !busy.Busy {
		t.Fatalf("expected a pushed busy status: %+v", busy)
	}
	if idle := client.until(t, func(e event) bool { return e.Type == "status" && !e.Busy }); idle.Busy {
		t.Fatalf("expected a pushed idle status: %+v", idle)
	}
}

func TestBusyWatcherStopsWithoutViewers(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	s.busyPollInterval = 10 * time.Millisecond
	client := connectTest(t, s)
	env := map[string]string{"PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "ready> "}
	client.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "busy-stop", Cols: 80, Rows: 24, Environment: env})
	client.kind(t, "snapshot")
	client.kind(t, "status")
	client.conn.Close()

	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		s.mu.Lock()
		target := s.terminals["busy-stop"]
		s.mu.Unlock()
		if target != nil {
			target.mu.Lock()
			watching := target.busyWatching
			target.mu.Unlock()
			if !watching {
				return
			}
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("busy watcher kept running with no viewers")
}
