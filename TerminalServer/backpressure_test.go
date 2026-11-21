package main

import (
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

// A viewer that stops reading during a burst must stay attached and converge on
// canonical state instead of being disconnected by the bounded output queue.
func TestSlowViewerResynchronizesInsteadOfDisconnecting(t *testing.T) {
	s := testServer(t)
	c := connectTest(t, s)
	env := map[string]string{"HOME": s.dir + "/shell-home", "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "ready> "}
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "burst", Cols: 80, Rows: 24, Environment: env})
	c.kind(t, "snapshot")
	c.send(t, request{Op: "input", Data: []byte("for i in $(seq 1 20000); do printf 'L%05d\\n' $i; done; printf 'BURST_%s\\n' DONE\r")})
	time.Sleep(2 * time.Second) // Stop reading while the burst overflows the viewer queue.

	var last uint64
	resynced := false
	for {
		e := c.until(t, func(event) bool { return true })
		if e.Type != "output" && e.Type != "snapshot" {
			continue
		}
		if e.Sequence < last {
			t.Fatalf("sequence went backwards: %d after %d", e.Sequence, last)
		}
		last = e.Sequence
		if e.Type == "snapshot" {
			resynced = true
		}
		if strings.Contains(string(e.Data), "BURST_DONE") {
			if !strings.Contains(string(e.Data), "L20000") && e.Type == "snapshot" {
				t.Fatalf("resync snapshot is missing the final line")
			}
			break
		}
	}
	if !resynced {
		t.Fatal("burst never overflowed the viewer queue; the reproduction is too small")
	}
	c.send(t, request{Op: "input", Data: []byte("printf '%s\\n' STILL_ATTACHED\r")})
	c.output(t, "STILL_ATTACHED\r\n")
}

func TestResyncWaitsForQueuedOutput(t *testing.T) {
	v := &viewer{out: make(chan event, 1), stale: true}
	v.out <- event{Type: "output"}
	events, err := v.resync()
	if err != nil || events != nil || !v.stale {
		t.Fatalf("resync ran with queued output: events=%v err=%v stale=%v", events, err, v.stale)
	}
}

func TestSlowViewerBoundsDeferredEvents(t *testing.T) {
	conn, peer := net.Pipe()
	defer conn.Close()
	defer peer.Close()
	v := &viewer{conn: conn, out: make(chan event, 1), term: &terminal{}}
	v.send(event{Type: "output"})
	v.send(event{Type: "context", Message: "first"})
	v.send(event{Type: "status"})
	v.send(event{Type: "error", Message: "second"})
	for i := uint64(1); i <= 1000; i++ {
		v.send(event{Type: "status", Sequence: i})
	}
	if len(v.deferred) != 3 || v.deferred[0].Message != "first" ||
		v.deferred[1].Message != "second" || v.deferred[2].Type != "status" ||
		v.deferred[2].Sequence != 1000 {
		t.Fatalf("expected ordered replies followed by the latest status, got %d events", len(v.deferred))
	}
	for len(v.deferred) < 128 {
		v.send(event{Type: "context"})
	}
	v.send(event{Type: "status", Sequence: 1001})
	if len(v.deferred) != 128 || v.deferred[127].Sequence != 1001 {
		t.Fatal("replacing status at capacity should succeed")
	}
	v.send(event{Type: "terminated"})
	peer.SetReadDeadline(time.Now().Add(time.Second))
	if _, err := peer.Read(make([]byte, 1)); err != io.EOF {
		t.Fatalf("expected viewer connection to close, got %v", err)
	}
	v.send(event{Type: "context"})
	if len(v.deferred) > 128 {
		t.Fatalf("deferred events exceeded the limit: %d", len(v.deferred))
	}
}
