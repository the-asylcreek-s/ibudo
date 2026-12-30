package server

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"ibudo-terminal-server/internal/vt"
)

// A viewer that stops reading during a burst must stay attached and converge on
// canonical state instead of being disconnected by the bounded output queue.
func TestSlowViewerResynchronizesInsteadOfDisconnecting(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	c := connectTest(t, s)
	env := map[string]string{"HOME": s.dir + "/shell-home", "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "PS1": "ready> "}
	c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: "burst", Cols: 80, Rows: 24, Environment: env})
	c.kind(t, "snapshot")
	// The net.Pipe peer has stopped reading. Feed the actual viewer queue
	// directly so PTY batching and shell throughput cannot mask overflow.
	s.mu.Lock()
	term := s.terminals["burst"]
	s.mu.Unlock()
	term.mu.Lock()
	for i := 1; i <= 20000; i++ {
		line := fmt.Appendf(nil, "L%05d\r\n", i)
		term.emu.Write(line)
		term.sendOutput(line)
	}
	tail := []byte("BURST_DONE\r\n")
	term.emu.Write(tail)
	term.sendOutput(tail)
	term.mu.Unlock()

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
	t.Parallel()
	v := &viewer{out: make(chan *event, 1), stale: true}
	v.out <- &event{Type: "output"}
	events, err := v.resync()
	if err != nil || events != nil || !v.stale {
		t.Fatalf("resync ran with queued output: events=%v err=%v stale=%v", events, err, v.stale)
	}
}

func TestSlowViewerBoundsDeferredEvents(t *testing.T) {
	t.Parallel()
	conn, peer := net.Pipe()
	defer conn.Close()
	defer peer.Close()
	v := &viewer{conn: conn, out: make(chan *event, 1), term: &terminal{}}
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

func writtenViewerEvents(t *testing.T, v *viewer) []event {
	t.Helper()
	conn, peer := net.Pipe()
	defer peer.Close()
	v.conn = conn
	close(v.out)
	go v.writeEvents(nil)
	peer.SetReadDeadline(time.Now().Add(time.Second))
	decoder := json.NewDecoder(peer)
	var events []event
	for {
		var e event
		if err := decoder.Decode(&e); err != nil {
			if errors.Is(err, io.EOF) {
				return events
			}
			t.Fatal(err)
		}
		events = append(events, e)
	}
}

func TestViewerCoalescesOnlyConsecutiveOutputFromSameTerminal(t *testing.T) {
	t.Parallel()
	v := &viewer{out: make(chan *event, 8)}
	v.send(event{Type: "output", TerminalID: "a", Sequence: 1, Data: []byte("a")})
	v.send(event{Type: "output", TerminalID: "a", Sequence: 2, Data: []byte("b")})
	v.send(event{Type: "status", TerminalID: "a", Sequence: 2})
	v.send(event{Type: "output", TerminalID: "a", Sequence: 3, Data: []byte("c")})
	v.send(event{Type: "output", TerminalID: "b", Sequence: 1, Data: []byte("d")})
	events := writtenViewerEvents(t, v)
	if len(events) != 4 ||
		events[0].Type != "output" || events[0].Sequence != 2 || string(events[0].Data) != "ab" ||
		events[1].Type != "status" ||
		events[2].TerminalID != "a" || string(events[2].Data) != "c" ||
		events[3].TerminalID != "b" || string(events[3].Data) != "d" {
		t.Fatalf("unexpected wire order: %+v", events)
	}
}

func TestViewerCapsCoalescedOutputFrames(t *testing.T) {
	t.Parallel()
	for _, size := range []int{32 << 10, (32 << 10) - 1} {
		v := &viewer{out: make(chan *event, 3)}
		for i, n := range []int{32 << 10, size, 2} {
			v.send(event{Type: "output", Sequence: uint64(i + 1), Data: bytes.Repeat([]byte{byte(i)}, n)})
		}
		events := writtenViewerEvents(t, v)
		if len(events) != 2 || events[0].Sequence != 2 || len(events[0].Data) != (32<<10)+size ||
			events[1].Sequence != 3 || !bytes.Equal(events[1].Data, []byte{2, 2}) {
			t.Fatalf("unexpected frames with second payload of %d bytes", size)
		}
	}
}

func TestViewerWritesHeldEventBeforeResyncAndDeferredEvents(t *testing.T) {
	t.Parallel()
	term := &terminal{id: "a", sequence: 3, cols: 100, rows: 30, emu: measurementEmulator(t, vt.DefaultScrollbackLimit)}
	v := &viewer{out: make(chan *event, 3), term: term}
	v.send(event{Type: "output", TerminalID: "a", Sequence: 1, Data: []byte("a")})
	v.send(event{Type: "output", TerminalID: "a", Sequence: 2, Data: []byte("b")})
	v.send(event{Type: "context", Message: "queued"})
	term.emu.Write([]byte("abc"))
	v.send(event{Type: "output", TerminalID: "a", Sequence: 3, Data: []byte("c")})
	v.send(event{Type: "status", Sequence: 3})
	v.send(event{Type: "context", Message: "deferred"})
	events := writtenViewerEvents(t, v)
	if len(events) != 5 || events[0].Type != "output" || string(events[0].Data) != "ab" ||
		events[1].Type != "context" || events[1].Message != "queued" ||
		events[2].Type != "snapshot" || events[2].Sequence != 3 || !bytes.Contains(events[2].Data, []byte("abc")) ||
		events[3].Type != "status" || events[4].Type != "context" || events[4].Message != "deferred" {
		t.Fatalf("expected queued output and context, then a snapshot and ordered deferred events, got %+v", events)
	}
}

func TestViewerThatIsBehindGetsTheScreenInsteadOfOldOutput(t *testing.T) {
	t.Parallel()
	const updates = 50
	for _, test := range []struct {
		name          string
		age           time.Duration
		history, room int
		last          string
		asked         bool
		want          []string
	}{
		{"behind", 2 * maxOutputDelay, 0, 100, "status", true, []string{"context", "status", "snapshot"}},
		{"behind with a full queue", 2 * maxOutputDelay, 0, 40, "status", true, []string{"context", "snapshot", "status"}},
		{"in time", 0, 0, 100, "status", true, []string{"output", "context", "output", "status"}},
		{"behind by less than the history", 2 * maxOutputDelay, 1000, 100, "status", true, []string{"output", "context", "output", "status"}},
		{"behind when the program ends", 2 * maxOutputDelay, 0, 100, "exited", true, []string{"output", "context", "output", "exited"}},
		{"behind without having asked", 2 * maxOutputDelay, 0, 100, "status", false, []string{"output", "context", "output", "status"}},
	} {
		t.Run(test.name, func(t *testing.T) {
			term := &terminal{id: "a", sequence: updates, cols: 100, rows: 30, emu: measurementEmulator(t, vt.DefaultScrollbackLimit)}
			for i := range test.history {
				term.emu.Write(fmt.Appendf(nil, "line %d\r\n", i))
			}
			v := &viewer{out: make(chan *event, test.room), term: term, catchesUp: test.asked}
			for i := 1; i <= updates; i++ {
				data := fmt.Appendf(nil, "\rstep %d", i)
				term.emu.Write(data)
				v.send(event{Type: "output", TerminalID: "a", Sequence: uint64(i), Data: data})
				if i == updates/2 {
					v.send(event{Type: "context"})
				}
			}
			term.exited = test.last == "exited"
			v.send(event{Type: test.last})
			for range len(v.out) {
				e := <-v.out
				e.queued = e.queued.Add(-test.age)
				v.out <- e
			}
			var got []string
			for _, e := range writtenViewerEvents(t, v) {
				got = append(got, e.Type)
				if e.Type == "snapshot" && (e.Sequence != updates || !bytes.Contains(e.Data, fmt.Appendf(nil, "step %d", updates))) {
					t.Fatalf("the screen is not the latest one: %d %q", e.Sequence, e.Data)
				}
			}
			if !slices.Equal(got, test.want) || v.waiting != 0 {
				t.Fatalf("got %v with %d bytes left, want %v", got, v.waiting, test.want)
			}
		})
	}
}

func TestAttachAsksToCatchUp(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	env := map[string]string{"HOME": s.dir, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color"}
	for id, asked := range map[string]bool{"app": true, "script": false} {
		c := connectTest(t, s)
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24, Environment: env, CatchUp: asked})
		c.kind(t, "status")
		s.mu.Lock()
		term := s.terminals[id]
		s.mu.Unlock()
		term.mu.Lock()
		for v := range term.viewers {
			if v.catchesUp != asked {
				t.Errorf("%s: catches up %v", id, v.catchesUp)
			}
		}
		term.mu.Unlock()
	}
}

func measurementEmulator(t *testing.T, limit uint64) *vt.Emulator {
	t.Helper()
	emu, err := vt.NewWithScrollback(100, 30, -1, limit, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(emu.Close)
	return emu
}

func TestSlowViewerGetsALongHistoryButASilentOneIsCut(t *testing.T) {
	t.Parallel()
	const limit = 500 * time.Millisecond
	conn, peer := net.Pipe()
	defer conn.Close()
	defer peer.Close()
	history := bytes.Repeat([]byte("history "), 64<<10)
	written := make(chan error, 1)
	send := func() { written <- writeEvent(pacedWriter{conn, limit}, event{Type: "snapshot", Data: history}) }

	go send()
	began := time.Now()
	for piece := make([]byte, 32<<10); ; {
		time.Sleep(limit / 8)
		n, err := peer.Read(piece)
		if err != nil {
			t.Fatal(err)
		}
		if bytes.HasSuffix(piece[:n], []byte("\n")) {
			break
		}
	}
	if err := <-written; err != nil {
		t.Fatal(err)
	}
	if took := time.Since(began); took < 2*limit {
		t.Fatalf("the history arrived in %s, too fast to prove anything", took)
	}

	go send()
	if err := <-written; !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("a viewer that reads nothing: %v", err)
	}
}
