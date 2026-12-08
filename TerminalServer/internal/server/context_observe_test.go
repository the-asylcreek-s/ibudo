package server

import (
	"strings"
	"testing"
	"time"

	"github.com/creack/pty"
)

// startDetachedTerminal leaves an 80x24 terminal with no viewers, like a background tab.
func startDetachedTerminal(t *testing.T, s *server, id string) *terminal {
	t.Helper()
	owner := connectTest(t, s)
	owner.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24})
	owner.kind(t, "snapshot")
	owner.send(t, request{Op: "input", Data: []byte("printf 'OBSERVE_%s\\n' MARK\r")})
	owner.output(t, "OBSERVE_MARK")
	owner.send(t, request{Op: "detach"})
	s.mu.Lock()
	term := s.terminals[id]
	s.mu.Unlock()
	deadline := time.Now().Add(5 * time.Second)
	for {
		term.mu.Lock()
		viewers := len(term.viewers)
		term.mu.Unlock()
		if viewers == 0 {
			return term
		}
		if time.Now().After(deadline) {
			t.Fatalf("terminal %s still has %d viewers after detach", id, viewers)
		}
		time.Sleep(10 * time.Millisecond)
	}
}

func nextEvent(t *testing.T, client *wireClient) event {
	t.Helper()
	var e event
	if err := client.decoder.Decode(&e); err != nil {
		t.Fatal(err)
	}
	return e
}

func TestUnattachedContextPreservesSizeAndOwnership(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	term := startDetachedTerminal(t, s, "observed")
	observer := connectTest(t, s)
	// Explicit dimensions must not matter: observation never resizes.
	observer.send(t, request{Op: "context", TerminalID: "observed", Cols: 120, Rows: 40})
	observed := nextEvent(t, observer)
	if observed.Type != "context" || observed.Context == nil || !strings.Contains(observed.Context.Text, "OBSERVE_MARK") {
		t.Fatalf("expected context without a snapshot first: %+v", observed)
	}
	term.mu.Lock()
	cols, rows, owner, viewers := term.cols, term.rows, term.sizeOwner, len(term.viewers)
	size, err := pty.GetsizeFull(term.master)
	term.mu.Unlock()
	if err != nil {
		t.Fatal(err)
	}
	if cols != 80 || rows != 24 || size.Cols != 80 || size.Rows != 24 || owner != nil || viewers != 0 {
		t.Fatalf("observation changed the terminal: cols=%d rows=%d pty=%+v owner=%v viewers=%d", cols, rows, size, owner, viewers)
	}
	// The connection stays unattached and may still attach afterwards.
	observer.send(t, request{Op: "input", Data: []byte("x")})
	if e := nextEvent(t, observer); e.Type != "error" || e.Message != "attach first" {
		t.Fatalf("observation attached the connection: %+v", e)
	}
}

func TestUnattachedContextNeverCreatesTerminals(t *testing.T) {
	t.Parallel()
	code := 3
	s := testServer(t)
	s.lost = map[string]bool{"lost": true}
	s.ledger = map[string]*int{"exited": &code}
	client := connectTest(t, s)
	for _, tc := range []struct {
		r       request
		kind    string
		message string
	}{
		{request{TerminalID: "unknown"}, "missing", ""},
		{request{TerminalID: "lost"}, "lost", ""},
		{request{TerminalID: "lost", Recreate: true}, "lost", ""},
		{request{TerminalID: "exited"}, "exited", ""},
		{request{TerminalID: "ssh-unknown", Managed: &managedTerminalReference{"connection", "generation"}}, "error", errManagedTerminalUnavailable.Error()},
		{request{TerminalID: ""}, "error", "invalid terminalID"},
	} {
		tc.r.Op = "context"
		client.send(t, tc.r)
		e := nextEvent(t, client)
		if e.Type != tc.kind || e.Message != tc.message {
			t.Fatalf("%q: %+v", tc.r.TerminalID, e)
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.terminals) != 0 || len(s.children) != 0 {
		t.Fatal("context created a terminal")
	}
}

func TestUnattachedContextValidatesManagedReference(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	term := startDetachedTerminal(t, s, "managed-observed")
	ref := managedTerminalReference{"connection", "generation"}
	s.mu.Lock()
	term.managed = &ref
	s.mu.Unlock()
	client := connectTest(t, s)
	for _, r := range []request{
		{TerminalID: "managed-observed"},
		{TerminalID: "managed-observed", Managed: &managedTerminalReference{"connection", "old"}},
	} {
		r.Op = "context"
		client.send(t, r)
		if e := nextEvent(t, client); e.Type != "error" {
			t.Fatalf("accepted invalid managed reference: %+v", e)
		}
	}
	client.send(t, request{Op: "context", TerminalID: "managed-observed", Managed: &ref})
	if e := nextEvent(t, client); e.Type != "context" || !strings.Contains(e.Context.Text, "OBSERVE_MARK") {
		t.Fatalf("%+v", e)
	}
}
