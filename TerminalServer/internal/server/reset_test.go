package server

import (
	"encoding/json"
	"errors"
	"net"
	"os"
	"path/filepath"
	"syscall"
	"testing"
	"time"

	"ibudo-terminal-server/internal/hostapi"
)

func TestResetCleanupClosesOnlyRequestedSessionsAndRetries(t *testing.T) {
	t.Parallel()
	s := testServer(t)
	first, kept := connectTest(t, s), connectTest(t, s)
	for id, c := range map[string]*wireClient{"reset-pane": first, "saved-pane": kept} {
		c.send(t, request{Op: "attach", Backend: "ghostty", TerminalID: id, Cols: 80, Rows: 24, Command: &launchCommand{Kind: "direct", Arguments: []string{"/bin/sleep", "60"}}})
	}
	removedPID := first.kind(t, "snapshot").PID
	keptPID := kept.kind(t, "snapshot").PID
	// A short socket path is required by sockaddr_un on macOS.
	dir, err := os.MkdirTemp("", "ib-reset-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "s")
	listener, err := net.Listen("unix", path)
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	go func() {
		for {
			c, err := listener.Accept()
			if err != nil {
				return
			}
			go s.handle(c)
		}
	}()
	for i := 0; i < 2; i++ {
		if err := closeResetTerminals(path, []string{"reset-pane"}); err != nil {
			t.Fatal(err)
		}
	}
	deadline := time.Now().Add(4 * time.Second)
	for syscall.Kill(removedPID, 0) == nil && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	if !errors.Is(syscall.Kill(removedPID, 0), syscall.ESRCH) {
		t.Fatal("reset job survived cleanup")
	}
	if err := syscall.Kill(keptPID, 0); err != nil {
		t.Fatal("saved terminal was killed", err)
	}
	s.mu.Lock()
	_, removed := s.terminals["reset-pane"]
	_, saved := s.terminals["saved-pane"]
	s.mu.Unlock()
	if removed || !saved {
		t.Fatal("incorrect cleanup inventory")
	}
	if err := closeResetTerminals(path, []string{"saved-pane", "bad\nID"}); err == nil {
		t.Fatal("accepted malformed batch")
	}
	if err := syscall.Kill(keptPID, 0); err != nil {
		t.Fatal("partly applied invalid batch")
	}
}

func TestResetCleanupWithNoServerDoesNotLaunchOne(t *testing.T) {
	t.Parallel()
	dir, err := os.MkdirTemp("", "ib-reset-")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	if err := closeResetTerminals(filepath.Join(dir, "missing"), []string{"old"}); err != nil {
		t.Fatal(err)
	}
}

func TestResetCleanupChecksProtocolRange(t *testing.T) {
	t.Parallel()
	top := hostapi.TerminalProtocolVersion
	for _, c := range []struct {
		name             string
		minimum, current int
		wantCompatible   bool
	}{
		{"overlapping newer server", top, top + 1, true},
		{"older minimum", 1, top, true},
		{"omitted minimum", 0, top, true},
		{"newer only", top + 1, top + 2, false},
		{"older only", 1, top - 1, false},
		{"malformed", top + 1, top, false},
	} {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			dir, err := os.MkdirTemp("", "ib-reset-")
			if err != nil {
				t.Fatal(err)
			}
			defer os.RemoveAll(dir)
			path := filepath.Join(dir, "s")
			listener, err := net.Listen("unix", path)
			if err != nil {
				t.Fatal(err)
			}
			defer listener.Close()
			terminated := make(chan bool, 1)
			go func() {
				conn, err := listener.Accept()
				if err != nil {
					return
				}
				defer conn.Close()
				decoder, encoder := json.NewDecoder(conn), json.NewEncoder(conn)
				var r request
				_ = decoder.Decode(&r)
				_ = encoder.Encode(event{Type: "hello", ProtocolVersion: c.current, MinimumProtocolVersion: c.minimum, ServerPID: 42, ServerID: "server-1"})
				got := decoder.Decode(&r) == nil && r.Op == "terminate"
				terminated <- got
				if got {
					_ = encoder.Encode(event{Type: "terminated", TerminalID: r.TerminalID})
				}
			}()
			err = closeResetTerminals(path, []string{"pane"})
			if c.wantCompatible {
				if err != nil || !<-terminated {
					t.Fatalf("compatible server: err=%v", err)
				}
				return
			}
			if !errors.Is(err, errIncompatible) {
				t.Fatalf("err = %v, want errIncompatible", err)
			}
			listener.Close()
			if <-terminated {
				t.Fatal("sent cleanup commands to an incompatible server")
			}
		})
	}
}
